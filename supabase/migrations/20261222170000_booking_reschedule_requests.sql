
-- Reschedule requests for accepted TemanLes bookings.
-- A booking is changed only after the other participant accepts the request.

create table if not exists public.booking_reschedule_requests (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.bookings(id) on delete cascade,
  requester_user_id uuid not null references public.profiles(id) on delete cascade,
  recipient_user_id uuid not null references public.profiles(id) on delete cascade,
  old_start_at timestamptz not null,
  proposed_start_at timestamptz not null,
  reason text,
  response_message text,
  status text not null default 'pending'
    check (status = any (array['pending','accepted','rejected','cancelled','expired'])),
  expires_at timestamptz not null,
  responded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint booking_reschedule_different_participants check (requester_user_id <> recipient_user_id),
  constraint booking_reschedule_different_start check (old_start_at <> proposed_start_at),
  constraint booking_reschedule_reason_length check (reason is null or char_length(reason) <= 500),
  constraint booking_reschedule_response_length check (response_message is null or char_length(response_message) <= 500)
);

create index if not exists booking_reschedule_requests_booking_created_idx
  on public.booking_reschedule_requests (booking_id, created_at desc);
create index if not exists booking_reschedule_requests_recipient_status_idx
  on public.booking_reschedule_requests (recipient_user_id, status, expires_at);
create unique index if not exists booking_reschedule_one_pending_per_booking_idx
  on public.booking_reschedule_requests (booking_id)
  where status = 'pending';

alter table public.booking_reschedule_requests enable row level security;
revoke all on public.booking_reschedule_requests from anon, authenticated;
grant select on public.booking_reschedule_requests to authenticated;

drop policy if exists "Reschedule participants and admins can read" on public.booking_reschedule_requests;
create policy "Reschedule participants and admins can read"
  on public.booking_reschedule_requests for select to authenticated
  using (
    requester_user_id = (select auth.uid())
    or recipient_user_id = (select auth.uid())
    or private.is_temanles_admin()
  );

create or replace function public.request_booking_reschedule(
  p_booking_id uuid,
  p_proposed_start_at timestamptz,
  p_reason text default null
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $function$
declare
  v_actor uuid := auth.uid();
  v_booking public.bookings%rowtype;
  v_recipient uuid;
  v_local_start timestamp without time zone;
  v_local_end timestamp without time zone;
  v_user_a uuid;
  v_user_b uuid;
  v_request_id uuid;
begin
  if v_actor is null then
    raise exception 'Silakan login terlebih dahulu.' using errcode = '28000';
  end if;
  if p_booking_id is null or p_proposed_start_at is null then
    raise exception 'Booking dan jadwal baru wajib diisi.' using errcode = '22004';
  end if;

  select * into v_booking
    from public.bookings b
   where b.id = p_booking_id
   for update;
  if not found then
    raise exception 'Booking tidak ditemukan.' using errcode = 'P0002';
  end if;

  if v_actor = v_booking.student_user_id then
    v_recipient := v_booking.tutor_user_id;
  elsif v_actor = v_booking.tutor_user_id then
    v_recipient := v_booking.student_user_id;
  else
    raise exception 'Kamu bukan peserta booking ini.' using errcode = '42501';
  end if;

  if v_booking.status <> 'accepted' then
    raise exception 'Perubahan jadwal hanya tersedia untuk booking yang sudah diterima.' using errcode = '55000';
  end if;
  if v_booking.payment_required and v_booking.payment_status <> 'paid' then
    raise exception 'Booking harus sudah lunas sebelum jadwal dapat diubah.' using errcode = '55000';
  end if;
  if v_booking.start_at <= now() + interval '24 hours' then
    raise exception 'Permintaan perubahan harus diajukan lebih dari 24 jam sebelum kelas dimulai.' using errcode = '22023';
  end if;
  if p_proposed_start_at <= now() then
    raise exception 'Jadwal baru harus berada di masa mendatang.' using errcode = '22023';
  end if;
  if p_proposed_start_at = v_booking.start_at then
    raise exception 'Pilih jadwal yang berbeda dari jadwal saat ini.' using errcode = '22023';
  end if;
  if p_reason is not null and char_length(trim(p_reason)) > 500 then
    raise exception 'Alasan maksimal 500 karakter.' using errcode = '22023';
  end if;
  if exists (
    select 1 from public.booking_reschedule_requests r
     where r.booking_id = v_booking.id and r.status = 'pending'
  ) then
    raise exception 'Masih ada permintaan perubahan jadwal yang menunggu keputusan.' using errcode = '23505';
  end if;

  -- Serialize requests involving the same pair of participants before checking conflicts.
  v_user_a := least(v_booking.student_user_id, v_booking.tutor_user_id);
  v_user_b := greatest(v_booking.student_user_id, v_booking.tutor_user_id);
  perform pg_advisory_xact_lock(hashtextextended(v_user_a::text, 0));
  perform pg_advisory_xact_lock(hashtextextended(v_user_b::text, 0));

  v_local_start := p_proposed_start_at at time zone 'Asia/Jakarta';
  v_local_end := v_local_start + make_interval(mins => v_booking.duration_minutes);
  if v_local_start::date <> v_local_end::date then
    raise exception 'Sesi tidak boleh melewati tengah malam.' using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.tutor_availability a
     where a.tutor_user_id = v_booking.tutor_user_id
       and a.is_active = true
       and a.day_of_week = extract(dow from v_local_start)::smallint
       and a.start_time <= v_local_start::time
       and a.end_time >= v_local_end::time
  ) then
    raise exception 'Jadwal baru tidak masuk dalam jam ketersediaan guru.' using errcode = '23514';
  end if;

  if exists (
    select 1 from public.bookings other_booking
     where other_booking.id <> v_booking.id
       and other_booking.status in ('requested','accepted')
       and (
         other_booking.tutor_user_id = v_booking.tutor_user_id
         or other_booking.student_user_id = v_booking.student_user_id
       )
       and other_booking.start_at < p_proposed_start_at + make_interval(mins => v_booking.duration_minutes)
       and other_booking.start_at + make_interval(mins => other_booking.duration_minutes) > p_proposed_start_at
  ) then
    raise exception 'Jadwal baru bentrok dengan booking lain.' using errcode = '23P01';
  end if;

  insert into public.booking_reschedule_requests (
    booking_id, requester_user_id, recipient_user_id,
    old_start_at, proposed_start_at, reason, expires_at
  )
  values (
    v_booking.id, v_actor, v_recipient, v_booking.start_at, p_proposed_start_at,
    nullif(trim(coalesce(p_reason, '')), ''),
    v_booking.start_at - interval '24 hours'
  )
  returning id into v_request_id;

  return v_request_id;
