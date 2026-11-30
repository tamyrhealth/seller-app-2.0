import type { PaymentType } from '@/lib/types';
import type { ParsedInvoice } from '@/lib/assistant/invoiceParse';
import { resolveProductQuery, type CatalogProduct } from '@/lib/assistant/productAliases';
import type { CityMatchRow, SellerMatchRow } from '@/lib/assistant/sellerCityMatch';
import {
  applyInvoiceLineCorrections,
  itemLooksLikeLabeledCustomer,
  parseInvoiceItemLines,
  peelInvoiceHeaderCity,
  retainInvoiceItemsWithQtyEvidence,
} from '@/lib/assistant/invoiceLines';
import { splitInvoiceLayout } from '@/lib/assistant/invoiceLayout';
import type { ParsedInvoiceItem } from '@/lib/assistant/invoiceParse';
import { resolveInvoiceSeller } from '@/lib/assistant/invoiceSeller';
import {
  detectPayment,
  parseLooseDate,
  parseLooseTime,
  firstInvoiceDateInText,
  pickupDateFromIssueText,
  paymentLabel,
  usableParsedDate,
} from '@/lib/assistant/paymentParse';
import { extractInvoiceSaleDates } from '@/lib/assistant/saleDateParse';
import {
  classifyConfirmedSaleYmd,
  HISTORICAL_ADMIN_ONLY,
  HISTORICAL_BONUS_WARNING,
  HISTORICAL_COST_WARNING,
  HISTORICAL_OPENING_BLOCK,
  HISTORICAL_STOCK_WARNING,
} from '@/lib/accountingCutover';
import { extractInvoiceCustomer } from '@/lib/assistant/customerExtract';
import { nameKey } from '@/lib/assistant/nameFold';
import { qtyValidationError } from '@/lib/assistant/qty';
import type {
  DraftIssue,
  DraftItemResolved,
  DraftPreview,
  DraftResolved,
  ResolveResult,
} from '@/lib/assistant/orderDraftTypes';

function issue(code: string, message: string): DraftIssue {
  return { code, message };
}

export function invoiceDateTime(parsed: ParsedInvoice, originalText: string): {
  invoice_date: string | null;
  invoice_time: string | null;
} {
  const preorder = parsed.is_preorder === true || detectPayment(originalText).is_preorder;
  const extracted = extractInvoiceSaleDates(originalText, {
    isPreorder: preorder,
    pickupDate: parsed.pickup_date || null,
  });
  const invoice_date =
    parseLooseDate(parsed.invoice_date || '') ||
    extracted.chosen ||
    (preorder ? null : firstInvoiceDateInText(originalText));
  const invoice_time =
    parseLooseTime(parsed.invoice_time || '') || (preorder ? null : parseLooseTime(originalText));
  return { invoice_date, invoice_time };
}

export function toDraftPreview(resolved: DraftResolved): DraftPreview {
  const total_ready = resolved.items.length > 0 && resolved.items.every((i) => Boolean(i.product_id) && !i.unresolved);
  return {
    seller_name: resolved.seller_name,
    city_name: resolved.city_name,
    items: resolved.items.map((i) => ({
      name: i.product_name || i.raw_name,
      qty: i.qty,
      price: i.price,
      is_gift: i.is_gift,
      line_sum: i.line_sum,
      unresolved: i.unresolved || !i.product_id,
      qty_missing: i.qty_missing,
      qty_invalid: i.qty_invalid,
      qty_assumed: i.qty_assumed,
      candidates: i.candidates,
    })),
    total_sum: total_ready ? resolved.total_sum : 0,
    total_ready,
    payment_label: paymentLabel(resolved.payment_type, resolved.is_debt, resolved.paid_status || null),
    paid_status: resolved.paid_status || null,
    is_debt: resolved.is_debt,
    is_preorder: resolved.is_preorder,
    invoice_date: resolved.invoice_date,
    invoice_time: resolved.invoice_time,
    is_historical: resolved.is_historical === true,
    pickup_date: resolved.pickup_date,
    customer_name: resolved.customer_name || null,
    customer_phone: resolved.customer_phone || null,
  };
}

