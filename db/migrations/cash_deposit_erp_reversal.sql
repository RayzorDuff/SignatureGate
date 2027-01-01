-- SignatureGate #18: reversal event and reconciliation for synchronized deposits. Adds objects only.
BEGIN;

-- SignatureGate #18: accounting reversal and reconciliation for confirmed deposits.
-- A reversal is its own stable source event; the confirmed batch and its original sync row never change.
CREATE TABLE IF NOT EXISTS public.cash_deposit_erp_reversals (
  deposit_batch_id uuid PRIMARY KEY REFERENCES public.cash_deposit_erp_sync(deposit_batch_id) ON DELETE RESTRICT,
  source_key text NOT NULL UNIQUE,
  original_source_key text NOT NULL,
  original_erp_doctype text NOT NULL,
  original_erp_name text NOT NULL,
  reason text NOT NULL CHECK (btrim(reason) <> ''),
  requested_by uuid NOT NULL REFERENCES public.people(person_id),
  requested_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','processing','succeeded','failed')),
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  last_attempt_at timestamptz,
  reversed_at timestamptz,
  erp_doctype text,
  erp_name text,
  last_error text,
  last_response jsonb NOT NULL DEFAULT '{}'::jsonb,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT cash_deposit_erp_reversals_success_fields_check CHECK (status <> 'succeeded' OR
    (NULLIF(btrim(erp_doctype),'') IS NOT NULL AND NULLIF(btrim(erp_name),'') IS NOT NULL AND reversed_at IS NOT NULL))
);
REVOKE ALL ON public.cash_deposit_erp_reversals FROM PUBLIC;
COMMENT ON TABLE public.cash_deposit_erp_reversals IS
  'At most one accounting reversal per synchronized deposit. The physical deposit stays confirmed.';

CREATE OR REPLACE FUNCTION public.request_cash_deposit_erp_reversal(p_actor_email text, p_deposit_batch_id uuid, p_reason text)
RETURNS public.cash_deposit_erp_reversals LANGUAGE plpgsql SET search_path = public, pg_temp AS $erp$
DECLARE
  v_actor uuid := public.application_cash_actor_id(p_actor_email);
  v_sync public.cash_deposit_erp_sync%ROWTYPE;
  v_reversal public.cash_deposit_erp_reversals%ROWTYPE;
BEGIN
  IF NULLIF(btrim(p_reason), '') IS NULL THEN RAISE EXCEPTION 'A reversal reason is required.'; END IF;
  SELECT * INTO v_sync FROM public.cash_deposit_erp_sync WHERE deposit_batch_id = p_deposit_batch_id FOR UPDATE;
  IF NOT FOUND OR v_sync.status <> 'succeeded' THEN
    RAISE EXCEPTION 'Only a deposit already synchronized to ERPNext can be reversed.';
  END IF;
  SELECT * INTO v_reversal FROM public.cash_deposit_erp_reversals WHERE deposit_batch_id = p_deposit_batch_id;
  IF FOUND THEN RETURN v_reversal; END IF;  -- A repeated request never creates a second event.
  INSERT INTO public.cash_deposit_erp_reversals
    (deposit_batch_id, source_key, original_source_key, original_erp_doctype, original_erp_name, reason, requested_by)
  VALUES (p_deposit_batch_id, 'signaturegate:deposit_batch_reversal:' || p_deposit_batch_id::text,
    v_sync.source_key, v_sync.erp_doctype, v_sync.erp_name, btrim(p_reason), v_actor)
  RETURNING * INTO v_reversal;
  INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
  VALUES (lower(btrim(p_actor_email)), 'cash_deposit_batch.erp_reversal_requested', 'cash_deposit_batch', p_deposit_batch_id::text,
    jsonb_build_object('actor_person_id', v_actor, 'source_key', v_reversal.source_key,
      'original_erp_name', v_reversal.original_erp_name, 'reason', v_reversal.reason));
  RETURN v_reversal;
END;
$erp$;

CREATE OR REPLACE FUNCTION public.begin_cash_deposit_erp_reversal(p_deposit_batch_id uuid)
RETURNS public.cash_deposit_erp_reversals LANGUAGE plpgsql SET search_path = public, pg_temp AS $erp$
DECLARE v_reversal public.cash_deposit_erp_reversals%ROWTYPE;
BEGIN
  SELECT * INTO v_reversal FROM public.cash_deposit_erp_reversals WHERE deposit_batch_id = p_deposit_batch_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No ERP reversal was requested for cash deposit batch %.', p_deposit_batch_id; END IF;
  IF v_reversal.status = 'succeeded' THEN RETURN v_reversal; END IF;
  UPDATE public.cash_deposit_erp_reversals
  SET status = 'processing', attempt_count = attempt_count + 1, last_attempt_at = now(), last_error = NULL, updated_at = now()
  WHERE deposit_batch_id = p_deposit_batch_id RETURNING * INTO v_reversal;
  INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
  VALUES (public.cash_deposit_actor_email(v_reversal.requested_by), 'cash_deposit_batch.erp_reversal_started', 'cash_deposit_batch',
    p_deposit_batch_id::text, jsonb_build_object('source_key', v_reversal.source_key, 'attempt_count', v_reversal.attempt_count));
  RETURN v_reversal;
