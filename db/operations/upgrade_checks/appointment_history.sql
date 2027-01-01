-- applied: the three appointment tables and all reviewed functions. pending: none of them. Anything else is divergent.
WITH s AS (SELECT (SELECT count(*) FROM pg_class WHERE relnamespace='public'::regnamespace AND relkind='r'
    AND relname IN ('appointments','appointment_provider_events','appointment_provider_hosts')) AS stored,
  (SELECT md5(string_agg(proname||':'||md5(prosrc),',' ORDER BY proname COLLATE "C")) FROM pg_proc WHERE pronamespace='public'::regnamespace
    AND proname IN ('application_ingest_appointment_event','application_my_appointments','application_staff_appointments',
      'application_record_appointment_attendance','application_appointment_review_queue','application_link_appointment_participant',
      'application_appointment_hosts','application_set_appointment_host','application_appointment_integration_status')) AS added)
SELECT CASE WHEN stored=3 AND added='ab38856ebe46f3cea6ae4a3a58670a6e' THEN 'applied'
  WHEN stored=0 AND added IS NULL THEN 'pending' ELSE 'unknown' END FROM s;
