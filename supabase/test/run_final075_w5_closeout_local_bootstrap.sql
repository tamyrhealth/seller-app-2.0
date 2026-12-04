-- Isolated local rehearsal schema matching hosted TEST leftovers. Not hosted. Not production.
-- Diagnostic lot, both WAC lots, three canceled sales, W8 shortage, live+void freight,
-- opening seller adjustment. Does not copy business RPCs.

BEGIN;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    CREATE ROLE anon NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    CREATE ROLE service_role NOLOGIN;
  END IF;
END $$;

CREATE TABLE public.wac_system_state (
  id boolean PRIMARY KEY DEFAULT true,
  status text NOT NULL,
  opening_applied_at timestamptz
);
INSERT INTO public.wac_system_state (id, status, opening_applied_at)
VALUES (true, 'active', now());

CREATE TABLE public.orders (
  id uuid PRIMARY KEY,
  seller_id uuid,
  status text NOT NULL,
  payment_type text,
  comment text,
  total_sum numeric(12,2),
  is_opening boolean DEFAULT false,
  is_historical boolean DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id),
  product_id uuid NOT NULL,
  qty numeric(12,3) NOT NULL,
  price numeric(12,2),
  cost_price_snapshot numeric(12,2),
  historical_commission_snapshot numeric(12,2)
);

CREATE TABLE public.purchase_lots (
  id uuid PRIMARY KEY,
  lot_number text,
  status text NOT NULL,
  operation_id uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.product_cost_ledger (
  product_id uuid PRIMARY KEY,
  inventory_value numeric(14,2) NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.product_cost_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL,
  event_type text NOT NULL,
  qty numeric(12,3) NOT NULL,
  unit_cost numeric(14,6),
  value_delta numeric(14,2) NOT NULL,
  operation_id uuid NOT NULL,
  note text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.inventory_movements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid,
  type text NOT NULL
);

CREATE TABLE public.seller_ledger (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id uuid,
  order_id uuid,
  entry_type text NOT NULL,
  amount numeric(12,2) NOT NULL,
  comment text,
  operation_id uuid
);

CREATE TABLE public.order_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL,
  amount numeric(12,2) NOT NULL,
  method text,
  kind text
);

CREATE TABLE public.finance_expenses (
  id uuid PRIMARY KEY,
  category text,
  amount numeric(12,2),
  comment text,
  capitalized_in_lot_id uuid,
  deleted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.inventory (
  city_id uuid NOT NULL,
  product_id uuid NOT NULL,
  qty_on_hand numeric(12,3) NOT NULL DEFAULT 0,
  qty_reserved numeric(12,3) NOT NULL DEFAULT 0,
  PRIMARY KEY (city_id, product_id)
);

CREATE TABLE public.stock_transfers (
  id uuid PRIMARY KEY,
  status text,
  transfer_number text,
  comment text,
  from_city_id uuid,
  to_city_id uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.stock_transfer_items (
  transfer_id uuid NOT NULL,
  product_id uuid NOT NULL,
  qty_sent numeric(12,3) NOT NULL,
  qty_received numeric(12,3) NOT NULL DEFAULT 0,
  qty_lost numeric(12,3) NOT NULL DEFAULT 0
);

CREATE TABLE public.seller_tariff_plans (
  id uuid PRIMARY KEY
);

CREATE TABLE public.seller_tariff_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  plan_id uuid NOT NULL REFERENCES public.seller_tariff_plans(id),
  product_id uuid NOT NULL,
  amount_kzt numeric(12,2) NOT NULL,
  effective_from timestamptz NOT NULL DEFAULT now(),
  effective_to timestamptz
);

CREATE TABLE public.seller_tariff_assignments (
  seller_id uuid NOT NULL,
  plan_id uuid NOT NULL REFERENCES public.seller_tariff_plans(id),
  effective_from timestamptz NOT NULL DEFAULT now(),
  effective_to timestamptz
);

CREATE TABLE public.seller_rate_overrides (
  seller_id uuid NOT NULL,
  product_id uuid NOT NULL,
  amount_kzt numeric(12,2) NOT NULL,
  effective_from timestamptz NOT NULL DEFAULT now(),
  effective_to timestamptz
);

CREATE TABLE public.opening_seller_drafts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  seller_id uuid NOT NULL,
  payable_to_seller numeric(12,2) NOT NULL,
  seller_owes_business numeric(12,2) NOT NULL,
  applied_operation_id uuid,
  comment text
);

