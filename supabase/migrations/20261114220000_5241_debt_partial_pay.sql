-- 5.24.1 partial debt receipts via order_payments.
-- Does not rewrite mark_debt_paid, confirm_order, or revenue recognition.
-- Full close still sets debt_status=paid once; remaining fill-in stays on the live trigger.

BEGIN;

CREATE OR REPLACE FUNCTION public.record_debt_payment(
  p_operation_id uuid,
  p_order_id uuid,
  p_amount numeric,
  p_payment_method text,
  p_customer_phone text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_order public.orders%ROWTYPE;
  v_method text;
  v_phone text;
  v_amt numeric(12,2);
  v_paid numeric(12,2);
  v_remain numeric(12,2);
  v_existing public.order_payments%ROWTYPE;
  v_row public.order_payments%ROWTYPE;
BEGIN
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF p_operation_id IS NULL OR p_order_id IS NULL THEN
    RAISE EXCEPTION 'Invalid debt payment payload';
  END IF;

  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  IF v_role NOT IN ('admin', 'seller') THEN
    RAISE EXCEPTION 'Not allowed';
  END IF;

  v_method := lower(btrim(COALESCE(p_payment_method, '')));
  IF v_method NOT IN ('cash', 'kaspi', 'transfer') THEN
    RAISE EXCEPTION 'payment_method must be cash, kaspi or transfer';
  END IF;
  IF v_role = 'seller' AND v_method = 'transfer' THEN
    RAISE EXCEPTION 'Seller payment_method must be cash or kaspi';
  END IF;

  v_amt := round(COALESCE(p_amount, 0), 2);
  IF v_amt <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than 0';
  END IF;

  SELECT * INTO v_existing FROM public.order_payments WHERE operation_id = p_operation_id;
  IF v_existing.id IS NOT NULL THEN
    IF v_existing.order_id IS DISTINCT FROM p_order_id OR round(v_existing.amount, 2) IS DISTINCT FROM v_amt THEN
      RAISE EXCEPTION 'Duplicate debt payment operation with different payload';
    END IF;
    SELECT COALESCE(sum(CASE WHEN kind IN ('refund', 'reversal') THEN -amount ELSE amount END), 0)
      INTO v_paid
      FROM public.order_payments
      WHERE order_id = p_order_id;
    v_remain := round(GREATEST(COALESCE((SELECT total_sum FROM public.orders WHERE id = p_order_id), 0) - v_paid, 0), 2);
    RETURN jsonb_build_object(
      'ok', true,
      'duplicate', true,
      'payment_id', v_existing.id,
      'order_id', p_order_id,
      'paid_total', v_paid,
      'remaining', v_remain,
      'debt_status', (SELECT debt_status FROM public.orders WHERE id = p_order_id)
    );
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF v_order.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  IF v_role = 'seller' AND v_order.seller_id IS DISTINCT FROM v_uid THEN
    RAISE EXCEPTION 'Seller can only mark own debts as paid';
  END IF;
  IF v_order.status IN ('canceled', 'cancelled') THEN
    RAISE EXCEPTION 'Заказ отменён, закрыть долг нельзя';
  END IF;
  IF v_order.payment_type IS DISTINCT FROM 'debt' AND v_order.is_debt IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'Order is not a debt';
  END IF;
  IF v_order.debt_status = 'paid' OR v_order.debt_paid_at IS NOT NULL THEN
    RAISE EXCEPTION 'Debt is already paid';
  END IF;

  v_phone := NULLIF(btrim(COALESCE(p_customer_phone, '')), '');
  IF v_phone IS NOT NULL THEN
    IF to_regprocedure('public.kz_normalize_customer_phone(text)') IS NOT NULL THEN
      v_phone := public.kz_normalize_customer_phone(v_phone);
    END IF;
    IF v_phone IS NULL OR length(v_phone) < 8 THEN
      RAISE EXCEPTION 'Некорректный телефон клиента';
    END IF;
  END IF;

  SELECT COALESCE(sum(CASE WHEN kind IN ('refund', 'reversal') THEN -amount ELSE amount END), 0)
    INTO v_paid
    FROM public.order_payments
    WHERE order_id = p_order_id;
  v_remain := round(COALESCE(v_order.total_sum, 0) - v_paid, 2);
  IF v_amt > v_remain THEN
    RAISE EXCEPTION 'Amount exceeds remaining debt';
  END IF;

  INSERT INTO public.order_payments (
    order_id, paid_at, amount, method, operation_id, comment, actor_id, kind
  ) VALUES (
    p_order_id, now(), v_amt, v_method, p_operation_id, 'live debt receipt', v_uid, 'receipt'
  )
  RETURNING * INTO v_row;

  v_paid := round(v_paid + v_amt, 2);
  v_remain := round(COALESCE(v_order.total_sum, 0) - v_paid, 2);

  UPDATE public.orders
  SET
    is_debt = true,
    debt_customer_phone = COALESCE(v_phone, debt_customer_phone),
    debt_payment_method = v_method,
    updated_at = now(),
    debt_status = CASE WHEN v_remain <= 0 THEN 'paid' ELSE debt_status END,
    debt_paid_at = CASE WHEN v_remain <= 0 THEN now() ELSE debt_paid_at END,
    payment_type = CASE
      WHEN v_remain <= 0 AND v_method IN ('cash', 'kaspi') THEN v_method
      ELSE payment_type
    END
  WHERE id = p_order_id;

  IF to_regprocedure('public.log_order_action(text, uuid, jsonb)') IS NOT NULL THEN
    PERFORM public.log_order_action(
      'debt_pay',
      p_order_id,
      jsonb_build_object(
        'order_number', v_order.order_number,
        'payment_method', v_method,
        'amount', v_amt,
        'paid_total', v_paid,
        'remaining', v_remain,
        'partial', v_remain > 0
      )
    );
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'duplicate', false,
    'payment_id', v_row.id,
    'order_id', p_order_id,
    'paid_total', v_paid,
    'remaining', v_remain,
    'debt_status', CASE WHEN v_remain <= 0 THEN 'paid' ELSE v_order.debt_status END
  );
END;
$$;

REVOKE ALL ON FUNCTION public.record_debt_payment(uuid, uuid, numeric, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_debt_payment(uuid, uuid, numeric, text, text) TO authenticated;

DROP POLICY IF EXISTS order_payments_seller_select ON public.order_payments;
CREATE POLICY order_payments_seller_select ON public.order_payments
  FOR SELECT TO authenticated
  USING (
    public.get_user_role() = 'seller'
    AND EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = order_payments.order_id AND o.seller_id = auth.uid()
    )
  );

COMMIT;
