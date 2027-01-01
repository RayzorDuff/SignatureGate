-- SignatureGate #61: one product can hold at most one issued release record.
-- Applies to new rows only; existing rows are neither changed nor rejected.
BEGIN;

CREATE OR REPLACE FUNCTION public.sg_guard_single_issued_release() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  IF NEW.status <> 'issued' THEN
    RETURN NEW;
  END IF;
  IF NEW.unit = 'tray' AND NEW.quantity <> 1 THEN
    RAISE EXCEPTION 'A tray is released whole: quantity must be 1';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('signaturegate-release:' || btrim(NEW.mushroomprocess_product_id)));
  IF EXISTS (SELECT 1 FROM public.releases
      WHERE btrim(mushroomprocess_product_id) = btrim(NEW.mushroomprocess_product_id)
        AND status = 'issued') THEN
    RAISE EXCEPTION 'Product % already has an issued release; void it before releasing again',
      btrim(NEW.mushroomprocess_product_id);
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sg_guard_single_issued_release ON public.releases;
CREATE TRIGGER trg_sg_guard_single_issued_release BEFORE INSERT ON public.releases FOR EACH ROW EXECUTE FUNCTION public.sg_guard_single_issued_release();

COMMIT;
