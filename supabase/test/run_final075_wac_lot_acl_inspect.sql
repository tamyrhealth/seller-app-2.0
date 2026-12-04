-- READ ONLY. Hosted TEST lot ACL vs SECURITY DEFINER architecture.
-- Wrapper should set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.
\set ON_ERROR_STOP on

DO $$
DECLARE
  r record;
  v_owner text;
  v_fn_owner text;
BEGIN
  IF current_setting('app.final075_wac_activate_target', true) IS DISTINCT FROM 'vgfsbmmcsphmuweklvby' THEN
    RAISE EXCEPTION 'Refuse: GUC is not vgfsbmmcsphmuweklvby';
  END IF;

  FOR r IN
    SELECT c.relname,
           pg_get_userbyid(c.relowner) AS owner,
           has_table_privilege('authenticated', format('public.%I', c.relname), 'SELECT') AS auth_sel,
           has_table_privilege('authenticated', format('public.%I', c.relname), 'INSERT') AS auth_ins,
           has_table_privilege('authenticated', format('public.%I', c.relname), 'UPDATE') AS auth_upd,
           has_table_privilege('anon', format('public.%I', c.relname), 'SELECT') AS anon_sel,
           has_table_privilege('postgres', format('public.%I', c.relname), 'INSERT') AS postgres_ins
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname IN (
        'purchase_lots','purchase_lot_items','purchase_lot_charges',
        'purchase_lot_true_ups','purchase_lot_true_up_items',
        'finance_expenses','finance_expense_events','finance_expense_categories',
        'product_cost_ledger','product_cost_events','wac_system_state'
      )
    ORDER BY 1
  LOOP
    RAISE NOTICE 'table % owner=% auth_sel=% auth_ins=% auth_upd=% anon_sel=% postgres_ins=%',
      r.relname, r.owner, r.auth_sel, r.auth_ins, r.auth_upd, r.anon_sel, r.postgres_ins;
    IF r.auth_sel OR r.auth_ins OR r.auth_upd OR r.anon_sel THEN
      RAISE NOTICE 'LEAK table privileges on %', r.relname;
    END IF;
  END LOOP;

  SELECT pg_get_userbyid(p.proowner) INTO v_fn_owner
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'admin_purchase_lot_save'
  LIMIT 1;

  FOR r IN
    SELECT p.proname, pg_get_userbyid(p.proowner) AS owner, p.prosecdef AS secdef,
           has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_exec,
           has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_exec
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN (
        'admin_purchase_lot_save','admin_purchase_lot_receive','admin_purchase_lot_preview',
        'admin_purchase_lot_list','admin_purchase_lot_get','admin_purchase_lot_true_up',
        'wac_lot_reallocate','wac_lot_to_json','wac_receive_lot_apply','wac_allocate_lot_charges',
        'admin_wac_product_costs','admin_wac_system_status','admin_wac_opening_preview',
        'admin_finance_seller_pnl','admin_finance_expense_create','admin_finance_expenses_list',
        'admin_cancel_order','confirm_order','apply_inventory_restock',
        'create_stock_transfer','receive_stock_transfer'
      )
    ORDER BY 1
  LOOP
    RAISE NOTICE 'fn % owner=% secdef=% auth_exec=% anon_exec=%',
      r.proname, r.owner, r.secdef, r.auth_exec, r.anon_exec;
  END LOOP;

  RAISE NOTICE 'lot_save_owner=%', v_fn_owner;
END $$;
