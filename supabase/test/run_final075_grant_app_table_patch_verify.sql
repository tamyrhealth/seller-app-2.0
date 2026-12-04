-- Read-only regression after GRANT patch. TEST only.

SELECT has_table_privilege('authenticated', 'public.profiles', 'SELECT') AS auth_sel_profiles,
       has_table_privilege('authenticated', 'public.profiles', 'INSERT') AS auth_ins_profiles,
       has_table_privilege('authenticated', 'public.profiles', 'UPDATE') AS auth_upd_profiles,
       has_table_privilege('authenticated', 'public.cities', 'SELECT') AS auth_sel_cities,
       has_table_privilege('authenticated', 'public.cities', 'INSERT') AS auth_ins_cities,
       has_table_privilege('authenticated', 'public.orders', 'SELECT') AS auth_sel_orders,
       has_table_privilege('authenticated', 'public.orders', 'INSERT') AS auth_ins_orders,
       has_table_privilege('authenticated', 'public.inventory', 'UPDATE') AS auth_upd_inventory,
       has_table_privilege('anon', 'public.profiles', 'SELECT') AS anon_sel_profiles,
       has_table_privilege('anon', 'public.orders', 'SELECT') AS anon_sel_orders,
       has_column_privilege('authenticated', 'public.products', 'name', 'SELECT') AS auth_sel_product_name,
       has_column_privilege('authenticated', 'public.products', 'cost_price', 'SELECT') AS auth_sel_product_cost,
       has_column_privilege('authenticated', 'public.order_items', 'qty', 'SELECT') AS auth_sel_oi_qty,
       has_column_privilege('authenticated', 'public.order_items', 'cost_price_snapshot', 'SELECT') AS auth_sel_oi_cost,
       has_table_privilege('authenticated', 'public.finance_expenses', 'SELECT') AS auth_sel_finance,
       has_table_privilege('authenticated', 'public.wac_system_state', 'SELECT') AS auth_sel_wac,
       has_table_privilege('authenticated', 'public.product_cost_ledger', 'SELECT') AS auth_sel_ledger,
       has_function_privilege('anon', 'public.admin_begin_setup()', 'EXECUTE') AS anon_exec_admin_begin,
       has_function_privilege('authenticated', 'public.get_user_role()', 'EXECUTE') AS auth_exec_get_role;

SELECT COUNT(*) AS public_execute
FROM information_schema.routine_privileges
WHERE specific_schema='public' AND grantee='PUBLIC' AND privilege_type='EXECUTE';
SELECT COUNT(*) AS authenticated_truncate
FROM information_schema.table_privileges
WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='TRUNCATE';
SELECT COUNT(*) AS authenticated_references
FROM information_schema.table_privileges
WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='REFERENCES';
SELECT COUNT(*) AS authenticated_trigger
FROM information_schema.table_privileges
WHERE table_schema='public' AND grantee='authenticated' AND privilege_type='TRIGGER';
SELECT COUNT(*) AS anon_table_privs
FROM information_schema.table_privileges
WHERE table_schema='public' AND grantee='anon';

DO $$
BEGIN
  IF NOT has_table_privilege('authenticated', 'public.profiles', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.orders', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.cities', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.inventory', 'SELECT')
     OR NOT has_column_privilege('authenticated', 'public.products', 'name', 'SELECT')
     OR NOT has_column_privilege('authenticated', 'public.order_items', 'qty', 'SELECT') THEN
    RAISE EXCEPTION 'required SELECT missing';
  END IF;
  IF has_table_privilege('authenticated', 'public.profiles', 'INSERT')
     OR has_table_privilege('authenticated', 'public.profiles', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.orders', 'INSERT')
     OR has_table_privilege('authenticated', 'public.inventory', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.profiles', 'TRUNCATE') THEN
    RAISE EXCEPTION 'dangerous DML leaked';
  END IF;
  IF has_table_privilege('anon', 'public.profiles', 'SELECT')
     OR has_table_privilege('anon', 'public.orders', 'SELECT') THEN
    RAISE EXCEPTION 'anon table SELECT leaked';
  END IF;
  IF has_column_privilege('authenticated', 'public.products', 'cost_price', 'SELECT')
     OR has_column_privilege('authenticated', 'public.order_items', 'cost_price_snapshot', 'SELECT') THEN
    RAISE EXCEPTION 'cost column SELECT leaked';
  END IF;
  IF has_table_privilege('authenticated', 'public.finance_expenses', 'SELECT')
     OR has_table_privilege('authenticated', 'public.wac_system_state', 'SELECT') THEN
    RAISE EXCEPTION 'finance/WAC table SELECT leaked';
  END IF;
  IF has_function_privilege('anon', 'public.admin_begin_setup()', 'EXECUTE') THEN
    RAISE EXCEPTION 'anon EXECUTE admin_begin_setup';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.get_user_role()', 'EXECUTE')
     OR NOT has_function_privilege(
          'authenticated',
          'public.admin_seller_tariff_plan_upsert(uuid, text, text, boolean)',
          'EXECUTE'
        ) THEN
    RAISE EXCEPTION 'required authenticated EXECUTE missing (get_user_role or plan_upsert)';
  END IF;
  IF EXISTS (
    SELECT 1 FROM information_schema.routine_privileges
    WHERE specific_schema='public' AND grantee='PUBLIC' AND privilege_type='EXECUTE'
  ) THEN
    RAISE EXCEPTION 'PUBLIC still has function EXECUTE';
  END IF;
  IF EXISTS (
    SELECT 1 FROM information_schema.table_privileges
    WHERE table_schema='public' AND grantee='authenticated'
      AND privilege_type IN ('TRUNCATE','REFERENCES','TRIGGER')
  ) THEN
    RAISE EXCEPTION 'TRUNCATE/REFERENCES/TRIGGER leaked';
  END IF;
END $$;
