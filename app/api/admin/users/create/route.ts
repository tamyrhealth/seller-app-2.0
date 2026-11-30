import { NextResponse } from 'next/server';
import { createServiceClient, readBearerToken } from '@/lib/assistant/supabaseServer';
import { requireActiveAdmin } from '@/lib/requireActiveAdmin';

export const runtime = 'nodejs';

function jsonError(status: number, code: string, message: string) {
  return NextResponse.json({ ok: false, code, message }, { status });
}

export async function POST(req: Request) {
  const token = readBearerToken(req);
  if (!token) return jsonError(401, 'unauthorized', 'Нужна авторизация.');
  const gate = await requireActiveAdmin(token);
  if (!gate.ok) return jsonError(gate.status, gate.code, gate.message);

  let body: {
    email?: string;
    password?: string;
    display_name?: string;
    role?: string;
    city_id?: string | null;
  };
  try {
    body = (await req.json()) as typeof body;
  } catch {
    return jsonError(400, 'invalid_json', 'Некорректный запрос.');
  }
  const email = String(body.email || '').trim().toLowerCase();
  const password = String(body.password || '');
  const display_name = String(body.display_name || '').trim();
  const role = body.role === 'manager' || body.role === 'admin' ? body.role : 'seller';
  if (!email || !password || password.length < 8 || !display_name) {
    return jsonError(400, 'invalid', 'Нужны email, пароль от 8 символов и имя.');
  }

  const service = createServiceClient();
  const created = await service.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
  });
  if (created.error || !created.data.user?.id) {
    return jsonError(400, 'create_failed', created.error?.message || 'Не удалось создать пользователя.');
  }
  const payload: Record<string, unknown> = {
    id: created.data.user.id,
    display_name,
    role,
    city_id: body.city_id || null,
    is_active: true,
  };
  const { error: profErr } = await service.from('profiles').upsert(payload, { onConflict: 'id' });
  if (profErr) {
    return jsonError(400, 'profile_failed', profErr.message);
  }
  return NextResponse.json({ ok: true, user_id: created.data.user.id });
}
