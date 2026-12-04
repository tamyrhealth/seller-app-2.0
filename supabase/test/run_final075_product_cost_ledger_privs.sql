-- TEST-only inspect. Effective GRANT vs RLS for product_cost_ledger / purchase_lots.
-- Wrapper must set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.

BEGIN;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;
  IF current_setting('app.final075_wac_activate_target', true) IS DISTINCT FROM 'vgfsbmmcsphmuweklvby' THEN
    RAISE EXCEPTION 'Refuse: GUC is not vgfsbmmcsphmuweklvby';
  END IF;
END $$;

SELECT 'purchase_lots' AS rel,
       has_table_privilege('anon', 'public.purchase_lots', 'SELECT') AS anon_sel,
       has_table_privilege('authenticated', 'public.purchase_lots', 'SELECT') AS auth_sel,
       has_table_privilege('authenticated', 'public.purchase_lots', 'INSERT') AS auth_ins,
       (SELECT relrowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname='public' AND c.relname='purchase_lots') AS rls,
       (SELECT relforcerowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname='public' AND c.relname='purchase_lots') AS force_rls
UNION ALL
SELECT 'product_cost_ledger',
       has_table_privilege('anon', 'public.product_cost_ledger', 'SELECT'),
       has_table_privilege('authenticated', 'public.product_cost_ledger', 'SELECT'),
       has_table_privilege('authenticated', 'public.product_cost_ledger', 'INSERT'),
       (SELECT relrowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname='public' AND c.relname='product_cost_ledger'),
       (SELECT relforcerowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname='public' AND c.relname='product_cost_ledger');

SELECT polname, polcmd, pg_get_expr(polqual, polrelid) AS using_expr
FROM pg_policy
WHERE polrelid = 'public.product_cost_ledger'::regclass;

SELECT p.proname, p.prosecdef,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_exec,
       has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_exec
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'wac_lot_balance_protect','wac_lot_reallocate','wac_receive_lot_apply',
    'admin_purchase_lot_save','admin_purchase_lot_receive'
  );

SELECT
  CASE
    WHEN has_table_privilege('authenticated', 'public.purchase_lots', 'SELECT')
      OR has_table_privilege('authenticated', 'public.purchase_lots', 'INSERT')
      OR has_table_privilege('anon', 'public.purchase_lots', 'SELECT')
      THEN 'FAIL_LOTS_GRANT'
    WHEN has_function_privilege('authenticated', 'public.wac_lot_balance_protect()', 'EXECUTE')
      THEN 'FAIL_TRIGGER_EXEC'
    WHEN NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.wac_lot_balance_protect()'::regprocedure)
      THEN 'FAIL_NOT_DEFINER'
    WHEN NOT has_table_privilege('authenticated', 'public.product_cost_ledger', 'SELECT')
      THEN 'FAIL_LEDGER_SELECT_GRANT'
    WHEN has_table_privilege('authenticated', 'public.product_cost_ledger', 'INSERT')
      OR has_table_privilege('anon', 'public.product_cost_ledger', 'SELECT')
      THEN 'FAIL_LEDGER_WRITE_OR_ANON'
    WHEN NOT COALESCE((
      SELECT c.relforcerowsecurity FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname = 'product_cost_ledger'
    ), false)
      THEN 'FAIL_LEDGER_FORCE_RLS'
    ELSE 'LEDGER_PRIVS_INSPECT_OK'
  END AS verdict;

COMMIT;
