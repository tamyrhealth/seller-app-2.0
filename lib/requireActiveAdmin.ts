import { createUserClient } from '@/lib/assistant/supabaseServer';

export type AdminGateFail = { ok: false; status: number; code: string; message: string };
export type AdminGateOk = { ok: true; userId: string };
export type AdminGate = AdminGateOk | AdminGateFail;

export async function requireActiveAdmin(token: string): Promise<AdminGate> {
  let userDb;
  try {
    userDb = createUserClient(token);
  } catch {
    return { ok: false, status: 500, code: 'config', message: 'Конфигурация сервера.' };
  }
  const { data: auth, error: authErr } = await userDb.auth.getUser();
  if (authErr || !auth.user?.id) {
    return { ok: false, status: 401, code: 'unauthorized', message: 'Нужна авторизация.' };
  }
  const { data: profile } = await userDb
    .from('profiles')
    .select('role, is_active')
    .eq('id', auth.user.id)
    .maybeSingle();
  if (!profile || profile.role !== 'admin' || profile.is_active === false) {
    return { ok: false, status: 403, code: 'forbidden', message: 'Только активный администратор.' };
  }
  const { data: sessionDecision, error: sessionErr } = await userDb.rpc('check_active_auth_session');
  if (sessionErr || sessionDecision !== 'allowed') {
    return { ok: false, status: 403, code: 'session', message: 'Нужна активная сессия.' };
  }
  return { ok: true, userId: auth.user.id };
}
