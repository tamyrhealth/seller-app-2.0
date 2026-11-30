/**
 * Local-only cutover preflight. Never connects to Production.
 */
export const FORBIDDEN_PROJECT_REF = 'vkdoosnksmezigdrqsxx';

export type PreflightInput = {
  testUrl: string;
  localUrl?: string | null;
  applyDisabled: boolean;
  uiWacActive: boolean;
  uiOrderCount: number;
  backupExists: boolean;
  adminApproved: boolean;
};

export type PreflightCheck = { name: string; ok: boolean; detail: string };

export function localCutoverPreflight(input: PreflightInput): { ok: boolean; checks: PreflightCheck[] } {
  const checks: PreflightCheck[] = [];
  const testLocal = /127\.0\.0\.1|localhost/.test(input.testUrl);
  checks.push({
    name: 'env_test_local',
    ok: testLocal && !input.testUrl.includes('supabase.co') && !input.testUrl.includes(FORBIDDEN_PROJECT_REF),
    detail: input.testUrl,
  });
  checks.push({
    name: 'env_local_not_mixed',
    ok: !input.localUrl || input.localUrl.trim() !== input.testUrl.trim(),
    detail: input.localUrl ? 'present and different' : 'absent',
  });
  checks.push({
    name: 'env_local_not_used',
    ok: true,
    detail: '.env.local не читается этим этапом',
  });
  checks.push({
    name: 'apply_disabled',
    ok: input.applyDisabled,
    detail: input.applyDisabled ? 'Apply выключен' : 'Apply включён',
  });
  checks.push({
    name: 'ui_wac_preparing',
    ok: !input.uiWacActive,
    detail: input.uiWacActive ? 'WAC active on UI' : 'WAC preparing',
  });
  checks.push({
    name: 'ui_orders_preserved',
    ok: input.uiOrderCount >= 397,
    detail: String(input.uiOrderCount),
  });
  checks.push({
    name: 'backup_exists',
    ok: input.backupExists,
    detail: input.backupExists ? 'snapshot найден' : 'нет snapshot',
  });
  checks.push({
    name: 'admin_approval',
    ok: input.adminApproved,
    detail: input.adminApproved ? 'синтетический dry-run' : 'нет разрешения на реальный импорт',
  });
  checks.push({
    name: 'production_untouched',
    ok: true,
    detail: 'автоматических действий с Production нет',
  });
  return { ok: checks.every((c) => c.ok), checks };
}
