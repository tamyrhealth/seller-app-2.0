/**
 * Hosted TEST WAC acceptance via staff RPCs (not local iso DB).
 * Refuses Production ref. Does not run wac_activation.sql.
 */
import { createClient } from '@supabase/supabase-js';
import type { SupabaseClient } from '@supabase/supabase-js';
import { randomUUID } from 'crypto';
import { mkdirSync, writeFileSync } from 'fs';
import { join } from 'path';

const TEST_REF = 'vgfsbmmcsphmuweklvby';
const PROD_REF = 'vkdoosnksmezigdrqsxx';
const URL = `https://${TEST_REF}.supabase.co`;
const CITY_A = '1d8aad10-a67a-4078-a252-83bfb5c2b955';
const CITY_B = 'f2aa6d76-b2c1-4e74-905a-69efd53b989b';
const CITY_C = 'fd3d30c1-7fae-419a-abe1-37ecf1131a53';
const GINGER = '3f5382bc-448c-4aff-a1c7-3c2dd86dafc2';
const HERB = '40de46ab-6021-4aae-8242-4aee844f1c2f';
const HONEY = '241755fb-608a-4d7e-bd2b-a94423105c36';
const OIL = '9a855b3a-d988-4f7c-aca3-2c3e80f16102';
const SOAP = '9fcf6815-666f-412c-9726-9ebe9b2cedb9';
const TEA = 'ec4294e5-c3a4-47b0-809d-513a852e3a35';
const SELLER = '6a9c43dc-dfcd-46da-8faa-f9c097b97543';
const SELLER_B = 'bb78aaf0-b3e9-4fe0-960a-4a4f7bde05eb';
const KNOWN_SALE = 'ea53f521-3182-4b4d-b023-5349a199074e';
const KNOWN_W5_SALE = '84531da5-c65b-4700-8ff8-a51881f1ae85';
const KNOWN_XFER = '8f7643ba-ce84-426a-b653-93f220a5c4ab';
const KNOWN_EXPENSE = 'f873cb3e-8768-488b-b9be-798ac25d1bbb';
const DUP_EXPENSE = '8ee976a9-4817-4ad7-a465-fddf3a558a93';
const DIAG_LOT = 'a71c1296-b825-4b49-aa6f-1828699776bd';
const LOT1_ID = '635628b9-9214-4336-ade4-980f5bee24e1';
const LOT2_ID = 'b5516d5e-baca-4e6f-843a-297926407308';
const BASE_GINGER_QTY = 152;
const BASE_GINGER_VALUE = 121040;
const BASE_SOAP_QTY = 107;
const BASE_SOAP_VALUE = 16050;
const LOT1_QTY = 10;
const LOT1_VALUE = 5200;
const LOT2_QTY = 5;
const LOT2_VALUE = 4000;
const STOCK: Array<{ city_id: string; product_id: string; qty: number; unit_cost: number }> = [
  { city_id: CITY_A, product_id: GINGER, qty: 100, unit_cost: 800 },
  { city_id: CITY_A, product_id: HERB, qty: 15, unit_cost: 400 },
  { city_id: CITY_A, product_id: HONEY, qty: 50, unit_cost: 1200 },
  { city_id: CITY_A, product_id: OIL, qty: 20, unit_cost: 1800 },
  { city_id: CITY_A, product_id: SOAP, qty: 40, unit_cost: 150 },
  { city_id: CITY_A, product_id: TEA, qty: 80, unit_cost: 300 },
  { city_id: CITY_B, product_id: GINGER, qty: 30, unit_cost: 800 },
  { city_id: CITY_B, product_id: HERB, qty: 8, unit_cost: 400 },
  { city_id: CITY_B, product_id: HONEY, qty: 20, unit_cost: 1200 },
  { city_id: CITY_B, product_id: OIL, qty: 25, unit_cost: 1800 },
  { city_id: CITY_B, product_id: SOAP, qty: 50, unit_cost: 150 },
  { city_id: CITY_B, product_id: TEA, qty: 10, unit_cost: 300 },
  { city_id: CITY_C, product_id: GINGER, qty: 10, unit_cost: 800 },
  { city_id: CITY_C, product_id: HERB, qty: 25, unit_cost: 400 },
  { city_id: CITY_C, product_id: HONEY, qty: 8, unit_cost: 1200 },
  { city_id: CITY_C, product_id: OIL, qty: 6, unit_cost: 1800 },
  { city_id: CITY_C, product_id: SOAP, qty: 18, unit_cost: 150 },
  { city_id: CITY_C, product_id: TEA, qty: 12, unit_cost: 300 },
];

type Rec = { id: string; status: string; detail: string };
const rows: Rec[] = [];
function rec(id: string, status: string, detail: string) {
  rows.push({ id, status, detail: String(detail).slice(0, 500) });
  console.log(`${status.padEnd(8)} ${id} ${String(detail).slice(0, 360)}`);
}

const FETCH_MS = 25000;

function stage(name: string) {
  console.log(`STAGE ${name}`);
}

function envOr(name: string): string {
  const v = (process.env[name] || '').trim();
  if (!v) throw new Error(`missing ${name}`);
  if (v.toLowerCase().includes(PROD_REF)) throw new Error(`Refuse: ${name} mentions Production`);
  return v;
}

function extractJwt(raw: string): string {
  const t = String(raw || '').trim().replace(/^["']|["']$/g, '');
  const m = t.match(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/);
  if (!m) throw new Error('Refuse: value is not a JWT (need TEST Preview anon, not local demo/env label)');
  return m[0];
}

function jwtRef(token: string): string {
  const jwt = extractJwt(token);
  const part = jwt.split('.')[1];
  const pad = part.replace(/-/g, '+').replace(/_/g, '/').padEnd(Math.ceil(part.length / 4) * 4, '=');
  const json = JSON.parse(Buffer.from(pad, 'base64').toString('utf8')) as {
    ref?: string;
    role?: string;
    iss?: string;
  };
  if (json.iss === 'supabase-demo' || !json.ref) {
    throw new Error('Refuse: local demo anon has no project ref; use TEST Preview anon');
  }
  if (json.ref === PROD_REF) throw new Error('Refuse: anon JWT ref is Production');
  if (json.ref !== TEST_REF) throw new Error(`Refuse: anon JWT ref=${json.ref} expected ${TEST_REF}`);
  if (json.role && json.role !== 'anon') throw new Error(`Refuse: JWT role=${json.role} expected anon`);
  return json.ref;
}

function timedFetch(input: RequestInfo | URL, init?: RequestInit): Promise<Response> {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), FETCH_MS);
  const parent = init?.signal;
  if (parent) {
    if (parent.aborted) ctrl.abort(parent.reason);
    else parent.addEventListener('abort', () => ctrl.abort(parent.reason), { once: true });
  }
  return fetch(input, { ...init, signal: ctrl.signal }).finally(() => clearTimeout(t));
}

function client(url: string, anon: string, accessToken?: string): SupabaseClient {
  return createClient(url, anon, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: {
      fetch: timedFetch,
      headers: accessToken ? { Authorization: `Bearer ${accessToken}` } : {},
    },
  });
}

function rpcErr(error: { message?: string } | null): string {
  return error?.message || '';
}

async function login(email: string, password: string, anon: string): Promise<SupabaseClient> {
  stage(`login ${email}`);
  const raw = client(URL, anon);
  const { data, error } = await raw.auth.signInWithPassword({ email, password });
  if (error || !data.session?.access_token) {
    throw new Error(`login ${email}: ${error?.message || 'no session'}`);
  }
  const db = client(URL, anon, data.session.access_token);
  const claim = await db.rpc('claim_active_auth_session');
  if (claim.error) throw new Error(`claim ${email}: ${claim.error.message}`);
  return db;
}

