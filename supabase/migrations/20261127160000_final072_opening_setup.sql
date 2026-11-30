-- FINAL-07.2: operations_mode SETUP/ACTIVE/legacy + opening drafts + activation.
-- Default operations_mode = legacy (do not auto-SETUP existing DBs).
-- Isolate apply: supabase/run_final072_opening_setup.sql
-- Does not REPLACE confirm_order / confirm_order__session_body.

BEGIN;

ALTER TABLE public.accounting_settings
  ADD COLUMN IF NOT EXISTS operations_mode text NOT NULL DEFAULT 'legacy';

ALTER TABLE public.accounting_settings
  DROP CONSTRAINT IF EXISTS accounting_settings_operations_mode_chk;
ALTER TABLE public.accounting_settings
  ADD CONSTRAINT accounting_settings_operations_mode_chk
  CHECK (operations_mode = ANY (ARRAY['legacy'::text, 'setup'::text, 'active'::text]));

ALTER TABLE public.accounting_settings
  ADD COLUMN IF NOT EXISTS operations_activated_at timestamptz;
ALTER TABLE public.accounting_settings
  ADD COLUMN IF NOT EXISTS operations_activated_by uuid;
ALTER TABLE public.accounting_settings
  ADD COLUMN IF NOT EXISTS setup_ack jsonb NOT NULL DEFAULT '{}'::jsonb;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS is_opening boolean NOT NULL DEFAULT false;
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS opening_kind text;
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS historical_linked_opening_id uuid;

ALTER TABLE public.stock_transfers
  ADD COLUMN IF NOT EXISTS is_opening boolean NOT NULL DEFAULT false;

ALTER TABLE public.seller_ledger
  ADD COLUMN IF NOT EXISTS is_opening boolean NOT NULL DEFAULT false;

DO $$
BEGIN
  ALTER TABLE public.order_payments DROP CONSTRAINT IF EXISTS order_payments_kind_chk;
  ALTER TABLE public.order_payments
    ADD CONSTRAINT order_payments_kind_chk
    CHECK (kind = ANY (ARRAY['receipt'::text, 'refund'::text, 'reversal'::text, 'prior_opening'::text]));
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

CREATE TABLE IF NOT EXISTS public.opening_stock_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  city_id uuid NOT NULL REFERENCES public.cities(id) ON DELETE RESTRICT,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  qty numeric(12,3) NOT NULL CHECK (qty >= 0),
  unit_cost numeric(14,6),
  note text,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid,
  UNIQUE (city_id, product_id)
);

CREATE TABLE IF NOT EXISTS public.opening_debt_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  city_id uuid NOT NULL REFERENCES public.cities(id) ON DELETE RESTRICT,
  customer_name text,
  customer_phone text,
  original_at date,
  original_sum numeric(12,2) NOT NULL CHECK (original_sum >= 0),
  paid_before numeric(12,2) NOT NULL DEFAULT 0 CHECK (paid_before >= 0),
  remainder numeric(12,2) NOT NULL CHECK (remainder >= 0),
  due_at date,
  comment text,
  items jsonb NOT NULL DEFAULT '[]'::jsonb,
  applied_order_id uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid,
  CONSTRAINT opening_debt_paid_chk CHECK (paid_before <= original_sum),
  CONSTRAINT opening_debt_remain_chk CHECK (remainder = round(original_sum - paid_before, 2))
);

CREATE TABLE IF NOT EXISTS public.opening_preorder_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  city_id uuid NOT NULL REFERENCES public.cities(id) ON DELETE RESTRICT,
  customer_name text,
  customer_phone text,
  original_at date,
  pickup_date date,
  original_sum numeric(12,2) NOT NULL CHECK (original_sum >= 0),
  paid_before numeric(12,2) NOT NULL DEFAULT 0 CHECK (paid_before >= 0),
  remainder numeric(12,2) NOT NULL CHECK (remainder >= 0),
  payment_status text NOT NULL DEFAULT 'unpaid',
  comment text,
  items jsonb NOT NULL DEFAULT '[]'::jsonb,
  applied_order_id uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid,
  CONSTRAINT opening_preorder_paid_chk CHECK (paid_before <= original_sum),
  CONSTRAINT opening_preorder_remain_chk CHECK (remainder = round(original_sum - paid_before, 2))
);

CREATE TABLE IF NOT EXISTS public.opening_seller_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT UNIQUE,
  payable_to_seller numeric(12,2) NOT NULL DEFAULT 0,
  seller_owes_business numeric(12,2) NOT NULL DEFAULT 0,
  comment text,
  applied_operation_id uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid,
  CONSTRAINT opening_seller_nonneg_chk CHECK (payable_to_seller >= 0 AND seller_owes_business >= 0)
);

CREATE TABLE IF NOT EXISTS public.opening_transfer_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  from_city_id uuid NOT NULL REFERENCES public.cities(id) ON DELETE RESTRICT,
  to_city_id uuid NOT NULL REFERENCES public.cities(id) ON DELETE RESTRICT,
  sent_at date,
  already_off_source boolean NOT NULL DEFAULT true,
  comment text,
  items jsonb NOT NULL DEFAULT '[]'::jsonb,
  applied_transfer_id uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid,
  CONSTRAINT opening_transfer_cities_chk CHECK (from_city_id IS DISTINCT FROM to_city_id)
);

CREATE TABLE IF NOT EXISTS public.opening_activation_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_id uuid,
  activated_at timestamptz NOT NULL DEFAULT now(),
  summary jsonb NOT NULL,
  fingerprint text NOT NULL
);

