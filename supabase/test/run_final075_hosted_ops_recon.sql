-- READ ONLY. Hosted TEST leftover ops after failed Phase ops.
\set ON_ERROR_STOP on

DO $$
DECLARE
  r record;
BEGIN
  IF current_setting('app.final075_wac_activate_target', true) IS DISTINCT FROM 'vgfsbmmcsphmuweklvby' THEN
    RAISE EXCEPTION 'Refuse: GUC is not vgfsbmmcsphmuweklvby';
  END IF;
  RAISE NOTICE 'wac=% opening=%',
    (SELECT status FROM public.wac_system_state WHERE id = true),
    (SELECT opening_applied_at IS NOT NULL FROM public.wac_system_state WHERE id = true);

  FOR r IN
    SELECT id, category, amount, comment, capitalized_in_lot_id, deleted_at
    FROM public.finance_expenses
    WHERE comment = 'T075-WAC-lot-freight'
       OR id IN (
         'f873cb3e-8768-488b-b9be-798ac25d1bbb'::uuid,
         '8ee976a9-4817-4ad7-a465-fddf3a558a93'::uuid
       )
    ORDER BY created_at
  LOOP
    RAISE NOTICE 'expense id=% cat=% amount=% comment=% lot=% deleted=%',
      r.id, r.category, r.amount, r.comment, r.capitalized_in_lot_id, r.deleted_at;
  END LOOP;

  FOR r IN
    SELECT id, status, payment_type, comment, total_sum, is_opening, is_historical
    FROM public.orders
    WHERE id IN (
         'ea53f521-3182-4b4d-b023-5349a199074e'::uuid,
         '84531da5-c65b-4700-8ff8-a51881f1ae85'::uuid,
         '566c2120-9179-48af-ad0e-e76618abd530'::uuid
       )
       OR comment IN ('T075-W5-sale', 'T075-W5-sale-after-lot', 'T075-W10-should-not')
    ORDER BY created_at
  LOOP
    RAISE NOTICE 'order id=% status=% pay=% comment=% sum=% opening=% hist=%',
      r.id, r.status, r.payment_type, r.comment, r.total_sum, r.is_opening, r.is_historical;
  END LOOP;

  FOR r IN
    SELECT id, status, transfer_number, comment, from_city_id, to_city_id
    FROM public.stock_transfers
    WHERE id = '8f7643ba-ce84-426a-b653-93f220a5c4ab'::uuid
       OR comment = 'T075-W8'
    ORDER BY created_at
  LOOP
    RAISE NOTICE 'xfer id=% number=% status=% comment=%',
      r.id, r.transfer_number, r.status, r.comment;
  END LOOP;

  FOR r IN
    SELECT lot_number, status, id, operation_id
    FROM public.purchase_lots
    ORDER BY created_at
  LOOP
    RAISE NOTICE 'lot id=% number=% status=% op=%', r.id, r.lot_number, r.status, r.operation_id;
  END LOOP;

  FOR r IN
    SELECT product_id, inventory_value, updated_at
    FROM public.product_cost_ledger
    ORDER BY product_id
  LOOP
    RAISE NOTICE 'ledger product=% value=% updated=%',
      r.product_id, r.inventory_value, r.updated_at;
  END LOOP;

  FOR r IN
    SELECT i.city_id, i.product_id, i.qty_on_hand, i.qty_reserved
    FROM public.inventory i
    WHERE i.product_id IN (
      '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2'::uuid,
      '9fcf6815-666f-412c-9726-9ebe9b2cedb9'::uuid
    )
    ORDER BY i.city_id, i.product_id
  LOOP
    RAISE NOTICE 'inv city=% product=% on_hand=% reserved=%',
      r.city_id, r.product_id, r.qty_on_hand, r.qty_reserved;
  END LOOP;

  FOR r IN
    SELECT p.order_id, p.amount, p.method, p.kind
    FROM public.order_payments p
    WHERE p.order_id IN (
      'ea53f521-3182-4b4d-b023-5349a199074e'::uuid,
      '84531da5-c65b-4700-8ff8-a51881f1ae85'::uuid,
      '566c2120-9179-48af-ad0e-e76618abd530'::uuid
    )
  LOOP
    RAISE NOTICE 'pay order=% amount=% method=% kind=%', r.order_id, r.amount, r.method, r.kind;
  END LOOP;

  FOR r IN
    SELECT e.product_id, e.event_type, e.qty, left(COALESCE(e.note, ''), 80) AS note
    FROM public.product_cost_events e
    WHERE e.event_type IS DISTINCT FROM 'opening'
    ORDER BY e.created_at
  LOOP
    RAISE NOTICE 'cost_event product=% type=% qty=% note=%', r.product_id, r.event_type, r.qty, r.note;
  END LOOP;

  FOR r IN
    SELECT l.order_id, l.entry_type, l.amount
    FROM public.seller_ledger l
    WHERE l.order_id IN (
      'ea53f521-3182-4b4d-b023-5349a199074e'::uuid,
      '84531da5-c65b-4700-8ff8-a51881f1ae85'::uuid,
      '566c2120-9179-48af-ad0e-e76618abd530'::uuid
    )
    ORDER BY l.order_id, l.entry_type
  LOOP
    RAISE NOTICE 'ledger_sale order=% type=% amount=%', r.order_id, r.entry_type, r.amount;
  END LOOP;

  RAISE NOTICE 'ginger_phys=% ginger_ledger=% soap_phys=% soap_ledger=% events=% live_confirmed=% last_w5_comm=%/% agg_comm=%/% open_adj=%',
    public.wac_physical_qty('3f5382bc-448c-4aff-a1c7-3c2dd86dafc2'::uuid),
    (SELECT inventory_value FROM public.product_cost_ledger WHERE product_id = '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2'::uuid),
    public.wac_physical_qty('9fcf6815-666f-412c-9726-9ebe9b2cedb9'::uuid),
    (SELECT inventory_value FROM public.product_cost_ledger WHERE product_id = '9fcf6815-666f-412c-9726-9ebe9b2cedb9'::uuid),
    (SELECT COUNT(*) FROM public.product_cost_events),
    (SELECT COUNT(*) FROM public.orders o
      WHERE o.status = 'confirmed'
        AND COALESCE(o.is_historical, false) = false
        AND COALESCE(o.is_opening, false) = false),
    (SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type='accrual'),0) FROM public.seller_ledger WHERE order_id='84531da5-c65b-4700-8ff8-a51881f1ae85'::uuid),
    (SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type='reversal'),0) FROM public.seller_ledger WHERE order_id='84531da5-c65b-4700-8ff8-a51881f1ae85'::uuid),
    (SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type='accrual'),0) FROM public.seller_ledger
      WHERE order_id IN ('84531da5-c65b-4700-8ff8-a51881f1ae85'::uuid,'ea53f521-3182-4b4d-b023-5349a199074e'::uuid,'566c2120-9179-48af-ad0e-e76618abd530'::uuid)),
    (SELECT COALESCE(SUM(amount) FILTER (WHERE entry_type='reversal'),0) FROM public.seller_ledger
      WHERE order_id IN ('84531da5-c65b-4700-8ff8-a51881f1ae85'::uuid,'ea53f521-3182-4b4d-b023-5349a199074e'::uuid,'566c2120-9179-48af-ad0e-e76618abd530'::uuid)),
    (SELECT COALESCE(SUM(amount),0) FROM public.seller_ledger WHERE entry_type='adjustment');
END $$;
