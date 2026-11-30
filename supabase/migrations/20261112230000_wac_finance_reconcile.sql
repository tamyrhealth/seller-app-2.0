-- 5.21E-B9: finance period extras for report reconciliation.
-- Does not change stock mutation RPCs. Does not activate WAC. Does not run opening.

BEGIN;

CREATE OR REPLACE FUNCTION public.admin_wac_finance_period(p_from date, p_to date)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_status text;
  v_out jsonb;
  v_opening boolean;
  v_later integer;
BEGIN
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  PERFORM public.wac_require_active_admin();
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
    RAISE EXCEPTION 'Invalid finance period';
  END IF;
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  v_status := COALESCE(v_status, 'preparing');

  SELECT EXISTS (
    SELECT 1 FROM public.product_cost_events e WHERE e.event_type = 'opening'
  ) INTO v_opening;

  SELECT COUNT(DISTINCT t.product_id)::integer INTO v_later
  FROM public.product_cost_events t
  WHERE t.event_type = 'true_up'
    AND (t.created_at AT TIME ZONE 'Asia/Almaty')::date BETWEEN p_from AND p_to
    AND EXISTS (
      SELECT 1
      FROM public.product_cost_events p
      WHERE p.product_id = t.product_id
        AND p.event_type = 'purchase'
        AND (
          p.lot_id IS DISTINCT FROM t.lot_id
          OR p.created_at > COALESCE(
            (
              SELECT MIN(r.created_at)
              FROM public.product_cost_events r
              WHERE r.product_id = t.product_id
                AND r.event_type = 'purchase'
                AND r.lot_id IS NOT DISTINCT FROM t.lot_id
            ),
            t.created_at
          )
        )
    );

  SELECT jsonb_build_object(
    'status', v_status,
    'shortage_loss', COALESCE(SUM(CASE WHEN e.event_type = 'shortage' THEN GREATEST(-e.value_delta, 0) ELSE 0 END), 0),
    'shortage_qty', COALESCE(SUM(CASE WHEN e.event_type = 'shortage' THEN ABS(e.qty) ELSE 0 END), 0),
    'purchase_value', COALESCE(SUM(CASE WHEN e.event_type = 'purchase' THEN e.value_delta ELSE 0 END), 0),
    'sale_event_value', COALESCE(SUM(CASE WHEN e.event_type = 'sale' THEN e.value_delta ELSE 0 END), 0),
    'cancel_restore_value', COALESCE(SUM(CASE WHEN e.event_type = 'cancel_restore' THEN e.value_delta ELSE 0 END), 0),
    'goods_out_value', COALESCE(SUM(CASE WHEN e.event_type = 'goods_out' THEN e.value_delta ELSE 0 END), 0),
    'goods_in_value', COALESCE(SUM(CASE WHEN e.event_type = 'goods_in' THEN e.value_delta ELSE 0 END), 0),
    'adjust_increase', COALESCE(SUM(
      CASE WHEN e.event_type = 'adjust' AND e.value_delta > 0 THEN e.value_delta ELSE 0 END
    ), 0),
    'adjust_decrease', COALESCE(SUM(
      CASE WHEN e.event_type = 'adjust' AND e.value_delta < 0 THEN -e.value_delta ELSE 0 END
    ), 0),
    'adjust_pnl_loss', COALESCE(SUM(
      CASE
        WHEN e.event_type = 'adjust'
         AND e.value_delta < 0
         AND public.wac_resolve_pnl_class(e.pnl_class, e.note, e.value_delta) = 'pnl_loss'
        THEN -e.value_delta
        ELSE 0
      END
    ), 0),
    'true_up_inventory', COALESCE(SUM(CASE WHEN e.event_type = 'true_up' THEN e.value_delta ELSE 0 END), 0),
    'true_up_sold_cogs', COALESCE(SUM(CASE WHEN e.event_type = 'true_up' THEN COALESCE(e.sold_value_delta, 0) ELSE 0 END), 0),
    'opening_value', COALESCE(SUM(CASE WHEN e.event_type = 'opening' THEN e.value_delta ELSE 0 END), 0),
    'opening_applied', v_opening,
    'later_purchase_sku_count', COALESCE(v_later, 0)
  )
    INTO v_out
  FROM public.product_cost_events e
  WHERE (e.created_at AT TIME ZONE 'Asia/Almaty')::date BETWEEN p_from AND p_to;

  RETURN v_out;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_wac_finance_period(date, date) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_finance_period(date, date) TO authenticated;

COMMIT;
