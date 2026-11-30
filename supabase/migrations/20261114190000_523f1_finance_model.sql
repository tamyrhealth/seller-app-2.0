-- 5.23F.1: commission period = sale date; missing_rate restore; expense period fields.
-- Does not activate WAC. Does not rewrite confirm_order. Does not duplicate finance tables.
-- Do not apply on Production.

BEGIN;

INSERT INTO public.finance_expense_categories (code, sort_order) VALUES
  ('comms', 65),
  ('services', 66)
ON CONFLICT (code) DO NOTHING;

ALTER TABLE public.finance_expenses
  ADD COLUMN IF NOT EXISTS paid_at date,
  ADD COLUMN IF NOT EXISTS period_start date,
  ADD COLUMN IF NOT EXISTS period_end date,
  ADD COLUMN IF NOT EXISTS is_recurring boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS campaign_name text;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'finance_expenses_period_chk'
  ) THEN
    ALTER TABLE public.finance_expenses
      ADD CONSTRAINT finance_expenses_period_chk
      CHECK (
        (period_start IS NULL AND period_end IS NULL)
        OR (period_start IS NOT NULL AND period_end IS NOT NULL AND period_end >= period_start)
      );
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.finance_expense_to_json(p_row public.finance_expenses)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
  SELECT jsonb_build_object(
    'id', p_row.id,
    'expense_date', p_row.expense_date,
    'paid_at', p_row.paid_at,
    'period_start', p_row.period_start,
    'period_end', p_row.period_end,
    'is_recurring', p_row.is_recurring,
    'campaign_name', p_row.campaign_name,
    'category', p_row.category,
    'amount', p_row.amount,
    'city_id', p_row.city_id,
    'comment', p_row.comment,
    'created_by', p_row.created_by,
    'created_at', p_row.created_at,
    'updated_at', p_row.updated_at,
    'operation_id', p_row.operation_id,
    'deleted_at', p_row.deleted_at,
    'deleted_by', p_row.deleted_by
  );
$$;

DROP FUNCTION IF EXISTS public.admin_finance_expense_create(uuid, date, text, numeric, uuid, text);
DROP FUNCTION IF EXISTS public.admin_finance_expense_update(uuid, date, text, numeric, uuid, text);

