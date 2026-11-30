import { NextResponse } from 'next/server';
import { createServiceClient, createUserClient, readBearerToken } from '@/lib/assistant/supabaseServer';
import { invoiceModelName, modelName } from '@/lib/assistant/runModel';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const TEST_REF = 'vgfsbmmcsphmuweklvby';
const PROD_REF = 'vkdoosnksmezigdrqsxx';

type Flag = 'PASS' | 'FAIL';

function jwtPayload(token: string): { role?: string; ref?: string } | null {
  const parts = token.split('.');
  if (parts.length < 2) return null;
  try {
    const b64 = parts[1].replace(/-/g, '+').replace(/_/g, '/');
    const pad = b64.length % 4 === 0 ? '' : '='.repeat(4 - (b64.length % 4));
    const json = Buffer.from(b64 + pad, 'base64').toString('utf8');
    const parsed = JSON.parse(json) as { role?: unknown; ref?: unknown };
    return {
      role: typeof parsed.role === 'string' ? parsed.role : undefined,
      ref: typeof parsed.ref === 'string' ? parsed.ref : undefined,
    };
  } catch {
    return null;
  }
}

function openaiKeyPresent(): boolean {
  return /[\x21-\x7E]/.test(String(process.env.OPENAI_API_KEY || ''));
}

export async function GET(req: Request) {
  if (process.env.VERCEL_ENV !== 'preview') {
    return new NextResponse(null, { status: 404 });
  }

  const token = readBearerToken(req);
  if (!token) {
    return NextResponse.json({ ok: false, code: 'unauthorized' }, { status: 401 });
  }

  const lanOps =
    process.env.LAN_OPS_ISOLATE === '1' || process.env.LAN_OPS_E2E_WEB === '1' ? 'FAIL' : 'PASS';
  const urlRaw = String(process.env.NEXT_PUBLIC_SUPABASE_URL || process.env.SUPABASE_URL || '');
  const urlHost = urlRaw.replace(/\/$/, '').toLowerCase();
  const supabase_url_test: Flag =
    urlHost.includes(`${TEST_REF}.supabase.co`) && !urlHost.includes(PROD_REF) ? 'PASS' : 'FAIL';

  if (lanOps === 'FAIL' || supabase_url_test === 'FAIL') {
    return NextResponse.json(
      {
        ok: false,
        code: 'env_mismatch',
        lan_ops_absent: lanOps,
        supabase_url_test,
        service_role_jwt_role: 'FAIL',
        service_role_jwt_ref: 'FAIL',
        list_users_readonly: 'FAIL',
      },
      { status: 409 }
    );
  }

  let userDb;
  try {
    userDb = createUserClient(token);
  } catch {
    return NextResponse.json({ ok: false, code: 'config' }, { status: 500 });
  }
  const { data: authData, error: authErr } = await userDb.auth.getUser(token);
  const user = authData?.user;
  if (authErr || !user?.id) {
    return NextResponse.json({ ok: false, code: 'unauthorized' }, { status: 401 });
  }
  const { data: profile } = await userDb.from('profiles').select('role, is_active').eq('id', user.id).maybeSingle();
  if (!profile || profile.is_active === false || profile.role !== 'admin') {
    return NextResponse.json({ ok: false, code: 'forbidden' }, { status: 403 });
  }

  const serviceKey = String(process.env.SUPABASE_SERVICE_ROLE_KEY || '');
  const claims = jwtPayload(serviceKey);
  const service_role_jwt_role: Flag = claims?.role === 'service_role' ? 'PASS' : 'FAIL';
  const service_role_jwt_ref: Flag = claims?.ref === TEST_REF ? 'PASS' : 'FAIL';
  if (service_role_jwt_role === 'FAIL' || service_role_jwt_ref === 'FAIL') {
    return NextResponse.json(
      {
        ok: false,
        code: 'service_role_claims',
        lan_ops_absent: lanOps,
        supabase_url_test,
        service_role_jwt_role,
        service_role_jwt_ref,
        list_users_readonly: 'FAIL',
        openai_key_present: openaiKeyPresent() ? 'PASS' : 'FAIL',
        openai_qa_model_configured: modelName() ? 'PASS' : 'FAIL',
        openai_invoice_model_configured: invoiceModelName() ? 'PASS' : 'FAIL',
      },
      { status: 409 }
    );
  }

  let list_users_readonly: Flag = 'FAIL';
  try {
    const service = createServiceClient();
    const listed = await service.auth.admin.listUsers({ page: 1, perPage: 1 });
    if (!listed.error) list_users_readonly = 'PASS';
  } catch {
    list_users_readonly = 'FAIL';
  }

  const openai_key_present: Flag = openaiKeyPresent() ? 'PASS' : 'FAIL';
  const openai_qa_model_configured: Flag = modelName().length > 0 ? 'PASS' : 'FAIL';
  const openai_invoice_model_configured: Flag = invoiceModelName().length > 0 ? 'PASS' : 'FAIL';
  const openai_models_from_env = {
    qa: Boolean(String(process.env.OPENAI_MODEL || '').trim()) ? 'env' : 'default',
    invoice: Boolean(String(process.env.OPENAI_INVOICE_MODEL || '').trim()) ? 'env' : 'default',
  };

  const ok =
    lanOps === 'PASS' &&
    supabase_url_test === 'PASS' &&
    service_role_jwt_role === 'PASS' &&
    service_role_jwt_ref === 'PASS' &&
    list_users_readonly === 'PASS' &&
    openai_key_present === 'PASS' &&
    openai_qa_model_configured === 'PASS' &&
    openai_invoice_model_configured === 'PASS';

  return NextResponse.json({
    ok,
    lan_ops_absent: lanOps,
    supabase_url_test,
    service_role_jwt_role,
    service_role_jwt_ref,
    list_users_readonly,
    openai_key_present,
    openai_qa_model_configured,
    openai_invoice_model_configured,
    openai_models_from_env,
  });
}
