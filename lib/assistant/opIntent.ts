import { looksLikeTwoInvoices, parseInvoiceItemLines } from '@/lib/assistant/invoiceLines';
import { parseCancelIntent } from '@/lib/assistant/cancelIntent';
import { parseTransferIntent } from '@/lib/assistant/transferIntent';
import { parseTransferManageIntent } from '@/lib/assistant/transferManageIntent';
import { parseOrderNumberQuery } from '@/lib/orderNumber';
import { detectPayment, extractPhones } from '@/lib/assistant/paymentParse';
import type { PaymentType } from '@/lib/types';

export type ChatOpKind =
  | 'create_order'
  | 'repay_debt'
  | 'cancel_order'
  | 'return_goods'
  | 'fulfill_preorder'
  | 'create_transfer'
  | 'receive_transfer'
  | 'report_shortage'
  | 'return_transfer'
  | 'seller_remittance'
  | 'read_only_query'
  | 'confirm_phrase'
  | 'multi_op'
  | 'ambiguous'
  | 'unsupported';

const REPAY =
  /(погас(?:и|ил|ила|ить|ите)|погашение|оплатил(?:а|и)?\s+долг|закрыл(?:а|и)?\s+долг|долгты\s+жап|қарызды\s+(?:жап|төле)|қарызын\s+(?:толық\s+)?жап|толық\s+жапты|клиент\s+.+\s+погас|вернул(?:а|и)?\s+\d[\d\s]*\s*(?:₸|тг|тенге)?\s*долг)/i;

const FULFILL =
  /(выда[йи]|выдан(?:о|а)?|клиент\s+получил|получил(?:а|и)?\s+(?:заказ|предзаказ)|предзаказ\s+выдан|забрал(?:а|и)?\s+(?:свой\s+)?предзаказ|клиент\s+забрал|алып\s+кет|алып\s+бер|берілді|орындалды)/i;

const REMIT =
  /(сдал(?:а|и)?(?:\s+деньг)?|сдачу|сдача\s+денег|ақша(?:ны)?\s+тапсыр|тапсырды\s+\d)/i;

const RETURN_GOODS =
  /(возврат(?:ил|ила|ить)?(?:\s+товар(?:а|ы)?)?|вернул(?:а|и)?(?:\s+\d|\s+товар)|возвраща(?:ет|ют|ю|ем)|товар(?:а)?\s+возврат|қайтар(?:у|ды|ыл|ып)|кайтар(?:у|ды)?)/i;

const CONFIRM_ONLY = /^(да|ок|окей|хорошо|подтверждаю|раста|иә|жақсы|yes|ok)\.?$/iu;

export function parseMoneyAmount(text: string): number | null {
  const stripped = text
    .replace(/\u00a0/g, ' ')
    .replace(/(?:\+?7|8)[\d\t ().-]{8,}\d/g, ' ')
    .replace(/\bN\s*\d{3,}/gi, ' ')
    .replace(/\bT\s*\d{3,}/gi, ' ');
  const m =
    stripped.match(/(\d{2,7}(?:[\s]\d{3})*)\s*(?:₸|тг|тенге|teңге|kaspi|каспи|налич)/i) ||
    stripped.match(/(?:погасил\p{L}*|погашение|сумм[аеуы]|төле\p{L}*)\s+(\d{2,7}(?:[\s]\d{3})*)/iu);
  if (!m) return null;
  const n = Number(String(m[1]).replace(/\s+/g, ''));
  if (!Number.isFinite(n) || n < 50) return null;
  if (n >= 1e8) return null;
  return n;
}

export function isConfirmPhrase(text: string): boolean {
  return CONFIRM_ONLY.test(text.trim());
}

export function isRepayDebtText(text: string): boolean {
  const raw = text.trim();
  if (!raw || !REPAY.test(raw)) return false;
  const items = parseInvoiceItemLines(raw);
  if (items.length > 0 && !REPAY.test(raw)) return false;
  return true;
}

export function isFulfillText(text: string): boolean {
  const raw = text.trim();
  if (!raw || !FULFILL.test(raw)) return false;
  if (parseTransferManageIntent(raw)) return false;
  if (parseInvoiceItemLines(raw).some((item) => !item.qty_missing && item.qty > 0)) return false;
  return true;
}

export function isRemitText(text: string): boolean {
  const raw = text.trim();
  if (!raw || !REMIT.test(raw)) return false;
  if (REPAY.test(raw) || RETURN_GOODS.test(raw)) return false;
  return true;
}

export function isReturnGoodsText(text: string): boolean {
  const raw = text.trim();
  if (!raw || !RETURN_GOODS.test(raw)) return false;
  if (isRepayDebtText(raw)) return false;
  const hasGoods = /(шампун|порош|шай|товар|шт|штук|крем|пластыр|маз|драже|ұнтақ|унтак)/i.test(raw);
  const hasOrder = /n\s*\d{3,}/i.test(raw);
  if (!hasGoods && !hasOrder) return false;
  return true;
}

export function splitOperationBlocks(text: string): string[] {
  return text
    .split(/\n\s*\n/g)
    .map((s) => s.trim())
    .filter(Boolean);
}

function kindOfBlock(block: string): ChatOpKind | null {
  if (parseTransferManageIntent(block)) {
    const m = parseTransferManageIntent(block)!;
    if (m.kind === 'receive') return 'receive_transfer';
    if (m.kind === 'shortage') return 'report_shortage';
    if (m.kind === 'return_remainder') return 'return_transfer';
    return 'read_only_query';
  }
  if (parseCancelIntent(block)) return 'cancel_order';
  if (isReturnGoodsText(block)) return 'return_goods';
  if (isRepayDebtText(block)) return 'repay_debt';
  if (isFulfillText(block)) return 'fulfill_preorder';
  if (isRemitText(block)) return 'seller_remittance';
  if (parseTransferIntent(block)) return 'create_transfer';
  if (parseInvoiceItemLines(block).length > 0) return 'create_order';
  return null;
}

