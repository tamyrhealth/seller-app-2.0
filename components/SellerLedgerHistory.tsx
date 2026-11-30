'use client';

import { useState } from 'react';
import TableScroll from '@/components/TableScroll';
import { useTranslation } from '@/lib/i18n';
import { formatInstantAlmaty } from '@/lib/datetime';
import {
  asSellerLedgerEntry,
  formatTariffAmount,
  ledgerBasisLabel,
  type SellerLedgerEntry,
} from '@/lib/sellerCommission';

function money(value: number) {
  return formatTariffAmount(value, '0 ₸');
}

function typeKey(entryType: string) {
  return `sellerBalances.type.${entryType}` as 'sellerBalances.type.accrual';
}

export default function SellerLedgerHistory({
  rows,
  sellerName,
}: {
  rows: SellerLedgerEntry[];
  sellerName?: string | null;
}) {
  const { t } = useTranslation();
  const [openId, setOpenId] = useState<string | null>(null);
  const items = rows.map((row) => asSellerLedgerEntry(row) ?? row);
  const selected = items.find((row) => row.id === openId) ?? null;

  function statusLabel(row: SellerLedgerEntry) {
    if (row.missing_rate) return t('sellerBalances.missingRate');
    if (row.entry_type === 'goods_reversal') return t('sellerBalances.statusReturned');
    return t('sellerBalances.statusPosted');
  }

  function basis(row: SellerLedgerEntry) {
    const parts = [
      row.order_number ? `${t('sellerBalances.colOrder')} ${row.order_number}` : null,
      row.product_name,
      row.qty != null && row.qty !== 0 ? `${row.qty}` : null,
      row.goods_issue_number ? `${t('sellerBalances.colIssue')} ${row.goods_issue_number}` : null,
    ].filter(Boolean);
    return parts.join(' · ') || ledgerBasisLabel(row) || '—';
  }

  return (
    <div>
      <div className="md:hidden space-y-2">
        {items.map((row) => (
          <button
            type="button"
            key={row.id}
            className="w-full rounded-xl border border-gray-200 p-3 text-left min-h-11"
            onClick={() => setOpenId(row.id)}
          >
            <div className="flex justify-between gap-2 text-sm">
              <span className="font-medium">{t(typeKey(row.entry_type))}</span>
              <span className="tabular-nums">{money(row.amount)}</span>
            </div>
            <div className="mt-1 text-xs text-gray-600">{formatInstantAlmaty(row.accrued_at)}</div>
            <div className="mt-1 text-xs text-gray-700">{basis(row)}</div>
          </button>
        ))}
      </div>

      <div className="hidden md:block">
        <TableScroll minWidth="0">
          <table className="w-full text-sm">
            <thead>
              <tr className="text-left border-b text-gray-600">
                <th className="p-2 whitespace-nowrap">{t('sellerBalances.colDate')}</th>
                <th className="p-2">{t('sellerBalances.colType')}</th>
                <th className="p-2 text-right">{t('sellerBalances.colAmount')}</th>
                <th className="p-2">{t('sellerBalances.colBasis')}</th>
                <th className="p-2 hidden lg:table-cell">{t('sellerBalances.colActor')}</th>
              </tr>
            </thead>
            <tbody>
              {items.map((row) => (
                <tr
                  key={row.id}
                  className={`border-b cursor-pointer ${openId === row.id ? 'bg-blue-50' : ''}`}
                  onClick={() => setOpenId(row.id)}
                >
                  <td className="p-2 whitespace-nowrap">{formatInstantAlmaty(row.accrued_at)}</td>
                  <td className="p-2">
                    {t(typeKey(row.entry_type))}
                    {row.missing_rate ? (
                      <span className="ml-1 text-xs text-amber-800">{t('sellerBalances.missingRate')}</span>
                    ) : null}
                  </td>
                  <td className="p-2 text-right tabular-nums whitespace-nowrap">{money(row.amount)}</td>
                  <td className="p-2 min-w-0">
                    <span className="line-clamp-2">{basis(row)}</span>
                  </td>
                  <td className="p-2 hidden lg:table-cell">{row.actor_name || '—'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </TableScroll>
      </div>

      {selected ? (
        <div className="mt-3 rounded-xl border border-slate-200 bg-slate-50 p-4 text-sm">
          <div className="flex items-start justify-between gap-2 mb-2">
            <h4 className="font-semibold text-slate-900">{t('sellerBalances.detailTitle')}</h4>
            <button type="button" className="text-xs text-slate-600 min-h-11 px-2" onClick={() => setOpenId(null)}>
              {t('common.close')}
            </button>
          </div>
          <dl className="grid grid-cols-1 sm:grid-cols-2 gap-x-4 gap-y-2">
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colDate')}</dt>
              <dd>{formatInstantAlmaty(selected.accrued_at)}</dd>
            </div>
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colRecorded')}</dt>
              <dd>{formatInstantAlmaty(selected.created_at)}</dd>
            </div>
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colSeller')}</dt>
              <dd>{selected.seller_name || sellerName || '—'}</dd>
            </div>
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colType')}</dt>
              <dd>{t(typeKey(selected.entry_type))}</dd>
            </div>
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colAmount')}</dt>
              <dd className="tabular-nums">{money(selected.amount)}</dd>
            </div>
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colStatus')}</dt>
              <dd>{statusLabel(selected)}</dd>
            </div>
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colOrder')}</dt>
              <dd>{selected.order_number || (selected.order_id ? t('sellerBalances.linkedOrder') : '—')}</dd>
            </div>
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colProduct')}</dt>
              <dd>
                {selected.product_name || '—'}
                {selected.qty != null ? ` · ${selected.qty}` : ''}
                {selected.unit_rate_snapshot != null
                  ? ` · ${money(selected.unit_rate_snapshot)} / ${t('sellerBalances.unit')}`
                  : ''}
              </dd>
            </div>
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colIssue')}</dt>
              <dd>{selected.goods_issue_number || '—'}</dd>
            </div>
            <div>
              <dt className="text-xs text-slate-500">{t('sellerBalances.colActor')}</dt>
              <dd>{selected.actor_name || '—'}</dd>
            </div>
            <div className="sm:col-span-2">
              <dt className="text-xs text-slate-500">{t('sellerBalances.colComment')}</dt>
              <dd>{selected.comment || '—'}</dd>
            </div>
            {(selected.entry_type === 'cash_payout' || selected.entry_type === 'cash_advance') ? (
              <div className="sm:col-span-2 text-xs text-slate-600">{t('sellerBalances.payoutMethodUnknown')}</div>
            ) : null}
          </dl>
        </div>
      ) : (
        <p className="mt-2 text-xs text-slate-500">{t('sellerBalances.detailHint')}</p>
      )}
    </div>
  );
}
