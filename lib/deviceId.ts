'use client';

import { createSecureUuid } from './secureUuid';

const STORAGE_KEY = 'seller_app_device_id';

/**
 * Получает device_id из localStorage или создаёт новый и сохраняет.
 * Вызывать только на клиенте (localStorage).
 */
export function getOrCreateDeviceId(): string {
  if (typeof window === 'undefined') return '';
  try {
    let id = window.localStorage.getItem(STORAGE_KEY);
    if (!id || id.length < 16) {
      id = createSecureUuid();
      window.localStorage.setItem(STORAGE_KEY, id);
    }
    return id;
  } catch {
    return createSecureUuid();
  }
}
