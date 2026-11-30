export const ASSISTANT_USER_MESSAGE_MAX = 4000;
export const ASSISTANT_HISTORY_MESSAGES = 20;
export const ASSISTANT_HISTORY_CHAR_EACH = 1500;
export const ASSISTANT_TOOL_ROUNDS = 6;
export const ASSISTANT_TOOL_RESULT_CHARS = 8000;
export const ASSISTANT_MAX_OUTPUT_TOKENS = 1200;
/** Must stay below the SQL lease (90s) with room for fail() before Vercel kill. */
export const ASSISTANT_LEASE_SECONDS = 90;
export const ASSISTANT_OPENAI_TIMEOUT_MS = 45000;
export const ASSISTANT_REQUEST_DEADLINE_MS = 55000;
export const ASSISTANT_DEFAULT_MODEL = 'gpt-4o-mini';
/** Invoice parser only. Q&A stays on ASSISTANT_DEFAULT_MODEL. Set OPENAI_INVOICE_MODEL=gpt-4o-mini to revert. */
export const ASSISTANT_INVOICE_DEFAULT_MODEL = 'gpt-5.4-mini';
/** Includes reasoning tokens on GPT-5.x; JSON itself is small. */
export const ASSISTANT_INVOICE_MAX_OUTPUT_TOKENS = 2500;
export const ASSISTANT_STOCK_PRODUCT_CAP = 8;
export const ASSISTANT_STOCK_ROW_CAP = 60;
export const ASSISTANT_ORDER_CAP = 12;
/** Max orders loaded for period aggregates; never sent to the model as a list. */
export const ASSISTANT_INFO_ORDER_MAX = 8000;
