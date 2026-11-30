import { NextResponse } from 'next/server';
import { createServiceClient, readBearerToken } from '@/lib/assistant/supabaseServer';
import { requireActiveAdmin } from '@/lib/requireActiveAdmin';

export const runtime = 'nodejs';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function jsonError(status: number, code: string, message: string) {
  return NextResponse.json({ ok: false, code, message }, { status });
}

export async function POST(req: Request) {
  const token = readBearerToken(req);
  if (!token) return jsonError(401, 'unauthorized', 'Нужна авторизация.');
  const gate = await requireActiveAdmin(token);
  if (!gate.ok) return jsonError(gate.status, gate.code, gate.message);

  let body: { user_id?: string; password?: string };
  try {
    body = (await req.json()) as typeof body;
  } catch {
    return jsonError(400, 'invalid_json', 'Некорректный запрос.');
  }
  const userId = String(body.user_id || '').trim();
  const password = String(body.password || '');
  if (!UUID_RE.test(userId) || password.length < 8) {
    return jsonError(400, 'invalid', 'Нужны user_id и пароль от 8 символов.');
  }
  const service = createServiceClient();
  const { error } = await service.auth.admin.updateUserById(userId, { password });
  if (error) return jsonError(400, 'reset_failed', 'Не удалось сменить пароль.');
  return NextResponse.json({ ok: true });
}
