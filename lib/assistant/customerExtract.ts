import { normalizeCustomerPhone } from '../customerPhone';
import { nameKey } from './nameFold';
import { parseCustomerField, splitInvoiceLayout } from '@/lib/assistant/invoiceLayout';

const PHONE_CHUNK = /(?:\+?7|8)[\d\t ().-]{8,}\d/g;
const PAYMENT_OR_META =
  /^(нал|налом|наличк|наличн|kaspi|каспи|qr|куар|карта|картой|перевод|аударым|долг|қарыз|предзаказ|оплач|төлен|толен|cash|card|transfer|debt)$/i;

export type ExtractedInvoiceCustomer = {
  name: string | null;
  phone: string | null;
};

function stripPhones(line: string): string {
  return line.replace(PHONE_CHUNK, ' ').replace(/\s+/g, ' ').trim();
}

function firstCanonPhone(text: string): string | null {
  const chunks = text.match(PHONE_CHUNK) || [];
  for (const chunk of chunks) {
    const canon = normalizeCustomerPhone(chunk);
    if (canon) return canon;
  }
  return null;
}

function cleanCustomerName(
  raw: string,
  sellerName: string | null | undefined,
  opts?: { allowNameNumber?: boolean }
): string | null {
  const text = stripPhones(raw)
    .replace(/[«»"']/g, '')
    .replace(/[,:;]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  if (!text) return null;
  if (PAYMENT_OR_META.test(text.replace(/[.!?]/g, ''))) return null;
  if (/\d/.test(text) && !opts?.allowNameNumber) return null;
  if (text.split(' ').length > 4) return null;
  if (!/[а-яёәғқңөұүһіa-z]{2,}/i.test(text)) return null;
  if (sellerName && nameKey(text) && nameKey(text) === nameKey(sellerName)) return null;
  return text.slice(0, 80);
}

export function extractInvoiceCustomer(
  text: string,
  sellerName?: string | null
): ExtractedInvoiceCustomer {
  const lines = String(text || '')
    .split(/\n/)
    .map((line) => line.trim())
    .filter(Boolean);
  const layout = splitInvoiceLayout(text);
  if (layout.customerLine) {
    const field = parseCustomerField(layout.customerLine);
    let phone = field.phone;
    if (!phone) {
      for (const line of lines) {
        if (line === layout.sellerLine || line === layout.customerLine) continue;
        const canon = firstCanonPhone(line);
        if (canon) {
          phone = canon;
          break;
        }
      }
    }
    const name =
      field.name && (!sellerName || nameKey(field.name) !== nameKey(sellerName)) ? field.name : null;
    if (name || phone) {
      return { name, phone };
    }
  }
  let phone: string | null = null;
  let phoneLine = -1;
  for (let i = 0; i < lines.length; i += 1) {
    const canon = firstCanonPhone(lines[i]);
    if (canon) {
      phone = canon;
      phoneLine = i;
      break;
    }
  }
  if (!phone) {
    phone = firstCanonPhone(text);
  }
  let name: string | null = null;
  if (phoneLine >= 0) {
    const labeledOnPhone = /^(?:клиент(?:і|и)?|покупатель|сатып\s*алушы|customer)\s*[:\-–：]\s*(.+)$/iu.exec(
      lines[phoneLine]
    );
    name = cleanCustomerName(labeledOnPhone ? labeledOnPhone[1] : lines[phoneLine], sellerName, {
      allowNameNumber: Boolean(labeledOnPhone),
    });
    if (!name && phoneLine > 0) {
      name = cleanCustomerName(lines[phoneLine - 1], sellerName);
    }
  }
  if (!name) {
    for (const line of lines) {
      const labeled = /^(?:клиент(?:і|и)?|покупатель|сатып\s*алушы|customer)\s*[:\-–：]\s*(.+)$/iu.exec(line);
      if (!labeled) continue;
      name = cleanCustomerName(labeled[1], sellerName, { allowNameNumber: true });
      if (name) break;
    }
  }
  return { name, phone };
}

export function extractPhonesCanon(text: string): string[] {
  const chunks = String(text || '').match(PHONE_CHUNK) || [];
  const out: string[] = [];
  for (const chunk of chunks) {
    const canon = normalizeCustomerPhone(chunk);
    if (canon && !out.includes(canon)) out.push(canon);
  }
  return out;
}
