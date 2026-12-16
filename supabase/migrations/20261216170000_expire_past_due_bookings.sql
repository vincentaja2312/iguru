-- Expire unaccepted TemanLes bookings after their scheduled start time.
-- Applied to production on 2026-12-16; retained here as source-controlled SQL.

alter table public.bookings
  drop constraint if exists bookings_status_check;

alter table public.bookings
  add constraint bookings_status_check
  check (status = any (array[
    'requested','accepted','rejected','cancelled','completed','expired'
  ]::text[]));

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
    if old.status = 'requested'
      and new.status = 'expired'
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
      and new.status in ('completed','cancelled') then
      return new;
    else
      raise exception 'Invalid booking status transition for this account';
    end if;
  end if;
  return new;
end;
$function$;

select cron.schedule(
  'temanles-expire-pending-bookings',
  '* * * * *',
  $job$update public.bookings
       set status = 'expired'
       where status = 'requested'
         and start_at <= now();$job$
);

update public.bookings
set status = 'expired'
where status = 'requested'
  and start_at <= now();
