alter table public.bookings
  add column if not exists payment_required boolean not null default false,
  add column if not exists payment_status text not null default 'not_required';

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.bookings'::regclass
      and conname = 'bookings_payment_status_check'
  ) then
    alter table public.bookings
      add constraint bookings_payment_status_check
      check (payment_status in ('not_required','pending','paid','failed','expired','refunded'));
  end if;
end $$;

create unique index if not exists finance_payments_gateway_order_id_uidx
  on public.finance_payments (gateway_order_id)
  where gateway_order_id is not null;

create or replace function private.set_booking_payment_quote()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_hourly_rate numeric;
begin
  if new.payment_required then
    select tp.hourly_rate into v_hourly_rate
    from public.tutor_profiles tp
    where tp.user_id = new.tutor_user_id
      and tp.verification_status = 'approved'
      and tp.is_published = true;

    if v_hourly_rate is null or v_hourly_rate <= 0 then
      raise exception 'Tarif pengajar belum tersedia. Silakan pilih pengajar lain.';
    end if;
    if new.duration_minutes < 30 or new.duration_minutes > 240 then
      raise exception 'Durasi booking tidak valid.';
    end if;
    new.quoted_total := round(v_hourly_rate * new.duration_minutes / 60, 0);
    new.payment_status := 'pending';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_set_booking_payment_quote on public.bookings;
create trigger trg_set_booking_payment_quote
before insert on public.bookings
for each row execute function private.set_booking_payment_quote();

create or replace function private.guard_booking_status()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  actor uuid := (select auth.uid());
  jwt_role text := coalesce((select auth.jwt() ->> 'role'), '');
begin
  if new.status is distinct from old.status then
    if old.status = 'requested' and new.status = 'expired'
      and current_user in ('postgres', 'supabase_admin') then
      return new;
    elsif jwt_role = 'service_role' or coalesce(private.is_temanles_admin(), false) then
      return new;
    elsif actor = old.tutor_user_id and old.status = 'requested'
      and new.status = 'accepted' and old.start_at > now() then
      return new;
    elsif actor = old.tutor_user_id and old.status = 'requested'
      and new.status = 'rejected' then
      return new;
    elsif actor = old.student_user_id and old.status in ('requested','accepted')
      and new.status = 'cancelled' then
      return new;
    elsif actor = old.tutor_user_id and old.status = 'accepted'
      and new.status = 'completed' then
      if old.payment_required and old.payment_status <> 'paid' then
        raise exception 'Pembayaran siswa belum terverifikasi.';
      end if;
      return new;
    elsif actor = old.tutor_user_id and old.status = 'accepted'
      and new.status = 'cancelled' then
      return new;
    else
      raise exception 'Invalid booking status transition for this account';
    end if;
  end if;
  return new;
end;
$function$;

revoke all on function private.set_booking_payment_quote() from public, anon, authenticated;
