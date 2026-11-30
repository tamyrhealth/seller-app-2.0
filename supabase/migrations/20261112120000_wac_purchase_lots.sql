-- 5.21E-B2: purchase lots + company WAC ledger (schema + admin read only).
-- Does not rewrite confirm_order, fulfill, cancel, transfer, restock, shortage, goods issue.
-- Does not seed opening balances or UPDATE inventory / products.cost_price.
-- WAC status stays preparing; activation is blocked until a later stage.
-- Do not apply until explicitly allowed.

BEGIN;

CREATE TABLE IF NOT EXISTS public.wac_system_state (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  status text NOT NULL DEFAULT 'preparing'
    CHECK (status = ANY (ARRAY['preparing'::text, 'active'::text])),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  note text
);

INSERT INTO public.wac_system_state (id, status)
SELECT true, 'preparing'
WHERE NOT EXISTS (SELECT 1 FROM public.wac_system_state);

CREATE TABLE IF NOT EXISTS public.purchase_lots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lot_number text,
  status text NOT NULL DEFAULT 'draft'
    CHECK (status = ANY (ARRAY['draft'::text, 'received'::text, 'void'::text])),
  inbound_city_id uuid REFERENCES public.cities(id) ON DELETE RESTRICT,
  received_at timestamptz,
  comment text,
  operation_id uuid NOT NULL,
  created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT purchase_lots_operation_id_key UNIQUE (operation_id),
  CONSTRAINT purchase_lots_lot_number_key UNIQUE (lot_number),
  CONSTRAINT purchase_lots_received_city_chk CHECK (
    status IS DISTINCT FROM 'received' OR inbound_city_id IS NOT NULL
  )
);

CREATE INDEX IF NOT EXISTS purchase_lots_status_idx
  ON public.purchase_lots (status, created_at DESC);

CREATE TABLE IF NOT EXISTS public.purchase_lot_charges (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lot_id uuid NOT NULL REFERENCES public.purchase_lots(id) ON DELETE RESTRICT,
  kind text NOT NULL CHECK (kind = ANY (ARRAY[
    'international_freight'::text,
    'cargo'::text,
    'duty'::text,
    'irrecoverable_tax'::text,
    'other_inbound'::text
  ])),
  amount numeric(12,2) NOT NULL,
  comment text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT purchase_lot_charges_amount_positive CHECK (amount > 0)
);

CREATE INDEX IF NOT EXISTS purchase_lot_charges_lot_idx
  ON public.purchase_lot_charges (lot_id);

CREATE TABLE IF NOT EXISTS public.purchase_lot_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lot_id uuid NOT NULL REFERENCES public.purchase_lots(id) ON DELETE RESTRICT,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  qty numeric(12,3) NOT NULL,
  factory_amount numeric(12,2) NOT NULL,
  allocated_charges numeric(12,2) NOT NULL DEFAULT 0,
  landed_total numeric(12,2) GENERATED ALWAYS AS (factory_amount + allocated_charges) STORED,
  landed_unit numeric(14,6) GENERATED ALWAYS AS (
    CASE
      WHEN qty > 0 THEN round((factory_amount + allocated_charges) / qty, 6)
      ELSE NULL
    END
  ) STORED,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT purchase_lot_items_qty_positive CHECK (qty > 0),
  CONSTRAINT purchase_lot_items_factory_nonneg CHECK (factory_amount >= 0),
  CONSTRAINT purchase_lot_items_allocated_nonneg CHECK (allocated_charges >= 0),
  CONSTRAINT purchase_lot_items_product_unique UNIQUE (lot_id, product_id)
);

CREATE INDEX IF NOT EXISTS purchase_lot_items_product_idx
  ON public.purchase_lot_items (product_id);

CREATE TABLE IF NOT EXISTS public.product_cost_ledger (
  product_id uuid PRIMARY KEY REFERENCES public.products(id) ON DELETE RESTRICT,
  inventory_value numeric(14,2) NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT product_cost_ledger_value_nonneg CHECK (inventory_value >= 0)
);