export type InvoiceCatalogs = {
  sellers: SellerMatchRow[];
  cities: CityMatchRow[];
  products: CatalogProduct[];
  stockByCityProduct: Map<string, number>;
  cutoverAt?: string | null;
  actorRole?: string | null;
  openingLinkId?: string | null;
};

function stockKey(cityId: string, productId: string) {
  return `${cityId}:${productId}`;
}

function invoiceItemNameKey(name: string): string {
  return String(name || '')
    .toLowerCase()
    .replace(/\s+/g, ' ')
    .trim();
}

function draftItemFromParsed(raw: ParsedInvoiceItem, products: CatalogProduct[]): DraftItemResolved {
  const matched = resolveProductQuery(raw.name, products);
  const qty = Number(raw.qty);
  const chosen = matched.chosen;
  const unresolved = !chosen;
  const qtySafe = Number.isFinite(qty) ? qty : 0;
  const qty_invalid = raw.qty_invalid === true;
  const qty_missing = !qty_invalid && (raw.qty_missing === true || !(qtySafe > 0));
  const price = raw.is_gift ? 0 : unresolved ? 0 : Number(chosen?.price_retail || 0);
  return {
    raw_name: raw.name,
    product_id: chosen?.id || null,
    product_name: chosen?.name || null,
    unit: chosen?.unit || null,
    qty: qtySafe,
    price,
    is_gift: raw.is_gift === true,
    stock: null,
    line_sum: unresolved ? 0 : qtySafe * price,
    unresolved,
    qty_missing,
    qty_invalid,
    candidates:
      !chosen && matched.candidates.length
        ? matched.candidates.slice(0, 5).map((p) => ({
            id: p.id,
            name: p.name,
            price: Number(p.price_retail || 0),
          }))
        : undefined,
  };
}

function keepLineQtyWithSku(line: DraftItemResolved, sku: DraftItemResolved): DraftItemResolved {
  const price = line.is_gift ? 0 : Number(sku.price || 0);
  const resolved = Boolean(sku.product_id) && !sku.unresolved;
  return {
    ...sku,
    raw_name: line.raw_name,
    qty: line.qty,
    qty_missing: line.qty_missing,
    qty_invalid: line.qty_invalid,
    qty_assumed: line.qty_assumed,
    is_gift: line.is_gift,
    price,
    line_sum: resolved && !line.is_gift ? line.qty * price : 0,
    unresolved: !resolved,
    candidates: resolved ? undefined : sku.candidates || line.candidates,
    stock: null,
  };
}

/** Unique SKU with no qty token → 1 шт. Never for 0 / negative / invalid / ambiguous. */
export function applyAssumedDefaultQty(item: DraftItemResolved): DraftItemResolved {
  if (item.qty_invalid) return item;
  if (!item.qty_missing && item.qty > 0) return item;
  if (item.unresolved || !item.product_id) return item;
  const price = item.is_gift ? 0 : Number(item.price || 0);
  return {
    ...item,
    qty: 1,
    qty_missing: false,
    qty_assumed: true,
    line_sum: item.is_gift || item.unresolved ? 0 : price,
  };
}

