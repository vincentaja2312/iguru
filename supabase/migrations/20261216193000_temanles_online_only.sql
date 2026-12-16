-- TemanLes: enforce online-only tutoring and bookings.
-- Tutor profiles and new booking requests can only select online delivery.

ALTER TABLE public.tutor_profiles
  ALTER COLUMN teaching_modes SET DEFAULT ARRAY['online']::text[];

UPDATE public.tutor_profiles
SET teaching_modes = ARRAY['online']::text[]
WHERE teaching_modes IS DISTINCT FROM ARRAY['online']::text[];

ALTER TABLE public.tutor_profiles
  DROP CONSTRAINT IF EXISTS tutor_profiles_teaching_modes_check;

ALTER TABLE public.tutor_profiles
  DROP CONSTRAINT IF EXISTS tutor_profiles_teaching_modes_online_only_check;

ALTER TABLE public.tutor_profiles
  ADD CONSTRAINT tutor_profiles_teaching_modes_online_only_check
  CHECK (teaching_modes = ARRAY['online']::text[]);

ALTER TABLE public.bookings
  ALTER COLUMN learning_mode SET DEFAULT 'online';

ALTER TABLE public.bookings
  DROP CONSTRAINT IF EXISTS bookings_learning_mode_check;

ALTER TABLE public.bookings
  DROP CONSTRAINT IF EXISTS bookings_check;

ALTER TABLE public.bookings
  DROP CONSTRAINT IF EXISTS bookings_learning_mode_online_only_check;

ALTER TABLE public.bookings
  ADD CONSTRAINT bookings_learning_mode_online_only_check
  CHECK (learning_mode = 'online');
