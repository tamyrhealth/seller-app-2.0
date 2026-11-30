-- TEST-only (vgfsbmmcsphmuweklvby). Not production.
-- Root cause: hosted CREATE TABLE auto-GRANTs include TRUNCATE/REFERENCES/TRIGGER
-- for authenticated. Schema dump only GRANT SELECT on 6 tables. grant_align
-- REVOKEd anon/PUBLIC and GRANT ALL to service_role, but never REVOKEd those
-- three privileges from authenticated.
-- Do not GRANT extra table DML. Do not DROP rls_auto_enable.

BEGIN;

REVOKE TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM authenticated;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;

GRANT SELECT ON TABLE public.accounting_settings TO authenticated;
GRANT SELECT ON TABLE public.historical_import_batches TO authenticated;
GRANT SELECT ON TABLE public.historical_import_keys TO authenticated;
GRANT SELECT ON TABLE public.missed_order_policy TO authenticated;
GRANT SELECT ON TABLE public.missed_order_requests TO authenticated;
GRANT SELECT ON TABLE public.order_payments TO authenticated;

-- New tables created as postgres must not inherit destructive authenticated grants.
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM anon;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE TRUNCATE, REFERENCES, TRIGGER ON TABLES FROM authenticated;
DO $$
BEGIN
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC';
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM anon';
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE TRUNCATE, REFERENCES, TRIGGER ON TABLES FROM authenticated';
EXCEPTION WHEN insufficient_privilege OR undefined_object THEN
  RAISE NOTICE 'default privileges FOR ROLE postgres skipped: %', SQLERRM;
END $$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'rls_auto_enable' AND p.pronargs = 0
  ) THEN
    EXECUTE 'REVOKE ALL ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated';
  END IF;
END $$;

-- service_role table ACL is left unchanged (see FINAL0741-REPORT).

DO $$
DECLARE
  v_trunc int;
  v_ref int;
  v_trg int;
  v_sel int;
  v_anon int;
  v_exec int;
  v_lock boolean;
BEGIN
  SELECT COUNT(*) INTO v_trunc FROM information_schema.table_privileges
   WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='TRUNCATE';
  SELECT COUNT(*) INTO v_ref FROM information_schema.table_privileges
   WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='REFERENCES';
  SELECT COUNT(*) INTO v_trg FROM information_schema.table_privileges
   WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='TRIGGER';
  SELECT COUNT(*) INTO v_sel FROM information_schema.table_privileges
   WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='SELECT';
  SELECT COUNT(*) INTO v_anon FROM information_schema.table_privileges
   WHERE table_schema='public' AND grantee='anon';
  SELECT COUNT(*) INTO v_exec FROM information_schema.routine_privileges
   WHERE specific_schema='public' AND grantee='authenticated' AND privilege_type='EXECUTE';
  SELECT EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='_final073b2_maintenance'
  ) INTO v_lock;

  IF v_trunc <> 0 OR v_ref <> 0 OR v_trg <> 0 THEN
    RAISE EXCEPTION 'fix failed: authenticated trunc/ref/trigger still %/%/%', v_trunc, v_ref, v_trg;
  END IF;
  IF v_sel <> 6 THEN
    RAISE EXCEPTION 'fix failed: authenticated SELECT=% expected 6', v_sel;
  END IF;
  IF v_anon <> 0 THEN
    RAISE EXCEPTION 'fix failed: anon table privs=%', v_anon;
  END IF;
  IF v_exec < 68 THEN
    RAISE EXCEPTION 'fix failed: exec_authenticated=% (expected >=68)', v_exec;
  END IF;
  IF v_lock THEN
    RAISE EXCEPTION 'fix failed: production lock table present';
  END IF;
  IF has_table_privilege('authenticated', 'public.orders', 'TRUNCATE')
     OR has_table_privilege('anon', 'public.orders', 'SELECT')
     OR has_table_privilege('anon', 'public.cities', 'SELECT') THEN
    RAISE EXCEPTION 'fix failed: effective privilege probe';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.admin_begin_setup()', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.admin_activate_operations()', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.claim_active_auth_session()', 'EXECUTE') THEN
    RAISE EXCEPTION 'fix failed: RPC EXECUTE missing';
  END IF;
END $$;

COMMIT;