ALTER TABLE public.opening_stock_drafts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.opening_debt_drafts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.opening_preorder_drafts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.opening_seller_drafts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.opening_transfer_drafts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.opening_activation_audit ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.opening_stock_drafts FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.opening_debt_drafts FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.opening_preorder_drafts FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.opening_seller_drafts FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.opening_transfer_drafts FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.opening_activation_audit FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.opening_stock_drafts TO service_role;
GRANT ALL ON TABLE public.opening_debt_drafts TO service_role;
GRANT ALL ON TABLE public.opening_preorder_drafts TO service_role;
GRANT ALL ON TABLE public.opening_seller_drafts TO service_role;
GRANT ALL ON TABLE public.opening_transfer_drafts TO service_role;
GRANT ALL ON TABLE public.opening_activation_audit TO service_role;

CREATE OR REPLACE FUNCTION public.operations_mode_current()
RETURNS text
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT COALESCE((SELECT operations_mode FROM public.accounting_settings WHERE id = true), 'legacy');
$$;

CREATE OR REPLACE FUNCTION public.operations_allow_operational()
RETURNS boolean
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_mode text;
  v_cut timestamptz;
BEGIN
  SELECT operations_mode, cutover_at
    INTO v_mode, v_cut
  FROM public.accounting_settings
  WHERE id = true;
  v_mode := COALESCE(v_mode, 'legacy');
  IF v_mode = 'legacy' THEN
    RETURN true;
  END IF;
  IF v_mode = 'setup' THEN
    RETURN false;
  END IF;
  IF v_mode = 'active' THEN
    RETURN v_cut IS NOT NULL AND now() >= v_cut;
  END IF;
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.require_setup_admin()
RETURNS uuid
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF to_regprocedure('public.assert_active_auth_session()') IS NOT NULL THEN
    PERFORM public.assert_active_auth_session();
  END IF;
  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  IF v_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'Only admin can manage opening setup';
  END IF;
  RETURN v_uid;
END;
$$;

CREATE OR REPLACE FUNCTION public.accounting_settings_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_setting('app.allow_cutover_change', true) = '1'
     OR current_setting('app.allow_setup_change', true) = '1' THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Accounting settings cannot be changed directly';
END;
$$;

CREATE OR REPLACE FUNCTION public.get_accounting_cutover()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_row public.accounting_settings%ROWTYPE;
  v_role text;
  v_locked boolean;
