import type { SupabaseClient } from '@supabase/supabase-js';
import { normalizeCustomerPhone } from '@/lib/customerPhone';
import { extractPhones, looksLikeInvoice } from '@/lib/assistant/paymentParse';
import { hasInvoiceDraftSignals, parseInvoiceItemLines } from '@/lib/assistant/invoiceLines';
import { parseCancelIntent } from '@/lib/assistant/cancelIntent';
import { parseTransferIntent } from '@/lib/assistant/transferIntent';
import { parseTransferManageIntent } from '@/lib/assistant/transferManageIntent';
import { applyDraftEdit } from '@/lib/assistant/resolveOrder';
import { buildDraftChatMessage } from '@/lib/assistant/draftSummary';
import type { AssistantDraftRow, DraftResolved } from '@/lib/assistant/orderDraftTypes';

const PHONE_CHUNK = /(?:\+?\d[\d\t ().-]{7,}\d)/g;

export function isPhoneFollowUpMessage(text: string): boolean {
  const phones = extractPhones(text);
  if (phones.length !== 1) return false;
  if (looksLikeInvoice(text) || hasInvoiceDraftSignals(text)) return false;
  if (parseInvoiceItemLines(text).length > 0) return false;
  if (parseCancelIntent(text) || parseTransferIntent(text) || parseTransferManageIntent(text)) return false;
  const leftover = text
    .replace(PHONE_CHUNK, ' ')
    .replace(/телефон|тел\.?|номер|клиент|покупатель/gi, ' ')
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim();
  return leftover.length <= 40;
}

export function draftMissingCustomerPhone(row: {
  status?: string;
  customer_phone?: string | null;
  resolved?: { is_debt?: boolean; customer_phone?: string | null } | null;
}): boolean {
  if (row.status !== 'preview' && row.status !== 'blocked') return false;
  if (row.resolved?.is_debt !== true) return false;
  const phone = normalizeCustomerPhone(row.customer_phone || row.resolved?.customer_phone || '');
  return !phone;
}

export async function attachPhoneToOpenChatDraft(input: {
  service: SupabaseClient;
  userDb: SupabaseClient;
  chatId: string;
  ownerId: string;
  text: string;
}): Promise<{ content: string; draftId: string; can_confirm: boolean } | null> {
  const phone = extractPhones(input.text)[0] || null;
  if (!phone) return null;

  const { data: rows, error } = await input.service
    .from('assistant_order_drafts')
    .select(
      'id, chat_id, owner_id, status, can_confirm, customer_phone, resolved, preview, warnings, errors'
    )
    .eq('chat_id', input.chatId)
    .eq('owner_id', input.ownerId)
    .in('status', ['preview', 'blocked'])
    .order('created_at', { ascending: false })
    .limit(10);
  if (error) throw new Error(error.message);

  const hit = ((rows || []) as AssistantDraftRow[]).find(
    (row) =>
      row.chat_id === input.chatId &&
      row.owner_id === input.ownerId &&
      draftMissingCustomerPhone(row)
  );
  if (!hit?.resolved) return null;

  const resolved = hit.resolved as DraftResolved;
  if (!resolved.seller_id || !resolved.city_id) return null;
  const canon = normalizeCustomerPhone(phone) || phone;

  const result = await applyDraftEdit(
    input.userDb,
    {
      seller_id: resolved.seller_id,
      city_id: resolved.city_id,
      payment_type: resolved.payment_type,
      is_debt: resolved.is_debt === true,
      is_preorder: resolved.is_preorder === true && resolved.is_debt !== true,
      invoice_date: resolved.invoice_date,
      invoice_time: resolved.invoice_time,
      pickup_date: resolved.pickup_date,
      items: (resolved.items || []).map((item) => ({
        product_id: item.product_id || undefined,
        qty: item.qty,
        is_gift: item.is_gift === true,
        raw_name: item.raw_name || item.product_name || '',
      })),
      note: resolved.debt_note,
      customer_name: resolved.customer_name || resolved.debt_customer_name || null,
      customer_phone: canon,
    },
    canon
  );

  const { error: saveErr } = await input.service.rpc('update_assistant_order_draft_content', {
    p_id: hit.id,
    p_owner_id: input.ownerId,
    p_status: result.can_confirm ? 'preview' : 'blocked',
    p_can_confirm: result.can_confirm,
    p_warnings: result.warnings,
    p_errors: result.errors,
    p_resolved: result.resolved,
    p_preview: result.preview,
    p_customer_phone: result.resolved.customer_phone || canon,
  });
  if (saveErr) throw new Error(saveErr.message);

  const content = result.can_confirm
    ? 'Телефон записан в черновик этого диалога. Проверьте карточку и нажмите «Подтвердить заказ».'
    : `Телефон записан в черновик. ${buildDraftChatMessage(result)}`;
  return { content, draftId: hit.id, can_confirm: result.can_confirm };
}
