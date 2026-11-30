-- FINAL-03B isolate: paid preorder Cash In at confirm, not at fulfill.
-- Does not backfill historical pending preorders (N000428, N000032).
-- Does not rewrite confirm_order. Does not auto-refund on cancel.
-- Legacy rows with no receipt still post cash once at first fulfill (old semantics, no double).

BEGIN;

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
  v_prepaid boolean;
  v_first_confirm boolean;
  v_comment text;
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
        INSERT INTO public.order_payments (order_id, paid_at, amount, method, operation_id, comment, actor_id, kind)
        VALUES (
          NEW.id,
          COALESCE(NEW.debt_paid_at, now()),
          v_remain,
          COALESCE(NEW.debt_payment_method, NEW.payment_type, 'cash'),
          NEW.id,
          'live debt collection',
          auth.uid(),
          'receipt'
        )
        ON CONFLICT (operation_id) DO NOTHING;
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  v_prepaid := COALESCE(NEW.is_preorder, false)
    AND NEW.preorder_status IS DISTINCT FROM 'fulfilled'
    AND NEW.payment_type IN ('kaspi', 'cash', 'card', 'transfer');
  -- confirm_order INSERTs total_sum=0 then UPDATEs the real total in the same transaction.
  v_first_confirm := TG_OP = 'INSERT'
    OR OLD.status IS DISTINCT FROM 'confirmed'
    OR COALESCE(OLD.is_preorder, false) IS DISTINCT FROM COALESCE(NEW.is_preorder, false)
    OR (
      COALESCE(OLD.total_sum, 0) = 0
      AND COALESCE(NEW.total_sum, 0) > 0
    );

  IF COALESCE(NEW.is_preorder, false) AND NEW.preorder_status IS DISTINCT FROM 'fulfilled' THEN
    IF NOT v_prepaid THEN
      RETURN NEW;
    END IF;
    -- Already-confirmed pending rows (historical N000428/N000032) must not gain a receipt
    -- on pickup edits. New confirms either INSERT confirmed+preorder or flip is_preorder.
    IF NOT v_first_confirm THEN
      RETURN NEW;
    END IF;
  END IF;

  IF COALESCE(NEW.total_sum, 0) <= 0 THEN
    RETURN NEW;
  END IF;
  IF EXISTS (SELECT 1 FROM public.order_payments WHERE order_id = NEW.id) THEN
    RETURN NEW;
  END IF;

  IF v_prepaid AND v_first_confirm THEN
    v_at := COALESCE(NEW.created_at, now());
    v_comment := 'live preorder prepaid';
  ELSIF COALESCE(NEW.is_preorder, false) THEN
    v_at := COALESCE(NEW.fulfilled_at, now());
    v_comment := 'legacy preorder cash at fulfill';
  ELSE
    v_at := COALESCE(NEW.created_at, now());
    v_comment := 'live confirm receipt';
  END IF;

  INSERT INTO public.order_payments (order_id, paid_at, amount, method, operation_id, comment, actor_id, kind)
  VALUES (
    NEW.id, v_at, round(NEW.total_sum, 2), NEW.payment_type, NEW.id, v_comment, auth.uid(), 'receipt'
  )
  ON CONFLICT (operation_id) DO NOTHING;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.order_payments_post_live() FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.order_payments_post_live() IS
  'Live cash: ordinary at confirm; debt remainder when paid; prepaid preorder at first confirm; legacy pending without receipt at fulfill only.';

COMMIT;