CREATE TABLE IF NOT EXISTS public.product_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  event_type text NOT NULL CHECK (event_type = ANY (ARRAY[
    'opening'::text,
    'purchase'::text,
    'sale'::text,
    'cancel_restore'::text,
    'goods_out'::text,
    'goods_in'::text,
    'shortage'::text,
    'true_up'::text,
    'adjust'::text
  ])),
  qty numeric(12,3) NOT NULL DEFAULT 0,
  unit_cost numeric(14,6),
  value_delta numeric(14,2) NOT NULL,
  operation_id uuid NOT NULL,
  lot_id uuid REFERENCES public.purchase_lots(id) ON DELETE RESTRICT,
  order_id uuid,
  transfer_id uuid,
  issue_id uuid,
  actor_id uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  note text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT product_cost_events_idempotency_key UNIQUE (operation_id, event_type, product_id)
);

CREATE INDEX IF NOT EXISTS product_cost_events_product_idx
  ON public.product_cost_events (product_id, created_at DESC);

ALTER TABLE public.wac_system_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.wac_system_state FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_lots ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_lots FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_lot_charges ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_lot_charges FORCE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_lot_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_lot_items FORCE ROW LEVEL SECURITY;
ALTER TABLE public.product_cost_ledger ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_cost_ledger FORCE ROW LEVEL SECURITY;
ALTER TABLE public.product_cost_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_cost_events FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.wac_system_state FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.purchase_lots FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.purchase_lot_charges FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.purchase_lot_items FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.product_cost_ledger FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.product_cost_events FROM PUBLIC, anon, authenticated;

GRANT ALL ON TABLE public.wac_system_state TO service_role;
GRANT ALL ON TABLE public.purchase_lots TO service_role;
GRANT ALL ON TABLE public.purchase_lot_charges TO service_role;
GRANT ALL ON TABLE public.purchase_lot_items TO service_role;
GRANT ALL ON TABLE public.product_cost_ledger TO service_role;
REVOKE ALL ON TABLE public.product_cost_events FROM service_role;
GRANT SELECT, INSERT ON TABLE public.product_cost_events TO service_role;

DROP POLICY IF EXISTS wac_system_state_admin_select ON public.wac_system_state;
CREATE POLICY wac_system_state_admin_select ON public.wac_system_state
  FOR SELECT TO authenticated
  USING (public.is_active_admin());

DROP POLICY IF EXISTS purchase_lots_admin_select ON public.purchase_lots;
CREATE POLICY purchase_lots_admin_select ON public.purchase_lots
  FOR SELECT TO authenticated
  USING (public.is_active_admin());

DROP POLICY IF EXISTS purchase_lot_charges_admin_select ON public.purchase_lot_charges;
CREATE POLICY purchase_lot_charges_admin_select ON public.purchase_lot_charges
  FOR SELECT TO authenticated
  USING (public.is_active_admin());

DROP POLICY IF EXISTS purchase_lot_items_admin_select ON public.purchase_lot_items;
CREATE POLICY purchase_lot_items_admin_select ON public.purchase_lot_items
  FOR SELECT TO authenticated
  USING (public.is_active_admin());

DROP POLICY IF EXISTS product_cost_ledger_admin_select ON public.product_cost_ledger;
CREATE POLICY product_cost_ledger_admin_select ON public.product_cost_ledger
  FOR SELECT TO authenticated
  USING (public.is_active_admin());

DROP POLICY IF EXISTS product_cost_events_admin_select ON public.product_cost_events;
CREATE POLICY product_cost_events_admin_select ON public.product_cost_events
  FOR SELECT TO authenticated
  USING (public.is_active_admin());

DROP POLICY IF EXISTS wac_tables_deny_write ON public.wac_system_state;
DROP POLICY IF EXISTS wac_system_state_deny_write ON public.wac_system_state;
CREATE POLICY wac_system_state_deny_write ON public.wac_system_state
  FOR ALL TO authenticated
  USING (false)
  WITH CHECK (false);

