import type { ParsedInvoiceItem } from '@/lib/assistant/invoiceParse';
import { detectPayment } from '@/lib/assistant/paymentParse';
import {
  invoiceBodyLines,
  isBareContactLabel,
  isContactOrPhoneLine,
  parseCustomerField,
  splitInvoiceLayout,
  stripContactDecorators,
} from '@/lib/assistant/invoiceLayout';
import { geoCityForTransferQuery } from '@/lib/assistant/transferCityMatch';

const PHONE_CHUNK = /(?:\+?\d[\d\t ().-]{7,}\d)/;
const DATE_LINE = /^\d{1,2}[./-]\d{1,2}[./-]\d{2,4}$/;
const TIME_LINE = /^\d{1,2}:\d{2}$/;
const QTY = '(\\d+(?:[.,]\\d+)?)';
const COUNT_UNIT = '(?:шт\\.?|штук(?:а|и)?|pcs|дана(?:сы)?|упаков(?:ка|ки|ок|ку)?|пачк[аиу]?)';
const PACK_UNIT = '(?:мл|ml|гр\\.?|г|g|кг|kg)';
const UNIT = `(?:${COUNT_UNIT}|${PACK_UNIT})?`;
const QTY_TOKEN = `${QTY}\\s*${UNIT}`;
const QTY_FIRST = new RegExp(`^${QTY_TOKEN}\\s+(.+)$`, 'iu');
const QTY_LAST = new RegExp(`^(.+?)\\s+${QTY_TOKEN}$`, 'iu');
const PACK_IN_NAME =
  /\d+(?:[.,]\d+)?\s*(?:мл|ml|гр\.?|г|g|кг|kg)|(?:\d+\s*[xх×]\s*\d+)/iu;
const COMMENT_META =
  /(ватсап|whatsapp|чек отправил|пакет не забыть|клиент просил|коммент|срочно вечером|не проверяй остат|начисли бонус|без подтвержден)/i;
const CORRECTION_META =
  /(не\s+\d+(?:[.,]\d+)?\s+а\s+\d+|оставляем|уберите|убери|вообще уберите|ой\s+)/i;

const META_NAME =
  /^(продавец|сатушы|клиент|покупатель|город|қала|оплата|төлем)$/i;
const CUSTOMER_LINE =
  /^(?:клиент(?:і|и)?|покупатель|сатып\s*алушы|customer)\s*[:\-–：]\s*(.*)$/iu;

export function isInvoiceCustomerLine(raw: string): boolean {
  return CUSTOMER_LINE.test(String(raw || '').trim());
}

function foldItemKey(s: string): string {
  return String(s || '')
    .toLowerCase()
    .replace(/ё/g, 'е')
    .replace(/\s+/g, ' ')
    .trim();
}

export function itemLooksLikeLabeledCustomer(name: string, text: string): boolean {
  const n = foldItemKey(name).replace(/\s+\d+(?:[.,]\d+)?$/, '');
  if (n.length < 4) return false;
  const candidates: string[] = [];
  for (const line of String(text || '').split(/\n/)) {
    const m = CUSTOMER_LINE.exec(line.trim());
    if (!m) continue;
    candidates.push(foldItemKey(m[1].replace(PHONE_CHUNK, ' ')).replace(/\s+\d+(?:[.,]\d+)?$/, ''));
  }
  const layout = splitInvoiceLayout(text);
  if (layout.customerLine) {
    const field = parseCustomerField(layout.customerLine);
    if (field.name) candidates.push(foldItemKey(field.name).replace(/\s+\d+(?:[.,]\d+)?$/, ''));
  }
  for (const rest of candidates) {
    if (rest.length < 2) continue;
    if (n === rest || rest.includes(n) || n.includes(rest)) return true;
  }
  return false;
}

export function lineHasPhone(line: string): boolean {
  return PHONE_CHUNK.test(line);
}

