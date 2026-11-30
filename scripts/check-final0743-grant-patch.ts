import fs from 'node:fs';
import path from 'node:path';

function fail(msg: string): never {
  console.error('FAIL', msg);
  process.exit(1);
}

const root = path.resolve(__dirname, '..');
const patchRaw = fs.readFileSync(
  path.join(root, 'supabase/test/run_final075_grant_app_table_patch.sql'),
  'utf8'
);
const verify = fs.readFileSync(
  path.join(root, 'supabase/test/run_final075_grant_app_table_patch_verify.sql'),
  'utf8'
);
const patch = patchRaw.replace(/--[^\n]*/g, '');

if (/(^|[^\w])GRANT\s+ALL\b/i.test(patch)) fail('patch must not GRANT ALL');
if (/GRANT(?!\s+USAGE\s+ON\s+SCHEMA)[\s\S]{0,160}TO\s+anon\b/i.test(patch)) {
  fail('patch must not GRANT table/function rights to anon');
}
if (/GRANT[^\n;]*\bTRUNCATE\b/i.test(patch)) fail('patch must not GRANT TRUNCATE');
if (/DISABLE\s+ROW\s+LEVEL\s+SECURITY/i.test(patch)) fail('must not disable RLS');
if (/GRANT\s+EXECUTE\s+ON\s+ALL\s+FUNCTIONS/i.test(patch)) fail('must not GRANT EXECUTE ON ALL FUNCTIONS');
if (!/REVOKE\s+ALL\s+ON\s+ALL\s+FUNCTIONS[\s\S]+FROM\s+PUBLIC/i.test(patch)) {
  fail('must REVOKE function EXECUTE from PUBLIC');
}
if (!/GRANT SELECT \(\s*id, name, category, unit, price_retail/i.test(patch)) {
  fail('products SELECT must be column-level without cost_price');
}
if (/GRANT SELECT ON TABLE public\.products/i.test(patch)) fail('no table-level products SELECT');
if (/GRANT SELECT ON TABLE public\.order_items/i.test(patch)) fail('no table-level order_items SELECT');
if (/cost_price_snapshot/.test(patch) === false) fail('order_items grant must exclude cost_price_snapshot');
if (/GRANT INSERT, UPDATE ON TABLE public\.profiles/i.test(patch)) {
  fail('must not GRANT INSERT/UPDATE on profiles to authenticated');
}
if (!/REVOKE ALL ON TABLE public\.finance_expenses FROM authenticated/i.test(patch)) {
  fail('must keep finance_expenses without authenticated SELECT');
}
if (!/auth_sel_product_cost/i.test(verify)) fail('verify must assert cost column');
if (!/PUBLIC still has function EXECUTE/i.test(verify)) fail('verify must assert PUBLIC EXECUTE=0');

console.log('PASS check-final0743-grant-patch');