CREATE OR REPLACE FUNCTION public.wac_physical_qty(p_product_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
AS $$
  SELECT CASE p_product_id
    WHEN '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2'::uuid THEN 167::numeric
    WHEN '9fcf6815-666f-412c-9726-9ebe9b2cedb9'::uuid THEN 107::numeric
    ELSE 0::numeric
  END;
$$;

CREATE OR REPLACE FUNCTION public.wac_current_unit(p_product_id uuid)
RETURNS numeric
LANGUAGE sql
STABLE
AS $$
  SELECT CASE p_product_id
    WHEN '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2'::uuid THEN round(130240::numeric / 167, 6)
    ELSE NULL
  END;
$$;

CREATE OR REPLACE FUNCTION public.wac_lot_balance_protect()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN COALESCE(NEW, OLD);
END;
$$;

CREATE OR REPLACE FUNCTION public.wac_lot_reallocate(p uuid)
RETURNS void LANGUAGE plpgsql AS $$ BEGIN END; $$;
CREATE OR REPLACE FUNCTION public.wac_receive_lot_apply(p uuid)
RETURNS void LANGUAGE plpgsql AS $$ BEGIN END; $$;
CREATE OR REPLACE FUNCTION public.admin_purchase_lot_save(p jsonb)
RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb; $$;
CREATE OR REPLACE FUNCTION public.admin_purchase_lot_receive(p uuid)
RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb; $$;

CREATE OR REPLACE FUNCTION public.seller_resolve_unit_rate(
  p_seller_id uuid,
  p_product_id uuid,
  p_at timestamptz
)
RETURNS TABLE(unit_rate numeric, plan_id uuid, missing_rate boolean)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  v_rate numeric(12,2);
  v_plan uuid;
BEGIN
  SELECT o.amount_kzt
    INTO v_rate
  FROM public.seller_rate_overrides o
  WHERE o.seller_id = p_seller_id
    AND o.product_id = p_product_id
    AND o.effective_from <= p_at
    AND (o.effective_to IS NULL OR o.effective_to > p_at)
  ORDER BY o.effective_from DESC
  LIMIT 1;
  IF FOUND THEN
    unit_rate := v_rate;
    plan_id := NULL;
    missing_rate := false;
    RETURN NEXT;
    RETURN;
  END IF;

  SELECT a.plan_id
    INTO v_plan
  FROM public.seller_tariff_assignments a
  WHERE a.seller_id = p_seller_id
    AND a.effective_from <= p_at
    AND (a.effective_to IS NULL OR a.effective_to > p_at)
  ORDER BY a.effective_from DESC
  LIMIT 1;

  IF v_plan IS NULL THEN
    unit_rate := NULL;
    plan_id := NULL;
    missing_rate := true;
    RETURN NEXT;
    RETURN;
  END IF;

  SELECT r.amount_kzt
    INTO v_rate
  FROM public.seller_tariff_rates r
  WHERE r.plan_id = v_plan
    AND r.product_id = p_product_id
    AND r.effective_from <= p_at
    AND (r.effective_to IS NULL OR r.effective_to > p_at)
  ORDER BY r.effective_from DESC
  LIMIT 1;
  IF NOT FOUND THEN
    unit_rate := NULL;
    plan_id := v_plan;
    missing_rate := true;
    RETURN NEXT;
    RETURN;
  END IF;

  unit_rate := v_rate;
  plan_id := v_plan;
  missing_rate := false;
  RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.wac_lot_balance_protect() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wac_lot_balance_protect() TO postgres;

REVOKE ALL ON TABLE public.purchase_lots FROM PUBLIC, anon, authenticated;
ALTER TABLE public.purchase_lots ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_lots FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.product_cost_ledger FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.product_cost_ledger TO authenticated;
ALTER TABLE public.product_cost_ledger ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_cost_ledger FORCE ROW LEVEL SECURITY;
CREATE POLICY product_cost_ledger_admin_select ON public.product_cost_ledger
  FOR SELECT TO authenticated USING (false);

REVOKE ALL ON TABLE public.order_items FROM PUBLIC, anon, authenticated;
GRANT SELECT (id, order_id, product_id, qty) ON TABLE public.order_items TO authenticated;

INSERT INTO public.seller_tariff_plans (id)
VALUES ('11111111-1111-4111-8111-111111111111');

INSERT INTO public.seller_tariff_rates (plan_id, product_id, amount_kzt, effective_from, effective_to)
VALUES
  ('11111111-1111-4111-8111-111111111111', '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 180, now(), NULL),
  ('11111111-1111-4111-8111-111111111111', '9fcf6815-666f-412c-9726-9ebe9b2cedb9', 40, now(), NULL);

INSERT INTO public.seller_tariff_assignments (seller_id, plan_id)
VALUES ('6a9c43dc-dfcd-46da-8faa-f9c097b97543', '11111111-1111-4111-8111-111111111111');

INSERT INTO public.opening_seller_drafts (
  seller_id, payable_to_seller, seller_owes_business, applied_operation_id, comment
) VALUES (
  '6a9c43dc-dfcd-46da-8faa-f9c097b97543',
  2000,
  500,
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'T075 opening seller'
);

INSERT INTO public.orders (id, seller_id, status, payment_type, comment, total_sum, is_opening, is_historical, created_at)
VALUES
  ('566c2120-9179-48af-ad0e-e76618abd530', '6a9c43dc-dfcd-46da-8faa-f9c097b97543',
   'canceled', 'cash', 'T075-W10-should-not', 450, false, false, now() - interval '3 days'),
  ('ea53f521-3182-4b4d-b023-5349a199074e', '6a9c43dc-dfcd-46da-8faa-f9c097b97543',
   'canceled', 'cash', 'T075-W5-sale', 1500, false, false, now() - interval '2 days'),
  ('84531da5-c65b-4700-8ff8-a51881f1ae85', '6a9c43dc-dfcd-46da-8faa-f9c097b97543',
   'canceled', 'cash', 'T075-W5-sale-after-lot', 1500, false, false, now() - interval '1 day');

INSERT INTO public.order_items (
  order_id, product_id, qty, price, cost_price_snapshot, historical_commission_snapshot
) VALUES
  ('566c2120-9179-48af-ad0e-e76618abd530', '9fcf6815-666f-412c-9726-9ebe9b2cedb9',
   1, 450, 150.00, 40),
  ('ea53f521-3182-4b4d-b023-5349a199074e', '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2',
   1, 1500, 779.26, 180),
  ('84531da5-c65b-4700-8ff8-a51881f1ae85', '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2',
   1, 1500, 779.26, 180);

INSERT INTO public.purchase_lots (id, lot_number, status, created_at)
VALUES
  ('a71c1296-b825-4b49-aa6f-1828699776bd', 'T075-JWT-COMMIT', 'received', now() - interval '4 days'),
  ('635628b9-9214-4336-ade4-980f5bee24e1', 'T075-WAC-1', 'received', now() - interval '2 days'),
  ('b5516d5e-baca-4e6f-843a-297926407308', 'T075-WAC-2', 'received', now() - interval '1 day');

INSERT INTO public.product_cost_ledger (product_id, inventory_value)
VALUES
  ('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 130240),
  ('9fcf6815-666f-412c-9726-9ebe9b2cedb9', 16050);

INSERT INTO public.product_cost_events (product_id, event_type, qty, unit_cost, value_delta, operation_id, note, created_at)
VALUES
  ('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 'purchase', 2, 520.000000, 1040.00,
   'a71c1296-b825-4b49-aa6f-1828699776bd', 'diagnostic lot', now() - interval '4 days'),
  ('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 'purchase', 10, 520.000000, 5200.00,
   '635628b9-9214-4336-ade4-980f5bee24e1', 'T075-WAC-1', now() - interval '2 days'),
  ('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 'sale', 1, 779.259259, -779.26,
   'ea53f521-3182-4b4d-b023-5349a199074e', 'prev W5 sale', now() - interval '2 days' + interval '1 hour'),
  ('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 'cancel_restore', 1, 779.259259, 779.26,
   'ea53f521-3182-4b4d-b023-5349a199074e', 'prev W5 cancel', now() - interval '2 days' + interval '2 hour'),
  ('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 'sale', 1, 779.259259, -779.26,
   '84531da5-c65b-4700-8ff8-a51881f1ae85', 'sale', now() - interval '1 day'),
  ('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 'cancel_restore', 1, 779.259259, 779.26,
   '84531da5-c65b-4700-8ff8-a51881f1ae85', 'cancel', now() - interval '1 day' + interval '1 hour'),
  ('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 'purchase', 5, 800.000000, 4000.00,
   'b5516d5e-baca-4e6f-843a-297926407308', 'T075-WAC-2', now() - interval '12 hours'),
  ('9fcf6815-666f-412c-9726-9ebe9b2cedb9', 'sale', 1, 150.000000, -150.00,
   '566c2120-9179-48af-ad0e-e76618abd530', 'W10 sale', now() - interval '3 days'),
  ('9fcf6815-666f-412c-9726-9ebe9b2cedb9', 'cancel_restore', 1, 150.000000, 150.00,
   '566c2120-9179-48af-ad0e-e76618abd530', 'W10 cancel', now() - interval '3 days' + interval '1 hour'),
  ('9fcf6815-666f-412c-9726-9ebe9b2cedb9', 'shortage', 1, 150.000000, -150.00,
   '8f7643ba-ce84-426a-b653-93f220a5c4ab', 'T075-W8-shortage', now() - interval '6 hours');

INSERT INTO public.inventory_movements (order_id, type)
VALUES
  ('566c2120-9179-48af-ad0e-e76618abd530', 'sale'),
  ('566c2120-9179-48af-ad0e-e76618abd530', 'cancel_sale'),
  ('ea53f521-3182-4b4d-b023-5349a199074e', 'sale'),
  ('ea53f521-3182-4b4d-b023-5349a199074e', 'cancel_sale'),
  ('84531da5-c65b-4700-8ff8-a51881f1ae85', 'sale'),
  ('84531da5-c65b-4700-8ff8-a51881f1ae85', 'cancel_sale');

INSERT INTO public.seller_ledger (seller_id, order_id, entry_type, amount, comment, operation_id)
VALUES
  ('6a9c43dc-dfcd-46da-8faa-f9c097b97543', NULL, 'adjustment', 1500,
   'T075 opening seller', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
  ('6a9c43dc-dfcd-46da-8faa-f9c097b97543', '566c2120-9179-48af-ad0e-e76618abd530', 'accrual', 40, 'W10 soap', NULL),
  ('6a9c43dc-dfcd-46da-8faa-f9c097b97543', '566c2120-9179-48af-ad0e-e76618abd530', 'reversal', -40, 'W10 soap reverse', NULL),
  ('6a9c43dc-dfcd-46da-8faa-f9c097b97543', 'ea53f521-3182-4b4d-b023-5349a199074e', 'accrual', 180, 'prev W5 ginger', NULL),
  ('6a9c43dc-dfcd-46da-8faa-f9c097b97543', 'ea53f521-3182-4b4d-b023-5349a199074e', 'reversal', -180, 'prev W5 reverse', NULL),
  ('6a9c43dc-dfcd-46da-8faa-f9c097b97543', '84531da5-c65b-4700-8ff8-a51881f1ae85', 'accrual', 180, 'last W5 ginger', NULL),
  ('6a9c43dc-dfcd-46da-8faa-f9c097b97543', '84531da5-c65b-4700-8ff8-a51881f1ae85', 'reversal', -180, 'last W5 reverse', NULL);

INSERT INTO public.order_payments (order_id, amount, method, kind)
VALUES
  ('566c2120-9179-48af-ad0e-e76618abd530', 450, 'cash', 'receipt'),
  ('566c2120-9179-48af-ad0e-e76618abd530', 450, 'cash', 'refund'),
  ('ea53f521-3182-4b4d-b023-5349a199074e', 1500, 'cash', 'receipt'),
  ('ea53f521-3182-4b4d-b023-5349a199074e', 1500, 'cash', 'refund'),
  ('84531da5-c65b-4700-8ff8-a51881f1ae85', 1500, 'cash', 'receipt'),
  ('84531da5-c65b-4700-8ff8-a51881f1ae85', 1500, 'cash', 'refund');

INSERT INTO public.finance_expenses (id, category, amount, comment, deleted_at)
VALUES
  ('f873cb3e-8768-488b-b9be-798ac25d1bbb', 'cargo', 200, 'T075-WAC-lot-freight', NULL),
  ('8ee976a9-4817-4ad7-a465-fddf3a558a93', 'cargo', 200, 'T075-WAC-lot-freight', now());

INSERT INTO public.stock_transfers (id, status, transfer_number, comment, from_city_id, to_city_id)
VALUES (
  '8f7643ba-ce84-426a-b653-93f220a5c4ab',
  'received',
  'T000002',
  'T075-W8',
  '1d8aad10-a67a-4078-a252-83bfb5c2b955',
  'f2aa6d76-b2c1-4e74-905a-69efd53b989b'
);

INSERT INTO public.stock_transfer_items (transfer_id, product_id, qty_sent, qty_received, qty_lost)
VALUES (
  '8f7643ba-ce84-426a-b653-93f220a5c4ab',
  '9fcf6815-666f-412c-9726-9ebe9b2cedb9',
  2, 1, 1
);

INSERT INTO public.inventory (city_id, product_id, qty_on_hand, qty_reserved)
VALUES
  ('1d8aad10-a67a-4078-a252-83bfb5c2b955', '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 127, 0),
  ('f2aa6d76-b2c1-4e74-905a-69efd53b989b', '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 30, 0),
  ('fd3d30c1-7fae-419a-abe1-37ecf1131a53', '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2', 10, 0),
  ('1d8aad10-a67a-4078-a252-83bfb5c2b955', '9fcf6815-666f-412c-9726-9ebe9b2cedb9', 39, 0),
  ('f2aa6d76-b2c1-4e74-905a-69efd53b989b', '9fcf6815-666f-412c-9726-9ebe9b2cedb9', 50, 0),
  ('fd3d30c1-7fae-419a-abe1-37ecf1131a53', '9fcf6815-666f-412c-9726-9ebe9b2cedb9', 18, 0);

COMMIT;