END;
$erp$;

CREATE OR REPLACE FUNCTION public.complete_cash_deposit_erp_reversal(p_deposit_batch_id uuid, p_success boolean,
  p_erp_doctype text DEFAULT NULL, p_erp_name text DEFAULT NULL, p_error text DEFAULT NULL, p_response jsonb DEFAULT '{}'::jsonb)
RETURNS public.cash_deposit_erp_reversals LANGUAGE plpgsql SET search_path = public, pg_temp AS $erp$
DECLARE v_reversal public.cash_deposit_erp_reversals%ROWTYPE; v_success boolean := COALESCE(p_success, false);
BEGIN
  SELECT * INTO v_reversal FROM public.cash_deposit_erp_reversals WHERE deposit_batch_id = p_deposit_batch_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No ERP reversal was requested for cash deposit batch %.', p_deposit_batch_id; END IF;
  IF v_reversal.status = 'succeeded' THEN RETURN v_reversal; END IF;  -- A late failure never undoes a success.
  IF v_reversal.status = 'pending' THEN RAISE EXCEPTION 'The ERP reversal has not been started.'; END IF;
  IF v_success AND (NULLIF(btrim(p_erp_doctype), '') IS NULL OR NULLIF(btrim(p_erp_name), '') IS NULL
      OR btrim(p_erp_name) = v_reversal.original_erp_name) THEN
    RAISE EXCEPTION 'A successful reversal requires its own ERP DocType and document name.';
  END IF;
  UPDATE public.cash_deposit_erp_reversals
  SET status = CASE WHEN v_success THEN 'succeeded' ELSE 'failed' END,
    erp_doctype = CASE WHEN v_success THEN btrim(p_erp_doctype) END,
    erp_name = CASE WHEN v_success THEN btrim(p_erp_name) END,
    reversed_at = CASE WHEN v_success THEN now() END,
    last_error = CASE WHEN NOT v_success THEN COALESCE(NULLIF(btrim(p_error), ''), 'RootedOps reversal failed.') END,
    last_response = COALESCE(p_response, '{}'::jsonb), updated_at = now()
  WHERE deposit_batch_id = p_deposit_batch_id RETURNING * INTO v_reversal;
  INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
  VALUES (public.cash_deposit_actor_email(v_reversal.requested_by),
    'cash_deposit_batch.erp_reversal_' || v_reversal.status, 'cash_deposit_batch', p_deposit_batch_id::text,
    jsonb_build_object('source_key', v_reversal.source_key, 'attempt_count', v_reversal.attempt_count,
      'erp_doctype', v_reversal.erp_doctype, 'erp_name', v_reversal.erp_name, 'error', v_reversal.last_error));
  RETURN v_reversal;
END;
$erp$;

CREATE OR REPLACE FUNCTION public.cash_deposit_erp_reconciliation(p_actor_email text, p_stale_after interval DEFAULT '00:15:00'::interval)
RETURNS TABLE(deposit_batch_id uuid, deposit_date date, actual_amount_cents integer, confirmed_at timestamptz, source_key text,
  accounting_state text, needs_attention boolean, attempt_count integer, last_error text, erp_doctype text, erp_name text,
  reversal_erp_doctype text, reversal_erp_name text)
LANGUAGE plpgsql SET search_path = public, pg_temp AS $erp$
#variable_conflict use_column
BEGIN
  PERFORM public.application_require_permission(p_actor_email, 'cash_deposits');
  RETURN QUERY
  SELECT b.deposit_batch_id, b.deposit_date, b.actual_amount_cents, b.confirmed_at,
    'signaturegate:deposit_batch:' || b.deposit_batch_id::text,
    CASE WHEN r.status = 'succeeded' THEN 'reversed' WHEN r.status IS NOT NULL THEN 'reversal_' || r.status
      ELSE COALESCE(s.status, 'not_queued') END,
    CASE COALESCE(r.status, s.status, 'not_queued') WHEN 'succeeded' THEN false
      WHEN 'processing' THEN COALESCE(r.last_attempt_at, s.last_attempt_at) < now() - p_stale_after ELSE true END,
    COALESCE(r.attempt_count, s.attempt_count, 0), COALESCE(r.last_error, s.last_error),
    s.erp_doctype, s.erp_name, r.erp_doctype, r.erp_name
  FROM public.cash_deposit_batches b
  LEFT JOIN public.cash_deposit_erp_sync s ON s.deposit_batch_id = b.deposit_batch_id
  LEFT JOIN public.cash_deposit_erp_reversals r ON r.deposit_batch_id = b.deposit_batch_id
  WHERE b.status = 'confirmed'
  ORDER BY b.confirmed_at, b.deposit_batch_id;
END;
$erp$;
COMMENT ON FUNCTION public.cash_deposit_erp_reconciliation(text, interval) IS
  'Read-only. Every confirmed deposit with its ERP state; needs_attention marks deposits without a settled ERP outcome.';

COMMIT;
