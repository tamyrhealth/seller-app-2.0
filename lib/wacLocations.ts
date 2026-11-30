/**
 * 5.22C: /admin/locations must keep legacy RPCs while WAC is preparing
 * and call admin_wac_inventory_adjust only after the server reports active.
 * Client status is UX only; RPCs re-check wac_system_state and admin role.
 */

export const WAC_LOCATIONS_STATUS_RPC = 'admin_wac_system_status' as const;
export const WAC_LOCATIONS_ADJUST_RPC = 'admin_wac_inventory_adjust' as const;
export const LEGACY_RESTOCK_RPC = 'apply_inventory_restock' as const;
export const LEGACY_ADJUST_RPC = 'apply_inventory_adjust' as const;
export const PURCHASE_LOTS_HREF = '/admin/purchase-lots' as const;

export type WacLocationsMode = 'preparing' | 'active' | 'unknown';

export function parseWacLocationsMode(payload: unknown, rpcError?: { message?: string } | null): WacLocationsMode {
  if (rpcError) return 'unknown';
  let value: unknown = payload;
  if (typeof value === 'string') {
    try {
      value = JSON.parse(value);
    } catch {
      return 'unknown';
    }
  }
  if (!value || typeof value !== 'object') return 'unknown';
  const status = String((value as { status?: unknown }).status || '').toLowerCase();
  if (status === 'active') return 'active';
  if (status === 'preparing') return 'preparing';
  return 'unknown';
}

export function mapLocationsStockError(message: string): string {
  const msg = message || 'Операция склада отклонена';
  if (msg.includes('purchase lot receive') || msg.includes('not restock')) {
    return 'При активном WAC приход только через партии закупки. Legacy «Приход товара» заблокирован.';
  }
  if (msg.includes('admin_wac_inventory_adjust')) {
    return 'При активном WAC корректировка только через WAC RPC: нужны причина и сумма изменения стоимости.';
  }
  if (msg.includes('WAC adjust blocked until activation')) {
    return 'WAC-корректировка недоступна, пока система в режиме preparing.';
  }
  if (msg.includes('p_confirm_zero_value')) {
    return 'При нулевой сумме изменения стоимости нужно явное подтверждение.';
  }
  if (msg.includes('adjust reason required')) {
    return 'Укажите причину корректировки.';
  }
  if (msg.includes('adjust value_delta required')) {
    return 'Укажите сумму изменения стоимости запаса (₸).';
  }
  if (msg.includes('inventory_value negative')) {
    return 'Корректировка сделала бы стоимость запаса отрицательной.';
  }
  if (msg.includes('Cannot set qty below reserved')) {
    return 'Нельзя поставить остаток ниже резерва.';
  }
  if (msg.includes('WAC permission denied') || msg.includes('Only admin')) {
    return 'Недостаточно прав: складские корректировки только у администратора.';
  }
  if (msg.includes('classified op')) {
    return 'Сервер отклонил обход WAC: операция должна идти через классифицированный RPC.';
  }
  return msg;
}