end;
$function$;

create or replace function public.respond_booking_reschedule(
  p_request_id uuid,
  p_decision text,
  p_response_message text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $function$
declare
  v_actor uuid := auth.uid();
  v_request public.booking_reschedule_requests%rowtype;
  v_booking public.bookings%rowtype;
  v_user_a uuid;
  v_user_b uuid;
  v_local_start timestamp without time zone;
  v_local_end timestamp without time zone;
begin
  if v_actor is null then
    raise exception 'Silakan login terlebih dahulu.' using errcode = '28000';
  end if;
  if p_decision is null or p_decision not in ('accept','reject') then
    raise exception 'Keputusan harus accept atau reject.' using errcode = '22023';
  end if;
  if p_response_message is not null and char_length(trim(p_response_message)) > 500 then
    raise exception 'Pesan balasan maksimal 500 karakter.' using errcode = '22023';
  end if;

  select * into v_request
    from public.booking_reschedule_requests r
   where r.id = p_request_id
   for update;
  if not found then
    raise exception 'Permintaan perubahan jadwal tidak ditemukan.' using errcode = 'P0002';
  end if;
  if v_actor <> v_request.recipient_user_id then
    raise exception 'Hanya pihak penerima permintaan yang dapat menyetujui atau menolak.' using errcode = '42501';
  end if;
  if v_request.status <> 'pending' then
    return jsonb_build_object('ok', false, 'message', 'Permintaan ini sudah tidak menunggu keputusan.');
  end if;

  select * into v_booking
    from public.bookings b
   where b.id = v_request.booking_id
   for update;

  if not found or v_booking.status <> 'accepted' or v_booking.start_at <> v_request.old_start_at then
    update public.booking_reschedule_requests
       set status = 'expired', response_message = 'Booking berubah atau tidak lagi aktif.',
           responded_at = now(), updated_at = now()
     where id = v_request.id;
    return jsonb_build_object('ok', false, 'message', 'Permintaan kedaluwarsa karena booking sudah berubah.');
  end if;

  if now() >= v_request.expires_at then
    update public.booking_reschedule_requests
       set status = 'expired', responded_at = now(), updated_at = now()
     where id = v_request.id;
    return jsonb_build_object('ok', false, 'message', 'Batas persetujuan 24 jam sebelum kelas sudah lewat.');
  end if;

  if p_decision = 'reject' then
    update public.booking_reschedule_requests
       set status = 'rejected', response_message = nullif(trim(coalesce(p_response_message, '')), ''),
           responded_at = now(), updated_at = now()
     where id = v_request.id;
    return jsonb_build_object('ok', true, 'status', 'rejected', 'message', 'Permintaan perubahan jadwal ditolak. Jadwal lama tetap berlaku.');
  end if;

  if v_request.proposed_start_at <= now() then
    update public.booking_reschedule_requests
       set status = 'rejected', response_message = 'Waktu yang diajukan sudah lewat.',
           responded_at = now(), updated_at = now()
     where id = v_request.id;
    return jsonb_build_object('ok', false, 'status', 'rejected', 'message', 'Waktu yang diajukan sudah lewat. Pengaju perlu membuat permintaan baru.');
  end if;

  v_user_a := least(v_booking.student_user_id, v_booking.tutor_user_id);
  v_user_b := greatest(v_booking.student_user_id, v_booking.tutor_user_id);
  perform pg_advisory_xact_lock(hashtextextended(v_user_a::text, 0));
  perform pg_advisory_xact_lock(hashtextextended(v_user_b::text, 0));

  v_local_start := v_request.proposed_start_at at time zone 'Asia/Jakarta';
  v_local_end := v_local_start + make_interval(mins => v_booking.duration_minutes);
  if v_local_start::date <> v_local_end::date
     or not exists (
       select 1 from public.tutor_availability a
        where a.tutor_user_id = v_booking.tutor_user_id
          and a.is_active = true
          and a.day_of_week = extract(dow from v_local_start)::smallint
          and a.start_time <= v_local_start::time
          and a.end_time >= v_local_end::time
     ) then
    update public.booking_reschedule_requests
       set status = 'rejected', response_message = 'Jadwal baru tidak lagi tersedia pada kalender guru.',
           responded_at = now(), updated_at = now()
     where id = v_request.id;
    return jsonb_build_object('ok', false, 'status', 'rejected', 'message', 'Jadwal baru tidak lagi tersedia. Jadwal lama tetap berlaku; ajukan waktu lain.');
  end if;

  if exists (
    select 1 from public.bookings other_booking
     where other_booking.id <> v_booking.id
       and other_booking.status in ('requested','accepted')
       and (
         other_booking.tutor_user_id = v_booking.tutor_user_id
         or other_booking.student_user_id = v_booking.student_user_id
       )
       and other_booking.start_at < v_request.proposed_start_at + make_interval(mins => v_booking.duration_minutes)
       and other_booking.start_at + make_interval(mins => other_booking.duration_minutes) > v_request.proposed_start_at
  ) then
    update public.booking_reschedule_requests
       set status = 'rejected', response_message = 'Jadwal baru bentrok dengan booking lain.',
           responded_at = now(), updated_at = now()
     where id = v_request.id;
    return jsonb_build_object('ok', false, 'status', 'rejected', 'message', 'Jadwal baru sudah bentrok dengan booking lain. Jadwal lama tetap berlaku.');
  end if;

  update public.bookings
     set start_at = v_request.proposed_start_at,
         daily_room_name = null, daily_room_url = null, daily_room_created_at = null,
         daily_status = 'not_created',
         hms_room_id = null, hms_room_url = null, hms_status = null,
         updated_at = now()
   where id = v_booking.id;

  update public.booking_reschedule_requests
     set status = 'accepted', response_message = nullif(trim(coalesce(p_response_message, '')), ''),
         responded_at = now(), updated_at = now()
   where id = v_request.id;

  return jsonb_build_object(
    'ok', true, 'status', 'accepted', 'new_start_at', v_request.proposed_start_at,
    'message', 'Jadwal booking berhasil diperbarui.'
  );
end;
$function$;

create or replace function public.expire_booking_reschedule_requests()
returns integer
language plpgsql
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_count integer;
begin
  update public.booking_reschedule_requests
     set status = 'expired', updated_at = now()
   where status = 'pending' and expires_at <= now();
  get diagnostics v_count = row_count;
  return v_count;
end;
$function$;

revoke all on function public.request_booking_reschedule(uuid, timestamptz, text) from public, anon;
revoke all on function public.respond_booking_reschedule(uuid, text, text) from public, anon;
revoke all on function public.expire_booking_reschedule_requests() from public, anon, authenticated;
grant execute on function public.request_booking_reschedule(uuid, timestamptz, text) to authenticated;
grant execute on function public.respond_booking_reschedule(uuid, text, text) to authenticated;
grant execute on function public.expire_booking_reschedule_requests() to service_role;

select cron.schedule(
  'temanles-expire-reschedule-requests',
  '* * * * *',
  $$select public.expire_booking_reschedule_requests();$$
);
