/**
 * Historical-import XLSX preview. Builds cost-preview ops and QA; does not apply rows.
 * EXAMPLE-* rows are format samples and never become operations.
 */
import * as XLSX from 'xlsx';

export const HIST_PERIOD = { from: '2026-10-15', to: '2026-11-14', tz: 'Asia/Almaty' } as const;

export const EXPENSE_CATEGORIES = [
  'rent',
  'ads',
  'logistics',
  'tax',
  'salary',
  'bonus',
  'other',
  'cargo_customs',
  'comms',
  'services',
] as const;

export type Catalog = {
  products: Array<{ id: string; name: string }>;
  cities: Array<{ id: string; name: string }>;
  sellers: Array<{ id: string; name: string; city_id: string | null }>;
};

export type RowError = {
  sheet: string;
  row: number;
  field?: string;
  code: string;
  message: string;
};

export type MappingGap = { kind: 'product' | 'city' | 'seller'; value: string; rows: number[] };

export type ReconRow = {
  city_id: string;
  city_name: string;
  product_id: string;
  product_name: string;
  calculated: number | null;
  actual: number | null;
  delta: number | null;
  delta_value: number | null;
  unit_cost: number | null;
  status: 'ok' | 'mismatch' | 'insufficient';
};

export type SheetQa = {
  rows: number;
  example: number;
  valid: number;
  errors: number;
};

export type HistQa = {
  blocked: boolean;
  reasons: string[];
  sheets: Record<string, SheetQa>;
  negativeStock: Array<{ city_id: string; product_id: string; qty: number }>;
  unconfirmedCost: number;
  endingWacRows: number;
  endingWacMissing: number;
};

export type HistPreview = {
  period: { from: string; to: string };
  counts: Record<string, number>;
  errors: RowError[];
  duplicates: string[];
  missingTariffs: Array<{ seller_id: string; product_id: string; at: string }>;
  mappingGaps: MappingGap[];
  ops: Array<Record<string, unknown>>;
  recon: ReconRow[];
  salesNeedCost: number;
  qa: HistQa;
};

const SHEETS = {
  opening: 'Остатки_начало',
  sales: 'Продажи',
  purchases: 'Закупки',
  transfers: 'Перемещения',
  cancels: 'Отмены',
  tariffs: 'Тарифы',
  assigns: 'Назначения',
  expenses: 'Расходы',
  payouts: 'Выплаты',
  payments: 'Оплаты',
  actual: 'Остатки_факт',
  ending: 'WAC_окончание',
} as const;

function str(v: unknown): string {
  if (v == null) return '';
  if (v instanceof Date) return v.toISOString();
  return String(v).trim();
}

function num(v: unknown): number | null {
  if (v == null || v === '') return null;
  if (typeof v === 'number' && Number.isFinite(v)) return v;
  const n = Number(String(v).replace(/\s/g, '').replace(',', '.'));
  return Number.isFinite(n) ? n : null;
}

function sheetRows(wb: XLSX.WorkBook, name: string): Array<Record<string, unknown>> {
  const ws = wb.Sheets[name];
  if (!ws) return [];
  return XLSX.utils.sheet_to_json<Record<string, unknown>>(ws, { defval: '', raw: true });
}

function isExampleRow(r: Record<string, unknown>): boolean {
  return Object.values(r).some((v) => /^EXAMPLE/i.test(str(v)));
}

export function parseAt(raw: unknown): string | null {
  const s = str(raw);
  if (!s) return null;
  if (/^\d+(\.\d+)?$/.test(s)) {
    const n = Number(s);
    const d = XLSX.SSF.parse_date_code(n);
    if (!d) return null;
    return `${d.y}-${String(d.m).padStart(2, '0')}-${String(d.d).padStart(2, '0')}T${String(d.H).padStart(2, '0')}:${String(d.M).padStart(2, '0')}:${String(d.S).padStart(2, '0')}+05:00`;
  }
  const t = s.replace(' ', 'T');
  if (/^\d{4}-\d{2}-\d{2}$/.test(t)) return `${t}T00:00:00+05:00`;
  if (/^\d{4}-\d{2}-\d{2}T/.test(t) && !/[zZ]|[+-]\d{2}/.test(t)) return `${t}+05:00`;
  const d = new Date(t.includes('+') || t.endsWith('Z') ? t : `${t}+05:00`);
  return Number.isNaN(d.getTime()) ? null : d.toISOString();
}

