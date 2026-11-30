'use client';

import { useCallback, useEffect, useMemo, useState, type ReactNode } from 'react';
import Link from 'next/link';
import Protected from '@/components/Protected';
import NavAdmin from '@/components/NavAdmin';
import AccountingCutoverCard from '@/components/AccountingCutoverCard';
import TableScroll from '@/components/TableScroll';
import { supabase } from '@/lib/supabaseClient';
import { useTranslation } from '@/lib/i18n';
import { parseCutoverPayload, type AccountingCutover } from '@/lib/accountingCutover';

type TabId = 'stock' | 'debts' | 'sellers' | 'preorders' | 'transit' | 'summary';
type Line = { product_id: string; qty: string; price: string };
type StockCell = { qty: string; unit_cost: string; dirty: boolean; error?: string };
type Rec = Record<string, unknown>;

const TABS: TabId[] = ['stock', 'debts', 'sellers', 'preorders', 'transit', 'summary'];
const inp = 'w-full rounded border border-gray-300 px-3 py-2 text-gray-900';

function asStr(v: unknown): string {
  return v == null ? '' : String(v);
}

function money(n: number): string {
  return n.toLocaleString('ru-KZ', { maximumFractionDigits: 2 });
}

function Field({ label, children }: { label: string; children: ReactNode }) {
  return (
    <label className="block text-sm">
      <span className="mb-1 block font-medium text-gray-800">{label}</span>
      {children}
    </label>
  );
}

function emptyLine(): Line {
  return { product_id: '', qty: '', price: '' };
}

function LinesEditor({
  items,
  onChange,
  showPrice,
  cityId,
  products,
  t,
  availOf,
  wacOf,
}: {
  items: Line[];
  onChange: (next: Line[]) => void;
  showPrice: boolean;
  cityId?: string;
  products: Array<{ id: string; name: string }>;
  t: (key: string) => string;
  availOf: (cityId: string, productId: string) => number;
  wacOf: (productId: string) => number | null;
}) {
  return (
    <div className="space-y-2" data-line-items>
      {items.map((it, idx) => {
        const qty = Number(it.qty) || 0;
        const avail = cityId && it.product_id ? availOf(cityId, it.product_id) : null;
        const reserved = avail == null ? null : Math.min(qty, avail);
        const uncovered = avail == null ? 0 : Math.max(0, qty - avail);
        const wac = it.product_id ? wacOf(it.product_id) : null;
        return (
          <div key={idx} className="grid grid-cols-1 gap-2 rounded border border-gray-200 p-2 md:grid-cols-12">
            <div className={showPrice ? 'md:col-span-5' : 'md:col-span-6'}>
              <Field label={t('setup.product')}>
                <select
                  className={inp}
                  value={it.product_id}
                  onChange={(e) => {
                    const next = [...items];
                    next[idx] = { ...it, product_id: e.target.value };
                    onChange(next);
                  }}
                >
                  <option value="">{t('setup.choose')}</option>
                  {products.map((p) => (
                    <option key={p.id} value={p.id}>{p.name}</option>
                  ))}
                </select>
              </Field>
            </div>
            <div className="md:col-span-2">
              <Field label={t('setup.qty')}>
                <input
                  className={inp}
                  inputMode="decimal"
                  value={it.qty}
                  onChange={(e) => {
                    const next = [...items];
                    next[idx] = { ...it, qty: e.target.value };
                    onChange(next);
                  }}
                />
              </Field>
            </div>
            {showPrice ? (
              <div className="md:col-span-3">
                <Field label={t('setup.unitPrice')}>
                  <input
                    className={inp}
                    inputMode="decimal"
                    value={it.price}
                    onChange={(e) => {
                      const next = [...items];
                      next[idx] = { ...it, price: e.target.value };
                      onChange(next);
                    }}
                  />
                </Field>
              </div>
            ) : (
              <div className="md:col-span-3">
                <Field label={t('setup.wacUnit')}>
                  <input className={inp} readOnly value={wac == null ? '—' : money(wac)} />
                </Field>
              </div>
            )}
            <div className="flex items-end md:col-span-2">
              <button
                type="button"
                className="mb-0.5 text-sm text-red-700 underline"
                onClick={() => onChange(items.filter((_, i) => i !== idx))}
              >
                {t('setup.removeLine')}
              </button>
            </div>
            {cityId && it.product_id ? (
              <p className="text-xs text-gray-600 md:col-span-12">
                {t('setup.available')}: {avail} · {t('setup.willReserve')}: {reserved} · {t('setup.uncovered')}: {uncovered}
              </p>
            ) : null}
          </div>
        );
      })}
      <button type="button" className="text-sm text-blue-700 underline" onClick={() => onChange([...items, emptyLine()])}>
        {t('setup.addLine')}
      </button>
    </div>
  );
}

function lineSum(items: Line[]): number {
  return items.reduce((s, it) => s + (Number(it.qty) || 0) * (Number(it.price) || 0), 0);
}

