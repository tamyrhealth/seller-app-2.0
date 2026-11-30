import { appendFileSync, mkdirSync } from 'fs';
import { join } from 'path';

export type ModelUsage = {
  input_tokens: number;
  output_tokens: number;
  cached_input_tokens: number;
  reasoning_tokens: number;
};

type Rate = { input: number; output: number; cached: number };

/** USD per 1M tokens, OpenAI Standard (Nov 2026). */
const RATES: Record<string, Rate> = {
  'gpt-4o-mini': { input: 0.15, output: 0.6, cached: 0.075 },
  'gpt-5.5': { input: 5, output: 30, cached: 0.5 },
  'gpt-5.4-mini': { input: 0.75, output: 4.5, cached: 0.075 },
  'gpt-5-mini': { input: 0.25, output: 2, cached: 0.025 },
  'gpt-5': { input: 1.25, output: 10, cached: 0.125 },
};

function rateFor(model: string): Rate {
  const keys = Object.keys(RATES).sort((a, b) => b.length - a.length);
  const key = keys.find((k) => model === k || model.startsWith(`${k}-`));
  return key ? RATES[key] : { input: 0, output: 0, cached: 0 };
}

export function estimateUsd(model: string, usage: ModelUsage): number | null {
  const rate = rateFor(model);
  if (!rate.input && !rate.output) return null;
  const billedIn = Math.max(0, usage.input_tokens - usage.cached_input_tokens);
  return (
    (billedIn * rate.input + usage.cached_input_tokens * rate.cached + usage.output_tokens * rate.output) / 1_000_000
  );
}

export function usageFromResponse(response: {
  usage?: {
    input_tokens?: number | null;
    output_tokens?: number | null;
    input_tokens_details?: { cached_tokens?: number | null } | null;
    output_tokens_details?: { reasoning_tokens?: number | null } | null;
  } | null;
}): ModelUsage {
  const u = response.usage;
  return {
    input_tokens: Number(u?.input_tokens || 0),
    output_tokens: Number(u?.output_tokens || 0),
    cached_input_tokens: Number(u?.input_tokens_details?.cached_tokens || 0),
    reasoning_tokens: Number(u?.output_tokens_details?.reasoning_tokens || 0),
  };
}

export function recordInvoiceParseUsage(input: {
  model: string;
  usage: ModelUsage;
  ok: boolean;
  source: string;
}): void {
  const usd = estimateUsd(input.model, input.usage);
  const row = {
    ts: new Date().toISOString(),
    source: input.source,
    model: input.model,
    ok: input.ok,
    input_tokens: input.usage.input_tokens,
    output_tokens: input.usage.output_tokens,
    cached_input_tokens: input.usage.cached_input_tokens,
    reasoning_tokens: input.usage.reasoning_tokens,
    usd_estimate: usd,
  };
  const dir = join(process.cwd(), 'tmp');
  mkdirSync(dir, { recursive: true });
  appendFileSync(join(dir, 'openai-invoice-usage.jsonl'), `${JSON.stringify(row)}\n`, 'utf8');
}