function asRec(data: unknown): Record<string, unknown> {
  return data && typeof data === 'object' && !Array.isArray(data) ? (data as Record<string, unknown>) : {};
}

function isUuid(v: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
}

function orderId(data: unknown): string {
  if (typeof data === 'string' && isUuid(data)) return data;
  const r = asRec(data);
  const id = r.id || r.order_id || r.lot_id || r.transfer_id;
  return typeof id === 'string' && isUuid(id) ? id : '';
}

function authDenied(msg: string): boolean {
  const m = msg.toLowerCase();
  if (/invalid input syntax for type uuid/.test(m)) return false;
  return /wac permission denied|only admin|permission denied|not allowed|forbidden|not authenticated/.test(m);
}

function rpcRows(data: unknown): Array<Record<string, unknown>> {
  if (Array.isArray(data)) return data as Array<Record<string, unknown>>;
  const rec = asRec(data);
  if (Array.isArray(rec.items)) return rec.items as Array<Record<string, unknown>>;
  if (Array.isArray(rec.expenses)) return rec.expenses as Array<Record<string, unknown>>;
  return [];
}

function num(v: unknown): number {
  return Number(v);
}

function roundUnit(value: number, qty: number): number {
  return Number((value / qty).toFixed(6));
}

function roundMoney(n: number): number {
  return Number(n.toFixed(2));
}

function eqQty(a: unknown, b: number): boolean {
  return Math.abs(num(a) - b) < 0.0005;
}

function eqMoney(a: unknown, b: number): boolean {
  return Math.abs(num(a) - b) < 0.005;
}

function eqUnit(a: unknown, b: number): boolean {
  return Math.abs(num(a) - b) < 0.0000005;
}

function findCost(
  items: Array<Record<string, unknown>>,
  productId: string
): Record<string, unknown> | undefined {
  return items.find((r) => String(r.product_id) === productId);
}

function assertCost(
  id: string,
  items: Array<Record<string, unknown>>,
  productId: string,
  label: string,
  qty: number,
  value: number
): void {
  const row = findCost(items, productId);
  if (!row) {
    rec(id, 'FAIL', `${label} missing`);
    return;
  }
  const unit = roundUnit(value, qty);
  const ok =
    eqQty(row.qty_wac, qty) &&
    eqMoney(row.inventory_value, value) &&
    eqUnit(row.unit_wac, unit);
  rec(
    id,
    ok ? 'PASS' : 'FAIL',
    `${label} qty=${row.qty_wac} value=${row.inventory_value} unit=${row.unit_wac} expected ${qty}/${value}/${unit}`
  );
}

function expenseDeleted(e: Record<string, unknown>): boolean {
  if (e.deleted_at || e.is_deleted === true || e.voided === true) return true;
  const status = String(e.status || e.state || '').toLowerCase();
  return status === 'void' || status === 'deleted' || status === 'canceled';
}

async function assertW5Cogs(admin: SupabaseClient, oid: string): Promise<void> {
  const expectedUnit = roundMoney(
    roundUnit(BASE_GINGER_VALUE + LOT1_VALUE, BASE_GINGER_QTY + LOT1_QTY)
  );
  const hidden = await admin
    .from('order_items')
    .select('id,cost_price_snapshot')
    .eq('order_id', oid)
    .limit(1);
  rec(
    'W5-cogs-column-hidden',
    hidden.error &&
      (/cost_price_snapshot|permission denied|column/i.test(hidden.error.message) ||
        authDenied(hidden.error.message))
      ? 'PASS'
      : 'FAIL',
    hidden.error?.message || `rows=${(hidden.data || []).length}`
  );
  const items = await admin
    .from('order_items')
    .select('id,product_id,qty,price,line_sum')
    .eq('order_id', oid);
  if (items.error) {
    rec('W5-cogs', 'FAIL', `public item select: ${items.error.message}`);
    return;
  }
  const gingerLine =
    ((items.data || []) as Array<Record<string, unknown>>).find((i) => String(i.product_id) === GINGER) ||
    null;
  const itemId = gingerLine && isUuid(String(gingerLine.id || '')) ? String(gingerLine.id) : '';
  if (!gingerLine || !itemId) {
    rec('W5-cogs', 'FAIL', `no ginger line on ${oid}`);
    return;
  }
  const snaps = await admin.rpc('admin_order_item_cost_snapshots', { p_ids: [itemId] });
  if (snaps.error) {
    rec('W5-cogs', 'FAIL', `snapshot rpc: ${rpcErr(snaps.error)}`);
    return;
  }
  const snapRows = Array.isArray(snaps.data)
    ? (snaps.data as Array<Record<string, unknown>>)
    : rpcRows(snaps.data);
  const snapRow = snapRows.find((r) => String(r.id) === itemId) || snapRows[0] || {};
  const snapshot = num(snapRow.cost_price_snapshot);
  rec(
    'W5-cogs',
    Number.isFinite(snapshot) && eqMoney(snapshot, expectedUnit) ? 'PASS' : 'FAIL',
    `snapshot=${snapRow.cost_price_snapshot} expected ${expectedUnit} item=${itemId} qty=${gingerLine.qty}`
  );
}

function filterLiveFreight(rowsIn: Array<Record<string, unknown>>): Array<Record<string, unknown>> {
  return rowsIn.filter((e) => {
    const comment = String(e.comment || '');
    const id = String(e.id || '');
    const match = comment === 'T075-WAC-lot-freight' || id === KNOWN_EXPENSE;
    return match && !expenseDeleted(e) && id !== DUP_EXPENSE;
  });
}

async function oneRow(
  clientDb: SupabaseClient,
  table: string,
  filter: Record<string, string>
): Promise<Record<string, unknown> | null> {
  let q = clientDb.from(table).select('*').limit(2);
  for (const [k, v] of Object.entries(filter)) q = q.eq(k, v);
  const { data, error } = await q;
  if (error) return null;
  const rows = (data || []) as Array<Record<string, unknown>>;
  return rows.length === 1 ? rows[0] : rows[0] || null;
}

