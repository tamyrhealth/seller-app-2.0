'use client';

import { useEffect, useMemo, useRef, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import Protected from '@/components/Protected';
import NavAdmin from '@/components/NavAdmin';
import NavManager from '@/components/NavManager';
import { supabase } from '@/lib/supabaseClient';
import { useAuth } from '@/lib/auth';
import { isSessionError } from '@/lib/supabaseHelpers';
import { useTranslation } from '@/lib/i18n';
import { useEnsureActiveDevice } from '@/lib/useEnsureActiveDevice';
import {
  buildClientOrderFingerprint,
  peekOrderIdempotencyKey,
  invalidateOrderIdempotencyKey,
  releaseConfirmedOrderAttempt,
  runConfirmOrderOnce,
} from '@/lib/orderIdempotency';
import type { Product, PaymentType } from '@/lib/types';
import { PRODUCT_CATALOG_SELECT } from '@/lib/types';
import { CATALOG_INVENTORY_SELECT, stockFromInventoryRow, type CatalogProduct } from '@/lib/orderCatalogStock';
import { applyCustomerToConfirmPayload } from '@/lib/orderCustomer';
import { clearOrderFormDraft, useOrderFormDraft, type OrderFormDraft } from '@/lib/orderFormDraft';
import SimilarOrdersWarning from '@/components/SimilarOrdersWarning';
import {
  lookupSimilarOrders,
  similarCompositionKey,
  similarMatchIds,
  similarMatchesAcknowledged,
  type SimilarAck,
  type SimilarOrderMatch,
} from '@/lib/similarOrders';
import { almatyDateTimeLocalValue, isAlmatyBackdatedSale, parseAlmatyDateTimeLocal } from '@/lib/orderSoldAt';

function formatMoney(n: number) {
  return new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 0 }).format(n);
}

function hasMoreThan3Decimals(n: number) {
  const s = String(n);
  const dot = s.indexOf('.');
  if (dot === -1) return false;
  return s.slice(dot + 1).replace(/0+$/, '').length > 3;
}

function localDateTimeInputValue(d = new Date()) {
  return almatyDateTimeLocalValue(d);
}

function qtyValidationError(qty: number, unit: string | null | undefined): string | null {
  if (isNaN(qty) || qty <= 0) return 'Введите корректное количество';
  if (unit === 'kg') {
    if (hasMoreThan3Decimals(qty)) return 'Для кг допускается не больше 3 знаков после запятой';
    return null;
  }
  if (!Number.isInteger(qty)) return 'Для этого товара количество должно быть целым';
  return null;
}

interface SellerOption {
  id: string;
  display_name: string | null;
  city_id: string | null;
  city_name: string | null;
  city_is_active: boolean;
}

interface CartItem {
  product_id: string;
  product_name: string;
  price_retail: number;
  qty: number;
  customPrice: string;
  qty_on_hand: number;
  unit: string;
}

