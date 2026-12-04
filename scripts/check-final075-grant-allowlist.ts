import fs from 'node:fs';
import path from 'node:path';

function fail(msg: string): never {
  console.error('FAIL', msg);
  process.exit(1);
}

const root = path.resolve(__dirname, '..');
const patch = fs.readFileSync(path.join(root, 'supabase/test/run_final075_grant_app_table_patch.sql'), 'utf8');
const point = fs.readFileSync(path.join(root, 'supabase/test/run_final075_grant_tariff_plan_upsert.sql'), 'utf8');
const verify = fs.readFileSync(path.join(root, 'supabase/test/run_final075_grant_tariff_plan_upsert_verify.sql'), 'utf8');

const required = [
  'admin_seller_tariff_plan_upsert',
  'cancel_order_report',
  'admin_cancel_order_report',
  'set_accounting_cutover',
  'admin_begin_setup',
  'admin_activate_operations',
  'confirm_order',
];
for (const name of required) {
  if (!patch.includes(`'${name}'`)) fail(`allowlist missing ${name}`);
}
if (/GRANT ALL ON/i.test(point)) fail('point patch must not GRANT ALL ON');
if (!point.includes('assert_active_auth_session')) fail('point patch must require session wrap');
if (!point.includes('seller_commission_require_active_admin')) fail('point patch must require admin gate');
if (!point.includes('admin_seller_tariff_plan_upsert__session_body')) fail('point patch must revoke session_body');
if (!verify.includes('auth_exec_wrap') && !verify.includes('EXECUTE')) fail('point verify missing EXECUTE checks');
if (patch.includes('session_body')) fail('main allowlist must not GRANT session_body by name');
if (patch.includes("'apply_order_cancel_report'")) fail('allowlist must not GRANT inner apply_order_cancel_report');

const revokeInner = fs.readFileSync(
  path.join(root, 'supabase/test/run_final075_revoke_apply_order_cancel_report.sql'),
  'utf8'
);
if (/GRANT ALL ON/i.test(revokeInner)) fail('inner revoke patch must not GRANT ALL ON');
if (!revokeInner.includes('REVOKE ALL ON FUNCTION public.apply_order_cancel_report')) {
  fail('inner revoke patch must REVOKE apply_order_cancel_report');
}
if (!revokeInner.includes('GRANT EXECUTE ON FUNCTION public.apply_order_cancel_report(uuid, text) TO postgres')) {
  fail('inner revoke patch must GRANT postgres only');
}

const internalVerify = fs.readFileSync(
  path.join(root, 'supabase/test/run_final075_grant_exec_internal_verify.sql'),
  'utf8'
);
if (!internalVerify.includes('apply_order_cancel_report')) {
  fail('internal verify must include apply_order_cancel_report');
}

const cancelSql = fs.readFileSync(
  path.join(root, 'supabase/test/run_final075_grant_cancel_order_report.sql'),
  'utf8'
);
if (/GRANT ALL ON/i.test(cancelSql)) fail('cancel report patch must not GRANT ALL ON');
if (!cancelSql.includes('assert_active_auth_session')) fail('cancel report patch must require session wrap');
if (!cancelSql.includes('cancel_order_report__session_body')) fail('cancel report patch must revoke session_body');

console.log('PASS check-final075-grant-allowlist');
