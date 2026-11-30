'use client';

import { useCallback, useEffect, useMemo, useState } from 'react';
import Protected from '@/components/Protected';
import NavAdmin from '@/components/NavAdmin';
import TableScroll from '@/components/TableScroll';
import { useTranslation } from '@/lib/i18n';
import { supabase } from '@/lib/supabaseClient';
import { newClientOperationId } from '@/lib/exclusiveAsync';
import { PRODUCT_CATALOG_SELECT, type Product } from '@/lib/types';
import { WAC_SYSTEM_STATUS_RPC } from '@/lib/wacPurchaseLots';
import {
  PURCHASE_LOT_GET_RPC,
  PURCHASE_LOT_LIST_RPC,
  PURCHASE_LOT_PREVIEW_RPC,
  PURCHASE_LOT_RECEIVE_RPC,
  PURCHASE_LOT_SAVE_RPC,
  WAC_LOT_ALLOC_METHODS,
  WAC_LOT_CHARGE_KINDS,
  WAC_LOT_CURRENCIES,
  allocatePreview,
  lotCompleteness,
  purchaseReceiveGate,
  type LotDraftCharge,
  type LotDraftItem,
  type WacLotAllocMethod,
} from '@/lib/wacPurchaseLotReceive';
import { PURCHASE_LOT_TRUE_UP_RPC } from '@/lib/wacLotTrueUp';

type LotListRow = {
  id: string;
  lot_number: string | null;
  lot_date: string | null;
  supplier: string | null;
  status: string;
  landed_total: number | string | null;
};

type PreviewLine = {
  product_id: string;
  old_qty: number;
  old_unit: number | null;
  lot_qty: number;
  lot_unit: number | null;
  lot_landed: number;
  allocated_charges: number;
  new_qty: number;
  new_unit: number | null;
  delta: number | null;
};

function money(n: number) {
  return `${new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 2 }).format(n)} ₸`;
}

function emptyItem(): LotDraftItem {
  return {
    product_id: '',
    qty: '',
    factory_original: '',
    factory_currency: 'KZT',
    factory_fx_rate: '',
    weight_kg: '',
    manual_allocated: '',
  };
}

