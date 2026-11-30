/** sessionStorage drafts for unfinished forms. No secrets, no passwords. */

const PREFIX = 'seller-form-draft:v1:';

export function formDraftKey(parts: {
  userId: string;
  role: string;
  form: string;
  entity?: string;
}): string {
  return `${PREFIX}${parts.userId}:${parts.role}:${parts.form}:${parts.entity || '_'}`;
}

export function readFormDraft<T>(key: string): T | null {
  if (typeof window === 'undefined') return null;
  try {
    const raw = sessionStorage.getItem(key);
    if (!raw) return null;
    return JSON.parse(raw) as T;
  } catch {
    return null;
  }
}

export function writeFormDraft(key: string, value: unknown): void {
  if (typeof window === 'undefined') return;
  try {
    sessionStorage.setItem(key, JSON.stringify(value));
  } catch {
    /* quota / private mode */
  }
}

export function clearFormDraft(key: string): void {
  if (typeof window === 'undefined') return;
  try {
    sessionStorage.removeItem(key);
  } catch {
    /* ignore */
  }
}

export function clearFormDraftsForUser(userId: string): void {
  if (typeof window === 'undefined') return;
  try {
    const prefix = `${PREFIX}${userId}:`;
    const keys: string[] = [];
    for (let i = 0; i < sessionStorage.length; i += 1) {
      const k = sessionStorage.key(i);
      if (k && k.startsWith(prefix)) keys.push(k);
    }
    for (const k of keys) sessionStorage.removeItem(k);
  } catch {
    /* ignore */
  }
}
