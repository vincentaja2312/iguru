create or replace function private.set_booking_payment_quote()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_hourly_rate numeric;
begin
  -- Every new booking created through the public booking flow must be paid.
  -- Existing bookings remain unaffected because this is an INSERT trigger.
  new.payment_required := true;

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
  return new;
end;
$function$;

revoke all on function private.set_booking_payment_quote() from public, anon, authenticated;
