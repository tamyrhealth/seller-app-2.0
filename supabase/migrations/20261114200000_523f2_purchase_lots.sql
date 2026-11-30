-- 5.23F.2: lot allocation methods, WAC preview, capitalized charges.
-- Does not activate WAC. Does not rewrite historical snapshots or confirm_order.
-- Do not apply on Production.

BEGIN;

ALTER TABLE public.purchase_lots
  ADD COLUMN IF NOT EXISTS received_date date,
  ADD COLUMN IF NOT EXISTS allocation_method text NOT NULL DEFAULT 'value',
  ADD COLUMN IF NOT EXISTS charges_complete boolean NOT NULL DEFAULT true;

ALTER TABLE public.purchase_lots
  DROP CONSTRAINT IF EXISTS purchase_lots_allocation_method_chk;
ALTER TABLE public.purchase_lots
  ADD CONSTRAINT purchase_lots_allocation_method_chk CHECK (
    allocation_method = ANY (ARRAY['value'::text, 'weight'::text, 'qty'::text, 'manual'::text])
  );

ALTER TABLE public.purchase_lot_items
  ADD COLUMN IF NOT EXISTS weight_kg numeric(12,3);

ALTER TABLE public.purchase_lot_charges
  ADD COLUMN IF NOT EXISTS expense_id uuid REFERENCES public.finance_expenses(id) ON DELETE RESTRICT;

CREATE UNIQUE INDEX IF NOT EXISTS purchase_lot_charges_expense_uidx
  ON public.purchase_lot_charges (expense_id)
  WHERE expense_id IS NOT NULL;

ALTER TABLE public.purchase_lot_charges
  DROP CONSTRAINT IF EXISTS purchase_lot_charges_kind_check;
ALTER TABLE public.purchase_lot_charges
  ADD CONSTRAINT purchase_lot_charges_kind_check CHECK (kind = ANY (ARRAY[
    'international_freight'::text,
    'cargo'::text,
    'duty'::text,
    'irrecoverable_tax'::text,
    'domestic_freight'::text,
    'other_inbound'::text
  ]));

ALTER TABLE public.finance_expenses
  ADD COLUMN IF NOT EXISTS capitalized_in_lot_id uuid REFERENCES public.purchase_lots(id) ON DELETE RESTRICT;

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
    'capitalized_in_lot_id', p_row.capitalized_in_lot_id,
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

DROP FUNCTION IF EXISTS public.wac_allocate_lot_charges(jsonb, numeric);

CREATE OR REPLACE FUNCTION public.wac_allocate_lot_charges(
  p_items jsonb,
  p_charges numeric,
  p_method text DEFAULT 'value'
)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_charges numeric(12,2);
  v_method text := COALESCE(NULLIF(btrim(p_method), ''), 'value');
  v_factory_sum numeric(12,2) := 0;
  v_qty_sum numeric(12,3) := 0;
  v_weight_sum numeric := 0;
  v_run numeric(12,2) := 0;
  v_alloc numeric(12,2);
  v_weight numeric;
  v_n int;
  v_i int := 0;
  v_item jsonb;
  v_out jsonb := '[]'::jsonb;
  v_pid uuid;
  v_qty numeric(12,3);
  v_factory numeric(12,2);
  v_landed numeric(12,2);
  v_manual numeric(12,2);
  v_manual_sum numeric(12,2) := 0;
  v_ids uuid[] := ARRAY[]::uuid[];