export default function AdminPurchaseLotsPage() {
  const { t } = useTranslation();
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [message, setMessage] = useState('');
  const [lots, setLots] = useState<LotListRow[]>([]);
  const [products, setProducts] = useState<Product[]>([]);
  const [cities, setCities] = useState<Array<{ id: string; name: string }>>([]);
  const [wacStatus, setWacStatus] = useState('preparing');
  const [selected, setSelected] = useState<Record<string, unknown> | null>(null);
  const [lotNumber, setLotNumber] = useState('');
  const [lotDate, setLotDate] = useState('');
  const [receivedDate, setReceivedDate] = useState('');
  const [supplier, setSupplier] = useState('');
  const [cityId, setCityId] = useState('');
  const [currency, setCurrency] = useState('KZT');
  const [fxRate, setFxRate] = useState('');
  const [method, setMethod] = useState<WacLotAllocMethod>('value');
  const [chargesComplete, setChargesComplete] = useState(true);
  const [items, setItems] = useState<LotDraftItem[]>([emptyItem()]);
  const [charges, setCharges] = useState<LotDraftCharge[]>([]);
  const [trueUpReason, setTrueUpReason] = useState('');
  const [serverPreview, setServerPreview] = useState<PreviewLine[]>([]);
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    setError('');
    const [lotsRes, productsRes, statusRes, citiesRes] = await Promise.all([
      supabase.rpc(PURCHASE_LOT_LIST_RPC),
      supabase.from('products').select(PRODUCT_CATALOG_SELECT).eq('is_active', true).order('name'),
      supabase.rpc(WAC_SYSTEM_STATUS_RPC),
      supabase.from('cities').select('id, name').eq('is_active', true).order('name'),
    ]);
    if (lotsRes.error) setError(lotsRes.error.message);
    else setLots((lotsRes.data || []) as LotListRow[]);
    if (!productsRes.error) setProducts((productsRes.data || []) as Product[]);
    if (!citiesRes.error) setCities((citiesRes.data || []) as Array<{ id: string; name: string }>);
    const statusPayload = statusRes.data as { status?: string } | string | null;
    const nextStatus = typeof statusPayload === 'string' ? statusPayload : statusPayload?.status;
    if (nextStatus) setWacStatus(nextStatus);
    setLoading(false);
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const preview = useMemo(() => allocatePreview(items, charges, method), [items, charges, method]);
  const completeness = useMemo(
    () => lotCompleteness({ items, charges, chargesComplete, method }),
    [items, charges, chargesComplete, method]
  );
  const receiveGate = purchaseReceiveGate({
    wacStatus,
    complete: completeness.complete,
    lotId: selected?.id ? String(selected.id) : '',
    lotStatus: selected?.status ? String(selected.status) : '',
  });

  function payload() {
    return {
      id: selected?.id ? String(selected.id) : undefined,
      operation_id: selected?.operation_id ? String(selected.operation_id) : undefined,
      lot_number: lotNumber || null,
      lot_date: lotDate || null,
      received_date: receivedDate || null,
      supplier: supplier || null,
      inbound_city_id: cityId || null,
      currency_code: currency,
      fx_rate: fxRate ? Number(fxRate) : null,
      allocation_method: method,
      charges_complete: chargesComplete,
      items: items
        .filter((row) => row.product_id && Number(row.qty) > 0)
        .map((row) => ({
          product_id: row.product_id,
          qty: Number(row.qty),
          factory_original: Number(row.factory_original || 0),
          factory_currency: row.factory_currency,
          factory_fx_rate: row.factory_fx_rate ? Number(row.factory_fx_rate) : null,
          weight_kg: row.weight_kg ? Number(row.weight_kg) : null,
          allocated_charges: row.manual_allocated ? Number(row.manual_allocated) : null,
        })),
      charges: charges
        .filter((row) => Number(row.original_amount) > 0)
        .map((row) => ({
          kind: row.kind,
          original_amount: Number(row.original_amount),
          currency_code: row.currency_code,
          fx_rate: row.fx_rate ? Number(row.fx_rate) : null,
          expense_id: row.expense_id || null,
        })),
    };
  }

  function applyLotToForm(lot: Record<string, unknown>) {
    setLotNumber(lot.lot_number ? String(lot.lot_number) : '');
    setLotDate(lot.lot_date ? String(lot.lot_date).slice(0, 10) : '');
    setReceivedDate(lot.received_date ? String(lot.received_date).slice(0, 10) : '');
    setSupplier(lot.supplier ? String(lot.supplier) : '');
    setCityId(lot.inbound_city_id ? String(lot.inbound_city_id) : '');
    setCurrency(lot.currency_code ? String(lot.currency_code) : 'KZT');
    setFxRate(lot.fx_rate == null || lot.fx_rate === '' ? '' : String(lot.fx_rate));
    setMethod((lot.allocation_method as WacLotAllocMethod) || 'value');
    setChargesComplete(lot.charges_complete !== false);
    const nextItems = Array.isArray(lot.items)
      ? (lot.items as Array<Record<string, unknown>>).map((row) => ({
          product_id: String(row.product_id || ''),
          qty: row.qty == null ? '' : String(row.qty),
          factory_original: row.factory_original == null ? '' : String(row.factory_original),
          factory_currency: String(row.factory_currency || 'KZT'),
          factory_fx_rate: row.factory_fx_rate == null ? '' : String(row.factory_fx_rate),
          weight_kg: row.weight_kg == null ? '' : String(row.weight_kg),
          manual_allocated: row.allocated_charges == null ? '' : String(row.allocated_charges),
        }))
      : [];
    setItems(nextItems.length ? nextItems : [emptyItem()]);
    const nextCharges = Array.isArray(lot.charges)
      ? (lot.charges as Array<Record<string, unknown>>).map((row) => ({
          kind: String(row.kind || 'cargo'),
          original_amount: row.original_amount == null ? '' : String(row.original_amount),
          currency_code: String(row.currency_code || 'KZT'),
          fx_rate: row.fx_rate == null ? '' : String(row.fx_rate),
          expense_id: row.expense_id ? String(row.expense_id) : '',
        }))
      : [];
    setCharges(nextCharges);
  }

  async function saveDraft() {
    setMessage('');
    setError('');
    const { data, error: saveErr } = await supabase.rpc(PURCHASE_LOT_SAVE_RPC, { p_payload: payload() });
    if (saveErr) {
      setError(saveErr.message);
      return null;
    }
    const lot = data as Record<string, unknown>;
    setMessage(t('purchaseLots.saved'));
    setSelected(lot);
    applyLotToForm(lot);
    await load();
    return lot;
  }

  async function receiveLot() {
    setMessage('');
    setError('');
    if (!receiveGate.enabled) {
      if (receiveGate.reason === 'save_draft') setError(t('purchaseLots.saveDraftFirst'));
      return;
    }
    if (busy) return;
    setBusy(true);
    try {
      const saved = await saveDraft();
      const lotId = saved?.id ? String(saved.id) : '';
      if (!lotId) return;
      const { data, error: recvErr } = await supabase.rpc(PURCHASE_LOT_RECEIVE_RPC, { p_lot_id: lotId });
      if (recvErr) {
        setError(recvErr.message);
        return;
      }
      const lot = data as Record<string, unknown>;
      setSelected(lot);
      setMessage(lot.status === 'received' && Number(lot.applied || 0) === 0 ? t('purchaseLots.receiveAlready') : t('purchaseLots.receivedOk'));
      await load();
    } finally {
      setBusy(false);
    }
  }

  async function refreshPreview() {
    setError('');
    const { data, error: prevErr } = await supabase.rpc(PURCHASE_LOT_PREVIEW_RPC, { p_payload: payload() });
    if (prevErr) {
      setError(prevErr.message);
      return;
    }
    const body = data as { lines?: PreviewLine[] } | null;
    setServerPreview(Array.isArray(body?.lines) ? body.lines : []);
  }

  async function applyTrueUp() {
    setMessage('');
    setError('');
    const lotId = selected?.id ? String(selected.id) : '';
    if (!lotId || selected?.status !== 'received') {
      setError(t('purchaseLots.trueUpNeedReceived'));
      return;
    }
    if (!trueUpReason.trim()) {
      setError(t('purchaseLots.trueUpReason'));
      return;
    }
    const { data, error: upErr } = await supabase.rpc(PURCHASE_LOT_TRUE_UP_RPC, {
      p_lot_id: lotId,
      p_operation_id: newClientOperationId(),
      p_reason: trueUpReason.trim(),
      p_charges: charges
        .filter((row) => Number(row.original_amount) > 0)
        .map((row) => ({
          kind: row.kind,
          original_amount: Number(row.original_amount),
          currency_code: row.currency_code,
          fx_rate: row.fx_rate ? Number(row.fx_rate) : null,
        })),
    });
    if (upErr) {
      setError(upErr.message);
      return;
    }
    setMessage(t('purchaseLots.trueUpApplied'));
    setSelected(data as Record<string, unknown>);
    await load();
  }

  async function openLot(id: string) {
    const { data, error: getErr } = await supabase.rpc(PURCHASE_LOT_GET_RPC, { p_lot_id: id });
    if (getErr) {
      setError(getErr.message);
      return;
    }
    const lot = data as Record<string, unknown>;
    setSelected(lot);
    applyLotToForm(lot);
  }

  function setItem(idx: number, patch: Partial<LotDraftItem>) {
    const next = [...items];
    const row = { ...next[idx], ...patch };
    if (patch.qty != null || patch.factory_original != null) {
      /* line factory is stored as factory_original */
    }
    next[idx] = row;
    setItems(next);
  }

  return (
    <Protected role="admin">
      <div className="min-h-screen bg-slate-50">
        <NavAdmin />
        <main className="mx-auto max-w-6xl space-y-6 p-4">
          <div>
            <h1 className="text-xl font-semibold">{t('purchaseLots.title')}</h1>
            <p className="text-sm text-slate-600">{t('purchaseLots.subtitle')}</p>
            <p className="mt-1 text-xs text-slate-500">{t('purchaseLots.noVat')}</p>
          </div>
          {error ? <p className="text-sm text-red-700">{error}</p> : null}
          {message ? <p className="text-sm text-emerald-700">{message}</p> : null}

          <section className="space-y-3 rounded-lg border bg-white p-4">
            <h2 className="font-medium">{t('purchaseLots.create')}</h2>
            <div className="grid gap-3 sm:grid-cols-3">
              <label className="text-sm">
                {t('purchaseLots.lotNumber')}
                <input className="mt-1 w-full rounded border px-2 py-1" value={lotNumber} onChange={(e) => setLotNumber(e.target.value)} />
              </label>
              <label className="text-sm">
                {t('purchaseLots.date')}
                <input type="date" className="mt-1 w-full rounded border px-2 py-1" value={lotDate} onChange={(e) => setLotDate(e.target.value)} />
              </label>
              <label className="text-sm">
                {t('purchaseLots.receivedDate')}
                <input type="date" className="mt-1 w-full rounded border px-2 py-1" value={receivedDate} onChange={(e) => setReceivedDate(e.target.value)} />
              </label>
              <label className="text-sm">
                {t('purchaseLots.supplier')}
                <input className="mt-1 w-full rounded border px-2 py-1" value={supplier} onChange={(e) => setSupplier(e.target.value)} />
              </label>
              <label className="text-sm">
                {t('purchaseLots.warehouse')}
                <select className="mt-1 w-full rounded border px-2 py-1" value={cityId} onChange={(e) => setCityId(e.target.value)}>
                  <option value="">{t('purchaseLots.warehouse')}</option>
                  {cities.map((c) => (
                    <option key={c.id} value={c.id}>
                      {c.name}
                    </option>
                  ))}
                </select>
              </label>
              <label className="text-sm">
                {t('purchaseLots.currency')}
                <select className="mt-1 w-full rounded border px-2 py-1" value={currency} onChange={(e) => setCurrency(e.target.value)}>
                  {WAC_LOT_CURRENCIES.map((c) => (
                    <option key={c} value={c}>
                      {c}
                    </option>
                  ))}
                </select>
              </label>
              <label className="text-sm">
                {t('purchaseLots.fxRate')}
                <input className="mt-1 w-full rounded border px-2 py-1" value={fxRate} onChange={(e) => setFxRate(e.target.value)} />
              </label>
              <label className="text-sm">
                {t('purchaseLots.alloc')}
                <select
                  className="mt-1 w-full rounded border px-2 py-1"
                  value={method}
                  onChange={(e) => setMethod(e.target.value as WacLotAllocMethod)}
                >
                  {WAC_LOT_ALLOC_METHODS.map((m) => (
                    <option key={m} value={m}>
                      {t(`purchaseLots.alloc.${m}`)}
                    </option>
                  ))}
                </select>
              </label>
              <label className="flex items-center gap-2 text-sm sm:col-span-2">
                <input type="checkbox" checked={chargesComplete} onChange={(e) => setChargesComplete(e.target.checked)} />
                {t('purchaseLots.chargesComplete')}
              </label>
            </div>

            {items.map((row, idx) => {
              const qty = Number(row.qty) || 0;
              const line = Number(row.factory_original) || 0;
              const unit = qty > 0 ? line / qty : 0;
              const alloc = preview.lines.find((l) => l.productId === row.product_id);
              return (
                <div key={idx} className="grid gap-2 rounded border border-slate-100 p-2 sm:grid-cols-2 lg:grid-cols-4">
                  <select className="rounded border px-2 py-1 text-sm" value={row.product_id} onChange={(e) => setItem(idx, { product_id: e.target.value })}>
                    <option value="">{t('purchaseLots.product')}</option>
                    {products.map((p) => (
                      <option key={p.id} value={p.id}>
                        {p.name}
                      </option>
                    ))}
                  </select>
                  <input className="rounded border px-2 py-1 text-sm" placeholder={t('purchaseLots.qty')} value={row.qty} onChange={(e) => setItem(idx, { qty: e.target.value })} />
                  <input
                    className="rounded border px-2 py-1 text-sm"
                    placeholder={t('purchaseLots.factoryUnit')}
                    value={qty > 0 && line > 0 ? String(unit) : ''}
                    onChange={(e) => {
                      const u = Number(e.target.value);
                      setItem(idx, { factory_original: Number.isFinite(u) && qty > 0 ? String(u * qty) : e.target.value });
                    }}
                  />
                  <input
                    className="rounded border px-2 py-1 text-sm"
                    placeholder={t('purchaseLots.lineFactory')}
                    value={row.factory_original}
                    onChange={(e) => setItem(idx, { factory_original: e.target.value })}
                  />
                  <select className="rounded border px-2 py-1 text-sm" value={row.factory_currency} onChange={(e) => setItem(idx, { factory_currency: e.target.value })}>
                    {WAC_LOT_CURRENCIES.map((c) => (
                      <option key={c} value={c}>
                        {c}
                      </option>
                    ))}
                  </select>
                  <input className="rounded border px-2 py-1 text-sm" placeholder={t('purchaseLots.fxRate')} value={row.factory_fx_rate} onChange={(e) => setItem(idx, { factory_fx_rate: e.target.value })} />
                  <input className="rounded border px-2 py-1 text-sm" placeholder={t('purchaseLots.weight')} value={row.weight_kg || ''} onChange={(e) => setItem(idx, { weight_kg: e.target.value })} />
                  {method === 'manual' ? (
                    <input
                      className="rounded border px-2 py-1 text-sm"
                      placeholder={t('purchaseLots.allocated')}
                      value={row.manual_allocated || ''}
                      onChange={(e) => setItem(idx, { manual_allocated: e.target.value })}
                    />
                  ) : (
                    <p className="text-xs text-slate-600">
                      {t('purchaseLots.allocated')}: {money(alloc?.allocatedCharges || 0)} · {t('purchaseLots.unitLanded')}:{' '}
                      {alloc?.landedUnit == null ? '—' : money(alloc.landedUnit)}
                    </p>
                  )}
                </div>
              );
            })}
            <button type="button" className="text-sm text-slate-700 underline" onClick={() => setItems([...items, emptyItem()])}>
              {t('purchaseLots.addItem')}
            </button>

            <div className="text-sm font-medium">{t('purchaseLots.charges')}</div>
            {charges.map((row, idx) => (
              <div key={idx} className="grid gap-2 sm:grid-cols-2 lg:grid-cols-5">
                <select
                  className="rounded border px-2 py-1 text-sm"
                  value={row.kind}
                  onChange={(e) => {
                    const next = [...charges];
                    next[idx] = { ...row, kind: e.target.value };
                    setCharges(next);
                  }}
                >
                  {WAC_LOT_CHARGE_KINDS.map((kind) => (
                    <option key={kind} value={kind}>
                      {t(`purchaseLots.kind.${kind}`)}
                    </option>
                  ))}
                </select>
                <input
                  className="rounded border px-2 py-1 text-sm"
                  value={row.original_amount}
                  onChange={(e) => {
                    const next = [...charges];
                    next[idx] = { ...row, original_amount: e.target.value };
                    setCharges(next);
                  }}
                />
                <select
                  className="rounded border px-2 py-1 text-sm"
                  value={row.currency_code}
                  onChange={(e) => {
                    const next = [...charges];
                    next[idx] = { ...row, currency_code: e.target.value };
                    setCharges(next);
                  }}
                >
                  {WAC_LOT_CURRENCIES.map((c) => (
                    <option key={c} value={c}>
                      {c}
                    </option>
                  ))}
                </select>
                <input
                  className="rounded border px-2 py-1 text-sm"
                  placeholder={t('purchaseLots.fxRate')}
                  value={row.fx_rate}
                  onChange={(e) => {
                    const next = [...charges];
                    next[idx] = { ...row, fx_rate: e.target.value };
                    setCharges(next);
                  }}
                />
                <input
                  className="rounded border px-2 py-1 text-sm"
                  placeholder={t('purchaseLots.expenseId')}
                  value={row.expense_id || ''}
                  onChange={(e) => {
                    const next = [...charges];
                    next[idx] = { ...row, expense_id: e.target.value };
                    setCharges(next);
                  }}
                />
              </div>
            ))}
            <button
              type="button"
              className="text-sm text-slate-700 underline"
              onClick={() => setCharges([...charges, { kind: 'cargo', original_amount: '', currency_code: 'KZT', fx_rate: '', expense_id: '' }])}
            >
              {t('purchaseLots.addCharge')}
            </button>
            <p className="text-sm">
              {t('purchaseLots.landed')}: {money(preview.landedTotal)}
              {preview.error ? ` · ${preview.error}` : ''}
            </p>
            {!completeness.complete ? <p className="text-sm text-amber-800">{t('purchaseLots.needsClarification')}</p> : null}
            <p className="text-xs text-slate-500">{t('purchaseLots.previewHint')}</p>
            <div className="flex flex-wrap gap-2">
              <button type="button" className="rounded bg-slate-900 px-3 py-1.5 text-sm text-white" onClick={() => void saveDraft()} disabled={busy}>
                {t('purchaseLots.saveDraft')}
              </button>
              <button type="button" className="rounded border px-3 py-1.5 text-sm" onClick={() => void refreshPreview()}>
                {t('purchaseLots.preview')}
              </button>
              <button
                type="button"
                className={`rounded border px-3 py-1.5 text-sm ${receiveGate.enabled ? 'border-slate-900 text-slate-900' : 'text-slate-400'}`}
                disabled={!receiveGate.enabled || busy}
                title={
                  receiveGate.reason === 'wac_preparing'
                    ? t('purchaseLots.receiveBlocked')
                    : receiveGate.reason === 'save_draft'
                      ? t('purchaseLots.saveDraftFirst')
                      : receiveGate.reason === 'already_received'
                        ? t('purchaseLots.receiveAlready')
                        : receiveGate.reason === 'incomplete'
                          ? t('purchaseLots.needsClarification')
                          : t('purchaseLots.receive')
                }
                onClick={() => void receiveLot()}
              >
                {t('purchaseLots.receive')}
              </button>
            </div>
            {receiveGate.reason === 'wac_preparing' ? <p className="text-sm text-amber-800">{t('purchaseLots.receiveBlocked')}</p> : null}
            {receiveGate.reason === 'save_draft' ? <p className="text-sm text-amber-800">{t('purchaseLots.saveDraftFirst')}</p> : null}
            {receiveGate.reason === 'already_received' ? <p className="text-sm text-slate-600">{t('purchaseLots.receiveAlready')}</p> : null}

            {serverPreview.length > 0 ? (
              <TableScroll>
                <table className="min-w-full text-sm">
                  <thead>
                    <tr className="text-left text-slate-500">
                      <th className="p-2">{t('purchaseLots.product')}</th>
                      <th className="p-2">{t('purchaseLots.oldQty')}</th>
                      <th className="p-2">{t('purchaseLots.oldWac')}</th>
                      <th className="p-2">{t('purchaseLots.qty')}</th>
                      <th className="p-2">{t('purchaseLots.unitLanded')}</th>
                      <th className="p-2">{t('purchaseLots.newQty')}</th>
                      <th className="p-2">{t('purchaseLots.newWac')}</th>
                      <th className="p-2">{t('purchaseLots.delta')}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {serverPreview.map((row) => {
                      const product = products.find((p) => p.id === row.product_id);
                      return (
                        <tr key={row.product_id} className="border-t">
                          <td className="p-2">{product?.name || row.product_id.slice(0, 8)}</td>
                          <td className="p-2">{row.old_qty}</td>
                          <td className="p-2">{row.old_unit == null ? '—' : money(row.old_unit)}</td>
                          <td className="p-2">{row.lot_qty}</td>
                          <td className="p-2">{row.lot_unit == null ? '—' : money(row.lot_unit)}</td>
                          <td className="p-2">{row.new_qty}</td>
                          <td className="p-2">{row.new_unit == null ? '—' : money(row.new_unit)}</td>
                          <td className="p-2">{row.delta == null ? '—' : money(row.delta)}</td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </TableScroll>
            ) : null}
          </section>

          <section className="rounded-lg border bg-white p-4">
            <h2 className="mb-3 font-medium">{t('purchaseLots.list')}</h2>
            {loading ? (
              <p className="text-sm text-slate-500">{t('purchaseLots.loading')}</p>
            ) : lots.length === 0 ? (
              <p className="text-sm text-slate-500">{t('purchaseLots.empty')}</p>
            ) : (
              <TableScroll>
                <table className="min-w-full text-sm">
                  <thead>
                    <tr className="text-left text-slate-500">
                      <th className="p-2">{t('purchaseLots.lotNumber')}</th>
                      <th className="p-2">{t('purchaseLots.date')}</th>
                      <th className="p-2">{t('purchaseLots.supplier')}</th>
                      <th className="p-2">{t('purchaseLots.status')}</th>
                      <th className="p-2">{t('purchaseLots.landed')}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {lots.map((lot) => (
                      <tr key={lot.id} className="cursor-pointer border-t hover:bg-slate-50" onClick={() => void openLot(lot.id)}>
                        <td className="p-2">{lot.lot_number || lot.id.slice(0, 8)}</td>
                        <td className="p-2">{lot.lot_date || '—'}</td>
                        <td className="p-2">{lot.supplier || '—'}</td>
                        <td className="p-2">{lot.status === 'received' ? t('purchaseLots.received') : t('purchaseLots.draft')}</td>
                        <td className="p-2">{money(Number(lot.landed_total || 0))}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </TableScroll>
            )}
            {selected ? (
              <div className="mt-3 space-y-2">
                <p className="text-xs text-slate-600">{t('purchaseLots.trueUpHint')}</p>
                <p className="text-xs text-amber-900">{t('purchaseLots.trueUpPoolHint')}</p>
                {Array.isArray(selected.items) ? (
                  <ul className="space-y-1 text-sm text-slate-800">
                    {(selected.items as { product_id?: string; inventory_delta?: number; sold_delta?: number }[]).map(
                      (item, idx) => (
                        <li key={String(item.product_id || idx)}>
                          {t('purchaseLots.inventoryDelta')}: {money(Number(item.inventory_delta || 0))} ·{' '}
                          {t('purchaseLots.soldDelta')}: {money(Number(item.sold_delta || 0))}
                        </li>
                      )
                    )}
                  </ul>
                ) : null}
                <label className="block text-sm">
                  {t('purchaseLots.trueUpReason')}
                  <input className="mt-1 w-full rounded border px-2 py-1" value={trueUpReason} onChange={(e) => setTrueUpReason(e.target.value)} />
                </label>
                <button type="button" className="rounded border px-3 py-1.5 text-sm" onClick={() => void applyTrueUp()}>
                  {t('purchaseLots.trueUp')}
                </button>
                <pre className="overflow-auto rounded bg-slate-50 p-3 text-xs">{JSON.stringify(selected, null, 2)}</pre>
              </div>
            ) : null}
          </section>
        </main>
      </div>
    </Protected>
  );
}
