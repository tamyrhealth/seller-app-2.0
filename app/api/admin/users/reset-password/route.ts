import { NextResponse } from 'next/server';
import { createServiceClient, createUserClient, readBearerToken } from '@/lib/assistant/supabaseServer';

export const runtime = 'nodejs';

function jsonError(status: number, code: string, message: string) {
  return NextResponse.json({ ok: false, code, message }, { status });
}

export async function POST(req: Request) {
  const token = readBearerToken(req);
  if (!token) return jsonError(401, 'unauthorized', 'Нужна авторизация.');
  const userDb = createUserClient(token);
  const { data: auth, error: authErr } = await userDb.auth.getUser();
  if (authErr || !auth.user?.id) return jsonError(401, 'unauthorized', 'Нужна авторизация.');
  const { data: profile } = await userDb.from('profiles').select('role').eq('id', auth.user.id).maybeSingle();
  if (profile?.role !== 'admin') return jsonError(403, 'forbidden', 'Только администратор.');

  let body: { user_id?: string; password?: string };
  try {
    body = (await req.json()) as typeof body;
  } catch {
    return jsonError(400, 'invalid_json', 'Некорректный запрос.');
  }
  const userId = String(body.user_id || '').trim();
  const password = String(body.password || '');
  if (!userId || password.length < 8) {
    return jsonError(400, 'invalid', 'Нужны user_id и пароль от 8 символов.');
  }
  const service = createServiceClient();
  const { error } = await service.auth.admin.updateUserById(userId, { password });
  if (error) return jsonError(400, 'reset_failed', error.message);
  return NextResponse.json({ ok: true });
}