/** Line-parser rows win on qty. LLM may recover missing SKUs or uniquely fill one ambiguous line. */
export function mergeLineAndLlmDraftItems(
  lineItems: DraftItemResolved[],
  llmItems: DraftItemResolved[]
): { items: DraftItemResolved[]; mergeAmbiguous: boolean } {
  const items: DraftItemResolved[] = lineItems.map((item) => ({
    ...item,
    candidates: item.candidates ? [...item.candidates] : undefined,
  }));
  const usedLlm = new Set<number>();
  let mergeAmbiguous = false;
  const lineNames = new Set(lineItems.map((item) => invoiceItemNameKey(item.raw_name)).filter(Boolean));

  llmItems.forEach((llm, idx) => {
    if (lineNames.has(invoiceItemNameKey(llm.raw_name))) usedLlm.add(idx);
  });

  const skuPairs: { lineIdx: number; llmIdx: number }[] = [];
  items.forEach((line, lineIdx) => {
    if (!line.unresolved || !line.candidates?.length) return;
    const cand = new Set(line.candidates.map((c) => c.id));
    llmItems.forEach((llm, llmIdx) => {
      if (usedLlm.has(llmIdx) || !llm.product_id || !cand.has(llm.product_id)) return;
      skuPairs.push({ lineIdx, llmIdx });
    });
  });
  const llmHitCount = new Map<number, number>();
  const lineHitCount = new Map<number, number>();
  for (const pair of skuPairs) {
    llmHitCount.set(pair.llmIdx, (llmHitCount.get(pair.llmIdx) || 0) + 1);
    lineHitCount.set(pair.lineIdx, (lineHitCount.get(pair.lineIdx) || 0) + 1);
  }
  for (const pair of skuPairs) {
    const oneToOne = lineHitCount.get(pair.lineIdx) === 1 && llmHitCount.get(pair.llmIdx) === 1;
    usedLlm.add(pair.llmIdx);
    if (oneToOne) {
      items[pair.lineIdx] = keepLineQtyWithSku(items[pair.lineIdx], llmItems[pair.llmIdx]);
    } else {
      mergeAmbiguous = true;
    }
  }

  llmItems.forEach((llm, idx) => {
    if (usedLlm.has(idx)) return;
    if (lineNames.has(invoiceItemNameKey(llm.raw_name))) return;
    if (llm.product_id && items.some((item) => item.product_id === llm.product_id)) return;
    if (llm.product_id) {
      const overlap = items
        .map((item, itemIdx) => ({ item, itemIdx }))
        .filter(({ item }) => item.unresolved && item.candidates?.some((c) => c.id === llm.product_id));
      if (overlap.length > 1) {
        mergeAmbiguous = true;
        return;
      }
      if (overlap.length === 1) {
        items[overlap[0].itemIdx] = keepLineQtyWithSku(overlap[0].item, llm);
        return;
      }
    } else {
      const candIds = new Set((llm.candidates || []).map((c) => c.id));
      if (candIds.size) {
        const overlap = items.filter(
          (item) =>
            (item.product_id && candIds.has(item.product_id)) || item.candidates?.some((c) => candIds.has(c.id))
        );
        if (overlap.length > 1) {
          mergeAmbiguous = true;
          return;
        }
        if (overlap.length === 1) return;
      }
    }
    items.push(llm);
  });

  return { items, mergeAmbiguous };
}

function collectItemMatchErrors(items: DraftItemResolved[]): DraftIssue[] {
  const errors: DraftIssue[] = [];
  for (const item of items) {
    if (item.qty_invalid) {
      errors.push(
        issue(
          'qty_invalid',
          `Некорректное количество «${item.raw_name}». Укажите целое число больше нуля — ноль и отрицательные значения не принимаю.`
        )
      );
      continue;
    }
    if (!item.qty_assumed && (item.qty_missing || !(item.qty > 0))) {
      errors.push(issue('qty_missing', `Не указано количество: «${item.raw_name}». Не подтверждаю неполную накладную.`));
      continue;
    }
    if (item.qty > 100000) {
      errors.push(issue('qty_invalid', `Недопустимое количество «${item.raw_name}»: ${item.qty}.`));
      continue;
    }
    const qtyErr = item.product_id
      ? qtyValidationError(item.qty, item.unit)
      : qtyValidationError(item.qty, 'pcs');
    if (item.unresolved && !item.product_id) {
      if (!item.candidates?.length) {
        errors.push(issue('product_not_found', `Товар «${item.raw_name}» не найден. Новый товар не создаю.`));
      } else {
        errors.push(issue('product_ambiguous', `Товар «${item.raw_name}» неоднозначен. Выберите вариант в карточке.`));
      }
    }
    if (qtyErr) errors.push(issue('qty_invalid', `${item.raw_name}: ${qtyErr}`));
  }
  return errors;
}

