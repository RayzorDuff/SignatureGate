-- applied: the reversal table and all reviewed functions. pending: none of them. Anything else is divergent.
WITH s AS (SELECT to_regclass('public.cash_deposit_erp_reversals') IS NOT NULL AS stored,
  (SELECT md5(string_agg(proname||':'||md5(prosrc),',' ORDER BY proname COLLATE "C")) FROM pg_proc WHERE pronamespace='public'::regnamespace
    AND proname IN ('request_cash_deposit_erp_reversal','begin_cash_deposit_erp_reversal','complete_cash_deposit_erp_reversal','cash_deposit_erp_reconciliation')) AS added)
SELECT CASE WHEN stored AND added='f7b2d90c2de169e06a86a705f45fbceb' THEN 'applied'
  WHEN NOT stored AND added IS NULL THEN 'pending' ELSE 'unknown' END FROM s;