BEGIN
  SELECT * INTO v_row FROM public.accounting_settings WHERE id = true;
  IF v_row.id IS NULL THEN
    RETURN jsonb_build_object(
      'cutover_at', NULL, 'locked', false, 'can_edit', false,
      'operations_mode', 'legacy', 'operational_allowed', true
    );
  END IF;
  SELECT role INTO v_role FROM public.profiles WHERE id = auth.uid();
  v_locked := COALESCE(v_row.locked, false)
    OR (v_row.cutover_at IS NOT NULL AND now() >= v_row.cutover_at);
  RETURN jsonb_build_object(
    'cutover_at', v_row.cutover_at,
    'locked', v_locked,
    'can_edit', (v_role = 'admin' AND NOT v_locked),
    'operations_mode', COALESCE(v_row.operations_mode, 'legacy'),
    'operational_allowed', public.operations_allow_operational(),
    'operations_activated_at', v_row.operations_activated_at,
    'setup_ack', COALESCE(v_row.setup_ack, '{}'::jsonb)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_begin_setup()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_ops int;
  v_mode text;
BEGIN
  v_uid := public.require_setup_admin();
  SELECT operations_mode INTO v_mode FROM public.accounting_settings WHERE id = true FOR UPDATE;
  IF v_mode = 'active' THEN
    RAISE EXCEPTION 'Operations already activated';
  END IF;
  IF v_mode = 'setup' THEN
    RETURN public.get_accounting_cutover();
  END IF;
  SELECT count(*)::int INTO v_ops
  FROM public.orders
  WHERE status = 'confirmed'
    AND COALESCE(is_historical, false) = false
    AND COALESCE(is_opening, false) = false;
  IF v_ops > 0 THEN
    RAISE EXCEPTION 'Cannot enter SETUP: operational orders exist. Use a clean database.';
  END IF;
  PERFORM set_config('app.allow_setup_change', '1', true);
  UPDATE public.accounting_settings
     SET operations_mode = 'setup',
         updated_at = now(),
         updated_by = v_uid
   WHERE id = true;
  RETURN public.get_accounting_cutover();
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_setup_ack(p_ack jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_mode text;
BEGIN
  v_uid := public.require_setup_admin();
  SELECT operations_mode INTO v_mode FROM public.accounting_settings WHERE id = true FOR UPDATE;
  IF v_mode IS DISTINCT FROM 'setup' THEN
    RAISE EXCEPTION 'Setup acknowledgements only in SETUP';
  END IF;
  PERFORM set_config('app.allow_setup_change', '1', true);
  UPDATE public.accounting_settings
     SET setup_ack = COALESCE(p_ack, '{}'::jsonb),
         updated_at = now(),
         updated_by = v_uid
   WHERE id = true;
  RETURN public.get_accounting_cutover();
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_opening_stock_upsert(
  p_city_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_unit_cost numeric
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_mode text;
  v_qty numeric;
  v_cost numeric;
  v_old numeric;
  v_reserved numeric;
  v_on_all numeric;
  v_ledger numeric;
  v_new_value numeric;
  v_delta numeric;
  v_op uuid := gen_random_uuid();
BEGIN
  v_uid := public.require_setup_admin();
  SELECT operations_mode INTO v_mode FROM public.accounting_settings WHERE id = true;
  IF v_mode IS DISTINCT FROM 'setup' THEN
    RAISE EXCEPTION 'Opening stock only in SETUP';
  END IF;
  v_qty := round(COALESCE(p_qty, -1), 3);
  IF v_qty < 0 THEN
    RAISE EXCEPTION 'Quantity cannot be negative';
  END IF;
  IF v_qty > 0 AND p_unit_cost IS NULL THEN
    RAISE EXCEPTION 'Unit cost is required when quantity is greater than zero';
  END IF;
  IF p_unit_cost IS NOT NULL AND p_unit_cost < 0 THEN
    RAISE EXCEPTION 'Unit cost cannot be negative';
  END IF;
  v_cost := CASE WHEN v_qty = 0 THEN NULL ELSE round(p_unit_cost, 6) END;

  INSERT INTO public.opening_stock_drafts (city_id, product_id, qty, unit_cost, updated_at, updated_by)
  VALUES (p_city_id, p_product_id, v_qty, v_cost, now(), v_uid)
  ON CONFLICT (city_id, product_id) DO UPDATE
    SET qty = EXCLUDED.qty,
        unit_cost = EXCLUDED.unit_cost,
        updated_at = now(),
        updated_by = v_uid;

  PERFORM set_config('app.opening_apply', '1', true);
  PERFORM public.wac_enter_stock_op('adjust', ARRAY[p_product_id]);
  PERFORM public.inventory_lock_sku(p_city_id, p_product_id);
  SELECT qty_on_hand, qty_reserved INTO v_old, v_reserved
  FROM public.inventory
  WHERE city_id = p_city_id AND product_id = p_product_id
  FOR UPDATE;
  IF v_qty < COALESCE(v_reserved, 0) THEN
    RAISE EXCEPTION 'Cannot set qty below reserved';
  END IF;
  UPDATE public.inventory
     SET qty_on_hand = v_qty,
         updated_at = now()
   WHERE city_id = p_city_id AND product_id = p_product_id;

  IF round(COALESCE(v_old, 0), 3) IS DISTINCT FROM v_qty THEN
    INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note)
    VALUES (p_city_id, p_product_id, 'adjust', v_qty - COALESCE(v_old, 0), v_uid, 'opening_balance');
  END IF;

  SELECT COALESCE(sum(qty_on_hand), 0) INTO v_on_all
  FROM public.inventory WHERE product_id = p_product_id;
  SELECT inventory_value INTO v_ledger
  FROM public.product_cost_ledger WHERE product_id = p_product_id;
  v_new_value := CASE
    WHEN v_on_all <= 0 OR v_cost IS NULL THEN 0
    ELSE round(v_on_all * v_cost, 2)
  END;
  IF v_ledger IS NULL AND v_new_value > 0 THEN
    INSERT INTO public.product_cost_ledger (product_id, inventory_value, updated_at)
    VALUES (p_product_id, v_new_value, now());
    INSERT INTO public.product_cost_events (
      product_id, event_type, qty, unit_cost, value_delta, operation_id, actor_id, note
    ) VALUES (
      p_product_id, 'opening', v_on_all, v_cost, v_new_value, v_op, v_uid, 'opening_balance'
    );
  ELSIF v_ledger IS NOT NULL THEN
    v_delta := round(v_new_value - v_ledger, 2);
    IF v_delta IS DISTINCT FROM 0 THEN
      UPDATE public.product_cost_ledger
         SET inventory_value = v_new_value, updated_at = now()
       WHERE product_id = p_product_id;
      INSERT INTO public.product_cost_events (
        product_id, event_type, qty, unit_cost, value_delta, operation_id, actor_id, note
      ) VALUES (
        p_product_id, 'adjust', v_qty, v_cost, v_delta, v_op, v_uid, 'opening_balance'
      );
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'city_id', p_city_id,
    'product_id', p_product_id,
    'qty', v_qty,
    'unit_cost', v_cost,
    'qty_reserved', COALESCE(v_reserved, 0),
    'available', v_qty - COALESCE(v_reserved, 0)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_opening_debt_upsert(p_row jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_id uuid;
  v_orig numeric;
  v_paid numeric;
  v_rem numeric;
BEGIN
  v_uid := public.require_setup_admin();
  IF public.operations_mode_current() IS DISTINCT FROM 'setup' THEN
    RAISE EXCEPTION 'Opening debts only in SETUP';
  END IF;
  v_id := NULLIF(p_row->>'id', '')::uuid;
  v_orig := round(COALESCE((p_row->>'original_sum')::numeric, 0), 2);
  v_paid := round(COALESCE((p_row->>'paid_before')::numeric, 0), 2);
  v_rem := round(v_orig - v_paid, 2);
  IF v_orig < 0 OR v_paid < 0 OR v_rem < 0 THEN
    RAISE EXCEPTION 'Invalid opening debt amounts';
  END IF;
  IF v_id IS NULL THEN
    INSERT INTO public.opening_debt_drafts (
      seller_id, city_id, customer_name, customer_phone, original_at,
      original_sum, paid_before, remainder, due_at, comment, items, updated_by
    ) VALUES (
      (p_row->>'seller_id')::uuid,
      (p_row->>'city_id')::uuid,
      NULLIF(p_row->>'customer_name', ''),
      NULLIF(p_row->>'customer_phone', ''),
      NULLIF(p_row->>'original_at', '')::date,
      v_orig, v_paid, v_rem,
      NULLIF(p_row->>'due_at', '')::date,
      NULLIF(p_row->>'comment', ''),
      COALESCE(p_row->'items', '[]'::jsonb),
      v_uid
    ) RETURNING id INTO v_id;
  ELSE
    UPDATE public.opening_debt_drafts
       SET seller_id = (p_row->>'seller_id')::uuid,
           city_id = (p_row->>'city_id')::uuid,
           customer_name = NULLIF(p_row->>'customer_name', ''),
           customer_phone = NULLIF(p_row->>'customer_phone', ''),
           original_at = NULLIF(p_row->>'original_at', '')::date,
           original_sum = v_orig,
           paid_before = v_paid,
           remainder = v_rem,
           due_at = NULLIF(p_row->>'due_at', '')::date,
           comment = NULLIF(p_row->>'comment', ''),
           items = COALESCE(p_row->'items', items),
           updated_at = now(),
           updated_by = v_uid
     WHERE id = v_id AND applied_order_id IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Opening debt not found or already applied';
    END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_opening_preorder_upsert(p_row jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_id uuid;
  v_orig numeric;
  v_paid numeric;
  v_rem numeric;
BEGIN
  v_uid := public.require_setup_admin();
  IF public.operations_mode_current() IS DISTINCT FROM 'setup' THEN
    RAISE EXCEPTION 'Opening preorders only in SETUP';
  END IF;
  v_id := NULLIF(p_row->>'id', '')::uuid;
  v_orig := round(COALESCE((p_row->>'original_sum')::numeric, 0), 2);
  v_paid := round(COALESCE((p_row->>'paid_before')::numeric, 0), 2);
  v_rem := round(v_orig - v_paid, 2);
  IF v_id IS NULL THEN
    INSERT INTO public.opening_preorder_drafts (
      seller_id, city_id, customer_name, customer_phone, original_at, pickup_date,
      original_sum, paid_before, remainder, payment_status, comment, items, updated_by
    ) VALUES (
      (p_row->>'seller_id')::uuid,
      (p_row->>'city_id')::uuid,
      NULLIF(p_row->>'customer_name', ''),
      NULLIF(p_row->>'customer_phone', ''),
      NULLIF(p_row->>'original_at', '')::date,
      NULLIF(p_row->>'pickup_date', '')::date,
      v_orig, v_paid, v_rem,
      COALESCE(NULLIF(p_row->>'payment_status', ''), 'unpaid'),
      NULLIF(p_row->>'comment', ''),
      COALESCE(p_row->'items', '[]'::jsonb),
      v_uid
    ) RETURNING id INTO v_id;
  ELSE
    UPDATE public.opening_preorder_drafts
       SET seller_id = (p_row->>'seller_id')::uuid,
           city_id = (p_row->>'city_id')::uuid,
           customer_name = NULLIF(p_row->>'customer_name', ''),
           customer_phone = NULLIF(p_row->>'customer_phone', ''),
           original_at = NULLIF(p_row->>'original_at', '')::date,
           pickup_date = NULLIF(p_row->>'pickup_date', '')::date,
           original_sum = v_orig,
           paid_before = v_paid,
           remainder = v_rem,
           payment_status = COALESCE(NULLIF(p_row->>'payment_status', ''), payment_status),
           comment = NULLIF(p_row->>'comment', ''),
           items = COALESCE(p_row->'items', items),
           updated_at = now(),
           updated_by = v_uid
     WHERE id = v_id AND applied_order_id IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Opening preorder not found or already applied';
    END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_opening_seller_upsert(p_row jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_id uuid;
  v_pay numeric;
  v_owe numeric;
BEGIN
  v_uid := public.require_setup_admin();
  IF public.operations_mode_current() IS DISTINCT FROM 'setup' THEN
    RAISE EXCEPTION 'Opening seller balances only in SETUP';
  END IF;
  v_pay := round(COALESCE((p_row->>'payable_to_seller')::numeric, 0), 2);
  v_owe := round(COALESCE((p_row->>'seller_owes_business')::numeric, 0), 2);
  IF v_pay < 0 OR v_owe < 0 THEN
    RAISE EXCEPTION 'Opening seller amounts cannot be negative';
  END IF;
  INSERT INTO public.opening_seller_drafts (
    seller_id, payable_to_seller, seller_owes_business, comment, updated_by
  ) VALUES (
    (p_row->>'seller_id')::uuid, v_pay, v_owe, NULLIF(p_row->>'comment', ''), v_uid
  )
  ON CONFLICT (seller_id) DO UPDATE
    SET payable_to_seller = EXCLUDED.payable_to_seller,
        seller_owes_business = EXCLUDED.seller_owes_business,
        comment = EXCLUDED.comment,
        updated_at = now(),
        updated_by = v_uid
  WHERE opening_seller_drafts.applied_operation_id IS NULL
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'Opening seller balance already applied';
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_opening_transfer_upsert(p_row jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_id uuid;
BEGIN
  v_uid := public.require_setup_admin();
  IF public.operations_mode_current() IS DISTINCT FROM 'setup' THEN
    RAISE EXCEPTION 'Opening transfers only in SETUP';
  END IF;
  v_id := NULLIF(p_row->>'id', '')::uuid;
  IF v_id IS NULL THEN
    INSERT INTO public.opening_transfer_drafts (
      from_city_id, to_city_id, sent_at, already_off_source, comment, items, updated_by
    ) VALUES (
      (p_row->>'from_city_id')::uuid,
      (p_row->>'to_city_id')::uuid,
      NULLIF(p_row->>'sent_at', '')::date,
      COALESCE((p_row->>'already_off_source')::boolean, true),
      NULLIF(p_row->>'comment', ''),
      COALESCE(p_row->'items', '[]'::jsonb),
      v_uid
    ) RETURNING id INTO v_id;
  ELSE
    UPDATE public.opening_transfer_drafts
       SET from_city_id = (p_row->>'from_city_id')::uuid,
           to_city_id = (p_row->>'to_city_id')::uuid,
           sent_at = NULLIF(p_row->>'sent_at', '')::date,
           already_off_source = COALESCE((p_row->>'already_off_source')::boolean, already_off_source),
           comment = NULLIF(p_row->>'comment', ''),
           items = COALESCE(p_row->'items', items),
           updated_at = now(),
           updated_by = v_uid
     WHERE id = v_id AND applied_transfer_id IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Opening transfer not found or already applied';
    END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_setup_bundle()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
BEGIN
  PERFORM public.require_setup_admin();
  RETURN jsonb_build_object(
    'cutover', public.get_accounting_cutover(),
    'stock', COALESCE((SELECT jsonb_agg(to_jsonb(s) ORDER BY s.updated_at) FROM public.opening_stock_drafts s), '[]'::jsonb),
    'debts', COALESCE((SELECT jsonb_agg(to_jsonb(d) ORDER BY d.updated_at) FROM public.opening_debt_drafts d), '[]'::jsonb),
    'preorders', COALESCE((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.updated_at) FROM public.opening_preorder_drafts p), '[]'::jsonb),
    'sellers', COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.updated_at) FROM public.opening_seller_drafts x), '[]'::jsonb),
    'transfers', COALESCE((SELECT jsonb_agg(to_jsonb(t) ORDER BY t.updated_at) FROM public.opening_transfer_drafts t), '[]'::jsonb)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_setup_preview()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_errors jsonb := '[]'::jsonb;
  v_cut timestamptz;
  v_mode text;
  v_ack jsonb;
BEGIN
  PERFORM public.require_setup_admin();
  SELECT cutover_at, operations_mode, setup_ack
    INTO v_cut, v_mode, v_ack
  FROM public.accounting_settings WHERE id = true;
  IF v_mode IS DISTINCT FROM 'setup' THEN
    v_errors := v_errors || jsonb_build_array('not_in_setup');
  END IF;
  IF v_cut IS NULL THEN
    v_errors := v_errors || jsonb_build_array('cutover_missing');
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.opening_stock_drafts s
    WHERE s.qty > 0 AND s.unit_cost IS NULL
  ) THEN
    v_errors := v_errors || jsonb_build_array('stock_missing_cost');
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.opening_preorder_drafts p
    CROSS JOIN LATERAL jsonb_array_elements(COALESCE(p.items, '[]'::jsonb)) it
    WHERE p.applied_order_id IS NULL
      AND COALESCE((it->>'qty')::numeric, 0) >
        COALESCE((
          SELECT public.inventory_available_of(inv.qty_on_hand, inv.qty_reserved)
          FROM public.inventory inv
          WHERE inv.city_id = p.city_id
            AND inv.product_id = NULLIF(it->>'product_id', '')::uuid
        ), 0)
  ) THEN
    v_errors := v_errors || jsonb_build_array('preorder_uncovered_stock');
  END IF;
  RETURN jsonb_build_object(
    'errors', v_errors,
    'can_activate', jsonb_array_length(v_errors) = 0,
    'products', (SELECT count(*) FROM public.products WHERE COALESCE(is_active, true)),
    'cities', (SELECT count(*) FROM public.cities WHERE COALESCE(is_active, true)),
    'sellers', (SELECT count(*) FROM public.profiles WHERE role = 'seller' AND COALESCE(is_active, true)),
    'physical_qty', (SELECT COALESCE(sum(qty_on_hand), 0) FROM public.inventory),
    'stock_value', (SELECT COALESCE(sum(inventory_value), 0) FROM public.product_cost_ledger),
    'reserved_qty', (SELECT COALESCE(sum(qty_reserved), 0) FROM public.inventory),
    'customer_debt', (SELECT COALESCE(sum(remainder), 0) FROM public.opening_debt_drafts WHERE applied_order_id IS NULL),
    'seller_payable', (SELECT COALESCE(sum(payable_to_seller - seller_owes_business), 0) FROM public.opening_seller_drafts WHERE applied_operation_id IS NULL),
    'preorders', (SELECT count(*) FROM public.opening_preorder_drafts WHERE applied_order_id IS NULL),
    'transfers', (SELECT count(*) FROM public.opening_transfer_drafts WHERE applied_transfer_id IS NULL),
    'cutover_at', v_cut,
    'empty_ack', COALESCE(v_ack, '{}'::jsonb)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.opening_apply_debt_row(p_id uuid, p_actor uuid)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  d public.opening_debt_drafts%ROWTYPE;
  v_oid uuid;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_price numeric;
  v_sum numeric := 0;
  v_name text;
  v_phone_canon text;
BEGIN
  SELECT * INTO d FROM public.opening_debt_drafts WHERE id = p_id FOR UPDATE;
  IF d.applied_order_id IS NOT NULL THEN
    RETURN d.applied_order_id;
  END IF;
  v_phone_canon := public.kz_normalize_customer_phone(COALESCE(d.customer_phone, ''));
  INSERT INTO public.orders (
    seller_id, city_id, status, payment_type, comment, total_sum,
    is_preorder, preorder_status, is_debt, debt_status,
    customer_name, customer_phone, customer_phone_canon, debt_customer_phone, debt_customer_name,
    sold_at, is_historical, historical_cost_incomplete, is_opening, opening_kind
  ) VALUES (
    d.seller_id, d.city_id, 'confirmed', 'debt', d.comment, 0,
    false, 'pending', true, 'active',
    d.customer_name, d.customer_phone, v_phone_canon, d.customer_phone, d.customer_name,
    COALESCE(d.original_at::timestamptz, now()), true, true, true, 'debt'
  ) RETURNING id INTO v_oid;

  FOR v_item IN SELECT * FROM jsonb_array_elements(COALESCE(d.items, '[]'::jsonb))
  LOOP
    v_pid := NULLIF(v_item->>'product_id', '')::uuid;
    v_qty := round(COALESCE((v_item->>'qty')::numeric, 0), 3);
    v_price := round(COALESCE((v_item->>'price')::numeric, 0), 2);
    IF v_pid IS NULL OR v_qty <= 0 THEN
      CONTINUE;
    END IF;
    SELECT name INTO v_name FROM public.products WHERE id = v_pid;
    INSERT INTO public.order_items (order_id, product_id, product_name_snapshot, price, qty, line_sum, is_gift, cost_price_snapshot)
    VALUES (v_oid, v_pid, COALESCE(v_name, v_pid::text), v_price, v_qty, round(v_price * v_qty, 2), false, NULL);
    v_sum := v_sum + round(v_price * v_qty, 2);
  END LOOP;
  IF d.paid_before > 0 THEN
    INSERT INTO public.order_payments (order_id, paid_at, amount, method, operation_id, comment, actor_id, kind)
    VALUES (v_oid, COALESCE(d.original_at::timestamptz, now()), d.paid_before, 'cash', gen_random_uuid(), 'paid_before_launch', p_actor, 'prior_opening');
  END IF;
  UPDATE public.orders
     SET total_sum = CASE WHEN v_sum > 0 THEN v_sum ELSE d.original_sum END,
         debt_status = CASE WHEN d.remainder <= 0 THEN 'paid' ELSE 'active' END
   WHERE id = v_oid;
  UPDATE public.opening_debt_drafts SET applied_order_id = v_oid WHERE id = p_id;
  RETURN v_oid;
END;
$$;

CREATE OR REPLACE FUNCTION public.opening_apply_preorder_row(p_id uuid, p_actor uuid)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  d public.opening_preorder_drafts%ROWTYPE;
  v_oid uuid;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_price numeric;
  v_name text;
  v_take numeric;
  v_phone_canon text;
BEGIN
  SELECT * INTO d FROM public.opening_preorder_drafts WHERE id = p_id FOR UPDATE;
  IF d.applied_order_id IS NOT NULL THEN
    RETURN d.applied_order_id;
  END IF;
  v_phone_canon := public.kz_normalize_customer_phone(COALESCE(d.customer_phone, ''));
  PERFORM public.wac_enter_stock_op(
    'preorder_reserve',
    COALESCE((
      SELECT array_agg(NULLIF(it->>'product_id', '')::uuid)
      FROM jsonb_array_elements(COALESCE(d.items, '[]'::jsonb)) it
      WHERE NULLIF(it->>'product_id', '') IS NOT NULL
    ), ARRAY[]::uuid[])
  );
  INSERT INTO public.orders (
    seller_id, city_id, status, payment_type, comment, total_sum,
    is_preorder, preorder_status, is_debt, debt_status,
    customer_name, customer_phone, customer_phone_canon,
    pickup_date, sold_at, is_historical, historical_cost_incomplete, is_opening, opening_kind
  ) VALUES (
    d.seller_id, d.city_id, 'confirmed',
    CASE WHEN d.remainder <= 0 THEN 'kaspi' ELSE 'kaspi' END,
    d.comment, 0,
    true, 'pending', false, 'none',
    d.customer_name, d.customer_phone, v_phone_canon,
    d.pickup_date, COALESCE(d.original_at::timestamptz, now()),
    true, true, true, 'preorder'
  ) RETURNING id INTO v_oid;

  FOR v_item IN SELECT * FROM jsonb_array_elements(COALESCE(d.items, '[]'::jsonb))
  LOOP
    v_pid := NULLIF(v_item->>'product_id', '')::uuid;
    v_qty := round(COALESCE((v_item->>'qty')::numeric, 0), 3);
    v_price := round(COALESCE((v_item->>'price')::numeric, 0), 2);
    IF v_pid IS NULL OR v_qty <= 0 THEN
      CONTINUE;
    END IF;
    SELECT name INTO v_name FROM public.products WHERE id = v_pid;
    INSERT INTO public.order_items (order_id, product_id, product_name_snapshot, price, qty, line_sum, is_gift, qty_reserved, cost_price_snapshot)
    VALUES (v_oid, v_pid, COALESCE(v_name, v_pid::text), v_price, v_qty, round(v_price * v_qty, 2), false, 0, NULL);
    v_take := public.inventory_reserve_up_to(d.city_id, v_pid, v_qty);
    UPDATE public.order_items SET qty_reserved = v_take WHERE order_id = v_oid AND product_id = v_pid;
  END LOOP;
  IF d.paid_before > 0 THEN
    INSERT INTO public.order_payments (order_id, paid_at, amount, method, operation_id, comment, actor_id, kind)
    VALUES (v_oid, COALESCE(d.original_at::timestamptz, now()), d.paid_before, 'kaspi', gen_random_uuid(), 'paid_before_launch', p_actor, 'prior_opening');
  END IF;
  UPDATE public.orders SET total_sum = d.original_sum WHERE id = v_oid;
  UPDATE public.opening_preorder_drafts SET applied_order_id = v_oid WHERE id = p_id;
  RETURN v_oid;
END;
$$;

CREATE OR REPLACE FUNCTION public.opening_apply_seller_row(p_id uuid, p_actor uuid)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  d public.opening_seller_drafts%ROWTYPE;
  v_op uuid;
  v_net numeric;
BEGIN
  SELECT * INTO d FROM public.opening_seller_drafts WHERE id = p_id FOR UPDATE;
  IF d.applied_operation_id IS NOT NULL THEN
    RETURN d.applied_operation_id;
  END IF;
  v_net := round(d.payable_to_seller - d.seller_owes_business, 2);
  IF v_net = 0 THEN
    UPDATE public.opening_seller_drafts SET applied_operation_id = gen_random_uuid() WHERE id = p_id
    RETURNING applied_operation_id INTO v_op;
    RETURN v_op;
  END IF;
  v_op := gen_random_uuid();
  PERFORM public.seller_ledger_post_internal(
    v_op,
    d.seller_id,
    'adjustment',
    v_net,
    NULL, NULL, NULL, NULL, NULL, NULL,
    false, NULL, NULL, now(), p_actor,
    COALESCE(d.comment, 'opening_balance')
  );
  UPDATE public.opening_seller_drafts SET applied_operation_id = v_op WHERE id = p_id;
  RETURN v_op;
END;
$$;

CREATE OR REPLACE FUNCTION public.opening_apply_transfer_row(p_id uuid, p_actor uuid)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  d public.opening_transfer_drafts%ROWTYPE;
  v_tid uuid;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
BEGIN
  SELECT * INTO d FROM public.opening_transfer_drafts WHERE id = p_id FOR UPDATE;
  IF d.applied_transfer_id IS NOT NULL THEN
    RETURN d.applied_transfer_id;
  END IF;
  PERFORM public.wac_enter_stock_op(
    'transfer_send',
    COALESCE((
      SELECT array_agg(NULLIF(it->>'product_id', '')::uuid)
      FROM jsonb_array_elements(COALESCE(d.items, '[]'::jsonb)) it
      WHERE NULLIF(it->>'product_id', '') IS NOT NULL
    ), ARRAY[]::uuid[])
  );
  INSERT INTO public.stock_transfers (from_city_id, to_city_id, status, comment, created_by, is_opening)
  VALUES (d.from_city_id, d.to_city_id, 'in_transit', COALESCE(d.comment, 'opening_in_transit'), p_actor, true)
  RETURNING id INTO v_tid;
  FOR v_item IN SELECT * FROM jsonb_array_elements(COALESCE(d.items, '[]'::jsonb))
  LOOP
    v_pid := NULLIF(v_item->>'product_id', '')::uuid;
    v_qty := round(COALESCE((v_item->>'qty')::numeric, 0), 3);
    IF v_pid IS NULL OR v_qty <= 0 THEN
      CONTINUE;
    END IF;
    INSERT INTO public.stock_transfer_items (transfer_id, product_id, qty_sent, qty_received, qty_lost, qty_returned)
    VALUES (v_tid, v_pid, v_qty, 0, 0, 0);
    IF COALESCE(d.already_off_source, true) = false THEN
      PERFORM set_config('wac.op', 'transfer_send', true);
      PERFORM public.inventory_deduct_available(d.from_city_id, v_pid, v_qty);
      INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note)
      VALUES (d.from_city_id, v_pid, 'transfer_out', -v_qty, p_actor, 'opening_in_transit');
    END IF;
  END LOOP;
  UPDATE public.opening_transfer_drafts SET applied_transfer_id = v_tid WHERE id = p_id;
  RETURN v_tid;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_activate_operations()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid;
  v_mode text;
  v_preview jsonb;
  v_fp text;
  v_id uuid;
  v_cut timestamptz;
BEGIN
  v_uid := public.require_setup_admin();
  PERFORM pg_advisory_xact_lock(hashtext('final072:activate'));
  SELECT operations_mode, cutover_at INTO v_mode, v_cut
  FROM public.accounting_settings WHERE id = true FOR UPDATE;
  IF v_mode = 'active' THEN
    RETURN jsonb_build_object('status', 'already_active', 'duplicate', true);
  END IF;
  v_preview := public.admin_setup_preview();
  IF COALESCE((v_preview->>'can_activate')::boolean, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'Activation blocked: %', v_preview->>'errors';
  END IF;
  v_fp := md5(v_preview::text);
  PERFORM set_config('app.opening_apply', '1', true);
  PERFORM set_config('wac.op', 'adjust', true);

  BEGIN
    FOR v_id IN SELECT id FROM public.opening_debt_drafts WHERE applied_order_id IS NULL
    LOOP
      PERFORM public.opening_apply_debt_row(v_id, v_uid);
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'opening debt apply: %', SQLERRM;
  END;
  BEGIN
    FOR v_id IN SELECT id FROM public.opening_preorder_drafts WHERE applied_order_id IS NULL
    LOOP
      PERFORM public.opening_apply_preorder_row(v_id, v_uid);
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'opening preorder apply: %', SQLERRM;
  END;
  BEGIN
    FOR v_id IN SELECT id FROM public.opening_seller_drafts WHERE applied_operation_id IS NULL
    LOOP
      PERFORM public.opening_apply_seller_row(v_id, v_uid);
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'opening seller apply: %', SQLERRM;
  END;
  BEGIN
    FOR v_id IN SELECT id FROM public.opening_transfer_drafts WHERE applied_transfer_id IS NULL
    LOOP
      PERFORM public.opening_apply_transfer_row(v_id, v_uid);
    END LOOP;
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'opening transfer apply: %', SQLERRM;
  END;

  PERFORM set_config('app.allow_setup_change', '1', true);
  UPDATE public.accounting_settings
     SET operations_mode = 'active',
         operations_activated_at = now(),
         operations_activated_by = v_uid,
         updated_at = now(),
         updated_by = v_uid
   WHERE id = true;
  INSERT INTO public.opening_activation_audit (actor_id, summary, fingerprint)
  VALUES (v_uid, v_preview, v_fp);
  RETURN jsonb_build_object('status', 'active', 'duplicate', false, 'summary', v_preview);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_opening_link_candidates(p_kind text, p_phone text, p_seller_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_canon text;
BEGIN
  PERFORM public.require_setup_admin();
  v_canon := public.kz_normalize_customer_phone(COALESCE(p_phone, ''));
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'id', o.id,
      'order_number', o.order_number,
      'opening_kind', o.opening_kind,
      'total_sum', o.total_sum,
      'customer_name', o.customer_name
    ))
    FROM public.orders o
    WHERE o.is_opening
      AND o.opening_kind = p_kind
      AND o.seller_id = p_seller_id
      AND (v_canon = '' OR o.customer_phone_canon = v_canon)
  ), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.guard_operational_order()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_setting('app.opening_apply', true) = '1' THEN
    RETURN NEW;
  END IF;
  IF COALESCE(NEW.is_historical, false) OR COALESCE(NEW.is_opening, false) THEN
    RETURN NEW;
  END IF;
  IF NEW.status = 'confirmed' AND NOT public.operations_allow_operational() THEN
    RAISE EXCEPTION 'Operational sales are blocked until setup is activated and cutover date is reached';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS guard_operational_order_trg ON public.orders;