export function resolveInvoiceFromCatalogs(
  parsed: ParsedInvoice,
  originalText: string,
  phones: string[],
  catalogs: InvoiceCatalogs
): ResolveResult {
  const errors: DraftIssue[] = [];
  const warnings: DraftIssue[] = [];
  const layout = splitInvoiceLayout(originalText);
  const paySource = originalText
    .split(/\n/)
    .map((s) => s.trim())
    .filter((line) => line && line !== layout.sellerLine && line !== layout.customerLine)
    .join('\n');
  const keywords = detectPayment(`${paySource}\n${parsed.payment_raw}`);
  const is_debt = parsed.is_debt === true || keywords.is_debt;
  const is_preorder = keywords.is_preorder && !is_debt;
  if ((parsed.is_debt || keywords.is_debt) && keywords.is_preorder) {
    errors.push(issue('debt_preorder', 'Нельзя одновременно оформить долг и предзаказ.'));
  }

  let payment_type: PaymentType | null = keywords.payment_type;
  if (is_debt) payment_type = 'debt';
  if (!is_debt && keywords.ambiguous) {
    payment_type = null;
    errors.push(
      issue(
        'payment_ambiguous',
        'Указано несколько способов оплаты. Выберите один в карточке: наличные, Kaspi, карта или перевод.'
      )
    );
  }
  if (!payment_type && keywords.paid_unspecified) {
    errors.push(
      issue(
        'payment_unspecified',
        'Накладная отмечена как оплаченная. Выберите Kaspi или наличные в карточке — способ сам не подставляю.'
      )
    );
  } else if (!payment_type && !is_debt && !keywords.ambiguous) {
    errors.push(
      issue(
        'payment_missing',
        keywords.paid_status === 'unpaid'
          ? 'Заказ не оплачен. Выберите способ оплаты в карточке (наличные, Kaspi, карта) или оформите долг.'
          : 'Способ оплаты не указан. Выберите наличные, Kaspi, карта или долг в карточке.'
      )
    );
  }

  const { invoice_date, invoice_time } = invoiceDateTime(parsed, originalText);
  const saleDates = extractInvoiceSaleDates(originalText, {
    isPreorder: is_preorder,
    pickupDate: parsed.pickup_date || pickupDateFromIssueText(originalText),
  });
  if (saleDates.ambiguous) {
    errors.push(
      issue(
        'sale_date_ambiguous',
        'В накладной несколько дат продажи. Укажите одну фактическую дату продажи в карточке.'
      )
    );
  }
  const pickup_date = is_preorder
    ? usableParsedDate(parsed.pickup_date) || pickupDateFromIssueText(originalText)
    : null;
  if (is_preorder && !pickup_date) {
    errors.push(issue('pickup_missing', 'Для предзаказа укажите дату выдачи в карточке.'));
  }
  const is_historical =
    !is_preorder && classifyConfirmedSaleYmd(invoice_date, catalogs.cutoverAt || null) === 'historical';

  const peeled = peelInvoiceHeaderCity(originalText);
  const placed = resolveInvoiceSeller(
    parsed.seller_name || peeled.sellerHint || '',
    parsed.city_name || peeled.city,
    originalText,
    catalogs.sellers,
    catalogs.cities
  );
  errors.push(...placed.errors);
  const seller_id = placed.seller_id;
  const seller_name = placed.seller_name;
  const seller_candidates = placed.seller_candidates;
  const city_id = placed.city_id;
  const city_name = placed.city_name;
  const city_candidates = placed.city_candidates;

  const lineItems = parseInvoiceItemLines(originalText).map((raw) => draftItemFromParsed(raw, catalogs.products));
  const llmItems = retainInvoiceItemsWithQtyEvidence(
    applyInvoiceLineCorrections(
      originalText,
      (parsed.items || []).filter((raw) => !itemLooksLikeLabeledCustomer(raw.name, originalText))
    ),
    originalText
  ).map((raw) => draftItemFromParsed(raw, catalogs.products));
  const merged = mergeLineAndLlmDraftItems(lineItems, llmItems);
  const hasQtyToken = merged.items.some(
    (item) => item.qty_invalid === true || (item.qty_missing !== true && item.qty > 0)
  );
  const items = hasQtyToken
    ? merged.items.map(applyAssumedDefaultQty)
    : merged.items.filter(
        (item) =>
          item.qty_invalid === true ||
          (item.qty_missing !== true && item.qty > 0) ||
          item.unresolved
      );
  if (items.length === 0) {
    errors.push(issue('items_missing', 'Товары не распознаны. Перечислите название и количество.'));
  }
  errors.push(...collectItemMatchErrors(items));
  for (const item of items) {
    if (!item.qty_assumed) continue;
    const label = item.product_name || item.raw_name;
    warnings.push(issue('qty_assumed', `«${label}»: Количество не указано — принято 1 шт.`));
  }
  if (merged.mergeAmbiguous) {
    warnings.push(
      issue(
        'product_merge_ambiguous',
        'Несколько строк накладной совпали с одним товаром. Количество не угадываю — проверьте позиции в карточке.'
      )
    );
  }

  if (city_id) {
    const need = new Map<string, number>();
    for (const item of items) {
      if (!item.product_id) continue;
      item.stock = catalogs.stockByCityProduct.get(stockKey(city_id, item.product_id)) ?? 0;
      need.set(item.product_id, (need.get(item.product_id) || 0) + item.qty);
    }
    if (!is_preorder && !is_historical) {
      for (const [pid, qty] of need) {
        const onHand = catalogs.stockByCityProduct.get(stockKey(city_id, pid)) ?? 0;
        const name = items.find((i) => i.product_id === pid)?.product_name || pid;
        if (onHand < qty) {
          warnings.push(
            issue(
              'insufficient_stock',
              onHand <= 0
                ? `Нет остатка: ${name}. Строка оставлена в карточке — уменьшите количество или оформите предзаказ.`
                : `Недостаточно остатка: ${name}. Нужно ${qty}, на складе ${onHand}.`
            )
          );
        }
      }
    }
  }

  const extractedEarly = extractInvoiceCustomer(originalText, seller_name);
  const phone = extractedEarly.phone || phones[0] || '';
  if (is_debt && !phone) {
    errors.push(
      issue('debt_phone', 'Для долга нужен телефон клиента. Укажите его в карточке заказа — в ИИ он не отправляется.')
    );
  }

  if (invoice_date && !is_preorder && !is_historical) {
    warnings.push(
      issue(
        'invoice_datetime_comment',
        'Дата и время накладной будут записаны в комментарий. Это не предзаказ. Время создания заказа — текущее.'
      )
    );
  }
  if (is_historical) {
    warnings.push(issue('historical_order', HISTORICAL_STOCK_WARNING));
    warnings.push(issue('historical_cost_unknown', HISTORICAL_COST_WARNING));
    warnings.push(issue('historical_bonus_estimate', HISTORICAL_BONUS_WARNING));
    if (is_debt && !catalogs.openingLinkId) {
      errors.push(issue('historical_opening_obligation', HISTORICAL_OPENING_BLOCK));
    }
    if (catalogs.actorRole && catalogs.actorRole !== 'admin') {
      errors.push(issue('historical_admin_only', HISTORICAL_ADMIN_ONLY));
    }
  }

  const total_sum = items.reduce((s, i) => s + i.line_sum, 0);
  const commentParts: string[] = [];
  if (invoice_date) commentParts.push(`Накладная: ${invoice_date}${invoice_time ? ` ${invoice_time}` : ''}`);
  if (parsed.note) commentParts.push(parsed.note.slice(0, 200));
  const comment = is_debt ? null : commentParts.join('. ') || null;

  const extracted = extractInvoiceCustomer(originalText, seller_name);
  const parsedCustomer = String(parsed.customer_name || '').trim() || null;
  const parsedCustomerOk =
    parsedCustomer && (!seller_name || nameKey(parsedCustomer) !== nameKey(seller_name))
      ? parsedCustomer
      : null;
  const customer_phone = extracted.phone || phone || null;
  const customer_name = extracted.name || parsedCustomerOk;

  const resolved: DraftResolved = {
    seller_id,
    seller_name,
    seller_candidates: seller_candidates.length > 1 ? seller_candidates : undefined,
    city_id,
    city_name,
    city_candidates: city_candidates.length > 1 ? city_candidates : undefined,
    payment_type,
    payment_raw: parsed.payment_raw,
    paid_status: keywords.paid_status,
    is_debt,
    is_preorder,
    pickup_date,
    invoice_date,
    invoice_time,
    is_historical,
    opening_link_id: catalogs.openingLinkId || null,
    comment,
    customer_name,
    customer_phone,
    debt_customer_name: is_debt ? customer_name : null,
    debt_due_at: null,
    debt_note: is_debt ? parsed.note || null : null,
    items,
    total_sum,
  };

  const preview = toDraftPreview(resolved);
  const idsReady =
    Boolean(seller_id && city_id) &&
    items.length > 0 &&
    items.every((i) => i.product_id && !i.unresolved) &&
    Boolean(payment_type);
  const stockBlocked = warnings.some((w) => w.code === 'insufficient_stock');
  const mergeBlocked = warnings.some((w) => w.code === 'product_merge_ambiguous');
  const can_confirm = errors.length === 0 && idsReady && !stockBlocked && !mergeBlocked;
  return { resolved, preview, errors, warnings, can_confirm };
}

