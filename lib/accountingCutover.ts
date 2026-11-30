import type { SupabaseClient } from '@supabase/supabase-js';

export const ACCOUNTING_CUTOVER_GET_RPC = 'get_accounting_cutover' as const;
export const ACCOUNTING_CUTOVER_SET_RPC = 'set_accounting_cutover' as const;

export type OperationsMode = 'legacy' | 'setup' | 'active';

export type AccountingCutover = {
  cutover_at: string | null;
  locked: boolean;
  can_edit: boolean;
  operations_mode?: OperationsMode;
  operational_allowed?: boolean;
  operations_activated_at?: string | null;
  setup_ack?: Record<string, unknown>;
};

export type SaleClass = 'historical' | 'operational';

export function emptyCutover(): AccountingCutover {
  return { cutover_at: null, locked: false, can_edit: true };
}

export function parseCutoverPayload(raw: unknown): AccountingCutover {
  const empty = emptyCutover();
  let value: unknown = raw;
  if (typeof value === 'string') {
    try {
      value = JSON.parse(value);
    } catch {
      return empty;
    }
  }
  if (!value || typeof value !== 'object') return empty;
  const row = value as {
    cutover_at?: unknown;
    locked?: unknown;
    can_edit?: unknown;
    operations_mode?: unknown;
    operational_allowed?: unknown;
    operations_activated_at?: unknown;
    setup_ack?: unknown;
  };
  const cutover_at =
    typeof row.cutover_at === 'string' && row.cutover_at.trim() ? row.cutover_at : null;
  const modeRaw = String(row.operations_mode || 'legacy');
  const operations_mode: OperationsMode =
    modeRaw === 'setup' || modeRaw === 'active' || modeRaw === 'legacy' ? modeRaw : 'legacy';
  return {
    cutover_at,
    locked: row.locked === true,
    can_edit: row.can_edit !== false,
    operations_mode,
    operational_allowed: row.operational_allowed !== false,
    operations_activated_at:
      typeof row.operations_activated_at === 'string' ? row.operations_activated_at : null,
    setup_ack: row.setup_ack && typeof row.setup_ack === 'object' ? (row.setup_ack as Record<string, unknown>) : {},
  };
}

export async function loadAccountingCutover(db: SupabaseClient): Promise<AccountingCutover> {
  const { data, error } = await db.rpc(ACCOUNTING_CUTOVER_GET_RPC);
  if (error) {
    if (/get_accounting_cutover|schema cache|does not exist/i.test(error.message)) return emptyCutover();
    throw new Error(error.message);
  }
  return parseCutoverPayload(data);
}

/** Compare Almaty calendar sale date to cutover instant. Missing date → operational. */
export function classifyConfirmedSaleYmd(saleYmd: string | null | undefined, cutoverAt: string | null): SaleClass {
  const ymd = String(saleYmd || '').trim();
  if (!ymd || !cutoverAt) return 'operational';
  const sale = Date.parse(`${ymd}T00:00:00+05:00`);
  const cut = Date.parse(cutoverAt);
  if (!Number.isFinite(sale) || !Number.isFinite(cut)) return 'operational';
  return sale < cut ? 'historical' : 'operational';
}

export function saleAtIsoFromYmd(ymd: string): string {
  return `${ymd}T00:00:00+05:00`;
}

export const HISTORICAL_STOCK_WARNING =
  'Исторический заказ. Текущие складские остатки и финансовые балансы не изменятся.';

export const HISTORICAL_COST_WARNING =
  'Историческая себестоимость неизвестна. Показатель прибыли по этой продаже неполный, ноль не подставляю.';

export const HISTORICAL_BONUS_WARNING =
  'При тарифе, зафиксированном на дату продажи, бонус попадёт в статистику и прибыль того месяца. Текущая задолженность перед продавцом не увеличится. Текущий тариф без записи на дату продажи в историю не подставляется.';

export const HISTORICAL_ADMIN_ONLY =
  'Исторический заказ может подтвердить только администратор. Дата продажи раньше начала оперативного учёта.';

export const HISTORICAL_OPENING_BLOCK =
  'Исторический долг или предзаказ нельзя провести как новую продажу. Выберите существующее начальное обязательство (opening_link_id) — иначе будет создан повторный долг, резерв или бонус.';