BEGIN
  v_charges := round(COALESCE(p_charges, 0), 2);
  IF v_charges < 0 THEN RAISE EXCEPTION 'charges must be >= 0'; END IF;
  IF v_method NOT IN ('value', 'weight', 'qty', 'manual') THEN
    RAISE EXCEPTION 'unknown allocation method';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'lot items required';
  END IF;

  FOR v_item IN
    SELECT value FROM jsonb_array_elements(p_items) e ORDER BY (e.value->>'product_id')
  LOOP
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := round((v_item->>'qty')::numeric, 3);
    v_factory := round(COALESCE((v_item->>'factory_amount')::numeric, 0), 2);
    IF v_pid IS NULL THEN RAISE EXCEPTION 'product_id required'; END IF;
    IF v_qty IS NULL OR v_qty <= 0 THEN RAISE EXCEPTION 'qty must be > 0'; END IF;
    IF v_factory < 0 THEN RAISE EXCEPTION 'factory must be >= 0'; END IF;
    IF v_pid = ANY (v_ids) THEN RAISE EXCEPTION 'duplicate product_id in lot'; END IF;
    v_ids := v_ids || v_pid;
    v_factory_sum := v_factory_sum + v_factory;
    v_qty_sum := v_qty_sum + v_qty;
    v_weight_sum := v_weight_sum + COALESCE((v_item->>'weight_kg')::numeric, 0);
    IF v_method = 'manual' THEN
      v_manual := round(COALESCE((v_item->>'allocated_charges')::numeric, (v_item->>'manual_allocated')::numeric), 2);
      IF v_manual IS NULL OR v_manual < 0 THEN RAISE EXCEPTION 'manual allocation required'; END IF;
      v_manual_sum := round(v_manual_sum + v_manual, 2);
    END IF;
  END LOOP;

  IF v_method = 'manual' THEN
    IF v_manual_sum IS DISTINCT FROM v_charges THEN
      RAISE EXCEPTION 'manual allocation must equal charges';
    END IF;
    FOR v_item IN
      SELECT value FROM jsonb_array_elements(p_items) e ORDER BY (e.value->>'product_id')
    LOOP
      v_pid := (v_item->>'product_id')::uuid;
      v_qty := round((v_item->>'qty')::numeric, 3);
      v_factory := round(COALESCE((v_item->>'factory_amount')::numeric, 0), 2);
      v_alloc := round(COALESCE((v_item->>'allocated_charges')::numeric, (v_item->>'manual_allocated')::numeric), 2);
      v_landed := round(v_factory + v_alloc, 2);
      v_out := v_out || jsonb_build_array(jsonb_build_object(
        'product_id', v_pid, 'qty', v_qty, 'factory_amount', v_factory,
        'allocated_charges', v_alloc, 'landed_total', v_landed,
        'landed_unit', CASE WHEN v_qty > 0 THEN round(v_landed / v_qty, 6) ELSE NULL END
      ));
    END LOOP;
    RETURN v_out;
  END IF;

  IF v_method = 'value' AND v_factory_sum <= 0 THEN
    v_method := 'qty';
  END IF;
  v_weight := CASE
    WHEN v_method = 'weight' THEN v_weight_sum
    WHEN v_method = 'qty' THEN v_qty_sum
    ELSE v_factory_sum
  END;
  IF v_charges > 0 AND COALESCE(v_weight, 0) <= 0 THEN
    RAISE EXCEPTION 'cannot allocate charges without factory value, weight or qty';
  END IF;

  SELECT jsonb_array_length(p_items) INTO v_n;
  FOR v_item IN
    SELECT value FROM jsonb_array_elements(p_items) e ORDER BY (e.value->>'product_id')
  LOOP
    v_i := v_i + 1;
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := round((v_item->>'qty')::numeric, 3);
    v_factory := round(COALESCE((v_item->>'factory_amount')::numeric, 0), 2);
    v_weight := CASE
      WHEN v_method = 'weight' THEN COALESCE((v_item->>'weight_kg')::numeric, 0)
      WHEN v_method = 'qty' THEN v_qty
      ELSE v_factory
    END;
    IF v_charges = 0 THEN
      v_alloc := 0;
    ELSIF v_i = v_n THEN
      v_alloc := round(v_charges - v_run, 2);
    ELSE
      v_alloc := round(v_charges * v_weight / CASE
        WHEN v_method = 'weight' THEN v_weight_sum
        WHEN v_method = 'qty' THEN v_qty_sum
        ELSE v_factory_sum
      END, 2);
      v_run := round(v_run + v_alloc, 2);
    END IF;
    v_landed := round(v_factory + v_alloc, 2);
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'product_id', v_pid, 'qty', v_qty, 'factory_amount', v_factory,
      'allocated_charges', v_alloc, 'landed_total', v_landed,
      'landed_unit', CASE WHEN v_qty > 0 THEN round(v_landed / v_qty, 6) ELSE NULL END
    ));
  END LOOP;
  RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_lot_reallocate(p_lot_id uuid)
