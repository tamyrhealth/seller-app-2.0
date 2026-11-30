const UUID_V4 =
  /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export const SECURE_UUID_UNAVAILABLE =
  'Нельзя создать защищённый ключ операции в этом браузере. Откройте сайт с localhost или по HTTPS.';

function webCrypto(): Crypto | undefined {
  if (typeof globalThis === 'undefined') return undefined;
  const c = globalThis.crypto;
  return c;
}

function bytesToUuidV4(bytes: Uint8Array): string {
  const copy = new Uint8Array(bytes);
  copy[6] = (copy[6] & 0x0f) | 0x40;
  copy[8] = (copy[8] & 0x3f) | 0x80;
  const hex = Array.from(copy, (b) => b.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

export function canCreateSecureUuid(): boolean {
  const c = webCrypto();
  if (!c) return false;
  return typeof c.randomUUID === 'function' || typeof c.getRandomValues === 'function';
}

/** UUID v4 from Web Crypto / Node crypto. Rejects weak PRNG fallbacks. */
export function createSecureUuid(): string {
  const c = webCrypto();
  if (c && typeof c.randomUUID === 'function') {
    const id = c.randomUUID();
    if (UUID_V4.test(id)) return id;
  }
  if (c && typeof c.getRandomValues === 'function') {
    const bytes = new Uint8Array(16);
    c.getRandomValues(bytes);
    const id = bytesToUuidV4(bytes);
    if (!UUID_V4.test(id)) throw new Error(SECURE_UUID_UNAVAILABLE);
    return id;
  }
  throw new Error(SECURE_UUID_UNAVAILABLE);
}
