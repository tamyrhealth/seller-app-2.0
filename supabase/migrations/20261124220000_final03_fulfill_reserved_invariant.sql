-- FINAL-03 P0: fulfill must keep qty_reserved <= qty_on_hand.
-- WAC rewrite of inventory_fulfill_sku dropped the invariant predicate, so
-- fulfilling an unreserved pending preorder while others hold all physical
-- stock updated on_hand and tripped inventory_qty_reserved_chk.
-- Isolate apply: supabase/run_final03_fulfill_reserved_invariant.sql

BEGIN;

CREATE OR REPLACE FUNCTION public.inventory_fulfill_sku(
  p_city_id uuid,
  p_product_id uuid,
  p_need numeric,
  p_reserved numeric
)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_need numeric;
  v_reserved numeric;
  v_upd integer;
BEGIN
  v_need := round(COALESCE(p_need, 0), 3);
  v_reserved := round(GREATEST(COALESCE(p_reserved, 0), 0), 3);
  IF v_need <= 0 THEN
    RAISE EXCEPTION 'Invalid qty';
  END IF;
  IF v_reserved > v_need THEN
    RAISE EXCEPTION 'Reserved qty exceeds fulfill qty';
  END IF;
  PERFORM public.inventory_lock_sku(p_city_id, p_product_id);
  UPDATE public.inventory
  SET qty_on_hand = qty_on_hand - v_need,
      qty_reserved = qty_reserved - v_reserved,
      updated_at = now()
  WHERE city_id = p_city_id
    AND product_id = p_product_id
    AND qty_on_hand >= v_need
    AND qty_reserved >= v_reserved
    AND (qty_reserved - v_reserved) <= GREATEST(qty_on_hand - v_need, 0);
  GET DIAGNOSTICS v_upd = ROW_COUNT;
  IF v_upd = 0 THEN
    RAISE EXCEPTION 'Insufficient stock';
  END IF;
END;
$$;

COMMIT;
