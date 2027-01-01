-- SignatureGate #50: provider-neutral appointment history. Adds objects only; no existing row or function changes.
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
