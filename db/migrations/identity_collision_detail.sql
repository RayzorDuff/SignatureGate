-- SignatureGate #14: explain identity collisions and allow reviewed reuse of a former Participant email.
-- Replaces functions only; no existing person, enrollment, contact or donation is changed.
BEGIN;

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

CREATE OR REPLACE FUNCTION public.issue19_create_contributor(p_actor_email text, p_party_kind text, p_first_name text, p_last_name text, p_organization_name text, p_email text, p_phone text, p_reason text) RETURNS TABLE(party_kind text, party_id uuid, contributor_id uuid)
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

COMMIT;
