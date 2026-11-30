'use client';

import { useEffect, useState } from 'react';
import Link from 'next/link';
import { runExclusive } from '@/lib/exclusiveAsync';
import Protected from '@/components/Protected';
import NavAdmin from '@/components/NavAdmin';
import { supabase } from '@/lib/supabaseClient';
import {
  isMissingCostBackend,
  mergeProductCosts,
  productCatalogPayload,
  type ProductCostRow,
} from '@/lib/productCost';
import { PRODUCT_CATALOG_SELECT, type Product } from '@/lib/types';
import { useTranslation } from '@/lib/i18n';
import { WAC_SYSTEM_STATUS_RPC } from '@/lib/wacPurchaseLots';
import {
  displayedCatalogUnit,
  parseWacCatalogCosts,
  wacItemsByProduct,
  WAC_CATALOG_COSTS_RPC,
  type WacCatalogCostItem,
} from '@/lib/wacCatalogCost';
import { parseWacSystemStatus, type WacFinanceStatus } from '@/lib/wacFinance';

function formatMoney(n: number) {
  return new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 0 }).format(n);
}

function mapProductSaveError(message: string): string {
  if (message.includes('cost_price')) {
    return 'Сначала примените SQL-миграцию себестоимости (products.cost_price), затем сохраните снова.';
  }
  return message;
}

const UNIT_LABELS: Record<string, string> = {
  pcs: 'шт',
  g: 'г',
  kg: 'кг',
  ml: 'мл',
  l: 'л',
};

function unitLabel(unit: string | null | undefined): string {
  if (!unit) return '';
  return UNIT_LABELS[unit] ?? unit;
}

