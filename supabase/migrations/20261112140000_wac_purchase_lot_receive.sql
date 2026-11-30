-- 5.21E-B4: purchase lot drafts + Sklad receive (blocked while preparing).
-- Does not rewrite confirm_order, fulfill, cancel, transfer, restock, shortage, goods issue.
-- Does not activate WAC. Does not UPDATE products.cost_price or historical snapshots.
-- Do not apply until explicitly allowed.

BEGIN;

ALTER TABLE public.purchase_lots
  ADD COLUMN IF NOT EXISTS supplier text,
  ADD COLUMN IF NOT EXISTS lot_date date,
  ADD COLUMN IF NOT EXISTS currency_code text NOT NULL DEFAULT 'KZT',
  ADD COLUMN IF NOT EXISTS fx_rate numeric(14,6);

ALTER TABLE public.purchase_lot_items
  ADD COLUMN IF NOT EXISTS factory_original numeric(12,2),
  ADD COLUMN IF NOT EXISTS factory_currency text NOT NULL DEFAULT 'KZT',
  ADD COLUMN IF NOT EXISTS factory_fx_rate numeric(14,6);

ALTER TABLE public.purchase_lot_charges
  ADD COLUMN IF NOT EXISTS original_amount numeric(12,2),
  ADD COLUMN IF NOT EXISTS currency_code text NOT NULL DEFAULT 'KZT',
  ADD COLUMN IF NOT EXISTS fx_rate numeric(14,6);

DO $$
BEGIN
  IF to_regclass('public.inventory_movements') IS NULL THEN
    RETURN;
  END IF;
  ALTER TABLE public.inventory_movements DROP CONSTRAINT IF EXISTS inventory_movements_type_check;
  ALTER TABLE public.inventory_movements
    ADD CONSTRAINT inventory_movements_type_check CHECK (type = ANY (ARRAY[
      'sale'::text,
      'cancel_sale'::text,
      'restock'::text,
      'adjust'::text,
      'transfer_out'::text,
      'transfer_in'::text,
      'transfer_cancel'::text,
      'seller_goods_out'::text,
      'seller_goods_in'::text,
      'purchase'::text
    ]));
END
$$;

CREATE OR REPLACE FUNCTION public.wac_kzt_amount(p_original numeric, p_currency text, p_fx_rate numeric)
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_code text := upper(NULLIF(btrim(COALESCE(p_currency, 'KZT')), ''));
BEGIN
  IF p_original IS NULL OR p_original < 0 THEN
    RAISE EXCEPTION 'amount must be >= 0';
  END IF;
  IF v_code IS NULL OR v_code = 'KZT' THEN
    RETURN round(p_original, 2);
  END IF;
  IF v_code NOT IN ('CNY', 'USD') THEN
    RAISE EXCEPTION 'currency must be KZT, CNY or USD';
  END IF;
  IF p_fx_rate IS NULL OR p_fx_rate <= 0 THEN
    RAISE EXCEPTION 'fx_rate must be > 0';
  END IF;
  RETURN round(p_original * p_fx_rate, 2);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_sklad_city_id()
RETURNS uuid
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  v_id uuid;
  v_n int;
BEGIN
  SELECT COUNT(*) INTO v_n
  FROM public.cities c
  WHERE regexp_replace(lower(COALESCE(c.name, '')), '[^a-z0-9]', '', 'g') = 'sklad'
    AND COALESCE(c.is_active, true);
  SELECT c.id INTO v_id
  FROM public.cities c
  WHERE regexp_replace(lower(COALESCE(c.name, '')), '[^a-z0-9]', '', 'g') = 'sklad'
    AND COALESCE(c.is_active, true)
  ORDER BY c.id
  LIMIT 1;
  IF v_n IS DISTINCT FROM 1 OR v_id IS NULL THEN
    RAISE EXCEPTION 'SKLAD city must exist and stay unique';
  END IF;
  RETURN v_id;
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
BEGIN
  SELECT COALESCE(SUM(amount), 0) INTO v_charges
  FROM public.purchase_lot_charges WHERE lot_id = p_lot_id;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'product_id', i.product_id,
    'qty', i.qty,
    'factory_amount', i.factory_amount
  ) ORDER BY i.product_id), '[]'::jsonb)
    INTO v_items
  FROM public.purchase_lot_items i
  WHERE i.lot_id = p_lot_id;
  IF jsonb_array_length(v_items) = 0 THEN
    RETURN v_charges;
  END IF;
  v_alloc := public.wac_allocate_lot_charges(v_items, v_charges);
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
  IF NOT FOUND THEN
    RAISE EXCEPTION 'lot not found';
  END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'product_id', i.product_id,
    'qty', i.qty,
    'factory_amount', i.factory_amount,
    'factory_original', i.factory_original,
    'factory_currency', i.factory_currency,
    'factory_fx_rate', i.factory_fx_rate,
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
    'comment', c.comment
  ) ORDER BY c.kind, c.id), '[]'::jsonb)
    INTO v_charges
  FROM public.purchase_lot_charges c WHERE c.lot_id = p_lot_id;
  RETURN jsonb_build_object(
    'id', v_lot.id,
    'lot_number', v_lot.lot_number,
    'lot_date', v_lot.lot_date,
    'supplier', v_lot.supplier,
    'status', v_lot.status,
    'inbound_city_id', v_lot.inbound_city_id,
    'operation_id', v_lot.operation_id,
    'received_at', v_lot.received_at,
    'comment', v_lot.comment,
    'currency_code', v_lot.currency_code,
    'fx_rate', v_lot.fx_rate,
    'items', v_items,
    'charges', v_charges,
    'charges_total', COALESCE((SELECT SUM(amount) FROM public.purchase_lot_charges WHERE lot_id = p_lot_id), 0),
    'landed_total', COALESCE((SELECT SUM(landed_total) FROM public.purchase_lot_items WHERE lot_id = p_lot_id), 0)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_purchase_lot_list()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
BEGIN
  PERFORM public.wac_require_active_admin();
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'id', l.id,
      'lot_number', l.lot_number,
      'lot_date', l.lot_date,
      'supplier', l.supplier,
      'status', l.status,
      'operation_id', l.operation_id,
      'landed_total', COALESCE((SELECT SUM(i.landed_total) FROM public.purchase_lot_items i WHERE i.lot_id = l.id), 0),
      'created_at', l.created_at
    ) ORDER BY l.created_at DESC)
    FROM public.purchase_lots l
  ), '[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_purchase_lot_get(p_lot_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
