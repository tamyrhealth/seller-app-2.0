-- 5.23B historical tariffs, cash-in ledger, cost preview, live payment posting.
-- Additive. Does not rewrite confirm_order body. Does not activate WAC.
-- Do not apply to Production without a separate decision.

BEGIN;

CREATE OR REPLACE FUNCTION public.admin_seller_tariff_rate_insert_closed(
  p_plan_id uuid,
  p_product_id uuid,
  p_amount_kzt numeric,
  p_effective_from timestamptz,
  p_effective_to timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_amount numeric(12,2);
  v_row public.seller_tariff_rates%ROWTYPE;
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  IF p_plan_id IS NULL OR p_product_id IS NULL OR p_effective_from IS NULL OR p_effective_to IS NULL THEN
    RAISE EXCEPTION 'Invalid closed tariff period';
  END IF;
  IF p_effective_to <= p_effective_from THEN
    RAISE EXCEPTION 'Tariff period end must be after start';
  END IF;
  v_amount := round(p_amount_kzt, 2);
  IF v_amount IS NULL OR v_amount < 0 THEN
    RAISE EXCEPTION 'Tariff rate must be >= 0';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.seller_tariff_plans p WHERE p.id = p_plan_id) THEN
    RAISE EXCEPTION 'Seller tariff plan not found';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.products p WHERE p.id = p_product_id) THEN
    RAISE EXCEPTION 'Product not found';
  END IF;
  INSERT INTO public.seller_tariff_rates (
    plan_id, product_id, amount_kzt, effective_from, effective_to
  ) VALUES (
    p_plan_id, p_product_id, v_amount, p_effective_from, p_effective_to
  )
  RETURNING * INTO v_row;
  RETURN jsonb_build_object(
    'id', v_row.id,
    'plan_id', v_row.plan_id,
    'product_id', v_row.product_id,
    'amount_kzt', v_row.amount_kzt,
    'effective_from', v_row.effective_from,
    'effective_to', v_row.effective_to,
    'actor_id', v_uid
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_seller_tariff_assign_insert_closed(
  p_seller_id uuid,
  p_plan_id uuid,
  p_effective_from timestamptz,
  p_effective_to timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_row public.seller_tariff_assignments%ROWTYPE;
  v_role text;
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  IF p_seller_id IS NULL OR p_plan_id IS NULL OR p_effective_from IS NULL OR p_effective_to IS NULL THEN
    RAISE EXCEPTION 'Invalid closed assignment period';
  END IF;
  IF p_effective_to <= p_effective_from THEN
    RAISE EXCEPTION 'Assignment period end must be after start';
  END IF;
  SELECT p.role INTO v_role FROM public.profiles p WHERE p.id = p_seller_id;
  IF v_role IS DISTINCT FROM 'seller' THEN
    RAISE EXCEPTION 'Tariff can be assigned only to a seller';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.seller_tariff_plans p WHERE p.id = p_plan_id AND p.is_active) THEN
    RAISE EXCEPTION 'Seller tariff plan not found';
  END IF;
  INSERT INTO public.seller_tariff_assignments (
    seller_id, plan_id, effective_from, effective_to
  ) VALUES (
    p_seller_id, p_plan_id, p_effective_from, p_effective_to
  )
  RETURNING * INTO v_row;
  RETURN jsonb_build_object(
    'id', v_row.id,
    'seller_id', v_row.seller_id,
    'plan_id', v_row.plan_id,
    'effective_from', v_row.effective_from,
    'effective_to', v_row.effective_to,
    'actor_id', v_uid
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.order_payments_post_live()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_paid numeric(12,2);
  v_remain numeric(12,2);
  v_at timestamptz;
BEGIN
  IF COALESCE(NEW.historical_import, false) THEN
    RETURN NEW;
  END IF;
  IF NEW.status IS DISTINCT FROM 'confirmed' THEN
    RETURN NEW;
  END IF;

  IF COALESCE(NEW.is_debt, false) OR NEW.payment_type = 'debt' THEN
    IF NEW.debt_status = 'paid' AND (TG_OP = 'INSERT' OR OLD.debt_status IS DISTINCT FROM 'paid') THEN
      SELECT COALESCE(sum(amount), 0) INTO v_paid FROM public.order_payments WHERE order_id = NEW.id;
      v_remain := round(COALESCE(NEW.total_sum, 0) - v_paid, 2);
      IF v_remain > 0 THEN
        INSERT INTO public.order_payments (order_id, paid_at, amount, method, operation_id, comment, actor_id)
        VALUES (
          NEW.id,
          COALESCE(NEW.debt_paid_at, now()),
          v_remain,
          COALESCE(NEW.debt_payment_method, NEW.payment_type, 'cash'),
          NEW.id,
          'live debt collection',
          auth.uid()
        )
        ON CONFLICT (operation_id) DO NOTHING;
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF COALESCE(NEW.is_preorder, false) AND NEW.preorder_status IS DISTINCT FROM 'fulfilled' THEN
    RETURN NEW;
  END IF;
  IF COALESCE(NEW.total_sum, 0) <= 0 THEN
    RETURN NEW;
  END IF;
  IF EXISTS (SELECT 1 FROM public.order_payments WHERE order_id = NEW.id) THEN
    RETURN NEW;
  END IF;
  v_at := CASE
    WHEN COALESCE(NEW.is_preorder, false) THEN COALESCE(NEW.fulfilled_at, now())
    ELSE COALESCE(NEW.created_at, now())
  END;
  INSERT INTO public.order_payments (order_id, paid_at, amount, method, operation_id, comment, actor_id)
  VALUES (
    NEW.id, v_at, round(NEW.total_sum, 2), NEW.payment_type, NEW.id, 'live confirm receipt', auth.uid()
  )
  ON CONFLICT (operation_id) DO NOTHING;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS order_payments_post_live_trg ON public.orders;
CREATE TRIGGER order_payments_post_live_trg
  AFTER INSERT OR UPDATE OF status, total_sum, is_debt, payment_type, debt_status, debt_paid_at,
    is_preorder, preorder_status, fulfilled_at
  ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public.order_payments_post_live();

CREATE OR REPLACE FUNCTION public.admin_historical_cost_preview(p_ops jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_op jsonb;
  v_kind text;
  v_pid uuid;
  v_qty numeric(12,3);
  v_unit numeric(14,6);
  v_amt numeric(14,2);
  v_state jsonb := '{}'::jsonb;
  v_row jsonb;
  v_have numeric;
  v_val numeric;
  v_out jsonb := '[]'::jsonb;
  v_err text;
  v_status text;
  v_snap numeric;
  v_sales jsonb := '{}'::jsonb;
  v_ok boolean := true;
  v_ending jsonb := '[]'::jsonb;
  v_key text;
BEGIN
  v_uid := public.historical_import_require_admin();
  IF p_ops IS NULL OR jsonb_typeof(p_ops) <> 'array' THEN
    RAISE EXCEPTION 'Cost preview requires an operations array';
  END IF;

  FOR v_op IN
    SELECT value FROM jsonb_array_elements(p_ops) ORDER BY (value->>'at')
  LOOP
    v_kind := v_op->>'kind';
    v_pid := COALESCE((v_op->>'product_id')::uuid, (v_op->>'inbound_product_id')::uuid);
    v_qty := round(COALESCE((v_op->>'qty')::numeric, 0), 3);
    v_unit := (v_op->>'unit_cost')::numeric;
    v_amt := round(COALESCE((v_op->>'amount')::numeric, 0), 2);
    v_err := NULL;
    v_status := 'ok';
    v_snap := NULL;
    v_row := COALESCE(v_state -> v_pid::text, jsonb_build_object('qty', 0, 'value', 0));
    v_have := COALESCE((v_row->>'qty')::numeric, 0);
    v_val := COALESCE((v_row->>'value')::numeric, 0);

    IF v_kind = 'opening' THEN
      IF v_pid IS NULL OR v_qty < 0 OR v_unit IS NULL OR v_unit < 0 THEN
        v_status := 'needs_clarification';
        v_err := 'Opening requires product, qty>=0 and unit_cost';
        v_ok := false;
      ELSIF v_have <> 0 OR v_val <> 0 THEN
        v_status := 'error';
        v_err := 'Opening already applied for product';
        v_ok := false;
      ELSE
        v_have := v_qty;
        v_val := round(v_qty * v_unit, 6);
      END IF;
    ELSIF v_kind = 'purchase' THEN
      IF v_pid IS NULL OR v_qty <= 0 OR v_unit IS NULL OR v_unit < 0 THEN
        v_status := 'needs_clarification';
        v_err := 'Purchase requires qty and unit_cost';
        v_ok := false;
      ELSE
        v_have := v_have + v_qty;
        v_val := v_val + round(v_qty * v_unit, 6);
      END IF;
    ELSIF v_kind = 'inbound' THEN
      IF v_pid IS NULL OR v_amt <= 0 THEN
        v_status := 'needs_clarification';
        v_err := 'Inbound cost requires product and amount';
        v_ok := false;
      ELSIF v_have <= 0 THEN
        v_status := 'needs_clarification';
        v_err := 'Inbound cost with zero qty cannot be allocated';
        v_ok := false;
      ELSE
        v_val := v_val + v_amt;
      END IF;
    ELSIF v_kind IN ('sale', 'return_out') THEN
      IF v_pid IS NULL OR v_qty <= 0 THEN
        v_status := 'error';
        v_err := 'Sale requires product and qty';
        v_ok := false;
      ELSIF v_have + 0.0005 < v_qty THEN
        v_status := 'error';
        v_err := 'Insufficient qty for historical cost';
        v_ok := false;
      ELSIF v_have <= 0 THEN
        v_status := 'needs_clarification';
        v_err := 'No stock to compute WAC';
        v_ok := false;
      ELSE
        v_snap := round(v_val / v_have, 6);
        v_have := v_have - v_qty;
        v_val := round(v_val - v_snap * v_qty, 6);
        IF v_have = 0 THEN
          v_val := 0;
        END IF;
        IF v_kind = 'sale' AND COALESCE(v_op->>'external_id', '') <> '' THEN
          v_sales := v_sales || jsonb_build_object(v_op->>'external_id', v_snap);
        END IF;
      END IF;
    ELSIF v_kind IN ('cancel', 'return') THEN
      v_snap := COALESCE((v_op->>'cost_price_snapshot')::numeric, (v_sales ->> (v_op->>'sale_external_id'))::numeric);
      IF v_pid IS NULL OR v_qty <= 0 OR v_snap IS NULL THEN
        v_status := 'needs_clarification';
        v_err := 'Cancel/return requires snapshot from the original sale';
        v_ok := false;
      ELSE
        v_have := v_have + v_qty;
        v_val := v_val + round(v_snap * v_qty, 6);
      END IF;
    ELSIF v_kind = 'transfer' THEN
      NULL;
    ELSE
      v_status := 'error';
      v_err := 'Unknown cost op kind';
      v_ok := false;
    END IF;

    IF v_pid IS NOT NULL AND v_kind <> 'transfer' AND v_status = 'ok' THEN
      v_state := v_state || jsonb_build_object(
        v_pid::text, jsonb_build_object('qty', v_have, 'value', v_val)
      );
    END IF;

    v_out := v_out || jsonb_build_array(v_op || jsonb_build_object(
      'status', v_status,
      'error', v_err,
      'cost_price_snapshot', v_snap,
      'qty_after', v_have,
      'value_after', v_val,
      'unit_after', CASE WHEN v_have > 0 THEN round(v_val / v_have, 6) ELSE NULL END
    ));
  END LOOP;

  FOR v_key IN SELECT jsonb_object_keys(v_state)
  LOOP
    v_row := v_state -> v_key;
    v_have := (v_row->>'qty')::numeric;
    v_val := (v_row->>'value')::numeric;
    v_ending := v_ending || jsonb_build_array(jsonb_build_object(
      'product_id', v_key,
      'qty', v_have,
      'value', v_val,
      'unit_cost', CASE WHEN v_have > 0 THEN round(v_val / v_have, 6) ELSE NULL END
    ));
  END LOOP;

  RETURN jsonb_build_object(
    'ok', v_ok,
    'actor_id', v_uid,
    'events', v_out,
    'ending', v_ending
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_seller_tariff_rate_insert_closed(uuid, uuid, numeric, timestamptz, timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_seller_tariff_assign_insert_closed(uuid, uuid, timestamptz, timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_historical_cost_preview(jsonb) TO authenticated;
REVOKE ALL ON FUNCTION public.order_payments_post_live() FROM PUBLIC, anon, authenticated;

COMMIT;
