-- TEST-only. Deferred lot balance trigger must run as definer, not authenticated.
-- Keeps the same balance check. Does not remove triggers, constraints, or RLS.
-- Does not GRANT table privileges to API roles.
-- Wrapper must set app.final075_wac_activate_target = vgfsbmmcsphmuweklvby.

BEGIN;

DO $$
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
  IF to_regprocedure('public.wac_lot_balance_protect()') IS NULL THEN
    RAISE EXCEPTION 'wac_lot_balance_protect missing';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.wac_lot_balance_protect()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_status text;
  v_charges numeric(12,2);
  v_allocated numeric(12,2);
BEGIN
  SELECT status INTO v_status
  FROM public.purchase_lots
  WHERE id = COALESCE(NEW.lot_id, OLD.lot_id);
  IF v_status IS DISTINCT FROM 'received' THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  SELECT COALESCE(SUM(amount), 0) INTO v_charges
  FROM public.purchase_lot_charges
  WHERE lot_id = COALESCE(NEW.lot_id, OLD.lot_id);
  SELECT COALESCE(SUM(allocated_charges), 0) INTO v_allocated
  FROM public.purchase_lot_items
  WHERE lot_id = COALESCE(NEW.lot_id, OLD.lot_id);
  IF v_charges IS DISTINCT FROM v_allocated THEN
    RAISE EXCEPTION 'Lot charges must equal allocated charges (no double count)';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.wac_lot_balance_protect() FROM PUBLIC;
DO $$
DECLARE
  r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['anon', 'authenticated', 'service_role']
  LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('REVOKE ALL ON FUNCTION public.wac_lot_balance_protect() FROM %I', r);
    END IF;
  END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION public.wac_lot_balance_protect() TO postgres;

DO $$
BEGIN
  IF NOT (SELECT prosecdef FROM pg_proc WHERE oid = 'public.wac_lot_balance_protect()'::regprocedure) THEN
    RAISE EXCEPTION 'wac_lot_balance_protect must be SECURITY DEFINER';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated')
     AND has_function_privilege('authenticated', 'public.wac_lot_balance_protect()', 'EXECUTE') THEN
    RAISE EXCEPTION 'authenticated EXECUTE leak on wac_lot_balance_protect';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon')
     AND has_function_privilege('anon', 'public.wac_lot_balance_protect()', 'EXECUTE') THEN
    RAISE EXCEPTION 'anon EXECUTE leak on wac_lot_balance_protect';
  END IF;
  IF has_table_privilege('authenticated', 'public.purchase_lots', 'SELECT')
     OR has_table_privilege('authenticated', 'public.purchase_lots', 'INSERT') THEN
    RAISE EXCEPTION 'purchase_lots leaked to authenticated';
  END IF;
END $$;

COMMIT;

SELECT 'WAC_LOT_BALANCE_PROTECT_DEFINER_PATCH_PASS' AS verdict;