CREATE TRIGGER guard_operational_order_trg
  BEFORE INSERT OR UPDATE OF status ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_operational_order();

CREATE OR REPLACE FUNCTION public.guard_operational_movement()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_setting('app.opening_apply', true) = '1' THEN
    RETURN NEW;
  END IF;
  IF NEW.type IN ('sale', 'transfer_out', 'seller_goods_out')
     AND NOT public.operations_allow_operational() THEN
    RAISE EXCEPTION 'Operational stock movements are blocked until setup is activated';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS guard_operational_movement_trg ON public.inventory_movements;
CREATE TRIGGER guard_operational_movement_trg
  BEFORE INSERT ON public.inventory_movements
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_operational_movement();

CREATE OR REPLACE FUNCTION public.guard_operational_payment()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_setting('app.opening_apply', true) = '1' THEN
    RETURN NEW;
  END IF;
  IF NEW.kind = 'receipt' AND NOT public.operations_allow_operational() THEN
    IF EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = NEW.order_id
        AND (COALESCE(o.is_historical, false) OR COALESCE(o.is_opening, false))
    ) THEN
      RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Operational receipts are blocked until setup is activated';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS guard_operational_payment_trg ON public.order_payments;
CREATE TRIGGER guard_operational_payment_trg
  BEFORE INSERT ON public.order_payments
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_operational_payment();

