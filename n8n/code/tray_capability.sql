WITH needed(rel, col, priv, state_only) AS (VALUES
  ('public.products', 'tray_state', 'SELECT', true),
  ('public.products', 'tray_state', 'UPDATE', true),
  ('public.products', 'use_by', 'SELECT', false),
  ('public.locations', 'type', 'SELECT', false),
  ('public.locations', 'active', 'SELECT', false),
  ('public._m2m_products_ecommerce_orders_ecommerce_orders', 'products_id', 'SELECT', false),
  ('public._m2m_ecommerce_orders_products_products', 'products_id', 'SELECT', false),
  ('public.mp_fulfillment_allocations', 'product_id', 'SELECT', false),
  ('public.mp_commerce_picks', 'product_id', 'SELECT', false)
), granted AS (
  SELECT n.state_only, COALESCE(has_column_privilege(a.attrelid, a.attnum, n.priv), false) AS ok
  FROM needed n
  LEFT JOIN pg_attribute a ON a.attrelid = to_regclass(n.rel) AND a.attname = n.col AND NOT a.attisdropped
)
SELECT
  bool_and(ok) FILTER (WHERE state_only) AS tray_state_writable,
  bool_and(ok) AND COALESCE(has_function_privilege(
    to_regprocedure('public.mp_inventory_location_eligible(bigint)')::oid, 'EXECUTE'), false) AS tray_capable
FROM granted;
