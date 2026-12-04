import { readFileSync } from 'fs';
import { join } from 'path';
import { formatChatNumber } from '../lib/chatNumber';
import { isCanceledStatus, orderStatusI18nKey } from '../lib/orderStatus';
import { runExclusive } from '../lib/exclusiveAsync';
import { safeMarkdownUrl } from '../lib/assistant/markdownUrl';

function fail(msg: string): never {
  console.error(msg);
  process.exit(1);
}

const sql = readFileSync(
  join(process.cwd(), 'supabase', 'migrations', '20261103260000_assistant_chat_numbers.sql'),
  'utf8'
);
const runSql = readFileSync(
  join(process.cwd(), 'supabase', 'run_assistant_chat_numbers.sql'),
  'utf8'
);
const verify = readFileSync(
  join(process.cwd(), 'supabase', 'prod', 'post_apply_verify_block511.sql'),
  'utf8'
);
const chatsUi = readFileSync(join(process.cwd(), 'components', 'AssistantChats.tsx'), 'utf8');
const inventoryUi = readFileSync(join(process.cwd(), 'components', 'InventoryBrowse.tsx'), 'utf8');
const ordersUi = readFileSync(join(process.cwd(), 'components', 'OrderBrowse.tsx'), 'utf8');
const managerInv = readFileSync(join(process.cwd(), 'app', 'manager', 'inventory', 'page.tsx'), 'utf8');
const managerOrders = readFileSync(join(process.cwd(), 'app', 'manager', 'orders', 'page.tsx'), 'utf8');
const i18n = readFileSync(join(process.cwd(), 'lib', 'i18n.tsx'), 'utf8');

if (!/^BEGIN;/m.test(sql) || !/^COMMIT;/m.test(sql)) fail('5.1.1 migration must be transactional');
if (!sql.includes('assistant_chats_chat_number_seq')) fail('must use a sequence, not MAX+1');
if (!sql.includes("format_chat_number")) fail('chat number formatter');
if (!sql.includes("open_empty_assistant_chat")) fail('empty-chat RPC required');
if (!sql.includes('pg_advisory_xact_lock')) fail('empty-chat RPC must lock per owner');
if (!sql.includes('assistant_chats_one_empty_per_owner_uidx')) fail('unique empty chat per owner');
if (!sql.includes('Cannot change chat number')) fail('chat_number must be immutable');
if (sql.includes('pg_trigger_depth()')) fail('message insert must not depend on pg_trigger_depth');
if (!sql.includes('GRANT UPDATE (title, archived_at, updated_at)')) {
  fail('authenticated must not have table-level UPDATE including message_count');
}
if (!sql.includes('SET row_security = off')) fail('touch_chat must bypass RLS when incrementing message_count');
if (!sql.includes('VALUES (v_uid, \'Новый диалог\')')) fail('RPC insert must use auth.uid() as owner');
if (!sql.includes('owner_id = v_uid')) fail('RPC must create chats only for auth.uid()');
if (!sql.includes('is_assistant_user()')) fail('RPC must reject sellers');
if (/DELETE\s+FROM\s+public\.assistant_messages/i.test(sql)) fail('must not delete chat history');
if (/DELETE\s+FROM\s+public\.(orders|inventory|profiles|products)/i.test(sql)) {
  fail('must not delete business rows');
}
if (/UPDATE\s+public\.(orders|inventory|profiles|products)\s+SET/i.test(sql)) {
  fail('must not rewrite orders/inventory/profiles/products');
}
if (!runSql.includes('open_empty_assistant_chat')) fail('run SQL must include RPC');
if (!runSql.includes('assistant_chats_one_empty_per_owner_uidx')) fail('run SQL must include unique empty index');
if (runSql.includes('pg_trigger_depth()')) fail('run 5.1.1 SQL must not keep pg_trigger_depth guard');

const hotfix = readFileSync(
  join(process.cwd(), 'supabase', 'migrations', '20261103270000_fix_assistant_message_count_guard.sql'),
  'utf8'
);
const hotfixRun = readFileSync(
  join(process.cwd(), 'supabase', 'run_fix_assistant_message_count_guard.sql'),
  'utf8'
);
if (!/^BEGIN;/m.test(hotfix) || !/^COMMIT;/m.test(hotfix)) fail('hotfix must be transactional');
if (hotfix.includes('pg_trigger_depth()')) fail('hotfix must not use pg_trigger_depth');
if (!hotfix.includes('GRANT UPDATE (title, archived_at, updated_at)')) {
  fail('hotfix must restrict authenticated UPDATE columns');
}
if (!hotfix.includes('SET row_security = off')) fail('hotfix touch_chat must set row_security off');
if (/DELETE\s+FROM\s+public\.assistant_messages/i.test(hotfix)) fail('hotfix must not delete messages');
if (!hotfixRun.includes('GRANT UPDATE (title, archived_at, updated_at)')) fail('run hotfix SQL missing column grants');

