'use client';

import { useEffect, useMemo, useState } from 'react';
import { supabase } from '@/lib/supabaseClient';
import { useTranslation } from '@/lib/i18n';
import { displayOrderNumber, parseOrderNumberQuery } from '@/lib/orderNumber';
import { isCanceledStatus, orderStatusI18nKey } from '@/lib/orderStatus';
import type { City, Order, Profile } from '@/lib/types';
import { orderCustomerDisplay } from '@/lib/orderCustomer';
import { useAuth } from '@/lib/auth';
import { useUserUiState } from '@/lib/useUserUiState';
import TableScroll from '@/components/TableScroll';

function formatMoney(n: number) {
  return new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 0 }).format(n);
}

function formatDate(s: string) {
  return new Date(s).toLocaleString('ru-KZ', {
    day: '2-digit',
    month: '2-digit',
    year: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
  });
}

const PAYMENT_LABELS: Record<string, string> = {
  cash: 'Наличные',
  kaspi: 'Kaspi QR',
  card: 'Карта',
  transfer: 'Перевод',
  debt: 'В долг',
};

function formatPaymentType(pt: string | null | undefined): string {
  if (!pt) return '—';
  return PAYMENT_LABELS[pt] ?? pt;
}

const LIST_SELECT =
  'id, order_number, created_at, sold_at, total_sum, status, payment_type, city_id, seller_id, is_preorder, preorder_status, is_debt, debt_status, pickup_date, is_historical';

const DETAIL_SELECT = `${LIST_SELECT}, comment, fulfilled_at, debt_due_at, debt_paid_at, debt_customer_name, debt_customer_phone, debt_note, customer_name, customer_phone, order_items(id, product_name_snapshot, qty, price, line_sum, is_gift)`;

type BrowseFilters = {
  filterCity: string;
  filterSeller: string;
  filterStatus: string;
  numberSearch: string;
};

