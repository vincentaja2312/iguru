
do $publication$
begin
  if not exists (
    select 1 from pg_publication_tables
     where pubname = 'supabase_realtime'
       and schemaname = 'public'
       and tablename = 'booking_reschedule_requests'
  ) then
    execute 'alter publication supabase_realtime add table public.booking_reschedule_requests';
  end if;
end;
$publication$;