CREATE OR REPLACE FUNCTION public.admin_finance_expense_create(
  p_operation_id uuid,
  p_expense_date date,
  p_category text,
  p_amount numeric,
  p_city_id uuid DEFAULT NULL,
  p_comment text DEFAULT NULL,
  p_paid_at date DEFAULT NULL,
  p_period_start date DEFAULT NULL,
  p_period_end date DEFAULT NULL,
  p_is_recurring boolean DEFAULT false,
  p_campaign_name text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_existing public.finance_expenses%ROWTYPE;
  v_row public.finance_expenses%ROWTYPE;
  v_comment text;
  v_campaign text;
  v_amount numeric(12,2);
BEGIN
  v_uid := public.finance_require_active_admin();
  IF p_operation_id IS NULL OR p_expense_date IS NULL OR p_category IS NULL THEN
    RAISE EXCEPTION 'Invalid finance expense payload';
  END IF;
  v_amount := round(COALESCE(p_amount, 0), 2);
  IF v_amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than 0';
  END IF;
  v_comment := NULLIF(btrim(COALESCE(p_comment, '')), '');
  v_campaign := NULLIF(btrim(COALESCE(p_campaign_name, '')), '');
  IF (p_period_start IS NULL) <> (p_period_end IS NULL) THEN
    RAISE EXCEPTION 'Expense service period requires start and end';
  END IF;
  IF p_period_start IS NOT NULL AND p_period_end < p_period_start THEN
    RAISE EXCEPTION 'Expense service period is invalid';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.finance_expense_categories c WHERE c.code = p_category
  ) THEN
    RAISE EXCEPTION 'Unknown finance expense category';
  END IF;
  IF p_city_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.cities c WHERE c.id = p_city_id
  ) THEN
    RAISE EXCEPTION 'City not found';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('finance_expense'), hashtext(p_operation_id::text));

  SELECT * INTO v_existing
  FROM public.finance_expenses
  WHERE operation_id = p_operation_id;
  IF FOUND THEN
    IF v_existing.created_by IS DISTINCT FROM v_uid
       OR v_existing.expense_date IS DISTINCT FROM p_expense_date
       OR v_existing.category IS DISTINCT FROM p_category
       OR v_existing.amount IS DISTINCT FROM v_amount
       OR v_existing.city_id IS DISTINCT FROM p_city_id
       OR v_existing.comment IS DISTINCT FROM v_comment
       OR v_existing.paid_at IS DISTINCT FROM p_paid_at
       OR v_existing.period_start IS DISTINCT FROM p_period_start
       OR v_existing.period_end IS DISTINCT FROM p_period_end
       OR v_existing.is_recurring IS DISTINCT FROM COALESCE(p_is_recurring, false)
       OR v_existing.campaign_name IS DISTINCT FROM v_campaign THEN
      RAISE EXCEPTION 'Idempotency key reused with a different payload';
    END IF;
    RETURN public.finance_expense_to_json(v_existing);
  END IF;

  BEGIN
    INSERT INTO public.finance_expenses (
      expense_date, category, amount, city_id, comment, created_by, operation_id,
      paid_at, period_start, period_end, is_recurring, campaign_name
    ) VALUES (
      p_expense_date, p_category, v_amount, p_city_id, v_comment, v_uid, p_operation_id,
      p_paid_at, p_period_start, p_period_end, COALESCE(p_is_recurring, false), v_campaign
    )
    RETURNING * INTO v_row;
  EXCEPTION
    WHEN unique_violation THEN
      SELECT * INTO v_existing
      FROM public.finance_expenses
      WHERE operation_id = p_operation_id;
      IF NOT FOUND
         OR v_existing.created_by IS DISTINCT FROM v_uid
         OR v_existing.expense_date IS DISTINCT FROM p_expense_date
         OR v_existing.category IS DISTINCT FROM p_category
         OR v_existing.amount IS DISTINCT FROM v_amount
         OR v_existing.city_id IS DISTINCT FROM p_city_id
         OR v_existing.comment IS DISTINCT FROM v_comment
         OR v_existing.paid_at IS DISTINCT FROM p_paid_at
         OR v_existing.period_start IS DISTINCT FROM p_period_start
         OR v_existing.period_end IS DISTINCT FROM p_period_end
         OR v_existing.is_recurring IS DISTINCT FROM COALESCE(p_is_recurring, false)
         OR v_existing.campaign_name IS DISTINCT FROM v_campaign THEN
        RAISE EXCEPTION 'Idempotency key reused with a different payload';
      END IF;
      RETURN public.finance_expense_to_json(v_existing);
  END;

  INSERT INTO public.finance_expense_events (expense_id, action, actor_id, before_row, after_row)
  VALUES (v_row.id, 'create', v_uid, NULL, public.finance_expense_to_json(v_row));

  RETURN public.finance_expense_to_json(v_row);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_finance_expense_update(
  p_id uuid,
  p_expense_date date,
  p_category text,
  p_amount numeric,
  p_city_id uuid DEFAULT NULL,
  p_comment text DEFAULT NULL,
  p_paid_at date DEFAULT NULL,
  p_period_start date DEFAULT NULL,
  p_period_end date DEFAULT NULL,
  p_is_recurring boolean DEFAULT false,
  p_campaign_name text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_before public.finance_expenses%ROWTYPE;
  v_row public.finance_expenses%ROWTYPE;
  v_comment text;
  v_campaign text;
  v_amount numeric(12,2);
BEGIN
  v_uid := public.finance_require_active_admin();
  IF p_id IS NULL OR p_expense_date IS NULL OR p_category IS NULL THEN
    RAISE EXCEPTION 'Invalid finance expense payload';
  END IF;
  v_amount := round(COALESCE(p_amount, 0), 2);
  IF v_amount <= 0 THEN
    RAISE EXCEPTION 'Amount must be greater than 0';
  END IF;
  v_comment := NULLIF(btrim(COALESCE(p_comment, '')), '');
  v_campaign := NULLIF(btrim(COALESCE(p_campaign_name, '')), '');
  IF (p_period_start IS NULL) <> (p_period_end IS NULL) THEN
    RAISE EXCEPTION 'Expense service period requires start and end';
  END IF;
  IF p_period_start IS NOT NULL AND p_period_end < p_period_start THEN
    RAISE EXCEPTION 'Expense service period is invalid';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.finance_expense_categories c WHERE c.code = p_category
  ) THEN
    RAISE EXCEPTION 'Unknown finance expense category';
  END IF;
  IF p_city_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.cities c WHERE c.id = p_city_id
  ) THEN
    RAISE EXCEPTION 'City not found';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('finance_expense_row'), hashtext(p_id::text));

  SELECT * INTO v_before
  FROM public.finance_expenses
  WHERE id = p_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Finance expense not found';
  END IF;
  IF v_before.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Finance expense is deleted';
  END IF;

  UPDATE public.finance_expenses
  SET expense_date = p_expense_date,
      category = p_category,
      amount = v_amount,
      city_id = p_city_id,
      comment = v_comment,
      paid_at = p_paid_at,
      period_start = p_period_start,
      period_end = p_period_end,
      is_recurring = COALESCE(p_is_recurring, false),
      campaign_name = v_campaign,
      updated_at = now()
  WHERE id = p_id
  RETURNING * INTO v_row;

  INSERT INTO public.finance_expense_events (expense_id, action, actor_id, before_row, after_row)
  VALUES (v_row.id, 'update', v_uid, public.finance_expense_to_json(v_before), public.finance_expense_to_json(v_row));

  RETURN public.finance_expense_to_json(v_row);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_finance_expenses_list(
  p_from date,
  p_to date,
  p_city_id uuid DEFAULT NULL,
  p_include_deleted boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_rows jsonb;
BEGIN
  v_uid := public.finance_require_active_admin();
  IF p_from IS NULL OR p_to IS NULL THEN
    RAISE EXCEPTION 'Finance period is required';
  END IF;
  IF p_from > p_to THEN
    RAISE EXCEPTION 'Finance period is invalid';
  END IF;

  SELECT COALESCE(jsonb_agg(public.finance_expense_to_json(e) ORDER BY e.expense_date DESC, e.created_at DESC), '[]'::jsonb)
    INTO v_rows
  FROM public.finance_expenses e
  WHERE (
      (e.expense_date >= p_from AND e.expense_date <= p_to)
      OR (
        e.period_start IS NOT NULL
        AND e.period_end IS NOT NULL
        AND e.period_start <= p_to
        AND e.period_end >= p_from
      )
    )
    AND (p_city_id IS NULL OR e.city_id = p_city_id)
    AND (COALESCE(p_include_deleted, false) OR e.deleted_at IS NULL);

  RETURN jsonb_build_object('items', v_rows);
END;
$$;

CREATE OR REPLACE FUNCTION public.seller_ledger_recognized_at(p_row public.seller_ledger)
RETURNS timestamptz
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
  SELECT CASE
    WHEN p_row.order_id IS NULL THEN p_row.accrued_at
    ELSE COALESCE(
      (SELECT COALESCE(o.sold_at, o.created_at) FROM public.orders o WHERE o.id = p_row.order_id),
      p_row.accrued_at
    )
  END;
$$;

CREATE OR REPLACE FUNCTION public.seller_ledger_protect()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Seller ledger is append-only';
  END IF;
  IF current_setting('app.seller_ledger_missing_rate_restore', true) = '1' THEN
    IF OLD.entry_type IS DISTINCT FROM 'accrual'
       OR OLD.missing_rate IS NOT TRUE
       OR OLD.amount <> 0
       OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.seller_id IS DISTINCT FROM OLD.seller_id
       OR NEW.operation_id IS DISTINCT FROM OLD.operation_id
       OR NEW.entry_type IS DISTINCT FROM OLD.entry_type
       OR NEW.order_id IS DISTINCT FROM OLD.order_id
       OR NEW.order_item_id IS DISTINCT FROM OLD.order_item_id
       OR NEW.product_id IS DISTINCT FROM OLD.product_id
       OR NEW.qty IS DISTINCT FROM OLD.qty
       OR NEW.reversal_of IS DISTINCT FROM OLD.reversal_of
       OR NEW.goods_issue_id IS DISTINCT FROM OLD.goods_issue_id
       OR NEW.accrued_at IS DISTINCT FROM OLD.accrued_at
       OR NEW.created_at IS DISTINCT FROM OLD.created_at
       OR NEW.missing_rate IS NOT FALSE
       OR NEW.unit_rate_snapshot IS NULL
       OR NEW.amount <= 0 THEN
      RAISE EXCEPTION 'Seller ledger missing_rate restore payload is invalid';
    END IF;
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Seller ledger is append-only';
END;
$$;

CREATE TABLE IF NOT EXISTS public.seller_missing_rate_restore_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  operation_id uuid NOT NULL,
  ledger_id uuid NOT NULL REFERENCES public.seller_ledger(id) ON DELETE RESTRICT,
  actor_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  before_row jsonb NOT NULL,
  after_row jsonb NOT NULL,
  CONSTRAINT seller_missing_rate_restore_operation_key UNIQUE (operation_id, ledger_id)
);

