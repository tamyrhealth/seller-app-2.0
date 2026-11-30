/**
 * 5.21E-B9: company P&L identity and double-count guards.
 * Sales COGS stay on order snapshots. goods_out / cancel_restore / purchases
 * / true-up inventory are not a second sales COGS line.
 */
import type { AdminFinanceReport } from './adminFinance';

function money(n: number): number {
  return Number(n.toFixed(2));
}

export function companyNetIdentity(report: Pick<
  AdminFinanceReport,
  | 'revenue'
  | 'salesCogs'
  | 'sellerCompensationNet'
  | 'otherOperatingExpenses'
  | 'stockShortageLoss'
  | 'stockAdjustPnlLoss'
  | 'stockTrueUpSoldCogs'
>): number {
  return money(
    report.revenue -
      report.salesCogs -
      report.sellerCompensationNet -
      report.otherOperatingExpenses -
      report.stockShortageLoss -
      report.stockAdjustPnlLoss -
      report.stockTrueUpSoldCogs
  );
}

export type DoubleCountCheck = {
  ok: boolean;
  issues: string[];
};

/** Structural checks that the report object does not mix memo lines into net. */
export function auditFinanceDoubleCount(report: AdminFinanceReport): DoubleCountCheck {
  const issues: string[] = [];
  const identity = companyNetIdentity(report);
  if (report.computedNetProfit != null && identity !== report.computedNetProfit) {
    issues.push('net_identity');
  }
  if (report.cargoCustomsExpenses !== 0 && report.operatingExpenses !== report.otherOperatingExpenses) {
    issues.push('cargo_in_opex_mismatch');
  }
  if (report.wacStatus === 'active' && report.purchaseInventoryValue !== 0) {
    const withoutPurchase = identity;
    if (report.computedNetProfit != null && report.computedNetProfit !== withoutPurchase) {
      issues.push('purchase_in_net');
    }
  }
  if (report.stockTrueUpInventory !== 0 && report.computedNetProfit != null) {
    const withInv = money(identity - report.stockTrueUpInventory);
    if (report.computedNetProfit === withInv) issues.push('true_up_inventory_in_net');
  }
  if (report.cityScoped && (report.stockShortageLoss !== 0 || report.stockAdjustPnlLoss !== 0 || report.stockTrueUpSoldCogs !== 0)) {
    issues.push('company_stock_allocated_to_city');
  }
  return { ok: issues.length === 0, issues };
}

export function filterFinanceSellerRows<T extends { sellerId: string }>(
  rows: T[],
  sellerId: string | 'all'
): T[] {
  if (!sellerId || sellerId === 'all') return rows;
  return rows.filter((row) => row.sellerId === sellerId);
}

export function filterFinanceProductRows<T extends { productId: string }>(
  rows: T[],
  productId: string | 'all'
): T[] {
  if (!productId || productId === 'all') return rows;
  return rows.filter((row) => row.productId === productId);
}
