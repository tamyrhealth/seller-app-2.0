import { ymdInTz } from './datetime';

const ALMATY = 'Asia/Almaty';

/** datetime-local value as Asia/Almaty (UTC+5, no DST). */
export function almatyDateTimeLocalValue(d = new Date()): string {
  const ymd = ymdInTz(d, ALMATY);
  const time = d.toLocaleTimeString('en-GB', {
    timeZone: ALMATY,
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  });
  return `${ymd}T${time}`;
}

export function parseAlmatyDateTimeLocal(value: string): Date {
  const m = /^(\d{4}-\d{2}-\d{2})T(\d{2}):(\d{2})/.exec(String(value || '').trim());
  if (!m) return new Date(NaN);
  return new Date(`${m[1]}T${m[2]}:${m[3]}:00+05:00`);
}

/** True only when the Almaty calendar date is strictly before today. Same-day is a current sale. */
export function isAlmatyBackdatedSale(soldAt: Date, now = new Date()): boolean {
  if (Number.isNaN(soldAt.getTime())) return false;
  return ymdInTz(soldAt, ALMATY) < ymdInTz(now, ALMATY);
}