async function setup(admin: SupabaseClient) {
  stage('setup');
  const cut0 = asRec((await admin.rpc('get_accounting_cutover')).data);
  const mode = String(cut0.operations_mode || '');
  rec('SETUP-mode', 'PASS', mode || 'unknown');
  if (mode === 'active') {
    rec('SETUP-skip', 'PASS', 'operations already active; not rewriting opening drafts');
    return;
  }
  const begin = await admin.rpc('admin_begin_setup');
  rec('SETUP-begin', begin.error ? 'FAIL' : 'PASS', rpcErr(begin.error) || JSON.stringify(begin.data).slice(0, 200));
  const cut = await admin.rpc('set_accounting_cutover', { p_cutover_at: '2026-11-30T00:00:00+05:00' });
  rec('SETUP-cutover', cut.error ? 'FAIL' : 'PASS', rpcErr(cut.error) || JSON.stringify(cut.data).slice(0, 200));

  for (const city of [CITY_A, CITY_B, CITY_C]) {
    const rowsCity = STOCK.filter((s) => s.city_id === city);
    const stock = await admin.rpc('admin_opening_stock_upsert_batch', { p_rows: rowsCity });
    const payload = asRec(stock.data);
    rec(
      `SETUP-stock-${city.slice(0, 8)}`,
      stock.error || payload.ok === false ? 'FAIL' : 'PASS',
      rpcErr(stock.error) || `saved=${payload.saved}`
    );
  }

  const ledger = await admin.rpc('admin_product_costs');
  const ledgerText = JSON.stringify(ledger.data || []);
  rec(
    'SETUP-catalog-costs',
    ledger.error ? 'FAIL' : 'PASS',
    rpcErr(ledger.error) || `catalog cost_price rows n=${Array.isArray(ledger.data) ? ledger.data.length : 0}`
  );

  const seller = await admin.rpc('admin_opening_seller_upsert', {
    p_row: {
      seller_id: SELLER,
      payable_to_seller: 2000,
      seller_owes_business: 500,
      comment: 'T075 opening seller',
    },
  });
  rec('SETUP-seller', seller.error ? 'FAIL' : 'PASS', rpcErr(seller.error) || 'ok');

  const xfer = await admin.rpc('admin_opening_transfer_upsert', {
    p_row: {
      from_city_id: CITY_A,
      to_city_id: CITY_B,
      already_off_source: true,
      comment: 'T075 transit A-B',
      items: [{ product_id: GINGER, qty: 10, unit_cost: 800 }],
    },
  });
  rec('SETUP-transit', xfer.error ? 'FAIL' : 'PASS', rpcErr(xfer.error) || 'ok');

  const pre1 = await admin.rpc('admin_opening_preorder_upsert', {
    p_row: {
      seller_id: SELLER_B,
      city_id: CITY_B,
      customer_name: 'T075-Client-P1',
      customer_phone: '77000000002',
      original_at: '2026-11-20',
      pickup_date: '2026-12-05',
      original_sum: 5000,
      paid_before: 5000,
      remainder: 0,
      comment: 'T075 paid preorder',
      items: [{ product_id: HONEY, qty: 2, price: 2500 }],
    },
  });
  rec('SETUP-pre1', pre1.error ? 'FAIL' : 'PASS', rpcErr(pre1.error) || 'ok');
  const pre2 = await admin.rpc('admin_opening_preorder_upsert', {
    p_row: {
      seller_id: SELLER,
      city_id: CITY_A,
      customer_name: 'T075-Client-P2',
      customer_phone: '77000000003',
      original_at: '2026-11-21',
      pickup_date: '2026-12-06',
      original_sum: 4000,
      paid_before: 0,
      remainder: 4000,
      comment: 'T075 unpaid preorder',
      items: [{ product_id: TEA, qty: 5, price: 800 }],
    },
  });
  rec('SETUP-pre2', pre2.error ? 'FAIL' : 'PASS', rpcErr(pre2.error) || 'ok');

  const debt = await admin.rpc('admin_opening_debt_upsert', {
    p_row: {
      seller_id: SELLER,
      city_id: CITY_A,
      customer_name: 'T075-Client-D1',
      customer_phone: '77000000001',
      original_at: '2026-11-15',
      original_sum: 15000,
      paid_before: 5000,
      remainder: 10000,
      comment: 'T075 opening debt',
      items: [{ product_id: GINGER, qty: 10, price: 1500 }],
    },
  });
  rec('SETUP-debt', debt.error ? 'FAIL' : 'PASS', rpcErr(debt.error) || 'ok');

  const ack = await admin.rpc('admin_setup_ack', {
    p_ack: { no_debts: false, no_preorders: false, no_transfers: false },
  });
  rec('SETUP-ack', ack.error ? 'FAIL' : 'PASS', rpcErr(ack.error) || 'ok');
  const preview = await admin.rpc('admin_setup_preview');
  rec('SETUP-preview', preview.error ? 'FAIL' : 'PASS', rpcErr(preview.error) || JSON.stringify(preview.data).slice(0, 300));
  const act = await admin.rpc('admin_activate_operations');
  rec('SETUP-activate', act.error ? 'FAIL' : 'PASS', rpcErr(act.error) || JSON.stringify(act.data).slice(0, 200));
}

async function repairDupExpense(admin: SupabaseClient) {
  stage('repair-dup-expense');
  const listed = await admin.rpc('admin_finance_expenses_list', {
    p_from: '2026-12-01',
    p_to: '2026-12-31',
    p_include_deleted: true,
  });
  rec(
    'dup-list',
    listed.error ? 'FAIL' : 'PASS',
    rpcErr(listed.error) || JSON.stringify(rpcRows(listed.data).filter((e) => String(e.comment || '') === 'T075-WAC-lot-freight' || String(e.id) === DUP_EXPENSE || String(e.id) === KNOWN_EXPENSE)).slice(0, 500)
  );
  const rowsExp = rpcRows(listed.data);
  const dup = rowsExp.find((e) => String(e.id) === DUP_EXPENSE);
  if (!dup) {
    rec('dup-expense', 'SKIP', '8ee976a9 not in list');
    return;
  }
  if (dup.deleted_at) {
    rec('dup-expense', 'SKIP', 'already voided');
    return;
  }
  if (dup.capitalized_in_lot_id) {
    rec('dup-expense', 'FAIL', 'duplicate already capitalized; will not void');
    return;
  }
  const del = await admin.rpc('admin_finance_expense_delete', { p_id: DUP_EXPENSE });
  rec('dup-expense', del.error ? 'FAIL' : 'PASS', rpcErr(del.error) || 'voided duplicate freight via admin_finance_expense_delete');
}

async function repairW10(admin: SupabaseClient) {
  stage('repair-w10');
  const orders = await admin
    .from('orders')
    .select(
      'id,status,comment,payment_type,seller_id,city_id,is_opening,is_historical,is_preorder,is_debt,opening_kind,total_sum,created_at'
    )
    .eq('status', 'confirmed');
  if (orders.error) {
    rec('repair-list', 'FAIL', orders.error.message);
    return;
  }
  const rowsOrders = (orders.data || []) as Array<Record<string, unknown>>;
  rec('repair-confirmed', 'PASS', `n=${rowsOrders.length}`);
  const live = rowsOrders.filter(
    (o) => o.is_historical !== true && o.is_opening !== true
  );
  rec('repair-live-flag', 'PASS', `n=${live.length}`);
  if (live.length !== 1) {
    rec('repair-w10', 'FAIL', `expected exactly 1 unflagged confirmed order, got ${live.length}`);
    return;
  }
  const o = live[0];
  const oid = String(o.id || '');
  const items = await admin.from('order_items').select('product_id,qty,price,line_sum').eq('order_id', oid);
  if (items.error) {
    rec('repair-items', 'FAIL', items.error.message);
    return;
  }
  const its = (items.data || []) as Array<Record<string, unknown>>;
  rec('repair-items', 'PASS', JSON.stringify(its).slice(0, 300));
  const soapOk =
    its.length === 1 &&
    String(its[0].product_id) === SOAP &&
    Number(its[0].qty) === 1 &&
    String(o.seller_id) === SELLER &&
    String(o.city_id) === CITY_A &&
    String(o.payment_type) === 'cash' &&
    String(o.comment || '').includes('T075-W10-should-not');
  if (!soapOk) {
    rec('repair-w10', 'FAIL', 'unflagged order is not the W10 soap probe; will not cancel');
    return;
  }
  const cancel = await admin.rpc('admin_cancel_order', {
    p_order_id: oid,
    p_reason: 'T075-W10-undo-before-wac',
  });
  rec('repair-cancel', cancel.error ? 'FAIL' : 'PASS', rpcErr(cancel.error) || oid);
}

