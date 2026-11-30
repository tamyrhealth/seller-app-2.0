/** Preorder issue card: ordered vs reserved vs shortage. No SQL semantics. */

export type PreorderLineInput = {
  qty?: number | null;
  qty_reserved?: number | null;
  is_gift?: boolean | null;
};

export type StockReading = {
  onHand: number;
  reserved: number;
};

export function preorderExtraNeed(qty: number, qtyReserved: number): number {
  const q = Number(qty) || 0;
  const r = Math.max(0, Number(qtyReserved) || 0);
  return Math.max(0, q - r);
}

export function preorderMissingReserved(qty: number, qtyReserved: number): number {
  return preorderExtraNeed(qty, qtyReserved);
}

export function availableStock(stock: StockReading | null | undefined): number | null {
  if (!stock) return null;
  return Number(stock.onHand || 0) - Number(stock.reserved || 0);
}

export function canIssuePreorderLine(qty: number, qtyReserved: number, stock: StockReading | null | undefined): boolean | null {
  const avail = availableStock(stock);
  if (avail == null) return null;
  return avail + 1e-9 >= preorderExtraNeed(qty, qtyReserved);
}

export function preorderIssueBlockReason(
  qty: number,
  qtyReserved: number,
  stock: StockReading | null | undefined
): 'ok' | 'shortage' | 'unknown' {
  const can = canIssuePreorderLine(qty, qtyReserved, stock);
  if (can == null) return 'unknown';
  return can ? 'ok' : 'shortage';
}