export function draftChoiceHints(issues: DraftIssue[]): string[] {
  const hints: string[] = [];
  const codes = new Set(issues.map((e) => e.code));
  if (codes.has('seller_missing') || codes.has('seller_not_found') || codes.has('seller_ambiguous')) {
    hints.push('Выберите продавца');
  }
  if (codes.has('city_missing') || codes.has('city_not_found') || codes.has('city_ambiguous') || codes.has('seller_city_mismatch')) {
    hints.push('Проверьте город');
  }
  if (codes.has('debt_phone')) hints.push('Укажите телефон клиента в карточке (в ИИ не отправляется)');
  if (codes.has('pickup_missing')) hints.push('Укажите дату выдачи предзаказа');
  if (codes.has('payment_unspecified') || codes.has('payment_missing') || codes.has('payment_ambiguous')) {
    hints.push('Выберите Kaspi или наличные');
  }
  if (codes.has('product_ambiguous') || codes.has('product_merge_ambiguous')) {
    hints.push('Выберите точный товар (SKU)');
  }
  if (codes.has('product_not_found')) hints.push('Укажите товар из каталога');
  if (codes.has('qty_missing') || codes.has('qty_invalid')) hints.push('Укажите количество');
  if (codes.has('insufficient_stock')) hints.push('Недостаточно остатка — уменьшите количество или оформите предзаказ');
  if (codes.has('historical_admin_only')) hints.push('Исторический заказ подтверждает только администратор');
  if (codes.has('sale_date_ambiguous')) hints.push('Укажите одну дату продажи');
  if (codes.has('historical_opening_obligation')) hints.push('Исторический долг/предзаказ не проводится в этом этапе');
  return hints;
}
