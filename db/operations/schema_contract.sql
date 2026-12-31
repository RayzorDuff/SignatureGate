-- One line per object of the public schema: kind, identity and a digest of its
-- definition. Extension-owned objects, ownership and grants to named roles are
-- environment facts and are excluded; what PUBLIC may do is part of the contract.
-- The caller runs this read-only with search_path = pg_catalog, so every
-- definition is deparsed with schema-qualified names.
WITH relation AS (
  SELECT c.oid, c.relname, c.relkind, c.relrowsecurity, c.relacl, c.relowner
    FROM pg_class c
   WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p', 'v', 'm', 'S')
     AND NOT EXISTS (SELECT FROM pg_depend d WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e')
), routine AS (
  SELECT p.*, format('public.%I(%s)', p.proname, pg_get_function_identity_arguments(p.oid)) AS identity
    FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace
     AND NOT EXISTS (SELECT FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e')
), item(kind, identity, definition) AS (
  SELECT 'extension', extname::text, '' FROM pg_extension WHERE extname <> 'plpgsql'
  UNION ALL
  SELECT 'relation', format('public.%I', relname), concat_ws('|', relkind, relrowsecurity) FROM relation
  UNION ALL
  SELECT 'column', format('public.%I.%I', r.relname, a.attname),
         concat_ws('|', format_type(a.atttypid, a.atttypmod), a.attnotnull, a.attidentity, a.attgenerated,
                   pg_get_expr(d.adbin, d.adrelid))
    FROM relation r
    JOIN pg_attribute a ON a.attrelid = r.oid AND a.attnum > 0 AND NOT a.attisdropped
    LEFT JOIN pg_attrdef d ON d.adrelid = r.oid AND d.adnum = a.attnum
   WHERE r.relkind <> 'S'
  UNION ALL
  SELECT 'view', format('public.%I', relname), pg_get_viewdef(oid) FROM relation WHERE relkind IN ('v', 'm')
  UNION ALL
  SELECT 'constraint', format('public.%I.%I', r.relname, c.conname), concat_ws('|', pg_get_constraintdef(c.oid), c.convalidated)
    FROM relation r JOIN pg_constraint c ON c.conrelid = r.oid
  UNION ALL
  SELECT 'index', format('public.%I', i.relname), pg_get_indexdef(x.indexrelid)
    FROM relation r JOIN pg_index x ON x.indrelid = r.oid JOIN pg_class i ON i.oid = x.indexrelid
  UNION ALL
  SELECT 'trigger', format('public.%I.%I', r.relname, t.tgname), concat_ws('|', pg_get_triggerdef(t.oid), t.tgenabled)
    FROM relation r JOIN pg_trigger t ON t.tgrelid = r.oid AND NOT t.tgisinternal
  UNION ALL
  SELECT 'function', identity,
         concat_ws('|', (SELECT lanname FROM pg_language WHERE oid = prolang), prokind, prosecdef, proisstrict,
                   provolatile, array_to_string(proconfig, ','), pg_get_function_result(oid), prosrc)
    FROM routine
  UNION ALL
  SELECT 'type', format('public.%I', t.typname), string_agg(e.enumlabel, ',' ORDER BY e.enumsortorder)
    FROM pg_type t JOIN pg_enum e ON e.enumtypid = t.oid
   WHERE t.typnamespace = 'public'::regnamespace GROUP BY t.typname
  UNION ALL
  SELECT 'public-privilege', 'function ' || identity,
         coalesce((SELECT string_agg(a.privilege_type, ',' ORDER BY a.privilege_type)
                     FROM aclexplode(coalesce(proacl, acldefault('f', proowner))) a WHERE a.grantee = 0), 'none')
    FROM routine
  UNION ALL
  SELECT 'public-privilege', format('relation public.%I', relname),
         coalesce((SELECT string_agg(a.privilege_type, ',' ORDER BY a.privilege_type)
                     FROM aclexplode(coalesce(relacl, acldefault(CASE relkind WHEN 'S' THEN 's'::"char" ELSE 'r'::"char" END, relowner))) a
                    WHERE a.grantee = 0), 'none')
    FROM relation
)
SELECT kind || E'\t' || identity || E'\t' || md5(definition) FROM item ORDER BY kind COLLATE "C", identity COLLATE "C";