DROP POLICY IF EXISTS purchase_lots_deny_write ON public.purchase_lots;
CREATE POLICY purchase_lots_deny_write ON public.purchase_lots
  FOR INSERT TO authenticated
  WITH CHECK (false);

DROP POLICY IF EXISTS purchase_lots_deny_update ON public.purchase_lots;
CREATE POLICY purchase_lots_deny_update ON public.purchase_lots
  FOR UPDATE TO authenticated
  USING (false)
  WITH CHECK (false);

DROP POLICY IF EXISTS purchase_lots_deny_delete ON public.purchase_lots;
CREATE POLICY purchase_lots_deny_delete ON public.purchase_lots
  FOR DELETE TO authenticated
  USING (false);

DROP POLICY IF EXISTS purchase_lot_charges_deny_insert ON public.purchase_lot_charges;
CREATE POLICY purchase_lot_charges_deny_insert ON public.purchase_lot_charges
  FOR INSERT TO authenticated
  WITH CHECK (false);
DROP POLICY IF EXISTS purchase_lot_charges_deny_update ON public.purchase_lot_charges;
CREATE POLICY purchase_lot_charges_deny_update ON public.purchase_lot_charges
  FOR UPDATE TO authenticated
  USING (false);
DROP POLICY IF EXISTS purchase_lot_charges_deny_delete ON public.purchase_lot_charges;
CREATE POLICY purchase_lot_charges_deny_delete ON public.purchase_lot_charges
  FOR DELETE TO authenticated
  USING (false);

DROP POLICY IF EXISTS purchase_lot_items_deny_insert ON public.purchase_lot_items;
CREATE POLICY purchase_lot_items_deny_insert ON public.purchase_lot_items
  FOR INSERT TO authenticated
  WITH CHECK (false);
DROP POLICY IF EXISTS purchase_lot_items_deny_update ON public.purchase_lot_items;
CREATE POLICY purchase_lot_items_deny_update ON public.purchase_lot_items
  FOR UPDATE TO authenticated
  USING (false);
DROP POLICY IF EXISTS purchase_lot_items_deny_delete ON public.purchase_lot_items;
CREATE POLICY purchase_lot_items_deny_delete ON public.purchase_lot_items
  FOR DELETE TO authenticated
  USING (false);

DROP POLICY IF EXISTS product_cost_ledger_deny_insert ON public.product_cost_ledger;
CREATE POLICY product_cost_ledger_deny_insert ON public.product_cost_ledger
  FOR INSERT TO authenticated
  WITH CHECK (false);
DROP POLICY IF EXISTS product_cost_ledger_deny_update ON public.product_cost_ledger;
CREATE POLICY product_cost_ledger_deny_update ON public.product_cost_ledger
  FOR UPDATE TO authenticated
  USING (false);
DROP POLICY IF EXISTS product_cost_ledger_deny_delete ON public.product_cost_ledger;
CREATE POLICY product_cost_ledger_deny_delete ON public.product_cost_ledger
  FOR DELETE TO authenticated
  USING (false);

DROP POLICY IF EXISTS product_cost_events_deny_insert ON public.product_cost_events;
CREATE POLICY product_cost_events_deny_insert ON public.product_cost_events
  FOR INSERT TO authenticated
  WITH CHECK (false);
DROP POLICY IF EXISTS product_cost_events_deny_update ON public.product_cost_events;
CREATE POLICY product_cost_events_deny_update ON public.product_cost_events
  FOR UPDATE TO authenticated
  USING (false);
DROP POLICY IF EXISTS product_cost_events_deny_delete ON public.product_cost_events;
CREATE POLICY product_cost_events_deny_delete ON public.product_cost_events
  FOR DELETE TO authenticated
  USING (false);

CREATE OR REPLACE FUNCTION public.wac_system_state_protect()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'WAC system state cannot be deleted';
  END IF;
  IF TG_OP = 'INSERT' AND EXISTS (SELECT 1 FROM public.wac_system_state) THEN
    RAISE EXCEPTION 'WAC system state is a singleton';
  END IF;
  IF NEW.status IS DISTINCT FROM 'preparing' THEN
    RAISE EXCEPTION 'WAC system cannot be activated in this stage';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS wac_system_state_protect ON public.wac_system_state;
