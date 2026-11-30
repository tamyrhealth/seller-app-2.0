/**
 * 5.21E-B7: WAC P&L facts for /admin/finance.
 * preparing: ignore events, keep catalog-estimate COGS.
 * active: sales COGS from snapshots only; shortages/adjust write-downs are
 * separate P&L lines; purchases increase inventory, not COGS.
 */

export const WAC_SYSTEM_STATUS_RPC = 'admin_wac_system_status' as const;
export const WAC_FINANCE_PERIOD_RPC = 'admin_wac_finance_period' as const;

export type WacFinanceStatus = 'preparing' | 'active';

export type WacFinancePeriod = {
  status: WacFinanceStatus;
  shortageLoss: number;
  shortageQty: number;
  purchaseValue: number;
  saleEventValue: number;
  cancelRestoreValue: number;
  goodsOutValue: number;
  goodsInValue: number;
  adjustIncrease: number;
  adjustDecrease: number;
  adjustPnlLoss: number;
  trueUpInventory: number;
  trueUpSoldCogs: number;
  openingValue: number;
  /** true/false from B9 SQL; null = field missing / unknown */
  openingApplied: boolean | null;
  laterPurchaseSkuCount: number;
  loaded: boolean;
};

export function emptyWacFinancePeriod(status: WacFinanceStatus = 'preparing'): WacFinancePeriod {
  return {
    status,
    shortageLoss: 0,
    shortageQty: 0,
    purchaseValue: 0,
    saleEventValue: 0,
    cancelRestoreValue: 0,
    goodsOutValue: 0,
    goodsInValue: 0,
    adjustIncrease: 0,
    adjustDecrease: 0,
    adjustPnlLoss: 0,
    trueUpInventory: 0,
    trueUpSoldCogs: 0,
    openingValue: 0,
    openingApplied: null,
    laterPurchaseSkuCount: 0,
    loaded: false,
  };
}

function money(n: number): number {
  return Number(n.toFixed(2));
}

function jsonNum(value: unknown): number {
  const n = typeof value === 'number' ? value : Number(value);
  return Number.isFinite(n) ? money(n) : 0;
}

export function parseWacSystemStatus(payload: unknown): WacFinanceStatus {
  let value: unknown = payload;
  if (typeof value === 'string') {
    try {
      value = JSON.parse(value);
    } catch {
      return 'preparing';
    }
  }
  if (!value || typeof value !== 'object') return 'preparing';
  const status = String((value as { status?: unknown }).status || '').toLowerCase();
  return status === 'active' ? 'active' : 'preparing';
}

export function parseWacFinancePeriod(payload: unknown, fallbackStatus: WacFinanceStatus = 'preparing'): WacFinancePeriod {
  const empty = emptyWacFinancePeriod(fallbackStatus);
  let value: unknown = payload;
  if (typeof value === 'string') {
    try {
      value = JSON.parse(value);
    } catch {
      return empty;
    }
  }
  if (!value || typeof value !== 'object') return empty;
  const root = value as Record<string, unknown>;
  const status = String(root.status || fallbackStatus).toLowerCase() === 'active' ? 'active' : 'preparing';
  return {
    status,
    shortageLoss: jsonNum(root.shortage_loss),
    shortageQty: jsonNum(root.shortage_qty),
    purchaseValue: jsonNum(root.purchase_value),
    saleEventValue: jsonNum(root.sale_event_value),
    cancelRestoreValue: jsonNum(root.cancel_restore_value),
    goodsOutValue: jsonNum(root.goods_out_value),
    goodsInValue: jsonNum(root.goods_in_value),
    adjustIncrease: jsonNum(root.adjust_increase),
    adjustDecrease: jsonNum(root.adjust_decrease),
    adjustPnlLoss: jsonNum(root.adjust_pnl_loss),
    trueUpInventory: jsonNum(root.true_up_inventory),
    trueUpSoldCogs: jsonNum(root.true_up_sold_cogs),
    openingValue: jsonNum(root.opening_value),
    openingApplied:
      root.opening_applied === undefined || root.opening_applied === null
        ? null
        : Boolean(root.opening_applied),
    laterPurchaseSkuCount: Math.max(0, Math.trunc(jsonNum(root.later_purchase_sku_count))),
    loaded: true,
  };
}

export type WacCostEventInput = {
  event_type?: string | null;
  qty?: number | string | null;
  value_delta?: number | string | null;
  sold_value_delta?: number | string | null;
  note?: string | null;
  pnl_class?: string | null;
};

/** Legacy notes still map to pnl_skip; prefer structured pnl_class. */
export function adjustNoteIsPnlSkip(note: string | null | undefined): boolean {
  return /^\s*pnl:skip\b/i.test(note || '');
}

function eventPnlClass(ev: WacCostEventInput, valueDelta: number): string {
  const explicit = String(ev.pnl_class || '').trim().toLowerCase();
  if (explicit === 'inventory' || explicit === 'pnl_loss' || explicit === 'pnl_skip' || explicit === 'catch_up_cogs') {
    return explicit;
  }
  if (adjustNoteIsPnlSkip(ev.note)) return 'pnl_skip';
  if (valueDelta < 0) return 'pnl_loss';
  return 'inventory';
}

export function rollupWacCostEvents(events: WacCostEventInput[], status: WacFinanceStatus = 'active'): WacFinancePeriod {
  const out = emptyWacFinancePeriod(status);
  out.loaded = true;
  for (const ev of events) {
    const type = String(ev.event_type || '').trim();
    const qty = Number(ev.qty ?? 0);
    const delta = Number(ev.value_delta ?? 0);
    if (!Number.isFinite(delta)) continue;
    if (type === 'shortage') {
      out.shortageLoss = money(out.shortageLoss + Math.max(-delta, 0));
      if (Number.isFinite(qty)) out.shortageQty = money(out.shortageQty + Math.abs(qty));
    } else if (type === 'purchase') {
      out.purchaseValue = money(out.purchaseValue + delta);
    } else if (type === 'sale') {
      out.saleEventValue = money(out.saleEventValue + delta);
    } else if (type === 'cancel_restore') {
      out.cancelRestoreValue = money(out.cancelRestoreValue + delta);
    } else if (type === 'goods_out') {
      out.goodsOutValue = money(out.goodsOutValue + delta);
    } else if (type === 'goods_in') {
      out.goodsInValue = money(out.goodsInValue + delta);
    } else if (type === 'opening') {
      out.openingValue = money(out.openingValue + delta);
    } else if (type === 'true_up') {
      out.trueUpInventory = money(out.trueUpInventory + delta);
      out.trueUpSoldCogs = money(out.trueUpSoldCogs + Number(ev.sold_value_delta ?? 0));
    } else if (type === 'adjust') {
      const cls = eventPnlClass(ev, delta);
      if (delta > 0) out.adjustIncrease = money(out.adjustIncrease + delta);
      if (delta < 0) {
        const loss = -delta;
        out.adjustDecrease = money(out.adjustDecrease + loss);
        if (cls === 'pnl_loss') out.adjustPnlLoss = money(out.adjustPnlLoss + loss);
      }
    }
  }
  return out;
}

export function wacStockPnlLoss(period: WacFinancePeriod | null | undefined, status: WacFinanceStatus): number {
  if (status !== 'active' || !period) return 0;
  return money((period.shortageLoss || 0) + (period.adjustPnlLoss || 0) + (period.trueUpSoldCogs || 0));
}

export function wacIsActive(status: WacFinanceStatus | null | undefined): boolean {
  return status === 'active';
}
