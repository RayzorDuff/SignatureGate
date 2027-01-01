-- applied: the reviewed function and its trigger are installed. pending: neither exists. Anything else is divergent.
WITH installed AS (
  SELECT (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.sg_guard_single_issued_release()')) AS body,
    EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trg_sg_guard_single_issued_release'
      AND tgrelid = to_regclass('public.releases') AND tgenabled = 'O') AS wired
)
SELECT CASE
  WHEN body = 'e8aadfdba4c34574b6b0de3c08b89918' AND wired THEN 'applied'
  WHEN body IS NULL AND NOT wired THEN 'pending'
  ELSE 'unknown' END
FROM installed;