export default function AdminProductsPage() {
  const { t } = useTranslation();
  const [products, setProducts] = useState<Product[]>([]);
  const [search, setSearch] = useState('');
  const [loading, setLoading] = useState(true);
  const [showForm, setShowForm] = useState(false);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [form, setForm] = useState({
    name: '',
    category: '',
    unit: 'pcs',
    price_retail: '',
    cost_price: '',
    is_active: true,
  });
  const [showArchived, setShowArchived] = useState(false);
  const [costBackendReady, setCostBackendReady] = useState(false);
  const [wacStatus, setWacStatus] = useState<WacFinanceStatus>('preparing');
  const [wacById, setWacById] = useState<Map<string, WacCatalogCostItem>>(new Map());

  const filtered = products.filter(
    (p) =>
      p.name.toLowerCase().includes(search.toLowerCase()) &&
      (showArchived || p.is_active)
  );

  useEffect(() => {
    load();
  }, []);

  async function load() {
    const { data } = await supabase.from('products').select(PRODUCT_CATALOG_SELECT).order('name');
    const [{ data: costs, error: costError }, statusRes, wacRes] = await Promise.all([
      supabase.rpc('admin_product_costs'),
      supabase.rpc(WAC_SYSTEM_STATUS_RPC),
      supabase.rpc(WAC_CATALOG_COSTS_RPC),
    ]);
    const nextStatus = parseWacSystemStatus(statusRes.error ? null : statusRes.data);
    setWacStatus(nextStatus);
    setWacById(wacItemsByProduct(parseWacCatalogCosts(wacRes.error ? null : wacRes.data).items));
    if (costError) {
      setCostBackendReady(false);
      setProducts(mergeProductCosts((data || []) as Product[], []));
    } else {
      setCostBackendReady(true);
      setProducts(mergeProductCosts((data || []) as Product[], (costs || []) as ProductCostRow[]));
    }
    setLoading(false);
  }

  function resetForm() {
    setForm({
      name: '',
      category: '',
      unit: 'pcs',
      price_retail: '',
      cost_price: '',
      is_active: true,
    });
    setShowForm(false);
    setEditingId(null);
  }

  async function handleSave() {
    await runExclusive(`product-save:${editingId ?? 'new'}:${form.name}:${form.price_retail}:${form.cost_price}`, async () => {
    const price = parseFloat(form.price_retail);
    const costRaw = form.cost_price.trim();
    const cost = costRaw === '' ? null : parseFloat(costRaw);
    if (!form.name || isNaN(price) || price < 0) {
      alert('Заполните название и розничную цену');
      return;
    }
    if (cost != null && (isNaN(cost) || cost < 0)) {
      alert('Себестоимость не может быть отрицательной. Оставьте поле пустым, если неизвестна.');
      return;
    }

    const catalog = productCatalogPayload({
      name: form.name,
      category: form.category || null,
      unit: form.unit,
      price_retail: price,
      is_active: form.is_active,
    });
    const payload = costBackendReady ? { ...catalog, cost_price: cost } : catalog;

    if (editingId) {
      let { error } = await supabase.from('products').update(payload).eq('id', editingId);
      if (error && isMissingCostBackend(error.message)) {
        ({ error } = await supabase.from('products').update(catalog).eq('id', editingId));
        if (!error) alert(mapProductSaveError('cost_price'));
      }
      if (error) alert(mapProductSaveError(error.message));
      else resetForm();
    } else {
      let { error } = await supabase.from('products').insert(payload);
      if (error && isMissingCostBackend(error.message)) {
        ({ error } = await supabase.from('products').insert(catalog));
        if (!error) alert(mapProductSaveError('cost_price'));
      }
      if (error) alert(mapProductSaveError(error.message));
      else resetForm();
    }
    load();
    });
  }

  async function hideProduct(p: Product) {
    const confirmed = window.confirm(
      `Скрыть «${p.name}»? Товар исчезнет из новых заказов и каталога ИИ. История заказов, остатки и движения склада сохранятся.`
    );
    if (!confirmed) return;
    await runExclusive(`product-hide:${p.id}`, async () => {
      const { error } = await supabase.from('products').update({ is_active: false }).eq('id', p.id);
      if (error) {
        alert(error.message || 'Не удалось скрыть товар.');
        return;
      }
      if (editingId === p.id) setForm((prev) => ({ ...prev, is_active: false }));
      await load();
    });
  }

  async function restoreProduct(p: Product) {
    await runExclusive(`product-restore:${p.id}`, async () => {
      const { error } = await supabase.from('products').update({ is_active: true }).eq('id', p.id);
      if (error) {
        alert(error.message || 'Не удалось восстановить товар.');
        return;
      }
      if (editingId === p.id) setForm((prev) => ({ ...prev, is_active: true }));
      await load();
    });
  }

  function startEdit(p: Product) {
    setEditingId(p.id);
    setForm({
      name: p.name,
      category: p.category || '',
      unit: p.unit,
      price_retail: String(p.price_retail),
      cost_price: p.cost_price == null ? '' : String(p.cost_price),
      is_active: p.is_active,
    });
    setShowForm(true);
  }

  return (
    <Protected role="admin">
      <div className="min-h-screen bg-white">
        <NavAdmin />
        <div className="p-4">
          <div className="flex flex-wrap items-center gap-3 mb-4">
            <h1 className="text-2xl font-bold text-gray-900">Товары</h1>
            <Link
              href="/admin/products/costs"
              className="px-3 py-2 rounded-lg bg-amber-100 text-amber-950 text-sm font-medium"
            >
              {t('productCosts.nav')}
            </Link>
            <Link
              href="/admin/seller-tariffs"
              className="px-3 py-2 rounded-lg bg-blue-100 text-blue-950 text-sm font-medium"
            >
              {t('sellerTariffs.nav')}
            </Link>
            <Link
              href="/admin/seller-balances"
              className="px-3 py-2 rounded-lg bg-emerald-100 text-emerald-950 text-sm font-medium"
            >
              {t('sellerBalances.nav')}
            </Link>
          </div>

          <div className="flex gap-2 mb-4 flex-wrap items-center">
            <input
              type="text"
              placeholder="Поиск"
              value={search}
              onChange={(e) => setSearch(e.target.value)}
              className="px-4 py-2 border border-gray-300 rounded-lg flex-1 min-w-[200px] bg-white text-gray-900"
            />
            <button
              onClick={() => {
                resetForm();
                setShowForm(true);
              }}
              className="px-4 py-2 bg-green-600 text-white rounded-lg"
            >
              + Создать
            </button>
            <label className="flex items-center gap-2 whitespace-nowrap text-gray-900">
              <input
                type="checkbox"
                checked={showArchived}
                onChange={(e) => setShowArchived(e.target.checked)}
              />
              Показать архив
            </label>
          </div>

          {showForm && (
            <div className="bg-gray-100 rounded-lg p-4 mb-4">
              <h2 className="font-bold mb-2 text-gray-900">
                {editingId ? 'Редактирование' : 'Новый товар'}
              </h2>
              <div className="grid gap-2">
                <input
                  placeholder="Название"
                  value={form.name}
                  onChange={(e) => setForm({ ...form, name: e.target.value })}
                  className="px-3 py-2 border border-gray-300 rounded bg-white text-gray-900"
                />
                <input
                  placeholder="Категория"
                  value={form.category}
                  onChange={(e) => setForm({ ...form, category: e.target.value })}
                  className="px-3 py-2 border border-gray-300 rounded bg-white text-gray-900"
                />
                <select
                  value={form.unit}
                  onChange={(e) => setForm({ ...form, unit: e.target.value })}
                  className="px-3 py-2 border border-gray-300 rounded bg-white text-gray-900"
                >
                  <option value="pcs">шт</option>
                  <option value="kg">кг</option>
                  <option value="l">л</option>
                </select>
                <input
                  type="number"
                  placeholder="Цена розничная"
                  value={form.price_retail}
                  onChange={(e) => setForm({ ...form, price_retail: e.target.value })}
                  className="px-3 py-2 border border-gray-300 rounded bg-white text-gray-900"
                />
                <input
                  type="number"
                  placeholder={
                    wacStatus === 'active'
                      ? t('products.wacNotCatalog')
                      : costBackendReady
                        ? 'Себестоимость (не розница). Пусто = не указана'
                        : 'Себестоимость будет доступна после SQL-миграции'
                  }
                  value={form.cost_price}
                  onChange={(e) => setForm({ ...form, cost_price: e.target.value })}
                  disabled={!costBackendReady || wacStatus === 'active'}
                  className="px-3 py-2 border border-gray-300 rounded bg-white text-gray-900 disabled:bg-gray-100"
                />
                <label className="flex items-center gap-2 text-gray-900">
                  <input
                    type="checkbox"
                    checked={form.is_active}
                    onChange={(e) => setForm({ ...form, is_active: e.target.checked })}
                  />
                  Активен
                </label>
                <div className="flex gap-2">
                  <button
                    onClick={handleSave}
                    className="px-4 py-2 bg-blue-600 text-white rounded-lg"
                  >
                    Сохранить
                  </button>
                  <button
                    onClick={resetForm}
                    className="px-4 py-2 bg-gray-300 text-gray-900 rounded-lg"
                  >
                    Отмена
                  </button>
                </div>
              </div>
            </div>
          )}

          {loading ? (
            <p className="text-gray-900">Загрузка...</p>
          ) : (
            <div className="space-y-2">
              {filtered.map((p) => (
                <div
                  key={p.id}
                  className="flex justify-between items-center p-4 bg-gray-100 rounded-lg"
                >
                  <div>
                    <p className="font-medium text-gray-900">
                      {p.name}
                      {showArchived && !p.is_active && (
                        <span className="ml-2 text-gray-600">(архив)</span>
                      )}
                    </p>
                    <p className="text-sm text-gray-600">
                      {p.category || '-'} · розница {formatMoney(p.price_retail)} ₸ / {unitLabel(p.unit)}
                      {' · '}
                      {(() => {
                        const shown = displayedCatalogUnit({
                          wacStatus,
                          catalogCost: p.cost_price ?? null,
                          wacItem: wacById.get(p.id),
                        });
                        if (shown.source === 'catalog') {
                          return `себестоимость ${shown.unit == null ? 'не указана' : `${formatMoney(shown.unit)} ₸`}`;
                        }
                        if (shown.source === 'live') {
                          return `${t('products.wacLive')}: ${formatMoney(shown.unit || 0)} ₸`;
                        }
                        if (shown.source === 'last_known') {
                          return `${t('products.wacLastKnown')}: ${formatMoney(shown.unit || 0)} ₸`;
                        }
                        return t('products.wacMissing');
                      })()}
                    </p>
                  </div>
                  <div className="flex gap-2">
                    <button
                      onClick={() => startEdit(p)}
                      className="px-3 py-1 bg-blue-600 text-white rounded text-sm"
                    >
                      Редактировать
                    </button>
                    {p.is_active ? (
                      <button
                        type="button"
                        onClick={() => void hideProduct(p)}
                        className="px-3 py-1 bg-orange-100 text-orange-800 rounded text-sm"
                      >
                        Скрыть
                      </button>
                    ) : (
                      <button
                        type="button"
                        onClick={() => void restoreProduct(p)}
                        className="px-3 py-1 bg-green-600 text-white rounded text-sm"
                      >
                        Восстановить
                      </button>
                    )}
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>
    </Protected>
  );
}
