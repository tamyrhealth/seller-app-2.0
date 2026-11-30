'use client';

import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import Protected from '@/components/Protected';
import NavAdmin from '@/components/NavAdmin';
import TableScroll from '@/components/TableScroll';
import { useTranslation } from '@/lib/i18n';
import { supabase } from '@/lib/supabaseClient';
import { formatInstantAlmaty, formatYmdDmy, getTodayLocalISO } from '@/lib/datetime';
import { fetchRecognizedWindow, fetchUnpaidDebts } from '@/lib/fetchAdminStatsOrders';
import { summarizeUnpaidDebts, type StatsOrder } from '@/lib/adminStats';
import { newClientOperationId, runExclusive } from '@/lib/exclusiveAsync';
import { isSilentPageReload, markPageQueryPainted } from '@/lib/pageViewport';
import {
  buildAdminFinance,
  buildAdsCampaignRows,
  FINANCE_CARGO_CUSTOMS_CATEGORY,
  FINANCE_COSTS_RPC,
  FINANCE_EXPENSE_CATEGORIES,
  FINANCE_EXPENSE_CREATE_RPC,
  FINANCE_EXPENSE_DELETE_RPC,
  FINANCE_EXPENSE_EVENTS_RPC,
  FINANCE_EXPENSE_UPDATE_RPC,
  FINANCE_EXPENSES_LIST_RPC,
  FINANCE_SELLER_PNL_RPC,
  financeRpcErrorKind,
  parseFinanceExpenseEvents,
  parseFinanceExpensesList,
  sellerPnlFromRpc,
  type AdminFinanceReport,
  type FinanceExpenseEventRow,
  type FinanceExpenseRow,
  type FinanceOrder,
  type SellerFinancePnl,
  type SellerPnlStatus,
} from '@/lib/adminFinance';
import {
  collectFinanceOrderItemIds,
  FINANCE_ITEM_SNAPSHOTS_RPC,
  loadOrderItemCostSnapshots,
} from '@/lib/adminFinanceSnapshots';
import {
  buildFinanceDaily,
  expensesForCityView,
  FINANCE_PERIOD_PRESETS,
  financeCogsHintKey,
  financeCogsKpi,
  financeGrossKpi,
  financeMarginKpi,
  financeNetKpi,
  financeNetLabelKey,
  financeProfitBreakdown,
  financeReliability,
  financeReliabilityLabelKey,
  financeUnreliableReasons,
  financeWarningKey,
  expensesCompleteForPeriod,
  financeOpexKpi,
  sellerLiabilitySplit,
  periodExpenseJournalEmpty,
  ordersForCityView,
  financeReportCsv,
  resolveFinanceRange,
  sortFinanceSellerRows,
  type FinanceKpi,
  type FinancePeriodMode,
  type FinanceSellerSort,
} from '@/lib/adminFinanceView';
import { buildCashInReport, type OrderPaymentRow } from '@/lib/financeCashIn';
import { useAuth } from '@/lib/auth';
import { formDraftKey } from '@/lib/formDraftStorage';
import { useSessionFormDraft } from '@/lib/useSessionFormDraft';
import {
  emptyWacFinancePeriod,
  parseWacFinancePeriod,
  parseWacSystemStatus,
  WAC_FINANCE_PERIOD_RPC,
  WAC_SYSTEM_STATUS_RPC,
  type WacFinancePeriod,
  type WacFinanceStatus,
} from '@/lib/wacFinance';
import { filterFinanceProductRows, filterFinanceSellerRows } from '@/lib/wacFinanceReconcile';
import {
  emptyFinanceInboundCharges,
  FINANCE_INBOUND_CHARGES_RPC,
  parseFinanceInboundCharges,
  type FinanceInboundCharges,
} from '@/lib/financeInbound';
import type { ProductCostRow } from '@/lib/productCost';
import {
  CartesianGrid,
  Line,
  LineChart,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from 'recharts';

function formatMoney(n: number) {
  return new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 0 }).format(n);
}

function formatCount(n: number) {
  return new Intl.NumberFormat('ru-KZ', { maximumFractionDigits: 0 }).format(n);
}

function rpcMessage(error: { message?: string } | null | undefined): string {
  return error?.message || '';
}

function financeErrorCopy(message: string, t: (key: string) => string): string {
  const kind = financeRpcErrorKind(message);
  if (kind === 'permission') return t('finance.permissionDenied');
  if (kind === 'network') return t('finance.networkError');
  if (kind === 'conflict') return t('finance.idempotencyConflict');
  if (kind === 'missing') return t('finance.pnlDisconnected');
  return message || t('finance.saveError');
}

function KpiCard({
  label,
  value,
  hint,
}: {
  label: string;
  value: string;
  hint?: string;
}) {
  return (
    <div className="min-w-0 rounded-xl border border-slate-200 bg-white px-3 py-2.5">
      <p className="text-[11px] leading-4 text-slate-500">{label}</p>
      <p className="mt-1 break-words text-lg font-semibold tabular-money tracking-tight text-slate-900 sm:text-xl">
        {value}
      </p>
      {hint ? <p className="mt-0.5 text-[11px] leading-4 text-slate-500">{hint}</p> : null}
    </div>
  );
}

function FinanceSkeleton() {
  return (
    <div className="space-y-4">
      <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
        {[0, 1, 2, 3, 4, 5, 6, 7, 8].map((i) => (
          <div key={i} className="h-16 animate-pulse rounded-xl border border-slate-200 bg-white" />
        ))}
      </div>
      <div className="h-56 animate-pulse rounded-2xl border border-slate-200 bg-white shadow-sm" />
      <div className="h-64 animate-pulse rounded-2xl border border-slate-200 bg-white shadow-sm" />
    </div>
  );
}

function Section({ title, hint, children }: { title: string; hint?: string; children: ReactNode }) {
  return (
    <div className="overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-sm">
      <div className="border-b border-slate-100 px-4 py-3">
        <h2 className="text-sm font-semibold text-slate-900">{title}</h2>
        {hint ? <p className="mt-1 text-xs text-slate-500">{hint}</p> : null}
      </div>
      <div className="p-4">{children}</div>
    </div>
  );
}

type ExpenseForm = {
  date: string;
  category: string;
  amount: string;
  cityId: string;
  comment: string;
  paidAt: string;
  periodStart: string;
  periodEnd: string;
  recurring: boolean;
  campaign: string;
};

const emptyForm = (today: string): ExpenseForm => ({
  date: today,
  category: 'other',
  amount: '',
  cityId: '',
  comment: '',
  paidAt: '',
  periodStart: '',
  periodEnd: '',
  recurring: false,
  campaign: '',
});

