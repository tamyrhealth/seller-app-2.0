-- FINAL-07.5: SETUP qty without WAC ledger; WAC opening owns cost;
-- SETUP seller opening_balance is not unclassified P&L; live commission snapshot.
-- Does not activate WAC. Does not rewrite confirm_order. Not for Production until allowed.

BEGIN;

CREATE OR REPLACE FUNCTION public.seller_ledger_is_setup_opening_comment(p_comment text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT lower(btrim(COALESCE(p_comment, ''))) = 'opening_balance';
$$;

REVOKE ALL ON FUNCTION public.seller_ledger_is_setup_opening_comment(text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_ledger_is_setup_opening_comment(text) TO postgres;

CREATE OR REPLACE FUNCTION public.seller_ledger_is_setup_opening_row(p_comment text, p_operation_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  -- Provenance is applied SETUP draft operation_id, not free-text comment.
  -- Comment opening_balance alone must not hide a live adjustment.
  -- Applied opening_seller_drafts rows are kept after admin_activate_operations.
  SELECT p_operation_id IS NOT NULL
     AND EXISTS (
       SELECT 1
       FROM public.opening_seller_drafts d
       WHERE d.applied_operation_id = p_operation_id
     );
$$;

REVOKE ALL ON FUNCTION public.seller_ledger_is_setup_opening_row(text, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.seller_ledger_is_setup_opening_row(text, uuid) TO postgres;

-- SETUP writes physical qty only. Cost ledger is WAC opening.
CREATE OR REPLACE FUNCTION public.admin_opening_stock_upsert(
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_unit_cost numeric
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_mode text;
  v_qty numeric;
  v_cost numeric;
  v_old numeric;
  v_reserved numeric;
BEGIN
  v_uid := public.require_setup_admin();
  SELECT operations_mode INTO v_mode FROM public.accounting_settings WHERE id = true;
  IF v_mode IS DISTINCT FROM 'setup' THEN
    RAISE EXCEPTION 'Opening stock only in SETUP';
  END IF;
  v_qty := round(COALESCE(p_qty, -1), 3);
  IF v_qty < 0 THEN
    RAISE EXCEPTION 'Quantity cannot be negative';
  END IF;
  IF v_qty > 0 AND p_unit_cost IS NULL THEN
    RAISE EXCEPTION 'Unit cost is required when quantity is greater than zero';
  END IF;
  IF p_unit_cost IS NOT NULL AND p_unit_cost < 0 THEN
    RAISE EXCEPTION 'Unit cost cannot be negative';
  END IF;
  v_cost := CASE WHEN v_qty = 0 THEN NULL ELSE round(p_unit_cost, 6) END;

  INSERT INTO public.opening_stock_drafts (city_id, product_id, qty, unit_cost, updated_at, updated_by)
  VALUES (p_city_id, p_product_id, v_qty, v_cost, now(), v_uid)
  ON CONFLICT (city_id, product_id) DO UPDATE
    SET qty = EXCLUDED.qty,
        unit_cost = EXCLUDED.unit_cost,
        updated_at = now(),
        updated_by = v_uid;

  PERFORM set_config('app.opening_apply', '1', true);
  PERFORM public.wac_enter_stock_op('adjust', ARRAY[p_product_id]);
  PERFORM public.inventory_lock_sku(p_city_id, p_product_id);
  SELECT qty_on_hand, qty_reserved INTO v_old, v_reserved
  FROM public.inventory
  WHERE city_id = p_city_id AND product_id = p_product_id
  FOR UPDATE;
  IF v_qty < COALESCE(v_reserved, 0) THEN
    RAISE EXCEPTION 'Cannot set qty below reserved';
  END IF;
  UPDATE public.inventory
     SET qty_on_hand = v_qty,
         updated_at = now()
   WHERE city_id = p_city_id AND product_id = p_product_id;

  IF round(COALESCE(v_old, 0), 3) IS DISTINCT FROM v_qty THEN
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note)
    VALUES (p_city_id, p_product_id, 'adjust', v_qty - COALESCE(v_old, 0), v_uid, 'opening_balance');
  END IF;

  RETURN jsonb_build_object(
    'city_id', p_city_id,
    'product_id', p_product_id,
    'qty', v_qty,
    'unit_cost', v_cost,
    'qty_reserved', COALESCE(v_reserved, 0),
    'available', v_qty - COALESCE(v_reserved, 0)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_opening_stock_upsert(uuid, uuid, numeric, numeric) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_opening_stock_upsert(uuid, uuid, numeric, numeric) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_wac_opening_apply(p_fingerprint text, p_overrides jsonb DEFAULT '[]'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_admin uuid;
  v_preview jsonb;
  v_fp text;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_unit numeric;
  v_value numeric;
  v_op uuid := '521eb300-0000-4000-8000-00000000b3b3'::uuid;
  v_applied int := 0;
  v_skipped int := 0;
  v_ids uuid[] := ARRAY[]::uuid[];
  v_on_before numeric;
  v_on_after numeric;
  v_ledger numeric;
  v_note text;
BEGIN
  v_admin := public.wac_require_active_admin();
  IF COALESCE(p_fingerprint, '') = '' THEN
    RAISE EXCEPTION 'preview fingerprint required';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('wac:opening'));

  v_preview := public.wac_opening_preview_build(p_overrides);
  FOR v_item IN SELECT value FROM jsonb_array_elements(COALESCE(v_preview->'items', '[]'::jsonb))
  LOOP
    v_ids := v_ids || (v_item->>'product_id')::uuid;
  END LOOP;
  PERFORM public.wac_lock_products(v_ids);

  v_preview := public.wac_opening_preview_build(p_overrides);
  v_fp := v_preview->>'stock_fingerprint';
  IF v_fp IS DISTINCT FROM p_fingerprint THEN
    RAISE EXCEPTION 'WAC stock changed since preview';
  END IF;
  IF (v_preview->>'status') IS DISTINCT FROM 'preparing' THEN
    RAISE EXCEPTION 'WAC system cannot be activated in this stage';
  END IF;
  IF (v_preview->>'can_apply')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'WAC opening requires unit cost for positive qty';
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(COALESCE(v_preview->'items', '[]'::jsonb))
  LOOP
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := (v_item->>'qty_wac')::numeric;
    v_on_before := public.wac_qty_on_hand(v_pid);
    IF v_qty IS NULL OR v_qty <= 0 THEN
      CONTINUE;
    END IF;
    v_unit := (v_item->>'unit_cost')::numeric;
    v_value := (v_item->>'inventory_value')::numeric;
    v_note := CASE WHEN v_item->>'source' = 'manual' THEN 'opening manual estimate' ELSE 'opening catalog cost_price' END;
    IF EXISTS (
      SELECT 1 FROM public.product_cost_events e
      WHERE e.operation_id = v_op AND e.event_type = 'opening' AND e.product_id = v_pid
    ) THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;

    SELECT l.inventory_value INTO v_ledger
    FROM public.product_cost_ledger l WHERE l.product_id = v_pid;

    IF v_ledger IS NOT NULL THEN
      IF v_ledger IS DISTINCT FROM v_value THEN
        RAISE EXCEPTION 'WAC ledger already has value for product';
      END IF;
      UPDATE public.product_cost_events
         SET operation_id = v_op, note = v_note
       WHERE product_id = v_pid
         AND event_type = 'opening'
         AND operation_id IS DISTINCT FROM v_op
         AND COALESCE(note, '') = 'opening_balance';
      IF NOT FOUND THEN
        INSERT INTO public.product_cost_events (
          product_id, event_type, qty, unit_cost, value_delta, operation_id, actor_id, note
        ) VALUES (
          v_pid, 'opening', v_qty, v_unit, 0, v_op, v_admin, 'opening adopted matching ledger'
        );
      END IF;
      v_on_after := public.wac_qty_on_hand(v_pid);
      IF v_on_after IS DISTINCT FROM v_on_before THEN
        RAISE EXCEPTION 'WAC opening must not change inventory qty';
      END IF;
      v_applied := v_applied + 1;
      CONTINUE;
    END IF;

    INSERT INTO public.product_cost_ledger (product_id, inventory_value, updated_at)
    VALUES (v_pid, v_value, now());
    INSERT INTO public.product_cost_events (
      product_id, event_type, qty, unit_cost, value_delta, operation_id, actor_id, note
    ) VALUES (
      v_pid, 'opening', v_qty, v_unit, v_value, v_op, v_admin, v_note
    );
    v_on_after := public.wac_qty_on_hand(v_pid);
    IF v_on_after IS DISTINCT FROM v_on_before THEN
      RAISE EXCEPTION 'WAC opening must not change inventory qty';
    END IF;
    v_applied := v_applied + 1;
  END LOOP;

  UPDATE public.wac_system_state
  SET
    opening_operation_id = COALESCE(opening_operation_id, v_op),
    opening_applied_at = COALESCE(opening_applied_at, now()),
    opening_fingerprint = v_fp,
    updated_at = now(),
    updated_by = v_admin
  WHERE id = true
    AND status = 'preparing';

  RETURN jsonb_build_object(
    'status', 'preparing',
    'active', false,
    'applied', v_applied,
    'skipped_idempotent', v_skipped,
    'stock_fingerprint', v_fp,
    'opening_operation_id', v_op,
    'cost_price_is_not_wac', true
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_wac_opening_apply(text, jsonb) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_opening_apply(text, jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.seller_commission_accrue_item_internal(
  p_order_id uuid,
  p_order_item_id uuid,
  p_seller_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_at timestamptz,
  p_actor_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_row public.seller_ledger%ROWTYPE;
  v_op uuid;
BEGIN
  IF p_order_id IS NULL OR p_order_item_id IS NULL OR p_seller_id IS NULL OR p_product_id IS NULL THEN
    RAISE EXCEPTION 'Invalid seller commission accrual payload';
  END IF;
  PERFORM pg_advisory_xact_lock(51730401, hashtext(p_order_id::text));
  v_op := public.seller_commission_operation_id('accrual', p_order_item_id);
  SELECT * INTO v_row
  FROM public.seller_ledger
  WHERE operation_id = v_op
     OR (order_item_id = p_order_item_id AND entry_type = 'accrual')
  LIMIT 1;
  IF v_row.id IS NULL THEN
    BEGIN
      v_row := public.seller_ledger_post_accrual_internal(
        v_op,
        p_seller_id,
        p_order_id,
        p_order_item_id,
        p_product_id,
        p_qty,
        COALESCE(p_at, now()),
        p_actor_id
      );
    EXCEPTION
      WHEN unique_violation THEN
        SELECT * INTO v_row
        FROM public.seller_ledger
        WHERE operation_id = v_op
           OR (order_item_id = p_order_item_id AND entry_type = 'accrual')
        LIMIT 1;
    END;
  END IF;
  IF v_row.id IS NOT NULL AND NOT COALESCE(v_row.missing_rate, true) THEN
    UPDATE public.order_items
       SET historical_commission_snapshot = v_row.amount
     WHERE id = p_order_item_id
       AND historical_commission_snapshot IS NULL;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.seller_commission_accrue_item_internal(uuid, uuid, uuid, uuid, numeric, timestamptz, uuid)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.seller_commission_order_items_ai()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_order record;
BEGIN
  IF COALESCE(NEW.is_gift, false) THEN
    RETURN NEW;
  END IF;
  IF NEW.qty IS NULL OR NEW.qty <= 0 THEN
    RETURN NEW;
  END IF;

  SELECT o.id, o.seller_id, o.status,
         COALESCE(o.is_preorder, false) AS is_preorder,
         o.preorder_status,
         COALESCE(o.is_historical, false) AS is_historical,
         COALESCE(o.sold_at, o.created_at, now()) AS sold_at
    INTO v_order
  FROM public.orders o
  WHERE o.id = NEW.order_id;
  IF v_order.id IS NULL THEN
    RETURN NEW;
  END IF;
  IF v_order.is_historical THEN
    RETURN NEW;
  END IF;
  IF v_order.status IN ('canceled', 'cancelled') THEN
    RETURN NEW;
  END IF;

  BEGIN
    PERFORM public.seller_commission_accrue_item_internal(
      NEW.order_id,
      NEW.id,
      v_order.seller_id,
      NEW.product_id,
      NEW.qty,
      v_order.sold_at,
      COALESCE(auth.uid(), v_order.seller_id)
    );
  EXCEPTION
    WHEN unique_violation THEN
      NULL;
  END;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.seller_commission_order_items_ai() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_seller_accrual_retry_item(p_order_item_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_item record;
  v_existing public.seller_ledger%ROWTYPE;
  v_at timestamptz;
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  IF p_order_item_id IS NULL THEN
    RAISE EXCEPTION 'Order item is required';
  END IF;

  SELECT oi.id, oi.order_id, oi.product_id, oi.qty, COALESCE(oi.is_gift, false) AS is_gift,
         o.seller_id, o.status, COALESCE(o.is_preorder, false) AS is_preorder,
         o.preorder_status, o.created_at, o.sold_at, o.fulfilled_at
    INTO v_item
  FROM public.order_items oi
  JOIN public.orders o ON o.id = oi.order_id
  WHERE oi.id = p_order_item_id;
  IF v_item.id IS NULL THEN
    RAISE EXCEPTION 'Order item not found';
  END IF;
  IF v_item.is_gift THEN
    RAISE EXCEPTION 'Gift items are not accrued';
  END IF;
  IF v_item.status IN ('canceled', 'cancelled') THEN
    RAISE EXCEPTION 'Canceled orders are not accrued';
  END IF;

  SELECT * INTO v_existing
  FROM public.seller_ledger
  WHERE order_item_id = p_order_item_id
    AND entry_type = 'accrual';
  IF FOUND THEN
    IF v_existing.missing_rate THEN
      RAISE EXCEPTION 'Historical missing_rate snapshot is immutable';
    END IF;
    UPDATE public.order_items
       SET historical_commission_snapshot = v_existing.amount
     WHERE id = p_order_item_id
       AND historical_commission_snapshot IS NULL;
    RETURN public.seller_ledger_to_json(v_existing);
  END IF;

  v_at := COALESCE(v_item.sold_at, v_item.created_at, now());
  PERFORM public.seller_commission_accrue_item_internal(
    v_item.order_id,
    v_item.id,
    v_item.seller_id,
    v_item.product_id,
    v_item.qty,
    v_at,
    v_uid
  );
  SELECT * INTO v_existing
  FROM public.seller_ledger
  WHERE order_item_id = p_order_item_id
    AND entry_type = 'accrual';
  RETURN public.seller_ledger_to_json(v_existing);
END;
$$;

REVOKE ALL ON FUNCTION public.admin_seller_accrual_retry_item(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_seller_accrual_retry_item(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_finance_seller_pnl(p_from date, p_to date)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_from timestamptz;
  v_to_excl timestamptz;
  v_accrued numeric(12,2) := 0;
  v_reversed_signed numeric(12,2) := 0;
  v_missing_rate_count integer := 0;
  v_unpaid_debt numeric(12,2) := 0;
  v_adj_signed numeric(12,2) := 0;
  v_adj_positive numeric(12,2) := 0;
  v_adj_negative numeric(12,2) := 0;
  v_adj_count integer := 0;
  v_cash_payout numeric(12,2) := 0;
  v_cash_advance numeric(12,2) := 0;
  v_ledger_goods numeric(12,2) := 0;
  v_balance_end numeric(12,2) := 0;
  v_goods_credit numeric(12,2) := 0;
  v_goods_cogs numeric(12,2) := 0;
  v_goods_issue_count integer := 0;
  v_goods_return_count integer := 0;
  v_goods_unknown integer := 0;
  v_goods_zero_cost_lines integer := 0;
  v_settlement_credit numeric(12,2) := 0;
  v_advance_credit numeric(12,2) := 0;
  v_payout_manual numeric(12,2) := 0;
  v_payout_manual_count integer := 0;
  v_payout_legacy numeric(12,2) := 0;
  v_payout_legacy_count integer := 0;
  v_payout_dup numeric(12,2) := 0;
  v_payout_dup_count integer := 0;
  v_payout_unclass numeric(12,2) := 0;
  v_payout_unclass_count integer := 0;
  v_cutover date;
  v_ledger_delta numeric(12,2) := 0;
  v_goods_consistent boolean := true;
  v_reversed_abs numeric(12,2) := 0;
  v_commission_net numeric(12,2) := 0;
  v_by_city jsonb := '[]'::jsonb;
  v_open_signed numeric(12,2) := 0;
  v_open_count integer := 0;
BEGIN
  v_uid := public.finance_require_active_admin();
  IF p_from IS NULL OR p_to IS NULL THEN
    RAISE EXCEPTION 'Finance period is required';
  END IF;
  IF p_from > p_to THEN
    RAISE EXCEPTION 'Finance period is invalid';
  END IF;

  v_from := p_from::timestamp AT TIME ZONE 'Asia/Almaty';
  v_to_excl := (p_to + 1)::timestamp AT TIME ZONE 'Asia/Almaty';

  SELECT
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'accrual' AND NOT COALESCE(l.missing_rate, false)), 0)::numeric(12,2),
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'reversal'), 0)::numeric(12,2),
    COALESCE(COUNT(*) FILTER (WHERE l.entry_type = 'accrual' AND l.missing_rate), 0)::integer,
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'adjustment' AND NOT public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id)), 0)::numeric(12,2),
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'adjustment' AND NOT public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id) AND l.amount > 0), 0)::numeric(12,2),
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'adjustment' AND NOT public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id) AND l.amount < 0), 0)::numeric(12,2),
    COALESCE(COUNT(*) FILTER (WHERE l.entry_type = 'adjustment' AND NOT public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id)), 0)::integer,
    COALESCE(-SUM(l.amount) FILTER (WHERE l.entry_type = 'cash_payout'), 0)::numeric(12,2),
    COALESCE(-SUM(l.amount) FILTER (WHERE l.entry_type = 'cash_advance'), 0)::numeric(12,2),
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type IN ('goods_issue', 'goods_reversal')), 0)::numeric(12,2)
    INTO
      v_accrued,
      v_reversed_signed,
      v_missing_rate_count,
      v_adj_signed,
      v_adj_positive,
      v_adj_negative,
      v_adj_count,
      v_cash_payout,
      v_cash_advance,
      v_ledger_goods
  FROM public.seller_ledger l
  WHERE public.seller_ledger_recognized_at(l) >= v_from
    AND public.seller_ledger_recognized_at(l) < v_to_excl;

  SELECT
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'adjustment' AND public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id)), 0)::numeric(12,2),
    COALESCE(COUNT(*) FILTER (WHERE l.entry_type = 'adjustment' AND public.seller_ledger_is_setup_opening_row(l.comment, l.operation_id)), 0)::integer
    INTO v_open_signed, v_open_count
  FROM public.seller_ledger l
  WHERE public.seller_ledger_recognized_at(l) >= v_from
    AND public.seller_ledger_recognized_at(l) < v_to_excl;

  SELECT COALESCE(jsonb_agg(c.row ORDER BY c.city_id NULLS LAST), '[]'::jsonb)
    INTO v_by_city
  FROM (
    SELECT
      o.city_id,
      jsonb_build_object(
        'city_id', o.city_id,
        'accrued', COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'accrual' AND NOT COALESCE(l.missing_rate, false)), 0)::numeric(12,2),
        'reversed', COALESCE(-SUM(l.amount) FILTER (WHERE l.entry_type = 'reversal'), 0)::numeric(12,2),
        'missing_rate_count', COALESCE(COUNT(*) FILTER (WHERE l.entry_type = 'accrual' AND l.missing_rate), 0)::integer
      ) AS row
    FROM public.seller_ledger l
    JOIN public.orders o ON o.id = l.order_id
    WHERE public.seller_ledger_recognized_at(l) >= v_from
      AND public.seller_ledger_recognized_at(l) < v_to_excl
      AND l.entry_type IN ('accrual', 'reversal')
    GROUP BY o.city_id
  ) c;

  SELECT COALESCE(SUM(l.amount), 0)::numeric(12,2)
    INTO v_balance_end
  FROM public.seller_ledger l
  WHERE public.seller_ledger_recognized_at(l) < v_to_excl;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns c
    WHERE c.table_schema = 'public' AND c.table_name = 'orders' AND c.column_name = 'is_debt'
  ) AND EXISTS (
    SELECT 1 FROM information_schema.columns c
    WHERE c.table_schema = 'public' AND c.table_name = 'orders' AND c.column_name = 'debt_status'
  ) THEN
    SELECT COALESCE(SUM(l.amount), 0)::numeric(12,2)
      INTO v_unpaid_debt
    FROM public.seller_ledger l
    JOIN public.orders o ON o.id = l.order_id
    WHERE l.entry_type = 'accrual'
      AND public.seller_ledger_recognized_at(l) >= v_from
      AND public.seller_ledger_recognized_at(l) < v_to_excl
      AND COALESCE(o.is_debt, false)
      AND COALESCE(o.debt_status, '') IS DISTINCT FROM 'paid';
  ELSIF EXISTS (
    SELECT 1 FROM information_schema.columns c
    WHERE c.table_schema = 'public' AND c.table_name = 'orders' AND c.column_name = 'is_debt'
  ) THEN
    SELECT COALESCE(SUM(l.amount), 0)::numeric(12,2)
      INTO v_unpaid_debt
    FROM public.seller_ledger l
    JOIN public.orders o ON o.id = l.order_id
    WHERE l.entry_type = 'accrual'
      AND public.seller_ledger_recognized_at(l) >= v_from
      AND public.seller_ledger_recognized_at(l) < v_to_excl
      AND COALESCE(o.is_debt, false);
  END IF;

  SELECT
    COALESCE(SUM(
      CASE WHEN g.reversal_of IS NULL THEN g.credit_amount ELSE -g.credit_amount END
    ), 0)::numeric(12,2),
    COALESCE(SUM(
      CASE
        WHEN g.reversal_of IS NULL THEN COALESCE(x.cogs_known, 0)
        ELSE -COALESCE(x.cogs_known, 0)
      END
    ), 0)::numeric(12,2),
    COALESCE(COUNT(*) FILTER (WHERE g.reversal_of IS NULL), 0)::integer,
    COALESCE(COUNT(*) FILTER (WHERE g.reversal_of IS NOT NULL), 0)::integer,
    COALESCE(SUM(x.unknown_lines), 0)::integer,
    COALESCE(SUM(x.zero_cost_lines), 0)::integer,
    COALESCE(SUM(
      CASE
        WHEN g.reversal_of IS NULL AND COALESCE(g.issue_kind, 'settlement') IS DISTINCT FROM 'advance'
          THEN g.credit_amount
        WHEN g.reversal_of IS NOT NULL AND COALESCE(g.issue_kind, 'settlement') IS DISTINCT FROM 'advance'
          THEN -g.credit_amount
        ELSE 0
      END
    ), 0)::numeric(12,2),
    COALESCE(SUM(
      CASE
        WHEN g.reversal_of IS NULL AND g.issue_kind = 'advance' THEN g.credit_amount
        WHEN g.reversal_of IS NOT NULL AND g.issue_kind = 'advance' THEN -g.credit_amount
        ELSE 0
      END
    ), 0)::numeric(12,2)
    INTO
      v_goods_credit,
      v_goods_cogs,
      v_goods_issue_count,
      v_goods_return_count,
      v_goods_unknown,
      v_goods_zero_cost_lines,
      v_settlement_credit,
      v_advance_credit
  FROM public.seller_goods_issues g
  LEFT JOIN LATERAL (
    SELECT
      COALESCE(SUM(round(i.qty * i.cost_price_snapshot, 2)) FILTER (WHERE i.cost_price_snapshot IS NOT NULL), 0)::numeric(12,2)
        AS cogs_known,
      COUNT(*) FILTER (WHERE i.cost_price_snapshot IS NULL)::integer AS unknown_lines,
      COUNT(*) FILTER (WHERE i.cost_price_snapshot IS NOT NULL AND i.cost_price_snapshot = 0)::integer AS zero_cost_lines
    FROM public.seller_goods_issue_items i
    WHERE i.issue_id = g.id
  ) x ON true
  WHERE g.created_at >= v_from
    AND g.created_at < v_to_excl;

  v_ledger_delta := round((v_goods_credit + v_ledger_goods)::numeric, 2);
  v_goods_consistent := abs(v_ledger_delta) < 0.005;

  SELECT (MIN(l.accrued_at) AT TIME ZONE 'Asia/Almaty')::date
    INTO v_cutover
  FROM public.seller_ledger l;

  IF to_regclass('public.finance_expenses') IS NOT NULL THEN
    SELECT
      COALESCE(SUM(x.amount), 0)::numeric(12,2),
      COALESCE(COUNT(*), 0)::integer,
      COALESCE(SUM(x.amount) FILTER (WHERE x.class = 'legacy_opex'), 0)::numeric(12,2),
      COALESCE(COUNT(*) FILTER (WHERE x.class = 'legacy_opex'), 0)::integer,
      COALESCE(SUM(x.amount) FILTER (WHERE x.class = 'settlement_duplicate'), 0)::numeric(12,2),
      COALESCE(COUNT(*) FILTER (WHERE x.class = 'settlement_duplicate'), 0)::integer,
      COALESCE(SUM(x.amount) FILTER (WHERE x.class = 'unclassified'), 0)::numeric(12,2),
      COALESCE(COUNT(*) FILTER (WHERE x.class = 'unclassified'), 0)::integer
      INTO
        v_payout_manual,
        v_payout_manual_count,
        v_payout_legacy,
        v_payout_legacy_count,
        v_payout_dup,
        v_payout_dup_count,
        v_payout_unclass,
        v_payout_unclass_count
    FROM (
      SELECT e.amount::numeric(12,2) AS amount,
             CASE
               WHEN e.operation_id IS NOT NULL AND EXISTS (
                 SELECT 1 FROM public.seller_ledger l
                 WHERE l.operation_id = e.operation_id
                   AND l.entry_type IN ('cash_payout', 'cash_advance')
               ) THEN 'settlement_duplicate'
               WHEN e.comment IS NOT NULL AND e.comment ILIKE '%[ledger-settlement]%' THEN 'settlement_duplicate'
               WHEN v_cutover IS NULL OR e.expense_date < v_cutover THEN 'legacy_opex'
               ELSE 'unclassified'
             END AS class
      FROM public.finance_expenses e
      WHERE e.category = 'seller_payout'
        AND e.expense_date >= p_from
        AND e.expense_date <= p_to
        AND e.deleted_at IS NULL
    ) x;
  END IF;

  v_reversed_abs := round((-v_reversed_signed)::numeric, 2);
  v_commission_net := round((v_accrued - v_reversed_abs)::numeric, 2);

  RETURN jsonb_build_object(
    'actor_id', v_uid,
    'period', jsonb_build_object(
      'from', to_jsonb(p_from),
      'to', to_jsonb(p_to),
      'timezone', 'Asia/Almaty',
      'from_ts', to_jsonb(v_from),
      'to_exclusive_ts', to_jsonb(v_to_excl)
    ),
    'commissions', jsonb_build_object(
      'accrued', v_accrued,
      'reversed', v_reversed_abs,
      'reversed_signed', v_reversed_signed,
      'net_expense', v_commission_net,
      'missing_rate_count', v_missing_rate_count,
      'unpaid_debt_accrued', v_unpaid_debt,
      'by_city', v_by_city
    ),
    'adjustments', jsonb_build_object(
      'signed', v_adj_signed,
      'positive', v_adj_positive,
      'negative', v_adj_negative,
      'count', v_adj_count,
      'classified', false,
      'include_in_commission_expense', false,
      'opening_setup_signed', v_open_signed,
      'opening_setup_count', v_open_count
    ),
    'goods', jsonb_build_object(
      'credit', v_goods_credit,
      'cogs', v_goods_cogs,
      'cogs_complete', v_goods_unknown = 0,
      'unknown_cost_line_count', v_goods_unknown,
      'zero_cost_line_count', v_goods_zero_cost_lines,
      'issue_count', v_goods_issue_count,
      'return_count', v_goods_return_count,
      'settlement_credit', v_settlement_credit,
      'advance_credit', v_advance_credit,
      'credit_is_revenue', false,
      'ledger_goods_signed', v_ledger_goods,
      'ledger_delta', v_ledger_delta,
      'ledger_consistent', v_goods_consistent
    ),
    'cash', jsonb_build_object(
      'payout', v_cash_payout,
      'advance', v_cash_advance,
      'include_in_pnl', false
    ),
    'liability', jsonb_build_object(
      'balance_end', v_balance_end
    ),
    'manual_seller_payout', jsonb_build_object(
      'amount', v_payout_manual,
      'count', v_payout_manual_count,
      'legacy_opex_amount', v_payout_legacy,
      'legacy_opex_count', v_payout_legacy_count,
      'settlement_duplicate_amount', v_payout_dup,
      'settlement_duplicate_count', v_payout_dup_count,
      'unclassified_amount', v_payout_unclass,
      'unclassified_count', v_payout_unclass_count,
      'cutover_date', to_jsonb(v_cutover)
    ),
    'pnl', jsonb_build_object(
      'commission_accrued', v_accrued,
      'commission_reversed', v_reversed_abs,
      'goods_cogs', v_goods_cogs,
      'goods_credit', v_goods_credit,
      'seller_compensation_net', round((v_commission_net + v_goods_cogs - v_goods_credit)::numeric, 2),
      'adjustments_excluded_signed', v_adj_signed,
      'cash_excluded', true,
      'goods_credit_is_not_revenue', true
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_finance_seller_pnl(date, date) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_finance_seller_pnl(date, date) TO authenticated;

COMMIT;