export default function AdminSetupPage() {
  const { t } = useTranslation();
  const [tab, setTab] = useState<TabId>('stock');
  const [cutover, setCutover] = useState<AccountingCutover | null>(null);
  const [msg, setMsg] = useState('');
  const [msgOk, setMsgOk] = useState(false);
  const [products, setProducts] = useState<{ id: string; name: string }[]>([]);
  const [cities, setCities] = useState<{ id: string; name: string }[]>([]);
  const [sellers, setSellers] = useState<{ id: string; display_name: string; city_id: string | null }[]>([]);
  const [inv, setInv] = useState<Array<{ city_id: string; product_id: string; qty_on_hand: number; qty_reserved: number }>>([]);
  const [ledger, setLedger] = useState<Array<{ product_id: string; inventory_value: number }>>([]);
  const [q, setQ] = useState('');
  const [stockCity, setStockCity] = useState('');
  const [stockCells, setStockCells] = useState<Record<string, Record<string, StockCell>>>({});
  const [savedStock, setSavedStock] = useState<Rec[]>([]);
  const [debts, setDebts] = useState<Rec[]>([]);
  const [preorders, setPreorders] = useState<Rec[]>([]);
  const [sellerDrafts, setSellerDrafts] = useState<Rec[]>([]);
  const [transfers, setTransfers] = useState<Rec[]>([]);
  const [preview, setPreview] = useState<Rec | null>(null);
  const [ack, setAck] = useState({ no_preorders: false, no_transfers: false, no_debts: false });
  const [debtFilter, setDebtFilter] = useState('');
  const [debt, setDebt] = useState({
    id: '',
    seller_id: '',
    city_id: '',
    customer_name: '',
    customer_phone: '',
    original_at: '',
    original_sum: '',
    paid_before: '',
    due_at: '',
    comment: '',
    items: [emptyLine()] as Line[],
  });
  const [sellerBal, setSellerBal] = useState({
    id: '',
    seller_id: '',
    payable_to_seller: '',
    seller_owes_business: '',
    comment: '',
  });
  const [pre, setPre] = useState({
    id: '',
    seller_id: '',
    city_id: '',
    customer_name: '',
    customer_phone: '',
    original_at: '',
    pickup_date: '',
    paid_before: '',
    comment: '',
    items: [emptyLine(), emptyLine()] as Line[],
  });
  const [tr, setTr] = useState({
    id: '',
    from_city_id: '',
    to_city_id: '',
    sent_at: '',
    already_off_source: true,
    comment: '',
    items: [emptyLine(), emptyLine()] as Line[],
  });

  const mode = cutover?.operations_mode || 'legacy';
  const locked = mode !== 'setup';

  const load = useCallback(async () => {
    const { data, error } = await supabase.rpc('admin_setup_bundle');
    if (error) {
      setMsgOk(false);
      setMsg(error.message);
      return;
    }
    const bundle = data as {
      cutover?: unknown;
      stock?: Rec[];
      debts?: Rec[];
      preorders?: Rec[];
      sellers?: Rec[];
      transfers?: Rec[];
    };
    setCutover(parseCutoverPayload(bundle.cutover));
    setSavedStock(bundle.stock || []);
    setDebts(bundle.debts || []);
    setPreorders(bundle.preorders || []);
    setSellerDrafts(bundle.sellers || []);
    setTransfers(bundle.transfers || []);
    const ackRaw = parseCutoverPayload(bundle.cutover).setup_ack || {};
    setAck({
      no_preorders: ackRaw.no_preorders === true,
      no_transfers: ackRaw.no_transfers === true,
      no_debts: ackRaw.no_debts === true,
    });
    const { data: invRows } = await supabase.from('inventory').select('city_id, product_id, qty_on_hand, qty_reserved');
    setInv((invRows || []) as typeof inv);
    const { data: ledRows } = await supabase.from('product_cost_ledger').select('product_id, inventory_value');
    setLedger((ledRows || []) as typeof ledger);
  }, []);

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- one-shot load
    void load();
    void supabase.from('products').select('id, name').eq('is_active', true).then(({ data }) => setProducts(data || []));
    void supabase.from('cities').select('id, name').eq('is_active', true).then(({ data }) => setCities(data || []));
    void supabase
      .from('profiles')
      .select('id, display_name, city_id')
      .eq('role', 'seller')
      .eq('is_active', true)
      .then(({ data }) => setSellers((data || []) as typeof sellers));
    try {
      const stored = sessionStorage.getItem('setup.tab');
      if (stored && TABS.includes(stored as TabId)) setTab(stored as TabId);
    } catch {
      /* ignore */
    }
  }, [load]);

  useEffect(() => {
    try {
      sessionStorage.setItem('setup.tab', tab);
    } catch {
      /* ignore */
    }
  }, [tab]);

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- merge saved opening stock without clobbering dirty cells
    setStockCells((prev) => {
      const next: Record<string, Record<string, StockCell>> = { ...prev };
      for (const row of savedStock) {
        const city = asStr(row.city_id);
        const pid = asStr(row.product_id);
        if (!city || !pid) continue;
        const cur = next[city]?.[pid];
        if (cur?.dirty) continue;
        next[city] = {
          ...(next[city] || {}),
          [pid]: { qty: asStr(row.qty), unit_cost: asStr(row.unit_cost), dirty: false },
        };
      }
      return next;
    });
  }, [savedStock]);

  const nameOf = (id: string) => products.find((p) => p.id === id)?.name || id.slice(0, 8);
  const cityOf = (id: string) => cities.find((c) => c.id === id)?.name || id.slice(0, 8);
  const sellerOf = (id: string) => sellers.find((s) => s.id === id)?.display_name || id.slice(0, 8);

  const wacOf = (productId: string): number | null => {
    const value = ledger.find((l) => l.product_id === productId)?.inventory_value;
    const qty = inv.filter((i) => i.product_id === productId).reduce((s, i) => s + Number(i.qty_on_hand || 0), 0);
    if (value == null || qty <= 0) return null;
    return Number(value) / qty;
  };

  const availOf = (cityId: string, productId: string): number => {
    const row = inv.find((i) => i.city_id === cityId && i.product_id === productId);
    return Math.max(0, Number(row?.qty_on_hand || 0) - Number(row?.qty_reserved || 0));
  };

  const filteredProducts = useMemo(() => {
    const s = q.trim().toLowerCase();
    if (!s) return products;
    return products.filter((p) => p.name.toLowerCase().includes(s));
  }, [products, q]);

  function setCell(pid: string, patch: Partial<StockCell>) {
    if (!stockCity) return;
    setStockCells((prev) => ({
      ...prev,
      [stockCity]: {
        ...(prev[stockCity] || {}),
        [pid]: { ...(prev[stockCity]?.[pid] || { qty: '', unit_cost: '', dirty: true }), ...patch, dirty: true },
      },
    }));
  }

  function notify(ok: boolean, text: string) {
    setMsgOk(ok);
    setMsg(text);
  }

  async function beginSetup() {
    const { error } = await supabase.rpc('admin_begin_setup');
    notify(!error, error ? error.message : t('setup.beginOk'));
    await load();
  }

  async function saveStockBatch() {
    if (!stockCity) {
      notify(false, t('setup.needCity'));
      return;
    }
    const cells = stockCells[stockCity] || {};
    const rows = Object.entries(cells)
      .filter(([, c]) => c.dirty || c.qty !== '')
      .map(([product_id, c]) => ({
        city_id: stockCity,
        product_id,
        qty: Number(c.qty || 0),
        unit_cost: c.unit_cost === '' ? null : Number(c.unit_cost),
      }));
    if (rows.length === 0) {
      notify(false, t('setup.nothingToSave'));
      return;
    }
    const { data, error } = await supabase.rpc('admin_opening_stock_upsert_batch', { p_rows: rows });
    if (error) {
      notify(false, error.message);
      return;
    }
    const payload = data as { ok?: boolean; saved?: number; failed?: number; results?: Array<Rec> };
    const failed = payload.results?.filter((r) => r.ok === false) || [];
    setStockCells((prev) => {
      const cityMap = { ...(prev[stockCity] || {}) };
      for (const r of payload.results || []) {
        const pid = asStr(r.product_id);
        if (!pid) continue;
        cityMap[pid] = {
          qty: asStr(r.qty ?? cityMap[pid]?.qty),
          unit_cost: asStr(r.unit_cost ?? cityMap[pid]?.unit_cost),
          dirty: r.ok === false,
          error: r.ok === false ? asStr(r.error) : undefined,
        };
      }
      return { ...prev, [stockCity]: cityMap };
    });
    if (!payload.ok || failed.length > 0) {
      notify(false, t('setup.partialStockFail').replace('{n}', String(failed.length)));
    } else {
      notify(true, t('setup.stockSaved').replace('{n}', String(payload.saved || rows.length)));
    }
    await load();
  }

  async function saveDebt() {
    const orig = Number(debt.original_sum || 0);
    const paid = Number(debt.paid_before || 0);
    const items = debt.items
      .filter((it) => it.product_id && Number(it.qty) > 0)
      .map((it) => ({ product_id: it.product_id, qty: Number(it.qty), price: Number(it.price || 0) }));
    const { error } = await supabase.rpc('admin_opening_debt_upsert', {
      p_row: {
        id: debt.id || null,
        seller_id: debt.seller_id,
        city_id: debt.city_id,
        customer_name: debt.customer_name,
        customer_phone: debt.customer_phone,
        original_at: debt.original_at || null,
        original_sum: orig,
        paid_before: paid,
        remainder: orig - paid,
        due_at: debt.due_at || null,
        comment: debt.comment,
        items,
      },
    });
    notify(!error, error ? error.message : t('setup.saved'));
    if (!error) {
      setDebt({
        id: '',
        seller_id: '',
        city_id: '',
        customer_name: '',
        customer_phone: '',
        original_at: '',
        original_sum: '',
        paid_before: '',
        due_at: '',
        comment: '',
        items: [emptyLine()],
      });
    }
    await load();
  }

  async function saveSeller() {
    const { error } = await supabase.rpc('admin_opening_seller_upsert', {
      p_row: {
        id: sellerBal.id || null,
        seller_id: sellerBal.seller_id,
        payable_to_seller: Number(sellerBal.payable_to_seller || 0),
        seller_owes_business: Number(sellerBal.seller_owes_business || 0),
        comment: sellerBal.comment,
      },
    });
    notify(!error, error ? error.message : t('setup.saved'));
    if (!error) {
      setSellerBal({ id: '', seller_id: '', payable_to_seller: '', seller_owes_business: '', comment: '' });
    }
    await load();
  }

  async function savePre() {
    const items = pre.items
      .filter((it) => it.product_id && Number(it.qty) > 0)
      .map((it) => ({ product_id: it.product_id, qty: Number(it.qty), price: Number(it.price || 0) }));
    const orig = Math.round(items.reduce((s, it) => s + it.qty * it.price, 0) * 100) / 100;
    const paid = Number(pre.paid_before || 0);
    const { error } = await supabase.rpc('admin_opening_preorder_upsert', {
      p_row: {
        id: pre.id || null,
        seller_id: pre.seller_id,
        city_id: pre.city_id,
        customer_name: pre.customer_name,
        customer_phone: pre.customer_phone,
        original_at: pre.original_at || null,
        pickup_date: pre.pickup_date || null,
        original_sum: orig,
        paid_before: paid,
        remainder: orig - paid,
        comment: pre.comment,
        items,
      },
    });
    notify(!error, error ? error.message : t('setup.saved'));
    if (!error) {
      setPre({
        id: '',
        seller_id: '',
        city_id: '',
        customer_name: '',
        customer_phone: '',
        original_at: '',
        pickup_date: '',
        paid_before: '',
        comment: '',
        items: [emptyLine(), emptyLine()],
      });
    }
    await load();
  }

  async function saveTransfer() {
    const items = tr.items
      .filter((it) => it.product_id && Number(it.qty) > 0)
      .map((it) => {
        const wac = wacOf(it.product_id);
        return { product_id: it.product_id, qty: Number(it.qty), unit_cost: wac };
      });
    const { error } = await supabase.rpc('admin_opening_transfer_upsert', {
      p_row: {
        id: tr.id || null,
        from_city_id: tr.from_city_id,
        to_city_id: tr.to_city_id,
        sent_at: tr.sent_at || null,
        already_off_source: tr.already_off_source,
        comment: tr.comment,
        items,
      },
    });
    notify(!error, error ? error.message : t('setup.saved'));
    if (!error) {
      setTr({
        id: '',
        from_city_id: '',
        to_city_id: '',
        sent_at: '',
        already_off_source: true,
        comment: '',
        items: [emptyLine(), emptyLine()],
      });
    }
    await load();
  }

  async function saveAck() {
    const { error } = await supabase.rpc('admin_setup_ack', { p_ack: ack });
    notify(!error, error ? error.message : t('setup.saved'));
    await load();
    await loadPreview();
  }

  async function loadPreview() {
    const { data, error } = await supabase.rpc('admin_setup_preview');
    if (error) notify(false, error.message);
    else setPreview(data as Rec);
  }

  async function activate() {
    if (!window.confirm(t('setup.activate'))) return;
    const { data, error } = await supabase.rpc('admin_activate_operations');
    notify(!error, error ? error.message : asStr((data as Rec)?.status || 'active'));
    await load();
    await loadPreview();
  }

  async function delDraft(kind: string, id: string) {
    if (!window.confirm(t('setup.confirmDelete'))) return;
    const { error } = await supabase.rpc('admin_opening_draft_delete', { p_kind: kind, p_id: id });
    notify(!error, error ? error.message : t('setup.deleted'));
    await load();
  }

  function editDebt(row: Rec) {
    const itemsRaw = Array.isArray(row.items) ? (row.items as Rec[]) : [];
    setDebt({
      id: asStr(row.id),
      seller_id: asStr(row.seller_id),
      city_id: asStr(row.city_id),
      customer_name: asStr(row.customer_name),
      customer_phone: asStr(row.customer_phone),
      original_at: asStr(row.original_at).slice(0, 10),
      original_sum: asStr(row.original_sum),
      paid_before: asStr(row.paid_before),
      due_at: asStr(row.due_at).slice(0, 10),
      comment: asStr(row.comment),
      items: itemsRaw.length
        ? itemsRaw.map((it) => ({ product_id: asStr(it.product_id), qty: asStr(it.qty), price: asStr(it.price) }))
        : [emptyLine()],
    });
    setTab('debts');
  }

  function editSeller(row: Rec) {
    setSellerBal({
      id: asStr(row.id),
      seller_id: asStr(row.seller_id),
      payable_to_seller: asStr(row.payable_to_seller),
      seller_owes_business: asStr(row.seller_owes_business),
      comment: asStr(row.comment),
    });
    setTab('sellers');
  }

  function editPre(row: Rec) {
    const itemsRaw = Array.isArray(row.items) ? (row.items as Rec[]) : [];
    setPre({
      id: asStr(row.id),
      seller_id: asStr(row.seller_id),
      city_id: asStr(row.city_id),
      customer_name: asStr(row.customer_name),
      customer_phone: asStr(row.customer_phone),
      original_at: asStr(row.original_at).slice(0, 10),
      pickup_date: asStr(row.pickup_date).slice(0, 10),
      paid_before: asStr(row.paid_before),
      comment: asStr(row.comment),
      items: itemsRaw.length
        ? itemsRaw.map((it) => ({ product_id: asStr(it.product_id), qty: asStr(it.qty), price: asStr(it.price) }))
        : [emptyLine(), emptyLine()],
    });
    setTab('preorders');
  }

  function editTr(row: Rec) {
    const itemsRaw = Array.isArray(row.items) ? (row.items as Rec[]) : [];
    setTr({
      id: asStr(row.id),
      from_city_id: asStr(row.from_city_id),
      to_city_id: asStr(row.to_city_id),
      sent_at: asStr(row.sent_at).slice(0, 10),
      already_off_source: row.already_off_source !== false,
      comment: asStr(row.comment),
      items: itemsRaw.length
        ? itemsRaw.map((it) => ({ product_id: asStr(it.product_id), qty: asStr(it.qty), price: '' }))
        : [emptyLine(), emptyLine()],
    });
    setTab('transit');
  }

  const debtRemainder = (Number(debt.original_sum) || 0) - (Number(debt.paid_before) || 0);
  const preTotal = lineSum(pre.items);
  const preRemain = preTotal - (Number(pre.paid_before) || 0);
  const sellerNet = (Number(sellerBal.payable_to_seller) || 0) - (Number(sellerBal.seller_owes_business) || 0);
  const previewErrors = Array.isArray(preview?.errors) ? (preview?.errors as string[]) : [];
  const canActivate = preview?.can_activate === true && mode === 'setup';
  const beginDisabled = mode !== 'legacy';
  const beginReason =
    mode === 'active' ? t('setup.alreadyActive') : mode === 'setup' ? t('setup.alreadySetup') : '';
  const activateReason = !preview
    ? t('setup.needPreview')
    : mode !== 'setup'
      ? t('setup.activateOnlySetup')
      : previewErrors.length
        ? previewErrors.map((e) => t(`setup.err.${e}` as 'setup.err.not_in_setup') || e).join('; ')
        : '';

  const visibleDebts = debts.filter((d) => {
    const s = debtFilter.trim().toLowerCase();
    if (!s) return true;
    return [d.customer_name, d.customer_phone, sellerOf(asStr(d.seller_id)), cityOf(asStr(d.city_id))]
      .join(' ')
      .toLowerCase()
      .includes(s);
  });

  const stockCityCells = stockCells[stockCity] || {};
  const lineProps = { products, t, availOf, wacOf };

  return (
    <Protected role="admin">
      <div className="min-h-screen bg-white">
        <NavAdmin />
        <div className="mx-auto max-w-6xl space-y-4 p-4">
          <h1 className="text-2xl font-bold text-gray-900">{t('setup.title')}</h1>
          <p className="text-sm text-gray-700">{t('setup.hint')}</p>
          <p className="text-sm font-medium text-gray-900" data-setup-mode={mode}>
            {mode === 'setup' ? t('setup.modeSetup') : mode === 'active' ? t('setup.modeActive') : t('setup.modeLegacy')}
          </p>
          {msg ? (
            <p className={`text-sm ${msgOk ? 'text-emerald-700' : 'text-red-700'}`} data-setup-msg>
              {msg}
            </p>
          ) : null}

          <AccountingCutoverCard />

          <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
            <button
              type="button"
              data-setup-begin
              disabled={beginDisabled}
              title={beginReason}
              className="rounded-lg bg-amber-600 px-4 py-2 text-white disabled:cursor-not-allowed disabled:bg-gray-400"
              onClick={() => void beginSetup()}
            >
              {t('setup.begin')}
            </button>
            {beginReason ? <p className="text-xs text-gray-600">{beginReason}</p> : null}
          </div>

          <section className="space-y-2 rounded-lg border p-3">
            <h2 className="font-semibold text-gray-900">{t('setup.catalogs')}</h2>
            <div className="flex flex-wrap gap-3 text-sm">
              <Link className="underline" href="/admin/products">{t('setup.linkProducts')}</Link>
              <Link className="underline" href="/admin/locations">{t('setup.linkCities')}</Link>
              <Link className="underline" href="/admin/users">{t('setup.linkUsers')}</Link>
              <Link className="underline" href="/admin/seller-tariffs">{t('setup.linkTariffs')}</Link>
              <Link className="underline" href="/admin/seller-balances">{t('setup.linkBalances')}</Link>
            </div>
          </section>

          <div className="flex gap-2 overflow-x-auto border-b pb-2" role="tablist">
            {TABS.map((id) => (
              <button
                key={id}
                type="button"
                role="tab"
                data-setup-tab={id}
                aria-selected={tab === id}
                className={`whitespace-nowrap rounded-t px-3 py-2 text-sm ${
                  tab === id ? 'bg-slate-900 text-white' : 'bg-slate-100 text-slate-800'
                }`}
                onClick={() => setTab(id)}
              >
                {t(`setup.tab.${id}` as 'setup.tab.stock')}
              </button>
            ))}
          </div>

          {tab === 'stock' ? (
            <section className="space-y-3 rounded-lg border p-3" data-setup-panel="stock">
              <Field label={t('setup.cityOrWarehouse')}>
                <select className={inp} value={stockCity} onChange={(e) => setStockCity(e.target.value)} data-stock-city>
                  <option value="">{t('setup.choose')}</option>
                  {cities.map((c) => (
                    <option key={c.id} value={c.id}>{c.name}</option>
                  ))}
                </select>
              </Field>
              <Field label={t('setup.searchProduct')}>
                <input className={inp} value={q} onChange={(e) => setQ(e.target.value)} />
              </Field>
              <TableScroll minWidth="48rem" stickyFirst>
                <table className="text-sm" data-stock-table>
                  <thead className="bg-gray-100">
                    <tr>
                      <th className="p-2 text-left">{t('setup.product')}</th>
                      <th className="p-2 text-left">{t('setup.physicalQty')}</th>
                      <th className="p-2 text-left">{t('setup.unitCost')}</th>
                      <th className="p-2 text-left">{t('setup.lineValue')}</th>
                      <th className="p-2 text-left">{t('setup.saveStatus')}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {filteredProducts.map((p) => {
                      const cell = stockCityCells[p.id] || { qty: '', unit_cost: '', dirty: false };
                      const qty = Number(cell.qty) || 0;
                      const cost = Number(cell.unit_cost) || 0;
                      const saved = savedStock.find((s) => asStr(s.city_id) === stockCity && asStr(s.product_id) === p.id);
                      const status = cell.error
                        ? cell.error
                        : cell.dirty
                          ? t('setup.statusUnsaved')
                          : saved
                            ? t('setup.statusSaved')
                            : t('setup.statusEmpty');
                      return (
                        <tr key={p.id} className="border-t">
                          <td className="p-2">{p.name}</td>
                          <td className="p-2">
                            <input
                              className={inp}
                              inputMode="decimal"
                              value={cell.qty}
                              disabled={locked || !stockCity}
                              onChange={(e) => setCell(p.id, { qty: e.target.value })}
                            />
                          </td>
                          <td className="p-2">
                            <input
                              className={inp}
                              inputMode="decimal"
                              value={cell.unit_cost}
                              disabled={locked || !stockCity}
                              onChange={(e) => setCell(p.id, { unit_cost: e.target.value })}
                            />
                          </td>
                          <td className="p-2 tabular-nums">{money(qty * cost)}</td>
                          <td className="p-2 text-xs">{status}</td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </TableScroll>
              <button
                type="button"
                data-save-stock-batch
                disabled={locked}
                className="rounded-lg bg-blue-600 px-4 py-2 text-white disabled:bg-gray-400"
                onClick={() => void saveStockBatch()}
              >
                {t('setup.saveStockBatch')}
              </button>
            </section>
          ) : null}

          {tab === 'debts' ? (
            <section className="space-y-3 rounded-lg border p-3" data-setup-panel="debts">
              <div className="grid grid-cols-1 gap-3 md:grid-cols-2">
                <Field label={t('setup.seller')}>
                  <select className={inp} value={debt.seller_id} disabled={locked} onChange={(e) => setDebt({ ...debt, seller_id: e.target.value })}>
                    <option value="">{t('setup.choose')}</option>
                    {sellers.map((s) => <option key={s.id} value={s.id}>{s.display_name}</option>)}
                  </select>
                </Field>
                <Field label={t('setup.city')}>
                  <select className={inp} value={debt.city_id} disabled={locked} onChange={(e) => setDebt({ ...debt, city_id: e.target.value })}>
                    <option value="">{t('setup.choose')}</option>
                    {cities.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                  </select>
                </Field>
                <Field label={t('setup.client')}>
                  <input className={inp} value={debt.customer_name} disabled={locked} onChange={(e) => setDebt({ ...debt, customer_name: e.target.value })} />
                </Field>
                <Field label={t('setup.phone')}>
                  <input className={inp} value={debt.customer_phone} disabled={locked} onChange={(e) => setDebt({ ...debt, customer_phone: e.target.value })} />
                </Field>
                <Field label={t('setup.originalAt')}>
                  <input type="date" className={inp} value={debt.original_at} disabled={locked} onChange={(e) => setDebt({ ...debt, original_at: e.target.value })} />
                </Field>
                <Field label={t('setup.originalSum')}>
                  <input className={inp} inputMode="decimal" value={debt.original_sum} disabled={locked} onChange={(e) => setDebt({ ...debt, original_sum: e.target.value })} data-debt-original />
                </Field>
                <Field label={t('setup.paidBefore')}>
                  <input className={inp} inputMode="decimal" value={debt.paid_before} disabled={locked} onChange={(e) => setDebt({ ...debt, paid_before: e.target.value })} data-debt-paid />
                </Field>
                <Field label={t('setup.remainder')}>
                  <input className={inp} readOnly value={money(debtRemainder)} data-debt-remainder />
                </Field>
                <Field label={t('setup.dueAt')}>
                  <input type="date" className={inp} value={debt.due_at} disabled={locked} onChange={(e) => setDebt({ ...debt, due_at: e.target.value })} />
                </Field>
                <Field label={t('setup.comment')}>
                  <input className={inp} value={debt.comment} disabled={locked} onChange={(e) => setDebt({ ...debt, comment: e.target.value })} />
                </Field>
              </div>
              <p className="text-sm font-medium">{t('setup.lineItemsOptional')}</p>
              <LinesEditor items={debt.items} showPrice onChange={(items) => setDebt({ ...debt, items })} {...lineProps} />
              <button type="button" data-save-debt disabled={locked} className="rounded-lg bg-blue-600 px-4 py-2 text-white disabled:bg-gray-400" onClick={() => void saveDebt()}>
                {debt.id ? t('setup.saveEdit') : t('setup.saveDebt')}
              </button>
              <Field label={t('setup.searchSaved')}>
                <input className={inp} value={debtFilter} onChange={(e) => setDebtFilter(e.target.value)} />
              </Field>
              <SavedTable
                rows={visibleDebts}
                cols={[
                  { k: 'customer_name', h: t('setup.client') },
                  { k: 'customer_phone', h: t('setup.phone') },
                  { k: 'original_sum', h: t('setup.originalSum') },
                  { k: 'paid_before', h: t('setup.paidBefore') },
                  { k: 'remainder', h: t('setup.remainder') },
                ]}
                extra={(row) => `${sellerOf(asStr(row.seller_id))} · ${cityOf(asStr(row.city_id))}`}
                onEdit={editDebt}
                onDelete={(id) => void delDraft('debt', id)}
                locked={locked}
                t={t}
              />
            </section>
          ) : null}

          {tab === 'sellers' ? (
            <section className="space-y-3 rounded-lg border p-3" data-setup-panel="sellers">
              <Field label={t('setup.seller')}>
                <select className={inp} value={sellerBal.seller_id} disabled={locked} onChange={(e) => setSellerBal({ ...sellerBal, seller_id: e.target.value })}>
                  <option value="">{t('setup.choose')}</option>
                  {sellers.map((s) => <option key={s.id} value={s.id}>{s.display_name}</option>)}
                </select>
              </Field>
              <Field label={t('setup.payableToSeller')}>
                <input className={inp} inputMode="decimal" value={sellerBal.payable_to_seller} disabled={locked} onChange={(e) => setSellerBal({ ...sellerBal, payable_to_seller: e.target.value })} />
              </Field>
              <Field label={t('setup.sellerOwes')}>
                <input className={inp} inputMode="decimal" value={sellerBal.seller_owes_business} disabled={locked} onChange={(e) => setSellerBal({ ...sellerBal, seller_owes_business: e.target.value })} />
              </Field>
              <Field label={t('setup.obligationDir')}>
                <input className={inp} readOnly value={sellerNet > 0 ? t('setup.dirPayable') : sellerNet < 0 ? t('setup.dirOwes') : t('setup.dirZero')} />
              </Field>
              <Field label={t('setup.netBalance')}>
                <input className={inp} readOnly value={money(sellerNet)} />
              </Field>
              <Field label={t('setup.comment')}>
                <input className={inp} value={sellerBal.comment} disabled={locked} onChange={(e) => setSellerBal({ ...sellerBal, comment: e.target.value })} />
              </Field>
              <button type="button" data-save-seller disabled={locked} className="rounded-lg bg-blue-600 px-4 py-2 text-white disabled:bg-gray-400" onClick={() => void saveSeller()}>
                {t('setup.saveSeller')}
              </button>
              <SavedTable
                rows={sellerDrafts}
                cols={[
                  { k: 'payable_to_seller', h: t('setup.payableToSeller') },
                  { k: 'seller_owes_business', h: t('setup.sellerOwes') },
                ]}
                extra={(row) => `${sellerOf(asStr(row.seller_id))} · ${t('setup.netBalance')} ${money(Number(row.payable_to_seller || 0) - Number(row.seller_owes_business || 0))}`}
                onEdit={editSeller}
                onDelete={(id) => void delDraft('seller', id)}
                locked={locked}
                t={t}
              />
            </section>
          ) : null}

          {tab === 'preorders' ? (
            <section className="space-y-3 rounded-lg border p-3" data-setup-panel="preorders">
              <div className="grid grid-cols-1 gap-3 md:grid-cols-2">
                <Field label={t('setup.seller')}>
                  <select className={inp} value={pre.seller_id} disabled={locked} onChange={(e) => setPre({ ...pre, seller_id: e.target.value })}>
                    <option value="">{t('setup.choose')}</option>
                    {sellers.map((s) => <option key={s.id} value={s.id}>{s.display_name}</option>)}
                  </select>
                </Field>
                <Field label={t('setup.city')}>
                  <select className={inp} value={pre.city_id} disabled={locked} onChange={(e) => setPre({ ...pre, city_id: e.target.value })}>
                    <option value="">{t('setup.choose')}</option>
                    {cities.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                  </select>
                </Field>
                <Field label={t('setup.client')}>
                  <input className={inp} value={pre.customer_name} disabled={locked} onChange={(e) => setPre({ ...pre, customer_name: e.target.value })} />
                </Field>
                <Field label={t('setup.phone')}>
                  <input className={inp} value={pre.customer_phone} disabled={locked} onChange={(e) => setPre({ ...pre, customer_phone: e.target.value })} />
                </Field>
                <Field label={t('setup.originalAt')}>
                  <input type="date" className={inp} value={pre.original_at} disabled={locked} onChange={(e) => setPre({ ...pre, original_at: e.target.value })} />
                </Field>
                <Field label={t('setup.pickupDate')}>
                  <input type="date" className={inp} value={pre.pickup_date} disabled={locked} onChange={(e) => setPre({ ...pre, pickup_date: e.target.value })} />
                </Field>
                <Field label={t('setup.paidBefore')}>
                  <input className={inp} inputMode="decimal" value={pre.paid_before} disabled={locked} onChange={(e) => setPre({ ...pre, paid_before: e.target.value })} />
                </Field>
                <Field label={t('setup.orderTotal')}>
                  <input className={inp} readOnly value={money(preTotal)} data-pre-total />
                </Field>
                <Field label={t('setup.payRemainder')}>
                  <input className={inp} readOnly value={money(preRemain)} />
                </Field>
                <Field label={t('setup.comment')}>
                  <input className={inp} value={pre.comment} disabled={locked} onChange={(e) => setPre({ ...pre, comment: e.target.value })} />
                </Field>
              </div>
              <LinesEditor items={pre.items} showPrice cityId={pre.city_id} onChange={(items) => setPre({ ...pre, items })} {...lineProps} />
              <button type="button" data-save-preorder disabled={locked} className="rounded-lg bg-blue-600 px-4 py-2 text-white disabled:bg-gray-400" onClick={() => void savePre()}>
                {t('setup.savePreorder')}
              </button>
              <SavedTable
                rows={preorders}
                cols={[
                  { k: 'customer_name', h: t('setup.client') },
                  { k: 'original_sum', h: t('setup.orderTotal') },
                  { k: 'paid_before', h: t('setup.paidBefore') },
                  { k: 'remainder', h: t('setup.payRemainder') },
                ]}
                extra={(row) => {
                  const items = Array.isArray(row.items) ? (row.items as Rec[]) : [];
                  return `${sellerOf(asStr(row.seller_id))} · ${items.map((it) => `${nameOf(asStr(it.product_id))}×${asStr(it.qty)}`).join(', ')}`;
                }}
                onEdit={editPre}
                onDelete={(id) => void delDraft('preorder', id)}
                locked={locked}
                t={t}
              />
            </section>
          ) : null}

          {tab === 'transit' ? (
            <section className="space-y-3 rounded-lg border p-3" data-setup-panel="transit">
              <Field label={t('setup.fromCity')}>
                <select className={inp} value={tr.from_city_id} disabled={locked} onChange={(e) => setTr({ ...tr, from_city_id: e.target.value })}>
                  <option value="">{t('setup.choose')}</option>
                  {cities.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              </Field>
              <Field label={t('setup.toCity')}>
                <select className={inp} value={tr.to_city_id} disabled={locked} onChange={(e) => setTr({ ...tr, to_city_id: e.target.value })}>
                  <option value="">{t('setup.choose')}</option>
                  {cities.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              </Field>
              <Field label={t('setup.sentAt')}>
                <input type="date" className={inp} value={tr.sent_at} disabled={locked} onChange={(e) => setTr({ ...tr, sent_at: e.target.value })} />
              </Field>
              <label className="flex items-start gap-2 text-sm">
                <input type="checkbox" className="mt-1" checked={tr.already_off_source} disabled={locked} onChange={(e) => setTr({ ...tr, already_off_source: e.target.checked })} />
                <span>
                  <span className="block font-medium">{t('setup.alreadyOff')}</span>
                  <span className="text-gray-600">{t('setup.alreadyOffHint')}</span>
                </span>
              </label>
              <Field label={t('setup.comment')}>
                <input className={inp} value={tr.comment} disabled={locked} onChange={(e) => setTr({ ...tr, comment: e.target.value })} />
              </Field>
              <LinesEditor items={tr.items} showPrice={false} onChange={(items) => setTr({ ...tr, items })} {...lineProps} />
              <button type="button" data-save-transfer disabled={locked} className="rounded-lg bg-blue-600 px-4 py-2 text-white disabled:bg-gray-400" onClick={() => void saveTransfer()}>
                {t('setup.saveTransfer')}
              </button>
              <SavedTable
                rows={transfers}
                cols={[
                  { k: 'comment', h: t('setup.comment') },
                  { k: 'sent_at', h: t('setup.sentAt') },
                ]}
                extra={(row) => {
                  const items = Array.isArray(row.items) ? (row.items as Rec[]) : [];
                  return `${cityOf(asStr(row.from_city_id))} → ${cityOf(asStr(row.to_city_id))} · ${items.map((it) => `${nameOf(asStr(it.product_id))}×${asStr(it.qty)}`).join(', ')} · ${row.already_off_source === false ? t('setup.willDeduct') : t('setup.alreadyOff')}`;
                }}
                onEdit={editTr}
                onDelete={(id) => void delDraft('transfer', id)}
                locked={locked}
                t={t}
              />
            </section>
          ) : null}

          {tab === 'summary' ? (
            <section className="space-y-3 rounded-lg border p-3" data-setup-panel="summary">
              <h2 className="font-semibold">{t('setup.emptyCats')}</h2>
              <label className="flex items-center gap-2 text-sm">
                <input type="checkbox" checked={ack.no_debts} disabled={locked} onChange={(e) => setAck({ ...ack, no_debts: e.target.checked })} />
                {t('setup.ackNoDebts')}
              </label>
              <label className="flex items-center gap-2 text-sm">
                <input type="checkbox" checked={ack.no_preorders} disabled={locked} onChange={(e) => setAck({ ...ack, no_preorders: e.target.checked })} />
                {t('setup.ackNoPreorders')}
              </label>
              <label className="flex items-center gap-2 text-sm">
                <input type="checkbox" checked={ack.no_transfers} disabled={locked} onChange={(e) => setAck({ ...ack, no_transfers: e.target.checked })} />
                {t('setup.ackNoTransfers')}
              </label>
              <button type="button" disabled={locked} className="rounded-lg bg-gray-700 px-4 py-2 text-white disabled:bg-gray-400" onClick={() => void saveAck()}>
                {t('setup.saveAck')}
              </button>
              <button type="button" data-setup-preview className="rounded-lg bg-gray-800 px-4 py-2 text-white" onClick={() => void loadPreview()}>
                {t('setup.showPreview')}
              </button>
              {preview ? (
                <dl className="grid grid-cols-1 gap-2 text-sm md:grid-cols-2" data-setup-preview-dl>
                  <PreviewRow k={t('setup.physicalQty')} v={asStr(preview.physical_qty)} />
                  <PreviewRow k={t('setup.stockValue')} v={asStr(preview.stock_value)} />
                  <PreviewRow k={t('setup.reservedQty')} v={asStr(preview.reserved_qty)} />
                  <PreviewRow k={t('setup.customerDebt')} v={asStr(preview.customer_debt)} />
                  <PreviewRow k={t('setup.sellerPayable')} v={asStr(preview.seller_payable)} />
                  <PreviewRow k={t('setup.preorderCount')} v={`${asStr(preview.preorders)} / ${asStr(preview.preorder_sum)}`} />
                  <PreviewRow k={t('setup.inTransit')} v={`${asStr(preview.transfers)} / ${asStr(preview.in_transit_qty)}`} />
                  {preview.cutover_passed_setup_incomplete === true ? (
                    <p className="md:col-span-2 text-amber-800">{t('setup.cutoverPassedIncomplete')}</p>
                  ) : null}
                  {previewErrors.length ? (
                    <ul className="md:col-span-2 list-disc pl-5 text-red-700">
                      {previewErrors.map((e) => (
                        <li key={e}>{t(`setup.err.${e}` as 'setup.err.not_in_setup') || e}</li>
                      ))}
                    </ul>
                  ) : null}
                </dl>
              ) : null}
              <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
                <button
                  type="button"
                  data-setup-activate
                  disabled={!canActivate}
                  title={activateReason}
                  className="rounded-lg bg-green-700 px-4 py-2 text-white disabled:cursor-not-allowed disabled:bg-gray-400"
                  onClick={() => void activate()}
                >
                  {t('setup.activate')}
                </button>
                {activateReason ? <p className="text-xs text-gray-600">{activateReason}</p> : null}
              </div>
            </section>
          ) : null}
        </div>
      </div>
    </Protected>
  );
}

function PreviewRow({ k, v }: { k: string; v: string }) {
  return (
    <div className="rounded bg-slate-50 px-3 py-2">
      <dt className="text-xs text-slate-600">{k}</dt>
      <dd className="font-medium text-slate-900">{v}</dd>
    </div>
  );
}

function SavedTable({
  rows,
  cols,
  extra,
  onEdit,
  onDelete,
  locked,
  t,
}: {
  rows: Rec[];
  cols: Array<{ k: string; h: string }>;
  extra: (row: Rec) => string;
  onEdit: (row: Rec) => void;
  onDelete: (id: string) => void;
  locked: boolean;
  t: (key: string) => string;
}) {
  if (rows.length === 0) {
    return <p className="text-sm text-gray-500">{t('setup.noSaved')}</p>;
  }
  return (
    <TableScroll minWidth="40rem">
      <table className="text-sm" data-saved-table>
        <thead className="bg-gray-100">
          <tr>
            <th className="p-2 text-left">{t('setup.savedRecord')}</th>
            {cols.map((c) => (
              <th key={c.k} className="p-2 text-left">{c.h}</th>
            ))}
            <th className="p-2 text-left">{t('setup.actions')}</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((row) => (
            <tr key={asStr(row.id)} className="border-t align-top">
              <td className="p-2 text-xs">{extra(row)}</td>
              {cols.map((c) => (
                <td key={c.k} className="p-2">{asStr(row[c.k])}</td>
              ))}
              <td className="p-2">
                <button type="button" className="mr-2 text-blue-700 underline" disabled={locked} onClick={() => onEdit(row)}>
                  {t('setup.edit')}
                </button>
                <button type="button" className="text-red-700 underline" disabled={locked} onClick={() => onDelete(asStr(row.id))}>
                  {t('setup.delete')}
                </button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </TableScroll>
  );
}