const hotfixVerify = readFileSync(
  join(process.cwd(), 'supabase', 'prod', 'post_apply_verify_block511_hotfix.sql'),
  'utf8'
);
const hotfixVerifyBare = hotfixVerify.replace(/--.*$/gm, '').replace(/'[^']*'/g, "''");
if (/^\s*(INSERT|UPDATE|DELETE|TRUNCATE|ALTER|DROP|CREATE)\b/im.test(hotfixVerifyBare)) {
  fail('post_apply_verify_block511_hotfix.sql must be SELECT-only');
}
if (/\bpolname\b/.test(hotfixVerify)) fail('hotfix verify must use policyname, not polname');

const verifyBare = verify.replace(/--.*$/gm, '').replace(/'[^']*'/g, "''");
if (/^\s*(INSERT|UPDATE|DELETE|TRUNCATE|ALTER|DROP|CREATE)\b/im.test(verifyBare)) {
  fail('post_apply_verify_block511.sql must be SELECT-only');
}
if (/\bpolname\b/.test(verify)) fail('pg_policies uses policyname, not polname');
if (!verify.includes('policyname')) fail('verify must list pg_policies.policyname');

if (formatChatNumber(1) !== 'C000001') fail('C000001 formatting');
if (formatChatNumber(12) !== 'C000012') fail('C000012 formatting');
if (formatChatNumber(1000000) !== 'C1000000') fail('wide chat numbers must not truncate');

if (orderStatusI18nKey('confirmed') !== 'orders.status.confirmed') fail('confirmed i18n key');
if (orderStatusI18nKey('canceled') !== 'orders.status.canceled') fail('canceled i18n key');
if (orderStatusI18nKey('cancelled') !== 'orders.status.canceled') fail('cancelled alias');
if (!isCanceledStatus('canceled') || !isCanceledStatus('cancelled')) fail('canceled detector');
if (isCanceledStatus('confirmed')) fail('confirmed is not canceled');

if (!i18n.includes("'orders.status.confirmed': 'Подтверждён'")) fail('RU confirmed');
if (!i18n.includes("'orders.status.canceled': 'Отменён'")) fail('RU canceled');
if (!i18n.includes("'orders.status.confirmed': 'Расталған'")) fail('KZ confirmed');
if (!i18n.includes("'orders.status.canceled': 'Болдырылған'")) fail('KZ canceled');

