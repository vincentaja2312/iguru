-- TemanLes: fair student-weighted ratings and new-tutor commission promotion.
-- Production rollout: 2026-12-16.
-- Rating score = average per student first, then average across unique students.
-- Each completed booking may be rated once (existing UNIQUE booking_id constraint).

update public.finance_settings
set standard_commission_rate = 0.15,
    promo_commission_rate = 0.10,
    promo_duration_days = 90,
    updated_at = now()
where id = true;

alter table public.tutor_profiles
  add column if not exists commission_promo_status text not null default 'not_started',
  add column if not exists commission_promo_evaluated_at timestamptz,
  add column if not exists commission_promo_rating numeric(3,2),
  add column if not exists commission_promo_unique_students integer not null default 0,
  add column if not exists commission_promo_failure_reason text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.tutor_profiles'::regclass
      and conname = 'tutor_profiles_commission_promo_status_check'
  ) then
    alter table public.tutor_profiles
      add constraint tutor_profiles_commission_promo_status_check
      check (commission_promo_status in ('not_started','evaluating','extension','qualified','disqualified'));
  end if;
end $$;

-- Replace any earlier view version with a compact, non-identifying summary table.
do $$
begin
  if exists (
    select 1 from pg_class c
    join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relname='tutor_rating_summary' and c.relkind='v'
  ) then
    execute 'drop view public.tutor_rating_summary';
  end if;
end $$;

create table if not exists public.tutor_rating_summary (
  tutor_user_id uuid primary key references public.tutor_profiles(user_id) on delete cascade,
  average_rating numeric(3,2) not null,
  reviewer_count integer not null default 0,
  review_count integer not null default 0,
  updated_at timestamptz not null default now()
);

alter table public.tutor_rating_summary enable row level security;
revoke all on public.tutor_rating_summary from anon, authenticated;
grant select on public.tutor_rating_summary to anon, authenticated;

drop policy if exists "Public can read published tutor rating summaries" on public.tutor_rating_summary;
drop policy if exists "Admins can read all tutor rating summaries" on public.tutor_rating_summary;

create policy "Public can read published tutor rating summaries"
on public.tutor_rating_summary
for select
to anon, authenticated
using (
  exists (
    select 1 from public.tutor_profiles tp
    where tp.user_id = tutor_rating_summary.tutor_user_id
      and tp.verification_status = 'approved'
      and tp.is_published = true
  )
);

create policy "Admins can read all tutor rating summaries"
on public.tutor_rating_summary
for select
to authenticated
using ((select private.is_temanles_admin()));

-- Raw reviews are visible only to the student who submitted them and TemanLes admins.
-- Public pages and teachers receive only the aggregate summary table.
revoke select on public.tutor_reviews from anon;
grant select on public.tutor_reviews to authenticated;

drop policy if exists "Public can read tutor reviews" on public.tutor_reviews;
drop policy if exists "Students can view their own reviews" on public.tutor_reviews;
drop policy if exists "Admins can view all tutor reviews" on public.tutor_reviews;

create policy "Students can view their own reviews"
on public.tutor_reviews
for select
to authenticated
using (student_user_id = (select auth.uid()));

create policy "Admins can view all tutor reviews"
on public.tutor_reviews
for select
to authenticated
using ((select private.is_temanles_admin()));

create index if not exists tutor_reviews_tutor_student_idx
on public.tutor_reviews (tutor_user_id, student_user_id);

