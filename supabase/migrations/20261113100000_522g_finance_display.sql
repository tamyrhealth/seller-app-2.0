-- 5.22G.1 display helpers. Additive JSON + read-only RPCs.
-- Does not rewrite ledger amounts, COGS snapshots, WAC arithmetic, or expense journal.

BEGIN;

CREATE OR REPLACE FUNCTION public.seller_ledger_to_json(p_row public.seller_ledger)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
  SELECT jsonb_build_object(
    'id', p_row.id,
    'seller_id', p_row.seller_id,
    'seller_name', (SELECT pr.display_name FROM public.profiles pr WHERE pr.id = p_row.seller_id),
    'operation_id', p_row.operation_id,
    'entry_type', p_row.entry_type,
    'amount', p_row.amount,
    'order_id', p_row.order_id,
    'order_item_id', p_row.order_item_id,
    'product_id', p_row.product_id,
    'qty', p_row.qty,
    'unit_rate_snapshot', p_row.unit_rate_snapshot,
    'plan_id', p_row.plan_id,
    'missing_rate', p_row.missing_rate,
    'reversal_of', p_row.reversal_of,
    'goods_issue_id', p_row.goods_issue_id,
    'accrued_at', p_row.accrued_at,
    'created_at', p_row.created_at,
    'actor_id', p_row.actor_id,
    'comment', p_row.comment,
    'order_number', (SELECT o.order_number FROM public.orders o WHERE o.id = p_row.order_id),
    'product_name', COALESCE(
      (SELECT oi.product_name_snapshot FROM public.order_items oi WHERE oi.id = p_row.order_item_id),
      (SELECT p.name FROM public.products p WHERE p.id = p_row.product_id)
    ),
    'goods_issue_number', (
      SELECT g.issue_number FROM public.seller_goods_issues g WHERE g.id = p_row.goods_issue_id
    ),
    'actor_name', (SELECT pr.display_name FROM public.profiles pr WHERE pr.id = p_row.actor_id)
  );
$$;

