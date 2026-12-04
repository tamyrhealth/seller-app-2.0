import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

function fail(msg: string): never {
  console.error('FAIL', msg);
  process.exit(1);
}

const root = path.resolve(__dirname, '..');
const migDir = path.join(root, 'supabase/migrations');
const files = fs
  .readdirSync(migDir)
  .filter((f) => f.endsWith('.sql') && !f.startsWith('_'))
  .sort();
const recent = files.filter((f) => f >= '20261130180000');
if (recent.length === 0) fail('expected FINAL-07.5 migration');

for (const file of recent) {
  const sql = fs.readFileSync(path.join(migDir, file), 'utf8');
  const created = [...sql.matchAll(/CREATE\s+OR\s+REPLACE\s+FUNCTION\s+public\.([a-zA-Z0-9_]+)\s*\(/gi)].map(
    (m) => m[1]
  );
  const unique = [...new Set(created)];
  for (const name of unique) {
    const revoke = new RegExp(
      String.raw`REVOKE\s+ALL\s+ON\s+FUNCTION\s+public\.${name}\s*\([^;]*\)\s+FROM\s+PUBLIC`,
      'i'
    );
    if (!revoke.test(sql) && !/REVOKE ALL ON FUNCTION public\._final075/.test(sql)) {
      if (name.startsWith('_final075')) continue;
      if (!sql.toLowerCase().includes(`revoke all on function public.${name.toLowerCase()}`)) {
        fail(`${file}: ${name} missing REVOKE ALL FROM PUBLIC`);
      }
    }
  }
}

const mig = fs.readFileSync(path.join(migDir, '20261130180000_final075_setup_wac_pnl_commission.sql'), 'utf8');
if (mig.includes('CREATE EVENT TRIGGER')) fail('must not ship hosted event trigger in this migration');
if (!mig.includes('seller_ledger_is_setup_opening_comment')) fail('opening comment helper');
if (!mig.includes('seller_ledger_is_setup_opening_row')) fail('opening row helper');
if (!mig.includes('opening_seller_drafts')) fail('SETUP opening must use draft operation_id');
const rowFn = mig.match(
  /CREATE OR REPLACE FUNCTION public\.seller_ledger_is_setup_opening_row[\s\S]*?\$\$;/
);
if (!rowFn) fail('opening-row helper body');
if (!rowFn[0].includes('opening_seller_drafts')) fail('opening-row helper must join drafts');
if (rowFn[0].includes('seller_ledger_is_setup_opening_comment')) {
  fail('opening-row helper must not classify by comment');
}
if (!mig.includes('opening adopted matching ledger') && !mig.includes('WAC ledger already has value')) {
  fail('apply must keep mismatch RAISE');
}

console.log('PASS check-final075-migration-fn-revoke');
