/**
 * Read-only assistant aggregates. Reuses operational stats, Cash In, and seller_ledger RPCs.
 * Does not invent formulas. Results are aggregates only — not full table dumps.
 */
import type { SupabaseClient } from '@supabase/supabase-js';
import {
  isOperationalSalesInRange,
  sumOperationalSalesInRange,
  type OrderForAccounting,
} from '@/lib/accounting';
import { resolvePeriod, type StatsPeriodPreset } from '@/lib/adminStats';
import { adminDashboardAvgCheck } from '@/lib/adminDashboardView';
import { addDaysYmd, getTodayLocalISO, startOfMonthYmd } from '@/lib/datetime';
import { buildCashInReport, type OrderPaymentRow } from '@/lib/financeCashIn';
import { ASSISTANT_INFO_ORDER_MAX } from '@/lib/assistant/limits';
import { SELLER_BALANCE } from '@/lib/sellerCommission';

export const ASSISTANT_TZ = 'Asia/Almaty';

const INFO_PAGE = 500;
const PRESETS = new Set<StatsPeriodPreset>([
  'today',
  'yesterday',
  'last7',
  'last30',
  'thisMonth',
  'lastMonth',
  'custom',
]);

const MONTH_INDEX: Array<{ re: RegExp; month: number }> = [
  { re: /январ/i, month: 1 },
  { re: /ақпан|феврал/i, month: 2 },
  { re: /наурыз|\bмарт/i, month: 3 },
  { re: /сәуір|апрел/i, month: 4 },
  { re: /мамыр|\bмай\b/i, month: 5 },
  { re: /маусым|июн/i, month: 6 },
  { re: /шілде|июл/i, month: 7 },
  { re: /тамыз|август/i, month: 8 },
  { re: /қыркүйек|сентябр/i, month: 9 },
  { re: /қазан|октябр/i, month: 10 },
  { re: /қараша|ноябр/i, month: 11 },
  { re: /желтоқсан|декабр/i, month: 12 },
];

function money(n: number): number {
  return Number(n.toFixed(2));
}

function ymdOk(s: string): boolean {
  return /^\d{4}-\d{2}-\d{2}$/.test(s);
}

function endOfMonthYmd(ymd: string): string {
  const start = startOfMonthYmd(ymd);
  const nextStart = startOfMonthYmd(addDaysYmd(start, 32));
  return addDaysYmd(nextStart, -1);
}

function namedMonthSpan(month: number, today: string): { fromYmd: string; toYmd: string } {
  const year = Number(today.slice(0, 4));
  const curM = Number(today.slice(5, 7));
  const y = month > curM ? year - 1 : year;
  const fromYmd = `${y}-${String(month).padStart(2, '0')}-01`;
  const toYmd = y === year && month === curM ? today : endOfMonthYmd(fromYmd);
  return { fromYmd, toYmd };
}

export type ParsedInfoPeriod = {
  preset: StatsPeriodPreset;
  fromYmd: string;
  toYmd: string;
};

