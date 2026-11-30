'use client';

import { useEffect, useMemo, useRef, useState } from 'react';
import AdminKazakhstanMap from '@/components/AdminKazakhstanMap';
import NavAdmin from '@/components/NavAdmin';
import Protected from '@/components/Protected';
import { formatForecastQty } from '@/lib/adminForecast';
import {
  buildAdminMap,
  EMPTY_MAP_SELECTION,
  type MapGeoMarker,
  type MapSelection,
  type MapSeller,
} from '@/lib/adminMap';
import {
  buildAdminMapClosedTransfers,
  buildAdminMapTransfers,
  mapTransfersForDisplay,
  mapTransferStatusKey,
  type MapTransferDocument,
  type MapTransferGroup,
  type MapTransferInput,
} from '@/lib/adminMapTransfers';
import { useAuth } from '@/lib/auth';
import { formatInstantDmy } from '@/lib/datetime';
import { runExclusive } from '@/lib/exclusiveAsync';
import { isSilentPageReload, markPageQueryPainted } from '@/lib/pageViewport';
import { fetchClosedMapTransfers, fetchInTransitMapTransfers } from '@/lib/fetchAdminMapTransfers';
import { useTranslation } from '@/lib/i18n';
import { supabase } from '@/lib/supabaseClient';

