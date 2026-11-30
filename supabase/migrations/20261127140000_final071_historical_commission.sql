-- FINAL-07.1 follow-up: attested historical bonus snapshot for analytics/P&L.
-- Does not write seller_ledger. Does not change current seller payable.
-- Apply only to seller_app_lan_e2e in this stage.

BEGIN;

ALTER TABLE public.order_items
  ADD COLUMN IF NOT EXISTS historical_commission_snapshot numeric(12,2);

COMMENT ON COLUMN public.order_items.historical_commission_snapshot IS
  'Attested commission at sold_at for historical lines. NULL = no tariff recorded by sale. Never posted to seller_ledger.';

CREATE OR REPLACE FUNCTION public.historical_commission_snapshot_amount(
  p_seller_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_at timestamptz
)
RETURNS numeric
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_ok boolean;
  v_rate numeric;
  v_missing boolean;
BEGIN
  IF p_seller_id IS NULL OR p_product_id IS NULL OR p_qty IS NULL OR p_qty <= 0 OR p_at IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT r.allowed INTO v_ok
  FROM public.seller_commission_tariff_recorded_by_sale(p_seller_id, p_product_id, p_at) r;
  IF NOT COALESCE(v_ok, false) THEN
    RETURN NULL;
  END IF;
  SELECT x.unit_rate, x.missing_rate INTO v_rate, v_missing
  FROM public.seller_resolve_unit_rate(p_seller_id, p_product_id, p_at) x;
  IF COALESCE(v_missing, true) OR v_rate IS NULL THEN
    RETURN NULL;
  END IF;
  RETURN round(p_qty * v_rate, 2);
END;
$$;

