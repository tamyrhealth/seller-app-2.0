-- READ ONLY. After admin_cancel_order of the W10 soap sale.
-- Wrapper should set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.
\set ON_ERROR_STOP on

DO $$
DECLARE
  v_oid uuid := '566c2120-9179-48af-ad0e-e76618abd530'::uuid;
  v_soap uuid := '9fcf6815-666f-412c-9726-9ebe9b2cedb9'::uuid;
  v_status text;
  v_sum numeric;
  v_opening boolean;
  v_hist boolean;
  v_live int;
  v_open_n int;
  v_phys numeric;
  v_on numeric;
  v_ledger numeric;
  v_exp numeric := 16200;
  v_receipt numeric;
  v_refund numeric;
  v_pay_net numeric;
  v_receipt_n int;
  v_refund_n int;
  v_acc numeric;
  v_rev numeric;
  v_net numeric;
  v_sale_mv int;
  v_cancel_mv int;
BEGIN
  IF current_setting('app.final075_wac_activate_target', true) IS DISTINCT FROM 'vgfsbmmcsphmuweklvby' THEN
    RAISE EXCEPTION 'Refuse: GUC is not vgfsbmmcsphmuweklvby';
  END IF;

  SELECT o.status, o.total_sum, COALESCE(o.is_opening, false), COALESCE(o.is_historical, false)
    INTO v_status, v_sum, v_opening, v_hist
  FROM public.orders o WHERE o.id = v_oid;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'W10 order % missing', v_oid;
  END IF;
  IF v_status IS DISTINCT FROM 'canceled' AND v_status IS DISTINCT FROM 'cancelled' THEN
    RAISE EXCEPTION 'W10 status=% expected canceled', v_status;
  END IF;
  IF v_sum IS DISTINCT FROM 450 THEN
    RAISE EXCEPTION 'W10 total_sum=% expected 450', v_sum;
  END IF;
  IF v_opening OR v_hist THEN
    RAISE EXCEPTION 'W10 must not be classified as opening/historical';
  END IF;

  SELECT COUNT(*) INTO v_live FROM public.orders o
  WHERE o.status = 'confirmed'
    AND COALESCE(o.is_historical, false) = false
    AND COALESCE(o.is_opening, false) = false
    AND NOT EXISTS (SELECT 1 FROM public.opening_debt_drafts d WHERE d.applied_order_id = o.id)
    AND NOT EXISTS (SELECT 1 FROM public.opening_preorder_drafts p WHERE p.applied_order_id = o.id);
  IF v_live <> 0 THEN
    RAISE EXCEPTION 'live confirmed sales still %', v_live;
  END IF;

  SELECT COUNT(*) INTO v_open_n FROM public.orders o
  WHERE COALESCE(o.is_opening, false)
    AND (
      EXISTS (SELECT 1 FROM public.opening_debt_drafts d WHERE d.applied_order_id = o.id)
      OR EXISTS (SELECT 1 FROM public.opening_preorder_drafts p WHERE p.applied_order_id = o.id)
    );
  IF v_open_n < 3 THEN
    RAISE EXCEPTION 'opening draft-linked orders missing (%)', v_open_n;
  END IF;

  v_on := public.wac_qty_on_hand(v_soap);
  v_phys := public.wac_physical_qty(v_soap);
  SELECT l.inventory_value INTO v_ledger FROM public.product_cost_ledger l WHERE l.product_id = v_soap;
  IF v_phys IS DISTINCT FROM 108 OR v_on IS DISTINCT FROM 108 THEN
    RAISE EXCEPTION 'Soap physical/on_hand=% / % expected 108', v_phys, v_on;
  END IF;
  IF v_ledger IS NULL THEN
    RAISE EXCEPTION 'Soap opening ledger missing after apply';
  END IF;

  SELECT COUNT(*), COALESCE(SUM(amount), 0) INTO v_receipt_n, v_receipt
  FROM public.order_payments
  WHERE order_id = v_oid AND kind = 'receipt' AND method = 'cash'
    AND comment = 'live confirm receipt';
  SELECT COUNT(*), COALESCE(SUM(amount), 0) INTO v_refund_n, v_refund
  FROM public.order_payments p
  WHERE p.order_id = v_oid AND p.kind IN ('refund', 'reversal')
    AND EXISTS (
      SELECT 1 FROM public.order_payments r
      WHERE r.id = p.reverses_id
        AND r.order_id = v_oid
        AND r.kind = 'receipt'
        AND r.method = 'cash'
        AND r.comment = 'live confirm receipt'
    );
  v_pay_net := round(v_receipt - v_refund, 2);

  SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type = 'accrual'), 0),
         COALESCE(SUM(amount) FILTER (WHERE entry_type = 'reversal'), 0),
         COALESCE(SUM(amount), 0)
    INTO v_acc, v_rev, v_net
  FROM public.seller_ledger WHERE order_id = v_oid;

  SELECT COUNT(*) INTO v_sale_mv FROM public.inventory_movements
  WHERE order_id = v_oid AND type = 'sale';
  SELECT COUNT(*) INTO v_cancel_mv FROM public.inventory_movements
  WHERE order_id = v_oid AND type = 'cancel_sale';

  RAISE NOTICE 'POST_CANCEL_VERIFY order=% status=% sum=% live=% opening_linked=% soap_on=% soap_phys=% soap_ledger=% exp_108_value=% drift=% receipt=% refund=% pay_net=% comm_acc=% comm_rev=% comm_net=% sale_mv=% cancel_mv=%',
    v_oid, v_status, v_sum, v_live, v_open_n, v_on, v_phys, v_ledger, v_exp,
    (v_ledger IS DISTINCT FROM v_exp), v_receipt, v_refund, v_pay_net, v_acc, v_rev, v_net, v_sale_mv, v_cancel_mv;

  IF v_sale_mv < 1 OR v_cancel_mv < 1 THEN
    RAISE EXCEPTION 'expected sale and cancel_sale movements';
  END IF;
  IF v_acc = 0 OR v_rev = 0 OR v_net IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 'commission storno incomplete acc=% rev=% net=%', v_acc, v_rev, v_net;
  END IF;
  IF v_receipt_n IS DISTINCT FROM 1 OR v_receipt IS DISTINCT FROM 450 THEN
    RAISE EXCEPTION 'W10 cash live confirm receipt required amount=450 (n=% amount=%)', v_receipt_n, v_receipt;
  END IF;
  IF v_refund_n IS DISTINCT FROM 1 OR v_refund IS DISTINCT FROM 450 THEN
    RAISE EXCEPTION 'W10 cancel refund required amount=450 reversing that receipt (n=% amount=%)', v_refund_n, v_refund;
  END IF;
  IF v_pay_net IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 'W10 payment net=% expected 0', v_pay_net;
  END IF;
  IF v_ledger IS NOT DISTINCT FROM v_exp THEN
    RAISE EXCEPTION 'expected Soap ledger drift vs 108×150=16200, got %', v_ledger;
  END IF;
END $$;

SELECT 'POST_CANCEL_VERIFY_PASS' AS verdict,
       (SELECT status FROM public.orders WHERE id = '566c2120-9179-48af-ad0e-e76618abd530'::uuid) AS w10_status,
       public.wac_physical_qty('9fcf6815-666f-412c-9726-9ebe9b2cedb9'::uuid) AS soap_physical,
       (SELECT inventory_value FROM public.product_cost_ledger WHERE product_id = '9fcf6815-666f-412c-9726-9ebe9b2cedb9'::uuid) AS soap_ledger,
       16200::numeric AS soap_value_at_108,
       (SELECT SUM(amount) FROM public.order_payments WHERE order_id = '566c2120-9179-48af-ad0e-e76618abd530'::uuid AND kind = 'receipt') AS receipt,
       (SELECT SUM(amount) FROM public.order_payments WHERE order_id = '566c2120-9179-48af-ad0e-e76618abd530'::uuid AND kind IN ('refund', 'reversal')) AS refund;
