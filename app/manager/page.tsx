'use client';

import Link from 'next/link';
import Protected from '@/components/Protected';
import NavManager from '@/components/NavManager';
import { useAuth } from '@/lib/auth';
import { useTranslation } from '@/lib/i18n';

export default function ManagerHomePage() {
  const { profile } = useAuth();
  const { t } = useTranslation();
  const shortcuts = [
    { href: '/manager/new-order', label: t('admin.newOrder'), hint: t('manager.home') },
    { href: '/manager/orders', label: t('admin.orders'), hint: t('common.search') },
    { href: '/manager/inventory', label: t('manager.inventory'), hint: t('nav.inventory') },
    { href: '/manager/assistant', label: t('admin.assistant'), hint: t('admin.assistant') },
  ];
  return (
    <Protected role="manager">
      <div className="min-h-screen bg-white">
        <NavManager />
        <div className="p-4 pb-10">
          <h1 className="text-2xl font-bold text-gray-900 mb-2">Кабинет менеджера</h1>
          <p className="text-gray-700 mb-2">{profile?.display_name || 'Менеджер'}</p>
          <p className="text-sm text-gray-600 mb-4">
            С телефона: заказ, поиск, остатки, ИИ. Перемещения со склада и финансы компании — у
            администратора. Отмена заказа в списке недоступна; через ИИ — только если система покажет
            карточку подтверждения.
          </p>
          <ul className="grid grid-cols-1 gap-2 sm:grid-cols-2">
            {shortcuts.map((item) => (
              <li key={item.href}>
                <Link
                  href={item.href}
                  className="flex min-h-14 flex-col justify-center rounded-2xl border border-gray-200 bg-slate-50 px-4 py-3"
                >
                  <span className="font-semibold text-gray-900">{item.label}</span>
                  <span className="text-sm text-gray-600">{item.hint}</span>
                </Link>
              </li>
            ))}
          </ul>
        </div>
      </div>
    </Protected>
  );
}
