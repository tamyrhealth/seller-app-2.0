-- Read-only identity dump + optional SAVE probe (rolled back).
-- Wrapper must set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.
\set ON_ERROR_STOP on

DO $$
DECLARE
  r record;
  v_def text;
BEGIN
  IF current_setting('app.final075_wac_activate_target', true) IS DISTINCT FROM 'vgfsbmmcsphmuweklvby' THEN
    RAISE EXCEPTION 'Refuse: GUC is not vgfsbmmcsphmuweklvby';
  END IF;

  RAISE NOTICE 'db=% user=% session=% replication=%',
    current_database(), current_user, session_user, current_setting('session_replication_role');

  FOR r IN
    SELECT c.relname, pg_get_userbyid(c.relowner) AS owner, c.relrowsecurity, c.relforcerowsecurity,
           has_table_privilege('authenticated', format('public.%I', c.relname), 'SELECT') AS auth_sel,
           has_table_privilege('authenticated', format('public.%I', c.relname), 'INSERT') AS auth_ins,
           has_table_privilege('postgres', format('public.%I', c.relname), 'INSERT') AS postgres_ins,
           CASE WHEN EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'supabase_admin')
             THEN has_table_privilege('supabase_admin', format('public.%I', c.relname), 'INSERT') END AS sa_ins
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind = 'r'
      AND c.relname IN (
        'purchase_lots','purchase_lot_items','purchase_lot_charges',
        'product_cost_ledger','product_cost_events','finance_expenses'
      )
    ORDER BY 1
  LOOP
    RAISE NOTICE 'table % owner=% rls=% force=% auth_sel=% auth_ins=% postgres_ins=% sa_ins=%',
      r.relname, r.owner, r.relrowsecurity, r.relforcerowsecurity,
      r.auth_sel, r.auth_ins, r.postgres_ins, r.sa_ins;
  END LOOP;

  FOR r IN
    SELECT n.nspname, p.oid, p.proname, pg_get_function_identity_arguments(p.oid) AS args,
           pg_get_userbyid(p.proowner) AS owner, p.prosecdef, p.proconfig,
           has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_exec,
           has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_exec,
           md5(pg_get_functiondef(p.oid)) AS def_md5,
           length(pg_get_functiondef(p.oid)) AS def_len,
           (pg_get_functiondef(p.oid) LIKE '%__session_body%') AS calls_body,
           (pg_get_functiondef(p.oid) LIKE '%assert_active_auth_session%') AS calls_assert,
           (pg_get_functiondef(p.oid) LIKE '%wac_require_active_admin%') AS calls_wac_admin,
           (pg_get_functiondef(p.oid) LIKE '%INSERT INTO public.purchase_lots%') AS inserts_lots
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE p.proname IN (
        'admin_purchase_lot_save','admin_purchase_lot_save__session_body',
        'admin_purchase_lot_receive','admin_purchase_lot_receive__session_body',
        'wac_require_active_admin','wac_lot_reallocate','wac_lot_to_json',
        'wac_receive_lot_apply','auth_session_guard_write_trigger',
        'wac_lot_received_protect','wac_lot_balance_protect',
        'admin_finance_expenses_list','admin_finance_expense_create',
        'admin_finance_expense_create__session_body','admin_finance_expense_delete'
      )
    ORDER BY 2, 3
  LOOP
    RAISE NOTICE 'fn %.%(%) owner=% secdef=% cfg=% auth_exec=% anon_exec=% md5=% len=% body=% assert=% wac_admin=% insert_lots=%',
      r.nspname, r.proname, r.args, r.owner, r.prosecdef, r.proconfig, r.auth_exec, r.anon_exec,
      r.def_md5, r.def_len, r.calls_body, r.calls_assert, r.calls_wac_admin, r.inserts_lots;
  END LOOP;

  FOR r IN
    SELECT tgname, c.relname, t.tgtype, pg_get_userbyid(p.proowner) AS fn_owner, p.prosecdef,
           pg_get_triggerdef(t.oid) AS tgdef
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_proc p ON p.oid = t.tgfoid
    WHERE n.nspname = 'public' AND c.relname LIKE 'purchase_lot%' AND NOT t.tgisinternal
    ORDER BY 2, 1
  LOOP
    RAISE NOTICE 'tg % on % fn_owner=% secdef=% def=%', r.tgname, r.relname, r.fn_owner, r.prosecdef, r.tgdef;
  END LOOP;

  SELECT pg_get_functiondef('public.admin_purchase_lot_save(jsonb)'::regprocedure) INTO v_def;
  RAISE NOTICE 'SAVE_DEF_HEAD=%', left(v_def, 900);
END $$;
