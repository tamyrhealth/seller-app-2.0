'use client';

import { useTranslation } from '@/lib/i18n';
import { formatYmdDmy } from '@/lib/datetime';
import type { ProductCostCard } from '@/lib/productCostCard';

function money(value: number | null | undefined, empty: string) {
  if (value == null) return empty;
  return `${new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 2 }).format(value)} ₸`;
}

export default function ProductCostCardView({
  card,
  onClose,
}: {
  card: ProductCostCard;
  onClose: () => void;
}) {
  const { t } = useTranslation();
  const sourceKey =
    card.source === 'wac'
      ? 'productCosts.sourceWac'
      : card.source === 'purchase_lot'
        ? 'productCosts.sourceLot'
        : card.source === 'catalog'
          ? 'productCosts.sourceCatalog'
          : 'productCosts.sourceNone';
  const lot = card.lastLot;

  return (
    <div className="fixed inset-0 z-40 flex items-end sm:items-center justify-center bg-black/40 p-3">
      <div className="w-full max-w-md rounded-2xl bg-white p-4 shadow-lg max-h-[90vh] overflow-y-auto">
        <div className="flex items-start justify-between gap-2 mb-3">
          <div>
            <h2 className="text-lg font-semibold text-gray-900">{t('productCosts.cardTitle')}</h2>
            <p className="text-sm text-gray-700">{card.productName}</p>
          </div>
          <button type="button" className="text-sm text-slate-600 min-h-11 px-2" onClick={onClose}>
            {t('common.close')}
          </button>
        </div>
        <p className="text-sm text-gray-600 mb-3">
          {t('productCosts.source')}: {t(sourceKey)}
        </p>
        <p className="text-xl font-semibold tabular-nums mb-4">
          {t('productCosts.total')}: {money(card.unitTotal, t('productCosts.unset'))}
        </p>
        {card.hasBreakdown && lot ? (
          <dl className="space-y-2 text-sm">
            <div className="flex justify-between gap-3">
              <dt>{t('productCosts.factory')}</dt>
              <dd className="tabular-nums">{money(lot.factoryAmount, t('productCosts.unset'))}</dd>
            </div>
            <div className="flex justify-between gap-3">
              <dt>{t('productCosts.cargo')}</dt>
              <dd className="tabular-nums">{money(lot.cargoAmount, t('productCosts.unset'))}</dd>
            </div>
            <div className="flex justify-between gap-3">
              <dt>{t('productCosts.duty')}</dt>
              <dd className="tabular-nums">{money(lot.dutyAmount, t('productCosts.unset'))}</dd>
            </div>
            {lot.otherAmount ? (
              <div className="flex justify-between gap-3">
                <dt>{t('productCosts.otherInbound')}</dt>
                <dd className="tabular-nums">{money(lot.otherAmount, t('productCosts.unset'))}</dd>
              </div>
            ) : null}
            <div className="flex justify-between gap-3 font-medium border-t pt-2">
              <dt>{t('productCosts.landedLot')}</dt>
              <dd className="tabular-nums">{money(lot.landedTotal, t('productCosts.unset'))}</dd>
            </div>
            <p className="text-xs text-gray-600">{t('productCosts.chargesIncluded')}</p>
            <p className="text-xs text-gray-500">
              {t('productCosts.lastLot')}: {lot.lotNumber || '—'}
              {lot.lotDate ? ` · ${formatYmdDmy(String(lot.lotDate).slice(0, 10))}` : ''}
            </p>
            {card.source === 'wac' && lot.landedUnit != null && card.unitTotal != null ? (
              <p className="text-xs text-amber-800">{t('productCosts.lotNotCurrentWac')}</p>
            ) : null}
          </dl>
        ) : (
          <p className="text-sm text-slate-700 rounded-lg bg-slate-50 border border-slate-200 p-3">
            {t('productCosts.noBreakdown')}
          </p>
        )}
      </div>
    </div>
  );
}
