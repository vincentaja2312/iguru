-- Homepage premium promotion includes one selected subject-page placement.
-- Limits: 3 homepage placements and 4 placements per subject page.
-- An unpaid order reserves its slots for 24 hours; submitted proof reserves until admin review.

ALTER TABLE public.tutor_promotion_orders
  ADD COLUMN IF NOT EXISTS bundled_subject_id bigint REFERENCES public.subjects(id) ON DELETE RESTRICT,
  ADD COLUMN IF NOT EXISTS reservation_expires_at timestamptz;

ALTER TABLE public.tutor_promotion_orders
  DROP CONSTRAINT IF EXISTS tutor_promotion_orders_bundle_rule_check;

ALTER TABLE public.tutor_promotion_orders
  ADD CONSTRAINT tutor_promotion_orders_bundle_rule_check CHECK (
    (placement_type = 'subject_page' AND bundled_subject_id IS NULL)
    OR (placement_type = 'homepage' AND bundled_subject_id IS NOT NULL)
  );

CREATE INDEX IF NOT EXISTS tutor_promotion_orders_bundle_active_idx
  ON public.tutor_promotion_orders (bundled_subject_id, starts_at DESC, ends_at)
  WHERE placement_type = 'homepage' AND status = 'active';

CREATE OR REPLACE FUNCTION private.expire_tutor_promotion_reservations()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, private, pg_temp AS $$
DECLARE v_count integer;
BEGIN
  UPDATE public.tutor_promotion_orders
  SET status = 'expired', reservation_expires_at = NULL, updated_at = now()
  WHERE status = 'awaiting_payment'
    AND reservation_expires_at IS NOT NULL
    AND reservation_expires_at <= now();
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION private.expire_tutor_promotion_reservations() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.manage_tutor_promotion_order()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, private, pg_temp AS $$
DECLARE
  v_is_admin boolean := COALESCE(private.is_temanles_admin(), false);
  v_profile_ok boolean;
  v_subject_id bigint;
  v_home_count integer;
  v_subject_count integer;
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
      IF NEW.subject_id IS NULL OR NEW.bundled_subject_id IS NOT NULL THEN
        RAISE EXCEPTION 'Pilih satu mata pelajaran untuk promosi kategori.';
      END IF;
      IF NOT EXISTS (
        SELECT 1 FROM public.tutor_subjects ts
        JOIN public.subjects s ON s.id = ts.subject_id
        WHERE ts.tutor_user_id = NEW.tutor_user_id
          AND ts.subject_id = NEW.subject_id AND s.is_active = true
      ) THEN
        RAISE EXCEPTION 'Tutor hanya dapat mempromosikan mata pelajaran yang terdaftar pada profilnya.';
      END IF;
      v_subject_id := NEW.subject_id;
      NEW.price_amount := 100000;
    ELSIF NEW.placement_type = 'homepage' THEN
      IF NEW.subject_id IS NOT NULL OR NEW.bundled_subject_id IS NULL THEN
        RAISE EXCEPTION 'Paket homepage harus memilih satu halaman mata pelajaran bonus.';
      END IF;
      IF NOT EXISTS (
        SELECT 1 FROM public.tutor_subjects ts
        JOIN public.subjects s ON s.id = ts.subject_id
        WHERE ts.tutor_user_id = NEW.tutor_user_id
          AND ts.subject_id = NEW.bundled_subject_id AND s.is_active = true
      ) THEN
        RAISE EXCEPTION 'Pilih mata pelajaran yang terdaftar pada profil tutor untuk bonus homepage.';
      END IF;
      v_subject_id := NEW.bundled_subject_id;
      NEW.price_amount := 200000;
      PERFORM pg_advisory_xact_lock(hashtextextended('temanles-promo-homepage', 0));
    ELSE
      RAISE EXCEPTION 'Jenis promosi tidak valid.';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('temanles-promo-subject:' || v_subject_id::text, 0));

    IF EXISTS (
      SELECT 1 FROM public.tutor_promotion_orders o
      WHERE o.tutor_user_id = NEW.tutor_user_id
        AND ((o.placement_type = 'subject_page' AND o.subject_id = v_subject_id)
          OR (o.placement_type = 'homepage' AND o.bundled_subject_id = v_subject_id))
        AND ((o.status IN ('awaiting_payment','payment_submitted')
              AND (o.status = 'payment_submitted' OR o.reservation_expires_at > now()))
          OR (o.status = 'active' AND o.ends_at > now()))
    ) THEN
      RAISE EXCEPTION 'Tutor sudah memiliki promosi aktif atau pesanan berjalan untuk halaman mata pelajaran tersebut.';
    END IF;

    SELECT count(*) INTO v_subject_count
    FROM public.tutor_promotion_orders o
    WHERE ((o.placement_type = 'subject_page' AND o.subject_id = v_subject_id)
        OR (o.placement_type = 'homepage' AND o.bundled_subject_id = v_subject_id))
      AND ((o.status IN ('awaiting_payment','payment_submitted')
            AND (o.status = 'payment_submitted' OR o.reservation_expires_at > now()))
        OR (o.status = 'active' AND o.ends_at > now()));
    IF v_subject_count >= 4 THEN
      RAISE EXCEPTION 'Slot promosi untuk mata pelajaran ini sudah penuh (maksimal 4 guru).';
    END IF;

    IF NEW.placement_type = 'homepage' THEN
      SELECT count(*) INTO v_home_count
      FROM public.tutor_promotion_orders o
      WHERE o.placement_type = 'homepage'
        AND ((o.status IN ('awaiting_payment','payment_submitted')
              AND (o.status = 'payment_submitted' OR o.reservation_expires_at > now()))
          OR (o.status = 'active' AND o.ends_at > now()));
      IF v_home_count >= 3 THEN
        RAISE EXCEPTION 'Slot homepage sudah penuh (maksimal 3 guru).';
      END IF;
    END IF;

    NEW.duration_days := 30;
    NEW.status := 'awaiting_payment';
    NEW.proof_path := NULL;
    NEW.transfer_reference := NULL;
    NEW.admin_note := NULL;
    NEW.starts_at := NULL;
    NEW.ends_at := NULL;
    NEW.paid_at := NULL;
    NEW.reservation_expires_at := now() + interval '24 hours';
    NEW.updated_at := now();
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF v_is_admin THEN
      IF NEW.tutor_user_id IS DISTINCT FROM OLD.tutor_user_id
         OR NEW.placement_type IS DISTINCT FROM OLD.placement_type
         OR NEW.subject_id IS DISTINCT FROM OLD.subject_id
         OR NEW.bundled_subject_id IS DISTINCT FROM OLD.bundled_subject_id
         OR NEW.price_amount IS DISTINCT FROM OLD.price_amount
         OR NEW.duration_days IS DISTINCT FROM OLD.duration_days
         OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Data paket, mata pelajaran bonus, dan pemilik promosi tidak dapat diubah.';
      END IF;

      IF NEW.status = 'active' AND OLD.status <> 'active' THEN
        IF OLD.status <> 'payment_submitted' THEN
          RAISE EXCEPTION 'Admin hanya dapat mengaktifkan promosi setelah tutor mengirim bukti pembayaran.';
        END IF;
        SELECT (tp.verification_status = 'approved' AND tp.is_published = true)
        INTO v_profile_ok FROM public.tutor_profiles tp WHERE tp.user_id = NEW.tutor_user_id;
        IF NOT COALESCE(v_profile_ok, false) THEN
          RAISE EXCEPTION 'Profil tutor harus tetap disetujui dan dipublikasikan untuk mengaktifkan promosi.';
        END IF;

        PERFORM pg_advisory_xact_lock(hashtextextended('temanles-promo-homepage', 0));
        v_subject_id := CASE WHEN NEW.placement_type = 'homepage' THEN NEW.bundled_subject_id ELSE NEW.subject_id END;
        PERFORM pg_advisory_xact_lock(hashtextextended('temanles-promo-subject:' || v_subject_id::text, 0));

        UPDATE public.tutor_promotion_orders old_order
        SET status = 'expired', ends_at = now(), reservation_expires_at = NULL, updated_at = now()
        WHERE old_order.tutor_user_id = NEW.tutor_user_id
          AND old_order.placement_type = NEW.placement_type
          AND (NEW.placement_type = 'homepage' OR old_order.subject_id IS NOT DISTINCT FROM NEW.subject_id)
          AND old_order.id <> NEW.id AND old_order.status = 'active' AND old_order.ends_at > now();

        NEW.starts_at := now();
        NEW.ends_at := now() + make_interval(days => NEW.duration_days);
        NEW.paid_at := now();
        NEW.reservation_expires_at := NULL;
        NEW.admin_note := COALESCE(NEW.admin_note, '');
      ELSIF NEW.status = 'rejected' THEN
        NEW.starts_at := NULL; NEW.ends_at := NULL; NEW.paid_at := NULL;
        NEW.reservation_expires_at := NULL;
      ELSIF NEW.status IN ('cancelled','expired') THEN
        NEW.reservation_expires_at := NULL;
        IF OLD.status = 'active' THEN
          NEW.ends_at := LEAST(COALESCE(OLD.ends_at, now()), now());
        END IF;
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
       OR NEW.bundled_subject_id IS DISTINCT FROM OLD.bundled_subject_id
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
    IF OLD.status = 'awaiting_payment'
       AND OLD.reservation_expires_at IS NOT NULL
       AND OLD.reservation_expires_at <= now() THEN
      RAISE EXCEPTION 'Waktu pembayaran untuk pesanan ini sudah habis. Buat pesanan promosi baru.';
    END IF;
    IF OLD.status = 'rejected' THEN
      v_subject_id := CASE WHEN OLD.placement_type = 'homepage' THEN OLD.bundled_subject_id ELSE OLD.subject_id END;
      IF OLD.placement_type = 'homepage' THEN
        PERFORM pg_advisory_xact_lock(hashtextextended('temanles-promo-homepage', 0));
      END IF;
      PERFORM pg_advisory_xact_lock(hashtextextended('temanles-promo-subject:' || v_subject_id::text, 0));
      SELECT count(*) INTO v_subject_count
      FROM public.tutor_promotion_orders o
      WHERE ((o.placement_type = 'subject_page' AND o.subject_id = v_subject_id)
          OR (o.placement_type = 'homepage' AND o.bundled_subject_id = v_subject_id))
        AND ((o.status IN ('awaiting_payment','payment_submitted')
              AND (o.status = 'payment_submitted' OR o.reservation_expires_at > now()))
          OR (o.status = 'active' AND o.ends_at > now()));
      IF v_subject_count >= 4 THEN
        RAISE EXCEPTION 'Slot promosi untuk mata pelajaran ini sudah penuh. Hubungi admin untuk bantuan.';
      END IF;
      IF OLD.placement_type = 'homepage' THEN
        SELECT count(*) INTO v_home_count
        FROM public.tutor_promotion_orders o
        WHERE o.placement_type = 'homepage'
          AND ((o.status IN ('awaiting_payment','payment_submitted')
                AND (o.status = 'payment_submitted' OR o.reservation_expires_at > now()))
            OR (o.status = 'active' AND o.ends_at > now()));
        IF v_home_count >= 3 THEN
          RAISE EXCEPTION 'Slot homepage sudah penuh. Hubungi admin untuk bantuan.';
        END IF;
      END IF;
    END IF;
    NEW.reservation_expires_at := NULL;
    NEW.updated_at := now();
    RETURN NEW;
  END IF;
  RETURN NEW;
END;
$$;

DO $$
DECLARE v_job_id bigint;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    SELECT jobid INTO v_job_id FROM cron.job WHERE jobname = 'temanles-expire-promotion-reservations';
    IF v_job_id IS NOT NULL THEN PERFORM cron.unschedule(v_job_id); END IF;
    PERFORM cron.schedule(
      'temanles-expire-promotion-reservations',
      '*/10 * * * *',
      'SELECT private.expire_tutor_promotion_reservations();'
    );
  END IF;
END $$;