function inPeriod(iso: string | null): boolean {
  if (!iso) return false;
  const t = new Date(iso).getTime();
  const from = new Date('2026-10-15T00:00:00+05:00').getTime();
  const to = new Date('2026-11-15T00:00:00+05:00').getTime();
  return t >= from && t < to;
}

function indexBy<T extends { id: string; name: string }>(rows: T[]) {
  const byId = new Map<string, T>();
  const byName = new Map<string, T[]>();
  for (const r of rows) {
    byId.set(r.id.toLowerCase(), r);
    const k = r.name.trim().toLowerCase();
    const arr = byName.get(k) || [];
    arr.push(r);
    byName.set(k, arr);
  }
  return { byId, byName };
}

function resolve(
  idRaw: unknown,
  nameRaw: unknown,
  idx: ReturnType<typeof indexBy>,
  kind: MappingGap['kind'],
  sheet: string,
  row: number,
  errors: RowError[],
  gaps: MappingGap[]
): string | null {
  const id = str(idRaw);
  const name = str(nameRaw);
  if (id) {
    const hit = idx.byId.get(id.toLowerCase());
    if (hit) return hit.id;
    errors.push({ sheet, row, field: 'id', code: 'unknown_id', message: `Неизвестный ${kind} id: ${id}` });
    return null;
  }
  if (!name) {
    errors.push({ sheet, row, code: 'required', message: `Нужен ${kind} id или название` });
    return null;
  }
  const hits = idx.byName.get(name.toLowerCase()) || [];
  if (hits.length === 1) return hits[0].id;
  if (hits.length > 1) {
    errors.push({ sheet, row, code: 'ambiguous', message: `Неоднозначное имя ${kind}: ${name}` });
    return null;
  }
  const g = gaps.find((x) => x.kind === kind && x.value === name);
  if (g) g.rows.push(row);
  else gaps.push({ kind, value: name, rows: [row] });
  errors.push({ sheet, row, code: 'unmapped', message: `Не сопоставлен ${kind}: ${name}` });
  return null;
}

function emptyQa(): SheetQa {
  return { rows: 0, example: 0, valid: 0, errors: 0 };
}

