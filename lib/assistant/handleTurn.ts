import type { SupabaseClient } from '@supabase/supabase-js';
import { randomUUID } from 'crypto';
import { looksLikeInvoice, extractPhones } from '@/lib/assistant/paymentParse';
import {
  hasInvoiceDraftSignals,
  isIncompleteInvoiceWithoutItems,
  parseInvoiceItemLines,
} from '@/lib/assistant/invoiceLines';
import {
  isUnsupportedChatOperation,
  parseInvoiceStructured,
  UNSUPPORTED_CHAT_OPERATIONS_MESSAGE,
} from '@/lib/assistant/invoiceParse';
import { generateAssistantReply } from '@/lib/assistant/runModel';
import { resolveInvoiceDraft } from '@/lib/assistant/resolveOrder';
import { buildDraftChatMessage } from '@/lib/assistant/draftSummary';
import { ASSISTANT_REQUEST_DEADLINE_MS } from '@/lib/assistant/limits';
import type { DraftResolved, DraftPreview, DraftIssue } from '@/lib/assistant/orderDraftTypes';
import { parseCancelIntent } from '@/lib/assistant/cancelIntent';
import { resolveCancelPreview } from '@/lib/assistant/resolveCancel';
import type { CancelPreview } from '@/lib/assistant/cancelTypes';
import { parseTransferIntent } from '@/lib/assistant/transferIntent';
import { resolveTransferDraft } from '@/lib/assistant/resolveTransfer';
import type { TransferPreviewCard } from '@/lib/assistant/transferTypes';
import { parseTransferManageIntent } from '@/lib/assistant/transferManageIntent';
import { resolveTransferManage } from '@/lib/assistant/resolveTransferManage';
import type { TransferManagePreview } from '@/lib/assistant/transferManageTypes';
import { isPhoneFollowUpMessage } from '@/lib/assistant/phoneFollowUp';
import type { AssistantOpPreview } from '@/lib/assistant/opTypes';
import {
  AMBIGUOUS_MONEY_MESSAGE,
  CONFIRM_PHRASE_MESSAGE,
  MULTI_OP_MESSAGE,
  RETURN_GOODS_NOT_IMPLEMENTED,
  detectMultiOp,
  isConfirmPhrase,
  isAmbiguousMoneyText,
  isFulfillText,
  isRemitText,
  isRepayDebtText,
  isReturnGoodsText,
} from '@/lib/assistant/opIntent';
import { resolveFulfillPreorder, resolveRemittance, resolveRepayDebt } from '@/lib/assistant/resolveOp';
import { parseOrderNumberQuery } from '@/lib/orderNumber';

type HistoryRow = { role: string; content: string };

export type AssistantActor = {
  id?: string | null;
  role: string | null;
  can_cancel_orders: boolean;
  can_create_transfers: boolean;
  can_manage_transfers: boolean;
};

export type TurnDraft = {
  id: string;
  status: 'preview' | 'blocked';
  can_confirm: boolean;
  warnings: DraftIssue[];
  errors: DraftIssue[];
  resolved: DraftResolved;
  preview: DraftPreview;
  customer_phone: string | null;
  idempotency_key: string;
  reuse?: 'open' | 'confirmed';
  order_id?: string | null;
  order_number?: string | null;
};

export type TurnTransferDraft = {
  id: string;
  status: 'preview' | 'blocked';
  can_confirm: boolean;
  warnings: TransferPreviewCard['warnings'];
  errors: TransferPreviewCard['errors'];
  resolved: TransferPreviewCard['resolved'];
  preview: TransferPreviewCard['preview'];
  idempotency_key: string;
};

export type AssistantTurn = {
  content: string;
  draft: TurnDraft | null;
  transfer: TurnTransferDraft | null;
  cancel: CancelPreview | null;
  transferManage: TransferManagePreview | null;
  op: AssistantOpPreview | null;
};

function emptyTurn(content: string): AssistantTurn {
  return { content, draft: null, transfer: null, cancel: null, transferManage: null, op: null };
}

function contextualOrderNumber(text: string, history: HistoryRow[]): string | null {
  const own = parseOrderNumberQuery(text);
  if (own) return own;
  if (!/(этот|из этого|последн|его предзаказ|этот долг|осы\s+тапсырыс)/i.test(text)) return null;
  for (let i = history.length - 1; i >= 0; i -= 1) {
    const found = String(history[i].content || '').match(/N\d{5,}/i);
    if (found) return parseOrderNumberQuery(found[0]);
  }
  return null;
}

