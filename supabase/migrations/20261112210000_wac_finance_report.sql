-- 5.21E-B7: admin WAC period facts for finance P&L.
-- Does not activate WAC, does not run opening, does not change table GRANTs.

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
      CASE WHEN e.event_type IN ('adjust', 'true_up') AND e.value_delta > 0 THEN e.value_delta ELSE 0 END
    ), 0),
    'adjust_decrease', COALESCE(SUM(
      CASE WHEN e.event_type IN ('adjust', 'true_up') AND e.value_delta < 0 THEN -e.value_delta ELSE 0 END
    ), 0),
    'adjust_pnl_loss', COALESCE(SUM(
      CASE
        WHEN e.event_type IN ('adjust', 'true_up')
         AND e.value_delta < 0
         AND COALESCE(e.note, '') !~* '^\s*pnl:skip\b'
        THEN -e.value_delta
        ELSE 0
      END
    ), 0),
    'opening_value', COALESCE(SUM(CASE WHEN e.event_type = 'opening' THEN e.value_delta ELSE 0 END), 0)
  )
    INTO v_out
  FROM public.product_cost_events e
  WHERE (e.created_at AT TIME ZONE 'Asia/Almaty')::date BETWEEN p_from AND p_to;

  RETURN v_out;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_wac_finance_period(date, date) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_finance_period(date, date) TO authenticated;

DO $wrap$
BEGIN
  IF to_regprocedure('public.admin_wac_finance_period(date, date)') IS NULL THEN
    RAISE EXCEPTION 'B7 abort: finance period rpc missing';
  END IF;
  IF has_table_privilege('authenticated', 'public.product_cost_events', 'SELECT') THEN
    RAISE EXCEPTION 'B7 abort: must not grant events SELECT to authenticated';
  END IF;
END
$wrap$;

COMMIT;
