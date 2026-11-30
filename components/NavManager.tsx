'use client';

import AppNav from '@/components/AppNav';
import { useTranslation } from '@/lib/i18n';

export default function NavManager() {
  const { t } = useTranslation();

  return (
    <AppNav
      groups={[
        {
          id: 'overview',
          label: t('nav.groupOverview'),
          items: [{ href: '/manager', label: t('manager.home'), icon: 'home', tone: 'primary' }],
        },
        {
          id: 'sales',
          label: t('nav.groupSales'),
          items: [
            { href: '/manager/assistant', label: t('admin.assistant'), icon: 'spark' },
            { href: '/manager/new-order', label: t('admin.newOrder'), icon: 'plus', tone: 'success' },
            { href: '/manager/orders', label: t('admin.orders'), icon: 'list' },
          ],
        },
        {
          id: 'logistics',
          label: t('nav.groupLogistics'),
          items: [
            { href: '/manager/inventory', label: t('manager.inventory'), icon: 'warehouse' },
            { href: '/manager/seller-goods', label: t('sellerGoods.nav'), icon: 'box' },
          ],
        },
        {
          id: 'finance',
          label: t('nav.groupFinance'),
          items: [{ href: '/manager/seller-balances', label: t('sellerBalances.nav'), icon: 'wallet' }],
        },
      ]}
      bottomItems={[
        { href: '/manager', label: t('manager.home'), icon: 'home' },
        { href: '/manager/orders', label: t('admin.orders'), icon: 'list' },
        { href: '/manager/new-order', label: t('admin.newOrder'), icon: 'plus' },
        { href: '/manager/assistant', label: t('admin.assistant'), icon: 'spark' },
      ]}
    />
  );
}
