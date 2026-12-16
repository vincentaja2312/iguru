CREATE TABLE IF NOT EXISTS public.tutor_promotion_settings (
  id boolean PRIMARY KEY DEFAULT true CHECK (id = true),
  bank_name text,
  account_name text,
  account_number text,
  payment_instructions text NOT NULL DEFAULT 'Transfer sesuai detail rekening TemanLes yang ditampilkan di halaman promosi, lalu unggah bukti pembayaran.',
  updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.tutor_promotion_settings (id) VALUES (true) ON CONFLICT (id) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.tutor_promotion_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tutor_user_id uuid NOT NULL REFERENCES public.tutor_profiles(user_id) ON DELETE CASCADE,
  placement_type text NOT NULL CHECK (placement_type IN ('subject_page','homepage')),
  subject_id bigint REFERENCES public.subjects(id) ON DELETE RESTRICT,
  price_amount integer NOT NULL DEFAULT 0,
  duration_days integer NOT NULL DEFAULT 30,
  status text NOT NULL DEFAULT 'awaiting_payment'
    CHECK (status IN ('awaiting_payment','payment_submitted','active','rejected','expired','cancelled')),
  proof_path text,
  transfer_reference text,
  admin_note text,
  starts_at timestamptz,
  ends_at timestamptz,
  paid_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT tutor_promotion_orders_subject_rule_check CHECK (
    (placement_type = 'subject_page' AND subject_id IS NOT NULL)
    OR (placement_type = 'homepage' AND subject_id IS NULL)
  )
);

CREATE INDEX IF NOT EXISTS tutor_promotion_orders_active_idx
  ON public.tutor_promotion_orders (placement_type, subject_id, starts_at DESC, ends_at)
  WHERE status = 'active';
CREATE INDEX IF NOT EXISTS tutor_promotion_orders_tutor_created_idx
  ON public.tutor_promotion_orders (tutor_user_id, created_at DESC);

ALTER TABLE public.tutor_promotion_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tutor_promotion_orders ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Authenticated tutors read promotion payment settings"
  ON public.tutor_promotion_settings FOR SELECT TO authenticated USING (true);
CREATE POLICY "Admins manage promotion payment settings"
  ON public.tutor_promotion_settings FOR ALL TO authenticated
  USING (private.is_temanles_admin()) WITH CHECK (private.is_temanles_admin());

CREATE POLICY "Public can view active tutor promotions"
  ON public.tutor_promotion_orders FOR SELECT TO anon, authenticated
  USING (status = 'active' AND starts_at <= now() AND ends_at > now());
CREATE POLICY "Tutors and admins view promotion orders"
  ON public.tutor_promotion_orders FOR SELECT TO authenticated
  USING (tutor_user_id = (SELECT auth.uid()) OR private.is_temanles_admin());
CREATE POLICY "Verified tutors create promotion orders"
  ON public.tutor_promotion_orders FOR INSERT TO authenticated
  WITH CHECK (
    tutor_user_id = (SELECT auth.uid())
    AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = (SELECT auth.uid()) AND p.account_type = 'tutor')
    AND EXISTS (
      SELECT 1 FROM public.tutor_profiles tp
      WHERE tp.user_id = (SELECT auth.uid())
        AND tp.verification_status = 'approved'
        AND tp.is_published = true
    )
  );
CREATE POLICY "Tutors submit promotion payment proof"
  ON public.tutor_promotion_orders FOR UPDATE TO authenticated
  USING (
    tutor_user_id = (SELECT auth.uid())
    AND status IN ('awaiting_payment','rejected')
  )
  WITH CHECK (tutor_user_id = (SELECT auth.uid()) AND status = 'payment_submitted');
CREATE POLICY "Admins manage tutor promotion orders"
  ON public.tutor_promotion_orders FOR ALL TO authenticated
  USING (private.is_temanles_admin()) WITH CHECK (private.is_temanles_admin());

GRANT SELECT ON public.tutor_promotion_settings TO authenticated;
GRANT ALL ON public.tutor_promotion_settings TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.tutor_promotion_orders TO authenticated;
GRANT SELECT ON public.tutor_promotion_orders TO anon;