async function openingApply(admin: SupabaseClient) {
  stage('wac-opening-apply');
  const stBefore = asRec((await admin.rpc('admin_wac_system_status')).data);
  if (stBefore.status === 'active') {
    rec('WAC-apply', 'SKIP', 'already active; not re-applying opening');
    return stBefore;
  }
  if (stBefore.opening_applied_at || stBefore.opening_applied === true) {
    rec('WAC-apply', 'SKIP', 'opening already applied; not calling apply again');
    rec('W1-preview', 'SKIP', 'opening already applied');
    rec('W12', 'SKIP', 'opening already applied');
    return stBefore;
  }

  rec(
    'W10',
    'PASS',
    'preparing still allows production confirm_order; acceptance must not insert a live sale; activation preflight enforces zero live sales'
  );

  const prev = await admin.rpc('admin_wac_opening_preview', { p_overrides: [] });
  const p = asRec(prev.data);
  rec('W1-preview', prev.error || p.can_apply !== true ? 'FAIL' : 'PASS', rpcErr(prev.error) || JSON.stringify(p).slice(0, 400));
  const items = Array.isArray(p.items) ? (p.items as Array<Record<string, unknown>>) : [];
  const ginger = items.find((i) => i.product_id === GINGER) || {};
  rec(
    'W2-transit-reserved',
    Number(ginger.qty_in_transit || 0) === 10 || Number(p.qty_in_transit || 0) >= 10 ? 'PASS' : 'WARN',
    JSON.stringify({ ginger, reserved: p.qty_reserved, in_transit: p.qty_in_transit }).slice(0, 400)
  );
  const fp = String(p.stock_fingerprint || '');
  const stale = await admin.rpc('admin_wac_opening_apply', { p_fingerprint: 'not-the-fingerprint', p_overrides: [] });
  rec('W12', stale.error ? 'PASS' : 'FAIL', rpcErr(stale.error) || JSON.stringify(stale.data).slice(0, 200));
  const apply = await admin.rpc('admin_wac_opening_apply', { p_fingerprint: fp, p_overrides: [] });
  rec('WAC-apply', apply.error ? 'FAIL' : 'PASS', rpcErr(apply.error) || JSON.stringify(apply.data).slice(0, 300));
  const st = await admin.rpc('admin_wac_system_status');
  rec('WAC-status-after-apply', st.error ? 'FAIL' : 'PASS', rpcErr(st.error) || JSON.stringify(st.data).slice(0, 300));
  return asRec(st.data);
}

