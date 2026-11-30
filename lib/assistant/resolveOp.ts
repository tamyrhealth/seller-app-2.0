import { randomUUID } from 'crypto';
import type { SupabaseClient } from '@supabase/supabase-js';
import { matchSellers } from '@/lib/assistant/sellerCityMatch';
import { nameKey } from '@/lib/assistant/nameFold';
import { debtRemaining, type OrderPaymentLedgerRow } from '@/lib/debtPayment';
import { SELLER_BALANCE } from '@/lib/sellerCommission';
import { paymentLabel } from '@/lib/assistant/paymentParse';
import type { PaymentType } from '@/lib/types';
import {
  parseFulfillFields,
  parseRemitFields,
  parseRepayFields,
} from '@/lib/assistant/opIntent';
import type { AssistantOpPreview, DebtCandidate, FulfillPreview } from '@/lib/assistant/opTypes';

type Actor = { id?: string | null; role: string | null };

async function loadSellers(db: SupabaseClient) {
  const { data, error } = await db.from('profiles').select('id, display_name, city_id, role, is_active');
  if (error) throw new Error(error.message);
  return (data || []).filter((p) => p.role === 'seller' && p.is_active !== false);
}

function pickName(query: string | null, rows: { id: string; display_name: string }[]) {
  if (!query) return { id: null as string | null, name: null as string | null, many: [] as { id: string; name: string }[] };
  const hits = matchSellers(
    query,
    rows.map((r) => ({ id: r.id, display_name: r.display_name || '', city_id: null }))
  );
  if (hits.length === 1) return { id: hits[0].id, name: hits[0].display_name, many: [] };
  return {
    id: null,
    name: null,
    many: hits.map((h) => ({ id: h.id, name: h.display_name })),
  };
}

export async function resolveRepayDebt(
  db: SupabaseClient,
  text: string,
  actor: Actor
): Promise<{ content: string; op: AssistantOpPreview }> {
  void actor;
  const parsed = parseRepayFields(text);
  const errors: AssistantOpPreview['errors'] = [];
  const warnings: AssistantOpPreview['warnings'] = [];
  const sellers = await loadSellers(db);
  const sellerHit = pickName(parsed.sellerQuery, sellers);

  let ordersQ = db
    .from('orders')
    .select(
      'id, order_number, seller_id, total_sum, is_debt, debt_status, customer_name, customer_phone, status, created_at'
    )
    .eq('is_debt', true)
    .eq('debt_status', 'active')
    .not('status', 'in', '("canceled","cancelled")');
  if (parsed.orderQuery) ordersQ = ordersQ.eq('order_number', parsed.orderQuery);
  const { data: orders, error } = await ordersQ.order('created_at', { ascending: true }).limit(40);
  if (error) throw new Error(error.message);

  const sellerIds = new Map(sellers.map((s) => [s.id, s.display_name || '']));
  let rows = orders || [];
  if (sellerHit.id) rows = rows.filter((o) => o.seller_id === sellerHit.id);
  if (parsed.phone) {
    const digits = parsed.phone.replace(/\D/g, '').slice(-10);
    rows = rows.filter((o) => String(o.customer_phone || '').replace(/\D/g, '').endsWith(digits));
  }
  if (parsed.customerQuery) {
    const q = nameKey(parsed.customerQuery);
    rows = rows.filter((o) => nameKey(String(o.customer_name || '')).includes(q) || q.includes(nameKey(String(o.customer_name || ''))));
  }

  const candidates: DebtCandidate[] = [];
  for (const o of rows) {
    const { data: pays } = await db
      .from('order_payments')
      .select('id, order_id, paid_at, amount, method, kind, reverses_id')
      .eq('order_id', o.id);
    const remaining = debtRemaining(Number(o.total_sum || 0), (pays || []) as OrderPaymentLedgerRow[]);
    if (remaining <= 0.009) continue;
    candidates.push({
      order_id: o.id,
      order_number: String(o.order_number),
      remaining,
      total_sum: Number(o.total_sum || 0),
      seller_name: sellerIds.get(o.seller_id) || null,
      customer_name: o.customer_name || null,
    });
  }

  if (sellerHit.many.length > 1) {
    errors.push({
      code: 'seller_ambiguous',
      message: `Несколько продавцов: ${sellerHit.many.map((s) => s.name).join(', ')}. Уточните.`,
    });
  }
  if (!parsed.paymentType) {
    errors.push({ code: 'payment_required', message: 'Укажите способ оплаты: Kaspi или наличные.' });
  }
  if (candidates.length === 0) {
    errors.push({ code: 'debt_not_found', message: 'Активный долг не найден. Новый заказ не создаю.' });
  }
  if (candidates.length > 1 && !parsed.orderQuery) {
    errors.push({
      code: 'debt_ambiguous',
      message: `Несколько долгов: ${candidates.map((c) => `${c.order_number} (${c.remaining} ₸)`).join(', ')}. Укажите номер заказа. Деньги не распределяю произвольно.`,
    });
  }

  const chosen = candidates.length === 1 ? candidates[0] : parsed.orderQuery ? candidates[0] || null : null;
  const remainingNow = chosen?.remaining || 0;
  let payAmount = parsed.amount;
  if (parsed.fullClose && chosen) payAmount = remainingNow;
  if (payAmount == null && chosen && remainingNow > 0) {
    errors.push({ code: 'amount_required', message: 'Укажите сумму погашения или напишите «полностью».' });
  }
  if (payAmount != null && payAmount <= 0) errors.push({ code: 'amount_invalid', message: 'Сумма должна быть больше нуля.' });
  if (chosen && payAmount != null && payAmount - remainingNow > 0.009) {
    errors.push({
      code: 'overpay',
      message: `Переплата: к погашению ${remainingNow} ₸, введено ${payAmount} ₸.`,
    });
  }

  const remainingAfter = chosen && payAmount != null ? Math.max(0, Number((remainingNow - payAmount).toFixed(2))) : remainingNow;
  const can_confirm = errors.length === 0 && Boolean(chosen && payAmount && parsed.paymentType);
  const op: AssistantOpPreview = {
    kind: 'repay_debt',
    can_confirm,
    idempotency_key: randomUUID(),
    errors,
    warnings,
    repay: {
      order_id: chosen?.order_id || null,
      order_number: chosen?.order_number || null,
      seller_id: sellerHit.id,
      seller_name: chosen?.seller_name || sellerHit.name,
      customer_name: chosen?.customer_name || parsed.customerQuery,
      customer_phone: parsed.phone,
      remaining_now: remainingNow,
      pay_amount: payAmount || 0,
      remaining_after: remainingAfter,
      payment_type: parsed.paymentType,
      full_close: parsed.fullClose,
      candidates,
    },
  };
  const content = can_confirm
    ? `Погашение долга ${op.repay?.order_number}: ${op.repay?.pay_amount} ₸. Подтвердите карточкой.`
    : errors.map((e) => e.message).join('\n') || 'Не удалось собрать погашение.';
  return { content, op };
}

