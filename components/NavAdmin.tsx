'use client';

import AppNav from '@/components/AppNav';
import { useTranslation } from '@/lib/i18n';

export default function NavAdmin() {
  const { t } = useTranslation();

  return (
    <AppNav
      groups={[
        {
          id: 'overview',
          label: t('nav.groupOverview'),
          items: [
            { href: '/admin', label: t('admin.dashboard'), icon: 'home', tone: 'primary' },
            { href: '/admin/stats', label: t('stats.nav'), icon: 'chart' },
            { href: '/admin/map', label: t('map.nav'), icon: 'map' },
          ],
        },
        {
          id: 'sales',
          label: t('nav.groupSales'),
          items: [
            { href: '/admin/assistant', label: t('admin.assistant'), icon: 'spark' },
            { href: '/admin/new-order', label: t('admin.newOrder'), icon: 'plus', tone: 'success' },
            { href: '/admin/orders', label: t('admin.orders'), icon: 'list' },
            { href: '/admin/customers', label: t('customers.nav'), icon: 'users' },
            { href: '/admin/missed-orders', label: t('nav.missedOrders'), icon: 'list' },
          ],
        },
        {
          id: 'logistics',
          label: t('nav.groupLogistics'),
          items: [
            { href: '/admin/products', label: t('admin.products'), icon: 'box' },
            { href: '/admin/locations', label: t('admin.locations'), icon: 'warehouse' },
            { href: '/admin/purchase-lots', label: t('purchaseLots.nav'), icon: 'box' },
            { href: '/admin/seller-goods', label: t('sellerGoods.nav'), icon: 'box' },
            { href: '/admin/losses', label: t('admin.losses'), icon: 'box' },
          ],
        },
        {
          id: 'finance',
          label: t('nav.groupFinance'),
          items: [
            { href: '/admin/finance', label: t('finance.nav'), icon: 'wallet' },
            { href: '/admin/seller-balances', label: t('sellerBalances.nav'), icon: 'wallet' },
            { href: '/admin/seller-tariffs', label: t('sellerTariffs.nav'), icon: 'wallet' },
          ],
        },
        {
          id: 'analytics',
          label: t('nav.groupAnalytics'),
          items: [
            { href: '/admin/abc', label: t('abc.nav'), icon: 'chart' },
            { href: '/admin/forecast', label: t('forecast.nav'), icon: 'chart' },
          ],
        },
        {
          id: 'admin',
          label: t('nav.groupAdmin'),
          items: [
            { href: '/admin/setup', label: t('setup.nav'), icon: 'list' },
            { href: '/admin/users', label: t('admin.users'), icon: 'users' },
            { href: '/admin/activity', label: t('admin.activity'), icon: 'list' },
            { href: '/admin/historical-import', label: t('histImport.nav'), icon: 'list' },
          ],
        },
      ]}
      bottomItems={[
        { href: '/admin', label: t('admin.dashboard'), icon: 'home' },
        { href: '/admin/orders', label: t('admin.orders'), icon: 'list' },
        { href: '/admin/new-order', label: t('admin.newOrder'), icon: 'plus' },
        { href: '/admin/assistant', label: t('admin.assistant'), icon: 'spark' },
      ]}
    />
  );
}
