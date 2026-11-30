import { NextResponse } from 'next/server';
import type { SupabaseClient } from '@supabase/supabase-js';
import { isAssistantRole } from '@/lib/roles';
import { createServiceClient, createUserClient, readBearerToken } from '@/lib/assistant/supabaseServer';
import { recordDebtPayment } from '@/lib/debtPayment';
import { SELLER_CASH_PAYOUT } from '@/lib/sellerCommission';
import type { AssistantOpPreview } from '@/lib/assistant/opTypes';

export const runtime = 'nodejs';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function jsonError(status: number, code: string, message: string, retryable = false) {
  return NextResponse.json({ ok: false, code, message, retryable }, { status });
}

async function persist(
  service: SupabaseClient,
  args: { chatId: string; messageId: string; state: 'confirmed' | 'dismissed'; preview: AssistantOpPreview }
) {
  const { data: msg } = await service
    .from('assistant_messages')
    .select('id, metadata')
    .eq('id', args.messageId)
    .eq('chat_id', args.chatId)
    .maybeSingle();
  if (!msg) return;
  const meta = (msg.metadata && typeof msg.metadata === 'object' ? msg.metadata : {}) as Record<string, unknown>;
  if (meta.kind !== 'op_preview') return;
  await service
    .from('assistant_messages')
    .update({
      metadata: {
        ...meta,
        kind: 'op_preview',
        state: args.state,
        preview: args.preview,
      },
    })
    .eq('id', msg.id);
}

export async function POST(req: Request) {
  const token = readBearerToken(req);
  if (!token) return jsonError(401, 'unauthorized', 'Нужна авторизация.');
  let body: { chatId?: string; messageId?: string; action?: string };
  try {
    body = (await req.json()) as typeof body;
  } catch {
    return jsonError(400, 'invalid_json', 'Некорректный запрос.');
  }
  const action = body.action === 'dismiss' ? 'dismiss' : 'confirm';
  const chatId = typeof body.chatId === 'string' ? body.chatId : '';
  const messageId = typeof body.messageId === 'string' ? body.messageId : '';
  if (!UUID_RE.test(chatId) || !UUID_RE.test(messageId)) {
    return jsonError(400, 'invalid_ids', 'Некорректный идентификатор.');
  }

  const userDb = createUserClient(token);
  const { data: authData, error: authErr } = await userDb.auth.getUser(token);
  const user = authData?.user;
  if (authErr || !user?.id) return jsonError(401, 'unauthorized', 'Сессия недействительна.');
  const { data: profile } = await userDb
    .from('profiles')
    .select('id, role, is_active')
    .eq('id', user.id)
    .maybeSingle();
  if (!profile || profile.is_active === false || !isAssistantRole(profile.role)) {
    return jsonError(403, 'forbidden', 'Нет доступа к ИИ-ассистенту.');
  }
  const { data: chat } = await userDb.from('assistant_chats').select('id, owner_id').eq('id', chatId).maybeSingle();
  if (!chat || chat.owner_id !== user.id) return jsonError(403, 'forbidden', 'Можно действовать только в своём диалоге.');

  const service = createServiceClient();
  const { data: msg } = await service
    .from('assistant_messages')
    .select('id, metadata')
    .eq('id', messageId)
    .eq('chat_id', chatId)
    .maybeSingle();
  if (!msg) return jsonError(404, 'not_found', 'Карточка не найдена.');
  const meta = (msg.metadata && typeof msg.metadata === 'object' ? msg.metadata : {}) as {
    kind?: string;
    state?: string;
    preview?: AssistantOpPreview;
  };
  if (meta.kind !== 'op_preview' || !meta.preview) return jsonError(400, 'invalid_card', 'Это не карточка операции.');
  const preview = meta.preview;
  if (meta.state === 'confirmed' || meta.state === 'dismissed') {
    return NextResponse.json({ ok: true, already: true, state: meta.state });
  }
  if (action === 'dismiss') {
    await persist(service, { chatId, messageId, state: 'dismissed', preview });
    return NextResponse.json({ ok: true, dismissed: true, state: 'dismissed' });
  }
  if (!preview.can_confirm) return jsonError(400, 'blocked', 'Нельзя подтвердить: не хватает данных или есть ошибки.');

  if (preview.kind === 'repay_debt') {
    const repay = preview.repay;
    if (!repay?.order_id || !repay.payment_type || repay.pay_amount <= 0) {
      return jsonError(400, 'stale', 'Черновик погашения устарел.');
    }
    const { data: order } = await userDb
      .from('orders')
      .select('id, debt_status, is_debt, total_sum')
      .eq('id', repay.order_id)
      .maybeSingle();
    if (!order || order.is_debt !== true || order.debt_status !== 'active') {
      return jsonError(409, 'already_closed', 'Долг уже закрыт или недоступен.');
    }
    const { data, error } = await recordDebtPayment(userDb, {
      operationId: preview.idempotency_key || messageId,
      orderId: repay.order_id,
      amount: repay.pay_amount,
      paymentMethod: repay.payment_type,
      customerPhone: repay.customer_phone,
    });
    if (error) return jsonError(400, 'rpc_error', error.message);
    await persist(service, { chatId, messageId, state: 'confirmed', preview });
    return NextResponse.json({ ok: true, state: 'confirmed', result: data });
  }

  if (preview.kind === 'fulfill_preorder') {
    const fulfill = preview.fulfill;
    if (!fulfill?.order_id) return jsonError(400, 'stale', 'Черновик выдачи устарел.');
    const { data: order } = await userDb
      .from('orders')
      .select('id, is_preorder, preorder_status, status')
      .eq('id', fulfill.order_id)
      .maybeSingle();
    if (!order || order.is_preorder !== true || order.preorder_status !== 'pending') {
      return jsonError(409, 'already_fulfilled', 'Предзаказ уже выдан, отменён или не найден.');
    }
    const { error } = await userDb.rpc('fulfill_preorder', { p_order_id: fulfill.order_id });
    if (error) return jsonError(400, 'rpc_error', error.message);
    await persist(service, { chatId, messageId, state: 'confirmed', preview });
    return NextResponse.json({ ok: true, state: 'confirmed' });
  }

  if (preview.kind === 'seller_remittance') {
    if (profile.role !== 'admin') return jsonError(403, 'forbidden', 'Сдачу денег подтверждает администратор.');
    const remit = preview.remit;
    if (!remit?.seller_id || remit.amount <= 0) return jsonError(400, 'stale', 'Черновик сдачи устарел.');
    const { error } = await userDb.rpc(SELLER_CASH_PAYOUT, {
      p_operation_id: preview.idempotency_key || messageId,
      p_seller_id: remit.seller_id,
      p_amount: remit.amount,
      p_comment: 'ИИ-ассистент: сдача денег',
    });
    if (error) return jsonError(400, 'rpc_error', error.message);
    await persist(service, { chatId, messageId, state: 'confirmed', preview });
    return NextResponse.json({ ok: true, state: 'confirmed' });
  }

  return jsonError(400, 'unknown_kind', 'Неизвестный тип операции.');
}