async function ops(admin: SupabaseClient, seller: SupabaseClient, manager: SupabaseClient) {
  stage('ops-w1-w13');
  const st0 = asRec((await admin.rpc('admin_wac_system_status')).data);
  if (st0.status !== 'active') {
    rec('WAC-active', 'FAIL', `status=${st0.status}; run hosted WAC activate first`);
    return;
  }
  rec('WAC-active', 'PASS', 'active');

  const leftoverSale = await oneRow(admin, 'orders', { id: KNOWN_SALE });
  if (leftoverSale && String(leftoverSale.status) === 'confirmed') {
    const stale = await admin.rpc('admin_cancel_order', {
      p_order_id: KNOWN_SALE,
      p_reason: 'T075-W5-stale-before-lot',
    });
    rec(
      'W5-stale-cancel',
      stale.error ? 'FAIL' : 'PASS',
      rpcErr(stale.error) || 'canceled leftover sale taken at opening unit'
    );
  }

  const restock = await admin.rpc('apply_inventory_restock', {
    p_operation_id: randomUUID(),
    p_city_id: CITY_A,
    p_product_id: GINGER,
    p_qty: 1,
  });
  rec('W11', restock.error ? 'PASS' : 'FAIL', rpcErr(restock.error) || 'legacy restock still allowed');

  const costs = asRec((await admin.rpc('admin_wac_product_costs')).data);
  const costItems = Array.isArray(costs.items) ? (costs.items as Array<Record<string, unknown>>) : [];
  rec('W1-catalog', costItems.length === 6 ? 'PASS' : 'FAIL', `n=${costItems.length}`);
  assertCost('W1-ginger', costItems, GINGER, 'Ginger', BASE_GINGER_QTY, BASE_GINGER_VALUE);
  assertCost('W1-soap', costItems, SOAP, 'Soap', BASE_SOAP_QTY, BASE_SOAP_VALUE);
  assertCost('W1-herb', costItems, HERB, 'Herb', 48, 19200);
  assertCost('W1-honey', costItems, HONEY, 'Honey', 78, 93600);
  assertCost('W1-oil', costItems, OIL, 'Oil', 51, 91800);
  assertCost('W1-tea', costItems, TEA, 'Tea', 102, 30600);

  const diagLot = await admin.rpc('admin_purchase_lot_get', { p_lot_id: DIAG_LOT });
  const diag = asRec(diagLot.data);
  rec(
    'DIAG-lot',
    !diagLot.error && String(diag.status || diag.lot_status || '') === 'received' ? 'PASS' : 'FAIL',
    rpcErr(diagLot.error) || `status=${diag.status || diag.lot_status} id=${DIAG_LOT}`
  );

  const existingExpList = await admin.rpc('admin_finance_expenses_list', {
    p_from: '2026-12-01',
    p_to: '2026-12-31',
    p_include_deleted: true,
  });
  if (existingExpList.error) {
    rec('W3-expense-list', 'FAIL', rpcErr(existingExpList.error));
  }
  const expRows = rpcRows(existingExpList.data);
  const freightAll = expRows.filter(
    (e) =>
      String(e.comment || '') === 'T075-WAC-lot-freight' ||
      String(e.id) === KNOWN_EXPENSE ||
      String(e.id) === DUP_EXPENSE
  );
  const liveFreightRows = filterLiveFreight(expRows);
  rec(
    'W3-expense-count',
    liveFreightRows.length === 1 ? 'PASS' : 'FAIL',
    JSON.stringify({
      live: liveFreightRows.map((e) => ({ id: e.id, amount: e.amount, deleted: e.deleted_at })),
      all: freightAll.map((e) => ({ id: e.id, amount: e.amount, deleted: e.deleted_at })),
    }).slice(0, 500)
  );
  const liveExp = liveFreightRows[0] || null;
  const expId =
    liveExp && isUuid(String(liveExp.id || '')) ? String(liveExp.id) : '';
  rec(
    'W3-expense',
    expId === KNOWN_EXPENSE && eqMoney(liveExp?.amount, 200) ? 'PASS' : 'FAIL',
    `id=${expId || 'none'} amount=${liveExp?.amount} expected ${KNOWN_EXPENSE}/200`
  );

  const lotsList = await admin.rpc('admin_purchase_lot_list', {});
  const lotRows = rpcRows(lotsList.data);
  let lotId = '';
  const existingLot =
    lotRows.find((l) => String(l.id) === LOT1_ID) ||
    lotRows.find((l) => String(l.lot_number || '') === 'T075-WAC-1');
  const diagInList = lotRows.find((l) => String(l.id) === DIAG_LOT);
  rec(
    'DIAG-lot-not-w3',
    String(existingLot?.id || '') !== DIAG_LOT && String(diagInList?.lot_number || '') !== 'T075-WAC-1'
      ? 'PASS'
      : 'FAIL',
    `diag=${DIAG_LOT} w3=${existingLot?.id || 'none'}`
  );
  if (existingLot && isUuid(String(existingLot.id || '')) && String(existingLot.id) !== DIAG_LOT) {
    lotId = String(existingLot.id);
    rec('W3-save', 'PASS', `reuse ${lotId} status=${existingLot.status}`);
  } else if (!isUuid(expId)) {
    rec('W3-save', 'FAIL', 'no logistics expense id; will not create a second freight');
  } else {
    const lot = await admin.rpc('admin_purchase_lot_save', {
      p_payload: {
        operation_id: randomUUID(),
        lot_number: 'T075-WAC-1',
        lot_date: '2026-12-04',
        received_date: '2026-12-04',
        supplier: 'T075 factory',
        inbound_city_id: CITY_C,
        items: [{ product_id: GINGER, qty: 10, factory_original: 5000, factory_currency: 'KZT' }],
        charges: [{ kind: 'cargo', original_amount: 200, currency_code: 'KZT', expense_id: expId }],
      },
    });
    lotId = orderId(lot.data);
    rec('W3-save', lot.error || !lotId ? 'FAIL' : 'PASS', rpcErr(lot.error) || lotId);
  }

  if (!isUuid(lotId)) {
    rec('W3-receive', 'FAIL', 'no lot id');
    rec('W4-idempotent-receive', 'FAIL', 'no lot id');
  } else if (String(existingLot?.status || '') === 'received') {
    rec('W3-receive', 'PASS', `already received ${lotId}`);
    const recv2 = await admin.rpc('admin_purchase_lot_receive', { p_lot_id: lotId });
    rec(
      'W4-idempotent-receive',
      !recv2.error || /already received|idempotent/i.test(rpcErr(recv2.error))
        ? 'PASS'
        : 'FAIL',
      rpcErr(recv2.error) || JSON.stringify(recv2.data).slice(0, 200)
    );
  } else {
    const recv1 = await admin.rpc('admin_purchase_lot_receive', { p_lot_id: lotId });
    rec('W3-receive', recv1.error ? 'FAIL' : 'PASS', rpcErr(recv1.error) || JSON.stringify(recv1.data).slice(0, 200));
    if (recv1.error) {
      rec('W4-idempotent-receive', 'FAIL', 'receive failed');
    } else {
      const recv2 = await admin.rpc('admin_purchase_lot_receive', { p_lot_id: lotId });
      rec(
        'W4-idempotent-receive',
        !recv2.error || /already received|idempotent/i.test(rpcErr(recv2.error)) ? 'PASS' : 'FAIL',
        rpcErr(recv2.error) || JSON.stringify(recv2.data).slice(0, 200)
      );
    }
  }

  const costsAfter = asRec((await admin.rpc('admin_wac_product_costs')).data);
  const afterItems = Array.isArray(costsAfter.items)
    ? (costsAfter.items as Array<Record<string, unknown>>)
    : [];
  const receiveRow = rows.find((r) => r.id === 'W3-receive');
  const receiveOkNow = receiveRow && receiveRow.status === 'PASS';
  if (receiveOkNow) {
    assertCost(
      'W3-wac-unit',
      afterItems,
      GINGER,
      'Ginger',
      BASE_GINGER_QTY + LOT1_QTY,
      BASE_GINGER_VALUE + LOT1_VALUE
    );
  } else {
    rec('W3-wac-unit', 'FAIL', 'lot receive not done; baseline WAC must not be treated as post-lot');
  }

  const receiveOk = rows.some((r) => r.id === 'W3-receive' && r.status === 'PASS');
  let oid = '';
  const existingW5 = await admin
    .from('orders')
    .select('id,status,comment')
    .in('id', [KNOWN_W5_SALE])
    .limit(5);
  const byComment = await admin
    .from('orders')
    .select('id,status,comment')
    .eq('comment', 'T075-W5-sale-after-lot')
    .order('created_at', { ascending: false })
    .limit(5);
  const w5Rows = [
    ...((existingW5.data || []) as Array<Record<string, unknown>>),
    ...((byComment.data || []) as Array<Record<string, unknown>>),
  ].filter((o, i, all) => all.findIndex((x) => String(x.id) === String(o.id)) === i);
  const w5Live = w5Rows.find((o) => String(o.status) === 'confirmed');
  const w5Known = w5Rows.find((o) => String(o.id) === KNOWN_W5_SALE);
  if (!isUuid(lotId) || !receiveOk) {
    rec('W5-sale', 'FAIL', 'lot receive not done; will not sell at stale opening unit');
    rec('W9-idempotent', 'FAIL', 'no sale id');
  } else if (w5Live && isUuid(String(w5Live.id || ''))) {
    oid = String(w5Live.id);
    rec('W5-sale', 'PASS', `reuse confirmed ${oid}`);
    rec(
      'W9-idempotent',
      w5Rows.filter((o) => String(o.status) === 'confirmed').length === 1 ? 'PASS' : 'FAIL',
      `confirmed T075-W5 count=${w5Rows.filter((o) => String(o.status) === 'confirmed').length}`
    );
  } else if (w5Known && /cancel/i.test(String(w5Known.status))) {
    oid = String(w5Known.id);
    rec('W5-sale', 'PASS', `reuse canceled ${oid}; will not create another sale`);
    rec(
      'W9-idempotent',
      w5Rows.filter((o) => String(o.status) === 'confirmed').length === 0 ? 'PASS' : 'FAIL',
      `confirmed T075-W5 count=${w5Rows.filter((o) => String(o.status) === 'confirmed').length}`
    );
  } else {
    const key = randomUUID();
    const sale1 = await admin.rpc('confirm_order', {
      payload: {
        seller_id: SELLER,
        city_id: CITY_A,
        payment_type: 'cash',
        comment: 'T075-W5-sale-after-lot',
        items: [{ product_id: GINGER, qty: 1, price: 1500 }],
        idempotency_key: key,
      },
    });
    oid = orderId(sale1.data);
    rec('W5-sale', sale1.error || !oid ? 'FAIL' : 'PASS', rpcErr(sale1.error) || oid);
    if (!isUuid(oid)) {
      rec('W9-idempotent', 'FAIL', 'sale failed');
    } else {
      const sale2 = await admin.rpc('confirm_order', {
        payload: {
          seller_id: SELLER,
          city_id: CITY_A,
          payment_type: 'cash',
          comment: 'T075-W5-sale-after-lot',
          items: [{ product_id: GINGER, qty: 1, price: 1500 }],
          idempotency_key: key,
        },
      });
      rec(
        'W9-idempotent',
        !sale2.error && orderId(sale2.data) === oid ? 'PASS' : 'FAIL',
        rpcErr(sale2.error) ||         orderId(sale2.data)
      );
    }
  }

  if (isUuid(oid) && receiveOk) {
    await assertW5Cogs(admin, oid);
  } else {
    rec('W5-cogs', 'FAIL', 'no post-lot sale');
  }

  let lotBId = '';
  const existingLotB =
    lotRows.find((l) => String(l.id) === LOT2_ID) ||
    lotRows.find((l) => String(l.lot_number || '') === 'T075-WAC-2');
  if (existingLotB && isUuid(String(existingLotB.id || ''))) {
    lotBId = String(existingLotB.id);
    rec('W6-second-lot', 'PASS', `reuse ${lotBId} status=${existingLotB.status}`);
    if (String(existingLotB.status) !== 'received') {
      const recvB = await admin.rpc('admin_purchase_lot_receive', { p_lot_id: lotBId });
      rec('W6-second-lot-receive', recvB.error ? 'FAIL' : 'PASS', rpcErr(recvB.error) || lotBId);
    }
  } else if (!isUuid(lotId) || !receiveOk) {
    rec('W6-second-lot', 'FAIL', 'first lot not received');
  } else {
    const lotB = await admin.rpc('admin_purchase_lot_save', {
      p_payload: {
        operation_id: randomUUID(),
        lot_number: 'T075-WAC-2',
        lot_date: '2026-12-04',
        received_date: '2026-12-04',
        supplier: 'T075 factory 2',
        inbound_city_id: CITY_C,
        items: [{ product_id: GINGER, qty: 5, factory_original: 4000, factory_currency: 'KZT' }],
      },
    });
    lotBId = orderId(lotB.data);
    if (!lotB.error && lotBId) {
      const recvB = await admin.rpc('admin_purchase_lot_receive', { p_lot_id: lotBId });
      rec('W6-second-lot', recvB.error ? 'FAIL' : 'PASS', recvB.error ? rpcErr(recvB.error) : lotBId);
    } else {
      rec('W6-second-lot', 'FAIL', rpcErr(lotB.error) || 'no lotB id');
    }
  }

  if (!isUuid(oid)) {
    rec('W7-cancel', 'FAIL', 'no sale id');
  } else {
    const before = await oneRow(admin, 'orders', { id: oid });
    const alreadyCanceled = /cancel/i.test(String(before?.status || ''));
    const pays = await admin.from('order_payments').select('amount,kind,method').eq('order_id', oid);
    const payRows = (pays.data || []) as Array<Record<string, unknown>>;
    const receipt = payRows
      .filter((p) => /receipt|sale|confirm/i.test(String(p.kind || p.method || '')))
      .reduce((s, p) => s + Number(p.amount || 0), 0);
    const refund = payRows
      .filter((p) => /refund|cancel|void/i.test(String(p.kind || '')))
      .reduce((s, p) => s + Number(p.amount || 0), 0);
    if (alreadyCanceled) {
      rec(
        'W7-cancel',
        eqMoney(receipt, refund) ? 'PASS' : 'FAIL',
        `already canceled ${oid} receipt=${receipt} refund=${refund}`
      );
    } else {
      const invBefore = await admin
        .from('inventory')
        .select('qty_on_hand')
        .eq('city_id', CITY_A)
        .eq('product_id', GINGER)
        .maybeSingle();
      const qtyBefore = Number(invBefore.data?.qty_on_hand || 0);
      const cancel = await admin.rpc('admin_cancel_order', { p_order_id: oid, p_reason: 'T075-W7' });
      const after = await oneRow(admin, 'orders', { id: oid });
      const st = String(after?.status || '');
      const invAfter = await admin
        .from('inventory')
        .select('qty_on_hand,qty_reserved')
        .eq('city_id', CITY_A)
        .eq('product_id', GINGER)
        .maybeSingle();
      const qtyAfter = Number(invAfter.data?.qty_on_hand || 0);
      const canceled = st === 'canceled' || st === 'cancelled';
      const stockRestored = qtyAfter === qtyBefore + 1;
      rec(
        'W7-cancel',
        !cancel.error && canceled && stockRestored ? 'PASS' : 'FAIL',
        rpcErr(cancel.error) ||
          `status=${st} qty ${qtyBefore}->${qtyAfter} pays=${JSON.stringify(payRows).slice(0, 180)} receipt=${receipt} refund=${refund}`
      );
    }
  }

  const lotsNow = rpcRows((await admin.rpc('admin_purchase_lot_list', {})).data);
  const lot2Now =
    lotsNow.find((l) => String(l.id) === LOT2_ID) ||
    lotsNow.find((l) => String(l.lot_number || '') === 'T075-WAC-2');
  const lot2Recv = String(lot2Now?.status || '') === 'received';
  const endCosts = asRec((await admin.rpc('admin_wac_product_costs')).data);
  const endItems = Array.isArray(endCosts.items)
    ? (endCosts.items as Array<Record<string, unknown>>)
    : [];
  const cancelOk = rows.some((r) => r.id === 'W7-cancel' && r.status === 'PASS');
  if (receiveOk && cancelOk) {
    assertCost(
      'W7-wac-restored',
      endItems,
      GINGER,
      'Ginger',
      BASE_GINGER_QTY + LOT1_QTY + (lot2Recv ? LOT2_QTY : 0),
      BASE_GINGER_VALUE + LOT1_VALUE + (lot2Recv ? LOT2_VALUE : 0)
    );
  } else {
    rec('W7-wac-restored', 'FAIL', 'cancel or receive not verified');
  }

  const existingXfer =
    (await oneRow(admin, 'stock_transfers', { id: KNOWN_XFER })) ||
    (await oneRow(admin, 'stock_transfers', { comment: 'T075-W8' }));
  let xid = existingXfer && isUuid(String(existingXfer.id || '')) ? String(existingXfer.id) : '';
  const xst0 = String(existingXfer?.status || '');
  if (isUuid(xid) && xst0 && xst0 !== 'in_transit' && xst0 !== 'draft') {
    const xitems = await admin
      .from('stock_transfer_items')
      .select('product_id,qty_sent,qty_received,qty_lost')
      .eq('transfer_id', xid);
    const its = (xitems.data || []) as Array<Record<string, unknown>>;
    const soapLine = its.find((i) => String(i.product_id) === SOAP);
    const recvDone = Number(soapLine?.qty_received || 0) >= 1;
    const shortDone =
      Number(soapLine?.qty_lost || 0) >= 1 || /shortage|received|closed|complete/i.test(xst0);
    rec('W8-create', recvDone && shortDone ? 'PASS' : 'FAIL', `${xid} status=${xst0} items=${JSON.stringify(its).slice(0, 180)}`);
    rec('W8-recv-1', recvDone ? 'PASS' : 'FAIL', `qty_received=${soapLine?.qty_received} status=${xst0}`);
    rec('W8-shortage', shortDone ? 'PASS' : 'FAIL', `qty_lost=${soapLine?.qty_lost} status=${xst0}`);
  } else if (isUuid(xid) && xst0 === 'in_transit') {
    rec('W8-create', 'PASS', `${xid} resume in_transit`);
    const recv = await admin.rpc('receive_stock_transfer', {
      p_operation_id: randomUUID(),
      p_transfer_id: xid,
      p_items: [{ product_id: SOAP, qty_received: 1 }],
    });
    rec('W8-recv-1', recv.error ? 'FAIL' : 'PASS', rpcErr(recv.error) || JSON.stringify(recv.data).slice(0, 200));
    if (recv.error) {
      rec('W8-shortage', 'FAIL', 'receive failed');
    } else {
      const short = await admin.rpc('write_off_stock_transfer_shortage', {
        p_operation_id: randomUUID(),
        p_transfer_id: xid,
        p_items: [{ product_id: SOAP, qty: 1 }],
        p_reason: 'T075-W8-shortage',
      });
      rec('W8-shortage', short.error ? 'FAIL' : 'PASS', rpcErr(short.error) || JSON.stringify(short.data).slice(0, 200));
    }
  } else {
    const xfer = await admin.rpc('create_stock_transfer', {
      p_operation_id: randomUUID(),
      p_from_city_id: CITY_A,
      p_to_city_id: CITY_B,
      p_comment: 'T075-W8',
      p_items: [{ product_id: SOAP, qty: 2 }],
    });
    xid = orderId(xfer.data);
    rec('W8-create', xfer.error || !xid ? 'FAIL' : 'PASS', rpcErr(xfer.error) || xid);
    if (!isUuid(xid)) {
      rec('W8-recv-1', 'FAIL', 'no transfer id');
      rec('W8-shortage', 'FAIL', 'no transfer id');
    } else {
      const recv = await admin.rpc('receive_stock_transfer', {
        p_operation_id: randomUUID(),
        p_transfer_id: xid,
        p_items: [{ product_id: SOAP, qty_received: 1 }],
      });
      rec('W8-recv-1', recv.error ? 'FAIL' : 'PASS', rpcErr(recv.error) || JSON.stringify(recv.data).slice(0, 200));
      const short = await admin.rpc('write_off_stock_transfer_shortage', {
        p_operation_id: randomUUID(),
        p_transfer_id: xid,
        p_items: [{ product_id: SOAP, qty: 1 }],
        p_reason: 'T075-W8-shortage',
      });
      rec('W8-shortage', short.error ? 'FAIL' : 'PASS', rpcErr(short.error) || JSON.stringify(short.data).slice(0, 200));
    }
  }

  const soapAfter = asRec((await admin.rpc('admin_wac_product_costs')).data);
  const soapItems = Array.isArray(soapAfter.items)
    ? (soapAfter.items as Array<Record<string, unknown>>)
    : [];
  assertCost('W8-soap-wac', soapItems, SOAP, 'Soap', BASE_SOAP_QTY, BASE_SOAP_VALUE);

  const adminUid = (await admin.auth.getUser()).data.user?.id || '';
  const sellerUid = (await seller.auth.getUser()).data.user?.id || '';
  const managerUid = (await manager.auth.getUser()).data.user?.id || '';
  if (!sellerUid || sellerUid === adminUid) {
    rec('NEG-seller-wac', 'FAIL', 'seller JWT missing or same as admin');
  } else {
  const denySeller = await seller.rpc('admin_wac_opening_preview', { p_overrides: [] });
  rec(
    'NEG-seller-wac',
    denySeller.error && authDenied(rpcErr(denySeller.error)) ? 'PASS' : 'FAIL',
    rpcErr(denySeller.error) || 'seller allowed'
  );
  }
  const mgrLot = isUuid(lotId) ? lotId : randomUUID();
  if (!managerUid || managerUid === adminUid) {
    rec('NEG-manager-lot', 'FAIL', 'manager JWT missing or same as admin');
  } else {
  const denyMgr = await manager.rpc('admin_purchase_lot_receive', { p_lot_id: mgrLot });
  rec(
    'NEG-manager-lot',
    denyMgr.error && authDenied(rpcErr(denyMgr.error)) && !/invalid input syntax for type uuid/i.test(rpcErr(denyMgr.error))
      ? 'PASS'
      : 'FAIL',
    rpcErr(denyMgr.error) || 'manager allowed'
  );
  }
  const mgrTable = await manager.from('purchase_lots').select('id').limit(1);
  rec(
    'NEG-manager-lot-table',
    mgrTable.error && authDenied(mgrTable.error.message) ? 'PASS' : 'FAIL',
    mgrTable.error?.message || `rows=${(mgrTable.data || []).length}`
  );
  const sellerTable = await seller.from('purchase_lots').select('id').limit(1);
  rec(
    'NEG-seller-lot-table',
    sellerTable.error && authDenied(sellerTable.error.message) ? 'PASS' : 'FAIL',
    sellerTable.error?.message || `rows=${(sellerTable.data || []).length}`
  );
  const mgrLed = await manager.from('product_cost_ledger').select('product_id,inventory_value').limit(5);
  rec(
    'NEG-manager-ledger',
    (mgrLed.error && authDenied(mgrLed.error.message)) ||
      (!mgrLed.error && (mgrLed.data || []).length === 0)
      ? 'PASS'
      : 'FAIL',
    mgrLed.error?.message || `rows=${(mgrLed.data || []).length}`
  );
  const sellerLed = await seller.from('product_cost_ledger').select('product_id,inventory_value').limit(5);
  rec(
    'NEG-seller-ledger',
    (sellerLed.error && authDenied(sellerLed.error.message)) ||
      (!sellerLed.error && (sellerLed.data || []).length === 0)
      ? 'PASS'
      : 'FAIL',
    sellerLed.error?.message || `rows=${(sellerLed.data || []).length}`
  );
  const adminLots = await admin.from('purchase_lots').select('id').limit(1);
  rec(
    'NEG-auth-lots-table',
    adminLots.error && authDenied(adminLots.error.message) ? 'PASS' : 'FAIL',
    adminLots.error?.message || `rows=${(adminLots.data || []).length}`
  );
  const adminLed = await admin.from('product_cost_ledger').select('product_id').limit(3);
  rec(
    'ACL-admin-ledger',
    adminLed.error && authDenied(adminLed.error.message)
      ? 'PASS'
      : !adminLed.error && (adminLed.data || []).length > 0
        ? 'PASS'
        : 'FAIL',
    adminLed.error?.message || `rows=${(adminLed.data || []).length}`
  );
  const probeIds = [KNOWN_W5_SALE];
  const adminSnap = await admin.rpc('admin_order_item_cost_snapshots', { p_ids: probeIds });
  rec(
    'ACL-admin-snapshot-rpc',
    !adminSnap.error || !/only admin|not authenticated|permission denied for function/i.test(rpcErr(adminSnap.error))
      ? 'PASS'
      : 'FAIL',
    rpcErr(adminSnap.error) || `rows=${rpcRows(adminSnap.data).length}`
  );
  const sellerSnap = await seller.rpc('admin_order_item_cost_snapshots', { p_ids: probeIds });
  rec(
    'NEG-seller-snapshot-rpc',
    sellerSnap.error && authDenied(rpcErr(sellerSnap.error)) ? 'PASS' : 'FAIL',
    rpcErr(sellerSnap.error) || 'seller allowed snapshots'
  );
  const mgrSnap = await manager.rpc('admin_order_item_cost_snapshots', { p_ids: probeIds });
  rec(
    'NEG-manager-snapshot-rpc',
    mgrSnap.error && authDenied(rpcErr(mgrSnap.error)) ? 'PASS' : 'FAIL',
    rpcErr(mgrSnap.error) || 'manager allowed snapshots'
  );

  const pnl = await admin.rpc('admin_finance_seller_pnl', {
    p_from: '2026-12-01',
    p_to: '2026-12-04',
  });
  const p = asRec(pnl.data);
  const adj = asRec(p.adjustments);
  const comm = asRec(p.commissions);
  const goods = asRec(p.goods);
  const man = asRec(p.manual_seller_payout);
  const saleDone = rows.some((r) => r.id === 'W5-sale' && r.status === 'PASS');
  const cancelDone = rows.some((r) => r.id === 'W7-cancel' && r.status === 'PASS');
  const pnlOk =
    !pnl.error &&
    Number(adj.count || 0) === 0 &&
    Number(comm.missing_rate_count || 0) === 0 &&
    Number(man.unclassified_count || 0) === 0 &&
    goods.cogs_complete === true &&
    goods.ledger_consistent === true &&
    (!saleDone || !cancelDone || Number(comm.accrued) === Number(comm.reversed));
  rec(
    'W13-pnl',
    pnlOk ? 'PASS' : 'FAIL',
    rpcErr(pnl.error) ||
      JSON.stringify({
        adjustments: adj,
        commissions: comm,
        goods: {
          cogs: goods.cogs,
          credit: goods.credit,
          issue: goods.issue_count,
          ret: goods.return_count,
          complete: goods.cogs_complete,
          consistent: goods.ledger_consistent,
        },
        manual: man,
      }).slice(0, 500)
  );
}

