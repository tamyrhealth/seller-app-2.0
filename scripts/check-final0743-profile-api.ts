import fs from 'node:fs';
import path from 'node:path';

function fail(msg: string): never {
  console.error('FAIL', msg);
  process.exit(1);
}

const root = path.resolve(__dirname, '..');
const profile = fs.readFileSync(path.join(root, 'app/api/admin/users/profile/route.ts'), 'utf8');
const gate = fs.readFileSync(path.join(root, 'lib/requireActiveAdmin.ts'), 'utf8');
const patch = fs.readFileSync(path.join(root, 'supabase/test/run_final075_grant_app_table_patch.sql'), 'utf8');

if (!gate.includes("role !== 'admin'") || !gate.includes('is_active')) fail('admin gate must require active admin');
if (!gate.includes("rpc('check_active_auth_session')")) fail('admin gate must check active session');
if (!gate.includes("sessionDecision !== 'allowed'")) fail('session must fail-closed');
if (!profile.includes('requireActiveAdmin')) fail('profile route must use requireActiveAdmin');
if (!profile.includes('UUID_RE')) fail('profile id must be UUID');
if (!profile.includes("body.op !== 'link'") || !profile.includes("'edit'")) fail('op allowlist');
if (profile.includes('error.message')) fail('profile route must not echo PostgREST messages');
if (/service_role/i.test(profile) && /NextResponse\.json\([\s\S]*service_role/i.test(profile)) {
  fail('must not leak service_role');
}
if (patch.includes('session_body')) fail('grant patch must not name session_body');
if (/GRANT EXECUTE ON FUNCTION public\.\w*_internal/i.test(patch)) fail('grant patch must not GRANT internals');

console.log('PASS check-final0743-profile-api');
