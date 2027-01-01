--
-- PostgreSQL database dump
--

\restrict NHLVQVgbba0D5IcC8UQcS0GHuAZy5P0xtUsr5yQME14holwVZ63lXkr4ez9d3Ys

-- Dumped from database version 16.13 (Debian 16.13-1.pgdg13+1)
-- Dumped by pg_dump version 16.13 (Debian 16.13-1.pgdg13+1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: uuid-ossp; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA public;


--
-- Name: EXTENSION "uuid-ossp"; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION "uuid-ossp" IS 'generate universally unique identifiers (UUIDs)';


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: cash_deposit_batch_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cash_deposit_batch_items (
    deposit_batch_item_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    deposit_batch_id uuid NOT NULL,
    donation_id uuid NOT NULL,
    amount_cents integer NOT NULL,
    CONSTRAINT cash_deposit_batch_items_amount_check CHECK ((amount_cents > 0))
);


--
-- Name: TABLE cash_deposit_batch_items; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.cash_deposit_batch_items IS 'Verified cash donations included in a deposit batch. Each donation may belong to at most one non-cancelled batch.';


--
-- Name: add_cash_deposit_item(uuid, uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.add_cash_deposit_item(p_deposit_batch_id uuid, p_donation_id uuid, p_actor_id uuid) RETURNS public.cash_deposit_batch_items
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_donation public.donations%ROWTYPE;
  v_item public.cash_deposit_batch_items%ROWTYPE;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not draft.',
      p_deposit_batch_id, v_batch.status;
  END IF;

  IF p_actor_id IS NULL OR p_actor_id <> v_batch.preparer_id THEN
    RAISE EXCEPTION
      'Only the deposit preparer may modify a draft cash deposit batch.';
  END IF;

  PERFORM public.assert_cash_deposit_preparer(p_actor_id);

  SELECT *
  INTO v_donation
  FROM public.donations
  WHERE donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % was not found.', p_donation_id;
  END IF;

  IF v_donation.provider <> 'cash' THEN
    RAISE EXCEPTION
      'Donation % is not a cash donation.',
      p_donation_id;
  END IF;

  IF v_donation.status <> 'verified' THEN
    RAISE EXCEPTION
      'Donation % is %, not verified.',
      p_donation_id, v_donation.status;
  END IF;

  IF v_donation.donor_kind NOT IN ('identified', 'anonymous') THEN
    RAISE EXCEPTION
      'Donation % has donor identity %, which is not deposit eligible.',
      p_donation_id, v_donation.donor_kind;
  END IF;

  IF v_donation.amount_cents IS NULL OR v_donation.amount_cents <= 0 THEN
    RAISE EXCEPTION
      'Donation % does not have a positive amount.',
      p_donation_id;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.cash_deposit_batch_items i
    JOIN public.cash_deposit_batches b
      ON b.deposit_batch_id = i.deposit_batch_id
    WHERE i.donation_id = p_donation_id
      AND b.status <> 'cancelled'
  ) THEN
    RAISE EXCEPTION
      'Donation % is already assigned to a non-cancelled deposit batch.',
      p_donation_id;
  END IF;

  INSERT INTO public.cash_deposit_batch_items (
    deposit_batch_id,
    donation_id,
    amount_cents
  )
  VALUES (
    p_deposit_batch_id,
    p_donation_id,
    v_donation.amount_cents
  )
  RETURNING * INTO v_item;

  UPDATE public.cash_deposit_batches b
  SET expected_amount_cents = (
    SELECT COALESCE(sum(i.amount_cents), 0)
    FROM public.cash_deposit_batch_items i
    WHERE i.deposit_batch_id = b.deposit_batch_id
  )
  WHERE b.deposit_batch_id = p_deposit_batch_id;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.item_added',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'donation_id', p_donation_id,
      'deposit_batch_item_id', v_item.deposit_batch_item_id,
      'amount_cents', v_item.amount_cents
    )
  );

  RETURN v_item;
END;
$$;


--
-- Name: add_donation_payload_to_contributor(uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.add_donation_payload_to_contributor(p_contributor_id uuid, p_donation_id uuid, p_source text DEFAULT 'givebutter_review'::text) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_payload jsonb := COALESCE(public.donation_provider_payload(p_donation_id), '{}'::jsonb);
  v_email text;
  v_phone text;
  v_address jsonb;
  v_address_1 text;
  v_address_2 text;
  v_postal_code text;
  v_country text;
  v_provider text;
  v_provider_identity text;
BEGIN
  SELECT d.provider INTO v_provider
  FROM public.donations d
  WHERE d.donation_id = p_donation_id;

  v_email := NULLIF(lower(btrim(COALESCE(
    v_payload->>'email',
    v_payload #>> '{donor,email}',
    v_payload #>> '{supporter,email}',
    v_payload #>> '{payer,email}',
    v_payload #>> '{customer,email}'
  ))), '');

  v_phone := NULLIF(btrim(COALESCE(
    v_payload->>'phone',
    v_payload #>> '{donor,phone}',
    v_payload #>> '{supporter,phone}',
    v_payload #>> '{payer,phone}',
    v_payload #>> '{customer,phone}'
  )), '');

  v_provider_identity := NULLIF(btrim(COALESCE(
    v_payload->>'contact_id',
    v_payload #>> '{donor,id}',
    v_payload #>> '{supporter,id}',
    v_payload #>> '{customer,id}'
  )), '');

  IF v_email IS NOT NULL THEN
    INSERT INTO public.contributor_emails (
      contributor_id, email, is_primary, source, notes
    )
    VALUES (
      p_contributor_id, v_email, true, p_source,
      'Added from donation ' || p_donation_id::text
    )
    ON CONFLICT (contributor_id, email_normalized)
    WHERE status = 'active'
      AND email_normalized IS NOT NULL
      AND email_normalized <> ''
    DO NOTHING;
  END IF;

  IF NULLIF(public.normalize_us_phone(v_phone), '') IS NOT NULL THEN
    INSERT INTO public.contributor_phones (
      contributor_id, phone, is_primary, source, notes
    )
    VALUES (
      p_contributor_id, v_phone, true, p_source,
      'Added from donation ' || p_donation_id::text
    )
    ON CONFLICT (contributor_id, phone_normalized)
    WHERE status = 'active'
      AND phone_normalized IS NOT NULL
      AND phone_normalized <> ''
    DO NOTHING;
  END IF;

  v_address := COALESCE(v_payload->'address', '{}'::jsonb);
  v_address_1 := NULLIF(btrim(COALESCE(
    v_address->>'address_1', v_address->>'line1',
    v_address->>'street', v_address->>'street_address'
  )), '');
  v_address_2 := COALESCE(v_address->>'address_2', v_address->>'line2', v_address->>'suite');
  v_postal_code := COALESCE(v_address->>'zipcode', v_address->>'postal_code', v_address->>'zip');
  v_country := COALESCE(NULLIF(v_address->>'country', ''), 'USA');

  -- Preserve incomplete Givebutter addresses in the donation payload. Without
  -- a physical address key, replay cannot safely identify a matching row.
  IF v_address_1 IS NOT NULL AND (
    v_provider IS DISTINCT FROM 'givebutter'
    OR public.member_address_identity_key(v_address_1, v_address_2, v_postal_code, v_country) IS NOT NULL
  ) THEN
    IF v_provider = 'givebutter' THEN
      -- Concurrent reviews for the same Contributor must see prior writes.
      PERFORM 1 FROM public.contributors
      WHERE contributor_id = p_contributor_id FOR NO KEY UPDATE;
    END IF;
    PERFORM public.upsert_contributor_address(
      p_contributor_id => p_contributor_id,
      p_address_1 => v_address_1,
      p_address_type => 'mailing',
      p_address_2 => v_address_2,
      p_city => v_address->>'city',
      p_state => COALESCE(v_address->>'state', v_address->>'province'),
      p_postal_code => v_postal_code,
      p_country => v_country,
      p_is_primary => true,
      p_source => p_source,
      p_notes => 'Added from donation ' || p_donation_id::text
    );
  END IF;

  PERFORM public.add_provider_identity_to_contributor(
    p_contributor_id,
    v_provider,
    v_provider_identity,
    p_source,
    jsonb_build_object('donation_id', p_donation_id)
  );
END;
$$;


--
-- Name: add_provider_identity_to_contributor(uuid, text, text, text, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.add_provider_identity_to_contributor(p_contributor_id uuid, p_provider text, p_provider_identity text, p_source text DEFAULT NULL::text, p_metadata jsonb DEFAULT '{}'::jsonb) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  IF NULLIF(btrim(p_provider_identity), '') IS NULL THEN
    RETURN;
  END IF;

  INSERT INTO public.contributor_external_identities (
    contributor_id,
    provider,
    provider_identity,
    source,
    metadata
  )
  VALUES (
    p_contributor_id,
    lower(btrim(p_provider)),
    btrim(p_provider_identity),
    NULLIF(btrim(p_source), ''),
    COALESCE(p_metadata, '{}'::jsonb)
  )
  ON CONFLICT (lower(btrim(provider)), btrim(provider_identity))
  WHERE status = 'active'
  DO UPDATE SET
    metadata = public.contributor_external_identities.metadata || EXCLUDED.metadata,
    source = COALESCE(EXCLUDED.source, public.contributor_external_identities.source);

  IF EXISTS (
    SELECT 1
    FROM public.contributor_external_identities cei
    WHERE lower(btrim(cei.provider)) = lower(btrim(p_provider))
      AND btrim(cei.provider_identity) = btrim(p_provider_identity)
      AND cei.status = 'active'
      AND cei.contributor_id <> p_contributor_id
  ) THEN
    RAISE EXCEPTION 'Provider identity already belongs to another contributor.';
  END IF;
END;
$$;


--
-- Name: assert_cash_deposit_preparer(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.can_view_donation_financials(p_member_id uuid) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.members m
    WHERE m.member_id = p_member_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
      AND m.is_donations_reviewer IS TRUE
  );
$$;


COMMENT ON FUNCTION public.can_view_donation_financials(uuid) IS
    'Returns true only for an active facilitator who is also a donations reviewer and may view organization-wide donation financial information.';


CREATE FUNCTION public.assert_donation_financial_viewer(p_member_id uuid) RETURNS void
    LANGUAGE plpgsql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  IF NOT public.can_view_donation_financials(p_member_id) THEN
    RAISE EXCEPTION
      'An active donations reviewer is required to view donation financial information.';
  END IF;
END;
$$;


COMMENT ON FUNCTION public.assert_donation_financial_viewer(uuid) IS
    'Raises unless the actor is an active donations reviewer authorized to view organization-wide donation financial information.';


CREATE FUNCTION public.assert_cash_deposit_preparer(p_member_id uuid) RETURNS void
    LANGUAGE plpgsql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  IF p_member_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.members m
    WHERE m.member_id = p_member_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
  ) THEN
    RAISE EXCEPTION 'An active facilitator is required as cash-deposit preparer.';
  END IF;
END;
$$;


--
-- Name: assert_cash_deposit_verifier(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assert_cash_deposit_verifier(p_member_id uuid) RETURNS void
    LANGUAGE plpgsql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  IF p_member_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.members m
    WHERE m.member_id = p_member_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
      AND m.is_donations_reviewer IS TRUE
  ) THEN
    RAISE EXCEPTION
      'An active donations reviewer is required as cash-deposit verifier.';
  END IF;
END;
$$;


--
-- Name: cash_deposit_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cash_deposit_batches (
    deposit_batch_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    deposit_date date,
    deposit_slip_number text,
    preparer_id uuid NOT NULL,
    verifier_id uuid,
    expected_amount_cents integer DEFAULT 0 NOT NULL,
    actual_amount_cents integer,
    confirmed_at timestamp with time zone,
    cancelled_at timestamp with time zone,
    cancelled_by uuid,
    notes text,
    CONSTRAINT cash_deposit_batches_actual_amount_check CHECK (((actual_amount_cents IS NULL) OR (actual_amount_cents >= 0))),
    CONSTRAINT cash_deposit_batches_actual_equals_expected_check CHECK (((status <> 'confirmed'::text) OR (actual_amount_cents = expected_amount_cents))),
    CONSTRAINT cash_deposit_batches_cancelled_fields_check CHECK ((((status = 'cancelled'::text) AND (cancelled_at IS NOT NULL) AND (cancelled_by IS NOT NULL)) OR (status <> 'cancelled'::text))),
    CONSTRAINT cash_deposit_batches_confirmed_fields_check CHECK ((((status = 'confirmed'::text) AND (deposit_date IS NOT NULL) AND (NULLIF(btrim(deposit_slip_number), ''::text) IS NOT NULL) AND (verifier_id IS NOT NULL) AND (actual_amount_cents IS NOT NULL) AND (confirmed_at IS NOT NULL)) OR (status <> 'confirmed'::text))),
    CONSTRAINT cash_deposit_batches_expected_amount_check CHECK ((expected_amount_cents >= 0)),
    CONSTRAINT cash_deposit_batches_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'confirmed'::text, 'cancelled'::text])))
);


--
-- Name: TABLE cash_deposit_batches; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.cash_deposit_batches IS 'Operational physical cash-deposit batches. Confirmed batches are immutable; ERPNext synchronization is Issue #18.';


--
-- Name: cancel_cash_deposit_batch(uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cancel_cash_deposit_batch(p_deposit_batch_id uuid, p_actor_id uuid, p_reason text DEFAULT NULL::text) RETURNS public.cash_deposit_batches
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_donation_ids jsonb;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Only draft cash deposit batches may be cancelled.';
  END IF;

  IF p_actor_id IS NULL OR p_actor_id <> v_batch.preparer_id THEN
    RAISE EXCEPTION
      'Only the deposit preparer may cancel a draft cash deposit batch.';
  END IF;

  SELECT COALESCE(
    jsonb_agg(i.donation_id ORDER BY i.donation_id),
    '[]'::jsonb
  )
  INTO v_donation_ids
  FROM public.cash_deposit_batch_items i
  WHERE i.deposit_batch_id = p_deposit_batch_id;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.cancelled',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'donation_ids_released', v_donation_ids,
      'reason', NULLIF(btrim(p_reason), '')
    )
  );

  DELETE FROM public.cash_deposit_batch_items
  WHERE deposit_batch_id = p_deposit_batch_id;

  UPDATE public.cash_deposit_batches
  SET
    status = 'cancelled',
    cancelled_at = now(),
    cancelled_by = p_actor_id,
    expected_amount_cents = 0
  WHERE deposit_batch_id = p_deposit_batch_id
  RETURNING * INTO v_batch;

  RETURN v_batch;
END;
$$;


--
-- Name: cash_deposit_actor_email(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cash_deposit_actor_email(p_member_id uuid) RETURNS text
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
  SELECT COALESCE(NULLIF(lower(btrim(m.email)), ''), p_member_id::text)
  FROM public.members m
  WHERE m.member_id = p_member_id;
$$;


--
-- Name: cash_on_hand_donations(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cash_on_hand_donations() RETURNS TABLE(donation_id uuid, donated_at timestamp with time zone, amount_cents integer, currency text, donor_kind text, member_id uuid, contributor_id uuid, notes text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
  SELECT
    d.donation_id,
    d.donated_at,
    d.amount_cents,
    d.currency,
    d.donor_kind,
    d.member_id,
    d.contributor_id,
    d.notes
  FROM public.donations d
  WHERE d.provider = 'cash'
    AND d.status = 'verified'
    AND d.donor_kind IN ('identified', 'anonymous')
    AND d.amount_cents IS NOT NULL
    AND d.amount_cents > 0
    AND NOT EXISTS (
      SELECT 1
      FROM public.cash_deposit_batch_items i
      JOIN public.cash_deposit_batches b
        ON b.deposit_batch_id = i.deposit_batch_id
      WHERE i.donation_id = d.donation_id
        AND b.status <> 'cancelled'
    )
  ORDER BY d.donated_at NULLS LAST, d.created_at, d.donation_id;
$$;


--
-- Name: FUNCTION cash_on_hand_donations(); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.cash_on_hand_donations() IS 'Returns verified cash donations that have not been assigned to a confirmed or active draft deposit batch.';


--
-- Name: cash_on_hand_total_cents(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cash_on_hand_total_cents() RETURNS bigint
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
  SELECT COALESCE(sum(amount_cents), 0)::bigint
  FROM public.cash_on_hand_donations();
$$;


--
-- Name: FUNCTION cash_on_hand_total_cents(); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.cash_on_hand_total_cents() IS 'Returns the total verified cash currently held outside confirmed or active draft deposit batches.';


--
-- Name: check_linked_person_identity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.check_linked_person_identity() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.contributor_member_links cml
    JOIN public.members m ON m.member_id = cml.member_id
    JOIN public.contributors c ON c.contributor_id = cml.contributor_id
    WHERE cml.status = 'active' AND m.person_id <> c.person_id
  ) THEN
    RAISE EXCEPTION 'An active contributor/member link crosses two people.';
  END IF;
  RETURN NULL;
END $$;


--
-- Name: confirm_cash_deposit_batch(uuid, uuid, integer, date, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.confirm_cash_deposit_batch(p_deposit_batch_id uuid, p_verifier_id uuid, p_actual_amount_cents integer, p_deposit_date date DEFAULT NULL::date, p_deposit_slip_number text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS public.cash_deposit_batches
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_expected_amount integer;
  v_item_count integer;
  v_invalid_count integer;
BEGIN
  PERFORM public.assert_cash_deposit_verifier(p_verifier_id);

  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not draft.',
      p_deposit_batch_id, v_batch.status;
  END IF;

  SELECT
    count(*),
    COALESCE(sum(i.amount_cents), 0)
  INTO v_item_count, v_expected_amount
  FROM public.cash_deposit_batch_items i
  WHERE i.deposit_batch_id = p_deposit_batch_id;

  IF v_item_count = 0 THEN
    RAISE EXCEPTION 'A cash deposit batch must contain at least one donation.';
  END IF;

  SELECT count(*)
  INTO v_invalid_count
  FROM public.cash_deposit_batch_items i
  JOIN public.donations d ON d.donation_id = i.donation_id
  WHERE i.deposit_batch_id = p_deposit_batch_id
    AND (
      d.provider <> 'cash'
      OR d.status <> 'verified'
      OR d.donor_kind NOT IN ('identified', 'anonymous')
      OR d.amount_cents IS NULL
      OR d.amount_cents <= 0
      OR d.amount_cents <> i.amount_cents
    );

  IF v_invalid_count > 0 THEN
    RAISE EXCEPTION
      'Cash deposit batch % contains % donation(s) that are no longer deposit eligible or whose amount changed.',
      p_deposit_batch_id, v_invalid_count;
  END IF;

  IF p_actual_amount_cents IS NULL OR p_actual_amount_cents <= 0 THEN
    RAISE EXCEPTION 'Actual deposited amount must be positive.';
  END IF;

  IF p_actual_amount_cents <> v_expected_amount THEN
    RAISE EXCEPTION
      'Actual deposited amount % does not equal expected deposit amount %.',
      p_actual_amount_cents, v_expected_amount;
  END IF;

  IF NULLIF(btrim(COALESCE(p_deposit_slip_number, v_batch.deposit_slip_number)), '') IS NULL THEN
    RAISE EXCEPTION 'A deposit slip number is required to confirm a cash deposit.';
  END IF;

  UPDATE public.cash_deposit_batches
  SET
    status = 'confirmed',
    deposit_date = COALESCE(p_deposit_date, deposit_date, CURRENT_DATE),
    deposit_slip_number = NULLIF(
      btrim(COALESCE(p_deposit_slip_number, deposit_slip_number)), ''
    ),
    verifier_id = p_verifier_id,
    expected_amount_cents = v_expected_amount,
    actual_amount_cents = p_actual_amount_cents,
    confirmed_at = now(),
    notes = COALESCE(NULLIF(btrim(p_notes), ''), notes)
  WHERE deposit_batch_id = p_deposit_batch_id
  RETURNING * INTO v_batch;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_verifier_id),
    'cash_deposit_batch.confirmed',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'preparer_id', v_batch.preparer_id,
      'verifier_id', p_verifier_id,
      'deposit_date', v_batch.deposit_date,
      'deposit_slip_number', v_batch.deposit_slip_number,
      'item_count', v_item_count,
      'expected_amount_cents', v_expected_amount,
      'actual_amount_cents', p_actual_amount_cents,
      'donation_ids', (
        SELECT COALESCE(
          jsonb_agg(i.donation_id ORDER BY i.donation_id),
          '[]'::jsonb
        )
        FROM public.cash_deposit_batch_items i
        WHERE i.deposit_batch_id = p_deposit_batch_id
      )
    )
  );

  RETURN v_batch;
END;
$$;


--
-- Name: create_cash_deposit_batch(uuid, date, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_cash_deposit_batch(p_preparer_id uuid, p_deposit_date date DEFAULT CURRENT_DATE, p_deposit_slip_number text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS public.cash_deposit_batches
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
BEGIN
  PERFORM public.assert_cash_deposit_preparer(p_preparer_id);

  INSERT INTO public.cash_deposit_batches (
    preparer_id,
    deposit_date,
    deposit_slip_number,
    notes
  )
  VALUES (
    p_preparer_id,
    p_deposit_date,
    NULLIF(btrim(p_deposit_slip_number), ''),
    NULLIF(btrim(p_notes), '')
  )
  RETURNING * INTO v_batch;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_preparer_id),
    'cash_deposit_batch.created',
    'cash_deposit_batch',
    v_batch.deposit_batch_id::text,
    jsonb_build_object(
      'preparer_id', p_preparer_id,
      'deposit_date', v_batch.deposit_date,
      'deposit_slip_number', v_batch.deposit_slip_number
    )
  );

  RETURN v_batch;
END;
$$;


--
-- Name: contributors; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contributors (
    contributor_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    contributor_type text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    source text,
    notes text,
    merged_into_contributor_id uuid,
    archived_at timestamp with time zone,
    archived_by uuid,
    archive_reason text,
    person_id uuid,
    organization_id uuid,
    CONSTRAINT contributors_merge_check CHECK ((((status = 'merged'::text) AND (merged_into_contributor_id IS NOT NULL)) OR ((status <> 'merged'::text) AND (merged_into_contributor_id IS NULL)))),
    CONSTRAINT contributors_not_self_merged_check CHECK (((merged_into_contributor_id IS NULL) OR (merged_into_contributor_id <> contributor_id))),
    CONSTRAINT contributors_party_identity_check CHECK ((((contributor_type = 'individual'::text) AND (person_id IS NOT NULL) AND (organization_id IS NULL)) OR ((contributor_type = 'organization'::text) AND (organization_id IS NOT NULL) AND (person_id IS NULL)))),
    CONSTRAINT contributors_status_check CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text, 'merged'::text]))),
    CONSTRAINT contributors_type_check CHECK ((contributor_type = ANY (ARRAY['individual'::text, 'organization'::text])))
);


--
-- Name: TABLE contributors; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.contributors IS 'Donation contributor identities independent of membership; may be individuals or organizations.';


--
-- Name: COLUMN contributors.person_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.contributors.person_id IS 'Individual donor party linked to a person; null for organization donors.';


--
-- Name: create_contributor_from_pending_donation(uuid, uuid, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_contributor_from_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_contributor_type text DEFAULT 'individual'::text, p_organization_name text DEFAULT NULL::text, p_review_notes text DEFAULT NULL::text) RETURNS public.contributors
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_payload jsonb;
  v_first_name text;
  v_last_name text;
  v_email text;
  v_organization_name text;
  v_display_name text;
  v_contributor public.contributors%ROWTYPE;
  v_person_id uuid;
  v_organization_id uuid;
BEGIN
  IF p_reviewer_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.members m
    WHERE m.member_id = p_reviewer_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
      AND m.is_donations_reviewer IS TRUE
  ) THEN
    RAISE EXCEPTION 'An active donations reviewer is required.';
  END IF;

  IF p_contributor_type NOT IN ('individual', 'organization') THEN
    RAISE EXCEPTION 'Contributor type must be individual or organization.';
  END IF;

  PERFORM 1
  FROM public.donations d
  WHERE d.donation_id = p_donation_id
    AND d.provider <> 'cash'
    AND d.donor_kind = 'unresolved'
    AND d.status = 'pending_review'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Only an unresolved provider donation can create a contributor.';
  END IF;

  v_payload := COALESCE(public.donation_provider_payload(p_donation_id), '{}'::jsonb);
  v_first_name := NULLIF(btrim(COALESCE(
    v_payload->>'first_name',
    v_payload #>> '{donor,first_name}',
    v_payload #>> '{supporter,first_name}'
  )), '');
  v_last_name := NULLIF(btrim(COALESCE(
    v_payload->>'last_name',
    v_payload #>> '{donor,last_name}',
    v_payload #>> '{supporter,last_name}'
  )), '');
  v_email := NULLIF(lower(btrim(COALESCE(
    v_payload->>'email',
    v_payload #>> '{donor,email}',
    v_payload #>> '{supporter,email}'
  ))), '');
  v_organization_name := NULLIF(btrim(COALESCE(
    p_organization_name,
    v_payload->>'organization_name',
    v_payload->>'company_name',
    v_payload->>'company',
    v_payload->>'business_name',
    v_payload #>> '{donor,company}',
    v_payload #>> '{supporter,company}'
  )), '');

  IF p_contributor_type = 'organization' AND v_organization_name IS NULL THEN
    RAISE EXCEPTION
      'The provider payload has no organization name; enter or correct it before creating an organization contributor.';
  END IF;

  v_display_name := CASE
    WHEN p_contributor_type = 'organization' THEN v_organization_name
    ELSE COALESCE(
      NULLIF(btrim(concat_ws(' ', v_first_name, v_last_name)), ''),
      v_email
    )
  END;

  IF v_display_name IS NULL THEN
    RAISE EXCEPTION 'The provider payload does not contain enough contributor identity.';
  END IF;

  IF p_contributor_type = 'individual' THEN
    INSERT INTO public.people (display_name, first_name, last_name)
    VALUES (v_display_name, v_first_name, v_last_name)
    RETURNING person_id INTO v_person_id;
  ELSE
    INSERT INTO public.organizations (organization_name)
    VALUES (v_organization_name)
    RETURNING organization_id INTO v_organization_id;
  END IF;
  INSERT INTO public.contributors
    (contributor_type, person_id, organization_id, status, source, notes)
  VALUES (p_contributor_type, v_person_id, v_organization_id, 'active',
    'givebutter_review', 'Created from pending donation ' || p_donation_id::text)
  RETURNING * INTO v_contributor;

  PERFORM public.resolve_pending_donation(
    p_donation_id,
    p_reviewer_id,
    v_contributor.contributor_id,
    p_review_notes
  );

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  SELECT
    reviewer.email,
    'contributor.created_from_donation',
    'contributor',
    v_contributor.contributor_id::text,
    jsonb_build_object(
      'donation_id', p_donation_id,
      'contributor_type', p_contributor_type,
      'reviewer_id', p_reviewer_id
    )
  FROM public.members reviewer
  WHERE reviewer.member_id = p_reviewer_id;

  RETURN v_contributor;
END;
$$;


--
-- Name: create_member_from_intake(text, text, text, text, date, text, boolean, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_member_from_intake(p_first_name text, p_last_name text, p_email text DEFAULT NULL::text, p_phone text DEFAULT NULL::text, p_date_of_birth date DEFAULT NULL::date, p_notes text DEFAULT NULL::text, p_is_facilitator boolean DEFAULT false, p_created_by_facilitator_id uuid DEFAULT NULL::uuid) RETURNS TABLE(member_id uuid, duplicate_blocked boolean)
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_first_name text := NULLIF(btrim(p_first_name), '');
  v_last_name text := NULLIF(btrim(p_last_name), '');
  v_email text := NULLIF(lower(btrim(p_email)), '');
  v_phone text := NULLIF(btrim(p_phone), '');
  v_phone_normalized text :=
    NULLIF(public.normalize_us_phone(p_phone), '');
  v_member_id uuid;
  v_person_id uuid;
BEGIN
  IF v_first_name IS NULL OR v_last_name IS NULL THEN
    RAISE EXCEPTION 'First and last name are required.';
  END IF;

  -- Intake volume is low. Serialize the duplicate-check/insert section across
  -- the member and contact tables so a concurrent member or contact insert
  -- cannot race the final exact-email or exact-phone check.
  LOCK TABLE
    public.members,
    public.people,
    public.member_emails,
    public.member_phones
  IN SHARE ROW EXCLUSIVE MODE;

  IF (
    v_email IS NOT NULL
    AND (
      EXISTS (
        SELECT 1
        FROM public.members m
        WHERE m.status = 'active'
          AND lower(btrim(m.email)) = v_email
      )
      OR EXISTS (
        SELECT 1
        FROM public.member_emails me
        JOIN public.members m
          ON m.member_id = me.member_id
        WHERE me.email_normalized = v_email
          AND COALESCE(me.status, 'active') = 'active'
          AND m.status = 'active'
      )
    )
  )
  OR (
    v_phone_normalized IS NOT NULL
    AND (
      EXISTS (
        SELECT 1
        FROM public.member_phones mp
        JOIN public.members m
          ON m.member_id = mp.member_id
        WHERE mp.phone_normalized = v_phone_normalized
          AND COALESCE(mp.status, 'active') = 'active'
          AND m.status = 'active'
      )
      OR EXISTS (
        SELECT 1
        FROM public.members m
        WHERE m.status = 'active'
          AND public.normalize_us_phone(m.phone) =
              v_phone_normalized
      )
    )
  )
  OR (
    p_date_of_birth IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.members m
      JOIN public.people p ON p.person_id = m.person_id
      WHERE m.status = 'active'
        AND lower(btrim(p.first_name)) =
            lower(v_first_name)
        AND lower(btrim(p.last_name)) =
            lower(v_last_name)
        AND p.date_of_birth = p_date_of_birth
    )
  )
  THEN
    member_id := NULL;
    duplicate_blocked := TRUE;
    RETURN NEXT;
    RETURN;
  END IF;

  BEGIN
    INSERT INTO public.people (display_name, first_name, last_name, date_of_birth)
    VALUES (concat_ws(' ', v_first_name, v_last_name),
      v_first_name, v_last_name, p_date_of_birth)
    RETURNING person_id INTO v_person_id;
    INSERT INTO public.members AS m
      (person_id, email, phone, notes, is_facilitator, created_by_facilitator_id)
    VALUES (v_person_id, v_email, v_phone, NULLIF(btrim(p_notes), ''),
      COALESCE(p_is_facilitator, false), p_created_by_facilitator_id)
    RETURNING m.member_id INTO v_member_id;
  EXCEPTION
    WHEN unique_violation THEN
      member_id := NULL;
      duplicate_blocked := TRUE;
      RETURN NEXT;
      RETURN;
  END;

  member_id := v_member_id;
  duplicate_blocked := FALSE;
  RETURN NEXT;
END;
$$;


--
-- Name: FUNCTION create_member_from_intake(p_first_name text, p_last_name text, p_email text, p_phone text, p_date_of_birth date, p_notes text, p_is_facilitator boolean, p_created_by_facilitator_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.create_member_from_intake(p_first_name text, p_last_name text, p_email text, p_phone text, p_date_of_birth date, p_notes text, p_is_facilitator boolean, p_created_by_facilitator_id uuid) IS 'Serializes Intake duplicate detection and creation; blocks exact active email, exact active phone, and exact name-plus-date-of-birth matches without exposing the matching member.';


--
-- Name: members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.members (
    member_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    email text,
    phone text,
    notes text,
    is_facilitator boolean DEFAULT false NOT NULL,
    is_document_reviewer boolean DEFAULT false NOT NULL,
    created_by_facilitator_id uuid,
    is_donations_reviewer boolean DEFAULT false NOT NULL,
    person_id uuid NOT NULL,
    membership_ended_at timestamp with time zone,
    membership_ended_by text,
    membership_end_reason text
);


--
-- Name: COLUMN members.is_donations_reviewer; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.members.is_donations_reviewer IS 'If true, facilitator can view/select all members for donation intake and can verify/review cash donations.';


--
-- Name: COLUMN members.person_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.members.person_id IS 'Member-specific record for this person; historical member_id references remain valid.';


--
-- Name: COLUMN members.membership_ended_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.members.membership_ended_at IS 'When an active membership was ended through the Issue #19 directory workflow; member ID and history remain.';


--
-- Name: create_member_from_pending_donation(uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_member_from_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_review_notes text DEFAULT NULL::text) RETURNS public.members
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_payload jsonb;
  v_contributor public.contributors%ROWTYPE;
  v_first_name text;
  v_last_name text;
  v_member public.members%ROWTYPE;
  v_member_id uuid;
  v_duplicate_blocked boolean;
BEGIN
  SELECT *
  INTO v_contributor
  FROM public.create_contributor_from_pending_donation(
    p_donation_id,
    p_reviewer_id,
    'individual',
    NULL,
    p_review_notes
  );

  SELECT p.first_name, p.last_name INTO v_first_name, v_last_name
  FROM public.people p WHERE p.person_id = v_contributor.person_id;

  v_payload := COALESCE(public.donation_provider_payload(p_donation_id), '{}'::jsonb);

  SELECT created.member_id, created.duplicate_blocked
  INTO v_member_id, v_duplicate_blocked
  FROM public.create_member_from_intake(
    p_first_name => v_first_name,
    p_last_name => v_last_name,
    p_email => COALESCE(
      v_payload->>'email',
      v_payload #>> '{donor,email}',
      v_payload #>> '{supporter,email}'
    ),
    p_phone => COALESCE(
      v_payload->>'phone',
      v_payload #>> '{donor,phone}',
      v_payload #>> '{supporter,phone}'
    ),
    p_date_of_birth => NULL,
    p_notes => 'Created from pending donation ' || p_donation_id::text,
    p_is_facilitator => false,
    p_created_by_facilitator_id => p_reviewer_id
  ) created;

  IF COALESCE(v_duplicate_blocked, false) OR v_member_id IS NULL THEN
    RAISE EXCEPTION
      'Member creation was blocked by an existing identity. Resolve the donation to the existing member/contributor instead.';
  END IF;

  PERFORM public.link_contributor_to_member(
    v_contributor.contributor_id,
    v_member_id,
    p_reviewer_id,
    'Member created from pending donation ' || p_donation_id::text
  );

  INSERT INTO public.member_emails (
    member_id,
    email,
    is_primary,
    is_verified,
    source,
    notes
  )
  SELECT
    v_member_id,
    ce.email,
    ce.is_primary,
    ce.is_verified,
    'contributor_promotion',
    'Copied from contributor ' || v_contributor.contributor_id::text
  FROM public.contributor_emails ce
  WHERE ce.contributor_id = v_contributor.contributor_id
    AND ce.status = 'active'
  ON CONFLICT (email_normalized)
  WHERE email_normalized IS NOT NULL
    AND email_normalized <> ''
    AND status = 'active'
  DO NOTHING;

  INSERT INTO public.member_phones (
    member_id,
    phone,
    is_primary,
    is_verified,
    source,
    notes
  )
  SELECT
    v_member_id,
    cp.phone,
    cp.is_primary,
    cp.is_verified,
    'contributor_promotion',
    'Copied from contributor ' || v_contributor.contributor_id::text
  FROM public.contributor_phones cp
  WHERE cp.contributor_id = v_contributor.contributor_id
    AND cp.status = 'active'
    AND NOT EXISTS (
      SELECT 1
      FROM public.member_phones mp
      WHERE mp.member_id = v_member_id
        AND mp.phone_normalized = cp.phone_normalized
        AND mp.status = 'active'
    );

  PERFORM public.upsert_member_address(
    p_member_id => v_member_id,
    p_address_1 => ca.address_1,
    p_address_type => COALESCE(NULLIF(ca.address_type, ''), 'home'),
    p_address_2 => ca.address_2,
    p_city => ca.city,
    p_state => ca.state,
    p_postal_code => ca.postal_code,
    p_country => ca.country,
    p_is_primary => ca.is_primary,
    p_source => 'contributor_promotion',
    p_notes => 'Copied from contributor ' || v_contributor.contributor_id::text
  )
  FROM public.contributor_addresses ca
  WHERE ca.contributor_id = v_contributor.contributor_id
    AND ca.status = 'active'
    AND NULLIF(btrim(ca.address_1), '') IS NOT NULL;

  SELECT * INTO v_member
  FROM public.members m
  WHERE m.member_id = v_member_id;

  RETURN v_member;
END;
$$;


--
-- Name: donation_provider_payload(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.donation_provider_payload(p_donation_id uuid) RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
  SELECT COALESCE(
    al.details->'raw'->'data',
    al.details->'raw'->'payload',
    al.details->'raw'->'transaction',
    al.details->'raw',
    '{}'::jsonb
  )
  FROM public.audit_log al
  WHERE al.entity_type = 'donation'
    AND al.entity_id = p_donation_id::text
    AND al.details ? 'raw'
  ORDER BY al.created_at DESC, al.audit_log_id DESC
  LIMIT 1;
$$;


--
-- Name: donation_set_donor_kind(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.donation_set_donor_kind() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_linked_member_id uuid;
BEGIN
  -- Temporary compatibility for an Appsmith or n8n deployment that is still
  -- sending the Issue #17 value during a staggered rollout.
  IF NEW.donor_kind = 'member' THEN
    NEW.donor_kind := 'identified';
  END IF;

  IF NEW.contributor_id IS NULL AND NEW.member_id IS NOT NULL THEN
    NEW.contributor_id := public.ensure_member_contributor(NEW.member_id);
    NEW.donor_kind := 'identified';
  END IF;

  IF NEW.contributor_id IS NOT NULL THEN
    SELECT cml.member_id
    INTO v_linked_member_id
    FROM public.contributor_member_links cml
    WHERE cml.contributor_id = NEW.contributor_id
      AND cml.status = 'active'
    LIMIT 1;

    IF NEW.member_id IS NULL THEN
      NEW.member_id := v_linked_member_id;
    ELSIF v_linked_member_id IS NULL OR NEW.member_id <> v_linked_member_id THEN
      RAISE EXCEPTION
        'Donation member % is not the active member linked to contributor %.',
        NEW.member_id,
        NEW.contributor_id;
    END IF;

    NEW.donor_kind := 'identified';
  ELSIF NEW.donor_kind IS NULL THEN
    NEW.donor_kind := CASE
      WHEN NEW.provider = 'cash' THEN NULL
      ELSE 'unresolved'
    END;
  END IF;

  IF NEW.provider = 'cash' AND NEW.donor_kind IS NULL THEN
    RAISE EXCEPTION
      'Cash donations require an identified contributor or explicit anonymous identity.';
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: enqueue_listmonk_email_sync(uuid, text, text, text, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enqueue_listmonk_email_sync(p_member_email_id uuid, p_event_type text, p_source text DEFAULT 'signaturegate'::text, p_actor text DEFAULT NULL::text, p_details jsonb DEFAULT '{}'::jsonb) RETURNS uuid
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_email public.member_emails%ROWTYPE;
  v_queue_id uuid;
  v_action text;
BEGIN
  IF p_event_type NOT IN ('subscribe', 'unsubscribe') THEN
    RAISE EXCEPTION 'Unsupported listmonk sync event_type: %', p_event_type;
  END IF;

  SELECT * INTO v_email
  FROM public.member_emails
  WHERE member_email_id = p_member_email_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'member_email_id % not found', p_member_email_id;
  END IF;

  IF v_email.email_normalized IS NULL OR v_email.email_normalized = '' THEN
    RAISE EXCEPTION 'member_email_id % has no normalized email', p_member_email_id;
  END IF;

  INSERT INTO public.listmonk_sync_queue (
    member_email_id,
    email_normalized,
    listmonk_list_id,
    event_type,
    source,
    actor,
    details
  ) VALUES (
    v_email.member_email_id,
    v_email.email_normalized,
    v_email.listmonk_list_id,
    p_event_type,
    COALESCE(NULLIF(p_source, ''), 'signaturegate'),
    NULLIF(lower(btrim(p_actor)), ''),
    COALESCE(p_details, '{}'::jsonb)
  )
  RETURNING listmonk_sync_queue_id INTO v_queue_id;

  v_action := CASE p_event_type
    WHEN 'subscribe' THEN 'mailing.subscribe_queued'
    ELSE 'mailing.unsubscribe_queued'
  END;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    NULLIF(lower(btrim(p_actor)), ''),
    v_action,
    'member_email',
    v_email.member_email_id::text,
    jsonb_build_object(
      'queue_id', v_queue_id,
      'email', v_email.email,
      'email_normalized', v_email.email_normalized,
      'member_id', v_email.member_id,
      'source', COALESCE(NULLIF(p_source, ''), 'signaturegate'),
      'event_type', p_event_type,
      'details', COALESCE(p_details, '{}'::jsonb)
    )
  );

  UPDATE public.member_emails
  SET listmonk_sync_status = 'pending',
      listmonk_sync_error = NULL,
      updated_at = now()
  WHERE member_email_id = v_email.member_email_id;

  RETURN v_queue_id;
END;
$$;


--
-- Name: ensure_member_contributor(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.ensure_member_contributor(p_member_id uuid) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor_id uuid;
  v_member public.member_profiles%ROWTYPE;
BEGIN
  IF p_member_id IS NULL THEN
    RAISE EXCEPTION 'A member is required.';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_member_id::text, 190019));

  SELECT cml.contributor_id
  INTO v_contributor_id
  FROM public.contributor_member_links cml
  JOIN public.contributors c ON c.contributor_id = cml.contributor_id
  JOIN public.members m ON m.member_id = cml.member_id
  WHERE cml.member_id = p_member_id
    AND (
      (cml.status = 'active' AND c.status = 'active')
      OR
      (m.status <> 'active' AND cml.status = 'ended' AND c.status = 'archived')
    )
  ORDER BY CASE WHEN cml.status = 'active' THEN 0 ELSE 1 END, cml.linked_at DESC
  LIMIT 1;

  IF v_contributor_id IS NOT NULL THEN
    RETURN v_contributor_id;
  END IF;

  SELECT *
  INTO v_member
  FROM public.member_profiles m
  WHERE m.member_id = p_member_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Member % was not found.', p_member_id;
  END IF;

  -- A person may already have a contributor from an earlier, ended membership
  -- link. Reuse that role instead of violating the unique person identity.
  SELECT c.contributor_id INTO v_contributor_id
  FROM public.contributors c
  WHERE c.person_id = v_member.person_id
    AND c.status = 'active';
  IF FOUND THEN
    IF v_member.status <> 'active' THEN
      RAISE EXCEPTION 'Review the existing contributor for inactive member %.', p_member_id;
    END IF;
    INSERT INTO public.contributor_member_links
      (contributor_id, member_id, status, link_reason)
    VALUES (v_contributor_id, p_member_id, 'active',
      'Re-linked existing contributor to member for Issue #19');
    RETURN v_contributor_id;
  END IF;

  INSERT INTO public.contributors (contributor_type, person_id, status, source, notes)
  VALUES ('individual', v_member.person_id,
    CASE WHEN v_member.status = 'active' THEN 'active' ELSE 'archived' END,
    'member_backfill', 'Created from member identity for Issue #19')
  RETURNING contributor_id INTO v_contributor_id;

  -- Historical donations can reference inactive members. Their contributor is
  -- retained as archived but still receives a historical ended link.
  IF v_member.status = 'active' THEN
    INSERT INTO public.contributor_member_links (
      contributor_id,
      member_id,
      status,
      link_reason
    )
    VALUES (
      v_contributor_id,
      p_member_id,
      'active',
      'Member contributor backfill for Issue #19'
    );
  ELSE
    INSERT INTO public.contributor_member_links (
      contributor_id,
      member_id,
      status,
      link_reason,
      ended_at,
      end_reason
    )
    VALUES (
      v_contributor_id,
      p_member_id,
      'ended',
      'Member contributor backfill for Issue #19',
      now(),
      'Member was not active when contributor identity was created'
    );
  END IF;

  INSERT INTO public.contributor_emails (
    contributor_id, email, is_primary, is_verified, source, notes
  )
  SELECT
    v_contributor_id,
    me.email,
    me.is_primary,
    me.is_verified,
    'member_backfill',
    'Copied from member email for Issue #19'
  FROM public.member_emails me
  WHERE me.member_id = p_member_id
    AND me.status = 'active'
    AND NULLIF(btrim(me.email), '') IS NOT NULL
  ON CONFLICT (contributor_id, email_normalized)
  WHERE status = 'active'
    AND email_normalized IS NOT NULL
    AND email_normalized <> ''
  DO NOTHING;

  IF NOT EXISTS (
    SELECT 1 FROM public.contributor_emails ce
    WHERE ce.contributor_id = v_contributor_id
      AND ce.status = 'active'
  ) AND NULLIF(btrim(v_member.email), '') IS NOT NULL THEN
    INSERT INTO public.contributor_emails (
      contributor_id, email, is_primary, source, notes
    )
    VALUES (
      v_contributor_id,
      v_member.email,
      true,
      'members.email',
      'Copied from member compatibility email for Issue #19'
    )
    ON CONFLICT (contributor_id, email_normalized)
    WHERE status = 'active'
      AND email_normalized IS NOT NULL
      AND email_normalized <> ''
    DO NOTHING;
  END IF;

  INSERT INTO public.contributor_phones (
    contributor_id, phone, is_primary, is_verified, source, notes
  )
  SELECT
    v_contributor_id,
    mp.phone,
    mp.is_primary,
    mp.is_verified,
    'member_backfill',
    'Copied from member phone for Issue #19'
  FROM public.member_phones mp
  WHERE mp.member_id = p_member_id
    AND mp.status = 'active'
    AND NULLIF(public.normalize_us_phone(mp.phone), '') IS NOT NULL
  ON CONFLICT (contributor_id, phone_normalized)
  WHERE status = 'active'
    AND phone_normalized IS NOT NULL
    AND phone_normalized <> ''
  DO NOTHING;

  IF NOT EXISTS (
    SELECT 1 FROM public.contributor_phones cp
    WHERE cp.contributor_id = v_contributor_id
      AND cp.status = 'active'
  ) AND NULLIF(public.normalize_us_phone(v_member.phone), '') IS NOT NULL THEN
    INSERT INTO public.contributor_phones (
      contributor_id, phone, is_primary, source, notes
    )
    VALUES (
      v_contributor_id,
      v_member.phone,
      true,
      'members.phone',
      'Copied from member compatibility phone for Issue #19'
    )
    ON CONFLICT (contributor_id, phone_normalized)
    WHERE status = 'active'
      AND phone_normalized IS NOT NULL
      AND phone_normalized <> ''
    DO NOTHING;
  END IF;

  INSERT INTO public.contributor_addresses (
    contributor_id,
    address_type,
    address_1,
    address_2,
    city,
    state,
    postal_code,
    country,
    is_primary,
    source,
    notes
  )
  SELECT
    v_contributor_id,
    ma.address_type,
    ma.address_1,
    ma.address_2,
    ma.city,
    ma.state,
    ma.postal_code,
    ma.country,
    ma.is_primary,
    'member_backfill',
    'Copied from member address for Issue #19'
  FROM public.member_addresses ma
  WHERE ma.member_id = p_member_id
    AND ma.status = 'active'
  ON CONFLICT (contributor_id, address_identity_key)
  WHERE status = 'active'
    AND address_identity_key IS NOT NULL
    AND address_identity_key <> ''
  DO NOTHING;

  RETURN v_contributor_id;
END;
$$;


--
-- Name: FUNCTION ensure_member_contributor(p_member_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.ensure_member_contributor(p_member_id uuid) IS 'Returns the active contributor linked to a member or creates one with copied active contact data.';


--
-- Name: ingest_provider_donation(text, text, integer, text, timestamp with time zone, text, jsonb, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.ingest_provider_donation(p_provider text, p_provider_reference text, p_amount_cents integer, p_currency text, p_donated_at timestamp with time zone, p_notes text, p_raw jsonb, p_email text DEFAULT NULL::text, p_phone text DEFAULT NULL::text, p_provider_identity text DEFAULT NULL::text) RETURNS TABLE(donation_id uuid, contributor_id uuid, member_id uuid, donor_kind text, status text, match_method text, match_score integer, inserted boolean)
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_provider text := NULLIF(lower(btrim(p_provider)), '');
  v_reference text := NULLIF(btrim(p_provider_reference), '');
  v_match record;
  v_donation public.donations%ROWTYPE;
  v_inserted boolean := false;
BEGIN
  IF v_provider IS NULL OR v_provider = 'cash' THEN
    RAISE EXCEPTION 'Provider ingestion requires a non-cash provider.';
  END IF;
  IF v_reference IS NULL THEN
    RAISE EXCEPTION 'Provider reference is required.';
  END IF;

  SELECT * INTO v_match
  FROM public.match_contributor_identity(
    v_provider,
    p_provider_identity,
    p_email,
    p_phone
  )
  LIMIT 1;

  INSERT INTO public.donations (
    contributor_id,
    member_id,
    donor_kind,
    provider,
    provider_reference,
    amount_cents,
    currency,
    donated_at,
    notes,
    status
  )
  VALUES (
    v_match.contributor_id,
    v_match.member_id,
    CASE WHEN v_match.contributor_id IS NULL THEN 'unresolved' ELSE 'identified' END,
    v_provider,
    v_reference,
    p_amount_cents,
    COALESCE(NULLIF(upper(btrim(p_currency)), ''), 'USD'),
    p_donated_at,
    NULLIF(btrim(p_notes), ''),
    CASE WHEN v_match.contributor_id IS NULL THEN 'pending_review' ELSE 'verified' END
  )
  ON CONFLICT (provider, provider_reference)
  WHERE provider_reference IS NOT NULL
    AND btrim(provider_reference) <> ''
  DO NOTHING
  RETURNING * INTO v_donation;

  IF FOUND THEN
    v_inserted := true;

    INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
    VALUES (
      v_provider,
      CASE
        WHEN v_donation.donor_kind = 'unresolved' THEN 'donation.pending_review'
        ELSE 'donation.verified'
      END,
      'donation',
      v_donation.donation_id::text,
      jsonb_build_object(
        'raw', COALESCE(p_raw, '{}'::jsonb),
        'matched_contributor_id', v_donation.contributor_id,
        'matched_member_id', v_donation.member_id,
        'match_method', v_match.match_method,
        'match_score', v_match.match_score,
        'email', NULLIF(lower(btrim(p_email)), ''),
        'phone_digits', NULLIF(public.normalize_us_phone(p_phone), ''),
        'provider_identity', NULLIF(btrim(p_provider_identity), '')
      )
    );

    IF v_donation.contributor_id IS NOT NULL THEN
      PERFORM public.add_provider_identity_to_contributor(
        v_donation.contributor_id,
        v_provider,
        p_provider_identity,
        v_provider,
        jsonb_build_object('provider_reference', v_reference)
      );
      PERFORM public.add_donation_payload_to_contributor(
        v_donation.contributor_id,
        v_donation.donation_id,
        v_provider
      );
    END IF;
  ELSE
    SELECT * INTO v_donation
    FROM public.donations d
    WHERE d.provider = v_provider
      AND d.provider_reference = v_reference;
  END IF;

  donation_id := v_donation.donation_id;
  contributor_id := v_donation.contributor_id;
  member_id := v_donation.member_id;
  donor_kind := v_donation.donor_kind;
  status := v_donation.status;
  match_method := CASE WHEN v_inserted THEN v_match.match_method ELSE 'duplicate_reference' END;
  match_score := CASE WHEN v_inserted THEN v_match.match_score ELSE NULL END;
  inserted := v_inserted;
  RETURN NEXT;
END;
$$;


--
-- Name: FUNCTION ingest_provider_donation(p_provider text, p_provider_reference text, p_amount_cents integer, p_currency text, p_donated_at timestamp with time zone, p_notes text, p_raw jsonb, p_email text, p_phone text, p_provider_identity text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.ingest_provider_donation(p_provider text, p_provider_reference text, p_amount_cents integer, p_currency text, p_donated_at timestamp with time zone, p_notes text, p_raw jsonb, p_email text, p_phone text, p_provider_identity text) IS 'Idempotently records a provider donation using contributor-first matching and preserves the raw payload for review.';


--
-- Name: issue19_add_contributor_address(text, text, uuid, text, text, text, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_add_contributor_address(p_actor_email text, p_party_kind text, p_party_id uuid, p_address_1 text, p_address_2 text, p_city text, p_state text, p_postal_code text, p_country text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor_id uuid;
  v_address_id uuid;
  v_key text;
  v_primary boolean;
  v_country text := COALESCE(NULLIF(btrim(p_country),''),'USA');
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'donations_reviewer') THEN
    RAISE EXCEPTION 'Donations reviewer permission required';
  END IF;
  IF NULLIF(btrim(p_address_1),'') IS NULL
    OR NULLIF(btrim(p_city),'') IS NULL
    OR NULLIF(btrim(p_state),'') IS NULL
    OR NULLIF(btrim(p_postal_code),'') IS NULL
    OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Street, city, state, postal code and reason are required';
  END IF;
  v_key := public.member_address_identity_key(
    p_address_1,p_address_2,p_postal_code,v_country);
  IF v_key IS NULL THEN RAISE EXCEPTION 'Enter a complete physical address'; END IF;
  SELECT c.contributor_id INTO v_contributor_id FROM public.contributors c
  WHERE c.status='active'
    AND ((p_party_kind='individual' AND c.person_id=p_party_id)
      OR (p_party_kind='organization' AND c.organization_id=p_party_id))
  FOR UPDATE;
  IF v_contributor_id IS NULL THEN
    RAISE EXCEPTION 'Active contributor not found for this profile';
  END IF;
  IF EXISTS (SELECT 1 FROM public.contributor_addresses a
      WHERE a.contributor_id=v_contributor_id AND a.status='active'
        AND a.address_identity_key=v_key) THEN
    RAISE EXCEPTION 'This contributor already has this active physical address';
  END IF;
  v_primary := NOT EXISTS (SELECT 1 FROM public.contributor_addresses a
    WHERE a.contributor_id=v_contributor_id AND a.status='active'
      AND a.is_primary);
  INSERT INTO public.contributor_addresses
    (contributor_id,address_type,address_1,address_2,city,state,
      postal_code,country,is_primary,source)
  VALUES (v_contributor_id,'mailing',btrim(p_address_1),
    NULLIF(btrim(p_address_2),''),btrim(p_city),btrim(p_state),
    btrim(p_postal_code),v_country,v_primary,'directory_profile')
  RETURNING contributor_address_id INTO v_address_id;
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'contributor_address.added',
    'contributor_address',v_address_id::text,
    jsonb_build_object('contributor_id',v_contributor_id,'party_kind',p_party_kind,
      'party_id',p_party_id,'reason',btrim(p_reason)));
  RETURN v_address_id;
END;
$$;


--
-- Name: issue19_add_contributor_contact(text, text, uuid, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_add_contributor_contact(p_actor_email text, p_party_kind text, p_party_id uuid, p_contact_kind text, p_contact_value text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor_id uuid;
  v_contact_id uuid;
  v_value text := NULLIF(btrim(p_contact_value), '');
  v_identity text;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'donations_reviewer') THEN
    RAISE EXCEPTION 'Donations reviewer permission required';
  END IF;
  IF p_contact_kind NOT IN ('email','phone') OR v_value IS NULL
    OR NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Contact type, value, and reason are required';
  END IF;
  IF p_contact_kind = 'email' THEN
    v_identity := lower(v_value);
    IF position('@' in v_identity) < 2 OR v_identity ~ '[[:space:]]' THEN
      RAISE EXCEPTION 'Enter a valid contact email';
    END IF;
  ELSE
    v_identity := NULLIF(public.normalize_us_phone(v_value), '');
    IF v_identity IS NULL OR length(v_identity) <> 10 THEN
      RAISE EXCEPTION 'Enter a ten-digit phone number';
    END IF;
  END IF;

  SELECT c.contributor_id INTO v_contributor_id
  FROM public.contributors c WHERE c.status = 'active'
    AND ((p_party_kind = 'individual' AND c.person_id = p_party_id)
      OR (p_party_kind = 'organization' AND c.organization_id = p_party_id))
  FOR UPDATE;
  IF v_contributor_id IS NULL THEN
    RAISE EXCEPTION 'Active contributor not found for this profile';
  END IF;
  LOCK TABLE public.member_emails, public.member_phones,
    public.contributor_emails, public.contributor_phones,
    public.party_contacts IN SHARE ROW EXCLUSIVE MODE;

  IF EXISTS (SELECT 1 FROM public.party_contacts pc
      WHERE pc.status = 'active' AND pc.contact_kind = p_contact_kind
        AND pc.identity_key = v_identity
        AND ((p_party_kind='individual'
            AND pc.person_id IS DISTINCT FROM p_party_id)
          OR (p_party_kind='organization'
            AND pc.organization_id IS DISTINCT FROM p_party_id)))
    OR (p_contact_kind = 'email' AND EXISTS (
      SELECT 1 FROM public.members m WHERE m.status='active'
        AND lower(btrim(m.email))=v_identity
        AND (p_party_kind <> 'individual' OR m.person_id <> p_party_id)))
    OR (p_contact_kind = 'phone' AND EXISTS (
      SELECT 1 FROM public.members m WHERE m.status='active'
        AND public.normalize_us_phone(m.phone)=v_identity
        AND (p_party_kind <> 'individual' OR m.person_id <> p_party_id))) THEN
    RAISE EXCEPTION 'Contact belongs to another party; review before sharing it';
  END IF;

  IF p_contact_kind = 'email' THEN
    IF EXISTS (SELECT 1 FROM public.contributor_emails e
      WHERE e.contributor_id=v_contributor_id AND e.status='active'
        AND e.email_normalized=v_identity) THEN
      RAISE EXCEPTION 'This contributor already has that active email';
    END IF;
    UPDATE public.contributor_emails SET is_primary=false
      WHERE contributor_id=v_contributor_id AND status='active' AND is_primary;
    INSERT INTO public.contributor_emails
      (contributor_id,email,is_primary,source)
    VALUES (v_contributor_id,v_value,true,'directory_profile')
    RETURNING contributor_email_id INTO v_contact_id;
  ELSE
    IF EXISTS (SELECT 1 FROM public.contributor_phones p
      WHERE p.contributor_id=v_contributor_id AND p.status='active'
        AND p.phone_normalized=v_identity) THEN
      RAISE EXCEPTION 'This contributor already has that active phone';
    END IF;
    UPDATE public.contributor_phones SET is_primary=false
      WHERE contributor_id=v_contributor_id AND status='active' AND is_primary;
    INSERT INTO public.contributor_phones
      (contributor_id,phone,is_primary,source)
    VALUES (v_contributor_id,v_value,true,'directory_profile')
    RETURNING contributor_phone_id INTO v_contact_id;
  END IF;
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'contributor_contact.added',
    'contributor_contact',v_contact_id::text,
    jsonb_build_object('contributor_id',v_contributor_id,
      'contact_kind',p_contact_kind,'reason',btrim(p_reason)));
  RETURN v_contact_id;
END;
$$;


--
-- Name: issue19_add_membership_address(text, uuid, text, text, text, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_add_membership_address(p_actor_email text, p_person_id uuid, p_address_1 text, p_address_2 text, p_city text, p_state text, p_postal_code text, p_country text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member_id uuid;
  v_key text;
  v_primary boolean;
  v_country text := COALESCE(NULLIF(btrim(p_country),''),'USA');
  v_address public.member_addresses%ROWTYPE;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'document_reviewer') THEN
    RAISE EXCEPTION 'Document reviewer permission required';
  END IF;
  IF p_person_id IS NULL
    OR NULLIF(btrim(p_address_1),'') IS NULL
    OR NULLIF(btrim(p_city),'') IS NULL
    OR NULLIF(btrim(p_state),'') IS NULL
    OR NULLIF(btrim(p_postal_code),'') IS NULL
    OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Street, city, state, postal code and reason are required';
  END IF;
  v_key := public.member_address_identity_key(
    p_address_1,p_address_2,p_postal_code,v_country);
  IF v_key IS NULL THEN
    RAISE EXCEPTION 'Enter a complete physical address';
  END IF;

  SELECT operations.member_id INTO v_member_id
  FROM public.issue19_person_member_operations_state(
    p_actor_email,p_person_id) operations
  WHERE operations.can_manage AND operations.membership_status='active';
  IF v_member_id IS NULL THEN
    RAISE EXCEPTION 'An active membership and document reviewer access are required';
  END IF;

  LOCK TABLE public.member_addresses, public.contributor_addresses,
    public.party_contacts, public.party_contact_sources
    IN SHARE ROW EXCLUSIVE MODE;

  IF EXISTS (SELECT 1 FROM public.member_addresses address
      WHERE address.member_id=v_member_id AND address.status='active'
        AND address.address_identity_key=v_key) THEN
    RAISE EXCEPTION 'This membership already has this active physical address';
  END IF;

  -- A same-person contributor address must pass through the reviewed
  -- capacity-assignment workflow so the two independent source rows remain
  -- deliberate. The same physical address may still belong to other parties.
  IF EXISTS (SELECT 1 FROM public.party_contacts contact
      JOIN public.party_contact_sources source
        ON source.party_contact_id=contact.party_contact_id
      WHERE contact.status='active' AND contact.person_id=p_person_id
        AND contact.contact_kind='address' AND contact.identity_key=v_key
        AND source.status='active'
        AND source.source_table='contributor_addresses') THEN
    RAISE EXCEPTION 'This is an existing contributor address; use the reviewed cross-role assignment control';
  END IF;

  SELECT NOT EXISTS (SELECT 1 FROM public.member_addresses address
    WHERE address.member_id=v_member_id AND address.status='active'
      AND address.is_primary) INTO v_primary;
  SELECT * INTO STRICT v_address FROM public.upsert_member_address(
    v_member_id,btrim(p_address_1),'mailing',NULLIF(btrim(p_address_2),''),
    btrim(p_city),btrim(p_state),btrim(p_postal_code),v_country,v_primary,
    'issue19_individual_profile',btrim(p_reason));

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'membership_address.added',
    'membership_address',v_address.member_address_id::text,
    jsonb_build_object('person_id',p_person_id,'member_id',v_member_id,
      'reason',btrim(p_reason)));
  RETURN v_address.member_address_id;
END;
$$;


--
-- Name: FUNCTION issue19_add_membership_address(p_actor_email text, p_person_id uuid, p_address_1 text, p_address_2 text, p_city text, p_state text, p_postal_code text, p_country text, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_add_membership_address(p_actor_email text, p_person_id uuid, p_address_1 text, p_address_2 text, p_city text, p_state text, p_postal_code text, p_country text, p_reason text) IS 'Adds an audited membership-purpose address; contributor addresses require their own write or reviewed capacity assignment.';


--
-- Name: issue19_add_membership_contact(text, uuid, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_add_membership_contact(p_actor_email text, p_person_id uuid, p_contact_kind text, p_contact_value text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member_id uuid;
  v_contact_id uuid;
  v_value text := NULLIF(btrim(p_contact_value),'');
  v_identity text;
  v_primary boolean;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'document_reviewer') THEN
    RAISE EXCEPTION 'Document reviewer permission required';
  END IF;
  IF p_person_id IS NULL OR p_contact_kind NOT IN ('email','phone')
     OR v_value IS NULL OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Contact type, value, and reason are required';
  END IF;
  IF p_contact_kind='email' THEN
    v_identity := lower(v_value);
    IF position('@' in v_identity) < 2 OR v_identity ~ '[[:space:]]' THEN
      RAISE EXCEPTION 'Enter a valid contact email';
    END IF;
  ELSE
    v_identity := NULLIF(public.normalize_us_phone(v_value),'');
    IF v_identity IS NULL OR length(v_identity) <> 10 THEN
      RAISE EXCEPTION 'Enter a ten-digit phone number';
    END IF;
  END IF;

  SELECT state.member_id INTO v_member_id
  FROM public.issue19_person_member_operations_state(
    p_actor_email,p_person_id) state
  WHERE state.can_manage AND state.membership_status='active';
  IF v_member_id IS NULL THEN
    RAISE EXCEPTION 'An active membership and document reviewer access are required';
  END IF;

  LOCK TABLE public.member_emails, public.member_phones,
    public.contributor_emails, public.contributor_phones,
    public.party_contacts IN SHARE ROW EXCLUSIVE MODE;

  -- A contact owned by another person cannot be reassigned by this shortcut.
  -- A contact on this same person's contributor capacity is allowed only via
  -- the explicit reviewed cross-role assignment function, not this add path.
  IF EXISTS (SELECT 1 FROM public.party_contacts contact
      WHERE contact.status='active'
        AND contact.contact_kind=p_contact_kind
        AND contact.identity_key=v_identity
        AND contact.person_id IS DISTINCT FROM p_person_id) THEN
    RAISE EXCEPTION 'Contact belongs to another party; review before sharing it';
  END IF;
  IF EXISTS (SELECT 1 FROM public.party_contacts contact
      JOIN public.party_contact_sources source
        ON source.party_contact_id=contact.party_contact_id
      WHERE contact.status='active' AND contact.person_id=p_person_id
        AND contact.contact_kind=p_contact_kind
        AND contact.identity_key=v_identity
        AND source.status='active'
        AND source.source_table IN ('contributor_emails','contributor_phones')) THEN
    RAISE EXCEPTION 'This is an existing contributor contact; use the reviewed cross-role assignment control';
  END IF;

  IF p_contact_kind='email' THEN
    IF EXISTS (SELECT 1 FROM public.member_emails email
      WHERE email.status='active' AND email.email_normalized=v_identity) THEN
      RAISE EXCEPTION 'This email is already assigned to an active membership';
    END IF;
    SELECT NOT EXISTS (SELECT 1 FROM public.member_emails email
      WHERE email.member_id=v_member_id AND email.status='active'
        AND email.is_primary) INTO v_primary;
    INSERT INTO public.member_emails(
      member_id,email,is_primary,mailing_subscription_status,
      mailing_subscription_source,source,notes)
    VALUES (v_member_id,v_value,v_primary,'not_subscribed',
      'issue19_individual_profile','issue19_individual_profile',btrim(p_reason))
    RETURNING member_email_id INTO v_contact_id;
  ELSE
    IF EXISTS (SELECT 1 FROM public.member_phones phone
      WHERE phone.status='active' AND phone.phone_normalized=v_identity) THEN
      RAISE EXCEPTION 'This phone is already assigned to an active membership';
    END IF;
    SELECT NOT EXISTS (SELECT 1 FROM public.member_phones phone
      WHERE phone.member_id=v_member_id AND phone.status='active'
        AND phone.is_primary) INTO v_primary;
    INSERT INTO public.member_phones(member_id,phone,is_primary,source,notes)
    VALUES (v_member_id,v_value,v_primary,
      'issue19_individual_profile',btrim(p_reason))
    RETURNING member_phone_id INTO v_contact_id;
  END IF;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'membership_contact.added',
    'membership_contact',v_contact_id::text,
    jsonb_build_object('person_id',p_person_id,'member_id',v_member_id,
      'contact_kind',p_contact_kind,'reason',btrim(p_reason)));
  RETURN v_contact_id;
END;
$$;


--
-- Name: FUNCTION issue19_add_membership_contact(p_actor_email text, p_person_id uuid, p_contact_kind text, p_contact_value text, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_add_membership_contact(p_actor_email text, p_person_id uuid, p_contact_kind text, p_contact_value text, p_reason text) IS 'Adds a membership-purpose email or phone; contributor contacts require the separate reviewed assignment workflow.';


--
-- Name: issue19_archive_contributor_address(text, text, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_archive_contributor_address(p_actor_email text, p_party_kind text, p_party_id uuid, p_address_id uuid, p_reason text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor_id uuid;
  v_archived_by uuid;
  v_was_primary boolean;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'donations_reviewer') THEN
    RAISE EXCEPTION 'Donations reviewer permission required';
  END IF;
  IF p_address_id IS NULL OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Select an address and enter a reason';
  END IF;
  SELECT c.contributor_id INTO v_contributor_id FROM public.contributors c
  WHERE c.status='active'
    AND ((p_party_kind='individual' AND c.person_id=p_party_id)
      OR (p_party_kind='organization' AND c.organization_id=p_party_id))
  FOR UPDATE;
  IF v_contributor_id IS NULL THEN
    RAISE EXCEPTION 'Active contributor not found for this profile';
  END IF;
  SELECT a.is_primary INTO v_was_primary FROM public.contributor_addresses a
  WHERE a.contributor_address_id=p_address_id
    AND a.contributor_id=v_contributor_id AND a.status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Active address not found for this contributor'; END IF;
  SELECT m.member_id INTO v_archived_by
  FROM public.person_app_accounts account
  JOIN public.members m ON m.person_id=account.person_id AND m.status='active'
  WHERE account.status='active'
    AND account.email_normalized=lower(btrim(p_actor_email));
  UPDATE public.contributor_addresses SET status='archived',is_primary=false,
    archived_at=now(),archived_by=v_archived_by,archive_reason=btrim(p_reason)
  WHERE contributor_address_id=p_address_id;
  IF v_was_primary THEN
    UPDATE public.contributor_addresses a SET is_primary=true
    WHERE a.contributor_address_id=(SELECT a2.contributor_address_id
      FROM public.contributor_addresses a2
      WHERE a2.contributor_id=v_contributor_id AND a2.status='active'
      ORDER BY a2.created_at,a2.contributor_address_id LIMIT 1);
  END IF;
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'contributor_address.archived',
    'contributor_address',p_address_id::text,
    jsonb_build_object('contributor_id',v_contributor_id,'party_kind',p_party_kind,
      'party_id',p_party_id,'reason',btrim(p_reason)));
  RETURN true;
END;
$$;


--
-- Name: issue19_archive_contributor_contact(text, text, uuid, text, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_archive_contributor_contact(p_actor_email text, p_party_kind text, p_party_id uuid, p_contact_kind text, p_contact_id uuid, p_reason text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor_id uuid;
  v_archived_by uuid;
  v_was_primary boolean;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'donations_reviewer') THEN
    RAISE EXCEPTION 'Donations reviewer permission required';
  END IF;
  IF p_contact_kind NOT IN ('email','phone') OR p_contact_id IS NULL
    OR NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Select a contact and enter a reason';
  END IF;
  SELECT c.contributor_id INTO v_contributor_id FROM public.contributors c
  WHERE c.status='active'
    AND ((p_party_kind='individual' AND c.person_id=p_party_id)
      OR (p_party_kind='organization' AND c.organization_id=p_party_id))
  FOR UPDATE;
  IF v_contributor_id IS NULL THEN
    RAISE EXCEPTION 'Active contributor not found for this profile';
  END IF;
  SELECT m.member_id INTO v_archived_by
  FROM public.person_app_accounts a
  JOIN public.members m ON m.person_id=a.person_id AND m.status='active'
  WHERE a.status='active'
    AND a.email_normalized=lower(btrim(p_actor_email));

  IF p_contact_kind='email' THEN
    SELECT e.is_primary INTO v_was_primary FROM public.contributor_emails e
    WHERE e.contributor_email_id=p_contact_id
      AND e.contributor_id=v_contributor_id AND e.status='active' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Active email not found for this contributor'; END IF;
    UPDATE public.contributor_emails SET status='archived',is_primary=false,
      archived_at=now(),archived_by=v_archived_by,archive_reason=btrim(p_reason)
    WHERE contributor_email_id=p_contact_id;
    IF v_was_primary THEN
      UPDATE public.contributor_emails e SET is_primary=true
      WHERE e.contributor_email_id=(SELECT e2.contributor_email_id
        FROM public.contributor_emails e2
        WHERE e2.contributor_id=v_contributor_id AND e2.status='active'
        ORDER BY e2.created_at,e2.contributor_email_id LIMIT 1);
    END IF;
  ELSE
    SELECT p.is_primary INTO v_was_primary FROM public.contributor_phones p
    WHERE p.contributor_phone_id=p_contact_id
      AND p.contributor_id=v_contributor_id AND p.status='active' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Active phone not found for this contributor'; END IF;
    UPDATE public.contributor_phones SET status='archived',is_primary=false,
      archived_at=now(),archived_by=v_archived_by,archive_reason=btrim(p_reason)
    WHERE contributor_phone_id=p_contact_id;
    IF v_was_primary THEN
      UPDATE public.contributor_phones p SET is_primary=true
      WHERE p.contributor_phone_id=(SELECT p2.contributor_phone_id
        FROM public.contributor_phones p2
        WHERE p2.contributor_id=v_contributor_id AND p2.status='active'
        ORDER BY p2.created_at,p2.contributor_phone_id LIMIT 1);
    END IF;
  END IF;
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'contributor_contact.archived',
    'contributor_contact',p_contact_id::text,
    jsonb_build_object('contributor_id',v_contributor_id,
      'contact_kind',p_contact_kind,'reason',btrim(p_reason)));
  RETURN true;
END;
$$;


--
-- Name: issue19_archive_membership_address(text, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_archive_membership_address(p_actor_email text, p_person_id uuid, p_address_id uuid, p_reason text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member_id uuid;
  v_actor_member_id uuid;
  v_was_primary boolean;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'document_reviewer') THEN
    RAISE EXCEPTION 'Document reviewer permission required';
  END IF;
  IF p_person_id IS NULL OR p_address_id IS NULL
     OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Select an address and enter a reason';
  END IF;
  SELECT operations.member_id INTO v_member_id
  FROM public.issue19_person_member_operations_state(
    p_actor_email,p_person_id) operations
  WHERE operations.can_manage AND operations.membership_status='active';
  IF v_member_id IS NULL THEN
    RAISE EXCEPTION 'An active membership and document reviewer access are required';
  END IF;
  SELECT member.member_id INTO v_actor_member_id
  FROM public.person_app_accounts account
  JOIN public.members member
    ON member.person_id=account.person_id AND member.status='active'
  WHERE account.status='active'
    AND account.email_normalized=lower(btrim(p_actor_email));

  SELECT address.is_primary INTO v_was_primary
  FROM public.member_addresses address
  WHERE address.member_address_id=p_address_id
    AND address.member_id=v_member_id AND address.status='active' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active membership address not found';
  END IF;
  UPDATE public.member_addresses SET status='archived',is_primary=false,
    archived_at=now(),archived_by=v_actor_member_id,
    archive_reason=btrim(p_reason),
    notes=concat_ws(E'\n',NULLIF(notes,''),btrim(p_reason))
  WHERE member_address_id=p_address_id;
  IF v_was_primary THEN
    UPDATE public.member_addresses address SET is_primary=true
    WHERE address.member_address_id=(SELECT candidate.member_address_id
      FROM public.member_addresses candidate
      WHERE candidate.member_id=v_member_id AND candidate.status='active'
      ORDER BY candidate.created_at,candidate.member_address_id LIMIT 1);
  END IF;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'membership_address.archived',
    'membership_address',p_address_id::text,
    jsonb_build_object('person_id',p_person_id,'member_id',v_member_id,
      'reason',btrim(p_reason)));
  RETURN true;
END;
$$;


--
-- Name: FUNCTION issue19_archive_membership_address(p_actor_email text, p_person_id uuid, p_address_id uuid, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_archive_membership_address(p_actor_email text, p_person_id uuid, p_address_id uuid, p_reason text) IS 'Archives one membership-purpose address while retaining canonical and contributor history.';


--
-- Name: issue19_archive_membership_contact(text, uuid, text, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_archive_membership_contact(p_actor_email text, p_person_id uuid, p_contact_kind text, p_contact_id uuid, p_reason text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member_id uuid;
  v_actor_member_id uuid;
  v_was_primary boolean;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'document_reviewer') THEN
    RAISE EXCEPTION 'Document reviewer permission required';
  END IF;
  IF p_person_id IS NULL OR p_contact_kind NOT IN ('email','phone')
     OR p_contact_id IS NULL OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Select a contact and enter a reason';
  END IF;
  SELECT state.member_id INTO v_member_id
  FROM public.issue19_person_member_operations_state(
    p_actor_email,p_person_id) state
  WHERE state.can_manage AND state.membership_status='active';
  IF v_member_id IS NULL THEN
    RAISE EXCEPTION 'An active membership and document reviewer access are required';
  END IF;
  SELECT member.member_id INTO v_actor_member_id
  FROM public.person_app_accounts account
  JOIN public.members member
    ON member.person_id=account.person_id AND member.status='active'
  WHERE account.status='active'
    AND account.email_normalized=lower(btrim(p_actor_email));

  IF p_contact_kind='email' THEN
    SELECT email.is_primary INTO v_was_primary
    FROM public.member_emails email
    WHERE email.member_email_id=p_contact_id
      AND email.member_id=v_member_id AND email.status='active' FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Active membership email not found';
    END IF;
    UPDATE public.member_emails SET status='archived',is_primary=false,
      archived_at=now(),archived_by=v_actor_member_id,
      archive_reason=btrim(p_reason),
      notes=concat_ws(E'\n',NULLIF(notes,''),btrim(p_reason))
    WHERE member_email_id=p_contact_id;
    IF v_was_primary THEN
      UPDATE public.member_emails email SET is_primary=true
      WHERE email.member_email_id=(SELECT candidate.member_email_id
        FROM public.member_emails candidate
        WHERE candidate.member_id=v_member_id AND candidate.status='active'
        ORDER BY candidate.created_at,candidate.member_email_id LIMIT 1);
    END IF;
  ELSE
    SELECT phone.is_primary INTO v_was_primary
    FROM public.member_phones phone
    WHERE phone.member_phone_id=p_contact_id
      AND phone.member_id=v_member_id AND phone.status='active' FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Active membership phone not found';
    END IF;
    UPDATE public.member_phones SET status='archived',is_primary=false,
      archived_at=now(),archived_by=v_actor_member_id,
      archive_reason=btrim(p_reason),
      notes=concat_ws(E'\n',NULLIF(notes,''),btrim(p_reason))
    WHERE member_phone_id=p_contact_id;
    IF v_was_primary THEN
      UPDATE public.member_phones phone SET is_primary=true
      WHERE phone.member_phone_id=(SELECT candidate.member_phone_id
        FROM public.member_phones candidate
        WHERE candidate.member_id=v_member_id AND candidate.status='active'
        ORDER BY candidate.created_at,candidate.member_phone_id LIMIT 1);
    END IF;
  END IF;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'membership_contact.archived',
    'membership_contact',p_contact_id::text,
    jsonb_build_object('person_id',p_person_id,'member_id',v_member_id,
      'contact_kind',p_contact_kind,'reason',btrim(p_reason)));
  RETURN true;
END;
$$;


--
-- Name: FUNCTION issue19_archive_membership_contact(p_actor_email text, p_person_id uuid, p_contact_kind text, p_contact_id uuid, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_archive_membership_contact(p_actor_email text, p_person_id uuid, p_contact_kind text, p_contact_id uuid, p_reason text) IS 'Archives one membership-purpose contact while retaining canonical and contributor history.';


--
-- Name: issue19_assign_member_practitioner(text, uuid, uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_assign_member_practitioner(p_actor_email text, p_person_id uuid, p_practitioner_person_id uuid, p_notes text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_actor_person_id uuid;
  v_actor_member_id uuid;
  v_member_id uuid;
  v_practitioner_member_id uuid;
  v_assignment_id uuid;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'document_reviewer') THEN
    RAISE EXCEPTION 'Document reviewer permission required';
  END IF;
  IF p_person_id IS NULL OR p_practitioner_person_id IS NULL
     OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Select a member and practitioner and enter a reason';
  END IF;
  SELECT account.person_id INTO v_actor_person_id
  FROM public.person_app_accounts account
  WHERE account.status='active'
    AND account.email_normalized=lower(btrim(p_actor_email));
  SELECT m.member_id INTO v_actor_member_id FROM public.members m
  WHERE m.person_id=v_actor_person_id AND m.status='active'
  ORDER BY m.created_at DESC LIMIT 1;
  SELECT m.member_id INTO v_member_id FROM public.members m
  WHERE m.person_id=p_person_id AND m.status='active' FOR UPDATE;
  IF v_member_id IS NULL THEN
    RAISE EXCEPTION 'This person has no active membership';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.person_roles role
      WHERE role.person_id=p_practitioner_person_id
        AND role.role_key='practitioner') THEN
    RAISE EXCEPTION 'Selected person does not hold the practitioner appointment';
  END IF;

  INSERT INTO public.member_practitioner_assignments(
    member_id,practitioner_person_id,assigned_by_person_id,status,notes)
  VALUES (v_member_id,p_practitioner_person_id,v_actor_person_id,'active',
    NULLIF(btrim(p_notes),''))
  ON CONFLICT (member_id,practitioner_person_id) DO UPDATE SET
    assigned_by_person_id=EXCLUDED.assigned_by_person_id,status='active',
    notes=COALESCE(EXCLUDED.notes,
      public.member_practitioner_assignments.notes),
    ended_at=NULL,ended_by_person_id=NULL,end_reason=NULL,updated_at=now()
  RETURNING member_practitioner_assignment_id INTO v_assignment_id;

  -- Compatibility projection for legacy agreement/release pages. A person
  -- without membership remains a valid canonical practitioner assignment.
  SELECT m.member_id INTO v_practitioner_member_id FROM public.members m
  WHERE m.person_id=p_practitioner_person_id AND m.status='active'
  ORDER BY m.created_at DESC LIMIT 1;
  IF v_practitioner_member_id IS NOT NULL THEN
    INSERT INTO public.member_facilitators(
      member_id,facilitator_id,assigned_by_member_id,status,notes)
    VALUES (v_member_id,v_practitioner_member_id,v_actor_member_id,'active',
      NULLIF(btrim(p_notes),''))
    ON CONFLICT (member_id,facilitator_id) DO UPDATE SET
      assigned_by_member_id=EXCLUDED.assigned_by_member_id,status='active',
      notes=COALESCE(EXCLUDED.notes,public.member_facilitators.notes),
      updated_at=now();
  END IF;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'member_practitioner.assigned',
    'member_practitioner_assignment',v_assignment_id::text,
    jsonb_build_object('member_id',v_member_id,'member_person_id',p_person_id,
      'practitioner_person_id',p_practitioner_person_id,
      'legacy_member_projection',v_practitioner_member_id IS NOT NULL,
      'reason',btrim(p_reason),'notes',NULLIF(btrim(p_notes),'')));
  RETURN v_assignment_id;
END;
$$;


--
-- Name: FUNCTION issue19_assign_member_practitioner(p_actor_email text, p_person_id uuid, p_practitioner_person_id uuid, p_notes text, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_assign_member_practitioner(p_actor_email text, p_person_id uuid, p_practitioner_person_id uuid, p_notes text, p_reason text) IS 'Assigns a person holding the practitioner role to an active membership and creates a legacy projection when possible.';


--
-- Name: issue19_assign_person_contact_role(text, uuid, text, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_assign_person_contact_role(p_actor_email text, p_person_id uuid, p_source_table text, p_source_id uuid, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member_id uuid;
  v_contributor_id uuid;
  v_source jsonb;
  v_kind text;
  v_target_table text;
  v_identity text;
  v_party_contact_id uuid;
  v_target_id uuid;
  v_primary boolean;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'directory_manager')
    OR NOT public.issue19_has_role(p_actor_email,'document_reviewer')
    OR NOT public.issue19_has_role(p_actor_email,'donations_reviewer') THEN
    RAISE EXCEPTION 'Directory manager and both reviewer permissions required';
  END IF;
  IF p_person_id IS NULL OR p_source_id IS NULL
     OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Select a contact and enter a reason';
  END IF;
  v_kind := CASE p_source_table
    WHEN 'member_emails' THEN 'email' WHEN 'contributor_emails' THEN 'email'
    WHEN 'member_phones' THEN 'phone' WHEN 'contributor_phones' THEN 'phone'
    WHEN 'member_addresses' THEN 'address'
    WHEN 'contributor_addresses' THEN 'address' END;
  IF v_kind IS NULL THEN RAISE EXCEPTION 'Unsupported contact source'; END IF;
  v_target_table := CASE p_source_table
    WHEN 'member_emails' THEN 'contributor_emails'
    WHEN 'member_phones' THEN 'contributor_phones'
    WHEN 'member_addresses' THEN 'contributor_addresses'
    WHEN 'contributor_emails' THEN 'member_emails'
    WHEN 'contributor_phones' THEN 'member_phones'
    WHEN 'contributor_addresses' THEN 'member_addresses' END;
  SELECT m.member_id INTO v_member_id FROM public.members m
  WHERE m.person_id=p_person_id AND m.status='active' FOR UPDATE;
  SELECT c.contributor_id INTO v_contributor_id FROM public.contributors c
  WHERE c.person_id=p_person_id AND c.contributor_type='individual'
    AND c.status='active' FOR UPDATE;
  IF v_target_table LIKE 'contributor_%' AND v_contributor_id IS NULL THEN
    RAISE EXCEPTION 'Enable this person as a contributor before assigning this contact';
  END IF;
  IF v_target_table LIKE 'member_%' AND v_member_id IS NULL THEN
    RAISE EXCEPTION 'An active membership is required to assign a membership contact';
  END IF;

  -- Lock each real source row and check its owner. Client-supplied IDs never
  -- authorize reading another person's contact or an archived source.
  CASE p_source_table
    WHEN 'member_emails' THEN
      SELECT to_jsonb(x) INTO v_source FROM public.member_emails x
      JOIN public.members m ON m.member_id=x.member_id
      WHERE x.member_email_id=p_source_id AND m.person_id=p_person_id
        AND x.status='active' FOR SHARE OF x;
    WHEN 'member_phones' THEN
      SELECT to_jsonb(x) INTO v_source FROM public.member_phones x
      JOIN public.members m ON m.member_id=x.member_id
      WHERE x.member_phone_id=p_source_id AND m.person_id=p_person_id
        AND x.status='active' FOR SHARE OF x;
    WHEN 'member_addresses' THEN
      SELECT to_jsonb(x) INTO v_source FROM public.member_addresses x
      JOIN public.members m ON m.member_id=x.member_id
      WHERE x.member_address_id=p_source_id AND m.person_id=p_person_id
        AND x.status='active' FOR SHARE OF x;
    WHEN 'contributor_emails' THEN
      SELECT to_jsonb(x) INTO v_source FROM public.contributor_emails x
      WHERE x.contributor_email_id=p_source_id AND x.contributor_id=v_contributor_id
        AND x.status='active' FOR SHARE;
    WHEN 'contributor_phones' THEN
      SELECT to_jsonb(x) INTO v_source FROM public.contributor_phones x
      WHERE x.contributor_phone_id=p_source_id AND x.contributor_id=v_contributor_id
        AND x.status='active' FOR SHARE;
    WHEN 'contributor_addresses' THEN
      SELECT to_jsonb(x) INTO v_source FROM public.contributor_addresses x
      WHERE x.contributor_address_id=p_source_id AND x.contributor_id=v_contributor_id
        AND x.status='active' FOR SHARE;
  END CASE;
  IF v_source IS NULL THEN
    RAISE EXCEPTION 'Active contact does not belong to this person and capacity';
  END IF;
  v_identity := CASE v_kind
    WHEN 'email' THEN NULLIF(lower(btrim(v_source->>'email')),'')
    WHEN 'phone' THEN NULLIF(public.normalize_us_phone(v_source->>'phone'),'')
    ELSE public.member_address_identity_key(v_source->>'address_1',
      v_source->>'address_2',v_source->>'postal_code',v_source->>'country') END;
  IF v_identity IS NULL THEN
    RAISE EXCEPTION 'Complete the source contact before assigning it to another capacity';
  END IF;
  IF v_kind='phone' AND length(v_identity)<>10 THEN
    RAISE EXCEPTION 'A ten-digit phone number is required';
  END IF;
  SELECT pc.party_contact_id INTO v_party_contact_id
  FROM public.party_contact_sources ps
  JOIN public.party_contacts pc ON pc.party_contact_id=ps.party_contact_id
  WHERE ps.source_table=p_source_table AND ps.source_id=p_source_id
    AND ps.status='active' AND pc.status='active'
    AND pc.person_id=p_person_id AND pc.contact_kind=v_kind
    AND pc.identity_key=v_identity;
  IF v_party_contact_id IS NULL THEN
    RAISE EXCEPTION 'Contact mapping needs review before capacity assignment';
  END IF;
  IF v_kind IN ('email','phone') AND EXISTS (
    SELECT 1 FROM public.party_contacts pc
    WHERE pc.status='active' AND pc.contact_kind=v_kind
      AND pc.identity_key=v_identity
      AND pc.person_id IS DISTINCT FROM p_person_id) THEN
    RAISE EXCEPTION 'Contact belongs to another party; review before sharing it';
  END IF;
  IF EXISTS (SELECT 1 FROM public.party_contact_sources ps
    WHERE ps.party_contact_id=v_party_contact_id
      AND ps.source_table=v_target_table AND ps.status='active') THEN
    RAISE EXCEPTION 'Contact is already assigned to the other capacity';
  END IF;
  IF v_target_table='member_emails' AND EXISTS (
    SELECT 1 FROM public.member_emails e WHERE e.status='active'
      AND e.email_normalized=v_identity AND e.member_id<>v_member_id) THEN
    RAISE EXCEPTION 'Email already belongs to a different active member';
  END IF;

  IF v_target_table='contributor_emails' THEN
    SELECT NOT EXISTS (SELECT 1 FROM public.contributor_emails e WHERE
      e.contributor_id=v_contributor_id AND e.status='active' AND e.is_primary)
      INTO v_primary;
    INSERT INTO public.contributor_emails
      (contributor_id,email,is_primary,source,notes)
    VALUES (v_contributor_id,v_source->>'email',v_primary,
      'issue19_capacity_assignment',btrim(p_reason))
    RETURNING contributor_email_id INTO v_target_id;
  ELSIF v_target_table='contributor_phones' THEN
    SELECT NOT EXISTS (SELECT 1 FROM public.contributor_phones x WHERE
      x.contributor_id=v_contributor_id AND x.status='active' AND x.is_primary)
      INTO v_primary;
    INSERT INTO public.contributor_phones
      (contributor_id,phone,is_primary,source,notes)
    VALUES (v_contributor_id,v_source->>'phone',v_primary,
      'issue19_capacity_assignment',btrim(p_reason))
    RETURNING contributor_phone_id INTO v_target_id;
  ELSIF v_target_table='contributor_addresses' THEN
    SELECT NOT EXISTS (SELECT 1 FROM public.contributor_addresses x WHERE
      x.contributor_id=v_contributor_id AND x.status='active' AND x.is_primary)
      INTO v_primary;
    INSERT INTO public.contributor_addresses
      (contributor_id,address_type,address_1,address_2,city,state,
       postal_code,country,is_primary,source,notes)
    VALUES (v_contributor_id,COALESCE(v_source->>'address_type','mailing'),
      v_source->>'address_1',v_source->>'address_2',v_source->>'city',
      v_source->>'state',v_source->>'postal_code',v_source->>'country',
      v_primary,'issue19_capacity_assignment',btrim(p_reason))
    RETURNING contributor_address_id INTO v_target_id;
  ELSIF v_target_table='member_emails' THEN
    SELECT NOT EXISTS (SELECT 1 FROM public.member_emails e WHERE
      e.member_id=v_member_id AND e.status='active' AND e.is_primary)
      INTO v_primary;
    -- Never turn donation contact reuse into mailing-list consent.
    INSERT INTO public.member_emails
      (member_id,email,is_primary,mailing_subscription_status,
       mailing_subscription_source,source,notes)
    VALUES (v_member_id,v_source->>'email',v_primary,'not_subscribed',
      'issue19_capacity_assignment','issue19_capacity_assignment',btrim(p_reason))
    RETURNING member_email_id INTO v_target_id;
  ELSIF v_target_table='member_phones' THEN
    SELECT NOT EXISTS (SELECT 1 FROM public.member_phones x WHERE
      x.member_id=v_member_id AND x.status='active' AND x.is_primary)
      INTO v_primary;
    INSERT INTO public.member_phones
      (member_id,phone,is_primary,source,notes)
    VALUES (v_member_id,v_source->>'phone',v_primary,
      'issue19_capacity_assignment',btrim(p_reason))
    RETURNING member_phone_id INTO v_target_id;
  ELSE
    SELECT NOT EXISTS (SELECT 1 FROM public.member_addresses x WHERE
      x.member_id=v_member_id AND x.status='active' AND x.is_primary)
      INTO v_primary;
    INSERT INTO public.member_addresses
      (member_id,address_type,address_1,address_2,city,state,
       postal_code,country,is_primary,source,notes)
    VALUES (v_member_id,COALESCE(v_source->>'address_type','mailing'),
      v_source->>'address_1',v_source->>'address_2',v_source->>'city',
      v_source->>'state',v_source->>'postal_code',v_source->>'country',
      v_primary,'issue19_capacity_assignment',btrim(p_reason))
    RETURNING member_address_id INTO v_target_id;
  END IF;
  -- The existing triggers should map both role records to one person contact.
  IF NOT EXISTS (SELECT 1 FROM public.party_contact_sources ps
    WHERE ps.source_table=v_target_table AND ps.source_id=v_target_id
      AND ps.party_contact_id=v_party_contact_id AND ps.status='active') THEN
    RAISE EXCEPTION 'Capacity assignment did not preserve the person contact mapping';
  END IF;
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'person_contact.capacity_assigned',
    'person_contact',v_party_contact_id::text,
    jsonb_build_object('person_id',p_person_id,'source_table',p_source_table,
      'source_id',p_source_id,'target_table',v_target_table,
      'target_id',v_target_id,'reason',btrim(p_reason)));
  RETURN v_target_id;
END;
$$;


--
-- Name: issue19_available_member_practitioners(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_available_member_practitioners(p_actor_email text, p_person_id uuid) RETURNS TABLE(practitioner_person_id uuid, display_name text, account_email text, has_active_membership boolean, already_assigned boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT practitioner.person_id,practitioner.display_name,account.email,
  EXISTS (SELECT 1 FROM public.members m
    WHERE m.person_id=practitioner.person_id AND m.status='active'),
  EXISTS (SELECT 1 FROM public.member_practitioner_assignments assignment
    WHERE assignment.member_id=state.member_id
      AND assignment.practitioner_person_id=practitioner.person_id
      AND assignment.status='active')
FROM public.issue19_person_member_operations_state(
  p_actor_email,p_person_id) state
JOIN public.person_roles role ON role.role_key='practitioner'
JOIN public.people practitioner ON practitioner.person_id=role.person_id
LEFT JOIN public.person_app_accounts account
  ON account.person_id=practitioner.person_id AND account.status='active'
WHERE state.can_manage AND state.membership_status='active'
ORDER BY practitioner.display_name,practitioner.person_id;
$$;


--
-- Name: issue19_contribution_history(text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_contribution_history(p_actor_email text, p_party_kind text, p_party_id uuid) RETURNS TABLE(donation_id uuid, donation_date timestamp with time zone, amount_cents integer, currency text, provider text, provider_reference text, status text, created_at timestamp with time zone)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT d.donation_id,
  COALESCE(d.donated_at,d.created_at) AS donation_date,
  d.amount_cents,d.currency,d.provider,d.provider_reference,d.status,d.created_at
FROM public.issue19_directory_entries(p_actor_email) visible
JOIN public.contributors c ON c.contributor_id=visible.contributor_id
JOIN public.donations d ON d.contributor_id=c.contributor_id
WHERE visible.party_kind=p_party_kind AND visible.party_id=p_party_id
  AND visible.can_view_contributions
ORDER BY COALESCE(d.donated_at,d.created_at) DESC,d.donation_id;
$$;


--
-- Name: FUNCTION issue19_contribution_history(p_actor_email text, p_party_kind text, p_party_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_contribution_history(p_actor_email text, p_party_kind text, p_party_id uuid) IS 'Contributor-attributed donation history filtered through Issue #19 directory contribution scope.';


--
-- Name: issue19_contributor_addresses(text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_contributor_addresses(p_actor_email text, p_party_kind text, p_party_id uuid) RETURNS TABLE(address_id uuid, address_type text, address_1 text, address_2 text, city text, state text, postal_code text, country text, is_primary boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT a.contributor_address_id,a.address_type,a.address_1,a.address_2,
  a.city,a.state,a.postal_code,a.country,a.is_primary
FROM public.contributors c JOIN public.contributor_addresses a
  ON a.contributor_id=c.contributor_id AND a.status='active'
WHERE c.status='active'
  AND ((p_party_kind='individual' AND c.person_id=p_party_id)
    OR (p_party_kind='organization' AND c.organization_id=p_party_id))
  AND public.issue19_has_role(p_actor_email,'donations_reviewer')
ORDER BY a.is_primary DESC,a.created_at,a.contributor_address_id;
$$;


--
-- Name: issue19_contributor_contacts(text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_contributor_contacts(p_actor_email text, p_party_kind text, p_party_id uuid) RETURNS TABLE(contact_id uuid, contact_kind text, contact_value text, is_primary boolean, is_verified boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
WITH owned AS (
  SELECT c.contributor_id
  FROM public.contributors c
  WHERE c.status = 'active'
    AND ((p_party_kind = 'individual' AND c.person_id = p_party_id)
      OR (p_party_kind = 'organization' AND c.organization_id = p_party_id))
    AND public.issue19_has_role(p_actor_email, 'donations_reviewer')
)
SELECT e.contributor_email_id, 'email'::text, e.email,
  e.is_primary, e.is_verified
FROM owned JOIN public.contributor_emails e USING (contributor_id)
WHERE e.status = 'active'
UNION ALL
SELECT p.contributor_phone_id, 'phone'::text, p.phone,
  p.is_primary, p.is_verified
FROM owned JOIN public.contributor_phones p USING (contributor_id)
WHERE p.status = 'active';
$$;


--
-- Name: issue19_contributor_provider_identities(text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_contributor_provider_identities(p_actor_email text, p_party_kind text, p_party_id uuid) RETURNS TABLE(contributor_external_identity_id uuid, provider text, provider_identity text, status text, source text, created_at timestamp with time zone)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT x.contributor_external_identity_id,x.provider,x.provider_identity,
  x.status,x.source,x.created_at
FROM public.issue19_directory_entries(p_actor_email) visible
JOIN public.contributors c ON c.contributor_id=visible.contributor_id
JOIN public.contributor_external_identities x
  ON x.contributor_id=c.contributor_id
WHERE visible.party_kind=p_party_kind AND visible.party_id=p_party_id
  AND visible.can_view_contributions
ORDER BY (x.status='active') DESC,x.provider,x.created_at,x.contributor_external_identity_id;
$$;


--
-- Name: FUNCTION issue19_contributor_provider_identities(p_actor_email text, p_party_kind text, p_party_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_contributor_provider_identities(p_actor_email text, p_party_kind text, p_party_id uuid) IS 'Contributor external identities filtered through Issue #19 directory contribution scope.';


--
-- Name: issue19_contributor_status_state(text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_contributor_status_state(p_actor_email text, p_party_kind text, p_party_id uuid) RETURNS TABLE(contributor_id uuid, current_status text, can_archive boolean, can_reactivate boolean, status_note text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT c.contributor_id,c.status,
  c.status='active',c.status='archived',
  CASE c.status
    WHEN 'active' THEN 'Active contributor. Archive to stop future use while retaining history.'
    WHEN 'archived' THEN 'Archived contributor. Reactivate to use this contributor again.'
    ELSE 'Merged contributors cannot be changed from this profile.' END
FROM public.issue19_directory_entries(p_actor_email) visible
JOIN public.contributors c ON c.contributor_id=visible.contributor_id
WHERE visible.party_kind=p_party_kind AND visible.party_id=p_party_id
  AND public.issue19_has_role(p_actor_email,'directory_manager')
  AND public.issue19_has_role(p_actor_email,'donations_reviewer');
$$;


--
-- Name: issue19_create_contributor(text, text, text, text, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_create_contributor(p_actor_email text, p_party_kind text, p_first_name text, p_last_name text, p_organization_name text, p_email text, p_phone text, p_reason text) RETURNS TABLE(party_kind text, party_id uuid, contributor_id uuid)
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_person_id uuid;
  v_organization_id uuid;
  v_contributor_id uuid;
  v_first_name text := NULLIF(btrim(p_first_name), '');
  v_last_name text := NULLIF(btrim(p_last_name), '');
  v_org_name text := NULLIF(btrim(p_organization_name), '');
  v_email text := NULLIF(lower(btrim(p_email)), '');
  v_phone text := NULLIF(btrim(p_phone), '');
  v_normalized_phone text := NULLIF(public.normalize_us_phone(p_phone), '');
  v_collision text;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'donations_reviewer') THEN
    RAISE EXCEPTION 'Donations reviewer permission required';
  END IF;
  IF NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'A reason is required';
  END IF;
  IF p_party_kind NOT IN ('individual','organization') THEN
    RAISE EXCEPTION 'Select individual or organization';
  END IF;
  IF (p_party_kind = 'individual' AND (v_first_name IS NULL OR v_last_name IS NULL))
    OR (p_party_kind = 'organization' AND v_org_name IS NULL) THEN
    RAISE EXCEPTION 'Individual first/last name or company name is required';
  END IF;
  IF v_email IS NOT NULL AND (position('@' in v_email) < 2
      OR v_email ~ '[[:space:]]') THEN
    RAISE EXCEPTION 'Enter a valid contact email';
  END IF;
  IF v_phone IS NOT NULL AND
     (v_normalized_phone IS NULL OR length(v_normalized_phone) <> 10) THEN
    RAISE EXCEPTION 'Enter a ten-digit phone number';
  END IF;

  -- The same contact can legitimately belong to a household/company, but it
  -- must be reviewed before creating a separate identity. Leave either field
  -- blank to create a known distinct party with a shared contact later.
  LOCK TABLE public.people, public.organizations, public.members,
    public.contributors, public.party_contacts, public.member_emails,
    public.member_phones, public.contributor_emails,
    public.contributor_phones IN SHARE ROW EXCLUSIVE MODE;
  v_collision := public.application_identity_collision_message(p_actor_email,v_email,v_phone);
  IF v_collision IS NOT NULL THEN
    RAISE EXCEPTION 'Contact is already in use; review the Directory before creating a new identity. %', v_collision;
  END IF;

  IF p_party_kind = 'individual' THEN
    INSERT INTO public.people(display_name,first_name,last_name)
    VALUES (concat_ws(' ',v_first_name,v_last_name),v_first_name,v_last_name)
    RETURNING person_id INTO v_person_id;
  ELSE
    INSERT INTO public.organizations(organization_name)
    VALUES (v_org_name) RETURNING organization_id INTO v_organization_id;
  END IF;
  INSERT INTO public.contributors(contributor_type,person_id,organization_id,source,notes)
  VALUES (p_party_kind,v_person_id,v_organization_id,
    'directory_intake',NULLIF(btrim(p_reason),''))
  RETURNING contributors.contributor_id INTO v_contributor_id;
  IF v_email IS NOT NULL THEN
    INSERT INTO public.contributor_emails(contributor_id,email,is_primary,source)
    VALUES (v_contributor_id,v_email,true,'directory_intake');
  END IF;
  IF v_phone IS NOT NULL THEN
    INSERT INTO public.contributor_phones(contributor_id,phone,is_primary,source)
    VALUES (v_contributor_id,v_phone,true,'directory_intake');
  END IF;
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'contributor.created_from_directory',
    'contributor',v_contributor_id::text,
    jsonb_build_object('party_kind',p_party_kind,
      'party_id',COALESCE(v_person_id,v_organization_id),
      'reason',btrim(p_reason)));
  party_kind := p_party_kind;
  party_id := COALESCE(v_person_id,v_organization_id);
  contributor_id := v_contributor_id;
  RETURN NEXT;
END;
$$;


--
-- Name: issue19_create_member_agreement(text, uuid, uuid, uuid, text, text, jsonb, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_create_member_agreement(p_actor_email text, p_member_id uuid, p_practitioner_person_id uuid, p_agreement_template_id uuid, p_signature_method text, p_status text, p_evidence jsonb DEFAULT '[]'::jsonb, p_member_email_id uuid DEFAULT NULL::uuid) RETURNS TABLE(member_agreement_id uuid, practitioner_person_id uuid, facilitator_id uuid)
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_actor record;
  v_legacy_member_id uuid;
  v_agreement_id uuid;
  v_method text := lower(NULLIF(btrim(p_signature_method),''));
  v_status text := lower(NULLIF(btrim(p_status),''));
BEGIN
  SELECT * INTO v_actor FROM public.issue19_current_release_actor(p_actor_email);
  IF v_actor.person_id IS NULL
     OR (NOT v_actor.is_practitioner AND NOT v_actor.is_document_reviewer) THEN
    RAISE EXCEPTION 'Practitioner appointment or document reviewer permission required to create a member agreement';
  END IF;
  IF p_member_id IS NULL OR p_practitioner_person_id IS NULL
     OR v_method IS NULL OR v_status IS NULL THEN
    RAISE EXCEPTION 'Member, practitioner, signature method, and status are required';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.members
      WHERE member_id=p_member_id AND status='active') THEN
    RAISE EXCEPTION 'An active membership is required for a member agreement';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.issue19_release_practitioners(
      p_actor_email,p_member_id) available
      WHERE available.practitioner_person_id=p_practitioner_person_id)
     AND NOT (
       v_actor.is_document_reviewer
       AND EXISTS (
         SELECT 1
         FROM public.member_practitioner_assignments assignment
         JOIN public.person_roles role
           ON role.person_id=assignment.practitioner_person_id
          AND role.role_key='practitioner'
         WHERE assignment.member_id=p_member_id
           AND assignment.practitioner_person_id=p_practitioner_person_id
           AND assignment.status='active'
       )
     ) THEN
    RAISE EXCEPTION 'Selected practitioner is not available for this member';
  END IF;
  IF (v_method='documenso' AND v_status<>'pending_email_send')
     OR (v_method='paper' AND v_status<>'pending_review')
     OR v_method NOT IN ('documenso','paper') THEN
    RAISE EXCEPTION 'Unsupported agreement signature method/status transition';
  END IF;
  IF v_method='documenso' AND p_agreement_template_id IS NULL THEN
    RAISE EXCEPTION 'A template is required for a Documenso agreement';
  END IF;
  IF p_agreement_template_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.agreement_templates
      WHERE agreement_template_id=p_agreement_template_id AND active) THEN
    RAISE EXCEPTION 'Selected agreement template is not active';
  END IF;
  IF p_member_email_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.member_emails
      WHERE member_email_id=p_member_email_id AND member_id=p_member_id
        AND COALESCE(status,'active')='active') THEN
    RAISE EXCEPTION 'Selected member email is not active for this member';
  END IF;

  SELECT member_id INTO v_legacy_member_id FROM public.members
  WHERE person_id=p_practitioner_person_id
  ORDER BY (status='active') DESC,created_at DESC LIMIT 1;

  INSERT INTO public.member_agreements(
    member_id,practitioner_person_id,facilitator_id,
    agreement_template_id,signature_method,status,evidence,member_email_id)
  VALUES (p_member_id,p_practitioner_person_id,v_legacy_member_id,
    p_agreement_template_id,v_method,v_status,
    COALESCE(p_evidence,'[]'::jsonb),p_member_email_id)
  RETURNING public.member_agreements.member_agreement_id
    INTO v_agreement_id;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),
    'member_agreement.practitioner_attributed','member_agreement',
    v_agreement_id::text,jsonb_build_object(
      'member_id',p_member_id,
      'practitioner_person_id',p_practitioner_person_id,
      'legacy_facilitator_member_id',v_legacy_member_id,
      'agreement_template_id',p_agreement_template_id,
      'signature_method',v_method,'status',v_status));

  RETURN QUERY SELECT v_agreement_id,p_practitioner_person_id,
    v_legacy_member_id;
END;
$$;


--
-- Name: FUNCTION issue19_create_member_agreement(p_actor_email text, p_member_id uuid, p_practitioner_person_id uuid, p_agreement_template_id uuid, p_signature_method text, p_status text, p_evidence jsonb, p_member_email_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_create_member_agreement(p_actor_email text, p_member_id uuid, p_practitioner_person_id uuid, p_agreement_template_id uuid, p_signature_method text, p_status text, p_evidence jsonb, p_member_email_id uuid) IS 'Creates a guarded member agreement using the assigned canonical practitioner person.';


--
-- Name: issue19_current_release_actor(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_current_release_actor(p_actor_email text) RETURNS TABLE(person_id uuid, member_id uuid, display_name text, first_name text, last_name text, email text, is_practitioner boolean, is_document_reviewer boolean, is_donations_reviewer boolean, practitioner_singular_label text, practitioner_plural_label text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT account.person_id,
  (SELECT m.member_id FROM public.members m
    WHERE m.person_id=account.person_id
    ORDER BY (m.status='active') DESC,m.created_at DESC LIMIT 1),
  person.display_name,person.first_name,person.last_name,account.email,
  public.issue19_has_role(p_actor_email,'practitioner'),
  public.issue19_has_role(p_actor_email,'document_reviewer'),
  public.issue19_has_role(p_actor_email,'donations_reviewer'),
  COALESCE(term.singular_label,'Practitioner'),
  COALESCE(term.plural_label,'Practitioners')
FROM public.person_app_accounts account
JOIN public.people person ON person.person_id=account.person_id
LEFT JOIN public.issue20_organization_terminology() term
  ON term.concept_key='practitioner'
WHERE account.status='active'
  AND account.email_normalized=lower(btrim(p_actor_email));
$$;


--
-- Name: issue19_directory_contacts(text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_directory_contacts(p_actor_email text, p_party_kind text, p_party_id uuid) RETURNS TABLE(contact_kind text, contact_detail text, purpose text, is_primary boolean, is_verified boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT DISTINCT pc.contact_kind,
  CASE WHEN pc.contact_kind = 'address'
    THEN concat_ws(', ', NULLIF(concat_ws(' ',pc.address_1,pc.address_2),''),
      pc.city, pc.state, pc.postal_code, pc.country)
    ELSE pc.contact_value END AS contact_detail,
  CASE WHEN ps.source_table LIKE 'member_%' THEN 'membership'::text
    ELSE 'contributions'::text END AS purpose,
  ps.is_primary, ps.is_verified
FROM public.issue19_directory_entries(p_actor_email) visible
JOIN public.party_contacts pc
  ON (visible.party_kind = 'individual' AND pc.person_id = visible.party_id)
  OR (visible.party_kind = 'organization' AND pc.organization_id = visible.party_id)
JOIN public.party_contact_sources ps ON ps.party_contact_id = pc.party_contact_id
WHERE visible.party_kind = p_party_kind AND visible.party_id = p_party_id
  AND pc.status = 'active' AND ps.status = 'active'
  AND ((ps.source_table LIKE 'member_%' AND visible.can_view_membership)
    OR (ps.source_table LIKE 'contributor_%' AND visible.can_view_contributions))
ORDER BY contact_kind, contact_detail, purpose, is_primary DESC;
$$;


--
-- Name: FUNCTION issue19_directory_contacts(p_actor_email text, p_party_kind text, p_party_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_directory_contacts(p_actor_email text, p_party_kind text, p_party_id uuid) IS 'Contact details filtered by the same party and member/contributor scope as the Appsmith directory.';


--
-- Name: issue19_directory_entries(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_directory_entries(p_actor_email text) RETURNS TABLE(party_kind text, party_id uuid, display_name text, member_id uuid, contributor_id uuid, membership_status text, contributor_status text, email text, phone text, created_at timestamp with time zone, can_view_membership boolean, can_view_contributions boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
WITH actor AS (
  SELECT account.person_id,
    public.issue19_has_role(p_actor_email,'document_reviewer') AS can_member,
    public.issue19_has_role(p_actor_email,'donations_reviewer') AS can_donor,
    public.issue19_has_role(p_actor_email,'directory_manager') AS can_manage,
    public.issue19_has_role(p_actor_email,'practitioner') AS is_practitioner
  FROM public.person_app_accounts account
  WHERE account.status='active'
    AND account.email_normalized=lower(btrim(p_actor_email))
), people_scope AS (
  SELECT p.person_id,p.display_name,p.created_at,
    m.member_id AS actual_member_id,c.contributor_id AS actual_contributor_id,
    m.status AS actual_membership_status,c.status AS actual_contributor_status,
    (m.member_id IS NOT NULL AND
      (a.can_member OR a.can_manage OR p.person_id=a.person_id
       OR (a.is_practitioner AND EXISTS (
        SELECT 1 FROM public.member_practitioner_assignments assignment
        WHERE assignment.member_id=m.member_id
          AND assignment.practitioner_person_id=a.person_id
          AND assignment.status='active')))) AS may_view_member,
    (c.contributor_id IS NOT NULL AND (
      (c.status='active' AND (a.can_donor OR a.can_manage
       OR (a.is_practitioner AND EXISTS (
        SELECT 1 FROM public.contributor_member_links link
        JOIN public.member_practitioner_assignments assignment
          ON assignment.member_id=link.member_id
        WHERE link.contributor_id=c.contributor_id AND link.status='active'
          AND assignment.practitioner_person_id=a.person_id
          AND assignment.status='active'))))
      OR (c.status='archived' AND a.can_donor AND a.can_manage)
    )) AS may_view_donor,
    (a.can_manage OR a.person_id=p.person_id) AS may_view_person
  FROM public.people p CROSS JOIN actor a
  LEFT JOIN public.members m ON m.person_id=p.person_id AND m.status='active'
  LEFT JOIN public.contributors c ON c.person_id=p.person_id
    AND c.status IN ('active','archived')
), org_scope AS (
  SELECT o.organization_id,o.organization_name,o.created_at,
    c.contributor_id,c.status AS contributor_status
  FROM public.organizations o
  JOIN public.contributors c ON c.organization_id=o.organization_id
    AND c.status IN ('active','archived')
  CROSS JOIN actor a
  WHERE (c.status='active' AND (a.can_donor OR a.can_manage))
     OR (c.status='archived' AND a.can_donor AND a.can_manage)
), visible AS (
  SELECT 'individual'::text AS kind,s.person_id AS id,
    s.display_name AS name,s.created_at,
    CASE WHEN s.may_view_member THEN s.actual_member_id END AS member_id,
    CASE WHEN s.may_view_donor THEN s.actual_contributor_id END AS contributor_id,
    CASE WHEN s.may_view_member THEN s.actual_membership_status END AS membership_status,
    CASE WHEN s.may_view_donor THEN s.actual_contributor_status END AS contributor_status,
    s.may_view_member AS can_member,s.may_view_donor AS can_donor
  FROM people_scope s
  WHERE s.may_view_member OR s.may_view_donor OR s.may_view_person
  UNION ALL
  SELECT 'organization',s.organization_id,s.organization_name,s.created_at,
    NULL::uuid,s.contributor_id,NULL::text,s.contributor_status,false,true
  FROM org_scope s
)
SELECT v.kind,v.id,v.name,v.member_id,v.contributor_id,
  v.membership_status,v.contributor_status,
  (SELECT pc.contact_value FROM public.party_contacts pc
    JOIN public.party_contact_sources ps
      ON ps.party_contact_id=pc.party_contact_id
    WHERE pc.status='active' AND pc.contact_kind='email'
      AND ((v.kind='individual' AND pc.person_id=v.id)
        OR (v.kind='organization' AND pc.organization_id=v.id))
      AND ps.status='active'
      AND ((ps.source_table='member_emails' AND v.can_member)
        OR (ps.source_table='contributor_emails' AND v.can_donor))
    ORDER BY ps.is_primary DESC,ps.created_at,ps.source_id LIMIT 1),
  (SELECT pc.contact_value FROM public.party_contacts pc
    JOIN public.party_contact_sources ps
      ON ps.party_contact_id=pc.party_contact_id
    WHERE pc.status='active' AND pc.contact_kind='phone'
      AND ((v.kind='individual' AND pc.person_id=v.id)
        OR (v.kind='organization' AND pc.organization_id=v.id))
      AND ps.status='active'
      AND ((ps.source_table='member_phones' AND v.can_member)
        OR (ps.source_table='contributor_phones' AND v.can_donor))
    ORDER BY ps.is_primary DESC,ps.created_at,ps.source_id LIMIT 1),
  v.created_at,v.can_member,v.can_donor
FROM visible v;
$$;


--
-- Name: FUNCTION issue19_directory_entries(p_actor_email text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_directory_entries(p_actor_email text) IS 'Read-only Appsmith directory projection for the current email-based facilitator/reviewer account model. The trusted Appsmith user email is supplied by the application.';


--
-- Name: issue19_enable_person_contributor(text, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_enable_person_contributor(p_actor_email text, p_person_id uuid, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE v_contributor_id uuid;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'donations_reviewer')
     OR NOT public.issue19_has_role(p_actor_email, 'directory_manager') THEN
    RAISE EXCEPTION 'Directory manager and donations reviewer permissions required';
  END IF;
  IF p_person_id IS NULL OR NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Select an individual and enter a reason';
  END IF;
  PERFORM 1 FROM public.people WHERE person_id = p_person_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Person not found'; END IF;
  IF EXISTS (SELECT 1 FROM public.contributors
    WHERE person_id = p_person_id) THEN
    RAISE EXCEPTION 'This person already has a contributor record; review its status';
  END IF;
  INSERT INTO public.contributors(contributor_type,person_id,source,notes)
  VALUES ('individual',p_person_id,'directory_profile',btrim(p_reason))
  RETURNING contributors.contributor_id INTO v_contributor_id;
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'contributor.enabled_for_person',
    'contributor',v_contributor_id::text,
    jsonb_build_object('person_id',p_person_id,'reason',btrim(p_reason)));
  RETURN v_contributor_id;
END;
$$;


--
-- Name: issue19_enable_person_membership(text, uuid, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_enable_person_membership(p_actor_email text, p_person_id uuid, p_first_name text, p_last_name text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member_id uuid;
  v_contributor_id uuid;
  v_actor_member_id uuid;
  v_person public.people%ROWTYPE;
  v_first_name text := NULLIF(btrim(p_first_name), '');
  v_last_name text := NULLIF(btrim(p_last_name), '');
  v_completed_name boolean := false;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'document_reviewer')
     OR NOT public.issue19_has_role(p_actor_email, 'directory_manager') THEN
    RAISE EXCEPTION 'Directory manager and document reviewer permissions required';
  END IF;
  IF p_person_id IS NULL OR NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Select an individual and enter a reason';
  END IF;

  SELECT * INTO v_person FROM public.people
  WHERE person_id=p_person_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Person not found'; END IF;
  IF v_first_name IS NULL OR v_last_name IS NULL THEN
    RAISE EXCEPTION 'Reviewed first and last name are required for membership';
  END IF;
  -- An archived membership has its own agreements/history. Do not create a
  -- second member ID for that person or silently reactivate the old record.
  IF EXISTS (SELECT 1 FROM public.members WHERE person_id=p_person_id) THEN
    RAISE EXCEPTION 'This person already has a membership record; review its status';
  END IF;
  IF (NULLIF(btrim(v_person.first_name),'') IS NOT NULL
      AND v_person.first_name IS DISTINCT FROM v_first_name)
    OR (NULLIF(btrim(v_person.last_name),'') IS NOT NULL
      AND v_person.last_name IS DISTINCT FROM v_last_name) THEN
    RAISE EXCEPTION 'The supplied name differs from this person; review identity separately';
  END IF;
  v_completed_name := NULLIF(btrim(v_person.first_name),'') IS NULL
    OR NULLIF(btrim(v_person.last_name),'') IS NULL;
  IF v_completed_name THEN
    UPDATE public.people SET first_name=v_first_name,last_name=v_last_name,
      display_name=concat_ws(' ',v_first_name,v_last_name),updated_at=now()
    WHERE person_id=p_person_id;
  END IF;
  SELECT m.member_id INTO v_actor_member_id
  FROM public.person_app_accounts a JOIN public.members m
    ON m.person_id=a.person_id AND m.status='active'
  WHERE a.status='active'
    AND a.email_normalized=lower(btrim(p_actor_email));
  INSERT INTO public.members(person_id,notes)
  VALUES (p_person_id,'Created from existing person for Issue #19: ' || btrim(p_reason))
  RETURNING member_id INTO v_member_id;

  -- Link an existing individual contributor for identity compatibility.
  -- Its historical donations remain contributor-owned with their original
  -- member_id values; membership does not rewrite donor history.
  SELECT c.contributor_id INTO v_contributor_id
  FROM public.contributors c
  WHERE c.person_id=p_person_id AND c.status='active';
  IF v_contributor_id IS NOT NULL THEN
    INSERT INTO public.contributor_member_links
      (contributor_id,member_id,status,linked_by,link_reason)
    VALUES (v_contributor_id,v_member_id,'active',v_actor_member_id,
      'Membership enabled for existing person: ' || btrim(p_reason));
  END IF;
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'membership.enabled_for_person',
    'member',v_member_id::text,
    jsonb_build_object('person_id',p_person_id,
      'contributor_id',v_contributor_id,'reason',btrim(p_reason),
      'completed_name',v_completed_name,
      'previous_display_name',CASE WHEN v_completed_name
        THEN v_person.display_name ELSE NULL END));
  RETURN v_member_id;
END;
$$;


--
-- Name: issue19_end_member_practitioner(text, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_end_member_practitioner(p_actor_email text, p_person_id uuid, p_assignment_id uuid, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_actor_person_id uuid;
  v_member_id uuid;
  v_practitioner_person_id uuid;
  v_practitioner_member_id uuid;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'document_reviewer') THEN
    RAISE EXCEPTION 'Document reviewer permission required';
  END IF;
  IF p_person_id IS NULL OR p_assignment_id IS NULL
     OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Select an active assignment and enter a reason';
  END IF;
  SELECT account.person_id INTO v_actor_person_id
  FROM public.person_app_accounts account
  WHERE account.status='active'
    AND account.email_normalized=lower(btrim(p_actor_email));
  SELECT assignment.member_id,assignment.practitioner_person_id
    INTO v_member_id,v_practitioner_person_id
  FROM public.member_practitioner_assignments assignment
  JOIN public.members member ON member.member_id=assignment.member_id
  WHERE assignment.member_practitioner_assignment_id=p_assignment_id
    AND member.person_id=p_person_id AND assignment.status='active'
  FOR UPDATE OF assignment;
  IF v_member_id IS NULL THEN
    RAISE EXCEPTION 'Active practitioner assignment not found for this member';
  END IF;

  UPDATE public.member_practitioner_assignments SET status='inactive',
    ended_at=now(),ended_by_person_id=v_actor_person_id,
    end_reason=btrim(p_reason),updated_at=now()
  WHERE member_practitioner_assignment_id=p_assignment_id;

  SELECT m.member_id INTO v_practitioner_member_id FROM public.members m
  WHERE m.person_id=v_practitioner_person_id
  ORDER BY (m.status='active') DESC,m.created_at DESC LIMIT 1;
  IF v_practitioner_member_id IS NOT NULL THEN
    UPDATE public.member_facilitators SET status='inactive',updated_at=now(),
      notes=concat_ws(E'\n',NULLIF(notes,''),
        'Ended from Individual Profile: ' || btrim(p_reason))
    WHERE member_id=v_member_id AND facilitator_id=v_practitioner_member_id
      AND status='active';
  END IF;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'member_practitioner.ended',
    'member_practitioner_assignment',p_assignment_id::text,
    jsonb_build_object('member_id',v_member_id,'member_person_id',p_person_id,
      'practitioner_person_id',v_practitioner_person_id,
      'reason',btrim(p_reason)));
  RETURN p_assignment_id;
END;
$$;


--
-- Name: FUNCTION issue19_end_member_practitioner(p_actor_email text, p_person_id uuid, p_assignment_id uuid, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_end_member_practitioner(p_actor_email text, p_person_id uuid, p_assignment_id uuid, p_reason text) IS 'Ends a canonical practitioner assignment without removing the practitioner role or changing membership/contributor capacity.';


--
-- Name: issue19_end_person_membership(text, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_end_person_membership(p_actor_email text, p_person_id uuid, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member public.members%ROWTYPE;
  v_contributor_id uuid;
  v_actor_member_id uuid;
  v_links_ended integer;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'directory_manager')
     OR NOT public.issue19_has_role(p_actor_email,'document_reviewer') THEN
    RAISE EXCEPTION 'Directory manager and document reviewer permissions required';
  END IF;
  IF p_person_id IS NULL OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Select an individual and enter a reason';
  END IF;
  PERFORM 1 FROM public.people WHERE person_id=p_person_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Person not found'; END IF;
  SELECT * INTO v_member FROM public.members
  WHERE person_id=p_person_id AND status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This person has no active membership'; END IF;

  -- Contributor capacity is optional. Lock and preserve it when present, but
  -- never create one merely because membership is ending.
  SELECT c.contributor_id INTO v_contributor_id FROM public.contributors c
  WHERE c.person_id=p_person_id AND c.contributor_type='individual'
    AND c.status='active'
  ORDER BY c.created_at,c.contributor_id
  LIMIT 1 FOR UPDATE;

  IF EXISTS (SELECT 1 FROM public.person_roles r WHERE r.person_id=p_person_id)
    OR v_member.is_facilitator OR v_member.is_document_reviewer
    OR v_member.is_donations_reviewer
    OR EXISTS (SELECT 1 FROM public.member_facilitators f
      WHERE f.facilitator_id=v_member.member_id AND f.status='active') THEN
    RAISE EXCEPTION 'Reassign active facilitator work and remove appointments and permissions before ending membership';
  END IF;
  IF EXISTS (SELECT 1 FROM public.member_agreements a
    WHERE a.member_id=v_member.member_id AND a.status IN
      ('pending_review','pending_email_send','pending_signature')) THEN
    RAISE EXCEPTION 'Resolve pending membership agreements before ending membership';
  END IF;

  SELECT m.member_id INTO v_actor_member_id
  FROM public.person_app_accounts account
  JOIN public.members m ON m.person_id=account.person_id AND m.status='active'
  WHERE account.status='active'
    AND account.email_normalized=lower(btrim(p_actor_email));

  UPDATE public.contributor_member_links link SET status='ended',
    ended_at=now(), ended_by=v_actor_member_id,
    end_reason='Membership ended: ' || btrim(p_reason), updated_at=now()
  WHERE link.member_id=v_member.member_id AND link.status='active';
  GET DIAGNOSTICS v_links_ended = ROW_COUNT;

  UPDATE public.members SET status='inactive', updated_at=now(),
    membership_ended_at=now(), membership_ended_by=lower(btrim(p_actor_email)),
    membership_end_reason=btrim(p_reason)
  WHERE member_id=v_member.member_id;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'membership.ended_for_person',
    'member',v_member.member_id::text,
    jsonb_build_object('person_id',p_person_id,
      'contributor_id',v_contributor_id,
      'had_active_contributor',v_contributor_id IS NOT NULL,
      'reason',btrim(p_reason),'links_ended',v_links_ended));
  RETURN v_member.member_id;
END;
$$;


--
-- Name: FUNCTION issue19_end_person_membership(p_actor_email text, p_person_id uuid, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_end_person_membership(p_actor_email text, p_person_id uuid, p_reason text) IS 'Ends membership without creating, requiring, archiving, or otherwise changing contributor capacity; any active member/contributor link is ended.';


--
-- Name: issue19_former_member_contacts(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_former_member_contacts(p_actor_email text, p_person_id uuid) RETURNS TABLE(contact_kind text, contact_detail text, purpose text, is_primary boolean, is_verified boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT DISTINCT pc.contact_kind,
  CASE WHEN pc.contact_kind='address' THEN concat_ws(', ',
    NULLIF(concat_ws(' ',pc.address_1,pc.address_2),''),
    pc.city,pc.state,pc.postal_code,pc.country)
    ELSE pc.contact_value END AS contact_detail,
  'former membership'::text AS purpose, ps.is_primary, ps.is_verified
FROM public.party_contacts pc
JOIN public.party_contact_sources ps ON ps.party_contact_id=pc.party_contact_id
WHERE pc.person_id=p_person_id AND pc.status='active' AND ps.status='active'
  AND ps.source_table IN ('member_emails','member_phones','member_addresses')
  AND public.issue19_has_role(p_actor_email,'directory_manager')
  AND public.issue19_has_role(p_actor_email,'document_reviewer')
  AND EXISTS (SELECT 1 FROM public.members m
    WHERE m.person_id=p_person_id AND m.status='inactive'
      AND (ps.source_table='member_emails' AND EXISTS (
        SELECT 1 FROM public.member_emails e
        WHERE e.member_email_id=ps.source_id AND e.member_id=m.member_id AND e.status='active')
        OR ps.source_table='member_phones' AND EXISTS (
        SELECT 1 FROM public.member_phones x
        WHERE x.member_phone_id=ps.source_id AND x.member_id=m.member_id AND x.status='active')
        OR ps.source_table='member_addresses' AND EXISTS (
        SELECT 1 FROM public.member_addresses a
        WHERE a.member_address_id=ps.source_id AND a.member_id=m.member_id AND a.status='active')))
ORDER BY contact_kind,contact_detail,purpose,is_primary DESC;
$$;


--
-- Name: FUNCTION issue19_former_member_contacts(p_actor_email text, p_person_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_former_member_contacts(p_actor_email text, p_person_id uuid) IS 'Restricted read-only projection of active contact sources on an ended membership.';


--
-- Name: issue19_guard_practitioner_role_removal(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_guard_practitioner_role_removal() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  IF OLD.role_key='practitioner' AND (
      EXISTS (SELECT 1 FROM public.member_practitioner_assignments assignment
        WHERE assignment.practitioner_person_id=OLD.person_id
          AND assignment.status='active')
      OR EXISTS (SELECT 1
        FROM public.practitioner_storage_location_access location_access
        WHERE location_access.practitioner_person_id=OLD.person_id
          AND location_access.status='active')) THEN
    RAISE EXCEPTION 'End active practitioner assignments and storage access before removing the practitioner appointment';
  END IF;
  RETURN OLD;
END;
$$;


--
-- Name: issue19_has_role(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_has_role(p_actor_email text, p_role_key text) RETURNS boolean
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT EXISTS (
  SELECT 1 FROM public.person_app_accounts account
  JOIN public.person_roles role ON role.person_id = account.person_id
  WHERE account.email_normalized = lower(btrim(p_actor_email))
    AND account.status = 'active' AND role.role_key = p_role_key
);
$$;


--
-- Name: issue19_party_identity_state(text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_party_identity_state(p_actor_email text, p_party_kind text, p_party_id uuid) RETURNS TABLE(party_kind text, party_id uuid, display_name text, first_name text, last_name text, date_of_birth date, identity_version text, can_edit boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT 'individual'::text,p.person_id,p.display_name,p.first_name,p.last_name,
  p.date_of_birth,
  md5(jsonb_build_array(p.display_name,p.first_name,p.last_name,p.date_of_birth)::text),
  true
FROM public.issue19_directory_entries(p_actor_email) visible
JOIN public.people p ON p.person_id=visible.party_id
WHERE p_party_kind='individual' AND visible.party_kind='individual'
  AND visible.party_id=p_party_id
  AND public.issue19_has_role(p_actor_email,'directory_manager')
UNION ALL
SELECT 'organization',o.organization_id,o.organization_name,NULL::text,NULL::text,
  NULL::date,md5(jsonb_build_array(o.organization_name)::text),true
FROM public.issue19_directory_entries(p_actor_email) visible
JOIN public.organizations o ON o.organization_id=visible.party_id
WHERE p_party_kind='organization' AND visible.party_kind='organization'
  AND visible.party_id=p_party_id
  AND public.issue19_has_role(p_actor_email,'directory_manager');
$$;


--
-- Name: FUNCTION issue19_party_identity_state(p_actor_email text, p_party_kind text, p_party_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_party_identity_state(p_actor_email text, p_party_kind text, p_party_id uuid) IS 'Returns canonical identity fields only to a directory manager who can reach the profile.';


--
-- Name: issue19_person_member_agreements(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_person_member_agreements(p_actor_email text, p_person_id uuid) RETURNS TABLE(member_id uuid, membership_status text, member_agreement_id uuid, created_at timestamp with time zone, template_name text, agreement_scope text, agreement_status text, signature_method text, member_signed_at timestamp with time zone, practitioner_signed_at timestamp with time zone, evidence_attached boolean, review_notes text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT state.member_id,state.membership_status,
  agreement.member_agreement_id,agreement.created_at,
  COALESCE(template.name,'Paper agreement - no template'),
  COALESCE(array_to_string(template.required_for,', '),''),
  agreement.status,agreement.signature_method,
  agreement.member_signed_at,agreement.facilitator_signed_at,
  agreement.evidence IS NOT NULL
    AND btrim(agreement.evidence::text) NOT IN ('','null','[]'),
  agreement.review_notes
FROM public.issue19_person_member_operations_state(
  p_actor_email,p_person_id) state
JOIN public.member_agreements agreement ON agreement.member_id=state.member_id
LEFT JOIN public.agreement_templates template
  ON template.agreement_template_id=agreement.agreement_template_id
WHERE state.can_view
ORDER BY agreement.created_at DESC,agreement.member_agreement_id;
$$;


--
-- Name: FUNCTION issue19_person_member_agreements(p_actor_email text, p_person_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_person_member_agreements(p_actor_email text, p_person_id uuid) IS 'Returns agreement history only to a document reviewer or practitioner actively assigned to the member.';


--
-- Name: issue19_person_member_operations_state(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_person_member_operations_state(p_actor_email text, p_person_id uuid) RETURNS TABLE(member_id uuid, membership_status text, can_view boolean, can_manage boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
WITH actor AS (
  SELECT account.person_id,
    public.issue19_has_role(p_actor_email,'document_reviewer') AS can_review,
    public.issue19_has_role(p_actor_email,'practitioner') AS is_practitioner
  FROM public.person_app_accounts account
  WHERE account.status='active'
    AND account.email_normalized=lower(btrim(p_actor_email))
), target AS (
  SELECT m.member_id,m.status
  FROM public.members m WHERE m.person_id=p_person_id
  ORDER BY (m.status='active') DESC,m.created_at DESC LIMIT 1
)
SELECT target.member_id,target.status,
  (actor.can_review OR (actor.is_practitioner AND EXISTS (
    SELECT 1 FROM public.member_practitioner_assignments assignment
    WHERE assignment.member_id=target.member_id
      AND assignment.practitioner_person_id=actor.person_id
      AND assignment.status='active'))),
  actor.can_review
FROM target CROSS JOIN actor;
$$;


--
-- Name: FUNCTION issue19_person_member_operations_state(p_actor_email text, p_person_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_person_member_operations_state(p_actor_email text, p_person_id uuid) IS 'Returns the latest membership and legacy-equivalent operations access for an Individual Profile.';


--
-- Name: issue19_person_membership_addresses(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_person_membership_addresses(p_actor_email text, p_person_id uuid) RETURNS TABLE(address_id uuid, address_type text, address_1 text, address_2 text, city text, state text, postal_code text, country text, is_primary boolean, created_at timestamp with time zone)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT address.member_address_id,address.address_type,address.address_1,
  address.address_2,address.city,address.state,address.postal_code,
  address.country,address.is_primary,address.created_at
FROM public.issue19_person_member_operations_state(
  p_actor_email,p_person_id) state
JOIN public.member_addresses address ON address.member_id=state.member_id
WHERE state.can_view AND address.status='active'
ORDER BY address.is_primary DESC,address.created_at,address.member_address_id;
$$;


--
-- Name: FUNCTION issue19_person_membership_addresses(p_actor_email text, p_person_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_person_membership_addresses(p_actor_email text, p_person_id uuid) IS 'Returns active membership-purpose mailing addresses without exposing contributor address rows.';


--
-- Name: issue19_person_membership_contacts(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_person_membership_contacts(p_actor_email text, p_person_id uuid) RETURNS TABLE(contact_id uuid, contact_kind text, contact_value text, is_primary boolean, is_verified boolean, mailing_subscription_status text, created_at timestamp with time zone)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT email.member_email_id, 'email'::text, email.email,
  email.is_primary, email.is_verified,
  email.mailing_subscription_status, email.created_at
FROM public.issue19_person_member_operations_state(
  p_actor_email,p_person_id) state
JOIN public.member_emails email ON email.member_id=state.member_id
WHERE state.can_view AND email.status='active'
UNION ALL
SELECT phone.member_phone_id, 'phone'::text, phone.phone,
  phone.is_primary, phone.is_verified, NULL::text, phone.created_at
FROM public.issue19_person_member_operations_state(
  p_actor_email,p_person_id) state
JOIN public.member_phones phone ON phone.member_id=state.member_id
WHERE state.can_view AND phone.status='active';
$$;


--
-- Name: FUNCTION issue19_person_membership_contacts(p_actor_email text, p_person_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_person_membership_contacts(p_actor_email text, p_person_id uuid) IS 'Returns active membership-purpose email and phone records without exposing contributor contact rows.';


--
-- Name: issue19_person_membership_state(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_person_membership_state(p_actor_email text, p_person_id uuid) RETURNS TABLE(member_id uuid, membership_status text, membership_ended_at timestamp with time zone, membership_end_reason text, can_end boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT m.member_id, m.status, m.membership_ended_at, m.membership_end_reason,
  (m.status = 'active'
    AND NOT EXISTS (SELECT 1 FROM public.person_roles r
      WHERE r.person_id=m.person_id)
    AND NOT (m.is_facilitator OR m.is_document_reviewer
      OR m.is_donations_reviewer)
    AND NOT EXISTS (SELECT 1 FROM public.member_facilitators f
      WHERE f.facilitator_id=m.member_id AND f.status='active')
    AND NOT EXISTS (SELECT 1 FROM public.member_agreements a
      WHERE a.member_id=m.member_id AND a.status IN
        ('pending_review','pending_email_send','pending_signature'))
  ) AS can_end
FROM public.members m
WHERE m.person_id=p_person_id
  AND public.issue19_has_role(p_actor_email,'directory_manager')
  AND public.issue19_has_role(p_actor_email,'document_reviewer')
ORDER BY (m.status='active') DESC, m.created_at DESC
LIMIT 1;
$$;


--
-- Name: issue19_person_practitioner_assignments(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_person_practitioner_assignments(p_actor_email text, p_person_id uuid) RETURNS TABLE(member_id uuid, membership_status text, member_facilitator_id uuid, member_practitioner_assignment_id uuid, practitioner_person_id uuid, practitioner_name text, practitioner_email text, assignment_status text, assigned_at timestamp with time zone, updated_at timestamp with time zone, notes text, ended_at timestamp with time zone, end_reason text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT state.member_id,state.membership_status,
  assignment.member_practitioner_assignment_id,
  assignment.member_practitioner_assignment_id,
  assignment.practitioner_person_id,practitioner.display_name,
  account.email,assignment.status,assignment.created_at,
  assignment.updated_at,assignment.notes,assignment.ended_at,
  assignment.end_reason
FROM public.issue19_person_member_operations_state(
  p_actor_email,p_person_id) state
JOIN public.member_practitioner_assignments assignment
  ON assignment.member_id=state.member_id
JOIN public.people practitioner
  ON practitioner.person_id=assignment.practitioner_person_id
LEFT JOIN public.person_app_accounts account
  ON account.person_id=practitioner.person_id AND account.status='active'
WHERE state.can_view
ORDER BY (assignment.status='active') DESC,
  practitioner.display_name,assignment.created_at;
$$;


--
-- Name: issue19_profile_account(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_profile_account(p_actor_email text, p_person_id uuid) RETURNS TABLE(email text, status text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT account.email, account.status
FROM public.person_app_accounts account
WHERE account.person_id = p_person_id
  AND public.issue19_has_role(p_actor_email, 'directory_manager');
$$;


--
-- Name: issue19_profile_roles(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_profile_roles(p_actor_email text, p_person_id uuid) RETURNS TABLE(role_key text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT role.role_key
FROM public.person_roles role
WHERE role.person_id = p_person_id
  AND EXISTS (
    SELECT 1 FROM public.issue19_directory_entries(p_actor_email) d
    WHERE d.party_kind = 'individual' AND d.party_id = p_person_id
  )
  AND (public.issue19_has_role(p_actor_email, 'directory_manager')
    OR (role.role_key = 'practitioner' AND
        public.issue19_has_role(p_actor_email, 'document_reviewer'))
    OR (role.role_key = 'donations_reviewer' AND
        public.issue19_has_role(p_actor_email, 'donations_reviewer')));
$$;


-- Organization contributor contact reassignment, preserving contact ID and Listmonk state.
CREATE OR REPLACE FUNCTION public.issue19_reassign_organization_contact(
  p_actor_email text, p_source_organization_id uuid, p_contact_kind text,
  p_contact_id uuid, p_target_organization_id uuid, p_reason text
) RETURNS boolean
LANGUAGE plpgsql
SET search_path TO public, pg_temp
AS $$
DECLARE
  v_source uuid;
  v_target uuid;
  v_table text;
  v_contact public.party_contacts%ROWTYPE;
  v_mapping public.party_contact_sources%ROWTYPE;
  v_primary boolean;
  v_identity text;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'donations_reviewer') THEN
    RAISE EXCEPTION 'Donations reviewer permission required';
  END IF;
  IF p_source_organization_id IS NULL OR p_target_organization_id IS NULL
     OR p_source_organization_id = p_target_organization_id
     OR p_contact_id IS NULL OR p_contact_kind NOT IN ('email','phone','address')
     OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Different source and target organizations, contact and reason are required';
  END IF;
  SELECT contributor_id INTO v_source FROM public.contributors
    WHERE organization_id=p_source_organization_id AND contributor_type='organization' AND status='active' FOR UPDATE;
  SELECT contributor_id INTO v_target FROM public.contributors
    WHERE organization_id=p_target_organization_id AND contributor_type='organization' AND status='active' FOR UPDATE;
  IF v_source IS NULL OR v_target IS NULL THEN
    RAISE EXCEPTION 'Source and target must be active organization contributors';
  END IF;
  v_table := CASE p_contact_kind WHEN 'email' THEN 'contributor_emails'
    WHEN 'phone' THEN 'contributor_phones' ELSE 'contributor_addresses' END;
  SELECT ps.* INTO v_mapping FROM public.party_contact_sources ps
    WHERE ps.source_table=v_table AND ps.source_id=p_contact_id AND ps.status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Active canonical contact source mapping not found'; END IF;
  SELECT pc.* INTO v_contact FROM public.party_contacts pc
    WHERE pc.party_contact_id=v_mapping.party_contact_id AND pc.status='active'
      AND pc.organization_id=p_source_organization_id
      AND pc.contact_kind=p_contact_kind FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Canonical contact does not belong to source organization'; END IF;
  v_identity := v_contact.identity_key;
  -- Check genuine destination collisions BEFORE firing contributor source triggers.
  -- Otherwise the synchronization trigger creates a new canonical destination
  -- contact and the later duplicate check rejects the reassignment itself.
  IF EXISTS (
    SELECT 1 FROM public.party_contacts pc
    WHERE pc.organization_id=p_target_organization_id
      AND pc.status='active'
      AND pc.contact_kind=p_contact_kind
      AND pc.identity_key=v_identity
      AND pc.party_contact_id<>v_mapping.party_contact_id
  ) THEN
    RAISE EXCEPTION 'Target already has canonical contact with same identity';
  END IF;

  -- Pre-transfer ownership so the domain UPDATE trigger reuses the existing
  -- canonical contact rather than creating a second one at the destination.
  UPDATE public.party_contacts
  SET organization_id=p_target_organization_id,updated_at=now()
  WHERE party_contact_id=v_mapping.party_contact_id;

  IF p_contact_kind='email' THEN
    SELECT is_primary INTO v_primary FROM public.contributor_emails
      WHERE contributor_email_id=p_contact_id AND contributor_id=v_source AND status='active' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Email no longer belongs to source contributor'; END IF;
    IF EXISTS (SELECT 1 FROM public.contributor_emails WHERE contributor_id=v_target AND status='active'
       AND email_normalized=v_identity) THEN RAISE EXCEPTION 'Target already has this email'; END IF;
    UPDATE public.contributor_emails SET contributor_id=v_target,is_primary=false,updated_at=now(),
      notes=concat_ws(E'\n',NULLIF(notes,''),'Reassigned from organization '||p_source_organization_id||': '||btrim(p_reason))
      WHERE contributor_email_id=p_contact_id;
  ELSIF p_contact_kind='phone' THEN
    SELECT is_primary INTO v_primary FROM public.contributor_phones
      WHERE contributor_phone_id=p_contact_id AND contributor_id=v_source AND status='active' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Phone no longer belongs to source contributor'; END IF;
    IF EXISTS (SELECT 1 FROM public.contributor_phones WHERE contributor_id=v_target AND status='active'
       AND phone_normalized=v_identity) THEN RAISE EXCEPTION 'Target already has this phone'; END IF;
    UPDATE public.contributor_phones SET contributor_id=v_target,is_primary=false,updated_at=now(),
      notes=concat_ws(E'\n',NULLIF(notes,''),'Reassigned from organization '||p_source_organization_id||': '||btrim(p_reason))
      WHERE contributor_phone_id=p_contact_id;
  ELSE
    SELECT is_primary INTO v_primary FROM public.contributor_addresses
      WHERE contributor_address_id=p_contact_id AND contributor_id=v_source AND status='active' FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Address no longer belongs to source contributor'; END IF;
    IF EXISTS (SELECT 1 FROM public.contributor_addresses WHERE contributor_id=v_target AND status='active'
       AND address_identity_key=v_identity) THEN RAISE EXCEPTION 'Target already has this address'; END IF;
    UPDATE public.contributor_addresses SET contributor_id=v_target,is_primary=false,updated_at=now(),
      notes=concat_ws(E'\n',NULLIF(notes,''),'Reassigned from organization '||p_source_organization_id||': '||btrim(p_reason))
      WHERE contributor_address_id=p_contact_id;
  END IF;
  -- The source trigger has now refreshed this same canonical mapping.
  UPDATE public.party_contact_sources SET is_primary=false,updated_at=now()
    WHERE source_table=v_table AND source_id=p_contact_id;
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'organization_contact.reassigned',
    'party_contact',v_mapping.party_contact_id::text,
    jsonb_build_object('source_organization_id',p_source_organization_id,
      'target_organization_id',p_target_organization_id,
      'contact_kind',p_contact_kind,'contact_id',p_contact_id,
      'reason',btrim(p_reason),'was_primary',COALESCE(v_primary,false)));
  RETURN true;
END;
$$;

--
-- Name: issue19_reassign_person_contact(text, uuid, text, text, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_reassign_person_contact(p_actor_email text, p_source_person_id uuid, p_capacity text, p_contact_kind text, p_contact_id uuid, p_target_person_id uuid, p_reason text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_source_table text;
  v_target_id uuid;
  v_source_owner_id uuid;
  v_target_owner_id uuid;
  v_source_contact_id uuid;
  v_party_contact_id uuid;
  v_identity text;
  v_was_primary boolean;
  v_contact_detail text;
BEGIN
  IF p_source_person_id IS NULL OR p_target_person_id IS NULL
     OR p_source_person_id = p_target_person_id THEN
    RAISE EXCEPTION 'A different target individual is required';
  END IF;
  IF p_capacity IS NULL OR p_capacity NOT IN ('member','contributor')
     OR p_contact_kind IS NULL OR p_contact_kind NOT IN ('email','phone','address')
     OR p_contact_id IS NULL
     OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Capacity, contact, target, and reason are required';
  END IF;

  IF p_capacity = 'member' THEN
    IF NOT public.issue19_has_role(p_actor_email,'document_reviewer') THEN
      RAISE EXCEPTION 'Document reviewer permission required';
    END IF;
    v_source_table := CASE p_contact_kind
      WHEN 'email' THEN 'member_emails'
      WHEN 'phone' THEN 'member_phones'
      ELSE 'member_addresses' END;
  ELSE
    IF NOT public.issue19_has_role(p_actor_email,'donations_reviewer') THEN
      RAISE EXCEPTION 'Donations reviewer permission required';
    END IF;
    v_source_table := CASE p_contact_kind
      WHEN 'email' THEN 'contributor_emails'
      WHEN 'phone' THEN 'contributor_phones'
      ELSE 'contributor_addresses' END;
  END IF;

  IF p_capacity = 'member' THEN
    SELECT m.member_id INTO v_source_owner_id
    FROM public.members m
    WHERE m.person_id = p_source_person_id AND m.status IN ('active','inactive')
    FOR UPDATE;
    IF v_source_owner_id IS NULL THEN
      RAISE EXCEPTION 'Participant enrollment not found for source individual';
    END IF;

    SELECT m.member_id INTO v_target_owner_id
    FROM public.members m
    JOIN public.people p ON p.person_id = m.person_id
    WHERE m.person_id = p_target_person_id AND m.status = 'active'
    FOR UPDATE;
    IF v_target_owner_id IS NULL THEN
      RAISE EXCEPTION 'Active membership not found for target individual';
    END IF;
  ELSE
    SELECT c.contributor_id INTO v_source_owner_id
    FROM public.contributors c
    WHERE c.person_id = p_source_person_id
      AND c.contributor_type = 'individual'
      AND c.status = 'active'
    FOR UPDATE;
    IF v_source_owner_id IS NULL THEN
      RAISE EXCEPTION 'Active individual contributor not found for source individual';
    END IF;

    SELECT c.contributor_id INTO v_target_owner_id
    FROM public.contributors c
    WHERE c.person_id = p_target_person_id
      AND c.contributor_type = 'individual'
      AND c.status = 'active'
    FOR UPDATE;
    IF v_target_owner_id IS NULL THEN
      RAISE EXCEPTION 'Active individual contributor not found for target individual';
    END IF;
  END IF;

  IF p_capacity = 'member' THEN
    IF p_contact_kind = 'email' THEN
      SELECT e.is_primary, e.email, e.email_normalized, e.member_email_id
      INTO v_was_primary, v_contact_detail, v_identity, v_source_contact_id
      FROM public.member_emails e
      WHERE e.member_email_id = p_contact_id
        AND e.member_id = v_source_owner_id
        AND e.status = 'active'
      FOR UPDATE;
    ELSIF p_contact_kind = 'phone' THEN
      SELECT p.is_primary, p.phone, p.phone_normalized, p.member_phone_id
      INTO v_was_primary, v_contact_detail, v_identity, v_source_contact_id
      FROM public.member_phones p
      WHERE p.member_phone_id = p_contact_id
        AND p.member_id = v_source_owner_id
        AND p.status = 'active'
      FOR UPDATE;
    ELSE
      SELECT a.is_primary,
        concat_ws(', ', a.address_1, a.address_2, a.city, a.state,
          a.postal_code, a.country),
        public.member_address_identity_key(
          a.address_1,a.address_2,a.postal_code,a.country),
        a.member_address_id
      INTO v_was_primary, v_contact_detail, v_identity, v_source_contact_id
      FROM public.member_addresses a
      WHERE a.member_address_id = p_contact_id
        AND a.member_id = v_source_owner_id
        AND a.status = 'active'
      FOR UPDATE;
    END IF;
  ELSE
    IF p_contact_kind = 'email' THEN
      SELECT e.is_primary, e.email, e.email_normalized, e.contributor_email_id
      INTO v_was_primary, v_contact_detail, v_identity, v_source_contact_id
      FROM public.contributor_emails e
      WHERE e.contributor_email_id = p_contact_id
        AND e.contributor_id = v_source_owner_id
        AND e.status = 'active'
      FOR UPDATE;
    ELSIF p_contact_kind = 'phone' THEN
      SELECT p.is_primary, p.phone, p.phone_normalized, p.contributor_phone_id
      INTO v_was_primary, v_contact_detail, v_identity, v_source_contact_id
      FROM public.contributor_phones p
      WHERE p.contributor_phone_id = p_contact_id
        AND p.contributor_id = v_source_owner_id
        AND p.status = 'active'
      FOR UPDATE;
    ELSE
      SELECT a.is_primary,
        concat_ws(', ', a.address_1, a.address_2, a.city, a.state,
          a.postal_code, a.country),
        public.member_address_identity_key(
          a.address_1,a.address_2,a.postal_code,a.country),
        a.contributor_address_id
      INTO v_was_primary, v_contact_detail, v_identity, v_source_contact_id
      FROM public.contributor_addresses a
      WHERE a.contributor_address_id = p_contact_id
        AND a.contributor_id = v_source_owner_id
        AND a.status = 'active'
      FOR UPDATE;
    END IF;
  END IF;

  IF v_contact_detail IS NULL OR v_identity IS NULL THEN
    RAISE EXCEPTION 'Active contact does not belong to the selected source individual';
  END IF;

  SELECT ps.party_contact_id INTO v_party_contact_id
  FROM public.party_contact_sources ps
  JOIN public.party_contacts pc ON pc.party_contact_id = ps.party_contact_id
  WHERE ps.source_table = v_source_table
    AND ps.source_id = p_contact_id
    AND ps.status = 'active'
    AND pc.status = 'active'
    AND pc.person_id = p_source_person_id
    AND pc.contact_kind = p_contact_kind
    AND pc.identity_key = v_identity
  FOR UPDATE;
  IF v_party_contact_id IS NULL THEN
    RAISE EXCEPTION 'Contact mapping needs review before reassignment';
  END IF;

  IF p_capacity = 'member' THEN
    IF p_contact_kind = 'email' AND EXISTS (
      SELECT 1 FROM public.member_emails e
      WHERE e.member_id = v_target_owner_id AND e.status = 'active'
        AND e.email_normalized = v_identity AND e.member_email_id <> p_contact_id) THEN
      RAISE EXCEPTION 'Target membership already has this email';
    ELSIF p_contact_kind = 'phone' AND EXISTS (
      SELECT 1 FROM public.member_phones x
      WHERE x.member_id = v_target_owner_id AND x.status = 'active'
        AND x.phone_normalized = v_identity AND x.member_phone_id <> p_contact_id) THEN
      RAISE EXCEPTION 'Target membership already has this phone';
    ELSIF p_contact_kind = 'address' AND EXISTS (
      SELECT 1 FROM public.member_addresses x
      WHERE x.member_id = v_target_owner_id AND x.status = 'active'
        AND public.member_address_identity_key(
          x.address_1,x.address_2,x.postal_code,x.country) = v_identity
        AND x.member_address_id <> p_contact_id) THEN
      RAISE EXCEPTION 'Target membership already has this address';
    END IF;
  ELSE
    IF p_contact_kind = 'email' AND EXISTS (
      SELECT 1 FROM public.contributor_emails e
      WHERE e.contributor_id = v_target_owner_id AND e.status = 'active'
        AND e.email_normalized = v_identity AND e.contributor_email_id <> p_contact_id) THEN
      RAISE EXCEPTION 'Target contributor already has this email';
    ELSIF p_contact_kind = 'phone' AND EXISTS (
      SELECT 1 FROM public.contributor_phones x
      WHERE x.contributor_id = v_target_owner_id AND x.status = 'active'
        AND x.phone_normalized = v_identity AND x.contributor_phone_id <> p_contact_id) THEN
      RAISE EXCEPTION 'Target contributor already has this phone';
    ELSIF p_contact_kind = 'address' AND EXISTS (
      SELECT 1 FROM public.contributor_addresses x
      WHERE x.contributor_id = v_target_owner_id AND x.status = 'active'
        AND x.address_identity_key = v_identity
        AND x.contributor_address_id <> p_contact_id) THEN
      RAISE EXCEPTION 'Target contributor already has this address';
    END IF;
  END IF;

  IF p_capacity = 'member' THEN
    IF p_contact_kind = 'email' THEN
      UPDATE public.member_emails
      SET member_id = v_target_owner_id,
          is_primary = false,
          updated_at = now(),
          notes = concat_ws(E'\n',NULLIF(notes,''),'Reassigned from individual ' ||
            p_source_person_id::text || ': ' || btrim(p_reason))
      WHERE member_email_id = p_contact_id;
    ELSIF p_contact_kind = 'phone' THEN
      UPDATE public.member_phones
      SET member_id = v_target_owner_id,
          is_primary = false,
          updated_at = now(),
          notes = concat_ws(E'\n',NULLIF(notes,''),'Reassigned from individual ' ||
            p_source_person_id::text || ': ' || btrim(p_reason))
      WHERE member_phone_id = p_contact_id;
    ELSE
      UPDATE public.member_addresses
      SET member_id = v_target_owner_id,
          is_primary = false,
          updated_at = now(),
          notes = concat_ws(E'\n',NULLIF(notes,''),'Reassigned from individual ' ||
            p_source_person_id::text || ': ' || btrim(p_reason))
      WHERE member_address_id = p_contact_id;
    END IF;
  ELSE
    IF p_contact_kind = 'email' THEN
      UPDATE public.contributor_emails
      SET contributor_id = v_target_owner_id,
          is_primary = false,
          updated_at = now(),
          notes = concat_ws(E'\n',NULLIF(notes,''),'Reassigned from individual ' ||
            p_source_person_id::text || ': ' || btrim(p_reason))
      WHERE contributor_email_id = p_contact_id;
    ELSIF p_contact_kind = 'phone' THEN
      UPDATE public.contributor_phones
      SET contributor_id = v_target_owner_id,
          is_primary = false,
          updated_at = now(),
          notes = concat_ws(E'\n',NULLIF(notes,''),'Reassigned from individual ' ||
            p_source_person_id::text || ': ' || btrim(p_reason))
      WHERE contributor_phone_id = p_contact_id;
    ELSE
      UPDATE public.contributor_addresses
      SET contributor_id = v_target_owner_id,
          is_primary = false,
          updated_at = now(),
          notes = concat_ws(E'\n',NULLIF(notes,''),'Reassigned from individual ' ||
            p_source_person_id::text || ': ' || btrim(p_reason))
      WHERE contributor_address_id = p_contact_id;
    END IF;
  END IF;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Contact reassignment did not update the source row';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.party_contact_sources ps
    JOIN public.party_contacts pc ON pc.party_contact_id = ps.party_contact_id
    WHERE ps.source_table = v_source_table
      AND ps.source_id = p_contact_id
      AND ps.status = 'active'
      AND pc.status = 'active'
      AND pc.person_id = p_target_person_id
      AND pc.contact_kind = p_contact_kind
      AND pc.identity_key = v_identity
  ) THEN
    RAISE EXCEPTION 'Contact reassignment did not preserve canonical person ownership';
  END IF;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES
    (lower(btrim(p_actor_email)),
     'person_contact.reassigned',
     'person_contact',
     v_party_contact_id::text,
     jsonb_build_object(
       'source_person_id',p_source_person_id,
       'target_person_id',p_target_person_id,
       'capacity',p_capacity,
       'contact_kind',p_contact_kind,
       'contact_id',p_contact_id,
       'reason',btrim(p_reason),
       'was_primary',COALESCE(v_was_primary,false),
       'contact_detail',v_contact_detail
     ));

  RETURN true;
END;
$$;


--
-- Name: FUNCTION issue19_reassign_person_contact(p_actor_email text, p_source_person_id uuid, p_capacity text, p_contact_kind text, p_contact_id uuid, p_target_person_id uuid, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_reassign_person_contact(p_actor_email text, p_source_person_id uuid, p_capacity text, p_contact_kind text, p_contact_id uuid, p_target_person_id uuid, p_reason text) IS 'Moves one active membership- or contributor-purpose contact from one individual to another while preserving its source ID, canonical party-contact mapping, history, and audit trail.';


--
-- Name: issue19_record_sacrament_release(text, uuid, uuid, uuid, text, text, numeric, text, integer, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_record_sacrament_release(p_actor_email text, p_member_id uuid, p_practitioner_person_id uuid, p_member_agreement_id uuid, p_mushroomprocess_product_id text, p_item_name text, p_quantity numeric, p_unit text, p_net_weight_g integer, p_strain text, p_storage_location_name text, p_notes text, p_override_reason text DEFAULT NULL::text) RETURNS TABLE(release_id uuid, practitioner_person_id uuid, facilitator_id uuid)
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_actor record;
  v_legacy_member_id uuid;
  v_release_id uuid;
  v_location text := NULLIF(btrim(p_storage_location_name),'');
  v_override_reason text := NULLIF(btrim(p_override_reason),'');
BEGIN
  SELECT * INTO v_actor FROM public.issue19_current_release_actor(p_actor_email);
  IF v_actor.person_id IS NULL OR NOT v_actor.is_practitioner THEN
    RAISE EXCEPTION 'Practitioner appointment required to record a sacrament release';
  END IF;
  IF p_member_id IS NULL OR p_practitioner_person_id IS NULL
     OR NULLIF(btrim(p_mushroomprocess_product_id),'') IS NULL
     OR v_location IS NULL OR p_quantity IS NULL OR p_quantity<=0 THEN
    RAISE EXCEPTION 'Member, practitioner, product, quantity, and storage location are required';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.members
      WHERE member_id=p_member_id AND status='active') THEN
    RAISE EXCEPTION 'An active membership is required for sacrament release';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.issue19_release_practitioners(
      p_actor_email,p_member_id) available
      WHERE available.practitioner_person_id=p_practitioner_person_id) THEN
    RAISE EXCEPTION 'Selected practitioner is not available for this member';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.issue19_release_storage_locations(
      p_actor_email,p_member_id,p_practitioner_person_id) location_access
      WHERE lower(btrim(location_access.storage_location_name))=
        lower(v_location)) THEN
    RAISE EXCEPTION 'Selected practitioner does not have access to this storage location';
  END IF;

  IF p_member_agreement_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1
        FROM public.issue19_sacrament_release_agreement(p_member_id) agreement
        WHERE agreement.member_agreement_id=p_member_agreement_id) THEN
      RAISE EXCEPTION 'Selected agreement does not authorize sacrament release';
    END IF;
  ELSIF NOT v_actor.is_document_reviewer OR v_override_reason IS NULL THEN
    RAISE EXCEPTION 'A signed sacrament agreement or documented reviewer override is required';
  END IF;

  SELECT member_id INTO v_legacy_member_id FROM public.members
  WHERE person_id=p_practitioner_person_id
  ORDER BY (status='active') DESC,created_at DESC LIMIT 1;

  INSERT INTO public.releases(
    member_id,release_type,member_agreement_id,
    mushroomprocess_product_id,item_name,quantity,unit,net_weight_g,strain,
    practitioner_person_id,facilitator_id,storage_location_name,
    released_by,notes)
  VALUES (p_member_id,'sacrament_release',p_member_agreement_id,
    btrim(p_mushroomprocess_product_id),NULLIF(btrim(p_item_name),''),
    p_quantity,COALESCE(NULLIF(btrim(p_unit),''),'g'),p_net_weight_g,
    NULLIF(btrim(p_strain),''),p_practitioner_person_id,v_legacy_member_id,
    v_location,lower(btrim(p_actor_email)),NULLIF(btrim(p_notes),''))
  RETURNING public.releases.release_id INTO v_release_id;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'release.issued','release',
    v_release_id::text,jsonb_build_object(
      'member_id',p_member_id,'release_type','sacrament_release',
      'member_agreement_id',p_member_agreement_id,
      'practitioner_person_id',p_practitioner_person_id,
      'legacy_facilitator_member_id',v_legacy_member_id,
      'mushroomprocess_product_id',btrim(p_mushroomprocess_product_id),
      'storage_location_name',v_location,
      'agreement_override',p_member_agreement_id IS NULL,
      'override_reason',v_override_reason));

  RETURN QUERY SELECT v_release_id,p_practitioner_person_id,v_legacy_member_id;
END;
$$;


--
-- Name: FUNCTION issue19_record_sacrament_release(p_actor_email text, p_member_id uuid, p_practitioner_person_id uuid, p_member_agreement_id uuid, p_mushroomprocess_product_id text, p_item_name text, p_quantity numeric, p_unit text, p_net_weight_g integer, p_strain text, p_storage_location_name text, p_notes text, p_override_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_record_sacrament_release(p_actor_email text, p_member_id uuid, p_practitioner_person_id uuid, p_member_agreement_id uuid, p_mushroomprocess_product_id text, p_item_name text, p_quantity numeric, p_unit text, p_net_weight_g integer, p_strain text, p_storage_location_name text, p_notes text, p_override_reason text) IS 'Records a guarded sacrament transfer using canonical practitioner identity and person-owned storage access.';


--
-- Name: issue19_release_practitioners(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_release_practitioners(p_actor_email text, p_member_id uuid) RETURNS TABLE(practitioner_person_id uuid, display_name text, first_name text, last_name text, account_email text, legacy_member_id uuid, is_current_actor boolean)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
WITH actor AS (
  SELECT current_actor.person_id,current_actor.is_document_reviewer
  FROM public.issue19_current_release_actor(p_actor_email) current_actor
  WHERE current_actor.is_practitioner
)
SELECT person.person_id,person.display_name,person.first_name,person.last_name,
  account.email,
  (SELECT member.member_id FROM public.members member
    WHERE member.person_id=person.person_id
    ORDER BY (member.status='active') DESC,member.created_at DESC LIMIT 1),
  person.person_id=actor.person_id
FROM actor
JOIN public.member_practitioner_assignments assignment
  ON assignment.member_id=p_member_id AND assignment.status='active'
JOIN public.person_roles role
  ON role.person_id=assignment.practitioner_person_id
  AND role.role_key='practitioner'
JOIN public.people person
  ON person.person_id=assignment.practitioner_person_id
LEFT JOIN public.person_app_accounts account
  ON account.person_id=person.person_id AND account.status='active'
WHERE actor.is_document_reviewer
   OR person.person_id=actor.person_id
ORDER BY (person.person_id=actor.person_id) DESC,person.display_name;
$$;


--
-- Name: issue19_release_storage_locations(text, uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_release_storage_locations(p_actor_email text, p_member_id uuid, p_practitioner_person_id uuid) RETURNS TABLE(storage_location_name text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT DISTINCT access.storage_location_name
FROM public.practitioner_storage_location_access access
WHERE access.practitioner_person_id=p_practitioner_person_id
  AND access.status='active'
  AND EXISTS (SELECT 1 FROM public.issue19_release_practitioners(
    p_actor_email,p_member_id) available
    WHERE available.practitioner_person_id=p_practitioner_person_id)
ORDER BY access.storage_location_name;
$$;


--
-- Name: issue19_require_active_release_member(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_require_active_release_member() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  PERFORM 1 FROM public.members
  WHERE member_id=NEW.member_id AND status='active' FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'An active membership is required for a new release';
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: issue19_reusable_person_contacts(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_reusable_person_contacts(p_actor_email text, p_person_id uuid) RETURNS TABLE(source_table text, source_id uuid, contact_kind text, contact_detail text, target_role text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT ps.source_table,ps.source_id,pc.contact_kind,
  CASE WHEN pc.contact_kind='address' THEN concat_ws(', ',
    NULLIF(concat_ws(' ',pc.address_1,pc.address_2),''),pc.city,
    pc.state,pc.postal_code,pc.country) ELSE pc.contact_value END,
  CASE WHEN ps.source_table LIKE 'member_%' THEN 'contributions'::text
    ELSE 'membership'::text END
FROM public.party_contacts pc
JOIN public.party_contact_sources ps ON ps.party_contact_id=pc.party_contact_id
WHERE pc.person_id=p_person_id AND pc.status='active'
  AND ps.status='active' AND pc.identity_key IS NOT NULL
  AND (pc.contact_kind <> 'phone' OR length(pc.identity_key)=10)
  AND ps.source_table IN ('member_emails','member_phones','member_addresses',
    'contributor_emails','contributor_phones','contributor_addresses')
  AND public.issue19_has_role(p_actor_email,'directory_manager')
  AND public.issue19_has_role(p_actor_email,'document_reviewer')
  AND public.issue19_has_role(p_actor_email,'donations_reviewer')
  AND (ps.source_table='member_emails' AND EXISTS (
      SELECT 1 FROM public.member_emails e JOIN public.members m USING(member_id)
      WHERE e.member_email_id=ps.source_id AND m.person_id=p_person_id AND e.status='active')
    OR ps.source_table='member_phones' AND EXISTS (
      SELECT 1 FROM public.member_phones x JOIN public.members m USING(member_id)
      WHERE x.member_phone_id=ps.source_id AND m.person_id=p_person_id AND x.status='active')
    OR ps.source_table='member_addresses' AND EXISTS (
      SELECT 1 FROM public.member_addresses a JOIN public.members m USING(member_id)
      WHERE a.member_address_id=ps.source_id AND m.person_id=p_person_id AND a.status='active')
    OR ps.source_table='contributor_emails' AND EXISTS (
      SELECT 1 FROM public.contributor_emails e JOIN public.contributors c USING(contributor_id)
      WHERE e.contributor_email_id=ps.source_id AND c.person_id=p_person_id
        AND c.contributor_type='individual' AND c.status='active' AND e.status='active')
    OR ps.source_table='contributor_phones' AND EXISTS (
      SELECT 1 FROM public.contributor_phones x JOIN public.contributors c USING(contributor_id)
      WHERE x.contributor_phone_id=ps.source_id AND c.person_id=p_person_id
        AND c.contributor_type='individual' AND c.status='active' AND x.status='active')
    OR ps.source_table='contributor_addresses' AND EXISTS (
      SELECT 1 FROM public.contributor_addresses a JOIN public.contributors c USING(contributor_id)
      WHERE a.contributor_address_id=ps.source_id AND c.person_id=p_person_id
        AND c.contributor_type='individual' AND c.status='active' AND a.status='active'))
  AND NOT EXISTS (SELECT 1 FROM public.party_contact_sources target
    WHERE target.party_contact_id=pc.party_contact_id
      AND target.status='active'
      AND target.source_table=CASE ps.source_table
        WHEN 'member_emails' THEN 'contributor_emails'
        WHEN 'member_phones' THEN 'contributor_phones'
        WHEN 'member_addresses' THEN 'contributor_addresses'
        WHEN 'contributor_emails' THEN 'member_emails'
        WHEN 'contributor_phones' THEN 'member_phones'
        WHEN 'contributor_addresses' THEN 'member_addresses' END)
ORDER BY pc.contact_kind,ps.source_table,ps.is_primary DESC,pc.created_at;
$$;


--
-- Name: issue19_sacrament_release_agreement(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_sacrament_release_agreement(p_member_id uuid) RETURNS TABLE(member_agreement_id uuid, agreement_template_id uuid, signed_at timestamp with time zone, template_name text, template_version text, template_active boolean, agreement_status text, signature_method text, eligibility_basis text)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT agreement.member_agreement_id,
  agreement.agreement_template_id,
  agreement.signed_at,
  COALESCE(template.name,'Paper Agreement - No Template'),
  template.version,
  template.active,
  agreement.status,
  agreement.signature_method,
  CASE WHEN template.agreement_template_id IS NULL
    THEN 'reviewed_manual_agreement'
    ELSE 'signed_sacrament_template' END
FROM public.member_agreements agreement
LEFT JOIN public.agreement_templates template
  ON template.agreement_template_id=agreement.agreement_template_id
WHERE agreement.member_id=p_member_id
  AND lower(COALESCE(agreement.status,'')) IN
    ('signed','complete','completed')
  AND (
    'sacrament_release'=ANY(COALESCE(template.required_for,ARRAY[]::text[]))
    OR (agreement.agreement_template_id IS NULL
      AND lower(COALESCE(agreement.signature_method,'')) IN ('paper','manual'))
  )
ORDER BY agreement.signed_at DESC NULLS LAST,
  agreement.updated_at DESC,
  agreement.created_at DESC,
  agreement.member_agreement_id
LIMIT 1;
$$;


--
-- Name: FUNCTION issue19_sacrament_release_agreement(p_member_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_sacrament_release_agreement(p_member_id uuid) IS 'Returns the newest signed agreement authorizing sacrament release. Template version and active status do not invalidate a previously signed agreement; active only controls new template selection.';


--
-- Name: issue19_sacrament_release_members(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_sacrament_release_members(p_actor_email text) RETURNS TABLE(member_id uuid, first_name text, last_name text, email text, phone text, status text, is_facilitator boolean, created_at timestamp with time zone, member_emails_search text, member_phones_search text, member_addresses_search text, member_search_text text, latest_release_agreement_status text, last_release_at timestamp with time zone)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
WITH actor AS (
  SELECT current_actor.person_id,current_actor.is_document_reviewer
  FROM public.issue19_current_release_actor(p_actor_email) current_actor
  WHERE current_actor.is_practitioner
), visible AS (
  SELECT profile.*
  FROM public.member_profiles profile CROSS JOIN actor
  WHERE profile.status='active' AND (
    actor.is_document_reviewer OR EXISTS (
      SELECT 1 FROM public.member_practitioner_assignments assignment
      WHERE assignment.member_id=profile.member_id
        AND assignment.practitioner_person_id=actor.person_id
        AND assignment.status='active'))
)
SELECT v.member_id,v.first_name,v.last_name,v.email,v.phone,v.status,
  EXISTS (SELECT 1 FROM public.person_roles role
    WHERE role.person_id=v.person_id AND role.role_key='practitioner'),
  v.created_at,
  COALESCE((SELECT string_agg(DISTINCT e.email,' ')
    FROM public.member_emails e WHERE e.member_id=v.member_id
      AND COALESCE(e.status,'active')='active'),'')::text,
  COALESCE((SELECT string_agg(DISTINCT p.phone,' ')
    FROM public.member_phones p WHERE p.member_id=v.member_id
      AND COALESCE(p.status,'active')='active'),'')::text,
  COALESCE((SELECT string_agg(DISTINCT concat_ws(' ',a.address_1,a.address_2,
      a.city,a.state,a.postal_code,a.country),' ')
    FROM public.member_addresses a WHERE a.member_id=v.member_id
      AND COALESCE(a.status,'active')='active'),'')::text,
  concat_ws(' ',v.member_id::text,v.first_name,v.last_name,v.email,v.phone,
    COALESCE((SELECT string_agg(DISTINCT e.email,' ')
      FROM public.member_emails e WHERE e.member_id=v.member_id
        AND COALESCE(e.status,'active')='active'),''),
    COALESCE((SELECT string_agg(DISTINCT p.phone,' ')
      FROM public.member_phones p WHERE p.member_id=v.member_id
        AND COALESCE(p.status,'active')='active'),''))::text,
  (SELECT agreement.agreement_status
    FROM public.issue19_sacrament_release_agreement(v.member_id) agreement
    LIMIT 1),
  (SELECT max(release.released_at) FROM public.releases release
    WHERE release.member_id=v.member_id)
FROM visible v
ORDER BY v.last_name NULLS LAST,v.first_name NULLS LAST,v.created_at DESC;
$$;


--
-- Name: issue19_set_contributor_status(text, text, uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_set_contributor_status(p_actor_email text, p_party_kind text, p_party_id uuid, p_target_status text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor public.contributors%ROWTYPE;
  v_actor_member_id uuid;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'directory_manager')
     OR NOT public.issue19_has_role(p_actor_email,'donations_reviewer') THEN
    RAISE EXCEPTION 'Directory manager and donations reviewer permissions required';
  END IF;
  IF p_party_kind NOT IN ('individual','organization') OR p_party_id IS NULL THEN
    RAISE EXCEPTION 'Select an individual or organization contributor';
  END IF;
  IF p_target_status NOT IN ('active','archived') THEN
    RAISE EXCEPTION 'Contributor status must be active or archived';
  END IF;
  IF NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Enter a reason for the contributor status change';
  END IF;

  SELECT c.* INTO v_contributor FROM public.contributors c
  WHERE c.contributor_type=p_party_kind
    AND ((p_party_kind='individual' AND c.person_id=p_party_id)
      OR (p_party_kind='organization' AND c.organization_id=p_party_id))
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Contributor not found'; END IF;
  IF v_contributor.status='merged' THEN
    RAISE EXCEPTION 'Merged contributors cannot be reactivated or archived';
  END IF;
  IF v_contributor.status=p_target_status THEN
    RETURN v_contributor.contributor_id;
  END IF;

  SELECT m.member_id INTO v_actor_member_id
  FROM public.person_app_accounts account
  JOIN public.members m ON m.person_id=account.person_id AND m.status='active'
  WHERE account.status='active'
    AND account.email_normalized=lower(btrim(p_actor_email));

  UPDATE public.contributors SET status=p_target_status,
    archived_at=CASE WHEN p_target_status='archived' THEN now() END,
    archived_by=CASE WHEN p_target_status='archived' THEN v_actor_member_id END,
    archive_reason=CASE WHEN p_target_status='archived' THEN btrim(p_reason) END,
    updated_at=now()
  WHERE contributor_id=v_contributor.contributor_id;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),
    CASE p_target_status WHEN 'archived' THEN 'contributor.archived'
      ELSE 'contributor.reactivated' END,
    'contributor',v_contributor.contributor_id::text,
    jsonb_build_object('party_kind',p_party_kind,'party_id',p_party_id,
      'previous_status',v_contributor.status,'new_status',p_target_status,
      'reason',btrim(p_reason)));
  RETURN v_contributor.contributor_id;
END;
$$;


--
-- Name: FUNCTION issue19_set_contributor_status(p_actor_email text, p_party_kind text, p_party_id uuid, p_target_status text, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_set_contributor_status(p_actor_email text, p_party_kind text, p_party_id uuid, p_target_status text, p_reason text) IS 'Archives or reactivates a contributor without changing identity, contacts, donations, provider identities, or membership links.';


--
-- Name: issue19_set_person_app_account(text, uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_set_person_app_account(p_actor_email text, p_person_id uuid, p_email text, p_reason text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE v_previous text;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'directory_manager') THEN
    RAISE EXCEPTION 'Directory manager permission required';
  END IF;
  IF NULLIF(btrim(p_email), '') IS NULL OR position('@' in btrim(p_email)) < 2
     OR NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Account email and reason required';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.people WHERE person_id = p_person_id) THEN
    RAISE EXCEPTION 'Person not found';
  END IF;
  SELECT email INTO v_previous FROM public.person_app_accounts
  WHERE person_id = p_person_id;
  IF v_previous IS NOT NULL
     AND lower(btrim(v_previous)) = lower(btrim(p_actor_email)) THEN
    RAISE EXCEPTION 'A directory manager cannot reassign their own account';
  END IF;
  IF v_previous IS NOT NULL AND lower(btrim(v_previous)) = lower(btrim(p_email))
  THEN RETURN false; END IF;
  INSERT INTO public.person_app_accounts(person_id, email)
  VALUES (p_person_id, lower(btrim(p_email)))
  ON CONFLICT (person_id) DO UPDATE SET
    email = EXCLUDED.email, status = 'active', updated_at = now();
  INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
  VALUES (lower(btrim(p_actor_email)), 'person_app_account_changed', 'person',
    p_person_id::text,
    jsonb_build_object('previous_email', v_previous,
                       'email', lower(btrim(p_email)), 'reason', btrim(p_reason)));
  RETURN true;
END;
$$;


--
-- Name: issue19_set_person_role(text, uuid, text, boolean, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_set_person_role(p_actor_email text, p_person_id uuid, p_role_key text, p_enabled boolean, p_reason text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE v_changed boolean := false;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'directory_manager') THEN
    RAISE EXCEPTION 'Directory manager permission required';
  END IF;
  IF p_role_key NOT IN ('practitioner', 'document_reviewer', 'donations_reviewer')
     OR p_enabled IS NULL OR NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'A supported role, desired state, and reason are required';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.people WHERE person_id = p_person_id) THEN
    RAISE EXCEPTION 'Person not found';
  END IF;
  -- directory_manager is intentionally excluded from this function. It is an
  -- operator-level role established through the explicit bootstrap/
  -- administration path. Operational roles may be assigned to oneself.
  IF p_enabled THEN
    INSERT INTO public.person_roles(person_id, role_key, assigned_by)
    VALUES (p_person_id, p_role_key, lower(btrim(p_actor_email)))
    ON CONFLICT DO NOTHING;
  ELSE
    DELETE FROM public.person_roles
    WHERE person_id = p_person_id AND role_key = p_role_key;
  END IF;
  v_changed := FOUND;

  -- A member's existing workflows still read these flags. In particular,
  -- do not imply practitioner status when granting a reviewer permission.
  UPDATE public.members m SET
    is_facilitator = CASE WHEN p_role_key = 'practitioner' THEN p_enabled
      ELSE m.is_facilitator END,
    is_document_reviewer = CASE WHEN p_role_key = 'document_reviewer'
      THEN p_enabled ELSE m.is_document_reviewer END,
    is_donations_reviewer = CASE WHEN p_role_key = 'donations_reviewer'
      THEN p_enabled ELSE m.is_donations_reviewer END,
    updated_at = now()
  WHERE m.person_id = p_person_id AND m.status = 'active'
    AND ((p_role_key = 'practitioner' AND m.is_facilitator IS DISTINCT FROM p_enabled)
      OR (p_role_key = 'document_reviewer' AND m.is_document_reviewer IS DISTINCT FROM p_enabled)
      OR (p_role_key = 'donations_reviewer' AND m.is_donations_reviewer IS DISTINCT FROM p_enabled));
  v_changed := v_changed OR FOUND;

  IF v_changed THEN
    INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
    VALUES (lower(btrim(p_actor_email)), 'person_role_changed', 'person',
      p_person_id::text,
      jsonb_build_object('role', p_role_key, 'enabled', p_enabled,
                         'reason', btrim(p_reason)));
  END IF;
  RETURN v_changed;
END;
$$;


--
-- Name: issue19_set_practitioner_storage_location(text, uuid, text, boolean, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_set_practitioner_storage_location(p_actor_email text, p_practitioner_person_id uuid, p_storage_location_name text, p_active boolean, p_notes text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_actor_person_id uuid;
  v_actor_member_id uuid;
  v_practitioner_member_id uuid;
  v_access_id uuid;
  v_location text := NULLIF(btrim(p_storage_location_name),'');
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'document_reviewer') THEN
    RAISE EXCEPTION 'Document reviewer permission required';
  END IF;
  IF p_practitioner_person_id IS NULL OR v_location IS NULL
     OR p_active IS NULL OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Practitioner, storage location, desired state, and reason are required';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.person_roles
      WHERE person_id=p_practitioner_person_id
        AND role_key='practitioner') THEN
    RAISE EXCEPTION 'Selected person does not hold the practitioner appointment';
  END IF;
  SELECT person_id INTO v_actor_person_id
  FROM public.person_app_accounts
  WHERE email_normalized=lower(btrim(p_actor_email)) AND status='active';

  INSERT INTO public.practitioner_storage_location_access(
    practitioner_person_id,storage_location_name,status,
    assigned_by_person_id,notes)
  VALUES (p_practitioner_person_id,v_location,
    CASE WHEN p_active THEN 'active' ELSE 'inactive' END,
    v_actor_person_id,NULLIF(btrim(p_notes),''))
  ON CONFLICT (practitioner_person_id,storage_location_name) DO UPDATE SET
    status=EXCLUDED.status,assigned_by_person_id=EXCLUDED.assigned_by_person_id,
    notes=COALESCE(EXCLUDED.notes,
      public.practitioner_storage_location_access.notes),updated_at=now()
  RETURNING practitioner_storage_location_access_id INTO v_access_id;

  -- Project the grant when both people still have member IDs so older pages
  -- and reports remain usable. Nonmember practitioners are canonical-only.
  SELECT member_id INTO v_actor_member_id FROM public.members
  WHERE person_id=v_actor_person_id
  ORDER BY (status='active') DESC,created_at DESC LIMIT 1;
  SELECT member_id INTO v_practitioner_member_id FROM public.members
  WHERE person_id=p_practitioner_person_id
  ORDER BY (status='active') DESC,created_at DESC LIMIT 1;
  IF v_practitioner_member_id IS NOT NULL THEN
    INSERT INTO public.facilitator_storage_location_access(
      facilitator_storage_location_access_id,facilitator_id,
      storage_location_name,status,assigned_by_member_id,notes)
    VALUES (v_access_id,v_practitioner_member_id,v_location,
      CASE WHEN p_active THEN 'active' ELSE 'inactive' END,
      v_actor_member_id,NULLIF(btrim(p_notes),''))
    ON CONFLICT (facilitator_id,storage_location_name) DO UPDATE SET
      status=EXCLUDED.status,
      assigned_by_member_id=COALESCE(EXCLUDED.assigned_by_member_id,
        public.facilitator_storage_location_access.assigned_by_member_id),
      notes=COALESCE(EXCLUDED.notes,
        public.facilitator_storage_location_access.notes),updated_at=now();
  END IF;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),
    CASE WHEN p_active THEN 'practitioner_storage_location.assigned'
      ELSE 'practitioner_storage_location.removed' END,
    'practitioner_storage_location_access',v_access_id::text,
    jsonb_build_object('practitioner_person_id',p_practitioner_person_id,
      'storage_location_name',v_location,'active',p_active,
      'legacy_member_projection',v_practitioner_member_id IS NOT NULL,
      'reason',btrim(p_reason),'notes',NULLIF(btrim(p_notes),'')));
  RETURN v_access_id;
END;
$$;


--
-- Name: issue19_sync_agreement_practitioner_identity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_sync_agreement_practitioner_identity() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member_person_id uuid;
  v_legacy_member_id uuid;
BEGIN
  IF NEW.facilitator_id IS NOT NULL THEN
    SELECT person_id INTO v_member_person_id FROM public.members
    WHERE member_id=NEW.facilitator_id;
    IF v_member_person_id IS NULL THEN
      RAISE EXCEPTION 'Agreement facilitator member does not resolve to a person';
    END IF;
    IF NEW.practitioner_person_id IS NULL THEN
      NEW.practitioner_person_id := v_member_person_id;
    ELSIF NEW.practitioner_person_id IS DISTINCT FROM v_member_person_id THEN
      RAISE EXCEPTION 'Agreement practitioner person and legacy facilitator member identify different people';
    END IF;
  ELSIF NEW.practitioner_person_id IS NOT NULL THEN
    SELECT member_id INTO v_legacy_member_id FROM public.members
    WHERE person_id=NEW.practitioner_person_id
    ORDER BY (status='active') DESC,created_at DESC LIMIT 1;
    NEW.facilitator_id := v_legacy_member_id;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: issue19_sync_legacy_member_facilitator(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_sync_legacy_member_facilitator() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_practitioner_person_id uuid;
  v_assigned_by_person_id uuid;
  v_status text;
BEGIN
  SELECT person_id INTO v_practitioner_person_id
  FROM public.members
  WHERE member_id=CASE WHEN TG_OP='DELETE'
    THEN OLD.facilitator_id ELSE NEW.facilitator_id END;
  IF v_practitioner_person_id IS NULL THEN
    IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
  END IF;

  IF TG_OP <> 'DELETE' AND NEW.assigned_by_member_id IS NOT NULL THEN
    SELECT person_id INTO v_assigned_by_person_id
    FROM public.members WHERE member_id=NEW.assigned_by_member_id;
  END IF;
  v_status := CASE
    WHEN TG_OP <> 'DELETE'
      AND lower(COALESCE(NEW.status,'active'))='active' THEN 'active'
    ELSE 'inactive' END;

  INSERT INTO public.member_practitioner_assignments(
    member_practitioner_assignment_id,member_id,practitioner_person_id,
    assigned_by_person_id,status,notes,created_at,updated_at,
    ended_at,end_reason)
  VALUES (
    CASE WHEN TG_OP='DELETE' THEN OLD.member_facilitator_id
      ELSE NEW.member_facilitator_id END,
    CASE WHEN TG_OP='DELETE' THEN OLD.member_id ELSE NEW.member_id END,
    v_practitioner_person_id,
    v_assigned_by_person_id,v_status,
    CASE WHEN TG_OP='DELETE' THEN OLD.notes ELSE NEW.notes END,
    CASE WHEN TG_OP='DELETE' THEN OLD.created_at ELSE NEW.created_at END,
    now(),CASE WHEN v_status='inactive' THEN now() END,
    CASE WHEN TG_OP='DELETE' THEN 'Legacy facilitator assignment deleted'
      WHEN v_status='inactive' THEN 'Legacy facilitator assignment ended'
    END)
  ON CONFLICT (member_id,practitioner_person_id) DO UPDATE SET
    assigned_by_person_id=COALESCE(EXCLUDED.assigned_by_person_id,
      public.member_practitioner_assignments.assigned_by_person_id),
    status=EXCLUDED.status,notes=EXCLUDED.notes,updated_at=now(),
    ended_at=CASE WHEN EXCLUDED.status='active' THEN NULL ELSE COALESCE(
      public.member_practitioner_assignments.ended_at,EXCLUDED.ended_at) END,
    end_reason=CASE WHEN EXCLUDED.status='active' THEN NULL ELSE COALESCE(
      public.member_practitioner_assignments.end_reason,EXCLUDED.end_reason) END,
    ended_by_person_id=CASE WHEN EXCLUDED.status='active' THEN NULL ELSE
      public.member_practitioner_assignments.ended_by_person_id END;
  IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END;
$$;


--
-- Name: issue19_sync_legacy_practitioner_storage_location(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_sync_legacy_practitioner_storage_location() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_practitioner_person_id uuid;
  v_assigned_by_person_id uuid;
  v_status text;
BEGIN
  SELECT person_id INTO v_practitioner_person_id FROM public.members
  WHERE member_id=CASE WHEN TG_OP='DELETE'
    THEN OLD.facilitator_id ELSE NEW.facilitator_id END;
  IF v_practitioner_person_id IS NULL THEN
    IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
  END IF;
  IF TG_OP<>'DELETE' AND NEW.assigned_by_member_id IS NOT NULL THEN
    SELECT person_id INTO v_assigned_by_person_id FROM public.members
    WHERE member_id=NEW.assigned_by_member_id;
  END IF;
  v_status := CASE WHEN TG_OP<>'DELETE'
    AND lower(COALESCE(NEW.status,'active'))='active'
    THEN 'active' ELSE 'inactive' END;

  INSERT INTO public.practitioner_storage_location_access(
    practitioner_storage_location_access_id,practitioner_person_id,
    storage_location_name,status,assigned_by_person_id,notes,
    created_at,updated_at)
  VALUES (
    CASE WHEN TG_OP='DELETE'
      THEN OLD.facilitator_storage_location_access_id
      ELSE NEW.facilitator_storage_location_access_id END,
    v_practitioner_person_id,
    CASE WHEN TG_OP='DELETE'
      THEN OLD.storage_location_name ELSE NEW.storage_location_name END,
    v_status,v_assigned_by_person_id,
    CASE WHEN TG_OP='DELETE' THEN OLD.notes ELSE NEW.notes END,
    CASE WHEN TG_OP='DELETE' THEN OLD.created_at ELSE NEW.created_at END,
    now())
  ON CONFLICT (practitioner_person_id,storage_location_name) DO UPDATE SET
    status=EXCLUDED.status,
    assigned_by_person_id=COALESCE(EXCLUDED.assigned_by_person_id,
      public.practitioner_storage_location_access.assigned_by_person_id),
    notes=COALESCE(EXCLUDED.notes,
      public.practitioner_storage_location_access.notes),updated_at=now();
  IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END;
$$;


--
-- Name: issue19_sync_release_practitioner_identity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_sync_release_practitioner_identity() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member_person_id uuid;
  v_legacy_member_id uuid;
BEGIN
  IF NEW.facilitator_id IS NOT NULL THEN
    SELECT person_id INTO v_member_person_id FROM public.members
    WHERE member_id=NEW.facilitator_id;
    IF NEW.practitioner_person_id IS NULL THEN
      NEW.practitioner_person_id := v_member_person_id;
    ELSIF NEW.practitioner_person_id IS DISTINCT FROM v_member_person_id THEN
      RAISE EXCEPTION 'Release practitioner person does not match legacy facilitator member';
    END IF;
  ELSIF NEW.practitioner_person_id IS NOT NULL THEN
    SELECT member_id INTO v_legacy_member_id FROM public.members
    WHERE person_id=NEW.practitioner_person_id
    ORDER BY (status='active') DESC,created_at DESC LIMIT 1;
    NEW.facilitator_id := v_legacy_member_id;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: issue19_update_organization_identity(text, uuid, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_update_organization_identity(p_actor_email text, p_organization_id uuid, p_organization_name text, p_expected_version text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_organization public.organizations%ROWTYPE;
  v_organization_name text := NULLIF(btrim(p_organization_name),'');
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'directory_manager') THEN
    RAISE EXCEPTION 'Directory manager permission required';
  END IF;
  IF p_organization_id IS NULL THEN RAISE EXCEPTION 'Select an organization'; END IF;
  IF v_organization_name IS NULL THEN RAISE EXCEPTION 'Organization name is required'; END IF;
  IF NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Enter a reason for the identity change';
  END IF;

  SELECT o.* INTO v_organization FROM public.organizations o
  WHERE o.organization_id=p_organization_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Organization not found'; END IF;
  IF p_expected_version IS NULL OR p_expected_version IS DISTINCT FROM
     md5(jsonb_build_array(v_organization.organization_name)::text) THEN
    RAISE EXCEPTION 'This identity changed after the profile loaded; refresh and review it before saving';
  END IF;
  IF v_organization.organization_name IS NOT DISTINCT FROM v_organization_name THEN
    RAISE EXCEPTION 'No identity changes were supplied';
  END IF;

  UPDATE public.organizations SET organization_name=v_organization_name
  WHERE organization_id=p_organization_id;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'organization.identity_updated',
    'organization',p_organization_id::text,jsonb_build_object(
      'reason',btrim(p_reason),
      'contributor_id',(SELECT c.contributor_id FROM public.contributors c
        WHERE c.organization_id=p_organization_id),
      'previous',jsonb_build_object('organization_name',v_organization.organization_name),
      'current',jsonb_build_object('organization_name',v_organization_name)));
  RETURN p_organization_id;
END;
$$;


--
-- Name: FUNCTION issue19_update_organization_identity(p_actor_email text, p_organization_id uuid, p_organization_name text, p_expected_version text, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_update_organization_identity(p_actor_email text, p_organization_id uuid, p_organization_name text, p_expected_version text, p_reason text) IS 'Updates canonical organization identity with optimistic concurrency and old/new audit details.';


--
-- Name: issue19_update_person_identity(text, uuid, text, text, text, date, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue19_update_person_identity(p_actor_email text, p_person_id uuid, p_display_name text, p_first_name text, p_last_name text, p_date_of_birth date, p_expected_version text, p_reason text) RETURNS uuid
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_person public.people%ROWTYPE;
  v_display_name text := NULLIF(btrim(p_display_name),'');
  v_first_name text := NULLIF(btrim(p_first_name),'');
  v_last_name text := NULLIF(btrim(p_last_name),'');
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'directory_manager') THEN
    RAISE EXCEPTION 'Directory manager permission required';
  END IF;
  IF p_person_id IS NULL THEN RAISE EXCEPTION 'Select an individual'; END IF;
  IF v_display_name IS NULL THEN RAISE EXCEPTION 'Display name is required'; END IF;
  IF p_date_of_birth > current_date THEN
    RAISE EXCEPTION 'Birth date cannot be in the future';
  END IF;
  IF NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Enter a reason for the identity change';
  END IF;

  SELECT p.* INTO v_person FROM public.people p
  WHERE p.person_id=p_person_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Individual not found'; END IF;
  IF p_expected_version IS NULL OR p_expected_version IS DISTINCT FROM
     md5(jsonb_build_array(v_person.display_name,v_person.first_name,
       v_person.last_name,v_person.date_of_birth)::text) THEN
    RAISE EXCEPTION 'This identity changed after the profile loaded; refresh and review it before saving';
  END IF;
  IF v_person.display_name IS NOT DISTINCT FROM v_display_name
     AND v_person.first_name IS NOT DISTINCT FROM v_first_name
     AND v_person.last_name IS NOT DISTINCT FROM v_last_name
     AND v_person.date_of_birth IS NOT DISTINCT FROM p_date_of_birth THEN
    RAISE EXCEPTION 'No identity changes were supplied';
  END IF;

  UPDATE public.people SET display_name=v_display_name,
    first_name=v_first_name,last_name=v_last_name,date_of_birth=p_date_of_birth
  WHERE person_id=p_person_id;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'person.identity_updated','person',
    p_person_id::text,jsonb_build_object(
      'reason',btrim(p_reason),
      'member_id',(SELECT m.member_id FROM public.members m
        WHERE m.person_id=p_person_id),
      'contributor_id',(SELECT c.contributor_id FROM public.contributors c
        WHERE c.person_id=p_person_id),
      'previous',jsonb_build_object(
        'display_name',v_person.display_name,'first_name',v_person.first_name,
        'last_name',v_person.last_name,'date_of_birth',v_person.date_of_birth),
      'current',jsonb_build_object(
        'display_name',v_display_name,'first_name',v_first_name,
        'last_name',v_last_name,'date_of_birth',p_date_of_birth)));
  RETURN p_person_id;
END;
$$;


--
-- Name: FUNCTION issue19_update_person_identity(p_actor_email text, p_person_id uuid, p_display_name text, p_first_name text, p_last_name text, p_date_of_birth date, p_expected_version text, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue19_update_person_identity(p_actor_email text, p_person_id uuid, p_display_name text, p_first_name text, p_last_name text, p_date_of_birth date, p_expected_version text, p_reason text) IS 'Updates canonical person identity with optimistic concurrency and old/new audit details.';


--
-- Name: issue20_organization_terminology(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue20_organization_terminology() RETURNS TABLE(concept_key text, concept_kind text, singular_label text, plural_label text, short_label text, is_active boolean, description text, updated_at timestamp with time zone)
    LANGUAGE sql STABLE
    SET search_path TO 'public', 'pg_temp'
    AS $$
SELECT concept.concept_key,concept.concept_kind,term.singular_label,
  term.plural_label,term.short_label,term.is_active,concept.description,
  term.updated_at
FROM public.terminology_concepts concept
JOIN public.organization_terminology term
  ON term.concept_key=concept.concept_key
ORDER BY concept.concept_kind,concept.concept_key;
$$;


--
-- Name: FUNCTION issue20_organization_terminology(); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue20_organization_terminology() IS 'Returns stable concept keys and the deployment terminology used by application surfaces.';


--
-- Name: issue20_set_organization_terminology(text, text, text, text, text, boolean, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue20_set_organization_terminology(p_actor_email text, p_concept_key text, p_singular_label text, p_plural_label text, p_short_label text, p_is_active boolean, p_reason text) RETURNS boolean
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_previous public.organization_terminology%ROWTYPE;
  v_singular text := NULLIF(btrim(p_singular_label),'');
  v_plural text := NULLIF(btrim(p_plural_label),'');
  v_short text := NULLIF(btrim(p_short_label),'');
BEGIN
  IF NOT public.issue19_has_role(p_actor_email,'directory_manager') THEN
    RAISE EXCEPTION 'Directory manager permission required';
  END IF;
  IF NULLIF(btrim(p_concept_key),'') IS NULL OR v_singular IS NULL
     OR v_plural IS NULL OR p_is_active IS NULL
     OR NULLIF(btrim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'Concept, singular and plural labels, active state, and reason are required';
  END IF;
  IF char_length(v_singular)>80 OR char_length(v_plural)>80
     OR char_length(v_short)>40 THEN
    RAISE EXCEPTION 'Terminology label is too long';
  END IF;

  SELECT * INTO v_previous FROM public.organization_terminology
  WHERE concept_key=p_concept_key FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown terminology concept %',p_concept_key;
  END IF;
  IF v_previous.singular_label=v_singular
     AND v_previous.plural_label=v_plural
     AND v_previous.short_label IS NOT DISTINCT FROM v_short
     AND v_previous.is_active=p_is_active THEN
    RETURN false;
  END IF;

  UPDATE public.organization_terminology SET
    singular_label=v_singular,plural_label=v_plural,short_label=v_short,
    is_active=p_is_active,updated_by=lower(btrim(p_actor_email))
  WHERE concept_key=p_concept_key;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (lower(btrim(p_actor_email)),'organization_terminology.changed',
    'terminology_concept',p_concept_key,
    jsonb_build_object(
      'before',jsonb_build_object(
        'singular_label',v_previous.singular_label,
        'plural_label',v_previous.plural_label,
        'short_label',v_previous.short_label,
        'is_active',v_previous.is_active),
      'after',jsonb_build_object(
        'singular_label',v_singular,'plural_label',v_plural,
        'short_label',v_short,'is_active',p_is_active),
      'reason',btrim(p_reason)));
  RETURN true;
END;
$$;


--
-- Name: FUNCTION issue20_set_organization_terminology(p_actor_email text, p_concept_key text, p_singular_label text, p_plural_label text, p_short_label text, p_is_active boolean, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.issue20_set_organization_terminology(p_actor_email text, p_concept_key text, p_singular_label text, p_plural_label text, p_short_label text, p_is_active boolean, p_reason text) IS 'Audited directory-manager terminology update; never changes role identity or authorization.';


--
-- Name: contributor_member_links; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contributor_member_links (
    contributor_member_link_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    contributor_id uuid NOT NULL,
    member_id uuid NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    linked_at timestamp with time zone DEFAULT now() NOT NULL,
    linked_by uuid,
    ended_at timestamp with time zone,
    ended_by uuid,
    link_reason text,
    end_reason text,
    CONSTRAINT contributor_member_links_end_check CHECK ((((status = 'active'::text) AND (ended_at IS NULL)) OR ((status = 'ended'::text) AND (ended_at IS NOT NULL)))),
    CONSTRAINT contributor_member_links_status_check CHECK ((status = ANY (ARRAY['active'::text, 'ended'::text])))
);


--
-- Name: TABLE contributor_member_links; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.contributor_member_links IS 'Auditable history connecting an individual contributor to a member without merging either record.';


--
-- Name: link_contributor_to_member(uuid, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.link_contributor_to_member(p_contributor_id uuid, p_member_id uuid, p_actor_id uuid, p_reason text DEFAULT NULL::text) RETURNS public.contributor_member_links
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_link public.contributor_member_links%ROWTYPE;
BEGIN
  IF p_actor_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.members m WHERE m.member_id = p_actor_id
      AND m.status = 'active' AND m.is_facilitator IS TRUE
      AND m.is_donations_reviewer IS TRUE
  ) THEN RAISE EXCEPTION 'An active donations reviewer is required.'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.members m
    WHERE m.member_id = p_member_id AND m.status = 'active'
  ) THEN RAISE EXCEPTION 'The selected member is not active.'; END IF;

  INSERT INTO public.contributor_member_links
    (contributor_id, member_id, status, linked_by, link_reason)
  VALUES (p_contributor_id, p_member_id, 'active', p_actor_id,
          NULLIF(btrim(p_reason), ''))
  RETURNING * INTO v_link;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  SELECT actor.email, 'contributor.member_linked', 'contributor',
         p_contributor_id::text,
         jsonb_build_object('member_id', p_member_id, 'actor_id', p_actor_id,
                            'reason', NULLIF(btrim(p_reason), ''))
  FROM public.members actor WHERE actor.member_id = p_actor_id;
  RETURN v_link;
END $$;


--
-- Name: FUNCTION link_contributor_to_member(p_contributor_id uuid, p_member_id uuid, p_actor_id uuid, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.link_contributor_to_member(p_contributor_id uuid, p_member_id uuid, p_actor_id uuid, p_reason text) IS 'Links an individual contributor to an active member while preserving both records and link history.';


--
-- Name: listmonk_mark_sync_failure(uuid, text, jsonb, interval); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.listmonk_mark_sync_failure(p_queue_id uuid, p_error text, p_response jsonb DEFAULT '{}'::jsonb, p_retry_after interval DEFAULT '00:05:00'::interval) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_queue public.listmonk_sync_queue%ROWTYPE;
  v_final_status text;
BEGIN
  SELECT * INTO v_queue
  FROM public.listmonk_sync_queue
  WHERE listmonk_sync_queue_id = p_queue_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'listmonk_sync_queue_id % not found', p_queue_id;
  END IF;

  v_final_status := CASE WHEN v_queue.attempts >= 5 THEN 'failed' ELSE 'pending' END;

  UPDATE public.listmonk_sync_queue
  SET status = v_final_status,
      available_at = CASE WHEN v_final_status = 'pending' THEN now() + p_retry_after ELSE available_at END,
      locked_at = NULL,
      last_error = NULLIF(p_error, ''),
      response_payload = COALESCE(p_response, '{}'::jsonb),
      updated_at = now()
  WHERE listmonk_sync_queue_id = p_queue_id;

  UPDATE public.member_emails
  SET listmonk_sync_status = CASE WHEN v_final_status = 'failed' THEN 'failed' ELSE 'pending' END,
      listmonk_sync_error = NULLIF(p_error, ''),
      updated_at = now()
  WHERE member_email_id = v_queue.member_email_id;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    v_queue.actor,
    'mailing.listmonk_sync_failed',
    'member_email',
    v_queue.member_email_id::text,
    jsonb_build_object(
      'queue_id', v_queue.listmonk_sync_queue_id,
      'event_type', v_queue.event_type,
      'source', v_queue.source,
      'email_normalized', v_queue.email_normalized,
      'attempts', v_queue.attempts,
      'final_status', v_final_status,
      'error', NULLIF(p_error, ''),
      'response', COALESCE(p_response, '{}'::jsonb)
    )
  );
END;
$$;


--
-- Name: listmonk_mark_sync_success(uuid, integer, uuid, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.listmonk_mark_sync_success(p_queue_id uuid, p_listmonk_subscriber_id integer DEFAULT NULL::integer, p_listmonk_subscriber_uuid uuid DEFAULT NULL::uuid, p_response jsonb DEFAULT '{}'::jsonb) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_queue public.listmonk_sync_queue%ROWTYPE;
BEGIN
  UPDATE public.listmonk_sync_queue
  SET status = 'succeeded',
      processed_at = now(),
      locked_at = NULL,
      response_payload = COALESCE(p_response, '{}'::jsonb),
      last_error = NULL,
      updated_at = now()
  WHERE listmonk_sync_queue_id = p_queue_id
  RETURNING * INTO v_queue;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'listmonk_sync_queue_id % not found', p_queue_id;
  END IF;

  UPDATE public.member_emails
  SET listmonk_subscriber_id = COALESCE(p_listmonk_subscriber_id, listmonk_subscriber_id),
      listmonk_subscriber_uuid = COALESCE(p_listmonk_subscriber_uuid, listmonk_subscriber_uuid),
      listmonk_synced_at = now(),
      listmonk_sync_status = 'synced',
      listmonk_sync_error = NULL,
      updated_at = now()
  WHERE member_email_id = v_queue.member_email_id;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    v_queue.actor,
    'mailing.listmonk_sync_succeeded',
    'member_email',
    v_queue.member_email_id::text,
    jsonb_build_object(
      'queue_id', v_queue.listmonk_sync_queue_id,
      'event_type', v_queue.event_type,
      'source', v_queue.source,
      'email_normalized', v_queue.email_normalized,
      'listmonk_list_id', v_queue.listmonk_list_id,
      'listmonk_subscriber_id', p_listmonk_subscriber_id,
      'listmonk_subscriber_uuid', p_listmonk_subscriber_uuid,
      'response', COALESCE(p_response, '{}'::jsonb)
    )
  );
END;
$$;


--
-- Name: listmonk_record_external_unsubscribe(text, integer, uuid, text, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.listmonk_record_external_unsubscribe(p_email text, p_listmonk_subscriber_id integer DEFAULT NULL::integer, p_listmonk_subscriber_uuid uuid DEFAULT NULL::uuid, p_source text DEFAULT 'listmonk_unsubscribe_poll'::text, p_raw jsonb DEFAULT '{}'::jsonb) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_count integer := 0;
  v_row public.member_emails%ROWTYPE;
BEGIN
  FOR v_row IN
    SELECT *
    FROM public.member_emails
    WHERE email_normalized = lower(btrim(p_email))
      AND COALESCE(status, 'active') = 'active'
  LOOP
    UPDATE public.member_emails
    SET mailing_subscription_status = 'unsubscribed',
        mailing_unsubscribed_at = COALESCE(mailing_unsubscribed_at, now()),
        mailing_unsubscribe_source = COALESCE(NULLIF(p_source, ''), 'listmonk_unsubscribe_poll'),
        mailing_unsubscribe_reason = 'Unsubscribe observed in listmonk',
        listmonk_subscriber_id = COALESCE(p_listmonk_subscriber_id, listmonk_subscriber_id),
        listmonk_subscriber_uuid = COALESCE(p_listmonk_subscriber_uuid, listmonk_subscriber_uuid),
        listmonk_synced_at = now(),
        listmonk_sync_status = 'synced',
        listmonk_sync_error = NULL,
        updated_at = now()
    WHERE member_email_id = v_row.member_email_id;

    INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
    VALUES (
      'listmonk',
      'mailing.unsubscribe_observed_from_listmonk',
      'member_email',
      v_row.member_email_id::text,
      jsonb_build_object(
        'member_id', v_row.member_id,
        'email', v_row.email,
        'email_normalized', v_row.email_normalized,
        'source', COALESCE(NULLIF(p_source, ''), 'listmonk_unsubscribe_poll'),
        'listmonk_subscriber_id', p_listmonk_subscriber_id,
        'listmonk_subscriber_uuid', p_listmonk_subscriber_uuid,
        'raw', COALESCE(p_raw, '{}'::jsonb)
      )
    );

    v_count := v_count + 1;
  END LOOP;

  RETURN v_count;
END;
$$;


--
-- Name: match_contributor_identity(text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.match_contributor_identity(p_provider text, p_provider_identity text DEFAULT NULL::text, p_email text DEFAULT NULL::text, p_phone text DEFAULT NULL::text) RETURNS TABLE(contributor_id uuid, member_id uuid, match_method text, match_score integer)
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor_id uuid;
  v_member_id uuid;
  v_method text;
  v_score integer;
  v_email text := NULLIF(lower(btrim(p_email)), '');
  v_phone text := NULLIF(public.normalize_us_phone(p_phone), '');
BEGIN
  -- Provider-native contact identity is strongest and globally unique within
  -- the provider by schema constraint.
  IF NULLIF(btrim(p_provider_identity), '') IS NOT NULL THEN
    SELECT cei.contributor_id, 'provider_identity', 120
    INTO v_contributor_id, v_method, v_score
    FROM public.contributor_external_identities cei
    JOIN public.contributors c ON c.contributor_id = cei.contributor_id
    WHERE lower(btrim(cei.provider)) = lower(btrim(p_provider))
      AND btrim(cei.provider_identity) = btrim(p_provider_identity)
      AND cei.status = 'active'
      AND c.status = 'active'
    LIMIT 1;
  END IF;

  -- Email is an automatic match only when exactly one active contributor has
  -- it. Shared organization/person inboxes therefore go to review.
  IF v_contributor_id IS NULL AND v_email IS NOT NULL THEN
    SELECT min(ce.contributor_id::text)::uuid, 'contributor_email', 100
    INTO v_contributor_id, v_method, v_score
    FROM public.contributor_emails ce
    JOIN public.contributors c ON c.contributor_id = ce.contributor_id
    WHERE ce.email_normalized = v_email
      AND ce.status = 'active'
      AND c.status = 'active'
    HAVING count(DISTINCT ce.contributor_id) = 1;
  END IF;

  -- During migration, a member may not yet have a contributor. A unique member
  -- email match creates the compatibility contributor lazily.
  IF v_contributor_id IS NULL AND v_email IS NOT NULL THEN
    SELECT min(matches.member_id::text)::uuid
    INTO v_member_id
    FROM (
      SELECT me.member_id
      FROM public.member_emails me
      JOIN public.members m ON m.member_id = me.member_id
      WHERE me.email_normalized = v_email
        AND me.status = 'active'
        AND m.status = 'active'

      UNION

      SELECT m.member_id
      FROM public.members m
      WHERE lower(btrim(m.email)) = v_email
        AND m.status = 'active'
    ) matches
    HAVING count(DISTINCT matches.member_id) = 1;

    IF v_member_id IS NOT NULL THEN
      v_contributor_id := public.ensure_member_contributor(v_member_id);
      v_method := 'member_email';
      v_score := 95;
    END IF;
  END IF;

  -- Phones may be shared. Match only when the normalized value identifies one
  -- active contributor.
  IF v_contributor_id IS NULL AND v_phone IS NOT NULL THEN
    SELECT min(cp.contributor_id::text)::uuid, 'contributor_phone', 85
    INTO v_contributor_id, v_method, v_score
    FROM public.contributor_phones cp
    JOIN public.contributors c ON c.contributor_id = cp.contributor_id
    WHERE cp.phone_normalized = v_phone
      AND cp.status = 'active'
      AND c.status = 'active'
    HAVING count(DISTINCT cp.contributor_id) = 1;
  END IF;

  IF v_contributor_id IS NULL AND v_phone IS NOT NULL THEN
    SELECT min(matches.member_id::text)::uuid
    INTO v_member_id
    FROM (
      SELECT mp.member_id
      FROM public.member_phones mp
      JOIN public.members m ON m.member_id = mp.member_id
      WHERE mp.phone_normalized = v_phone
        AND mp.status = 'active'
        AND m.status = 'active'

      UNION

      SELECT m.member_id
      FROM public.members m
      WHERE public.normalize_us_phone(m.phone) = v_phone
        AND m.status = 'active'
    ) matches
    HAVING count(DISTINCT matches.member_id) = 1;

    IF v_member_id IS NOT NULL THEN
      v_contributor_id := public.ensure_member_contributor(v_member_id);
      v_method := 'member_phone';
      v_score := 80;
    END IF;
  END IF;

  IF v_contributor_id IS NULL THEN
    RETURN;
  END IF;

  SELECT cml.member_id
  INTO v_member_id
  FROM public.contributor_member_links cml
  WHERE cml.contributor_id = v_contributor_id
    AND cml.status = 'active'
  LIMIT 1;

  contributor_id := v_contributor_id;
  member_id := v_member_id;
  match_method := v_method;
  match_score := v_score;
  RETURN NEXT;
END;
$$;


--
-- Name: FUNCTION match_contributor_identity(p_provider text, p_provider_identity text, p_email text, p_phone text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.match_contributor_identity(p_provider text, p_provider_identity text, p_email text, p_phone text) IS 'Matches provider identity, unique contributor email/phone, then unique member contact fallback in descending confidence order.';


--
-- Name: member_address_fingerprint(text, text, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_address_fingerprint(p_address_1 text, p_address_2 text, p_city text, p_state text, p_postal_code text, p_country text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
  SELECT NULLIF(
    concat_ws('|',
      COALESCE(public.member_contact_normalize_text(p_address_1), ''),
      COALESCE(public.member_contact_normalize_text(p_address_2), ''),
      COALESCE(public.member_contact_normalize_text(p_city), ''),
      COALESCE(public.member_contact_normalize_text(p_state), ''),
      COALESCE(public.member_contact_normalize_postal_code(p_postal_code), ''),
      COALESCE(public.member_contact_normalize_text(COALESCE(NULLIF(p_country, ''), 'USA')), '')
    ),
    '|||||'
  );
$$;


--
-- Name: member_address_identity_key(text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_address_identity_key(p_address_1 text, p_address_2 text, p_postal_code text, p_country text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
  WITH parts AS (
    SELECT
      public.member_address_normalize_street(p_address_1) AS address_1,
      public.member_address_normalize_unit(p_address_2) AS address_2,
      public.member_address_identity_postal(
        p_postal_code,
        p_country
      ) AS postal_code,
      public.member_address_normalize_country(p_country) AS country
  )
  SELECT CASE
    WHEN address_1 IS NULL OR postal_code IS NULL THEN NULL
    ELSE concat_ws(
      '|',
      address_1,
      COALESCE(address_2, ''),
      postal_code,
      country
    )
  END
  FROM parts;
$$;


--
-- Name: FUNCTION member_address_identity_key(p_address_1 text, p_address_2 text, p_postal_code text, p_country text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.member_address_identity_key(p_address_1 text, p_address_2 text, p_postal_code text, p_country text) IS 'Returns a stable physical-address identity key using normalized street, unit, postal code, and country; city, state, and address type are intentionally excluded.';


--
-- Name: member_address_identity_postal(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_address_identity_postal(p_postal_code text, p_country text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $_$
  WITH normalized AS (
    SELECT
      public.member_contact_normalize_postal_code(p_postal_code) AS postal,
      public.member_address_normalize_country(p_country) AS country
  )
  SELECT CASE
    WHEN postal IS NULL THEN NULL
    WHEN country = 'us' AND postal ~ '^[0-9]{5}([0-9]{4})?$'
      THEN left(postal, 5)
    ELSE postal
  END
  FROM normalized;
$_$;


--
-- Name: member_address_normalize_country(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_address_normalize_country(p_text text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
  SELECT CASE COALESCE(
    public.member_contact_normalize_text(NULLIF(p_text, '')),
    'usa'
  )
    WHEN 'us' THEN 'us'
    WHEN 'usa' THEN 'us'
    WHEN 'united states' THEN 'us'
    WHEN 'united states of america' THEN 'us'
    WHEN 'ca' THEN 'ca'
    WHEN 'canada' THEN 'ca'
    ELSE COALESCE(
      public.member_contact_normalize_text(NULLIF(p_text, '')),
      'us'
    )
  END;
$$;


--
-- Name: member_address_normalize_street(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_address_normalize_street(p_text text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $_$
  WITH normalized AS (
    SELECT COALESCE(public.member_contact_normalize_text(p_text), '') AS value
  )
  SELECT NULLIF(
    btrim(
      regexp_replace(
        regexp_replace(
          regexp_replace(
            regexp_replace(
              regexp_replace(
                regexp_replace(
                  regexp_replace(
                    regexp_replace(
                      regexp_replace(
                        regexp_replace(
                          regexp_replace(
                            regexp_replace(
                              regexp_replace(
                                regexp_replace(
                                  regexp_replace(
                                    regexp_replace(value, '(^| )north( |$)', '\1n\2', 'g'),
                                    '(^| )south( |$)', '\1s\2', 'g'
                                  ),
                                  '(^| )east( |$)', '\1e\2', 'g'
                                ),
                                '(^| )west( |$)', '\1w\2', 'g'
                              ),
                              '(^| )street( |$)', '\1st\2', 'g'
                            ),
                            '(^| )avenue( |$)', '\1ave\2', 'g'
                          ),
                          '(^| )road( |$)', '\1rd\2', 'g'
                        ),
                        '(^| )drive( |$)', '\1dr\2', 'g'
                      ),
                      '(^| )court( |$)', '\1ct\2', 'g'
                    ),
                    '(^| )lane( |$)', '\1ln\2', 'g'
                  ),
                  '(^| )boulevard( |$)', '\1blvd\2', 'g'
                ),
                '(^| )parkway( |$)', '\1pkwy\2', 'g'
              ),
              '(^| )place( |$)', '\1pl\2', 'g'
            ),
            '(^| )terrace( |$)', '\1ter\2', 'g'
          ),
          '(^| )trail( |$)', '\1trl\2', 'g'
        ),
        '(^| )highway( |$)', '\1hwy\2', 'g'
      )
    ),
    ''
  )
  FROM normalized;
$_$;


--
-- Name: member_address_normalize_unit(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_address_normalize_unit(p_text text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
  WITH normalized AS (
    SELECT COALESCE(public.member_contact_normalize_text(p_text), '') AS value
  )
  SELECT NULLIF(
    regexp_replace(
      value,
      '^(apartment|apt|unit|suite|ste) ',
      '',
      'g'
    ),
    ''
  )
  FROM normalized;
$$;


--
-- Name: member_contact_normalize_postal_code(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_contact_normalize_postal_code(p_text text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
  SELECT NULLIF(upper(regexp_replace(COALESCE(p_text, ''), '[^a-z0-9]+', '', 'gi')), '');
$$;


--
-- Name: member_contact_normalize_text(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_contact_normalize_text(p_text text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
  SELECT NULLIF(
    btrim(
      regexp_replace(
        regexp_replace(lower(COALESCE(p_text, '')), '[^a-z0-9]+', ' ', 'g'),
        '\s+',
        ' ',
        'g'
      )
    ),
    ''
  );
$$;


--
-- Name: member_emails; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_emails (
    member_email_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    member_id uuid NOT NULL,
    email text NOT NULL,
    email_normalized text GENERATED ALWAYS AS (lower(btrim(email))) STORED,
    is_primary boolean DEFAULT false NOT NULL,
    is_verified boolean DEFAULT false NOT NULL,
    source text,
    notes text,
    status text DEFAULT 'active'::text NOT NULL,
    archived_at timestamp with time zone,
    archived_by uuid,
    archive_reason text,
    verified_at timestamp with time zone,
    verified_by uuid,
    verification_source text,
    verification_notes text,
    mailing_subscription_status text DEFAULT 'subscribed'::text NOT NULL,
    mailing_subscription_source text,
    mailing_unsubscribed_at timestamp with time zone,
    mailing_unsubscribe_source text,
    mailing_unsubscribe_reason text,
    listmonk_list_id integer,
    listmonk_subscriber_id integer,
    listmonk_subscriber_uuid uuid,
    listmonk_synced_at timestamp with time zone,
    listmonk_sync_status text,
    listmonk_sync_error text,
    CONSTRAINT member_emails_listmonk_sync_status_chk CHECK (((listmonk_sync_status IS NULL) OR (listmonk_sync_status = ANY (ARRAY['pending'::text, 'synced'::text, 'failed'::text])))),
    CONSTRAINT member_emails_mailing_subscription_status_chk CHECK ((mailing_subscription_status = ANY (ARRAY['subscribed'::text, 'not_subscribed'::text, 'unsubscribed'::text, 'suppressed'::text, 'sync_error'::text])))
);


--
-- Name: member_email_request_mailing_subscribe(uuid, text, text, text, jsonb, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_email_request_mailing_subscribe(p_member_email_id uuid, p_actor text DEFAULT NULL::text, p_source text DEFAULT 'signaturegate_interface'::text, p_reason text DEFAULT NULL::text, p_raw jsonb DEFAULT '{}'::jsonb, p_enqueue_listmonk boolean DEFAULT true) RETURNS public.member_emails
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_email public.member_emails%ROWTYPE;
BEGIN
  UPDATE public.member_emails
  SET mailing_subscription_status = 'subscribed',
      mailing_subscription_source = COALESCE(NULLIF(p_source, ''), 'signaturegate_interface'),
      mailing_unsubscribed_at = NULL,
      mailing_unsubscribe_source = NULL,
      mailing_unsubscribe_reason = NULL,
      listmonk_sync_status = CASE WHEN p_enqueue_listmonk THEN 'pending' ELSE 'synced' END,
      listmonk_sync_error = NULL,
      updated_at = now()
  WHERE member_email_id = p_member_email_id
  RETURNING * INTO v_email;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'member_email_id % not found', p_member_email_id;
  END IF;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    NULLIF(lower(btrim(p_actor)), ''),
    'mailing.subscribe_recorded',
    'member_email',
    v_email.member_email_id::text,
    jsonb_build_object(
      'member_id', v_email.member_id,
      'email', v_email.email,
      'email_normalized', v_email.email_normalized,
      'source', COALESCE(NULLIF(p_source, ''), 'signaturegate_interface'),
      'reason', NULLIF(p_reason, ''),
      'enqueue_listmonk', p_enqueue_listmonk,
      'raw', COALESCE(p_raw, '{}'::jsonb)
    )
  );

  IF p_enqueue_listmonk THEN
    PERFORM public.enqueue_listmonk_email_sync(
      v_email.member_email_id,
      'subscribe',
      COALESCE(NULLIF(p_source, ''), 'signaturegate_interface'),
      p_actor,
      jsonb_build_object('reason', NULLIF(p_reason, ''), 'raw', COALESCE(p_raw, '{}'::jsonb))
    );
  END IF;

  RETURN v_email;
END;
$$;


--
-- Name: member_email_request_mailing_unsubscribe(uuid, text, text, text, jsonb, boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_email_request_mailing_unsubscribe(p_member_email_id uuid, p_actor text DEFAULT NULL::text, p_source text DEFAULT 'signaturegate_interface'::text, p_reason text DEFAULT NULL::text, p_raw jsonb DEFAULT '{}'::jsonb, p_enqueue_listmonk boolean DEFAULT true) RETURNS public.member_emails
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_email public.member_emails%ROWTYPE;
BEGIN
  UPDATE public.member_emails
  SET mailing_subscription_status = 'unsubscribed',
      mailing_unsubscribed_at = COALESCE(mailing_unsubscribed_at, now()),
      mailing_unsubscribe_source = COALESCE(NULLIF(p_source, ''), 'signaturegate_interface'),
      mailing_unsubscribe_reason = NULLIF(p_reason, ''),
      listmonk_sync_status = CASE WHEN p_enqueue_listmonk THEN 'pending' ELSE 'synced' END,
      listmonk_sync_error = NULL,
      updated_at = now()
  WHERE member_email_id = p_member_email_id
  RETURNING * INTO v_email;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'member_email_id % not found', p_member_email_id;
  END IF;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    NULLIF(lower(btrim(p_actor)), ''),
    'mailing.unsubscribe_recorded',
    'member_email',
    v_email.member_email_id::text,
    jsonb_build_object(
      'member_id', v_email.member_id,
      'email', v_email.email,
      'email_normalized', v_email.email_normalized,
      'source', COALESCE(NULLIF(p_source, ''), 'signaturegate_interface'),
      'reason', NULLIF(p_reason, ''),
      'enqueue_listmonk', p_enqueue_listmonk,
      'raw', COALESCE(p_raw, '{}'::jsonb)
    )
  );

  IF p_enqueue_listmonk THEN
    PERFORM public.enqueue_listmonk_email_sync(
      v_email.member_email_id,
      'unsubscribe',
      COALESCE(NULLIF(p_source, ''), 'signaturegate_interface'),
      p_actor,
      jsonb_build_object('reason', NULLIF(p_reason, ''), 'raw', COALESCE(p_raw, '{}'::jsonb))
    );
  END IF;

  RETURN v_email;
END;
$$;


--
-- Name: member_email_set_primary(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_email_set_primary(p_member_email_id uuid, p_actor_member_id uuid DEFAULT NULL::uuid) RETURNS public.member_emails
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_row public.member_emails;
BEGIN
  SELECT *
  INTO v_row
  FROM public.member_emails
  WHERE member_email_id = p_member_email_id
    AND COALESCE(status, 'active') = 'active';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active member_email_id % not found', p_member_email_id
      USING ERRCODE = 'no_data_found';
  END IF;

  UPDATE public.member_emails
  SET
    is_primary = false,
    updated_at = now()
  WHERE member_id = v_row.member_id
    AND member_email_id <> p_member_email_id
    AND COALESCE(status, 'active') = 'active'
    AND COALESCE(is_primary, false) = true;

  UPDATE public.member_emails
  SET
    is_primary = true,
    updated_at = now(),
    verified_by = COALESCE(verified_by, p_actor_member_id)
  WHERE member_email_id = p_member_email_id
  RETURNING * INTO v_row;

  RETURN v_row;
END;
$$;


--
-- Name: member_emails_enforce_single_primary_trg(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.member_emails_enforce_single_primary_trg() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF COALESCE(NEW.status, 'active') = 'active'
     AND COALESCE(NEW.is_primary, false) = true THEN
    UPDATE public.member_emails
    SET
      is_primary = false,
      updated_at = now()
    WHERE member_id = NEW.member_id
      AND member_email_id <> NEW.member_email_id
      AND COALESCE(status, 'active') = 'active'
      AND COALESCE(is_primary, false) = true;
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: normalize_us_phone(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.normalize_us_phone(p_phone text) RETURNS text
    LANGUAGE sql IMMUTABLE
    AS $$
  SELECT CASE
    WHEN p_phone IS NULL THEN NULL
    WHEN length(regexp_replace(p_phone, '\D', '', 'g')) = 11
      AND left(regexp_replace(p_phone, '\D', '', 'g'), 1) = '1'
      THEN right(regexp_replace(p_phone, '\D', '', 'g'), 10)
    ELSE regexp_replace(p_phone, '\D', '', 'g')
  END;
$$;


--
-- Name: prevent_confirmed_cash_deposit_item_mutation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prevent_confirmed_cash_deposit_item_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_batch_status text;
BEGIN
  SELECT status
  INTO v_batch_status
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id =
    CASE WHEN TG_OP = 'DELETE'
      THEN OLD.deposit_batch_id
      ELSE NEW.deposit_batch_id
    END;

  IF v_batch_status = 'confirmed' THEN
    RAISE EXCEPTION
      'Items in confirmed cash deposit batch % are immutable.',
      CASE WHEN TG_OP = 'DELETE'
        THEN OLD.deposit_batch_id
        ELSE NEW.deposit_batch_id
      END;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: prevent_confirmed_cash_deposit_mutation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prevent_confirmed_cash_deposit_mutation() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $sg$
DECLARE
  v_sync_status text;
  v_actor_id uuid;
  v_reason text;
BEGIN
  IF OLD.status = 'confirmed' THEN
    IF TG_OP = 'UPDATE'
       AND NEW.deposit_date IS DISTINCT FROM OLD.deposit_date
       AND (
         to_jsonb(NEW) - 'deposit_date' - 'updated_at'
       ) = (
         to_jsonb(OLD) - 'deposit_date' - 'updated_at'
       )
    THEN
      BEGIN
        v_actor_id := NULLIF(
          current_setting(
            'signaturegate.cash_deposit_correction_actor',
            true
          ),
          ''
        )::uuid;
      EXCEPTION
        WHEN invalid_text_representation THEN
          v_actor_id := NULL;
      END;

      v_reason := NULLIF(
        btrim(
          current_setting(
            'signaturegate.cash_deposit_correction_reason',
            true
          )
        ),
        ''
      );

      IF v_actor_id IS NOT NULL AND v_reason IS NOT NULL THEN
        PERFORM public.assert_cash_deposit_verifier(v_actor_id);

        SELECT status
        INTO v_sync_status
        FROM public.cash_deposit_erp_sync
        WHERE deposit_batch_id = OLD.deposit_batch_id;

        IF v_sync_status IS NULL
           OR v_sync_status IN ('pending', 'failed')
        THEN
          RETURN NEW;
        END IF;
      END IF;
    END IF;

    RAISE EXCEPTION
      'Confirmed cash deposit batch % is immutable.',
      OLD.deposit_batch_id;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;

  RETURN NEW;
END;
$sg$;

--
-- Name: reconcile_linked_person(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reconcile_linked_person() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_member_person uuid;
  v_donor_person uuid;
  v_keep uuid;
  v_drop uuid;
  v_member_name text;
  v_donor_name text;
  v_member_first text;
  v_member_last text;
  v_donor_first text;
  v_donor_last text;
BEGIN
  IF NEW.status <> 'active' THEN RETURN NULL; END IF;
  SELECT m.person_id, p.display_name, p.first_name, p.last_name
    INTO v_member_person, v_member_name, v_member_first, v_member_last
    FROM public.members m JOIN public.people p ON p.person_id = m.person_id
    WHERE m.member_id = NEW.member_id FOR UPDATE OF m;
  SELECT c.person_id, p.display_name, p.first_name, p.last_name
    INTO v_donor_person, v_donor_name, v_donor_first, v_donor_last
    FROM public.contributors c JOIN public.people p ON p.person_id = c.person_id
    WHERE c.contributor_id = NEW.contributor_id FOR UPDATE OF c;

  IF v_member_person = v_donor_person THEN RETURN NULL; END IF;
  SELECT CASE WHEN cp.created_at < mp.created_at
              THEN v_donor_person ELSE v_member_person END
  INTO v_keep
  FROM public.people cp CROSS JOIN public.people mp
  WHERE cp.person_id = v_donor_person AND mp.person_id = v_member_person;

  INSERT INTO public.person_identity_review
    (person_id, member_id, contributor_id, member_name, contributor_name,
     member_names, contributor_names)
  SELECT v_keep, NEW.member_id, NEW.contributor_id,
    v_member_name, v_donor_name,
    jsonb_build_object('first_name', v_member_first, 'last_name', v_member_last),
    jsonb_build_object('first_name', v_donor_first, 'last_name', v_donor_last)
  WHERE (v_member_first, v_member_last, lower(btrim(v_member_name)))
    IS DISTINCT FROM (v_donor_first, v_donor_last, lower(btrim(v_donor_name)))
  ON CONFLICT (member_id, contributor_id) DO NOTHING;

  IF v_keep = v_donor_person THEN
    v_drop := v_member_person;
    UPDATE public.members SET person_id = v_keep WHERE member_id = NEW.member_id;
  ELSE
    v_drop := v_donor_person;
    UPDATE public.contributors SET person_id = v_keep
    WHERE contributor_id = NEW.contributor_id;
  END IF;

  DELETE FROM public.people p WHERE p.person_id = v_drop
    AND NOT EXISTS (SELECT 1 FROM public.members m WHERE m.person_id = v_drop)
    AND NOT EXISTS (SELECT 1 FROM public.contributors c WHERE c.person_id = v_drop)
    AND NOT EXISTS (SELECT 1 FROM public.person_identity_review r WHERE r.person_id = v_drop);
  RETURN NULL;
END $$;


--
-- Name: donations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.donations (
    donation_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    member_id uuid,
    provider text NOT NULL,
    provider_reference text,
    amount_cents integer,
    currency text DEFAULT 'USD'::text,
    donated_at timestamp with time zone,
    notes text,
    status text DEFAULT 'imported'::text NOT NULL,
    facilitator_id uuid,
    reviewer_id uuid,
    reviewed_at timestamp with time zone,
    review_notes text,
    donor_kind text NOT NULL,
    contributor_id uuid,
    CONSTRAINT donations_donor_identity_check CHECK ((((donor_kind = 'identified'::text) AND (contributor_id IS NOT NULL)) OR ((donor_kind = ANY (ARRAY['anonymous'::text, 'unresolved'::text])) AND (contributor_id IS NULL) AND (member_id IS NULL)))),
    CONSTRAINT donations_donor_kind_check CHECK ((donor_kind = ANY (ARRAY['identified'::text, 'anonymous'::text, 'unresolved'::text]))),
    CONSTRAINT donations_donor_kind_provider_check CHECK ((((donor_kind <> 'anonymous'::text) OR (provider = 'cash'::text)) AND ((donor_kind <> 'unresolved'::text) OR (provider <> 'cash'::text))))
);


--
-- Name: COLUMN donations.donor_kind; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.donations.donor_kind IS 'Donation identity state: identified contributor, deliberately anonymous cash, or unresolved provider import.';


--
-- Name: COLUMN donations.contributor_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.donations.contributor_id IS 'Identified contributor for the donation. Membership remains optional and is retained in member_id only as a compatibility projection.';


--
-- Name: record_cash_donation(uuid, boolean, integer, timestamp with time zone, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_cash_donation(p_member_id uuid, p_is_anonymous boolean, p_amount_cents integer, p_donated_at timestamp with time zone, p_notes text, p_facilitator_id uuid) RETURNS public.donations
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  RETURN public.record_cash_donation_for_contributor(
    CASE
      WHEN COALESCE(p_is_anonymous, false) THEN NULL
      ELSE public.ensure_member_contributor(p_member_id)
    END,
    p_is_anonymous,
    p_amount_cents,
    p_donated_at,
    p_notes,
    p_facilitator_id
  );
END;
$$;


--
-- Name: FUNCTION record_cash_donation(p_member_id uuid, p_is_anonymous boolean, p_amount_cents integer, p_donated_at timestamp with time zone, p_notes text, p_facilitator_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.record_cash_donation(p_member_id uuid, p_is_anonymous boolean, p_amount_cents integer, p_donated_at timestamp with time zone, p_notes text, p_facilitator_id uuid) IS 'Records member-linked or deliberately anonymous cash as pending review without creating a synthetic member.';


--
-- Name: record_cash_donation_for_contributor(uuid, boolean, integer, timestamp with time zone, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_cash_donation_for_contributor(p_contributor_id uuid, p_is_anonymous boolean, p_amount_cents integer, p_donated_at timestamp with time zone, p_notes text, p_facilitator_id uuid) RETURNS public.donations
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_result public.donations%ROWTYPE;
  v_member_id uuid;
BEGIN
  IF p_facilitator_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.members m
    WHERE m.member_id = p_facilitator_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
  ) THEN
    RAISE EXCEPTION 'An active facilitator is required to record a cash donation.';
  END IF;

  IF p_amount_cents IS NULL OR p_amount_cents <= 0 THEN
    RAISE EXCEPTION 'Cash donation amount must be positive.';
  END IF;

  IF COALESCE(p_is_anonymous, false) THEN
    IF p_contributor_id IS NOT NULL THEN
      RAISE EXCEPTION 'Anonymous cash donations cannot reference a contributor.';
    END IF;
  ELSIF p_contributor_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.contributors c
    WHERE c.contributor_id = p_contributor_id
      AND c.status = 'active'
  ) THEN
    RAISE EXCEPTION 'An active contributor is required unless cash is explicitly anonymous.';
  END IF;

  IF p_contributor_id IS NOT NULL THEN
    SELECT cml.member_id INTO v_member_id
    FROM public.contributor_member_links cml
    WHERE cml.contributor_id = p_contributor_id
      AND cml.status = 'active'
    LIMIT 1;
  END IF;

  INSERT INTO public.donations (
    contributor_id,
    member_id,
    donor_kind,
    provider,
    amount_cents,
    currency,
    donated_at,
    notes,
    status,
    facilitator_id
  )
  VALUES (
    CASE WHEN COALESCE(p_is_anonymous, false) THEN NULL ELSE p_contributor_id END,
    CASE WHEN COALESCE(p_is_anonymous, false) THEN NULL ELSE v_member_id END,
    CASE WHEN COALESCE(p_is_anonymous, false) THEN 'anonymous' ELSE 'identified' END,
    'cash',
    p_amount_cents,
    'USD',
    COALESCE(p_donated_at, now()),
    NULLIF(btrim(p_notes), ''),
    'pending_review',
    p_facilitator_id
  )
  RETURNING * INTO v_result;

  RETURN v_result;
END;
$$;


--
-- Name: record_cash_donation_identity(text, boolean, integer, timestamp with time zone, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_cash_donation_identity(p_choice text, p_is_anonymous boolean, p_amount_cents integer, p_donated_at timestamp with time zone, p_notes text, p_facilitator_id uuid) RETURNS public.donations
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor_id uuid;
BEGIN
  IF COALESCE(p_is_anonymous, false) OR p_choice = '__anonymous__' THEN
    RETURN public.record_cash_donation_for_contributor(
      NULL, true, p_amount_cents, p_donated_at, p_notes, p_facilitator_id
    );
  ELSIF p_choice LIKE 'contributor:%' THEN
    v_contributor_id := substring(p_choice FROM 13)::uuid;
  ELSIF p_choice LIKE 'member:%' THEN
    v_contributor_id := public.ensure_member_contributor(substring(p_choice FROM 8)::uuid);
  ELSE
    RAISE EXCEPTION 'Select an existing contributor, member, or Anonymous cash donor.';
  END IF;

  RETURN public.record_cash_donation_for_contributor(
    v_contributor_id,
    false,
    p_amount_cents,
    p_donated_at,
    p_notes,
    p_facilitator_id
  );
END;
$$;


--
-- Name: refresh_party_contact_status(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.refresh_party_contact_status(p_contact_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE v_active boolean; v_verified boolean;
BEGIN
  SELECT COALESCE(bool_or(status = 'active'), false),
    COALESCE(bool_or(status = 'active' AND is_verified), false)
  INTO v_active, v_verified FROM public.party_contact_sources
  WHERE party_contact_id = p_contact_id;
  UPDATE public.party_contacts c
  SET status = CASE WHEN v_active THEN 'active' ELSE 'archived' END,
      is_verified = v_verified
  WHERE c.party_contact_id = p_contact_id
    AND (c.status, c.is_verified) IS DISTINCT FROM
      (CASE WHEN v_active THEN 'active' ELSE 'archived' END, v_verified);
END $$;


--
-- Name: remove_cash_deposit_item(uuid, uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.remove_cash_deposit_item(p_deposit_batch_id uuid, p_donation_id uuid, p_actor_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_amount_cents integer;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not draft.',
      p_deposit_batch_id, v_batch.status;
  END IF;

  IF p_actor_id IS NULL OR p_actor_id <> v_batch.preparer_id THEN
    RAISE EXCEPTION
      'Only the deposit preparer may modify a draft cash deposit batch.';
  END IF;

  SELECT amount_cents
  INTO v_amount_cents
  FROM public.cash_deposit_batch_items
  WHERE deposit_batch_id = p_deposit_batch_id
    AND donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION
      'Donation % is not in cash deposit batch %.',
      p_donation_id, p_deposit_batch_id;
  END IF;

  DELETE FROM public.cash_deposit_batch_items
  WHERE deposit_batch_id = p_deposit_batch_id
    AND donation_id = p_donation_id;

  UPDATE public.cash_deposit_batches b
  SET expected_amount_cents = (
    SELECT COALESCE(sum(i.amount_cents), 0)
    FROM public.cash_deposit_batch_items i
    WHERE i.deposit_batch_id = b.deposit_batch_id
  )
  WHERE b.deposit_batch_id = p_deposit_batch_id;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.item_removed',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'donation_id', p_donation_id,
      'amount_cents', v_amount_cents
    )
  );
END;
$$;


--
-- Name: resolve_pending_donation(uuid, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.resolve_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_contributor_id uuid, p_review_notes text DEFAULT NULL::text) RETURNS public.donations
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_donation public.donations%ROWTYPE;
  v_member_id uuid;
BEGIN
  IF p_reviewer_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.members m
    WHERE m.member_id = p_reviewer_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
      AND m.is_donations_reviewer IS TRUE
  ) THEN
    RAISE EXCEPTION 'An active donations reviewer is required.';
  END IF;

  IF p_contributor_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.contributors c
    WHERE c.contributor_id = p_contributor_id
      AND c.status = 'active'
  ) THEN
    RAISE EXCEPTION 'An active contributor is required.';
  END IF;

  SELECT *
  INTO v_donation
  FROM public.donations d
  WHERE d.donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % was not found.', p_donation_id;
  END IF;

  IF v_donation.provider = 'cash'
    OR v_donation.donor_kind <> 'unresolved'
    OR v_donation.status <> 'pending_review'
  THEN
    RAISE EXCEPTION 'Only an unresolved provider donation can be assigned.';
  END IF;

  SELECT cml.member_id
  INTO v_member_id
  FROM public.contributor_member_links cml
  WHERE cml.contributor_id = p_contributor_id
    AND cml.status = 'active'
  LIMIT 1;

  UPDATE public.donations d
  SET
    contributor_id = p_contributor_id,
    member_id = v_member_id,
    donor_kind = 'identified',
    status = 'verified',
    reviewer_id = p_reviewer_id,
    reviewed_at = now(),
    review_notes = NULLIF(btrim(p_review_notes), '')
  WHERE d.donation_id = p_donation_id
  RETURNING * INTO v_donation;

  PERFORM public.add_donation_payload_to_contributor(
    p_contributor_id,
    p_donation_id,
    v_donation.provider || '_review'
  );

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  SELECT
    reviewer.email,
    'donation.contributor_resolved',
    'donation',
    p_donation_id::text,
    jsonb_build_object(
      'contributor_id', p_contributor_id,
      'member_id', v_member_id,
      'reviewer_id', p_reviewer_id,
      'review_notes', NULLIF(btrim(p_review_notes), '')
    )
  FROM public.members reviewer
  WHERE reviewer.member_id = p_reviewer_id;

  RETURN v_donation;
END;
$$;


--
-- Name: FUNCTION resolve_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_contributor_id uuid, p_review_notes text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.resolve_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_contributor_id uuid, p_review_notes text) IS 'Assigns an unresolved provider donation to an existing contributor and records reviewer audit data.';


--
-- Name: resolve_pending_donation_choice(uuid, uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.resolve_pending_donation_choice(p_donation_id uuid, p_reviewer_id uuid, p_choice text, p_review_notes text DEFAULT NULL::text) RETURNS public.donations
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor_id uuid;
  v_kind text;
  v_donation public.donations%ROWTYPE;
BEGIN
  IF p_choice LIKE 'contributor:%' THEN
    v_contributor_id := substring(p_choice FROM 13)::uuid;
  ELSIF p_choice LIKE 'member:%' THEN
    v_contributor_id := public.ensure_member_contributor(substring(p_choice FROM 8)::uuid);
  ELSIF p_choice IN ('__new_individual__', '__new_organization__') THEN
    v_kind := CASE
      WHEN p_choice = '__new_organization__' THEN 'organization'
      ELSE 'individual'
    END;

    SELECT c.contributor_id
    INTO v_contributor_id
    FROM public.create_contributor_from_pending_donation(
      p_donation_id,
      p_reviewer_id,
      v_kind,
      NULL,
      p_review_notes
    ) c;
  ELSE
    RAISE EXCEPTION 'Unsupported contributor resolution choice.';
  END IF;

  IF p_choice IN ('__new_individual__', '__new_organization__') THEN
    SELECT * INTO v_donation
    FROM public.donations d
    WHERE d.donation_id = p_donation_id;

    RETURN v_donation;
  END IF;

  RETURN public.resolve_pending_donation(
    p_donation_id,
    p_reviewer_id,
    v_contributor_id,
    p_review_notes
  );
END;
$$;


--
-- Name: review_pending_donation(uuid, uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.review_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_new_status text, p_review_notes text DEFAULT NULL::text) RETURNS public.donations
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_donation public.donations%ROWTYPE;
BEGIN
  IF p_reviewer_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.members m
    WHERE m.member_id = p_reviewer_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
      AND m.is_donations_reviewer IS TRUE
  ) THEN
    RAISE EXCEPTION 'An active donations reviewer is required.';
  END IF;

  SELECT * INTO v_donation
  FROM public.donations d
  WHERE d.donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % was not found.', p_donation_id;
  END IF;

  IF v_donation.status <> 'pending_review' THEN
    RAISE EXCEPTION 'Donation % is %, not pending_review.', p_donation_id, v_donation.status;
  END IF;

  IF v_donation.provider = 'cash' THEN
    IF v_donation.donor_kind NOT IN ('identified', 'anonymous') THEN
      RAISE EXCEPTION 'Cash donation % has invalid donor identity.', p_donation_id;
    END IF;
    IF v_donation.amount_cents IS NULL OR v_donation.amount_cents <= 0 THEN
      RAISE EXCEPTION 'Cash donation % must have a positive amount.', p_donation_id;
    END IF;
    IF p_new_status IS NULL OR p_new_status NOT IN ('verified', 'rejected') THEN
      RAISE EXCEPTION 'Cash review status must be verified or rejected.';
    END IF;
  ELSE
    IF v_donation.donor_kind <> 'unresolved'
      OR v_donation.contributor_id IS NOT NULL
      OR v_donation.member_id IS NOT NULL
      OR p_new_status IS DISTINCT FROM 'ignored'
    THEN
      RAISE EXCEPTION 'Only unresolved provider donations may be ignored through this action.';
    END IF;
  END IF;

  UPDATE public.donations
  SET
    status = p_new_status,
    reviewer_id = p_reviewer_id,
    reviewed_at = now(),
    review_notes = NULLIF(btrim(p_review_notes), '')
  WHERE donation_id = p_donation_id
  RETURNING * INTO v_donation;

  RETURN v_donation;
END;
$$;


--
-- Name: FUNCTION review_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_new_status text, p_review_notes text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.review_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_new_status text, p_review_notes text) IS 'Verifies/rejects pending cash or ignores an unresolved provider donation, enforcing donations-reviewer authority.';


--
-- Name: set_agreement_templates_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_agreement_templates_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;


--
-- Name: set_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;


--
-- Name: sync_party_contact_source(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_party_contact_source(p_table text, p_source_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $_$
DECLARE
  v_id_column text;
  v_row jsonb;
  v_person_id uuid;
  v_organization_id uuid;
  v_party_id uuid;
  v_kind text;
  v_value text;
  v_address_1 text;
  v_address_2 text;
  v_city text;
  v_state text;
  v_postal_code text;
  v_country text;
  v_key text;
  v_contact_id uuid;
  v_old_contact_id uuid;
BEGIN
  IF p_source_id IS NULL THEN RAISE EXCEPTION 'A contact source ID is required'; END IF;
  CASE p_table
    WHEN 'member_emails' THEN v_id_column := 'member_email_id'; v_kind := 'email';
    WHEN 'member_phones' THEN v_id_column := 'member_phone_id'; v_kind := 'phone';
    WHEN 'member_addresses' THEN v_id_column := 'member_address_id'; v_kind := 'address';
    WHEN 'contributor_emails' THEN v_id_column := 'contributor_email_id'; v_kind := 'email';
    WHEN 'contributor_phones' THEN v_id_column := 'contributor_phone_id'; v_kind := 'phone';
    WHEN 'contributor_addresses' THEN v_id_column := 'contributor_address_id'; v_kind := 'address';
    ELSE RAISE EXCEPTION 'Unsupported contact source table %', p_table;
  END CASE;

  SELECT party_contact_id INTO v_old_contact_id FROM public.party_contact_sources
  WHERE source_table = p_table AND source_id = p_source_id;
  IF left(p_table, 7) = 'member_' THEN
    EXECUTE format('SELECT to_jsonb(t), m.person_id, NULL::uuid
      FROM public.%I t JOIN public.members m ON m.member_id = t.member_id
      WHERE t.%I = $1', p_table, v_id_column)
      INTO v_row, v_person_id, v_organization_id USING p_source_id;
  ELSE
    EXECUTE format('SELECT to_jsonb(t), c.person_id, c.organization_id
      FROM public.%I t JOIN public.contributors c
      ON c.contributor_id = t.contributor_id WHERE t.%I = $1',
      p_table, v_id_column)
      INTO v_row, v_person_id, v_organization_id USING p_source_id;
  END IF;

  IF v_row IS NULL THEN
    DELETE FROM public.party_contact_sources
    WHERE source_table = p_table AND source_id = p_source_id;
    IF v_old_contact_id IS NOT NULL THEN
      PERFORM public.refresh_party_contact_status(v_old_contact_id);
    END IF;
    RETURN;
  END IF;

  v_party_id := COALESCE(v_person_id, v_organization_id);
  IF v_party_id IS NULL THEN
    RAISE EXCEPTION 'Contact source %/% has no party', p_table, p_source_id;
  END IF;
  v_value := CASE v_kind WHEN 'email' THEN v_row->>'email'
    WHEN 'phone' THEN v_row->>'phone' END;
  v_address_1 := v_row->>'address_1';
  v_address_2 := v_row->>'address_2';
  v_city := v_row->>'city';
  v_state := v_row->>'state';
  v_postal_code := v_row->>'postal_code';
  v_country := v_row->>'country';
  v_key := CASE v_kind
    WHEN 'email' THEN NULLIF(lower(btrim(v_value)), '')
    WHEN 'phone' THEN NULLIF(public.normalize_us_phone(v_value), '')
    WHEN 'address' THEN NULLIF(public.member_address_identity_key(
      v_address_1, v_address_2, v_postal_code, v_country), '') END;

  -- Empty legacy rows remain untouched but cannot become valid contacts.
  IF (v_kind IN ('email','phone') AND NULLIF(btrim(v_value), '') IS NULL)
    OR (v_kind = 'address' AND NULLIF(btrim(v_address_1), '') IS NULL) THEN
    DELETE FROM public.party_contact_sources
    WHERE source_table = p_table AND source_id = p_source_id;
    IF v_old_contact_id IS NOT NULL THEN
      PERFORM public.refresh_party_contact_status(v_old_contact_id);
    END IF;
    RETURN;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    v_party_id::text || ':' || v_kind, 190019));
  IF v_key IS NOT NULL THEN
    SELECT party_contact_id INTO v_contact_id FROM public.party_contacts c
    WHERE c.contact_kind = v_kind AND c.identity_key = v_key
      AND c.person_id IS NOT DISTINCT FROM v_person_id
      AND c.organization_id IS NOT DISTINCT FROM v_organization_id
    FOR UPDATE;
  END IF;
  IF v_contact_id IS NULL AND v_old_contact_id IS NOT NULL THEN
    SELECT party_contact_id INTO v_contact_id FROM public.party_contacts c
    WHERE c.party_contact_id = v_old_contact_id AND c.contact_kind = v_kind
      AND c.person_id IS NOT DISTINCT FROM v_person_id
      AND c.organization_id IS NOT DISTINCT FROM v_organization_id
      AND c.identity_key IS NOT DISTINCT FROM v_key
    FOR UPDATE;
  END IF;

  IF v_contact_id IS NULL THEN
    INSERT INTO public.party_contacts
      (person_id, organization_id, contact_kind, contact_value,
       address_1, address_2, city, state, postal_code, country)
    VALUES (v_person_id, v_organization_id, v_kind, v_value,
      CASE WHEN v_kind = 'address' THEN v_address_1 END,
      CASE WHEN v_kind = 'address' THEN v_address_2 END,
      CASE WHEN v_kind = 'address' THEN v_city END,
      CASE WHEN v_kind = 'address' THEN v_state END,
      CASE WHEN v_kind = 'address' THEN v_postal_code END,
      CASE WHEN v_kind = 'address' THEN v_country END)
    RETURNING party_contact_id INTO v_contact_id;
  ELSIF v_old_contact_id = v_contact_id THEN
    -- Preserve a member's display spelling when a donor source is linked.
    -- Editing an already mapped source updates the canonical presentation.
    UPDATE public.party_contacts c
    SET contact_value = v_value,
        address_1 = CASE WHEN v_kind = 'address' THEN v_address_1 END,
        address_2 = CASE WHEN v_kind = 'address' THEN v_address_2 END,
        city = CASE WHEN v_kind = 'address' THEN v_city END,
        state = CASE WHEN v_kind = 'address' THEN v_state END,
        postal_code = CASE WHEN v_kind = 'address' THEN v_postal_code END,
        country = CASE WHEN v_kind = 'address' THEN v_country END
    WHERE c.party_contact_id = v_contact_id
      AND (c.contact_value, c.address_1, c.address_2, c.city,
        c.state, c.postal_code, c.country)
        IS DISTINCT FROM (v_value,
          CASE WHEN v_kind = 'address' THEN v_address_1 END,
          CASE WHEN v_kind = 'address' THEN v_address_2 END,
          CASE WHEN v_kind = 'address' THEN v_city END,
          CASE WHEN v_kind = 'address' THEN v_state END,
          CASE WHEN v_kind = 'address' THEN v_postal_code END,
          CASE WHEN v_kind = 'address' THEN v_country END);
  END IF;

  INSERT INTO public.party_contact_sources
    (source_table, source_id, party_contact_id, source, status, is_primary,
     is_verified, address_type, notes)
  VALUES (p_table, p_source_id, v_contact_id, v_row->>'source',
    CASE WHEN v_row->>'status' = 'active' THEN 'active' ELSE 'archived' END,
    COALESCE((v_row->>'is_primary')::boolean, false),
    COALESCE((v_row->>'is_verified')::boolean, false),
    v_row->>'address_type', v_row->>'notes')
  ON CONFLICT (source_table, source_id) DO UPDATE
    SET party_contact_id = EXCLUDED.party_contact_id,
        source = EXCLUDED.source,
        status = EXCLUDED.status,
        is_primary = EXCLUDED.is_primary,
        is_verified = EXCLUDED.is_verified,
        address_type = EXCLUDED.address_type,
        notes = EXCLUDED.notes;

  PERFORM public.refresh_party_contact_status(v_contact_id);
  IF v_old_contact_id IS NOT NULL AND v_old_contact_id <> v_contact_id THEN
    PERFORM public.refresh_party_contact_status(v_old_contact_id);
  END IF;
END $_$;


--
-- Name: sync_party_contact_source_trigger(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_party_contact_source_trigger() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE v_id_column text; v_id uuid;
BEGIN
  v_id_column := CASE TG_TABLE_NAME
    WHEN 'member_emails' THEN 'member_email_id'
    WHEN 'member_phones' THEN 'member_phone_id'
    WHEN 'member_addresses' THEN 'member_address_id'
    WHEN 'contributor_emails' THEN 'contributor_email_id'
    WHEN 'contributor_phones' THEN 'contributor_phone_id'
    WHEN 'contributor_addresses' THEN 'contributor_address_id'
    ELSE NULL END;
  IF v_id_column IS NULL THEN RAISE EXCEPTION 'Unsupported contact trigger table'; END IF;
  v_id := ((CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD)
    ELSE to_jsonb(NEW) END)->>v_id_column)::uuid;
  PERFORM public.sync_party_contact_source(TG_TABLE_NAME, v_id);
  RETURN NULL;
END $$;


--
-- Name: sync_party_owner_contacts_trigger(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_party_owner_contacts_trigger() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE v record;
BEGIN
  IF TG_TABLE_NAME = 'members' THEN
    FOR v IN SELECT 'member_emails'::text tab, member_email_id id
      FROM public.member_emails WHERE member_id = NEW.member_id
      UNION ALL SELECT 'member_phones', member_phone_id
      FROM public.member_phones WHERE member_id = NEW.member_id
      UNION ALL SELECT 'member_addresses', member_address_id
      FROM public.member_addresses WHERE member_id = NEW.member_id
    LOOP PERFORM public.sync_party_contact_source(v.tab, v.id); END LOOP;
  ELSE
    FOR v IN SELECT 'contributor_emails'::text tab, contributor_email_id id
      FROM public.contributor_emails WHERE contributor_id = NEW.contributor_id
      UNION ALL SELECT 'contributor_phones', contributor_phone_id
      FROM public.contributor_phones WHERE contributor_id = NEW.contributor_id
      UNION ALL SELECT 'contributor_addresses', contributor_address_id
      FROM public.contributor_addresses WHERE contributor_id = NEW.contributor_id
    LOOP PERFORM public.sync_party_contact_source(v.tab, v.id); END LOOP;
  END IF;
  RETURN NULL;
END $$;


--
-- Name: trg_member_emails_listmonk_insert(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_member_emails_listmonk_insert() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF COALESCE(NEW.status, 'active') = 'active'
     AND NEW.mailing_subscription_status = 'subscribed'
     AND NEW.email_normalized IS NOT NULL
     AND NEW.email_normalized <> '' THEN
    PERFORM public.enqueue_listmonk_email_sync(
      NEW.member_email_id,
      'subscribe',
      COALESCE(NEW.mailing_subscription_source, NEW.source, 'member_email_insert'),
      NULL,
      jsonb_build_object('trigger', 'member_emails_after_insert')
    );
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: unlink_contributor_from_member(uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.unlink_contributor_from_member(p_contributor_id uuid, p_actor_id uuid, p_reason text) RETURNS public.contributor_member_links
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_link public.contributor_member_links%ROWTYPE;
BEGIN
  IF p_actor_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.members m
    WHERE m.member_id = p_actor_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
      AND m.is_donations_reviewer IS TRUE
  ) THEN
    RAISE EXCEPTION 'An active donations reviewer is required.';
  END IF;

  IF NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'A reason is required to end a contributor/member link.';
  END IF;

  UPDATE public.contributor_member_links cml
  SET
    status = 'ended',
    ended_at = now(),
    ended_by = p_actor_id,
    end_reason = btrim(p_reason)
  WHERE cml.contributor_id = p_contributor_id
    AND cml.status = 'active'
  RETURNING * INTO v_link;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Contributor % has no active member link.', p_contributor_id;
  END IF;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  SELECT
    actor.email,
    'contributor.member_unlinked',
    'contributor',
    p_contributor_id::text,
    jsonb_build_object(
      'member_id', v_link.member_id,
      'actor_id', p_actor_id,
      'reason', btrim(p_reason)
    )
  FROM public.members actor
  WHERE actor.member_id = p_actor_id;

  RETURN v_link;
END;
$$;


--
-- Name: FUNCTION unlink_contributor_from_member(p_contributor_id uuid, p_actor_id uuid, p_reason text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.unlink_contributor_from_member(p_contributor_id uuid, p_actor_id uuid, p_reason text) IS 'Ends an active contributor/member link without deleting either identity or rewriting donation history.';


--
-- Name: contributor_addresses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contributor_addresses (
    contributor_address_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    contributor_id uuid NOT NULL,
    address_type text DEFAULT 'mailing'::text NOT NULL,
    address_1 text,
    address_2 text,
    city text,
    state text,
    postal_code text,
    country text DEFAULT 'USA'::text,
    address_identity_key text GENERATED ALWAYS AS (public.member_address_identity_key(address_1, address_2, postal_code, country)) STORED,
    is_primary boolean DEFAULT false NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    source text,
    notes text,
    archived_at timestamp with time zone,
    archived_by uuid,
    archive_reason text,
    CONSTRAINT contributor_addresses_status_check CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text])))
);


--
-- Name: upsert_contributor_address(uuid, text, text, text, text, text, text, text, boolean, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.upsert_contributor_address(p_contributor_id uuid, p_address_1 text, p_address_type text DEFAULT 'mailing'::text, p_address_2 text DEFAULT NULL::text, p_city text DEFAULT NULL::text, p_state text DEFAULT NULL::text, p_postal_code text DEFAULT NULL::text, p_country text DEFAULT 'USA'::text, p_is_primary boolean DEFAULT false, p_source text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS public.contributor_addresses
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_result public.contributor_addresses%ROWTYPE;
  v_identity_key text;
BEGIN
  IF p_contributor_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.contributors c
    WHERE c.contributor_id = p_contributor_id
  ) THEN
    RAISE EXCEPTION 'A valid contributor is required.';
  END IF;

  IF NULLIF(btrim(p_address_1), '') IS NULL THEN
    RAISE EXCEPTION 'Address line 1 is required.';
  END IF;

  v_identity_key := public.member_address_identity_key(
    p_address_1,
    p_address_2,
    p_postal_code,
    p_country
  );

  IF v_identity_key IS NOT NULL THEN
    SELECT *
    INTO v_result
    FROM public.contributor_addresses ca
    WHERE ca.contributor_id = p_contributor_id
      AND ca.address_identity_key = v_identity_key
      AND ca.status = 'active'
    FOR UPDATE;
  END IF;

  IF FOUND THEN
    UPDATE public.contributor_addresses ca
    SET
      address_type = COALESCE(NULLIF(btrim(p_address_type), ''), ca.address_type),
      address_1 = COALESCE(NULLIF(btrim(p_address_1), ''), ca.address_1),
      address_2 = COALESCE(NULLIF(btrim(p_address_2), ''), ca.address_2),
      city = COALESCE(NULLIF(btrim(p_city), ''), ca.city),
      state = COALESCE(NULLIF(btrim(p_state), ''), ca.state),
      postal_code = COALESCE(NULLIF(btrim(p_postal_code), ''), ca.postal_code),
      country = COALESCE(NULLIF(btrim(p_country), ''), ca.country, 'USA'),
      is_primary = ca.is_primary OR COALESCE(p_is_primary, false),
      source = COALESCE(NULLIF(btrim(p_source), ''), ca.source),
      notes = COALESCE(ca.notes, NULLIF(btrim(p_notes), ''))
    WHERE ca.contributor_address_id = v_result.contributor_address_id
    RETURNING * INTO v_result;

    RETURN v_result;
  END IF;

  INSERT INTO public.contributor_addresses (
    contributor_id,
    address_type,
    address_1,
    address_2,
    city,
    state,
    postal_code,
    country,
    is_primary,
    source,
    notes
  )
  VALUES (
    p_contributor_id,
    COALESCE(NULLIF(btrim(p_address_type), ''), 'mailing'),
    NULLIF(btrim(p_address_1), ''),
    NULLIF(btrim(p_address_2), ''),
    NULLIF(btrim(p_city), ''),
    NULLIF(btrim(p_state), ''),
    NULLIF(btrim(p_postal_code), ''),
    COALESCE(NULLIF(btrim(p_country), ''), 'USA'),
    COALESCE(p_is_primary, false),
    NULLIF(btrim(p_source), ''),
    NULLIF(btrim(p_notes), '')
  )
  RETURNING * INTO v_result;

  RETURN v_result;
END;
$$;


--
-- Name: member_addresses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_addresses (
    member_address_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    member_id uuid NOT NULL,
    address_type text DEFAULT 'home'::text NOT NULL,
    address_1 text,
    address_2 text,
    city text,
    state text,
    postal_code text,
    country text DEFAULT 'USA'::text,
    is_primary boolean DEFAULT false NOT NULL,
    source text,
    notes text,
    status text DEFAULT 'active'::text NOT NULL,
    archived_at timestamp with time zone,
    archived_by uuid,
    archive_reason text,
    address_fingerprint text GENERATED ALWAYS AS (public.member_address_fingerprint(address_1, address_2, city, state, postal_code, country)) STORED,
    address_identity_key text GENERATED ALWAYS AS (public.member_address_identity_key(address_1, address_2, postal_code, country)) STORED
);


--
-- Name: upsert_member_address(uuid, text, text, text, text, text, text, text, boolean, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.upsert_member_address(p_member_id uuid, p_address_1 text, p_address_type text DEFAULT 'home'::text, p_address_2 text DEFAULT NULL::text, p_city text DEFAULT NULL::text, p_state text DEFAULT NULL::text, p_postal_code text DEFAULT NULL::text, p_country text DEFAULT 'USA'::text, p_is_primary boolean DEFAULT false, p_source text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS public.member_addresses
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_address_1 text := NULLIF(btrim(p_address_1), '');
  v_address_2 text := NULLIF(btrim(p_address_2), '');
  v_city text := NULLIF(btrim(p_city), '');
  v_state text := NULLIF(btrim(p_state), '');
  v_postal_code text := NULLIF(btrim(p_postal_code), '');
  v_country text := COALESCE(NULLIF(btrim(p_country), ''), 'USA');
  v_address_type text := COALESCE(NULLIF(btrim(p_address_type), ''), 'home');
  v_identity_key text;
  v_result public.member_addresses%ROWTYPE;
BEGIN
  IF p_member_id IS NULL THEN
    RAISE EXCEPTION 'member_id is required to save an address.';
  END IF;

  IF v_address_1 IS NULL THEN
    RAISE EXCEPTION 'address_1 is required to save an address.';
  END IF;

  v_identity_key := public.member_address_identity_key(
    v_address_1,
    v_address_2,
    v_postal_code,
    v_country
  );

  IF v_identity_key IS NOT NULL THEN
    INSERT INTO public.member_addresses AS ma (
      member_id,
      address_type,
      address_1,
      address_2,
      city,
      state,
      postal_code,
      country,
      is_primary,
      source,
      notes
    )
    VALUES (
      p_member_id,
      v_address_type,
      v_address_1,
      v_address_2,
      v_city,
      v_state,
      v_postal_code,
      v_country,
      COALESCE(p_is_primary, false),
      NULLIF(btrim(p_source), ''),
      NULLIF(btrim(p_notes), '')
    )
    ON CONFLICT (member_id, address_identity_key)
    WHERE address_identity_key IS NOT NULL
      AND address_identity_key <> ''
      AND status = 'active'
    DO UPDATE SET
      address_1 = CASE
        WHEN COALESCE(ma.source, '') LIKE 'givebutter%'
          AND length(COALESCE(public.member_contact_normalize_text(EXCLUDED.address_1), ''))
              > length(COALESCE(public.member_contact_normalize_text(ma.address_1), ''))
          THEN EXCLUDED.address_1
        ELSE ma.address_1
      END,
      address_2 = CASE
        WHEN COALESCE(ma.source, '') LIKE 'givebutter%'
          AND length(COALESCE(public.member_contact_normalize_text(EXCLUDED.address_2), ''))
              > length(COALESCE(public.member_contact_normalize_text(ma.address_2), ''))
          THEN EXCLUDED.address_2
        ELSE ma.address_2
      END,
      city = CASE
        WHEN ma.city IS NULL THEN EXCLUDED.city
        WHEN COALESCE(ma.source, '') LIKE 'givebutter%'
          AND length(COALESCE(public.member_contact_normalize_text(EXCLUDED.city), ''))
              > length(COALESCE(public.member_contact_normalize_text(ma.city), ''))
          THEN EXCLUDED.city
        ELSE ma.city
      END,
      state = COALESCE(ma.state, EXCLUDED.state),
      postal_code = COALESCE(ma.postal_code, EXCLUDED.postal_code),
      country = COALESCE(ma.country, EXCLUDED.country),
      is_primary = ma.is_primary OR EXCLUDED.is_primary,
      notes = COALESCE(ma.notes, EXCLUDED.notes),
      updated_at = now()
    RETURNING ma.* INTO v_result;
  ELSE
    -- If the postal code is unavailable, retain the stricter v1.0.4 behavior
    -- instead of merging addresses on weak identity evidence.
    INSERT INTO public.member_addresses AS ma (
      member_id,
      address_type,
      address_1,
      address_2,
      city,
      state,
      postal_code,
      country,
      is_primary,
      source,
      notes
    )
    VALUES (
      p_member_id,
      v_address_type,
      v_address_1,
      v_address_2,
      v_city,
      v_state,
      v_postal_code,
      v_country,
      COALESCE(p_is_primary, false),
      NULLIF(btrim(p_source), ''),
      NULLIF(btrim(p_notes), '')
    )
    ON CONFLICT (member_id, address_type, address_fingerprint)
    WHERE address_fingerprint IS NOT NULL
      AND address_fingerprint <> ''
      AND status = 'active'
    DO UPDATE SET
      is_primary = ma.is_primary OR EXCLUDED.is_primary,
      notes = COALESCE(ma.notes, EXCLUDED.notes),
      updated_at = now()
    RETURNING ma.* INTO v_result;
  END IF;

  RETURN v_result;
END;
$$;


--
-- Name: FUNCTION upsert_member_address(p_member_id uuid, p_address_1 text, p_address_type text, p_address_2 text, p_city text, p_state text, p_postal_code text, p_country text, p_is_primary boolean, p_source text, p_notes text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.upsert_member_address(p_member_id uuid, p_address_1 text, p_address_type text, p_address_2 text, p_city text, p_state text, p_postal_code text, p_country text, p_is_primary boolean, p_source text, p_notes text) IS 'Creates or updates one active physical address per member identity key, preserving manual address text while allowing provider-managed rows to gain more complete address components.';


--
-- Name: validate_agreement_template_required_for(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_agreement_template_required_for() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
  missing text[];
BEGIN
  IF NEW.required_for IS NULL OR array_length(NEW.required_for, 1) IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT array_agg(x)
  INTO missing
  FROM unnest(NEW.required_for) AS x
  WHERE NOT EXISTS (
    SELECT 1
    FROM public.agreement_types t
    WHERE t.type_key = x
      AND t.active = true
  );

  IF missing IS NOT NULL THEN
    RAISE EXCEPTION
      USING MESSAGE = format('agreement_templates.required_for contains unknown/inactive type(s): %s', array_to_string(missing, ', ')),
            ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: validate_contributor_member_link(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.validate_contributor_member_link() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM public.contributors c
    WHERE c.contributor_id = NEW.contributor_id
      AND c.contributor_type = 'individual'
      AND c.status = 'active'
  ) THEN
    RAISE EXCEPTION 'Only an active individual contributor can be linked to a member.';
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: agreement_templates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.agreement_templates (
    agreement_template_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    name text NOT NULL,
    version text NOT NULL,
    required_for text[] NOT NULL,
    doc_url text,
    active boolean DEFAULT true NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    documenso_template_envelope_id text,
    documenso_member_recipient_id integer,
    documenso_facilitator_recipient_id integer,
    documenso_template_id integer,
    CONSTRAINT agreement_templates_documenso_facilitator_recipient_id_positive CHECK (((documenso_facilitator_recipient_id IS NULL) OR (documenso_facilitator_recipient_id > 0))),
    CONSTRAINT agreement_templates_documenso_member_recipient_id_positive CHECK (((documenso_member_recipient_id IS NULL) OR (documenso_member_recipient_id > 0))),
    CONSTRAINT agreement_templates_documenso_template_id_positive CHECK (((documenso_template_id IS NULL) OR (documenso_template_id > 0)))
);


--
-- Name: agreement_types; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.agreement_types (
    type_key text NOT NULL,
    display_name text NOT NULL,
    description text,
    sort_order integer DEFAULT 100 NOT NULL,
    active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: audit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_log (
    audit_log_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    actor text,
    action text NOT NULL,
    entity_type text NOT NULL,
    entity_id text NOT NULL,
    details jsonb,
    CONSTRAINT audit_log_actor_lowercase CHECK ((actor = lower(actor)))
);


--
-- Name: contributor_emails; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contributor_emails (
    contributor_email_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    contributor_id uuid NOT NULL,
    email text NOT NULL,
    email_normalized text GENERATED ALWAYS AS (lower(btrim(email))) STORED,
    is_primary boolean DEFAULT false NOT NULL,
    is_verified boolean DEFAULT false NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    source text,
    notes text,
    archived_at timestamp with time zone,
    archived_by uuid,
    archive_reason text,
    CONSTRAINT contributor_emails_status_check CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text])))
);


--
-- Name: contributor_external_identities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contributor_external_identities (
    contributor_external_identity_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    contributor_id uuid NOT NULL,
    provider text NOT NULL,
    provider_identity text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    source text,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT contributor_external_identities_status_check CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text])))
);


--
-- Name: contributor_phones; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.contributor_phones (
    contributor_phone_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    contributor_id uuid NOT NULL,
    phone text NOT NULL,
    phone_normalized text GENERATED ALWAYS AS (public.normalize_us_phone(phone)) STORED,
    is_primary boolean DEFAULT false NOT NULL,
    is_verified boolean DEFAULT false NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    source text,
    notes text,
    archived_at timestamp with time zone,
    archived_by uuid,
    archive_reason text,
    CONSTRAINT contributor_phones_status_check CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text])))
);


--
-- Name: organizations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.organizations (
    organization_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    organization_name text NOT NULL,
    notes text,
    CONSTRAINT organizations_name_check CHECK ((NULLIF(btrim(organization_name), ''::text) IS NOT NULL))
);


--
-- Name: TABLE organizations; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.organizations IS 'Shared organization identity; organizations cannot be members or ceremony participants.';


--
-- Name: people; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.people (
    person_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    display_name text NOT NULL,
    first_name text,
    last_name text,
    date_of_birth date,
    notes text,
    CONSTRAINT people_name_check CHECK ((NULLIF(btrim(display_name), ''::text) IS NOT NULL))
);


--
-- Name: TABLE people; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.people IS 'Shared person identity. Membership, donations, participation, and future appointments refer to this person without creating another human identity.';


--
-- Name: contributor_profiles; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.contributor_profiles AS
 SELECT c.contributor_id,
    c.created_at,
    c.updated_at,
    c.contributor_type,
    c.status,
    c.source,
    c.notes,
    c.merged_into_contributor_id,
    c.archived_at,
    c.archived_by,
    c.archive_reason,
    c.person_id,
    c.organization_id,
        CASE
            WHEN (c.contributor_type = 'individual'::text) THEN COALESCE(NULLIF(btrim(concat_ws(' '::text, p.first_name, p.last_name)), ''::text), p.display_name)
            ELSE o.organization_name
        END AS display_name,
    p.first_name,
    p.last_name,
    o.organization_name
   FROM ((public.contributors c
     LEFT JOIN public.people p ON ((p.person_id = c.person_id)))
     LEFT JOIN public.organizations o ON ((o.organization_id = c.organization_id)));


--
-- Name: VIEW contributor_profiles; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON VIEW public.contributor_profiles IS 'Donation-party fields with person or organization details, without copies.';


--
-- Name: events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.events (
    event_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    type text NOT NULL,
    name text,
    starts_at timestamp with time zone,
    ends_at timestamp with time zone,
    location text,
    notes text
);


--
-- Name: facilitator_storage_location_access; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.facilitator_storage_location_access (
    facilitator_storage_location_access_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    facilitator_id uuid NOT NULL,
    storage_location_name text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    assigned_by_member_id uuid,
    notes text
);


--
-- Name: listmonk_sync_queue; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.listmonk_sync_queue (
    listmonk_sync_queue_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    available_at timestamp with time zone DEFAULT now() NOT NULL,
    locked_at timestamp with time zone,
    processed_at timestamp with time zone,
    member_email_id uuid NOT NULL,
    email_normalized text NOT NULL,
    listmonk_list_id integer,
    event_type text NOT NULL,
    source text NOT NULL,
    actor text,
    status text DEFAULT 'pending'::text NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    last_error text,
    request_payload jsonb,
    response_payload jsonb,
    details jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT listmonk_sync_queue_event_type_chk CHECK ((event_type = ANY (ARRAY['subscribe'::text, 'unsubscribe'::text]))),
    CONSTRAINT listmonk_sync_queue_status_chk CHECK ((status = ANY (ARRAY['pending'::text, 'processing'::text, 'succeeded'::text, 'failed'::text, 'skipped'::text])))
);


--
-- Name: member_agreements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_agreements (
    member_agreement_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    agreement_template_id uuid,
    signed_at timestamp with time zone,
    signature_method text NOT NULL,
    evidence_url text,
    verified_by text,
    verified_at timestamp with time zone,
    status text DEFAULT 'pending'::text NOT NULL,
    facilitator_id uuid,
    member_signed_at timestamp with time zone,
    facilitator_signed_at timestamp with time zone,
    opensign_document_id text,
    evidence text,
    member_id uuid NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    documenso_document_id text,
    documenso_external_id text,
    documenso_completed_pdf_uploaded_at timestamp with time zone,
    reviewer_id uuid,
    reviewed_at timestamp with time zone,
    review_notes text,
    member_email_id uuid,
    canceled_at timestamp with time zone,
    canceled_by uuid,
    cancel_reason text,
    documenso_cancel_response jsonb,
    expired_at timestamp with time zone,
    practitioner_person_id uuid
);


--
-- Name: COLUMN member_agreements.canceled_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.member_agreements.canceled_at IS 'Timestamp when a pending Documenso agreement was canceled before signing.';


--
-- Name: COLUMN member_agreements.canceled_by; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.member_agreements.canceled_by IS 'Member/facilitator who initiated cancellation of a pending Documenso agreement.';


--
-- Name: COLUMN member_agreements.cancel_reason; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.member_agreements.cancel_reason IS 'Review/Cancel Notes supplied when canceling a pending Documenso agreement.';


--
-- Name: COLUMN member_agreements.documenso_cancel_response; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.member_agreements.documenso_cancel_response IS 'Raw/minimal response payload returned by the Documenso cancel/delete envelope API.';


--
-- Name: COLUMN member_agreements.expired_at; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.member_agreements.expired_at IS 'Timestamp when Documenso reported that the agreement expired before signing.';


--
-- Name: COLUMN member_agreements.practitioner_person_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.member_agreements.practitioner_person_id IS 'Canonical practitioner signer identity; facilitator_id is a nullable compatibility projection.';


--
-- Name: member_facilitators; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_facilitators (
    member_facilitator_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    member_id uuid NOT NULL,
    facilitator_id uuid NOT NULL,
    assigned_by_member_id uuid,
    status text DEFAULT 'active'::text NOT NULL,
    notes text
);


--
-- Name: member_phones; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_phones (
    member_phone_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    member_id uuid NOT NULL,
    phone text NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    is_verified boolean DEFAULT false NOT NULL,
    source text,
    notes text,
    status text DEFAULT 'active'::text NOT NULL,
    archived_at timestamp with time zone,
    archived_by uuid,
    archive_reason text,
    phone_normalized text GENERATED ALWAYS AS (public.normalize_us_phone(phone)) STORED
);


--
-- Name: member_practitioner_assignments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.member_practitioner_assignments (
    member_practitioner_assignment_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    member_id uuid NOT NULL,
    practitioner_person_id uuid NOT NULL,
    assigned_by_person_id uuid,
    status text DEFAULT 'active'::text NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    ended_at timestamp with time zone,
    ended_by_person_id uuid,
    end_reason text,
    CONSTRAINT member_practitioner_assignments_end_check CHECK ((((status = 'active'::text) AND (ended_at IS NULL)) OR ((status = 'inactive'::text) AND (ended_at IS NOT NULL)))),
    CONSTRAINT member_practitioner_assignments_status_check CHECK ((status = ANY (ARRAY['active'::text, 'inactive'::text])))
);


--
-- Name: TABLE member_practitioner_assignments; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.member_practitioner_assignments IS 'Canonical person-based practitioner assignment to a membership; practitioner membership is not required.';


--
-- Name: member_profiles; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.member_profiles AS
 SELECT m.member_id,
    m.created_at,
    m.updated_at,
    m.status,
    m.email,
    m.phone,
    m.notes,
    m.is_facilitator,
    m.is_document_reviewer,
    m.created_by_facilitator_id,
    m.is_donations_reviewer,
    m.person_id,
    COALESCE(NULLIF(btrim(concat_ws(' '::text, p.first_name, p.last_name)), ''::text), p.display_name) AS display_name,
    p.first_name,
    p.last_name,
    p.date_of_birth
   FROM (public.members m
     JOIN public.people p ON ((p.person_id = m.person_id)));


--
-- Name: VIEW member_profiles; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON VIEW public.member_profiles IS 'Membership fields with current person details, assembled without copies.';


--
-- Name: organization_terminology; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.organization_terminology (
    concept_key text NOT NULL,
    singular_label text NOT NULL,
    plural_label text NOT NULL,
    short_label text,
    is_active boolean DEFAULT true NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by text NOT NULL,
    CONSTRAINT organization_terminology_plural_label_check CHECK ((NULLIF(btrim(plural_label), ''::text) IS NOT NULL)),
    CONSTRAINT organization_terminology_plural_label_check1 CHECK ((char_length(plural_label) <= 80)),
    CONSTRAINT organization_terminology_short_label_check CHECK (((short_label IS NULL) OR (NULLIF(btrim(short_label), ''::text) IS NOT NULL))),
    CONSTRAINT organization_terminology_short_label_check1 CHECK (((short_label IS NULL) OR (char_length(short_label) <= 40))),
    CONSTRAINT organization_terminology_singular_label_check CHECK ((NULLIF(btrim(singular_label), ''::text) IS NOT NULL)),
    CONSTRAINT organization_terminology_singular_label_check1 CHECK ((char_length(singular_label) <= 80))
);


--
-- Name: TABLE organization_terminology; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.organization_terminology IS 'Configurable presentation labels for this single-organization SignatureGate deployment.';


--
-- Name: party_contact_sources; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.party_contact_sources (
    source_table text NOT NULL,
    source_id uuid NOT NULL,
    party_contact_id uuid NOT NULL,
    source text,
    status text NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    is_verified boolean DEFAULT false NOT NULL,
    address_type text,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT party_contact_sources_source_table_check CHECK ((source_table = ANY (ARRAY['member_emails'::text, 'member_phones'::text, 'member_addresses'::text, 'contributor_emails'::text, 'contributor_phones'::text, 'contributor_addresses'::text]))),
    CONSTRAINT party_contact_sources_status_check CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text])))
);


--
-- Name: TABLE party_contact_sources; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.party_contact_sources IS 'Domain preferences and original IDs. Preserve until agreement, Listmonk, Appsmith and n8n readers move.';


--
-- Name: party_contacts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.party_contacts (
    party_contact_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    person_id uuid,
    organization_id uuid,
    contact_kind text NOT NULL,
    contact_value text,
    address_1 text,
    address_2 text,
    city text,
    state text,
    postal_code text,
    country text,
    identity_key text GENERATED ALWAYS AS (
CASE contact_kind
    WHEN 'email'::text THEN NULLIF(lower(btrim(contact_value)), ''::text)
    WHEN 'phone'::text THEN NULLIF(public.normalize_us_phone(contact_value), ''::text)
    WHEN 'address'::text THEN NULLIF(public.member_address_identity_key(address_1, address_2, postal_code, country), ''::text)
    ELSE NULL::text
END) STORED,
    is_verified boolean DEFAULT false NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT party_contacts_contact_kind_check CHECK ((contact_kind = ANY (ARRAY['email'::text, 'phone'::text, 'address'::text]))),
    CONSTRAINT party_contacts_one_owner CHECK (((person_id IS NOT NULL) <> (organization_id IS NOT NULL))),
    CONSTRAINT party_contacts_status_check CHECK ((status = ANY (ARRAY['active'::text, 'archived'::text]))),
    CONSTRAINT party_contacts_value CHECK ((((contact_kind = ANY (ARRAY['email'::text, 'phone'::text])) AND (NULLIF(btrim(contact_value), ''::text) IS NOT NULL) AND (address_1 IS NULL)) OR ((contact_kind = 'address'::text) AND (contact_value IS NULL) AND (NULLIF(btrim(address_1), ''::text) IS NOT NULL))))
);


--
-- Name: TABLE party_contacts; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.party_contacts IS 'Party-owned contacts. Shared values never imply shared identity.';


--
-- Name: person_app_accounts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.person_app_accounts (
    person_id uuid NOT NULL,
    email text NOT NULL,
    email_normalized text GENERATED ALWAYS AS (lower(btrim(email))) STORED,
    status text DEFAULT 'active'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT person_app_accounts_email_check CHECK ((NULLIF(btrim(email), ''::text) IS NOT NULL)),
    CONSTRAINT person_app_accounts_status_check CHECK ((status = ANY (ARRAY['active'::text, 'disabled'::text])))
);


--
-- Name: TABLE person_app_accounts; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.person_app_accounts IS 'Explicit ownership of an Appsmith sign-in email by one person; no matching by shared contact address.';


--
-- Name: person_identity_review; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.person_identity_review (
    person_identity_review_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    person_id uuid NOT NULL,
    member_id uuid NOT NULL,
    contributor_id uuid NOT NULL,
    member_name text,
    contributor_name text,
    member_names jsonb NOT NULL,
    contributor_names jsonb NOT NULL,
    resolved_at timestamp with time zone,
    resolution_notes text
);


--
-- Name: TABLE person_identity_review; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.person_identity_review IS 'Pre-existing name differences requiring review; source values are retained.';


--
-- Name: person_roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.person_roles (
    person_id uuid NOT NULL,
    role_key text NOT NULL,
    assigned_at timestamp with time zone DEFAULT now() NOT NULL,
    assigned_by text NOT NULL,
    CONSTRAINT person_roles_role_key_check CHECK ((role_key = ANY (ARRAY['practitioner'::text, 'document_reviewer'::text, 'donations_reviewer'::text, 'directory_manager'::text, 'minister'::text])))
);


--
-- Name: TABLE person_roles; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.person_roles IS 'Person appointments and Appsmith permissions; legacy members reviewer/facilitator flags remain transitional.';


--
-- Name: practitioner_storage_location_access; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.practitioner_storage_location_access (
    practitioner_storage_location_access_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    practitioner_person_id uuid NOT NULL,
    storage_location_name text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    assigned_by_person_id uuid,
    notes text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT practitioner_storage_location_acces_storage_location_name_check CHECK ((NULLIF(btrim(storage_location_name), ''::text) IS NOT NULL)),
    CONSTRAINT practitioner_storage_location_access_status_check CHECK ((status = ANY (ARRAY['active'::text, 'inactive'::text])))
);


--
-- Name: TABLE practitioner_storage_location_access; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.practitioner_storage_location_access IS 'Canonical person-based storage access for a practitioner appointment; membership is not required.';


--
-- Name: releases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.releases (
    release_id uuid DEFAULT public.uuid_generate_v4() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    released_at timestamp with time zone DEFAULT now() NOT NULL,
    member_id uuid NOT NULL,
    event_id uuid,
    mushroomprocess_product_id text NOT NULL,
    item_name text,
    quantity numeric(12,3) DEFAULT 0 NOT NULL,
    unit text DEFAULT 'g'::text NOT NULL,
    released_by text,
    notes text,
    release_type text DEFAULT 'sacrament_release'::text NOT NULL,
    member_agreement_id uuid,
    facilitator_id uuid,
    net_weight_g integer,
    strain text,
    status text DEFAULT 'issued'::text NOT NULL,
    voided_at timestamp with time zone,
    voided_by uuid,
    void_reason text,
    storage_location_name text,
    practitioner_person_id uuid,
    CONSTRAINT releases_sacrament_release_type_check CHECK ((release_type = 'sacrament_release'::text))
);


--
-- Name: COLUMN releases.release_type; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.releases.release_type IS 'Compatibility discriminator. A release is a tangible sacrament transfer; new rows must use sacrament_release.';


--
-- Name: COLUMN releases.practitioner_person_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.releases.practitioner_person_id IS 'Canonical practitioner responsible for the tangible transfer; facilitator_id is a compatibility projection.';


--
-- Name: CONSTRAINT releases_sacrament_release_type_check ON releases; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON CONSTRAINT releases_sacrament_release_type_check ON public.releases IS 'Prevents membership, event participation, and other non-tangible activities from being recorded as releases.';


--
-- Name: terminology_concepts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.terminology_concepts (
    concept_key text NOT NULL,
    concept_kind text NOT NULL,
    description text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT terminology_concepts_concept_key_check CHECK ((concept_key ~ '^[a-z][a-z0-9_]*$'::text)),
    CONSTRAINT terminology_concepts_concept_kind_check CHECK ((concept_kind = ANY (ARRAY['entity'::text, 'appointment'::text, 'permission'::text, 'workflow'::text]))),
    CONSTRAINT terminology_concepts_description_check CHECK ((NULLIF(btrim(description), ''::text) IS NOT NULL))
);


--
-- Name: TABLE terminology_concepts; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.terminology_concepts IS 'Stable application concept registry. Keys are contracts and are changed only by migrations.';


--
-- Name: v_party_contacts; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_party_contacts AS
 SELECT party_contact_id,
    person_id,
    organization_id,
    contact_kind,
    contact_value,
    address_1,
    address_2,
    city,
    state,
    postal_code,
    country,
    identity_key,
    is_verified,
    status,
    created_at,
    updated_at,
    ( SELECT count(*) AS count
           FROM public.party_contact_sources s
          WHERE (s.party_contact_id = c.party_contact_id)) AS source_count
   FROM public.party_contacts c;


--
-- Name: v_person_addresses; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_person_addresses AS
 SELECT DISTINCT ON (person_id, identity_key) person_id,
    address_1,
    address_2,
    city,
    state,
    postal_code,
    country,
    address_type,
    is_primary,
    contact_source,
    contact_id
   FROM ( SELECT m.person_id,
            ma.address_1,
            ma.address_2,
            ma.city,
            ma.state,
            ma.postal_code,
            ma.country,
            ma.address_type,
            ma.is_primary,
            'member'::text AS contact_source,
            ma.member_address_id AS contact_id,
            COALESCE(NULLIF(ma.address_identity_key, ''::text), (ma.member_address_id)::text) AS identity_key,
            0 AS preference,
            ma.updated_at
           FROM (public.member_addresses ma
             JOIN public.members m ON ((m.member_id = ma.member_id)))
          WHERE (ma.status = 'active'::text)
        UNION ALL
         SELECT c.person_id,
            ca.address_1,
            ca.address_2,
            ca.city,
            ca.state,
            ca.postal_code,
            ca.country,
            ca.address_type,
            ca.is_primary,
            'contributor'::text AS text,
            ca.contributor_address_id,
            COALESCE(NULLIF(ca.address_identity_key, ''::text), (ca.contributor_address_id)::text) AS "coalesce",
            1,
            ca.updated_at
           FROM (public.contributor_addresses ca
             JOIN public.contributors c ON ((c.contributor_id = ca.contributor_id)))
          WHERE ((ca.status = 'active'::text) AND (c.person_id IS NOT NULL))) contacts
  ORDER BY person_id, identity_key, preference, updated_at DESC;


--
-- Name: v_person_emails; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_person_emails AS
 SELECT DISTINCT ON (person_id, email_normalized) person_id,
    email,
    email_normalized,
    is_primary,
    is_verified,
    contact_source,
    contact_id
   FROM ( SELECT m.person_id,
            me.email,
            me.email_normalized,
            me.is_primary,
            me.is_verified,
            'member'::text AS contact_source,
            me.member_email_id AS contact_id,
            0 AS preference,
            me.updated_at
           FROM (public.member_emails me
             JOIN public.members m ON ((m.member_id = me.member_id)))
          WHERE ((me.status = 'active'::text) AND (NULLIF(me.email_normalized, ''::text) IS NOT NULL))
        UNION ALL
         SELECT c.person_id,
            ce.email,
            ce.email_normalized,
            ce.is_primary,
            ce.is_verified,
            'contributor'::text AS text,
            ce.contributor_email_id,
            1,
            ce.updated_at
           FROM (public.contributor_emails ce
             JOIN public.contributors c ON ((c.contributor_id = ce.contributor_id)))
          WHERE ((ce.status = 'active'::text) AND (c.person_id IS NOT NULL) AND (NULLIF(ce.email_normalized, ''::text) IS NOT NULL))) contacts
  ORDER BY person_id, email_normalized, preference, updated_at DESC;


--
-- Name: v_person_phones; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_person_phones AS
 SELECT DISTINCT ON (person_id, phone_normalized) person_id,
    phone,
    phone_normalized,
    is_primary,
    is_verified,
    contact_source,
    contact_id
   FROM ( SELECT m.person_id,
            mp.phone,
            mp.phone_normalized,
            mp.is_primary,
            mp.is_verified,
            'member'::text AS contact_source,
            mp.member_phone_id AS contact_id,
            0 AS preference,
            mp.updated_at
           FROM (public.member_phones mp
             JOIN public.members m ON ((m.member_id = mp.member_id)))
          WHERE ((mp.status = 'active'::text) AND (NULLIF(mp.phone_normalized, ''::text) IS NOT NULL))
        UNION ALL
         SELECT c.person_id,
            cp.phone,
            cp.phone_normalized,
            cp.is_primary,
            cp.is_verified,
            'contributor'::text AS text,
            cp.contributor_phone_id,
            1,
            cp.updated_at
           FROM (public.contributor_phones cp
             JOIN public.contributors c ON ((c.contributor_id = cp.contributor_id)))
          WHERE ((cp.status = 'active'::text) AND (c.person_id IS NOT NULL) AND (NULLIF(cp.phone_normalized, ''::text) IS NOT NULL))) contacts
  ORDER BY person_id, phone_normalized, preference, updated_at DESC;


--
-- Name: agreement_templates agreement_templates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agreement_templates
    ADD CONSTRAINT agreement_templates_pkey PRIMARY KEY (agreement_template_id);


--
-- Name: agreement_types agreement_types_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.agreement_types
    ADD CONSTRAINT agreement_types_pkey PRIMARY KEY (type_key);


--
-- Name: audit_log audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_log
    ADD CONSTRAINT audit_log_pkey PRIMARY KEY (audit_log_id);


--
-- Name: cash_deposit_batch_items cash_deposit_batch_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cash_deposit_batch_items
    ADD CONSTRAINT cash_deposit_batch_items_pkey PRIMARY KEY (deposit_batch_item_id);


--
-- Name: cash_deposit_batches cash_deposit_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cash_deposit_batches
    ADD CONSTRAINT cash_deposit_batches_pkey PRIMARY KEY (deposit_batch_id);


--
-- Name: contributor_addresses contributor_addresses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_addresses
    ADD CONSTRAINT contributor_addresses_pkey PRIMARY KEY (contributor_address_id);


--
-- Name: contributor_emails contributor_emails_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_emails
    ADD CONSTRAINT contributor_emails_pkey PRIMARY KEY (contributor_email_id);


--
-- Name: contributor_external_identities contributor_external_identities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_external_identities
    ADD CONSTRAINT contributor_external_identities_pkey PRIMARY KEY (contributor_external_identity_id);


--
-- Name: contributor_member_links contributor_member_links_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_member_links
    ADD CONSTRAINT contributor_member_links_pkey PRIMARY KEY (contributor_member_link_id);


--
-- Name: contributor_phones contributor_phones_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_phones
    ADD CONSTRAINT contributor_phones_pkey PRIMARY KEY (contributor_phone_id);


--
-- Name: contributors contributors_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributors
    ADD CONSTRAINT contributors_pkey PRIMARY KEY (contributor_id);


--
-- Name: donations donations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.donations
    ADD CONSTRAINT donations_pkey PRIMARY KEY (donation_id);


--
-- Name: events events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_pkey PRIMARY KEY (event_id);


--
-- Name: facilitator_storage_location_access facilitator_storage_location_access_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.facilitator_storage_location_access
    ADD CONSTRAINT facilitator_storage_location_access_pkey PRIMARY KEY (facilitator_storage_location_access_id);


--
-- Name: facilitator_storage_location_access facilitator_storage_location_access_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.facilitator_storage_location_access
    ADD CONSTRAINT facilitator_storage_location_access_unique UNIQUE (facilitator_id, storage_location_name);


--
-- Name: listmonk_sync_queue listmonk_sync_queue_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.listmonk_sync_queue
    ADD CONSTRAINT listmonk_sync_queue_pkey PRIMARY KEY (listmonk_sync_queue_id);


--
-- Name: member_addresses member_addresses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_addresses
    ADD CONSTRAINT member_addresses_pkey PRIMARY KEY (member_address_id);


--
-- Name: member_agreements member_agreements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_agreements
    ADD CONSTRAINT member_agreements_pkey PRIMARY KEY (member_agreement_id);


--
-- Name: member_agreements member_agreements_status_chk; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.member_agreements
    ADD CONSTRAINT member_agreements_status_chk CHECK (((status IS NULL) OR (status = ANY (ARRAY['pending_review'::text, 'pending_email_send'::text, 'pending_signature'::text, 'signed'::text, 'rejected'::text, 'revoked'::text, 'canceled'::text, 'cancelled'::text, 'expired'::text])))) NOT VALID;


--
-- Name: member_emails member_emails_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_emails
    ADD CONSTRAINT member_emails_pkey PRIMARY KEY (member_email_id);


--
-- Name: member_facilitators member_facilitators_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_facilitators
    ADD CONSTRAINT member_facilitators_pkey PRIMARY KEY (member_facilitator_id);


--
-- Name: member_facilitators member_facilitators_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_facilitators
    ADD CONSTRAINT member_facilitators_unique UNIQUE (member_id, facilitator_id);


--
-- Name: member_phones member_phones_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_phones
    ADD CONSTRAINT member_phones_pkey PRIMARY KEY (member_phone_id);


--
-- Name: member_practitioner_assignments member_practitioner_assignments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_practitioner_assignments
    ADD CONSTRAINT member_practitioner_assignments_pkey PRIMARY KEY (member_practitioner_assignment_id);


--
-- Name: member_practitioner_assignments member_practitioner_assignments_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_practitioner_assignments
    ADD CONSTRAINT member_practitioner_assignments_unique UNIQUE (member_id, practitioner_person_id);


--
-- Name: members members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.members
    ADD CONSTRAINT members_pkey PRIMARY KEY (member_id);


--
-- Name: organization_terminology organization_terminology_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organization_terminology
    ADD CONSTRAINT organization_terminology_pkey PRIMARY KEY (concept_key);


--
-- Name: organizations organizations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organizations
    ADD CONSTRAINT organizations_pkey PRIMARY KEY (organization_id);


--
-- Name: party_contact_sources party_contact_sources_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_contact_sources
    ADD CONSTRAINT party_contact_sources_pkey PRIMARY KEY (source_table, source_id);


--
-- Name: party_contacts party_contacts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_contacts
    ADD CONSTRAINT party_contacts_pkey PRIMARY KEY (party_contact_id);


--
-- Name: people people_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.people
    ADD CONSTRAINT people_pkey PRIMARY KEY (person_id);


--
-- Name: person_app_accounts person_app_accounts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person_app_accounts
    ADD CONSTRAINT person_app_accounts_pkey PRIMARY KEY (person_id);


--
-- Name: person_identity_review person_identity_review_member_id_contributor_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person_identity_review
    ADD CONSTRAINT person_identity_review_member_id_contributor_id_key UNIQUE (member_id, contributor_id);


--
-- Name: person_identity_review person_identity_review_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person_identity_review
    ADD CONSTRAINT person_identity_review_pkey PRIMARY KEY (person_identity_review_id);


--
-- Name: person_roles person_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person_roles
    ADD CONSTRAINT person_roles_pkey PRIMARY KEY (person_id, role_key);


--
-- Name: practitioner_storage_location_access practitioner_storage_location_access_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.practitioner_storage_location_access
    ADD CONSTRAINT practitioner_storage_location_access_pkey PRIMARY KEY (practitioner_storage_location_access_id);


--
-- Name: practitioner_storage_location_access practitioner_storage_location_access_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.practitioner_storage_location_access
    ADD CONSTRAINT practitioner_storage_location_access_unique UNIQUE (practitioner_person_id, storage_location_name);


--
-- Name: releases releases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.releases
    ADD CONSTRAINT releases_pkey PRIMARY KEY (release_id);


--
-- Name: terminology_concepts terminology_concepts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.terminology_concepts
    ADD CONSTRAINT terminology_concepts_pkey PRIMARY KEY (concept_key);


--
-- Name: audit_log_actor_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_log_actor_idx ON public.audit_log USING btree (actor);


--
-- Name: audit_log_created_at_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_log_created_at_idx ON public.audit_log USING btree (created_at DESC);


--
-- Name: audit_log_entity_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX audit_log_entity_idx ON public.audit_log USING btree (entity_type, entity_id);


--
-- Name: idx_agreement_templates_documenso_envelope_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_agreement_templates_documenso_envelope_id ON public.agreement_templates USING btree (documenso_template_envelope_id) WHERE ((documenso_template_envelope_id IS NOT NULL) AND (documenso_template_envelope_id <> ''::text));


--
-- Name: idx_agreement_templates_documenso_template_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_agreement_templates_documenso_template_id ON public.agreement_templates USING btree (documenso_template_id) WHERE (documenso_template_id IS NOT NULL);


--
-- Name: idx_agreement_templates_required_for_gin; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_agreement_templates_required_for_gin ON public.agreement_templates USING gin (required_for);


--
-- Name: idx_cash_deposit_batch_items_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cash_deposit_batch_items_batch ON public.cash_deposit_batch_items USING btree (deposit_batch_id, created_at);


--
-- Name: idx_cash_deposit_batch_items_donation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cash_deposit_batch_items_donation ON public.cash_deposit_batch_items USING btree (donation_id);


--
-- Name: idx_cash_deposit_batches_preparer; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cash_deposit_batches_preparer ON public.cash_deposit_batches USING btree (preparer_id, created_at DESC);


--
-- Name: idx_cash_deposit_batches_status_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cash_deposit_batches_status_date ON public.cash_deposit_batches USING btree (status, deposit_date DESC NULLS LAST, created_at DESC);


--
-- Name: idx_cash_deposit_batches_verifier; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cash_deposit_batches_verifier ON public.cash_deposit_batches USING btree (verifier_id, confirmed_at DESC);


--
-- Name: idx_contributor_addresses_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contributor_addresses_lookup ON public.contributor_addresses USING btree (address_identity_key) WHERE (status = 'active'::text);


--
-- Name: idx_contributor_emails_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contributor_emails_lookup ON public.contributor_emails USING btree (email_normalized) WHERE (status = 'active'::text);


--
-- Name: idx_contributor_member_links_member_history; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contributor_member_links_member_history ON public.contributor_member_links USING btree (member_id, linked_at DESC);


--
-- Name: idx_contributor_phones_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_contributor_phones_lookup ON public.contributor_phones USING btree (phone_normalized) WHERE (status = 'active'::text);


--
-- Name: idx_donations_contributor_donated_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_donations_contributor_donated_at ON public.donations USING btree (contributor_id, donated_at DESC NULLS LAST) WHERE (contributor_id IS NOT NULL);


--
-- Name: idx_donations_donor_kind_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_donations_donor_kind_status ON public.donations USING btree (donor_kind, status, donated_at DESC NULLS LAST);


--
-- Name: idx_donations_member_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_donations_member_date ON public.donations USING btree (member_id, donated_at DESC NULLS LAST, created_at DESC);


--
-- Name: idx_donations_pending_review; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_donations_pending_review ON public.donations USING btree (status, created_at DESC) WHERE (status = 'pending_review'::text);


--
-- Name: idx_donations_report; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_donations_report ON public.donations USING btree (donated_at, created_at, status);


--
-- Name: idx_fsl_access_facilitator_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_fsl_access_facilitator_id ON public.facilitator_storage_location_access USING btree (facilitator_id);


--
-- Name: idx_fsl_access_facilitator_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_fsl_access_facilitator_status ON public.facilitator_storage_location_access USING btree (facilitator_id, status);


--
-- Name: idx_fsl_access_location_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_fsl_access_location_status ON public.facilitator_storage_location_access USING btree (storage_location_name, status);


--
-- Name: idx_fsl_access_storage_location_name; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_fsl_access_storage_location_name ON public.facilitator_storage_location_access USING btree (storage_location_name);


--
-- Name: idx_listmonk_sync_queue_member_email; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_listmonk_sync_queue_member_email ON public.listmonk_sync_queue USING btree (member_email_id, created_at DESC);


--
-- Name: idx_listmonk_sync_queue_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_listmonk_sync_queue_pending ON public.listmonk_sync_queue USING btree (status, available_at, created_at) WHERE (status = ANY (ARRAY['pending'::text, 'failed'::text]));


--
-- Name: idx_member_addresses_fingerprint_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_addresses_fingerprint_active ON public.member_addresses USING btree (address_fingerprint) WHERE ((address_fingerprint IS NOT NULL) AND (address_fingerprint <> ''::text) AND (status = 'active'::text));


--
-- Name: idx_member_addresses_identity_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_addresses_identity_active ON public.member_addresses USING btree (address_identity_key) WHERE ((address_identity_key IS NOT NULL) AND (address_identity_key <> ''::text) AND (status = 'active'::text));


--
-- Name: idx_member_addresses_member_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_addresses_member_id ON public.member_addresses USING btree (member_id);


--
-- Name: idx_member_addresses_zip; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_addresses_zip ON public.member_addresses USING btree (postal_code);


--
-- Name: idx_member_agreements_canceled_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_agreements_canceled_at ON public.member_agreements USING btree (canceled_at) WHERE (canceled_at IS NOT NULL);


--
-- Name: idx_member_agreements_documenso_expirable; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_agreements_documenso_expirable ON public.member_agreements USING btree (status, documenso_external_id, documenso_document_id) WHERE ((signature_method = 'documenso'::text) AND (status = ANY (ARRAY['pending_email_send'::text, 'pending_signature'::text])));


--
-- Name: idx_member_agreements_documenso_pending_cancel; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_agreements_documenso_pending_cancel ON public.member_agreements USING btree (member_agreement_id, documenso_document_id) WHERE ((signature_method = 'documenso'::text) AND (status = 'pending_signature'::text));


--
-- Name: idx_member_agreements_expired_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_agreements_expired_at ON public.member_agreements USING btree (expired_at) WHERE (expired_at IS NOT NULL);


--
-- Name: idx_member_agreements_facilitator; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_agreements_facilitator ON public.member_agreements USING btree (facilitator_id, created_at DESC);


--
-- Name: idx_member_agreements_member_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_agreements_member_status ON public.member_agreements USING btree (member_id, status);


--
-- Name: idx_member_agreements_pending_review; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_agreements_pending_review ON public.member_agreements USING btree (status, created_at DESC) WHERE (status = 'pending_review'::text);


--
-- Name: idx_member_agreements_signed_report; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_agreements_signed_report ON public.member_agreements USING btree (status, signed_at, reviewed_at, verified_at) WHERE (lower(COALESCE(status, ''::text)) = 'signed'::text);


--
-- Name: idx_member_emails_mailing_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_emails_mailing_status ON public.member_emails USING btree (mailing_subscription_status, listmonk_sync_status, updated_at DESC);


--
-- Name: idx_member_emails_member_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_emails_member_id ON public.member_emails USING btree (member_id);


--
-- Name: idx_member_facilitators_facilitator_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_facilitators_facilitator_id ON public.member_facilitators USING btree (facilitator_id);


--
-- Name: idx_member_facilitators_facilitator_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_facilitators_facilitator_status ON public.member_facilitators USING btree (facilitator_id, status);


--
-- Name: idx_member_facilitators_member_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_facilitators_member_id ON public.member_facilitators USING btree (member_id);


--
-- Name: idx_member_facilitators_member_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_facilitators_member_status ON public.member_facilitators USING btree (member_id, status);


--
-- Name: idx_member_phones_member_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_phones_member_id ON public.member_phones USING btree (member_id);


--
-- Name: idx_member_phones_phone_normalized_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_member_phones_phone_normalized_active ON public.member_phones USING btree (phone_normalized) WHERE ((phone_normalized IS NOT NULL) AND (phone_normalized <> ''::text) AND (status = 'active'::text));


--
-- Name: idx_members_created_by_facilitator; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_members_created_by_facilitator ON public.members USING btree (created_by_facilitator_id);


--
-- Name: idx_members_created_report; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_members_created_report ON public.members USING btree (created_at, status);


--
-- Name: idx_members_facilitator_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_members_facilitator_active ON public.members USING btree (is_facilitator, status);


--
-- Name: idx_members_is_donations_reviewer_true; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_members_is_donations_reviewer_true ON public.members USING btree (member_id) WHERE (is_donations_reviewer IS TRUE);


--
-- Name: idx_party_contact_sources_contact; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_party_contact_sources_contact ON public.party_contact_sources USING btree (party_contact_id, status);


--
-- Name: idx_party_contacts_lookup; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_party_contacts_lookup ON public.party_contacts USING btree (contact_kind, identity_key) WHERE ((status = 'active'::text) AND (contact_kind = ANY (ARRAY['email'::text, 'phone'::text])));


--
-- Name: idx_party_contacts_organization; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_party_contacts_organization ON public.party_contacts USING btree (organization_id, contact_kind);


--
-- Name: idx_party_contacts_person; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_party_contacts_person ON public.party_contacts USING btree (person_id, contact_kind);


--
-- Name: idx_releases_report; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_releases_report ON public.releases USING btree (released_at, created_at, status);


--
-- Name: idx_sacrament_releases_release_type; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sacrament_releases_release_type ON public.releases USING btree (release_type);


--
-- Name: idx_sacrament_releases_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sacrament_releases_status ON public.releases USING btree (status, created_at DESC);


--
-- Name: member_agreements_practitioner_person_created_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX member_agreements_practitioner_person_created_idx ON public.member_agreements USING btree (practitioner_person_id, created_at DESC);


--
-- Name: member_practitioner_assignments_member_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX member_practitioner_assignments_member_status_idx ON public.member_practitioner_assignments USING btree (member_id, status);


--
-- Name: member_practitioner_assignments_person_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX member_practitioner_assignments_person_status_idx ON public.member_practitioner_assignments USING btree (practitioner_person_id, status);


--
-- Name: person_roles_role_key_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX person_roles_role_key_idx ON public.person_roles USING btree (role_key, person_id);


--
-- Name: practitioner_storage_location_name_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX practitioner_storage_location_name_status_idx ON public.practitioner_storage_location_access USING btree (storage_location_name, status);


--
-- Name: practitioner_storage_location_person_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX practitioner_storage_location_person_status_idx ON public.practitioner_storage_location_access USING btree (practitioner_person_id, status);


--
-- Name: releases_practitioner_person_released_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX releases_practitioner_person_released_idx ON public.releases USING btree (practitioner_person_id, released_at DESC);


--
-- Name: sacrament_releases_member_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_member_id_idx ON public.releases USING btree (member_id);


--
-- Name: sacrament_releases_member_id_idx1; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_member_id_idx1 ON public.releases USING btree (member_id);


--
-- Name: sacrament_releases_member_id_idx2; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_member_id_idx2 ON public.releases USING btree (member_id);


--
-- Name: sacrament_releases_member_id_idx3; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_member_id_idx3 ON public.releases USING btree (member_id);


--
-- Name: sacrament_releases_member_id_idx4; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_member_id_idx4 ON public.releases USING btree (member_id);


--
-- Name: sacrament_releases_member_id_idx5; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_member_id_idx5 ON public.releases USING btree (member_id);


--
-- Name: sacrament_releases_member_id_idx6; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_member_id_idx6 ON public.releases USING btree (member_id);


--
-- Name: sacrament_releases_mushroomprocess_product_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_mushroomprocess_product_id_idx ON public.releases USING btree (mushroomprocess_product_id);


--
-- Name: sacrament_releases_mushroomprocess_product_id_idx1; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_mushroomprocess_product_id_idx1 ON public.releases USING btree (mushroomprocess_product_id);


--
-- Name: sacrament_releases_mushroomprocess_product_id_idx2; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_mushroomprocess_product_id_idx2 ON public.releases USING btree (mushroomprocess_product_id);


--
-- Name: sacrament_releases_mushroomprocess_product_id_idx3; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_mushroomprocess_product_id_idx3 ON public.releases USING btree (mushroomprocess_product_id);


--
-- Name: sacrament_releases_mushroomprocess_product_id_idx4; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_mushroomprocess_product_id_idx4 ON public.releases USING btree (mushroomprocess_product_id);


--
-- Name: sacrament_releases_mushroomprocess_product_id_idx5; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_mushroomprocess_product_id_idx5 ON public.releases USING btree (mushroomprocess_product_id);


--
-- Name: sacrament_releases_mushroomprocess_product_id_idx6; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sacrament_releases_mushroomprocess_product_id_idx6 ON public.releases USING btree (mushroomprocess_product_id);


--
-- Name: uq_cash_deposit_batch_items_donation; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_cash_deposit_batch_items_donation ON public.cash_deposit_batch_items USING btree (donation_id);


--
-- Name: uq_cash_deposit_batches_slip_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_cash_deposit_batches_slip_number ON public.cash_deposit_batches USING btree (lower(btrim(deposit_slip_number))) WHERE ((deposit_slip_number IS NOT NULL) AND (NULLIF(btrim(deposit_slip_number), ''::text) IS NOT NULL));


--
-- Name: uq_contributor_addresses_active_identity; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_contributor_addresses_active_identity ON public.contributor_addresses USING btree (contributor_id, address_identity_key) WHERE ((status = 'active'::text) AND (address_identity_key IS NOT NULL) AND (address_identity_key <> ''::text));


--
-- Name: uq_contributor_emails_active_value; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_contributor_emails_active_value ON public.contributor_emails USING btree (contributor_id, email_normalized) WHERE ((status = 'active'::text) AND (email_normalized IS NOT NULL) AND (email_normalized <> ''::text));


--
-- Name: uq_contributor_external_identity_active; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_contributor_external_identity_active ON public.contributor_external_identities USING btree (lower(btrim(provider)), btrim(provider_identity)) WHERE (status = 'active'::text);


--
-- Name: uq_contributor_member_links_active_contributor; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_contributor_member_links_active_contributor ON public.contributor_member_links USING btree (contributor_id) WHERE (status = 'active'::text);


--
-- Name: uq_contributor_member_links_active_member; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_contributor_member_links_active_member ON public.contributor_member_links USING btree (member_id) WHERE (status = 'active'::text);


--
-- Name: uq_contributor_phones_active_value; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_contributor_phones_active_value ON public.contributor_phones USING btree (contributor_id, phone_normalized) WHERE ((status = 'active'::text) AND (phone_normalized IS NOT NULL) AND (phone_normalized <> ''::text));


--
-- Name: uq_contributors_organization; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_contributors_organization ON public.contributors USING btree (organization_id) WHERE (organization_id IS NOT NULL);


--
-- Name: uq_contributors_person; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_contributors_person ON public.contributors USING btree (person_id) WHERE (person_id IS NOT NULL);


--
-- Name: uq_donations_provider_reference; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_donations_provider_reference ON public.donations USING btree (provider, provider_reference) WHERE ((provider_reference IS NOT NULL) AND (btrim(provider_reference) <> ''::text));


--
-- Name: uq_member_addresses_active_fingerprint_per_member; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_member_addresses_active_fingerprint_per_member ON public.member_addresses USING btree (member_id, address_type, address_fingerprint) WHERE ((address_fingerprint IS NOT NULL) AND (address_fingerprint <> ''::text) AND (status = 'active'::text));


--
-- Name: uq_member_addresses_active_identity_per_member; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_member_addresses_active_identity_per_member ON public.member_addresses USING btree (member_id, address_identity_key) WHERE ((address_identity_key IS NOT NULL) AND (address_identity_key <> ''::text) AND (status = 'active'::text));


--
-- Name: uq_member_emails_email_normalized_active; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_member_emails_email_normalized_active ON public.member_emails USING btree (email_normalized) WHERE ((email_normalized IS NOT NULL) AND (email_normalized <> ''::text) AND (status = 'active'::text));


--
-- Name: uq_member_emails_one_active_primary_per_member; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_member_emails_one_active_primary_per_member ON public.member_emails USING btree (member_id) WHERE ((COALESCE(status, 'active'::text) = 'active'::text) AND (is_primary = true));


--
-- Name: uq_members_active_email_normalized; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_members_active_email_normalized ON public.members USING btree (lower(btrim(email))) WHERE ((status = 'active'::text) AND (email IS NOT NULL) AND (btrim(email) <> ''::text));


--
-- Name: INDEX uq_members_active_email_normalized; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON INDEX public.uq_members_active_email_normalized IS 'Prevents active members from sharing the same normalized compatibility email cache.';


--
-- Name: uq_members_active_person; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_members_active_person ON public.members USING btree (person_id) WHERE (status = 'active'::text);


--
-- Name: uq_members_email_lower; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_members_email_lower ON public.members USING btree (lower(btrim(email))) WHERE ((email IS NOT NULL) AND (btrim(email) <> ''::text));


--
-- Name: uq_party_contacts_organization_value; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_party_contacts_organization_value ON public.party_contacts USING btree (organization_id, contact_kind, identity_key) WHERE ((organization_id IS NOT NULL) AND (identity_key IS NOT NULL));


--
-- Name: uq_party_contacts_person_value; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_party_contacts_person_value ON public.party_contacts USING btree (person_id, contact_kind, identity_key) WHERE ((person_id IS NOT NULL) AND (identity_key IS NOT NULL));


--
-- Name: uq_person_app_accounts_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_person_app_accounts_email ON public.person_app_accounts USING btree (email_normalized);


--
-- Name: agreement_templates trg_agreement_templates_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_agreement_templates_updated_at BEFORE UPDATE ON public.agreement_templates FOR EACH ROW EXECUTE FUNCTION public.set_agreement_templates_updated_at();


--
-- Name: cash_deposit_batches trg_cash_deposit_batches_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_cash_deposit_batches_immutable BEFORE DELETE OR UPDATE ON public.cash_deposit_batches FOR EACH ROW EXECUTE FUNCTION public.prevent_confirmed_cash_deposit_mutation();


--
-- Name: cash_deposit_batches trg_cash_deposit_batches_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_cash_deposit_batches_updated_at BEFORE UPDATE ON public.cash_deposit_batches FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: cash_deposit_batch_items trg_cash_deposit_items_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_cash_deposit_items_immutable BEFORE DELETE OR UPDATE ON public.cash_deposit_batch_items FOR EACH ROW EXECUTE FUNCTION public.prevent_confirmed_cash_deposit_item_mutation();


--
-- Name: contributor_addresses trg_contributor_addresses_party_contact; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributor_addresses_party_contact AFTER INSERT OR DELETE OR UPDATE ON public.contributor_addresses FOR EACH ROW EXECUTE FUNCTION public.sync_party_contact_source_trigger();


--
-- Name: contributor_addresses trg_contributor_addresses_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributor_addresses_updated_at BEFORE UPDATE ON public.contributor_addresses FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: contributor_emails trg_contributor_emails_party_contact; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributor_emails_party_contact AFTER INSERT OR DELETE OR UPDATE ON public.contributor_emails FOR EACH ROW EXECUTE FUNCTION public.sync_party_contact_source_trigger();


--
-- Name: contributor_emails trg_contributor_emails_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributor_emails_updated_at BEFORE UPDATE ON public.contributor_emails FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: contributor_external_identities trg_contributor_external_identities_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributor_external_identities_updated_at BEFORE UPDATE ON public.contributor_external_identities FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: contributor_member_links trg_contributor_member_links_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributor_member_links_updated_at BEFORE UPDATE ON public.contributor_member_links FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: contributor_phones trg_contributor_phones_party_contact; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributor_phones_party_contact AFTER INSERT OR DELETE OR UPDATE ON public.contributor_phones FOR EACH ROW EXECUTE FUNCTION public.sync_party_contact_source_trigger();


--
-- Name: contributor_phones trg_contributor_phones_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributor_phones_updated_at BEFORE UPDATE ON public.contributor_phones FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: contributors trg_contributors_check_linked_person; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_contributors_check_linked_person AFTER INSERT OR UPDATE OF person_id ON public.contributors DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_linked_person_identity();


--
-- Name: contributors trg_contributors_remap_party_contacts; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributors_remap_party_contacts AFTER UPDATE OF person_id, organization_id ON public.contributors FOR EACH ROW WHEN (((old.person_id IS DISTINCT FROM new.person_id) OR (old.organization_id IS DISTINCT FROM new.organization_id))) EXECUTE FUNCTION public.sync_party_owner_contacts_trigger();


--
-- Name: contributors trg_contributors_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_contributors_updated_at BEFORE UPDATE ON public.contributors FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: donations trg_donations_set_donor_kind; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_donations_set_donor_kind BEFORE INSERT OR UPDATE OF member_id, contributor_id, donor_kind, provider ON public.donations FOR EACH ROW EXECUTE FUNCTION public.donation_set_donor_kind();


--
-- Name: facilitator_storage_location_access trg_fsl_access_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_fsl_access_set_updated_at BEFORE UPDATE ON public.facilitator_storage_location_access FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: person_roles trg_issue19_guard_practitioner_role_removal; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_issue19_guard_practitioner_role_removal BEFORE DELETE ON public.person_roles FOR EACH ROW EXECUTE FUNCTION public.issue19_guard_practitioner_role_removal();


--
-- Name: releases trg_issue19_require_active_release_member; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_issue19_require_active_release_member BEFORE INSERT OR UPDATE OF member_id ON public.releases FOR EACH ROW EXECUTE FUNCTION public.issue19_require_active_release_member();


--
-- Name: member_agreements trg_issue19_sync_agreement_practitioner_identity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_issue19_sync_agreement_practitioner_identity BEFORE INSERT OR UPDATE OF facilitator_id, practitioner_person_id ON public.member_agreements FOR EACH ROW EXECUTE FUNCTION public.issue19_sync_agreement_practitioner_identity();


--
-- Name: member_facilitators trg_issue19_sync_legacy_member_facilitator; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_issue19_sync_legacy_member_facilitator AFTER INSERT OR DELETE OR UPDATE ON public.member_facilitators FOR EACH ROW EXECUTE FUNCTION public.issue19_sync_legacy_member_facilitator();


--
-- Name: facilitator_storage_location_access trg_issue19_sync_legacy_practitioner_storage_location; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_issue19_sync_legacy_practitioner_storage_location AFTER INSERT OR DELETE OR UPDATE ON public.facilitator_storage_location_access FOR EACH ROW EXECUTE FUNCTION public.issue19_sync_legacy_practitioner_storage_location();


--
-- Name: releases trg_issue19_sync_release_practitioner_identity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_issue19_sync_release_practitioner_identity BEFORE INSERT OR UPDATE OF facilitator_id, practitioner_person_id ON public.releases FOR EACH ROW EXECUTE FUNCTION public.issue19_sync_release_practitioner_identity();


--
-- Name: contributor_member_links trg_links_check_linked_person; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_links_check_linked_person AFTER INSERT OR UPDATE OF member_id, contributor_id, status ON public.contributor_member_links DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_linked_person_identity();


--
-- Name: contributor_member_links trg_links_reconcile_person; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_links_reconcile_person AFTER INSERT OR UPDATE OF member_id, contributor_id, status ON public.contributor_member_links FOR EACH ROW EXECUTE FUNCTION public.reconcile_linked_person();


--
-- Name: listmonk_sync_queue trg_listmonk_sync_queue_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_listmonk_sync_queue_updated_at BEFORE UPDATE ON public.listmonk_sync_queue FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: member_addresses trg_member_addresses_party_contact; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_addresses_party_contact AFTER INSERT OR DELETE OR UPDATE ON public.member_addresses FOR EACH ROW EXECUTE FUNCTION public.sync_party_contact_source_trigger();


--
-- Name: member_addresses trg_member_addresses_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_addresses_updated_at BEFORE UPDATE ON public.member_addresses FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: member_emails trg_member_emails_enforce_single_primary; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_emails_enforce_single_primary BEFORE INSERT OR UPDATE OF member_id, status, is_primary ON public.member_emails FOR EACH ROW EXECUTE FUNCTION public.member_emails_enforce_single_primary_trg();


--
-- Name: member_emails trg_member_emails_listmonk_insert; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_emails_listmonk_insert AFTER INSERT ON public.member_emails FOR EACH ROW EXECUTE FUNCTION public.trg_member_emails_listmonk_insert();


--
-- Name: member_emails trg_member_emails_party_contact; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_emails_party_contact AFTER INSERT OR DELETE OR UPDATE ON public.member_emails FOR EACH ROW EXECUTE FUNCTION public.sync_party_contact_source_trigger();


--
-- Name: member_emails trg_member_emails_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_emails_updated_at BEFORE UPDATE ON public.member_emails FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: member_facilitators trg_member_facilitators_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_facilitators_set_updated_at BEFORE UPDATE ON public.member_facilitators FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: member_phones trg_member_phones_party_contact; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_phones_party_contact AFTER INSERT OR DELETE OR UPDATE ON public.member_phones FOR EACH ROW EXECUTE FUNCTION public.sync_party_contact_source_trigger();


--
-- Name: member_phones trg_member_phones_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_phones_updated_at BEFORE UPDATE ON public.member_phones FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: member_practitioner_assignments trg_member_practitioner_assignments_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_member_practitioner_assignments_updated_at BEFORE UPDATE ON public.member_practitioner_assignments FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: members trg_members_check_linked_person; Type: TRIGGER; Schema: public; Owner: -
--

CREATE CONSTRAINT TRIGGER trg_members_check_linked_person AFTER INSERT OR UPDATE OF person_id ON public.members DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_linked_person_identity();


--
-- Name: members trg_members_remap_party_contacts; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_members_remap_party_contacts AFTER UPDATE OF person_id ON public.members FOR EACH ROW WHEN ((old.person_id IS DISTINCT FROM new.person_id)) EXECUTE FUNCTION public.sync_party_owner_contacts_trigger();


--
-- Name: members trg_members_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_members_updated_at BEFORE UPDATE ON public.members FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: organization_terminology trg_organization_terminology_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_organization_terminology_updated_at BEFORE UPDATE ON public.organization_terminology FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: organizations trg_organizations_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_organizations_updated_at BEFORE UPDATE ON public.organizations FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: party_contact_sources trg_party_contact_sources_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_party_contact_sources_updated_at BEFORE UPDATE ON public.party_contact_sources FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: party_contacts trg_party_contacts_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_party_contacts_updated_at BEFORE UPDATE ON public.party_contacts FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: people trg_people_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_people_updated_at BEFORE UPDATE ON public.people FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: practitioner_storage_location_access trg_practitioner_storage_location_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_practitioner_storage_location_updated_at BEFORE UPDATE ON public.practitioner_storage_location_access FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: agreement_templates trg_validate_agreement_template_required_for; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_validate_agreement_template_required_for BEFORE INSERT OR UPDATE OF required_for ON public.agreement_templates FOR EACH ROW EXECUTE FUNCTION public.validate_agreement_template_required_for();


--
-- Name: contributor_member_links trg_validate_contributor_member_link; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_validate_contributor_member_link BEFORE INSERT OR UPDATE OF contributor_id, member_id, status ON public.contributor_member_links FOR EACH ROW WHEN ((new.status = 'active'::text)) EXECUTE FUNCTION public.validate_contributor_member_link();


--
-- Name: cash_deposit_batch_items cash_deposit_batch_items_deposit_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cash_deposit_batch_items
    ADD CONSTRAINT cash_deposit_batch_items_deposit_batch_id_fkey FOREIGN KEY (deposit_batch_id) REFERENCES public.cash_deposit_batches(deposit_batch_id) ON DELETE RESTRICT;


--
-- Name: cash_deposit_batch_items cash_deposit_batch_items_donation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cash_deposit_batch_items
    ADD CONSTRAINT cash_deposit_batch_items_donation_id_fkey FOREIGN KEY (donation_id) REFERENCES public.donations(donation_id) ON DELETE RESTRICT;


--
-- Name: cash_deposit_batches cash_deposit_batches_cancelled_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cash_deposit_batches
    ADD CONSTRAINT cash_deposit_batches_cancelled_by_fkey FOREIGN KEY (cancelled_by) REFERENCES public.members(member_id);


--
-- Name: cash_deposit_batches cash_deposit_batches_preparer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cash_deposit_batches
    ADD CONSTRAINT cash_deposit_batches_preparer_id_fkey FOREIGN KEY (preparer_id) REFERENCES public.members(member_id);


--
-- Name: cash_deposit_batches cash_deposit_batches_verifier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cash_deposit_batches
    ADD CONSTRAINT cash_deposit_batches_verifier_id_fkey FOREIGN KEY (verifier_id) REFERENCES public.members(member_id);


--
-- Name: contributor_addresses contributor_addresses_archived_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_addresses
    ADD CONSTRAINT contributor_addresses_archived_by_fkey FOREIGN KEY (archived_by) REFERENCES public.members(member_id);


--
-- Name: contributor_addresses contributor_addresses_contributor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_addresses
    ADD CONSTRAINT contributor_addresses_contributor_id_fkey FOREIGN KEY (contributor_id) REFERENCES public.contributors(contributor_id) ON DELETE CASCADE;


--
-- Name: contributor_emails contributor_emails_archived_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_emails
    ADD CONSTRAINT contributor_emails_archived_by_fkey FOREIGN KEY (archived_by) REFERENCES public.members(member_id);


--
-- Name: contributor_emails contributor_emails_contributor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_emails
    ADD CONSTRAINT contributor_emails_contributor_id_fkey FOREIGN KEY (contributor_id) REFERENCES public.contributors(contributor_id) ON DELETE CASCADE;


--
-- Name: contributor_external_identities contributor_external_identities_contributor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_external_identities
    ADD CONSTRAINT contributor_external_identities_contributor_id_fkey FOREIGN KEY (contributor_id) REFERENCES public.contributors(contributor_id) ON DELETE CASCADE;


--
-- Name: contributor_member_links contributor_member_links_contributor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_member_links
    ADD CONSTRAINT contributor_member_links_contributor_id_fkey FOREIGN KEY (contributor_id) REFERENCES public.contributors(contributor_id);


--
-- Name: contributor_member_links contributor_member_links_ended_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_member_links
    ADD CONSTRAINT contributor_member_links_ended_by_fkey FOREIGN KEY (ended_by) REFERENCES public.members(member_id);


--
-- Name: contributor_member_links contributor_member_links_linked_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_member_links
    ADD CONSTRAINT contributor_member_links_linked_by_fkey FOREIGN KEY (linked_by) REFERENCES public.members(member_id);


--
-- Name: contributor_member_links contributor_member_links_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_member_links
    ADD CONSTRAINT contributor_member_links_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id);


--
-- Name: contributor_phones contributor_phones_archived_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_phones
    ADD CONSTRAINT contributor_phones_archived_by_fkey FOREIGN KEY (archived_by) REFERENCES public.members(member_id);


--
-- Name: contributor_phones contributor_phones_contributor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributor_phones
    ADD CONSTRAINT contributor_phones_contributor_id_fkey FOREIGN KEY (contributor_id) REFERENCES public.contributors(contributor_id) ON DELETE CASCADE;


--
-- Name: contributors contributors_archived_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributors
    ADD CONSTRAINT contributors_archived_by_fkey FOREIGN KEY (archived_by) REFERENCES public.members(member_id);


--
-- Name: contributors contributors_merged_into_contributor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributors
    ADD CONSTRAINT contributors_merged_into_contributor_id_fkey FOREIGN KEY (merged_into_contributor_id) REFERENCES public.contributors(contributor_id);


--
-- Name: contributors contributors_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributors
    ADD CONSTRAINT contributors_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(organization_id);


--
-- Name: contributors contributors_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.contributors
    ADD CONSTRAINT contributors_person_id_fkey FOREIGN KEY (person_id) REFERENCES public.people(person_id);


--
-- Name: donations donations_contributor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.donations
    ADD CONSTRAINT donations_contributor_id_fkey FOREIGN KEY (contributor_id) REFERENCES public.contributors(contributor_id);


--
-- Name: donations donations_facilitator_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.donations
    ADD CONSTRAINT donations_facilitator_id_fkey FOREIGN KEY (facilitator_id) REFERENCES public.members(member_id);


--
-- Name: donations donations_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.donations
    ADD CONSTRAINT donations_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id);


--
-- Name: donations donations_reviewer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.donations
    ADD CONSTRAINT donations_reviewer_id_fkey FOREIGN KEY (reviewer_id) REFERENCES public.members(member_id);


--
-- Name: facilitator_storage_location_access facilitator_storage_location_access_assigned_by_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.facilitator_storage_location_access
    ADD CONSTRAINT facilitator_storage_location_access_assigned_by_member_id_fkey FOREIGN KEY (assigned_by_member_id) REFERENCES public.members(member_id);


--
-- Name: facilitator_storage_location_access facilitator_storage_location_access_facilitator_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.facilitator_storage_location_access
    ADD CONSTRAINT facilitator_storage_location_access_facilitator_id_fkey FOREIGN KEY (facilitator_id) REFERENCES public.members(member_id) ON DELETE CASCADE;


--
-- Name: listmonk_sync_queue listmonk_sync_queue_member_email_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.listmonk_sync_queue
    ADD CONSTRAINT listmonk_sync_queue_member_email_id_fkey FOREIGN KEY (member_email_id) REFERENCES public.member_emails(member_email_id) ON DELETE CASCADE;


--
-- Name: member_addresses member_addresses_archived_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_addresses
    ADD CONSTRAINT member_addresses_archived_by_fkey FOREIGN KEY (archived_by) REFERENCES public.members(member_id);


--
-- Name: member_addresses member_addresses_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_addresses
    ADD CONSTRAINT member_addresses_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id) ON DELETE CASCADE;


--
-- Name: member_agreements member_agreements_agreement_template_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_agreements
    ADD CONSTRAINT member_agreements_agreement_template_id_fkey FOREIGN KEY (agreement_template_id) REFERENCES public.agreement_templates(agreement_template_id);


--
-- Name: member_agreements member_agreements_canceled_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_agreements
    ADD CONSTRAINT member_agreements_canceled_by_fkey FOREIGN KEY (canceled_by) REFERENCES public.members(member_id) ON DELETE SET NULL;


--
-- Name: member_agreements member_agreements_facilitator_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_agreements
    ADD CONSTRAINT member_agreements_facilitator_id_fkey FOREIGN KEY (facilitator_id) REFERENCES public.members(member_id);


--
-- Name: member_agreements member_agreements_member_email_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_agreements
    ADD CONSTRAINT member_agreements_member_email_id_fkey FOREIGN KEY (member_email_id) REFERENCES public.member_emails(member_email_id);


--
-- Name: member_agreements member_agreements_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_agreements
    ADD CONSTRAINT member_agreements_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id);


--
-- Name: member_agreements member_agreements_practitioner_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_agreements
    ADD CONSTRAINT member_agreements_practitioner_person_id_fkey FOREIGN KEY (practitioner_person_id) REFERENCES public.people(person_id);


--
-- Name: member_agreements member_agreements_reviewer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_agreements
    ADD CONSTRAINT member_agreements_reviewer_id_fkey FOREIGN KEY (reviewer_id) REFERENCES public.members(member_id);


--
-- Name: member_emails member_emails_archived_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_emails
    ADD CONSTRAINT member_emails_archived_by_fkey FOREIGN KEY (archived_by) REFERENCES public.members(member_id);


--
-- Name: member_emails member_emails_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_emails
    ADD CONSTRAINT member_emails_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id) ON DELETE CASCADE;


--
-- Name: member_emails member_emails_verified_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_emails
    ADD CONSTRAINT member_emails_verified_by_fkey FOREIGN KEY (verified_by) REFERENCES public.members(member_id);


--
-- Name: member_facilitators member_facilitators_assigned_by_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_facilitators
    ADD CONSTRAINT member_facilitators_assigned_by_member_id_fkey FOREIGN KEY (assigned_by_member_id) REFERENCES public.members(member_id);


--
-- Name: member_facilitators member_facilitators_facilitator_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_facilitators
    ADD CONSTRAINT member_facilitators_facilitator_id_fkey FOREIGN KEY (facilitator_id) REFERENCES public.members(member_id) ON DELETE CASCADE;


--
-- Name: member_facilitators member_facilitators_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_facilitators
    ADD CONSTRAINT member_facilitators_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id) ON DELETE CASCADE;


--
-- Name: member_phones member_phones_archived_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_phones
    ADD CONSTRAINT member_phones_archived_by_fkey FOREIGN KEY (archived_by) REFERENCES public.members(member_id);


--
-- Name: member_phones member_phones_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_phones
    ADD CONSTRAINT member_phones_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id) ON DELETE CASCADE;


--
-- Name: member_practitioner_assignments member_practitioner_assignments_assigned_by_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_practitioner_assignments
    ADD CONSTRAINT member_practitioner_assignments_assigned_by_person_id_fkey FOREIGN KEY (assigned_by_person_id) REFERENCES public.people(person_id);


--
-- Name: member_practitioner_assignments member_practitioner_assignments_ended_by_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_practitioner_assignments
    ADD CONSTRAINT member_practitioner_assignments_ended_by_person_id_fkey FOREIGN KEY (ended_by_person_id) REFERENCES public.people(person_id);


--
-- Name: member_practitioner_assignments member_practitioner_assignments_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_practitioner_assignments
    ADD CONSTRAINT member_practitioner_assignments_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id);


--
-- Name: member_practitioner_assignments member_practitioner_assignments_practitioner_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.member_practitioner_assignments
    ADD CONSTRAINT member_practitioner_assignments_practitioner_person_id_fkey FOREIGN KEY (practitioner_person_id) REFERENCES public.people(person_id);


--
-- Name: members members_created_by_facilitator_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.members
    ADD CONSTRAINT members_created_by_facilitator_id_fkey FOREIGN KEY (created_by_facilitator_id) REFERENCES public.members(member_id);


--
-- Name: members members_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.members
    ADD CONSTRAINT members_person_id_fkey FOREIGN KEY (person_id) REFERENCES public.people(person_id);


--
-- Name: organization_terminology organization_terminology_concept_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.organization_terminology
    ADD CONSTRAINT organization_terminology_concept_key_fkey FOREIGN KEY (concept_key) REFERENCES public.terminology_concepts(concept_key);


--
-- Name: party_contact_sources party_contact_sources_party_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_contact_sources
    ADD CONSTRAINT party_contact_sources_party_contact_id_fkey FOREIGN KEY (party_contact_id) REFERENCES public.party_contacts(party_contact_id);


--
-- Name: party_contacts party_contacts_organization_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_contacts
    ADD CONSTRAINT party_contacts_organization_id_fkey FOREIGN KEY (organization_id) REFERENCES public.organizations(organization_id);


--
-- Name: party_contacts party_contacts_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.party_contacts
    ADD CONSTRAINT party_contacts_person_id_fkey FOREIGN KEY (person_id) REFERENCES public.people(person_id);


--
-- Name: person_app_accounts person_app_accounts_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person_app_accounts
    ADD CONSTRAINT person_app_accounts_person_id_fkey FOREIGN KEY (person_id) REFERENCES public.people(person_id);


--
-- Name: person_identity_review person_identity_review_contributor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person_identity_review
    ADD CONSTRAINT person_identity_review_contributor_id_fkey FOREIGN KEY (contributor_id) REFERENCES public.contributors(contributor_id);


--
-- Name: person_identity_review person_identity_review_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person_identity_review
    ADD CONSTRAINT person_identity_review_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id);


--
-- Name: person_identity_review person_identity_review_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person_identity_review
    ADD CONSTRAINT person_identity_review_person_id_fkey FOREIGN KEY (person_id) REFERENCES public.people(person_id);


--
-- Name: person_roles person_roles_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.person_roles
    ADD CONSTRAINT person_roles_person_id_fkey FOREIGN KEY (person_id) REFERENCES public.people(person_id);


--
-- Name: practitioner_storage_location_access practitioner_storage_location_acces_practitioner_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.practitioner_storage_location_access
    ADD CONSTRAINT practitioner_storage_location_acces_practitioner_person_id_fkey FOREIGN KEY (practitioner_person_id) REFERENCES public.people(person_id);


--
-- Name: practitioner_storage_location_access practitioner_storage_location_access_assigned_by_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.practitioner_storage_location_access
    ADD CONSTRAINT practitioner_storage_location_access_assigned_by_person_id_fkey FOREIGN KEY (assigned_by_person_id) REFERENCES public.people(person_id);


--
-- Name: releases releases_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.releases
    ADD CONSTRAINT releases_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(event_id);


--
-- Name: releases releases_member_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.releases
    ADD CONSTRAINT releases_member_id_fkey FOREIGN KEY (member_id) REFERENCES public.members(member_id);


--
-- Name: releases releases_practitioner_person_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.releases
    ADD CONSTRAINT releases_practitioner_person_id_fkey FOREIGN KEY (practitioner_person_id) REFERENCES public.people(person_id);


--
-- Name: releases sacrament_releases_member_agreement_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.releases
    ADD CONSTRAINT sacrament_releases_member_agreement_id_fkey FOREIGN KEY (member_agreement_id) REFERENCES public.member_agreements(member_agreement_id);


--
-- Name: releases sacrament_releases_voided_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.releases
    ADD CONSTRAINT sacrament_releases_voided_by_fkey FOREIGN KEY (voided_by) REFERENCES public.members(member_id);


--
-- PostgreSQL database dump complete
--

\unrestrict NHLVQVgbba0D5IcC8UQcS0GHuAZy5P0xtUsr5yQME14holwVZ63lXkr4ez9d3Ys

-- ============================================================
-- Cash deposit management (canonical schema)
-- ============================================================

-- Canonical cash deposit management backend.
--
-- This migration implements the operational cash-deposit lifecycle only.
-- ERPNext / RootedOps synchronization belongs to Issue #18.
--
-- Deposit batches consume verified cash donations by donation_id. Donor identity
-- (individual contributor, organization, anonymous) remains owned by the
-- donation record and is intentionally not duplicated here.
--
-- Lifecycle:
--   draft -> confirmed
--   draft -> cancelled
--
-- Confirmed batches are immutable. Cancelled batches release their donation
-- items back to the cash-on-hand queue.


DO $$
BEGIN
  IF to_regclass('public.donations') IS NULL THEN
    RAISE EXCEPTION 'Issue #17 requires public.donations.';
  END IF;

  IF to_regclass('public.audit_log') IS NULL THEN
    RAISE EXCEPTION 'Issue #17 requires public.audit_log.';
  END IF;

  IF to_regprocedure('public.set_updated_at()') IS NULL THEN
    RAISE EXCEPTION 'Issue #17 requires public.set_updated_at().';
  END IF;
END
$$;

CREATE TABLE IF NOT EXISTS public.cash_deposit_batches (
  deposit_batch_id uuid PRIMARY KEY DEFAULT public.uuid_generate_v4(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  status text NOT NULL DEFAULT 'draft',

  deposit_date date,
  deposit_slip_number text,

  preparer_id uuid NOT NULL REFERENCES public.members(member_id),
  verifier_id uuid REFERENCES public.members(member_id),

  expected_amount_cents integer NOT NULL DEFAULT 0,
  actual_amount_cents integer,

  confirmed_at timestamptz,
  cancelled_at timestamptz,
  cancelled_by uuid REFERENCES public.members(member_id),

  notes text,

  CONSTRAINT cash_deposit_batches_status_check
    CHECK (status IN ('draft', 'confirmed', 'cancelled')),

  CONSTRAINT cash_deposit_batches_expected_amount_check
    CHECK (expected_amount_cents >= 0),

  CONSTRAINT cash_deposit_batches_actual_amount_check
    CHECK (actual_amount_cents IS NULL OR actual_amount_cents >= 0),

  CONSTRAINT cash_deposit_batches_confirmed_fields_check
    CHECK (
      (status = 'confirmed'
        AND deposit_date IS NOT NULL
        AND NULLIF(btrim(deposit_slip_number), '') IS NOT NULL
        AND verifier_id IS NOT NULL
        AND actual_amount_cents IS NOT NULL
        AND confirmed_at IS NOT NULL)
      OR
      (status <> 'confirmed')
    ),

  CONSTRAINT cash_deposit_batches_cancelled_fields_check
    CHECK (
      (status = 'cancelled'
        AND cancelled_at IS NOT NULL
        AND cancelled_by IS NOT NULL)
      OR
      (status <> 'cancelled')
    ),

  CONSTRAINT cash_deposit_batches_actual_equals_expected_check
    CHECK (
      status <> 'confirmed'
      OR actual_amount_cents = expected_amount_cents
    )
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_cash_deposit_batches_slip_number
  ON public.cash_deposit_batches (lower(btrim(deposit_slip_number)))
  WHERE deposit_slip_number IS NOT NULL
    AND NULLIF(btrim(deposit_slip_number), '') IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_cash_deposit_batches_status_date
  ON public.cash_deposit_batches (status, deposit_date DESC NULLS LAST, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_cash_deposit_batches_preparer
  ON public.cash_deposit_batches (preparer_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_cash_deposit_batches_verifier
  ON public.cash_deposit_batches (verifier_id, confirmed_at DESC);

CREATE TABLE IF NOT EXISTS public.cash_deposit_batch_items (
  deposit_batch_item_id uuid PRIMARY KEY DEFAULT public.uuid_generate_v4(),
  created_at timestamptz NOT NULL DEFAULT now(),

  deposit_batch_id uuid NOT NULL
    REFERENCES public.cash_deposit_batches(deposit_batch_id)
    ON DELETE RESTRICT,

  donation_id uuid NOT NULL
    REFERENCES public.donations(donation_id)
    ON DELETE RESTRICT,

  amount_cents integer NOT NULL,

  CONSTRAINT cash_deposit_batch_items_amount_check
    CHECK (amount_cents > 0)
);

-- A donation can be in at most one live deposit batch. Cancellation removes
-- its items, after which it may legitimately return to Cash on Hand.
CREATE UNIQUE INDEX IF NOT EXISTS uq_cash_deposit_batch_items_donation
  ON public.cash_deposit_batch_items (donation_id);

CREATE INDEX IF NOT EXISTS idx_cash_deposit_batch_items_batch
  ON public.cash_deposit_batch_items (deposit_batch_id, created_at);

CREATE INDEX IF NOT EXISTS idx_cash_deposit_batch_items_donation
  ON public.cash_deposit_batch_items (donation_id);

DROP TRIGGER IF EXISTS trg_cash_deposit_batches_updated_at
  ON public.cash_deposit_batches;
CREATE TRIGGER trg_cash_deposit_batches_updated_at
BEFORE UPDATE ON public.cash_deposit_batches
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

-- Confirmed composition remains immutable. Preserve the audited deposit-date
-- correction allowed before successful ERP synchronization; do not replace the
-- deployed correction guard with an earlier unconditional rejection.
CREATE OR REPLACE FUNCTION public.prevent_confirmed_cash_deposit_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $sg$
DECLARE
  v_sync_status text;
  v_actor_id uuid;
  v_reason text;
BEGIN
  IF OLD.status = 'confirmed' THEN
    IF TG_OP = 'UPDATE'
       AND NEW.deposit_date IS DISTINCT FROM OLD.deposit_date
       AND (
         to_jsonb(NEW) - 'deposit_date' - 'updated_at'
       ) = (
         to_jsonb(OLD) - 'deposit_date' - 'updated_at'
       )
    THEN
      BEGIN
        v_actor_id := NULLIF(
          current_setting(
            'signaturegate.cash_deposit_correction_actor',
            true
          ),
          ''
        )::uuid;
      EXCEPTION
        WHEN invalid_text_representation THEN
          v_actor_id := NULL;
      END;

      v_reason := NULLIF(
        btrim(
          current_setting(
            'signaturegate.cash_deposit_correction_reason',
            true
          )
        ),
        ''
      );

      IF v_actor_id IS NOT NULL AND v_reason IS NOT NULL THEN
        PERFORM public.assert_cash_deposit_verifier(v_actor_id);

        SELECT status
        INTO v_sync_status
        FROM public.cash_deposit_erp_sync
        WHERE deposit_batch_id = OLD.deposit_batch_id;

        IF v_sync_status IS NULL
           OR v_sync_status IN ('pending', 'failed')
        THEN
          RETURN NEW;
        END IF;
      END IF;
    END IF;

    RAISE EXCEPTION
      'Confirmed cash deposit batch % is immutable.',
      OLD.deposit_batch_id;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;

  RETURN NEW;
END;
$sg$;

DROP TRIGGER IF EXISTS trg_cash_deposit_batches_immutable
  ON public.cash_deposit_batches;
CREATE TRIGGER trg_cash_deposit_batches_immutable
BEFORE UPDATE OR DELETE ON public.cash_deposit_batches
FOR EACH ROW
EXECUTE FUNCTION public.prevent_confirmed_cash_deposit_mutation();

CREATE OR REPLACE FUNCTION public.prevent_confirmed_cash_deposit_item_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch_status text;
BEGIN
  SELECT status
  INTO v_batch_status
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id =
    CASE WHEN TG_OP = 'DELETE'
      THEN OLD.deposit_batch_id
      ELSE NEW.deposit_batch_id
    END;

  IF v_batch_status = 'confirmed' THEN
    RAISE EXCEPTION
      'Items in confirmed cash deposit batch % are immutable.',
      CASE WHEN TG_OP = 'DELETE'
        THEN OLD.deposit_batch_id
        ELSE NEW.deposit_batch_id
      END;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_cash_deposit_items_immutable
  ON public.cash_deposit_batch_items;
CREATE TRIGGER trg_cash_deposit_items_immutable
BEFORE UPDATE OR DELETE ON public.cash_deposit_batch_items
FOR EACH ROW
EXECUTE FUNCTION public.prevent_confirmed_cash_deposit_item_mutation();

CREATE OR REPLACE FUNCTION public.cash_deposit_actor_email(p_member_id uuid)
RETURNS text
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(NULLIF(lower(btrim(m.email)), ''), p_member_id::text)
  FROM public.members m
  WHERE m.member_id = p_member_id;
$$;

CREATE OR REPLACE FUNCTION public.assert_cash_deposit_preparer(p_member_id uuid)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_member_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.members m
    WHERE m.member_id = p_member_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
  ) THEN
    RAISE EXCEPTION 'An active facilitator is required as cash-deposit preparer.';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.assert_cash_deposit_verifier(p_member_id uuid)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_member_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.members m
    WHERE m.member_id = p_member_id
      AND m.status = 'active'
      AND m.is_facilitator IS TRUE
      AND m.is_donations_reviewer IS TRUE
  ) THEN
    RAISE EXCEPTION
      'An active donations reviewer is required as cash-deposit verifier.';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_cash_deposit_batch(
  p_preparer_id uuid,
  p_deposit_date date DEFAULT CURRENT_DATE,
  p_deposit_slip_number text DEFAULT NULL,
  p_notes text DEFAULT NULL
)
RETURNS public.cash_deposit_batches
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
BEGIN
  PERFORM public.assert_cash_deposit_preparer(p_preparer_id);

  INSERT INTO public.cash_deposit_batches (
    preparer_id,
    deposit_date,
    deposit_slip_number,
    notes
  )
  VALUES (
    p_preparer_id,
    p_deposit_date,
    NULLIF(btrim(p_deposit_slip_number), ''),
    NULLIF(btrim(p_notes), '')
  )
  RETURNING * INTO v_batch;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_preparer_id),
    'cash_deposit_batch.created',
    'cash_deposit_batch',
    v_batch.deposit_batch_id::text,
    jsonb_build_object(
      'preparer_id', p_preparer_id,
      'deposit_date', v_batch.deposit_date,
      'deposit_slip_number', v_batch.deposit_slip_number
    )
  );

  RETURN v_batch;
END;
$$;

CREATE OR REPLACE FUNCTION public.add_cash_deposit_item(
  p_deposit_batch_id uuid,
  p_donation_id uuid,
  p_actor_id uuid
)
RETURNS public.cash_deposit_batch_items
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_donation public.donations%ROWTYPE;
  v_item public.cash_deposit_batch_items%ROWTYPE;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not draft.',
      p_deposit_batch_id, v_batch.status;
  END IF;

  IF p_actor_id IS NULL OR p_actor_id <> v_batch.preparer_id THEN
    RAISE EXCEPTION
      'Only the deposit preparer may modify a draft cash deposit batch.';
  END IF;

  PERFORM public.assert_cash_deposit_preparer(p_actor_id);

  SELECT *
  INTO v_donation
  FROM public.donations
  WHERE donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % was not found.', p_donation_id;
  END IF;

  IF v_donation.provider <> 'cash' THEN
    RAISE EXCEPTION
      'Donation % is not a cash donation.',
      p_donation_id;
  END IF;

  IF v_donation.status <> 'verified' THEN
    RAISE EXCEPTION
      'Donation % is %, not verified.',
      p_donation_id, v_donation.status;
  END IF;

  IF v_donation.donor_kind NOT IN ('identified', 'anonymous') THEN
    RAISE EXCEPTION
      'Donation % has donor identity %, which is not deposit eligible.',
      p_donation_id, v_donation.donor_kind;
  END IF;

  IF v_donation.amount_cents IS NULL OR v_donation.amount_cents <= 0 THEN
    RAISE EXCEPTION
      'Donation % does not have a positive amount.',
      p_donation_id;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.cash_deposit_batch_items i
    JOIN public.cash_deposit_batches b
      ON b.deposit_batch_id = i.deposit_batch_id
    WHERE i.donation_id = p_donation_id
      AND b.status <> 'cancelled'
  ) THEN
    RAISE EXCEPTION
      'Donation % is already assigned to a non-cancelled deposit batch.',
      p_donation_id;
  END IF;

  INSERT INTO public.cash_deposit_batch_items (
    deposit_batch_id,
    donation_id,
    amount_cents
  )
  VALUES (
    p_deposit_batch_id,
    p_donation_id,
    v_donation.amount_cents
  )
  RETURNING * INTO v_item;

  UPDATE public.cash_deposit_batches b
  SET expected_amount_cents = (
    SELECT COALESCE(sum(i.amount_cents), 0)
    FROM public.cash_deposit_batch_items i
    WHERE i.deposit_batch_id = b.deposit_batch_id
  )
  WHERE b.deposit_batch_id = p_deposit_batch_id;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.item_added',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'donation_id', p_donation_id,
      'deposit_batch_item_id', v_item.deposit_batch_item_id,
      'amount_cents', v_item.amount_cents
    )
  );

  RETURN v_item;
END;
$$;

CREATE OR REPLACE FUNCTION public.remove_cash_deposit_item(
  p_deposit_batch_id uuid,
  p_donation_id uuid,
  p_actor_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_amount_cents integer;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not draft.',
      p_deposit_batch_id, v_batch.status;
  END IF;

  IF p_actor_id IS NULL OR p_actor_id <> v_batch.preparer_id THEN
    RAISE EXCEPTION
      'Only the deposit preparer may modify a draft cash deposit batch.';
  END IF;

  SELECT amount_cents
  INTO v_amount_cents
  FROM public.cash_deposit_batch_items
  WHERE deposit_batch_id = p_deposit_batch_id
    AND donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION
      'Donation % is not in cash deposit batch %.',
      p_donation_id, p_deposit_batch_id;
  END IF;

  DELETE FROM public.cash_deposit_batch_items
  WHERE deposit_batch_id = p_deposit_batch_id
    AND donation_id = p_donation_id;

  UPDATE public.cash_deposit_batches b
  SET expected_amount_cents = (
    SELECT COALESCE(sum(i.amount_cents), 0)
    FROM public.cash_deposit_batch_items i
    WHERE i.deposit_batch_id = b.deposit_batch_id
  )
  WHERE b.deposit_batch_id = p_deposit_batch_id;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.item_removed',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'donation_id', p_donation_id,
      'amount_cents', v_amount_cents
    )
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_cash_deposit_batch(
  p_deposit_batch_id uuid,
  p_actor_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS public.cash_deposit_batches
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_donation_ids jsonb;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Only draft cash deposit batches may be cancelled.';
  END IF;

  IF p_actor_id IS NULL OR p_actor_id <> v_batch.preparer_id THEN
    RAISE EXCEPTION
      'Only the deposit preparer may cancel a draft cash deposit batch.';
  END IF;

  SELECT COALESCE(
    jsonb_agg(i.donation_id ORDER BY i.donation_id),
    '[]'::jsonb
  )
  INTO v_donation_ids
  FROM public.cash_deposit_batch_items i
  WHERE i.deposit_batch_id = p_deposit_batch_id;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.cancelled',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'donation_ids_released', v_donation_ids,
      'reason', NULLIF(btrim(p_reason), '')
    )
  );

  DELETE FROM public.cash_deposit_batch_items
  WHERE deposit_batch_id = p_deposit_batch_id;

  UPDATE public.cash_deposit_batches
  SET
    status = 'cancelled',
    cancelled_at = now(),
    cancelled_by = p_actor_id,
    expected_amount_cents = 0
  WHERE deposit_batch_id = p_deposit_batch_id
  RETURNING * INTO v_batch;

  RETURN v_batch;
END;
$$;

CREATE OR REPLACE FUNCTION public.confirm_cash_deposit_batch(
  p_deposit_batch_id uuid,
  p_verifier_id uuid,
  p_actual_amount_cents integer,
  p_deposit_date date DEFAULT NULL,
  p_deposit_slip_number text DEFAULT NULL,
  p_notes text DEFAULT NULL
)
RETURNS public.cash_deposit_batches
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_expected_amount integer;
  v_item_count integer;
  v_invalid_count integer;
BEGIN
  PERFORM public.assert_cash_deposit_verifier(p_verifier_id);

  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not draft.',
      p_deposit_batch_id, v_batch.status;
  END IF;

  SELECT
    count(*),
    COALESCE(sum(i.amount_cents), 0)
  INTO v_item_count, v_expected_amount
  FROM public.cash_deposit_batch_items i
  WHERE i.deposit_batch_id = p_deposit_batch_id;

  IF v_item_count = 0 THEN
    RAISE EXCEPTION 'A cash deposit batch must contain at least one donation.';
  END IF;

  SELECT count(*)
  INTO v_invalid_count
  FROM public.cash_deposit_batch_items i
  JOIN public.donations d ON d.donation_id = i.donation_id
  WHERE i.deposit_batch_id = p_deposit_batch_id
    AND (
      d.provider <> 'cash'
      OR d.status <> 'verified'
      OR d.donor_kind NOT IN ('identified', 'anonymous')
      OR d.amount_cents IS NULL
      OR d.amount_cents <= 0
      OR d.amount_cents <> i.amount_cents
    );

  IF v_invalid_count > 0 THEN
    RAISE EXCEPTION
      'Cash deposit batch % contains % donation(s) that are no longer deposit eligible or whose amount changed.',
      p_deposit_batch_id, v_invalid_count;
  END IF;

  IF p_actual_amount_cents IS NULL OR p_actual_amount_cents <= 0 THEN
    RAISE EXCEPTION 'Actual deposited amount must be positive.';
  END IF;

  IF p_actual_amount_cents <> v_expected_amount THEN
    RAISE EXCEPTION
      'Actual deposited amount % does not equal expected deposit amount %.',
      p_actual_amount_cents, v_expected_amount;
  END IF;

  IF NULLIF(btrim(COALESCE(p_deposit_slip_number, v_batch.deposit_slip_number)), '') IS NULL THEN
    RAISE EXCEPTION 'A deposit slip number is required to confirm a cash deposit.';
  END IF;

  UPDATE public.cash_deposit_batches
  SET
    status = 'confirmed',
    deposit_date = COALESCE(p_deposit_date, deposit_date, CURRENT_DATE),
    deposit_slip_number = NULLIF(
      btrim(COALESCE(p_deposit_slip_number, deposit_slip_number)), ''
    ),
    verifier_id = p_verifier_id,
    expected_amount_cents = v_expected_amount,
    actual_amount_cents = p_actual_amount_cents,
    confirmed_at = now(),
    notes = COALESCE(NULLIF(btrim(p_notes), ''), notes)
  WHERE deposit_batch_id = p_deposit_batch_id
  RETURNING * INTO v_batch;

  INSERT INTO public.audit_log (
    actor, action, entity_type, entity_id, details
  )
  VALUES (
    public.cash_deposit_actor_email(p_verifier_id),
    'cash_deposit_batch.confirmed',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'preparer_id', v_batch.preparer_id,
      'verifier_id', p_verifier_id,
      'deposit_date', v_batch.deposit_date,
      'deposit_slip_number', v_batch.deposit_slip_number,
      'item_count', v_item_count,
      'expected_amount_cents', v_expected_amount,
      'actual_amount_cents', p_actual_amount_cents,
      'donation_ids', (
        SELECT COALESCE(
          jsonb_agg(i.donation_id ORDER BY i.donation_id),
          '[]'::jsonb
        )
        FROM public.cash_deposit_batch_items i
        WHERE i.deposit_batch_id = p_deposit_batch_id
      )
    )
  );

  RETURN v_batch;
END;
$$;

-- Cash donation reconciliation exceptions

CREATE TABLE IF NOT EXISTS public.cash_deposit_donation_exclusions (
  exclusion_id uuid PRIMARY KEY DEFAULT public.uuid_generate_v4(),
  donation_id uuid NOT NULL
    REFERENCES public.donations(donation_id)
    ON DELETE RESTRICT,
  excluded_at timestamptz NOT NULL DEFAULT now(),
  excluded_by uuid NOT NULL REFERENCES public.members(member_id),
  reason text NOT NULL,
  notes text,
  CONSTRAINT cash_deposit_donation_exclusions_reason_check
    CHECK (NULLIF(btrim(reason), '') IS NOT NULL)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_cash_deposit_donation_exclusions_active
  ON public.cash_deposit_donation_exclusions (donation_id);

CREATE INDEX IF NOT EXISTS idx_cash_deposit_donation_exclusions_excluded_at
  ON public.cash_deposit_donation_exclusions (excluded_at DESC);

CREATE OR REPLACE FUNCTION public.exclude_cash_donation_from_deposit(
  p_donation_id uuid,
  p_actor_id uuid,
  p_reason text,
  p_notes text DEFAULT NULL
)
RETURNS public.cash_deposit_donation_exclusions
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $exclude_cash_donation$
DECLARE
  v_exclusion public.cash_deposit_donation_exclusions%ROWTYPE;
  v_provider text;
  v_status text;
  v_donor_kind text;
  v_amount_cents integer;
BEGIN
  PERFORM public.assert_cash_deposit_verifier(p_actor_id);

  SELECT provider, status, donor_kind, amount_cents
  INTO v_provider, v_status, v_donor_kind, v_amount_cents
  FROM public.donations
  WHERE donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % was not found.', p_donation_id;
  END IF;

  IF v_provider <> 'cash'
     OR v_status <> 'verified'
     OR v_donor_kind NOT IN ('identified', 'anonymous')
     OR v_amount_cents IS NULL
     OR v_amount_cents <= 0
  THEN
    RAISE EXCEPTION
      'Donation % is not a verified, positive cash donation eligible for reconciliation disposition.',
      p_donation_id;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.cash_deposit_batch_items i
    WHERE i.donation_id = p_donation_id AND i.removed_at IS NULL
  ) THEN
    RAISE EXCEPTION
      'Donation % is already assigned to an active deposit batch.', p_donation_id;
  END IF;

  IF NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION
      'A reason is required when excluding a cash donation from deposit reconciliation.';
  END IF;

  INSERT INTO public.cash_deposit_donation_exclusions (
    donation_id, excluded_by, reason, notes
  )
  VALUES (
    p_donation_id, p_actor_id, btrim(p_reason), NULLIF(btrim(p_notes), '')
  )
  RETURNING * INTO v_exclusion;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_donation.deposit_reconciliation_excluded',
    'donation',
    p_donation_id::text,
    jsonb_build_object(
      'exclusion_id', v_exclusion.exclusion_id,
      'reason', v_exclusion.reason,
      'notes', v_exclusion.notes
    )
  );

  RETURN v_exclusion;
END;
$exclude_cash_donation$;

-- Restore an excluded cash donation to Cash on Hand.
-- The original exclusion record is removed only after the donation is
-- validated and any active deposit-batch assignment is ruled out.

CREATE OR REPLACE FUNCTION public.revive_cash_donation_from_deposit(
  p_donation_id uuid,
  p_actor_id uuid,
  p_reason text,
  p_notes text DEFAULT NULL
)
RETURNS public.cash_deposit_donation_exclusions
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $revive_cash_donation$
DECLARE
  v_exclusion public.cash_deposit_donation_exclusions%ROWTYPE;
  v_provider text;
  v_status text;
  v_donor_kind text;
  v_amount_cents integer;
BEGIN
  PERFORM public.application_require_permission(
    public.application_actor_email(p_actor_id), 'cash_deposits');
  PERFORM public.assert_cash_deposit_verifier(p_actor_id);

  IF NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'A reason is required when reviving a cash donation for deposit reconciliation.';
  END IF;

  SELECT provider, status, donor_kind, amount_cents
  INTO v_provider, v_status, v_donor_kind, v_amount_cents
  FROM public.donations
  WHERE donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % was not found.', p_donation_id;
  END IF;

  IF v_provider IS DISTINCT FROM 'cash'
     OR v_status IS DISTINCT FROM 'verified'
     OR v_donor_kind IS NULL
     OR v_donor_kind NOT IN ('identified', 'anonymous')
     OR v_amount_cents IS NULL
     OR v_amount_cents <= 0
  THEN
    RAISE EXCEPTION
      'Donation % is not a verified, positive cash donation eligible for reconciliation disposition.',
      p_donation_id;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.cash_deposit_batch_items i
    WHERE i.donation_id = p_donation_id AND i.removed_at IS NULL
  ) THEN
    RAISE EXCEPTION
      'Donation % is already assigned to an active deposit batch.', p_donation_id;
  END IF;

  DELETE FROM public.cash_deposit_donation_exclusions
  WHERE donation_id = p_donation_id
  RETURNING * INTO v_exclusion;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % is not currently excluded from deposit reconciliation.', p_donation_id;
  END IF;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_donation.deposit_reconciliation_revived',
    'donation',
    p_donation_id::text,
    jsonb_build_object(
      'exclusion_id', v_exclusion.exclusion_id,
      'excluded_at', v_exclusion.excluded_at,
      'excluded_by', v_exclusion.excluded_by,
      'reason', v_exclusion.reason,
      'notes', v_exclusion.notes,
      'revival_reason', btrim(p_reason),
      'revival_notes', NULLIF(btrim(p_notes), '')
    )
  );

  RETURN v_exclusion;
END;
$revive_cash_donation$;

-- Retain the old signature so callers get an actionable, fail-closed error.
-- No implicit/default revival reason is assigned to historical callers.
CREATE OR REPLACE FUNCTION public.revive_cash_donation_from_deposit(
  p_donation_id uuid, p_actor_id uuid
)
RETURNS public.cash_deposit_donation_exclusions
LANGUAGE plpgsql VOLATILE SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
BEGIN
  PERFORM public.application_require_permission(
    public.application_actor_email(p_actor_id), 'cash_deposits');
  RAISE EXCEPTION 'A reason is required when reviving a cash donation for deposit reconciliation.';
END;
$$;

COMMENT ON FUNCTION public.revive_cash_donation_from_deposit(uuid,uuid,text,text) IS
  'Donations Reviewer-only revival with required reason; original exclusion and new revival rationale are audited atomically.';


CREATE OR REPLACE FUNCTION public.prevent_excluded_cash_deposit_item()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $prevent_excluded_cash_deposit_item$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.cash_deposit_donation_exclusions e
    WHERE e.donation_id = NEW.donation_id
  ) THEN
    RAISE EXCEPTION
      'Donation % is excluded from cash-deposit reconciliation.',
      NEW.donation_id;
  END IF;

  RETURN NEW;
END;
$prevent_excluded_cash_deposit_item$;

DROP TRIGGER IF EXISTS trg_cash_deposit_items_exclusion_guard
  ON public.cash_deposit_batch_items;

CREATE TRIGGER trg_cash_deposit_items_exclusion_guard
BEFORE INSERT ON public.cash_deposit_batch_items
FOR EACH ROW
EXECUTE FUNCTION public.prevent_excluded_cash_deposit_item();

CREATE OR REPLACE FUNCTION public.cash_on_hand_donations()
RETURNS TABLE (
  donation_id uuid,
  donated_at timestamptz,
  amount_cents integer,
  currency text,
  donor_kind text,
  member_id uuid,
  contributor_id uuid,
  notes text
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
  SELECT
    d.donation_id,
    d.donated_at,
    d.amount_cents,
    d.currency,
    d.donor_kind,
    d.member_id,
    d.contributor_id,
    d.notes
  FROM public.donations d
  WHERE d.provider = 'cash'
    AND d.status = 'verified'
    AND d.donor_kind IN ('identified', 'anonymous')
    AND d.amount_cents IS NOT NULL
    AND d.amount_cents > 0
    AND NOT EXISTS (
      SELECT 1
      FROM public.cash_deposit_batch_items i
      JOIN public.cash_deposit_batches b
        ON b.deposit_batch_id = i.deposit_batch_id
      WHERE i.donation_id = d.donation_id
        AND b.status <> 'cancelled'
    )
  ORDER BY d.donated_at NULLS LAST, d.created_at, d.donation_id;
$$;

CREATE OR REPLACE FUNCTION public.cash_on_hand_total_cents()
RETURNS bigint
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(sum(amount_cents), 0)::bigint
  FROM public.cash_on_hand_donations();
$$;

COMMENT ON TABLE public.cash_deposit_batches IS
  'Operational physical cash-deposit batches. Confirmed batches are immutable; ERPNext synchronization is Issue #18.';

COMMENT ON TABLE public.cash_deposit_batch_items IS
  'Verified cash donations included in a deposit batch. Each donation may belong to at most one non-cancelled batch.';

COMMENT ON FUNCTION public.cash_on_hand_donations() IS
  'Returns verified cash donations that have not been assigned to a confirmed or active draft deposit batch.';

COMMENT ON FUNCTION public.cash_on_hand_total_cents() IS
  'Returns the total verified cash currently held outside confirmed or active draft deposit batches.';


-- Deployment verification: these invariants must return zero rows.
SELECT donation_id
FROM public.donations d
WHERE d.provider = 'cash'
  AND d.status = 'verified'
  AND d.donor_kind IN ('identified', 'anonymous')
  AND d.amount_cents > 0
  AND EXISTS (
    SELECT 1
    FROM public.cash_deposit_batch_items i
    JOIN public.cash_deposit_batches b
      ON b.deposit_batch_id = i.deposit_batch_id
    WHERE i.donation_id = d.donation_id
      AND b.status <> 'cancelled'
  )
GROUP BY donation_id
HAVING count(*) > 1;
-- Cash deposit lifecycle refinement

-- Cash deposit batch lifecycle refinement.
--
-- Extends the operational cash-deposit workflow with:
--   draft -> prepared -> confirmed
--   draft/prepared -> cancelled
--
-- Removed batch items remain as audit history. Active membership in a batch is
-- represented by removed_at IS NULL. ERPNext synchronization remains outside
-- this migration.


ALTER TABLE public.cash_deposit_batches
  ADD COLUMN IF NOT EXISTS destination_bank_account text,
  ADD COLUMN IF NOT EXISTS prepared_at timestamptz,
  ADD COLUMN IF NOT EXISTS prepared_by uuid REFERENCES public.members(member_id);

ALTER TABLE public.cash_deposit_batch_items
  ADD COLUMN IF NOT EXISTS removed_at timestamptz,
  ADD COLUMN IF NOT EXISTS removed_by uuid REFERENCES public.members(member_id),
  ADD COLUMN IF NOT EXISTS removal_reason text;

ALTER TABLE public.cash_deposit_batches
  DROP CONSTRAINT IF EXISTS cash_deposit_batches_status_check;

ALTER TABLE public.cash_deposit_batches
  ADD CONSTRAINT cash_deposit_batches_status_check
  CHECK (status IN ('draft', 'prepared', 'confirmed', 'cancelled'));

ALTER TABLE public.cash_deposit_batches
  DROP CONSTRAINT IF EXISTS cash_deposit_batches_confirmed_fields_check;

ALTER TABLE public.cash_deposit_batches
  ADD CONSTRAINT cash_deposit_batches_confirmed_fields_check
  CHECK (
    (status = 'confirmed'
      AND deposit_date IS NOT NULL
      AND NULLIF(btrim(deposit_slip_number), '') IS NOT NULL
      AND NULLIF(btrim(destination_bank_account), '') IS NOT NULL
      AND prepared_by IS NOT NULL
      AND prepared_at IS NOT NULL
      AND verifier_id IS NOT NULL
      AND actual_amount_cents IS NOT NULL
      AND confirmed_at IS NOT NULL)
    OR
    (status <> 'confirmed')
  );

ALTER TABLE public.cash_deposit_batches
  DROP CONSTRAINT IF EXISTS cash_deposit_batches_prepared_fields_check;

ALTER TABLE public.cash_deposit_batches
  ADD CONSTRAINT cash_deposit_batches_prepared_fields_check
  CHECK (
    status NOT IN ('prepared', 'confirmed')
    OR (
      deposit_date IS NOT NULL
      AND NULLIF(btrim(deposit_slip_number), '') IS NOT NULL
      AND NULLIF(btrim(destination_bank_account), '') IS NOT NULL
      AND prepared_by IS NOT NULL
      AND prepared_at IS NOT NULL
    )
  );

DROP INDEX IF EXISTS public.uq_cash_deposit_batch_items_donation;

CREATE UNIQUE INDEX uq_cash_deposit_batch_items_donation
  ON public.cash_deposit_batch_items (donation_id)
  WHERE removed_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_cash_deposit_batch_items_active
  ON public.cash_deposit_batch_items (deposit_batch_id, created_at)
  WHERE removed_at IS NULL;

CREATE OR REPLACE FUNCTION public.prevent_confirmed_cash_deposit_item_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch_status text;
  v_batch_id uuid;
BEGIN
  v_batch_id := CASE
    WHEN TG_OP = 'DELETE' THEN OLD.deposit_batch_id
    ELSE NEW.deposit_batch_id
  END;

  SELECT status
  INTO v_batch_status
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = v_batch_id;

  IF v_batch_status = 'confirmed' THEN
    RAISE EXCEPTION
      'Items in confirmed cash deposit batch % are immutable.',
      v_batch_id;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.add_cash_deposit_item(
  p_deposit_batch_id uuid,
  p_donation_id uuid,
  p_actor_id uuid
)
RETURNS public.cash_deposit_batch_items
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_donation public.donations%ROWTYPE;
  v_item public.cash_deposit_batch_items%ROWTYPE;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not draft.', p_deposit_batch_id, v_batch.status;
  END IF;

  IF p_actor_id IS NULL OR p_actor_id <> v_batch.preparer_id THEN
    RAISE EXCEPTION
      'Only the deposit preparer may modify a draft cash deposit batch.';
  END IF;

  PERFORM public.assert_cash_deposit_preparer(p_actor_id);

  SELECT *
  INTO v_donation
  FROM public.donations
  WHERE donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % was not found.', p_donation_id;
  END IF;

  IF v_donation.provider <> 'cash'
     OR v_donation.status <> 'verified'
     OR v_donation.donor_kind NOT IN ('identified', 'anonymous')
     OR v_donation.amount_cents IS NULL
     OR v_donation.amount_cents <= 0
  THEN
    RAISE EXCEPTION
      'Donation % is not currently eligible for a cash deposit batch.',
      p_donation_id;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.cash_deposit_batch_items i
    WHERE i.donation_id = p_donation_id
      AND i.removed_at IS NULL
  ) THEN
    RAISE EXCEPTION
      'Donation % is already assigned to an active deposit batch.',
      p_donation_id;
  END IF;

  INSERT INTO public.cash_deposit_batch_items (
    deposit_batch_id,
    donation_id,
    amount_cents
  )
  VALUES (
    p_deposit_batch_id,
    p_donation_id,
    v_donation.amount_cents
  )
  RETURNING * INTO v_item;

  UPDATE public.cash_deposit_batches b
  SET expected_amount_cents = (
    SELECT COALESCE(sum(i.amount_cents), 0)
    FROM public.cash_deposit_batch_items i
    WHERE i.deposit_batch_id = b.deposit_batch_id
      AND i.removed_at IS NULL
  )
  WHERE b.deposit_batch_id = p_deposit_batch_id;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.item_added',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'donation_id', p_donation_id,
      'deposit_batch_item_id', v_item.deposit_batch_item_id,
      'amount_cents', v_item.amount_cents
    )
  );

  RETURN v_item;
END;
$$;

DROP FUNCTION IF EXISTS public.remove_cash_deposit_item(uuid, uuid, uuid);

CREATE OR REPLACE FUNCTION public.remove_cash_deposit_item(
  p_deposit_batch_id uuid,
  p_donation_id uuid,
  p_actor_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_item public.cash_deposit_batch_items%ROWTYPE;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not draft.', p_deposit_batch_id, v_batch.status;
  END IF;

  IF p_actor_id IS NULL OR p_actor_id <> v_batch.preparer_id THEN
    RAISE EXCEPTION
      'Only the deposit preparer may modify a draft cash deposit batch.';
  END IF;

  SELECT *
  INTO v_item
  FROM public.cash_deposit_batch_items
  WHERE deposit_batch_id = p_deposit_batch_id
    AND donation_id = p_donation_id
    AND removed_at IS NULL
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION
      'Donation % is not an active item in cash deposit batch %.',
      p_donation_id, p_deposit_batch_id;
  END IF;

  UPDATE public.cash_deposit_batch_items
  SET
    removed_at = now(),
    removed_by = p_actor_id,
    removal_reason = NULLIF(btrim(p_reason), '')
  WHERE deposit_batch_item_id = v_item.deposit_batch_item_id;

  UPDATE public.cash_deposit_batches b
  SET expected_amount_cents = (
    SELECT COALESCE(sum(i.amount_cents), 0)
    FROM public.cash_deposit_batch_items i
    WHERE i.deposit_batch_id = b.deposit_batch_id
      AND i.removed_at IS NULL
  )
  WHERE b.deposit_batch_id = p_deposit_batch_id;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.item_removed',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'donation_id', p_donation_id,
      'deposit_batch_item_id', v_item.deposit_batch_item_id,
      'amount_cents', v_item.amount_cents,
      'reason', NULLIF(btrim(p_reason), '')
    )
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.prepare_cash_deposit_batch(
  p_deposit_batch_id uuid,
  p_actor_id uuid,
  p_deposit_date date DEFAULT NULL,
  p_deposit_slip_number text DEFAULT NULL,
  p_destination_bank_account text DEFAULT NULL,
  p_notes text DEFAULT NULL
)
RETURNS public.cash_deposit_batches
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_expected_amount integer;
  v_item_count integer;
  v_invalid_count integer;
BEGIN
  PERFORM public.assert_cash_deposit_preparer(p_actor_id);

  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'draft' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not draft.', p_deposit_batch_id, v_batch.status;
  END IF;

  IF v_batch.preparer_id <> p_actor_id THEN
    RAISE EXCEPTION
      'Only the deposit preparer may prepare a cash deposit batch.';
  END IF;

  SELECT count(*), COALESCE(sum(i.amount_cents), 0)
  INTO v_item_count, v_expected_amount
  FROM public.cash_deposit_batch_items i
  WHERE i.deposit_batch_id = p_deposit_batch_id
    AND i.removed_at IS NULL;

  IF v_item_count = 0 THEN
    RAISE EXCEPTION 'A cash deposit batch must contain at least one active donation.';
  END IF;

  SELECT count(*)
  INTO v_invalid_count
  FROM public.cash_deposit_batch_items i
  JOIN public.donations d ON d.donation_id = i.donation_id
  WHERE i.deposit_batch_id = p_deposit_batch_id
    AND i.removed_at IS NULL
    AND (
      d.provider <> 'cash'
      OR d.status <> 'verified'
      OR d.donor_kind NOT IN ('identified', 'anonymous')
      OR d.amount_cents IS NULL
      OR d.amount_cents <= 0
      OR d.amount_cents <> i.amount_cents
    );

  IF v_invalid_count > 0 THEN
    RAISE EXCEPTION
      'Cash deposit batch % contains % donation(s) that are no longer deposit eligible or whose amount changed.',
      p_deposit_batch_id, v_invalid_count;
  END IF;

  IF NULLIF(btrim(COALESCE(p_deposit_slip_number, v_batch.deposit_slip_number)), '') IS NULL THEN
    RAISE EXCEPTION 'A deposit slip number is required to prepare a cash deposit.';
  END IF;

  IF NULLIF(btrim(COALESCE(p_destination_bank_account, v_batch.destination_bank_account)), '') IS NULL THEN
    RAISE EXCEPTION 'A destination bank account is required to prepare a cash deposit.';
  END IF;

  UPDATE public.cash_deposit_batches
  SET
    status = 'prepared',
    deposit_date = COALESCE(p_deposit_date, deposit_date, CURRENT_DATE),
    deposit_slip_number = NULLIF(
      btrim(COALESCE(p_deposit_slip_number, deposit_slip_number)), ''
    ),
    destination_bank_account = NULLIF(
      btrim(COALESCE(p_destination_bank_account, destination_bank_account)), ''
    ),
    prepared_by = p_actor_id,
    prepared_at = now(),
    expected_amount_cents = v_expected_amount,
    notes = COALESCE(NULLIF(btrim(p_notes), ''), notes)
  WHERE deposit_batch_id = p_deposit_batch_id
  RETURNING * INTO v_batch;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.prepared',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'preparer_id', p_actor_id,
      'prepared_at', v_batch.prepared_at,
      'deposit_date', v_batch.deposit_date,
      'deposit_slip_number', v_batch.deposit_slip_number,
      'destination_bank_account', v_batch.destination_bank_account,
      'item_count', v_item_count,
      'expected_amount_cents', v_expected_amount
    )
  );

  RETURN v_batch;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_cash_deposit_batch(
  p_deposit_batch_id uuid,
  p_actor_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS public.cash_deposit_batches
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_item_ids jsonb;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status NOT IN ('draft', 'prepared') THEN
    RAISE EXCEPTION
      'Only draft or prepared cash deposit batches may be cancelled.';
  END IF;

  IF p_actor_id IS NULL
     OR (p_actor_id <> v_batch.preparer_id AND p_actor_id <> v_batch.prepared_by)
  THEN
    RAISE EXCEPTION
      'Only the cash deposit preparer may cancel this batch.';
  END IF;

  SELECT COALESCE(
    jsonb_agg(jsonb_build_object(
      'deposit_batch_item_id', i.deposit_batch_item_id,
      'donation_id', i.donation_id,
      'amount_cents', i.amount_cents
    ) ORDER BY i.donation_id),
    '[]'::jsonb
  )
  INTO v_item_ids
  FROM public.cash_deposit_batch_items i
  WHERE i.deposit_batch_id = p_deposit_batch_id
    AND i.removed_at IS NULL;

  UPDATE public.cash_deposit_batch_items
  SET
    removed_at = now(),
    removed_by = p_actor_id,
    removal_reason = COALESCE(
      NULLIF(btrim(p_reason), ''),
      'Deposit batch cancelled'
    )
  WHERE deposit_batch_id = p_deposit_batch_id
    AND removed_at IS NULL;

  UPDATE public.cash_deposit_batches
  SET
    status = 'cancelled',
    cancelled_at = now(),
    cancelled_by = p_actor_id,
    expected_amount_cents = 0
  WHERE deposit_batch_id = p_deposit_batch_id
  RETURNING * INTO v_batch;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.cancelled',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'items_released', v_item_ids,
      'reason', NULLIF(btrim(p_reason), '')
    )
  );

  RETURN v_batch;
END;
$$;

CREATE OR REPLACE FUNCTION public.confirm_cash_deposit_batch(
  p_deposit_batch_id uuid,
  p_verifier_id uuid,
  p_actual_amount_cents integer,
  p_deposit_date date DEFAULT NULL,
  p_deposit_slip_number text DEFAULT NULL,
  p_notes text DEFAULT NULL
)
RETURNS public.cash_deposit_batches
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_expected_amount integer;
  v_item_count integer;
  v_invalid_count integer;
BEGIN
  PERFORM public.assert_cash_deposit_verifier(p_verifier_id);

  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'prepared' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not prepared.',
      p_deposit_batch_id, v_batch.status;
  END IF;

  SELECT count(*), COALESCE(sum(i.amount_cents), 0)
  INTO v_item_count, v_expected_amount
  FROM public.cash_deposit_batch_items i
  WHERE i.deposit_batch_id = p_deposit_batch_id
    AND i.removed_at IS NULL;

  IF v_item_count = 0 THEN
    RAISE EXCEPTION 'A cash deposit batch must contain at least one active donation.';
  END IF;

  SELECT count(*)
  INTO v_invalid_count
  FROM public.cash_deposit_batch_items i
  JOIN public.donations d ON d.donation_id = i.donation_id
  WHERE i.deposit_batch_id = p_deposit_batch_id
    AND i.removed_at IS NULL
    AND (
      d.provider <> 'cash'
      OR d.status <> 'verified'
      OR d.donor_kind NOT IN ('identified', 'anonymous')
      OR d.amount_cents IS NULL
      OR d.amount_cents <= 0
      OR d.amount_cents <> i.amount_cents
    );

  IF v_invalid_count > 0 THEN
    RAISE EXCEPTION
      'Cash deposit batch % contains % donation(s) that are no longer deposit eligible or whose amount changed.',
      p_deposit_batch_id, v_invalid_count;
  END IF;

  IF p_actual_amount_cents IS NULL OR p_actual_amount_cents <= 0 THEN
    RAISE EXCEPTION 'Actual deposited amount must be positive.';
  END IF;

  IF p_actual_amount_cents <> v_expected_amount THEN
    RAISE EXCEPTION
      'Actual deposited amount % does not equal expected deposit amount %.',
      p_actual_amount_cents, v_expected_amount;
  END IF;

  UPDATE public.cash_deposit_batches
  SET
    status = 'confirmed',
    deposit_date = COALESCE(p_deposit_date, deposit_date, CURRENT_DATE),
    deposit_slip_number = NULLIF(
      btrim(COALESCE(p_deposit_slip_number, deposit_slip_number)), ''
    ),
    verifier_id = p_verifier_id,
    expected_amount_cents = v_expected_amount,
    actual_amount_cents = p_actual_amount_cents,
    confirmed_at = now(),
    notes = COALESCE(NULLIF(btrim(p_notes), ''), notes)
  WHERE deposit_batch_id = p_deposit_batch_id
  RETURNING * INTO v_batch;

  INSERT INTO public.audit_log (actor, action, entity_type, entity_id, details)
  VALUES (
    public.cash_deposit_actor_email(p_verifier_id),
    'cash_deposit_batch.confirmed',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'preparer_id', v_batch.preparer_id,
      'prepared_by', v_batch.prepared_by,
      'prepared_at', v_batch.prepared_at,
      'verifier_id', p_verifier_id,
      'deposit_date', v_batch.deposit_date,
      'deposit_slip_number', v_batch.deposit_slip_number,
      'destination_bank_account', v_batch.destination_bank_account,
      'item_count', v_item_count,
      'expected_amount_cents', v_expected_amount,
      'actual_amount_cents', p_actual_amount_cents,
      'donation_ids', (
        SELECT COALESCE(
          jsonb_agg(i.donation_id ORDER BY i.donation_id),
          '[]'::jsonb
        )
        FROM public.cash_deposit_batch_items i
        WHERE i.deposit_batch_id = p_deposit_batch_id
          AND i.removed_at IS NULL
      )
    )
  );

  RETURN v_batch;
END;
$$;

CREATE OR REPLACE FUNCTION public.cash_on_hand_donations()
RETURNS TABLE (
  donation_id uuid,
  donated_at timestamptz,
  amount_cents integer,
  currency text,
  donor_kind text,
  member_id uuid,
  contributor_id uuid,
  notes text
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
  SELECT
    d.donation_id,
    d.donated_at,
    d.amount_cents,
    d.currency,
    d.donor_kind,
    d.member_id,
    d.contributor_id,
    d.notes
  FROM public.donations d
  WHERE d.provider = 'cash'
    AND d.status = 'verified'
    AND d.donor_kind IN ('identified', 'anonymous')
    AND d.amount_cents IS NOT NULL
    AND d.amount_cents > 0
    AND NOT EXISTS (
      SELECT 1
      FROM public.cash_deposit_batch_items i
      WHERE i.donation_id = d.donation_id
        AND i.removed_at IS NULL
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.cash_deposit_donation_exclusions e
      WHERE e.donation_id = d.donation_id
    )
  ORDER BY d.donated_at NULLS LAST, d.created_at, d.donation_id;
$$;

COMMENT ON TABLE public.cash_deposit_batches IS
  'Operational physical cash-deposit batches. Lifecycle is draft -> prepared -> confirmed or cancellation; ERPNext synchronization is separate.';

COMMENT ON TABLE public.cash_deposit_batch_items IS
  'Cash donations assigned to a batch. Removed items are retained as audit history and no longer count toward the batch.';
-- Cash deposit batch tally/read surface

-- Canonical cash deposit batch tally/read surface.
-- This migration is operational only; ERPNext synchronization remains separate.

CREATE OR REPLACE VIEW public.cash_deposit_batch_tally AS
SELECT
  b.deposit_batch_id,
  b.status,
  b.created_at AS batch_created_at,
  b.updated_at AS batch_updated_at,
  b.deposit_date,
  b.deposit_slip_number,
  b.destination_bank_account,
  b.preparer_id,
  prep.email AS preparer_email,
  b.prepared_by,
  b.prepared_at,
  b.verifier_id,
  ver.email AS verifier_email,
  b.confirmed_at,
  b.cancelled_at,
  b.cancelled_by,
  b.expected_amount_cents,
  b.actual_amount_cents,
  count(i.deposit_batch_item_id) OVER (
    PARTITION BY b.deposit_batch_id
  ) AS item_count,
  COALESCE(
    sum(i.amount_cents) OVER (
      PARTITION BY b.deposit_batch_id
    ),
    0
  ) AS item_total_cents,
  i.deposit_batch_item_id,
  i.created_at AS item_created_at,
  i.donation_id,
  i.amount_cents AS item_amount_cents,
  d.donated_at,
  d.currency,
  d.donor_kind,
  d.member_id,
  d.contributor_id,
  d.notes AS donation_notes
FROM public.cash_deposit_batches b
LEFT JOIN public.cash_deposit_batch_items i
  ON i.deposit_batch_id = b.deposit_batch_id
 AND i.removed_at IS NULL
LEFT JOIN public.members prep
  ON prep.member_id = b.preparer_id
LEFT JOIN public.members ver
  ON ver.member_id = b.verifier_id
LEFT JOIN public.donations d
  ON d.donation_id = i.donation_id;

COMMENT ON VIEW public.cash_deposit_batch_tally IS
  'Authoritative active-item cash deposit batch tally for operational review and printable deposit documentation. Contributor-neutral; donor identity remains on the donation.';

-- Cash deposit batch printable accounting report

CREATE OR REPLACE VIEW public.cash_deposit_batch_print AS
SELECT
  b.deposit_batch_id,
  b.status,
  b.created_at AS batch_created_at,
  b.updated_at AS batch_updated_at,
  b.deposit_date,
  b.deposit_slip_number,
  b.destination_bank_account,
  b.preparer_id,
  prep.email AS preparer_email,
  b.prepared_by,
  b.prepared_at,
  b.verifier_id,
  ver.email AS verifier_email,
  b.confirmed_at,
  b.cancelled_at,
  b.cancelled_by,
  b.expected_amount_cents,
  b.actual_amount_cents,
  b.notes AS batch_notes,
  i.deposit_batch_item_id,
  i.created_at AS item_added_at,
  i.donation_id,
  i.amount_cents AS item_amount_cents,
  d.donated_at,
  d.currency,
  d.donor_kind,
  d.provider_reference,
  d.notes AS donation_notes,
  d.review_notes,
  cp.display_name AS donor_name,
  cp.first_name AS donor_first_name,
  cp.last_name AS donor_last_name,
  cp.organization_name AS donor_organization_name
FROM public.cash_deposit_batches b
JOIN public.cash_deposit_batch_items i
  ON i.deposit_batch_id = b.deposit_batch_id
 AND i.removed_at IS NULL
JOIN public.donations d
  ON d.donation_id = i.donation_id
LEFT JOIN public.contributor_profiles cp
  ON cp.contributor_id = d.contributor_id
LEFT JOIN public.members prep
  ON prep.member_id = b.preparer_id
LEFT JOIN public.members ver
  ON ver.member_id = b.verifier_id
WHERE b.status IN ('prepared', 'confirmed');

COMMENT ON VIEW public.cash_deposit_batch_print IS
  'Printable accounting detail for prepared or confirmed cash deposit batches. One row per active donation, with batch header fields repeated for report generation.';


-- Contributor email Listmonk support (canonical schema)
-- Contributor email Listmonk subscription support.
--
-- Extends the existing member-email Listmonk outbox without merging
-- contributor and membership contact records. Exactly one domain email source
-- must own each queue row.


ALTER TABLE public.contributor_emails
  ADD COLUMN IF NOT EXISTS mailing_subscription_status text NOT NULL DEFAULT 'not_subscribed',
  ADD COLUMN IF NOT EXISTS mailing_subscription_source text,
  ADD COLUMN IF NOT EXISTS mailing_unsubscribed_at timestamptz,
  ADD COLUMN IF NOT EXISTS mailing_unsubscribe_source text,
  ADD COLUMN IF NOT EXISTS mailing_unsubscribe_reason text,
  ADD COLUMN IF NOT EXISTS listmonk_list_id integer,
  ADD COLUMN IF NOT EXISTS listmonk_subscriber_id integer,
  ADD COLUMN IF NOT EXISTS listmonk_subscriber_uuid uuid,
  ADD COLUMN IF NOT EXISTS listmonk_synced_at timestamptz,
  ADD COLUMN IF NOT EXISTS listmonk_sync_status text,
  ADD COLUMN IF NOT EXISTS listmonk_sync_error text;

ALTER TABLE public.contributor_emails
  DROP CONSTRAINT IF EXISTS contributor_emails_mailing_subscription_status_chk,
  DROP CONSTRAINT IF EXISTS contributor_emails_listmonk_sync_status_chk;

ALTER TABLE public.contributor_emails
  ADD CONSTRAINT contributor_emails_mailing_subscription_status_chk
    CHECK (mailing_subscription_status IN ('subscribed','not_subscribed','unsubscribed','suppressed','sync_error')),
  ADD CONSTRAINT contributor_emails_listmonk_sync_status_chk
    CHECK (listmonk_sync_status IS NULL OR listmonk_sync_status IN ('pending','synced','failed'));

ALTER TABLE public.listmonk_sync_queue
  ALTER COLUMN member_email_id DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS contributor_email_id uuid;

ALTER TABLE public.listmonk_sync_queue
  DROP CONSTRAINT IF EXISTS listmonk_sync_queue_exactly_one_email_chk,
  DROP CONSTRAINT IF EXISTS listmonk_sync_queue_contributor_email_id_fkey;

ALTER TABLE public.listmonk_sync_queue
  ADD CONSTRAINT listmonk_sync_queue_exactly_one_email_chk
    CHECK ((member_email_id IS NOT NULL) <> (contributor_email_id IS NOT NULL)),
  ADD CONSTRAINT listmonk_sync_queue_contributor_email_id_fkey
    FOREIGN KEY (contributor_email_id)
    REFERENCES public.contributor_emails(contributor_email_id);

CREATE INDEX IF NOT EXISTS idx_listmonk_sync_queue_contributor_email
  ON public.listmonk_sync_queue (contributor_email_id, created_at DESC)
  WHERE contributor_email_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.enqueue_listmonk_contributor_email_sync(
  p_contributor_email_id uuid,
  p_event_type text,
  p_source text DEFAULT 'signaturegate',
  p_actor text DEFAULT NULL,
  p_details jsonb DEFAULT '{}'::jsonb
) RETURNS uuid
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_email public.contributor_emails%ROWTYPE;
  v_queue_id uuid;
BEGIN
  IF p_event_type NOT IN ('subscribe','unsubscribe') THEN
    RAISE EXCEPTION 'Unsupported listmonk sync event_type: %', p_event_type;
  END IF;

  SELECT * INTO v_email
  FROM public.contributor_emails
  WHERE contributor_email_id = p_contributor_email_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'contributor_email_id % not found', p_contributor_email_id;
  END IF;

  IF v_email.email_normalized IS NULL OR v_email.email_normalized = '' THEN
    RAISE EXCEPTION 'contributor_email_id % has no normalized email', p_contributor_email_id;
  END IF;

  INSERT INTO public.listmonk_sync_queue (
    contributor_email_id, email_normalized, listmonk_list_id,
    event_type, source, actor, details
  ) VALUES (
    v_email.contributor_email_id, v_email.email_normalized,
    v_email.listmonk_list_id, p_event_type,
    COALESCE(NULLIF(p_source,''),'signaturegate'),
    NULLIF(lower(btrim(p_actor)),''), COALESCE(p_details,'{}'::jsonb)
  )
  RETURNING listmonk_sync_queue_id INTO v_queue_id;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (
    NULLIF(lower(btrim(p_actor)),''),
    CASE p_event_type WHEN 'subscribe' THEN 'mailing.subscribe_queued'
      ELSE 'mailing.unsubscribe_queued' END,
    'contributor_email', v_email.contributor_email_id::text,
    jsonb_build_object(
      'queue_id',v_queue_id,'email',v_email.email,
      'email_normalized',v_email.email_normalized,
      'contributor_id',v_email.contributor_id,
      'source',COALESCE(NULLIF(p_source,''),'signaturegate'),
      'event_type',p_event_type,'details',COALESCE(p_details,'{}'::jsonb)
    )
  );

  UPDATE public.contributor_emails
  SET listmonk_sync_status='pending', listmonk_sync_error=NULL, updated_at=now()
  WHERE contributor_email_id=v_email.contributor_email_id;

  RETURN v_queue_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.listmonk_mark_sync_failure(
  p_queue_id uuid, p_error text, p_response jsonb DEFAULT '{}'::jsonb,
  p_retry_after interval DEFAULT '00:05:00'::interval
) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  v_queue public.listmonk_sync_queue%ROWTYPE;
  v_final_status text;
BEGIN
  SELECT * INTO v_queue FROM public.listmonk_sync_queue
  WHERE listmonk_sync_queue_id=p_queue_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'listmonk_sync_queue_id % not found',p_queue_id; END IF;
  v_final_status:=CASE WHEN v_queue.attempts>=5 THEN 'failed' ELSE 'pending' END;
  UPDATE public.listmonk_sync_queue SET
    status=v_final_status,
    available_at=CASE WHEN v_final_status='pending' THEN now()+p_retry_after ELSE available_at END,
    locked_at=NULL,last_error=NULLIF(p_error,''),response_payload=COALESCE(p_response,'{}'::jsonb),updated_at=now()
  WHERE listmonk_sync_queue_id=p_queue_id;

  IF v_queue.member_email_id IS NOT NULL THEN
    UPDATE public.member_emails SET
      listmonk_sync_status=CASE WHEN v_final_status='failed' THEN 'failed' ELSE 'pending' END,
      listmonk_sync_error=NULLIF(p_error,''),updated_at=now()
    WHERE member_email_id=v_queue.member_email_id;
  ELSE
    UPDATE public.contributor_emails SET
      listmonk_sync_status=CASE WHEN v_final_status='failed' THEN 'failed' ELSE 'pending' END,
      listmonk_sync_error=NULLIF(p_error,''),updated_at=now()
    WHERE contributor_email_id=v_queue.contributor_email_id;
  END IF;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (
    v_queue.actor,'mailing.listmonk_sync_failed',
    CASE WHEN v_queue.member_email_id IS NOT NULL THEN 'member_email' ELSE 'contributor_email' END,
    COALESCE(v_queue.member_email_id,v_queue.contributor_email_id)::text,
    jsonb_build_object('queue_id',v_queue.listmonk_sync_queue_id,'event_type',v_queue.event_type,
      'source',v_queue.source,'email_normalized',v_queue.email_normalized,
      'attempts',v_queue.attempts,'final_status',v_final_status,'error',NULLIF(p_error,''),
      'response',COALESCE(p_response,'{}'::jsonb))
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.listmonk_mark_sync_success(
  p_queue_id uuid, p_listmonk_subscriber_id integer DEFAULT NULL,
  p_listmonk_subscriber_uuid uuid DEFAULT NULL,
  p_response jsonb DEFAULT '{}'::jsonb
) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v_queue public.listmonk_sync_queue%ROWTYPE;
BEGIN
  UPDATE public.listmonk_sync_queue SET status='succeeded',processed_at=now(),locked_at=NULL,
    response_payload=COALESCE(p_response,'{}'::jsonb),last_error=NULL,updated_at=now()
  WHERE listmonk_sync_queue_id=p_queue_id RETURNING * INTO v_queue;
  IF NOT FOUND THEN RAISE EXCEPTION 'listmonk_sync_queue_id % not found',p_queue_id; END IF;

  IF v_queue.member_email_id IS NOT NULL THEN
    UPDATE public.member_emails SET
      listmonk_subscriber_id=COALESCE(p_listmonk_subscriber_id,listmonk_subscriber_id),
      listmonk_subscriber_uuid=COALESCE(p_listmonk_subscriber_uuid,listmonk_subscriber_uuid),
      listmonk_synced_at=now(),listmonk_sync_status='synced',listmonk_sync_error=NULL,updated_at=now()
    WHERE member_email_id=v_queue.member_email_id;
  ELSE
    UPDATE public.contributor_emails SET
      listmonk_subscriber_id=COALESCE(p_listmonk_subscriber_id,listmonk_subscriber_id),
      listmonk_subscriber_uuid=COALESCE(p_listmonk_subscriber_uuid,listmonk_subscriber_uuid),
      listmonk_synced_at=now(),listmonk_sync_status='synced',listmonk_sync_error=NULL,updated_at=now()
    WHERE contributor_email_id=v_queue.contributor_email_id;
  END IF;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES (v_queue.actor,'mailing.listmonk_sync_succeeded',
    CASE WHEN v_queue.member_email_id IS NOT NULL THEN 'member_email' ELSE 'contributor_email' END,
    COALESCE(v_queue.member_email_id,v_queue.contributor_email_id)::text,
    jsonb_build_object('queue_id',v_queue.listmonk_sync_queue_id,'event_type',v_queue.event_type,
      'source',v_queue.source,'email_normalized',v_queue.email_normalized,
      'listmonk_list_id',v_queue.listmonk_list_id,'listmonk_subscriber_id',p_listmonk_subscriber_id,
      'listmonk_subscriber_uuid',p_listmonk_subscriber_uuid,'response',COALESCE(p_response,'{}'::jsonb)));
END;
$$;

CREATE OR REPLACE FUNCTION public.trg_contributor_emails_listmonk_insert()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF COALESCE(NEW.status,'active')='active'
     AND NEW.mailing_subscription_status='subscribed'
     AND NEW.email_normalized IS NOT NULL AND NEW.email_normalized<>'' THEN
    PERFORM public.enqueue_listmonk_contributor_email_sync(
      NEW.contributor_email_id,'subscribe',
      COALESCE(NEW.mailing_subscription_source,NEW.source,'contributor_email_insert'),
      NULL,jsonb_build_object('trigger','contributor_emails_after_insert'));
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_contributor_emails_listmonk_insert ON public.contributor_emails;
CREATE TRIGGER trg_contributor_emails_listmonk_insert
AFTER INSERT ON public.contributor_emails
FOR EACH ROW EXECUTE FUNCTION public.trg_contributor_emails_listmonk_insert();

CREATE OR REPLACE FUNCTION public.listmonk_record_external_unsubscribe(
  p_email text, p_listmonk_subscriber_id integer DEFAULT NULL,
  p_listmonk_subscriber_uuid uuid DEFAULT NULL,
  p_source text DEFAULT 'listmonk_unsubscribe_poll', p_raw jsonb DEFAULT '{}'::jsonb
) RETURNS integer LANGUAGE plpgsql AS $$
DECLARE v_count integer:=0; v_member public.member_emails%ROWTYPE; v_contributor public.contributor_emails%ROWTYPE;
BEGIN
  FOR v_member IN SELECT * FROM public.member_emails
    WHERE email_normalized=lower(btrim(p_email)) AND COALESCE(status,'active')='active' LOOP
    UPDATE public.member_emails SET mailing_subscription_status='unsubscribed',
      mailing_unsubscribed_at=COALESCE(mailing_unsubscribed_at,now()),
      mailing_unsubscribe_source=COALESCE(NULLIF(p_source,''),'listmonk_unsubscribe_poll'),
      mailing_unsubscribe_reason='Unsubscribe observed in listmonk',
      listmonk_subscriber_id=COALESCE(p_listmonk_subscriber_id,listmonk_subscriber_id),
      listmonk_subscriber_uuid=COALESCE(p_listmonk_subscriber_uuid,listmonk_subscriber_uuid),
      listmonk_synced_at=now(),listmonk_sync_status='synced',listmonk_sync_error=NULL,updated_at=now()
      WHERE member_email_id=v_member.member_email_id;
    INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details) VALUES
      ('listmonk','mailing.unsubscribe_observed_from_listmonk','member_email',v_member.member_email_id::text,
       jsonb_build_object('member_id',v_member.member_id,'email',v_member.email,'email_normalized',v_member.email_normalized,
         'source',COALESCE(NULLIF(p_source,''),'listmonk_unsubscribe_poll'),'listmonk_subscriber_id',p_listmonk_subscriber_id,
         'listmonk_subscriber_uuid',p_listmonk_subscriber_uuid,'raw',COALESCE(p_raw,'{}'::jsonb)));
    v_count:=v_count+1;
  END LOOP;
  FOR v_contributor IN SELECT * FROM public.contributor_emails
    WHERE email_normalized=lower(btrim(p_email)) AND COALESCE(status,'active')='active' LOOP
    UPDATE public.contributor_emails SET mailing_subscription_status='unsubscribed',
      mailing_unsubscribed_at=COALESCE(mailing_unsubscribed_at,now()),
      mailing_unsubscribe_source=COALESCE(NULLIF(p_source,''),'listmonk_unsubscribe_poll'),
      mailing_unsubscribe_reason='Unsubscribe observed in listmonk',
      listmonk_subscriber_id=COALESCE(p_listmonk_subscriber_id,listmonk_subscriber_id),
      listmonk_subscriber_uuid=COALESCE(p_listmonk_subscriber_uuid,listmonk_subscriber_uuid),
      listmonk_synced_at=now(),listmonk_sync_status='synced',listmonk_sync_error=NULL,updated_at=now()
      WHERE contributor_email_id=v_contributor.contributor_email_id;
    INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details) VALUES
      ('listmonk','mailing.unsubscribe_observed_from_listmonk','contributor_email',v_contributor.contributor_email_id::text,
       jsonb_build_object('contributor_id',v_contributor.contributor_id,'email',v_contributor.email,'email_normalized',v_contributor.email_normalized,
         'source',COALESCE(NULLIF(p_source,''),'listmonk_unsubscribe_poll'),'listmonk_subscriber_id',p_listmonk_subscriber_id,
         'listmonk_subscriber_uuid',p_listmonk_subscriber_uuid,'raw',COALESCE(p_raw,'{}'::jsonb)));
    v_count:=v_count+1;
  END LOOP;
  RETURN v_count;
END;
$$;

CREATE OR REPLACE FUNCTION public.issue19_create_contributor_with_mailing(
  p_actor_email text,
  p_party_kind text,
  p_first_name text,
  p_last_name text,
  p_organization_name text,
  p_email text,
  p_phone text,
  p_reason text,
  p_subscribe_to_mailing_list boolean DEFAULT false
) RETURNS TABLE(party_kind text, party_id uuid, contributor_id uuid)
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_result record;
  v_email_id uuid;
BEGIN
  SELECT * INTO STRICT v_result
  FROM public.issue19_create_contributor(
    p_actor_email,p_party_kind,p_first_name,p_last_name,
    p_organization_name,p_email,p_phone,p_reason
  );

  IF COALESCE(p_subscribe_to_mailing_list,false)
     AND NULLIF(lower(btrim(p_email)),'') IS NOT NULL THEN
    UPDATE public.contributor_emails
    SET mailing_subscription_status='subscribed',
        mailing_subscription_source='intake',
        mailing_unsubscribed_at=NULL,
        mailing_unsubscribe_source=NULL,
        mailing_unsubscribe_reason=NULL,
        listmonk_sync_status='pending',
        listmonk_sync_error=NULL,
        updated_at=now()
    WHERE contributor_email_id = (
      SELECT ce.contributor_email_id
      FROM public.contributor_emails ce
      WHERE ce.contributor_id=v_result.contributor_id
        AND ce.email_normalized=lower(btrim(p_email))
        AND ce.status='active'
      ORDER BY ce.created_at DESC
      LIMIT 1
    )
    RETURNING contributor_email_id INTO v_email_id;

    IF v_email_id IS NOT NULL THEN
      PERFORM public.enqueue_listmonk_contributor_email_sync(
        v_email_id,'subscribe','intake',p_actor_email,
        jsonb_build_object('source','issue19_create_contributor_with_mailing')
      );
    END IF;
  END IF;

  party_kind:=v_result.party_kind;
  party_id:=v_result.party_id;
  contributor_id:=v_result.contributor_id;
  RETURN NEXT;
END;
$function$;

CREATE OR REPLACE FUNCTION public.issue19_add_contributor_email_with_mailing(
  p_actor_email text,
  p_party_kind text,
  p_party_id uuid,
  p_email text,
  p_reason text,
  p_subscribe_to_mailing_list boolean DEFAULT false
) RETURNS uuid
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_email_id uuid;
BEGIN
  v_email_id := public.issue19_add_contributor_contact(
    p_actor_email,
    p_party_kind,
    p_party_id,
    'email',
    p_email,
    p_reason
  );

  UPDATE public.contributor_emails
  SET mailing_subscription_status =
        CASE WHEN COALESCE(p_subscribe_to_mailing_list,false)
             THEN 'subscribed'
             ELSE 'not_subscribed'
        END,
      mailing_subscription_source = 'intake',
      mailing_unsubscribed_at = NULL,
      mailing_unsubscribe_source = NULL,
      mailing_unsubscribe_reason = NULL,
      listmonk_sync_status =
        CASE WHEN COALESCE(p_subscribe_to_mailing_list,false)
             THEN 'pending'
             ELSE NULL
        END,
      listmonk_sync_error = NULL,
      updated_at = now()
  WHERE contributor_email_id = v_email_id;

  IF COALESCE(p_subscribe_to_mailing_list,false) THEN
    PERFORM public.enqueue_listmonk_contributor_email_sync(
      v_email_id,
      'subscribe',
      'intake',
      p_actor_email,
      jsonb_build_object(
        'source','issue19_add_contributor_email_with_mailing',
        'capacity','contributor',
        'dual_capacity',true
      )
    );
  END IF;

  RETURN v_email_id;
END;
$function$;

--
-- SignatureGate Issue #18: cash deposit ERP synchronization state
--

-- SignatureGate Issue #18: ERP synchronization state for confirmed cash deposits.
--
-- SignatureGate remains authoritative for cash custody and deposit composition.
-- RootedOps/ERPNext owns accounting creation and bank reconciliation.
--
-- A confirmed deposit queues exactly one stable source event:
--   signaturegate:deposit_batch:<deposit_batch_id>
--
-- Synchronization state is intentionally stored outside cash_deposit_batches so
-- confirmed operational batches remain immutable while ERP retries can continue.

\set ON_ERROR_STOP on
BEGIN;

CREATE TABLE IF NOT EXISTS public.cash_deposit_erp_sync (
  deposit_batch_id uuid PRIMARY KEY
    REFERENCES public.cash_deposit_batches(deposit_batch_id)
    ON DELETE RESTRICT,
  source_key text NOT NULL UNIQUE,
  status text NOT NULL DEFAULT 'pending',
  attempt_count integer NOT NULL DEFAULT 0,
  last_attempt_at timestamptz,
  synced_at timestamptz,
  erp_doctype text,
  erp_name text,
  last_error text,
  last_response jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT cash_deposit_erp_sync_status_check
    CHECK (status IN ('pending', 'processing', 'succeeded', 'failed')),
  CONSTRAINT cash_deposit_erp_sync_attempt_count_check
    CHECK (attempt_count >= 0),
  CONSTRAINT cash_deposit_erp_sync_success_fields_check
    CHECK (
      status <> 'succeeded'
      OR (
        NULLIF(btrim(erp_doctype), '') IS NOT NULL
        AND NULLIF(btrim(erp_name), '') IS NOT NULL
        AND synced_at IS NOT NULL
      )
    )
);

COMMENT ON TABLE public.cash_deposit_erp_sync IS
  'Issue #18 ERP synchronization state for immutable confirmed cash deposit batches.';

DROP TRIGGER IF EXISTS trg_cash_deposit_erp_sync_updated_at
  ON public.cash_deposit_erp_sync;
CREATE TRIGGER trg_cash_deposit_erp_sync_updated_at
BEFORE UPDATE ON public.cash_deposit_erp_sync
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

CREATE OR REPLACE FUNCTION public.enqueue_cash_deposit_erp_sync_on_confirmation()
RETURNS trigger
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NEW.status = 'confirmed'
     AND OLD.status IS DISTINCT FROM 'confirmed'
  THEN
    INSERT INTO public.cash_deposit_erp_sync (
      deposit_batch_id,
      source_key,
      status
    )
    VALUES (
      NEW.deposit_batch_id,
      'signaturegate:deposit_batch:' || NEW.deposit_batch_id::text,
      'pending'
    )
    ON CONFLICT ON CONSTRAINT cash_deposit_erp_sync_pkey DO NOTHING;

    INSERT INTO public.audit_log (
      actor,
      action,
      entity_type,
      entity_id,
      details
    )
    VALUES (
      public.cash_deposit_actor_email(NEW.verifier_id),
      'cash_deposit_batch.erp_sync_queued',
      'cash_deposit_batch',
      NEW.deposit_batch_id::text,
      jsonb_build_object(
        'source_key',
          'signaturegate:deposit_batch:' || NEW.deposit_batch_id::text,
        'actual_amount_cents', NEW.actual_amount_cents,
        'deposit_date', NEW.deposit_date,
        'deposit_slip_number', NEW.deposit_slip_number,
        'destination_bank_account', NEW.destination_bank_account
      )
    );
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_cash_deposit_erp_sync_on_confirmation
  ON public.cash_deposit_batches;
CREATE TRIGGER trg_cash_deposit_erp_sync_on_confirmation
AFTER UPDATE OF status ON public.cash_deposit_batches
FOR EACH ROW
EXECUTE FUNCTION public.enqueue_cash_deposit_erp_sync_on_confirmation();

-- Safe forward backfill for any confirmed batches that predate this migration.
INSERT INTO public.cash_deposit_erp_sync (
  deposit_batch_id,
  source_key,
  status
)
SELECT
  b.deposit_batch_id,
  'signaturegate:deposit_batch:' || b.deposit_batch_id::text,
  'pending'
FROM public.cash_deposit_batches b
WHERE b.status = 'confirmed'
ON CONFLICT ON CONSTRAINT cash_deposit_erp_sync_pkey DO NOTHING;

CREATE OR REPLACE FUNCTION public.begin_cash_deposit_erp_sync(
  p_deposit_batch_id uuid
)
RETURNS TABLE (
  source_key text,
  deposit_batch_id uuid,
  batch_status text,
  deposit_date date,
  deposit_slip_number text,
  destination_bank_account text,
  expected_amount_cents integer,
  actual_amount_cents integer,
  confirmed_at timestamptz,
  verifier_id uuid,
  sync_status text,
  attempt_count integer,
  already_succeeded boolean,
  erp_doctype text,
  erp_name text
)
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_sync public.cash_deposit_erp_sync%ROWTYPE;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE cash_deposit_batches.deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION
      'Cash deposit batch % was not found.',
      p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'confirmed' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not confirmed.',
      p_deposit_batch_id,
      v_batch.status;
  END IF;

  INSERT INTO public.cash_deposit_erp_sync (
    deposit_batch_id,
    source_key,
    status
  )
  VALUES (
    v_batch.deposit_batch_id,
    'signaturegate:deposit_batch:' || v_batch.deposit_batch_id::text,
    'pending'
  )
  ON CONFLICT ON CONSTRAINT cash_deposit_erp_sync_pkey DO NOTHING;

  SELECT *
  INTO v_sync
  FROM public.cash_deposit_erp_sync
  WHERE cash_deposit_erp_sync.deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF v_sync.status = 'succeeded' THEN
    RETURN QUERY
    SELECT
      v_sync.source_key,
      v_batch.deposit_batch_id,
      v_batch.status,
      v_batch.deposit_date,
      v_batch.deposit_slip_number,
      v_batch.destination_bank_account,
      v_batch.expected_amount_cents,
      v_batch.actual_amount_cents,
      v_batch.confirmed_at,
      v_batch.verifier_id,
      v_sync.status,
      v_sync.attempt_count,
      true,
      v_sync.erp_doctype,
      v_sync.erp_name;
    RETURN;
  END IF;

  UPDATE public.cash_deposit_erp_sync
  SET
    status = 'processing',
    attempt_count = cash_deposit_erp_sync.attempt_count + 1,
    last_attempt_at = now(),
    last_error = NULL
  WHERE cash_deposit_erp_sync.deposit_batch_id = p_deposit_batch_id
  RETURNING * INTO v_sync;

  INSERT INTO public.audit_log (
    actor,
    action,
    entity_type,
    entity_id,
    details
  )
  VALUES (
    public.cash_deposit_actor_email(v_batch.verifier_id),
    'cash_deposit_batch.erp_sync_started',
    'cash_deposit_batch',
    v_batch.deposit_batch_id::text,
    jsonb_build_object(
      'source_key', v_sync.source_key,
      'attempt_count', v_sync.attempt_count
    )
  );

  RETURN QUERY
  SELECT
    v_sync.source_key,
    v_batch.deposit_batch_id,
    v_batch.status,
    v_batch.deposit_date,
    v_batch.deposit_slip_number,
    v_batch.destination_bank_account,
    v_batch.expected_amount_cents,
    v_batch.actual_amount_cents,
    v_batch.confirmed_at,
    v_batch.verifier_id,
    v_sync.status,
    v_sync.attempt_count,
    false,
    v_sync.erp_doctype,
    v_sync.erp_name;
END;
$$;

CREATE OR REPLACE FUNCTION public.complete_cash_deposit_erp_sync(
  p_deposit_batch_id uuid,
  p_success boolean,
  p_erp_doctype text DEFAULT NULL,
  p_erp_name text DEFAULT NULL,
  p_error text DEFAULT NULL,
  p_response jsonb DEFAULT '{}'::jsonb
)
RETURNS public.cash_deposit_erp_sync
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_sync public.cash_deposit_erp_sync%ROWTYPE;
BEGIN
  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE cash_deposit_batches.deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION
      'Cash deposit batch % was not found.',
      p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'confirmed' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not confirmed.',
      p_deposit_batch_id,
      v_batch.status;
  END IF;

  SELECT *
  INTO v_sync
  FROM public.cash_deposit_erp_sync
  WHERE cash_deposit_erp_sync.deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION
      'Cash deposit ERP sync row for batch % was not found.',
      p_deposit_batch_id;
  END IF;

  -- Never downgrade a completed synchronization because a later client timed
  -- out or retried after the ERP document was already created.
  IF v_sync.status = 'succeeded' THEN
    RETURN v_sync;
  END IF;

  IF COALESCE(p_success, false) THEN
    IF NULLIF(btrim(p_erp_doctype), '') IS NULL
       OR NULLIF(btrim(p_erp_name), '') IS NULL
    THEN
      RAISE EXCEPTION
        'ERP DocType and document name are required for a successful synchronization.';
    END IF;

    UPDATE public.cash_deposit_erp_sync
    SET
      status = 'succeeded',
      erp_doctype = btrim(p_erp_doctype),
      erp_name = btrim(p_erp_name),
      synced_at = now(),
      last_error = NULL,
      last_response = COALESCE(p_response, '{}'::jsonb)
    WHERE cash_deposit_erp_sync.deposit_batch_id = p_deposit_batch_id
    RETURNING * INTO v_sync;

    INSERT INTO public.audit_log (
      actor,
      action,
      entity_type,
      entity_id,
      details
    )
    VALUES (
      public.cash_deposit_actor_email(v_batch.verifier_id),
      'cash_deposit_batch.erp_sync_succeeded',
      'cash_deposit_batch',
      v_batch.deposit_batch_id::text,
      jsonb_build_object(
        'source_key', v_sync.source_key,
        'attempt_count', v_sync.attempt_count,
        'erp_doctype', v_sync.erp_doctype,
        'erp_name', v_sync.erp_name
      )
    );
  ELSE
    UPDATE public.cash_deposit_erp_sync
    SET
      status = 'failed',
      last_error = COALESCE(
        NULLIF(btrim(p_error), ''),
        'RootedOps synchronization failed.'
      ),
      last_response = COALESCE(p_response, '{}'::jsonb)
    WHERE cash_deposit_erp_sync.deposit_batch_id = p_deposit_batch_id
    RETURNING * INTO v_sync;

    INSERT INTO public.audit_log (
      actor,
      action,
      entity_type,
      entity_id,
      details
    )
    VALUES (
      public.cash_deposit_actor_email(v_batch.verifier_id),
      'cash_deposit_batch.erp_sync_failed',
      'cash_deposit_batch',
      v_batch.deposit_batch_id::text,
      jsonb_build_object(
        'source_key', v_sync.source_key,
        'attempt_count', v_sync.attempt_count,
        'error', v_sync.last_error
      )
    );
  END IF;

  RETURN v_sync;
END;
$$;

-- SignatureGate Issue #18: audited confirmed-deposit date correction.

-- SignatureGate Issue #18: audited correction of confirmed deposit dates.
--
-- Confirmed deposit composition remains immutable. This narrow correction path
-- exists for confirmation metadata only and is allowed solely while ERP sync
-- has not succeeded.

CREATE OR REPLACE FUNCTION public.correct_confirmed_cash_deposit_date(
  p_deposit_batch_id uuid,
  p_actor_id uuid,
  p_deposit_date date,
  p_reason text
)
RETURNS public.cash_deposit_batches
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_batch public.cash_deposit_batches%ROWTYPE;
  v_old_date date;
  v_sync_status text;
BEGIN
  PERFORM public.assert_cash_deposit_verifier(p_actor_id);

  IF p_deposit_date IS NULL THEN
    RAISE EXCEPTION 'Corrected deposit date is required.';
  END IF;

  IF p_deposit_date > CURRENT_DATE THEN
    RAISE EXCEPTION 'Corrected deposit date % cannot be in the future.', p_deposit_date;
  END IF;

  IF NULLIF(btrim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'A correction reason is required.';
  END IF;

  SELECT *
  INTO v_batch
  FROM public.cash_deposit_batches
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cash deposit batch % was not found.', p_deposit_batch_id;
  END IF;

  IF v_batch.status <> 'confirmed' THEN
    RAISE EXCEPTION
      'Cash deposit batch % is %, not confirmed.',
      p_deposit_batch_id,
      v_batch.status;
  END IF;

  SELECT status
  INTO v_sync_status
  FROM public.cash_deposit_erp_sync
  WHERE deposit_batch_id = p_deposit_batch_id
  FOR UPDATE;

  IF v_sync_status = 'succeeded' THEN
    RAISE EXCEPTION
      'Cash deposit batch % already synchronized to ERPNext and cannot be corrected here.',
      p_deposit_batch_id;
  END IF;

  IF v_sync_status = 'processing' THEN
    RAISE EXCEPTION
      'Cash deposit batch % ERP synchronization is currently processing; retry correction after it finishes.',
      p_deposit_batch_id;
  END IF;

  v_old_date := v_batch.deposit_date;

  IF v_old_date = p_deposit_date THEN
    RETURN v_batch;
  END IF;

  PERFORM set_config(
    'signaturegate.cash_deposit_correction_actor',
    p_actor_id::text,
    true
  );
  PERFORM set_config(
    'signaturegate.cash_deposit_correction_reason',
    btrim(p_reason),
    true
  );

  UPDATE public.cash_deposit_batches
  SET deposit_date = p_deposit_date
  WHERE deposit_batch_id = p_deposit_batch_id
  RETURNING * INTO v_batch;

  PERFORM set_config(
    'signaturegate.cash_deposit_correction_actor',
    '',
    true
  );
  PERFORM set_config(
    'signaturegate.cash_deposit_correction_reason',
    '',
    true
  );

  IF v_sync_status IS NOT NULL THEN
    UPDATE public.cash_deposit_erp_sync
    SET
      status = 'pending',
      last_error = NULL
    WHERE deposit_batch_id = p_deposit_batch_id;
  END IF;

  INSERT INTO public.audit_log (
    actor,
    action,
    entity_type,
    entity_id,
    details
  )
  VALUES (
    public.cash_deposit_actor_email(p_actor_id),
    'cash_deposit_batch.confirmed_date_corrected',
    'cash_deposit_batch',
    p_deposit_batch_id::text,
    jsonb_build_object(
      'old_deposit_date', v_old_date,
      'new_deposit_date', p_deposit_date,
      'reason', btrim(p_reason),
      'erp_sync_status_before', v_sync_status
    )
  );

  RETURN v_batch;
END;
$$;



-- Store provenance, not a second copy of private notes. One decision per historical
-- membership prevents later reruns from undoing an identity edit or clear.
CREATE TABLE IF NOT EXISTS public.member_identity_note_backfill (
  member_id uuid PRIMARY KEY REFERENCES public.members(member_id),
  person_id uuid NOT NULL REFERENCES public.people(person_id),
  outcome text NOT NULL CHECK (outcome IN ('imported','already_present','preserved_edit','blank')),
  processed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE OR REPLACE FUNCTION public.backfill_member_identity_notes()
RETURNS integer LANGUAGE plpgsql SECURITY INVOKER
SET search_path TO 'public','pg_temp' AS $backfill$
DECLARE
  v_person uuid;
  v_member record;
  v_notes text;
  v_chunk text;
  v_edited boolean;
  v_outcome text;
  v_processed integer := 0;
BEGIN
  FOR v_person IN
    SELECT DISTINCT m.person_id FROM public.members m
    WHERE NOT EXISTS (SELECT 1 FROM public.member_identity_note_backfill b WHERE b.member_id=m.member_id)
    ORDER BY m.person_id
  LOOP
    -- Serialize migration reruns with each other and with canonical note edits.
    SELECT p.notes INTO v_notes FROM public.people p WHERE p.person_id=v_person FOR UPDATE;
    SELECT EXISTS (SELECT 1 FROM public.audit_log a
      WHERE a.action='party.notes_updated' AND a.entity_type='individual'
        AND a.entity_id=v_person::text) INTO v_edited;
    FOR v_member IN
      SELECT m.member_id,m.notes FROM public.members m WHERE m.person_id=v_person
      ORDER BY m.created_at,m.member_id FOR SHARE
    LOOP
      IF EXISTS (SELECT 1 FROM public.member_identity_note_backfill b WHERE b.member_id=v_member.member_id) THEN
        CONTINUE;
      END IF;
      v_chunk := 'Member ' || v_member.member_id::text || ': ' || btrim(v_member.notes);
      IF NULLIF(btrim(v_member.notes),'') IS NULL THEN
        v_outcome := 'blank';
      ELSIF v_edited THEN
        -- A prior canonical edit (including clearing notes) takes precedence.
        -- The original source is retained for private operator review.
        v_outcome := 'preserved_edit';
      ELSIF position(v_chunk IN COALESCE(v_notes,'')) > 0 THEN
        v_outcome := 'already_present';
      ELSE
        v_notes := CASE WHEN NULLIF(btrim(v_notes),'') IS NULL THEN v_chunk
          ELSE v_notes || E'\n\n' || v_chunk END;
        UPDATE public.people SET notes=v_notes WHERE person_id=v_person;
        v_outcome := 'imported';
      END IF;
      INSERT INTO public.member_identity_note_backfill(member_id,person_id,outcome)
        VALUES(v_member.member_id,v_person,v_outcome);
      v_processed := v_processed + 1;
    END LOOP;
  END LOOP;
  RETURN v_processed;
END;
$backfill$;
REVOKE ALL ON FUNCTION public.backfill_member_identity_notes() FROM PUBLIC;
COMMENT ON FUNCTION public.backfill_member_identity_notes() IS
  'Operator-only, one-time historical member-note import; preserves canonical edits and original member notes. Review preserved_edit sources privately.';

-- Canonical identity notes functions (also deployed by migration party_identity_notes.sql).
CREATE OR REPLACE FUNCTION public.issue19_party_notes(p_actor_email text,p_party_kind text,p_party_id uuid)
RETURNS TABLE(notes text,can_edit boolean)
LANGUAGE plpgsql STABLE SET search_path TO 'public','pg_temp' AS $$
BEGIN
 IF NOT (public.issue19_has_role(p_actor_email,'directory_manager')
  OR public.issue19_has_role(p_actor_email,'document_reviewer')
  OR public.issue19_has_role(p_actor_email,'donations_reviewer')) THEN RETURN; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.issue19_directory_entries(p_actor_email) d
   WHERE d.party_kind=p_party_kind AND d.party_id=p_party_id) THEN RETURN; END IF;
 IF p_party_kind='individual' THEN
   RETURN QUERY SELECT p.notes,true FROM public.people p WHERE p.person_id=p_party_id;
 ELSIF p_party_kind='organization' THEN
   RETURN QUERY SELECT o.notes,true FROM public.organizations o WHERE o.organization_id=p_party_id;
 END IF;
END; $$;

CREATE OR REPLACE FUNCTION public.issue19_set_party_notes(p_actor_email text,p_party_kind text,p_party_id uuid,p_notes text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path TO 'public','pg_temp' AS $$
DECLARE v_old text; v_new text:=NULLIF(btrim(p_notes),'');
BEGIN
 IF NULLIF(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A reason for changing notes is required'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.issue19_party_notes(p_actor_email,p_party_kind,p_party_id)) THEN
   RAISE EXCEPTION 'Not authorized to edit identity notes';
 END IF;
 IF p_party_kind='individual' THEN
   SELECT p.notes INTO v_old FROM public.people p WHERE p.person_id=p_party_id FOR UPDATE;
   UPDATE public.people SET notes=v_new WHERE person_id=p_party_id;
 ELSIF p_party_kind='organization' THEN
   SELECT o.notes INTO v_old FROM public.organizations o WHERE o.organization_id=p_party_id FOR UPDATE;
   UPDATE public.organizations SET notes=v_new WHERE organization_id=p_party_id;
 ELSE RAISE EXCEPTION 'Invalid party kind'; END IF;
 IF v_old IS NOT DISTINCT FROM v_new THEN RETURN p_party_id; END IF;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES (lower(btrim(p_actor_email)),'party.notes_updated',p_party_kind,p_party_id::text,
 jsonb_build_object('reason',btrim(p_reason),'previous',v_old,'current',v_new));
 RETURN p_party_id;
END; $$;


-- Agreement Type administration (forward migration agreement_type_administration.sql).
CREATE OR REPLACE FUNCTION public.create_agreement_type(
  p_actor_email text,
  p_type_key text,
  p_display_name text,
  p_sort_order integer DEFAULT 100,
  p_active boolean DEFAULT true,
  p_description text DEFAULT NULL
) RETURNS public.agreement_types
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, pg_temp
AS $agreement_type$
DECLARE
  v_key text := lower(btrim(p_type_key));
  v_name text := NULLIF(btrim(p_display_name), '');
  v_actor text := lower(btrim(p_actor_email));
  v_actor_person uuid;
  v_created public.agreement_types;
BEGIN
  IF NOT public.issue19_has_role(v_actor, 'document_reviewer') THEN
    RAISE EXCEPTION 'Document reviewer permission required' USING ERRCODE = '42501';
  END IF;
  IF v_key IS NULL OR v_key !~ '^[a-z][a-z0-9_]{0,63}$' THEN
    RAISE EXCEPTION 'Type key must start with a letter and contain only lowercase letters, digits or underscores (maximum 64 characters)'
      USING ERRCODE = '22023';
  END IF;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'Display name is required' USING ERRCODE = '22023';
  END IF;
  IF p_sort_order IS NULL OR p_active IS NULL THEN
    RAISE EXCEPTION 'Sort order and active state are required' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM public.agreement_types t WHERE lower(btrim(t.type_key)) = v_key) THEN
    RAISE EXCEPTION 'Agreement Type key already exists: %', v_key USING ERRCODE = '23505';
  END IF;
  SELECT a.person_id INTO v_actor_person
    FROM public.person_app_accounts a
    WHERE a.email_normalized = v_actor AND a.status = 'active';
  BEGIN
    INSERT INTO public.agreement_types(type_key, display_name, description, sort_order, active)
    VALUES(v_key, v_name, NULLIF(btrim(p_description), ''), p_sort_order, p_active)
    RETURNING * INTO v_created;
  EXCEPTION WHEN unique_violation THEN
    -- The primary key also prevents competing creators from using the same key.
    RAISE EXCEPTION 'Agreement Type key already exists: %', v_key USING ERRCODE = '23505';
  END;
  INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
  VALUES(v_actor, 'agreement_type.created', 'agreement_type', v_key,
    jsonb_build_object('actor_person_id', v_actor_person,
      'type_key', v_created.type_key, 'display_name', v_created.display_name,
      'description', v_created.description, 'sort_order', v_created.sort_order,
      'active', v_created.active));
  RETURN v_created;
END;
$agreement_type$;

COMMENT ON FUNCTION public.create_agreement_type(text, text, text, integer, boolean, text) IS
  'Creates and audits an Agreement Type atomically; requires a canonical document reviewer account, independent of membership.';

-- Close the transaction opened by the appended ERP synchronization definition.
-- Otherwise psql disconnect would discard this section and later additions.
COMMIT;

-- Canonical application authorization and transitional staff actor references.
-- Canonical account authorization. No role is inferred or granted from legacy flags.
BEGIN;

CREATE OR REPLACE FUNCTION public.application_access(p_actor_email text)
RETURNS TABLE(person_id uuid,member_id uuid,email text,first_name text,last_name text,
 is_document_reviewer boolean,is_donations_reviewer boolean,is_practitioner boolean,
 is_directory_manager boolean,can_intake boolean,can_cash_deposits boolean,
 can_contributor_functions boolean,can_member_functions boolean,
 can_practitioner_admin boolean,can_release boolean)
LANGUAGE sql STABLE SET search_path=public,pg_temp AS $$
SELECT a.person_id,m.member_id,a.email,p.first_name,p.last_name,
 public.issue19_has_role(p_actor_email,'document_reviewer'),
 public.issue19_has_role(p_actor_email,'donations_reviewer'),
 public.issue19_has_role(p_actor_email,'practitioner'),
 public.issue19_has_role(p_actor_email,'directory_manager'),
 public.issue19_has_role(p_actor_email,'document_reviewer') OR public.issue19_has_role(p_actor_email,'donations_reviewer'),
 public.issue19_has_role(p_actor_email,'donations_reviewer'),
 public.issue19_has_role(p_actor_email,'document_reviewer') OR public.issue19_has_role(p_actor_email,'donations_reviewer') OR public.issue19_has_role(p_actor_email,'practitioner'),
 m.member_id IS NOT NULL OR public.issue19_has_role(p_actor_email,'document_reviewer') OR public.issue19_has_role(p_actor_email,'practitioner'),
 public.issue19_has_role(p_actor_email,'document_reviewer'),
 public.issue19_has_role(p_actor_email,'practitioner')
FROM public.person_app_accounts a JOIN public.people p USING(person_id)
LEFT JOIN LATERAL (SELECT member_id FROM public.members
 WHERE person_id=a.person_id AND status='active' ORDER BY created_at DESC,member_id LIMIT 1) m ON true
WHERE a.email_normalized=lower(btrim(p_actor_email)) AND a.status='active';
$$;

CREATE OR REPLACE FUNCTION public.application_member_access(p_actor_email text,p_member_id uuid,p_write boolean DEFAULT false)
RETURNS boolean LANGUAGE sql STABLE SET search_path=public,pg_temp AS $$
SELECT EXISTS(SELECT 1 FROM public.application_access(p_actor_email) a
 JOIN public.members m ON m.member_id=p_member_id AND m.status='active'
 WHERE a.is_document_reviewer OR
 (a.is_practitioner AND EXISTS(SELECT 1 FROM public.member_practitioner_assignments assignment
  WHERE assignment.member_id=m.member_id AND assignment.practitioner_person_id=a.person_id AND assignment.status='active'))
 OR (NOT p_write AND m.person_id=a.person_id));
$$;

CREATE OR REPLACE FUNCTION public.application_require_permission(p_actor_email text,p_permission text,p_member_id uuid DEFAULT NULL)
RETURNS boolean LANGUAGE plpgsql VOLATILE SET search_path=public,pg_temp AS $$
DECLARE a record; allowed boolean;
BEGIN
 SELECT * INTO a FROM public.application_access(p_actor_email);
 IF a.person_id IS NULL THEN RAISE EXCEPTION 'Active canonical application account required'; END IF;
 allowed:=CASE p_permission
  WHEN 'intake' THEN a.can_intake
  WHEN 'intake.participant' THEN a.is_document_reviewer
  WHEN 'intake.contributor' THEN a.is_donations_reviewer
  WHEN 'participant.read' THEN public.application_member_access(p_actor_email,p_member_id,false)
  WHEN 'participant.manage' THEN public.application_member_access(p_actor_email,p_member_id,true)
  WHEN 'participant.review' THEN a.is_document_reviewer AND public.application_member_access(p_actor_email,p_member_id,true)
  WHEN 'practitioners.manage' THEN a.can_practitioner_admin
  WHEN 'contributions.read' THEN a.can_contributor_functions
  WHEN 'contributions.review' THEN a.is_donations_reviewer
  WHEN 'cash_deposits' THEN a.can_cash_deposits
  WHEN 'release' THEN a.can_release
  ELSE false END;
 IF NOT COALESCE(allowed,false) THEN RAISE EXCEPTION 'Permission denied: %',p_permission; END IF;
 RETURN true;
END;
$$;

-- Stable legacy actor UUIDs remain valid references; new staff need no Participant record.
CREATE TABLE IF NOT EXISTS public.application_actor_references(
 actor_id uuid PRIMARY KEY,person_id uuid NOT NULL REFERENCES public.people(person_id));
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.members m JOIN public.people p ON p.person_id=m.member_id
  WHERE m.person_id<>p.person_id) THEN RAISE EXCEPTION 'Conflicting legacy/canonical actor UUID'; END IF;
END $$;
INSERT INTO public.application_actor_references SELECT member_id,person_id FROM public.members ON CONFLICT DO NOTHING;
CREATE OR REPLACE FUNCTION public.sync_application_actor_reference()
RETURNS trigger LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE prior_person uuid; BEGIN
 IF TG_OP='UPDATE' THEN prior_person:=OLD.person_id; END IF;
 IF EXISTS(SELECT 1 FROM public.application_actor_references WHERE actor_id=NEW.member_id AND person_id<>NEW.person_id AND person_id IS DISTINCT FROM prior_person) THEN RAISE EXCEPTION 'Conflicting actor identity reference'; END IF;
 INSERT INTO public.application_actor_references(actor_id,person_id) VALUES(NEW.member_id,NEW.person_id)
 ON CONFLICT(actor_id) DO UPDATE SET person_id=EXCLUDED.person_id;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_members_actor_reference ON public.members;
CREATE TRIGGER trg_members_actor_reference AFTER INSERT OR UPDATE OF person_id ON public.members
 FOR EACH ROW EXECUTE FUNCTION public.sync_application_actor_reference();
DO $$ DECLARE c record; definition text; BEGIN
 FOR c IN SELECT con.oid,con.conname,t.relname FROM pg_constraint con
  JOIN pg_class t ON t.oid=con.conrelid JOIN pg_namespace n ON n.oid=t.relnamespace
  WHERE n.nspname='public' AND t.relname IN ('cash_deposit_batches','cash_deposit_batch_items','cash_deposit_donation_exclusions')
   AND con.contype='f' AND con.confrelid='public.members'::regclass
 LOOP
  definition:=regexp_replace(pg_get_constraintdef(c.oid),'REFERENCES (public\.)?members\(member_id\)',
   'REFERENCES public.application_actor_references(actor_id)');
  IF definition=pg_get_constraintdef(c.oid) THEN RAISE EXCEPTION 'Unsupported actor reference constraint'; END IF;
  EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT %I',c.relname,c.conname);
  EXECUTE format('ALTER TABLE public.%I ADD CONSTRAINT %I %s',c.relname,c.conname,definition);
 END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public.application_actor_email(p_actor_id uuid)
RETURNS text LANGUAGE sql STABLE SET search_path=public,pg_temp AS $$
WITH identities AS (
 SELECT person_id FROM public.application_actor_references WHERE actor_id=p_actor_id
 UNION SELECT person_id FROM public.members WHERE member_id=p_actor_id
 UNION SELECT person_id FROM public.people WHERE person_id=p_actor_id
)
SELECT a.email FROM public.person_app_accounts a JOIN identities i USING(person_id)
 WHERE a.status='active' AND (SELECT count(*) FROM identities)=1
 ORDER BY a.created_at,a.email LIMIT 1;
$$;
CREATE OR REPLACE FUNCTION public.application_cash_actor_id(p_actor_email text)
RETURNS uuid LANGUAGE plpgsql VOLATILE SET search_path=public,pg_temp AS $$
DECLARE id uuid; BEGIN
 PERFORM public.application_require_permission(p_actor_email,'cash_deposits');
 SELECT person_id INTO STRICT id FROM public.application_access(p_actor_email);
 INSERT INTO public.application_actor_references VALUES(id,id) ON CONFLICT DO NOTHING;
 RETURN id;
END $$;
CREATE OR REPLACE FUNCTION public.can_view_donation_financials(p_member_id uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path=public,pg_temp AS $$
SELECT public.issue19_has_role(public.application_actor_email(p_member_id),'donations_reviewer');
$$;
CREATE OR REPLACE FUNCTION public.cash_deposit_actor_email(p_member_id uuid)
RETURNS text LANGUAGE sql STABLE SET search_path=public,pg_temp AS $$
SELECT COALESCE(public.application_actor_email(p_member_id),p_member_id::text);
$$;
CREATE OR REPLACE FUNCTION public.assert_cash_deposit_preparer(p_member_id uuid)
RETURNS void LANGUAGE plpgsql STABLE SET search_path=public,pg_temp AS $$
BEGIN IF NOT public.can_view_donation_financials(p_member_id) THEN
 RAISE EXCEPTION 'An active donations reviewer is required as cash-deposit verifier.'; END IF; END $$;
CREATE OR REPLACE FUNCTION public.assert_cash_deposit_verifier(p_member_id uuid)
RETURNS void LANGUAGE plpgsql STABLE SET search_path=public,pg_temp AS $$
BEGIN IF NOT public.can_view_donation_financials(p_member_id) THEN
 RAISE EXCEPTION 'An active donations reviewer is required as cash-deposit verifier.'; END IF; END $$;

CREATE OR REPLACE VIEW public.application_actor_profiles AS
SELECT r.actor_id AS member_id,p.person_id,p.first_name,p.last_name,
 COALESCE(a.email,m.email) AS email
FROM public.application_actor_references r JOIN public.people p ON p.person_id=r.person_id
LEFT JOIN LATERAL(SELECT email FROM public.person_app_accounts WHERE person_id=r.person_id
 ORDER BY (status='active') DESC,created_at DESC,email LIMIT 1) a ON true
LEFT JOIN public.members m ON m.member_id=r.actor_id;

CREATE OR REPLACE FUNCTION public.application_create_participant(p_actor_email text,p_first_name text,p_last_name text,
 p_email text,p_phone text,p_date_of_birth date DEFAULT NULL)
RETURNS TABLE(member_id uuid,duplicate_blocked boolean)
LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE a record; r record; BEGIN
 PERFORM public.application_require_permission(p_actor_email,'intake.participant');
 SELECT * INTO a FROM public.application_access(p_actor_email);
 SELECT * INTO r FROM public.create_member_from_intake(p_first_name,p_last_name,p_email,p_phone,p_date_of_birth,NULL,false,a.member_id);
 IF r.member_id IS NOT NULL THEN
  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES(lower(btrim(p_actor_email)),'member.created','member',r.member_id::text,jsonb_build_object('actor_person_id',a.person_id));
 END IF;
 RETURN QUERY SELECT r.member_id,r.duplicate_blocked;
END $$;

CREATE OR REPLACE FUNCTION public.application_record_cash(p_actor_email text,p_choice text,p_is_anonymous boolean,
 p_amount_cents integer,p_donated_at timestamptz,p_notes text)
RETURNS public.donations LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE a record; c record; participant uuid; contributor uuid; result public.donations%ROWTYPE;
BEGIN
 SELECT * INTO a FROM public.application_access(p_actor_email);
 IF a.person_id IS NULL OR NOT a.can_contributor_functions THEN RAISE EXCEPTION 'Cash entry requires reviewer or assigned practitioner permission'; END IF;
 IF p_amount_cents IS NULL OR p_amount_cents<=0 THEN RAISE EXCEPTION 'Positive cash amount required'; END IF;
 IF COALESCE(p_is_anonymous,false) THEN
  IF p_choice IS DISTINCT FROM '__anonymous__' OR NOT(a.is_document_reviewer OR a.is_donations_reviewer) THEN RAISE EXCEPTION 'Anonymous cash requires reviewer permission and explicit anonymous selection'; END IF;
 ELSIF p_choice LIKE 'member:%' THEN
  participant:=substring(p_choice FROM 8)::uuid;
  IF NOT a.is_donations_reviewer AND NOT public.application_member_access(p_actor_email,participant,true) THEN RAISE EXCEPTION 'Participant outside permitted cash-entry scope'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.members WHERE member_id=participant AND status='active') THEN RAISE EXCEPTION 'Active Participant required'; END IF;
  contributor:=public.ensure_member_contributor(participant);
 ELSIF p_choice LIKE 'contributor:%' THEN
  contributor:=substring(p_choice FROM 13)::uuid;
  SELECT * INTO c FROM public.contributors WHERE contributor_id=contributor AND status='active';
  IF NOT FOUND THEN RAISE EXCEPTION 'Active Contributor required'; END IF;
  SELECT member_id INTO participant FROM public.members WHERE person_id=c.person_id AND status='active' ORDER BY created_at DESC LIMIT 1;
  IF NOT a.is_donations_reviewer AND NOT public.application_member_access(p_actor_email,participant,true) THEN RAISE EXCEPTION 'Contributor outside permitted cash-entry scope'; END IF;
 ELSE RAISE EXCEPTION 'Select an existing Contributor, Participant, or Anonymous'; END IF;
 INSERT INTO public.donations(contributor_id,member_id,donor_kind,provider,amount_cents,currency,donated_at,notes,status,facilitator_id)
 VALUES(contributor,participant,CASE WHEN COALESCE(p_is_anonymous,false) THEN 'anonymous' ELSE 'identified' END,
  'cash',p_amount_cents,'USD',COALESCE(p_donated_at,now()),NULLIF(btrim(p_notes),''),'pending_review',a.member_id)
 RETURNING * INTO result;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(p_actor_email)),'donation.cash.created','donation',result.donation_id::text,
  jsonb_build_object('actor_person_id',a.person_id,'member_id',participant,'contributor_id',contributor,'donor_kind',result.donor_kind));
 RETURN result;
END $$;

-- Legacy cash entry contracts delegate to the same canonical policy.
CREATE OR REPLACE FUNCTION public.record_cash_donation_identity(p_choice text,p_is_anonymous boolean,p_amount_cents integer,p_donated_at timestamptz,p_notes text,p_facilitator_id uuid)
RETURNS public.donations LANGUAGE plpgsql SET search_path=public,pg_temp AS $$ BEGIN
 RETURN public.application_record_cash(public.application_actor_email(p_facilitator_id),p_choice,p_is_anonymous,p_amount_cents,p_donated_at,p_notes);
END $$;
CREATE OR REPLACE FUNCTION public.record_cash_donation_for_contributor(p_contributor_id uuid,p_is_anonymous boolean,p_amount_cents integer,p_donated_at timestamptz,p_notes text,p_facilitator_id uuid)
RETURNS public.donations LANGUAGE plpgsql SET search_path=public,pg_temp AS $$ BEGIN
 RETURN public.application_record_cash(public.application_actor_email(p_facilitator_id),
 CASE WHEN p_is_anonymous THEN '__anonymous__' ELSE 'contributor:'||p_contributor_id::text END,p_is_anonymous,p_amount_cents,p_donated_at,p_notes);
END $$;
CREATE OR REPLACE FUNCTION public.record_cash_donation(p_member_id uuid,p_is_anonymous boolean,p_amount_cents integer,p_donated_at timestamptz,p_notes text,p_facilitator_id uuid)
RETURNS public.donations LANGUAGE plpgsql SET search_path=public,pg_temp AS $$ BEGIN
 RETURN public.application_record_cash(public.application_actor_email(p_facilitator_id),
 CASE WHEN p_is_anonymous THEN '__anonymous__' ELSE 'member:'||p_member_id::text END,p_is_anonymous,p_amount_cents,p_donated_at,p_notes);
END $$;

CREATE OR REPLACE VIEW public.cash_deposit_batch_tally AS
SELECT
  b.deposit_batch_id,
  b.status,
  b.created_at AS batch_created_at,
  b.updated_at AS batch_updated_at,
  b.deposit_date,
  b.deposit_slip_number,
  b.destination_bank_account,
  b.preparer_id,
  prep.email AS preparer_email,
  b.prepared_by,
  b.prepared_at,
  b.verifier_id,
  ver.email AS verifier_email,
  b.confirmed_at,
  b.cancelled_at,
  b.cancelled_by,
  b.expected_amount_cents,
  b.actual_amount_cents,
  count(i.deposit_batch_item_id) OVER (
    PARTITION BY b.deposit_batch_id
  ) AS item_count,
  COALESCE(
    sum(i.amount_cents) OVER (
      PARTITION BY b.deposit_batch_id
    ),
    0
  ) AS item_total_cents,
  i.deposit_batch_item_id,
  i.created_at AS item_created_at,
  i.donation_id,
  i.amount_cents AS item_amount_cents,
  d.donated_at,
  d.currency,
  d.donor_kind,
  d.member_id,
  d.contributor_id,
  d.notes AS donation_notes
FROM public.cash_deposit_batches b
LEFT JOIN public.cash_deposit_batch_items i
  ON i.deposit_batch_id = b.deposit_batch_id
 AND i.removed_at IS NULL
LEFT JOIN public.application_actor_profiles prep
  ON prep.member_id = b.preparer_id
LEFT JOIN public.application_actor_profiles ver
  ON ver.member_id = b.verifier_id
LEFT JOIN public.donations d
  ON d.donation_id = i.donation_id;

CREATE OR REPLACE VIEW public.cash_deposit_batch_print AS
SELECT
  b.deposit_batch_id,
  b.status,
  b.created_at AS batch_created_at,
  b.updated_at AS batch_updated_at,
  b.deposit_date,
  b.deposit_slip_number,
  b.destination_bank_account,
  b.preparer_id,
  prep.email AS preparer_email,
  b.prepared_by,
  b.prepared_at,
  b.verifier_id,
  ver.email AS verifier_email,
  b.confirmed_at,
  b.cancelled_at,
  b.cancelled_by,
  b.expected_amount_cents,
  b.actual_amount_cents,
  b.notes AS batch_notes,
  i.deposit_batch_item_id,
  i.created_at AS item_added_at,
  i.donation_id,
  i.amount_cents AS item_amount_cents,
  d.donated_at,
  d.currency,
  d.donor_kind,
  d.provider_reference,
  d.notes AS donation_notes,
  d.review_notes,
  cp.display_name AS donor_name,
  cp.first_name AS donor_first_name,
  cp.last_name AS donor_last_name,
  cp.organization_name AS donor_organization_name
FROM public.cash_deposit_batches b
JOIN public.cash_deposit_batch_items i
  ON i.deposit_batch_id = b.deposit_batch_id
 AND i.removed_at IS NULL
JOIN public.donations d
  ON d.donation_id = i.donation_id
LEFT JOIN public.contributor_profiles cp
  ON cp.contributor_id = d.contributor_id
LEFT JOIN public.application_actor_profiles prep
  ON prep.member_id = b.preparer_id
LEFT JOIN public.application_actor_profiles ver
  ON ver.member_id = b.verifier_id
WHERE b.status IN ('prepared', 'confirmed');

CREATE OR REPLACE FUNCTION public.application_review_donation(p_actor_email text,p_donation_id uuid,p_new_status text,p_review_notes text DEFAULT NULL::text) RETURNS public.donations
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_donation public.donations%ROWTYPE;
  p_reviewer_id uuid;
BEGIN
  PERFORM public.application_require_permission(p_actor_email,'contributions.review');
  SELECT member_id INTO p_reviewer_id FROM public.application_access(p_actor_email);

  SELECT * INTO v_donation
  FROM public.donations d
  WHERE d.donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % was not found.', p_donation_id;
  END IF;

  IF v_donation.status <> 'pending_review' THEN
    RAISE EXCEPTION 'Donation % is %, not pending_review.', p_donation_id, v_donation.status;
  END IF;

  IF v_donation.provider = 'cash' THEN
    IF v_donation.donor_kind NOT IN ('identified', 'anonymous') THEN
      RAISE EXCEPTION 'Cash donation % has invalid donor identity.', p_donation_id;
    END IF;
    IF v_donation.amount_cents IS NULL OR v_donation.amount_cents <= 0 THEN
      RAISE EXCEPTION 'Cash donation % must have a positive amount.', p_donation_id;
    END IF;
    IF p_new_status IS NULL OR p_new_status NOT IN ('verified', 'rejected') THEN
      RAISE EXCEPTION 'Cash review status must be verified or rejected.';
    END IF;
  ELSE
    IF v_donation.donor_kind <> 'unresolved'
      OR v_donation.contributor_id IS NOT NULL
      OR v_donation.member_id IS NOT NULL
      OR p_new_status IS DISTINCT FROM 'ignored'
    THEN
      RAISE EXCEPTION 'Only unresolved provider donations may be ignored through this action.';
    END IF;
  END IF;

  UPDATE public.donations
  SET
    status = p_new_status,
    reviewer_id = p_reviewer_id,
    reviewed_at = now(),
    review_notes = NULLIF(btrim(p_review_notes), '')
  WHERE donation_id = p_donation_id
  RETURNING * INTO v_donation;

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES(lower(btrim(p_actor_email)),'donation.'||p_new_status,'donation',p_donation_id::text,
   jsonb_build_object('actor_person_id',(SELECT person_id FROM public.application_access(p_actor_email)),'status',p_new_status));
  RETURN v_donation;
END;
$$;
CREATE OR REPLACE FUNCTION public.review_pending_donation(p_donation_id uuid,p_reviewer_id uuid,p_new_status text,p_review_notes text DEFAULT NULL)
RETURNS public.donations LANGUAGE plpgsql SET search_path=public,pg_temp AS $$ BEGIN
 RETURN public.application_review_donation(public.application_actor_email(p_reviewer_id),p_donation_id,p_new_status,p_review_notes);
END $$;

CREATE OR REPLACE FUNCTION public.application_link_capacities(p_actor_email text,p_contributor_id uuid,p_member_id uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE a record; id uuid; BEGIN
 SELECT * INTO a FROM public.application_access(p_actor_email);
 IF NOT(a.is_document_reviewer AND a.is_donations_reviewer AND a.is_directory_manager) THEN RAISE EXCEPTION 'Capacity linking requires all three administration permissions'; END IF;
 IF NULLIF(btrim(p_reason),'') IS NULL OR NOT EXISTS(SELECT 1 FROM public.contributors c JOIN public.members m ON m.person_id=c.person_id
  WHERE c.contributor_id=p_contributor_id AND m.member_id=p_member_id AND c.status='active' AND m.status='active') THEN RAISE EXCEPTION 'Same canonical identity, active capacities and reason required'; END IF;
 SELECT contributor_member_link_id INTO id FROM public.contributor_member_links WHERE contributor_id=p_contributor_id AND member_id=p_member_id AND status='active';
 IF id IS NOT NULL THEN RETURN id; END IF;
 INSERT INTO public.contributor_member_links(contributor_id,member_id,linked_by,link_reason)
 VALUES(p_contributor_id,p_member_id,a.member_id,btrim(p_reason)) RETURNING contributor_member_link_id INTO id;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(p_actor_email)),'contributor.member_linked','contributor_member_link',id::text,jsonb_build_object('actor_person_id',a.person_id,'reason',btrim(p_reason)));
 RETURN id;
END $$;

CREATE OR REPLACE FUNCTION public.application_review_agreement(p_actor_email text,p_agreement_id uuid,p_status text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE a record; participant uuid; BEGIN
 SELECT member_id INTO participant FROM public.member_agreements WHERE member_agreement_id=p_agreement_id FOR UPDATE;
 PERFORM public.application_require_permission(p_actor_email,'participant.review',participant);
 IF p_status NOT IN ('signed','rejected') OR NULLIF(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'Reviewed status and reason required'; END IF;
 SELECT * INTO a FROM public.application_access(p_actor_email);
 UPDATE public.member_agreements SET status=p_status,reviewer_id=a.member_id,reviewed_at=now(),review_notes=btrim(p_reason) WHERE member_agreement_id=p_agreement_id;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(p_actor_email)),'member_agreement.'||p_status,'member_agreement',p_agreement_id::text,jsonb_build_object('member_id',participant,'actor_person_id',a.person_id,'reason',btrim(p_reason)));
 RETURN p_agreement_id;
END $$;
COMMIT;

-- Canonical provider donation review and audited identity correction.
-- Canonical provider review. Requires application_authorization.sql.

CREATE OR REPLACE FUNCTION public.application_provider_identity_candidates(p_actor_email text,p_donation_id uuid)
RETURNS TABLE(person_id uuid,organization_id uuid)
LANGUAGE plpgsql STABLE SET search_path=public,pg_temp AS $$
DECLARE payload jsonb; email_value text; phone_value text; provider_value text; identity_value text;
BEGIN
 PERFORM public.application_require_permission(p_actor_email,'contributions.review');
 SELECT d.provider INTO provider_value FROM public.donations d WHERE d.donation_id=p_donation_id;
 payload:=COALESCE(public.donation_provider_payload(p_donation_id),'{}'::jsonb);
 email_value:=NULLIF(lower(btrim(COALESCE(payload->>'email',payload#>>'{donor,email}',payload#>>'{supporter,email}',payload#>>'{payer,email}',payload#>>'{customer,email}'))),'');
 phone_value:=NULLIF(public.normalize_us_phone(COALESCE(payload->>'phone',payload#>>'{donor,phone}',payload#>>'{supporter,phone}',payload#>>'{payer,phone}',payload#>>'{customer,phone}')),'');
 identity_value:=NULLIF(btrim(COALESCE(payload->>'contact_id',payload#>>'{donor,id}',payload#>>'{supporter,id}',payload#>>'{customer,id}')),'');
 RETURN QUERY
 SELECT c.person_id,c.organization_id FROM public.contributors c
 JOIN public.contributor_external_identities i USING(contributor_id)
 WHERE lower(btrim(i.provider))=provider_value AND btrim(i.provider_identity)=identity_value
 UNION
 SELECT c.person_id,c.organization_id FROM public.contributors c JOIN public.contributor_emails e USING(contributor_id)
 WHERE e.email_normalized=email_value AND e.status='active'
 UNION
 SELECT c.person_id,c.organization_id FROM public.contributors c JOIN public.contributor_phones p USING(contributor_id)
 WHERE p.phone_normalized=phone_value AND p.status='active'
 UNION
 SELECT m.person_id,NULL::uuid FROM public.members m WHERE lower(btrim(m.email))=email_value OR NULLIF(public.normalize_us_phone(m.phone),'')=phone_value
 UNION
 SELECT m.person_id,NULL::uuid FROM public.members m JOIN public.member_emails e USING(member_id)
 WHERE e.email_normalized=email_value AND e.status='active'
 UNION
 SELECT m.person_id,NULL::uuid FROM public.members m JOIN public.member_phones p USING(member_id)
 WHERE p.phone_normalized=phone_value AND p.status='active';
END $$;

CREATE OR REPLACE FUNCTION public.match_contributor_identity(p_provider text,p_provider_identity text DEFAULT NULL,p_email text DEFAULT NULL,p_phone text DEFAULT NULL)
RETURNS TABLE(contributor_id uuid,member_id uuid,match_method text,match_score integer)
LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE email_value text:=NULLIF(lower(btrim(p_email)),''); phone_value text:=NULLIF(public.normalize_us_phone(p_phone),'');
 identity_value text:=NULLIF(btrim(p_provider_identity),''); chosen_id uuid; chosen_member uuid; chosen_person uuid; chosen_org uuid; chosen_method text; chosen_score integer; candidate_count integer;
BEGIN
 IF identity_value IS NOT NULL THEN
  SELECT i.contributor_id INTO chosen_id FROM public.contributor_external_identities i JOIN public.contributors c USING(contributor_id)
  WHERE lower(btrim(i.provider))=lower(btrim(p_provider)) AND btrim(i.provider_identity)=identity_value AND i.status='active' AND c.status='active';
  IF chosen_id IS NOT NULL THEN chosen_method:='provider_identity';chosen_score:=120;
  ELSIF EXISTS(SELECT 1 FROM public.contributor_external_identities i WHERE lower(btrim(i.provider))=lower(btrim(p_provider)) AND btrim(i.provider_identity)=identity_value) THEN
   RETURN; -- Historical binding requires explicit review, not a new contact fallback.
  END IF;
 END IF;
 IF chosen_id IS NULL THEN
  WITH candidates AS (
   SELECT c.person_id,c.organization_id,'contributor_email'::text method,100 score
    FROM public.contributors c JOIN public.contributor_emails e USING(contributor_id)
    WHERE c.status='active' AND e.status='active' AND e.email_normalized=email_value
   UNION ALL
   SELECT c.person_id,c.organization_id,'contributor_phone',85
    FROM public.contributors c JOIN public.contributor_phones p USING(contributor_id)
    WHERE c.status='active' AND p.status='active' AND p.phone_normalized=phone_value
   UNION ALL
   SELECT m.person_id,NULL::uuid,'member_email',95 FROM public.members m
    WHERE m.status='active' AND (lower(btrim(m.email))=email_value OR EXISTS(SELECT 1 FROM public.member_emails e WHERE e.member_id=m.member_id AND e.status='active' AND e.email_normalized=email_value))
   UNION ALL
   SELECT m.person_id,NULL::uuid,'member_phone',80 FROM public.members m
    WHERE m.status='active' AND (NULLIF(public.normalize_us_phone(m.phone),'')=phone_value OR EXISTS(SELECT 1 FROM public.member_phones p WHERE p.member_id=m.member_id AND p.status='active' AND p.phone_normalized=phone_value))
  ), parties AS (SELECT DISTINCT person_id,organization_id FROM candidates)
  SELECT (SELECT count(*) FROM parties),c.person_id,c.organization_id,c.method,c.score
  INTO candidate_count,chosen_person,chosen_org,chosen_method,chosen_score
  FROM candidates c ORDER BY c.score DESC LIMIT 1;
  IF COALESCE(candidate_count,0)<>1 THEN RETURN; END IF;
  SELECT c.contributor_id INTO chosen_id FROM public.contributors c WHERE c.status='active'
   AND ((chosen_person IS NOT NULL AND c.person_id=chosen_person) OR (chosen_org IS NOT NULL AND c.organization_id=chosen_org));
  IF chosen_id IS NULL AND chosen_person IS NOT NULL THEN
   SELECT m.member_id INTO chosen_member FROM public.members m WHERE m.person_id=chosen_person AND m.status='active' ORDER BY m.created_at DESC,m.member_id LIMIT 1;
   IF chosen_member IS NOT NULL THEN chosen_id:=public.ensure_member_contributor(chosen_member); END IF;
  END IF;
 END IF;
 IF chosen_id IS NULL THEN RETURN; END IF;
 SELECT m.member_id INTO chosen_member FROM public.members m JOIN public.contributors c ON c.person_id=m.person_id
  WHERE c.contributor_id=chosen_id AND m.status='active' ORDER BY m.created_at DESC,m.member_id LIMIT 1;
 contributor_id:=chosen_id;member_id:=chosen_member;match_method:=chosen_method;match_score:=chosen_score;RETURN NEXT;
END $$;

CREATE OR REPLACE FUNCTION public.create_contributor_from_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_contributor_type text DEFAULT 'individual'::text, p_organization_name text DEFAULT NULL::text, p_review_notes text DEFAULT NULL::text) RETURNS public.contributors
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_payload jsonb;
  v_first_name text;
  v_last_name text;
  v_email text;
  v_organization_name text;
  v_display_name text;
  v_contributor public.contributors%ROWTYPE;
  actor record;
  v_person_id uuid;
  v_organization_id uuid;
BEGIN
  SELECT * INTO actor FROM public.application_access(public.application_actor_email(p_reviewer_id));
  PERFORM public.application_require_permission(actor.email,'contributions.review');
  IF p_contributor_type NOT IN ('individual', 'organization') THEN
    RAISE EXCEPTION 'Contributor type must be individual or organization.';
  END IF;

  PERFORM 1
  FROM public.donations d
  WHERE d.donation_id = p_donation_id
    AND d.provider <> 'cash'
    AND d.donor_kind = 'unresolved'
    AND d.status = 'pending_review'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Only an unresolved provider donation can create a contributor.';
  END IF;

  -- Serialize reviewed identity creation with contact/provider binding mutations.
  LOCK TABLE public.members,public.people,public.member_emails,public.member_phones,
    public.contributors,public.organizations,public.contributor_emails,
    public.contributor_phones,public.contributor_external_identities
    IN SHARE ROW EXCLUSIVE MODE;
  IF EXISTS(SELECT 1 FROM public.application_provider_identity_candidates(actor.email,p_donation_id)) THEN
    RAISE EXCEPTION 'Existing or ambiguous identity requires explicit existing-party resolution; no new identity was created.';
  END IF;

  v_payload := COALESCE(public.donation_provider_payload(p_donation_id), '{}'::jsonb);
  v_first_name := NULLIF(btrim(COALESCE(
    v_payload->>'first_name',
    v_payload #>> '{donor,first_name}',
    v_payload #>> '{supporter,first_name}'
  )), '');
  v_last_name := NULLIF(btrim(COALESCE(
    v_payload->>'last_name',
    v_payload #>> '{donor,last_name}',
    v_payload #>> '{supporter,last_name}'
  )), '');
  v_email := NULLIF(lower(btrim(COALESCE(
    v_payload->>'email',
    v_payload #>> '{donor,email}',
    v_payload #>> '{supporter,email}'
  ))), '');
  v_organization_name := NULLIF(btrim(COALESCE(
    p_organization_name,
    v_payload->>'organization_name',
    v_payload->>'company_name',
    v_payload->>'company',
    v_payload->>'business_name',
    v_payload #>> '{donor,company}',
    v_payload #>> '{supporter,company}'
  )), '');

  IF p_contributor_type = 'organization' AND v_organization_name IS NULL THEN
    RAISE EXCEPTION
      'The provider payload has no organization name; enter or correct it before creating an organization contributor.';
  END IF;

  v_display_name := CASE
    WHEN p_contributor_type = 'organization' THEN v_organization_name
    ELSE COALESCE(
      NULLIF(btrim(concat_ws(' ', v_first_name, v_last_name)), ''),
      v_email
    )
  END;

  IF v_display_name IS NULL THEN
    RAISE EXCEPTION 'The provider payload does not contain enough contributor identity.';
  END IF;

  IF p_contributor_type = 'individual' THEN
    INSERT INTO public.people (display_name, first_name, last_name)
    VALUES (v_display_name, v_first_name, v_last_name)
    RETURNING person_id INTO v_person_id;
  ELSE
    INSERT INTO public.organizations (organization_name)
    VALUES (v_organization_name)
    RETURNING organization_id INTO v_organization_id;
  END IF;
  INSERT INTO public.contributors
    (contributor_type, person_id, organization_id, status, source, notes)
  VALUES (p_contributor_type, v_person_id, v_organization_id, 'active',
    'givebutter_review', 'Created from pending donation ' || p_donation_id::text)
  RETURNING * INTO v_contributor;

  PERFORM public.resolve_pending_donation(
    p_donation_id,
    p_reviewer_id,
    v_contributor.contributor_id,
    p_review_notes
  );

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES(lower(btrim(actor.email)),'contributor.created_from_donation','contributor',v_contributor.contributor_id::text,
    jsonb_build_object('donation_id',p_donation_id,'contributor_type',p_contributor_type,'actor_person_id',actor.person_id));

  RETURN v_contributor;
END;
$$;

CREATE OR REPLACE FUNCTION public.resolve_pending_donation(p_donation_id uuid, p_reviewer_id uuid, p_contributor_id uuid, p_review_notes text DEFAULT NULL::text) RETURNS public.donations
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_donation public.donations%ROWTYPE;
  v_member_id uuid;
  actor record;
BEGIN
  SELECT * INTO actor FROM public.application_access(public.application_actor_email(p_reviewer_id));
  PERFORM public.application_require_permission(actor.email,'contributions.review');
  IF p_contributor_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.contributors c
    WHERE c.contributor_id = p_contributor_id
      AND c.status = 'active'
  ) THEN
    RAISE EXCEPTION 'An active contributor is required.';
  END IF;

  SELECT *
  INTO v_donation
  FROM public.donations d
  WHERE d.donation_id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation % was not found.', p_donation_id;
  END IF;

  IF v_donation.provider = 'cash'
    OR v_donation.donor_kind <> 'unresolved'
    OR v_donation.status <> 'pending_review'
  THEN
    RAISE EXCEPTION 'Only an unresolved provider donation can be assigned.';
  END IF;

  PERFORM 1 FROM public.contributors c WHERE c.contributor_id=p_contributor_id AND c.status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'An active contributor is required.'; END IF;
  SELECT m.member_id INTO v_member_id FROM public.members m JOIN public.contributors c ON c.person_id=m.person_id
    WHERE c.contributor_id=p_contributor_id AND m.status='active' ORDER BY m.created_at DESC,m.member_id LIMIT 1;

  UPDATE public.donations d
  SET
    contributor_id = p_contributor_id,
    member_id = v_member_id,
    donor_kind = 'identified',
    status = 'verified',
    reviewer_id = actor.member_id,
    reviewed_at = now(),
    review_notes = NULLIF(btrim(p_review_notes), '')
  WHERE d.donation_id = p_donation_id
  RETURNING * INTO v_donation;

  IF EXISTS (
    SELECT 1 FROM public.contributor_external_identities i
    WHERE lower(btrim(i.provider))=lower(btrim(v_donation.provider))
      AND btrim(i.provider_identity)=NULLIF(btrim(COALESCE(
        public.donation_provider_payload(p_donation_id)->>'contact_id',
        public.donation_provider_payload(p_donation_id)#>>'{donor,id}',
        public.donation_provider_payload(p_donation_id)#>>'{supporter,id}',
        public.donation_provider_payload(p_donation_id)#>>'{customer,id}')),'')
      AND i.contributor_id<>p_contributor_id
  ) THEN RAISE EXCEPTION 'Provider identity already belongs to another contributor.'; END IF;

  PERFORM public.add_donation_payload_to_contributor(
    p_contributor_id,
    p_donation_id,
    v_donation.provider || '_review'
  );

  INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
  VALUES(lower(btrim(actor.email)),'donation.contributor_resolved','donation',p_donation_id::text,
    jsonb_build_object('contributor_id',p_contributor_id,'member_id',v_member_id,'actor_person_id',actor.person_id,'review_notes',NULLIF(btrim(p_review_notes),'')));

  RETURN v_donation;
END;
$$;

CREATE OR REPLACE FUNCTION public.resolve_pending_donation_choice(p_donation_id uuid, p_reviewer_id uuid, p_choice text, p_review_notes text DEFAULT NULL::text) RETURNS public.donations
    LANGUAGE plpgsql
    SET search_path TO 'public', 'pg_temp'
    AS $$
DECLARE
  v_contributor_id uuid;
  v_kind text;
  v_donation public.donations%ROWTYPE;
BEGIN
  PERFORM public.application_require_permission(public.application_actor_email(p_reviewer_id),'contributions.review');
  IF p_choice LIKE 'contributor:%' THEN
    v_contributor_id := substring(p_choice FROM 13)::uuid;
  ELSIF p_choice LIKE 'member:%' THEN
    IF NOT EXISTS(SELECT 1 FROM public.members WHERE member_id=substring(p_choice FROM 8)::uuid AND status='active') THEN RAISE EXCEPTION 'An active Participant is required.'; END IF;
    v_contributor_id := public.ensure_member_contributor(substring(p_choice FROM 8)::uuid);
  ELSIF p_choice IN ('__new_individual__', '__new_organization__') THEN
    v_kind := CASE
      WHEN p_choice = '__new_organization__' THEN 'organization'
      ELSE 'individual'
    END;

    SELECT c.contributor_id
    INTO v_contributor_id
    FROM public.create_contributor_from_pending_donation(
      p_donation_id,
      p_reviewer_id,
      v_kind,
      NULL,
      p_review_notes
    ) c;
  ELSE
    RAISE EXCEPTION 'Unsupported contributor resolution choice.';
  END IF;

  IF p_choice IN ('__new_individual__', '__new_organization__') THEN
    SELECT * INTO v_donation
    FROM public.donations d
    WHERE d.donation_id = p_donation_id;

    RETURN v_donation;
  END IF;

  RETURN public.resolve_pending_donation(
    p_donation_id,
    p_reviewer_id,
    v_contributor_id,
    p_review_notes
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.create_member_from_pending_donation(p_donation_id uuid,p_reviewer_id uuid,p_review_notes text DEFAULT NULL)
RETURNS public.members LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE actor record; payload jsonb; contributor public.contributors%ROWTYPE; member public.members%ROWTYPE;
 first_value text; last_value text; email_value text; phone_value text; address_value jsonb; address_complete boolean; contact_count integer;
BEGIN
 SELECT * INTO actor FROM public.application_access(public.application_actor_email(p_reviewer_id));
 PERFORM public.application_require_permission(actor.email,'contributions.review');
 PERFORM public.application_require_permission(actor.email,'intake.participant');
 IF NOT actor.is_directory_manager THEN RAISE EXCEPTION 'Directory Manager permission is required for dual-capacity enrollment.'; END IF;
 payload:=COALESCE(public.donation_provider_payload(p_donation_id),'{}'::jsonb);
 first_value:=NULLIF(btrim(COALESCE(payload->>'first_name',payload#>>'{donor,first_name}',payload#>>'{supporter,first_name}')), '');
 last_value:=NULLIF(btrim(COALESCE(payload->>'last_name',payload#>>'{donor,last_name}',payload#>>'{supporter,last_name}')), '');
 email_value:=NULLIF(lower(btrim(COALESCE(payload->>'email',payload#>>'{donor,email}',payload#>>'{supporter,email}',payload#>>'{payer,email}',payload#>>'{customer,email}'))), '');
 phone_value:=NULLIF(btrim(COALESCE(payload->>'phone',payload#>>'{donor,phone}',payload#>>'{supporter,phone}',payload#>>'{payer,phone}',payload#>>'{customer,phone}')), '');
 address_value:=COALESCE(payload->'address','{}'::jsonb);
 address_complete:=NULLIF(btrim(COALESCE(address_value->>'address_1',address_value->>'line1',address_value->>'street',address_value->>'street_address')),'') IS NOT NULL
   AND NULLIF(btrim(address_value->>'city'),'') IS NOT NULL
   AND NULLIF(btrim(COALESCE(address_value->>'state',address_value->>'province')),'') IS NOT NULL
   AND NULLIF(btrim(COALESCE(address_value->>'postal_code',address_value->>'zipcode',address_value->>'zip')),'') IS NOT NULL;
 IF first_value IS NULL OR last_value IS NULL THEN RAISE EXCEPTION 'Participant first and last names are required; complete Intake before resolving this donation.'; END IF;
 IF email_value IS NOT NULL AND email_value !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN RAISE EXCEPTION 'A valid contact email is required; complete Intake before resolving this donation.'; END IF;
 contact_count:=(email_value IS NOT NULL)::integer + (NULLIF(public.normalize_us_phone(phone_value),'') IS NOT NULL)::integer + address_complete::integer;
 IF contact_count<2 THEN RAISE EXCEPTION 'Two contact methods are required; complete Intake before resolving this donation.'; END IF;
 contributor:=public.create_contributor_from_pending_donation(p_donation_id,p_reviewer_id,'individual',NULL,p_review_notes);
 -- Enroll the existing newly-created human identity; never create/merge another person.
 INSERT INTO public.members(person_id,email,phone,status,is_facilitator,is_document_reviewer,is_donations_reviewer,created_by_facilitator_id)
 VALUES(contributor.person_id,email_value,phone_value,'active',false,false,false,actor.member_id) RETURNING * INTO member;
 INSERT INTO public.contributor_member_links(contributor_id,member_id,status,linked_by,link_reason)
 VALUES(contributor.contributor_id,member.member_id,'active',actor.member_id,'Explicit dual-capacity enrollment during provider review');
 INSERT INTO public.member_emails(member_id,email,is_primary,is_verified,source)
 SELECT member.member_id,e.email,e.is_primary,e.is_verified,'contributor_promotion' FROM public.contributor_emails e
 WHERE e.contributor_id=contributor.contributor_id AND e.status='active';
 INSERT INTO public.member_phones(member_id,phone,is_primary,is_verified,source)
 SELECT member.member_id,p.phone,p.is_primary,p.is_verified,'contributor_promotion' FROM public.contributor_phones p
 WHERE p.contributor_id=contributor.contributor_id AND p.status='active';
 PERFORM public.upsert_member_address(member.member_id,a.address_1,COALESCE(NULLIF(a.address_type,''),'home'),a.address_2,a.city,a.state,a.postal_code,a.country,a.is_primary,'contributor_promotion',NULL)
 FROM public.contributor_addresses a WHERE a.contributor_id=contributor.contributor_id AND a.status='active';
 UPDATE public.donations SET member_id=member.member_id WHERE donation_id=p_donation_id;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(actor.email)),'donation.member_created','donation',p_donation_id::text,jsonb_build_object('member_id',member.member_id,'contributor_id',contributor.contributor_id,'person_id',contributor.person_id,'actor_person_id',actor.person_id));
 RETURN member;
END $$;

CREATE OR REPLACE FUNCTION public.application_resolve_provider_choice(p_actor_email text,p_donation_id uuid,p_choice text,p_review_notes text DEFAULT NULL)
RETURNS public.donations LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE actor record;
BEGIN
 PERFORM public.application_require_permission(p_actor_email,'contributions.review');
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 RETURN public.resolve_pending_donation_choice(p_donation_id,actor.person_id,p_choice,p_review_notes);
END $$;

CREATE OR REPLACE FUNCTION public.application_create_participant_from_donation(p_actor_email text,p_donation_id uuid,p_review_notes text DEFAULT NULL,p_subscribe boolean DEFAULT false)
RETURNS public.members LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE actor record; member public.members%ROWTYPE;
BEGIN
 PERFORM public.application_require_permission(p_actor_email,'contributions.review');
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 member:=public.create_member_from_pending_donation(p_donation_id,actor.person_id,p_review_notes);
 UPDATE public.member_emails SET mailing_subscription_status=CASE WHEN COALESCE(p_subscribe,false) THEN 'subscribed' ELSE 'not_subscribed' END,
  mailing_subscription_source='givebutter_create_member' WHERE member_id=member.member_id AND status='active';
 RETURN member;
END $$;

CREATE OR REPLACE FUNCTION public.application_reassign_donation(p_actor_email text,p_donation_id uuid,p_choice text,p_reason text)
RETURNS public.donations LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE donation public.donations%ROWTYPE; old_contributor uuid; old_member uuid; target_id uuid; target_member uuid; actor record;
BEGIN
 PERFORM public.application_require_permission(p_actor_email,'contributions.review');
 IF NULLIF(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'A reason is required for donation reassignment.'; END IF;
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 SELECT * INTO donation FROM public.donations WHERE donation_id=p_donation_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Donation was not found.'; END IF;
 IF donation.donor_kind='unresolved' THEN RAISE EXCEPTION 'Resolve the pending provider donation before reassigning it.'; END IF;
 IF EXISTS(SELECT 1 FROM public.cash_deposit_batch_items WHERE donation_id=p_donation_id AND removed_at IS NULL) THEN
  RAISE EXCEPTION 'A donation in an active deposit batch cannot be reassigned.';
 END IF;
 IF p_choice LIKE 'contributor:%' THEN target_id:=substring(p_choice FROM 13)::uuid;
 ELSIF p_choice LIKE 'member:%' THEN
  IF NOT EXISTS(SELECT 1 FROM public.members WHERE member_id=substring(p_choice FROM 8)::uuid AND status='active') THEN RAISE EXCEPTION 'An active Participant is required.'; END IF;
  target_id:=public.ensure_member_contributor(substring(p_choice FROM 8)::uuid);
 ELSE RAISE EXCEPTION 'Select an existing active contributor or Participant.'; END IF;
 PERFORM 1 FROM public.contributors WHERE contributor_id=target_id AND status='active' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'An active contributor is required.'; END IF;
 IF target_id IS NOT DISTINCT FROM donation.contributor_id THEN RAISE EXCEPTION 'Donation is already assigned to this contributor.'; END IF;
 SELECT m.member_id INTO target_member FROM public.members m JOIN public.contributors c ON c.person_id=m.person_id
 WHERE c.contributor_id=target_id AND m.status='active' ORDER BY m.created_at DESC,m.member_id LIMIT 1;
 old_contributor:=donation.contributor_id;old_member:=donation.member_id;
 UPDATE public.donations SET contributor_id=target_id,member_id=target_member,donor_kind='identified'
 WHERE donation_id=p_donation_id RETURNING * INTO donation;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(actor.email)),'donation.reassigned','donation',p_donation_id::text,jsonb_build_object('from_contributor_id',old_contributor,'from_member_id',old_member,
  'to_contributor_id',target_id,'to_member_id',target_member,'reason',btrim(p_reason),'actor_person_id',actor.person_id));
 -- A single-transaction correction does not move provider bindings or merge identities.
 RETURN donation;
END $$;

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

-- Explicit company contact-person administration.
-- Explicit company-to-person relationships; no capacity, permission or contact inheritance.
BEGIN;
CREATE TABLE IF NOT EXISTS public.organization_contact_people (
  organization_contact_person_id uuid PRIMARY KEY DEFAULT public.uuid_generate_v4(),
  organization_id uuid NOT NULL REFERENCES public.organizations(organization_id),
  person_id uuid NOT NULL REFERENCES public.people(person_id),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','archived')),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (organization_id,person_id)
);
CREATE INDEX IF NOT EXISTS organization_contact_people_person_idx
  ON public.organization_contact_people(person_id);
COMMENT ON TABLE public.organization_contact_people IS
  'Explicit company contact people. Relationships grant no roles, capacities, profile access, mailing consent or donation attribution.';

CREATE OR REPLACE FUNCTION public.application_company_contact_access(p_actor_email text,p_organization_id uuid,p_write boolean DEFAULT false)
RETURNS boolean LANGUAGE sql STABLE SET search_path=public,pg_temp AS $company$
SELECT EXISTS (
  SELECT 1 FROM public.application_access(p_actor_email) a
  JOIN public.issue19_directory_entries(p_actor_email) d
    ON d.party_kind='organization' AND d.party_id=p_organization_id
  WHERE (a.is_directory_manager OR a.is_donations_reviewer)
    AND (NOT p_write OR d.contributor_status='active')
);
$company$;

CREATE OR REPLACE FUNCTION public.application_company_contact_people(p_actor_email text,p_organization_id uuid)
RETURNS TABLE(organization_contact_person_id uuid,organization_id uuid,person_id uuid,display_name text,status text,updated_at text)
LANGUAGE sql STABLE SET search_path=public,pg_temp AS $company$
SELECT l.organization_contact_person_id,l.organization_id,l.person_id,p.display_name,l.status,l.updated_at::text
FROM public.organization_contact_people l JOIN public.people p USING(person_id)
WHERE l.organization_id=p_organization_id
  AND public.application_company_contact_access(p_actor_email,p_organization_id)
ORDER BY l.status,p.display_name,l.person_id;
$company$;

CREATE OR REPLACE FUNCTION public.application_company_contact_candidates(p_actor_email text,p_organization_id uuid)
RETURNS TABLE(person_id uuid,display_name text)
LANGUAGE sql STABLE SET search_path=public,pg_temp AS $company$
SELECT DISTINCT d.party_id,d.display_name
FROM public.issue19_directory_entries(p_actor_email) d
WHERE d.party_kind='individual'
  AND public.application_company_contact_access(p_actor_email,p_organization_id,true)
  AND NOT EXISTS (SELECT 1 FROM public.organization_contact_people l
    WHERE l.organization_id=p_organization_id AND l.person_id=d.party_id AND l.status='active')
ORDER BY d.display_name,d.party_id;
$company$;

CREATE OR REPLACE FUNCTION public.application_set_company_contact_person(
 p_actor_email text,p_organization_id uuid,p_person_id uuid,p_active boolean,
 p_expected_updated_at timestamptz,p_reason text)
RETURNS public.organization_contact_people
LANGUAGE plpgsql SET search_path=public,pg_temp AS $company$
DECLARE prior public.organization_contact_people; changed public.organization_contact_people; actor record;
BEGIN
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 IF NOT public.application_company_contact_access(p_actor_email,p_organization_id,true) THEN
  RAISE EXCEPTION 'Active company and Directory Manager or Donations Reviewer permission required';
 END IF;
 IF p_person_id IS NULL OR p_active IS NULL OR NULLIF(btrim(p_reason),'') IS NULL THEN
  RAISE EXCEPTION 'Individual, desired relationship state and reason are required';
 END IF;
 -- Serialize changes to a company before locking its person; duplicate links cannot race.
 PERFORM 1 FROM public.organizations WHERE organization_id=p_organization_id FOR UPDATE;
 -- Recheck active contributor state while holding its lock, including concurrent archival.
 PERFORM 1 FROM public.contributors WHERE organization_id=p_organization_id AND status='active' FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Company contributor is no longer active'; END IF;
 PERFORM 1 FROM public.people WHERE person_id=p_person_id FOR KEY SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Existing individual required'; END IF;
 SELECT * INTO prior FROM public.organization_contact_people
  WHERE organization_id=p_organization_id AND person_id=p_person_id FOR UPDATE;
 IF prior.organization_contact_person_id IS NULL THEN
  IF NOT p_active OR p_expected_updated_at IS NOT NULL THEN RAISE EXCEPTION 'Relationship changed; reload before continuing'; END IF;
 ELSE
  IF p_expected_updated_at IS NULL OR p_expected_updated_at IS DISTINCT FROM prior.updated_at
    OR (prior.status='active')=p_active THEN RAISE EXCEPTION 'Relationship changed; reload before continuing'; END IF;
 END IF;
 -- Removal needs company authority, not additional access to the former contact's own profile.
 IF p_active AND NOT EXISTS (SELECT 1 FROM public.issue19_directory_entries(p_actor_email) d
   WHERE d.party_kind='individual' AND d.party_id=p_person_id) THEN
  RAISE EXCEPTION 'Selected individual is outside the accessible directory';
 END IF;
 IF prior.organization_contact_person_id IS NULL THEN
  INSERT INTO public.organization_contact_people(organization_id,person_id)
    VALUES(p_organization_id,p_person_id) RETURNING * INTO changed;
 ELSE
  UPDATE public.organization_contact_people SET status=CASE WHEN p_active THEN 'active' ELSE 'archived' END,
    updated_at=clock_timestamp() WHERE organization_contact_person_id=prior.organization_contact_person_id
    RETURNING * INTO changed;
 END IF;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(actor.email)),'organization_contact_person.changed','organization',p_organization_id::text,
  jsonb_build_object('actor_person_id',actor.person_id,'organization_contact_person_id',changed.organization_contact_person_id,
   'person_id',p_person_id,'previous_status',prior.status,'status',changed.status,'reason',btrim(p_reason)));
 RETURN changed;
END;
$company$;
COMMIT;

-- Atomic new-party Intake persistence.
-- Atomic new-party Intake and owner-scoped durable receipts. No HTTP is performed.
\set ON_ERROR_STOP on
BEGIN;
CREATE TABLE IF NOT EXISTS public.application_intake_requests (
  request_id uuid PRIMARY KEY,
  actor_person_id uuid NOT NULL REFERENCES public.people(person_id),
  payload_sha256 text NOT NULL CHECK (length(payload_sha256)=64),
  participant_enrolled boolean NOT NULL,
  contributor_enrolled boolean NOT NULL,
  result jsonb,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  completed_at timestamptz,
  CHECK ((result IS NULL) = (completed_at IS NULL))
);
REVOKE ALL ON public.application_intake_requests FROM PUBLIC;
COMMENT ON TABLE public.application_intake_requests IS
  'Private atomic Intake receipts: salted payload fingerprint and technical IDs only. Never stores form values or external delivery responses. Same key and owner replay one committed result.';

-- SignatureGate #14: say which field collides, with whom, and how to resolve it.
CREATE OR REPLACE FUNCTION public.application_identity_collisions(p_actor_email text,p_email text DEFAULT NULL,p_phone text DEFAULT NULL,
 p_first_name text DEFAULT NULL,p_last_name text DEFAULT NULL,p_date_of_birth date DEFAULT NULL)
RETURNS TABLE(field text,holder_kind text,holder_status text,party_kind text,party_id uuid,member_id uuid,display_name text,resolution text)
LANGUAGE plpgsql SET search_path=public,pg_temp AS $collision$
#variable_conflict use_column
DECLARE actor record; email_value text:=NULLIF(lower(btrim(p_email)),''); phone_value text:=NULLIF(public.normalize_us_phone(p_phone),'');
BEGIN
 PERFORM public.application_require_permission(p_actor_email,'intake');
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 RETURN QUERY
 WITH held AS (
  -- Contacts in current use, including those a former Participant never gave up.
  SELECT c.contact_kind AS field,CASE WHEN s.source_table LIKE 'member\_%' THEN 'participant' ELSE 'contributor' END AS holder_kind,
   c.person_id,c.organization_id,true AS contact_row
  FROM public.party_contacts c JOIN public.party_contact_sources s USING(party_contact_id)
  WHERE c.status='active' AND s.status='active'
   AND ((c.contact_kind='email' AND c.identity_key=email_value) OR (c.contact_kind='phone' AND c.identity_key=phone_value))
  UNION
  -- The enrollment record reserves its email whatever its status (uq_members_email_lower).
  SELECT 'email','participant',m.person_id,NULL::uuid,false FROM public.members m WHERE lower(btrim(m.email))=email_value
  UNION
  SELECT 'phone','participant',m.person_id,NULL::uuid,false FROM public.members m
  WHERE m.status='active' AND public.normalize_us_phone(m.phone)=phone_value
  UNION
  SELECT 'name and date of birth','participant',m.person_id,NULL::uuid,false
  FROM public.members m JOIN public.people p ON p.person_id=m.person_id
  WHERE m.status='active' AND p.date_of_birth=p_date_of_birth
   AND lower(btrim(p.first_name))=lower(btrim(p_first_name)) AND lower(btrim(p.last_name))=lower(btrim(p_last_name))
 ), holders AS (
  SELECT h.field,h.holder_kind,h.person_id,h.organization_id,
   CASE WHEN h.holder_kind='participant' THEN m.member_id END AS member_id,
   CASE WHEN h.holder_kind='participant' THEN COALESCE(m.status,'unknown') ELSE COALESCE(c.status,'unknown') END AS status,
   actor.is_directory_manager OR CASE WHEN h.holder_kind='participant' THEN actor.is_document_reviewer ELSE actor.is_donations_reviewer END AS visible
  FROM (SELECT DISTINCT field,holder_kind,person_id,organization_id FROM held) h
  LEFT JOIN LATERAL (SELECT x.member_id,x.status FROM public.members x WHERE x.person_id=h.person_id
   ORDER BY (x.status='active') DESC,x.created_at DESC,x.member_id LIMIT 1) m ON true
  LEFT JOIN public.contributors c ON (c.person_id=h.person_id OR c.organization_id=h.organization_id)
 )
 SELECT h.field,h.holder_kind,h.status,
  CASE WHEN h.organization_id IS NULL THEN 'individual' ELSE 'organization' END,
  CASE WHEN h.visible THEN COALESCE(h.person_id,h.organization_id) END,
  CASE WHEN h.visible THEN h.member_id END,
  CASE WHEN h.visible THEN COALESCE(p.display_name,o.organization_name) END,
  CASE WHEN h.holder_kind='participant' AND h.status<>'active' AND h.field='email'
    THEN 'If this is the same person, use the existing record. If not, a Document Reviewer can release the email from the former Participant.'
   WHEN h.holder_kind='participant' AND h.status<>'active'
    THEN 'If this is the same person, use the existing record. If not, reassign or archive the contact on the former Participant.'
   ELSE 'Use the existing record, or correct its contact before creating a different identity.' END
 FROM holders h LEFT JOIN public.people p ON p.person_id=h.person_id LEFT JOIN public.organizations o ON o.organization_id=h.organization_id
 ORDER BY h.field,h.holder_kind,h.status,COALESCE(h.person_id,h.organization_id);
END $collision$;
COMMENT ON FUNCTION public.application_identity_collisions(text,text,text,text,text,date) IS
 'Read-only. Existing holders that block a new identity, by field. Name and identifiers are returned only for records the actor may view.';

CREATE OR REPLACE FUNCTION public.application_identity_collision_message(p_actor_email text,p_email text DEFAULT NULL,p_phone text DEFAULT NULL,
 p_first_name text DEFAULT NULL,p_last_name text DEFAULT NULL,p_date_of_birth date DEFAULT NULL)
RETURNS text LANGUAGE sql SET search_path=public,pg_temp AS $collision$
SELECT string_agg(format('The %s is already held by %s %s%s. %s',c.field,
  CASE WHEN c.holder_status='active' THEN 'active' WHEN c.holder_kind='participant' THEN 'former' ELSE c.holder_status END,
  CASE WHEN c.holder_kind='participant' THEN 'Participant' ELSE 'Contributor' END,
  COALESCE(' '||c.display_name||' ('||c.party_id::text||')',' (a record you cannot view)'),c.resolution),' ')
FROM public.application_identity_collisions(p_actor_email,p_email,p_phone,p_first_name,p_last_name,p_date_of_birth) c;
$collision$;

-- Explicit, audited and never automatic: a new identity does not take a former Participant's email by itself.
CREATE OR REPLACE FUNCTION public.application_release_former_participant_email(p_actor_email text,p_member_id uuid,p_email text,p_reason text)
RETURNS boolean LANGUAGE plpgsql SET search_path=public,pg_temp AS $collision$
DECLARE actor record; former public.members%ROWTYPE; email_value text:=NULLIF(lower(btrim(p_email)),''); archived uuid[];
BEGIN
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 IF actor.person_id IS NULL OR NOT actor.is_document_reviewer THEN RAISE EXCEPTION 'Document reviewer permission required'; END IF;
 IF p_member_id IS NULL OR email_value IS NULL OR NULLIF(btrim(p_reason),'') IS NULL THEN
  RAISE EXCEPTION 'Former Participant, email and reason are required';
 END IF;
 SELECT * INTO former FROM public.members WHERE member_id=p_member_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Former Participant not found'; END IF;
 IF former.status='active' THEN RAISE EXCEPTION 'This Participant is active; reassign the contact instead'; END IF;
 WITH released AS (
  UPDATE public.member_emails SET status='archived',is_primary=false,updated_at=now()
  WHERE member_id=p_member_id AND status='active' AND email_normalized=email_value RETURNING member_email_id
 ) SELECT array_agg(member_email_id) INTO archived FROM released;
 IF archived IS NULL AND lower(btrim(former.email)) IS DISTINCT FROM email_value THEN
  RAISE EXCEPTION 'This former Participant does not hold that email';
 END IF;
 UPDATE public.members SET email=NULL WHERE member_id=p_member_id AND lower(btrim(email))=email_value;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(p_actor_email)),'member.former_email_released','member',p_member_id::text,
  jsonb_build_object('actor_person_id',actor.person_id,'person_id',former.person_id,'email',email_value,
   'previous_record_email',former.email,'archived_member_email_ids',COALESCE(to_jsonb(archived),'[]'::jsonb),'reason',btrim(p_reason)));
 RETURN true;
END $collision$;
COMMENT ON FUNCTION public.application_release_former_participant_email(text,uuid,text,text) IS
 'Releases an email from an inactive Participant for reviewed reuse. Keeps the person, enrollment, agreements, donations and contributor contacts; the previous value stays in the audit record.';

CREATE OR REPLACE FUNCTION public.application_intake_authority(
 p_actor_email text,p_participant boolean,p_contributor boolean)
RETURNS uuid LANGUAGE plpgsql SET search_path=public,pg_temp AS $intake$
DECLARE actor record;
BEGIN
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 IF actor.person_id IS NULL OR NOT (COALESCE(p_participant,false) OR COALESCE(p_contributor,false)) THEN
  RAISE EXCEPTION 'Active reviewer account and enrollment capacity required';
 END IF;
 IF COALESCE(p_participant,false) THEN PERFORM public.application_require_permission(p_actor_email,'intake.participant'); END IF;
 IF COALESCE(p_contributor,false) THEN PERFORM public.application_require_permission(p_actor_email,'intake.contributor'); END IF;
 IF p_participant AND p_contributor AND NOT actor.is_directory_manager THEN
  RAISE EXCEPTION 'Dual-capacity intake requires Directory Manager and both reviewer permissions';
 END IF;
 RETURN actor.person_id;
END;
$intake$;

CREATE OR REPLACE FUNCTION public.application_intake_status(p_actor_email text,p_request_id uuid)
RETURNS jsonb LANGUAGE plpgsql SET search_path=public,pg_temp AS $intake$
DECLARE actor uuid; receipt public.application_intake_requests%ROWTYPE;
BEGIN
 PERFORM public.application_require_permission(p_actor_email,'intake');
 SELECT person_id INTO actor FROM public.application_access(p_actor_email);
 SELECT * INTO receipt FROM public.application_intake_requests
  WHERE request_id=p_request_id AND actor_person_id=actor AND result IS NOT NULL;
 IF NOT FOUND THEN RETURN NULL; END IF;
 PERFORM public.application_intake_authority(p_actor_email,receipt.participant_enrolled,receipt.contributor_enrolled);
 RETURN receipt.result;
END;
$intake$;

CREATE OR REPLACE FUNCTION public.application_submit_intake(p_actor_email text,p_request_id uuid,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path=public,pg_temp AS $intake$
DECLARE
 actor uuid; prior public.application_intake_requests%ROWTYPE; fingerprint text; v_result jsonb;
 member_enabled boolean; contributor_enabled boolean; member_subscribe boolean; contributor_subscribe boolean;
 kind text; first_name text; last_name text; company_name text; email text; phone text; dob date;
 address text; city text; state text; postal text; notes text; reason text; field text;
 practitioner uuid; template uuid; agreement_type text; delivery text; participant uuid; person uuid; organization uuid;
 contributor uuid; email_id uuid; phone_id uuid; address_id uuid; agreement uuid; created record; collision text;
BEGIN
 IF p_request_id IS NULL OR jsonb_typeof(p_payload) IS DISTINCT FROM 'object' THEN
  RAISE EXCEPTION 'Request key and Intake object required';
 END IF;
 IF EXISTS (SELECT 1 FROM jsonb_object_keys(p_payload) k WHERE k NOT IN (
  'kind','participant','contributor','first_name','last_name','company_name','email','phone','date_of_birth',
  'address','city','state','postal_code','notes','reason','participant_subscribe','contributor_subscribe',
  'agreement_delivery','agreement_type','agreement_template_id','practitioner_person_id')) THEN
  RAISE EXCEPTION 'Unknown Intake field';
 END IF;
 FOREACH field IN ARRAY ARRAY['participant','contributor','participant_subscribe','contributor_subscribe'] LOOP
  IF p_payload ? field AND jsonb_typeof(p_payload->field) IS DISTINCT FROM 'boolean' THEN
   RAISE EXCEPTION 'Enrollment and mailing choices must be explicit booleans';
  END IF;
 END LOOP;
 FOR field IN SELECT jsonb_object_keys(p_payload) LOOP
  IF field NOT IN ('participant','contributor','participant_subscribe','contributor_subscribe')
   AND jsonb_typeof(p_payload->field) NOT IN ('string','null') THEN RAISE EXCEPTION 'Intake text fields must be strings'; END IF;
 END LOOP;
 member_enabled:=COALESCE((p_payload->>'participant')::boolean,false);
 contributor_enabled:=COALESCE((p_payload->>'contributor')::boolean,false);
 actor:=public.application_intake_authority(p_actor_email,member_enabled,contributor_enabled);
 member_subscribe:=COALESCE((p_payload->>'participant_subscribe')::boolean,false);
 contributor_subscribe:=COALESCE((p_payload->>'contributor_subscribe')::boolean,false);
 fingerprint:=encode(sha256(convert_to(p_request_id::text||':'||p_payload::text,'UTF8')),'hex');
 -- A competing same-key INSERT waits for the first transaction. On a committed
 -- match return its receipt; on rollback this call can perform the one creation.
 INSERT INTO public.application_intake_requests(request_id,actor_person_id,payload_sha256,participant_enrolled,contributor_enrolled)
 VALUES(p_request_id,actor,fingerprint,member_enabled,contributor_enabled) ON CONFLICT(request_id) DO NOTHING;
 SELECT * INTO STRICT prior FROM public.application_intake_requests WHERE request_id=p_request_id FOR UPDATE;
 IF prior.actor_person_id<>actor OR prior.payload_sha256<>fingerprint THEN
  RAISE EXCEPTION 'Request key unavailable for this owner or payload';
 END IF;
 IF prior.result IS NOT NULL THEN RETURN prior.result; END IF;
 kind:=p_payload->>'kind';first_name:=NULLIF(btrim(p_payload->>'first_name'),'');last_name:=NULLIF(btrim(p_payload->>'last_name'),'');
 company_name:=NULLIF(btrim(p_payload->>'company_name'),'');email:=NULLIF(lower(btrim(p_payload->>'email')),'');phone:=NULLIF(btrim(p_payload->>'phone'),'');
 notes:=NULLIF(btrim(p_payload->>'notes'),'');reason:=NULLIF(btrim(p_payload->>'reason'),'');
 address:=NULLIF(btrim(p_payload->>'address'),'');city:=NULLIF(btrim(p_payload->>'city'),'');
 state:=NULLIF(btrim(p_payload->>'state'),'');postal:=NULLIF(btrim(p_payload->>'postal_code'),'');
 IF kind IS NULL OR kind NOT IN ('individual','organization') OR (kind='organization' AND member_enabled) THEN
  RAISE EXCEPTION 'Choose individual capacities or company Contributor intake';
 END IF;
 IF (kind='individual' AND (first_name IS NULL OR last_name IS NULL)) OR (kind='organization' AND company_name IS NULL) THEN
  RAISE EXCEPTION 'Individual first/last name or company name required';
 END IF;
 IF email IS NOT NULL AND email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN RAISE EXCEPTION 'Valid email required'; END IF;
 IF phone IS NOT NULL AND COALESCE(length(public.normalize_us_phone(phone)),0)<>10 THEN RAISE EXCEPTION 'Valid US phone required'; END IF;
 IF num_nonnulls(address,city,state,postal) NOT IN (0,4) THEN RAISE EXCEPTION 'Complete mailing address required'; END IF;
 IF (email IS NOT NULL)::integer+(phone IS NOT NULL)::integer+(address IS NOT NULL)::integer<2 THEN
  RAISE EXCEPTION 'At least two contact methods required';
 END IF;
 IF contributor_enabled AND reason IS NULL THEN RAISE EXCEPTION 'Contributor enrollment reason required'; END IF;
 IF kind='individual' THEN dob:=NULLIF(p_payload->>'date_of_birth','')::date;
 ELSIF NULLIF(p_payload->>'date_of_birth','') IS NOT NULL THEN RAISE EXCEPTION 'Date of birth is an individual field'; END IF;
 IF member_enabled THEN
  delivery:=p_payload->>'agreement_delivery';
  IF delivery IS NULL OR delivery NOT IN ('Digital','Later') THEN RAISE EXCEPTION 'Choose Digital or create agreement Later; paper remains blocked'; END IF;
  practitioner:=NULLIF(p_payload->>'practitioner_person_id','')::uuid;
  IF practitioner IS NULL THEN RAISE EXCEPTION 'Participant practitioner assignment required'; END IF;
  IF delivery='Digital' THEN
   template:=NULLIF(p_payload->>'agreement_template_id','')::uuid;agreement_type:=NULLIF(btrim(p_payload->>'agreement_type'),'');
   IF email IS NULL OR template IS NULL OR agreement_type IS NULL THEN RAISE EXCEPTION 'Digital agreement email, practitioner, type and template required'; END IF;
   IF NOT EXISTS(SELECT 1 FROM public.agreement_templates t JOIN public.agreement_types a
    ON a.type_key=agreement_type AND a.active WHERE t.agreement_template_id=template AND t.active AND agreement_type=ANY(t.required_for)) THEN
    RAISE EXCEPTION 'Active matching agreement type and template required';
   END IF;
  END IF;
 END IF;
 IF member_enabled THEN
  -- Shared contact matches require an existing-profile workflow, not a new identity.
  LOCK TABLE public.members,public.people,public.member_emails,public.member_phones,
   public.party_contacts IN SHARE ROW EXCLUSIVE MODE;
  collision:=public.application_identity_collision_message(p_actor_email,email,phone,first_name,last_name,dob);
  IF collision IS NOT NULL THEN RAISE EXCEPTION 'No new identity was created. %',collision; END IF;
  SELECT * INTO STRICT created FROM public.application_create_participant(p_actor_email,first_name,last_name,email,phone,dob);
  IF created.duplicate_blocked OR created.member_id IS NULL THEN RAISE EXCEPTION 'Duplicate Participant; review Directory before continuing'; END IF;
  participant:=created.member_id;
  SELECT person_id INTO STRICT person FROM public.members WHERE member_id=participant;
  IF notes IS NOT NULL THEN PERFORM public.issue19_set_party_notes(p_actor_email,'individual',person,notes,'Initial Intake'); END IF;
  IF email IS NOT NULL THEN
   INSERT INTO public.member_emails(member_id,email,is_primary,is_verified,source,notes,mailing_subscription_status,mailing_subscription_source)
    VALUES(participant,email,true,false,'intake','Created from Intake',CASE WHEN member_subscribe THEN 'subscribed' ELSE 'not_subscribed' END,'intake')
    RETURNING member_email_id INTO email_id;
  END IF;
  IF phone IS NOT NULL THEN
   INSERT INTO public.member_phones(member_id,phone,is_primary,is_verified,source,notes)
    VALUES(participant,phone,true,false,'intake','Created from Intake') RETURNING member_phone_id INTO phone_id;
  END IF;
  IF address IS NOT NULL THEN address_id:=public.issue19_add_membership_address(p_actor_email,person,address,NULL,city,state,postal,'USA','Initial Intake'); END IF;
  PERFORM public.issue19_assign_member_practitioner(p_actor_email,person,practitioner,NULL,'Initial Participant enrollment');
  IF contributor_enabled THEN
   contributor:=public.issue19_enable_person_contributor(p_actor_email,person,reason);
   IF email IS NOT NULL THEN PERFORM public.issue19_add_contributor_email_with_mailing(p_actor_email,'individual',person,email,reason,contributor_subscribe); END IF;
   IF phone_id IS NOT NULL THEN PERFORM public.issue19_assign_person_contact_role(p_actor_email,person,'member_phones',phone_id,reason); END IF;
   IF address_id IS NOT NULL THEN PERFORM public.issue19_assign_person_contact_role(p_actor_email,person,'member_addresses',address_id,reason); END IF;
   PERFORM public.application_link_capacities(p_actor_email,contributor,participant,reason);
  END IF;
  IF delivery='Digital' THEN
   SELECT member_agreement_id INTO STRICT agreement FROM public.issue19_create_member_agreement(
    p_actor_email,participant,practitioner,template,'documenso','pending_email_send','[]'::jsonb,email_id);
  END IF;
 ELSE
  SELECT * INTO STRICT created FROM public.issue19_create_contributor_with_mailing(p_actor_email,kind,first_name,last_name,company_name,email,phone,reason,contributor_subscribe);
  contributor:=created.contributor_id;
  IF kind='individual' THEN
   person:=created.party_id;
   IF dob IS NOT NULL THEN UPDATE public.people SET date_of_birth=dob WHERE person_id=person; END IF;
  ELSE organization:=created.party_id; END IF;
  IF notes IS NOT NULL THEN PERFORM public.issue19_set_party_notes(p_actor_email,kind,created.party_id,notes,'Initial Intake'); END IF;
  IF address IS NOT NULL THEN PERFORM public.issue19_add_contributor_address(p_actor_email,kind,created.party_id,address,NULL,city,state,postal,'USA',reason); END IF;
 END IF;
 v_result:=jsonb_build_object('request_id',p_request_id,'state','committed','member_id',participant,'person_id',person,
  'organization_id',organization,'contributor_id',contributor,'agreement_id',agreement,
  'participant_enrolled',member_enabled,'contributor_enrolled',contributor_enabled,
  'agreement_deferred',COALESCE(member_enabled AND delivery='Later',false));
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(p_actor_email)),'intake.completed',kind,COALESCE(participant,contributor)::text,
  v_result||jsonb_build_object('actor_person_id',actor,'page','Intake'));
 UPDATE public.application_intake_requests SET result=v_result,completed_at=clock_timestamp() WHERE request_id=p_request_id;
 RETURN v_result;
END;
$intake$;
COMMENT ON FUNCTION public.application_submit_intake(text,uuid,jsonb) IS
 'One atomic new-party Intake transaction, including mailing queue/audit and a pending digital agreement only when requested. Same owner/key/payload replays the committed technical receipt. No external delivery is performed.';
COMMIT;

-- Protected paper agreement upload and review.
-- Protected paper upload receipts. Requires canonical application authorization and person agreement signers.
BEGIN;
CREATE TABLE IF NOT EXISTS public.paper_agreement_upload_requests (
 request_id uuid PRIMARY KEY,
 owner_email text NOT NULL,
 owner_person_id uuid NOT NULL REFERENCES public.people(person_id),
 member_id uuid NOT NULL REFERENCES public.members(member_id),
 practitioner_person_id uuid NOT NULL REFERENCES public.people(person_id),
 agreement_template_id uuid REFERENCES public.agreement_templates(agreement_template_id),
 payload_sha256 text NOT NULL,
 status text NOT NULL DEFAULT 'pending_upload' CHECK(status IN ('pending_upload','committed','cancelled')),
 member_agreement_id uuid UNIQUE REFERENCES public.member_agreements(member_agreement_id),
 evidence jsonb,
 created_at timestamptz NOT NULL DEFAULT now(),
 completed_at timestamptz
);
REVOKE ALL ON public.paper_agreement_upload_requests FROM PUBLIC;

CREATE OR REPLACE FUNCTION public.application_begin_paper_upload(p_actor_email text,p_request_id uuid,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE actor record; participant uuid; practitioner uuid; template uuid; f jsonb; content bytea; hash text;
 existing public.paper_agreement_upload_requests%ROWTYPE; inserted boolean;
BEGIN
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 participant:=NULLIF(p_payload->>'member_id','')::uuid;
 practitioner:=NULLIF(p_payload->>'practitioner_person_id','')::uuid;
 template:=NULLIF(p_payload->>'agreement_template_id','')::uuid;
 PERFORM public.application_require_permission(p_actor_email,'participant.manage',participant);
 IF p_request_id IS NULL OR actor.person_id IS NULL OR practitioner IS NULL THEN RAISE EXCEPTION 'Request, account and practitioner required'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.member_practitioner_assignments a JOIN public.person_roles r
  ON r.person_id=a.practitioner_person_id AND r.role_key='practitioner'
  WHERE a.member_id=participant AND a.practitioner_person_id=practitioner AND a.status='active') THEN
  RAISE EXCEPTION 'Assigned practitioner required'; END IF;
 IF NOT actor.is_document_reviewer AND practitioner<>actor.person_id THEN RAISE EXCEPTION 'Document Reviewer permission required to upload on behalf of another practitioner'; END IF;
 IF template IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.agreement_templates WHERE agreement_template_id=template AND active) THEN RAISE EXCEPTION 'Active template required'; END IF;
 IF jsonb_typeof(p_payload->'files') IS DISTINCT FROM 'array' OR jsonb_array_length(p_payload->'files')<>1 THEN RAISE EXCEPTION 'Exactly one paper document required'; END IF;
 f:=p_payload->'files'->0;
 IF length(COALESCE(f->>'name','')) NOT BETWEEN 1 AND 160 OR f->>'name' ~ '[[:cntrl:]/\\]' THEN RAISE EXCEPTION 'Safe document filename required'; END IF;
 IF length(COALESCE(f->>'data','')) NOT BETWEEN 12 AND 6990508 OR (f->>'data') !~ '^[A-Za-z0-9+/]+={0,2}$' OR length(f->>'data')%4<>0 THEN RAISE EXCEPTION 'Bounded base64 content required'; END IF;
 content:=decode(f->>'data','base64');
 IF octet_length(content)>5242880 OR replace(encode(content,'base64'),E'\n','')<>f->>'data' THEN RAISE EXCEPTION 'Invalid or oversized document'; END IF;
 IF ((f->>'mimeType'='application/pdf' AND substring(content FROM 1 FOR 5)=decode('255044462d','hex')) OR
  (f->>'mimeType'='image/png' AND substring(content FROM 1 FOR 8)=decode('89504e470d0a1a0a','hex')) OR
  (f->>'mimeType'='image/jpeg' AND substring(content FROM 1 FOR 3)=decode('ffd8ff','hex'))) IS NOT TRUE THEN RAISE EXCEPTION 'PDF, PNG or JPEG content required'; END IF;
 hash:=encode(sha256(convert_to(p_payload::text,'UTF8')),'hex');
 INSERT INTO public.paper_agreement_upload_requests(request_id,owner_email,owner_person_id,member_id,practitioner_person_id,agreement_template_id,payload_sha256)
 VALUES(p_request_id,lower(btrim(p_actor_email)),actor.person_id,participant,practitioner,template,hash)
 ON CONFLICT(request_id) DO NOTHING;
 inserted:=FOUND;
 SELECT * INTO STRICT existing FROM public.paper_agreement_upload_requests WHERE request_id=p_request_id FOR UPDATE;
 IF existing.owner_person_id<>actor.person_id OR existing.owner_email<>lower(btrim(p_actor_email)) OR existing.payload_sha256<>hash THEN RAISE EXCEPTION 'Paper request owner or payload conflict'; END IF;
 RETURN jsonb_build_object('request_id',p_request_id,'state',existing.status,'proceed',inserted,'member_agreement_id',existing.member_agreement_id);
END $$;

CREATE OR REPLACE FUNCTION public.application_complete_paper_upload(p_actor_email text,p_request_id uuid,p_evidence jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE request public.paper_agreement_upload_requests%ROWTYPE; agreement uuid; file jsonb;
BEGIN
 SELECT * INTO STRICT request FROM public.paper_agreement_upload_requests WHERE request_id=p_request_id FOR UPDATE;
 PERFORM public.application_require_permission(p_actor_email,'participant.manage',request.member_id);
 IF request.owner_email<>lower(btrim(p_actor_email)) OR request.owner_person_id IS DISTINCT FROM (SELECT person_id FROM public.application_access(p_actor_email)) THEN RAISE EXCEPTION 'Paper request owner conflict'; END IF;
 IF request.status='committed' THEN
  IF request.evidence IS DISTINCT FROM p_evidence THEN RAISE EXCEPTION 'Paper evidence conflict'; END IF;
  RETURN jsonb_build_object('request_id',p_request_id,'state','committed','member_agreement_id',request.member_agreement_id);
 END IF;
 IF request.status<>'pending_upload' THEN RAISE EXCEPTION 'Paper upload request is cancelled'; END IF;
 IF jsonb_typeof(p_evidence) IS DISTINCT FROM 'array' OR jsonb_array_length(p_evidence)<>1 THEN RAISE EXCEPTION 'One stored evidence attachment required'; END IF;
 file:=p_evidence->0;
 IF length(COALESCE(file->>'path','')) NOT BETWEEN 2 AND 1024 OR COALESCE(file->>'path','') !~ '^[A-Za-z0-9_-][A-Za-z0-9_./-]+$' OR file->>'path' LIKE '%..%' OR file->>'path' LIKE '%//%' THEN RAISE EXCEPTION 'Storage-relative evidence path required'; END IF;
 SELECT member_agreement_id INTO STRICT agreement FROM public.issue19_create_member_agreement(p_actor_email,request.member_id,request.practitioner_person_id,request.agreement_template_id,'paper','pending_review',p_evidence,NULL);
 UPDATE public.paper_agreement_upload_requests SET status='committed',member_agreement_id=agreement,evidence=p_evidence,completed_at=now() WHERE request_id=p_request_id;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(p_actor_email)),'member_agreement.paper_uploaded','member_agreement',agreement::text,jsonb_build_object('request_id',p_request_id,'member_id',request.member_id,'actor_person_id',request.owner_person_id));
 RETURN jsonb_build_object('request_id',p_request_id,'state','committed','member_agreement_id',agreement);
END $$;

CREATE OR REPLACE FUNCTION public.application_paper_upload_receipt(p_actor_email text,p_request_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path=public,pg_temp AS $$
 SELECT jsonb_build_object('request_id',r.request_id,'state',r.status,'member_agreement_id',r.member_agreement_id)
 FROM public.paper_agreement_upload_requests r JOIN public.application_access(p_actor_email) a ON a.person_id=r.owner_person_id
 WHERE r.request_id=p_request_id AND r.owner_email=lower(btrim(p_actor_email)) AND public.application_member_access(p_actor_email,r.member_id,true);
$$;

CREATE OR REPLACE FUNCTION public.application_cancel_paper_upload(p_actor_email text,p_request_id uuid,p_member_id uuid,p_practitioner_id uuid,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE actor record; request public.paper_agreement_upload_requests%ROWTYPE;
BEGIN
 PERFORM public.application_require_permission(p_actor_email,'participant.manage',p_member_id);
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 IF p_request_id IS NULL OR p_practitioner_id IS NULL OR NULLIF(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'Request, practitioner and cancellation reason required'; END IF;
 -- A tombstone also prevents a delayed first begin call from starting storage work.
 INSERT INTO public.paper_agreement_upload_requests(request_id,owner_email,owner_person_id,member_id,practitioner_person_id,payload_sha256,status)
 VALUES(p_request_id,lower(btrim(p_actor_email)),actor.person_id,p_member_id,p_practitioner_id,'cancelled','cancelled') ON CONFLICT(request_id) DO NOTHING;
 SELECT * INTO STRICT request FROM public.paper_agreement_upload_requests WHERE request_id=p_request_id FOR UPDATE;
 IF request.owner_email<>lower(btrim(p_actor_email)) OR request.owner_person_id<>actor.person_id OR request.member_id<>p_member_id THEN RAISE EXCEPTION 'Paper request owner or Participant conflict'; END IF;
 IF request.status='committed' THEN RAISE EXCEPTION 'A committed paper agreement cannot be cancelled through upload recovery'; END IF;
 IF request.status<>'cancelled' THEN UPDATE public.paper_agreement_upload_requests SET status='cancelled' WHERE request_id=p_request_id; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.audit_log WHERE action='member_agreement.paper_upload_cancelled' AND entity_id=p_request_id::text) THEN
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details) VALUES(lower(btrim(p_actor_email)),'member_agreement.paper_upload_cancelled','paper_upload_request',p_request_id::text,jsonb_build_object('member_id',p_member_id,'actor_person_id',actor.person_id,'reason',btrim(p_reason)));
 END IF;
 RETURN jsonb_build_object('request_id',p_request_id,'state','cancelled');
END $$;

-- Approval must follow stored paper evidence; upload alone never signs an agreement.
CREATE OR REPLACE FUNCTION public.application_review_agreement(p_actor_email text,p_agreement_id uuid,p_status text,p_reason text)
RETURNS uuid LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE a record; agreement public.member_agreements%ROWTYPE; BEGIN
 SELECT * INTO STRICT agreement FROM public.member_agreements WHERE member_agreement_id=p_agreement_id FOR UPDATE;
 PERFORM public.application_require_permission(p_actor_email,'participant.review',agreement.member_id);
 IF p_status NOT IN ('signed','rejected') OR NULLIF(btrim(p_reason),'') IS NULL THEN RAISE EXCEPTION 'Reviewed status and reason required'; END IF;
 IF agreement.signature_method='paper' AND (agreement.status<>'pending_review' OR
  jsonb_typeof(agreement.evidence::jsonb) IS DISTINCT FROM 'array' OR jsonb_array_length(agreement.evidence::jsonb)=0) THEN RAISE EXCEPTION 'Pending paper agreement with stored evidence required'; END IF;
 SELECT * INTO a FROM public.application_access(p_actor_email);
 UPDATE public.member_agreements SET status=p_status,reviewer_id=a.member_id,reviewed_at=now(),review_notes=btrim(p_reason) WHERE member_agreement_id=p_agreement_id;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(p_actor_email)),'member_agreement.'||p_status,'member_agreement',p_agreement_id::text,jsonb_build_object('member_id',agreement.member_id,'actor_person_id',a.person_id,'reason',btrim(p_reason)));
 RETURN p_agreement_id;
END $$;
COMMIT;

-- Optional private Google Drive paper evidence.
-- Optional private Google Drive evidence; preserves existing NocoDB references and request receipts.
BEGIN;
ALTER TABLE public.paper_agreement_upload_requests ADD COLUMN IF NOT EXISTS storage_provider text NOT NULL DEFAULT 'nocodb';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid='public.paper_agreement_upload_requests'::regclass AND conname='paper_upload_storage_provider_check') THEN
  ALTER TABLE public.paper_agreement_upload_requests ADD CONSTRAINT paper_upload_storage_provider_check CHECK(storage_provider IN ('nocodb','google_drive'));
 END IF;
END $$;
CREATE OR REPLACE FUNCTION public.application_begin_paper_upload(p_actor_email text,p_request_id uuid,p_payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE actor record; participant uuid; practitioner uuid; template uuid; f jsonb; content bytea; hash text; provider text;
 existing public.paper_agreement_upload_requests%ROWTYPE; inserted boolean;
BEGIN
 provider:=COALESCE(NULLIF(p_payload->>'storage_provider',''),'nocodb');
 IF provider NOT IN ('nocodb','google_drive') THEN RAISE EXCEPTION 'Unsupported paper storage provider'; END IF;
 SELECT * INTO actor FROM public.application_access(p_actor_email);
 participant:=NULLIF(p_payload->>'member_id','')::uuid;
 practitioner:=NULLIF(p_payload->>'practitioner_person_id','')::uuid;
 template:=NULLIF(p_payload->>'agreement_template_id','')::uuid;
 PERFORM public.application_require_permission(p_actor_email,'participant.manage',participant);
 IF p_request_id IS NULL OR actor.person_id IS NULL OR practitioner IS NULL THEN RAISE EXCEPTION 'Request, account and practitioner required'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.member_practitioner_assignments a JOIN public.person_roles r
  ON r.person_id=a.practitioner_person_id AND r.role_key='practitioner'
  WHERE a.member_id=participant AND a.practitioner_person_id=practitioner AND a.status='active') THEN
  RAISE EXCEPTION 'Assigned practitioner required'; END IF;
 IF NOT actor.is_document_reviewer AND practitioner<>actor.person_id THEN RAISE EXCEPTION 'Document Reviewer permission required to upload on behalf of another practitioner'; END IF;
 IF template IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.agreement_templates WHERE agreement_template_id=template AND active) THEN RAISE EXCEPTION 'Active template required'; END IF;
 IF jsonb_typeof(p_payload->'files') IS DISTINCT FROM 'array' OR jsonb_array_length(p_payload->'files')<>1 THEN RAISE EXCEPTION 'Exactly one paper document required'; END IF;
 f:=p_payload->'files'->0;
 IF length(COALESCE(f->>'name','')) NOT BETWEEN 1 AND 160 OR f->>'name' ~ '[[:cntrl:]/\\]' THEN RAISE EXCEPTION 'Safe document filename required'; END IF;
 IF length(COALESCE(f->>'data','')) NOT BETWEEN 12 AND 6990508 OR (f->>'data') !~ '^[A-Za-z0-9+/]+={0,2}$' OR length(f->>'data')%4<>0 THEN RAISE EXCEPTION 'Bounded base64 content required'; END IF;
 content:=decode(f->>'data','base64');
 IF octet_length(content)>5242880 OR replace(encode(content,'base64'),E'\n','')<>f->>'data' THEN RAISE EXCEPTION 'Invalid or oversized document'; END IF;
 IF ((f->>'mimeType'='application/pdf' AND substring(content FROM 1 FOR 5)=decode('255044462d','hex')) OR
  (f->>'mimeType'='image/png' AND substring(content FROM 1 FOR 8)=decode('89504e470d0a1a0a','hex')) OR
  (f->>'mimeType'='image/jpeg' AND substring(content FROM 1 FOR 3)=decode('ffd8ff','hex'))) IS NOT TRUE THEN RAISE EXCEPTION 'PDF, PNG or JPEG content required'; END IF;
 hash:=encode(sha256(convert_to(p_payload::text,'UTF8')),'hex');
 INSERT INTO public.paper_agreement_upload_requests(request_id,owner_email,owner_person_id,member_id,practitioner_person_id,agreement_template_id,payload_sha256,storage_provider)
 VALUES(p_request_id,lower(btrim(p_actor_email)),actor.person_id,participant,practitioner,template,hash,provider)
 ON CONFLICT(request_id) DO NOTHING;
 inserted:=FOUND;
 SELECT * INTO STRICT existing FROM public.paper_agreement_upload_requests WHERE request_id=p_request_id FOR UPDATE;
 IF existing.owner_person_id<>actor.person_id OR existing.owner_email<>lower(btrim(p_actor_email)) OR existing.payload_sha256<>hash THEN RAISE EXCEPTION 'Paper request owner or payload conflict'; END IF;
 RETURN jsonb_build_object('request_id',p_request_id,'state',existing.status,'proceed',inserted,'storage_provider',existing.storage_provider,'member_agreement_id',existing.member_agreement_id);
END $$;

CREATE OR REPLACE FUNCTION public.application_complete_paper_upload(p_actor_email text,p_request_id uuid,p_evidence jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path=public,pg_temp AS $$
DECLARE request public.paper_agreement_upload_requests%ROWTYPE; agreement uuid; file jsonb; provider text;
BEGIN
 SELECT * INTO STRICT request FROM public.paper_agreement_upload_requests WHERE request_id=p_request_id FOR UPDATE;
 PERFORM public.application_require_permission(p_actor_email,'participant.manage',request.member_id);
 IF request.owner_email<>lower(btrim(p_actor_email)) OR request.owner_person_id IS DISTINCT FROM (SELECT person_id FROM public.application_access(p_actor_email)) THEN RAISE EXCEPTION 'Paper request owner conflict'; END IF;
 IF request.status='committed' THEN
  IF request.evidence IS DISTINCT FROM p_evidence THEN RAISE EXCEPTION 'Paper evidence conflict'; END IF;
  RETURN jsonb_build_object('request_id',p_request_id,'state','committed','member_agreement_id',request.member_agreement_id,'storage_provider',request.storage_provider);
 END IF;
 IF request.status<>'pending_upload' THEN RAISE EXCEPTION 'Paper upload request is cancelled'; END IF;
 IF jsonb_typeof(p_evidence) IS DISTINCT FROM 'array' OR jsonb_array_length(p_evidence)<>1 THEN RAISE EXCEPTION 'One stored evidence attachment required'; END IF;
 file:=p_evidence->0;
 provider:=COALESCE(NULLIF(file->>'storage_provider',''),'nocodb');
 IF provider<>request.storage_provider THEN RAISE EXCEPTION 'Evidence storage provider differs from reserved request'; END IF;
 IF provider='google_drive' THEN
  IF length(COALESCE(file->>'drive_file_id','')) NOT BETWEEN 10 AND 200 OR (file->>'drive_file_id') !~ '^[A-Za-z0-9_-]+$'
    OR file->>'web_url' IS DISTINCT FROM ('https://drive.google.com/file/d/'||(file->>'drive_file_id')||'/view')
    OR file ? 'path' OR file ? 'signedPath' THEN RAISE EXCEPTION 'Canonical private Google Drive evidence reference required'; END IF;
 ELSIF provider='nocodb' THEN
  IF length(COALESCE(file->>'path','')) NOT BETWEEN 2 AND 1024 OR COALESCE(file->>'path','') !~ '^[A-Za-z0-9_-][A-Za-z0-9_./-]+$' OR file->>'path' LIKE '%..%' OR file->>'path' LIKE '%//%'
    OR file ? 'drive_file_id' THEN RAISE EXCEPTION 'Storage-relative NocoDB evidence path required'; END IF;
 ELSE RAISE EXCEPTION 'Unsupported paper evidence storage provider';
 END IF;
 SELECT member_agreement_id INTO STRICT agreement FROM public.issue19_create_member_agreement(p_actor_email,request.member_id,request.practitioner_person_id,request.agreement_template_id,'paper','pending_review',p_evidence,NULL);
 UPDATE public.paper_agreement_upload_requests SET status='committed',member_agreement_id=agreement,evidence=p_evidence,completed_at=now() WHERE request_id=p_request_id;
 INSERT INTO public.audit_log(actor,action,entity_type,entity_id,details)
 VALUES(lower(btrim(p_actor_email)),'member_agreement.paper_uploaded','member_agreement',agreement::text,jsonb_build_object('request_id',p_request_id,'member_id',request.member_id,'actor_person_id',request.owner_person_id,'storage_provider',request.storage_provider));
 RETURN jsonb_build_object('request_id',p_request_id,'state','committed','member_agreement_id',agreement,'storage_provider',request.storage_provider);
END $$;


-- SignatureGate #61: one issued release per product.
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

CREATE TRIGGER trg_sg_guard_single_issued_release BEFORE INSERT ON public.releases FOR EACH ROW EXECUTE FUNCTION public.sg_guard_single_issued_release();

COMMIT;

BEGIN;

-- SignatureGate #50: participant appointment history.
-- The scheduling provider owns bookings, calendars, reminders and guest links. These tables hold the
-- minimum needed to show history: no questions, answers, messages, phone numbers, reasons or join links.
CREATE TABLE IF NOT EXISTS public.appointment_provider_hosts (
  provider text NOT NULL CHECK (provider ~ '^[a-z][a-z0-9_-]{1,39}$'),
  provider_host_id text NOT NULL CHECK (btrim(provider_host_id) <> '' AND length(provider_host_id) <= 200),
  practitioner_person_id uuid NOT NULL REFERENCES public.people(person_id) ON DELETE RESTRICT,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (provider, provider_host_id)
);
REVOKE ALL ON public.appointment_provider_hosts FROM PUBLIC;
COMMENT ON TABLE public.appointment_provider_hosts IS
  'Reviewed mapping of a scheduling host account to one practitioner. Never inferred from a name or email.';

CREATE TABLE IF NOT EXISTS public.appointments (
  appointment_id uuid PRIMARY KEY DEFAULT public.uuid_generate_v4(),
  provider text NOT NULL CHECK (provider ~ '^[a-z][a-z0-9_-]{1,39}$'),
  provider_booking_id text NOT NULL,
  previous_booking_ids text[] NOT NULL DEFAULT '{}',
  provider_host_id text NOT NULL,
  practitioner_person_id uuid REFERENCES public.people(person_id) ON DELETE RESTRICT,
  participant_person_id uuid REFERENCES public.people(person_id) ON DELETE RESTRICT,
  booking_name text,
  booking_email text,
  appointment_type text,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  status text NOT NULL CHECK (status IN ('requested','scheduled','cancelled','declined','expired')),
  status_at timestamptz NOT NULL,
  details_at timestamptz NOT NULL,
  cancel_url text,
  reschedule_url text,
  attendance text CHECK (attendance IN ('attended','no_show')),
  attendance_recorded_at timestamptz,
  attendance_recorded_by uuid REFERENCES public.people(person_id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT appointments_provider_booking_key UNIQUE (provider, provider_booking_id),
  CONSTRAINT appointments_time_check CHECK (ends_at > starts_at),
  CONSTRAINT appointments_contact_cleared_check CHECK
    (participant_person_id IS NULL OR (booking_name IS NULL AND booking_email IS NULL)),
  CONSTRAINT appointments_attendance_actor_check CHECK
    (attendance IS NULL OR (attendance_recorded_at IS NOT NULL AND attendance_recorded_by IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS appointments_participant_idx ON public.appointments(participant_person_id, starts_at DESC);
CREATE INDEX IF NOT EXISTS appointments_practitioner_idx ON public.appointments(practitioner_person_id, starts_at DESC);
REVOKE ALL ON public.appointments FROM PUBLIC;
COMMENT ON TABLE public.appointments IS
  'One row per provider booking or group seat. The booking contact is held only until a reviewer links a person.';
COMMENT ON COLUMN public.appointments.cancel_url IS
  'Bearer link: anyone holding it can cancel. Returned only to the linked participant; never logged or audited.';
COMMENT ON COLUMN public.appointments.reschedule_url IS
  'Bearer link: anyone holding it can move the booking. Returned only to the linked participant; never logged or audited.';

CREATE TABLE IF NOT EXISTS public.appointment_provider_events (
  provider text NOT NULL,
  delivery_id text NOT NULL CHECK (btrim(delivery_id) <> '' AND length(delivery_id) <= 200),
  event_type text NOT NULL,
  provider_booking_id text NOT NULL,
  outcome text NOT NULL CHECK (outcome IN ('applied','unchanged')),
  sent_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (provider, delivery_id)
);
REVOKE ALL ON public.appointment_provider_events FROM PUBLIC;
COMMENT ON TABLE public.appointment_provider_events IS
  'Durable receipt per provider delivery; a repeated delivery changes nothing. Payloads are not stored.';

-- Called by the n8n workflow after it has verified the request signature and removed unneeded fields.
CREATE OR REPLACE FUNCTION public.application_ingest_appointment_event(p_provider text, p_event jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path = public, pg_temp AS $appt$
DECLARE
  v_delivery text := NULLIF(btrim(p_event->>'delivery_id'), '');
  v_type text := p_event->>'event_type';
  v_sent timestamptz := (p_event->>'sent_at')::timestamptz;
  v_status_at timestamptz := COALESCE((p_event->>'status_at')::timestamptz, v_sent);
  v_host text := NULLIF(btrim(p_event->>'host_id'), '');
  v_receipt public.appointment_provider_events%ROWTYPE;
  v_row public.appointments%ROWTYPE;
  v_old public.appointments%ROWTYPE;
  v_booking jsonb;
  v_id text;
  v_replaces text;
  v_target text;
  v_practitioner uuid;
  v_fresh boolean;
  v_found boolean;
  v_before text;
  v_applied integer := 0;
BEGIN
  IF v_delivery IS NULL OR v_host IS NULL OR v_sent IS NULL OR p_provider IS NULL
     OR v_type IS NULL OR v_type NOT IN ('requested','scheduled','rescheduled','cancelled','declined','expired')
     OR jsonb_typeof(p_event->'bookings') IS DISTINCT FROM 'array'
     OR jsonb_array_length(p_event->'bookings') NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Invalid appointment event';
  END IF;
  -- One event at a time per provider: a move, its cancellation and a retry cannot interleave.
  PERFORM pg_advisory_xact_lock(hashtextextended('appointment_ingest:' || p_provider, 0));

  SELECT * INTO v_receipt FROM public.appointment_provider_events
    WHERE provider = p_provider AND delivery_id = v_delivery;
  IF FOUND THEN
    IF v_receipt.event_type <> v_type
       OR v_receipt.provider_booking_id IS DISTINCT FROM p_event->'bookings'->0->>'booking_id' THEN
      RAISE EXCEPTION 'Delivery identifier was already used for a different event';
    END IF;
    RETURN jsonb_build_object('outcome', 'duplicate', 'applied', 0);
  END IF;

  SELECT host.practitioner_person_id INTO v_practitioner FROM public.appointment_provider_hosts host
    JOIN public.person_roles role ON role.person_id = host.practitioner_person_id AND role.role_key = 'practitioner'
    WHERE host.provider = p_provider AND host.provider_host_id = v_host AND host.status = 'active';

  FOR v_booking IN SELECT value FROM jsonb_array_elements(p_event->'bookings') LOOP
    v_id := NULLIF(btrim(v_booking->>'booking_id'), '');
    v_replaces := NULLIF(btrim(v_booking->>'replaces_booking_id'), '');
    v_fresh := COALESCE((v_booking->>'details_current')::boolean, false);
    IF v_id IS NULL OR length(v_id) > 200 OR v_id = v_replaces THEN RAISE EXCEPTION 'Invalid appointment event'; END IF;

    -- A moved group seat gets a new identifier. Keep the same appointment, its person link and its history.
    IF v_replaces IS NOT NULL THEN
      SELECT * INTO v_old FROM public.appointments WHERE provider = p_provider AND provider_booking_id = v_replaces FOR UPDATE;
      IF FOUND THEN
        SELECT * INTO v_row FROM public.appointments WHERE provider = p_provider AND provider_booking_id = v_id FOR UPDATE;
        IF FOUND THEN
          -- The new seat's own event arrived first. Fold the old row into it.
          DELETE FROM public.appointments WHERE appointment_id = v_old.appointment_id;
          UPDATE public.appointments SET
            previous_booking_ids = previous_booking_ids || v_old.previous_booking_ids || v_replaces,
            participant_person_id = COALESCE(participant_person_id, v_old.participant_person_id),
            booking_name = CASE WHEN COALESCE(participant_person_id, v_old.participant_person_id) IS NULL THEN booking_name END,
            booking_email = CASE WHEN COALESCE(participant_person_id, v_old.participant_person_id) IS NULL THEN booking_email END,
            updated_at = now()
            WHERE appointment_id = v_row.appointment_id;
          INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
            VALUES (p_provider, 'appointment.merged', 'appointment', v_row.appointment_id::text,
              jsonb_build_object('merged_appointment_id', v_old.appointment_id, 'delivery_id', v_delivery));
        ELSE
          -- The old seat reads as cancelled once it is left; the move itself is not a cancellation.
          UPDATE public.appointments SET provider_booking_id = v_id,
            previous_booking_ids = previous_booking_ids || v_replaces,
            status = CASE WHEN status = 'cancelled' THEN 'scheduled' ELSE status END, updated_at = now()
            WHERE appointment_id = v_old.appointment_id;
        END IF;
      END IF;
    END IF;

    v_target := CASE v_type WHEN 'rescheduled' THEN 'scheduled' ELSE v_type END;
    SELECT * INTO v_row FROM public.appointments
      WHERE provider = p_provider AND (provider_booking_id = v_id OR v_id = ANY(previous_booking_ids)) FOR UPDATE;
    v_found := FOUND;
    IF v_found AND v_row.provider_booking_id <> v_id THEN CONTINUE; END IF;  -- Late event for a seat already moved on.

    IF NOT v_found THEN
      INSERT INTO public.appointments(provider, provider_booking_id, previous_booking_ids, provider_host_id,
        practitioner_person_id, booking_name, booking_email, appointment_type, starts_at, ends_at,
        status, status_at, details_at, cancel_url, reschedule_url)
      VALUES (p_provider, v_id, CASE WHEN v_replaces IS NULL THEN '{}'::text[] ELSE ARRAY[v_replaces] END, v_host,
        v_practitioner, left(NULLIF(btrim(v_booking->>'name'), ''), 200),
        left(NULLIF(lower(btrim(v_booking->>'email')), ''), 320), left(NULLIF(btrim(v_booking->>'type'), ''), 200),
        (v_booking->>'starts_at')::timestamptz, (v_booking->>'ends_at')::timestamptz,
        v_target, v_status_at, CASE WHEN v_fresh THEN v_sent ELSE '-infinity'::timestamptz END,
        NULLIF(v_booking->>'cancel_url', ''), NULLIF(v_booking->>'reschedule_url', ''))
      RETURNING * INTO v_row;
      v_before := NULL;
    ELSE
      v_before := v_row.status || '|' || v_row.starts_at::text || '|' || v_row.ends_at::text || '|' || v_row.provider_host_id;
      -- Times come from the newest delivery that read them live. Status follows when the provider says it
      -- happened, so a delayed retry cannot undo a later decision. An ending always wins and is final.
      UPDATE public.appointments SET
        status = CASE WHEN status IN ('cancelled','declined','expired') OR v_type = 'rescheduled' THEN status
          WHEN v_target IN ('cancelled','declined','expired') OR v_status_at >= status_at THEN v_target ELSE status END,
        status_at = CASE WHEN status IN ('cancelled','declined','expired') OR v_type = 'rescheduled'
          THEN status_at ELSE GREATEST(status_at, v_status_at) END,
        starts_at = CASE WHEN v_fresh AND v_sent >= details_at THEN (v_booking->>'starts_at')::timestamptz ELSE starts_at END,
        ends_at = CASE WHEN v_fresh AND v_sent >= details_at THEN (v_booking->>'ends_at')::timestamptz ELSE ends_at END,
        appointment_type = CASE WHEN v_fresh AND v_sent >= details_at
          THEN COALESCE(left(NULLIF(btrim(v_booking->>'type'), ''), 200), appointment_type) ELSE appointment_type END,
        cancel_url = CASE WHEN v_fresh AND v_sent >= details_at THEN NULLIF(v_booking->>'cancel_url', '') ELSE cancel_url END,
        reschedule_url = CASE WHEN v_fresh AND v_sent >= details_at THEN NULLIF(v_booking->>'reschedule_url', '') ELSE reschedule_url END,
        booking_name = CASE WHEN participant_person_id IS NULL
          THEN COALESCE(left(NULLIF(btrim(v_booking->>'name'), ''), 200), booking_name) END,
        booking_email = CASE WHEN participant_person_id IS NULL
          THEN COALESCE(left(NULLIF(lower(btrim(v_booking->>'email')), ''), 320), booking_email) END,
        practitioner_person_id = CASE WHEN provider_host_id = v_host
          THEN COALESCE(practitioner_person_id, v_practitioner) ELSE v_practitioner END,
        provider_host_id = v_host,
        details_at = CASE WHEN v_fresh THEN GREATEST(details_at, v_sent) ELSE details_at END,
        updated_at = now()
        WHERE appointment_id = v_row.appointment_id RETURNING * INTO v_row;
    END IF;

    IF v_before IS DISTINCT FROM
       (v_row.status || '|' || v_row.starts_at::text || '|' || v_row.ends_at::text || '|' || v_row.provider_host_id) THEN
      v_applied := v_applied + 1;
      INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
        VALUES (p_provider, 'appointment.' || v_type, 'appointment', v_row.appointment_id::text,
          jsonb_build_object('delivery_id', v_delivery, 'status', v_row.status,
            'previous_status', split_part(v_before, '|', 1), 'starts_at', v_row.starts_at));
    END IF;
  END LOOP;

  INSERT INTO public.appointment_provider_events(provider, delivery_id, event_type, provider_booking_id, outcome, sent_at)
    VALUES (p_provider, v_delivery, v_type, p_event->'bookings'->0->>'booking_id',
      CASE WHEN v_applied > 0 THEN 'applied' ELSE 'unchanged' END, v_sent);
  RETURN jsonb_build_object('outcome', CASE WHEN v_applied > 0 THEN 'applied' ELSE 'unchanged' END, 'applied', v_applied);
END;
$appt$;

-- The signed-in person's own appointments. Needs an active account link, not a role or a scheduling account.
CREATE OR REPLACE FUNCTION public.application_my_appointments(p_actor_email text)
RETURNS TABLE(appointment_id uuid, appointment_type text, starts_at timestamptz, ends_at timestamptz, status text,
  attendance text, practitioner_name text, is_upcoming boolean, cancel_url text, reschedule_url text)
LANGUAGE sql STABLE SET search_path = public, pg_temp AS $appt$
SELECT a.appointment_id, a.appointment_type, a.starts_at, a.ends_at, a.status, a.attendance, practitioner.display_name,
  open.yes, CASE WHEN open.yes THEN a.cancel_url END, CASE WHEN open.yes THEN a.reschedule_url END
FROM public.person_app_accounts account
JOIN public.appointments a ON a.participant_person_id = account.person_id
LEFT JOIN public.people practitioner ON practitioner.person_id = a.practitioner_person_id
CROSS JOIN LATERAL (SELECT a.status IN ('requested','scheduled') AND a.ends_at > now() AS yes) open
WHERE account.status = 'active' AND account.email_normalized = lower(btrim(p_actor_email))
ORDER BY a.starts_at DESC, a.appointment_id;
$appt$;

-- Document Reviewers see linked appointments. A practitioner sees only bookings they host, for people
-- currently assigned to them. Guest links are never returned to staff.
CREATE OR REPLACE FUNCTION public.application_staff_appointments(p_actor_email text, p_person_id uuid DEFAULT NULL)
RETURNS TABLE(appointment_id uuid, participant_person_id uuid, participant_name text, practitioner_person_id uuid,
  practitioner_name text, appointment_type text, starts_at timestamptz, ends_at timestamptz, status text,
  attendance text, is_upcoming boolean, can_record_attendance boolean)
LANGUAGE sql STABLE SET search_path = public, pg_temp AS $appt$
SELECT a.appointment_id, a.participant_person_id, participant.display_name, a.practitioner_person_id,
  practitioner.display_name, a.appointment_type, a.starts_at, a.ends_at, a.status, a.attendance,
  a.status IN ('requested','scheduled') AND a.ends_at > now(), a.status = 'scheduled' AND a.starts_at <= now()
FROM public.person_app_accounts account
JOIN public.appointments a ON a.participant_person_id IS NOT NULL
JOIN public.people participant ON participant.person_id = a.participant_person_id
LEFT JOIN public.people practitioner ON practitioner.person_id = a.practitioner_person_id
WHERE account.status = 'active' AND account.email_normalized = lower(btrim(p_actor_email))
  AND (p_person_id IS NULL OR a.participant_person_id = p_person_id)
  AND (public.issue19_has_role(p_actor_email, 'document_reviewer')
    OR (a.practitioner_person_id = account.person_id AND public.issue19_has_role(p_actor_email, 'practitioner')
      AND EXISTS (SELECT 1 FROM public.members m JOIN public.member_practitioner_assignments assigned USING (member_id)
        WHERE m.person_id = a.participant_person_id AND assigned.practitioner_person_id = account.person_id
          AND assigned.status = 'active')))
ORDER BY a.starts_at DESC, a.appointment_id;
$appt$;

CREATE OR REPLACE FUNCTION public.application_record_appointment_attendance(
  p_actor_email text, p_appointment_id uuid, p_attendance text)
RETURNS boolean LANGUAGE plpgsql SET search_path = public, pg_temp AS $appt$
DECLARE v_row public.appointments%ROWTYPE; v_actor uuid;
BEGIN
  SELECT person_id INTO v_actor FROM public.person_app_accounts
    WHERE status = 'active' AND email_normalized = lower(btrim(p_actor_email));
  SELECT * INTO v_row FROM public.appointments WHERE appointment_id = p_appointment_id FOR UPDATE;
  IF NOT EXISTS (SELECT 1 FROM public.application_staff_appointments(p_actor_email) s
      WHERE s.appointment_id = p_appointment_id) THEN
    RAISE EXCEPTION 'Appointment is not available to this account';
  END IF;
  IF p_attendance IS NOT NULL AND p_attendance NOT IN ('attended','no_show') THEN
    RAISE EXCEPTION 'Attendance must be attended or no_show';
  END IF;
  IF v_row.status <> 'scheduled' OR v_row.starts_at > now() THEN
    RAISE EXCEPTION 'Attendance can be recorded only for a scheduled appointment that has started';
  END IF;
  IF v_row.attendance IS NOT DISTINCT FROM p_attendance THEN RETURN false; END IF;
  UPDATE public.appointments SET attendance = p_attendance, updated_at = now(),
    attendance_recorded_at = CASE WHEN p_attendance IS NOT NULL THEN now() END,
    attendance_recorded_by = CASE WHEN p_attendance IS NOT NULL THEN v_actor END
    WHERE appointment_id = p_appointment_id;
  INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
    VALUES (lower(btrim(p_actor_email)), 'appointment.attendance_recorded', 'appointment', p_appointment_id::text,
      jsonb_build_object('before', v_row.attendance, 'after', p_attendance));
  RETURN true;
END;
$appt$;

-- Bookings that need a person. An equal email is shown as a suggestion and never links anything by itself.
CREATE OR REPLACE FUNCTION public.application_appointment_review_queue(p_actor_email text)
RETURNS TABLE(appointment_id uuid, provider text, provider_booking_id text, booking_name text, booking_email text,
  appointment_type text, starts_at timestamptz, status text, practitioner_name text, provider_host_id text,
  needs_participant boolean, needs_practitioner boolean, candidates jsonb)
LANGUAGE sql STABLE SET search_path = public, pg_temp AS $appt$
SELECT a.appointment_id, a.provider, a.provider_booking_id, a.booking_name, a.booking_email, a.appointment_type,
  a.starts_at, a.status, practitioner.display_name, a.provider_host_id,
  a.participant_person_id IS NULL, a.practitioner_person_id IS NULL,
  CASE WHEN a.participant_person_id IS NULL THEN COALESCE((
    SELECT jsonb_agg(jsonb_build_object('person_id', p.person_id, 'display_name', p.display_name)
      ORDER BY p.display_name, p.person_id)
    FROM public.people p WHERE EXISTS (SELECT 1 FROM public.members m WHERE m.person_id = p.person_id)
      AND p.person_id IN (SELECT e.person_id FROM public.v_person_emails e WHERE e.email_normalized = a.booking_email)),
    '[]'::jsonb) ELSE '[]'::jsonb END
FROM public.appointments a
LEFT JOIN public.people practitioner ON practitioner.person_id = a.practitioner_person_id
WHERE public.issue19_has_role(p_actor_email, 'document_reviewer')
  AND (a.participant_person_id IS NULL OR a.practitioner_person_id IS NULL)
ORDER BY a.starts_at, a.appointment_id;
$appt$;

-- Link, correct or (with a null person) remove a link. Linking clears the booking contact.
CREATE OR REPLACE FUNCTION public.application_link_appointment_participant(
  p_actor_email text, p_appointment_id uuid, p_person_id uuid, p_reason text)
RETURNS boolean LANGUAGE plpgsql SET search_path = public, pg_temp AS $appt$
DECLARE v_row public.appointments%ROWTYPE;
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'document_reviewer') THEN
    RAISE EXCEPTION 'Document Reviewer permission required';
  END IF;
  IF NULLIF(btrim(p_reason), '') IS NULL THEN RAISE EXCEPTION 'A reason is required'; END IF;
  SELECT * INTO v_row FROM public.appointments WHERE appointment_id = p_appointment_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Appointment not found'; END IF;
  IF p_person_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.members WHERE person_id = p_person_id) THEN
    RAISE EXCEPTION 'Select a person with an enrollment record';
  END IF;
  IF v_row.participant_person_id IS NOT DISTINCT FROM p_person_id THEN RETURN false; END IF;
  UPDATE public.appointments SET participant_person_id = p_person_id, updated_at = now(),
    booking_name = CASE WHEN p_person_id IS NULL THEN booking_name END,
    booking_email = CASE WHEN p_person_id IS NULL THEN booking_email END
    WHERE appointment_id = p_appointment_id;
  INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
    VALUES (lower(btrim(p_actor_email)), 'appointment.participant_linked', 'appointment', p_appointment_id::text,
      jsonb_build_object('before_person_id', v_row.participant_person_id, 'after_person_id', p_person_id,
        'reason', btrim(p_reason)));
  RETURN true;
END;
$appt$;

CREATE OR REPLACE FUNCTION public.application_appointment_hosts(p_actor_email text)
RETURNS TABLE(provider text, provider_host_id text, practitioner_person_id uuid, practitioner_name text,
  status text, unassigned_appointments bigint)
LANGUAGE sql STABLE SET search_path = public, pg_temp AS $appt$
WITH seen AS (
  SELECT a.provider, a.provider_host_id, count(*) FILTER (WHERE a.practitioner_person_id IS NULL) AS unassigned
  FROM public.appointments a GROUP BY 1, 2
)
SELECT provider, provider_host_id, host.practitioner_person_id, person.display_name,
  COALESCE(host.status, 'unmapped'), COALESCE(seen.unassigned, 0)
FROM public.appointment_provider_hosts host
FULL JOIN seen USING (provider, provider_host_id)
LEFT JOIN public.people person ON person.person_id = host.practitioner_person_id
WHERE public.issue19_has_role(p_actor_email, 'directory_manager')
ORDER BY provider, provider_host_id;
$appt$;

-- Map a host account to a practitioner, or (with a null person) end the mapping. Earlier appointments keep
-- the practitioner they already have; only unassigned ones are filled in.
CREATE OR REPLACE FUNCTION public.application_set_appointment_host(
  p_actor_email text, p_provider text, p_provider_host_id text, p_practitioner_person_id uuid, p_reason text)
RETURNS boolean LANGUAGE plpgsql SET search_path = public, pg_temp AS $appt$
DECLARE v_old public.appointment_provider_hosts%ROWTYPE; v_host text := btrim(p_provider_host_id);
BEGIN
  IF NOT public.issue19_has_role(p_actor_email, 'directory_manager') THEN
    RAISE EXCEPTION 'Directory manager permission required';
  END IF;
  IF NULLIF(btrim(p_reason), '') IS NULL THEN RAISE EXCEPTION 'A reason is required'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('appointment_ingest:' || p_provider, 0));
  SELECT * INTO v_old FROM public.appointment_provider_hosts
    WHERE provider = p_provider AND provider_host_id = v_host FOR UPDATE;
  IF p_practitioner_person_id IS NULL THEN
    IF v_old.status IS DISTINCT FROM 'active' THEN RETURN false; END IF;
    UPDATE public.appointment_provider_hosts SET status = 'inactive', updated_at = now()
      WHERE provider = p_provider AND provider_host_id = v_host;
  ELSE
    IF NOT EXISTS (SELECT 1 FROM public.person_roles WHERE person_id = p_practitioner_person_id AND role_key = 'practitioner') THEN
      RAISE EXCEPTION 'The selected person needs the practitioner appointment';
    END IF;
    IF v_old.status = 'active' AND v_old.practitioner_person_id = p_practitioner_person_id THEN RETURN false; END IF;
    INSERT INTO public.appointment_provider_hosts(provider, provider_host_id, practitioner_person_id)
      VALUES (p_provider, v_host, p_practitioner_person_id)
      ON CONFLICT (provider, provider_host_id) DO UPDATE
        SET practitioner_person_id = EXCLUDED.practitioner_person_id, status = 'active', updated_at = now();
    UPDATE public.appointments SET practitioner_person_id = p_practitioner_person_id, updated_at = now()
      WHERE provider = p_provider AND provider_host_id = v_host AND practitioner_person_id IS NULL;
  END IF;
  INSERT INTO public.audit_log(actor, action, entity_type, entity_id, details)
    VALUES (lower(btrim(p_actor_email)), 'appointment_host.changed', 'appointment_host', p_provider || ':' || v_host,
      jsonb_build_object('before_person_id', CASE WHEN v_old.status = 'active' THEN v_old.practitioner_person_id END,
        'after_person_id', p_practitioner_person_id, 'reason', btrim(p_reason)));
  RETURN true;
END;
$appt$;

CREATE OR REPLACE FUNCTION public.application_appointment_integration_status(p_actor_email text)
RETURNS TABLE(provider text, last_received_at timestamptz, received_last_7_days bigint,
  needs_participant bigint, needs_practitioner bigint)
LANGUAGE sql STABLE SET search_path = public, pg_temp AS $appt$
SELECT e.provider, max(e.received_at), count(*) FILTER (WHERE e.received_at > now() - interval '7 days'),
  (SELECT count(*) FROM public.appointments a WHERE a.provider = e.provider AND a.participant_person_id IS NULL),
  (SELECT count(*) FROM public.appointments a WHERE a.provider = e.provider AND a.practitioner_person_id IS NULL)
FROM public.appointment_provider_events e
WHERE public.issue19_has_role(p_actor_email, 'document_reviewer')
   OR public.issue19_has_role(p_actor_email, 'directory_manager')
GROUP BY e.provider ORDER BY e.provider;
$appt$;

COMMIT;