/** Deterministic period from RU/KZ chat text. Used by tests; the model still fills tool args. */
export function parseInfoPeriod(text: string, todayYmd?: string): ParsedInfoPeriod | null {
  const today = todayYmd || getTodayLocalISO(ASSISTANT_TZ);
  const raw = text.replace(/\u00a0/g, ' ').trim();
  if (!raw) return null;

  const isoSpan = raw.match(/(\d{4}-\d{2}-\d{2})\s*(?:[-–—]|по|to)\s*(\d{4}-\d{2}-\d{2})/i);
  if (isoSpan) return { preset: 'custom', fromYmd: isoSpan[1], toYmd: isoSpan[2] };
  const dmySpan = raw.match(
    /(\d{1,2}[./]\d{1,2}[./]\d{4})\s*(?:[-–—]|по)\s*(\d{1,2}[./]\d{1,2}[./]\d{4})/
  );
  if (dmySpan) {
    const a = dmyToYmd(dmySpan[1]);
    const b = dmyToYmd(dmySpan[2]);
    if (a && b) return { preset: 'custom', fromYmd: a, toYmd: b };
  }

  if (/(позавчера|алдыңғы\s+күннен\s+бұрын)/i.test(raw)) {
    const d = addDaysYmd(today, -2);
    return { preset: 'custom', fromYmd: d, toYmd: d };
  }
  if (/(вчера|кеше|\byesterday\b)/i.test(raw)) {
    const spec = resolvePeriod('yesterday', undefined, undefined, today);
    return spec ? { preset: spec.preset, fromYmd: spec.fromYmd, toYmd: spec.toYmd } : null;
  }
  if (/(сегодня|бүгін|\btoday\b)/i.test(raw)) {
    const spec = resolvePeriod('today', undefined, undefined, today);
    return spec ? { preset: spec.preset, fromYmd: spec.fromYmd, toYmd: spec.toYmd } : null;
  }
  if (/(прошл(?:ый|ом)\s+месяц|өткен\s+ай)/i.test(raw)) {
    const spec = resolvePeriod('lastMonth', undefined, undefined, today);
    return spec ? { preset: spec.preset, fromYmd: spec.fromYmd, toYmd: spec.toYmd } : null;
  }
  if (/(этот\s+месяц|осы\s+ай|за\s+месяц)/i.test(raw)) {
    const spec = resolvePeriod('thisMonth', undefined, undefined, today);
    return spec ? { preset: spec.preset, fromYmd: spec.fromYmd, toYmd: spec.toYmd } : null;
  }
  for (const row of MONTH_INDEX) {
    if (row.re.test(raw)) {
      const span = namedMonthSpan(row.month, today);
      return { preset: 'custom', fromYmd: span.fromYmd, toYmd: span.toYmd };
    }
  }
  if (/(за\s+30\s+дн|last\s*30)/i.test(raw)) {
    const spec = resolvePeriod('last30', undefined, undefined, today);
    return spec ? { preset: spec.preset, fromYmd: spec.fromYmd, toYmd: spec.toYmd } : null;
  }
  if (/(за\s+недел|осы\s+апта|this\s+week|за\s+7\s+дн|last\s*7)/i.test(raw)) {
    const spec = resolvePeriod('last7', undefined, undefined, today);
    return spec ? { preset: spec.preset, fromYmd: spec.fromYmd, toYmd: spec.toYmd } : null;
  }
  return null;
}

function dmyToYmd(s: string): string | null {
  const m = s.trim().match(/^(\d{1,2})[./](\d{1,2})[./](\d{4})$/);
  if (!m) return null;
  return `${m[3]}-${m[2].padStart(2, '0')}-${m[1].padStart(2, '0')}`;
}

export function coerceToolPeriod(args: Record<string, unknown>, todayYmd?: string): ParsedInfoPeriod | { error: string } {
  const today = todayYmd || getTodayLocalISO(ASSISTANT_TZ);
  const period = String(args.period || '').trim();
  const fromYmd = String(args.from_ymd || '').trim();
  const toYmd = String(args.to_ymd || '').trim();
  if (ymdOk(fromYmd) && ymdOk(toYmd)) {
    if (fromYmd > toYmd) return { error: 'invalid_period' };
    const days =
      (Date.parse(`${toYmd}T00:00:00+05:00`) - Date.parse(`${fromYmd}T00:00:00+05:00`)) / 86400000;
    if (days > 366) return { error: 'period_too_long' };
    return { preset: 'custom', fromYmd, toYmd };
  }
  const monthMatch = period.match(/^(\d{4})-(\d{2})$/);
  if (monthMatch) {
    const from = `${monthMatch[1]}-${monthMatch[2]}-01`;
    const toYmdOut =
      monthMatch[1] === today.slice(0, 4) && Number(monthMatch[2]) === Number(today.slice(5, 7))
        ? today
        : endOfMonthYmd(from);
    return { preset: 'custom', fromYmd: from, toYmd: toYmdOut };
  }
  const preset = (PRESETS.has(period as StatsPeriodPreset) ? period : '') as StatsPeriodPreset | '';
  if (preset && preset !== 'custom') {
    const spec = resolvePeriod(preset, undefined, undefined, today);
    if (!spec) return { error: 'invalid_period' };
    return { preset: spec.preset, fromYmd: spec.fromYmd, toYmd: spec.toYmd };
  }
  return { error: 'period_required' };
}