BEGIN
  PERFORM public.wac_require_active_admin();
  RETURN public.wac_lot_to_json(p_lot_id);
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
  v_sklad uuid;
BEGIN
  v_admin := public.wac_require_active_admin();
  v_sklad := public.wac_sklad_city_id();
  v_id := NULLIF(p_payload->>'id', '')::uuid;
  v_op := COALESCE(NULLIF(p_payload->>'operation_id', '')::uuid, gen_random_uuid());

  IF v_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.purchase_lots WHERE id = v_id AND status = 'draft') THEN
      RAISE EXCEPTION 'only draft lots can be edited';
    END IF;
    UPDATE public.purchase_lots SET
      lot_number = NULLIF(btrim(p_payload->>'lot_number'), ''),
      lot_date = NULLIF(p_payload->>'lot_date', '')::date,
      supplier = NULLIF(btrim(p_payload->>'supplier'), ''),
      comment = NULLIF(btrim(p_payload->>'comment'), ''),
      currency_code = COALESCE(NULLIF(upper(p_payload->>'currency_code'), ''), 'KZT'),
      fx_rate = NULLIF(p_payload->>'fx_rate', '')::numeric,
      inbound_city_id = v_sklad,
      operation_id = v_op,
      updated_at = now()
    WHERE id = v_id;
    DELETE FROM public.purchase_lot_charges WHERE lot_id = v_id;
    DELETE FROM public.purchase_lot_items WHERE lot_id = v_id;
  ELSE
    INSERT INTO public.purchase_lots (
      lot_number, lot_date, supplier, comment, currency_code, fx_rate,
      inbound_city_id, operation_id, created_by, status
    ) VALUES (
      NULLIF(btrim(p_payload->>'lot_number'), ''),
      NULLIF(p_payload->>'lot_date', '')::date,
      NULLIF(btrim(p_payload->>'supplier'), ''),
      NULLIF(btrim(p_payload->>'comment'), ''),
      COALESCE(NULLIF(upper(p_payload->>'currency_code'), ''), 'KZT'),
      NULLIF(p_payload->>'fx_rate', '')::numeric,
      v_sklad,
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
      lot_id, product_id, qty, factory_amount, factory_original, factory_currency, factory_fx_rate
    ) VALUES (v_id, v_pid, v_qty, v_factory, v_orig, v_cur, v_rate);
  END LOOP;

  FOR v_charge IN SELECT value FROM jsonb_array_elements(COALESCE(p_payload->'charges', '[]'::jsonb))
  LOOP
    v_kind := v_charge->>'kind';
    v_cur := COALESCE(NULLIF(upper(v_charge->>'currency_code'), ''), 'KZT');
    v_orig := COALESCE((v_charge->>'original_amount')::numeric, (v_charge->>'amount')::numeric);
    v_rate := NULLIF(v_charge->>'fx_rate', '')::numeric;
    IF v_orig IS NULL OR v_orig <= 0 THEN
      CONTINUE;
    END IF;
    INSERT INTO public.purchase_lot_charges (
      lot_id, kind, amount, original_amount, currency_code, fx_rate, comment
    ) VALUES (
      v_id, v_kind, public.wac_kzt_amount(v_orig, v_cur, v_rate), v_orig, v_cur, v_rate,
      NULLIF(v_charge->>'comment', '')
    );
  END LOOP;

  PERFORM public.wac_lot_reallocate(v_id);
  RETURN public.wac_lot_to_json(v_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_receive_lot_apply(p_lot_id uuid, p_actor uuid)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_lot public.purchase_lots%ROWTYPE;
  v_sklad uuid;
  v_item record;
  v_before numeric;
  v_value numeric;
  v_qty_phys numeric;
  v_applied int := 0;
  v_ids uuid[] := ARRAY[]::uuid[];
BEGIN
  IF p_lot_id IS NULL THEN RAISE EXCEPTION 'lot_id required'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('wac:lot:' || p_lot_id::text));
  SELECT * INTO v_lot FROM public.purchase_lots WHERE id = p_lot_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'lot not found'; END IF;
  IF v_lot.status = 'received' THEN
    RETURN jsonb_build_object(
      'id', v_lot.id,
      'status', 'received',
      'applied', 0,
      'skipped_idempotent', 1
    );
  END IF;
  IF v_lot.status IS DISTINCT FROM 'draft' THEN
    RAISE EXCEPTION 'only draft lots can be received';
  END IF;

  v_sklad := public.wac_sklad_city_id();
  PERFORM public.wac_lot_reallocate(p_lot_id);

  IF NOT EXISTS (SELECT 1 FROM public.purchase_lot_items WHERE lot_id = p_lot_id) THEN
    RAISE EXCEPTION 'Received lot requires items';
  END IF;

  SELECT COALESCE(array_agg(product_id ORDER BY product_id), ARRAY[]::uuid[])
    INTO v_ids
  FROM public.purchase_lot_items WHERE lot_id = p_lot_id;
  PERFORM public.wac_lock_products(v_ids);

  FOR v_item IN
    SELECT * FROM public.purchase_lot_items WHERE lot_id = p_lot_id ORDER BY product_id
  LOOP
    v_before := COALESCE((
      SELECT qty_on_hand FROM public.inventory
      WHERE city_id = v_sklad AND product_id = v_item.product_id
    ), 0);
    UPDATE public.inventory
    SET qty_on_hand = qty_on_hand + v_item.qty, updated_at = now()
    WHERE city_id = v_sklad AND product_id = v_item.product_id;
    IF NOT FOUND THEN
      INSERT INTO public.inventory (city_id, product_id, qty_on_hand)
      VALUES (v_sklad, v_item.product_id, v_item.qty);
    END IF;
    IF to_regclass('public.inventory_movements') IS NOT NULL THEN
      INSERT INTO public.inventory_movements (city_id, product_id, type, qty_delta, created_by, note)
      VALUES (
        v_sklad, v_item.product_id, 'purchase', v_item.qty, p_actor,
        'purchase lot ' || p_lot_id::text
      );
    END IF;
    INSERT INTO public.product_cost_ledger (product_id, inventory_value, updated_at)
    VALUES (v_item.product_id, v_item.landed_total, now())
    ON CONFLICT (product_id) DO UPDATE
      SET inventory_value = public.product_cost_ledger.inventory_value + EXCLUDED.inventory_value,
          updated_at = now();
    INSERT INTO public.product_cost_events (
      product_id, event_type, qty, unit_cost, value_delta,
      operation_id, lot_id, actor_id, note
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
      SELECT qty_on_hand FROM public.inventory
      WHERE city_id = v_sklad AND product_id = v_item.product_id
    ), 0) THEN
      RAISE EXCEPTION 'WAC receive must increase Sklad qty';
    END IF;
    PERFORM v_value;
  END LOOP;

  UPDATE public.purchase_lots
  SET status = 'received',
      inbound_city_id = v_sklad,
      received_at = now(),
      updated_at = now()
  WHERE id = p_lot_id AND status = 'draft';

  RETURN jsonb_build_object(
    'id', p_lot_id,
    'status', 'received',
    'applied', v_applied,
    'skipped_idempotent', 0,
    'inbound_city_id', v_sklad
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_purchase_lot_receive(p_lot_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_admin uuid;
  v_status text;
BEGIN
  v_admin := public.wac_require_active_admin();
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  IF v_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'WAC receive blocked until activation';
  END IF;
  RETURN public.wac_receive_lot_apply(p_lot_id, v_admin);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_block_restock_when_wac_active()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NEW.type = 'restock' AND EXISTS (
    SELECT 1 FROM public.wac_system_state s WHERE s.id = true AND s.status = 'active'
  ) THEN
    RAISE EXCEPTION 'WAC active: use purchase lot receive, not restock';
  END IF;
  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.inventory_movements') IS NULL THEN
    RETURN;
  END IF;
  DROP TRIGGER IF EXISTS wac_block_restock_when_wac_active ON public.inventory_movements;
  CREATE TRIGGER wac_block_restock_when_wac_active
    BEFORE INSERT ON public.inventory_movements
    FOR EACH ROW EXECUTE FUNCTION public.wac_block_restock_when_wac_active();
END
$$;

REVOKE ALL ON FUNCTION public.wac_kzt_amount(numeric, text, numeric) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_sklad_city_id() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_lot_reallocate(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_lot_to_json(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_receive_lot_apply(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.wac_block_restock_when_wac_active() FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_purchase_lot_list() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_purchase_lot_get(uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_purchase_lot_save(jsonb) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_purchase_lot_receive(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_purchase_lot_list() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_purchase_lot_get(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_purchase_lot_save(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_purchase_lot_receive(uuid) TO authenticated;

COMMIT;
