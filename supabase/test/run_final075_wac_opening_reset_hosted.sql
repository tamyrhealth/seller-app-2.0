-- TEST-only. After official cancel of the stray live sale, drop opening snapshot so
-- admin_wac_opening_apply can rewrite ledger from current physical qty.
-- Does not cancel orders. Does not activate WAC. Does not touch Production.
-- Wrapper must set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.

BEGIN;

DO $$
DECLARE
  v_live int;
  v_status text;
  v_events int;
  v_open timestamptz;
  v_soap uuid := '9fcf6815-666f-412c-9726-9ebe9b2cedb9'::uuid;
  v_phys numeric;
  v_ledger numeric;
  v_orders int;
  v_pay int;
  v_comm int;
  v_inv numeric;
  t text;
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

  SELECT s.status, s.opening_applied_at INTO v_status, v_open
  FROM public.wac_system_state s WHERE s.id = true;
  IF v_status IS DISTINCT FROM 'preparing' THEN
    RAISE EXCEPTION 'Refuse: reset only while preparing, got %', v_status;
  END IF;

  SELECT COUNT(*) INTO v_live FROM public.orders o
  WHERE o.status = 'confirmed'
    AND COALESCE(o.is_historical, false) = false
    AND COALESCE(o.is_opening, false) = false
    AND NOT EXISTS (SELECT 1 FROM public.opening_debt_drafts d WHERE d.applied_order_id = o.id)
    AND NOT EXISTS (SELECT 1 FROM public.opening_preorder_drafts p WHERE p.applied_order_id = o.id);
  IF v_live <> 0 THEN
    RAISE EXCEPTION 'Refuse: live confirmed sales still exist (%); cancel via admin_cancel_order first', v_live;
  END IF;

  SELECT COUNT(*) INTO v_orders FROM public.orders;
  SELECT COUNT(*) INTO v_pay FROM public.order_payments;
  SELECT COUNT(*) INTO v_comm FROM public.seller_ledger;
  SELECT COALESCE(SUM(qty_on_hand), 0) INTO v_inv FROM public.inventory;

  IF v_open IS NULL
     AND NOT EXISTS (SELECT 1 FROM public.product_cost_ledger)
     AND NOT EXISTS (SELECT 1 FROM public.product_cost_events) THEN
    RAISE NOTICE 'opening_reset_already_clear orders=% payments=% ledger_rows=% inv=%',
      v_orders, v_pay, v_comm, v_inv;
    RETURN;
  END IF;

  SELECT COUNT(*) INTO v_events FROM public.product_cost_events
  WHERE event_type IS DISTINCT FROM 'opening'
     OR operation_id IS DISTINCT FROM '521eb300-0000-4000-8000-00000000b3b3'::uuid;
  IF v_events <> 0 THEN
    RAISE EXCEPTION 'Refuse: non-opening cost events exist; will not reset';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.orders o
    JOIN public.order_items i ON i.order_id = o.id
    WHERE o.status IN ('canceled', 'cancelled')
      AND COALESCE(o.is_opening, false) = false
      AND COALESCE(o.is_historical, false) = false
      AND o.payment_type = 'cash'
      AND i.product_id = v_soap
      AND i.qty = 1
  ) THEN
    RAISE EXCEPTION 'Refuse: canceled W10 soap sale not found';
  END IF;

  v_phys := public.wac_physical_qty(v_soap);
  SELECT l.inventory_value INTO v_ledger FROM public.product_cost_ledger l WHERE l.product_id = v_soap;
  IF v_phys IS DISTINCT FROM 108 THEN
    RAISE EXCEPTION 'Refuse: Soap physical=% expected 108 after cancel', v_phys;
  END IF;
  IF v_ledger IS NULL OR v_ledger IS NOT DISTINCT FROM 16200 THEN
    RAISE EXCEPTION 'Refuse: Soap ledger % is not the drifted opening snapshot', v_ledger;
  END IF;

  FOREACH t IN ARRAY ARRAY['product_cost_events', 'product_cost_ledger', 'wac_system_state']
  LOOP
    EXECUTE format('ALTER TABLE public.%I DISABLE TRIGGER USER', t);
  END LOOP;

  DELETE FROM public.product_cost_events
  WHERE event_type = 'opening'
    AND operation_id = '521eb300-0000-4000-8000-00000000b3b3'::uuid;
  DELETE FROM public.product_cost_ledger;

  UPDATE public.wac_system_state
  SET opening_applied_at = NULL,
      opening_operation_id = NULL,
      opening_fingerprint = NULL,
      updated_at = now()
  WHERE id = true
    AND status = 'preparing';

  FOREACH t IN ARRAY ARRAY['product_cost_events', 'product_cost_ledger', 'wac_system_state']
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE TRIGGER USER', t);
  END LOOP;

  IF EXISTS (SELECT 1 FROM public.product_cost_ledger)
     OR EXISTS (SELECT 1 FROM public.product_cost_events)
     OR (SELECT opening_applied_at FROM public.wac_system_state WHERE id = true) IS NOT NULL THEN
    RAISE EXCEPTION 'opening reset did not clear ledger/events/opening_applied_at';
  END IF;
  IF (SELECT COUNT(*) FROM public.orders) IS DISTINCT FROM v_orders
     OR (SELECT COUNT(*) FROM public.order_payments) IS DISTINCT FROM v_pay
     OR (SELECT COUNT(*) FROM public.seller_ledger) IS DISTINCT FROM v_comm
     OR (SELECT COALESCE(SUM(qty_on_hand), 0) FROM public.inventory) IS DISTINCT FROM v_inv THEN
    RAISE EXCEPTION 'Refuse: reset changed orders/payments/commission/inventory';
  END IF;
END $$;

COMMIT;

SELECT 'WAC_OPENING_RESET_PASS' AS verdict,
       (SELECT status FROM public.wac_system_state WHERE id = true) AS wac_status,
       (SELECT opening_applied_at IS NULL FROM public.wac_system_state WHERE id = true) AS opening_cleared;