RETURNS numeric
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_charges numeric(12,2);
  v_items jsonb;
  v_alloc jsonb;
  v_row jsonb;
  v_method text;
BEGIN
  SELECT allocation_method INTO v_method FROM public.purchase_lots WHERE id = p_lot_id;
  SELECT COALESCE(SUM(amount), 0) INTO v_charges
  FROM public.purchase_lot_charges WHERE lot_id = p_lot_id;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'product_id', i.product_id,
    'qty', i.qty,
    'factory_amount', i.factory_amount,
    'weight_kg', i.weight_kg,
    'allocated_charges', i.allocated_charges
  ) ORDER BY i.product_id), '[]'::jsonb)
    INTO v_items
  FROM public.purchase_lot_items i
  WHERE i.lot_id = p_lot_id;
  IF jsonb_array_length(v_items) = 0 THEN
    RETURN v_charges;
  END IF;
  v_alloc := public.wac_allocate_lot_charges(v_items, v_charges, COALESCE(v_method, 'value'));
  FOR v_row IN SELECT value FROM jsonb_array_elements(v_alloc)
  LOOP
    UPDATE public.purchase_lot_items
    SET allocated_charges = (v_row->>'allocated_charges')::numeric
    WHERE lot_id = p_lot_id AND product_id = (v_row->>'product_id')::uuid;
  END LOOP;
  RETURN v_charges;
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_lot_to_json(p_lot_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_lot public.purchase_lots%ROWTYPE;
  v_items jsonb;
  v_charges jsonb;
BEGIN
  SELECT * INTO v_lot FROM public.purchase_lots WHERE id = p_lot_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'lot not found'; END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'product_id', i.product_id,
    'qty', i.qty,
    'factory_amount', i.factory_amount,
    'factory_original', i.factory_original,
    'factory_currency', i.factory_currency,
    'factory_fx_rate', i.factory_fx_rate,
    'weight_kg', i.weight_kg,
    'allocated_charges', i.allocated_charges,
    'landed_total', i.landed_total,
    'landed_unit', i.landed_unit
  ) ORDER BY i.product_id), '[]'::jsonb)
    INTO v_items
  FROM public.purchase_lot_items i WHERE i.lot_id = p_lot_id;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'kind', c.kind,
    'amount', c.amount,
    'original_amount', c.original_amount,
    'currency_code', c.currency_code,
    'fx_rate', c.fx_rate,
    'comment', c.comment,
    'expense_id', c.expense_id
  ) ORDER BY c.kind, c.id), '[]'::jsonb)
    INTO v_charges
  FROM public.purchase_lot_charges c WHERE c.lot_id = p_lot_id;
  RETURN jsonb_build_object(
    'id', v_lot.id,
    'lot_number', v_lot.lot_number,
    'lot_date', v_lot.lot_date,
    'received_date', v_lot.received_date,
    'supplier', v_lot.supplier,
    'status', v_lot.status,
    'inbound_city_id', v_lot.inbound_city_id,
    'operation_id', v_lot.operation_id,
    'received_at', v_lot.received_at,
    'comment', v_lot.comment,
    'currency_code', v_lot.currency_code,
    'fx_rate', v_lot.fx_rate,
    'allocation_method', v_lot.allocation_method,
    'charges_complete', v_lot.charges_complete,
    'items', v_items,
    'charges', v_charges,
    'charges_total', COALESCE((SELECT SUM(amount) FROM public.purchase_lot_charges WHERE lot_id = p_lot_id), 0),
    'landed_total', COALESCE((SELECT SUM(landed_total) FROM public.purchase_lot_items WHERE lot_id = p_lot_id), 0)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_purchase_lot_save(p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_admin uuid;
  v_id uuid;
  v_op uuid;
  v_item jsonb;
  v_charge jsonb;
  v_pid uuid;
  v_qty numeric;
  v_factory numeric;
  v_orig numeric;
  v_cur text;
  v_rate numeric;
  v_kind text;
  v_city uuid;
  v_method text;
  v_exp uuid;
BEGIN
  v_admin := public.wac_require_active_admin();
  v_id := NULLIF(p_payload->>'id', '')::uuid;
  v_op := COALESCE(NULLIF(p_payload->>'operation_id', '')::uuid, gen_random_uuid());
  v_city := COALESCE(NULLIF(p_payload->>'inbound_city_id', '')::uuid, public.wac_sklad_city_id());
  v_method := COALESCE(NULLIF(btrim(p_payload->>'allocation_method'), ''), 'value');
  IF v_method NOT IN ('value', 'weight', 'qty', 'manual') THEN
    RAISE EXCEPTION 'unknown allocation method';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.cities c WHERE c.id = v_city) THEN
    RAISE EXCEPTION 'City not found';
  END IF;

  IF v_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.purchase_lots WHERE id = v_id AND status = 'draft') THEN
      RAISE EXCEPTION 'only draft lots can be edited';
    END IF;
    UPDATE public.purchase_lots SET
      lot_number = NULLIF(btrim(p_payload->>'lot_number'), ''),
      lot_date = NULLIF(p_payload->>'lot_date', '')::date,
      received_date = NULLIF(p_payload->>'received_date', '')::date,
      supplier = NULLIF(btrim(p_payload->>'supplier'), ''),
      comment = NULLIF(btrim(p_payload->>'comment'), ''),
      currency_code = COALESCE(NULLIF(upper(p_payload->>'currency_code'), ''), 'KZT'),
      fx_rate = NULLIF(p_payload->>'fx_rate', '')::numeric,
      inbound_city_id = v_city,
      allocation_method = v_method,
      charges_complete = COALESCE((p_payload->>'charges_complete')::boolean, true),
      operation_id = v_op,
      updated_at = now()
    WHERE id = v_id;
    UPDATE public.finance_expenses SET capitalized_in_lot_id = NULL WHERE capitalized_in_lot_id = v_id;
    DELETE FROM public.purchase_lot_charges WHERE lot_id = v_id;
    DELETE FROM public.purchase_lot_items WHERE lot_id = v_id;
  ELSE
    INSERT INTO public.purchase_lots (
      lot_number, lot_date, received_date, supplier, comment, currency_code, fx_rate,
      inbound_city_id, allocation_method, charges_complete, operation_id, created_by, status
    ) VALUES (
      NULLIF(btrim(p_payload->>'lot_number'), ''),
      NULLIF(p_payload->>'lot_date', '')::date,
      NULLIF(p_payload->>'received_date', '')::date,
      NULLIF(btrim(p_payload->>'supplier'), ''),
      NULLIF(btrim(p_payload->>'comment'), ''),
      COALESCE(NULLIF(upper(p_payload->>'currency_code'), ''), 'KZT'),
      NULLIF(p_payload->>'fx_rate', '')::numeric,
      v_city,
      v_method,
      COALESCE((p_payload->>'charges_complete')::boolean, true),
      v_op,
      v_admin,
      'draft'
    )
    RETURNING id INTO v_id;
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(COALESCE(p_payload->'items', '[]'::jsonb))
  LOOP
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := round((v_item->>'qty')::numeric, 3);
    v_cur := COALESCE(NULLIF(upper(v_item->>'factory_currency'), ''), 'KZT');
    v_orig := COALESCE((v_item->>'factory_original')::numeric, (v_item->>'factory_amount')::numeric);
    v_rate := NULLIF(v_item->>'factory_fx_rate', '')::numeric;
    v_factory := public.wac_kzt_amount(v_orig, v_cur, v_rate);
    INSERT INTO public.purchase_lot_items (
      lot_id, product_id, qty, factory_amount, factory_original, factory_currency, factory_fx_rate, weight_kg,
      allocated_charges
    ) VALUES (
      v_id, v_pid, v_qty, v_factory, v_orig, v_cur, v_rate,
      NULLIF(v_item->>'weight_kg', '')::numeric,
      COALESCE((v_item->>'allocated_charges')::numeric, (v_item->>'manual_allocated')::numeric, 0)
    );
  END LOOP;

  FOR v_charge IN SELECT value FROM jsonb_array_elements(COALESCE(p_payload->'charges', '[]'::jsonb))
  LOOP
    v_kind := v_charge->>'kind';
    v_cur := COALESCE(NULLIF(upper(v_charge->>'currency_code'), ''), 'KZT');
    v_orig := COALESCE((v_charge->>'original_amount')::numeric, (v_charge->>'amount')::numeric);
    v_rate := NULLIF(v_charge->>'fx_rate', '')::numeric;
    v_exp := NULLIF(v_charge->>'expense_id', '')::uuid;
    IF v_orig IS NULL OR v_orig <= 0 THEN CONTINUE; END IF;
    INSERT INTO public.purchase_lot_charges (
      lot_id, kind, amount, original_amount, currency_code, fx_rate, comment, expense_id
    ) VALUES (
      v_id, v_kind, public.wac_kzt_amount(v_orig, v_cur, v_rate), v_orig, v_cur, v_rate,
      NULLIF(v_charge->>'comment', ''), v_exp
    );
    IF v_exp IS NOT NULL THEN
      UPDATE public.finance_expenses
      SET capitalized_in_lot_id = v_id, updated_at = now()
      WHERE id = v_exp AND deleted_at IS NULL;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Finance expense not found';
      END IF;
    END IF;
  END LOOP;

  PERFORM public.wac_lot_reallocate(v_id);
  RETURN public.wac_lot_to_json(v_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_purchase_lot_preview(p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_items jsonb := '[]'::jsonb;
  v_item jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_pid uuid;
  v_qty numeric;
  v_factory numeric;
  v_orig numeric;
  v_cur text;
  v_rate numeric;
  v_charges numeric(12,2) := 0;
  v_charge jsonb;
  v_alloc jsonb;
  v_row jsonb;
  v_old_qty numeric;
  v_old_val numeric;
  v_old_unit numeric;
  v_new_qty numeric;
  v_new_val numeric;
  v_new_unit numeric;
  v_method text;
  v_complete boolean;
BEGIN
  PERFORM public.wac_require_active_admin();
  v_method := COALESCE(NULLIF(btrim(p_payload->>'allocation_method'), ''), 'value');
  v_complete := COALESCE((p_payload->>'charges_complete')::boolean, true);
  FOR v_item IN SELECT value FROM jsonb_array_elements(COALESCE(p_payload->'items', '[]'::jsonb))
  LOOP
    v_pid := (v_item->>'product_id')::uuid;
    IF v_pid IS NULL OR COALESCE((v_item->>'qty')::numeric, 0) <= 0 THEN CONTINUE; END IF;
    v_qty := round((v_item->>'qty')::numeric, 3);
    v_cur := COALESCE(NULLIF(upper(v_item->>'factory_currency'), ''), 'KZT');
    v_orig := COALESCE((v_item->>'factory_original')::numeric, (v_item->>'factory_amount')::numeric, 0);
    v_rate := NULLIF(v_item->>'factory_fx_rate', '')::numeric;
    v_factory := public.wac_kzt_amount(v_orig, v_cur, v_rate);
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'product_id', v_pid,
      'qty', v_qty,
      'factory_amount', v_factory,
      'weight_kg', NULLIF(v_item->>'weight_kg', '')::numeric,
      'allocated_charges', COALESCE((v_item->>'allocated_charges')::numeric, (v_item->>'manual_allocated')::numeric)
    ));
  END LOOP;
  FOR v_charge IN SELECT value FROM jsonb_array_elements(COALESCE(p_payload->'charges', '[]'::jsonb))
  LOOP
    v_orig := COALESCE((v_charge->>'original_amount')::numeric, (v_charge->>'amount')::numeric);
    IF v_orig IS NULL OR v_orig <= 0 THEN CONTINUE; END IF;
    v_cur := COALESCE(NULLIF(upper(v_charge->>'currency_code'), ''), 'KZT');
    v_rate := NULLIF(v_charge->>'fx_rate', '')::numeric;
    v_charges := round(v_charges + public.wac_kzt_amount(v_orig, v_cur, v_rate), 2);
  END LOOP;
  IF jsonb_array_length(v_items) = 0 THEN
    RETURN jsonb_build_object('complete', false, 'lines', '[]'::jsonb, 'charges_total', v_charges);
  END IF;
  v_alloc := public.wac_allocate_lot_charges(v_items, v_charges, v_method);
  FOR v_row IN SELECT value FROM jsonb_array_elements(v_alloc)
  LOOP
    v_pid := (v_row->>'product_id')::uuid;
    v_qty := (v_row->>'qty')::numeric;
    v_old_qty := public.wac_physical_qty(v_pid);
    v_old_val := COALESCE((SELECT inventory_value FROM public.product_cost_ledger WHERE product_id = v_pid), 0);
    v_old_unit := CASE WHEN v_old_qty > 0 THEN round(v_old_val / v_old_qty, 6) ELSE NULL END;
    v_new_qty := round(v_old_qty + v_qty, 3);
    v_new_val := round(v_old_val + (v_row->>'landed_total')::numeric, 2);
    v_new_unit := CASE WHEN v_new_qty > 0 THEN round(v_new_val / v_new_qty, 6) ELSE NULL END;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_pid,
      'old_qty', v_old_qty,
      'old_value', v_old_val,
      'old_unit', v_old_unit,
      'lot_qty', v_qty,
      'lot_landed', (v_row->>'landed_total')::numeric,
      'lot_unit', (v_row->>'landed_unit')::numeric,
      'allocated_charges', (v_row->>'allocated_charges')::numeric,
      'new_qty', v_new_qty,
      'new_value', v_new_val,
      'new_unit', v_new_unit,
      'delta', CASE WHEN v_old_unit IS NULL THEN v_new_unit ELSE round(v_new_unit - v_old_unit, 6) END
    ));
  END LOOP;
  RETURN jsonb_build_object(
    'complete', v_complete,
    'allocation_method', v_method,
    'charges_total', v_charges,
    'lines', v_lines
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_receive_lot_apply(p_lot_id uuid, p_actor uuid)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_lot public.purchase_lots%ROWTYPE;
  v_city uuid;
  v_item record;
  v_before numeric;
  v_value numeric;
  v_qty_phys numeric;
  v_applied int := 0;
  v_ids uuid[] := ARRAY[]::uuid[];
  v_received_at timestamptz;
BEGIN
  IF p_lot_id IS NULL THEN RAISE EXCEPTION 'lot_id required'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('wac:lot:' || p_lot_id::text));
  SELECT * INTO v_lot FROM public.purchase_lots WHERE id = p_lot_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'lot not found'; END IF;
  IF v_lot.status = 'received' THEN
    RETURN jsonb_build_object('id', v_lot.id, 'status', 'received', 'applied', 0, 'skipped_idempotent', 1);
  END IF;
  IF v_lot.status IS DISTINCT FROM 'draft' THEN
    RAISE EXCEPTION 'only draft lots can be received';
  END IF;
  IF v_lot.charges_complete IS NOT TRUE THEN
    RAISE EXCEPTION 'lot requires clarification';
  END IF;

  v_city := COALESCE(v_lot.inbound_city_id, public.wac_sklad_city_id());
  PERFORM public.wac_lot_reallocate(p_lot_id);
  IF NOT EXISTS (SELECT 1 FROM public.purchase_lot_items WHERE lot_id = p_lot_id) THEN
    RAISE EXCEPTION 'Received lot requires items';
  END IF;
  SELECT COALESCE(array_agg(product_id ORDER BY product_id), ARRAY[]::uuid[])
    INTO v_ids FROM public.purchase_lot_items WHERE lot_id = p_lot_id;
  PERFORM public.wac_lock_products(v_ids);
  PERFORM public.wac_enter_stock_op('purchase', v_ids);
  FOR v_item IN
    SELECT product_id FROM public.purchase_lot_items WHERE lot_id = p_lot_id ORDER BY product_id
  LOOP
    PERFORM public.inventory_lock_sku(v_city, v_item.product_id);
  END LOOP;
  v_received_at := COALESCE(v_lot.received_date::timestamp AT TIME ZONE 'Asia/Almaty', clock_timestamp());

  FOR v_item IN
    SELECT * FROM public.purchase_lot_items WHERE lot_id = p_lot_id ORDER BY product_id
  LOOP
    v_before := COALESCE((
      SELECT qty_on_hand FROM public.inventory
      WHERE city_id = v_city AND product_id = v_item.product_id
    ), 0);
    UPDATE public.inventory
    SET qty_on_hand = qty_on_hand + v_item.qty, updated_at = now()
    WHERE city_id = v_city AND product_id = v_item.product_id;
    IF NOT FOUND THEN
      INSERT INTO public.inventory (city_id, product_id, qty_on_hand)
      VALUES (v_city, v_item.product_id, v_item.qty);
    END IF;
    IF to_regclass('public.inventory_movements') IS NOT NULL THEN
      INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note)
      VALUES (v_city, v_item.product_id, 'purchase', v_item.qty, p_actor, 'purchase lot ' || p_lot_id::text);
    END IF;
    INSERT INTO public.product_cost_ledger (product_id, inventory_value, updated_at)
    VALUES (v_item.product_id, v_item.landed_total, now())
    ON CONFLICT (product_id) DO UPDATE
      SET inventory_value = public.product_cost_ledger.inventory_value + EXCLUDED.inventory_value,
          updated_at = now();
    INSERT INTO public.product_cost_events (
      product_id, event_type, qty, unit_cost, value_delta, operation_id, lot_id, actor_id, note
    ) VALUES (
      v_item.product_id, 'purchase', v_item.qty, v_item.landed_unit, v_item.landed_total,
      v_lot.operation_id, p_lot_id, p_actor, 'purchase lot receive'
    )
    ON CONFLICT (operation_id, event_type, product_id) DO NOTHING;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'purchase event already exists';
    END IF;
    v_applied := v_applied + 1;
    v_qty_phys := public.wac_physical_qty(v_item.product_id);
    v_value := (SELECT inventory_value FROM public.product_cost_ledger WHERE product_id = v_item.product_id);
    IF v_qty_phys < v_item.qty THEN
      RAISE EXCEPTION 'WAC receive must increase Sklad qty';
    END IF;
    IF v_before + v_item.qty IS DISTINCT FROM COALESCE((
      SELECT qty_on_hand FROM public.inventory WHERE city_id = v_city AND product_id = v_item.product_id
    ), 0) THEN
      RAISE EXCEPTION 'WAC receive must increase Sklad qty';
    END IF;
    PERFORM v_value;
  END LOOP;

  UPDATE public.purchase_lots
  SET status = 'received',
      inbound_city_id = v_city,
      received_at = v_received_at,
      updated_at = now()
  WHERE id = p_lot_id AND status = 'draft';

  RETURN jsonb_build_object(
    'id', p_lot_id,
    'status', 'received',
    'applied', v_applied,
    'skipped_idempotent', 0,
    'inbound_city_id', v_city
  );
END;
$$;

REVOKE ALL ON FUNCTION public.finance_expense_to_json(public.finance_expenses) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_allocate_lot_charges(jsonb, numeric, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_purchase_lot_preview(jsonb) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_purchase_lot_preview(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_purchase_lot_save(jsonb) TO authenticated;

COMMIT;