export async function resolveFulfillPreorder(
  db: SupabaseClient,
  text: string,
  actor: Actor
): Promise<{ content: string; op: AssistantOpPreview }> {
  void actor;
  const parsed = parseFulfillFields(text);
  const errors: AssistantOpPreview['errors'] = [];
  const warnings: AssistantOpPreview['warnings'] = [];
  let q = db
    .from('orders')
    .select(
      'id, order_number, seller_id, city_id, customer_name, status, is_preorder, preorder_status, payment_type, is_debt, total_sum, order_items(product_id, qty, product_name_snapshot, is_gift)'
    )
    .eq('is_preorder', true)
    .eq('preorder_status', 'pending')
    .not('status', 'in', '("canceled","cancelled")');
  if (parsed.orderQuery) q = q.eq('order_number', parsed.orderQuery);
  const { data: orders, error } = await q.order('created_at', { ascending: false }).limit(20);
  if (error) throw new Error(error.message);
  let list = orders || [];
  if (!parsed.orderQuery && parsed.sellerQuery) {
    const sellers = await loadSellers(db);
    const hit = pickName(parsed.sellerQuery, sellers);
    if (hit.id) list = list.filter((o) => o.seller_id === hit.id);
  }
  if (list.length !== 1) {
    errors.push({
      code: list.length === 0 ? 'preorder_not_found' : 'preorder_ambiguous',
      message:
        list.length === 0
          ? 'Невыданный предзаказ не найден.'
          : `Несколько предзаказов: ${list.map((o) => o.order_number).join(', ')}. Укажите номер.`,
    });
  }
  const order = list.length === 1 ? list[0] : null;
  const items: FulfillPreview['items'] = [];
  let stockOk = true;
  let cityName: string | null = null;
  let sellerName: string | null = null;
  if (order) {
    const [{ data: city }, { data: seller }] = await Promise.all([
      db.from('cities').select('name').eq('id', order.city_id).maybeSingle(),
      db.from('profiles').select('display_name').eq('id', order.seller_id).maybeSingle(),
    ]);
    cityName = city?.name || null;
    sellerName = seller?.display_name || null;
    const lines = (order.order_items as { product_id?: string; qty?: number; product_name_snapshot?: string }[]) || [];
    for (const line of lines) {
      const qty = Number(line.qty || 0);
      let onHand = 0;
      let reserved = 0;
      if (line.product_id) {
        const { data: inv } = await db
          .from('inventory')
          .select('qty_on_hand, qty_reserved')
          .eq('city_id', order.city_id)
          .eq('product_id', line.product_id)
          .maybeSingle();
        onHand = Number(inv?.qty_on_hand || 0);
        reserved = Number(inv?.qty_reserved || 0);
      }
      if (qty - reserved > 0.0001 && onHand + 0.0001 < qty) stockOk = false;
      items.push({
        name: String(line.product_name_snapshot || 'товар'),
        qty,
        reserved,
        on_hand: onHand,
        available: Math.max(0, onHand - reserved),
      });
    }
    if (!stockOk) {
      errors.push({
        code: 'insufficient_stock',
        message: 'Недостаточно свободного остатка для выдачи. Подтверждение заблокировано.',
      });
    }
  }

  const can_confirm = errors.length === 0 && Boolean(order);
  const fulfill: FulfillPreview = {
    order_id: order?.id || null,
    order_number: order ? String(order.order_number) : parsed.orderQuery,
    seller_name: sellerName,
    customer_name: order?.customer_name || parsed.customerQuery,
    city_name: cityName,
    city_id: order?.city_id || null,
    payment_label: paymentLabel((order?.payment_type as PaymentType) || null, order?.is_debt === true),
    is_paid_preorder: order ? order.is_debt !== true : false,
    items,
    stock_ok: stockOk,
  };
  const op: AssistantOpPreview = {
    kind: 'fulfill_preorder',
    can_confirm,
    idempotency_key: randomUUID(),
    errors,
    warnings,
    fulfill,
  };
  const content = can_confirm
    ? `Выдача предзаказа ${fulfill.order_number}. Деньги и бонус повторно не начисляю. Подтвердите карточкой.`
    : errors.map((e) => e.message).join('\n');
  return { content, op };
}

