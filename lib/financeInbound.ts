export const FINANCE_INBOUND_CHARGES_RPC = 'admin_finance_inbound_charges' as const;

export type FinanceInboundCharges = {
  hasLotDetail: boolean;
  receivedLotCount: number;
  cargoInCogs: number;
  dutyInCogs: number;
  otherInCogs: number;
};

export function emptyFinanceInboundCharges(): FinanceInboundCharges {
  return {
    hasLotDetail: false,
    receivedLotCount: 0,
    cargoInCogs: 0,
    dutyInCogs: 0,
    otherInCogs: 0,
  };
}

function money(value: unknown): number {
  const n = typeof value === 'number' ? value : Number(value);
  return Number.isFinite(n) ? Number(n.toFixed(2)) : 0;
}

export function parseFinanceInboundCharges(payload: unknown): FinanceInboundCharges {
  let value: unknown = payload;
  if (typeof value === 'string') {
    try {
      value = JSON.parse(value);
    } catch {
      return emptyFinanceInboundCharges();
    }
  }
  if (!value || typeof value !== 'object') return emptyFinanceInboundCharges();
  const row = value as Record<string, unknown>;
  const lots = Math.max(0, Math.trunc(money(row.received_lot_count)));
  return {
    hasLotDetail: row.has_lot_detail === true || lots > 0,
    receivedLotCount: lots,
    cargoInCogs: money(row.cargo_in_cogs),
    dutyInCogs: money(row.duty_in_cogs),
    otherInCogs: money(row.other_in_cogs),
  };
}
