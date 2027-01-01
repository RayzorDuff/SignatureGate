-- applied: all reviewed functions. pending: the released intake bodies and none of the new functions. Anything else is divergent.
WITH f AS (SELECT proname,md5(prosrc) AS body FROM pg_proc WHERE pronamespace='public'::regnamespace), s AS (
  SELECT (SELECT md5(string_agg(proname||':'||body,',' ORDER BY proname COLLATE "C")) FROM f WHERE proname IN
      ('application_identity_collisions','application_identity_collision_message','application_release_former_participant_email')) AS added,
    (SELECT body FROM f WHERE proname='issue19_create_contributor') AS contributor,
    (SELECT body FROM f WHERE proname='application_submit_intake') AS intake)
SELECT CASE
  WHEN added='e27f9d9fb46ac5824d9661a13ac061ee' AND contributor='d7739b00b444b195adf3cae0e61fb099' AND intake='9d023bb52bb010c912911a48264bd6ad' THEN 'applied'
  WHEN added IS NULL AND contributor='143189128ccccecd4c4ae7aee441b6bb' AND intake='0057173d492278bc643c6a2ea40fe67f' THEN 'pending'
  ELSE 'unknown' END FROM s;
