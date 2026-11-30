/**
 * Purchase-lot draft + Sklad receive (5.21E-B4).
 * Receive is blocked while WAC is preparing. Does not rewrite stock RPCs.
 * Does not write products.cost_price or historical snapshots.
 */

import {
  WAC_LOT_CHARGE_KINDS,
  WAC_LOT_ALLOC_METHODS,
  allocateLotCharges,
  forecastCompanyWac,
  landedTotalSum,
  wacMoney,
  type WacLotAllocMethod,
  type WacLotChargeKind,
} from './wacPurchaseLots';

export const PURCHASE_LOT_LIST_RPC = 'admin_purchase_lot_list' as const;
export const PURCHASE_LOT_GET_RPC = 'admin_purchase_lot_get' as const;
export const PURCHASE_LOT_SAVE_RPC = 'admin_purchase_lot_save' as const;
export const PURCHASE_LOT_RECEIVE_RPC = 'admin_purchase_lot_receive' as const;
export const PURCHASE_LOT_PREVIEW_RPC = 'admin_purchase_lot_preview' as const;

export const WAC_LOT_CURRENCIES = ['KZT', 'CNY', 'USD'] as const;
export type WacLotCurrency = (typeof WAC_LOT_CURRENCIES)[number];

export function wacKztAmount(original: number, currency: string, fxRate?: number | null): number {
  const amount = Number(original);
  const code = String(currency || 'KZT').toUpperCase();
  if (!(amount >= 0) || Number.isNaN(amount)) throw new Error('amount must be >= 0');
  if (code === 'KZT') return wacMoney(amount);
  if (code !== 'CNY' && code !== 'USD') throw new Error('currency must be KZT, CNY or USD');
  const rate = Number(fxRate);
  if (!(rate > 0)) throw new Error('fx_rate must be > 0');
  return wacMoney(amount * rate);
}

export function purchaseReceiveBlocked(status: string | null | undefined): boolean {
  return status !== 'active';
}

export type PurchaseReceiveGateReason = 'wac_preparing' | 'incomplete' | 'save_draft' | 'already_received' | null;

/** UI gate only. Server still enforces WAC active, draft status, and admin RPC. */
export function purchaseReceiveGate(input: {
  wacStatus: string | null | undefined;
  complete: boolean;
  lotId?: string | null;
  lotStatus?: string | null;
}): { enabled: boolean; reason: PurchaseReceiveGateReason } {
  if (purchaseReceiveBlocked(input.wacStatus)) {
    return { enabled: false, reason: 'wac_preparing' };
  }
  if (input.lotStatus === 'received') {
    return { enabled: false, reason: 'already_received' };
  }
  if (!input.complete) {
    return { enabled: false, reason: 'incomplete' };
  }
  if (!String(input.lotId || '').trim()) {
    return { enabled: false, reason: 'save_draft' };
  }
  return { enabled: true, reason: null };
}

export type LotDraftItem = {
  product_id: string;
  qty: string;
  factory_original: string;
  factory_currency: string;
  factory_fx_rate: string;
  weight_kg?: string;
  manual_allocated?: string;
};

export type LotDraftCharge = {
  kind: string;
  original_amount: string;
  currency_code: string;
  fx_rate: string;
  expense_id?: string;
};

export function lotCompleteness(opts: {
  items: LotDraftItem[];
  charges: LotDraftCharge[];
  chargesComplete: boolean;
  method: WacLotAllocMethod;
}): { complete: boolean; reasons: string[] } {
  const reasons: string[] = [];
  const lines = opts.items.filter((row) => row.product_id && Number(row.qty) > 0);
  if (!lines.length) reasons.push('items');
  for (const row of lines) {
    const orig = Number(row.factory_original);
    if (!(orig >= 0) || Number.isNaN(orig)) reasons.push('factory');
    const cur = String(row.factory_currency || 'KZT').toUpperCase();
    if (cur !== 'KZT' && !(Number(row.factory_fx_rate) > 0)) reasons.push('fx');
    if (opts.method === 'weight' && !(Number(row.weight_kg) > 0)) reasons.push('weight');
    if (opts.method === 'manual' && !(Number(row.manual_allocated) >= 0)) reasons.push('manual');
  }
  for (const row of opts.charges) {
    if (!(Number(row.original_amount) > 0)) continue;
    const cur = String(row.currency_code || 'KZT').toUpperCase();
    if (cur !== 'KZT' && !(Number(row.fx_rate) > 0)) reasons.push('charge_fx');
  }
  if (!opts.chargesComplete) reasons.push('charges_incomplete');
  return { complete: reasons.length === 0, reasons: [...new Set(reasons)] };
}

export function allocatePreview(
  items: LotDraftItem[],
  charges: LotDraftCharge[],
  method: WacLotAllocMethod = 'value'
): { landedTotal: number; allocated: number; lines: ReturnType<typeof allocateLotCharges>; error: string | null } {
  try {
    const lines = items
      .filter((row) => row.product_id && Number(row.qty) > 0)
      .map((row) => ({
        productId: row.product_id,
        qty: Number(row.qty),
        factoryAmount: wacKztAmount(
          Number(row.factory_original || 0),
          row.factory_currency,
          row.factory_fx_rate ? Number(row.factory_fx_rate) : null
        ),
        weightKg: row.weight_kg ? Number(row.weight_kg) : 0,
        manualAllocated: row.manual_allocated === '' || row.manual_allocated == null ? null : Number(row.manual_allocated),
      }));
    if (!lines.length) return { landedTotal: 0, allocated: 0, lines: [], error: null };
    const chargeSum = wacMoney(
      charges.reduce((s, row) => {
        if (!(Number(row.original_amount) > 0)) return s;
        return (
          s +
          wacKztAmount(Number(row.original_amount), row.currency_code, row.fx_rate ? Number(row.fx_rate) : null)
        );
      }, 0)
    );
    const allocatedLines = allocateLotCharges(lines, chargeSum, method);
    return {
      landedTotal: landedTotalSum(allocatedLines),
      allocated: chargeSum,
      lines: allocatedLines,
      error: null,
    };
  } catch (err) {
    return { landedTotal: 0, allocated: 0, lines: [], error: err instanceof Error ? err.message : 'allocate' };
  }
}

export { WAC_LOT_CHARGE_KINDS, WAC_LOT_ALLOC_METHODS, forecastCompanyWac };
export type { WacLotChargeKind, WacLotAllocMethod };