function SellerPanel({
  seller,
  t,
  onClose,
  locationUnset,
}: {
  seller: MapSeller;
  t: (key: string) => string;
  onClose: () => void;
  locationUnset?: boolean;
}) {
  return (
    <div className="flex h-full min-h-0 flex-col">
      <div className="flex items-start justify-between gap-3 border-b border-slate-100 px-4 py-3">
        <div>
          <h2 className="text-base font-semibold text-slate-900">{seller.name}</h2>
          <p className="mt-1 text-sm text-slate-500">{seller.address || t('map.noAddress')}</p>
          <p className={`mt-2 text-xs font-medium ${seller.isActive ? 'text-emerald-700' : 'text-slate-500'}`}>
            {seller.isActive ? t('map.active') : t('map.inactive')}
          </p>
        </div>
        <button
          type="button"
          className="min-h-11 min-w-11 rounded-lg px-2 py-1 text-sm text-slate-500 hover:bg-slate-100"
          onClick={onClose}
        >
          {t('map.close')}
        </button>
      </div>
      <div className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-4 py-3">
        {locationUnset ? <p className="mb-2 text-xs font-medium text-amber-800">{t('map.locationUnset')}</p> : null}
        {seller.approxLocation ? <p className="mb-2 text-xs font-medium text-sky-800">{t('map.approxCity')}</p> : null}
        <a href="/admin/locations" className="mb-3 inline-block text-sm font-medium text-sky-800 hover:underline">
          {t('map.openLocations')}
        </a>
        <p className="mb-2 text-xs font-semibold uppercase tracking-wide text-slate-500">{t('map.stock')}</p>
        {seller.stocks.length === 0 ? (
          <p className="text-sm text-slate-500">{t('map.emptyStock')}</p>
        ) : (
          <table className="w-full text-sm">
            <tbody>
              {seller.stocks.map((row) => (
                <tr key={row.productId} className="border-b border-slate-100">
                  <td className="py-2 pr-3 text-slate-800">{row.name}</td>
                  <td
                    className={`py-2 text-right tabular-nums ${row.qtyOnHand < 0 ? 'font-medium text-rose-700' : 'text-slate-900'}`}
                  >
                    {formatForecastQty(row.qtyOnHand, row.unit)}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}

function TransferDocCard({
  doc,
  t,
  selected,
  onSelect,
}: {
  doc: MapTransferDocument;
  t: (key: string) => string;
  selected?: boolean;
  onSelect?: () => void;
}) {
  return (
    <article
      className={`rounded-xl border p-3 ${selected ? 'border-teal-600 bg-teal-50' : 'border-slate-200 bg-slate-50'}`}
    >
      <div className="flex items-start justify-between gap-2">
        <button type="button" className="text-left font-semibold text-slate-900" onClick={onSelect}>
          {doc.transferNumber}
        </button>
        <p className="text-xs font-medium text-sky-800">{t(mapTransferStatusKey(doc))}</p>
      </div>
      <p className="mt-2 text-sm text-slate-700">
        {doc.fromWarehouseName} → {doc.toWarehouseName}
      </p>
      <p className="mt-1 text-xs text-slate-500">
        {t('map.sentAt')}: {formatInstantDmy(doc.createdAt)}
      </p>
      {doc.receivedAt ? (
        <p className="mt-1 text-xs text-slate-500">
          {t('map.receivedAt')}: {formatInstantDmy(doc.receivedAt)}
        </p>
      ) : null}
      <a
        href={`/admin/locations?transfer=${encodeURIComponent(doc.transferNumber)}`}
        className="mt-2 inline-block text-xs font-medium text-sky-800 hover:underline"
      >
        {t('map.openTransfer')}
      </a>
      <div className="mt-3 overflow-x-auto">
        <table className="w-full min-w-[18rem] text-xs">
          <thead>
            <tr className="text-left text-slate-500">
              <th className="pb-1 pr-2 font-medium">{t('map.product')}</th>
              <th className="pb-1 pr-2 text-right font-medium">{t('map.qtySent')}</th>
              <th className="pb-1 pr-2 text-right font-medium">{t('map.qtyReceived')}</th>
              <th className="pb-1 pr-2 text-right font-medium">{t('map.qtyLost')}</th>
              <th className="pb-1 pr-2 text-right font-medium">{t('map.qtyReturned')}</th>
              <th className="pb-1 text-right font-medium">{t('map.qtyRemaining')}</th>
            </tr>
          </thead>
          <tbody>
            {doc.items.map((item, idx) => (
              <tr key={`${doc.id}:${item.productId}:${idx}`} className="border-t border-slate-200">
                <td className="py-1.5 pr-2 text-slate-800">{item.name}</td>
                <td className="py-1.5 pr-2 text-right tabular-nums">{formatForecastQty(item.sent, item.unit)}</td>
                <td className="py-1.5 pr-2 text-right tabular-nums">{formatForecastQty(item.received, item.unit)}</td>
                <td className="py-1.5 pr-2 text-right tabular-nums">{formatForecastQty(item.lost, item.unit)}</td>
                <td className="py-1.5 pr-2 text-right tabular-nums">{formatForecastQty(item.returned, item.unit)}</td>
                <td className="py-1.5 text-right tabular-nums font-medium text-slate-900">
                  {formatForecastQty(item.remaining, item.unit)}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </article>
  );
}

function CityPanel({
  marker,
  inbound,
  outbound,
  t,
  lang,
  onClose,
  onPickWarehouse,
  onPickTransfer,
}: {
  marker: MapGeoMarker;
  inbound: MapTransferDocument[];
  outbound: MapTransferDocument[];
  t: (key: string) => string;
  lang: 'ru' | 'kz';
  onClose: () => void;
  onPickWarehouse: (cityId: string) => void;
  onPickTransfer: (transferId: string) => void;
}) {
  const stockLines = marker.sellers.reduce((n, s) => n + s.stocks.filter((row) => row.qtyOnHand !== 0).length, 0);
  return (
    <div className="flex h-full min-h-0 flex-col">
      <div className="flex items-start justify-between gap-3 border-b border-slate-100 px-4 py-3">
        <div>
          <p className="text-xs font-medium uppercase tracking-wide text-slate-500">{t('map.cityOverview')}</p>
          <h2 className="text-base font-semibold text-slate-900">{lang === 'kz' ? marker.nameKz : marker.nameRu}</h2>
          <p className="mt-1 text-sm text-slate-500">
            {t('map.warehouses')}: {marker.sellers.length} · {t('map.stockLines')}: {stockLines}
          </p>
        </div>
        <button
          type="button"
          className="min-h-11 min-w-11 rounded-lg px-2 py-1 text-sm text-slate-500 hover:bg-slate-100"
          onClick={onClose}
        >
          {t('map.close')}
        </button>
      </div>
      <div className="min-h-0 flex-1 space-y-4 overflow-y-auto overscroll-contain px-4 py-3">
        <a href="/admin/locations" className="inline-block text-sm font-medium text-sky-800 hover:underline">
          {t('map.openLocations')}
        </a>
        <ul className="space-y-2">
          {marker.sellers.map((seller) => (
            <li key={seller.cityId}>
              <button
                type="button"
                className="w-full rounded-xl border border-slate-200 bg-slate-50 px-3 py-2 text-left text-sm"
                onClick={() => onPickWarehouse(seller.cityId)}
              >
                <span className="font-medium text-slate-900">{seller.name}</span>
                <span className="mt-0.5 block text-xs text-slate-500">
                  {seller.address || t('map.noAddress')} · {seller.stocks.length}
                </span>
              </button>
            </li>
          ))}
        </ul>
        <div>
          <p className="text-xs font-semibold uppercase tracking-wide text-slate-500">
            {t('map.outbound')}: {outbound.length}
          </p>
          <ul className="mt-1 space-y-1 text-sm">
            {outbound.map((doc) => (
              <li key={doc.id}>
                <button type="button" className="text-sky-800 hover:underline" onClick={() => onPickTransfer(doc.id)}>
                  {doc.transferNumber}
                </button>
              </li>
            ))}
          </ul>
        </div>
        <div>
          <p className="text-xs font-semibold uppercase tracking-wide text-slate-500">
            {t('map.inbound')}: {inbound.length}
          </p>
          <ul className="mt-1 space-y-1 text-sm">
            {inbound.map((doc) => (
              <li key={doc.id}>
                <button type="button" className="text-sky-800 hover:underline" onClick={() => onPickTransfer(doc.id)}>
                  {doc.transferNumber}
                </button>
              </li>
            ))}
          </ul>
        </div>
      </div>
    </div>
  );
}

function TransferPanel({
  group,
  lang,
  t,
  onClose,
  selectedTransferId,
  onSelectDoc,
}: {
  group: MapTransferGroup;
  lang: 'ru' | 'kz';
  t: (key: string) => string;
  onClose: () => void;
  selectedTransferId: string | null;
  onSelectDoc: (id: string) => void;
}) {
  const fromName = lang === 'kz' ? group.from.nameKz : group.from.nameRu;
  const toName = lang === 'kz' ? group.to.nameKz : group.to.nameRu;
  const title =
    group.kind === 'unknown'
      ? t('map.unknownTransfers')
      : group.kind === 'local'
        ? `${t('map.localTransfers')}: ${fromName || ''}`
        : `${fromName || ''} → ${toName || ''}`;
  return (
    <div className="flex h-full min-h-0 flex-col">
      <div className="flex items-start justify-between gap-3 border-b border-slate-100 px-4 py-3">
        <div>
          <h2 className="text-base font-semibold text-slate-900">{title}</h2>
          <p className="mt-1 text-sm text-slate-500">
            {t('map.transferDocs')}: {group.documentCount}
          </p>
        </div>
        <button
          type="button"
          className="min-h-11 min-w-11 rounded-lg px-2 py-1 text-sm text-slate-500 hover:bg-slate-100"
          onClick={onClose}
        >
          {t('map.close')}
        </button>
      </div>
      <div className="min-h-0 flex-1 space-y-3 overflow-y-auto overscroll-contain px-4 py-3">
        {group.kind === 'route' ? <p className="text-xs text-slate-500">{t('map.schematicRoute')}</p> : null}
        {group.documents.map((doc) => (
          <TransferDocCard
            key={doc.id}
            doc={doc}
            t={t}
            selected={selectedTransferId === doc.id}
            onSelect={() => onSelectDoc(doc.id)}
          />
        ))}
      </div>
    </div>
  );
}

export default function AdminMapPage() {
  const { t, lang } = useTranslation();
  const { profile, authReady } = useAuth();
  const isAdmin = profile?.role === 'admin' && profile.is_active !== false;
  const [cities, setCities] = useState<Array<{ id: string; name: string; address?: string | null; is_active?: boolean | null }>>(
    []
  );
  const [inventory, setInventory] = useState<Array<{ city_id: string; product_id: string; qty_on_hand: number | string | null }>>(
    []
  );
  const [products, setProducts] = useState<Array<{ id: string; name: string; unit: string; is_active?: boolean | null }>>([]);
  const [transfers, setTransfers] = useState<MapTransferInput[]>([]);
  const [transfersTruncated, setTransfersTruncated] = useState(false);
  const [transfersError, setTransfersError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [refreshKey, setRefreshKey] = useState(0);
  const paintedScopeRef = useRef<string | null>(null);
  const [selection, setSelection] = useState<MapSelection>(EMPTY_MAP_SELECTION);
  const [showWarehouses, setShowWarehouses] = useState(true);
  const [showTransfers, setShowTransfers] = useState(true);
  const [overlayMode, setOverlayMode] = useState<'active' | 'completed'>('active');
  const [cityFilter, setCityFilter] = useState('warehouses');
  const [closedTransfers, setClosedTransfers] = useState<MapTransferInput[]>([]);
  const [closedTruncated, setClosedTruncated] = useState(false);
  const [closedError, setClosedError] = useState<string | null>(null);

  useEffect(() => {
    const onVis = () => {
      if (document.visibilityState === 'visible') setRefreshKey((k) => k + 1);
    };
    document.addEventListener('visibilitychange', onVis);
    return () => document.removeEventListener('visibilitychange', onVis);
  }, []);

  useEffect(() => {
    if (!authReady || !isAdmin) return;
    let cancelled = false;
    if (!isSilentPageReload('admin-map', paintedScopeRef)) {
      setLoading((was) => (cities.length === 0 ? true : was));
    }
    setError(null);
    setTransfersError(null);
    (async () => {
      try {
        const [cityRes, invRes, prodRes, trRes, closedRes] = await Promise.all([
          runExclusive('admin-map-cities', async () =>
            supabase.from('cities').select('id, name, address, is_active').order('name')
          ),
          runExclusive('admin-map-inventory', async () => supabase.from('inventory').select('city_id, product_id, qty_on_hand')),
          runExclusive('admin-map-products', async () => supabase.from('products').select('id, name, unit, is_active')),
          runExclusive('admin-map-transfers', fetchInTransitMapTransfers),
          runExclusive('admin-map-closed-transfers', fetchClosedMapTransfers),
        ]);
        if (cancelled) return;
        if (cityRes.error) {
          setError(cityRes.error.message);
          setLoading(false);
          return;
        }
        if (invRes.error) {
          setError(invRes.error.message);
          setLoading(false);
          return;
        }
        if (prodRes.error) {
          setError(prodRes.error.message);
          setLoading(false);
          return;
        }
        setCities(cityRes.data || []);
        setInventory(invRes.data || []);
        setProducts(prodRes.data || []);
        if (trRes.error) {
          setTransfers([]);
          setTransfersTruncated(false);
          setTransfersError(trRes.error);
        } else {
          setTransfers(trRes.rows);
          setTransfersTruncated(trRes.truncated);
          setTransfersError(null);
        }
        if (closedRes.error) {
          setClosedTransfers([]);
          setClosedTruncated(false);
          setClosedError(closedRes.error);
        } else {
          setClosedTransfers(closedRes.rows);
          setClosedTruncated(closedRes.truncated);
          setClosedError(null);
        }
        setLoading(false);
        markPageQueryPainted('admin-map', paintedScopeRef);
      } catch (err) {
        if (cancelled) return;
        setError(err instanceof Error ? err.message : 'network');
        setLoading(false);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [refreshKey, authReady, isAdmin]);

  useEffect(() => {
    if (!authReady || !isAdmin) return;
    const bump = () => setRefreshKey((k) => k + 1);
    const channel = supabase
      .channel('admin-map-live')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'cities' }, bump)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'inventory' }, bump)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'stock_transfers' }, bump)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'profiles' }, bump)
      .subscribe();
    const poll = window.setInterval(bump, 12000);
    return () => {
      window.clearInterval(poll);
      void supabase.removeChannel(channel);
    };
  }, [authReady, isAdmin]);

  const report = useMemo(() => buildAdminMap({ cities, inventory, products }), [cities, inventory, products]);
  const warehouses = useMemo(() => cities.map((c) => ({ id: c.id, name: c.name })), [cities]);
  const activeReport = useMemo(
    () =>
      mapTransfersForDisplay(buildAdminMapTransfers({ transfers, warehouses, products }), {
        error: transfersError,
        truncated: transfersTruncated,
      }),
    [transfers, warehouses, products, transfersError, transfersTruncated]
  );
  const closedReport = useMemo(
    () =>
      mapTransfersForDisplay(buildAdminMapClosedTransfers({ transfers: closedTransfers, warehouses, products }), {
        error: closedError,
        truncated: closedTruncated,
      }),
    [closedTransfers, warehouses, products, closedError, closedTruncated]
  );
  const transferReport = overlayMode === 'completed' ? closedReport : activeReport;
  const selected = useMemo(() => {
    if (!selection.selectedCityId) return null;
    for (const marker of report.markers) {
      const hit = marker.sellers.find((s) => s.cityId === selection.selectedCityId);
      if (hit) return hit;
    }
    return report.unknown.find((s) => s.cityId === selection.selectedCityId) || null;
  }, [report, selection.selectedCityId]);
  const selectedGeo = useMemo(() => {
    if (!selection.expandedGeoId || selection.selectedCityId || selection.selectedTransferGroupId) return null;
    return report.markers.find((m) => m.geoId === selection.expandedGeoId) || null;
  }, [report, selection.expandedGeoId, selection.selectedCityId, selection.selectedTransferGroupId]);
  const selectedTransfer = useMemo(() => {
    if (!selection.selectedTransferGroupId) return null;
    return transferReport.groups.find((g) => g.id === selection.selectedTransferGroupId) || null;
  }, [transferReport, selection.selectedTransferGroupId]);
  const cityFlows = useMemo(() => {
    if (!selectedGeo) return { inbound: [] as MapTransferDocument[], outbound: [] as MapTransferDocument[] };
    const ids = new Set(selectedGeo.sellers.map((s) => s.cityId));
    const docs = transferReport.groups.flatMap((g) => g.documents);
    return {
      inbound: docs.filter((d) => ids.has(d.toCityId)),
      outbound: docs.filter((d) => ids.has(d.fromCityId)),
    };
  }, [selectedGeo, transferReport]);

  function closePanel() {
    setSelection(EMPTY_MAP_SELECTION);
  }

  function selectTransfer(groupId: string) {
    setSelection({
      ...EMPTY_MAP_SELECTION,
      selectedTransferGroupId: groupId,
      selectedTransferId: null,
    });
  }

  function pickTransferDoc(transferId: string) {
    const group = transferReport.groups.find((g) => g.documents.some((d) => d.id === transferId));
    if (!group) return;
    setSelection({
      ...EMPTY_MAP_SELECTION,
      selectedTransferGroupId: group.id,
      selectedTransferId: transferId,
    });
  }

  const unknownSelected = Boolean(selected && report.unknown.some((s) => s.cityId === selected.cityId));
  const panel = selectedTransfer ? (
    <TransferPanel
      group={selectedTransfer}
      lang={lang}
      t={t}
      onClose={closePanel}
      selectedTransferId={selection.selectedTransferId}
      onSelectDoc={(id) => setSelection((s) => ({ ...s, selectedTransferId: id }))}
    />
  ) : selected ? (
    <SellerPanel seller={selected} t={t} onClose={closePanel} locationUnset={unknownSelected} />
  ) : selectedGeo ? (
    <CityPanel
      marker={selectedGeo}
      inbound={cityFlows.inbound}
      outbound={cityFlows.outbound}
      t={t}
      lang={lang}
      onClose={closePanel}
      onPickWarehouse={(cityId) =>
        setSelection({
          expandedGeoId: selectedGeo.geoId,
          selectedCityId: cityId,
          selectedTransferGroupId: null,
          selectedTransferId: null,
        })
      }
      onPickTransfer={pickTransferDoc}
    />
  ) : (
    <div className="p-4 text-sm text-slate-500">{t('map.panelHint')}</div>
  );

  return (
    <Protected role="admin">
      <div className="min-h-screen bg-slate-50">
        <NavAdmin />
        <main className="mx-auto flex max-w-7xl flex-col gap-3 p-4 pb-8 lg:pb-6">
          <div>
            <h1 className="text-2xl font-semibold tracking-tight text-slate-900">{t('map.title')}</h1>
            <p className="mt-1 text-sm text-slate-500">{t('map.subtitle')}</p>
          </div>

          {error ? (
            <div className="rounded-2xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">{t('map.loadError')}</div>
          ) : loading ? (
            <div className="h-[62vh] animate-pulse rounded-2xl border border-slate-200 bg-white" />
          ) : (
            <div className="flex flex-col gap-3 lg:flex-row">
              <div className="min-h-[28rem] flex-1 lg:h-[calc(100vh-9.5rem)]">
                <AdminKazakhstanMap
                  markers={report.markers}
                  selection={selection}
                  onSelection={setSelection}
                  onSelectTransfer={selectTransfer}
                  routes={transferReport.routes}
                  localGroups={transferReport.local}
                  showWarehouses={showWarehouses}
                  showTransfers={showTransfers}
                  onToggleWarehouses={setShowWarehouses}
                  onToggleTransfers={setShowTransfers}
                  overlayMode={overlayMode}
                  onOverlayMode={setOverlayMode}
                  cityFilter={cityFilter}
                  onCityFilter={setCityFilter}
                  lang={lang}
                  t={t}
                />
              </div>
              <aside className="hidden w-full max-w-sm shrink-0 overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-sm lg:flex lg:h-[calc(100vh-9.5rem)] lg:flex-col">
                {panel}
              </aside>
            </div>
          )}

          {!loading && !error && transfersError ? (
            <div className="rounded-2xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">
              {t('map.transfersLoadError')}
            </div>
          ) : null}
          {!loading && !error && overlayMode === 'active' && transfersTruncated ? (
            <div className="rounded-2xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-900">
              {t('map.transfersIncomplete')}
            </div>
          ) : null}
          {!loading && !error && overlayMode === 'completed' && closedError ? (
            <div className="rounded-2xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800">
              {t('map.transfersLoadError')}
            </div>
          ) : null}

          {!loading && !error && report.unknown.length > 0 ? (
            <section className="rounded-2xl border border-amber-200 bg-amber-50 p-4">
              <h2 className="text-sm font-semibold text-amber-950">{t('map.unknown')}</h2>
              <p className="mt-1 text-xs text-amber-800">{t('map.unknownHint')}</p>
              <ul className="mt-3 flex flex-wrap gap-2">
                {report.unknown.map((seller) => (
                  <li key={seller.cityId}>
                    <button
                      type="button"
                      className="rounded-full border border-amber-300 bg-white px-3 py-1.5 text-sm text-slate-800"
                      onClick={() =>
                        setSelection({
                          ...EMPTY_MAP_SELECTION,
                          selectedCityId: seller.cityId,
                        })
                      }
                    >
                      {seller.name}
                    </button>
                  </li>
                ))}
              </ul>
            </section>
          ) : null}

          {!loading && !error && transferReport.unknown[0] ? (
            <section className="rounded-2xl border border-slate-200 bg-white p-4">
              <h2 className="text-sm font-semibold text-slate-900">{t('map.unknownTransfers')}</h2>
              <p className="mt-1 text-xs text-slate-500">{t('map.unknownTransfersHint')}</p>
              <button
                type="button"
                className="mt-3 rounded-full border border-slate-300 bg-slate-50 px-3 py-1.5 text-sm text-slate-800"
                onClick={() => selectTransfer('unknown')}
              >
                {t('map.transferDocs')}: {transferReport.unknown[0].documentCount}
              </button>
              <p className="mt-2 text-xs text-slate-600">
                {transferReport.unknown[0].documents.map((d) => d.transferNumber).join(', ')}
              </p>
            </section>
          ) : null}
        </main>

        {selectedTransfer || selected || selectedGeo ? (
          <div className="fixed inset-x-0 bottom-0 z-20 flex h-[min(50vh,24rem)] flex-col overflow-hidden rounded-t-2xl border border-slate-200 bg-white pb-[env(safe-area-inset-bottom)] shadow-2xl lg:hidden">
            {panel}
          </div>
        ) : null}
      </div>
    </Protected>
  );
}
