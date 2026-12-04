-- Read-only. Must pass before TEST-pinned WAC activation.
-- Wrapper should set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.
\set ON_ERROR_STOP on

DO $$
DECLARE
  v_status text;
  v_open timestamptz;
  v_live int;
  v_ledger int;
  v_events int;
  v_open_events int;
  v_dup int;
  v_cities int;
  v_products int;
  v_pid uuid;
  v_exp_qty numeric;
  v_exp_unit numeric;
  v_qty numeric;
  v_on numeric;
  v_tr numeric;
  v_ledger_val numeric;
  v_ev_qty numeric;
  v_ev_unit numeric;
  v_ev_delta numeric;
  v_ev_n int;
  v_exp_value numeric;
  v_op uuid := '521eb300-0000-4000-8000-00000000b3b3'::uuid;
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;
  IF current_setting('app.final075_wac_activate_target', true) IS DISTINCT FROM 'vgfsbmmcsphmuweklvby' THEN
    RAISE EXCEPTION 'Refuse: WAC activate GUC is not vgfsbmmcsphmuweklvby';
  END IF;
  IF current_setting('session_replication_role') IS DISTINCT FROM 'origin' THEN
    RAISE EXCEPTION 'replication_role is not origin';
  END IF;

  SELECT COUNT(*) INTO v_cities FROM public.cities
  WHERE id IN (
    '1d8aad10-a67a-4078-a252-83bfb5c2b955',
    'f2aa6d76-b2c1-4e74-905a-69efd53b989b',
    'fd3d30c1-7fae-419a-abe1-37ecf1131a53'
  ) AND name LIKE 'T075-%';
  SELECT COUNT(*) INTO v_products FROM public.products WHERE name LIKE 'T075-%';
  IF v_cities IS DISTINCT FROM 3 OR v_products IS DISTINCT FROM 6 THEN
    RAISE EXCEPTION 'Refuse: T075 catalog fingerprint mismatch';
  END IF;

  SELECT status, opening_applied_at INTO v_status, v_open FROM public.wac_system_state WHERE id = true;
  IF v_status IS DISTINCT FROM 'preparing' THEN
    RAISE EXCEPTION 'status=% expected preparing', v_status;
  END IF;
  IF v_open IS NULL THEN
    RAISE EXCEPTION 'opening_applied_at is null; apply opening under admin JWT first';
  END IF;

  SELECT COUNT(*) INTO v_live FROM public.orders o
  WHERE o.status = 'confirmed'
    AND COALESCE(o.is_historical, false) = false
    AND COALESCE(o.is_opening, false) = false
    AND NOT EXISTS (SELECT 1 FROM public.opening_debt_drafts d WHERE d.applied_order_id = o.id)
    AND NOT EXISTS (SELECT 1 FROM public.opening_preorder_drafts p WHERE p.applied_order_id = o.id);
  IF v_live <> 0 THEN
    RAISE EXCEPTION 'live confirmed sales exist (%)', v_live;
  END IF;

  SELECT COUNT(*) INTO v_ledger FROM public.product_cost_ledger;
  SELECT COUNT(*) INTO v_events FROM public.product_cost_events;
  SELECT COUNT(*) INTO v_open_events FROM public.product_cost_events
  WHERE event_type = 'opening' AND operation_id = v_op;
  IF v_ledger IS DISTINCT FROM 6 THEN
    RAISE EXCEPTION 'product_cost_ledger rows=% expected 6 T075 opening SKUs', v_ledger;
  END IF;
  IF v_events IS DISTINCT FROM 6 OR v_open_events IS DISTINCT FROM 6 THEN
    RAISE EXCEPTION 'cost events total=% opening=% expected 6 opening-only rows', v_events, v_open_events;
  END IF;
  SELECT COUNT(*) INTO v_dup FROM (
    SELECT product_id FROM public.product_cost_events
    WHERE event_type = 'opening' AND operation_id = v_op
    GROUP BY product_id HAVING COUNT(*) > 1
  ) d;
  IF v_dup <> 0 THEN
    RAISE EXCEPTION 'duplicate WAC opening events';
  END IF;

  IF public.wac_qty_in_transit('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2'::uuid) IS DISTINCT FROM 10 THEN
    RAISE EXCEPTION 'Ginger in-transit expected 10';
  END IF;

  FOR v_pid, v_exp_qty, v_exp_unit IN
    SELECT * FROM (VALUES
      ('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2'::uuid, 150::numeric, 800::numeric),
      ('40de46ab-6021-4aae-8242-4aee844f1c2f'::uuid, 48::numeric, 400::numeric),
      ('241755fb-608a-4d7e-bd2b-a94423105c36'::uuid, 78::numeric, 1200::numeric),
      ('9a855b3a-d988-4f7c-aca3-2c3e80f16102'::uuid, 51::numeric, 1800::numeric),
      ('9fcf6815-666f-412c-9726-9ebe9b2cedb9'::uuid, 108::numeric, 150::numeric),
      ('ec4294e5-c3a4-47b0-809d-513a852e3a35'::uuid, 102::numeric, 300::numeric)
    ) AS x(product_id, qty, unit)
  LOOP
    v_qty := public.wac_physical_qty(v_pid);
    v_on := public.wac_qty_on_hand(v_pid);
    v_tr := public.wac_qty_in_transit(v_pid);
    v_exp_value := round(v_exp_qty * v_exp_unit, 2);
    IF v_qty IS DISTINCT FROM v_exp_qty THEN
      RAISE EXCEPTION 'qty_wac drift product=% physical=% expected=% (on_hand=% transit=%)',
        v_pid, v_qty, v_exp_qty, v_on, v_tr;
    END IF;
    IF (v_on + v_tr) IS DISTINCT FROM v_exp_qty THEN
      RAISE EXCEPTION 'on_hand+transit drift product=%', v_pid;
    END IF;
    SELECT l.inventory_value INTO v_ledger_val FROM public.product_cost_ledger l WHERE l.product_id = v_pid;
    IF v_ledger_val IS DISTINCT FROM v_exp_value THEN
      RAISE EXCEPTION 'ledger value drift product=% value=% expected=%', v_pid, v_ledger_val, v_exp_value;
    END IF;
    SELECT COUNT(*), MIN(e.qty), MIN(e.unit_cost), MIN(e.value_delta)
      INTO v_ev_n, v_ev_qty, v_ev_unit, v_ev_delta
    FROM public.product_cost_events e
    WHERE e.product_id = v_pid AND e.event_type = 'opening' AND e.operation_id = v_op;
    IF v_ev_n IS DISTINCT FROM 1 THEN
      RAISE EXCEPTION 'opening event count=% product=%', v_ev_n, v_pid;
    END IF;
    IF v_ev_qty IS DISTINCT FROM v_exp_qty OR v_ev_unit IS DISTINCT FROM v_exp_unit
       OR v_ev_delta IS DISTINCT FROM v_exp_value THEN
      RAISE EXCEPTION 'opening event qty/value drift product=%', v_pid;
    END IF;
  END LOOP;
END $$;

SELECT 'WAC_ACTIVATE_PREFLIGHT_PASS' AS verdict,
       (SELECT status FROM public.wac_system_state WHERE id=true) AS wac_status,
       (SELECT opening_applied_at IS NOT NULL FROM public.wac_system_state WHERE id=true) AS opening_applied,
       (SELECT COUNT(*) FROM public.product_cost_ledger) AS ledger_rows,
       (SELECT COUNT(*) FROM public.product_cost_events WHERE event_type='opening') AS opening_events;
