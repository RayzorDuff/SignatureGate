-- Rollback-only checks for Issue #50 appointment history. Synthetic people and bookings only.
\set ON_ERROR_STOP on
BEGIN;
CREATE FUNCTION pg_temp.booking(p_id text, p_start timestamptz, p_extra jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('booking_id',p_id,'details_current',true,'starts_at',p_start,'ends_at',p_start+interval '1 hour',
    'type','Synthetic session','name','Synthetic Guest','email','Shared50@example.invalid',
    'cancel_url','https://schedule.example.invalid/'||p_id||'/cancel',
    'reschedule_url','https://schedule.example.invalid/'||p_id||'/reschedule') || p_extra $$;
CREATE FUNCTION pg_temp.send(p_delivery text, p_type text, p_sent timestamptz, p_status_at timestamptz, VARIADIC p_bookings jsonb[])
RETURNS text LANGUAGE sql AS $$
  SELECT public.application_ingest_appointment_event('tymeslot', jsonb_build_object('delivery_id',p_delivery,'event_type',p_type,
    'sent_at',p_sent,'status_at',p_status_at,'host_id','501','bookings',to_jsonb(p_bookings)))->>'outcome' $$;
CREATE FUNCTION pg_temp.refused(p_sql text, p_message text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN EXECUTE p_sql; EXCEPTION WHEN OTHERS THEN
    IF position(p_message in SQLERRM) > 0 THEN RETURN; END IF;
    RAISE EXCEPTION 'Wrong refusal for %: %', p_sql, SQLERRM;
  END;
  RAISE EXCEPTION 'Not refused: %', p_sql;
END $$;
DO $$
DECLARE
  n timestamptz := now();
  reviewer uuid; manager uuid; guide uuid; other_guide uuid; alice uuid; bob uuid;
  alice_member uuid; bob_member uuid; appt uuid; past uuid; seat uuid; row public.appointments%ROWTYPE;
BEGIN
  INSERT INTO public.people(display_name) VALUES ('Synthetic 50 Reviewer') RETURNING person_id INTO reviewer;
  INSERT INTO public.people(display_name) VALUES ('Synthetic 50 Manager') RETURNING person_id INTO manager;
  INSERT INTO public.people(display_name) VALUES ('Synthetic 50 Guide') RETURNING person_id INTO guide;
  INSERT INTO public.people(display_name) VALUES ('Synthetic 50 Other Guide') RETURNING person_id INTO other_guide;
  INSERT INTO public.people(display_name,first_name,last_name) VALUES ('Alice Synthetic50','Alice','Synthetic50') RETURNING person_id INTO alice;
  INSERT INTO public.members(person_id,status) VALUES (alice,'active') RETURNING member_id INTO alice_member;
  INSERT INTO public.people(display_name,first_name,last_name) VALUES ('Bob Synthetic50','Bob','Synthetic50') RETURNING person_id INTO bob;
  INSERT INTO public.members(person_id,status) VALUES (bob,'active') RETURNING member_id INTO bob_member;
  INSERT INTO public.person_app_accounts(person_id,email) VALUES (reviewer,'reviewer50@example.invalid'),(manager,'manager50@example.invalid'),
    (guide,'guide50@example.invalid'),(other_guide,'other-guide50@example.invalid'),(alice,'alice50@example.invalid'),(bob,'bob50@example.invalid');
  INSERT INTO public.person_roles(person_id,role_key,assigned_by) VALUES (reviewer,'document_reviewer','issue50'),
    (manager,'directory_manager','issue50'),(guide,'practitioner','issue50'),(other_guide,'practitioner','issue50');
  INSERT INTO public.member_practitioner_assignments(member_id,practitioner_person_id) VALUES (alice_member,guide),(alice_member,other_guide);
  -- Two people share the address used for the booking.
  INSERT INTO public.member_emails(member_id,email) VALUES (alice_member,'shared50@example.invalid');
  INSERT INTO public.contributor_emails(contributor_id,email) SELECT contributor_id,'shared50@example.invalid' FROM public.contributors WHERE person_id=bob;
  IF NOT FOUND THEN
    WITH c AS (INSERT INTO public.contributors(contributor_type,person_id) VALUES ('individual',bob) RETURNING contributor_id)
      INSERT INTO public.contributor_emails(contributor_id,email) SELECT contributor_id,'shared50@example.invalid' FROM c;
  END IF;

  -- A guest books with no account of any kind. Equal email only suggests candidates.
  ASSERT pg_temp.send('1','scheduled',n,n,pg_temp.booking('meeting:a',n+interval '2 days'))='applied';
  SELECT * INTO row FROM public.appointments WHERE provider_booking_id='meeting:a'; appt := row.appointment_id;
  ASSERT row.participant_person_id IS NULL AND row.practitioner_person_id IS NULL, 'email or host was matched automatically';
  ASSERT (SELECT jsonb_array_length(candidates)=2 AND needs_participant AND needs_practitioner AND booking_email='shared50@example.invalid'
    FROM public.application_appointment_review_queue('reviewer50@example.invalid') WHERE appointment_id=appt), 'duplicate email candidates';
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_my_appointments('alice50@example.invalid')), 'unlinked booking shown to a participant';
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_staff_appointments('reviewer50@example.invalid')), 'unlinked booking in staff history';

  -- Retry of the same delivery, and reuse of its identifier for something else.
  ASSERT pg_temp.send('1','scheduled',n+interval '1 minute',n,pg_temp.booking('meeting:a',n+interval '2 days'))='duplicate';
  PERFORM pg_temp.refused(format('SELECT pg_temp.send(%L,%L,now(),now(),pg_temp.booking(%L,now()))','1','scheduled','meeting:z'),'already used');
  PERFORM pg_temp.refused('SELECT public.application_ingest_appointment_event(''tymeslot'',''{"delivery_id":"x","event_type":"erased"}'')','Invalid appointment event');

  -- Only the right roles may map hosts and link people.
  PERFORM pg_temp.refused(format('SELECT public.application_set_appointment_host(%L,%L,%L,%L,%L)','reviewer50@example.invalid','tymeslot','501',guide,'x'),'Directory manager');
  PERFORM pg_temp.refused(format('SELECT public.application_set_appointment_host(%L,%L,%L,%L,%L)','manager50@example.invalid','tymeslot','501',bob,'x'),'practitioner appointment');
  ASSERT (SELECT status='unmapped' AND unassigned_appointments=1 FROM public.application_appointment_hosts('manager50@example.invalid') WHERE provider_host_id='501');
  ASSERT public.application_set_appointment_host('manager50@example.invalid','tymeslot','501',guide,'Synthetic mapping');
  ASSERT NOT public.application_set_appointment_host('manager50@example.invalid','tymeslot','501',guide,'Synthetic repeat');
  ASSERT (SELECT practitioner_person_id=guide FROM public.appointments WHERE appointment_id=appt), 'mapping did not fill the waiting booking';
  PERFORM pg_temp.refused(format('SELECT public.application_link_appointment_participant(%L,%L,%L,%L)','guide50@example.invalid',appt,alice,'x'),'Document Reviewer');
  PERFORM pg_temp.refused(format('SELECT public.application_link_appointment_participant(%L,%L,%L,%L)','reviewer50@example.invalid',appt,alice,' '),'reason');
  PERFORM pg_temp.refused(format('SELECT public.application_link_appointment_participant(%L,%L,%L,%L)','reviewer50@example.invalid',appt,guide,'x'),'enrollment');
  ASSERT public.application_link_appointment_participant('reviewer50@example.invalid',appt,alice,'Synthetic identity check');
  ASSERT NOT public.application_link_appointment_participant('reviewer50@example.invalid',appt,alice,'Synthetic repeat');
  ASSERT (SELECT booking_name IS NULL AND booking_email IS NULL FROM public.appointments WHERE appointment_id=appt), 'booking contact kept after linking';

  -- Each audience. Guest links reach only the participant.
  ASSERT (SELECT count(*)=1 AND bool_and(is_upcoming AND practitioner_name='Synthetic 50 Guide' AND cancel_url LIKE '%/cancel' AND reschedule_url LIKE '%/reschedule')
    FROM public.application_my_appointments(' ALICE50@example.invalid '));
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_my_appointments('bob50@example.invalid')), 'same contact email exposed another person';
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_my_appointments('shared50@example.invalid')), 'a contact email acted as a sign-in';
  ASSERT (SELECT count(*)=1 FROM public.application_staff_appointments('guide50@example.invalid')), 'assigned host cannot see the booking';
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_staff_appointments('other-guide50@example.invalid')), 'another practitioner saw the booking';
  ASSERT (SELECT count(*)=1 FROM public.application_staff_appointments('reviewer50@example.invalid',alice));
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_staff_appointments('reviewer50@example.invalid',bob));
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_staff_appointments('alice50@example.invalid')), 'participant reached staff history';
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_staff_appointments('manager50@example.invalid')), 'directory manager reached history';
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_appointment_review_queue('guide50@example.invalid'));
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_appointment_hosts('reviewer50@example.invalid'));
  UPDATE public.member_practitioner_assignments SET status='inactive',ended_at=now() WHERE member_id=alice_member AND practitioner_person_id=guide;
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_staff_appointments('guide50@example.invalid')), 'access outlived the assignment';
  UPDATE public.member_practitioner_assignments SET status='active',ended_at=NULL WHERE member_id=alice_member AND practitioner_person_id=guide;

  -- Move, an older delivery arriving late, cancellation, then late and repeated events.
  ASSERT pg_temp.send('2','rescheduled',n+interval '10 minutes',NULL,pg_temp.booking('meeting:a',n+interval '3 days'))='applied';
  ASSERT pg_temp.send('0','scheduled',n+interval '5 minutes',n,pg_temp.booking('meeting:a',n+interval '2 days'))='unchanged';
  ASSERT (SELECT starts_at=n+interval '3 days' AND participant_person_id=alice AND booking_email IS NULL FROM public.appointments WHERE appointment_id=appt), 'older delivery won';
  ASSERT pg_temp.send('3','cancelled',n+interval '20 minutes',n+interval '19 minutes',pg_temp.booking('meeting:a',n+interval '3 days'))='applied';
  ASSERT pg_temp.send('4','scheduled',n+interval '30 minutes',n,pg_temp.booking('meeting:a',n+interval '3 days'))='unchanged';
  ASSERT (SELECT status='cancelled' AND NOT is_upcoming AND cancel_url IS NULL AND reschedule_url IS NULL
    FROM public.application_my_appointments('alice50@example.invalid')), 'cancellation undone or links still offered';

  -- Approval: accepted, moved back to a request, and a delayed copy of the first request.
  PERFORM pg_temp.send('10','requested',n,n,pg_temp.booking('meeting:b',n+interval '4 days'));
  PERFORM pg_temp.send('11','scheduled',n+interval '2 minutes',n+interval '2 minutes',pg_temp.booking('meeting:b',n+interval '4 days'));
  PERFORM pg_temp.send('12','requested',n+interval '9 minutes',n,pg_temp.booking('meeting:b',n+interval '4 days'));
  ASSERT (SELECT status='scheduled' FROM public.appointments WHERE provider_booking_id='meeting:b'), 'delayed request undid the approval';
  PERFORM pg_temp.send('13','requested',n+interval '15 minutes',n+interval '15 minutes',pg_temp.booking('meeting:b',n+interval '5 days'));
  ASSERT (SELECT status='requested' FROM public.appointments WHERE provider_booking_id='meeting:b'), 'moved booking did not return to a request';
  PERFORM pg_temp.send('14','declined',n+interval '16 minutes',n+interval '16 minutes',pg_temp.booking('meeting:b',n+interval '5 days'));

  -- The move is the first thing received; the earlier cancellation still ends the booking.
  PERFORM pg_temp.send('15','rescheduled',n+interval '30 minutes',n+interval '30 minutes',pg_temp.booking('meeting:c',n+interval '5 days'));
  PERFORM pg_temp.send('16','cancelled',n+interval '31 minutes',n+interval '20 minutes',pg_temp.booking('meeting:c',n+interval '5 days'));
  ASSERT (SELECT status='cancelled' FROM public.appointments WHERE provider_booking_id='meeting:c'), 'late cancellation ignored';

  -- A series creates one appointment per session; a late copy never moves sessions changed since.
  PERFORM pg_temp.send('20','scheduled',n,n,pg_temp.booking('meeting:s1',n+interval '6 days'),pg_temp.booking('meeting:s2',n+interval '7 days','{"details_current":false}'));
  PERFORM pg_temp.send('21','rescheduled',n+interval '1 minute',NULL,pg_temp.booking('meeting:s2',n+interval '8 days'));
  PERFORM pg_temp.send('22','scheduled',n+interval '2 minutes',n,pg_temp.booking('meeting:s1',n+interval '6 days'),pg_temp.booking('meeting:s2',n+interval '7 days','{"details_current":false}'));
  ASSERT (SELECT starts_at=n+interval '8 days' FROM public.appointments WHERE provider_booking_id='meeting:s2'), 'series snapshot moved a session back';

  -- A group seat changes identifier when moved. Link and history stay; either arrival order works.
  PERFORM pg_temp.send('30','scheduled',n,n,pg_temp.booking('seat:1',n+interval '2 days'));
  SELECT appointment_id INTO seat FROM public.appointments WHERE provider_booking_id='seat:1';
  PERFORM public.application_link_appointment_participant('reviewer50@example.invalid',seat,bob,'Synthetic seat');
  PERFORM pg_temp.send('31','rescheduled',n+interval '1 minute',NULL,pg_temp.booking('seat:2',n+interval '3 days','{"replaces_booking_id":"seat:1"}'));
  SELECT * INTO row FROM public.appointments WHERE appointment_id=seat;
  ASSERT row.provider_booking_id='seat:2' AND row.participant_person_id=bob AND row.status='scheduled' AND row.starts_at=n+interval '3 days';
  ASSERT pg_temp.send('32','cancelled',n+interval '2 minutes',n+interval '2 minutes',pg_temp.booking('seat:1',n+interval '2 days'))='unchanged', 'the seat left behind cancelled the move';
  PERFORM pg_temp.send('34','cancelled',n+interval '5 minutes',n+interval '5 minutes',pg_temp.booking('seat:3',n+interval '4 days'));
  PERFORM pg_temp.send('33','rescheduled',n+interval '6 minutes',NULL,pg_temp.booking('seat:3',n+interval '4 days','{"replaces_booking_id":"seat:2"}'));
  ASSERT (SELECT count(*)=1 AND bool_and(participant_person_id=bob AND status='cancelled' AND booking_email IS NULL AND previous_booking_ids @> '{seat:1,seat:2}')
    FROM public.appointments WHERE provider_booking_id IN ('seat:1','seat:2','seat:3')), 'moved seat lost its link';

  -- Attendance: scoped staff only, after the start, and correctable.
  PERFORM pg_temp.send('40','scheduled',n,n,pg_temp.booking('meeting:p',n-interval '2 days'));
  SELECT appointment_id INTO past FROM public.appointments WHERE provider_booking_id='meeting:p';
  PERFORM public.application_link_appointment_participant('reviewer50@example.invalid',past,alice,'Synthetic past');
  PERFORM pg_temp.refused(format('SELECT public.application_record_appointment_attendance(%L,%L,%L)','alice50@example.invalid',past,'attended'),'not available');
  PERFORM pg_temp.refused(format('SELECT public.application_record_appointment_attendance(%L,%L,%L)','other-guide50@example.invalid',past,'attended'),'not available');
  PERFORM pg_temp.refused(format('SELECT public.application_record_appointment_attendance(%L,%L,%L)','guide50@example.invalid',past,'late'),'attended or no_show');
  PERFORM pg_temp.refused(format('SELECT public.application_record_appointment_attendance(%L,%L,%L)','guide50@example.invalid',appt,'attended'),'scheduled appointment');
  ASSERT public.application_record_appointment_attendance('guide50@example.invalid',past,'attended');
  ASSERT NOT public.application_record_appointment_attendance('guide50@example.invalid',past,'attended');
  ASSERT public.application_record_appointment_attendance('reviewer50@example.invalid',past,NULL);

  -- Revoked accounts and hosts. History stays; new bookings wait for review.
  UPDATE public.person_app_accounts SET status='disabled' WHERE person_id IN (alice,guide);
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_my_appointments('alice50@example.invalid')), 'disabled participant account';
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_staff_appointments('guide50@example.invalid')), 'disabled practitioner account';
  ASSERT public.application_set_appointment_host('manager50@example.invalid','tymeslot','501',NULL,'Synthetic end');
  PERFORM pg_temp.send('50','scheduled',n,n,pg_temp.booking('meeting:after',n+interval '9 days'));
  ASSERT (SELECT practitioner_person_id IS NULL FROM public.appointments WHERE provider_booking_id='meeting:after'), 'ended mapping still used';
  ASSERT (SELECT practitioner_person_id=guide FROM public.appointments WHERE appointment_id=past), 'history lost its practitioner';

  -- Correcting a wrong link removes it from the first person.
  ASSERT public.application_link_appointment_participant('reviewer50@example.invalid',past,bob,'Synthetic correction');
  ASSERT EXISTS (SELECT 1 FROM public.application_my_appointments('bob50@example.invalid') WHERE appointment_id=past);
  ASSERT public.application_link_appointment_participant('reviewer50@example.invalid',past,NULL,'Synthetic removal');

  ASSERT (SELECT needs_participant>0 AND needs_practitioner=1 AND received_last_7_days>15 FROM public.application_appointment_integration_status('reviewer50@example.invalid') WHERE provider='tymeslot');
  ASSERT NOT EXISTS (SELECT 1 FROM public.application_appointment_integration_status('guide50@example.invalid'));
  ASSERT (SELECT count(*) FROM public.audit_log WHERE entity_type='appointment' AND action='appointment.participant_linked')=5;
  ASSERT NOT EXISTS (SELECT 1 FROM public.audit_log WHERE entity_type IN ('appointment','appointment_host')
    AND details::text ~* 'schedule\.example|shared50|Synthetic Guest'), 'contact or bearer link in the audit log';
  ASSERT NOT has_table_privilege('public','public.appointments','SELECT'), 'appointments readable by everyone';
  RAISE NOTICE 'Appointment history checks passed; rolling back synthetic changes.';
END $$;
ROLLBACK;
