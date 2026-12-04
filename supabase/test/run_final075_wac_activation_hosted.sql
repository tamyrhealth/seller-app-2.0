-- TEST-pinned WAC activation. Not Production. Not supabase/prod/wac_activation.sql.
-- Hosted TEST database name is postgres; the prod script refuses current_database()='postgres'
-- (local maintenance heuristic) and cannot be used on this project.
-- Wrapper must set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.
-- Does not disable JWT/session guards on RPCs. Does not force-activate without opening_applied_at.

BEGIN;

DO $$
DECLARE
  v_target text;
  v_status text;
  v_opened timestamptz;
  v_live int;
  v_cities int;
  v_products int;
  v_ledger int;
  v_events int;
  v_pid uuid;
  v_exp_qty numeric;
  v_exp_unit numeric;
  v_qty numeric;
  v_ledger_val numeric;
  v_op uuid := '521eb300-0000-4000-8000-00000000b3b3'::uuid;
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = '_final073b2_maintenance'
  ) THEN
    RAISE EXCEPTION 'Refuse: production maintenance lock table present';
  END IF;

  v_target := current_setting('app.final075_wac_activate_target', true);
  IF v_target IS DISTINCT FROM 'vgfsbmmcsphmuweklvby' THEN
    RAISE EXCEPTION 'Refuse: WAC activate GUC is not vgfsbmmcsphmuweklvby (got %)', COALESCE(v_target, '<null>');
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

  SELECT s.status, s.opening_applied_at
    INTO v_status, v_opened
  FROM public.wac_system_state s
  WHERE s.id = true;

  IF v_status IS DISTINCT FROM 'preparing' THEN
    RAISE EXCEPTION 'Activation expects status=preparing, got %', v_status;
  END IF;
  IF v_opened IS NULL THEN
    RAISE EXCEPTION 'Opening must be applied before activation';
  END IF;

  SELECT COUNT(*) INTO v_live
  FROM public.orders o
  WHERE o.status = 'confirmed'
    AND COALESCE(o.is_historical, false) = false
    AND COALESCE(o.is_opening, false) = false
    AND NOT EXISTS (SELECT 1 FROM public.opening_debt_drafts d WHERE d.applied_order_id = o.id)
    AND NOT EXISTS (SELECT 1 FROM public.opening_preorder_drafts p WHERE p.applied_order_id = o.id);
  IF v_live <> 0 THEN
    RAISE EXCEPTION 'Refuse: live confirmed sales exist before WAC activation (% rows)', v_live;
  END IF;

  SELECT COUNT(*) INTO v_ledger FROM public.product_cost_ledger;
  SELECT COUNT(*) INTO v_events FROM public.product_cost_events
  WHERE event_type = 'opening' AND operation_id = v_op;
  IF v_ledger IS DISTINCT FROM 6 OR v_events IS DISTINCT FROM 6 THEN
    RAISE EXCEPTION 'Refuse: opening ledger/events expected 6/6 got %/%', v_ledger, v_events;
  END IF;
  IF EXISTS (SELECT 1 FROM public.product_cost_events WHERE event_type IS DISTINCT FROM 'opening') THEN
    RAISE EXCEPTION 'Refuse: non-opening cost events exist before WAC activation';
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
    IF v_qty IS DISTINCT FROM v_exp_qty THEN
      RAISE EXCEPTION 'Refuse: qty_wac drift product=% got=% expected=%', v_pid, v_qty, v_exp_qty;
    END IF;
    SELECT l.inventory_value INTO v_ledger_val FROM public.product_cost_ledger l WHERE l.product_id = v_pid;
    IF v_ledger_val IS DISTINCT FROM round(v_exp_qty * v_exp_unit, 2) THEN
      RAISE EXCEPTION 'Refuse: ledger value drift product=%', v_pid;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.product_cost_events e
      WHERE e.product_id = v_pid
        AND e.event_type = 'opening'
        AND e.operation_id = v_op
        AND e.qty IS NOT DISTINCT FROM v_exp_qty
        AND e.unit_cost IS NOT DISTINCT FROM v_exp_unit
        AND e.value_delta IS NOT DISTINCT FROM round(v_exp_qty * v_exp_unit, 2)
    ) THEN
      RAISE EXCEPTION 'Refuse: opening event missing or drifted product=%', v_pid;
    END IF;
  END LOOP;
END
$$;

ALTER TABLE public.wac_system_state DISABLE TRIGGER USER;

UPDATE public.wac_system_state
SET status = 'active', updated_at = now()
WHERE id = true
  AND status = 'preparing'
  AND opening_applied_at IS NOT NULL;

ALTER TABLE public.wac_system_state ENABLE TRIGGER USER;

CREATE OR REPLACE FUNCTION public.wac_system_state_protect()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'WAC system state cannot be deleted';
  END IF;
  IF TG_OP = 'INSERT' AND EXISTS (SELECT 1 FROM public.wac_system_state) THEN
    RAISE EXCEPTION 'WAC system state is a singleton';
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.status = 'active' AND NEW.status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'WAC cannot be deactivated without a data reconciliation procedure';
  END IF;
  IF NEW.status IS DISTINCT FROM 'preparing' AND NEW.status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'Invalid WAC status';
  END IF;
  RETURN NEW;
END;
$$;

DO $$
DECLARE
  v_status text;
BEGIN
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'Activation did not set status=active';
  END IF;
END
$$;

COMMIT;