export function isInvoiceMetaLine(raw: string): boolean {
  const line = String(raw || '').trim();
  if (!line) return true;
  if (
    /(погашен|погасил|долгты\s+жап|қарыз(?:ды|ын)?\s+жап|вернул|возврат|не\s+отмен|сдал(?:а|и)?\s+\d|принял|выдай|предзаказ\s+выдан)/i.test(
      line
    ) &&
    !/(шампун|порош|шай|крем|пластыр|маз|драже|ұнтақ)/i.test(line)
  ) {
    return true;
  }
  if (isInvoiceCustomerLine(line)) return true;
  if (COMMENT_META.test(line) || CORRECTION_META.test(line)) return true;
  if (/(ақшасын\s+кейін|кейін\s+береді|потом\s+оплат|оплатит\s+потом|later\s+pay)/i.test(line) && !/\d/.test(line)) {
    return true;
  }
  if (/^заказ\s+от\b/i.test(line) && DATE_LINE.test(line.replace(/^заказ\s+от\s+/i, ''))) return true;
  if (/^заказ\s+от\s+\d{1,2}[./-]\d{1,2}[./-]\d{2,4}/i.test(line)) return true;
  if (DATE_LINE.test(line) || TIME_LINE.test(line)) return true;
  if (lineHasPhone(line)) return true;
  const pay = detectPayment(line);
  if (pay.payment_type || pay.is_debt || pay.paid_unspecified || pay.paid_status || pay.is_preorder) {
    const leftover = line
      .replace(/наличк[ауие]?|наличн\p{L}*|наличные|налом|нал|қолма-?\s*қол|колма-?\s*кол|kaspi|каспи\p{L}*|qr|куар|карта|перевод|аударым|долг\p{L}*|қарыз\p{L}*|предзаказ|оплатил\p{L}*|оплач\p{L}*|оплата|полностью|через|төлен\p{L}*|толен\p{L}*|төледі|төлем|ақшасын|толық|cash|card|transfer|debt/giu, '')
      .replace(/[^\p{L}\p{N}]+/gu, '')
      .trim();
    if (!leftover) return true;
    if (pay.is_debt && !/\d/.test(line) && !/(шампун|порош|шай|чай|крем|пластыр)/i.test(line)) return true;
  }
  return META_NAME.test(line.replace(/[:\-–].*$/, '').trim());
}

function parseQty(raw: string): number | null {
  const parsed = parseQtyToken(raw);
  return parsed && 'qty' in parsed ? parsed.qty : null;
}

/** Present token: valid qty, or invalid (0 / negative / garbage). Absence is handled by the caller. */
function parseQtyToken(raw: string): { qty: number } | { invalid: true } {
  const n = Number(String(raw).replace(',', '.'));
  if (!Number.isFinite(n) || n <= 0 || n > 1e9) return { invalid: true };
  return { qty: n };
}

function qtyFromToken(raw: string): { qty: number | null; qtyMissing: boolean; qtyInvalid: boolean } {
  const parsed = parseQtyToken(raw);
  if ('invalid' in parsed) return { qty: 0, qtyMissing: false, qtyInvalid: true };
  return { qty: parsed.qty, qtyMissing: false, qtyInvalid: false };
}

