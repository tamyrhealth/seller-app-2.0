'use client';

import AppNav from '@/components/AppNav';
import { useTranslation } from '@/lib/i18n';

export const SELLER_NAV_HEIGHT_MOBILE = 96;
/** seller-nav-fab: mobile bar is AppNav .app-bottom-nav.seller-nav-fab */

export default function NavSeller() {
  const { t } = useTranslation();

  return (
    <AppNav
      groups={[
        {
          id: 'work',
          label: t('nav.groupSales'),
          items: [
            { href: '/seller', label: t('nav.home'), icon: 'home', tone: 'primary' },
            { href: '/seller/new-order', label: t('nav.newOrder'), icon: 'plus', tone: 'success' },
            { href: '/seller/orders', label: t('nav.orders'), icon: 'list' },
            { href: '/seller/preorders', label: t('nav.preorders'), icon: 'list' },
            { href: '/seller/debts', label: t('nav.debts'), icon: 'list' },
          ],
        },
        {
          id: 'stock',
          label: t('nav.groupLogistics'),
          items: [
            { href: '/seller/inventory', label: t('nav.inventory'), icon: 'warehouse' },
            { href: '/seller/goods', label: t('nav.goods'), icon: 'box' },
          ],
        },
        {
          id: 'finance',
          label: t('nav.groupFinance'),
          items: [{ href: '/seller/balance', label: t('nav.balance'), icon: 'wallet' }],
        },
      ]}
      bottomItems={[
        { href: '/seller', label: t('nav.home'), icon: 'home' },
        { href: '/seller/new-order', label: t('nav.newOrder'), icon: 'plus' },
        { href: '/seller/orders', label: t('nav.orders'), icon: 'list' },
        { href: '/seller/preorders', label: t('nav.preorders'), icon: 'list' },
      ]}
    />
  );
}