if (!chatsUi.includes("placeholder=\"Сообщение\"")) fail('message placeholder');
if (!chatsUi.includes('open_empty_assistant_chat')) fail('UI must call empty-chat RPC');
if (!chatsUi.includes('Shift') && !chatsUi.includes('shiftKey')) fail('Shift+Enter newline');
if (!chatsUi.includes('newlineOnEnter')) fail('touch devices must keep Enter as a newline');
if (!chatsUi.includes("enterKeyHint={newlineOnEnter ? 'enter' : 'send'}")) {
  fail('iOS keyboard must not show a send key while typing an invoice');
}
if (!chatsUi.includes('if (newlineOnEnter) return')) fail('mobile Enter must not submit the composer');
if (!chatsUi.includes('aria-label="Отправить"')) fail('send stays on the dedicated button');
const draftCard = readFileSync(join(process.cwd(), 'components', 'AssistantOrderDraftCard.tsx'), 'utf8');
if (!chatsUi.includes('scrollThreadToDraftEditor') || !draftCard.includes('data-draft-editor')) {
  fail('desktop draft editor must remain in the thread');
}
if (!draftCard.includes('MobileFormSheet') || !draftCard.includes('mobileSheet')) {
  fail('mobile draft edit must open a fullscreen sheet, not the inline chat form');
}
if (!chatsUi.includes('app-chat-toolbar') || !chatsUi.includes('app-chat-composer')) {
  fail('chat header and composer must be marked so a form sheet can hide them');
}
if (!chatsUi.includes('el.scrollTop = el.scrollHeight') || !chatsUi.includes('stickToBottomRef')) {
  fail('auto-scroll');
}
if (!chatsUi.includes('justify-end')) fail('user messages on the right');
if (chatsUi.includes('min-h-full flex-col justify-end')) {
  fail('short threads must not be pinned to the bottom with column justify-end');
}
if (!chatsUi.includes('if (accepted)')) fail('composer must clear only after the UI accepted the send');
if (chatsUi.includes('Текст сохранится в истории диалога')) fail('old placeholder must go');
if (chatsUi.includes('ИИ пока не подключён')) fail('offline AI banner must be removed after 5.2.1');
if (!chatsUi.includes('/api/assistant/chat')) fail('UI must call server assistant route');
if (!chatsUi.includes('Повторить запрос к ИИ')) fail('retry control');
if (!chatsUi.includes('ИИ отвечает')) fail('loading state');
if (chatsUi.indexOf('ИИ отвечает') < chatsUi.indexOf('ref={threadRef}')) {
  fail('loading must render as a left-side bubble inside the thread');
}
if (!chatsUi.includes('К новым')) fail('jump-to-latest control');
if (!chatsUi.includes('showJump')) fail('jump button must follow unread-below state');
if (!chatsUi.includes('min-h-0') || !chatsUi.includes('overflow-hidden') || !chatsUi.includes('overflow-y-auto')) {
  fail('chat pane must use a bounded flex height with inner overflow');
}
if (!chatsUi.includes('overscroll-contain')) fail('thread overscroll must stay in the pane');
if (!chatsUi.includes('ResizeObserver')) fail('thread must follow content height without moving the window');
if (chatsUi.includes('data-scroll-persist="assistant-thread"')) {
  fail('thread must not restore a mid-history window scroll snapshot');
}
if (!chatsUi.includes('К диалогам')) fail('mobile back to chat list');
const chatCss = readFileSync(join(process.cwd(), 'app', 'globals.css'), 'utf8');
if (!chatsUi.includes('pb-safe-composer') || !chatCss.includes('env(safe-area-inset-bottom)')) {
  fail('composer must clear the mobile keyboard/home indicator');
}
if (!chatsUi.includes('AssistantOrderDraftCard')) fail('order draft cards stay in the thread');
if (!chatsUi.includes('AssistantTransferDraftCard')) fail('transfer draft cards stay in the thread');
if (!chatsUi.includes('AssistantCancelCard')) fail('cancel cards stay in the thread');
if (!chatsUi.includes('AssistantTransferManageCard')) fail('transfer manage cards stay in the thread');
if (chatsUi.includes('min-h-[360px]')) fail('chat pane must not grow the page with a loose min-height');
if (!chatsUi.includes('runExclusive')) fail('double-click empty chat must be serialized in UI');
if (!chatsUi.includes('AssistantMarkdown')) fail('assistant replies must use shared markdown component');
if (chatsUi.includes('dangerouslySetInnerHTML')) fail('chat UI must not use inner HTML');
if (chatsUi.includes('rehype-raw')) fail('must not parse raw HTML from the model');

const adminAssistant = readFileSync(join(process.cwd(), 'app', 'admin', 'assistant', 'page.tsx'), 'utf8');
const managerAssistant = readFileSync(join(process.cwd(), 'app', 'manager', 'assistant', 'page.tsx'), 'utf8');
if (!adminAssistant.includes('app-shell-chat') || !managerAssistant.includes('app-shell-chat')) {
  fail('assistant pages must lock to the dynamic viewport height');
}
if (!adminAssistant.includes('min-h-0') || !managerAssistant.includes('min-h-0')) {
  fail('assistant pages must pass min-h-0 down to the chat');
}
if (!adminAssistant.includes('overflow-hidden') || !managerAssistant.includes('overflow-hidden')) {
  fail('assistant pages must not scroll the document behind the chat');
}
const css = readFileSync(join(process.cwd(), 'app', 'globals.css'), 'utf8');
if (!css.includes('html:has(.app-shell-chat)')) fail('document must not scroll behind the chat shell');
if (!css.includes('--app-vv-top')) fail('chat shell must follow visualViewport offset for the mobile keyboard');
const stabilityUi = readFileSync(join(process.cwd(), 'components', 'ClientUiStability.tsx'), 'utf8');
if (!stabilityUi.includes('--app-vv-top')) fail('visualViewport offset must update --app-vv-top');
if (!stabilityUi.includes('data-keyboard-open')) fail('must mark keyboard-open for compact chrome');
if (!stabilityUi.includes('isKeyboardOpen')) fail('keyboard detect must use visualViewport helper');
if (!stabilityUi.includes("document.querySelector('.app-shell-chat')")) {
  fail('chat pages must not restore window scroll and jump the document');
}
if (!css.includes("html[data-keyboard-open='1'] .app-kbd-optional")) {
  fail('optional chrome must collapse while the keyboard is open');
}
if (!css.includes("html[data-keyboard-open='1'] .seller-nav-fab")) {
  fail('seller FAB must not cover fields while the keyboard is open');
}
if (!css.includes("html[data-form-sheet='1']") || !css.includes('.mobile-form-sheet')) {
  fail('form sheet must claim visualViewport and hide chat chrome');
}
if (!chatsUi.includes('fitComposer')) fail('composer must auto-grow with visualViewport cap');
if (!css.includes('font-size: 16px')) fail('mobile inputs must stay at 16px to avoid Safari zoom');
if (!css.includes('.app-chat-composer textarea')) fail('composer height must be capped in CSS');
if (!adminAssistant.includes('app-kbd-optional') || !chatsUi.includes('app-kbd-optional')) {
  fail('assistant chrome must opt into keyboard compact mode');
}