export default function OrderBrowse() {
  const { t } = useTranslation();
  const { profile } = useAuth();
  const [orders, setOrders] = useState<Order[]>([]);
  const [cities, setCities] = useState<City[]>([]);
  const [sellers, setSellers] = useState<Profile[]>([]);
  const [filters, setFilters] = useUserUiState<BrowseFilters>(profile?.id, 'order-browse', {
    filterCity: '',
    filterSeller: '',
    filterStatus: '',
    numberSearch: '',
  });
  const filterCity = filters.filterCity;
  const filterSeller = filters.filterSeller;
  const filterStatus = filters.filterStatus;
  const numberSearch = filters.numberSearch;
  const setFilterCity = (filterCity: string) => setFilters((prev) => ({ ...prev, filterCity }));
  const setFilterSeller = (filterSeller: string) => setFilters((prev) => ({ ...prev, filterSeller }));
  const setFilterStatus = (filterStatus: string) => setFilters((prev) => ({ ...prev, filterStatus }));
  const setNumberSearch = (numberSearch: string) => setFilters((prev) => ({ ...prev, numberSearch }));
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [detail, setDetail] = useState<Order | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');

  const cityMap = useMemo(() => new Map(cities.map((c) => [c.id, c.name])), [cities]);
  const sellerMap = useMemo(
    () => new Map(sellers.map((p) => [p.id, p.display_name || p.id.slice(0, 8)])),
    [sellers]
  );

  useEffect(() => {
    const syncFromUrl = () => {
      const p = new URLSearchParams(window.location.search);
      setSelectedId(p.get('id'));
    };
    syncFromUrl();
    window.addEventListener('popstate', syncFromUrl);
    return () => window.removeEventListener('popstate', syncFromUrl);
  }, []);

  useEffect(() => {
    supabase.from('cities').select('id, name, is_active').order('name').then(({ data }) => setCities(data || []));
    supabase
      .from('profiles')
      .select('id, display_name, role, city_id')
      .eq('role', 'seller')
      .then(({ data }) => setSellers((data || []) as Profile[]));
  }, []);

  useEffect(() => {
    let cancelled = false;
    setLoading(true);
    (async () => {
      let q = supabase.from('orders').select(LIST_SELECT).order('created_at', { ascending: false }).limit(400);
      if (filterCity) q = q.eq('city_id', filterCity);
      if (filterSeller) q = q.eq('seller_id', filterSeller);
      if (filterStatus) q = q.eq('status', filterStatus);
      const parsed = parseOrderNumberQuery(numberSearch);
      if (parsed) q = q.eq('order_number', parsed);
      else if (numberSearch.trim()) q = q.ilike('order_number', `%${numberSearch.trim()}%`);
      const { data, error: err } = await q;
      if (cancelled) return;
      if (err) {
        setError(err.message);
        setOrders([]);
      } else {
        setError('');
        setOrders((data || []) as Order[]);
      }
      setLoading(false);
    })();
    return () => {
      cancelled = true;
    };
  }, [filterCity, filterSeller, filterStatus, numberSearch]);

  useEffect(() => {
    if (!selectedId) {
      setDetail(null);
      return;
    }
    supabase
      .from('orders')
      .select(DETAIL_SELECT)
      .eq('id', selectedId)
      .maybeSingle()
      .then(({ data, error: err }) => {
        if (err) setError(err.message);
        else setDetail((data as Order) || null);
      });
  }, [selectedId]);

  return (
    <div>
      <div className="grid gap-2 mb-4 md:grid-cols-4">
        <input
          value={numberSearch}
          onChange={(e) => setNumberSearch(e.target.value)}
          placeholder={`${t('common.search')} N000001`}
          className="min-h-11 px-3 py-2 border border-gray-300 rounded-lg bg-white text-gray-900 text-base"
        />
        <select
          value={filterCity}
          onChange={(e) => setFilterCity(e.target.value)}
          className="min-h-11 px-3 py-2 border border-gray-300 rounded-lg bg-white text-gray-900"
        >
          <option value="">{t('admin.allCities')}</option>
          {cities.map((c) => (
            <option key={c.id} value={c.id}>
              {c.name}
            </option>
          ))}
        </select>
        <select
          value={filterSeller}
          onChange={(e) => setFilterSeller(e.target.value)}
          className="min-h-11 px-3 py-2 border border-gray-300 rounded-lg bg-white text-gray-900"
        >
          <option value="">{t('admin.allSellers')}</option>
          {sellers.map((s) => (
            <option key={s.id} value={s.id}>
              {s.display_name || s.id.slice(0, 8)}
            </option>
          ))}
        </select>
        <select
          value={filterStatus}
          onChange={(e) => setFilterStatus(e.target.value)}
          className="min-h-11 px-3 py-2 border border-gray-300 rounded-lg bg-white text-gray-900"
        >
          <option value="">{t('admin.allStatuses')}</option>
          <option value="confirmed">{t('orders.status.confirmed')}</option>
          <option value="canceled">{t('orders.status.canceled')}</option>
        </select>
      </div>
      {error && <p className="text-red-700 text-sm mb-2">{error}</p>}
      {loading ? (
        <p className="text-gray-900">{t('common.loading')}</p>
      ) : orders.length === 0 ? (
        <p className="text-gray-600">{t('orders.noData')}</p>
      ) : (
        <>
        <div className="lg:hidden space-y-2">
          {orders.map((o) => (
            <button
              type="button"
              key={o.id}
              onClick={() => setSelectedId(o.id)}
              className="w-full text-left rounded-xl border border-gray-200 bg-white p-3 min-h-11"
            >
              <div className="flex items-start justify-between gap-2">
                <p className="font-medium text-gray-900 truncate">{displayOrderNumber(o)}</p>
                <p className="tabular-money shrink-0 text-gray-900">{formatMoney(o.total_sum)} ₸</p>
              </div>
              <p className="mt-1 text-xs text-gray-600 truncate">
                {formatDate(o.sold_at || o.created_at)} · {cityMap.get(o.city_id) || '—'} · {sellerMap.get(o.seller_id) || '—'}
              </p>
              <p className="mt-1">
                <span
                  className={`px-2 py-0.5 text-xs font-medium rounded ${
                    isCanceledStatus(o.status) ? 'bg-red-100 text-red-700' : 'bg-green-100 text-green-800'
                  }`}
                >
                  {t(orderStatusI18nKey(o.status))}
                </span>
                {o.is_preorder ? <span className="ml-1 text-xs text-gray-500">{t('admin.preorderBadgeShort')}</span> : null}
                {o.is_debt ? <span className="ml-1 text-xs text-orange-600">{t('admin.debtBadgeShort')}</span> : null}
                {o.is_historical ? (
                  <span className="ml-1 text-xs text-slate-700">{t('admin.historicalBadge')}</span>
                ) : null}
              </p>
            </button>
          ))}
        </div>
        <TableScroll className="hidden lg:block rounded-lg border border-gray-200" minWidth="40rem">
          <table className="w-full min-w-[640px] text-sm">
            <thead className="bg-gray-100 text-gray-900">
              <tr>
                <th className="p-2 text-left whitespace-nowrap">{t('admin.orderNumber')}</th>
                <th className="p-2 text-left whitespace-nowrap">{t('admin.date')}</th>
                <th className="p-2 text-left whitespace-nowrap">{t('admin.city')}</th>
                <th className="p-2 text-left whitespace-nowrap">{t('admin.seller')}</th>
                <th className="p-2 text-right whitespace-nowrap">{t('admin.amount')}</th>
                <th className="p-2 text-left">{t('common.status')}</th>
                <th className="p-2 text-left" />
              </tr>
            </thead>
            <tbody>
              {orders.map((o) => (
                <tr key={o.id} className="border-t border-gray-200">
                  <td className="p-2 whitespace-nowrap font-medium text-gray-900">{displayOrderNumber(o)}</td>
                  <td className="p-2 whitespace-nowrap text-gray-900">{formatDate(o.sold_at || o.created_at)}</td>
                  <td className="p-2 whitespace-nowrap text-gray-900">{cityMap.get(o.city_id) || '—'}</td>
                  <td className="p-2 whitespace-nowrap text-gray-900">{sellerMap.get(o.seller_id) || '—'}</td>
                  <td className="p-2 text-right whitespace-nowrap text-gray-900 tabular-money">{formatMoney(o.total_sum)} ₸</td>
                  <td className="p-2">
                    <span
                      className={`px-2 py-0.5 text-xs font-medium rounded ${
                        isCanceledStatus(o.status) ? 'bg-red-100 text-red-700' : 'bg-green-100 text-green-800'
                      }`}
                    >
                      {t(orderStatusI18nKey(o.status))}
                    </span>
                    {o.is_preorder ? (
                      <span className="ml-1 text-xs text-gray-500">{t('admin.preorderBadgeShort')}</span>
                    ) : null}
                    {o.is_debt ? (
                      <span className="ml-1 text-xs text-orange-600">{t('admin.debtBadgeShort')}</span>
                    ) : null}
                    {o.is_historical ? (
                      <span className="ml-1 text-xs text-slate-700">{t('admin.historicalBadge')}</span>
                    ) : null}
                  </td>
                  <td className="p-2">
                    <button type="button" onClick={() => setSelectedId(o.id)} className="min-h-11 px-2 text-blue-700 underline">
                      {t('admin.details')}
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </TableScroll>
        </>
      )}

      {detail && (
        <div className="fixed inset-0 bg-black/30 flex items-end sm:items-center justify-center p-0 sm:p-4 z-50" onClick={() => setSelectedId(null)}>
          <div
            className="bg-white rounded-t-2xl sm:rounded-xl p-4 sm:p-6 max-w-md w-full max-h-[min(92dvh,var(--app-vvh,92dvh))] overflow-auto pb-[max(1rem,env(safe-area-inset-bottom))]"
            onClick={(e) => e.stopPropagation()}
          >
            <h2 className="font-bold mb-2 text-gray-900">
              {t('admin.orderId')} {displayOrderNumber(detail)}
            </h2>
            <p className="mb-2">
              <span
                className={`px-2 py-0.5 text-xs font-medium rounded ${
                  isCanceledStatus(detail.status) ? 'bg-red-100 text-red-700' : 'bg-green-100 text-green-800'
                }`}
              >
                {t(orderStatusI18nKey(detail.status))}
              </span>
              {detail.is_preorder === true && (
                <span className="ml-2 text-sm text-gray-700">
                  {detail.preorder_status === 'fulfilled' ? t('admin.preorderIssued') : t('orders.preorder')}
                </span>
              )}
              {detail.is_debt && (
                <span className="ml-2 text-sm text-orange-700">
                  {detail.debt_status === 'paid' ? t('admin.debtFull') : t('admin.debtActive')}
                </span>
              )}
            </p>
            <p className="text-gray-900">
              {t('admin.date')}: {formatDate(detail.sold_at || detail.created_at)}
            </p>
            <p className="text-gray-900">
              {t('admin.city')}: {cityMap.get(detail.city_id) || '—'}
            </p>
            <p className="text-gray-900">
              {t('admin.seller')}: {sellerMap.get(detail.seller_id) || '—'}
            </p>
            <p className="text-gray-900">
              {t('admin.amount')}: <span className="tabular-money">{formatMoney(detail.total_sum)} ₸</span>
            </p>
            <p className="text-gray-900">
              {t('common.payment')}: {formatPaymentType(detail.payment_type)}
            </p>
            {detail.pickup_date && (
              <p className="text-gray-900">
                {t('admin.planPickup')}: {new Date(detail.pickup_date).toLocaleDateString('ru-KZ')}
              </p>
            )}
            {detail.fulfilled_at && (
              <p className="text-gray-900">
                {t('admin.issued')}: {formatDate(detail.fulfilled_at)}
              </p>
            )}
            {detail.is_debt && (
              <>
                <p className="text-gray-900">
                  {t('common.client')}: {orderCustomerDisplay(detail)}
                </p>
                <p className="text-gray-900">
                  {t('admin.debtDue')}: {detail.debt_due_at ? new Date(detail.debt_due_at).toLocaleDateString('ru-KZ') : '—'}
                </p>
                {detail.debt_paid_at && (
                  <p className="text-gray-900">
                    {t('admin.paidAt')}: {formatDate(detail.debt_paid_at)}
                  </p>
                )}
                {detail.debt_note && (
                  <p className="text-sm text-gray-600">
                    {t('admin.note')}: {detail.debt_note}
                  </p>
                )}
              </>
            )}
            {detail.comment && (
              <p className="text-gray-900">
                {t('admin.comment')}: {detail.comment}
              </p>
            )}
            <div className="mt-3 space-y-1 text-gray-900">
              {detail.order_items?.map((item) => (
                <div key={item.id} className="text-sm">
                  {item.product_name_snapshot} × {item.qty}
                  {item.is_gift ? ` ${t('common.gift')}` : ` · ${formatMoney(item.price)} ₸ = ${formatMoney(item.line_sum ?? 0)} ₸`}
                </div>
              ))}
            </div>
            <button
              type="button"
              onClick={() => setSelectedId(null)}
              className="mt-4 w-full min-h-11 py-2 bg-gray-300 rounded-lg"
            >
              {t('common.close')}
            </button>
          </div>
        </div>
      )}
    </div>
  );
}
