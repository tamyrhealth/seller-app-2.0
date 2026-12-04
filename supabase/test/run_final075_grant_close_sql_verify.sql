-- Read-only FINAL-07.4.3 close-out on hosted TEST only. No DDL.
-- PUBLIC EXECUTE via aclexplode(grantee=0)+acldefault(NULL). Default ACL fail-closed for object owners.

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;
END $$;

\ir final075_acl_failclosed.sql
\ir final075_acl_public_exec_guard.sql

SELECT 'counts' AS section,
       (SELECT COUNT(*) FROM information_schema.routine_privileges
         WHERE specific_schema='public' AND grantee='PUBLIC' AND privilege_type='EXECUTE') AS public_execute,
       (SELECT COUNT(*) FROM pg_proc p
         JOIN pg_namespace n ON n.oid = p.pronamespace
         JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f'::"char", p.proowner))) e ON true
         WHERE n.nspname='public' AND e.grantee = 0 AND e.privilege_type = 'EXECUTE') AS public_exec_effective,
       (SELECT COUNT(*) FROM information_schema.table_privileges
         WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='TRUNCATE') AS auth_truncate,
       (SELECT COUNT(*) FROM information_schema.table_privileges
         WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='REFERENCES') AS auth_references,
       (SELECT COUNT(*) FROM information_schema.table_privileges
         WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='TRIGGER') AS auth_trigger,
       (SELECT COUNT(*) FROM information_schema.table_privileges
         WHERE table_schema='public' AND grantee='anon') AS anon_table_privs;

DO $$
BEGIN
  IF NOT has_table_privilege('authenticated', 'public.profiles', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.orders', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.cities', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.inventory', 'SELECT')
     OR NOT has_column_privilege('authenticated', 'public.products', 'name', 'SELECT')
     OR NOT has_column_privilege('authenticated', 'public.order_items', 'qty', 'SELECT')
     OR NOT has_function_privilege('authenticated', 'public.get_user_role()', 'EXECUTE')
     OR NOT has_function_privilege(
          'authenticated',
          'public.admin_seller_tariff_plan_upsert(uuid, text, text, boolean)',
          'EXECUTE'
        ) THEN
    RAISE EXCEPTION 'required authenticated SELECT/EXECUTE missing';
  END IF;

  IF has_table_privilege('authenticated', 'public.profiles', 'INSERT')
     OR has_table_privilege('authenticated', 'public.profiles', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.orders', 'INSERT')
     OR has_table_privilege('authenticated', 'public.inventory', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.profiles', 'TRUNCATE') THEN
    RAISE EXCEPTION 'dangerous authenticated DML leaked';
  END IF;

  IF has_column_privilege('authenticated', 'public.products', 'cost_price', 'SELECT')
     OR has_column_privilege('authenticated', 'public.order_items', 'cost_price_snapshot', 'SELECT') THEN
    RAISE EXCEPTION 'cost column SELECT leaked';
  END IF;

  IF has_table_privilege('authenticated', 'public.finance_expenses', 'SELECT')
     OR has_table_privilege('authenticated', 'public.wac_system_state', 'SELECT') THEN
    RAISE EXCEPTION 'finance/WAC table SELECT leaked';
  END IF;

  IF has_table_privilege('anon', 'public.profiles', 'SELECT')
     OR has_table_privilege('anon', 'public.orders', 'SELECT')
     OR has_function_privilege('anon', 'public.admin_begin_setup()', 'EXECUTE') THEN
    RAISE EXCEPTION 'anon leak';
  END IF;

  IF to_regprocedure('public.apply_order_cancel_report(uuid, text)') IS NOT NULL
     AND (
       has_function_privilege('authenticated', 'public.apply_order_cancel_report(uuid, text)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.apply_order_cancel_report(uuid, text)', 'EXECUTE')
     ) THEN
    RAISE EXCEPTION 'apply_order_cancel_report EXECUTE leaked to API roles';
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.routine_privileges
    WHERE specific_schema='public' AND grantee='PUBLIC' AND privilege_type='EXECUTE'
  ) THEN
    RAISE EXCEPTION 'information_schema PUBLIC EXECUTE remains';
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.table_privileges
    WHERE table_schema='public' AND grantee='authenticated'
      AND privilege_type IN ('TRUNCATE','REFERENCES','TRIGGER')
  ) THEN
    RAISE EXCEPTION 'TRUNCATE/REFERENCES/TRIGGER leaked to authenticated';
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.table_privileges
    WHERE table_schema='public' AND grantee='anon'
  ) THEN
    RAISE EXCEPTION 'anon table privileges leaked';
  END IF;
END $$;