const mdUi = readFileSync(join(process.cwd(), 'components', 'AssistantMarkdown.tsx'), 'utf8');
if (!mdUi.includes('react-markdown')) fail('AssistantMarkdown must use react-markdown');
if (!mdUi.includes('remark-gfm')) fail('GFM tables/lists required');
if (mdUi.includes('rehype-raw') || mdUi.includes('dangerouslySetInnerHTML')) fail('unsafe HTML rendering');
if (!mdUi.includes('skipHtml')) fail('HTML in markdown must be skipped');
if (!mdUi.includes('safeMarkdownUrl')) fail('link URLs must be filtered');
if (!mdUi.includes('overflow-x-auto')) fail('tables/code must scroll instead of breaking the bubble');

const pkgJson = readFileSync(join(process.cwd(), 'package.json'), 'utf8');
if (!pkgJson.includes('"react-markdown"') || !pkgJson.includes('"remark-gfm"')) fail('markdown packages missing');

if (safeMarkdownUrl('javascript:alert(1)') !== '') fail('javascript URLs must be blocked');
if (safeMarkdownUrl('data:text/html,x') !== '') fail('data URLs must be blocked');
if (safeMarkdownUrl('https://example.com/a') !== 'https://example.com/a') fail('https links must pass');
if (safeMarkdownUrl('mailto:a@b.c') !== 'mailto:a@b.c') fail('mailto must pass');

if (inventoryUi.includes('cost_price') || managerInv.includes('cost_price')) fail('manager inventory must not read cost_price');
if (inventoryUi.includes('Итого по КЗ') || managerInv.includes('Итого по КЗ')) fail('KZ money total must not appear');
if (/restock|apply_inventory|create_stock_transfer|Корректировка|Приход товара/i.test(inventoryUi + managerInv)) {
  fail('manager inventory must stay read-only');
}

if (/cancel_order|admin_cancel_order|fulfill_preorder|mark_debt_paid/i.test(ordersUi + managerOrders)) {
  fail('manager orders UI must not call mutating RPCs');
}
if (!ordersUi.includes('orders.status.confirmed')) fail('order list must use localized status');
if (!ordersUi.includes('parseOrderNumberQuery')) fail('order number search');

async function main() {
  let emptyOpens = 0;
  async function openEmptyOnce() {
    emptyOpens += 1;
    await new Promise((r) => setTimeout(r, 20));
    return 'same-chat';
  }
  const [a, b, c] = await Promise.all([
    runExclusive('empty-chat-test', openEmptyOnce),
    runExclusive('empty-chat-test', openEmptyOnce),
    runExclusive('empty-chat-test', openEmptyOnce),
  ]);
  if (emptyOpens !== 1) fail(`concurrent empty opens must share one RPC, got ${emptyOpens}`);
  if (a !== 'same-chat' || b !== a || c !== a) fail('exclusive empty-chat results must match');

  const seen = new Set<string>();
  for (let i = 1; i <= 20; i += 1) {
    const n = formatChatNumber(i);
    if (seen.has(n)) fail('chat numbers must be unique');
    seen.add(n);
  }

  console.log('OK');
}

void main();