export async function generateAssistantTurn(
  db: SupabaseClient,
  history: HistoryRow[],
  userText: string,
  actor: AssistantActor
): Promise<AssistantTurn> {
  const started = Date.now();
  const remaining = () => ASSISTANT_REQUEST_DEADLINE_MS - (Date.now() - started);

  if (isConfirmPhrase(userText)) return emptyTurn(CONFIRM_PHRASE_MESSAGE);

  const multi = detectMultiOp(userText);
  if (multi) return emptyTurn(MULTI_OP_MESSAGE);

  const transferManageIntent = parseTransferManageIntent(userText);
  if (transferManageIntent) {
    const resolved = await resolveTransferManage(db, transferManageIntent, {
      id: actor.id || null,
      role: actor.role,
      can_manage_transfers: actor.can_manage_transfers === true,
    });
    return { content: resolved.content, draft: null, transfer: null, cancel: null, transferManage: resolved.preview, op: null };
  }

  const cancelIntent = parseCancelIntent(userText);
  if (cancelIntent) {
    const resolved = await resolveCancelPreview(db, cancelIntent.canonicalNumber || cancelIntent.orderQuery, actor);
    return { content: resolved.content, draft: null, transfer: null, cancel: resolved.preview, transferManage: null, op: null };
  }

  if (isReturnGoodsText(userText) && !isRepayDebtText(userText)) {
    return emptyTurn(RETURN_GOODS_NOT_IMPLEMENTED);
  }

  const contextOrder = contextualOrderNumber(userText, history);
  const withContext = contextOrder && !parseOrderNumberQuery(userText) ? `${userText}\n${contextOrder}` : userText;

  if (isRepayDebtText(userText)) {
    const resolved = await resolveRepayDebt(db, withContext, actor);
    return { content: resolved.content, draft: null, transfer: null, cancel: null, transferManage: null, op: resolved.op };
  }

  if (isFulfillText(userText)) {
    const resolved = await resolveFulfillPreorder(db, withContext, actor);
    return { content: resolved.content, draft: null, transfer: null, cancel: null, transferManage: null, op: resolved.op };
  }

  if (isRemitText(userText)) {
    const resolved = await resolveRemittance(db, userText, actor);
    return { content: resolved.content, draft: null, transfer: null, cancel: null, transferManage: null, op: resolved.op };
  }

  const transferIntent = parseTransferIntent(userText);
  if (transferIntent) {
    const resolved = await resolveTransferDraft(db, transferIntent, actor);
    const transfer: TurnTransferDraft = {
      id: randomUUID(),
      status: resolved.preview.can_confirm ? 'preview' : 'blocked',
      can_confirm: resolved.preview.can_confirm,
      warnings: resolved.preview.warnings,
      errors: resolved.preview.errors,
      resolved: resolved.preview.resolved,
      preview: resolved.preview.preview,
      idempotency_key: randomUUID(),
    };
    return { content: resolved.content, draft: null, transfer, cancel: null, transferManage: null, op: null };
  }

  if (isPhoneFollowUpMessage(userText)) {
    return emptyTurn(
      'Нет активного черновика в этом диалоге, к которому можно привязать телефон. Укажите телефон в карточке заказа — в ИИ он не отправляется.'
    );
  }

  if (isAmbiguousMoneyText(userText)) {
    return emptyTurn(AMBIGUOUS_MONEY_MESSAGE);
  }

  if (isUnsupportedChatOperation(userText) && !isRepayDebtText(userText)) {
    return emptyTurn(isReturnGoodsText(userText) ? RETURN_GOODS_NOT_IMPLEMENTED : UNSUPPORTED_CHAT_OPERATIONS_MESSAGE);
  }

  const lineItems = parseInvoiceItemLines(userText);
  if (
    looksLikeInvoice(userText) ||
    hasInvoiceDraftSignals(userText) ||
    isIncompleteInvoiceWithoutItems(userText)
  ) {
    const parsed = await parseInvoiceStructured(userText, Math.max(3000, remaining() - 8000));
    if (isUnsupportedChatOperation(userText) || (parsed.intent === 'unsupported' && lineItems.length === 0)) {
      return emptyTurn(
        isReturnGoodsText(userText) ? RETURN_GOODS_NOT_IMPLEMENTED : UNSUPPORTED_CHAT_OPERATIONS_MESSAGE
      );
    }
    if (lineItems.length === 0) parsed.items = [];
    if (lineItems.length > 0) parsed.intent = 'create_order';
    if (parsed.intent === 'create_order' || parsed.items.length > 0 || lineItems.length > 0) {
      if (lineItems.length === 0 && parsed.items.length === 0) {
        return emptyTurn(
          'Накладная неполная: укажите товары и количество. Без позиций заказ не создаю и данные не выдумываю.'
        );
      }
      const phones = extractPhones(userText);
      const resolved = await resolveInvoiceDraft(db, parsed, userText, phones, actor.role);
      const draft: TurnDraft = {
        id: randomUUID(),
        status: resolved.can_confirm ? 'preview' : 'blocked',
        can_confirm: resolved.can_confirm,
        warnings: resolved.warnings,
        errors: resolved.errors,
        resolved: resolved.resolved,
        preview: resolved.preview,
        customer_phone: resolved.resolved.customer_phone || phones[0] || null,
        idempotency_key: randomUUID(),
      };
      return { content: buildDraftChatMessage(resolved), draft, transfer: null, cancel: null, transferManage: null, op: null };
    }
  }
  if (remaining() < 2000) throw new Error('timed out');
  const content = await generateAssistantReply(db, history, userText);
  return emptyTurn(content);
}