export function normalizePaymentMethodQuery(raw: string): 'kaspi' | 'cash' | 'transfer' | '' {
  const s = raw.trim().toLowerCase();
  if (!s) return '';
  if (/kaspi|каспи/.test(s)) return 'kaspi';
  if (/cash|нал|қолма|налич/.test(s)) return 'cash';
  if (/transfer|перевод|карта/.test(s)) return 'transfer';
  return '';
}

type Named = { id: string; name: string };

function matchNames(all: Named[], query: string): { matches: Named[]; error?: Record<string, unknown> } {
  const q = query.trim().toLowerCase();
  if (!q) return { matches: [] };
  const exact = all.filter((x) => x.name.toLowerCase() === q);
  if (exact.length === 1) return { matches: exact };
  const matches = all.filter((x) => x.name.toLowerCase().includes(q));
  if (matches.length === 0) return { matches: [], error: { error: 'not_found', query } };
  if (matches.length === 1) return { matches };
  return {
    matches,
    error: {
      error: 'ambiguous',
      query,
      matches: matches.slice(0, 15).map((x) => x.name),
      hint: 'Уточните имя — совпадений несколько.',
    },
  };
}

async function loadCities(db: SupabaseClient): Promise<Named[]> {
  const { data, error } = await db.from('cities').select('id, name, is_active').order('name');
  if (error) throw new Error(error.message);
  return (data || [])
    .filter((c) => c.is_active !== false)
    .map((c) => ({ id: c.id as string, name: String(c.name || '') }));
}

async function loadSellers(db: SupabaseClient): Promise<Named[]> {
  const { data, error } = await db
    .from('profiles')
    .select('id, display_name, role, is_active')
    .eq('role', 'seller')
    .order('display_name');
  if (error) throw new Error(error.message);
  return (data || [])
    .filter((p) => p.is_active !== false)
    .map((p) => ({ id: p.id as string, name: String(p.display_name || '') }));
}

const ORDER_SELECT =
  'id, seller_id, total_sum, city_id, created_at, sold_at, status, payment_type, is_preorder, preorder_status, fulfilled_at, is_debt, debt_status, debt_paid_at';

async function fetchPaged<T extends { id?: string | null }>(
  apply: (from: number, to: number) => PromiseLike<{ data: T[] | null; error: { message: string } | null }>
): Promise<{ rows: T[]; truncated: boolean }> {
  const rows: T[] = [];
  let from = 0;
  let truncated = false;
  while (from < ASSISTANT_INFO_ORDER_MAX) {
    const to = Math.min(from + INFO_PAGE - 1, ASSISTANT_INFO_ORDER_MAX - 1);
    const { data, error } = await apply(from, to);
    if (error) throw new Error(error.message);
    const chunk = data || [];
    rows.push(...chunk);
    if (chunk.length < INFO_PAGE) break;
    from += INFO_PAGE;
    if (from >= ASSISTANT_INFO_ORDER_MAX) {
      truncated = true;
      break;
    }
  }
  return { rows, truncated };
}

