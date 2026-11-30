/**
 * 5.21E-B6 WAC stock flows (sale, fulfill, cancel, goods, transfer, shortage).
 * Session RPC bodies call these only after B6.2 wiring. Helpers no-op while preparing.
 * Does not activate WAC.
 */

export const WAC_FLOW_SALE = 'wac_flow_sale' as const;
export const WAC_FLOW_FULFILL = 'wac_flow_fulfill' as const;
export const WAC_FLOW_CANCEL = 'wac_flow_cancel_sale' as const;
export const WAC_FLOW_GOODS_OUT = 'wac_flow_goods_out' as const;
export const WAC_FLOW_GOODS_IN = 'wac_flow_goods_in' as const;
export const WAC_FLOW_TRANSFER = 'wac_flow_transfer_move' as const;
export const WAC_FLOW_SHORTAGE = 'wac_flow_shortage' as const;

export function wacConsumeValue(inventoryValue: number, physicalQty: number, qtyOut: number): number {
  const q = Number(physicalQty);
  const v = Number(inventoryValue);
  const out = Number(qtyOut);
  if (!(out > 0) || !(q > 0)) return 0;
  if (out >= q) return Number(v.toFixed(2));
  return Number(((v / q) * out).toFixed(2));
}