export async function resolveRemittance(
  db: SupabaseClient,
  text: string,
  actor: Actor
): Promise<{ content: string; op: AssistantOpPreview }> {
  const parsed = parseRemitFields(text);
  const errors: AssistantOpPreview['errors'] = [];
  const warnings: AssistantOpPreview['warnings'] = [];
  if (actor.role !== 'admin') {
    errors.push({ code: 'remit_forbidden', message: 'Сдачу денег продавца в чате может подтвердить только администратор.' });
  }
  const sellers = await loadSellers(db);
  const sellerHit = pickName(parsed.sellerQuery, sellers);
  if (!sellerHit.id) {
    errors.push({
      code: sellerHit.many.length ? 'seller_ambiguous' : 'seller_required',
      message: sellerHit.many.length
        ? `Несколько продавцов: ${sellerHit.many.map((s) => s.name).join(', ')}.`
        : 'Укажите продавца, который сдаёт деньги.',
    });
  }
  if (!parsed.amount || parsed.amount <= 0) {
    errors.push({ code: 'amount_required', message: 'Укажите сумму сдачи.' });
  }
  let balanceNow: number | null = null;
  if (sellerHit.id) {
    const { data, error } = await db.rpc(SELLER_BALANCE, { p_seller_id: sellerHit.id });
    if (error) warnings.push({ code: 'balance_unread', message: 'Текущий баланс не прочитан; формулу не выдумываю.' });
    else {
      const row = (typeof data === 'string' ? JSON.parse(data) : data) as { balance?: number } | null;
      if (row && typeof row.balance === 'number') balanceNow = Number(row.balance);
    }
  }
  const amount = parsed.amount || 0;
  const op: AssistantOpPreview = {
    kind: 'seller_remittance',
    can_confirm: errors.length === 0 && Boolean(sellerHit.id && amount),
    idempotency_key: randomUUID(),
    errors,
    warnings,
    remit: {
      seller_id: sellerHit.id,
      seller_name: sellerHit.name,
      amount,
      payment_label: parsed.paymentType || 'cash',
      balance_now: balanceNow,
      balance_after: balanceNow != null ? Number((balanceNow - amount).toFixed(2)) : null,
    },
  };
  const content = op.can_confirm
    ? `Сдача денег: ${sellerHit.name}, ${amount} ₸ через admin_seller_cash_payout. Подтвердите карточкой.`
    : errors.map((e) => e.message).join('\n');
  return { content, op };
}
