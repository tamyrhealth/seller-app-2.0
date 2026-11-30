import { NextResponse } from 'next/server';
import { createServiceClient, readBearerToken } from '@/lib/assistant/supabaseServer';
import { requireActiveAdmin } from '@/lib/requireActiveAdmin';

export const runtime = 'nodejs';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function jsonError(status: number, code: string, message: string) {
  return NextResponse.json({ ok: false, code, message }, { status });
}

type Role = 'admin' | 'manager' | 'seller';

function parseRole(value: unknown): Role | null {
  if (value === 'admin' || value === 'manager' || value === 'seller') return value;
  return null;
}

export async function POST(req: Request) {
  const token = readBearerToken(req);
  if (!token) return jsonError(401, 'unauthorized', 'Нужна авторизация.');
  const gate = await requireActiveAdmin(token);
  if (!gate.ok) return jsonError(gate.status, gate.code, gate.message);

  let body: {
    op?: string;
    id?: string;
    display_name?: string;
    role?: string;
    city_id?: string | null;
    is_active?: boolean;
    can_cancel_orders?: boolean;
    can_create_transfers?: boolean;
    can_manage_transfers?: boolean;
  };
  try {
    body = (await req.json()) as typeof body;
  } catch {
    return jsonError(400, 'invalid_json', 'Некорректный запрос.');
  }

  if (body.op !== 'link' && body.op !== 'edit') {
    return jsonError(400, 'invalid', 'op должен быть link или edit.');
  }
  const id = String(body.id || '').trim();
  const display_name = String(body.display_name || '').trim();
  if (!UUID_RE.test(id)) return jsonError(400, 'invalid', 'Некорректный id.');
  if (!display_name || display_name.length > 120) {
    return jsonError(400, 'invalid', 'Нужны id и display_name.');
  }
  const role = parseRole(body.role);
  if (!role) return jsonError(400, 'invalid', 'Некорректная роль.');
  let city_id: string | null = null;
  if (body.city_id != null && String(body.city_id).trim() !== '') {
    const city = String(body.city_id).trim();
    if (!UUID_RE.test(city)) return jsonError(400, 'invalid', 'Некорректный city_id.');
    city_id = city;
  }
  const payload: Record<string, unknown> = {
    display_name,
    role,
    city_id,
    is_active: body.is_active !== false,
  };
  if (role === 'manager') {
    payload.can_cancel_orders = body.can_cancel_orders === true;
    payload.can_create_transfers = body.can_create_transfers === true;
    payload.can_manage_transfers = body.can_manage_transfers === true;
  }

  try {
    const service = createServiceClient();
    if (body.op === 'link') {
      payload.id = id;
      const { error } = await service.from('profiles').upsert(payload, { onConflict: 'id' });
      if (error) return jsonError(400, 'profile_failed', 'Не удалось сохранить профиль.');
    } else {
      const { error } = await service.from('profiles').update(payload).eq('id', id);
      if (error) return jsonError(400, 'profile_failed', 'Не удалось сохранить профиль.');
    }
  } catch {
    return jsonError(500, 'profile_failed', 'Не удалось сохранить профиль.');
  }
  return NextResponse.json({ ok: true });
}
