-- TEST-only rollback of run_final075_grant_app_table_patch.sql.
-- Restores grant_align + profiles SELECT (authenticated SELECT on 7 tables).
-- Restores default function EXECUTE to PUBLIC (pre-patch inheritance).
-- Not production.

BEGIN;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM authenticated;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;

GRANT SELECT ON TABLE public.accounting_settings TO authenticated;
GRANT SELECT ON TABLE public.historical_import_batches TO authenticated;
GRANT SELECT ON TABLE public.historical_import_keys TO authenticated;
GRANT SELECT ON TABLE public.missed_order_policy TO authenticated;
GRANT SELECT ON TABLE public.missed_order_requests TO authenticated;
GRANT SELECT ON TABLE public.order_payments TO authenticated;
GRANT SELECT ON TABLE public.profiles TO authenticated;

REVOKE TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM authenticated;

GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM anon;
REVOKE ALL ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF has_table_privilege('authenticated', 'public.orders', 'SELECT') THEN
    RAISE EXCEPTION 'rollback failed: orders SELECT still present';
  END IF;
  IF has_table_privilege('authenticated', 'public.profiles', 'SELECT') IS NOT TRUE THEN
    RAISE EXCEPTION 'rollback failed: profiles SELECT missing';
  END IF;
END $$;

COMMIT;
