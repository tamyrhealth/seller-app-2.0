/**
 * 5.21E-B10: display current WAC via admin RPC, not products.cost_price cache.
 * preparing keeps catalog cost_price. active uses ledger / last known unit.
 */
import { wacUnitFromPool, type WacSystemStatus } from './wacPurchaseLots';

export const WAC_CATALOG_COSTS_RPC = 'admin_wac_product_costs' as const;

export type WacCatalogUnitSource = 'live' | 'last_known' | 'none';

export type WacCatalogCostItem = {
  productId: string;
  qtyWac: number;
  inventoryValue: number;
  unitLive: number | null;
  lastKnownUnit: number | null;
  unitWac: number | null;
  source: WacCatalogUnitSource;
};

export type WacCatalogCostsPayload = {
  status: WacSystemStatus;
  active: boolean;
  items: WacCatalogCostItem[];
};

function num(value: unknown): number {
  const n = typeof value === 'number' ? value : Number(value);
  return Number.isFinite(n) ? n : 0;
}

function optUnit(value: unknown): number | null {
  if (value == null || value === '') return null;
  const n = typeof value === 'number' ? value : Number(value);
  if (!Number.isFinite(n) || n < 0) return null;
  return Number(n.toFixed(6));
}

export function wacUnitSafe(inventoryValue: number, qty: number): number | null {
  return wacUnitFromPool(inventoryValue, qty);
}

export function resolveWacCatalogItem(opts: {
  productId: string;
  qtyWac: number;
  inventoryValue: number;
  lastKnownUnit?: number | null;
}): WacCatalogCostItem {
  const qtyWac = Number(opts.qtyWac) || 0;
  const inventoryValue = Number(opts.inventoryValue) || 0;
  const unitLive = wacUnitSafe(inventoryValue, qtyWac);
  const lastKnownUnit = optUnit(opts.lastKnownUnit);
  if (unitLive != null) {
    return {
      productId: opts.productId,
      qtyWac,
      inventoryValue,
      unitLive,
      lastKnownUnit: lastKnownUnit ?? unitLive,
      unitWac: unitLive,
      source: 'live',
    };
  }
  if (lastKnownUnit != null) {
    return {
      productId: opts.productId,
      qtyWac,
      inventoryValue,
      unitLive: null,
      lastKnownUnit,
      unitWac: lastKnownUnit,
      source: 'last_known',
    };
  }
  return {
    productId: opts.productId,
    qtyWac,
    inventoryValue,
    unitLive: null,
    lastKnownUnit: null,
    unitWac: null,
    source: 'none',
  };
}

export function parseWacCatalogCosts(payload: unknown): WacCatalogCostsPayload {
  let value: unknown = payload;
  if (typeof value === 'string') {
    try {
      value = JSON.parse(value);
    } catch {
      return { status: 'preparing', active: false, items: [] };
    }
  }
  if (!value || typeof value !== 'object') return { status: 'preparing', active: false, items: [] };
  const root = value as Record<string, unknown>;
  const status = String(root.status || '').toLowerCase() === 'active' ? 'active' : 'preparing';
  const rawItems = Array.isArray(root.items) ? root.items : [];
  const items = rawItems
    .map((row) => {
      if (!row || typeof row !== 'object') return null;
      const r = row as Record<string, unknown>;
      const productId = String(r.product_id || r.productId || '');
      if (!productId) return null;
      return resolveWacCatalogItem({
        productId,
        qtyWac: num(r.qty_wac),
        inventoryValue: num(r.inventory_value),
        lastKnownUnit: optUnit(r.last_known_unit ?? r.unit_wac),
      });
    })
    .filter((row): row is WacCatalogCostItem => row != null);
  return { status, active: status === 'active' || root.active === true, items };
}

export function displayedCatalogUnit(opts: {
  wacStatus: WacSystemStatus;
  catalogCost: number | null | undefined;
  wacItem?: WacCatalogCostItem | null;
}): { unit: number | null; source: 'catalog' | WacCatalogUnitSource } {
  if (opts.wacStatus !== 'active') {
    const catalog = opts.catalogCost;
    if (catalog == null || !Number.isFinite(catalog) || catalog < 0) return { unit: null, source: 'none' };
    return { unit: catalog, source: 'catalog' };
  }
  if (!opts.wacItem) return { unit: null, source: 'none' };
  return { unit: opts.wacItem.unitWac, source: opts.wacItem.source };
}

export function wacItemsByProduct(items: WacCatalogCostItem[]): Map<string, WacCatalogCostItem> {
  return new Map(items.map((row) => [row.productId, row]));
}
