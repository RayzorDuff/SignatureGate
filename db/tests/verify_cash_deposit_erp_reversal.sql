-- Rollback-only check of SignatureGate #18 reversal/reconciliation and #19 mixed-contributor deposits. Contacts no ERP.
\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE
  c_actor constant text := 'erp-reversal@example.invalid';
  v_actor uuid; v_person uuid; v_member uuid; v_outsider uuid; v_batch uuid; v_before jsonb; v_row record; v_first record;
  v_donations uuid[]; v_id uuid; v_case record;
BEGIN
  INSERT INTO public.people(display_name) VALUES ('Synthetic ERP Reviewer') RETURNING person_id INTO v_actor;
  INSERT INTO public.people(display_name) VALUES ('Synthetic ERP Outsider') RETURNING person_id INTO v_outsider;
  INSERT INTO public.person_app_accounts(person_id,email) VALUES (v_actor,c_actor),(v_outsider,'erp-outsider@example.invalid');
  INSERT INTO public.person_roles(person_id,role_key,assigned_by) VALUES (v_actor,'donations_reviewer','synthetic_test');
  PERFORM public.application_cash_actor_id(c_actor);

  -- One batch: a Participant, a non-member individual, a company and an anonymous giver.
  INSERT INTO public.people(display_name) VALUES ('Synthetic Participant Donor') RETURNING person_id INTO v_person;
  INSERT INTO public.members(person_id) VALUES (v_person) RETURNING member_id INTO v_member;
  WITH choices(choice,anonymous) AS (VALUES
    ('member:'||v_member,false),
    ('contributor:'||(SELECT contributor_id FROM public.issue19_create_contributor(c_actor,'individual','Synthetic','Donor',NULL,NULL,NULL,'Synthetic')),false),
    ('contributor:'||(SELECT contributor_id FROM public.issue19_create_contributor(c_actor,'organization',NULL,NULL,'Synthetic Company',NULL,NULL,'Synthetic')),false),
    ('__anonymous__',true)), recorded AS (
    SELECT (public.application_record_cash(c_actor,choice,anonymous,1000,now(),'Synthetic')).donation_id FROM choices)
  SELECT array_agg(donation_id) INTO v_donations FROM recorded;
  IF cardinality(v_donations)<>4 THEN RAISE EXCEPTION 'Cash donations were not recorded'; END IF;
  FOREACH v_id IN ARRAY v_donations LOOP PERFORM public.application_review_donation(c_actor,v_id,'verified','Synthetic'); END LOOP;
  v_batch := (public.create_cash_deposit_batch(v_actor,CURRENT_DATE,NULL,'Synthetic')).deposit_batch_id;
  FOREACH v_id IN ARRAY v_donations LOOP PERFORM public.add_cash_deposit_item(v_batch,v_id,v_actor); END LOOP;
  PERFORM public.prepare_cash_deposit_batch(v_batch,v_actor,CURRENT_DATE,'SYNTHETIC-REVERSAL','Synthetic Bank',NULL);
  PERFORM public.confirm_cash_deposit_batch(v_batch,v_actor,4000,CURRENT_DATE,'SYNTHETIC-REVERSAL',NULL);

  SELECT * INTO STRICT v_row FROM public.cash_deposit_erp_reconciliation(c_actor) WHERE deposit_batch_id=v_batch;
  IF v_row.accounting_state<>'pending' OR NOT v_row.needs_attention OR v_row.source_key<>'signaturegate:deposit_batch:'||v_batch THEN
    RAISE EXCEPTION 'A queued deposit is not reported as missing its ERP document: %',v_row;
  END IF;
  BEGIN PERFORM public.request_cash_deposit_erp_reversal(c_actor,v_batch,'Too early'); RAISE EXCEPTION 'early reversal allowed';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Only a deposit already synchronized%' THEN RAISE; END IF; END;

  PERFORM * FROM public.begin_cash_deposit_erp_sync(v_batch);
  SELECT * INTO STRICT v_row FROM public.cash_deposit_erp_reconciliation(c_actor) WHERE deposit_batch_id=v_batch;
  IF v_row.accounting_state<>'processing' OR v_row.needs_attention THEN RAISE EXCEPTION 'A running synchronization was flagged'; END IF;
  SELECT * INTO STRICT v_row FROM public.cash_deposit_erp_reconciliation(c_actor,interval '-1 second') WHERE deposit_batch_id=v_batch;
  IF NOT v_row.needs_attention THEN RAISE EXCEPTION 'A stalled synchronization was not flagged'; END IF;
  PERFORM public.complete_cash_deposit_erp_sync(v_batch,false,NULL,NULL,'Synthetic outage');
  SELECT * INTO STRICT v_row FROM public.cash_deposit_erp_reconciliation(c_actor) WHERE deposit_batch_id=v_batch;
  IF v_row.accounting_state<>'failed' OR v_row.last_error<>'Synthetic outage' OR NOT v_row.needs_attention THEN
    RAISE EXCEPTION 'An ERP failure is not visible: %',v_row;
  END IF;
  IF (SELECT status FROM public.cash_deposit_batches WHERE deposit_batch_id=v_batch)<>'confirmed' THEN RAISE EXCEPTION 'An ERP failure changed the physical deposit'; END IF;
  PERFORM * FROM public.begin_cash_deposit_erp_sync(v_batch);
  PERFORM public.complete_cash_deposit_erp_sync(v_batch,true,'Journal Entry','SYNTHETIC-JE-1');
  SELECT jsonb_build_object('batch',(SELECT to_jsonb(b) FROM public.cash_deposit_batches b WHERE deposit_batch_id=v_batch),
    'sync',(SELECT to_jsonb(s) FROM public.cash_deposit_erp_sync s WHERE deposit_batch_id=v_batch),
    'donations',(SELECT jsonb_agg(to_jsonb(d) ORDER BY donation_id) FROM public.donations d WHERE donation_id=ANY(v_donations))) INTO v_before;

  FOR v_case IN SELECT * FROM (VALUES ('erp-outsider@example.invalid','Reason','Permission denied%'),(c_actor,' ','A reversal reason is required.')) t(actor,reason,expected) LOOP
    BEGIN PERFORM public.request_cash_deposit_erp_reversal(v_case.actor,v_batch,v_case.reason); RAISE EXCEPTION 'reversal allowed';
    EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE v_case.expected THEN RAISE; END IF; END;
  END LOOP;
  BEGIN PERFORM public.begin_cash_deposit_erp_reversal(v_batch); RAISE EXCEPTION 'unrequested reversal started';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'No ERP reversal was requested%' THEN RAISE; END IF; END;

  SELECT * INTO v_first FROM public.request_cash_deposit_erp_reversal(c_actor,v_batch,'Posted to the wrong account');
  SELECT * INTO v_row FROM public.request_cash_deposit_erp_reversal(c_actor,v_batch,'Different words');
  IF v_row IS DISTINCT FROM v_first OR v_first.source_key<>'signaturegate:deposit_batch_reversal:'||v_batch
    OR v_first.original_erp_name<>'SYNTHETIC-JE-1' OR v_first.requested_by<>v_actor THEN
    RAISE EXCEPTION 'The reversal request is not stable: %',v_row;
  END IF;
  BEGIN PERFORM public.complete_cash_deposit_erp_reversal(v_batch,true,'Journal Entry','SYNTHETIC-JE-2'); RAISE EXCEPTION 'unstarted reversal completed';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE '%has not been started%' THEN RAISE; END IF; END;
  PERFORM public.begin_cash_deposit_erp_reversal(v_batch);
  PERFORM public.complete_cash_deposit_erp_reversal(v_batch,false,NULL,NULL,'Synthetic outage');
  SELECT * INTO STRICT v_row FROM public.cash_deposit_erp_reconciliation(c_actor) WHERE deposit_batch_id=v_batch;
  IF v_row.accounting_state<>'reversal_failed' OR NOT v_row.needs_attention OR v_row.erp_name<>'SYNTHETIC-JE-1' THEN
    RAISE EXCEPTION 'A failed reversal is not visible: %',v_row;
  END IF;
  PERFORM public.begin_cash_deposit_erp_reversal(v_batch);
  BEGIN PERFORM public.complete_cash_deposit_erp_reversal(v_batch,true,'Journal Entry','SYNTHETIC-JE-1'); RAISE EXCEPTION 'original accepted as its reversal';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE '%requires its own ERP%' THEN RAISE; END IF; END;
  PERFORM public.complete_cash_deposit_erp_reversal(v_batch,true,'Journal Entry','SYNTHETIC-JE-2');
  PERFORM public.complete_cash_deposit_erp_reversal(v_batch,false,NULL,NULL,'Late timeout');
  SELECT * INTO v_row FROM public.begin_cash_deposit_erp_reversal(v_batch);
  IF v_row.status<>'succeeded' OR v_row.erp_name<>'SYNTHETIC-JE-2' OR v_row.attempt_count<>2 THEN
    RAISE EXCEPTION 'A completed reversal was reopened: %',v_row;
  END IF;
  SELECT * INTO STRICT v_row FROM public.cash_deposit_erp_reconciliation(c_actor) WHERE deposit_batch_id=v_batch;
  IF v_row.accounting_state<>'reversed' OR v_row.needs_attention OR v_row.reversal_erp_name<>'SYNTHETIC-JE-2' THEN
    RAISE EXCEPTION 'A reversed deposit is reported wrongly: %',v_row;
  END IF;
  IF v_before IS DISTINCT FROM jsonb_build_object('batch',(SELECT to_jsonb(b) FROM public.cash_deposit_batches b WHERE deposit_batch_id=v_batch),
    'sync',(SELECT to_jsonb(s) FROM public.cash_deposit_erp_sync s WHERE deposit_batch_id=v_batch),
    'donations',(SELECT jsonb_agg(to_jsonb(d) ORDER BY donation_id) FROM public.donations d WHERE donation_id=ANY(v_donations))) THEN
    RAISE EXCEPTION 'A reversal changed the deposit, its original sync record or its donations';
  END IF;
  IF (SELECT array_agg(action ORDER BY action) FROM public.audit_log WHERE entity_id=v_batch::text AND action LIKE '%reversal%') IS DISTINCT FROM
    ARRAY['cash_deposit_batch.erp_reversal_failed','cash_deposit_batch.erp_reversal_requested','cash_deposit_batch.erp_reversal_started',
      'cash_deposit_batch.erp_reversal_started','cash_deposit_batch.erp_reversal_succeeded'] THEN RAISE EXCEPTION 'Reversal audit is incomplete'; END IF;

  -- Ending the enrollment leaves attribution and the deposit as they were.
  UPDATE public.contributor_member_links SET status='ended',ended_at=now(),end_reason='synthetic' WHERE member_id=v_member;
  UPDATE public.members SET status='inactive' WHERE member_id=v_member;
  IF v_before->'donations' IS DISTINCT FROM (SELECT jsonb_agg(to_jsonb(d) ORDER BY donation_id) FROM public.donations d WHERE donation_id=ANY(v_donations)) THEN
    RAISE EXCEPTION 'Ending membership rewrote donation history';
  END IF;

  BEGIN PERFORM * FROM public.cash_deposit_erp_reconciliation('erp-outsider@example.invalid'); RAISE EXCEPTION 'outsider allowed';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE 'Permission denied%' THEN RAISE; END IF; END;
END $$;
ROLLBACK;