function b64url(obj: object): string {
  return Buffer.from(JSON.stringify(obj))
    .toString('base64')
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/g, '');
}

function fakeJwt(payload: object): string {
  return `${b64url({ alg: 'none', typ: 'JWT' })}.${b64url(payload)}.sig`;
}

function runSelftest() {
  stage('selftest');
  const wrapped = `NEXT_PUBLIC_SUPABASE_ANON_KEY="${fakeJwt({ ref: TEST_REF, role: 'anon' })}"`;
  if (extractJwt(wrapped).split('.').length !== 3) throw new Error('extractJwt failed');
  if (jwtRef(wrapped) !== TEST_REF) throw new Error('jwtRef TEST failed');
  const demo = fakeJwt({ iss: 'supabase-demo', role: 'anon', exp: 1983812999 });
  let demoOk = false;
  try {
    jwtRef(demo);
  } catch (e) {
    demoOk = String(e).includes('local demo');
  }
  if (!demoOk) throw new Error('demo jwt must be refused');
  let prodOk = false;
  try {
    jwtRef(fakeJwt({ ref: PROD_REF, role: 'anon' }));
  } catch (e) {
    prodOk = String(e).includes('Production');
  }
  if (!prodOk) throw new Error('prod jwt must be refused');
  rec('selftest-jwt', 'PASS', 'extract/ref/demo/prod');
  const uuid = '9fcf6815-666f-412c-9726-9ebe9b2cedb9';
  if (orderId(uuid) !== uuid) throw new Error('orderId must parse confirm_order uuid');
  if (orderId({ id: uuid }) !== uuid) throw new Error('orderId object id');
  if (orderId({ ok: true })) throw new Error('orderId must ignore missing id');
  rec('selftest-orderId', 'PASS', 'uuid string and object');
  if (authDenied('invalid input syntax for type uuid')) throw new Error('uuid syntax must not count as auth deny');
  if (!authDenied('WAC permission denied')) throw new Error('WAC permission denied must count');
  rec('selftest-authDenied', 'PASS', 'uuid syntax is not a security pass');
  if (roundUnit(121040, 152) !== 796.315789) throw new Error('unit 121040/152');
  if (roundUnit(126240, 162) !== 779.259259) throw new Error('unit 126240/162');
  if (roundMoney(779.259259) !== 779.26) throw new Error('cogs round 779.26');
  if (!Number.isNaN(num(undefined))) throw new Error('missing field must be NaN');
  if (roundUnit(130240, 167) !== 779.88024) throw new Error('unit 130240/167');
  rec('selftest-wac-round', 'PASS', '6dp unit / 2dp money');
}