CREATE OR REPLACE FUNCTION public.guard_operational_transfer()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_setting('app.opening_apply', true) = '1' THEN
    RETURN NEW;
  END IF;
  IF COALESCE(NEW.is_opening, false) THEN
    RETURN NEW;
  END IF;
  IF NOT public.operations_allow_operational() THEN
    RAISE EXCEPTION 'Operational transfers are blocked until setup is activated';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS guard_operational_transfer_trg ON public.stock_transfers;
CREATE TRIGGER guard_operational_transfer_trg
  BEFORE INSERT ON public.stock_transfers
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_operational_transfer();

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
  v_link uuid;
  v_link_kind text;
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

  v_link := NULLIF(payload->>'opening_link_id', '')::uuid;
  IF v_link IS NOT NULL THEN
    SELECT id, opening_kind INTO v_order_id, v_link_kind
    FROM public.orders
    WHERE id = v_link AND is_opening
    FOR UPDATE;
    IF v_order_id IS NULL THEN
      RAISE EXCEPTION 'Opening obligation not found';
    END IF;
    IF COALESCE(payload->>'is_preorder', 'false') IN ('true', 't') AND v_link_kind IS DISTINCT FROM 'preorder' THEN
      RAISE EXCEPTION 'Opening link kind mismatch';
    END IF;
    IF (COALESCE(payload->>'is_debt', 'false') IN ('true', 't') OR COALESCE(payload->>'payment_type', '') = 'debt')
       AND v_link_kind IS DISTINCT FROM 'debt' THEN
      RAISE EXCEPTION 'Opening link kind mismatch';
    END IF;
    UPDATE public.orders
       SET comment = trim(both FROM concat_ws(' | ', comment, NULLIF(payload->>'comment', ''), 'historical_invoice_linked')),
           historical_linked_opening_id = id,
           updated_at = now()
     WHERE id = v_order_id;
    IF to_regprocedure('public.log_order_action(text, uuid, jsonb)') IS NOT NULL THEN
      PERFORM public.log_order_action(
        'historical_opening_link',
        v_order_id,
        jsonb_build_object('sold_at', v_sale_at, 'linked', true, 'actor_id', v_actor_id)
      );
    END IF;
    RETURN v_order_id;
  END IF;

  IF COALESCE(payload->>'is_preorder', 'false') IN ('true', 't') THEN
    RAISE EXCEPTION 'Historical preorder requires an explicit opening_link_id';
  END IF;
  IF COALESCE(payload->>'is_debt', 'false') IN ('true', 't') OR COALESCE(payload->>'payment_type', '') = 'debt' THEN
    RAISE EXCEPTION 'Historical debt requires an explicit opening_link_id';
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
    ELSE
      v_price := round(COALESCE((v_item->>'price')::numeric, 0), 2);
      IF v_price < 0 THEN
        RAISE EXCEPTION 'Invalid historical price';
      END IF;
      v_line_sum := round(v_price * v_qty, 2);
      v_total := v_total + v_line_sum;
    END IF;
    INSERT INTO public.order_items (
      order_id, product_id, product_name_snapshot, price, qty, line_sum, is_gift, cost_price_snapshot
    ) VALUES (
      v_order_id, v_pid, COALESCE(v_product_name, v_pid::text), v_price, v_qty, v_line_sum, v_is_gift, NULL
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

REVOKE ALL ON FUNCTION public.admin_begin_setup() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_setup_ack(jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_opening_stock_upsert(uuid, uuid, numeric, numeric) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_opening_debt_upsert(jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_opening_preorder_upsert(jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_opening_seller_upsert(jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_opening_transfer_upsert(jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_setup_bundle() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_setup_preview() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_activate_operations() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_opening_link_candidates(text, text, uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_begin_setup() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_setup_ack(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_opening_stock_upsert(uuid, uuid, numeric, numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_opening_debt_upsert(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_opening_preorder_upsert(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_opening_seller_upsert(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_opening_transfer_upsert(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_setup_bundle() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_setup_preview() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_activate_operations() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_opening_link_candidates(text, text, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_accounting_cutover() TO authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_historical_order(jsonb) TO authenticated;
REVOKE ALL ON FUNCTION public.opening_apply_debt_row(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.opening_apply_preorder_row(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.opening_apply_seller_row(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.opening_apply_transfer_row(uuid, uuid) FROM PUBLIC, anon, authenticated;

COMMIT;
