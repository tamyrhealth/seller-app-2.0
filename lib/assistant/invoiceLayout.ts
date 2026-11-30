import { detectPayment } from '@/lib/assistant/paymentParse';
import { normalizeCustomerPhone } from '@/lib/customerPhone';

const DATE_LINE = /^\d{1,2}[./-]\d{1,2}[./-]\d{2,4}$/;
const TIME_LINE = /^\d{1,2}:\d{2}$/;
const DATETIME_LINE = /^\d{1,2}[./-]\d{1,2}[./-]\d{2,4}\s+\d{1,2}:\d{2}$/;
const QTY_FIRST = /^\d+(?:[.,]\d+)?\s*(?:шт\.?|штук(?:а|и)?|pcs|дана(?:сы)?)?\s+\S/iu;
const PHONE_CHUNK = /(?:\+?7|8)[\d\t ().-]{8,}\d/;
const CUSTOMER_LABEL =
  /^(?:клиент(?:і|и)?|покупатель|сатып\s*алушы|customer)\s*[:\-–：]\s*(.*)$/iu;
const SELLER_LABEL = /^(?:продавец|сатушы)\s*[:\-–：]\s*(.*)$/iu;
/** Phone / messenger labels — never a seller or city name. */
export const CONTACT_LINE =
  /^(?:тел(?:\.|ефон)?(?:\s*(?:клиента|нөмірі|номери|номері))?|телефон\s*нөмірі|номер(?:\s*(?:тел(?:ефон)?|телефона))?|whats?app|ватсап|вацап|watsapp)\b/iu;
const BARE_CONTACT_LABEL = /^(?:тел(?:ефон)?|номер|whats?app|ватсап|вацап)$/iu;

export function isContactOrPhoneLine(line: string): boolean {
  const t = String(line || '').trim();
  if (!t) return false;
  if (PHONE_CHUNK.test(t)) return true;
  return CONTACT_LINE.test(t);
}

export function stripContactDecorators(line: string): string {
  return String(line || '')
    .replace(PHONE_CHUNK, ' ')
    .replace(CONTACT_LINE, ' ')
    .replace(/^[:\-–.\s]+/, '')
    .replace(/\s+/g, ' ')
    .trim();
}

export function isBareContactLabel(text: string): boolean {
  const t = String(text || '').trim();
  if (!t) return true;
  return BARE_CONTACT_LABEL.test(t);
}

export type InvoiceLayout = {
  sellerLine: string | null;
  customerLine: string | null;
  usedPositional: boolean;
};

export function invoiceBodyLines(text: string): string[] {
  return String(text || '')
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean);
}

export function isInvoiceDateOrTimeLine(line: string): boolean {
  const t = String(line || '').trim();
  return DATE_LINE.test(t) || TIME_LINE.test(t) || DATETIME_LINE.test(t);
}

export function isInvoicePaymentLine(line: string): boolean {
  const t = String(line || '').trim();
  if (!t) return false;
  const pay = detectPayment(t);
  if (!pay.payment_type && !pay.paid_unspecified && !pay.is_debt && !pay.paid_status && !pay.is_preorder) {
    return false;
  }
  const leftover = t
    .replace(
      /наличк[ауие]?|наличн\w*|наличные|налом|нал|қолма-?\s*қол|колма-?\s*кол|kaspi|каспи\w*|qr|куар|карта|перевод|аударым|долг|қарыз(?:ға)?|предзаказ|оплатил\w*|оплач\w*|полностью|через|төлен\w*|толен\w*|төледі|ақшасын|толық|cash|card|transfer|debt/gi,
      ''
    )
    .replace(/[^\p{L}\p{N}]+/gu, '')
    .trim();
  return leftover.length === 0;
}

function letterWords(line: string): string[] {
  return String(line || '').match(/[а-яёәғқңөұүһіa-z]{2,}/gi) || [];
}

function looksLikeNonInvoiceCommand(text: string): boolean {
  const t = String(text || '');
  if (/^(сколько|қанша|канша|есть ли|бар ма)\b/i.test(t.trim())) return true;
  if (/(погас(?:ил|ила|ить|ение)|оплатил(?:а|и)?\s+долг|закрыл(?:а|и)?\s+долг|долгты\s+жаб|қарызды\s+(?:жап|төле))/i.test(t)) {
    return true;
  }
  if (/(возврат(?:ил|ила|ить)?(?:\s+товар(?:а|ы)?)?|вернул(?:а|и)?\s+товар|товар(?:а)?\s+возврат|қайтару|қайтарыл)/i.test(t)) {
    return true;
  }
  if (/(перемещен|перемещение|перевод\s+на\s+склад|между\s+склад)/i.test(t)) return true;
  return false;
}