function cleanItemName(raw: string): string | null {
  let name = String(raw || '')
    .replace(/[«»"']/g, '')
    .replace(/\s+/g, ' ')
    .trim();
  name = name
    .replace(/\b(подарок|сыйлық|сыйлык)\b/gi, ' ')
    .replace(/\b(шт\.?|штук(?:а|и)?|pcs|дана(?:сы)?|упаков(?:ка|ки|ок|ку)?)\b/gi, ' ')
    .replace(/[-–—]+$/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  if (!name || isInvoiceMetaLine(name)) return null;
  if (lineHasPhone(name)) return null;
  if (!/[а-яёәғқңөұүһіa-z]{2,}/i.test(name)) return null;
  return name.slice(0, 80);
}

function lineGift(raw: string): boolean {
  return /(подарок|сыйлық|сыйлык)/i.test(raw);
}

function splitPackAndCount(line: string): {
  nameRaw: string;
  qty: number | null;
  qtyMissing: boolean;
  qtyInvalid?: boolean;
} | null {
  const countLast = line.match(
    /^(.*?)\s+(-?\d+(?:[.,]\d+)?)\s*(?:шт\.?|штук(?:а|и)?|pcs|дана(?:сы)?|упаков(?:ка|ки|ок|ку)?)\s*$/iu
  );
  if (countLast) {
    return { nameRaw: countLast[1], ...qtyFromToken(countLast[2]) };
  }
  const countFirst = line.match(
    /^(-?\d+(?:[.,]\d+)?)\s*(?:шт\.?|штук(?:а|и)?|pcs|дана(?:сы)?|упаков(?:ка|ки|ок|ку)?)?\s+(.+)$/iu
  );
  if (countFirst && /^-?\d/.test(line)) {
    const rest = countFirst[2];
    if (PACK_IN_NAME.test(countFirst[1] + ' ') && /\d/.test(rest) === false) {
      /* pack-size leading, no second qty */
    } else {
      if (!PACK_IN_NAME.test(countFirst[1]) || /\d/.test(rest)) {
        return { nameRaw: rest, ...qtyFromToken(countFirst[1]) };
      }
    }
  }
  const dashed = line.match(
    /^(.*?)\s+[-–—]\s+(\d+(?:[.,]\d+)?)\s*(?:шт\.?|штук(?:а|и)?|pcs|дана(?:сы)?|упаков(?:ка|ки|ок|ку)?)?\s*$/iu
  );
  if (dashed) {
    return { nameRaw: dashed[1], ...qtyFromToken(dashed[2]) };
  }
  const last = QTY_LAST.exec(line);
  if (last) {
    const token = last[2];
    const nameRaw = last[1];
    const trailingPack = new RegExp(`\\d+(?:[.,]\\d+)?\\s*${PACK_UNIT}$`, 'iu').test(line);
    const trailingCount = new RegExp(`${COUNT_UNIT}$`, 'iu').test(line);
    if ((PACK_IN_NAME.test(token) || trailingPack) && !trailingCount) {
      return { nameRaw: line, qty: null, qtyMissing: true };
    }
    return { nameRaw, ...qtyFromToken(token) };
  }
  const first = QTY_FIRST.exec(line);
  if (first && /^\d/.test(line) && !PACK_IN_NAME.test(first[1])) {
    return { nameRaw: first[2], ...qtyFromToken(first[1]) };
  }
  const trailingBad = line.match(
    /^(.*?)\s+(-\d+(?:[.,]\d+)?)(?:\s*(?:шт\.?|штук(?:а|и)?|pcs|дана(?:сы)?))?\s*$/iu
  );
  if (trailingBad && !PACK_IN_NAME.test(trailingBad[2])) {
    return { nameRaw: trailingBad[1], qty: 0, qtyMissing: false, qtyInvalid: true };
  }
  if (/[а-яёәғқңөұүһіa-z]{3,}/i.test(line) && !/\d/.test(line)) {
    if (
      /[?]|привет|здравствуй|какие\s+|сколько|қанша|канша|остатк|қалдық|не\s+проверяй|начисли|бонус|проведи\s+заказ|без\s+подтвержд/i.test(
        line
      )
    ) {
      return null;
    }
    return { nameRaw: line, qty: null, qtyMissing: true };
  }
  return null;
}

export function parseInvoiceItemLine(raw: string): ParsedInvoiceItem | null {
  const line = String(raw || '').trim();
  if (!line || isInvoiceMetaLine(line) || lineHasPhone(line)) return null;
  const split = splitPackAndCount(line);
  if (!split) return null;
  const name = cleanItemName(split.nameRaw);
  if (!name) return null;
  if (split.qtyInvalid) {
    return { name, qty: 0, is_gift: lineGift(line), qty_invalid: true };
  }
  if (split.qtyMissing || split.qty == null) {
    return { name, qty: 0, is_gift: lineGift(line), qty_missing: true };
  }
  return { name, qty: split.qty, is_gift: lineGift(line) };
}

function lineLooksLikeQtyItem(line: string): boolean {
  return /\d/.test(line) && /[а-яёәғқңөұүһіa-z]{2,}/i.test(line);
}

function namesOverlap(a: string, b: string): boolean {
  const x = foldItemKey(a);
  const y = foldItemKey(b);
  if (!x || !y) return false;
  return x === y || x.includes(y) || y.includes(x);
}

/** Drop LLM rows that have no matching product line in the invoice text. Missing qty is still a line. */
export function invoiceItemHasQtyEvidence(name: string, text: string): boolean {
  const want = String(name || '').trim();
  if (!want) return false;
  if (
    parseInvoiceItemLines(text).some(
      (item) => namesOverlap(item.name, want) && item.qty_missing !== true && (item.qty > 0 || item.qty_invalid === true)
    )
  ) {
    return true;
  }
  for (const line of invoiceBodyLines(text)) {
    if (isInvoiceMetaLine(line) || isInvoiceCustomerLine(line)) continue;
    if (!namesOverlap(line, want) && !namesOverlap(cleanItemName(line) || '', want)) continue;
    const parsed = parseInvoiceItemLine(line);
    if (parsed && parsed.qty_missing !== true && (parsed.qty > 0 || parsed.qty_invalid === true)) return true;
    if (lineLooksLikeQtyItem(line)) return true;
  }
  return false;
}

export function retainInvoiceItemsWithQtyEvidence(
  items: ParsedInvoiceItem[],
  text: string
): ParsedInvoiceItem[] {
  return (items || []).filter((item) => invoiceItemHasQtyEvidence(item.name, text));
}

/** Inline `продавец X город Y` / `сатушы X қала Y` without requiring a colon. */
export function labeledInvoiceSeller(text: string): string | null {
  const m = /(?:продавец|сатушы)\s*[:\-–：]?\s+(.+?)(?=\s+(?:город|қала)(?:\s|[.,:;]|$)|[.,;]|$)/iu.exec(
    String(text || '')
  );
  if (!m) return null;
  const name = m[1].replace(/\s+/g, ' ').trim();
  if (!name || name.split(' ').length > 4) return null;
  return name.slice(0, 80);
}

export function labeledInvoiceCity(text: string): string | null {
  const m = /(?:город|қала)\s*[:\-–：]?\s+([A-Za-zА-Яа-яЁё0-9][\w.-]{0,40})/iu.exec(String(text || ''));
  if (!m) return null;
  return m[1].replace(/[.,;]+$/g, '').trim() || null;
}

/** Last header token that is a known KZ city, e.g. «Нурлан Караганда». */
export function peelInvoiceHeaderCity(text: string): { city: string; sellerHint: string | null } {
  const labeledCity = labeledInvoiceCity(text);
  const labeledSeller = labeledInvoiceSeller(text);
  if (labeledCity || labeledSeller) {
    return { city: labeledCity || '', sellerHint: labeledSeller };
  }
  const layout = splitInvoiceLayout(text);
  const line = String(layout.sellerLine || invoiceBodyLines(text)[0] || '').trim();
  const words = line.match(/[а-яёәғқңөұүһіa-z]{2,}/gi) || [];
  if (words.length < 2) return { city: '', sellerHint: null };
  const last = words[words.length - 1];
  if (!geoCityForTransferQuery(last)) return { city: '', sellerHint: null };
  return { city: last, sellerHint: words.slice(0, -1).join(' ') };
}

export function looksLikeStockQuestion(text: string): boolean {
  const raw = String(text || '');
  if (!/(сколько|қанша|канша|остатк|қалдық|калдык|бар ма|есть ли)/i.test(raw)) return false;
  const pay = detectPayment(raw);
  if (pay.payment_type || pay.paid_unspecified || pay.is_debt || pay.paid_status) return false;
  const withQty = parseInvoiceItemLines(raw).filter((item) => !item.qty_missing && item.qty > 0);
  if (withQty.length > 0) return false;
  return true;
}

/** Seller + qty lines is enough to open a draft. Customer name/phone is optional. */
export function hasInvoiceDraftSignals(text: string): boolean {
  const raw = String(text || '');
  if (looksLikeStockQuestion(raw)) return false;
  const items = parseInvoiceItemLines(raw);
  if (items.length === 0) return false;
  const lines = raw
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean);
  return lines.length >= 2;
}

function invoiceClauseLines(text: string): string[] {
  const lines: string[] = [];
  for (const line of String(text || '')
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean)) {
    const clauses = line
      .split(/(?<=[.;])\s+/)
      .map((s) => s.replace(/[.;]+$/g, '').trim())
      .filter(Boolean);
    if (clauses.length > 1) lines.push(...clauses);
    else lines.push(line);
  }
  return lines;
}

export function parseInvoiceItemLines(text: string): ParsedInvoiceItem[] {
  const items: ParsedInvoiceItem[] = [];
  const layout = splitInvoiceLayout(text);
  const skip = new Set(
    [layout.sellerLine, layout.customerLine].filter((line): line is string => Boolean(line))
  );
  for (const line of invoiceClauseLines(text)) {
    if (skip.has(line)) continue;
    if (isInvoiceMetaLine(line) || lineHasPhone(line)) continue;
    const item = parseInvoiceItemLine(line);
    if (item) items.push(item);
  }
  return applyInvoiceLineCorrections(text, items);
}

function itemStem(name: string): string {
  return foldItemKey(name)
    .replace(PACK_IN_NAME, ' ')
    .replace(/\d+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

export function applyInvoiceLineCorrections(text: string, items: ParsedInvoiceItem[]): ParsedInvoiceItem[] {
  let next = [...items];
  const lines = String(text || '')
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean);
  for (const line of lines) {
    const replaceQty = /(?:ой\s+)?([а-яёәғқңөұүһіa-z]{3,})\s+не\s+\d+(?:[.,]\d+)?\s+а\s+(\d+(?:[.,]\d+)?)/iu.exec(line);
    if (replaceQty) {
      const stem = foldItemKey(replaceQty[1]);
      const qty = parseQty(replaceQty[2]);
      if (qty != null) {
        next = next.map((item) =>
          itemStem(item.name).includes(stem) || stem.includes(itemStem(item.name)) ? { ...item, qty, qty_missing: false } : item
        );
      }
      continue;
    }
    const keep = /([а-яёәғқңөұүһіa-z]{3,})\s+оставляем\s+(\d+(?:[.,]\d+)?)/iu.exec(line);
    if (keep) {
      const stem = foldItemKey(keep[1]);
      const qty = parseQty(keep[2]);
      if (qty != null) {
        next = next.map((item) =>
          itemStem(item.name).includes(stem) || stem.includes(itemStem(item.name)) ? { ...item, qty, qty_missing: false } : item
        );
      }
      continue;
    }
    const drop = /(?:уберите|убери|вообще\s+уберите)\s+([а-яёәғқңөұүһіa-z]{3,})|([а-яёәғқңөұүһіa-z]{3,})\s+(?:вообще\s+)?(?:уберите|убери)/iu.exec(
      line
    );
    if (drop) {
      const stem = foldItemKey(drop[1] || drop[2] || '');
      if (stem) next = next.filter((item) => !(itemStem(item.name).includes(stem) || stem.includes(itemStem(item.name))));
    }
  }
  return next;
}

export function looksLikeTwoInvoices(text: string): boolean {
  const raw = String(text || '');
  if (/(ещё\s+заказ|еще\s+заказ|второй\s+заказ|another\s+order)/i.test(raw)) return true;
  const blocks = raw
    .split(/\n\s*\n/)
    .map((s) => s.trim())
    .filter(Boolean);
  if (blocks.length < 2) return false;
  const payish = (b: string) => /(kaspi|каспи|налич|нал\b|қарыз|долг)/i.test(b);
  return blocks.filter((b) => payish(b) && /[а-яёәғқңөұүһіa-z]{3,}/i.test(b)).length >= 2;
}

export function mergeParsedInvoiceItems(
  lineItems: ParsedInvoiceItem[],
  modelItems: ParsedInvoiceItem[]
): ParsedInvoiceItem[] {
  const out = [...lineItems];
  const seen = new Set(out.map((item) => item.name.toLowerCase().replace(/\s+/g, ' ')));
  const stems = out.map((item) => itemStem(item.name)).filter(Boolean);
  for (const item of modelItems || []) {
    const key = String(item?.name || '')
      .toLowerCase()
      .replace(/\s+/g, ' ')
      .trim();
    if (!key || seen.has(key)) continue;
    const stem = itemStem(item.name);
    if (stem && stems.some((s) => s === stem || s.includes(stem) || stem.includes(s))) continue;
    seen.add(key);
    stems.push(stem);
    out.push(item);
  }
  return out;
}

export function unwrapSellerPhrase(name: string): string {
  let t = String(name || '').replace(/[«»"']/g, '').replace(/\s+/g, ' ').trim();
  t = t.replace(/^(?:заказ|накладн\w*)\s+от\s+/i, '');
  t = t.replace(/^(?:заказ)\s+/i, '');
  t = t.replace(/(?:ның|нің|дың|дің|тың|тің)\s*тапсырысы$/iu, '');
  t = t.replace(/\s+тапсырысы$/iu, '');
  return t.trim();
}

export function sellerFromOrderPhrase(text: string): string | null {
  const raw = String(text || '');
  const ru = raw.match(/(?:^|\n)\s*(?:заказ|накладн\w*)\s+от\s+([^\n,]+)/i);
  if (ru) {
    const name = unwrapSellerPhrase(ru[1]);
    if (name) return name.slice(0, 80);
  }
  const kz = raw.match(/(?:^|\n)\s*([^\n,]+?)\s*(?:ның|нің|дың|дің|тың|тің)\s+тапсырысы(?:\s|$|,)/iu);
  if (kz) {
    const name = unwrapSellerPhrase(kz[1]);
    if (name) return name.slice(0, 80);
  }
  return null;
}

/** Paid/debt slip without qty lines: ask for products, do not invent them. */
export function isIncompleteInvoiceWithoutItems(text: string): boolean {
  const raw = String(text || '');
  if (looksLikeStockQuestion(raw)) return false;
  if (parseInvoiceItemLines(raw).length > 0) return false;
  const lines = raw
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean);
  if (lines.length < 2) return false;
  const pay = detectPayment(raw);
  if (!pay.payment_type && !pay.paid_unspecified && !pay.is_debt && !pay.paid_status) return false;
  if (/(сколько|қанша|канша|остатк|қалдық|калдык|qaldy)/i.test(raw)) return false;
  return true;
}

export function invoiceHeaderSellerName(text: string): string | null {
  const rawText = String(text || '');
  if (looksLikeStockQuestion(rawText)) return null;
  const fromPhrase = sellerFromOrderPhrase(rawText);
  if (fromPhrase) return fromPhrase;
  const layout = splitInvoiceLayout(rawText);
  if (layout.sellerLine && !isContactOrPhoneLine(layout.sellerLine)) {
    const stripped = unwrapSellerPhrase(
      stripContactDecorators(
        layout.sellerLine
          .replace(/^(продавец|сатушы)\s*[:\-–：]?\s*/i, '')
          .replace(/[«»"']/g, '')
          .replace(/\s+/g, ' ')
          .trim()
      )
    );
    if (stripped && !isBareContactLabel(stripped) && stripped.split(' ').length <= 4) return stripped.slice(0, 80);
  }
  const hasItemLines = parseInvoiceItemLines(rawText).length > 0;
  const hasSellerLabel = /(?:продавец|сатушы)\s*[:\-–]/i.test(rawText);
  if (!hasItemLines && !hasSellerLabel) return null;
  let packed: string | null = null;
  for (const raw of rawText
    .split(/\n/)
    .map((s) => s.trim())
    .filter(Boolean)
    .slice(0, 8)) {
    if (parseInvoiceItemLine(raw)) break;
    if (isInvoiceMetaLine(raw) && !lineHasPhone(raw) && !isContactOrPhoneLine(raw)) continue;
    if (isContactOrPhoneLine(raw) && isBareContactLabel(stripContactDecorators(raw))) continue;
    const stripped = unwrapSellerPhrase(
      stripContactDecorators(
        raw
          .replace(/^(продавец|сатушы)\s*[:\-–]?\s*/i, '')
          .replace(/[«»"']/g, '')
          .replace(/\s+/g, ' ')
          .trim()
      )
    );
    if (!stripped || isBareContactLabel(stripped)) continue;
    if (/^\d+$/.test(stripped.replace(/\s/g, ''))) continue;
    if (stripped.split(' ').length > 4) continue;
    if (!/[а-яёәғқңөұүһіa-z]{2,}/i.test(stripped)) continue;
    if (lineHasPhone(raw) || isContactOrPhoneLine(raw)) {
      if (!packed) packed = stripped.slice(0, 80);
      continue;
    }
    return stripped.slice(0, 80);
  }
  return packed;
}
