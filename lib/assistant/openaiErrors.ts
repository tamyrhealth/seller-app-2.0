import { IsolateModelLimitError } from '@/lib/assistant/isolateModelBudget';

export type ClassifiedOpenAiError = {
  http: number;
  code: string;
  message: string;
  retryable: boolean;
};

export function safeOpenAiErrorDetail(err: unknown): string {
  const anyErr = err as { cause?: { code?: string; message?: string }; code?: string; message?: string };
  const parts = [anyErr?.cause?.code, anyErr?.code, anyErr?.cause?.message, anyErr?.message]
    .filter(Boolean)
    .map((part) => redactSecrets(String(part)));
  return parts.join(' ').slice(0, 160);
}

function redactSecrets(text: string): string {
  return text
    .replace(/sk-[a-zA-Z0-9_-]+/gi, '[redacted]')
    .replace(/Bearer\s+\S+/gi, 'Bearer [redacted]');
}

function blobOf(err: unknown): { status: number; apiCode: string; raw: string } {
  const anyErr = err as {
    status?: number;
    code?: string;
    message?: string;
    error?: { code?: string; type?: string; message?: string };
    cause?: { code?: string; message?: string };
  };
  const status = Number(anyErr?.status || 0) || 0;
  const apiCode = String(
    anyErr?.cause?.code || anyErr?.code || anyErr?.error?.code || anyErr?.error?.type || ''
  );
  const raw = redactSecrets(
    [anyErr?.message, anyErr?.error?.message, anyErr?.cause?.message, apiCode].filter(Boolean).join(' ')
  );
  return { status, apiCode, raw };
}

export function classifyOpenAiError(err: unknown): ClassifiedOpenAiError {
  if (err instanceof IsolateModelLimitError) {
    return {
      http: 429,
      code: 'isolate_model_limit',
      message:
        'Лимит тестовой сессии: не больше 30 обращений к модели. Перезапустите isolate Next, чтобы сбросить счётчик.',
      retryable: false,
    };
  }

  const { status, apiCode, raw } = blobOf(err);
  const blob = `${raw} ${status} ${apiCode}`.toLowerCase();

  if (status === 401 || /invalid_api_key|incorrect api key|unauthorized/.test(blob)) {
    return {
      http: 401,
      code: 'openai_auth',
      message: 'OpenAI отклонил ключ (401). Проверьте ключ в PowerShell и перезапустите isolate Next.',
      retryable: false,
    };
  }
  if (status === 403 || /permission|forbidden/.test(blob)) {
    return {
      http: 403,
      code: 'openai_forbidden',
      message: 'OpenAI запретил запрос (403). У ключа нет доступа к этой модели.',
      retryable: false,
    };
  }
  if (/insufficient_quota|quota.?exceeded|billing/.test(blob)) {
    return {
      http: 429,
      code: 'openai_quota',
      message: 'Квота OpenAI исчерпана. Пополните баланс в кабинете OpenAI — обойти лимит нельзя.',
      retryable: false,
    };
  }
  if (status === 429 || /rate limit/.test(blob)) {
    return {
      http: 429,
      code: 'openai_rate',
      message: 'Слишком много запросов к OpenAI (429). Подождите и нажмите «Повторить».',
      retryable: true,
    };
  }
  if (/model_not_found|does not exist|invalid model|unknown model/.test(blob)) {
    return {
      http: 400,
      code: 'openai_model',
      message: 'Модель OpenAI недоступна для этого ключа. Смените OPENAI_MODEL или выберите доступную модель.',
      retryable: false,
    };
  }
  if (/isolate_model_limit/.test(blob)) {
    return {
      http: 429,
      code: 'isolate_model_limit',
      message:
        'Лимит тестовой сессии: не больше 30 обращений к модели. Перезапустите isolate Next, чтобы сбросить счётчик.',
      retryable: false,
    };
  }
  if (/timeout|etimedout|aborted|aborterror|timed out/.test(blob)) {
    return {
      http: 504,
      code: 'timeout',
      message: 'ИИ не ответил вовремя. Сообщение сохранено — нажмите «Повторить запрос к ИИ».',
      retryable: true,
    };
  }
  if (/connection error|fetch failed|enotfound|econnreset|econnrefused|network|socket|cert|ssl|tls/.test(blob)) {
    const hint = /^(E[A-Z]+|ERR_[A-Z0-9_]+)$/.test(apiCode) ? ` (${apiCode})` : '';
    return {
      http: 502,
      code: 'openai_network',
      message: `Нет соединения с OpenAI${hint}. Проверьте интернет до api.openai.com, прокси и антивирус HTTPS, затем нажмите «Повторить».`,
      retryable: true,
    };
  }

  return {
    http: 502,
    code: 'openai_error',
    message: 'ИИ временно недоступен. История не потеряна — нажмите «Повторить запрос к ИИ».',
    retryable: true,
  };
}
