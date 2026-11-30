/**
 * WAC / purchase-lot helpers (5.21E-B2).
 * Display and future SQL must match these roundings.
 * Does not write products.cost_price or inventory.
 */

export const WAC_SYSTEM_STATUS_RPC = 'admin_wac_system_status' as const;
export const WAC_PRODUCT_COSTS_RPC = 'admin_wac_product_costs' as const;

export const WAC_SYSTEM_PREPARING = 'preparing' as const;
export const WAC_SYSTEM_ACTIVE = 'active' as const;
export type WacSystemStatus = typeof WAC_SYSTEM_PREPARING | typeof WAC_SYSTEM_ACTIVE;

export const WAC_LOT_CHARGE_KINDS = [
  'international_freight',
  'cargo',
  'duty',
  'irrecoverable_tax',
  'domestic_freight',
  'other_inbound',
] as const;
export type WacLotChargeKind = (typeof WAC_LOT_CHARGE_KINDS)[number];

export const WAC_LOT_ALLOC_METHODS = ['value', 'weight', 'qty', 'manual'] as const;
export type WacLotAllocMethod = (typeof WAC_LOT_ALLOC_METHODS)[number];

export type WacLotLineInput = {
  productId: string;
  qty: number;
  factoryAmount: number;
  weightKg?: number | null;
  manualAllocated?: number | null;
};

export type WacAllocatedLine = WacLotLineInput & {
  allocatedCharges: number;
  landedTotal: number;
  landedUnit: number | null;
};

export function wacMoney(n: number): number {
  return Number(Number(n).toFixed(2));
}

export function wacQty(n: number): number {
  return Number(Number(n).toFixed(3));
}

export function wacUnit(n: number): number {
  return Number(Number(n).toFixed(6));
}

/** Physical company qty: on-hand across cities + in-transit remaining. Reserved is already inside on-hand. */
export function wacPhysicalQty(opts: {
  onHandByCity?: number[] | null;
  inTransitRemaining?: number[] | null;
  reservedByCity?: number[] | null;
}): number {
  const onHand = (opts.onHandByCity || []).reduce((s, n) => s + (Number(n) || 0), 0);
  const transit = (opts.inTransitRemaining || []).reduce((s, n) => s + (Number(n) || 0), 0);
  void opts.reservedByCity;
  return wacQty(Math.max(0, onHand) + Math.max(0, transit));
}

export function wacUnitFromPool(inventoryValue: number, qty: number): number | null {
  const q = wacQty(qty);
  const v = wacMoney(inventoryValue);
  if (!(q > 0)) return null;
  if (v < 0) return null;
  return wacUnit(v / q);
}