export function parseHistoricalWorkbook(buf: ArrayBuffer | Buffer, catalog: Catalog): HistPreview {
  const wb = XLSX.read(buf, {
    type: typeof Buffer !== 'undefined' && Buffer.isBuffer(buf) ? 'buffer' : 'array',
    cellDates: true,
  });
  const errors: RowError[] = [];
  const gaps: MappingGap[] = [];
  const products = indexBy(catalog.products);
  const cities = indexBy(catalog.cities);
  const sellers = indexBy(catalog.sellers.map((s) => ({ id: s.id, name: s.name })));
  const counts: Record<string, number> = {};
  const sheetsQa: Record<string, SheetQa> = {};
  const ops: Array<Record<string, unknown>> = [];
  const ext = new Set<string>();
  const duplicates: string[] = [];
  const qty = new Map<string, number>();
  const actual = new Map<string, number>();
  const names = {
    city: new Map(catalog.cities.map((c) => [c.id, c.name])),
    product: new Map(catalog.products.map((p) => [p.id, p.name])),
  };
  const saleExt = new Set<string>();
  const saleMeta = new Map<string, { seller_id: string | null; product_id: string; at: string }>();

  function markSheet(name: string, rows: Array<Record<string, unknown>>) {
    sheetsQa[name] = { ...emptyQa(), rows: rows.length };
  }

  function bump(name: string, field: keyof SheetQa) {
    const q = sheetsQa[name] || emptyQa();
    q[field] += 1;
    sheetsQa[name] = q;
  }

  function key(city: string, product: string) {
    return `${city}|${product}`;
  }
  function addQty(city: string, product: string, d: number) {
    const k = key(city, product);
    qty.set(k, (qty.get(k) || 0) + d);
  }

  function noteDup(kind: string, extId: string) {
    if (!extId) return;
    const token = `${kind}:${extId}`;
    if (ext.has(token)) duplicates.push(extId);
    ext.add(token);
  }

  const opening = sheetRows(wb, SHEETS.opening);
  markSheet(SHEETS.opening, opening);
  counts.opening = opening.length;
  opening.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.opening, 'example');
      return;
    }
    const before = errors.length;
    const city = resolve(r['Склад_id'] ?? r.city_id, r['Склад'] ?? r.city, cities, 'city', SHEETS.opening, row, errors, gaps);
    const product = resolve(r['Товар_id'] ?? r.product_id, r['Товар'] ?? r.product, products, 'product', SHEETS.opening, row, errors, gaps);
    const q = num(r['Количество'] ?? r.qty);
    const u = num(r['Себестоимость'] ?? r.unit_cost);
    const at = parseAt(r['Дата'] ?? r.at) || '2026-10-14T19:00:00.000Z';
    const extId = str(r['Внешний_id'] ?? r.external_id);
    if (extId) noteDup('opening', extId);
    if (q == null || q < 0) errors.push({ sheet: SHEETS.opening, row, code: 'qty', message: 'Количество >= 0' });
    if (u == null || u < 0) errors.push({ sheet: SHEETS.opening, row, code: 'cost', message: 'Себестоимость обязательна, catalog не подставляется' });
    if (errors.length > before) bump(SHEETS.opening, 'errors');
    if (city && product && q != null && q >= 0 && u != null && u >= 0) {
      bump(SHEETS.opening, 'valid');
      addQty(city, product, q);
      ops.push({ kind: 'opening', at, product_id: product, qty: q, unit_cost: u, city_id: city, external_id: extId });
    }
  });

  const purchases = sheetRows(wb, SHEETS.purchases);
  markSheet(SHEETS.purchases, purchases);
  counts.purchases = purchases.length;
  purchases.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.purchases, 'example');
      return;
    }
    const before = errors.length;
    const city = resolve(r['Склад_id'] ?? r.city_id, r['Склад'] ?? r.city, cities, 'city', SHEETS.purchases, row, errors, gaps);
    const product = resolve(r['Товар_id'] ?? r.product_id, r['Товар'] ?? r.product, products, 'product', SHEETS.purchases, row, errors, gaps);
    const q = num(r['Количество'] ?? r.qty);
    const u = num(r['Цена_закупки'] ?? r.unit_cost);
    const inboundCombined = num(r['Карго_таможня'] ?? r.inbound);
    const cargo = num(r['Карго'] ?? r.cargo) || 0;
    const duty = num(r['Таможня'] ?? r.duty) || 0;
    const inbound = (inboundCombined && inboundCombined > 0 ? inboundCombined : 0) + cargo + duty;
    const at = parseAt(r['Дата'] ?? r.at);
    const extId = str(r['Внешний_id'] ?? r.external_id);
    const lotCode = str(r['Партия'] ?? r.lot_code);
    if (!extId) errors.push({ sheet: SHEETS.purchases, row, code: 'external_id', message: 'Внешний_id обязателен' });
    noteDup('purchase', extId);
    if (!at || !inPeriod(at)) errors.push({ sheet: SHEETS.purchases, row, code: 'date', message: 'Дата вне 15.10–14.11 Asia/Almaty' });
    if (q == null || q <= 0 || u == null || u < 0) errors.push({ sheet: SHEETS.purchases, row, code: 'qty_cost', message: 'Количество > 0 и цена закупки обязательны' });
    if (errors.length > before) bump(SHEETS.purchases, 'errors');
    if (city && product && q && q > 0 && u != null && u >= 0 && at) {
      bump(SHEETS.purchases, 'valid');
      addQty(city, product, q);
      ops.push({
        kind: 'purchase',
        at,
        product_id: product,
        qty: q,
        unit_cost: u,
        city_id: city,
        external_id: extId,
        lot_code: lotCode || null,
      });
      if (inbound > 0) ops.push({ kind: 'inbound', at, product_id: product, amount: inbound, external_id: extId });
    }
  });

  const transfers = sheetRows(wb, SHEETS.transfers);
  markSheet(SHEETS.transfers, transfers);
  counts.transfers = transfers.length;
  transfers.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.transfers, 'example');
      return;
    }
    const before = errors.length;
    const from = resolve(r['Откуда_id'] ?? r.from_city_id, r['Откуда'] ?? r.from_city, cities, 'city', SHEETS.transfers, row, errors, gaps);
    const to = resolve(r['Куда_id'] ?? r.to_city_id, r['Куда'] ?? r.to_city, cities, 'city', SHEETS.transfers, row, errors, gaps);
    const product = resolve(r['Товар_id'] ?? r.product_id, r['Товар'] ?? r.product, products, 'product', SHEETS.transfers, row, errors, gaps);
    const q = num(r['Количество'] ?? r.qty);
    const lost = num(r['Недостача'] ?? r.qty_lost) || 0;
    const at = parseAt(r['Дата'] ?? r.at);
    const extId = str(r['Внешний_id'] ?? r.external_id);
    if (!extId) errors.push({ sheet: SHEETS.transfers, row, code: 'external_id', message: 'Внешний_id обязателен' });
    noteDup('transfer', extId);
    if (!at || !inPeriod(at)) errors.push({ sheet: SHEETS.transfers, row, code: 'date', message: 'Дата вне периода' });
    if (from && to && from === to) errors.push({ sheet: SHEETS.transfers, row, code: 'cities', message: 'Склады должны отличаться' });
    if (q == null || q <= 0) errors.push({ sheet: SHEETS.transfers, row, code: 'qty', message: 'Количество > 0' });
    if (lost < 0 || (q != null && lost > q)) errors.push({ sheet: SHEETS.transfers, row, code: 'lost', message: 'Недостача 0…количество' });
    if (errors.length > before) bump(SHEETS.transfers, 'errors');
    if (from && to && product && q && q > 0 && at) {
      bump(SHEETS.transfers, 'valid');
      addQty(from, product, -q);
      addQty(to, product, q - lost);
      ops.push({
        kind: 'transfer',
        at,
        product_id: product,
        qty: q,
        qty_lost: lost,
        from_city_id: from,
        to_city_id: to,
        external_id: extId,
      });
      if (lost > 0) ops.push({ kind: 'loss', at, product_id: product, qty: lost, external_id: extId });
    }
  });

  const sales = sheetRows(wb, SHEETS.sales);
  markSheet(SHEETS.sales, sales);
  counts.sales = sales.length;
  let salesNeedCost = 0;
  sales.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.sales, 'example');
      return;
    }
    const before = errors.length;
    const city = resolve(r['Склад_id'] ?? r.city_id, r['Склад'] ?? r.city, cities, 'city', SHEETS.sales, row, errors, gaps);
    const product = resolve(r['Товар_id'] ?? r.product_id, r['Товар'] ?? r.product, products, 'product', SHEETS.sales, row, errors, gaps);
    const seller = resolve(r['Продавец_id'] ?? r.seller_id, r['Продавец'] ?? r.seller, sellers, 'seller', SHEETS.sales, row, errors, gaps);
    const q = num(r['Количество'] ?? r.qty);
    const price = num(r['Цена'] ?? r.price);
    const at = parseAt(r['Дата'] ?? r.at);
    const extId = str(r['Внешний_id'] ?? r.external_id);
    const pay = str(r['Оплата'] ?? r.payment_type).toLowerCase() || 'cash';
    if (!extId) errors.push({ sheet: SHEETS.sales, row, code: 'external_id', message: 'Внешний_id обязателен' });
    noteDup('sale', extId);
    if (extId) saleExt.add(extId);
    if (!at || !inPeriod(at)) errors.push({ sheet: SHEETS.sales, row, code: 'date', message: 'Дата/время продажи вне периода Asia/Almaty' });
    if (q == null || q <= 0) errors.push({ sheet: SHEETS.sales, row, code: 'qty', message: 'Количество > 0' });
    if (price == null || price < 0) errors.push({ sheet: SHEETS.sales, row, code: 'price', message: 'Цена на дату продажи обязательна' });
    if (!['cash', 'kaspi', 'card', 'transfer', 'debt'].includes(pay)) {
      errors.push({ sheet: SHEETS.sales, row, code: 'payment', message: 'Оплата: cash|kaspi|card|transfer|debt' });
    }
    if (pay === 'debt' && !str(r['Клиент_телефон'] ?? r.customer_phone)) {
      errors.push({ sheet: SHEETS.sales, row, code: 'phone', message: 'Для долга нужен Клиент_телефон' });
    }
    if (errors.length > before) bump(SHEETS.sales, 'errors');
    if (city && product && q && q > 0 && at) {
      bump(SHEETS.sales, 'valid');
      addQty(city, product, -q);
      if (extId) saleMeta.set(extId, { seller_id: seller, product_id: product, at });
      ops.push({
        kind: 'sale',
        at,
        product_id: product,
        qty: q,
        external_id: extId,
        seller_id: seller,
        city_id: city,
        price,
        payment_type: pay,
      });
      salesNeedCost += 1;
    }
  });

  const cancels = sheetRows(wb, SHEETS.cancels);
  markSheet(SHEETS.cancels, cancels);
  counts.cancels = cancels.length;
  cancels.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.cancels, 'example');
      return;
    }
    const before = errors.length;
    const saleId = str(r['Продажа_внешний_id'] ?? r.sale_external_id);
    const at = parseAt(r['Дата'] ?? r.at);
    const product = resolve(r['Товар_id'] ?? r.product_id, r['Товар'] ?? r.product, products, 'product', SHEETS.cancels, row, errors, gaps);
    const city = resolve(r['Склад_id'] ?? r.city_id, r['Склад'] ?? r.city, cities, 'city', SHEETS.cancels, row, errors, gaps);
    const q = num(r['Количество'] ?? r.qty);
    if (!saleId) errors.push({ sheet: SHEETS.cancels, row, code: 'sale', message: 'Продажа_внешний_id обязателен' });
    if (saleId && !saleExt.has(saleId)) errors.push({ sheet: SHEETS.cancels, row, code: 'sale_missing', message: `Продажа ${saleId} не найдена на листе Продажи` });
    if (!at) errors.push({ sheet: SHEETS.cancels, row, code: 'date', message: 'Дата отмены обязательна' });
    if (errors.length > before) bump(SHEETS.cancels, 'errors');
    if (city && product && q && q > 0 && at) {
      bump(SHEETS.cancels, 'valid');
      addQty(city, product, q);
      ops.push({ kind: 'cancel', at, product_id: product, qty: q, sale_external_id: saleId });
    }
  });

  const tariffRows = sheetRows(wb, SHEETS.tariffs);
  markSheet(SHEETS.tariffs, tariffRows);
  counts.tariffs = tariffRows.length;
  type Tariff = { plan: string; product_id: string; from: number; to: number };
  const tariffs: Tariff[] = [];
  tariffRows.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.tariffs, 'example');
      return;
    }
    const before = errors.length;
    const plan = str(r['План'] ?? r.plan).toUpperCase();
    const product = resolve(r['Товар_id'] ?? r.product_id, r['Товар'] ?? r.product, products, 'product', SHEETS.tariffs, row, errors, gaps);
    const rate = num(r['Ставка_₸'] ?? r.amount);
    const from = parseAt(r['Действует_с'] ?? r.effective_from);
    const to = parseAt(r['Действует_по'] ?? r.effective_to);
    if (!['A', 'B'].includes(plan)) errors.push({ sheet: SHEETS.tariffs, row, code: 'plan', message: 'План A или B' });
    if (rate == null || rate < 0) errors.push({ sheet: SHEETS.tariffs, row, code: 'rate', message: 'Ставка >= 0' });
    if (!from || !to) errors.push({ sheet: SHEETS.tariffs, row, code: 'date', message: 'Действует_с / Действует_по обязательны, Asia/Almaty' });
    if (from && to && new Date(to).getTime() <= new Date(from).getTime()) {
      errors.push({ sheet: SHEETS.tariffs, row, code: 'range', message: 'Интервал тарифа [с, по)' });
    }
    if (errors.length > before) bump(SHEETS.tariffs, 'errors');
    if (product && from && to && ['A', 'B'].includes(plan)) {
      bump(SHEETS.tariffs, 'valid');
      tariffs.push({ plan, product_id: product, from: new Date(from).getTime(), to: new Date(to).getTime() });
    }
  });

  const assignRows = sheetRows(wb, SHEETS.assigns);
  markSheet(SHEETS.assigns, assignRows);
  counts.assigns = assignRows.length;
  type Assign = { seller_id: string; plan: string; from: number; to: number };
  const assigns: Assign[] = [];
  assignRows.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.assigns, 'example');
      return;
    }
    const before = errors.length;
    const seller = resolve(r['Продавец_id'] ?? r.seller_id, r['Продавец'] ?? r.seller, sellers, 'seller', SHEETS.assigns, row, errors, gaps);
    const plan = str(r['План'] ?? r.plan).toUpperCase();
    const from = parseAt(r['Действует_с'] ?? r.effective_from);
    const to = parseAt(r['Действует_по'] ?? r.effective_to);
    if (!['A', 'B'].includes(plan)) errors.push({ sheet: SHEETS.assigns, row, code: 'plan', message: 'План A или B' });
    if (!from || !to) errors.push({ sheet: SHEETS.assigns, row, code: 'date', message: 'Период назначения обязателен' });
    if (errors.length > before) bump(SHEETS.assigns, 'errors');
    if (seller && from && to && ['A', 'B'].includes(plan)) {
      bump(SHEETS.assigns, 'valid');
      assigns.push({ seller_id: seller, plan, from: new Date(from).getTime(), to: new Date(to).getTime() });
    }
  });

  const expenseRows = sheetRows(wb, SHEETS.expenses);
  markSheet(SHEETS.expenses, expenseRows);
  counts.expenses = expenseRows.length;
  expenseRows.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.expenses, 'example');
      return;
    }
    const before = errors.length;
    const cat = str(r['Категория'] ?? r.category);
    const amt = num(r['Сумма'] ?? r.amount);
    const extId = str(r['Внешний_id'] ?? r.external_id);
    const at = parseAt(r['Дата'] ?? r.at);
    const pStart = parseAt(r['Период_с'] ?? r.period_start);
    const pEnd = parseAt(r['Период_по'] ?? r.period_end);
    if (!extId) errors.push({ sheet: SHEETS.expenses, row, code: 'external_id', message: 'Внешний_id обязателен' });
    noteDup('expense', extId);
    if (cat === 'seller_payout') errors.push({ sheet: SHEETS.expenses, row, code: 'payout', message: 'Выплаты нельзя класть в расходы' });
    if (cat && !EXPENSE_CATEGORIES.includes(cat as (typeof EXPENSE_CATEGORIES)[number])) {
      errors.push({ sheet: SHEETS.expenses, row, code: 'category', message: `Категория: ${EXPENSE_CATEGORIES.join('|')}` });
    }
    if (amt == null || amt <= 0) errors.push({ sheet: SHEETS.expenses, row, code: 'amount', message: 'Сумма > 0' });
    if (!at) errors.push({ sheet: SHEETS.expenses, row, code: 'date', message: 'Дата расхода обязательна' });
    if ((pStart && !pEnd) || (!pStart && pEnd)) {
      errors.push({ sheet: SHEETS.expenses, row, code: 'prepaid', message: 'Prepaid: заполните Период_с и Период_по' });
    }
    if (cat === 'cargo_customs' && !str(r['Партия'] ?? r.lot_code)) {
      errors.push({
        sheet: SHEETS.expenses,
        row,
        code: 'capitalized',
        message: 'Карго/таможня без Партия уйдёт в opex повторно. Укажите партию или оставьте сумму только в Закупках',
      });
    }
    if (errors.length > before) bump(SHEETS.expenses, 'errors');
    else bump(SHEETS.expenses, 'valid');
  });

  const payoutRows = sheetRows(wb, SHEETS.payouts);
  markSheet(SHEETS.payouts, payoutRows);
  counts.payouts = payoutRows.length;
  payoutRows.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.payouts, 'example');
      return;
    }
    const before = errors.length;
    const extId = str(r['Внешний_id'] ?? r.external_id);
    const kind = str(r['Тип'] ?? r.kind).toLowerCase();
    const amt = num(r['Сумма'] ?? r.amount);
    const seller = resolve(r['Продавец_id'] ?? r.seller_id, r['Продавец'] ?? r.seller, sellers, 'seller', SHEETS.payouts, row, errors, gaps);
    if (!extId) errors.push({ sheet: SHEETS.payouts, row, code: 'external_id', message: 'Внешний_id обязателен' });
    noteDup('payout', extId);
    if (!['payout', 'advance'].includes(kind)) errors.push({ sheet: SHEETS.payouts, row, code: 'kind', message: 'Тип payout|advance' });
    if (amt == null || amt <= 0) errors.push({ sheet: SHEETS.payouts, row, code: 'amount', message: 'Сумма > 0' });
    if (!seller) errors.push({ sheet: SHEETS.payouts, row, code: 'seller', message: 'Продавец обязателен' });
    if (errors.length > before) bump(SHEETS.payouts, 'errors');
    else bump(SHEETS.payouts, 'valid');
  });

  const paymentRows = sheetRows(wb, SHEETS.payments);
  markSheet(SHEETS.payments, paymentRows);
  counts.payments = paymentRows.length;
  paymentRows.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.payments, 'example');
      return;
    }
    const before = errors.length;
    const extId = str(r['Внешний_id'] ?? r.external_id);
    const saleId = str(r['Продажа_внешний_id'] ?? r.sale_external_id);
    const amt = num(r['Сумма'] ?? r.amount);
    const at = parseAt(r['Дата'] ?? r.at);
    if (!extId) errors.push({ sheet: SHEETS.payments, row, code: 'external_id', message: 'Внешний_id обязателен' });
    noteDup('payment', extId);
    if (!saleId || !saleExt.has(saleId)) errors.push({ sheet: SHEETS.payments, row, code: 'sale', message: 'Оплата ссылается на неизвестную продажу' });
    if (amt == null || amt <= 0) errors.push({ sheet: SHEETS.payments, row, code: 'amount', message: 'Сумма > 0' });
    if (!at) errors.push({ sheet: SHEETS.payments, row, code: 'date', message: 'Дата оплаты обязательна (Cash In = факт денег)' });
    if (errors.length > before) bump(SHEETS.payments, 'errors');
    else bump(SHEETS.payments, 'valid');
  });

  const actualRows = sheetRows(wb, SHEETS.actual);
  markSheet(SHEETS.actual, actualRows);
  counts.actual = actualRows.length;
  actualRows.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.actual, 'example');
      return;
    }
    const before = errors.length;
    const city = resolve(r['Склад_id'] ?? r.city_id, r['Склад'] ?? r.city, cities, 'city', SHEETS.actual, row, errors, gaps);
    const product = resolve(r['Товар_id'] ?? r.product_id, r['Товар'] ?? r.product, products, 'product', SHEETS.actual, row, errors, gaps);
    const q = num(r['Количество'] ?? r.qty);
    if (q == null) errors.push({ sheet: SHEETS.actual, row, code: 'qty', message: 'Фактический остаток обязателен' });
    if (errors.length > before) bump(SHEETS.actual, 'errors');
    if (city && product && q != null) {
      bump(SHEETS.actual, 'valid');
      actual.set(key(city, product), q);
    }
  });

  const endingRows = sheetRows(wb, SHEETS.ending);
  markSheet(SHEETS.ending, endingRows);
  counts.ending = endingRows.length;
  const endingByProduct = new Set<string>();
  endingRows.forEach((r, i) => {
    const row = i + 2;
    if (isExampleRow(r)) {
      bump(SHEETS.ending, 'example');
      return;
    }
    const before = errors.length;
    const product = resolve(r['Товар_id'] ?? r.product_id, r['Товар'] ?? r.product, products, 'product', SHEETS.ending, row, errors, gaps);
    const u = num(r['WAC'] ?? r.unit_cost);
    if (u == null || u < 0) errors.push({ sheet: SHEETS.ending, row, code: 'wac', message: 'WAC_окончание: подтверждённая себестоимость обязательна' });
    if (errors.length > before) bump(SHEETS.ending, 'errors');
    if (product && u != null && u >= 0) {
      bump(SHEETS.ending, 'valid');
      endingByProduct.add(product);
    }
  });

  const recon: ReconRow[] = [];
  const keys = new Set([...qty.keys(), ...actual.keys()]);
  for (const k of keys) {
    const [city_id, product_id] = k.split('|');
    const calculated = qty.has(k) ? qty.get(k)! : null;
    const act = actual.has(k) ? actual.get(k)! : null;
    const insufficient = calculated == null || act == null;
    const delta = insufficient ? null : act - calculated;
    recon.push({
      city_id,
      city_name: names.city.get(city_id) || city_id,
      product_id,
      product_name: names.product.get(product_id) || product_id,
      calculated,
      actual: act,
      delta,
      delta_value: null,
      unit_cost: null,
      status: insufficient ? 'insufficient' : delta === 0 ? 'ok' : 'mismatch',
    });
  }

  const negativeStock: HistQa['negativeStock'] = [];
  for (const [k, q] of qty) {
    if (q < -0.0005) {
      const [city_id, product_id] = k.split('|');
      negativeStock.push({ city_id, product_id, qty: q });
      errors.push({
        sheet: SHEETS.actual,
        row: 0,
        code: 'negative',
        message: `Отрицательный расчётный остаток ${names.city.get(city_id)} / ${names.product.get(product_id)} = ${q}`,
      });
    }
  }

  const missingTariffs: HistPreview['missingTariffs'] = [];
  for (const [extId, meta] of saleMeta) {
    if (!meta.seller_id) {
      missingTariffs.push({ seller_id: '', product_id: meta.product_id, at: meta.at });
      continue;
    }
    const t = new Date(meta.at).getTime();
    const asg = assigns.find((a) => a.seller_id === meta.seller_id && t >= a.from && t < a.to);
    if (!asg) {
      missingTariffs.push({ seller_id: meta.seller_id, product_id: meta.product_id, at: meta.at });
      continue;
    }
    const rate = tariffs.find((x) => x.plan === asg.plan && x.product_id === meta.product_id && t >= x.from && t < x.to);
    if (!rate) missingTariffs.push({ seller_id: meta.seller_id, product_id: meta.product_id, at: meta.at });
    void extId;
  }

  const productsTouched = new Set(ops.map((o) => String(o.product_id || '')).filter(Boolean));
  let endingWacMissing = 0;
  for (const pid of productsTouched) {
    if (!endingByProduct.has(pid)) endingWacMissing += 1;
  }

  ops.sort((a, b) => String(a.at).localeCompare(String(b.at)));

  const reasons: string[] = [];
  if (errors.length) reasons.push('есть ошибки строк');
  if (duplicates.length) reasons.push('дубли внешних id');
  if (gaps.length) reasons.push('нет товаров/складов/продавцов');
  if (negativeStock.length) reasons.push('отрицательные остатки');
  if (missingTariffs.length) reasons.push('нет тарифа на дату продажи');
  if (recon.some((r) => r.status === 'mismatch')) reasons.push('расхождение складов расчёт vs факт');
  if (recon.some((r) => r.status === 'insufficient') && actualRows.some((r) => !isExampleRow(r))) {
    reasons.push('неполная инвентаризация на дату сверки');
  }
  if (endingWacMissing > 0 && salesNeedCost > 0) reasons.push('нет подтверждённого WAC_окончание по затронутым товарам');

  const qa: HistQa = {
    blocked: reasons.length > 0,
    reasons,
    sheets: sheetsQa,
    negativeStock,
    unconfirmedCost: salesNeedCost,
    endingWacRows: endingByProduct.size,
    endingWacMissing,
  };

  return {
    period: { from: HIST_PERIOD.from, to: HIST_PERIOD.to },
    counts,
    errors,
    duplicates: [...new Set(duplicates)],
    missingTariffs,
    mappingGaps: gaps,
    ops,
    recon,
    salesNeedCost,
    qa,
  };
}

