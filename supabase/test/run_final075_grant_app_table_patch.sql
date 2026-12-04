-- TEST-only transactional GRANT patch (vgfsbmmcsphmuweklvby). Not production.
-- No GRANT ALL. No TRUNCATE/REFERENCES/TRIGGER. No anon table rights. RLS unchanged.
-- Profile writes stay on service_role via /api/admin/users/* — no authenticated INSERT/UPDATE on profiles.

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;
  IF has_table_privilege('authenticated', 'public.profiles', 'SELECT') IS NOT TRUE THEN
    RAISE EXCEPTION 'Refuse: preflight profiles SELECT missing; apply GRANT SELECT profiles first';
  END IF;
END $$;

BEGIN;

REVOKE TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM authenticated;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM anon;
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'rls_auto_enable' AND p.pronargs = 0
  ) THEN
    EXECUTE 'REVOKE ALL ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated';
  END IF;
END $$;

GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated;

GRANT EXECUTE ON FUNCTION public.get_user_role() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_user_city_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_manager() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_assistant_user() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_active_admin() TO authenticated;

DO $$
DECLARE
  names text[] := ARRAY[
    'claim_active_auth_session','check_active_auth_session','release_active_auth_session',
    'confirm_order','confirm_historical_order','confirm_missed_order',
    'cancel_order','cancel_order_preview','admin_cancel_order','cancel_order_report','admin_cancel_order_report',
    'admin_complete_canceled_order_refund','order_cancel_receipt_remaining',
    'mark_debt_paid','complete_seller_debt_pay','record_debt_payment','fulfill_preorder',
    'admin_order_payment_correct',
    'admin_begin_setup','admin_setup_ack','admin_setup_bundle','admin_setup_preview',
    'admin_activate_operations','admin_opening_stock_upsert','admin_opening_stock_upsert_batch',
    'admin_opening_debt_upsert','admin_opening_seller_upsert','admin_opening_preorder_upsert',
    'admin_opening_transfer_upsert','admin_opening_draft_delete','admin_opening_link_candidates',
    'get_accounting_cutover','set_accounting_cutover',
    'apply_inventory_restock','apply_inventory_adjust','admin_wac_inventory_adjust',
    'admin_wac_system_status','admin_wac_product_costs','admin_wac_finance_period',
    'admin_wac_stock_mutation_catalog','admin_wac_opening_preview','admin_wac_opening_apply',
    'create_stock_transfer','receive_stock_transfer','cancel_stock_transfer',
    'write_off_stock_transfer_shortage',
    'open_empty_assistant_chat','begin_assistant_order_confirm','find_similar_orders',
    'begin_assistant_stock_transfer_confirm','cancel_assistant_order_draft',
    'cancel_assistant_stock_transfer_draft',
    'admin_missed_order_post','admin_missed_order_reject',
    'admin_product_costs','admin_product_cost_card','admin_order_item_cost_snapshots',
    'admin_finance_expenses_list','admin_finance_expense_create','admin_finance_expense_update',
    'admin_finance_expense_delete','admin_finance_expense_events','admin_finance_seller_pnl',
    'admin_finance_inbound_charges',
    'admin_purchase_lot_list','admin_purchase_lot_get','admin_purchase_lot_save',
    'admin_purchase_lot_receive','admin_purchase_lot_preview','admin_purchase_lot_true_up',
    'admin_stats_seller_earnings','admin_historical_cost_preview',
    'admin_import_historical_transfer','admin_import_historical_expense',
    'admin_seller_tariff_plans_list','admin_seller_tariff_plan_upsert','admin_seller_tariff_rates_list','admin_seller_tariff_rate_set',
    'admin_seller_tariff_rate_insert_closed','admin_seller_tariff_assign_insert_closed',
    'admin_seller_tariff_assignments_list','admin_seller_tariff_assign',
    'admin_seller_rate_overrides_list','admin_seller_rate_override_set',
    'admin_seller_missing_accruals_list','admin_seller_missing_rate_restore_preview',
    'admin_seller_missing_rate_restore','admin_seller_unaccrued_items_list',
    'admin_seller_accrual_consistency_summary','admin_seller_accrual_retry_item',
    'admin_seller_balance','admin_seller_balances_list','admin_seller_ledger_list',
    'seller_my_balance','seller_my_ledger','admin_seller_cash_payout','admin_seller_cash_advance',
    'admin_seller_goods_issue','admin_seller_goods_advance','admin_seller_goods_return',
    'admin_seller_goods_issues_list','seller_my_goods_issues'
  ];
  r record;
BEGIN
  FOR r IN
    SELECT p.oid
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = ANY (names)
  LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', r.oid::regprocedure);
  END LOOP;
END $$;

GRANT SELECT ON TABLE public.accounting_settings TO authenticated;
GRANT SELECT ON TABLE public.historical_import_batches TO authenticated;
GRANT SELECT ON TABLE public.historical_import_keys TO authenticated;
GRANT SELECT ON TABLE public.missed_order_policy TO authenticated;
GRANT SELECT ON TABLE public.missed_order_requests TO authenticated;
GRANT SELECT ON TABLE public.order_payments TO authenticated;
GRANT SELECT ON TABLE public.profiles TO authenticated;
GRANT SELECT ON TABLE public.cities TO authenticated;
GRANT SELECT ON TABLE public.orders TO authenticated;
GRANT SELECT ON TABLE public.inventory TO authenticated;
GRANT SELECT ON TABLE public.inventory_movements TO authenticated;
GRANT SELECT ON TABLE public.action_logs TO authenticated;
GRANT SELECT ON TABLE public.product_cost_ledger TO authenticated;
GRANT SELECT ON TABLE public.stock_transfers TO authenticated;
GRANT SELECT ON TABLE public.stock_transfer_items TO authenticated;
GRANT SELECT ON TABLE public.stock_transfer_events TO authenticated;
GRANT SELECT ON TABLE public.assistant_chats TO authenticated;
GRANT SELECT ON TABLE public.assistant_messages TO authenticated;
GRANT SELECT ON TABLE public.assistant_order_drafts TO authenticated;
GRANT SELECT ON TABLE public.assistant_stock_transfer_drafts TO authenticated;
GRANT SELECT ON TABLE public.client_operations TO authenticated;

GRANT INSERT, UPDATE ON TABLE public.cities TO authenticated;
GRANT INSERT ON TABLE public.assistant_chats TO authenticated;
GRANT UPDATE (title, archived_at, updated_at) ON TABLE public.assistant_chats TO authenticated;
GRANT INSERT ON TABLE public.assistant_messages TO authenticated;

REVOKE ALL ON TABLE public.products FROM PUBLIC;
REVOKE ALL ON TABLE public.products FROM anon;
REVOKE ALL ON TABLE public.products FROM authenticated;
GRANT SELECT (
  id, name, category, unit, price_retail, is_active, created_at, sort_order
) ON TABLE public.products TO authenticated;
GRANT INSERT (
  id, name, category, unit, price_retail, is_active, created_at, sort_order, cost_price
) ON TABLE public.products TO authenticated;
GRANT UPDATE (
  id, name, category, unit, price_retail, is_active, created_at, sort_order, cost_price
) ON TABLE public.products TO authenticated;

REVOKE ALL ON TABLE public.order_items FROM PUBLIC;
REVOKE ALL ON TABLE public.order_items FROM anon;
REVOKE ALL ON TABLE public.order_items FROM authenticated;
DO $grant$
DECLARE
  v_select text;
BEGIN
  SELECT string_agg(format('%I', c.column_name), ', ' ORDER BY c.ordinal_position)
    INTO v_select
  FROM information_schema.columns c
  WHERE c.table_schema = 'public'
    AND c.table_name = 'order_items'
    AND c.column_name IS DISTINCT FROM 'cost_price_snapshot';
  IF v_select IS NULL OR v_select = '' THEN
    RAISE EXCEPTION 'order_items public columns missing';
  END IF;
  EXECUTE format('GRANT SELECT (%s) ON TABLE public.order_items TO authenticated', v_select);
END
$grant$;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.profiles FROM authenticated;
REVOKE DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.cities FROM authenticated;
REVOKE DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.products FROM authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.orders FROM authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.inventory FROM authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLE public.order_items FROM authenticated;
REVOKE ALL ON TABLE public.finance_expenses FROM authenticated;
REVOKE ALL ON TABLE public.finance_expense_events FROM authenticated;
REVOKE ALL ON TABLE public.finance_expense_categories FROM authenticated;
REVOKE ALL ON TABLE public.wac_system_state FROM authenticated;
REVOKE ALL ON TABLE public.purchase_lots FROM authenticated;
REVOKE ALL ON TABLE public.purchase_lot_items FROM authenticated;
REVOKE ALL ON TABLE public.purchase_lot_charges FROM authenticated;
REVOKE ALL ON TABLE public.product_cost_events FROM authenticated;
REVOKE TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM authenticated;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;

ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM anon;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM anon;
DO $$
BEGIN
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC';
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM anon';
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM authenticated';
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE TRUNCATE, REFERENCES, TRIGGER ON TABLES FROM authenticated';
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC';
  EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM anon';
EXCEPTION WHEN insufficient_privilege OR undefined_object THEN
  RAISE NOTICE 'default privileges FOR ROLE postgres skipped: %', SQLERRM;
END $$;

DO $$
BEGIN
  IF NOT has_table_privilege('authenticated', 'public.orders', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.cities', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.profiles', 'SELECT') THEN
    RAISE EXCEPTION 'required SELECT missing after patch';
  END IF;
  IF has_table_privilege('authenticated', 'public.profiles', 'INSERT')
     OR has_table_privilege('authenticated', 'public.profiles', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.orders', 'INSERT')
     OR has_table_privilege('authenticated', 'public.inventory', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.profiles', 'TRUNCATE') THEN
    RAISE EXCEPTION 'dangerous DML leaked after patch';
  END IF;
  IF has_column_privilege('authenticated', 'public.products', 'cost_price', 'SELECT')
     OR has_column_privilege('authenticated', 'public.order_items', 'cost_price_snapshot', 'SELECT') THEN
    RAISE EXCEPTION 'cost column SELECT leaked';
  END IF;
  IF has_table_privilege('anon', 'public.profiles', 'SELECT')
     OR has_function_privilege('anon', 'public.admin_begin_setup()', 'EXECUTE') THEN
    RAISE EXCEPTION 'anon leak';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.get_user_role()', 'EXECUTE') THEN
    RAISE EXCEPTION 'get_user_role EXECUTE missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'confirm_order'
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
  ) THEN
    RAISE EXCEPTION 'confirm_order EXECUTE missing';
  END IF;
END $$;

COMMIT;