export default function AdminFinancePage() {
  const { t } = useTranslation();
  const { profile } = useAuth();
  const today = getTodayLocalISO('Asia/Almaty');
  const [mode, setMode] = useState<FinancePeriodMode>('thisMonth');
  const [customFrom, setCustomFrom] = useState(today);
  const [customTo, setCustomTo] = useState(today);
  const [cityId, setCityId] = useState<string | 'all'>('all');
  const [sellerFilter, setSellerFilter] = useState<string | 'all'>('all');
  const [productFilter, setProductFilter] = useState<string | 'all'>('all');
  const [sellerSort, setSellerSort] = useState<FinanceSellerSort>('gross');
  const [cities, setCities] = useState<{ id: string; name: string }[]>([]);
  const [sellers, setSellers] = useState<{ id: string; display_name: string | null }[]>([]);
  const [orders, setOrders] = useState<FinanceOrder[]>([]);
  const [unpaidDebts, setUnpaidDebts] = useState<StatsOrder[]>([]);
  const [debtLoading, setDebtLoading] = useState(true);
  const [debtError, setDebtError] = useState<string | null>(null);
  const [debtTruncated, setDebtTruncated] = useState(false);
  const [costs, setCosts] = useState<ProductCostRow[] | null>(null);
  const [costError, setCostError] = useState<string | null>(null);
  const [itemSnapshots, setItemSnapshots] = useState<Map<string, number | null>>(new Map());
  const [snapshotError, setSnapshotError] = useState<string | null>(null);
  const [expenses, setExpenses] = useState<FinanceExpenseRow[]>([]);
  const [sellerPnl, setSellerPnl] = useState<SellerFinancePnl | null>(null);
  const [sellerPnlStatus, setSellerPnlStatus] = useState<SellerPnlStatus>('skipped');
  const [sellerPnlError, setSellerPnlError] = useState<string | null>(null);
  const [wacStatus, setWacStatus] = useState<WacFinanceStatus>('preparing');
  const [wacPeriod, setWacPeriod] = useState<WacFinancePeriod | null>(null);
  const [inbound, setInbound] = useState<FinanceInboundCharges>(emptyFinanceInboundCharges);
  const [payments, setPayments] = useState<OrderPaymentRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [truncated, setTruncated] = useState(false);
  const [refreshKey, setRefreshKey] = useState(0);
  const [confirmedExpensePeriod, setConfirmedExpensePeriod] = useState<string | null>(null);
  const [form, setForm] = useState<ExpenseForm>(() => emptyForm(today));
  useSessionFormDraft({
    key: profile?.id ? formDraftKey({ userId: profile.id, role: 'admin', form: 'finance-expense' }) : null,
    snapshot: form,
    isEmpty: (value) => !value.amount.trim() && !value.comment.trim() && !value.campaign.trim(),
    apply: setForm,
  });
  const [editingId, setEditingId] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [formError, setFormError] = useState<string | null>(null);
  const [categoryFilter, setCategoryFilter] = useState<string | 'all'>('all');
  const [historyId, setHistoryId] = useState<string | null>(null);
  const [historyRows, setHistoryRows] = useState<FinanceExpenseEventRow[] | null>(null);
  const [historyError, setHistoryError] = useState<string | null>(null);
  const operationIdRef = useRef(newClientOperationId());
  const paintedPeriodRef = useRef<string | null>(null);
  const paintedDebtRef = useRef<string | null>(null);

  const spec = useMemo(
    () => resolveFinanceRange({ mode, customFrom, customTo }),
    [mode, customFrom, customTo]
  );

  useEffect(() => {
    const onVis = () => {
      if (document.visibilityState === 'visible') setRefreshKey((k) => k + 1);
    };
    document.addEventListener('visibilitychange', onVis);
    return () => document.removeEventListener('visibilitychange', onVis);
  }, []);

  useEffect(() => {
    supabase
      .from('cities')
      .select('id, name')
      .order('name')
      .then(({ data, error: cityError }) => {
        if (!cityError) setCities(data || []);
      });
    supabase
      .from('profiles')
      .select('id, display_name')
      .eq('role', 'seller')
      .then(({ data, error: sellerError }) => {
        if (!sellerError) setSellers(data || []);
      });
  }, []);

  useEffect(() => {
    let cancelled = false;
    if (!isSilentPageReload('unpaid-debts', paintedDebtRef)) setDebtLoading(true);
    setDebtError(null);
    (async () => {
      const debts = await fetchUnpaidDebts();
      if (cancelled) return;
      if (debts.error) {
        setDebtError(debts.error);
        setUnpaidDebts([]);
        setDebtTruncated(false);
        setDebtLoading(false);
        return;
      }
      setUnpaidDebts(debts.orders);
      setDebtTruncated(debts.truncated);
      setDebtLoading(false);
      markPageQueryPainted('unpaid-debts', paintedDebtRef);
    })();
    return () => {
      cancelled = true;
    };
  }, [refreshKey]);

  const periodKey = spec ? `${spec.fromYmd}:${spec.toYmd}` : 'invalid';
  const expensesComplete = expensesCompleteForPeriod(confirmedExpensePeriod, periodKey);

  useEffect(() => {
    if (!editingId) operationIdRef.current = newClientOperationId();
  }, [
    form.date,
    form.category,
    form.amount,
    form.cityId,
    form.comment,
    form.paidAt,
    form.periodStart,
    form.periodEnd,
    form.recurring,
    form.campaign,
    editingId,
  ]);

  useEffect(() => {
    if (!spec) {
      setLoading(false);
      setError('invalid-range');
      return;
    }
    let cancelled = false;
    if (!isSilentPageReload(periodKey, paintedPeriodRef)) setLoading(true);
    setError(null);
    (async () => {
      try {
        const [rev, costRes, expRes, pnlRes, wacStatusRes, wacFinRes, inboundRes, payRes] = await Promise.all([
          fetchRecognizedWindow(spec.range),
          supabase.rpc(FINANCE_COSTS_RPC),
          supabase.rpc(FINANCE_EXPENSES_LIST_RPC, {
            p_from: spec.fromYmd,
            p_to: spec.toYmd,
            p_include_deleted: false,
          }),
          supabase.rpc(FINANCE_SELLER_PNL_RPC, {
            p_from: spec.fromYmd,
            p_to: spec.toYmd,
          }),
          supabase.rpc(WAC_SYSTEM_STATUS_RPC),
          supabase.rpc(WAC_FINANCE_PERIOD_RPC, {
            p_from: spec.fromYmd,
            p_to: spec.toYmd,
          }),
          supabase.rpc(FINANCE_INBOUND_CHARGES_RPC, {
            p_from: spec.fromYmd,
            p_to: spec.toYmd,
          }),
          supabase
            .from('order_payments')
            .select('id, order_id, paid_at, amount, method, kind')
            .gte('paid_at', spec.range.from.toISOString())
            .lt('paid_at', spec.range.toNext.toISOString())
            .order('paid_at', { ascending: true }),
        ]);
        if (cancelled) return;
        if (rev.error) {
          setError(rev.error);
          setLoading(false);
          return;
        }
        if (expRes.error) {
          setError(rpcMessage(expRes.error));
          setLoading(false);
          return;
        }
        setTruncated(rev.truncated);
        const loadedOrders = rev.orders as FinanceOrder[];
        setOrders(loadedOrders);
        if (costRes.error) {
          setCosts(null);
          setCostError(rpcMessage(costRes.error));
        } else {
          setCosts((costRes.data || []) as ProductCostRow[]);
          setCostError(null);
        }
        const snap = await loadOrderItemCostSnapshots(collectFinanceOrderItemIds(loadedOrders), (ids) =>
          supabase.rpc(FINANCE_ITEM_SNAPSHOTS_RPC, { p_ids: ids })
        );
        if (cancelled) return;
        setItemSnapshots(snap.map);
        setSnapshotError(snap.error);
        setExpenses(parseFinanceExpensesList(expRes.data));
        const pnlParsed = sellerPnlFromRpc(
          pnlRes.data,
          [pnlRes.error?.code, rpcMessage(pnlRes.error)].filter(Boolean).join(' ')
        );
        setSellerPnl(pnlParsed.pnl);
        setSellerPnlStatus(pnlParsed.status);
        setSellerPnlError(pnlParsed.status === 'connected' ? null : rpcMessage(pnlRes.error) || 'seller-pnl');
        const nextWac = parseWacSystemStatus(wacStatusRes.error ? null : wacStatusRes.data);
        setWacStatus(nextWac);
        setWacPeriod(
          wacFinRes.error ? emptyWacFinancePeriod(nextWac) : parseWacFinancePeriod(wacFinRes.data, nextWac)
        );
        setInbound(
          inboundRes.error ? emptyFinanceInboundCharges() : parseFinanceInboundCharges(inboundRes.data)
        );
        setPayments(((payRes.data || []) as OrderPaymentRow[]) || []);
        setLoading(false);
        markPageQueryPainted(periodKey, paintedPeriodRef);
      } catch (err) {
        if (cancelled) return;
        setError(err instanceof Error ? err.message : 'network');
        setLoading(false);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [periodKey, refreshKey, spec]);

  const cityNames = useMemo(() => new Map(cities.map((c) => [c.id, c.name])), [cities]);
  const sellerNames = useMemo(() => {
    const m = new Map<string, string>();
    for (const s of sellers) m.set(s.id, (s.display_name || '').trim());
    return m;
  }, [sellers]);
  const deletedSellerLabel = t('admin.deletedSeller');
  const unnamedCityLabel = t('finance.noCity');
  const noSellerLabel = t('finance.noSeller');
  const receivables = useMemo(
    () =>
      summarizeUnpaidDebts({
        unpaidDebts,
        cityId,
        sellerNames,
        cityNames,
        deletedSellerLabel,
        unnamedCityLabel,
      }),
    [unpaidDebts, cityId, sellerNames, cityNames, deletedSellerLabel, unnamedCityLabel]
  );

  const report: AdminFinanceReport | null = useMemo(() => {
    if (!spec) return null;
    const { pnlExpenses } = expensesForCityView(expenses, cityId);
    return buildAdminFinance({
      orders: ordersForCityView(orders, cityId),
      range: spec.range,
      fromYmd: spec.fromYmd,
      toYmd: spec.toYmd,
      costs: costs || [],
      expenses: pnlExpenses,
      cityNames,
      sellerNames,
      deletedSellerLabel,
      noSellerLabel,
      unnamedCityLabel,
      expensesInputComplete: expensesComplete,
      itemSnapshots,
      itemSnapshotsUnavailable: Boolean(snapshotError),
      sellerPnl,
      sellerPnlStatus,
      cityScoped: cityId !== 'all',
      wacStatus,
      wacPeriod,
    });
  }, [
    spec,
    orders,
    expenses,
    costs,
    itemSnapshots,
    snapshotError,
    cityId,
    cityNames,
    sellerNames,
    deletedSellerLabel,
    noSellerLabel,
    unnamedCityLabel,
    expensesComplete,
    sellerPnl,
    sellerPnlStatus,
    wacStatus,
    wacPeriod,
  ]);

  const sellerRows = useMemo(
    () =>
      report
        ? filterFinanceSellerRows(sortFinanceSellerRows(report.sellerRows, sellerSort), sellerFilter)
        : [],
    [report, sellerSort, sellerFilter]
  );
  const productRows = useMemo(
    () => (report ? filterFinanceProductRows(report.productRows, productFilter) : []),
    [report, productFilter]
  );

  const companyExpenses = useMemo(() => expensesForCityView(expenses, cityId).companyExpenses, [expenses, cityId]);
  const cashIn = useMemo(() => {
    if (!spec) return null;
    const cityOrders = ordersForCityView(orders, cityId);
    const cityIds = new Set(cityOrders.map((o) => o.id).filter(Boolean) as string[]);
    const cityPays =
      cityId === 'all' ? payments : payments.filter((p) => cityIds.has(p.order_id));
    return buildCashInReport(cityOrders, spec.range, cityPays);
  }, [spec, orders, cityId, payments]);

  const daily = useMemo(() => {
    if (!spec || !report) return [];
    return buildFinanceDaily({
      orders: ordersForCityView(orders, cityId),
      expenses: expensesForCityView(expenses, cityId).pnlExpenses,
      fromYmd: spec.fromYmd,
      toYmd: spec.toYmd,
      range: spec.range,
    });
  }, [spec, report, orders, expenses, cityId]);

  const journal = useMemo(() => {
    const live = expenses.filter((e) => !e.deleted_at);
    const byCity =
      cityId === 'all' ? live : live.filter((e) => e.city_id === cityId || !e.city_id);
    if (categoryFilter === 'all') return byCity;
    return byCity.filter((e) => String(e.category || '') === categoryFilter);
  }, [expenses, cityId, categoryFilter]);

  const adsRows = useMemo(() => {
    if (!spec) return [];
    return buildAdsCampaignRows({
      orders: ordersForCityView(orders, cityId),
      expenses: expensesForCityView(expenses, cityId).pnlExpenses,
      fromYmd: spec.fromYmd,
      toYmd: spec.toYmd,
    });
  }, [spec, orders, expenses, cityId]);

  const cityDirect = report?.cityRows.find((row) => cityId !== 'all' && row.cityId === cityId) || null;

  function kpiText(kpi: FinanceKpi, asPercent = false): string {
    if (kpi.kind === 'unavailable' || kpi.amount == null) return t('finance.unavailable');
    if (asPercent) return `${kpi.amount.toFixed(1)}%`;
    return `${formatMoney(kpi.amount)} ₸`;
  }

  function opexText(kpi: FinanceKpi): string {
    if (kpi.kind === 'unavailable') return t('finance.expensesUnconfirmed');
    return kpiText(kpi);
  }

  function breakdownText(row: { key: string; kind: FinanceKpi['kind']; amount: number | null }): string {
    if (row.key === 'finance.otherOpex') return opexText({ kind: row.kind, amount: row.amount });
    if (row.key === 'finance.net') {
      return kpiText({ kind: row.kind, amount: row.amount });
    }
    if (row.kind === 'unavailable' || row.amount == null) return t('finance.unavailable');
    return `${formatMoney(row.amount)} ₸`;
  }

  function kpiHint(kpi: FinanceKpi, extra?: string): string | undefined {
    const tag =
      kpi.kind === 'preliminary' ? t('finance.preliminary') : kpi.kind === 'estimate' ? t('finance.estimate') : '';
    return [tag, extra].filter(Boolean).join(' · ') || undefined;
  }

  function cityName(id: string | null | undefined): string {
    if (!id) return t('finance.companyCity');
    return cityNames.get(id) || id;
  }

  function catLabel(code: string): string {
    return t(`finance.cat.${code}` as 'finance.cat.other');
  }

  function resetForm() {
    setEditingId(null);
    setForm(emptyForm(today));
    setFormError(null);
    operationIdRef.current = newClientOperationId();
  }

  async function submitExpense() {
    if (saving) return;
    const amount = Number(form.amount.replace(',', '.'));
    if (!form.date || !form.category || !Number.isFinite(amount) || amount <= 0) {
      setFormError(t('finance.saveError'));
      return;
    }
    const payload = {
      p_expense_date: form.date,
      p_category: form.category,
      p_amount: amount,
      p_city_id: form.cityId ? form.cityId : null,
      p_comment: form.comment.trim() ? form.comment.trim() : null,
      p_paid_at: form.paidAt || null,
      p_period_start: form.periodStart || null,
      p_period_end: form.periodEnd || null,
      p_is_recurring: form.recurring,
      p_campaign_name: form.campaign.trim() ? form.campaign.trim() : null,
    };
    const op = operationIdRef.current;
    const key = editingId ? `finance-update:${editingId}` : `finance-create:${op}`;
    setSaving(true);
    setFormError(null);
    try {
      await runExclusive(key, async () => {
        const { error: saveErr } = editingId
          ? await supabase.rpc(FINANCE_EXPENSE_UPDATE_RPC, { p_id: editingId, ...payload })
          : await supabase.rpc(FINANCE_EXPENSE_CREATE_RPC, { p_operation_id: op, ...payload });
        if (saveErr) {
          const raw = rpcMessage(saveErr);
          if (financeRpcErrorKind(raw) === 'conflict') {
            operationIdRef.current = newClientOperationId();
          }
          setFormError(financeErrorCopy(raw, t));
          return;
        }
        resetForm();
        setRefreshKey((k) => k + 1);
      });
    } catch (err) {
      setFormError(financeErrorCopy(err instanceof Error ? err.message : '', t));
    } finally {
      setSaving(false);
    }
  }

  async function removeExpense(id: string) {
    if (saving) return;
    if (!window.confirm(t('finance.deleteConfirm'))) return;
    setSaving(true);
    try {
      await runExclusive(`finance-delete:${id}`, async () => {
        const { error: delErr } = await supabase.rpc(FINANCE_EXPENSE_DELETE_RPC, { p_id: id });
        if (delErr) setFormError(financeErrorCopy(rpcMessage(delErr), t));
        else {
          if (editingId === id) resetForm();
          setRefreshKey((k) => k + 1);
        }
      });
    } catch (err) {
      setFormError(financeErrorCopy(err instanceof Error ? err.message : '', t));
    } finally {
      setSaving(false);
    }
  }

  async function openHistory(id: string) {
    setHistoryId(id);
    setHistoryRows(null);
    setHistoryError(null);
    const { data, error: evErr } = await supabase.rpc(FINANCE_EXPENSE_EVENTS_RPC, { p_expense_id: id });
    if (evErr) setHistoryError(financeErrorCopy(rpcMessage(evErr), t));
    else setHistoryRows(parseFinanceExpenseEvents(data));
  }

  function startEdit(row: FinanceExpenseRow) {
    if (!row.id) return;
    setEditingId(row.id);
    setForm({
      date: String(row.expense_date || '').slice(0, 10),
      category: String(row.category || 'other'),
      amount: String(row.amount ?? ''),
      cityId: row.city_id ? String(row.city_id) : '',
      comment: row.comment ? String(row.comment) : '',
      paidAt: String(row.paid_at || '').slice(0, 10),
      periodStart: String(row.period_start || '').slice(0, 10),
      periodEnd: String(row.period_end || '').slice(0, 10),
      recurring: row.is_recurring === true,
      campaign: row.campaign_name ? String(row.campaign_name) : '',
    });
    setFormError(null);
  }

  const journalEmpty = spec ? periodExpenseJournalEmpty(expenses, spec.fromYmd, spec.toYmd) : true;
  const cogsKpi = report ? financeCogsKpi(report) : null;
  const grossKpi = report ? financeGrossKpi(report) : null;
  const opexKpi = report ? financeOpexKpi(report, journalEmpty) : null;
  const netKpi = report ? financeNetKpi(report) : null;
  const marginKpi = report ? financeMarginKpi(report) : null;
  const reliability = report ? financeReliability(report) : null;
  const liability = report ? sellerLiabilitySplit(report.sellerLiability) : null;
  const breakdown = report ? financeProfitBreakdown(report, journalEmpty) : [];
  const reviewWarnings = report
    ? report.warnings.filter((code) =>
        (report.cityScoped
          ? ['cogs_incomplete', 'seller_goods_cogs_incomplete', 'seller_city_scope']
          : [
              'cogs_incomplete',
              'seller_goods_cogs_incomplete',
              'seller_payout_unclassified',
              'seller_adjustments_unclassified',
              'seller_goods_ledger_mismatch',
              'seller_unpaid_debt_accrual',
              'seller_missing_rate',
              'seller_pnl_unavailable',
              'seller_goods_zero_cost',
              'wac_cogs_snapshots_only',
              'wac_adjust_write_up_not_income',
              'wac_true_up_catch_up',
            ]
        ).includes(code)
      )
    : [];
  const unreliableReasons = report ? financeUnreliableReasons(report) : [];
  const companyPnl = Boolean(report && !report.cityScoped);

  return (
    <Protected role="admin">
      <div className="min-h-screen bg-slate-50">
        <NavAdmin />
        <div className="mx-auto min-w-0 max-w-6xl overflow-x-hidden p-4 pb-10">
          <div className="mb-6">
            <h1 className="text-2xl font-semibold tracking-tight text-slate-900">{t('finance.title')}</h1>
            <p className="mt-1 text-sm text-slate-500">{t('finance.subtitle')}</p>
          </div>

          <div className="mb-4 space-y-3 rounded-2xl border border-slate-200 bg-white p-4 shadow-sm">
            <div className="flex flex-wrap gap-2">
              {FINANCE_PERIOD_PRESETS.map((p) => (
                <button
                  key={p.id}
                  type="button"
                  onClick={() => setMode(p.id)}
                  className={`min-h-11 rounded-lg px-3 py-2 text-sm ${
                    mode === p.id ? 'bg-slate-900 text-white' : 'bg-slate-100 text-slate-700'
                  }`}
                >
                  {t(p.labelKey)}
                </button>
              ))}
            </div>
            {report && spec ? (
              <button
                type="button"
                className="min-h-11 rounded-lg bg-white px-3 py-2 text-sm text-slate-700 ring-1 ring-slate-200"
                onClick={() => {
                  const refunds = (payments || []).reduce((sum, p) => {
                    const at = new Date(p.paid_at);
                    if (Number.isNaN(at.getTime()) || at < spec.range.from || at >= spec.range.toNext) return sum;
                    if (p.kind === 'refund' || p.kind === 'reversal') return sum + Number(p.amount || 0);
                    return sum;
                  }, 0);
                  const csv = financeReportCsv({
                    fromYmd: spec.fromYmd,
                    toYmd: spec.toYmd,
                    revenue: report.revenue,
                    cashIn: cashIn?.cashIn || 0,
                    cashRefunds: refunds,
                    receivables: cashIn?.receivables || 0,
                    commission: report.commissionAccrual,
                    cogs: report.salesCogs,
                    profit: report.estimatedNetProfit,
                    inventoryValue: report.purchaseInventoryValue,
                    sellerLiability: report.sellerLiability,
                  });
                  const blob = new Blob([csv], { type: 'text/csv;charset=utf-8' });
                  const a = document.createElement('a');
                  a.href = URL.createObjectURL(blob);
                  a.download = `finance-${spec.fromYmd}-${spec.toYmd}.csv`;
                  a.click();
                  URL.revokeObjectURL(a.href);
                }}
              >
                {t('finance.exportCsv')}
              </button>
            ) : null}
            {mode === 'custom' ? (
              <div className="flex min-w-0 flex-col gap-3 sm:flex-row sm:flex-wrap">
                <label className="min-w-0 text-sm text-slate-600">
                  {t('admin.fromDate')}
                  <input
                    type="date"
                    className="mt-1 w-full min-w-0 rounded-lg border border-slate-200 px-2 py-1.5 sm:ml-2 sm:mt-0 sm:w-auto"
                    value={customFrom}
                    onChange={(e) => setCustomFrom(e.target.value)}
                  />
                </label>
                <label className="min-w-0 text-sm text-slate-600">
                  {t('admin.toDate')}
                  <input
                    type="date"
                    className="mt-1 w-full min-w-0 rounded-lg border border-slate-200 px-2 py-1.5 sm:ml-2 sm:mt-0 sm:w-auto"
                    value={customTo}
                    onChange={(e) => setCustomTo(e.target.value)}
                  />
                </label>
              </div>
            ) : null}
            <label className="block text-sm text-slate-600">
              {t('finance.filterCategory')}
              <select
                className="ml-2 rounded-lg border border-slate-200 bg-white px-2 py-1.5"
                value={categoryFilter}
                onChange={(e) => setCategoryFilter(e.target.value === 'all' ? 'all' : e.target.value)}
              >
                <option value="all">{t('admin.allCities')}</option>
                {FINANCE_EXPENSE_CATEGORIES.map((code) => (
                  <option key={code} value={code}>
                    {catLabel(code)}
                  </option>
                ))}
              </select>
            </label>
            <label className="block text-sm text-slate-600">
              {t('common.city')}
              <select
                className="ml-2 rounded-lg border border-slate-200 bg-white px-2 py-1.5"
                value={cityId}
                onChange={(e) => setCityId(e.target.value === 'all' ? 'all' : e.target.value)}
              >
                <option value="all">{t('admin.allCities')}</option>
                {cities.map((c) => (
                  <option key={c.id} value={c.id}>
                    {c.name}
                  </option>
                ))}
              </select>
            </label>
            <label className="block text-sm text-slate-600">
              {t('finance.filterSeller')}
              <select
                className="ml-2 rounded-lg border border-slate-200 bg-white px-2 py-1.5"
                value={sellerFilter}
                onChange={(e) => setSellerFilter(e.target.value === 'all' ? 'all' : e.target.value)}
              >
                <option value="all">{t('finance.filterAllSellers')}</option>
                {sellers.map((s) => (
                  <option key={s.id} value={s.id}>
                    {(s.display_name || '').trim() || s.id.slice(0, 8)}
                  </option>
                ))}
              </select>
            </label>
            <label className="block text-sm text-slate-600">
              {t('finance.filterProduct')}
              <select
                className="ml-2 rounded-lg border border-slate-200 bg-white px-2 py-1.5"
                value={productFilter}
                onChange={(e) => setProductFilter(e.target.value === 'all' ? 'all' : e.target.value)}
              >
                <option value="all">{t('finance.filterAllProducts')}</option>
                {(report?.productRows || []).map((row) => (
                  <option key={row.productId} value={row.productId}>
                    {row.name}
                  </option>
                ))}
              </select>
            </label>
          </div>
          <p className="mt-2 text-xs text-slate-500">{t('finance.filterCompanyTotal')}</p>

          {loading ? (
            <FinanceSkeleton />
          ) : error ? (
            <div className="rounded-2xl border border-red-200 bg-white p-4 text-sm text-red-700 shadow-sm">
              {error === 'invalid-range'
                ? t('admin.dateRangeInvalid')
                : `${t('finance.loadError')}: ${financeErrorCopy(error, t)}`}
            </div>
          ) : report && cogsKpi && grossKpi && opexKpi && netKpi && marginKpi ? (
            <div className="space-y-4">
              {truncated ? (
                <p className="rounded-2xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
                  {t('finance.truncated')}
                </p>
              ) : null}
              {costError ? (
                <p className="rounded-2xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
                  {financeRpcErrorKind(costError) === 'permission'
                    ? t('finance.permissionDenied')
                    : t('finance.costError')}
                </p>
              ) : null}
              {snapshotError ? (
                <p className="rounded-2xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
                  {t('finance.snapshotsUnavailable')}
                </p>
              ) : null}
              {report.cogsQuality === 'mixed' ? (
                <p className="rounded-2xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
                  {t('finance.cogsMixed')}
                </p>
              ) : null}
              {!report.cogsComplete ? (
                <p className="rounded-2xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
                  {t('finance.cogsMissing')} {t('finance.cogsKnown')}: {formatMoney(report.cogsKnown)} ₸ ·{' '}
                  {t('finance.missingProducts')}: {report.missingCostProductCount}
                </p>
              ) : null}
              {report.cogsComplete && !report.expensesComplete ? (
                <p className="rounded-xl border border-slate-200 bg-white px-4 py-3 text-sm text-slate-600">
                  {t('finance.expensesIncomplete')}
                </p>
              ) : null}
              {reliability === 'disconnected' ? (
                <p className="rounded-xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-900">
                  {t('finance.pnlDisconnected')}
                  <span className="mt-1 block text-xs text-amber-800">{t('finance.pnlDisconnectedHint')}</span>
                </p>
              ) : null}
              {sellerPnlStatus === 'error' && sellerPnlError ? (
                <p className="rounded-xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-900">
                  {t('finance.pnlRpcError')}: {financeErrorCopy(sellerPnlError, t)}
                </p>
              ) : null}
              {report.cityScoped ? (
                <p className="rounded-xl border border-slate-200 bg-white px-4 py-3 text-sm text-slate-600">
                  {t('finance.cityOperational')}
                </p>
              ) : null}

              {reliability ? (
                <p className="text-sm font-medium text-slate-800">
                  {t(financeReliabilityLabelKey(reliability))}
                </p>
              ) : null}

              {reviewWarnings.length || unreliableReasons.length || journalEmpty ? (
                <div className="space-y-1 rounded-xl border border-amber-200 bg-amber-50 px-3 py-2.5 text-sm text-amber-900">
                  {[...new Set([...reviewWarnings, ...unreliableReasons])].map((code) => (
                    <p key={code}>{t(financeWarningKey(code) as 'finance.cogsMissing')}</p>
                  ))}
                  {journalEmpty && !report.expensesComplete ? <p>{t('finance.warnJournalEmpty')}</p> : null}
                </div>
              ) : null}

              <Section title={t('finance.summaryTitle')} hint={t('finance.profitAndCashHint')}>
                <div className="grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-3">
                  <KpiCard label={t('finance.revenue')} value={`${formatMoney(report.revenue)} ₸`} />
                  <KpiCard
                    label={t('finance.salesCogs')}
                    value={kpiText(cogsKpi)}
                    hint={kpiHint(cogsKpi, t(financeCogsHintKey(report)))}
                  />
                  <KpiCard label={t('finance.gross')} value={kpiText(grossKpi)} hint={kpiHint(grossKpi)} />
                  {companyPnl ? (
                    <KpiCard
                      label={t('finance.commissionAccrual')}
                      value={`${formatMoney(report.commissionAccrual)} ₸`}
                      hint={
                        [
                          report.missingRateCount > 0
                            ? `${t('finance.missingRateAmount')}: ${report.missingRateCount}`
                            : '',
                          report.historicalCommissionAnalytics > 0
                            ? `${t('finance.historicalCommissionHint')}: ${formatMoney(report.historicalCommissionAnalytics)} ₸`
                            : '',
                        ]
                          .filter(Boolean)
                          .join(' · ') || undefined
                      }
                    />
                  ) : (
                    <KpiCard
                      label={t('finance.cityCommission')}
                      value={`${formatMoney(cityDirect?.cityCommissionAccrual || 0)} ₸`}
                    />
                  )}
                  {companyPnl ? (
                    <KpiCard
                      label={t('finance.profitAfterCommission')}
                      value={
                        report.profitAfterCommission == null
                          ? t('finance.unavailable')
                          : `${formatMoney(report.profitAfterCommission)} ₸`
                      }
                    />
                  ) : (
                    <KpiCard
                      label={t('finance.cityDirectProfit')}
                      value={
                        cityDirect?.profitAfterDirect == null
                          ? t('finance.unavailable')
                          : `${formatMoney(cityDirect.profitAfterDirect)} ₸`
                      }
                    />
                  )}
                  <KpiCard
                    label={report.cityScoped ? t('finance.cityOpex') : t('finance.otherOpex')}
                    value={opexText(opexKpi)}
                    hint={kpiHint(opexKpi, journalEmpty && !report.expensesComplete ? t('finance.expensesMayBeMissing') : undefined)}
                  />
                  {companyPnl ? (
                    <KpiCard label={t(financeNetLabelKey(netKpi))} value={kpiText(netKpi)} hint={kpiHint(netKpi)} />
                  ) : (
                    <KpiCard
                      label={t('finance.net')}
                      value={t('finance.unavailable')}
                      hint={t('finance.cityOperational')}
                    />
                  )}
                </div>
                <div className="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-3">
                  <KpiCard label={t('finance.orderCount')} value={formatCount(report.recognizedOrderCount)} />
                  <KpiCard label={t('finance.avgCheck')} value={`${formatMoney(report.averageCheck)} ₸`} />
                  {companyPnl ? (
                    <KpiCard label={t('finance.margin')} value={kpiText(marginKpi, true)} hint={kpiHint(marginKpi)} />
                  ) : null}
                </div>
              </Section>

              <Section title={t('finance.profitAndCash')} hint={t('finance.profitAndCashHint')}>
                <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
                  <KpiCard
                    label={t('finance.cashIn')}
                    value={
                      cashIn && cashIn.quality === 'incomplete'
                        ? t('finance.cashInIncomplete')
                        : `${formatMoney(cashIn?.cashIn || 0)} ₸`
                    }
                    hint={
                      cashIn?.inflowsIncomplete
                        ? t('finance.cashInIncompleteHint')
                        : t('finance.cashInLedgerHint')
                    }
                  />
                  <KpiCard
                    label={t('finance.debtCollections')}
                    value={`${formatMoney(cashIn?.verifiedDebtCollections || 0)} ₸`}
                    hint={t('finance.debtCollectionsHint')}
                  />
                  <KpiCard
                    label={t('finance.receivables')}
                    value={`${formatMoney(receivables.unpaidDebtAmount)} ₸`}
                    hint={t('finance.receivablesAsOfNow')}
                  />
                  {companyPnl ? (
                    <KpiCard
                      label={t('finance.sellerPayoutsPeriod')}
                      value={`${formatMoney(report.cashPayouts)} ₸`}
                      hint={t('finance.settlementsHint')}
                    />
                  ) : null}
                  {(cashIn?.unpostedCashConfirmCount || 0) > 0 ? (
                    <KpiCard
                      label={t('finance.unpostedConfirms')}
                      value={`${formatMoney(cashIn?.unpostedCashConfirms || 0)} ₸`}
                      hint={t('finance.unpostedConfirmsHint')}
                    />
                  ) : null}
                </div>
                {cashIn && cashIn.payments.length > 0 ? (
                  <TableScroll className="mt-3 max-h-56">
                    <table className="w-full text-left text-sm">
                      <thead>
                        <tr>
                          <th>{t('finance.payAt')}</th>
                          <th>{t('finance.payOrder')}</th>
                          <th>{t('finance.payAmount')}</th>
                          <th>{t('finance.payRemain')}</th>
                        </tr>
                      </thead>
                      <tbody>
                        {cashIn.payments.map((p, i) => (
                          <tr key={`${p.orderId}-${p.paidAt}-${i}`}>
                            <td>{formatInstantAlmaty(p.paidAt)}</td>
                            <td className="font-mono text-xs">{p.orderNumber || p.orderId.slice(0, 8)}</td>
                            <td>{formatMoney(p.amount)} ₸</td>
                            <td>{p.remainingDebt == null ? '—' : `${formatMoney(p.remainingDebt)} ₸`}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </TableScroll>
                ) : null}
              </Section>

              {companyPnl ? (
                <>
              <Section
                title={t('finance.profitBreakdown')}
                hint={reliability === 'preliminary' ? t('finance.expensesIncomplete') : undefined}
              >
                <div className="min-w-0 space-y-1.5 text-sm">
                  {breakdown.map((row) => {
                    const sign = row.sign === 'minus' ? '−' : row.sign === 'plus' ? '+' : '=';
                    const labelKey = row.key === 'finance.net' ? financeNetLabelKey(row) : row.key;
                    return (
                      <div
                        key={row.key}
                        className="flex min-w-0 flex-col gap-0.5 sm:flex-row sm:items-baseline sm:justify-between sm:gap-3"
                      >
                        <span className="min-w-0 text-slate-600">
                          {sign} {t(labelKey as 'finance.revenue')}
                        </span>
                        <span className="break-words text-right tabular-nums text-slate-900 sm:shrink-0">
                          {breakdownText(row)}
                        </span>
                      </div>
                    );
                  })}
                </div>
              </Section>

              <Section title={t('finance.settlements')} hint={t('finance.settlementsHint')}>
                <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
                  <KpiCard label={t('finance.commissionAccrual')} value={`${formatMoney(report.commissionAccrual)} ₸`} />
                  <KpiCard label={t('finance.commissionReversal')} value={`${formatMoney(report.commissionReversal)} ₸`} />
                  <KpiCard label={t('finance.cashPaid')} value={`${formatMoney(report.cashPayouts)} ₸`} />
                  <KpiCard label={t('finance.cashAdvance')} value={`${formatMoney(report.cashAdvances)} ₸`} />
                  <KpiCard
                    label={t('finance.goodsIssued')}
                    value={`${formatMoney(report.goodsIssueSettlementCredit)} ₸`}
                  />
                  <KpiCard label={t('finance.goodsAdvance')} value={`${formatMoney(report.goodsAdvanceCredit)} ₸`} />
                  <KpiCard label={t('finance.goodsReturns')} value={formatCount(report.goodsReturnCount)} />
                  {liability && liability.sellerOwes > 0 ? (
                    <KpiCard
                      label={t('finance.sellerOwes')}
                      value={`${formatMoney(liability.sellerOwes)} ₸`}
                    />
                  ) : (
                    <KpiCard
                      label={t('finance.liabilityEnd')}
                      value={`${formatMoney(liability?.companyOwes || 0)} ₸`}
                    />
                  )}
                </div>
              </Section>

              <Section title={t('finance.payoutClasses')} hint={t('finance.payoutClassesHint')}>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-3">
                  <KpiCard
                    label={t('finance.payoutLegacy')}
                    value={`${formatMoney(report.sellerPayoutLegacyOpex)} ₸`}
                  />
                  <KpiCard
                    label={t('finance.payoutDuplicate')}
                    value={`${formatMoney(report.sellerPayoutDuplicate)} ₸`}
                  />
                  <KpiCard
                    label={t('finance.payoutUnclassified')}
                    value={`${formatMoney(report.sellerPayoutUnclassified)} ₸`}
                  />
                </div>
                {report.sellerOpeningSetupCount > 0 ? (
                  <p className="mt-3 text-sm text-slate-700">
                    {t('finance.warnOpeningSetupAmount')}: {formatMoney(report.sellerOpeningSetupSigned)} ₸
                  </p>
                ) : null}
                {report.sellerAdjustmentsCount > 0 ? (
                  <p className="mt-3 text-sm text-amber-900">
                    {t('finance.warnAdjustmentsAmount')}: {formatMoney(report.sellerAdjustmentsSigned)} ₸
                  </p>
                ) : null}
              </Section>
                </>
              ) : null}

              <label className="flex items-start gap-3 rounded-2xl border border-slate-200 bg-white p-4 text-sm text-slate-700 shadow-sm">
                <input
                  type="checkbox"
                  className="mt-1"
                  checked={expensesComplete}
                  onChange={(e) => {
                    if (!e.target.checked) {
                      setConfirmedExpensePeriod(null);
                      return;
                    }
                    if (journalEmpty && !window.confirm(t('finance.expensesEmptyConfirm'))) return;
                    setConfirmedExpensePeriod(periodKey);
                  }}
                />
                <span>
                  <span className="font-medium">{t('finance.expensesCompleteLabel')}</span>
                  <span className="mt-1 block text-xs text-slate-500">{t('finance.expensesCompleteHint')}</span>
                </span>
              </label>

              <Section title={t('finance.daily')}>
                {daily.every((d) => d.revenue === 0 && d.operatingExpenses === 0) ? (
                  <p className="py-8 text-center text-sm text-slate-500">{t('finance.empty')}</p>
                ) : (
                  <div className="h-56">
                    <ResponsiveContainer width="100%" height="100%">
                      <LineChart data={daily} margin={{ left: 8, right: 8, top: 8, bottom: 0 }}>
                        <CartesianGrid strokeDasharray="3 3" stroke="#e2e8f0" />
                        <XAxis dataKey="date" tick={{ fontSize: 10, fill: '#64748b' }} />
                        <YAxis tick={{ fontSize: 10, fill: '#64748b' }} />
                        <Tooltip
                          formatter={(value, name) => [
                            `${formatMoney(Number(value ?? 0))} ₸`,
                            name === 'revenue' ? t('finance.revenue') : t('finance.opex'),
                          ]}
                        />
                        <Line type="monotone" dataKey="revenue" stroke="#2563eb" strokeWidth={2} dot={false} />
                        <Line type="monotone" dataKey="operatingExpenses" stroke="#7c3aed" strokeWidth={2} dot={false} />
                      </LineChart>
                    </ResponsiveContainer>
                  </div>
                )}
              </Section>

              <div className="grid grid-cols-1 gap-4 lg:grid-cols-2">
                <Section title={t('finance.categories')}>
                  {report.expensesByCategory.length === 0 ? (
                    <p className="text-sm text-slate-500">{t('finance.emptyExpenses')}</p>
                  ) : (
                    <TableScroll>
                      <table className="w-full min-w-[320px] text-left text-sm">
                        <thead className="text-xs text-slate-500">
                          <tr>
                            <th className="pb-2 font-medium">{t('finance.category')}</th>
                            <th className="pb-2 text-right font-medium">{t('common.amount')}</th>
                          </tr>
                        </thead>
                        <tbody className="divide-y divide-slate-100">
                          {report.expensesByCategory.map((row) => (
                            <tr key={row.category}>
                              <td className="py-2">{catLabel(row.category)}</td>
                              <td className="py-2 text-right tabular-nums">{formatMoney(row.amount)} ₸</td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </TableScroll>
                  )}
                </Section>

                <Section
                  title={t('finance.cargoTitle')}
                  hint={t(report.wacStatus === 'active' ? 'finance.cargoHintWac' : 'finance.cargoHint')}
                >
                  {inbound.hasLotDetail ? (
                    <div className="space-y-2 text-sm">
                      <div className="flex justify-between gap-3">
                        <span className="text-slate-600">{t('finance.cargoInCogs')}</span>
                        <span className="tabular-nums">{formatMoney(inbound.cargoInCogs)} ₸</span>
                      </div>
                      <div className="flex justify-between gap-3">
                        <span className="text-slate-600">{t('finance.dutyInCogs')}</span>
                        <span className="tabular-nums">{formatMoney(inbound.dutyInCogs)} ₸</span>
                      </div>
                      {inbound.otherInCogs ? (
                        <div className="flex justify-between gap-3">
                          <span className="text-slate-600">{t('finance.otherInCogs')}</span>
                          <span className="tabular-nums">{formatMoney(inbound.otherInCogs)} ₸</span>
                        </div>
                      ) : null}
                      <p className="text-xs text-slate-500">
                        {t('finance.inboundLots')}: {inbound.receivedLotCount}
                      </p>
                    </div>
                  ) : (
                    <p className="text-sm text-slate-700">{t('finance.noInboundDetail')}</p>
                  )}
                  <div className="mt-3 border-t border-slate-100 pt-3">
                    <p className="text-xs text-slate-500">{t('finance.cargoPeriodOpex')}</p>
                    <p className="text-lg font-semibold tabular-nums text-slate-900">
                      {formatMoney(report.cargoCustomsExpenses)} ₸
                    </p>
                  </div>
                </Section>
              </div>

              {report.wacStatus === 'active' ? (
                <Section title={t('finance.wacInventoryTitle')} hint={t('finance.wacInventoryHint')}>
                  <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
                    <KpiCard
                      label={t('finance.wacPurchases')}
                      value={`${formatMoney(report.purchaseInventoryValue)} ₸`}
                      hint={t('finance.wacPurchasesNotCogs')}
                    />
                    <KpiCard
                      label={t('finance.wacAdjustUp')}
                      value={`${formatMoney(report.stockAdjustWriteUp)} ₸`}
                      hint={t('finance.wacAdjustNotIncome')}
                    />
                    <KpiCard
                      label={t('finance.wacAdjustDown')}
                      value={`${formatMoney(report.stockAdjustWriteDown)} ₸`}
                    />
                    <KpiCard
                      label={t('finance.trueUpInventoryDelta')}
                      value={`${formatMoney(report.stockTrueUpInventory)} ₸`}
                      hint={t('finance.wacTrueUpPool')}
                    />
                    <KpiCard
                      label={t('finance.trueUpSoldDelta')}
                      value={`${formatMoney(report.stockTrueUpSoldCogs)} ₸`}
                      hint={t('finance.wacTrueUpCatchUp')}
                    />
                  </div>
                  {report.warnings.includes('wac_true_up_later_purchase') ? (
                    <p className="mt-3 text-sm text-amber-900">{t('finance.wacTrueUpLaterPurchase')}</p>
                  ) : null}
                </Section>
              ) : null}

              <Section title={t('finance.companyTitle')} hint={t('finance.companyHint')}>
                {companyExpenses.filter((row) => row.category !== FINANCE_CARGO_CUSTOMS_CATEGORY).length === 0 ? (
                  <p className="text-sm text-slate-500">{t('finance.emptyExpenses')}</p>
                ) : (
                  <ul className="divide-y divide-slate-100 text-sm">
                    {companyExpenses
                      .filter((row) => row.category !== FINANCE_CARGO_CUSTOMS_CATEGORY)
                      .map((row) => (
                      <li key={String(row.id)} className="flex justify-between gap-3 py-2">
                        <span className="truncate text-slate-700">
                          {formatYmdDmy(String(row.expense_date).slice(0, 10))} · {catLabel(String(row.category))}
                          {row.comment ? ` · ${row.comment}` : ''}
                        </span>
                        <span className="shrink-0 tabular-nums">{formatMoney(Number(row.amount))} ₸</span>
                      </li>
                    ))}
                  </ul>
                )}
              </Section>

              <Section
                title={t('finance.byCity')}
                hint={report.wacStatus === 'active' ? t('finance.companyStockExcluded') : undefined}
              >
                {report.cityRows.length === 0 ? (
                  <p className="text-sm text-slate-500">{t('finance.empty')}</p>
                ) : (
                  <TableScroll>
                    <table className="w-full min-w-[520px] text-left text-sm">
                      <thead className="text-xs text-slate-500">
                        <tr>
                          <th className="pb-2 font-medium">{t('common.city')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.revenue')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.cityCogs')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.cityCommission')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.cityOpex')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.cityDirectProfit')}</th>
                          <th className="pb-2 text-right font-medium" title={t('finance.cityNetHint')}>
                            {t('finance.cityNet')}
                          </th>
                        </tr>
                      </thead>
                      <tbody className="divide-y divide-slate-100">
                        {report.cityRows.map((row) => (
                          <tr key={row.cityId}>
                            <td className="py-2">{row.cityName}</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(row.revenue)} ₸</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(row.cogsKnown)} ₸</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(row.cityCommissionAccrual)} ₸</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(row.cityOperatingExpenses)} ₸</td>
                            <td className="py-2 text-right tabular-nums">
                              {row.profitAfterDirect == null
                                ? t('finance.unavailable')
                                : `${formatMoney(row.profitAfterDirect)} ₸`}
                            </td>
                            <td className="py-2 text-right tabular-nums">
                              {row.estimatedNetProfit == null
                                ? t('finance.unavailable')
                                : `${formatMoney(row.estimatedNetProfit)} ₸`}
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </TableScroll>
                )}
              </Section>

              <Section title={t('finance.bySeller')} hint={t('finance.bySellerHint')}>
                <div className="mb-3 flex flex-wrap gap-2">
                  {(
                    [
                      ['gross', 'finance.sortGross'],
                      ['revenue', 'finance.sortRevenue'],
                      ['orders', 'finance.sortOrders'],
                      ['margin', 'finance.sortMargin'],
                    ] as const
                  ).map(([id, labelKey]) => (
                    <button
                      key={id}
                      type="button"
                      onClick={() => setSellerSort(id)}
                      className={`rounded-lg px-3 py-1.5 text-sm ${
                        sellerSort === id ? 'bg-slate-900 text-white' : 'bg-slate-100 text-slate-700'
                      }`}
                    >
                      {t(labelKey)}
                    </button>
                  ))}
                </div>
                {sellerRows.length === 0 ? (
                  <p className="text-sm text-slate-500">{t('finance.empty')}</p>
                ) : (
                  <TableScroll>
                    <table className="w-full min-w-[640px] text-left text-sm">
                      <thead className="text-xs text-slate-500">
                        <tr>
                          <th className="pb-2 font-medium">{t('admin.seller')}</th>
                          <th className="pb-2 font-medium">{t('common.city')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.orderCount')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.revenue')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.sellerCogs')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.sellerGross')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.sellerMargin')}</th>
                        </tr>
                      </thead>
                      <tbody className="divide-y divide-slate-100">
                        {sellerRows.map((row) => (
                          <tr key={row.key}>
                            <td className="py-2">{row.sellerName}</td>
                            <td className="py-2">{row.cityName}</td>
                            <td className="py-2 text-right tabular-nums">{formatCount(row.orderCount)}</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(row.revenue)} ₸</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(row.cogsKnown)} ₸</td>
                            <td className="py-2 text-right tabular-nums">
                              {row.estimatedGrossProfit == null
                                ? t('finance.unavailable')
                                : `${formatMoney(row.estimatedGrossProfit)} ₸`}
                            </td>
                            <td className="py-2 text-right tabular-nums">
                              {row.grossMarginPct == null ? t('finance.unavailable') : `${row.grossMarginPct.toFixed(1)}%`}
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </TableScroll>
                )}
              </Section>

              <Section title={t('finance.byProduct')}>
                {productRows.length === 0 ? (
                  <p className="text-sm text-slate-500">{t('finance.empty')}</p>
                ) : (
                  <TableScroll>
                    <table className="w-full min-w-[520px] text-left text-sm">
                      <thead className="text-xs text-slate-500">
                        <tr>
                          <th className="pb-2 font-medium">{t('common.product')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.qtySold')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.qtyGift')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.revenue')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.cityProfit')}</th>
                        </tr>
                      </thead>
                      <tbody className="divide-y divide-slate-100">
                        {productRows.map((row) => (
                          <tr key={row.productId}>
                            <td className="py-2">{row.name}</td>
                            <td className="py-2 text-right tabular-nums">{row.qtySold}</td>
                            <td className="py-2 text-right tabular-nums">{row.qtyGift}</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(row.revenue)} ₸</td>
                            <td className="py-2 text-right tabular-nums">
                              {row.estimatedGrossProfit == null
                                ? t('finance.unavailable')
                                : `${formatMoney(row.estimatedGrossProfit)} ₸`}
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </TableScroll>
                )}
              </Section>

              <Section title={t('finance.adsTitle')} hint={t('finance.adsHint')}>
                {adsRows.length === 0 ? (
                  <p className="text-sm text-slate-500">{t('finance.emptyExpenses')}</p>
                ) : (
                  <TableScroll>
                    <table className="w-full min-w-[560px] text-left text-sm">
                      <thead className="text-xs text-slate-500">
                        <tr>
                          <th className="pb-2 font-medium">{t('finance.campaign')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.adsBudget')}</th>
                          <th className="pb-2 text-right font-medium">{t('finance.adsSalesWindow')}</th>
                          <th className="pb-2 font-medium">{t('finance.adsUnattributed')}</th>
                        </tr>
                      </thead>
                      <tbody className="divide-y divide-slate-100">
                        {adsRows.map((row) => (
                          <tr key={row.expenseId}>
                            <td className="py-2">{row.campaignName || '—'}</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(row.budget)} ₸</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(row.salesInWindow)} ₸</td>
                            <td className="py-2 text-xs text-slate-500">
                              {row.roiReliable ? t('finance.adsUnattributed') : t('finance.adsUnreliable')}
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </TableScroll>
                )}
              </Section>

              <Section title={editingId ? t('finance.editExpense') : t('finance.addExpense')}>
                <div className="grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-3">
                  <label className="text-sm text-slate-600">
                    {t('common.date')}
                    <input
                      type="date"
                      className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2"
                      value={form.date}
                      onChange={(e) => setForm({ ...form, date: e.target.value })}
                    />
                  </label>
                  <label className="text-sm text-slate-600">
                    {t('finance.category')}
                    <select
                      className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2"
                      value={form.category}
                      onChange={(e) => setForm({ ...form, category: e.target.value })}
                    >
                      {FINANCE_EXPENSE_CATEGORIES.map((code) => (
                        <option key={code} value={code}>
                          {catLabel(code)}
                        </option>
                      ))}
                    </select>
                  </label>
                  <label className="text-sm text-slate-600">
                    {t('finance.amountTenge')}
                    <input
                      data-finance-amount
                      type="number"
                      min="0.01"
                      step="0.01"
                      className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2"
                      value={form.amount}
                      onChange={(e) => setForm({ ...form, amount: e.target.value })}
                    />
                  </label>
                  <label className="text-sm text-slate-600">
                    {t('common.city')}
                    <select
                      className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2"
                      value={form.cityId}
                      onChange={(e) => setForm({ ...form, cityId: e.target.value })}
                    >
                      <option value="">{t('finance.companyCity')}</option>
                      {cities.map((c) => (
                        <option key={c.id} value={c.id}>
                          {c.name}
                        </option>
                      ))}
                    </select>
                  </label>
                  <label className="text-sm text-slate-600">
                    {t('finance.paidAt')}
                    <input
                      type="date"
                      className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2"
                      value={form.paidAt}
                      onChange={(e) => setForm({ ...form, paidAt: e.target.value })}
                    />
                  </label>
                  <label className="text-sm text-slate-600">
                    {t('finance.periodStart')}
                    <input
                      type="date"
                      className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2"
                      value={form.periodStart}
                      onChange={(e) => setForm({ ...form, periodStart: e.target.value })}
                    />
                  </label>
                  <label className="text-sm text-slate-600">
                    {t('finance.periodEnd')}
                    <input
                      type="date"
                      className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2"
                      value={form.periodEnd}
                      onChange={(e) => setForm({ ...form, periodEnd: e.target.value })}
                    />
                  </label>
                  <label className="text-sm text-slate-600">
                    {t('finance.campaign')}
                    <input
                      className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2"
                      value={form.campaign}
                      onChange={(e) => setForm({ ...form, campaign: e.target.value })}
                    />
                  </label>
                  <label className="flex items-center gap-2 text-sm text-slate-600">
                    <input
                      type="checkbox"
                      checked={form.recurring}
                      onChange={(e) => setForm({ ...form, recurring: e.target.checked })}
                    />
                    {t('finance.recurring')}
                  </label>
                  <label className="text-sm text-slate-600 sm:col-span-2">
                    {t('finance.comment')}
                    <input
                      className="mt-1 w-full rounded-lg border border-slate-200 px-3 py-2"
                      value={form.comment}
                      onChange={(e) => setForm({ ...form, comment: e.target.value })}
                    />
                  </label>
                </div>
                {formError ? <p className="mt-3 text-sm text-red-600">{formError}</p> : null}
                <div className="mt-4 flex flex-wrap gap-2">
                  <button
                    type="button"
                    disabled={saving}
                    onClick={() => void submitExpense()}
                    className="rounded-lg bg-blue-600 px-4 py-2 text-sm font-medium text-white disabled:opacity-50"
                  >
                    {saving ? t('finance.saving') : t('finance.save')}
                  </button>
                  {editingId ? (
                    <button
                      type="button"
                      disabled={saving}
                      onClick={() => resetForm()}
                      className="rounded-lg bg-slate-100 px-4 py-2 text-sm font-medium text-slate-700"
                    >
                      {t('common.cancel')}
                    </button>
                  ) : null}
                </div>
              </Section>

              <Section title={t('finance.journal')}>
                {journal.length === 0 ? (
                  <p className="text-sm text-slate-500">{t('finance.emptyExpenses')}</p>
                ) : (
                  <TableScroll>
                    <table className="w-full min-w-[640px] text-left text-sm">
                      <thead className="text-xs text-slate-500">
                        <tr>
                          <th className="pb-2 font-medium">{t('common.date')}</th>
                          <th className="pb-2 font-medium">{t('finance.category')}</th>
                          <th className="pb-2 font-medium">{t('common.city')}</th>
                          <th className="pb-2 text-right font-medium">{t('common.amount')}</th>
                          <th className="pb-2 font-medium">{t('admin.actions')}</th>
                        </tr>
                      </thead>
                      <tbody className="divide-y divide-slate-100">
                        {journal.map((row) => (
                          <tr key={String(row.id)}>
                            <td className="py-2 tabular-nums">{String(row.expense_date).slice(0, 10)}</td>
                            <td className="py-2">{catLabel(String(row.category))}</td>
                            <td className="py-2">{cityName(row.city_id)}</td>
                            <td className="py-2 text-right tabular-nums">{formatMoney(Number(row.amount))} ₸</td>
                            <td className="py-2">
                              <div className="flex flex-wrap gap-2">
                                <button
                                  type="button"
                                  className="text-xs font-medium text-blue-700"
                                  onClick={() => startEdit(row)}
                                >
                                  {t('finance.editExpense')}
                                </button>
                                <button
                                  type="button"
                                  className="text-xs font-medium text-rose-700"
                                  disabled={saving}
                                  onClick={() => row.id && void removeExpense(row.id)}
                                >
                                  {t('finance.delete')}
                                </button>
                                <button
                                  type="button"
                                  className="text-xs font-medium text-slate-600"
                                  onClick={() => row.id && void openHistory(row.id)}
                                >
                                  {t('finance.history')}
                                </button>
                              </div>
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </TableScroll>
                )}
                {historyId ? (
                  <div className="mt-4 rounded-xl border border-slate-100 bg-slate-50 p-3 text-sm">
                    <div className="mb-2 flex items-center justify-between">
                      <p className="font-medium text-slate-800">{t('finance.history')}</p>
                      <button type="button" className="text-xs text-slate-500" onClick={() => setHistoryId(null)}>
                        {t('common.close')}
                      </button>
                    </div>
                    {historyError ? <p className="text-red-600">{historyError}</p> : null}
                    {historyRows && historyRows.length === 0 ? (
                      <p className="text-slate-500">{t('admin.historyEmpty')}</p>
                    ) : null}
                    <ul className="space-y-2">
                      {(historyRows || []).map((ev) => (
                        <li key={String(ev.id)} className="text-xs text-slate-600">
                          <span className="font-medium text-slate-800">
                            {t(`finance.event.${ev.action || 'update'}` as 'finance.event.update')}
                          </span>{' '}
                          · {ev.created_at ? formatInstantAlmaty(ev.created_at) : ''}
                        </li>
                      ))}
                    </ul>
                  </div>
                ) : null}
              </Section>
            </div>
          ) : (
            <p className="rounded-2xl border border-slate-200 bg-white p-4 text-sm text-slate-500">{t('finance.empty')}</p>
          )}

          <div className="mt-4 overflow-hidden rounded-2xl border border-amber-200 bg-amber-50/70 shadow-sm">
            <div className="border-b border-amber-100 px-4 py-3">
              <h2 className="text-sm font-semibold text-amber-950">{t('finance.receivables')}</h2>
              <p className="mt-1 text-xs font-medium text-amber-800">{t('finance.receivablesAsOfNow')}</p>
              <p className="mt-1 text-xs text-amber-800/80">{t('finance.receivablesHint')}</p>
            </div>
            <div className="p-4">
              {debtLoading ? (
                <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
                  {[0, 1, 2, 3].map((i) => (
                    <div key={i} className="h-24 animate-pulse rounded-2xl border border-amber-100 bg-white/80" />
                  ))}
                </div>
              ) : debtError ? (
                <p className="text-sm text-red-700">
                  {t('finance.receivablesError')}: {financeErrorCopy(debtError, t)}
                </p>
              ) : (
                <div className="space-y-4">
                  {debtTruncated ? (
                    <p className="text-sm text-amber-900">{t('finance.receivablesTruncated')}</p>
                  ) : null}
                  <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
                    <KpiCard
                      label={t('stats.unpaidDebts')}
                      value={`${formatMoney(receivables.unpaidDebtAmount)} ₸`}
                      hint={t('finance.receivablesAsOfNow')}
                    />
                    <KpiCard
                      label={t('stats.unpaidDebtOrders')}
                      value={formatCount(receivables.unpaidDebtOrders)}
                    />
                    {receivables.overdueAvailable ? (
                      <>
                        <KpiCard
                          label={t('stats.overdueDebts')}
                          value={`${formatMoney(receivables.overdueDebtAmount || 0)} ₸`}
                        />
                        <KpiCard
                          label={t('stats.overdueDebtOrders')}
                          value={formatCount(receivables.overdueDebtOrders || 0)}
                        />
                      </>
                    ) : (
                      <div className="col-span-2 rounded-2xl border border-amber-100 bg-white/80 p-4 text-sm text-amber-900">
                        {t('stats.overdueUnavailable')}
                      </div>
                    )}
                  </div>
                  {receivables.unpaidDebtBySellerCity.length === 0 ? (
                    <p className="text-sm text-amber-900">{t('finance.receivablesEmpty')}</p>
                  ) : (
                    <TableScroll className="rounded-2xl border border-amber-100 bg-white">
                      <table className="w-full min-w-[520px] text-left text-sm">
                        <thead className="text-xs text-slate-500">
                          <tr>
                            <th className="px-3 pb-2 pt-3 font-medium">{t('admin.seller')}</th>
                            <th className="px-3 pb-2 pt-3 font-medium">{t('common.city')}</th>
                            <th className="px-3 pb-2 pt-3 text-right font-medium">{t('stats.unpaidDebtOrders')}</th>
                            <th className="px-3 pb-2 pt-3 text-right font-medium">{t('stats.unpaidDebts')}</th>
                            <th className="px-3 pb-2 pt-3 text-right font-medium">{t('finance.overdueAmount')}</th>
                          </tr>
                        </thead>
                        <tbody className="divide-y divide-slate-100">
                          {receivables.unpaidDebtBySellerCity.map((row) => (
                            <tr key={row.key}>
                              <td className="px-3 py-2">{row.sellerName}</td>
                              <td className="px-3 py-2">{row.cityName}</td>
                              <td className="px-3 py-2 text-right tabular-nums">{formatCount(row.orderCount)}</td>
                              <td className="px-3 py-2 text-right tabular-nums">{formatMoney(row.amount)} ₸</td>
                              <td className="px-3 py-2 text-right tabular-nums">
                                {receivables.overdueAvailable
                                  ? `${formatMoney(row.overdueAmount)} ₸`
                                  : t('finance.unavailable')}
                              </td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </TableScroll>
                  )}
                </div>
              )}
            </div>
          </div>
        </div>
      </div>
    </Protected>
  );
}