async function fetchOrdersWindow(db: SupabaseClient, range: { from: Date; toNext: Date }) {
  const fromISO = range.from.toISOString();
  const toNextISO = range.toNext.toISOString();
  const run = (column: 'created_at' | 'sold_at' | 'fulfilled_at' | 'debt_paid_at') =>
    fetchPaged<OrderForAccounting & { id?: string; seller_id?: string | null; city_id?: string | null }>((from, to) =>
      db
        .from('orders')
        .select(ORDER_SELECT)
        .gte(column, fromISO)
        .lt(column, toNextISO)
        .order('id', { ascending: true })
        .range(from, to)
    );
  const [created, sold, fulfilled, debtPaid] = await Promise.all([
    run('created_at'),
    run('sold_at'),
    run('fulfilled_at'),
    run('debt_paid_at'),
  ]);
  const seen = new Set<string>();
  const orders: Array<OrderForAccounting & { seller_id?: string | null; city_id?: string | null }> = [];
  for (const row of [...created.rows, ...sold.rows, ...fulfilled.rows, ...debtPaid.rows]) {
    const id = row.id ? String(row.id) : '';
    if (id) {
      if (seen.has(id)) continue;
      seen.add(id);
    }
    orders.push(row);
  }
  return {
    orders,
    truncated: created.truncated || sold.truncated || fulfilled.truncated || debtPaid.truncated,
  };
}

type ScopeOk = { city: Named | null; seller: Named | null };

async function resolveScope(
  db: SupabaseClient,
  args: Record<string, unknown>
): Promise<ScopeOk | Record<string, unknown>> {
  const cityQuery = String(args.city_query || '').trim();
  const sellerQuery = String(args.seller_query || '').trim();
  const cities = await loadCities(db);
  const sellers = await loadSellers(db);
  let city: Named | null = null;
  let seller: Named | null = null;
  if (cityQuery) {
    const hit = matchNames(cities, cityQuery);
    if (hit.error) return hit.error;
    city = hit.matches[0];
  }
  if (sellerQuery) {
    const hit = matchNames(sellers, sellerQuery);
    if (hit.error) return hit.error;
    seller = hit.matches[0];
  }
  return { city, seller };
}

function isScopeOk(value: ScopeOk | Record<string, unknown>): value is ScopeOk {
  return value != null && 'city' in value && 'seller' in value && !('error' in value);
}

export async function getSalesForPeriod(db: SupabaseClient, args: Record<string, unknown>) {
  const period = coerceToolPeriod(args);
  if ('error' in period) return period;
  const spec = resolvePeriod('custom', period.fromYmd, period.toYmd);
  if (!spec) return { error: 'invalid_period' };
  const scope = await resolveScope(db, args);
  if (!isScopeOk(scope)) return scope;
  const fetched = await fetchOrdersWindow(db, spec.range);
  let orders = fetched.orders;
  if (scope.city) orders = orders.filter((o) => o.city_id === scope.city?.id);
  if (scope.seller) orders = orders.filter((o) => o.seller_id === scope.seller?.id);
  const revenue = money(sumOperationalSalesInRange(orders, spec.range));
  const orderCount = orders.filter((o) => isOperationalSalesInRange(o, spec.range)).length;
  const avgCheck = money(adminDashboardAvgCheck(revenue, orderCount));
  return {
    meaning: 'operational_sales_not_cash_in_not_accounting',
    tz: ASSISTANT_TZ,
    period: period.preset,
    from_ymd: spec.fromYmd,
    to_ymd: spec.toYmd,
    city: scope.city?.name || null,
    seller: scope.seller?.name || null,
    revenue,
    order_count: orderCount,
    avg_check: avgCheck,
    truncated: fetched.truncated,
    hint: 'Оперативные продажи /admin/stats: отменённые не входят; долг — только после полного погашения; оплаченный предзаказ — дата confirm, не выдачи. Не путать с Cash In и бухгалтерской реализацией.',
  };
}