ALTER TABLE public.seller_missing_rate_restore_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.seller_missing_rate_restore_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.seller_missing_rate_restore_events FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON TABLE public.seller_missing_rate_restore_events TO service_role;

CREATE OR REPLACE FUNCTION public.admin_seller_missing_rate_restore_preview(p_limit integer DEFAULT 100)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_limit integer;
  v_items jsonb;
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  v_limit := GREATEST(1, LEAST(COALESCE(p_limit, 100), 200));
  SELECT COALESCE(jsonb_agg(x.row ORDER BY x.accrued_at DESC), '[]'::jsonb)
    INTO v_items
  FROM (
    SELECT
      l.accrued_at,
      jsonb_build_object(
        'ledger_id', l.id,
        'order_id', l.order_id,
        'order_item_id', l.order_item_id,
        'order_number', o.order_number,
        'seller_id', l.seller_id,
        'seller_name', p.display_name,
        'product_id', l.product_id,
        'product_name', pr.name,
        'qty', l.qty,
        'accrued_at', l.accrued_at,
        'sale_at', public.seller_ledger_recognized_at(l),
        'current_amount', l.amount,
        'missing_rate', l.missing_rate,
        'proposed_rate', r.unit_rate,
        'proposed_plan_id', r.plan_id,
        'proposed_amount', CASE WHEN COALESCE(r.missing_rate, true) THEN NULL ELSE round(l.qty * r.unit_rate, 2) END,
        'restorable', (NOT COALESCE(r.missing_rate, true) AND NOT EXISTS (
          SELECT 1 FROM public.seller_ledger rev WHERE rev.reversal_of = l.id
        ))
      ) AS row
    FROM public.seller_ledger l
    JOIN public.orders o ON o.id = l.order_id
    JOIN public.profiles p ON p.id = l.seller_id
    LEFT JOIN public.products pr ON pr.id = l.product_id
    LEFT JOIN LATERAL public.seller_resolve_unit_rate(
      l.seller_id,
      l.product_id,
      public.seller_ledger_recognized_at(l)
    ) r ON true
    WHERE l.entry_type = 'accrual'
      AND l.missing_rate
      AND l.amount = 0
      AND NOT EXISTS (SELECT 1 FROM public.seller_ledger rev WHERE rev.reversal_of = l.id)
    ORDER BY l.accrued_at DESC
    LIMIT v_limit
  ) x;
  RETURN jsonb_build_object('items', v_items, 'actor_id', v_uid);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_seller_missing_rate_restore(p_operation_id uuid, p_ledger_ids uuid[])
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_id uuid;
  v_row public.seller_ledger%ROWTYPE;
  v_rate numeric;
  v_plan uuid;
  v_missing boolean;
  v_amount numeric(12,2);
  v_updated integer := 0;
  v_skipped integer := 0;
  v_before jsonb;