export function detectMultiOp(text: string): { kinds: ChatOpKind[] } | null {
  if (looksLikeTwoInvoices(text)) return { kinds: ['create_order', 'create_order'] };
  const blocks = splitOperationBlocks(text);
  if (blocks.length < 2) return null;
  const kinds = blocks.map(kindOfBlock).filter((k): k is ChatOpKind => Boolean(k));
  const unique = [...new Set(kinds)];
  if (unique.length >= 2) return { kinds: unique };
  return null;
}

export type RepayParsed = {
  sellerQuery: string | null;
  customerQuery: string | null;
  phone: string | null;
  orderQuery: string | null;
  amount: number | null;
  fullClose: boolean;
  paymentType: PaymentType | null;
};

export function parseRepayFields(text: string): RepayParsed {
  const phone = extractPhones(text)[0] || null;
  const orderQuery = parseOrderNumberQuery(text);
  const amount = parseMoneyAmount(text);
  const fullClose = /(полност|целиком|весь\s+долг|толық|барлық\s+қарыз)/i.test(text);
  const pay = detectPayment(text.replace(/долг|қарыз|карыз/gi, ' '));
  const names = text
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean)
    .filter((s) => {
      if (REPAY.test(s)) return false;
      if (/^(kaspi|каспи|нал|наличк|наличн|қолма|cash|карта|перевод)/i.test(s)) return false;
      if (/^\d/.test(s)) return false;
      if (/n\s*\d+/i.test(s)) return false;
      if (phone && s.replace(/\D/g, '').includes(phone.replace(/\D/g, '').slice(-10))) return false;
      return /[\p{L}]{2,}/u.test(s);
    })
    .map((s) => s.replace(/^(клиент|покупатель|клиенті|продавец|сатушы)[:\s]+/i, '').trim());
  return {
    sellerQuery: names[0] || null,
    customerQuery: names[1] || null,
    phone,
    orderQuery,
    amount,
    fullClose,
    paymentType: pay.payment_type && pay.payment_type !== 'debt' ? pay.payment_type : null,
  };
}

export type FulfillParsed = {
  orderQuery: string | null;
  sellerQuery: string | null;
  customerQuery: string | null;
};

export function parseFulfillFields(text: string): FulfillParsed {
  const orderQuery = parseOrderNumberQuery(text);
  const names = text
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean)
    .filter((s) => !FULFILL.test(s) && !/n\s*\d+/i.test(s) && /[\p{L}]{2,}/u.test(s))
    .map((s) => s.replace(/^(клиент|продавец|сатушы)[:\s]+/i, '').trim());
  return {
    orderQuery,
    sellerQuery: names[0] || null,
    customerQuery: names[1] || null,
  };
}

export type RemitParsed = {
  sellerQuery: string | null;
  amount: number | null;
  paymentType: PaymentType | null;
};

export function parseRemitFields(text: string): RemitParsed {
  const amount = parseMoneyAmount(text);
  const pay = detectPayment(text);
  const names = text
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean)
    .filter((s) => !REMIT.test(s) && !/^\d/.test(s) && !/^(kaspi|каспи|нал|налич|қолма|cash)/i.test(s))
    .map((s) => s.replace(/^(продавец|сатушы)[:\s]+/i, '').trim());
  const firstLine = names[0] || text.split(/\s+/).find((w) => /[\p{L}]{3,}/u.test(w) && !REMIT.test(w)) || null;
  return {
    sellerQuery: firstLine,
    amount,
    paymentType: pay.payment_type && pay.payment_type !== 'debt' ? pay.payment_type : null,
  };
}

export const MULTI_OP_MESSAGE =
  'В одном сообщении несколько разных операций. Отправьте каждую отдельно — у каждой будет своё подтверждение.';

export const CONFIRM_PHRASE_MESSAGE =
  'Текстом «да» / «ок» операцию не подтверждаю. Нажмите кнопку на карточке нужной операции.';

export const RETURN_GOODS_NOT_IMPLEMENTED =
  'Частичный возврат товара из заказа в чате не реализован: в системе нет проверенного RPC частичного возврата позиций. Полной отменой и складской корректировкой это не заменяю. Отмена всего заказа — отдельная команда с номером, например «Отмени N000123».';

export const AMBIGUOUS_MONEY_MESSAGE =
  'Неясно, что сделать: погашение долга клиента, сдачу денег продавцом, возврат товара или новую продажу. Уточните одной фразой, например «Асем погасила 5000 Kaspi» или «Жанарыс сдала 20000 наличными».';

export function isAmbiguousMoneyText(text: string): boolean {
  return /(вернул(?:а|и)?\s+\d|асем вернула|жанарыс\s+\d{4,}|долг закрыт|шампунь отправили|астана получила)/i.test(
    text.trim()
  );
}

/** True when generateAssistantTurn does not call OpenAI. */
export function chatTurnCanSkipOpenAi(text: string): boolean {
  const raw = text.trim();
  if (!raw) return false;
  if (isConfirmPhrase(raw) || detectMultiOp(raw) || isAmbiguousMoneyText(raw)) return true;
  if (parseTransferManageIntent(raw) || parseCancelIntent(raw) || parseTransferIntent(raw)) return true;
  if (isReturnGoodsText(raw) && !isRepayDebtText(raw)) return true;
  if (isRepayDebtText(raw) || isFulfillText(raw) || isRemitText(raw)) return true;
  return false;
}