export default function AdminNewOrderPage() {
  const { profile, authReady, signOut } = useAuth();
  const { t } = useTranslation();
  const ensureActive = useEnsureActiveDevice();
  const router = useRouter();

  const [products, setProducts] = useState<CatalogProduct[]>([]);
  const [search, setSearch] = useState('');
  const [cart, setCart] = useState<CartItem[]>([]);
  const [paymentType, setPaymentType] = useState<PaymentType | ''>('');
  const [comment, setComment] = useState('');
  const [orderType, setOrderType] = useState<'ordinary' | 'preorder' | 'debt'>('ordinary');
  const [pickupDate, setPickupDate] = useState('');
  const [debtCustomerPhone, setDebtCustomerPhone] = useState('');
  const [debtCustomerName, setDebtCustomerName] = useState('');
  const [debtDueAt, setDebtDueAt] = useState('');
  const [debtNote, setDebtNote] = useState('');
  const [soldAtLocal, setSoldAtLocal] = useState(localDateTimeInputValue);
  const [pendingReview, setPendingReview] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const submitGate = useRef(false);
  const [error, setError] = useState<string | null>(null);
  const [similarWarning, setSimilarWarning] = useState<SimilarOrderMatch[]>([]);
  const [similarAck, setSimilarAck] = useState<SimilarAck | null>(null);
  const [sellers, setSellers] = useState<SellerOption[]>([]);
  const [selectedSellerId, setSelectedSellerId] = useState('');
  const [sellersLoading, setSellersLoading] = useState(true);

  const selectedSeller = sellers.find((seller) => seller.id === selectedSellerId) ?? null;
  const cityId = selectedSeller?.city_id ?? null;
  const formDraft = useMemo<OrderFormDraft>(
    () => ({
      selectedSellerId,
      search,
      cart,
      paymentType,
      comment,
      orderType,
      pickupDate,
      debtCustomerPhone,
      debtCustomerName,
      debtDueAt,
      debtNote,
      soldAtLocal,
    }),
    [
      selectedSellerId,
      search,
      cart,
      paymentType,
      comment,
      orderType,
      pickupDate,
      debtCustomerPhone,
      debtCustomerName,
      debtDueAt,
      debtNote,
      soldAtLocal,
    ]
  );
  useOrderFormDraft(profile?.id, 'staff-new-order', formDraft, (saved) => {
    setSelectedSellerId(saved.selectedSellerId || '');
    setSearch(saved.search || '');
    setCart(saved.cart || []);
    setPaymentType(saved.paymentType || '');
    setComment(saved.comment || '');
    setOrderType(saved.orderType || 'ordinary');
    setPickupDate(saved.pickupDate || '');
    setDebtCustomerPhone(saved.debtCustomerPhone || '');
    setDebtCustomerName(saved.debtCustomerName || '');
    setDebtDueAt(saved.debtDueAt || '');
    setDebtNote(saved.debtNote || '');
    if (saved.soldAtLocal) setSoldAtLocal(saved.soldAtLocal);
  });

  const filteredProducts = useMemo(() => {
    return products.filter((p) => p.is_active && p.name.toLowerCase().includes(search.toLowerCase()));
  }, [products, search]);

  useEffect(() => {
    if (!authReady || !profile?.id) {
      setSellersLoading(false);
      return;
    }
    let cancelled = false;
    setSellersLoading(true);
    (async () => {
      const { data, error: sellersError } = await supabase
        .from('profiles')
        .select('id, display_name, city_id, is_active, cities(name, is_active)')
        .eq('role', 'seller')
        .eq('is_active', true)
        .order('display_name');
      if (cancelled) return;
      if (sellersError) {
        if (isSessionError(sellersError)) {
          signOut(t('auth.sessionExpired'));
          return;
        }
        setError(sellersError.message);
        setSellers([]);
      } else {
        setSellers(
          (data || []).map((row) => {
            const city = row.cities as { name?: string; is_active?: boolean } | { name?: string; is_active?: boolean }[] | null;
            const cityRow = Array.isArray(city) ? city[0] : city;
            return {
              id: row.id,
              display_name: row.display_name,
              city_id: row.city_id,
              city_name: cityRow?.name ?? null,
              city_is_active: cityRow?.is_active !== false,
            };
          })
        );
      }
      setSellersLoading(false);
    })();
    return () => {
      cancelled = true;
    };
  }, [authReady, profile?.id, signOut]);

  useEffect(() => {
    if (!authReady || !profile?.id) {
      setLoading(false);
      return;
    }
    if (!selectedSellerId) {
      setProducts([]);
      setLoading(false);
      return;
    }
    if (!cityId) {
      setProducts([]);
      setLoading(false);
      setError('У выбранного продавца не указан город. Создание заказа невозможно.');
      return;
    }
    let cancelled = false;
    setLoading(true);
    setError(null);
    (async () => {
      try {
        const [{ data: catalog, error: pErr }, { data: inv, error: iErr }] = await Promise.all([
          supabase.from('products').select(PRODUCT_CATALOG_SELECT).eq('is_active', true),
          supabase.from('inventory').select(CATALOG_INVENTORY_SELECT).eq('city_id', cityId),
        ]);
        if (cancelled) return;
        const qErr = pErr || iErr;
        if (qErr) {
          if (isSessionError(qErr)) {
            signOut(t('auth.sessionExpired'));
            return;
          }
          setError(qErr.message);
          return;
        }
        const stock = new Map(
          (inv || []).map((row) => [row.product_id as string, stockFromInventoryRow(row)])
        );
        const rows: CatalogProduct[] = [];
        for (const prod of (catalog || []) as Product[]) {
          rows.push({
            ...prod,
            inventory: stock.get(prod.id) || stockFromInventoryRow({ qty_on_hand: 0, qty_reserved: 0 }),
          });
        }
        rows.sort((a, b) => {
          const aOrder = a.sort_order ?? Number.POSITIVE_INFINITY;
          const bOrder = b.sort_order ?? Number.POSITIVE_INFINITY;

          if (aOrder !== bOrder) return aOrder - bOrder;
          return (a.name || '').localeCompare(b.name || '');
        });
        setProducts(rows);
      } catch (err) {
        if (!cancelled) setError(err instanceof Error ? err.message : t('common.errorLoad'));
      } finally {
        if (!cancelled) setLoading(false);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [authReady, profile?.id, selectedSellerId, cityId, signOut]);

  const isPreorder = orderType === 'preorder';
  const isDebt = orderType === 'debt';

  function addToCart(p: CatalogProduct) {
    const qty = p.inventory?.qty_available ?? 0;
    if (!isPreorder && !isDebt && qty <= 0) return;
    const maxQty = isPreorder ? 999 : qty;
    const existing = cart.find((c) => c.product_id === p.id);
    if (existing) {
      if ((existing.qty ?? 0) >= maxQty) return;
      setCart(cart.map((c) => (c.product_id === p.id ? { ...c, qty: (c.qty ?? 0) + 1 } : c)));
    } else {
      setCart([
        ...cart,
        {
          product_id: p.id,
          product_name: p.name,
          price_retail: p.price_retail,
          qty: 1,
          customPrice: '',
          qty_on_hand: isPreorder ? maxQty : qty,
          unit: p.unit,
        },
      ]);
    }
  }

  function updateCartQty(productId: string, delta: number) {
    setCart((prev) =>
      prev
        .map((c) => {
          if (c.product_id !== productId) return c;
          const maxTotal = isPreorder ? 999 : c.qty_on_hand;
          const newQty = Math.max(0, Math.min(maxTotal, (c.qty ?? 0) + delta));
          return { ...c, qty: newQty };
        })
        .filter((c) => (c.qty ?? 0) > 0)
    );
  }

  function updateCustomPrice(productId: string, value: string) {
    setCart(cart.map((c) => (c.product_id === productId ? { ...c, customPrice: value } : c)));
  }

  function getPrice(item: CartItem): number {
    const n = parseFloat(item.customPrice);
    if (!isNaN(n) && n >= 0) return n;
    return item.price_retail;
  }

  const totalSum = cart.reduce((acc, item) => acc + getPrice(item) * (item.qty ?? 0), 0);

  const canSubmit =
    cart.length > 0 &&
    !!profile?.id &&
    !!selectedSeller?.id &&
    !!cityId &&
    selectedSeller.city_is_active !== false &&
    (isPreorder || isDebt || cart.every((c) => (c.qty ?? 0) <= c.qty_on_hand)) &&
    (orderType === 'ordinary' || orderType === 'preorder' ? !!paymentType : true) &&
    (orderType !== 'debt' || debtCustomerPhone.trim() !== '');

  useEffect(() => {
    if (cart.length === 0 && profile?.id) {
      try {
        releaseConfirmedOrderAttempt(profile.id);
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Нельзя подготовить ключ операции.');
      }
    }
  }, [cart.length, profile?.id]);

  useEffect(() => {
    setSimilarWarning([]);
    setSimilarAck(null);
  }, [cart, cityId, selectedSellerId, debtCustomerPhone, orderType]);

  async function handleConfirm(ackOverride?: SimilarAck | null) {
    if (submitGate.current || submitting) return;
    if (!canSubmit || !profile?.id || !selectedSeller?.id || !cityId) return;
    submitGate.current = true;
    setSubmitting(true);
    setError(null);
    setPendingReview(null);
    try {
    if (!(await ensureActive())) {
      return;
    }
    const isDebtToggle = orderType === 'debt';
    const phone = (debtCustomerPhone ?? '').toString().trim();
    if (isDebtToggle && !phone) {
      setError(t('newOrder.debtPhoneRequired'));
      return;
    }
    if (isPreorder && !paymentType) {
      alert(t('newOrder.mustSelectPayment'));
      return;
    }
    if (!isPreorder && !isDebtToggle) {
      const over = cart.find((c) => (c.qty ?? 0) > c.qty_on_hand);
      if (over) {
        setError(t('newOrder.insufficientStock'));
        return;
      }
    }
    for (const item of cart) {
      const qtyErr = qtyValidationError(item.qty ?? 0, item.unit);
      if (qtyErr) {
        setError(`${item.product_name}: ${qtyErr}`);
        return;
      }
    }
    const todayYYYYMMDD = new Date().toISOString().slice(0, 10);
      const items = cart.map((item) => ({
        product_id: item.product_id,
        qty: item.qty ?? 0,
        price: getPrice(item).toString(),
      }));
      const isPreorderToggle = orderType === 'preorder';
      const pickedDate = pickupDate && pickupDate.trim() !== '' ? pickupDate.trim() : null;

      const pickup = isPreorderToggle ? (pickedDate ?? todayYYYYMMDD) : null;
      const customerName = (debtCustomerName ?? '').toString().trim() || null;
      const debtDue = isDebtToggle ? (debtDueAt ?? '').toString().trim() || null : null;
      const debtNoteVal = isDebtToggle ? (debtNote ?? '').toString().trim() || null : null;
      const commentVal = isDebtToggle ? null : comment || null;
      const paymentVal = isDebtToggle ? 'debt' : paymentType || null;
      const isAdminActor = profile.role === 'admin';
      const soldAtDate = isAdminActor && soldAtLocal ? parseAlmatyDateTimeLocal(soldAtLocal) : new Date();
      if (isAdminActor && Number.isNaN(soldAtDate.getTime())) {
        setError('Укажите корректную дату и время продажи');
        return;
      }
      if (isAdminActor && soldAtDate.getTime() > Date.now() + 2 * 60 * 1000) {
        setError('Дата продажи не может быть в будущем');
        return;
      }
      const isMissed = isAdminActor && isAlmatyBackdatedSale(soldAtDate);
      if (isMissed && isPreorderToggle) {
        setError('Пропущенный предзаказ задним числом недоступен');
        return;
      }
      const soldAtIso = soldAtDate.toISOString();

      const payload: Record<string, unknown> = {
        seller_id: selectedSeller.id,
        city_id: cityId,
        items,
        payment_type: paymentVal,
        comment: commentVal,
        is_preorder: isPreorderToggle && !isDebtToggle,
        pickup_date: isDebtToggle ? null : pickup,
      };
      if (isMissed) {
        payload.sold_at = soldAtIso;
      }

      applyCustomerToConfirmPayload(payload, {
        isDebt: isDebtToggle,
        name: customerName,
        phone: phone || null,
        debtDueAt: debtDue,
        debtNote: debtNoteVal,
      });

      const fingerprint = buildClientOrderFingerprint({
        actorUserId: profile.id,
        sellerId: selectedSeller.id,
        cityId,
        isPreorder: Boolean(payload.is_preorder),
        isDebt: isDebtToggle,
        paymentType: paymentVal,
        comment: commentVal,
        pickupDate: pickup,
        debtCustomerPhone: isDebtToggle ? phone : null,
        debtCustomerName: isDebtToggle ? customerName : null,
        debtDueAt: debtDue,
        debtNote: debtNoteVal,
        customerName,
        customerPhone: phone || null,
        soldAt: isMissed ? soldAtIso : null,
        items,
      });
      const composition = similarCompositionKey({
        sellerId: selectedSeller.id,
        cityId,
        customerPhone: phone || null,
        items,
      });
      const similar = await lookupSimilarOrders(supabase, {
        sellerId: selectedSeller.id,
        cityId,
        items,
        customerPhone: phone || null,
        excludeIdempotencyKey: peekOrderIdempotencyKey(profile.id, fingerprint),
      });
      if (!similar.ok) {
        setError(similar.error);
        return;
      }
      const ack = ackOverride === undefined ? similarAck : ackOverride;
      if (
        similar.result.matches.length > 0 &&
        !similarMatchesAcknowledged(ack, composition, similar.result.matches)
      ) {
        setSimilarWarning(similar.result.matches);
        return;
      }
      setSimilarWarning([]);
      const orderId = await runConfirmOrderOnce(profile.id, fingerprint, async (idempotencyKey) => {
        payload.idempotency_key = idempotencyKey;
        if (isMissed) {
          const { data, error: rpcError } = await supabase.rpc('confirm_missed_order', {
            payload,
          });
          if (rpcError) {
            if (isSessionError(rpcError)) {
              signOut(t('auth.sessionExpired'));
              throw rpcError;
            }
            if (rpcError.message.includes('Idempotency key reused')) {
              invalidateOrderIdempotencyKey(profile.id, idempotencyKey);
            }
            throw rpcError;
          }
          const row = data as { status?: string; order_id?: string; reason?: string; request_id?: string } | null;
          if (!row) {
            throw new Error(t('common.error'));
          }
          if (row.status === 'pending_review') {
            throw Object.assign(new Error('PENDING_REVIEW'), {
              pendingReview: true,
              reason: row.reason,
              requestId: row.request_id,
            });
          }
          if (!row.order_id) {
            throw new Error(t('common.error'));
          }
          return row.order_id;
        }
        const { data, error: rpcError } = await supabase.rpc('confirm_order', {
          payload,
        });
        if (rpcError) {
          if (isSessionError(rpcError)) {
            signOut(t('auth.sessionExpired'));
            throw rpcError;
          }
          if (rpcError.message.includes('Idempotency key reused')) {
            invalidateOrderIdempotencyKey(profile.id, idempotencyKey);
          }
          if (rpcError.message.includes('Invalid role')) {
            throw new Error('Сначала примените SQL этапа 5.1. Создание заказов менеджером станет доступно после миграции.');
          }
          throw rpcError;
        }
        if (!data) {
          throw new Error(t('common.error'));
        }
        return data as string;
      });
      setCart([]);
      setPaymentType('');
      setComment('');
      setOrderType('ordinary');
      setPickupDate('');
      setDebtCustomerPhone('');
      setDebtCustomerName('');
      setDebtDueAt('');
      setDebtNote('');
      setSoldAtLocal(localDateTimeInputValue());
      clearOrderFormDraft(profile.id, 'staff-new-order');
      router.refresh();
      router.push(
        `${profile.role === 'manager' ? '/manager/orders' : '/admin/orders'}${orderId ? `?id=${orderId}` : ''}`
      );
    } catch (err) {
      const pending = err as { pendingReview?: boolean; reason?: string; requestId?: string };
      if (pending?.pendingReview) {
        const reasonLabel =
          pending.reason === 'later_wac_events'
            ? 'после этой даты уже есть движения себестоимости (WAC). Автоматический пересчёт истории не выполняется.'
            : pending.reason === 'closed_period'
              ? 'дата продажи попадает в закрытый период.'
              : pending.reason === 'sold_before_wac_opening'
                ? 'дата продажи раньше открытия WAC.'
                : pending.reason || 'требуется проверка';
        setPendingReview(
          `Заказ не проведён: ожидает проверки администратора (${reasonLabel})`
        );
        setCart([]);
        setSoldAtLocal(localDateTimeInputValue());
        return;
      }
      const message = err instanceof Error ? err.message : t('common.error');
      if (!isSessionError(err as { message?: string })) {
        setError(message);
      }
    } finally {
      submitGate.current = false;
      setSubmitting(false);
    }
  }

  return (
    <Protected role={['admin', 'manager']}>
      <div className="min-h-screen pb-24 md:pb-4 w-full max-w-full overflow-x-hidden bg-white">
        {profile?.role === 'manager' ? <NavManager /> : <NavAdmin />}
        <div className="p-3 sm:p-4 w-full max-w-full min-w-0">
          <div className="flex items-center gap-2 mb-3 sm:mb-4">
            <Link
              href={profile?.role === 'manager' ? '/manager' : '/admin'}
              className="text-blue-600 font-medium text-sm"
            >
              {t('common.back')}
            </Link>
          </div>

          <h1 className="text-lg sm:text-2xl font-bold mb-3 sm:mb-4 text-gray-900">Новый заказ от имени продавца</h1>

          {error && <div className="mb-3 text-red-600 text-sm">{error}</div>}
          {pendingReview && <div className="mb-3 text-amber-800 text-sm bg-amber-50 border border-amber-200 rounded-xl p-3">{pendingReview}</div>}

          <div className="mb-4">
            <label className="block text-sm font-medium mb-1 text-gray-900">Продавец</label>
            <select
              value={selectedSellerId}
              onChange={(e) => {
                setSelectedSellerId(e.target.value);
                setCart([]);
                setProducts([]);
                setError(null);
              }}
              disabled={sellersLoading}
              className="w-full max-w-full px-4 py-3 border border-gray-300 rounded-xl min-h-[48px] text-gray-900 bg-white"
            >
              <option value="">{sellersLoading ? 'Загрузка продавцов...' : 'Выберите продавца'}</option>
              {sellers.map((seller) => (
                <option key={seller.id} value={seller.id}>
                  {seller.display_name || seller.id.slice(0, 8)}{seller.city_name ? ` · ${seller.city_name}` : ' · город не указан'}
                </option>
              ))}
            </select>
            {selectedSeller && !selectedSeller.city_id && (
              <p className="mt-2 text-sm text-red-600">У этого продавца не указан город. Создание заказа невозможно.</p>
            )}
            {selectedSeller && selectedSeller.city_id && selectedSeller.city_is_active === false && (
              <p className="mt-2 text-sm text-red-600">Город этого продавца скрыт. Создание заказа невозможно, пока город не восстановят.</p>
            )}
          </div>

          <input
            type="text"
            placeholder={t('newOrder.searchPlaceholder')}
            value={search}
            disabled={!selectedSellerId || !cityId}
            onChange={(e) => setSearch(e.target.value)}
            className="w-full max-w-full px-4 py-3 sm:px-4 sm:py-3 border border-gray-300 rounded-xl mb-3 sm:mb-4 text-base min-h-[48px] text-gray-900 placeholder-gray-400 bg-white"
          />

          {!selectedSellerId ? (
            <p className="text-sm text-gray-600 mb-4">Сначала выберите продавца.</p>
          ) : loading ? (
            <p className="text-sm text-gray-900">{t('common.loading')}</p>
          ) : !profile ? (
            <p className="text-sm text-gray-900">{t('common.noProfile')}</p>
          ) : (
            <div className="space-y-2 mb-4 sm:mb-6">
              {filteredProducts.map((p) => (
                <div key={p.id} className="flex justify-between items-center gap-2 p-2 sm:p-3 bg-gray-50 rounded-lg min-w-0">
                  <div className="min-w-0 flex-1">
                    <p className="font-medium text-sm truncate text-gray-900">{p.name}</p>
                    <p className="text-xs text-gray-600">
                      {formatMoney(p.price_retail)} ₸ · {t('stock.available')}:{' '}
                      {p.inventory?.qty_available ?? 0}
                      {p.inventory?.qty_reserved ? ` · ${t('stock.reserved')}: ${p.inventory.qty_reserved}` : ''}
                    </p>
                  </div>
                  <button
                    onClick={() => addToCart(p)}
                    disabled={!isPreorder && (p.inventory?.qty_available ?? 0) <= 0}
                    className="shrink-0 min-h-[48px] min-w-[48px] w-12 h-12 flex items-center justify-center bg-green-600 text-white rounded-xl disabled:opacity-50 text-lg font-medium"
                  >
                    +
                  </button>
                </div>
              ))}
              {filteredProducts.length === 0 && <p className="text-gray-600 text-sm">{t('newOrder.noProducts')}</p>}
            </div>
          )}

          {cart.length > 0 && (
            <div className="border border-gray-200 rounded-xl p-3 sm:p-4 mb-3 sm:mb-4 bg-white w-full max-w-full min-w-0">
              <div className="flex justify-between items-center gap-4 pb-3 mb-3 border-b border-gray-200">
                <h2 className="font-bold text-sm sm:text-base text-gray-900">{t('newOrder.cart')}</h2>
                <button
                  type="button"
                  onClick={() => {
                    if (!confirm(t('newOrder.clearCartConfirm'))) return;
                    setCart([]);
                    clearOrderFormDraft(profile?.id, 'staff-new-order');
                  }}
                  className="shrink-0 px-3 py-2 text-sm font-medium border border-gray-300 rounded-lg bg-gray-50 text-gray-700 hover:bg-gray-100 hover:border-gray-400"
                >
                  {t('newOrder.clearCart')}
                </button>
              </div>
              <div className="space-y-2 sm:space-y-3">
                {cart.map((item) => {
                  const qty = item.qty ?? 0;
                  const isKg = item.unit === 'kg';
                  return (
                    <div
                      key={item.product_id}
                      className="flex flex-wrap gap-2 sm:gap-3 items-center border-b border-gray-200 pb-3 last:border-0 min-w-0"
                    >
                      <span className="font-medium flex-1 min-w-0 text-sm truncate text-gray-900">{item.product_name}</span>
                      <div className="flex items-center gap-1 shrink-0">
                        <button
                          type="button"
                          onClick={() => updateCartQty(item.product_id, -1)}
                          className="min-h-[48px] min-w-[48px] w-12 h-12 flex items-center justify-center bg-gray-300 hover:bg-gray-400 rounded-xl text-lg font-medium"
                        >
                          −
                        </button>
                        <input
                          type="number"
                          step={isKg ? '0.001' : '1'}
                          min={isKg ? '0.001' : '1'}
                          value={qty === 0 ? '' : qty}
                          onChange={(e) => {
                            const v = e.target.value;
                            if (!v) {
                              setCart((prev) =>
                                prev.map((c) => (c.product_id === item.product_id ? { ...c, qty: 0 } : c))
                              );
                              return;
                            }
                            const n = Number(v);
                            if (isNaN(n) || n < 0) return;
                            if (!isKg && !Number.isInteger(n)) return;
                            if (isKg && hasMoreThan3Decimals(n)) return;
                            const maxTotal = isPreorder ? 999 : item.qty_on_hand;
                            setCart((prev) =>
                              prev.map((c) =>
                                c.product_id === item.product_id
                                  ? { ...c, qty: Math.min(maxTotal, n) }
                                  : c
                              )
                            );
                          }}
                          className="min-w-[3.5rem] w-16 text-center text-sm font-medium tabular-nums text-gray-900 border border-gray-300 rounded-lg px-2 py-2 min-h-[40px] bg-white"
                        />
                        <button
                          type="button"
                          onClick={() => updateCartQty(item.product_id, 1)}
                          className="min-h-[48px] min-w-[48px] w-12 h-12 flex items-center justify-center bg-gray-300 hover:bg-gray-400 rounded-xl text-lg font-medium"
                        >
                          +
                        </button>
                      </div>
                      <div className="flex flex-wrap items-center gap-2 w-full sm:w-auto">
                        <span className="text-xs sm:text-sm shrink-0 text-gray-600">{t('newOrder.priceDefault')} {formatMoney(item.price_retail)}</span>
                        <input
                          type="number"
                          placeholder={t('newOrder.priceCustom')}
                          value={item.customPrice}
                          onChange={(e) => updateCustomPrice(item.product_id, e.target.value)}
                          className="w-20 sm:w-24 px-2 py-2 border border-gray-300 rounded-lg text-sm min-h-[48px] text-gray-900 placeholder-gray-400 bg-white"
                        />
                        <span className="font-medium text-sm shrink-0 text-gray-900">{formatMoney(getPrice(item) * qty)} ₸</span>
                      </div>
                      <div className="flex gap-1 shrink-0">
                        <button
                          type="button"
                          onClick={() => updateCartQty(item.product_id, 1)}
                          className="min-h-[40px] px-2 rounded-lg bg-gray-200 text-xs font-medium hover:bg-gray-300"
                        >
                          +1
                        </button>
                        <button
                          type="button"
                          onClick={() => updateCartQty(item.product_id, 5)}
                          className="min-h-[40px] px-2 rounded-lg bg-gray-200 text-xs font-medium hover:bg-gray-300"
                        >
                          +5
                        </button>
                        <button
                          type="button"
                          onClick={() => updateCartQty(item.product_id, 10)}
                          className="min-h-[40px] px-2 rounded-lg bg-gray-200 text-xs font-medium hover:bg-gray-300"
                        >
                          +10
                        </button>
                      </div>
                    </div>
                  );
                })}
              </div>
              <p className="font-bold mt-2 text-sm text-gray-900">{t('newOrder.total')}: {formatMoney(totalSum)} ₸</p>
            </div>
          )}

          {cart.length > 0 && (
            <div className="space-y-3 sm:space-y-4 mb-4 pb-24 md:pb-0">
              {profile?.role === 'admin' && orderType !== 'preorder' ? (
                <div>
                  <label className="block text-sm font-medium mb-1 text-gray-900">Дата и время продажи</label>
                  <input
                    type="datetime-local"
                    value={soldAtLocal}
                    onChange={(e) => setSoldAtLocal(e.target.value)}
                    className="w-full max-w-full px-4 py-3 border border-gray-300 rounded-xl min-h-[48px] text-gray-900 bg-white"
                  />
                  {soldAtLocal && isAlmatyBackdatedSale(parseAlmatyDateTimeLocal(soldAtLocal)) ? (
                    <p className="mt-2 text-sm text-amber-800 bg-amber-50 border border-amber-200 rounded-xl p-3">
                      Прошедшая дата: заказ будет зарегистрирован сейчас, а продажа учтется на выбранную дату.
                      Система проверит остатки на ту дату и не перепишет уже посчитанную себестоимость.
                      Если после этой даты менялся WAC или период закрыт, заказ уйдёт администратору на проверку.
                    </p>
                  ) : (
                    <p className="mt-1 text-xs text-gray-500">По умолчанию — текущее время. Меняйте только для пропущенной продажи.</p>
                  )}
                </div>
              ) : null}
              <div>
                <label className="block text-sm font-medium mb-1 text-gray-900">{t('newOrder.orderType')}</label>
                <div className="flex flex-wrap gap-2">
                  <label className="inline-flex items-center gap-1">
                    <input
                      type="radio"
                      name="orderType"
                      checked={orderType === 'ordinary'}
                      onChange={() => setOrderType('ordinary')}
                      className="rounded-full border-gray-300"
                    />
                    <span className="text-sm text-gray-900">{t('newOrder.ordinary')}</span>
                  </label>
                  <label className="inline-flex items-center gap-1">
                    <input
                      type="radio"
                      name="orderType"
                      checked={orderType === 'preorder'}
                      onChange={() => {
                        setOrderType('preorder');
                        setPaymentType((p) => p || 'kaspi');
                      }}
                      className="rounded-full border-gray-300"
                    />
                    <span className="text-sm text-gray-900">{t('newOrder.preorder')}</span>
                  </label>
                  <label className="inline-flex items-center gap-1">
                    <input
                      type="radio"
                      name="orderType"
                      checked={orderType === 'debt'}
                      onChange={() => setOrderType('debt')}
                      className="rounded-full border-gray-300"
                    />
                    <span className="text-sm text-gray-900">{t('newOrder.debt')}</span>
                  </label>
                </div>
              </div>
              {orderType === 'ordinary' && (
                <div>
                  <label className="block text-sm font-medium mb-1 text-gray-900">{t('newOrder.paymentType')}</label>
                  <select
                    value={paymentType}
                    onChange={(e) => setPaymentType(e.target.value as PaymentType | '')}
                    className="w-full max-w-full px-4 py-3 border border-gray-300 rounded-xl min-h-[48px] text-gray-900 bg-white"
                  >
                    <option value="">{t('common.choose')}</option>
                    <option value="cash">{t('common.cash')}</option>
                    <option value="kaspi">{t('common.kaspi')}</option>
                    <option value="transfer">{t('common.transfer')}</option>
                  </select>
                </div>
              )}
              {orderType === 'preorder' && (
                <>
                  <div>
                    <label className="block text-sm font-medium mb-1 text-gray-900">{t('newOrder.paymentMethod')}</label>
                    <select
                      value={paymentType}
                      onChange={(e) => setPaymentType(e.target.value as PaymentType | '')}
                      className="w-full max-w-full px-4 py-3 border border-gray-300 rounded-xl min-h-[48px] text-gray-900 bg-white"
                    >
                      <option value="">{t('common.choose')}</option>
                      <option value="cash">{t('common.cash')}</option>
                      <option value="kaspi">{t('common.kaspiQR')}</option>
                      <option value="transfer">{t('common.transfer')}</option>
                    </select>
                  </div>
                  <div>
                    <label className="block text-sm font-medium mb-1 text-gray-900">{t('newOrder.pickupOptional')}</label>
                    <input
                      type="date"
                      value={pickupDate}
                      onChange={(e) => setPickupDate(e.target.value)}
                      className="w-full max-w-full px-4 py-3 border border-gray-300 rounded-xl min-h-[48px] text-gray-900 bg-white"
                    />
                  </div>
                </>
              )}
              <div>
                <label className="block text-sm font-medium mb-1 text-gray-900">{t('newOrder.customerNameOptional')}</label>
                <input
                  type="text"
                  value={debtCustomerName}
                  onChange={(e) => setDebtCustomerName(e.target.value)}
                  className="w-full max-w-full px-4 py-3 border border-gray-300 rounded-xl min-h-[48px] text-gray-900 placeholder-gray-400 bg-white"
                />
              </div>
              <div>
                <label className="block text-sm font-medium mb-1 text-gray-900">
                  {orderType === 'debt' ? t('newOrder.phoneRequired') : t('newOrder.customerPhoneOptional')}
                </label>
                <input
                  type="tel"
                  value={debtCustomerPhone}
                  onChange={(e) => setDebtCustomerPhone(e.target.value)}
                  placeholder={t('newOrder.phonePlaceholder')}
                  className="w-full max-w-full px-4 py-3 border border-gray-300 rounded-xl min-h-[48px] text-gray-900 placeholder-gray-400 bg-white"
                />
              </div>
              {orderType !== 'debt' && (
                <div>
                  <label htmlFor="new-order-comment" className="block text-sm font-medium mb-1 text-gray-900">{t('newOrder.commentOptional')}</label>
                  <input
                    id="new-order-comment"
                    data-new-order-comment
                    type="text"
                    value={comment}
                    onChange={(e) => setComment(e.target.value)}
                    className="w-full max-w-full px-4 py-3 border border-gray-300 rounded-xl min-h-[48px] text-gray-900 placeholder-gray-400 bg-white"
                  />
                </div>
              )}
              <div className="sticky bottom-0 left-0 right-0 z-30 bg-white border-t border-gray-200 py-3 pb-[max(0.75rem,env(safe-area-inset-bottom))] -mx-3 px-3 md:static md:border-0 md:py-0 md:mx-0 md:pb-0 space-y-2">
                {similarWarning.length > 0 ? (
                  <SimilarOrdersWarning
                    matches={similarWarning}
                    role={profile?.role}
                    continueBusy={submitting}
                    onContinue={() => {
                      if (!selectedSeller?.id || !cityId) return;
                      const nextAck: SimilarAck = {
                        composition: similarCompositionKey({
                          sellerId: selectedSeller.id,
                          cityId,
                          customerPhone: debtCustomerPhone || null,
                          items: cart.map((item) => ({ product_id: item.product_id, qty: item.qty ?? 0 })),
                        }),
                        matchIds: similarMatchIds(similarWarning),
                      };
                      setSimilarAck(nextAck);
                      void handleConfirm(nextAck);
                    }}
                  />
                ) : null}
                <button
                  type="button"
                  onClick={() => void handleConfirm()}
                  disabled={!canSubmit || submitting}
                  className="w-full max-w-full py-3 bg-green-600 text-white font-bold rounded-xl disabled:opacity-50 min-h-[52px] text-base"
                >
                  {submitting ? t('newOrder.saving') : t('newOrder.submit')}
                </button>
              </div>
            </div>
          )}
        </div>
      </div>
    </Protected>
  );
}
