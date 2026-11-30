'use client';

import { useCallback, useEffect, useState } from 'react';
import Protected from '@/components/Protected';
import NavAdmin from '@/components/NavAdmin';
import TableScroll from '@/components/TableScroll';
import { supabase } from '@/lib/supabaseClient';
import { useTranslation } from '@/lib/i18n';
import { PRODUCT_CATALOG_SELECT, type Product, type Profile, type City } from '@/lib/types';
import {
  downloadBuffer,
  errorReportWorkbook,
  parseHistoricalWorkbook,
  type Catalog,
  type HistPreview,
} from '@/lib/historicalImportXlsx';

export default function AdminHistoricalImportPage() {
  const { t } = useTranslation();
  const [catalog, setCatalog] = useState<Catalog | null>(null);
  const [fileName, setFileName] = useState('');
  const [preview, setPreview] = useState<HistPreview | null>(null);
  const [costOk, setCostOk] = useState<boolean | null>(null);
  const [costErr, setCostErr] = useState('');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');

  const loadCatalog = useCallback(async () => {
    const [p, c, s] = await Promise.all([
      supabase.from('products').select(PRODUCT_CATALOG_SELECT).eq('is_active', true),
      supabase.from('cities').select('id, name'),
      supabase.from('profiles').select('id, display_name, city_id, role, is_active').eq('role', 'seller').eq('is_active', true),
    ]);
    setCatalog({
      products: ((p.data || []) as Product[]).map((x) => ({ id: x.id, name: x.name })),
      cities: ((c.data || []) as City[]).map((x) => ({ id: x.id, name: x.name })),
      sellers: ((s.data || []) as Profile[]).map((x) => ({
        id: x.id,
        name: x.display_name || x.id,
        city_id: x.city_id,
      })),
    });
  }, []);

  useEffect(() => {
    void loadCatalog();
  }, [loadCatalog]);

  async function onFile(file: File) {
    if (!catalog) return;
    setBusy(true);
    setMessage('');
    setCostOk(null);
    setCostErr('');
    setFileName(file.name);
    try {
      const buf = await file.arrayBuffer();
      const parsed = parseHistoricalWorkbook(buf, catalog);
      setPreview(parsed);
      if (parsed.ops.length) {
        const { data, error } = await supabase.rpc('admin_historical_cost_preview', { p_ops: parsed.ops });
        if (error) {
          setCostOk(false);
          setCostErr(error.message);
        } else {
          const ok = Boolean((data as { ok?: boolean } | null)?.ok);
          setCostOk(ok);
          const ending = ((data as { ending?: Array<{ product_id: string; unit_cost: number | null }> } | null)?.ending) || [];
          const unit = new Map(ending.map((e) => [e.product_id, e.unit_cost]));
          parsed.recon.forEach((r) => {
            r.unit_cost = unit.get(r.product_id) ?? null;
            if (r.delta != null && r.unit_cost != null) r.delta_value = Number((r.delta * r.unit_cost).toFixed(2));
          });
          setPreview({ ...parsed });
        }
      }
      setMessage(
        parsed.errors.length ? t('histImport.fail') : t('histImport.ok')
      );
    } catch (e) {
      setPreview(null);
      setMessage(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Protected role="admin">
      <main className="mx-auto max-w-6xl space-y-4 p-4">
        <NavAdmin />
        <h1 className="text-xl font-semibold">{t('histImport.title')}</h1>
        <p className="text-sm text-zinc-600">{t('histImport.hint')}</p>
        <p className="text-sm">
          {t('histImport.period')}: 2026-10-15 → 2026-11-14 (Asia/Almaty)
        </p>
        <label className="block text-sm">
          {t('histImport.xlsx')}
          <input
            type="file"
            accept=".xlsx"
            className="mt-1 block"
            disabled={busy || !catalog}
            onChange={(e) => {
              const f = e.target.files?.[0];
              if (f) void onFile(f);
            }}
          />
        </label>
        {fileName ? <p className="text-sm">{fileName}</p> : null}
        {preview ? (
          <div className="grid grid-cols-2 gap-2 text-sm sm:grid-cols-4">
            {Object.entries(preview.counts).map(([k, v]) => (
              <div key={k} className="rounded border p-2">
                {k}: {v}
              </div>
            ))}
          </div>
        ) : null}
        {preview?.qa.blocked ? (
          <p className="text-sm text-red-700">
            {t('histImport.blocked')}: {preview.qa.reasons.join('; ')}
          </p>
        ) : null}
        {preview?.missingTariffs.length ? (
          <p className="text-sm text-red-700">
            {t('histImport.missingTariffs')}: {preview.missingTariffs.length}
          </p>
        ) : null}
        {preview?.qa.negativeStock.length ? (
          <p className="text-sm text-red-700">
            {t('histImport.negative')}: {preview.qa.negativeStock.length}
          </p>
        ) : null}
        <div className="flex flex-wrap gap-2">
          <button type="button" className="rounded border px-3 py-1.5 text-sm" disabled>
            {t('histImport.apply')}
          </button>
          <button
            type="button"
            className="rounded border px-3 py-1.5 text-sm disabled:opacity-50"
            disabled={!preview}
            onClick={() => preview && downloadBuffer(errorReportWorkbook(preview), 'historical-import-errors.xlsx')}
          >
            {t('histImport.errorReport')}
          </button>
        </div>
        {message ? <p className="text-sm">{message}</p> : null}
        {costOk === false ? <p className="text-sm text-red-700">{costErr || t('histImport.fail')}</p> : null}
        {preview?.mappingGaps.length ? (
          <section>
            <h2 className="font-medium">{t('histImport.mapping')}</h2>
            <ul className="list-disc pl-5 text-sm">
              {preview.mappingGaps.map((g) => (
                <li key={g.kind + g.value}>
                  {g.kind}: {g.value} ({g.rows.length})
                </li>
              ))}
            </ul>
          </section>
        ) : null}
        {preview?.duplicates.length ? (
          <p className="text-sm text-red-700">
            {t('histImport.duplicates')}: {preview.duplicates.join(', ')}
          </p>
        ) : null}
        {preview && preview.errors.length > 0 ? (
          <TableScroll className="max-h-64">
            <table className="w-full text-left text-sm">
              <thead>
                <tr>
                  <th>{t('histImport.sheet')}</th>
                  <th>{t('histImport.row')}</th>
                  <th>{t('histImport.err')}</th>
                </tr>
              </thead>
              <tbody>
                {preview.errors.map((e, i) => (
                  <tr key={i}>
                    <td>{e.sheet}</td>
                    <td>{e.row}</td>
                    <td>{e.message}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableScroll>
        ) : null}
        {preview && preview.recon.length > 0 ? (
          <section>
            <h2 className="font-medium">{t('histImport.recon')}</h2>
            <TableScroll>
              <table className="w-full text-left text-sm">
                <thead>
                  <tr>
                    <th>{t('histImport.city')}</th>
                    <th>{t('histImport.product')}</th>
                    <th>{t('histImport.calc')}</th>
                    <th>{t('histImport.actual')}</th>
                    <th>{t('histImport.delta')}</th>
                    <th>{t('histImport.deltaValue')}</th>
                    <th>{t('histImport.status')}</th>
                  </tr>
                </thead>
                <tbody>
                  {preview.recon.map((r) => (
                    <tr key={r.city_id + r.product_id}>
                      <td>{r.city_name}</td>
                      <td>{r.product_name}</td>
                      <td>{r.calculated ?? t('histImport.insufficient')}</td>
                      <td>{r.actual ?? t('histImport.insufficient')}</td>
                      <td>{r.delta ?? t('histImport.insufficient')}</td>
                      <td>{r.delta_value ?? t('histImport.insufficient')}</td>
                      <td>{r.status === 'insufficient' ? t('histImport.insufficient') : r.status}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </TableScroll>
          </section>
        ) : null}
      </main>
    </Protected>
  );
}