CREATE OR REPLACE FUNCTION private.manage_tutor_promotion_order()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, private, pg_temp
AS $$
DECLARE
  v_is_admin boolean := COALESCE(private.is_temanles_admin(), false);
  v_profile_ok boolean;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF auth.uid() IS NULL OR NEW.tutor_user_id <> auth.uid() THEN
      RAISE EXCEPTION 'Akun tutor tidak valid.';
    END IF;
    SELECT EXISTS (
      SELECT 1 FROM public.profiles p
      JOIN public.tutor_profiles tp ON tp.user_id = p.id
      WHERE p.id = NEW.tutor_user_id AND p.account_type = 'tutor'
        AND tp.verification_status = 'approved' AND tp.is_published = true
    ) INTO v_profile_ok;
    IF NOT v_profile_ok THEN
      RAISE EXCEPTION 'Profil tutor harus disetujui dan dipublikasikan sebelum membeli promosi.';
    END IF;
    IF NEW.placement_type = 'subject_page' THEN
      IF NEW.subject_id IS NULL THEN RAISE EXCEPTION 'Pilih mata pelajaran untuk promosi.'; END IF;
      IF NOT EXISTS (
        SELECT 1 FROM public.tutor_subjects ts
        JOIN public.subjects s ON s.id = ts.subject_id
        WHERE ts.tutor_user_id = NEW.tutor_user_id AND ts.subject_id = NEW.subject_id AND s.is_active = true
      ) THEN
        RAISE EXCEPTION 'Tutor hanya dapat mempromosikan mata pelajaran yang terdaftar pada profilnya.';
      END IF;
      NEW.price_amount := 100000;
    ELSIF NEW.placement_type = 'homepage' THEN
      IF NEW.subject_id IS NOT NULL THEN RAISE EXCEPTION 'Promosi homepage tidak memakai mata pelajaran.'; END IF;
      NEW.price_amount := 200000;
    ELSE
      RAISE EXCEPTION 'Jenis promosi tidak valid.';
    END IF;
    NEW.duration_days := 30;
    NEW.status := 'awaiting_payment';
    NEW.proof_path := NULL;
    NEW.transfer_reference := NULL;
    NEW.admin_note := NULL;
    NEW.starts_at := NULL;
    NEW.ends_at := NULL;
    NEW.paid_at := NULL;
    NEW.updated_at := now();
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF v_is_admin THEN
      IF NEW.tutor_user_id IS DISTINCT FROM OLD.tutor_user_id
         OR NEW.placement_type IS DISTINCT FROM OLD.placement_type
         OR NEW.subject_id IS DISTINCT FROM OLD.subject_id
         OR NEW.price_amount IS DISTINCT FROM OLD.price_amount
         OR NEW.duration_days IS DISTINCT FROM OLD.duration_days
         OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Data paket dan pemilik promosi tidak dapat diubah.';
      END IF;
      IF NEW.status = 'active' AND OLD.status <> 'active' THEN
        SELECT (tp.verification_status = 'approved' AND tp.is_published = true)
        INTO v_profile_ok FROM public.tutor_profiles tp WHERE tp.user_id = NEW.tutor_user_id;
        IF NOT COALESCE(v_profile_ok, false) THEN
          RAISE EXCEPTION 'Profil tutor harus tetap disetujui dan dipublikasikan untuk mengaktifkan promosi.';
        END IF;
        UPDATE public.tutor_promotion_orders old_order
        SET status = 'expired', ends_at = now(), updated_at = now()
        WHERE old_order.tutor_user_id = NEW.tutor_user_id
          AND old_order.placement_type = NEW.placement_type
          AND old_order.subject_id IS NOT DISTINCT FROM NEW.subject_id
          AND old_order.id <> NEW.id AND old_order.status = 'active' AND old_order.ends_at > now();
        NEW.starts_at := now();
        NEW.ends_at := now() + make_interval(days => NEW.duration_days);
        NEW.paid_at := now();
      ELSIF NEW.status = 'rejected' THEN
        NEW.starts_at := NULL;
        NEW.ends_at := NULL;
        NEW.paid_at := NULL;
      ELSIF NEW.status IN ('cancelled','expired') AND OLD.status = 'active' THEN
        NEW.ends_at := LEAST(COALESCE(OLD.ends_at, now()), now());
      END IF;
      NEW.updated_at := now();
      RETURN NEW;
    END IF;

    IF auth.uid() IS NULL OR auth.uid() <> OLD.tutor_user_id
       OR OLD.status NOT IN ('awaiting_payment','rejected') THEN
      RAISE EXCEPTION 'Perubahan ini hanya dapat dilakukan admin atau pemilik promosi yang belum mengirim bukti pembayaran.';
    END IF;
    IF NEW.tutor_user_id IS DISTINCT FROM OLD.tutor_user_id
       OR NEW.placement_type IS DISTINCT FROM OLD.placement_type
       OR NEW.subject_id IS DISTINCT FROM OLD.subject_id
       OR NEW.price_amount IS DISTINCT FROM OLD.price_amount
       OR NEW.duration_days IS DISTINCT FROM OLD.duration_days
       OR NEW.admin_note IS DISTINCT FROM OLD.admin_note
       OR NEW.starts_at IS DISTINCT FROM OLD.starts_at
       OR NEW.ends_at IS DISTINCT FROM OLD.ends_at
       OR NEW.paid_at IS DISTINCT FROM OLD.paid_at
       OR NEW.created_at IS DISTINCT FROM OLD.created_at
       OR NEW.status <> 'payment_submitted' THEN
      RAISE EXCEPTION 'Tutor hanya dapat mengirim bukti pembayaran dan nomor referensi transfer.';
    END IF;
    IF NEW.proof_path IS NULL
       OR split_part(NEW.proof_path, '/', 1) <> OLD.tutor_user_id::text
       OR position(OLD.id::text IN NEW.proof_path) = 0 THEN
      RAISE EXCEPTION 'File bukti pembayaran tidak valid.';
    END IF;
    NEW.updated_at := now();
    RETURN NEW;
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_manage_tutor_promotion_order
  BEFORE INSERT OR UPDATE ON public.tutor_promotion_orders
  FOR EACH ROW EXECUTE FUNCTION private.manage_tutor_promotion_order();
REVOKE ALL ON FUNCTION private.manage_tutor_promotion_order() FROM PUBLIC, anon, authenticated;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('tutor-promotion-proofs','tutor-promotion-proofs',false,10485760,
  ARRAY['image/jpeg','image/png','image/webp','application/pdf'])
ON CONFLICT (id) DO UPDATE SET public=false, file_size_limit=10485760,
  allowed_mime_types=ARRAY['image/jpeg','image/png','image/webp','application/pdf'];

CREATE POLICY "Tutors upload own promotion proof"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'tutor-promotion-proofs' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);
CREATE POLICY "Tutors read own promotion proof"
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'tutor-promotion-proofs' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);
CREATE POLICY "Admins read promotion payment proofs"
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'tutor-promotion-proofs' AND private.is_temanles_admin());
CREATE POLICY "Tutors update own promotion proof"
  ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'tutor-promotion-proofs' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text)
  WITH CHECK (bucket_id = 'tutor-promotion-proofs' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);
