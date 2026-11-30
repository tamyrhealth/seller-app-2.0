/**
 * 5.21E-B6.4 expected WAC math for the isolated e2e scenario.
 * Opening 5000×1600; sale 1000; buy 2000×1800; does not activate Production WAC.
 */

import { wacMoney, wacUnit } from './wacPurchaseLots';

export const WAC_E2E_OPENING_QTY = 5000;
export const WAC_E2E_OPENING_UNIT = 1600;
export const WAC_E2E_OPENING_VALUE = 8_000_000;
export const WAC_E2E_SALE1_QTY = 1000;
export const WAC_E2E_BUY_QTY = 2000;
export const WAC_E2E_BUY_UNIT = 1800;
export const WAC_E2E_BUY_VALUE = 3_600_000;

export function wacAfterOpeningSale(): { qty: number; value: number; unit: number } {
  const qty = WAC_E2E_OPENING_QTY - WAC_E2E_SALE1_QTY;
  const value = WAC_E2E_OPENING_VALUE - WAC_E2E_SALE1_QTY * WAC_E2E_OPENING_UNIT;
  return { qty, value, unit: wacUnit(value / qty) };
}

export function wacAfterPurchase(): { qty: number; value: number; unit: number } {
  const prev = wacAfterOpeningSale();
  const qty = prev.qty + WAC_E2E_BUY_QTY;
  const value = prev.value + WAC_E2E_BUY_VALUE;
  return { qty, value, unit: wacUnit(value / qty) };
}

export function wacConsume(value: number, qty: number, out: number): number {
  if (!(out > 0) || !(qty > 0)) return 0;
  if (out >= qty) return wacMoney(value);
  return wacMoney(wacUnit(value / qty) * out);
}
