-- FINAL-03: accrue seller commission on paid/debt/preorder confirm, not only fulfill.
-- Fulfill still accrues only if the order has no accrual yet (legacy pending).
-- Isolate apply: supabase/run_final03_preorder_commission_at_confirm.sql
-- Does not rewrite confirm_order / fulfill_preorder / cancel_order.

BEGIN;

CREATE OR REPLACE FUNCTION public.seller_commission_accrue_order_internal(
  p_order_id uuid,
  p_actor_id uuid,
  p_at timestamptz
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_order record;
  v_item record;
  v_at timestamptz;
BEGIN
  IF p_order_id IS NULL THEN
    RAISE EXCEPTION 'Order is required';
  END IF;
  PERFORM pg_advisory_xact_lock(51730401, hashtext(p_order_id::text));

  SELECT o.id, o.seller_id, o.status,
         COALESCE(o.is_preorder, false) AS is_preorder,
         o.preorder_status
    INTO v_order
  FROM public.orders o
  WHERE o.id = p_order_id;
  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  IF v_order.status IN ('canceled', 'cancelled') THEN
    RETURN;
  END IF;

  v_at := COALESCE(p_at, now());
  FOR v_item IN
    SELECT oi.id, oi.product_id, oi.qty, COALESCE(oi.is_gift, false) AS is_gift
    FROM public.order_items oi
    WHERE oi.order_id = p_order_id
    ORDER BY oi.id
  LOOP
    IF v_item.is_gift THEN
      CONTINUE;
    END IF;
    PERFORM public.seller_commission_accrue_item_internal(
      p_order_id,
      v_item.id,
      v_order.seller_id,
      v_item.product_id,
      v_item.qty,
      v_at,
      p_actor_id
    );
  END LOOP;
END;
$$;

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
         o.preorder_status
    INTO v_order
  FROM public.orders o
  WHERE o.id = NEW.order_id;
  IF v_order.id IS NULL THEN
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
      now(),
      auth.uid()
    );
  EXCEPTION
    WHEN OTHERS THEN
      RAISE WARNING 'seller_commission accrue skipped for order_item %: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.seller_commission_orders_au()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
BEGIN
  IF NEW.status IN ('canceled', 'cancelled')
     AND OLD.status IS DISTINCT FROM NEW.status THEN
    PERFORM public.seller_commission_reverse_order_internal(NEW.id, auth.uid());
    RETURN NEW;
  END IF;

  IF COALESCE(NEW.is_preorder, false)
     AND NEW.preorder_status = 'fulfilled'
     AND OLD.preorder_status IS DISTINCT FROM 'fulfilled'
     AND NEW.status IS DISTINCT FROM 'canceled'
     AND NEW.status IS DISTINCT FROM 'cancelled'
     AND NOT EXISTS (
       SELECT 1
       FROM public.seller_ledger l
       WHERE l.order_id = NEW.id
         AND l.entry_type = 'accrual'
     ) THEN
    BEGIN
      PERFORM public.seller_commission_accrue_order_internal(
        NEW.id,
        auth.uid(),
        COALESCE(NEW.created_at, NEW.fulfilled_at, now())
      );
    EXCEPTION
      WHEN OTHERS THEN
        RAISE WARNING 'seller_commission accrue skipped for order %: %', NEW.id, SQLERRM;
    END;
  END IF;
  RETURN NEW;
END;
$$;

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
         o.preorder_status, o.created_at, o.fulfilled_at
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
    RAISE EXCEPTION 'Seller accrual already exists for order item';
  END IF;

  v_at := COALESCE(v_item.created_at, now());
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

COMMIT;