export function allocateLotCharges(
  lines: WacLotLineInput[],
  chargesTotal: number,
  method: WacLotAllocMethod = 'value'
): WacAllocatedLine[] {
  const charges = wacMoney(chargesTotal);
  if (!(charges >= 0) || Number.isNaN(charges)) {
    throw new Error('charges must be >= 0');
  }
  const sorted = [...lines].map((line) => ({
    productId: String(line.productId),
    qty: wacQty(line.qty),
    factoryAmount: wacMoney(line.factoryAmount),
    weightKg: line.weightKg == null || Number.isNaN(Number(line.weightKg)) ? 0 : Number(line.weightKg),
    manualAllocated: line.manualAllocated == null ? null : wacMoney(Number(line.manualAllocated)),
  }));
  if (sorted.some((line) => !line.productId)) throw new Error('product_id required');
  if (sorted.some((line) => !(line.qty > 0))) throw new Error('qty must be > 0');
  if (sorted.some((line) => line.factoryAmount < 0)) throw new Error('factory must be >= 0');
  const ids = new Set(sorted.map((l) => l.productId));
  if (ids.size !== sorted.length) throw new Error('duplicate product_id in lot');
  sorted.sort((a, b) => a.productId.localeCompare(b.productId));

  if (method === 'manual') {
    const provided = sorted.map((line) => line.manualAllocated);
    if (provided.some((n) => n == null || n < 0)) throw new Error('manual allocation required');
    const allocated = provided.map((n) => Number(n));
    const sum = wacMoney(allocated.reduce((s, n) => s + n, 0));
    if (sum !== charges) throw new Error('manual allocation must equal charges');
    return sorted.map((line) => {
      const allocated = line.manualAllocated || 0;
      const landedTotal = wacMoney(line.factoryAmount + allocated);
      return {
        productId: line.productId,
        qty: line.qty,
        factoryAmount: line.factoryAmount,
        allocatedCharges: allocated,
        landedTotal,
        landedUnit: line.qty > 0 ? wacUnit(landedTotal / line.qty) : null,
      };
    });
  }

  const factoryTotal = wacMoney(sorted.reduce((s, l) => s + l.factoryAmount, 0));
  const qtySum = wacQty(sorted.reduce((s, l) => s + l.qty, 0));
  const weightKgSum = sorted.reduce((s, l) => s + (Number.isFinite(l.weightKg) ? l.weightKg : 0), 0);
  let resolved: WacLotAllocMethod = method;
  if (method === 'value' && !(factoryTotal > 0)) resolved = 'qty';
  const weightSum =
    resolved === 'weight' ? weightKgSum : resolved === 'qty' ? qtySum : factoryTotal;
  if (charges > 0 && !(weightSum > 0)) {
    throw new Error('cannot allocate charges without factory value, weight or qty');
  }

  let allocatedRun = 0;
  return sorted.map((line, index) => {
    const isLast = index === sorted.length - 1;
    const weight = resolved === 'weight' ? line.weightKg : resolved === 'qty' ? line.qty : line.factoryAmount;
    let allocated = 0;
    if (charges === 0) allocated = 0;
    else if (isLast) allocated = wacMoney(charges - allocatedRun);
    else {
      allocated = wacMoney((charges * weight) / weightSum);
      allocatedRun = wacMoney(allocatedRun + allocated);
    }
    const landedTotal = wacMoney(line.factoryAmount + allocated);
    return {
      productId: line.productId,
      qty: line.qty,
      factoryAmount: line.factoryAmount,
      allocatedCharges: allocated,
      landedTotal,
      landedUnit: line.qty > 0 ? wacUnit(landedTotal / line.qty) : null,
    };
  });
}

export function forecastCompanyWac(opts: {
  oldQty: number;
  oldValue: number;
  newQty: number;
  newLanded: number;
}): { qty: number; value: number; unit: number | null; delta: number | null; deltaPct: number | null } {
  const oldQty = wacQty(opts.oldQty);
  const newQty = wacQty(opts.newQty);
  const oldValue = wacMoney(opts.oldValue);
  const newLanded = wacMoney(opts.newLanded);
  const qty = wacQty(oldQty + newQty);
  const value = wacMoney(oldValue + newLanded);
  const oldUnit = wacUnitFromPool(oldValue, oldQty);
  const unit = wacUnitFromPool(value, qty);
  const delta = oldUnit != null && unit != null ? wacUnit(unit - oldUnit) : unit;
  const deltaPct = oldUnit != null && oldUnit !== 0 && delta != null ? Number(((delta / oldUnit) * 100).toFixed(4)) : null;
  return { qty, value, unit, delta, deltaPct };
}

export function allocatedChargesSum(lines: WacAllocatedLine[]): number {
  return wacMoney(lines.reduce((s, l) => s + l.allocatedCharges, 0));
}

export function landedTotalSum(lines: WacAllocatedLine[]): number {
  return wacMoney(lines.reduce((s, l) => s + l.landedTotal, 0));
}

export function factorySum(lines: WacLotLineInput[]): number {
  return wacMoney(lines.reduce((s, l) => s + wacMoney(l.factoryAmount), 0));
}
