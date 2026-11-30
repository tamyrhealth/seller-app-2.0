-- 5.24.4: WAC opening mid-day must not treat same Almaty calendar day as "before opening".
-- Isolate only. Does not disable WAC. Does not rewrite confirm_order.
-- Historical sales on a calendar day before opening day still require review.

BEGIN;

CREATE OR REPLACE FUNCTION public.missed_order_review_reason(
  p_product_ids uuid[],
  p_sold_at timestamptz
)
RETURNS text
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_closed timestamptz;
  v_opening timestamptz;
  v_wac boolean;
  v_sold_day date;
  v_open_day date;
BEGIN
  SELECT closed_before INTO v_closed FROM public.missed_order_policy WHERE id = true;
  IF v_closed IS NOT NULL AND p_sold_at < v_closed THEN
    RETURN 'closed_period';
  END IF;

  v_wac := public.wac_system_is_active();
  IF NOT v_wac THEN
    RETURN NULL;
  END IF;

  SELECT s.opening_applied_at
    INTO v_opening
  FROM public.wac_system_state s
  WHERE s.id = true;
  IF v_opening IS NOT NULL THEN
    v_sold_day := (p_sold_at AT TIME ZONE 'Asia/Almaty')::date;
    v_open_day := (v_opening AT TIME ZONE 'Asia/Almaty')::date;
    IF v_sold_day < v_open_day THEN
      RETURN 'sold_before_wac_opening';
    END IF;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.product_cost_events e
    WHERE e.product_id = ANY (p_product_ids)
      AND e.created_at > p_sold_at
      AND e.event_type = ANY (ARRAY['purchase'::text, 'true_up'::text, 'adjust'::text, 'goods_in'::text])
  ) THEN
    RETURN 'later_wac_events';
  END IF;

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.missed_order_review_reason(uuid[], timestamptz) FROM PUBLIC, anon, authenticated;

COMMIT;
