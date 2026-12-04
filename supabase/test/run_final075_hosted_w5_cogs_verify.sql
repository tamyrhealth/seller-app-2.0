-- READ ONLY. Prove W5 historical COGS with per-column scale.
-- unit_cost numeric(14,6); value_delta numeric(14,2); cost_price_snapshot numeric(12,2).
-- cancel_restore.unit_cost matches sale.unit_cost (6dp), not the 2dp snapshot.
-- Per-order commission for 84531da5 is Ginger 180, not PnL aggregate 400.
-- Aggregate 400 / -400 / 0 is W10 40 + prev W5 180 + last W5 180.
-- Does not GRANT snapshot. Does not mutate ledger/orders/lots.
-- Wrapper must set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.

\set ON_ERROR_STOP on

DO $$
DECLARE
  v_oid uuid := '84531da5-c65b-4700-8ff8-a51881f1ae85';
  v_w5_prev uuid := 'ea53f521-3182-4b4d-b023-5349a199074e';
  v_w10 uuid := '566c2120-9179-48af-ad0e-e76618abd530';
  v_seller uuid := '6a9c43dc-dfcd-46da-8faa-f9c097b97543';
  v_lot1 uuid := '635628b9-9214-4336-ade4-980f5bee24e1';
  v_lot2 uuid := 'b5516d5e-baca-4e6f-843a-297926407308';
  v_diag uuid := 'a71c1296-b825-4b49-aa6f-1828699776bd';
  v_ginger uuid := '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2';
  v_soap uuid := '9fcf6815-666f-412c-9726-9ebe9b2cedb9';
  v_freight uuid := 'f873cb3e-8768-488b-b9be-798ac25d1bbb';
  v_dup_exp uuid := '8ee976a9-4817-4ad7-a465-fddf3a558a93';
  v_xfer uuid := '8f7643ba-ce84-426a-b653-93f220a5c4ab';
  v_unit6 numeric(14,6) := round(126240::numeric / 162, 6);
  v_snap2 numeric(12,2) := round(round(126240::numeric / 162, 6), 2);
  v_money2 numeric(14,2) := round(round(126240::numeric / 162, 6) * 1, 2);
  v_live6 numeric(14,6) := round(130240::numeric / 167, 6);
  v_status text;
  v_snap numeric(12,2);
  v_qty numeric(12,3);
  v_total numeric(12,2);
  v_item_n int;
  v_unit_now numeric(14,6);
  v_g_qty numeric;
  v_g_val numeric(14,2);
  v_s_qty numeric;
  v_s_val numeric(14,2);
  v_sale_n int;
  v_sale_qty numeric(12,3);
  v_sale_unit numeric(14,6);
  v_sale_delta numeric(14,2);
  v_rst_n int;
  v_rst_qty numeric(12,3);
  v_rst_unit numeric(14,6);
  v_rst_delta numeric(14,2);
  v_acc numeric(12,2);
  v_rev numeric(12,2);
  v_net numeric(12,2);
  v_receipt numeric(12,2);
  v_refund numeric(12,2);
  v_pay_net numeric(12,2);
  v_sale_mv int;
  v_cancel_mv int;
  v_live_exp int;
  v_live_ord int;
  v_lot1_st text;
  v_lot2_st text;
  v_diag_st text;
  v_hidden boolean;
  v_rate_n int;
  v_ginger_rate numeric(12,2);
  v_soap_rate numeric(12,2);
  v_missing boolean;
  v_hist numeric(12,2);
  v_void_n int;
  v_open_adj numeric(12,2);
  v_xfer_lost numeric(12,3);
  v_w10_st text;
  v_w10_sum numeric(12,2);
  v_prev_st text;
  v_prev_sum numeric(12,2);
  v_acc_agg numeric(12,2);
  v_rev_agg numeric(12,2);
  v_net_agg numeric(12,2);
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

  IF v_unit6 IS DISTINCT FROM 779.259259::numeric(14,6)
     OR v_snap2 IS DISTINCT FROM 779.26::numeric(12,2)
     OR v_money2 IS DISTINCT FROM 779.26::numeric(14,2)
     OR v_live6 IS DISTINCT FROM 779.880240::numeric(14,6)
     OR round(v_unit6, 2) IS DISTINCT FROM v_snap2 THEN
    RAISE EXCEPTION 'local rounding identities drifted unit6=% snap2=% money2=% live6=%',
      v_unit6, v_snap2, v_money2, v_live6;
  END IF;

  v_hidden := NOT has_column_privilege('authenticated', 'public.order_items', 'cost_price_snapshot', 'SELECT');
  IF NOT v_hidden THEN
    RAISE EXCEPTION 'cost_price_snapshot leaked to authenticated SELECT';
  END IF;
  IF has_table_privilege('authenticated', 'public.purchase_lots', 'SELECT')
     OR has_table_privilege('authenticated', 'public.purchase_lots', 'INSERT') THEN
    RAISE EXCEPTION 'purchase_lots leaked to authenticated';
  END IF;

  SELECT status, total_sum INTO v_status, v_total FROM public.orders WHERE id = v_oid;
  IF v_status IS DISTINCT FROM 'canceled' AND v_status IS DISTINCT FROM 'cancelled' THEN
    RAISE EXCEPTION 'W5 order % status=% expected canceled', v_oid, v_status;
  END IF;
  IF v_total IS DISTINCT FROM 1500::numeric(12,2) THEN
    RAISE EXCEPTION 'W5 total_sum=% expected 1500', v_total;
  END IF;

  SELECT COUNT(*), MIN(oi.qty), MIN(oi.cost_price_snapshot)
    INTO v_item_n, v_qty, v_snap
  FROM public.order_items oi
  WHERE oi.order_id = v_oid AND oi.product_id = v_ginger;
  IF v_item_n IS DISTINCT FROM 1 OR v_qty IS DISTINCT FROM 1::numeric(12,3) THEN
    RAISE EXCEPTION 'expected one ginger line qty=1 n=% qty=%', v_item_n, v_qty;
  END IF;
  IF v_snap IS DISTINCT FROM v_snap2 THEN
    RAISE EXCEPTION 'cost_price_snapshot=% expected % (numeric(12,2) of unit 6dp)', v_snap, v_snap2;
  END IF;

  SELECT status INTO v_lot1_st FROM public.purchase_lots WHERE id = v_lot1;
  SELECT status INTO v_lot2_st FROM public.purchase_lots WHERE id = v_lot2;
  SELECT status INTO v_diag_st FROM public.purchase_lots WHERE id = v_diag;
  IF v_lot1_st IS DISTINCT FROM 'received' OR v_lot2_st IS DISTINCT FROM 'received' THEN
    RAISE EXCEPTION 'lots not received lot1=% lot2=%', v_lot1_st, v_lot2_st;
  END IF;
  IF v_diag_st IS DISTINCT FROM 'received' THEN
    RAISE EXCEPTION 'diagnostic lot a71c1296 status=% expected received', v_diag_st;
  END IF;

  v_g_qty := public.wac_physical_qty(v_ginger);
  SELECT inventory_value INTO v_g_val FROM public.product_cost_ledger WHERE product_id = v_ginger;
  v_s_qty := public.wac_physical_qty(v_soap);
  SELECT inventory_value INTO v_s_val FROM public.product_cost_ledger WHERE product_id = v_soap;
  v_unit_now := public.wac_current_unit(v_ginger);
  IF v_g_qty IS DISTINCT FROM 167 OR v_g_val IS DISTINCT FROM 130240::numeric(14,2) THEN
    RAISE EXCEPTION 'ginger qty/value %/% expected 167/130240', v_g_qty, v_g_val;
  END IF;
  IF v_unit_now IS DISTINCT FROM v_live6 THEN
    RAISE EXCEPTION 'live WAC unit=% expected % = round(130240/167,6)', v_unit_now, v_live6;
  END IF;
  IF v_unit_now IS NOT DISTINCT FROM v_snap THEN
    RAISE EXCEPTION 'snapshot floated to live WAC';
  END IF;
  IF v_s_qty IS DISTINCT FROM 107 OR v_s_val IS DISTINCT FROM 16050::numeric(14,2) THEN
    RAISE EXCEPTION 'soap qty/value %/% expected 107/16050', v_s_qty, v_s_val;
  END IF;

  SELECT COUNT(*), MIN(e.qty), MIN(e.unit_cost), MIN(e.value_delta)
    INTO v_sale_n, v_sale_qty, v_sale_unit, v_sale_delta
  FROM public.product_cost_events e
  WHERE e.event_type = 'sale' AND e.product_id = v_ginger AND e.operation_id = v_oid;
  SELECT COUNT(*), MIN(e.qty), MIN(e.unit_cost), MIN(e.value_delta)
    INTO v_rst_n, v_rst_qty, v_rst_unit, v_rst_delta
  FROM public.product_cost_events e
  WHERE e.event_type = 'cancel_restore' AND e.product_id = v_ginger AND e.operation_id = v_oid;
  IF v_sale_n IS DISTINCT FROM 1 OR v_rst_n IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'sale/cancel_restore counts %/% expected 1/1', v_sale_n, v_rst_n;
  END IF;
  IF v_sale_qty IS DISTINCT FROM 1::numeric(12,3) OR v_rst_qty IS DISTINCT FROM 1::numeric(12,3) THEN
    RAISE EXCEPTION 'sale/restore qty %/% expected 1/1', v_sale_qty, v_rst_qty;
  END IF;
  IF v_sale_unit IS DISTINCT FROM v_unit6 THEN
    RAISE EXCEPTION 'sale unit_cost=% expected % (numeric(14,6))', v_sale_unit, v_unit6;
  END IF;
  IF v_rst_unit IS DISTINCT FROM v_sale_unit THEN
    RAISE EXCEPTION 'cancel_restore unit_cost=% expected sale unit_cost %', v_rst_unit, v_sale_unit;
  END IF;
  IF round(v_sale_unit, 2) IS DISTINCT FROM v_snap
     OR round(v_rst_unit, 2) IS DISTINCT FROM v_snap THEN
    RAISE EXCEPTION 'round(unit_cost,2) sale=% restore=% snapshot=%',
      round(v_sale_unit, 2), round(v_rst_unit, 2), v_snap;
  END IF;
  IF v_sale_delta IS DISTINCT FROM (-v_money2) THEN
    RAISE EXCEPTION 'sale value_delta=% expected %', v_sale_delta, -v_money2;
  END IF;
  IF v_rst_delta IS DISTINCT FROM v_money2 THEN
    RAISE EXCEPTION 'cancel_restore value_delta=% expected %', v_rst_delta, v_money2;
  END IF;
  IF (v_sale_delta + v_rst_delta) IS DISTINCT FROM 0::numeric(14,2) THEN
    RAISE EXCEPTION 'sale+restore net % expected 0', v_sale_delta + v_rst_delta;
  END IF;

  SELECT COUNT(*) INTO v_sale_mv FROM public.inventory_movements
  WHERE order_id = v_oid AND type = 'sale';
  SELECT COUNT(*) INTO v_cancel_mv FROM public.inventory_movements
  WHERE order_id = v_oid AND type = 'cancel_sale';
  IF v_sale_mv IS DISTINCT FROM 1 OR v_cancel_mv IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'movements sale/cancel_sale %/% expected 1/1', v_sale_mv, v_cancel_mv;
  END IF;

  SELECT s.unit_rate, s.missing_rate
    INTO v_ginger_rate, v_missing
  FROM public.seller_resolve_unit_rate(v_seller, v_ginger, now()) s;
  IF v_missing IS DISTINCT FROM false OR v_ginger_rate IS DISTINCT FROM 180::numeric(12,2) THEN
    RAISE EXCEPTION 'ginger resolved tariff missing=% rate=% expected 180', v_missing, v_ginger_rate;
  END IF;

  SELECT s.unit_rate, s.missing_rate
    INTO v_soap_rate, v_missing
  FROM public.seller_resolve_unit_rate(v_seller, v_soap, now()) s;
  IF v_missing IS DISTINCT FROM false OR v_soap_rate IS DISTINCT FROM 40::numeric(12,2) THEN
    RAISE EXCEPTION 'soap resolved tariff missing=% rate=% expected 40', v_missing, v_soap_rate;
  END IF;

  SELECT COUNT(*) INTO v_rate_n
  FROM public.seller_tariff_assignments a
  WHERE a.seller_id = v_seller AND a.effective_to IS NULL;
  IF v_rate_n < 1 THEN
    RAISE EXCEPTION 'seller % has no open tariff assignment', v_seller;
  END IF;

  SELECT MIN(oi.historical_commission_snapshot)
    INTO v_hist
  FROM public.order_items oi
  WHERE oi.order_id = v_oid AND oi.product_id = v_ginger;
  IF v_hist IS DISTINCT FROM v_ginger_rate OR v_hist IS DISTINCT FROM 180::numeric(12,2) THEN
    RAISE EXCEPTION 'last W5 historical_commission_snapshot=% expected ginger tariff %', v_hist, v_ginger_rate;
  END IF;
  SELECT MIN(oi.historical_commission_snapshot)
    INTO v_hist
  FROM public.order_items oi
  WHERE oi.order_id = v_w5_prev AND oi.product_id = v_ginger;
  IF v_hist IS DISTINCT FROM 180::numeric(12,2) THEN
    RAISE EXCEPTION 'prev W5 historical_commission_snapshot=% expected 180', v_hist;
  END IF;
  SELECT MIN(oi.historical_commission_snapshot)
    INTO v_hist
  FROM public.order_items oi
  WHERE oi.order_id = v_w10 AND oi.product_id = v_soap;
  IF v_hist IS DISTINCT FROM v_soap_rate OR v_hist IS DISTINCT FROM 40::numeric(12,2) THEN
    RAISE EXCEPTION 'W10 historical_commission_snapshot=% expected soap tariff %', v_hist, v_soap_rate;
  END IF;

  SELECT status, total_sum INTO v_prev_st, v_prev_sum FROM public.orders WHERE id = v_w5_prev;
  SELECT status, total_sum INTO v_w10_st, v_w10_sum FROM public.orders WHERE id = v_w10;
  IF v_prev_st IS DISTINCT FROM 'canceled' AND v_prev_st IS DISTINCT FROM 'cancelled' THEN
    RAISE EXCEPTION 'prev W5 % status=% expected canceled', v_w5_prev, v_prev_st;
  END IF;
  IF v_prev_sum IS DISTINCT FROM 1500::numeric(12,2) THEN
    RAISE EXCEPTION 'prev W5 total_sum=% expected 1500', v_prev_sum;
  END IF;
  IF v_w10_st IS DISTINCT FROM 'canceled' AND v_w10_st IS DISTINCT FROM 'cancelled' THEN
    RAISE EXCEPTION 'W10 % status=% expected canceled', v_w10, v_w10_st;
  END IF;
  IF v_w10_sum IS DISTINCT FROM 450::numeric(12,2) THEN
    RAISE EXCEPTION 'W10 total_sum=% expected 450', v_w10_sum;
  END IF;

  SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type = 'accrual'), 0),
         COALESCE(SUM(amount) FILTER (WHERE entry_type = 'reversal'), 0)
    INTO v_acc, v_rev
  FROM public.seller_ledger
  WHERE order_id = v_oid;
  v_net := v_acc + v_rev;
  IF v_acc IS DISTINCT FROM 180::numeric(12,2)
     OR v_rev IS DISTINCT FROM (-180)::numeric(12,2)
     OR v_net IS DISTINCT FROM 0::numeric(12,2) THEN
    RAISE EXCEPTION 'per-order commission order=% acc=% rev=% net=% expected 180 / -180 / 0',
      v_oid, v_acc, v_rev, v_net;
  END IF;

  SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type = 'accrual'), 0),
         COALESCE(SUM(amount) FILTER (WHERE entry_type = 'reversal'), 0)
    INTO v_acc, v_rev
  FROM public.seller_ledger
  WHERE order_id = v_w5_prev;
  v_net := v_acc + v_rev;
  IF v_acc IS DISTINCT FROM 180::numeric(12,2)
     OR v_rev IS DISTINCT FROM (-180)::numeric(12,2)
     OR v_net IS DISTINCT FROM 0::numeric(12,2) THEN
    RAISE EXCEPTION 'prev W5 per-order commission acc=% rev=% net=% expected 180 / -180 / 0',
      v_acc, v_rev, v_net;
  END IF;

  SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type = 'accrual'), 0),
         COALESCE(SUM(amount) FILTER (WHERE entry_type = 'reversal'), 0)
    INTO v_acc, v_rev
  FROM public.seller_ledger
  WHERE order_id = v_w10;
  v_net := v_acc + v_rev;
  IF v_acc IS DISTINCT FROM 40::numeric(12,2)
     OR v_rev IS DISTINCT FROM (-40)::numeric(12,2)
     OR v_net IS DISTINCT FROM 0::numeric(12,2) THEN
    RAISE EXCEPTION 'W10 per-order commission acc=% rev=% net=% expected 40 / -40 / 0',
      v_acc, v_rev, v_net;
  END IF;

  SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type = 'accrual'), 0),
         COALESCE(SUM(amount) FILTER (WHERE entry_type = 'reversal'), 0)
    INTO v_acc_agg, v_rev_agg
  FROM public.seller_ledger
  WHERE order_id IN (v_oid, v_w5_prev, v_w10);
  v_net_agg := v_acc_agg + v_rev_agg;
  IF v_acc_agg IS DISTINCT FROM 400::numeric(12,2)
     OR v_rev_agg IS DISTINCT FROM (-400)::numeric(12,2)
     OR v_net_agg IS DISTINCT FROM 0::numeric(12,2) THEN
    RAISE EXCEPTION 'aggregate commission acc=% rev=% net=% expected 400 / -400 / 0 (W10 40 + prev W5 180 + last W5 180)',
      v_acc_agg, v_rev_agg, v_net_agg;
  END IF;

  SELECT COALESCE(SUM(amount), 0) INTO v_open_adj
  FROM public.seller_ledger
  WHERE entry_type = 'adjustment';
  IF v_open_adj IS DISTINCT FROM 1500::numeric(12,2) THEN
    RAISE EXCEPTION 'opening seller adjustment sum=% expected 1500', v_open_adj;
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.seller_ledger
    WHERE entry_type = 'adjustment'
      AND order_id IN (v_oid, v_w5_prev, v_w10)
  ) THEN
    RAISE EXCEPTION 'opening adjustment must not sit on canceled test sale order_id';
  END IF;

  SELECT COALESCE(SUM(amount) FILTER (WHERE kind = 'receipt'), 0),
         COALESCE(SUM(amount) FILTER (WHERE kind IN ('refund', 'reversal')), 0)
    INTO v_receipt, v_refund
  FROM public.order_payments
  WHERE order_id = v_oid;
  v_pay_net := v_receipt - v_refund;
  IF v_receipt IS DISTINCT FROM 1500::numeric(12,2)
     OR v_refund IS DISTINCT FROM 1500::numeric(12,2)
     OR v_pay_net IS DISTINCT FROM 0::numeric(12,2) THEN
    RAISE EXCEPTION 'last W5 payments receipt=% refund=% net=% expected 1500/1500/0', v_receipt, v_refund, v_pay_net;
  END IF;

  SELECT COALESCE(SUM(amount) FILTER (WHERE kind = 'receipt'), 0),
         COALESCE(SUM(amount) FILTER (WHERE kind IN ('refund', 'reversal')), 0)
    INTO v_receipt, v_refund
  FROM public.order_payments
  WHERE order_id = v_w5_prev;
  IF v_receipt IS DISTINCT FROM 1500::numeric(12,2)
     OR v_refund IS DISTINCT FROM 1500::numeric(12,2)
     OR (v_receipt - v_refund) IS DISTINCT FROM 0::numeric(12,2) THEN
    RAISE EXCEPTION 'prev W5 payments receipt=% refund=% expected 1500/1500/0', v_receipt, v_refund;
  END IF;

  SELECT COALESCE(SUM(amount) FILTER (WHERE kind = 'receipt'), 0),
         COALESCE(SUM(amount) FILTER (WHERE kind IN ('refund', 'reversal')), 0)
    INTO v_receipt, v_refund
  FROM public.order_payments
  WHERE order_id = v_w10;
  IF v_receipt IS DISTINCT FROM 450::numeric(12,2)
     OR v_refund IS DISTINCT FROM 450::numeric(12,2)
     OR (v_receipt - v_refund) IS DISTINCT FROM 0::numeric(12,2) THEN
    RAISE EXCEPTION 'W10 payments receipt=% refund=% expected 450/450/0', v_receipt, v_refund;
  END IF;

  SELECT COUNT(*) INTO v_live_exp
  FROM public.finance_expenses
  WHERE id = v_freight AND deleted_at IS NULL AND amount = 200;
  IF v_live_exp IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'live freight f873cb3e count=%', v_live_exp;
  END IF;
  SELECT COUNT(*) INTO v_void_n
  FROM public.finance_expenses
  WHERE id = v_dup_exp AND deleted_at IS NOT NULL;
  IF v_void_n IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'voided dup freight 8ee976a9 count=% expected 1', v_void_n;
  END IF;

  SELECT COALESCE(SUM(qty_lost), 0) INTO v_xfer_lost
  FROM public.stock_transfer_items
  WHERE transfer_id = v_xfer AND product_id = v_soap;
  IF v_xfer_lost IS DISTINCT FROM 1::numeric(12,3) THEN
    RAISE EXCEPTION 'W8 soap qty_lost=% expected 1', v_xfer_lost;
  END IF;

  SELECT COUNT(*) INTO v_live_ord
  FROM public.orders o
  WHERE o.status = 'confirmed'
    AND COALESCE(o.is_historical, false) = false
    AND COALESCE(o.is_opening, false) = false;
  IF v_live_ord IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 'live confirmed orders=% expected 0', v_live_ord;
  END IF;

  SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type = 'accrual'), 0),
         COALESCE(SUM(amount) FILTER (WHERE entry_type = 'reversal'), 0)
    INTO v_acc, v_rev
  FROM public.seller_ledger
  WHERE order_id = v_oid;
  v_net := v_acc + v_rev;
  SELECT COALESCE(SUM(amount) FILTER (WHERE kind = 'receipt'), 0),
         COALESCE(SUM(amount) FILTER (WHERE kind IN ('refund', 'reversal')), 0)
    INTO v_receipt, v_refund
  FROM public.order_payments
  WHERE order_id = v_oid;

  RAISE NOTICE 'W5_COGS_VERIFY snapshot=% sale_unit=% restore_unit=% sale_delta=% restore_delta=% live_unit=% ginger_qty=% ginger_val=% soap_qty=% soap_val=% last_w5_acc=% last_w5_rev=% last_w5_net=% agg_acc=% agg_rev=% agg_net=% ginger_rate=% soap_rate=% pay_receipt=% pay_refund=% hidden_col=%',
    v_snap, v_sale_unit, v_rst_unit, v_sale_delta, v_rst_delta, v_unit_now,
    v_g_qty, v_g_val, v_s_qty, v_s_val, v_acc, v_rev, v_net, v_acc_agg, v_rev_agg, v_net_agg,
    v_ginger_rate, v_soap_rate, v_receipt, v_refund, v_hidden;
END $$;

SELECT 'W5_COGS_VERIFY_PASS' AS verdict;