export function errorReportWorkbook(preview: HistPreview): ArrayBuffer {
  const wb = XLSX.utils.book_new();
  XLSX.utils.book_append_sheet(
    wb,
    XLSX.utils.json_to_sheet(preview.errors.map((e) => ({ Лист: e.sheet, Строка: e.row, Код: e.code, Ошибка: e.message }))),
    'Ошибки'
  );
  XLSX.utils.book_append_sheet(
    wb,
    XLSX.utils.json_to_sheet(
      preview.recon.map((r) => ({
        Склад: r.city_name,
        Товар: r.product_name,
        Расчёт: r.calculated ?? 'Недостаточно данных',
        Факт: r.actual ?? 'Недостаточно данных',
        Разница: r.delta ?? 'Недостаточно данных',
        Стоимость_разницы: r.delta_value ?? 'Недостаточно данных',
        Статус: r.status,
      }))
    ),
    'Сверка'
  );
  XLSX.utils.book_append_sheet(
    wb,
    XLSX.utils.json_to_sheet(
      Object.entries(preview.qa.sheets).map(([sheet, q]) => ({
        Лист: sheet,
        Строк: q.rows,
        Пример: q.example,
        Корректных: q.valid,
        С_ошибкой: q.errors,
      }))
    ),
    'QA'
  );
  XLSX.utils.book_append_sheet(
    wb,
    XLSX.utils.json_to_sheet(
      preview.missingTariffs.map((m) => ({ Продавец: m.seller_id, Товар: m.product_id, Дата: m.at }))
    ),
    'Нет_тарифа'
  );
  XLSX.utils.book_append_sheet(
    wb,
    XLSX.utils.aoa_to_sheet([
      ['BLOCKED', preview.qa.blocked ? 'да' : 'нет'],
      ['Причины', preview.qa.reasons.join('; ') || 'нет'],
      ['Дубли', preview.duplicates.join(', ') || 'нет'],
      ['Продаж без себестоимости', preview.qa.unconfirmedCost],
      ['Нет WAC_окончание', preview.qa.endingWacMissing],
      ['Правило', 'Ошибки не исправляются автоматически'],
    ]),
    'Итог'
  );
  return XLSX.write(wb, { type: 'array', bookType: 'xlsx' }) as ArrayBuffer;
}

export function downloadBuffer(buf: ArrayBuffer, name: string) {
  const blob = new Blob([buf], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  a.click();
  URL.revokeObjectURL(url);
}
