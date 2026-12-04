-- TEST-only. Restore SECURITY DEFINER internals + table DML for the function owner.
-- Table DML is SELECT/INSERT/UPDATE/DELETE for the definer owner only.
-- Do not expand lot-table privileges to API roles. RLS policies unchanged.
-- Wrapper must set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.

BEGIN;

DO $$
DECLARE
  v_owner text;
  t text;
  f text;
  v_reg text;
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
  IF current_setting('session_replication_role') IS DISTINCT FROM 'origin' THEN
    RAISE EXCEPTION 'replication_role is not origin';
  END IF;

  SELECT pg_get_userbyid(p.proowner) INTO v_owner
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.oid = 'public.admin_purchase_lot_save(jsonb)'::regprocedure;
  IF v_owner IS NULL OR v_owner IN ('authenticated', 'anon', 'PUBLIC') THEN
    RAISE EXCEPTION 'Refuse: unexpected lot save owner %', v_owner;
  END IF;

  FOREACH t IN ARRAY ARRAY[
    'purchase_lots','purchase_lot_items','purchase_lot_charges',
    'purchase_lot_true_ups','purchase_lot_true_up_items',
    'finance_expenses','finance_expense_events','product_cost_events'
  ]
  LOOP
    IF to_regclass('public.' || t) IS NULL THEN
      CONTINUE;
    END IF;
    EXECUTE format(
      'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.%I TO %I',
      t, v_owner
    );
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC', t);
    FOREACH f IN ARRAY ARRAY['anon', 'authenticated']
    LOOP
      IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = f) THEN
        EXECUTE format('REVOKE ALL ON TABLE public.%I FROM %I', t, f);
      END IF;
    END LOOP;
  END LOOP;

  FOREACH t IN ARRAY ARRAY['inventory', 'inventory_movements', 'product_cost_ledger']
  LOOP
    IF to_regclass('public.' || t) IS NULL THEN
      CONTINUE;
    END IF;
    EXECUTE format(
      'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.%I TO %I',
      t, v_owner
    );
  END LOOP;

  FOR f IN
    SELECT p.oid::regprocedure::text AS sig
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN (
        'admin_purchase_lot_save','admin_purchase_lot_receive','admin_purchase_lot_preview',
        'admin_purchase_lot_list','admin_purchase_lot_get','admin_purchase_lot_true_up',
        'admin_wac_product_costs','admin_wac_system_status','admin_finance_seller_pnl',
        'admin_finance_expense_create','admin_finance_expenses_list'
      )
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
      EXECUTE format('REVOKE ALL ON FUNCTION %s FROM anon', f);
    END IF;
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;

  FOR f IN
    SELECT p.oid::regprocedure::text AS sig
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN (
        'wac_lot_reallocate','wac_lot_to_json','wac_receive_lot_apply','wac_allocate_lot_charges'
      )
  LOOP
    EXECUTE format('ALTER FUNCTION %s SECURITY DEFINER', f);
    EXECUTE format('ALTER FUNCTION %s SET search_path = public', f);
    EXECUTE format('ALTER FUNCTION %s SET row_security = off', f);
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC', f);
    FOREACH t IN ARRAY ARRAY['anon', 'authenticated', 'service_role']
    LOOP
      IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = t) THEN
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM %I', f, t);
      END IF;
    END LOOP;
  END LOOP;

  IF NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.admin_purchase_lot_save(jsonb)'::regprocedure)
     OR NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.admin_purchase_lot_receive(uuid)'::regprocedure) THEN
    RAISE EXCEPTION 'admin lot RPCs must remain SECURITY DEFINER';
  END IF;

  IF has_table_privilege('authenticated', 'public.purchase_lots', 'SELECT')
     OR has_table_privilege('authenticated', 'public.purchase_lots', 'INSERT')
     OR has_table_privilege('anon', 'public.purchase_lots', 'SELECT') THEN
    RAISE EXCEPTION 'purchase_lots leaked to API roles';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.admin_purchase_lot_save(jsonb)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.admin_purchase_lot_receive(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'authenticated missing lot RPC EXECUTE';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon')
     AND has_function_privilege('anon', 'public.admin_purchase_lot_save(jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'anon EXECUTE leak on admin_purchase_lot_save';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated')
     AND to_regprocedure('public.wac_lot_reallocate(uuid)') IS NOT NULL
     AND has_function_privilege('authenticated', 'public.wac_lot_reallocate(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'authenticated EXECUTE leak on wac_lot_reallocate acl=%',
      (SELECT proacl::text FROM pg_proc WHERE oid = 'public.wac_lot_reallocate(uuid)'::regprocedure);
  END IF;
  IF NOT has_table_privilege(v_owner, 'public.purchase_lots', 'INSERT') THEN
    RAISE EXCEPTION 'function owner % still cannot INSERT purchase_lots', v_owner;
  END IF;
END $$;

COMMIT;

SELECT 'WAC_LOT_DEFINER_ACL_PATCH_PASS' AS verdict;
