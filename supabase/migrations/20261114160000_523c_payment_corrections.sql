-- 5.23C append-only payment refunds/reversals. Does not rewrite receipts.
-- Does not backfill the 394 UI orders. Does not activate WAC.

BEGIN;

ALTER TABLE public.order_payments
  ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'receipt';
ALTER TABLE public.order_payments
  ADD COLUMN IF NOT EXISTS reverses_id uuid REFERENCES public.order_payments(id) ON DELETE RESTRICT;

DO $$
BEGIN
  ALTER TABLE public.order_payments DROP CONSTRAINT IF EXISTS order_payments_kind_chk;
  ALTER TABLE public.order_payments
    ADD CONSTRAINT order_payments_kind_chk CHECK (kind = ANY (ARRAY['receipt'::text, 'refund'::text, 'reversal'::text]));
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS order_payments_reversal_uidx
  ON public.order_payments (reverses_id)
  WHERE kind = 'reversal';

CREATE OR REPLACE FUNCTION public.order_payments_signed_sum(p_order_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT COALESCE(sum(
    CASE WHEN kind IN ('refund', 'reversal') THEN -amount ELSE amount END
  ), 0)
  FROM public.order_payments
  WHERE order_id = p_order_id;
$$;

CREATE OR REPLACE FUNCTION public.admin_order_payment_correct(
  p_operation_id uuid,
  p_source_id uuid,
  p_kind text,
  p_amount numeric,
  p_at timestamptz,
  p_comment text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_src public.order_payments%ROWTYPE;
  v_amt numeric(12,2);
  v_id uuid;
  v_net numeric(12,2);
  v_total numeric(12,2);
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  IF p_operation_id IS NULL OR p_source_id IS NULL OR p_at IS NULL THEN
    RAISE EXCEPTION 'Invalid payment correction payload';
  END IF;
  IF p_kind IS DISTINCT FROM 'refund' AND p_kind IS DISTINCT FROM 'reversal' THEN
    RAISE EXCEPTION 'kind must be refund or reversal';
  END IF;
  SELECT * INTO v_src FROM public.order_payments WHERE id = p_source_id;
  IF v_src.id IS NULL THEN
    RAISE EXCEPTION 'Source payment not found';
  END IF;
  IF v_src.kind IS DISTINCT FROM 'receipt' THEN
    RAISE EXCEPTION 'Only a receipt can be refunded or reversed';
  END IF;
  IF EXISTS (SELECT 1 FROM public.order_payments WHERE operation_id = p_operation_id) THEN
    RETURN jsonb_build_object(
      'ok', true,
      'duplicate', true,
      'id', (SELECT id FROM public.order_payments WHERE operation_id = p_operation_id)
    );
  END IF;
  v_amt := round(COALESCE(p_amount, v_src.amount), 2);
  IF v_amt IS NULL OR v_amt <= 0 THEN
    RAISE EXCEPTION 'Correction amount must be > 0';
  END IF;
  IF p_kind = 'reversal' THEN
    v_amt := v_src.amount;
  ELSIF v_amt > v_src.amount THEN
    RAISE EXCEPTION 'Refund cannot exceed original receipt';
  END IF;
  INSERT INTO public.order_payments (
    order_id, paid_at, amount, method, operation_id, import_external_id, actor_id, comment, kind, reverses_id
  ) VALUES (
    v_src.order_id, p_at, v_amt, v_src.method, p_operation_id, NULL, v_uid,
    COALESCE(p_comment, p_kind), p_kind, v_src.id
  )
  RETURNING id INTO v_id;
  SELECT total_sum INTO v_total FROM public.orders WHERE id = v_src.order_id;
  v_net := public.order_payments_signed_sum(v_src.order_id);
  IF EXISTS (SELECT 1 FROM public.orders WHERE id = v_src.order_id AND is_debt) THEN
    IF v_net + 0.005 < COALESCE(v_total, 0) THEN
      UPDATE public.orders
      SET debt_status = 'active', debt_paid_at = NULL
      WHERE id = v_src.order_id AND debt_status = 'paid';
    END IF;
  END IF;
  RETURN jsonb_build_object('ok', true, 'duplicate', false, 'id', v_id, 'net', v_net);
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_order_payment_correct(uuid, uuid, text, numeric, timestamptz, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.order_payments_signed_sum(uuid) TO authenticated;

COMMIT;