CREATE TRIGGER wac_system_state_protect
  BEFORE INSERT OR UPDATE OR DELETE ON public.wac_system_state
  FOR EACH ROW EXECUTE FUNCTION public.wac_system_state_protect();

CREATE OR REPLACE FUNCTION public.wac_lot_balance_protect()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_status text;
  v_charges numeric(12,2);
  v_allocated numeric(12,2);
BEGIN
  SELECT status INTO v_status
  FROM public.purchase_lots
  WHERE id = COALESCE(NEW.lot_id, OLD.lot_id);
  IF v_status IS DISTINCT FROM 'received' THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  SELECT COALESCE(SUM(amount), 0) INTO v_charges
  FROM public.purchase_lot_charges
  WHERE lot_id = COALESCE(NEW.lot_id, OLD.lot_id);
  SELECT COALESCE(SUM(allocated_charges), 0) INTO v_allocated
  FROM public.purchase_lot_items
  WHERE lot_id = COALESCE(NEW.lot_id, OLD.lot_id);
  IF v_charges IS DISTINCT FROM v_allocated THEN
    RAISE EXCEPTION 'Lot charges must equal allocated charges (no double count)';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS wac_lot_items_balance ON public.purchase_lot_items;
CREATE CONSTRAINT TRIGGER wac_lot_items_balance
  AFTER INSERT OR UPDATE OR DELETE ON public.purchase_lot_items
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.wac_lot_balance_protect();

DROP TRIGGER IF EXISTS wac_lot_charges_balance ON public.purchase_lot_charges;
CREATE CONSTRAINT TRIGGER wac_lot_charges_balance
  AFTER INSERT OR UPDATE OR DELETE ON public.purchase_lot_charges
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.wac_lot_balance_protect();

CREATE OR REPLACE FUNCTION public.wac_lot_received_protect()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_charges numeric(12,2);
  v_allocated numeric(12,2);
BEGIN
  IF NEW.status IS DISTINCT FROM 'received' THEN
    RETURN NEW;
  END IF;
  IF NEW.inbound_city_id IS NULL THEN
    RAISE EXCEPTION 'Received lot requires inbound city';
  END IF;
  SELECT COALESCE(SUM(amount), 0) INTO v_charges
  FROM public.purchase_lot_charges
  WHERE lot_id = NEW.id;
  SELECT COALESCE(SUM(allocated_charges), 0) INTO v_allocated
  FROM public.purchase_lot_items
  WHERE lot_id = NEW.id;
  IF v_charges IS DISTINCT FROM v_allocated THEN
    RAISE EXCEPTION 'Lot charges must equal allocated charges (no double count)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.purchase_lot_items WHERE lot_id = NEW.id) THEN
    RAISE EXCEPTION 'Received lot requires items';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS wac_lot_received_protect ON public.purchase_lots;
CREATE TRIGGER wac_lot_received_protect
  BEFORE UPDATE OF status ON public.purchase_lots
  FOR EACH ROW EXECUTE FUNCTION public.wac_lot_received_protect();

CREATE OR REPLACE FUNCTION public.wac_require_active_admin()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_active boolean;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  SELECT p.role, COALESCE(p.is_active, true)
    INTO v_role, v_active
  FROM public.profiles p
  WHERE p.id = v_uid;
  IF v_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'WAC permission denied';
  END IF;
  IF v_active IS NOT TRUE THEN
    RAISE EXCEPTION 'Account is inactive';
  END IF;
  RETURN v_uid;
END;
$$;

REVOKE ALL ON FUNCTION public.wac_require_active_admin() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wac_lock_product(p_product_id uuid)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  IF p_product_id IS NULL THEN
    RAISE EXCEPTION 'product_id required';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('wac:' || p_product_id::text));
END;
$$;