BEGIN
  v_uid := public.seller_commission_require_active_admin();
  IF p_operation_id IS NULL THEN
    RAISE EXCEPTION 'Operation id is required';
  END IF;
  IF p_ledger_ids IS NULL OR cardinality(p_ledger_ids) = 0 THEN
    RAISE EXCEPTION 'Ledger ids are required';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('seller_missing_rate_restore'), hashtext(p_operation_id::text));
  PERFORM set_config('app.seller_ledger_missing_rate_restore', '1', true);

  FOREACH v_id IN ARRAY p_ledger_ids LOOP
    SELECT * INTO v_row FROM public.seller_ledger WHERE id = v_id FOR UPDATE;
    IF NOT FOUND
       OR v_row.entry_type IS DISTINCT FROM 'accrual'
       OR EXISTS (SELECT 1 FROM public.seller_ledger rev WHERE rev.reversal_of = v_row.id) THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    IF v_row.missing_rate IS NOT TRUE OR v_row.amount <> 0 THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    SELECT r.unit_rate, r.plan_id, r.missing_rate
      INTO v_rate, v_plan, v_missing
    FROM public.seller_resolve_unit_rate(
      v_row.seller_id,
      v_row.product_id,
      public.seller_ledger_recognized_at(v_row)
    ) r;
    IF COALESCE(v_missing, true) OR v_rate IS NULL THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    v_amount := round(v_row.qty * v_rate, 2);
    IF v_amount <= 0 THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    v_before := public.seller_ledger_to_json(v_row);
    UPDATE public.seller_ledger
    SET amount = v_amount,
        unit_rate_snapshot = v_rate,
        plan_id = v_plan,
        missing_rate = false,
        actor_id = v_uid,
        comment = NULLIF(btrim(COALESCE(comment, '') || ' [missing-rate-restore]'), '')
    WHERE id = v_row.id
    RETURNING * INTO v_row;
    INSERT INTO public.seller_missing_rate_restore_events (
      operation_id, ledger_id, actor_id, before_row, after_row
    ) VALUES (
      p_operation_id, v_row.id, v_uid, v_before, public.seller_ledger_to_json(v_row)
    )
    ON CONFLICT (operation_id, ledger_id) DO NOTHING;
    v_updated := v_updated + 1;
  END LOOP;

  RETURN jsonb_build_object(
    'updated', v_updated,
    'skipped', v_skipped,
    'operation_id', p_operation_id
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_finance_seller_pnl(p_from date, p_to date)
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
  v_accrued numeric(12,2) := 0;
  v_reversed_signed numeric(12,2) := 0;
  v_missing_rate_count integer := 0;
  v_unpaid_debt numeric(12,2) := 0;
  v_adj_signed numeric(12,2) := 0;
  v_adj_positive numeric(12,2) := 0;
  v_adj_negative numeric(12,2) := 0;
  v_adj_count integer := 0;
  v_cash_payout numeric(12,2) := 0;
  v_cash_advance numeric(12,2) := 0;
  v_ledger_goods numeric(12,2) := 0;
  v_balance_end numeric(12,2) := 0;
  v_goods_credit numeric(12,2) := 0;
  v_goods_cogs numeric(12,2) := 0;
  v_goods_issue_count integer := 0;
  v_goods_return_count integer := 0;
  v_goods_unknown integer := 0;
  v_goods_zero_cost_lines integer := 0;
  v_settlement_credit numeric(12,2) := 0;
  v_advance_credit numeric(12,2) := 0;
  v_payout_manual numeric(12,2) := 0;
  v_payout_manual_count integer := 0;
  v_payout_legacy numeric(12,2) := 0;
  v_payout_legacy_count integer := 0;
  v_payout_dup numeric(12,2) := 0;
  v_payout_dup_count integer := 0;
  v_payout_unclass numeric(12,2) := 0;
  v_payout_unclass_count integer := 0;
  v_cutover date;
  v_ledger_delta numeric(12,2) := 0;
  v_goods_consistent boolean := true;
  v_reversed_abs numeric(12,2) := 0;
  v_commission_net numeric(12,2) := 0;
  v_by_city jsonb := '[]'::jsonb;
BEGIN
  v_uid := public.finance_require_active_admin();
  IF p_from IS NULL OR p_to IS NULL THEN
    RAISE EXCEPTION 'Finance period is required';
  END IF;
  IF p_from > p_to THEN
    RAISE EXCEPTION 'Finance period is invalid';
  END IF;

  v_from := p_from::timestamp AT TIME ZONE 'Asia/Almaty';
  v_to_excl := (p_to + 1)::timestamp AT TIME ZONE 'Asia/Almaty';

  SELECT
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'accrual' AND NOT COALESCE(l.missing_rate, false)), 0)::numeric(12,2),
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'reversal'), 0)::numeric(12,2),
    COALESCE(COUNT(*) FILTER (WHERE l.entry_type = 'accrual' AND l.missing_rate), 0)::integer,
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'adjustment'), 0)::numeric(12,2),
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'adjustment' AND l.amount > 0), 0)::numeric(12,2),
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'adjustment' AND l.amount < 0), 0)::numeric(12,2),
    COALESCE(COUNT(*) FILTER (WHERE l.entry_type = 'adjustment'), 0)::integer,
    COALESCE(-SUM(l.amount) FILTER (WHERE l.entry_type = 'cash_payout'), 0)::numeric(12,2),
    COALESCE(-SUM(l.amount) FILTER (WHERE l.entry_type = 'cash_advance'), 0)::numeric(12,2),
    COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type IN ('goods_issue', 'goods_reversal')), 0)::numeric(12,2)
    INTO
      v_accrued,
      v_reversed_signed,
      v_missing_rate_count,
      v_adj_signed,
      v_adj_positive,
      v_adj_negative,
      v_adj_count,
      v_cash_payout,
      v_cash_advance,
      v_ledger_goods
  FROM public.seller_ledger l
  WHERE public.seller_ledger_recognized_at(l) >= v_from
    AND public.seller_ledger_recognized_at(l) < v_to_excl;

  SELECT COALESCE(jsonb_agg(c.row ORDER BY c.city_id NULLS LAST), '[]'::jsonb)
    INTO v_by_city
  FROM (
    SELECT
      o.city_id,
      jsonb_build_object(
        'city_id', o.city_id,
        'accrued', COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'accrual' AND NOT COALESCE(l.missing_rate, false)), 0)::numeric(12,2),
        'reversed', COALESCE(-SUM(l.amount) FILTER (WHERE l.entry_type = 'reversal'), 0)::numeric(12,2),
        'missing_rate_count', COALESCE(COUNT(*) FILTER (WHERE l.entry_type = 'accrual' AND l.missing_rate), 0)::integer
      ) AS row
    FROM public.seller_ledger l
    JOIN public.orders o ON o.id = l.order_id
    WHERE public.seller_ledger_recognized_at(l) >= v_from
      AND public.seller_ledger_recognized_at(l) < v_to_excl
      AND l.entry_type IN ('accrual', 'reversal')
    GROUP BY o.city_id
  ) c;

  SELECT COALESCE(SUM(l.amount), 0)::numeric(12,2)
    INTO v_balance_end
  FROM public.seller_ledger l
  WHERE public.seller_ledger_recognized_at(l) < v_to_excl;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns c
    WHERE c.table_schema = 'public' AND c.table_name = 'orders' AND c.column_name = 'is_debt'
  ) AND EXISTS (
    SELECT 1 FROM information_schema.columns c
    WHERE c.table_schema = 'public' AND c.table_name = 'orders' AND c.column_name = 'debt_status'
  ) THEN
    SELECT COALESCE(SUM(l.amount), 0)::numeric(12,2)
      INTO v_unpaid_debt
    FROM public.seller_ledger l
    JOIN public.orders o ON o.id = l.order_id
    WHERE l.entry_type = 'accrual'
      AND public.seller_ledger_recognized_at(l) >= v_from
      AND public.seller_ledger_recognized_at(l) < v_to_excl
      AND COALESCE(o.is_debt, false)
      AND COALESCE(o.debt_status, '') IS DISTINCT FROM 'paid';
  ELSIF EXISTS (
    SELECT 1 FROM information_schema.columns c
    WHERE c.table_schema = 'public' AND c.table_name = 'orders' AND c.column_name = 'is_debt'
  ) THEN
    SELECT COALESCE(SUM(l.amount), 0)::numeric(12,2)
      INTO v_unpaid_debt
    FROM public.seller_ledger l
    JOIN public.orders o ON o.id = l.order_id
    WHERE l.entry_type = 'accrual'
      AND public.seller_ledger_recognized_at(l) >= v_from
      AND public.seller_ledger_recognized_at(l) < v_to_excl
      AND COALESCE(o.is_debt, false);
  END IF;

  SELECT
    COALESCE(SUM(
      CASE WHEN g.reversal_of IS NULL THEN g.credit_amount ELSE -g.credit_amount END
    ), 0)::numeric(12,2),
    COALESCE(SUM(
      CASE
        WHEN g.reversal_of IS NULL THEN COALESCE(x.cogs_known, 0)
        ELSE -COALESCE(x.cogs_known, 0)
      END
    ), 0)::numeric(12,2),
    COALESCE(COUNT(*) FILTER (WHERE g.reversal_of IS NULL), 0)::integer,
    COALESCE(COUNT(*) FILTER (WHERE g.reversal_of IS NOT NULL), 0)::integer,
    COALESCE(SUM(x.unknown_lines), 0)::integer,
    COALESCE(SUM(x.zero_cost_lines), 0)::integer,
    COALESCE(SUM(
      CASE
        WHEN g.reversal_of IS NULL AND COALESCE(g.issue_kind, 'settlement') IS DISTINCT FROM 'advance'
          THEN g.credit_amount
        WHEN g.reversal_of IS NOT NULL AND COALESCE(g.issue_kind, 'settlement') IS DISTINCT FROM 'advance'
          THEN -g.credit_amount
        ELSE 0
      END
    ), 0)::numeric(12,2),
    COALESCE(SUM(
      CASE
        WHEN g.reversal_of IS NULL AND g.issue_kind = 'advance' THEN g.credit_amount
        WHEN g.reversal_of IS NOT NULL AND g.issue_kind = 'advance' THEN -g.credit_amount
        ELSE 0
      END
    ), 0)::numeric(12,2)
    INTO
      v_goods_credit,
      v_goods_cogs,
      v_goods_issue_count,
      v_goods_return_count,
      v_goods_unknown,
      v_goods_zero_cost_lines,
      v_settlement_credit,
      v_advance_credit
  FROM public.seller_goods_issues g
  LEFT JOIN LATERAL (
    SELECT
      COALESCE(SUM(round(i.qty * i.cost_price_snapshot, 2)) FILTER (WHERE i.cost_price_snapshot IS NOT NULL), 0)::numeric(12,2)
        AS cogs_known,
      COUNT(*) FILTER (WHERE i.cost_price_snapshot IS NULL)::integer AS unknown_lines,
      COUNT(*) FILTER (WHERE i.cost_price_snapshot IS NOT NULL AND i.cost_price_snapshot = 0)::integer AS zero_cost_lines
    FROM public.seller_goods_issue_items i
    WHERE i.issue_id = g.id
  ) x ON true
  WHERE g.created_at >= v_from
    AND g.created_at < v_to_excl;

  v_ledger_delta := round((v_goods_credit + v_ledger_goods)::numeric, 2);
  v_goods_consistent := abs(v_ledger_delta) < 0.005;

  SELECT (MIN(l.accrued_at) AT TIME ZONE 'Asia/Almaty')::date
    INTO v_cutover
  FROM public.seller_ledger l;

  IF to_regclass('public.finance_expenses') IS NOT NULL THEN
    SELECT
      COALESCE(SUM(x.amount), 0)::numeric(12,2),
      COALESCE(COUNT(*), 0)::integer,
      COALESCE(SUM(x.amount) FILTER (WHERE x.class = 'legacy_opex'), 0)::numeric(12,2),
      COALESCE(COUNT(*) FILTER (WHERE x.class = 'legacy_opex'), 0)::integer,
      COALESCE(SUM(x.amount) FILTER (WHERE x.class = 'settlement_duplicate'), 0)::numeric(12,2),
      COALESCE(COUNT(*) FILTER (WHERE x.class = 'settlement_duplicate'), 0)::integer,
      COALESCE(SUM(x.amount) FILTER (WHERE x.class = 'unclassified'), 0)::numeric(12,2),
      COALESCE(COUNT(*) FILTER (WHERE x.class = 'unclassified'), 0)::integer
      INTO
        v_payout_manual,
        v_payout_manual_count,
        v_payout_legacy,
        v_payout_legacy_count,
        v_payout_dup,
        v_payout_dup_count,
        v_payout_unclass,
        v_payout_unclass_count
    FROM (
      SELECT e.amount::numeric(12,2) AS amount,
             CASE
               WHEN e.operation_id IS NOT NULL AND EXISTS (
                 SELECT 1 FROM public.seller_ledger l
                 WHERE l.operation_id = e.operation_id
                   AND l.entry_type IN ('cash_payout', 'cash_advance')
               ) THEN 'settlement_duplicate'
               WHEN e.comment IS NOT NULL AND e.comment ILIKE '%[ledger-settlement]%' THEN 'settlement_duplicate'
               WHEN v_cutover IS NULL OR e.expense_date < v_cutover THEN 'legacy_opex'
               ELSE 'unclassified'
             END AS class
      FROM public.finance_expenses e
      WHERE e.category = 'seller_payout'
        AND e.expense_date >= p_from
        AND e.expense_date <= p_to
        AND e.deleted_at IS NULL
    ) x;
  END IF;

  v_reversed_abs := round((-v_reversed_signed)::numeric, 2);
  v_commission_net := round((v_accrued - v_reversed_abs)::numeric, 2);

  RETURN jsonb_build_object(
    'actor_id', v_uid,
    'period', jsonb_build_object(
      'from', to_jsonb(p_from),
      'to', to_jsonb(p_to),
      'timezone', 'Asia/Almaty',
      'from_ts', to_jsonb(v_from),
      'to_exclusive_ts', to_jsonb(v_to_excl)
    ),
    'commissions', jsonb_build_object(
      'accrued', v_accrued,
      'reversed', v_reversed_abs,
      'reversed_signed', v_reversed_signed,
      'net_expense', v_commission_net,
      'missing_rate_count', v_missing_rate_count,
      'unpaid_debt_accrued', v_unpaid_debt,
      'by_city', v_by_city
    ),
    'adjustments', jsonb_build_object(
      'signed', v_adj_signed,
      'positive', v_adj_positive,
      'negative', v_adj_negative,
      'count', v_adj_count,
      'classified', false,
      'include_in_commission_expense', false
    ),
    'goods', jsonb_build_object(
      'credit', v_goods_credit,
      'cogs', v_goods_cogs,
      'cogs_complete', v_goods_unknown = 0,
      'unknown_cost_line_count', v_goods_unknown,
      'zero_cost_line_count', v_goods_zero_cost_lines,
      'issue_count', v_goods_issue_count,
      'return_count', v_goods_return_count,
      'settlement_credit', v_settlement_credit,
      'advance_credit', v_advance_credit,
      'credit_is_revenue', false,
      'ledger_goods_signed', v_ledger_goods,
      'ledger_delta', v_ledger_delta,
      'ledger_consistent', v_goods_consistent
    ),
    'cash', jsonb_build_object(
      'payout', v_cash_payout,
      'advance', v_cash_advance,
      'include_in_pnl', false
    ),
    'liability', jsonb_build_object(
      'balance_end', v_balance_end
    ),
    'manual_seller_payout', jsonb_build_object(
      'amount', v_payout_manual,
      'count', v_payout_manual_count,
      'legacy_opex_amount', v_payout_legacy,
      'legacy_opex_count', v_payout_legacy_count,
      'settlement_duplicate_amount', v_payout_dup,
      'settlement_duplicate_count', v_payout_dup_count,
      'unclassified_amount', v_payout_unclass,
      'unclassified_count', v_payout_unclass_count,
      'cutover_date', to_jsonb(v_cutover)
    ),
    'pnl', jsonb_build_object(
      'commission_accrued', v_accrued,
      'commission_reversed', v_reversed_abs,
      'goods_cogs', v_goods_cogs,
      'goods_credit', v_goods_credit,
      'seller_compensation_net', round((v_commission_net + v_goods_cogs - v_goods_credit)::numeric, 2),
      'adjustments_excluded_signed', v_adj_signed,
      'cash_excluded', true,
      'goods_credit_is_not_revenue', true
    )
  );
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

  SELECT COALESCE(
    jsonb_agg(s.row ORDER BY s.seller_id),
    '[]'::jsonb
  )
    INTO v_sellers
  FROM (
    SELECT
      l.seller_id,
      jsonb_build_object(
        'seller_id', l.seller_id,
        'accrued', COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'accrual' AND NOT COALESCE(l.missing_rate, false)), 0)::numeric(12,2),
        'reversed', COALESCE(-SUM(l.amount) FILTER (WHERE l.entry_type = 'reversal'), 0)::numeric(12,2),
        'earned', (
          COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'accrual' AND NOT COALESCE(l.missing_rate, false)), 0)
          + COALESCE(SUM(l.amount) FILTER (WHERE l.entry_type = 'reversal'), 0)
        )::numeric(12,2),
        'missing_rate_count', COALESCE(COUNT(*) FILTER (WHERE l.entry_type = 'accrual' AND l.missing_rate), 0)::integer
      ) AS row
    FROM public.seller_ledger l
    WHERE public.seller_ledger_recognized_at(l) >= v_from
      AND public.seller_ledger_recognized_at(l) < v_to_excl
      AND l.entry_type IN ('accrual', 'reversal')
    GROUP BY l.seller_id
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

REVOKE ALL ON FUNCTION public.finance_expense_to_json(public.finance_expenses) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_finance_expense_create(uuid, date, text, numeric, uuid, text, date, date, date, boolean, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_finance_expense_update(uuid, date, text, numeric, uuid, text, date, date, date, boolean, text) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_finance_expenses_list(date, date, uuid, boolean) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.seller_ledger_recognized_at(public.seller_ledger) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_seller_missing_rate_restore_preview(integer) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_seller_missing_rate_restore(uuid, uuid[]) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_finance_seller_pnl(date, date) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_stats_seller_earnings(date, date) FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.admin_finance_expense_create(uuid, date, text, numeric, uuid, text, date, date, date, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_expense_update(uuid, date, text, numeric, uuid, text, date, date, date, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_expenses_list(date, date, uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_seller_missing_rate_restore_preview(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_seller_missing_rate_restore(uuid, uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_finance_seller_pnl(date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_stats_seller_earnings(date, date) TO authenticated;

COMMIT;