export async function getCashInForPeriod(db: SupabaseClient, args: Record<string, unknown>) {
  const period = coerceToolPeriod(args);
  if ('error' in period) return period;
  const spec = resolvePeriod('custom', period.fromYmd, period.toYmd);
  if (!spec) return { error: 'invalid_period' };
  const scope = await resolveScope(db, args);
  if (!isScopeOk(scope)) return scope;
  const method = normalizePaymentMethodQuery(String(args.method || ''));
  const fetched = await fetchOrdersWindow(db, spec.range);
  const payPage = await fetchPaged<OrderPaymentRow>((from, to) =>
    db
      .from('order_payments')
      .select('id, order_id, paid_at, amount, method, kind')
      .gte('paid_at', spec.range.from.toISOString())
      .lt('paid_at', spec.range.toNext.toISOString())
      .order('paid_at', { ascending: true })
      .range(from, to)
  );
  let orders = fetched.orders;
  if (scope.city) orders = orders.filter((o) => o.city_id === scope.city?.id);
  if (scope.seller) orders = orders.filter((o) => o.seller_id === scope.seller?.id);
  const allowed = new Set(orders.map((o) => String(o.id || '')).filter(Boolean));
  const payments = payPage.rows.filter((p) => {
    if (scope.city || scope.seller) {
      if (!allowed.has(p.order_id)) return false;
    }
    if (!method) return true;
    return String(p.method || '').toLowerCase() === method;
  });
  const report = buildCashInReport(orders, spec.range, payments);
  const byMethodMap = new Map<string, { amount: number; count: number }>();
  let receipts = 0;
  let refunds = 0;
  for (const p of report.payments) {
    const key = String(p.method || 'unknown');
    const cur = byMethodMap.get(key) || { amount: 0, count: 0 };
    cur.amount = money(cur.amount + p.amount);
    cur.count += 1;
    byMethodMap.set(key, cur);
    if (p.amount >= 0) receipts = money(receipts + p.amount);
    else refunds = money(refunds + p.amount);
  }
  return {
    meaning: 'cash_in_order_payments_not_sales_not_seller_remittance',
    tz: ASSISTANT_TZ,
    period: period.preset,
    from_ymd: spec.fromYmd,
    to_ymd: spec.toYmd,
    city: scope.city?.name || null,
    seller: scope.seller?.name || null,
    method: method || null,
    cash_in: report.cashIn,
    payment_count: report.cashInCount,
    receipts,
    refunds,
    by_method: [...byMethodMap.entries()].map(([m, v]) => ({ method: m, amount: v.amount, count: v.count })),
    quality: report.quality,
    truncated: fetched.truncated || payPage.truncated,
    hint: 'Cash In = журнал order_payments за период (включая частичные погашения, refunds и оплату предзаказа при confirm). Не продажи, не бухгалтерская реализация, не сдача денег продавцом.',
  };
}

export async function getSellerBalanceInfo(db: SupabaseClient, args: Record<string, unknown>) {
  const sellerQuery = String(args.seller_query || '').trim();
  if (!sellerQuery) return { error: 'seller_required', hint: 'Укажите продавца.' };
  const sellers = await loadSellers(db);
  const hit = matchNames(sellers, sellerQuery);
  if (hit.error) return hit.error;
  const seller = hit.matches[0];
  const { data, error } = await db.rpc(SELLER_BALANCE, { p_seller_id: seller.id });
  if (error) {
    if (/permission|staff|not allowed|forbidden/i.test(error.message)) {
      return { error: 'forbidden', message: 'Нет права смотреть баланс продавца.' };
    }
    throw new Error(error.message);
  }
  const row = (data && typeof data === 'object' ? data : {}) as Record<string, unknown>;
  const num = (k: string) => {
    const n = Number(row[k]);
    return Number.isFinite(n) ? money(n) : 0;
  };
  return {
    meaning: 'seller_ledger_not_customer_debt_not_cash_in',
    seller: seller.name,
    accrued_commission: num('accrued'),
    reversed: num('reversed'),
    cash_payouts: num('paid'),
    cash_advances: num('advances'),
    goods: num('goods'),
    adjustments: num('adjustments'),
    balance: num('balance'),
    hint: 'balance — текущий остаток seller_ledger. accrued_commission — начисления. cash_payouts — сдача денег. Не клиентский долг и не Cash In. Положительный остаток не смешивать с «должна сдать».',
  };
}