REVOKE ALL ON FUNCTION public.wac_lock_product(uuid) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wac_lock_products(p_ids uuid[])
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
  v_id uuid;
BEGIN
  IF p_ids IS NULL THEN
    RETURN;
  END IF;
  FOR v_id IN
    SELECT DISTINCT x
    FROM unnest(p_ids) AS x
    WHERE x IS NOT NULL
    ORDER BY 1
  LOOP
    PERFORM public.wac_lock_product(v_id);
  END LOOP;
END;
$$;

REVOKE ALL ON FUNCTION public.wac_lock_products(uuid[]) FROM PUBLIC, anon, authenticated, service_role;

-- qty_reserved is already inside qty_on_hand; do not add it to WAC qty.
CREATE OR REPLACE FUNCTION public.wac_physical_qty(p_product_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT round(
    GREATEST(COALESCE((
      SELECT SUM(i.qty_on_hand)
      FROM public.inventory i
      WHERE i.product_id = p_product_id
    ), 0), 0)
    + GREATEST(COALESCE((
      SELECT SUM(public.stock_transfer_remaining(ti.qty_sent, ti.qty_received, ti.qty_lost, ti.qty_returned))
      FROM public.stock_transfer_items ti
      JOIN public.stock_transfers t ON t.id = ti.transfer_id
      WHERE ti.product_id = p_product_id
        AND t.status IS DISTINCT FROM 'cancelled'
    ), 0), 0)
  , 3);
$$;

REVOKE ALL ON FUNCTION public.wac_physical_qty(uuid) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.wac_allocate_lot_charges(p_items jsonb, p_charges numeric)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_charges numeric(12,2);
  v_factory_sum numeric(12,2) := 0;
  v_qty_sum numeric(12,3) := 0;
  v_use_factory boolean;
  v_weight_sum numeric;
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
  v_ids uuid[] := ARRAY[]::uuid[];
BEGIN
  v_charges := round(COALESCE(p_charges, 0), 2);
  IF v_charges < 0 THEN
    RAISE EXCEPTION 'charges must be >= 0';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'lot items required';
  END IF;

  FOR v_item IN
    SELECT value
    FROM jsonb_array_elements(p_items) WITH ORDINALITY e(value, ord)
    ORDER BY (e.value->>'product_id')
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
  END LOOP;

  v_use_factory := v_factory_sum > 0;
  v_weight_sum := CASE WHEN v_use_factory THEN v_factory_sum ELSE v_qty_sum END;
  IF v_charges > 0 AND COALESCE(v_weight_sum, 0) <= 0 THEN
    RAISE EXCEPTION 'cannot allocate charges without factory value or qty';
  END IF;

  SELECT jsonb_array_length(p_items) INTO v_n;

  FOR v_item IN
    SELECT value
    FROM jsonb_array_elements(p_items) e
    ORDER BY (e.value->>'product_id')
  LOOP
    v_i := v_i + 1;
    v_pid := (v_item->>'product_id')::uuid;
    v_qty := round((v_item->>'qty')::numeric, 3);
    v_factory := round(COALESCE((v_item->>'factory_amount')::numeric, 0), 2);
    v_weight := CASE WHEN v_use_factory THEN v_factory ELSE v_qty END;
    IF v_charges = 0 THEN
      v_alloc := 0;
    ELSIF v_i = v_n THEN
      v_alloc := round(v_charges - v_run, 2);
    ELSE
      v_alloc := round(v_charges * v_weight / v_weight_sum, 2);
      v_run := round(v_run + v_alloc, 2);
    END IF;
    v_landed := round(v_factory + v_alloc, 2);
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'product_id', v_pid,
      'qty', v_qty,
      'factory_amount', v_factory,
      'allocated_charges', v_alloc,
      'landed_total', v_landed,
      'landed_unit', CASE WHEN v_qty > 0 THEN round(v_landed / v_qty, 6) ELSE NULL END
    ));
  END LOOP;

  RETURN v_out;
END;
$$;

REVOKE ALL ON FUNCTION public.wac_allocate_lot_charges(jsonb, numeric) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.admin_wac_system_status()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
DECLARE
  v_status text;