CREATE OR REPLACE FUNCTION public.admin_finance_inbound_charges(p_from date, p_to date)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_from date;
  v_to date;
  v_lots integer := 0;
  v_cargo numeric(14,2) := 0;
  v_duty numeric(14,2) := 0;
  v_other numeric(14,2) := 0;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_uid := public.finance_require_active_admin();
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Finance period is required';
  END IF;
  v_from := p_from;
  v_to := p_to;

  SELECT COUNT(*) INTO v_lots
  FROM public.purchase_lots l
  WHERE l.status = 'received'
    AND COALESCE(l.lot_date, (l.received_at AT TIME ZONE 'Asia/Almaty')::date) >= v_from
    AND COALESCE(l.lot_date, (l.received_at AT TIME ZONE 'Asia/Almaty')::date) <= v_to;

  SELECT
    COALESCE(SUM(c.amount) FILTER (WHERE c.kind IN ('international_freight', 'cargo')), 0),
    COALESCE(SUM(c.amount) FILTER (WHERE c.kind IN ('duty', 'irrecoverable_tax')), 0),
    COALESCE(SUM(c.amount) FILTER (WHERE c.kind = 'other_inbound'), 0)
  INTO v_cargo, v_duty, v_other
  FROM public.purchase_lot_charges c
  JOIN public.purchase_lots l ON l.id = c.lot_id
  WHERE l.status = 'received'
    AND COALESCE(l.lot_date, (l.received_at AT TIME ZONE 'Asia/Almaty')::date) >= v_from
    AND COALESCE(l.lot_date, (l.received_at AT TIME ZONE 'Asia/Almaty')::date) <= v_to;

  RETURN jsonb_build_object(
    'actor_id', v_uid,
    'from', v_from,
    'to', v_to,
    'has_lot_detail', v_lots > 0,
    'received_lot_count', v_lots,
    'cargo_in_cogs', round(v_cargo, 2),
    'duty_in_cogs', round(v_duty, 2),
    'other_in_cogs', round(v_other, 2),
    'included_in_landed_cost', true
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_product_cost_card(p_product_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_name text;
  v_catalog numeric(12,2);
  v_status text;
  v_qty numeric(12,3) := 0;
  v_inv numeric(14,2) := 0;
  v_wac numeric(14,6);
  v_source text;
  v_unit numeric(14,6);
  v_lot record;
  v_charge_total numeric(14,2) := 0;
  v_cargo numeric(14,2) := 0;
  v_duty numeric(14,2) := 0;
  v_other numeric(14,2) := 0;
  v_detail jsonb := NULL;
BEGIN
  PERFORM public.assert_active_auth_session();
  v_uid := public.finance_require_active_admin();
  IF p_product_id IS NULL THEN
    RAISE EXCEPTION 'Product is required';
  END IF;

  SELECT p.name, p.cost_price INTO v_name, v_catalog
  FROM public.products p WHERE p.id = p_product_id;
  IF v_name IS NULL THEN
    RAISE EXCEPTION 'Product not found';
  END IF;

  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  v_status := COALESCE(v_status, 'preparing');

  SELECT COALESCE(SUM(i.qty_on_hand), 0) INTO v_qty
  FROM public.inventory i WHERE i.product_id = p_product_id;
  SELECT pcl.inventory_value INTO v_inv
  FROM public.product_cost_ledger pcl WHERE pcl.product_id = p_product_id;

  IF v_status = 'active' AND COALESCE(v_qty, 0) > 0 AND COALESCE(v_inv, 0) >= 0 THEN
    v_wac := round(v_inv / v_qty, 6);
  END IF;

  IF v_status = 'active' AND v_wac IS NOT NULL THEN
    v_source := 'wac';
    v_unit := v_wac;
  ELSIF v_catalog IS NOT NULL THEN
    v_source := 'catalog';
    v_unit := v_catalog;
  ELSE
    v_source := 'none';
    v_unit := NULL;
  END IF;

  SELECT i.qty, i.factory_amount, i.allocated_charges, i.landed_total, i.landed_unit,
         l.id AS lot_id, l.lot_number, l.lot_date, l.status
    INTO v_lot
  FROM public.purchase_lot_items i
  JOIN public.purchase_lots l ON l.id = i.lot_id
  WHERE i.product_id = p_product_id AND l.status = 'received'
  ORDER BY l.lot_date DESC NULLS LAST, l.received_at DESC NULLS LAST, l.created_at DESC
  LIMIT 1;

  IF FOUND THEN
    SELECT
      COALESCE(SUM(c.amount), 0),
      COALESCE(SUM(c.amount) FILTER (WHERE c.kind IN ('international_freight', 'cargo')), 0),
      COALESCE(SUM(c.amount) FILTER (WHERE c.kind IN ('duty', 'irrecoverable_tax')), 0),
      COALESCE(SUM(c.amount) FILTER (WHERE c.kind = 'other_inbound'), 0)
    INTO v_charge_total, v_cargo, v_duty, v_other
    FROM public.purchase_lot_charges c
    WHERE c.lot_id = v_lot.lot_id;

    IF v_charge_total > 0 AND v_lot.allocated_charges > 0 THEN
      v_cargo := round(v_lot.allocated_charges * v_cargo / v_charge_total, 2);
      v_duty := round(v_lot.allocated_charges * v_duty / v_charge_total, 2);
      v_other := round(v_lot.allocated_charges - v_cargo - v_duty, 2);
    ELSE
      v_cargo := 0;
      v_duty := 0;
      v_other := COALESCE(v_lot.allocated_charges, 0);
    END IF;

    v_detail := jsonb_build_object(
      'lot_id', v_lot.lot_id,
      'lot_number', v_lot.lot_number,
      'lot_date', v_lot.lot_date,
      'qty', v_lot.qty,
      'factory_amount', v_lot.factory_amount,
      'cargo_amount', v_cargo,
      'duty_amount', v_duty,
      'other_amount', v_other,
      'allocated_charges', v_lot.allocated_charges,
      'landed_total', v_lot.landed_total,
      'landed_unit', v_lot.landed_unit,
      'charges_included_in_landed', true
    );
    IF v_source = 'none' THEN
      v_source := 'purchase_lot';
      v_unit := v_lot.landed_unit;
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'actor_id', v_uid,
    'product_id', p_product_id,
    'product_name', v_name,
    'wac_status', v_status,
    'source', v_source,
    'unit_total', v_unit,
    'catalog_unit', v_catalog,
    'has_breakdown', v_detail IS NOT NULL,
    'last_lot', v_detail
  );
END;
$$;

REVOKE ALL ON FUNCTION public.seller_ledger_to_json(public.seller_ledger) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.seller_ledger_to_json(public.seller_ledger) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_finance_inbound_charges(date, date) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_finance_inbound_charges(date, date) TO authenticated;

REVOKE ALL ON FUNCTION public.admin_product_cost_card(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_product_cost_card(uuid) TO authenticated;

COMMIT;
