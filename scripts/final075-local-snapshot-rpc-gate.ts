/**
 * Isolated local JWT gate for admin_order_item_cost_snapshots.
 * Refuses Production and hosted TEST refs. Does not mutate finance/stock.
 */
import { createClient } from '@supabase/supabase-js';
import { readFileSync } from 'fs';
import { join } from 'path';

const PROD_REF = 'vkdoosnksmezigdrqsxx';
const HOSTED_TEST_REF = 'vgfsbmmcsphmuweklvby';
const ITEM = '84531da5-c65b-4700-8ff8-a51881f1ae85';

function fail(msg: string): never {
  console.error('FAIL', msg);
  process.exit(1);
}

function loadEnv() {
  const raw = readFileSync(join(process.cwd(), '.env.test'), 'utf8');
  for (const line of raw.split(/\r?\n/)) {
    const t = line.trim();
    if (!t || t.startsWith('#') || !t.includes('=')) continue;
    const i = t.indexOf('=');
    const k = t.slice(0, i).trim();
    const v = t.slice(i + 1).trim();
    if (!process.env[k]) process.env[k] = v;
  }
}

function denied(msg: string): boolean {
  return /only admin|permission denied|not authenticated|not allowed|forbidden|wac permission denied/i.test(
    msg
  );
}

async function main() {
  loadEnv();
  const url = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').trim();
  const anon = (process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '').trim();
  const adminEmail = process.env.TEST_ADMIN_EMAIL || '';
  const adminPw = process.env.TEST_ADMIN_PASSWORD || '';
  const sellerEmail = process.env.TEST_SELLER_EMAIL || '';
  const sellerPw = process.env.TEST_SELLER_PASSWORD || '';
  const managerEmail = process.env.TEST_MANAGER_EMAIL || '';
  const managerPw = process.env.TEST_MANAGER_PASSWORD || '';
  if (!url || !anon) fail('missing local URL/anon');
  if (url.includes(PROD_REF) || url.includes(HOSTED_TEST_REF) || anon.includes(PROD_REF)) {
    fail('Refuse: this gate is local isolate only');
  }
  if (!url.includes('127.0.0.1') && !url.includes('localhost')) fail('Refuse: URL is not local');

  const anonClient = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } });
  const anonRpc = await anonClient.rpc('admin_order_item_cost_snapshots', { p_ids: [ITEM] });
  if (!anonRpc.error || !denied(anonRpc.error.message)) {
    fail(`anon snapshot rpc not denied: ${anonRpc.error?.message || 'allowed'}`);
  }
  console.log('PASS anon-deny');

  async function login(email: string, password: string) {
    const c = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data, error } = await c.auth.signInWithPassword({ email, password });
    if (error || !data.session) fail(`login ${email}: ${error?.message || 'no session'}`);
    const claim = await c.rpc('claim_active_auth_session');
    if (claim.error) fail(`claim ${email}: ${claim.error.message}`);
    return c;
  }

  const admin = await login(adminEmail, adminPw);
  const adminRpc = await admin.rpc('admin_order_item_cost_snapshots', { p_ids: [ITEM] });
  if (adminRpc.error && /only admin|permission denied for function|not authenticated/i.test(adminRpc.error.message)) {
    fail(`admin snapshot rpc denied: ${adminRpc.error.message}`);
  }
  if (adminRpc.error && !/only admin/i.test(adminRpc.error.message)) {
    console.log('PASS admin-rpc-reachable', adminRpc.error.message.slice(0, 120));
  } else {
    const rows = Array.isArray(adminRpc.data) ? adminRpc.data : [];
    console.log('PASS admin-rpc-ok', `rows=${rows.length}`);
  }

  const seller = await login(sellerEmail, sellerPw);
  const sellerRpc = await seller.rpc('admin_order_item_cost_snapshots', { p_ids: [ITEM] });
  if (!sellerRpc.error || !denied(sellerRpc.error.message)) {
    fail(`seller snapshot rpc not denied: ${sellerRpc.error?.message || 'allowed'}`);
  }
  console.log('PASS seller-deny');

  const manager = await login(managerEmail, managerPw);
  const mgrRpc = await manager.rpc('admin_order_item_cost_snapshots', { p_ids: [ITEM] });
  if (!mgrRpc.error || !denied(mgrRpc.error.message)) {
    fail(`manager snapshot rpc not denied: ${mgrRpc.error?.message || 'allowed'}`);
  }
  console.log('PASS manager-deny');

  const hidden = await seller.from('order_items').select('id,cost_price_snapshot').limit(1);
  if (!hidden.error || !/cost_price_snapshot|permission denied|column/i.test(hidden.error.message)) {
    fail(`seller column not hidden: ${hidden.error?.message || `rows=${(hidden.data || []).length}`}`);
  }
  console.log('PASS seller-column-hidden');
  console.log('LOCAL_SNAPSHOT_RPC_GATE_PASS');
}

main().catch((e) => fail(String(e?.message || e)));
