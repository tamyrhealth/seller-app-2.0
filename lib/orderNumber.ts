/** Normalize user input like "1", "n1", "N000001", "Отмени N000528." to canonical N000001. */
export function parseOrderNumberQuery(raw: string): string | null {
  const trimmed = raw.trim();
  if (!trimmed) return null;
  const embedded = trimmed.match(/(?:^|[^\p{L}\p{N}])N\s*0*(\d{1,8})(?!\d)/iu);
  const leadingN = trimmed.match(/^N\s*0*(\d{1,8})(?!\d)/i);
  const nDigits = embedded?.[1] || leadingN?.[1];
  if (nDigits) {
    const s = nDigits.replace(/^0+/, '');
    if (!s) return null;
    return `N${s.length >= 6 ? s : s.padStart(6, '0')}`;
  }
  const compact = trimmed.toUpperCase().replace(/\s+/g, '');
  if (!/^\d+$/.test(compact)) return null;
  const s = compact.replace(/^0+/, '');
  if (!s) return null;
  return `N${s.length >= 6 ? s : s.padStart(6, '0')}`;
}

export function displayOrderNumber(order: { order_number?: string | null; id: string }): string {
  return order.order_number?.trim() || order.id.slice(0, 8);
}
