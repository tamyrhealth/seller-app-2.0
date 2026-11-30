/**
 * 5.21E-B8: landed-cost true-up split.
 * Remaining share stays in inventory_value (company WAC pool, in-transit included).
 * Departed share is current-period catch-up COGS. Historical snapshots are never rewritten.
 *
 * Limitation: consume after receive is company-wide, not lot-tracked. If later lots
 * replaced this lot, catch-up may hit P&L even while other stock remains — this avoids
 * mixing this lot's extra cargo into later purchases.
 */

import { wacMoney, wacQty } from './wacPurchaseLots';

export const PURCHASE_LOT_TRUE_UP_RPC = 'admin_purchase_lot_true_up' as const;
export const WAC_PNL_CLASSES = ['inventory', 'pnl_loss', 'pnl_skip', 'catch_up_cogs'] as const;
export type WacPnlClass = (typeof WAC_PNL_CLASSES)[number];

export type WacTrueUpSplit = {
  remainingQty: number;
  departedQty: number;
  inventoryDelta: number;
  soldDelta: number;
};

export function splitLotTrueUp(opts: {
  lotQty: number;
  physicalQty: number;
  netOutAfterReceive: number;
  valueDelta: number;
}): WacTrueUpSplit {
  const lotQty = wacQty(opts.lotQty);
  const phys = Math.max(0, wacQty(opts.physicalQty));
  const netOut = Math.max(0, wacQty(opts.netOutAfterReceive));
  if (!(lotQty > 0)) {
    return { remainingQty: 0, departedQty: 0, inventoryDelta: 0, soldDelta: wacMoney(opts.valueDelta) };
  }
  const departedUncapped = Math.min(lotQty, netOut);
  const remainingUncapped = wacQty(lotQty - departedUncapped);
  const remainingQty = wacQty(Math.min(remainingUncapped, phys));
  const departedQty = wacQty(lotQty - remainingQty);
  const inventoryDelta = wacMoney((opts.valueDelta * remainingQty) / lotQty);
  const soldDelta = wacMoney(opts.valueDelta - inventoryDelta);
  return { remainingQty, departedQty, inventoryDelta, soldDelta };
}

export function resolvePnlClass(opts: {
  explicit?: string | null;
  note?: string | null;
  valueDelta: number;
}): WacPnlClass {
  const explicit = String(opts.explicit || '').trim().toLowerCase();
  if (explicit === 'pnl_loss' || explicit === 'pnl_skip' || explicit === 'inventory' || explicit === 'catch_up_cogs') {
    return explicit;
  }
  if (/^\s*pnl:skip\b/i.test(opts.note || '')) return 'pnl_skip';
  if (opts.valueDelta < 0) return 'pnl_loss';
  return 'inventory';
}
