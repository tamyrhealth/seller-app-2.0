-- 5.21E-B10: catalog WAC via admin RPC. Does not cache into products.cost_price.
-- Does not change stock mutation wrappers. Does not activate WAC. Does not run opening.

BEGIN;

CREATE OR REPLACE FUNCTION public.admin_wac_product_costs()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_status text;
  v_active boolean;
BEGIN
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  PERFORM public.wac_require_active_admin();
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  v_status := COALESCE(v_status, 'preparing');
  v_active := v_status = 'active';

  RETURN jsonb_build_object(
    'status', v_status,
    'active', v_active,
    'cost_price_is_not_wac', true,
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'product_id', x.product_id,
        'qty_wac', x.qty_wac,
        'inventory_value', x.inventory_value,
        'unit_live', x.unit_live,
        'last_known_unit', x.last_known_unit,
        'unit_wac', COALESCE(x.unit_live, x.last_known_unit),
        'unit_source', CASE
          WHEN x.unit_live IS NOT NULL THEN 'live'
          WHEN x.last_known_unit IS NOT NULL THEN 'last_known'
          ELSE 'none'
        END
      ) ORDER BY x.product_id)
      FROM (
        SELECT
          p.id AS product_id,
          public.wac_physical_qty(p.id) AS qty_wac,
          COALESCE(l.inventory_value, 0) AS inventory_value,
          CASE
            WHEN public.wac_physical_qty(p.id) > 0 AND l.inventory_value IS NOT NULL
            THEN round(l.inventory_value / public.wac_physical_qty(p.id), 6)
            ELSE NULL
          END AS unit_live,
          (
            SELECT COALESCE(
              e.unit_cost,
              CASE
                WHEN e.qty IS NOT NULL AND e.qty <> 0
                THEN round(abs(e.value_delta) / abs(e.qty), 6)
                ELSE NULL
              END
            )
            FROM public.product_cost_events e
            WHERE e.product_id = p.id
            ORDER BY e.created_at DESC, e.id DESC
            LIMIT 1
          ) AS last_known_unit
        FROM public.products p
        LEFT JOIN public.product_cost_ledger l ON l.product_id = p.id
      ) x
    ), '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_wac_product_costs() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_product_costs() TO authenticated;

COMMIT;