BEGIN
  PERFORM public.wac_require_active_admin();
  SELECT s.status INTO v_status FROM public.wac_system_state s WHERE s.id = true;
  RETURN jsonb_build_object(
    'status', COALESCE(v_status, 'preparing'),
    'active', false,
    'cost_price_is_not_wac', true
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_wac_product_costs()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
SET row_security = off
AS $$
BEGIN
  PERFORM public.wac_require_active_admin();
  RETURN jsonb_build_object(
    'status', COALESCE((SELECT status FROM public.wac_system_state WHERE id = true), 'preparing'),
    'active', false,
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'product_id', x.product_id,
        'qty_wac', x.qty_wac,
        'inventory_value', x.inventory_value,
        'unit_wac', CASE
          WHEN x.qty_wac > 0 THEN round(x.inventory_value / x.qty_wac, 6)
          ELSE NULL
        END
      ) ORDER BY x.product_id)
      FROM (
        SELECT
          l.product_id,
          public.wac_physical_qty(l.product_id) AS qty_wac,
          l.inventory_value
        FROM public.product_cost_ledger l
      ) x
    ), '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_wac_system_status() FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.admin_wac_product_costs() FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.admin_wac_system_status() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_wac_product_costs() TO authenticated;

DO $$
BEGIN
  IF to_regprocedure('public.auth_session_guard_write_trigger()') IS NOT NULL THEN
    EXECUTE 'DROP TRIGGER IF EXISTS auth_session_guard_purchase_lots ON public.purchase_lots';
    EXECUTE $t$CREATE TRIGGER auth_session_guard_purchase_lots
      BEFORE INSERT OR UPDATE OR DELETE ON public.purchase_lots
      FOR EACH ROW EXECUTE FUNCTION public.auth_session_guard_write_trigger()$t$;
    EXECUTE 'DROP TRIGGER IF EXISTS auth_session_guard_purchase_lot_items ON public.purchase_lot_items';
    EXECUTE $t$CREATE TRIGGER auth_session_guard_purchase_lot_items
      BEFORE INSERT OR UPDATE OR DELETE ON public.purchase_lot_items
      FOR EACH ROW EXECUTE FUNCTION public.auth_session_guard_write_trigger()$t$;
    EXECUTE 'DROP TRIGGER IF EXISTS auth_session_guard_purchase_lot_charges ON public.purchase_lot_charges';
    EXECUTE $t$CREATE TRIGGER auth_session_guard_purchase_lot_charges
      BEFORE INSERT OR UPDATE OR DELETE ON public.purchase_lot_charges
      FOR EACH ROW EXECUTE FUNCTION public.auth_session_guard_write_trigger()$t$;
    EXECUTE 'DROP TRIGGER IF EXISTS auth_session_guard_product_cost_ledger ON public.product_cost_ledger';
    EXECUTE $t$CREATE TRIGGER auth_session_guard_product_cost_ledger
      BEFORE INSERT OR UPDATE OR DELETE ON public.product_cost_ledger
      FOR EACH ROW EXECUTE FUNCTION public.auth_session_guard_write_trigger()$t$;
    EXECUTE 'DROP TRIGGER IF EXISTS auth_session_guard_product_cost_events ON public.product_cost_events';
    EXECUTE $t$CREATE TRIGGER auth_session_guard_product_cost_events
      BEFORE INSERT OR UPDATE OR DELETE ON public.product_cost_events
      FOR EACH ROW EXECUTE FUNCTION public.auth_session_guard_write_trigger()$t$;
    EXECUTE 'DROP TRIGGER IF EXISTS auth_session_guard_wac_system_state ON public.wac_system_state';
    EXECUTE $t$CREATE TRIGGER auth_session_guard_wac_system_state
      BEFORE INSERT OR UPDATE OR DELETE ON public.wac_system_state
      FOR EACH ROW EXECUTE FUNCTION public.auth_session_guard_write_trigger()$t$;
  END IF;
END
$$;

COMMIT;