CREATE OR REPLACE FUNCTION public.confirm_historical_order(payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_actor_id uuid;
  v_role text;
  v_seller_id uuid;
  v_city_id uuid;
  v_items jsonb;
  v_item jsonb;
  v_order_id uuid;
  v_key text;
  v_sale_at timestamptz;
  v_cutover timestamptz;
  v_payment_type text;
  v_comment text;
  v_cust_name text;
  v_cust_phone text;
  v_cust_canon text;
  v_total numeric := 0;
  v_product_name text;
  v_price numeric;
  v_qty numeric;
  v_line_sum numeric;
  v_is_gift boolean;
  v_pid uuid;
  v_hist_comm numeric;
BEGIN
  v_actor_id := auth.uid();
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  PERFORM public.assert_active_auth_session();

  SELECT role INTO v_role FROM public.profiles WHERE id = v_actor_id;
  IF v_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'Historical orders are admin-only';
  END IF;

  SELECT cutover_at INTO v_cutover FROM public.accounting_settings WHERE id = true;
  IF v_cutover IS NULL THEN
    RAISE EXCEPTION 'Accounting cutover is not set';
  END IF;

  v_sale_at := NULLIF(payload->>'sold_at', '')::timestamptz;
  IF v_sale_at IS NULL THEN
    RAISE EXCEPTION 'Historical sale date is required';
  END IF;
  IF v_sale_at >= v_cutover THEN
    RAISE EXCEPTION 'Sale date is on or after accounting cutover';
  END IF;

  IF COALESCE(payload->>'is_preorder', 'false') IN ('true', 't') THEN
    RAISE EXCEPTION 'Historical preorder is not supported';
  END IF;
  IF COALESCE(payload->>'is_debt', 'false') IN ('true', 't') OR COALESCE(payload->>'payment_type', '') = 'debt' THEN
    RAISE EXCEPTION 'Historical debt is not supported';
  END IF;

  v_city_id := NULLIF(payload->>'city_id', '')::uuid;
  v_seller_id := NULLIF(payload->>'seller_id', '')::uuid;
  IF v_city_id IS NULL OR v_seller_id IS NULL THEN
    RAISE EXCEPTION 'Admin must provide city_id and seller_id';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles s
    WHERE s.id = v_seller_id
      AND s.role = 'seller'
      AND COALESCE(s.is_active, true)
      AND s.city_id IS NOT NULL
      AND s.city_id = v_city_id
  ) THEN
    RAISE EXCEPTION 'Seller not found';
  END IF;

  v_items := payload->'items';
  IF v_items IS NULL OR jsonb_typeof(v_items) <> 'array' OR jsonb_array_length(v_items) < 1 THEN
    RAISE EXCEPTION 'No items in order';
  END IF;

  v_payment_type := COALESCE(NULLIF(payload->>'payment_type', ''), 'kaspi');
  IF v_payment_type NOT IN ('cash', 'kaspi', 'card', 'transfer') THEN
    RAISE EXCEPTION 'Invalid payment type';
  END IF;

  v_key := NULLIF(btrim(COALESCE(payload->>'idempotency_key', '')), '');
  IF v_key IS NOT NULL THEN
    SELECT id INTO v_order_id
    FROM public.orders
    WHERE idempotency_key = v_key
      AND idempotency_actor_id = v_actor_id
    LIMIT 1;
    IF v_order_id IS NOT NULL THEN
      RETURN v_order_id;
    END IF;
  END IF;

  v_comment := NULLIF(payload->>'comment', '');
  v_cust_name := NULLIF(payload->>'customer_name', '');
  v_cust_phone := NULLIF(payload->>'customer_phone', '');
  v_cust_canon := public.kz_normalize_customer_phone(COALESCE(v_cust_phone, ''));

  INSERT INTO public.orders (
    seller_id, city_id, status, payment_type, comment, total_sum,
    is_preorder, preorder_status,
    is_debt, debt_status,
    customer_name, customer_phone, customer_phone_canon,
    sold_at, is_historical, historical_cost_incomplete,
    idempotency_key, idempotency_actor_id
  ) VALUES (
    v_seller_id, v_city_id, 'confirmed', v_payment_type, v_comment, 0,
    false, 'pending',
    false, 'none',
    v_cust_name, v_cust_phone, v_cust_canon,
    v_sale_at, true, true,
    v_key, CASE WHEN v_key IS NOT NULL THEN v_actor_id ELSE NULL END
  )
  RETURNING id INTO v_order_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(v_items)
  LOOP
    v_pid := NULLIF(v_item->>'product_id', '')::uuid;
    v_qty := round((v_item->>'qty')::numeric, 3);
    v_is_gift := COALESCE((v_item->>'is_gift')::boolean, false);
    IF v_pid IS NULL OR v_qty IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Invalid historical sale line';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.products p WHERE p.id = v_pid AND COALESCE(p.is_active, true)) THEN
      RAISE EXCEPTION 'Product not found';
    END IF;
    SELECT name INTO v_product_name FROM public.products WHERE id = v_pid;
    IF v_is_gift THEN
      v_price := 0;
      v_line_sum := 0;
      v_hist_comm := NULL;
    ELSE
      v_price := round(COALESCE((v_item->>'price')::numeric, 0), 2);
      IF v_price < 0 THEN
        RAISE EXCEPTION 'Invalid historical price';
      END IF;
      v_line_sum := round(v_price * v_qty, 2);
      v_total := v_total + v_line_sum;
      v_hist_comm := public.historical_commission_snapshot_amount(v_seller_id, v_pid, v_qty, v_sale_at);
    END IF;
    INSERT INTO public.order_items (
      order_id, product_id, product_name_snapshot, price, qty, line_sum, is_gift, cost_price_snapshot,
      historical_commission_snapshot
    ) VALUES (
      v_order_id, v_pid, COALESCE(v_product_name, v_pid::text), v_price, v_qty, v_line_sum, v_is_gift, NULL,
      v_hist_comm
    );
  END LOOP;

  UPDATE public.orders SET total_sum = v_total WHERE id = v_order_id;

  IF to_regprocedure('public.log_order_action(text, uuid, jsonb)') IS NOT NULL THEN
    PERFORM public.log_order_action(
      'historical_order_confirm',
      v_order_id,
      jsonb_build_object(
        'sold_at', v_sale_at,
        'is_historical', true,
        'stock_moved', false,
        'ledger_accrued', false,
        'actor_id', v_actor_id
      )
    );
  END IF;

  RETURN v_order_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_stats_seller_earnings(p_from date, p_to date)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_from timestamptz;
  v_to_excl timestamptz;
  v_sellers jsonb;
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  IF p_from IS NULL OR p_to IS NULL THEN
    RAISE EXCEPTION 'Stats period is required';
  END IF;
  IF p_from > p_to THEN
    RAISE EXCEPTION 'Stats period is invalid';
  END IF;

  v_from := p_from::timestamp AT TIME ZONE 'Asia/Almaty';
  v_to_excl := (p_to + 1)::timestamp AT TIME ZONE 'Asia/Almaty';

  SELECT COALESCE(jsonb_agg(s.row ORDER BY s.seller_id), '[]'::jsonb)
    INTO v_sellers
  FROM (
    SELECT
      ids.seller_id,
      jsonb_build_object(
        'seller_id', ids.seller_id,
        'accrued', (COALESCE(led.accrued, 0) + COALESCE(hist.accrued, 0))::numeric(12,2),
        'reversed', COALESCE(led.reversed, 0)::numeric(12,2),
        'earned', (COALESCE(led.earned, 0) + COALESCE(hist.accrued, 0))::numeric(12,2),
        'missing_rate_count', (COALESCE(led.missing_rate_count, 0) + COALESCE(hist.missing_rate_count, 0))::integer,
        'items', COALESCE(led.items, '[]'::jsonb) || COALESCE(hist.items, '[]'::jsonb)
      ) AS row
    FROM (
      SELECT seller_id FROM (
        SELECT l.seller_id
        FROM public.seller_ledger l
        WHERE public.seller_ledger_recognized_at(l) >= v_from
          AND public.seller_ledger_recognized_at(l) < v_to_excl
          AND l.entry_type IN ('accrual', 'reversal')
        UNION
        SELECT o.seller_id
        FROM public.orders o
        JOIN public.order_items oi ON oi.order_id = o.id
        WHERE COALESCE(o.is_historical, false)
          AND o.status = 'confirmed'
          AND o.sold_at >= v_from
          AND o.sold_at < v_to_excl
          AND NOT COALESCE(oi.is_gift, false)
      ) u
    ) ids
    LEFT JOIN LATERAL (
      SELECT
        COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'accrual' AND NOT COALESCE(l.missing_rate, false)), 0)::numeric(12,2) AS accrued,
        COALESCE(-SUM(l.amount) FILTER (WHERE l.entry_type = 'reversal'), 0)::numeric(12,2) AS reversed,
        (
          COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'accrual' AND NOT COALESCE(l.missing_rate, false)), 0)
          + COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'reversal'), 0)
        )::numeric(12,2) AS earned,
        COALESCE(COUNT(*) FILTER (WHERE l.entry_type = 'accrual' AND l.missing_rate), 0)::integer AS missing_rate_count,
        COALESCE((
          SELECT jsonb_agg(
            jsonb_build_object(
              'order_item_id', i.order_item_id,
              'product_id', i.product_id,
              'accrued', i.accrued,
              'reversed', i.reversed,
              'missing_rate', i.missing_rate
            )
            ORDER BY i.order_item_id
          )
          FROM (
            SELECT
              x.order_item_id,
              x.product_id,
              COALESCE(SUM(x.amount) FILTER (WHERE x.entry_type = 'accrual' AND NOT COALESCE(x.missing_rate, false)), 0)::numeric(12,2) AS accrued,
              COALESCE(-SUM(x.amount) FILTER (WHERE x.entry_type = 'reversal'), 0)::numeric(12,2) AS reversed,
              BOOL_OR(x.entry_type = 'accrual' AND COALESCE(x.missing_rate, false)) AS missing_rate
            FROM public.seller_ledger x
            WHERE x.seller_id = ids.seller_id
              AND public.seller_ledger_recognized_at(x) >= v_from
              AND public.seller_ledger_recognized_at(x) < v_to_excl
              AND x.entry_type IN ('accrual', 'reversal')
            GROUP BY x.order_item_id, x.product_id
          ) i
        ), '[]'::jsonb) AS items
      FROM public.seller_ledger l
      WHERE l.seller_id = ids.seller_id
        AND public.seller_ledger_recognized_at(l) >= v_from
        AND public.seller_ledger_recognized_at(l) < v_to_excl
        AND l.entry_type IN ('accrual', 'reversal')
    ) led ON true
    LEFT JOIN LATERAL (
      SELECT
        COALESCE(SUM(oi.historical_commission_snapshot) FILTER (WHERE oi.historical_commission_snapshot IS NOT NULL), 0)::numeric(12,2) AS accrued,
        COUNT(*) FILTER (WHERE oi.historical_commission_snapshot IS NULL)::integer AS missing_rate_count,
        COALESCE((
          SELECT jsonb_agg(
            jsonb_build_object(
              'order_item_id', h.id,
              'product_id', h.product_id,
              'accrued', COALESCE(h.historical_commission_snapshot, 0)::numeric(12,2),
              'reversed', 0::numeric(12,2),
              'missing_rate', (h.historical_commission_snapshot IS NULL)
            )
            ORDER BY h.id
          )
          FROM public.order_items h
          JOIN public.orders ho ON ho.id = h.order_id
          WHERE ho.seller_id = ids.seller_id
            AND COALESCE(ho.is_historical, false)
            AND ho.status = 'confirmed'
            AND ho.sold_at >= v_from
            AND ho.sold_at < v_to_excl
            AND NOT COALESCE(h.is_gift, false)
        ), '[]'::jsonb) AS items
      FROM public.order_items oi
      JOIN public.orders o ON o.id = oi.order_id
      WHERE o.seller_id = ids.seller_id
        AND COALESCE(o.is_historical, false)
        AND o.status = 'confirmed'
        AND o.sold_at >= v_from
        AND o.sold_at < v_to_excl
        AND NOT COALESCE(oi.is_gift, false)
    ) hist ON true
  ) s;

  RETURN jsonb_build_object(
    'actor_id', v_uid,
    'period', jsonb_build_object(
      'from', to_jsonb(p_from),
      'to', to_jsonb(p_to),
      'timezone', 'Asia/Almaty'
    ),
    'sellers', v_sellers
  );
END;
$$;

REVOKE ALL ON FUNCTION public.historical_commission_snapshot_amount(uuid, uuid, numeric, timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.historical_commission_snapshot_amount(uuid, uuid, numeric, timestamptz)
  TO postgres;
REVOKE ALL ON FUNCTION public.confirm_historical_order(jsonb) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.confirm_historical_order(jsonb) TO authenticated;
REVOKE ALL ON FUNCTION public.admin_stats_seller_earnings(date, date) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_stats_seller_earnings(date, date) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