export function isLikelyProductLine(line: string): boolean {
  const t = String(line || '').trim();
  if (!t || isInvoiceDateOrTimeLine(t) || isInvoicePaymentLine(t)) return false;
  if (CUSTOMER_LABEL.test(t) || SELLER_LABEL.test(t)) return false;
  if (PHONE_CHUNK.test(t)) return false;
  if (QTY_FIRST.test(t)) return true;
  if (/\d+\s*(?:шт\.?|штук(?:а|и)?|pcs|дана(?:сы)?)/iu.test(t)) return true;
  if (/(подарок|сыйлық|сыйлык)/i.test(t) && /\d/.test(t)) return true;
  const last = /^(.+?)\s+(\d+(?:[.,]\d+)?)$/.exec(t);
  if (!last) return false;
  const name = last[1];
  const words = letterWords(name);
  if (/\d{3,}/.test(name)) return true;
  return words.length <= 1;
}

export function isLikelyCustomerLine(line: string): boolean {
  const t = String(line || '').trim();
  if (!t || isInvoiceDateOrTimeLine(t) || isInvoicePaymentLine(t) || SELLER_LABEL.test(t)) return false;
  if (CUSTOMER_LABEL.test(t)) return true;
  if (PHONE_CHUNK.test(t)) return true;
  if (isLikelyProductLine(t)) return false;
  const words = letterWords(t.replace(PHONE_CHUNK, ' '));
  return words.length >= 1 && words.length <= 4;
}

export function isLikelySellerLine(line: string): boolean {
  const t = String(line || '').trim();
  if (!t || isInvoiceDateOrTimeLine(t) || isInvoicePaymentLine(t)) return false;
  if (CUSTOMER_LABEL.test(t) || isContactOrPhoneLine(t)) return false;
  if (isBareContactLabel(stripContactDecorators(t))) return false;
  if (isLikelyProductLine(t)) return false;
  if (SELLER_LABEL.test(t)) return true;
  const words = letterWords(t);
  return words.length >= 1 && words.length <= 4;
}

export function parseCustomerField(line: string): { name: string | null; phone: string | null } {
  let raw = String(line || '').trim();
  const labeled = CUSTOMER_LABEL.exec(raw);
  if (labeled) raw = String(labeled[1] || '').trim();
  const phoneMatch = raw.match(PHONE_CHUNK);
  const phone = phoneMatch ? normalizeCustomerPhone(phoneMatch[0]) : null;
  const name = raw
    .replace(PHONE_CHUNK, ' ')
    .replace(/[«»"']/g, '')
    .replace(/\s+/g, ' ')
    .trim();
  if (!name) return { name: null, phone };
  if (isInvoicePaymentLine(name) || isInvoiceDateOrTimeLine(name)) return { name: null, phone };
  if (!/[а-яёәғқңөұүһіa-z]{2,}/i.test(name)) return { name: null, phone };
  if (name.split(' ').length > 4) return { name: null, phone };
  return { name: name.slice(0, 80), phone };
}

export function splitInvoiceLayout(text: string): InvoiceLayout {
  const empty: InvoiceLayout = { sellerLine: null, customerLine: null, usedPositional: false };
  if (looksLikeNonInvoiceCommand(text)) return empty;
  const lines = invoiceBodyLines(text);
  if (lines.length < 2) return empty;

  const labeledCustomer = lines.find((line) => CUSTOMER_LABEL.test(line)) || null;
  const labeledSeller = lines.find((line) => SELLER_LABEL.test(line)) || null;
  if (labeledCustomer || labeledSeller) {
    const positionalSeller = !labeledSeller && isLikelySellerLine(lines[0]) && lines[0] !== labeledCustomer ? lines[0] : null;
    return {
      sellerLine: labeledSeller || positionalSeller,
      customerLine: labeledCustomer,
      usedPositional: false,
    };
  }

  if (!isLikelySellerLine(lines[0])) return empty;
  const later = lines.slice(2);
  const laterHasProduct = later.some((line) => isLikelyProductLine(line));
  let customerLine: string | null = null;
  if (lines[1] && isLikelyCustomerLine(lines[1]) && laterHasProduct) {
    customerLine = lines[1];
  }
  return {
    sellerLine: lines[0],
    customerLine,
    usedPositional: true,
  };
}