create or replace function private.sync_one_tutor_rating_summary(p_tutor_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
begin
  insert into public.tutor_rating_summary (
    tutor_user_id, average_rating, reviewer_count, review_count, updated_at
  )
  select
    p_tutor_user_id,
    round(avg(student_average),2)::numeric(3,2),
    count(*)::integer,
    sum(session_count)::integer,
    now()
  from (
    select
      tr.student_user_id,
      avg(tr.rating)::numeric as student_average,
      count(*)::integer as session_count
    from public.tutor_reviews tr
    where tr.tutor_user_id = p_tutor_user_id
    group by tr.student_user_id
  ) per_student
  having count(*) > 0
  on conflict (tutor_user_id) do update
    set average_rating = excluded.average_rating,
        reviewer_count = excluded.reviewer_count,
        review_count = excluded.review_count,
        updated_at = excluded.updated_at;

  if not exists (
    select 1 from public.tutor_reviews
    where tutor_user_id = p_tutor_user_id
  ) then
    delete from public.tutor_rating_summary
    where tutor_user_id = p_tutor_user_id;
  end if;
end;
$function$;

create or replace function private.sync_tutor_rating_summary_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if tg_op = 'DELETE' then
    perform private.sync_one_tutor_rating_summary(old.tutor_user_id);
    return old;
  elsif tg_op = 'UPDATE' then
    perform private.sync_one_tutor_rating_summary(old.tutor_user_id);
    perform private.sync_one_tutor_rating_summary(new.tutor_user_id);
    return new;
  else
    perform private.sync_one_tutor_rating_summary(new.tutor_user_id);
    return new;
  end if;
end;
$function$;

drop trigger if exists trg_sync_tutor_rating_summary on public.tutor_reviews;
create trigger trg_sync_tutor_rating_summary
after insert or update or delete on public.tutor_reviews
for each row
execute function private.sync_tutor_rating_summary_trigger();

do $$
declare r record;
begin
  for r in select distinct tutor_user_id from public.tutor_reviews loop
    perform private.sync_one_tutor_rating_summary(r.tutor_user_id);
  end loop;
end $$;

create or replace function private.refresh_tutor_commission_promo(
  p_tutor_user_id uuid,
  p_as_of timestamptz default now()
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_started timestamptz;
  v_ends timestamptz;
  v_status text;
  v_unique integer := 0;
  v_score numeric(3,2);
begin
  select
    tp.commission_promo_started_at,
    tp.commission_promo_ends_at,
    tp.commission_promo_status
  into v_started, v_ends, v_status
  from public.tutor_profiles tp
  where tp.user_id = p_tutor_user_id
  for update;

  if not found or v_started is null then
    return;
  end if;

  if v_status in ('qualified','disqualified') then
    return;
  end if;

  if v_ends is not null and p_as_of >= v_ends then
    update public.tutor_profiles
    set commission_promo_status = 'disqualified',
        commission_promo_evaluated_at = coalesce(commission_promo_evaluated_at, p_as_of),
        commission_promo_failure_reason = coalesce(commission_promo_failure_reason, 'promo_period_ended')
    where user_id = p_tutor_user_id;
    return;
  end if;

  -- First month = class start times in days 0-29; allow 3 days for rating submission.
  if p_as_of < v_started + interval '33 days' then
    select count(*), round(avg(student_average), 2)
    into v_unique, v_score
    from (
      select tr.student_user_id, avg(tr.rating)::numeric as student_average
      from public.tutor_reviews tr
      join public.bookings b on b.id = tr.booking_id
      where tr.tutor_user_id = p_tutor_user_id
        and b.start_at >= v_started
        and b.start_at < v_started + interval '30 days'
      group by tr.student_user_id
    ) per_student;

    update public.tutor_profiles
    set commission_promo_status = 'evaluating',
        commission_promo_rating = v_score,
        commission_promo_unique_students = coalesce(v_unique,0)
    where user_id = p_tutor_user_id;
    return;
  end if;

  -- If at least 3 unique students rated during month one, evaluate that period.
  select count(*), round(avg(student_average), 2)
  into v_unique, v_score
  from (
    select tr.student_user_id, avg(tr.rating)::numeric as student_average
    from public.tutor_reviews tr
    join public.bookings b on b.id = tr.booking_id
    where tr.tutor_user_id = p_tutor_user_id
      and b.start_at >= v_started
      and b.start_at < v_started + interval '30 days'
    group by tr.student_user_id
  ) per_student;

  if coalesce(v_unique,0) >= 3 then
    update public.tutor_profiles
    set commission_promo_status = case when v_score >= 4.5 then 'qualified' else 'disqualified' end,
        commission_promo_rating = v_score,
        commission_promo_unique_students = v_unique,
        commission_promo_evaluated_at = p_as_of,
        commission_promo_failure_reason = case when v_score >= 4.5 then null else 'rating_below_4_5' end
    where user_id = p_tutor_user_id;
    return;
  end if;

  -- Less than 3 students in month one: extend evaluation through day 60.
  select count(*), round(avg(student_average), 2)
  into v_unique, v_score
  from (
    select tr.student_user_id, avg(tr.rating)::numeric as student_average
    from public.tutor_reviews tr
    join public.bookings b on b.id = tr.booking_id
    where tr.tutor_user_id = p_tutor_user_id
      and b.start_at >= v_started
      and b.start_at < v_started + interval '60 days'
    group by tr.student_user_id
  ) per_student;

  if coalesce(v_unique,0) >= 3 then
    update public.tutor_profiles
    set commission_promo_status = case when v_score >= 4.5 then 'qualified' else 'disqualified' end,
        commission_promo_rating = v_score,
        commission_promo_unique_students = v_unique,
        commission_promo_evaluated_at = p_as_of,
        commission_promo_failure_reason = case when v_score >= 4.5 then null else 'rating_below_4_5' end
    where user_id = p_tutor_user_id;
    return;
  end if;

  if p_as_of < v_started + interval '63 days' then
    update public.tutor_profiles
    set commission_promo_status = 'extension',
        commission_promo_rating = v_score,
        commission_promo_unique_students = coalesce(v_unique,0)
    where user_id = p_tutor_user_id;
    return;
  end if;

  update public.tutor_profiles
  set commission_promo_status = 'disqualified',
      commission_promo_rating = v_score,
      commission_promo_unique_students = coalesce(v_unique,0),
      commission_promo_evaluated_at = p_as_of,
      commission_promo_failure_reason = 'fewer_than_3_unique_students'
  where user_id = p_tutor_user_id;
end;
$function$;

create or replace function private.start_tutor_commission_promo()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_duration integer;
begin
  if new.status = 'completed'
     and old.status is distinct from new.status then
    select coalesce(fs.promo_duration_days,90)
    into v_duration
    from public.finance_settings fs
    where fs.id = true;

    update public.tutor_profiles
    set commission_promo_started_at = coalesce(commission_promo_started_at, new.start_at),
        commission_promo_ends_at = coalesce(
          commission_promo_ends_at,
          coalesce(commission_promo_started_at, new.start_at) + make_interval(days => coalesce(v_duration,90))
        ),
        commission_promo_status = case
          when commission_promo_started_at is null then 'evaluating'
          else commission_promo_status
        end
    where user_id = new.tutor_user_id
      and commission_promo_started_at is null;
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_start_tutor_commission_promo on public.bookings;
create trigger trg_start_tutor_commission_promo
after update of status on public.bookings
for each row
when (new.status = 'completed' and old.status is distinct from new.status)
execute function private.start_tutor_commission_promo();

with first_classes as (
  select tutor_user_id, min(start_at) as first_completed_at
  from public.bookings
  where status = 'completed'
  group by tutor_user_id
)
update public.tutor_profiles tp
set commission_promo_started_at = fc.first_completed_at,
    commission_promo_ends_at = fc.first_completed_at + make_interval(days => coalesce(fs.promo_duration_days,90)),
    commission_promo_status = 'evaluating'
from first_classes fc
cross join public.finance_settings fs
where fs.id = true
  and tp.user_id = fc.tutor_user_id
  and tp.commission_promo_started_at is null;

create or replace function private.refresh_tutor_promo_after_review()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  perform private.refresh_tutor_commission_promo(new.tutor_user_id, now());
  return new;
end;
$function$;

drop trigger if exists trg_refresh_tutor_promo_after_review on public.tutor_reviews;
create trigger trg_refresh_tutor_promo_after_review
after insert on public.tutor_reviews
for each row
execute function private.refresh_tutor_promo_after_review();

create or replace function private.refresh_all_tutor_commission_promos()
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  r record;
begin
  for r in
    select user_id
    from public.tutor_profiles
    where commission_promo_started_at is not null
      and commission_promo_status not in ('qualified','disqualified')
  loop
    perform private.refresh_tutor_commission_promo(r.user_id, now());
  end loop;
end;
$function$;

create or replace function private.get_tutor_commission_rate(
  p_tutor_user_id uuid,
  p_effective_at timestamptz default now()
)
returns numeric
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_standard numeric;
  v_promo numeric;
  v_started timestamptz;
  v_ends timestamptz;
  v_status text;
begin
  select standard_commission_rate, promo_commission_rate
  into v_standard, v_promo
  from public.finance_settings
  where id = true;

  v_standard := coalesce(v_standard,0.15);
  v_promo := coalesce(v_promo,0.10);

  select commission_promo_started_at, commission_promo_ends_at, commission_promo_status
  into v_started, v_ends, v_status
  from public.tutor_profiles
  where user_id = p_tutor_user_id;

  -- First payment also gets promo rate. The 90-day clock starts after first class completes.
  if v_started is null then
    if exists (
      select 1 from public.bookings
      where tutor_user_id = p_tutor_user_id and status = 'completed'
    ) then
      return v_standard;
    end if;
    return v_promo;
  end if;

  if v_ends is not null and p_effective_at >= v_ends then
    return v_standard;
  end if;

  perform private.refresh_tutor_commission_promo(p_tutor_user_id, p_effective_at);

  select commission_promo_status
  into v_status
  from public.tutor_profiles
  where user_id = p_tutor_user_id;

  if p_effective_at < v_started + interval '30 days'
     or v_status in ('evaluating','extension','qualified') then
    return v_promo;
  end if;

  return v_standard;
end;
$function$;

create or replace function public.finance_calculate_payment_commission()
returns trigger
language plpgsql
set search_path = ''
as $function$
declare
  v_rate numeric(7,6);
begin
  if tg_op = 'UPDATE' and old.status <> 'pending' then
    return new;
  end if;

  v_rate := private.get_tutor_commission_rate(new.tutor_user_id, coalesce(new.created_at,now()));
  v_rate := greatest(0,least(1,coalesce(v_rate,0.15)));

  new.commission_rate := v_rate;
  new.commission_amount := round(new.gross_amount * v_rate,2);
  -- Gateway fee remains a platform cost, consistent with the existing finance ledger.
  new.tutor_net_amount := greatest(0,new.gross_amount-new.commission_amount);

  return new;
end;
$function$;

do $$
declare v_jobid bigint;
begin
  for v_jobid in
    select jobid from cron.job where jobname='temanles-evaluate-tutor-commission-promos'
  loop
    perform cron.unschedule(v_jobid);
  end loop;
end $$;

select cron.schedule(
  'temanles-evaluate-tutor-commission-promos',
  '0 * * * *',
  $job$select private.refresh_all_tutor_commission_promos();$job$
);

revoke all on function private.sync_one_tutor_rating_summary(uuid) from public, anon, authenticated;
revoke all on function private.sync_tutor_rating_summary_trigger() from public, anon, authenticated;
revoke all on function private.refresh_tutor_commission_promo(uuid,timestamptz) from public, anon, authenticated;
revoke all on function private.refresh_all_tutor_commission_promos() from public, anon, authenticated;
revoke all on function private.get_tutor_commission_rate(uuid,timestamptz) from public, anon, authenticated;
revoke all on function private.start_tutor_commission_promo() from public, anon, authenticated;
revoke all on function private.refresh_tutor_promo_after_review() from public, anon, authenticated;
revoke all on function public.finance_calculate_payment_commission() from public, anon, authenticated;
