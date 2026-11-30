export const PRODUCT_COST_CARD_RPC = 'admin_product_cost_card' as const;

export type ProductCostCardLot = {
  lotId: string;
  lotNumber: string | null;
  lotDate: string | null;
  qty: number;
  factoryAmount: number;
  cargoAmount: number;
  dutyAmount: number;
  otherAmount: number;
  allocatedCharges: number;
  landedTotal: number;
  landedUnit: number | null;
  chargesIncluded: boolean;
};

export type ProductCostCard = {
  productId: string;
  productName: string;
  wacStatus: 'preparing' | 'active';
  source: 'catalog' | 'wac' | 'purchase_lot' | 'none';
  unitTotal: number | null;
  catalogUnit: number | null;
  hasBreakdown: boolean;
  lastLot: ProductCostCardLot | null;
};

function money(value: unknown): number {
  const n = typeof value === 'number' ? value : Number(value);
  return Number.isFinite(n) ? Number(n.toFixed(2)) : 0;
}

function optMoney(value: unknown): number | null {
  if (value == null || value === '') return null;
  const n = typeof value === 'number' ? value : Number(value);
  return Number.isFinite(n) ? Number(n.toFixed(6)) : null;
}

export function parseProductCostCard(payload: unknown): ProductCostCard | null {
  let value: unknown = payload;
  if (typeof value === 'string') {
    try {
      value = JSON.parse(value);
    } catch {
      return null;
    }
  }
  if (!value || typeof value !== 'object') return null;
  const row = value as Record<string, unknown>;
  const productId = typeof row.product_id === 'string' ? row.product_id : '';
  if (!productId) return null;
  const sourceRaw = String(row.source || 'none');
  const source: ProductCostCard['source'] =
    sourceRaw === 'catalog' || sourceRaw === 'wac' || sourceRaw === 'purchase_lot' ? sourceRaw : 'none';
  const lotRaw = row.last_lot;
  let lastLot: ProductCostCardLot | null = null;
  if (lotRaw && typeof lotRaw === 'object') {
    const lot = lotRaw as Record<string, unknown>;
    const lotId = typeof lot.lot_id === 'string' ? lot.lot_id : '';
    if (lotId) {
      lastLot = {
        lotId,
        lotNumber: typeof lot.lot_number === 'string' ? lot.lot_number : null,
        lotDate: typeof lot.lot_date === 'string' ? lot.lot_date : null,
        qty: money(lot.qty),
        factoryAmount: money(lot.factory_amount),
        cargoAmount: money(lot.cargo_amount),
        dutyAmount: money(lot.duty_amount),
        otherAmount: money(lot.other_amount),
        allocatedCharges: money(lot.allocated_charges),
        landedTotal: money(lot.landed_total),
        landedUnit: optMoney(lot.landed_unit),
        chargesIncluded: lot.charges_included_in_landed !== false,
      };
    }
  }
  return {
    productId,
    productName: typeof row.product_name === 'string' ? row.product_name : '',
    wacStatus: String(row.wac_status || '') === 'active' ? 'active' : 'preparing',
    source,
    unitTotal: optMoney(row.unit_total),
    catalogUnit: optMoney(row.catalog_unit),
    hasBreakdown: row.has_breakdown === true && lastLot != null,
    lastLot,
  };
}
