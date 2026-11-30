/** Sale-date tokens for historical invoices. Pickup / comment noise must not auto-classify. */

const MONTHS: Record<string, string> = {
  января: '01',
  февраля: '02',
  марта: '03',
  апреля: '04',
  мая: '05',
  июня: '06',
  июля: '07',
  августа: '08',
  сентября: '09',
  октября: '10',
  ноября: '11',
  декабря: '12',
  январь: '01',
  февраль: '02',
  март: '03',
  апрель: '04',
  май: '05',
  июнь: '06',
  июль: '07',
  август: '08',
  сентябрь: '09',
  октябрь: '10',
  ноябрь: '11',
  декабрь: '12',
  қаңтар: '01',
  ақпан: '02',
  наурыз: '03',
  сәуір: '04',
  мамыр: '05',
  маусым: '06',
  шілде: '07',
  тамыз: '08',
  қыркүйек: '09',
  қазан: '10',
  қараша: '11',
  желтоқсан: '12',
};

const NUMERIC =
  /\b(\d{1,2})[./-](\d{1,2})[./-](\d{2}|\d{4})\b/g;
const NAMED =
  /\b(\d{1,2})\s+([А-Яа-яЁёӘәҒғҚқҢңӨөҰұҮүҺһІі]+)\s+(\d{4})\b/gi;
const PICKUP =
  /(?:выдача|алып\s+кету|pickup|предзаказ|алдын\s*ала)/i;
const COMMENTISH =
  /(?:коммент|ватсап|whatsapp|не проверяй|начисли бонус)/i;

function pad2(n: string | number): string {
  return String(n).padStart(2, '0');
}

function year4(raw: string): string | null {
  if (raw.length === 4) {
    const y = Number(raw);
    return y >= 2000 && y <= 2100 ? raw : null;
  }
  const y = Number(raw);
  if (!Number.isFinite(y) || y < 0 || y > 99) return null;
  return String(2000 + y);
}

function validYmd(y: string, m: string, d: string): string | null {
  const mo = Number(m);
  const da = Number(d);
  if (mo < 1 || mo > 12 || da < 1 || da > 31) return null;
  const dt = new Date(`${y}-${pad2(mo)}-${pad2(da)}T12:00:00+05:00`);
  if (Number.isNaN(dt.getTime())) return null;
  const almaty = dt.toLocaleDateString('en-CA', { timeZone: 'Asia/Almaty' });
  if (almaty !== `${y}-${pad2(mo)}-${pad2(da)}`) return null;
  return `${y}-${pad2(mo)}-${pad2(da)}`;
}

export function parseSaleDateToken(raw: string): string | null {
  const t = String(raw || '').trim();
  if (!t || /скрыто|\[id\]|redacted/i.test(t)) return null;
  const iso = /^(\d{4})-(\d{2})-(\d{2})$/.exec(t);
  if (iso) return validYmd(iso[1], iso[2], iso[3]);
  const dmy = /^(\d{1,2})[./-](\d{1,2})[./-](\d{2}|\d{4})$/.exec(t);
  if (dmy) {
    const y = year4(dmy[3]);
    return y ? validYmd(y, dmy[2], dmy[1]) : null;
  }
  NAMED.lastIndex = 0;
  const named = NAMED.exec(t);
  if (named) {
    const month = MONTHS[named[2].toLowerCase().replace(/ё/g, 'е')];
    if (!month) return null;
    return validYmd(named[3], month, named[1]);
  }
  return null;
}

export type ExtractedSaleDates = {
  dates: string[];
  ambiguous: boolean;
  chosen: string | null;
};

export function extractInvoiceSaleDates(
  text: string,
  opts?: { isPreorder?: boolean; pickupDate?: string | null }
): ExtractedSaleDates {
  const pickup = parseSaleDateToken(opts?.pickupDate || '') || null;
  const found = new Set<string>();
  const lines = String(text || '').split(/\n/);
  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    if (PICKUP.test(trimmed) || COMMENTISH.test(trimmed)) continue;
    NUMERIC.lastIndex = 0;
    let m: RegExpExecArray | null;
    while ((m = NUMERIC.exec(trimmed))) {
      const ymd = parseSaleDateToken(m[0]);
      if (ymd && ymd !== pickup) found.add(ymd);
    }
    NAMED.lastIndex = 0;
    while ((m = NAMED.exec(trimmed))) {
      const month = MONTHS[m[2].toLowerCase().replace(/ё/g, 'е')];
      const ymd = month ? validYmd(m[3], month, m[1]) : null;
      if (ymd && ymd !== pickup) found.add(ymd);
    }
  }
  const dates = [...found].sort();
  if (opts?.isPreorder) {
    return { dates, ambiguous: false, chosen: null };
  }
  if (dates.length > 1) return { dates, ambiguous: true, chosen: null };
  return { dates, ambiguous: false, chosen: dates[0] || null };
}
