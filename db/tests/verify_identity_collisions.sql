-- Rollback-only check of SignatureGate #14: collision detail and reviewed reuse of a former Participant email.
\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE
  v_actor uuid; v_donations uuid; v_outsider uuid; v_person uuid; v_former uuid; v_donation uuid; v_contributor uuid;
  v_second uuid; v_row record; v_message text; v_people bigint; v_case text; v_match record;
  c_all constant text := 'collision-all@example.invalid';
  c_don constant text := 'collision-donations@example.invalid';
  c_old constant text := 'collision-old@example.invalid';
  v_intake jsonb;
BEGIN
  INSERT INTO public.people(display_name) VALUES ('Collision Reviewer') RETURNING person_id INTO v_actor;
  INSERT INTO public.people(display_name) VALUES ('Collision Donations Reviewer') RETURNING person_id INTO v_donations;
  INSERT INTO public.people(display_name) VALUES ('Collision Outsider') RETURNING person_id INTO v_outsider;
  INSERT INTO public.person_app_accounts(person_id,email) VALUES (v_actor,c_all),(v_donations,c_don),
    (v_outsider,'collision-outsider@example.invalid');
  INSERT INTO public.person_roles(person_id,role_key,assigned_by)
    SELECT v_actor,r,'synthetic_test' FROM unnest(ARRAY['donations_reviewer','document_reviewer','directory_manager','practitioner']) r
    UNION ALL SELECT v_donations,'donations_reviewer','synthetic_test';

  -- A former Participant whose email exists only on the old enrollment record, with donation history.
  INSERT INTO public.people(display_name,first_name,last_name) VALUES ('Synthetic Former','Synthetic','Former') RETURNING person_id INTO v_person;
  INSERT INTO public.members(person_id,email) VALUES (v_person,c_old) RETURNING member_id INTO v_former;
  INSERT INTO public.donations(member_id,provider,provider_reference,amount_cents,currency,donated_at,status)
    VALUES (v_former,'givebutter','synthetic-collision-1',2500,'USD',now(),'verified')
    RETURNING donation_id,contributor_id INTO v_donation,v_contributor;
  UPDATE public.contributor_member_links SET status='ended',ended_at=now(),end_reason='synthetic' WHERE member_id=v_former;
  UPDATE public.members SET status='inactive' WHERE member_id=v_former;
  v_intake := jsonb_build_object('kind','individual','participant',true,'first_name','New','last_name','Person','email',c_old,
    'phone','3035550142','agreement_delivery','Later','practitioner_person_id',v_actor);

  -- The retained Contributor holds the email separately; releasing the enrollment alone must not hide that.
  SELECT * INTO STRICT v_row FROM public.application_identity_collisions(c_all,c_old) WHERE holder_kind='contributor';
  IF v_row.party_id<>v_person OR v_row.holder_status<>'active' THEN RAISE EXCEPTION 'Contributor holder is missing: %',v_row; END IF;
  PERFORM public.issue19_archive_contributor_contact(c_all,'individual',v_person,'email',contributor_email_id,'Belongs to a relative')
    FROM public.contributor_emails WHERE contributor_id=v_contributor;
  SELECT * INTO STRICT v_row FROM public.application_identity_collisions(c_all,upper(c_old));
  IF v_row.field<>'email' OR v_row.holder_kind<>'participant' OR v_row.holder_status<>'inactive' OR v_row.party_id<>v_person
    OR v_row.member_id<>v_former OR v_row.display_name<>'Synthetic Former' THEN RAISE EXCEPTION 'Collision detail is wrong: %',v_row; END IF;
  -- A Donations Reviewer learns the field and status, not who the former Participant is.
  SELECT * INTO STRICT v_row FROM public.application_identity_collisions(c_don,c_old);
  IF v_row.party_id IS NOT NULL OR v_row.member_id IS NOT NULL OR v_row.display_name IS NOT NULL THEN
    RAISE EXCEPTION 'Collision detail exposed a Participant to a Donations Reviewer';
  END IF;
  BEGIN
    PERFORM * FROM public.application_identity_collisions('collision-outsider@example.invalid',c_old);
    RAISE EXCEPTION 'outsider allowed';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Permission denied%' THEN RAISE; END IF; END;

  -- Neither intake path may create a second identity or take the email silently.
  SELECT count(*) INTO v_people FROM public.people;
  FOREACH v_case IN ARRAY ARRAY['contributor','participant','contributor-limited'] LOOP
    v_message := NULL;
    BEGIN
      IF v_case='participant' THEN PERFORM public.application_submit_intake(c_all,public.uuid_generate_v4(),v_intake);
      ELSE PERFORM * FROM public.issue19_create_contributor(CASE v_case WHEN 'contributor' THEN c_all ELSE c_don END,
        'individual','New','Person',NULL,c_old,NULL,'Synthetic'); END IF;
    EXCEPTION WHEN raise_exception THEN v_message := SQLERRM; END;
    IF v_message IS NULL OR v_message NOT LIKE '%email is already held by former Participant%' THEN
      RAISE EXCEPTION '% intake did not explain the collision: %',v_case,v_message;
    END IF;
    IF (v_message LIKE '%Synthetic Former%') IS DISTINCT FROM (v_case<>'contributor-limited') THEN
      RAISE EXCEPTION '% intake showed the wrong holder detail: %',v_case,v_message;
    END IF;
  END LOOP;
  IF (SELECT count(*) FROM public.people)<>v_people THEN RAISE EXCEPTION 'A refused intake left an identity'; END IF;
  -- Provider matching does not attribute a gift to the inactive holder either.
  SELECT * INTO v_match FROM public.match_contributor_identity('givebutter',NULL,c_old,NULL);
  IF v_match.contributor_id IS NOT NULL THEN RAISE EXCEPTION 'Provider matching used an inactive enrollment'; END IF;

  -- Releasing the email needs a Document Reviewer, a reason, an inactive holder and the email it really holds.
  FOR v_row IN SELECT * FROM (VALUES (c_don,c_old,'Reason','Document reviewer permission required'),
      (c_all,c_old,' ','Former Participant, email and reason are required'),
      (c_all,'collision-other@example.invalid','Reason','This former Participant does not hold that email')) t(actor,email,reason,expected) LOOP
    BEGIN
      PERFORM public.application_release_former_participant_email(v_row.actor,v_former,v_row.email,v_row.reason);
      RAISE EXCEPTION 'release allowed';
    EXCEPTION WHEN raise_exception THEN IF SQLERRM<>v_row.expected THEN RAISE; END IF; END;
  END LOOP;
  UPDATE public.members SET status='active' WHERE member_id=v_former;
  BEGIN
    PERFORM public.application_release_former_participant_email(c_all,v_former,c_old,'Reason');
    RAISE EXCEPTION 'release allowed';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'This Participant is active%' THEN RAISE; END IF; END;
  UPDATE public.members SET status='inactive' WHERE member_id=v_former;
  INSERT INTO public.member_emails(member_id,email,is_primary) VALUES (v_former,c_old,true);

  PERFORM public.application_release_former_participant_email(c_all,v_former,c_old,'Belongs to a relative');
  IF EXISTS (SELECT 1 FROM public.application_identity_collisions(c_all,c_old)) THEN RAISE EXCEPTION 'Released email still collides'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.audit_log WHERE action='member.former_email_released' AND entity_id=v_former::text
      AND details->>'previous_record_email'=c_old AND jsonb_array_length(details->'archived_member_email_ids')=1) THEN
    RAISE EXCEPTION 'Release did not keep the previous value in the audit record';
  END IF;
  v_second := (public.application_submit_intake(c_all,public.uuid_generate_v4(),v_intake)->>'person_id')::uuid;
  IF v_second IS NULL OR v_second=v_person THEN RAISE EXCEPTION 'The new person did not get a separate identity'; END IF;
  -- The former record, its donation and its contributor are untouched.
  IF NOT EXISTS (SELECT 1 FROM public.members WHERE member_id=v_former AND person_id=v_person AND status='inactive')
    OR NOT EXISTS (SELECT 1 FROM public.donations WHERE donation_id=v_donation AND contributor_id=v_contributor AND member_id=v_former)
    OR NOT EXISTS (SELECT 1 FROM public.contributors WHERE contributor_id=v_contributor AND person_id=v_person AND status='active') THEN
    RAISE EXCEPTION 'Reusing the email changed the former record or its donation';
  END IF;

  -- Two different holders are both named; phone and name with date of birth are reported as their own fields.
  UPDATE public.people SET date_of_birth='1980-01-02' WHERE person_id=v_second;
  INSERT INTO public.contributor_phones(contributor_id,phone) VALUES (v_contributor,'(303) 555-0143');
  v_message := public.application_identity_collision_message(c_all,c_old,'303-555-0143','new','PERSON','1980-01-02');
  IF v_message NOT LIKE '%email is already held by active Participant New Person%'
    OR v_message NOT LIKE '%phone is already held by active Contributor Synthetic Former%'
    OR v_message NOT LIKE '%name and date of birth is already held by active Participant New Person%' THEN
    RAISE EXCEPTION 'Combined collision message is incomplete: %',v_message;
  END IF;
  IF public.application_identity_collision_message(c_all,'collision-free@example.invalid','3035550199') IS NOT NULL THEN
    RAISE EXCEPTION 'Unused contacts were reported as collisions';
  END IF;
END $$;
ROLLBACK;
