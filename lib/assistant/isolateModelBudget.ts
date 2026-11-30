/** In-process cap for E2E/LAN test Next only. Never a production session quota. */
export const ISOLATE_MODEL_CALL_LIMIT = 150;

export class IsolateModelLimitError extends Error {
  constructor() {
    super('isolate_model_limit');
    this.name = 'IsolateModelLimitError';
  }
}

let used = 0;

export function isolateModelCallLimit(): number {
  const raw = Number(process.env.ASSISTANT_ISOLATE_MODEL_LIMIT || '');
  if (Number.isFinite(raw) && raw > 0) return Math.floor(raw);
  if (process.env.LAN_OPS_E2E_WEB === '1') return ISOLATE_MODEL_CALL_LIMIT;
  return 0;
}

export function isolateModelCallsUsed(): number {
  return used;
}

export function consumeIsolateModelCall(): void {
  const limit = isolateModelCallLimit();
  if (limit <= 0) return;
  if (used >= limit) {
    throw new IsolateModelLimitError();
  }
  used += 1;
}
