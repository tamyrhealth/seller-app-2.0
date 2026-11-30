/**
 * WAC opening seed (5.21E-B3).
 * Preview / apply helpers. Does not write products.cost_price, inventory,
 * historical cost_price_snapshot, purchase lots, or finance journals.
 * Does not activate WAC.
 */

import { wacMoney, wacQty, wacUnit } from './wacPurchaseLots';

export const WAC_OPENING_PREVIEW_RPC = 'admin_wac_opening_preview' as const;
export const WAC_OPENING_APPLY_RPC = 'admin_wac_opening_apply' as const;
export const WAC_OPENING_OPERATION_ID = '521eb300-0000-4000-8000-00000000b3b3' as const;

export type WacOpeningCostSource = 'cost_price' | 'manual' | 'missing';

export type WacOpeningLine = {
  productId: string;
  qtyOnHand: number;
  qtyInTransit: number;
  qtyReserved: number;
  qtyWac: number;
  source: WacOpeningCostSource;
  unitCost: number | null;
  inventoryValue: number;
  warnings: string[];
};

export function wacOpeningQty(onHand: number, inTransit: number, reserved?: number): number {
  void reserved;
  return wacQty(Math.max(0, Number(onHand) || 0) + Math.max(0, Number(inTransit) || 0));
}

export function wacOpeningUnitCost(opts: {
  costPrice?: number | null;
  manualUnitCost?: number | null;
}): { source: WacOpeningCostSource; unitCost: number | null } {
  if (opts.manualUnitCost != null && Number(opts.manualUnitCost) > 0) {
    return { source: 'manual', unitCost: wacUnit(Number(opts.manualUnitCost)) };
  }
  if (opts.costPrice != null && Number(opts.costPrice) > 0) {
    return { source: 'cost_price', unitCost: wacUnit(Number(opts.costPrice)) };
  }
  return { source: 'missing', unitCost: null };
}

export function wacOpeningValue(qtyWac: number, unitCost: number | null): number {
  const q = wacQty(qtyWac);
  if (!(q > 0) || unitCost == null || !(unitCost > 0)) return 0;
  return wacMoney(q * unitCost);
}

export function wacOpeningCanApply(lines: WacOpeningLine[]): boolean {
  return lines.every((line) => !(line.qtyWac > 0) || (line.unitCost != null && line.unitCost > 0));
}

export function wacOpeningWarnings(line: Omit<WacOpeningLine, 'warnings' | 'inventoryValue'>): string[] {
  const warnings: string[] = [];
  if (line.qtyReserved > 0) warnings.push('reserved_inside_on_hand');
  if (line.qtyInTransit > 0) warnings.push('in_transit');
  if (line.qtyWac > 0 && line.source === 'missing') warnings.push('missing_cost');
  if (line.qtyWac > 0 && line.source === 'manual') warnings.push('manual_estimate');
  if (line.qtyWac === 0) warnings.push('zero_qty');
  return warnings;
}