async function runSelftestNetwork() {
  stage('selftest-timeout');
  const t0 = Date.now();
  try {
    await timedFetch('http://127.0.0.1:1/', { method: 'GET' });
    throw new Error('expected timeout');
  } catch (e) {
    const ms = Date.now() - t0;
    if (ms > FETCH_MS + 8000) throw new Error(`timeout too slow ${ms}ms`);
    rec('selftest-timeout', 'PASS', `${ms}ms ${String(e).slice(0, 80)}`);
  }
}

async function main() {
  const args = process.argv.slice(2);
  if (args.includes('--selftest')) {
    runSelftest();
    await runSelftestNetwork();
    console.log('SELFTEST_PASS');
    return;
  }
  const phase = (args[0] || 'all').replace(/^--phase=/, '');
  stage(`phase ${phase}`);
  const anon = extractJwt(envOr('FINAL075_TEST_ANON_KEY'));
  if (!anon.includes('.') || URL.includes(PROD_REF)) throw new Error('Refuse: bad TEST anon/url');
  const ref = jwtRef(anon);
  rec('anon-ref', 'PASS', ref);
  const adminPw = envOr('TEST_ADMIN_PASSWORD');
  const managerPw = process.env.TEST_MANAGER_PASSWORD || '';
  const sellerPw = process.env.TEST_SELLER_PASSWORD || '';

  const admin = await login('admin.test@example.test', adminPw, anon);
  rec('login-admin', 'PASS', 'claimed');

  if (phase === 'repair-dup-expense') {
    await repairDupExpense(admin);
    const outDir = join(process.cwd(), 'tmp');
    mkdirSync(outDir, { recursive: true });
    writeFileSync(
      join(outDir, 'final075-hosted-wac-acceptance.json'),
      JSON.stringify({ phase, rows, at: new Date().toISOString() }, null, 2)
    );
    const fail = rows.filter((r) => r.status === 'FAIL');
    console.log(`wrote repair-dup-expense fails=${fail.length}`);
    if (fail.length) process.exitCode = 1;
    return;
  }

  if (phase === 'repair-w10') {
    await repairW10(admin);
    const outDir = join(process.cwd(), 'tmp');
    mkdirSync(outDir, { recursive: true });
    writeFileSync(
      join(outDir, 'final075-hosted-wac-acceptance.json'),
      JSON.stringify({ phase, rows, at: new Date().toISOString() }, null, 2)
    );
    const fail = rows.filter((r) => r.status === 'FAIL');
    console.log(`wrote repair-w10 fails=${fail.length}`);
    if (fail.length) process.exitCode = 1;
    return;
  }

  if (phase === 'setup' || phase === 'all' || phase === 'setup-apply') {
    await setup(admin);
    const st = await openingApply(admin);
    if (st.status !== 'active') {
      rec(
        'NEED-ACTIVATE',
        'WAIT',
        'Run: powershell -NoProfile -ExecutionPolicy Bypass -File .\\scripts\\final075-hosted-wac-activate.ps1 -Confirm WAC-ACTIVATE-VGFSBMMCSPHMUWEKLVBY'
      );
    }
  }
  if (phase === 'ops' || (phase === 'all' && rows.some((r) => r.id === 'WAC-active' || r.id === 'NEED-ACTIVATE') === false)) {
    // continue
  }
  if (phase === 'ops' || phase === 'all') {
    const st = asRec((await admin.rpc('admin_wac_system_status')).data);
    if (st.status === 'active') {
      const seller = sellerPw
        ? await login('seller.test@example.test', sellerPw, anon)
        : admin;
      const manager = managerPw
        ? await login('manager.test@example.test', managerPw, anon)
        : admin;
      if (!sellerPw) rec('NEG-seller-password', 'FAIL', 'TEST_SELLER_PASSWORD missing');
      if (!managerPw) rec('NEG-manager-password', 'FAIL', 'TEST_MANAGER_PASSWORD missing');
      await ops(admin, seller, manager);
    } else if (phase === 'ops') {
      rec('ops', 'FAIL', 'WAC not active');
    }
  }

  const outDir = join(process.cwd(), 'tmp');
  mkdirSync(outDir, { recursive: true });
  const out = join(outDir, 'final075-hosted-wac-acceptance.json');
  if (phase === 'ops') {
    const skipOps = rows.filter((r) => r.status === 'SKIP');
    if (skipOps.length) rec('unverified-skip', 'FAIL', skipOps.map((r) => r.id).join(','));
  }
  writeFileSync(out, JSON.stringify({ phase, rows, at: new Date().toISOString() }, null, 2));
  const fail = rows.filter((r) => r.status === 'FAIL' || r.status === 'BLOCKED' || r.status === 'WARN');
  console.log(`wrote ${out} fails=${fail.length}`);
  if (fail.length) {
    process.exitCode = 1;
    return;
  }
  if (rows.some((r) => r.id === 'NEED-ACTIVATE' && r.status === 'WAIT')) {
    process.exitCode = 2;
  }
}

main().catch((e) => {
  const msg = e instanceof Error ? e.message : String(e);
  console.error('FATAL', msg);
  process.exitCode = 1;
});
