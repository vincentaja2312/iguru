-- TemanLes: configurable new-student introductory discount settings and usage ledger.
ALTER TABLE public.finance_settings
  ADD COLUMN IF NOT EXISTS student_intro_promo_active boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS student_intro_promo_rate numeric(7,6) NOT NULL DEFAULT 0.05,
  ADD COLUMN IF NOT EXISTS student_intro_promo_max_discount numeric(14,2),
  ADD COLUMN IF NOT EXISTS student_intro_promo_hours numeric(5,2) NOT NULL DEFAULT 4;

ALTER TABLE public.finance_settings
  DROP CONSTRAINT IF EXISTS finance_settings_student_intro_promo_rate_check,
  ADD CONSTRAINT finance_settings_student_intro_promo_rate_check
    CHECK (student_intro_promo_rate >= 0 AND student_intro_promo_rate <= 0.10),
  DROP CONSTRAINT IF EXISTS finance_settings_student_intro_promo_hours_check,
  ADD CONSTRAINT finance_settings_student_intro_promo_hours_check
    CHECK (student_intro_promo_hours = 4),
  DROP CONSTRAINT IF EXISTS finance_settings_student_intro_promo_max_discount_check,
  ADD CONSTRAINT finance_settings_student_intro_promo_max_discount_check
    CHECK (student_intro_promo_max_discount IS NULL OR student_intro_promo_max_discount >= 0);

CREATE TABLE IF NOT EXISTS public.student_intro_promo_usage (
  student_user_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  used_minutes integer NOT NULL DEFAULT 0 CHECK (used_minutes >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.student_intro_promo_usage ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Students read own intro promo usage" ON public.student_intro_promo_usage;
CREATE POLICY "Students read own intro promo usage"
  ON public.student_intro_promo_usage FOR SELECT TO authenticated
  USING (student_user_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS "Admins read intro promo usage" ON public.student_intro_promo_usage;
CREATE POLICY "Admins read intro promo usage"
  ON public.student_intro_promo_usage FOR SELECT TO authenticated
  USING ((SELECT private.is_temanles_admin()));

REVOKE ALL ON public.student_intro_promo_usage FROM anon, authenticated;
GRANT SELECT ON public.student_intro_promo_usage TO authenticated;

COMMENT ON COLUMN public.finance_settings.student_intro_promo_active IS 'Master switch for new-student introductory promo; checkout integration must enforce it.';
COMMENT ON COLUMN public.finance_settings.student_intro_promo_rate IS 'Configured introductory discount rate, limited to 10 percent so it cannot exceed the new-tutor platform commission ceiling.';
COMMENT ON COLUMN public.finance_settings.student_intro_promo_hours IS 'Cumulative introductory promo allowance; fixed at 4 hours (240 minutes).';
COMMENT ON TABLE public.student_intro_promo_usage IS 'Cumulative paid lesson minutes already redeemed by each student under the introductory promo.';
