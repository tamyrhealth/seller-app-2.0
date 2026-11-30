import { readFileSync } from 'fs';
import { join } from 'path';
import { detectPayment, looksLikeInvoice, paymentLabel } from '../lib/assistant/paymentParse';
import { extractInvoiceCustomer } from '../lib/assistant/customerExtract';
import { resolveInvoiceFromCatalogs, draftChoiceHints, invoiceDateTime } from '../lib/assistant/invoiceResolve';
import { sellerMatchesByPhone } from '../lib/assistant/invoiceSeller';
import {
  hasInvoiceDraftSignals,
  invoiceHeaderSellerName,
  isIncompleteInvoiceWithoutItems,
  labeledInvoiceCity,
  labeledInvoiceSeller,
  looksLikeStockQuestion,
  mergeParsedInvoiceItems,
  peelInvoiceHeaderCity,
  isInvoiceCustomerLine,
  itemLooksLikeLabeledCustomer,
  parseInvoiceItemLine,
  parseInvoiceItemLines,
  sellerFromOrderPhrase,
} from '../lib/assistant/invoiceLines';
import { isUnsupportedChatOperation, normalizeParsedInvoice, type ParsedInvoice } from '../lib/assistant/invoiceParse';
import { resolveProductQuery } from '../lib/assistant/productAliases';
import { isAssistantRole } from '../lib/roles';
import { isBareContactLabel, isContactOrPhoneLine, stripContactDecorators } from '../lib/assistant/invoiceLayout';

function fail(msg: string): never {
  console.error('FAIL', msg);
  process.exit(1);
}

function read(rel: string) {
  return readFileSync(join(process.cwd(), rel), 'utf8');
}

const SAMPLE = `Айгүл 87771234567
2 порошок
Шай 3
09.11.2026
13:45
Төленген`;

function baseParsed(over: Partial<ParsedInvoice> = {}): ParsedInvoice {
  return {
    intent: 'create_order',
    seller_name: '',
    city_name: '',
    customer_name: 'Айгүл',
    payment_raw: 'Төленген',
    is_debt: false,
    is_preorder: true,
    invoice_date: '09.11.2026',
    invoice_time: '13:45',
    pickup_date: '',
    pickup_time: '',
    note: '',
    items: [
      { name: 'порошок', qty: 2, is_gift: false },
      { name: 'Шай', qty: 3, is_gift: false },
    ],
    ...over,
  };
}

const cities = [
  { id: 'c1', name: 'Астана' },
  { id: 'c2', name: 'Алматы' },
];
const uniqueSellers = [{ id: 's1', display_name: 'Айгүл', city_id: 'c1' }];
const twinSellers = [
  { id: 's1', display_name: 'Айгүл', city_id: 'c1' },
  { id: 's3', display_name: 'Айгуль', city_id: 'c2' },
];
const otherSellers = [
  { id: 's2', display_name: 'Марат', city_id: 'c2' },
  { id: 's4', display_name: 'Zhanarys', city_id: 'c1' },
];
const products = [
  { id: 'p-tea', name: 'ШАЙ ОРГ 500г', unit: 'g', price_retail: 800, is_active: true },
  { id: 'p-pow', name: 'ПОРОШОК ОРГ 250г', unit: 'g', price_retail: 1000, is_active: true },
  { id: 'p-shiki', name: 'ШИКІ ПОРОШОК ОРГ 250г', unit: 'g', price_retail: 1100, is_active: true },
];
const stockOk = new Map([
  ['c1:p-tea', 20],
  ['c1:p-pow', 20],
  ['c2:p-tea', 20],
  ['c2:p-pow', 20],
]);

if (!looksLikeInvoice(SAMPLE)) fail('sample looks like invoice');
const t075Invoice =
  'T075 invoice: продавец TEST Seller город T075-A. Наличные. T075-Oil 1 шт. Комментарий T075-B3-ai-oil.';
if (!looksLikeInvoice(t075Invoice)) fail('T075 cash invoice must look like invoice');
const t075Lines = parseInvoiceItemLines(t075Invoice);
if (!t075Lines.some((row) => row.qty === 1 && /oil/i.test(row.name))) {
  fail('T075-Oil 1 шт must parse as a line item, not as transfer T000075');
}
const t075Kz =
  'T075 сату: сатушы TEST Seller қала T075-A. Қолма-қол. T075-Tea 1 дана. Пікір T075-B4-ai-kz.';
if (!looksLikeInvoice(t075Kz)) fail('KZ қолма-қол invoice with T075-Tea must look like invoice');
if (!parseInvoiceItemLines(t075Kz).some((row) => row.qty === 1 && /tea/i.test(row.name))) {
  fail('T075-Tea 1 дана must parse as a line item');
}
if (labeledInvoiceSeller(t075Kz) !== 'TEST Seller') fail('KZ сатушы TEST Seller without colon');
if (labeledInvoiceCity(t075Kz) !== 'T075-A') fail('KZ қала T075-A without colon');
if (peelInvoiceHeaderCity(t075Kz).sellerHint !== 'TEST Seller') fail('peel KZ seller');
if (peelInvoiceHeaderCity(t075Kz).city !== 'T075-A') fail('peel KZ city');
if (labeledInvoiceSeller(t075Invoice) !== 'TEST Seller') fail('RU продавец TEST Seller without colon');
if (labeledInvoiceCity(t075Invoice) !== 'T075-A') fail('RU город T075-A without colon');

const payWords: Array<[string, string | null, string | boolean]> = [
  ['Төленген', null, 'paid'],
  ['Оплачено', null, 'paid'],
  ['Kaspi', 'kaspi', 'kaspi'],
  ['Каспи', 'kaspi', 'kaspi'],
  ['Наличные', 'cash', 'cash'],
  ['Қолма-қол', 'cash', 'cash'],
  ['Қарыз', 'debt', 'debt'],
  ['Долг', 'debt', 'debt'],
  ['Не оплачено', null, 'unpaid'],
];
for (const [word, type, extra] of payWords) {
  const got = detectPayment(`чай 1\n${word}`);
  if (extra === 'paid') {
    if (got.payment_type !== null || got.paid_status !== 'paid' || !got.paid_unspecified) {
      fail(`${word} must be paid without method: ${JSON.stringify(got)}`);
    }
  } else if (extra === 'unpaid') {
    if (got.paid_status !== 'unpaid' || got.payment_type !== null) fail(`${word} unpaid: ${JSON.stringify(got)}`);
  } else if (extra === 'debt') {
    if (!got.is_debt || got.payment_type !== 'debt') fail(`${word} debt: ${JSON.stringify(got)}`);
  } else if (got.payment_type !== type) {
    fail(`${word} → ${got.payment_type}`);
  }
}
if (detectPayment('Төленген').payment_type === 'kaspi') fail('төленген must not become kaspi');
if (paymentLabel(null, false, 'paid').includes('Kaspi') === false) fail('paid label must mention Kaspi/cash choice');

const customer = extractInvoiceCustomer(SAMPLE, 'Айгүл');
if (customer.phone !== '+77771234567') fail(`customer phone ${customer.phone}`);
if (sellerMatchesByPhone(customer.phone || '', uniqueSellers).length) {
  fail('customer phone must not match a seller');
}

const sampleDraft = resolveInvoiceFromCatalogs(baseParsed(), SAMPLE, [customer.phone || ''], {
  sellers: uniqueSellers,
  cities,
  products,
  stockByCityProduct: stockOk,
});
if (sampleDraft.resolved.is_preorder) fail('date/time must not become preorder');
if (sampleDraft.resolved.invoice_date !== '2026-11-09') fail(`invoice date ${sampleDraft.resolved.invoice_date}`);
if (sampleDraft.resolved.invoice_time !== '13:45') fail(`invoice time ${sampleDraft.resolved.invoice_time}`);
if (sampleDraft.resolved.seller_id !== 's1') fail('unique Айгүл must map to seller');
if (sampleDraft.resolved.city_id !== 'c1') fail('seller city must fill');
if (sampleDraft.resolved.payment_type) fail('төленген must not invent payment method');
if (sampleDraft.resolved.paid_status !== 'paid') fail('paid status');
if (sampleDraft.can_confirm) fail('cannot confirm without payment method');
if (!sampleDraft.errors.some((e) => e.code === 'payment_unspecified')) fail('need payment_unspecified');
if (sampleDraft.resolved.items.some((i) => i.unresolved)) fail('sample products must resolve uniquely');
if (sampleDraft.resolved.customer_phone !== '+77771234567') fail('keep customer phone');
const hints = draftChoiceHints(sampleDraft.errors);
if (!hints.some((h) => /Kaspi|налич/i.test(h))) fail('hints must ask for Kaspi/cash');
if (!sampleDraft.resolved.comment?.includes('Накладная: 2026-11-09 13:45')) {
  fail(`invoice datetime must persist in comment: ${sampleDraft.resolved.comment}`);
}
if (sampleDraft.resolved.pickup_date) fail('paid sale must not copy invoice date into pickup_date');

if (invoiceHeaderSellerName('Заказ от Айжан\nКостанай\nКрем 2\nНал') !== 'Айжан') {
  fail('Заказ от Айжан must extract seller Айжан');
}
if (sellerFromOrderPhrase('Айжанның тапсырысы\nКрем 2\nНал') !== 'Айжан') {
  fail('Айжанның тапсырысы must extract seller Айжан');
}
if (!isUnsupportedChatOperation('Айжан погасила долг 15000')) fail('debt repayment is unsupported');
if (!isUnsupportedChatOperation('Клиент погасил 7000 ₸ долга')) fail('погасил 7000 долга is unsupported');
if (!isUnsupportedChatOperation('Возврат товара: порошок 2')) fail('return is unsupported');
if (!isUnsupportedChatOperation('Возврат порошка 1 шт.')) fail('возврат порошка is unsupported');
if (!isUnsupportedChatOperation('Жанарыс\nКлиент Асем возвращает 1 шампунь')) {
  fail('возвращает with seller must stay unsupported');
}
if (!isUnsupportedChatOperation('Клиент Асем қайтарды 1 шампунь')) fail('қайтарды is unsupported');
if (isUnsupportedChatOperation('Айжан\nПорошок 1\nДолг')) fail('new debt invoice is not a repayment');
if (isUnsupportedChatOperation('Жанарыс\nКлиент Асем\nШампунь 1шт\nқарыз / долг')) {
  fail('қарыз as payment is not repayment');
}
if (!isIncompleteInvoiceWithoutItems('Айгерім\nТөленген')) fail('paid slip without items is incomplete');
if (isIncompleteInvoiceWithoutItems('Сколько порошка в Астане?')) fail('stock question is not an incomplete invoice');

const saleDt = invoiceDateTime(
  baseParsed({ is_preorder: false, pickup_date: '20.11.2026', pickup_time: '10:00' }),
  SAMPLE
);
if (saleDt.invoice_date !== '2026-11-09') fail(`sale date must come from invoice_date, got ${saleDt.invoice_date}`);
if (saleDt.invoice_time !== '13:45') fail(`sale time ${saleDt.invoice_time}`);

const preorderDt = invoiceDateTime(
  baseParsed({
    is_preorder: true,
    invoice_date: '',
    invoice_time: '',
    pickup_date: '20.11.2026',
    pickup_time: '',
  }),
  'Даулет Шымкент\nПредзаказ\nПластырь 4\nвыдача 20.11.2026\nКаспи'
);
if (preorderDt.invoice_date) fail(`preorder pickup must not become invoice_date ${preorderDt.invoice_date}`);

const preorderDraft = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Марат',
    city_name: 'Алматы',
    customer_name: '',
    payment_raw: 'Каспи',
    is_preorder: true,
    invoice_date: '',
    invoice_time: '',
    pickup_date: '20.11.2026',
    pickup_time: '',
    items: [{ name: 'шай', qty: 1, is_gift: false }],
  }),
  'Марат Алматы\nПредзаказ\nшай 1\nвыдача 20.11.2026\nКаспи',
  [],
  { sellers: otherSellers, cities, products, stockByCityProduct: stockOk }
);
if (!preorderDraft.resolved.is_preorder) fail('preorder flag');
if (preorderDraft.resolved.pickup_date !== '2026-11-20') fail(`pickup ${preorderDraft.resolved.pickup_date}`);
if (preorderDraft.resolved.invoice_date) fail(`preorder must not copy pickup into invoice_date ${preorderDraft.resolved.invoice_date}`);
if (preorderDraft.resolved.comment && /Накладная: 2026-11-20/.test(preorderDraft.resolved.comment)) {
  fail('pickup date must not be stored as invoice comment date');
}

const giftDraft = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Марат',
    city_name: 'Алматы',
    is_preorder: false,
    invoice_date: '',
    invoice_time: '',
    pickup_date: '',
    pickup_time: '',
    payment_raw: 'Наличные',
    items: [
      { name: 'шай', qty: 1, is_gift: false },
      { name: 'порошок', qty: 1, is_gift: true },
    ],
  }),
  'Марат Алматы\nШай 1\nПорошок подарок 1\nНаличные',
  [],
  { sellers: otherSellers, cities, products, stockByCityProduct: stockOk }
);
if (!giftDraft.resolved.items.some((i) => i.is_gift && i.line_sum === 0)) fail('gift line must stay zero');
if (giftDraft.resolved.is_debt) fail('gift paid invoice is not debt');

const movedPickup = normalizeParsedInvoice(
  {
    ...baseParsed({
      is_preorder: false,
      invoice_date: '',
      invoice_time: '',
      pickup_date: '09.11.2026',
      pickup_time: '13:45',
    }),
  },
  SAMPLE
);
if (movedPickup.invoice_date !== '09.11.2026' || movedPickup.pickup_date) {
  fail('non-preorder pickup leftover must move to invoice_date');
}

const phraseSeller = normalizeParsedInvoice(
  {
    ...baseParsed({
      seller_name: '',
      city_name: 'Костанай',
      is_preorder: false,
      invoice_date: '',
      invoice_time: '',
      pickup_date: '',
      pickup_time: '',
      payment_raw: 'Нал',
      items: [{ name: 'крем', qty: 2, is_gift: false }],
    }),
  },
  'Заказ от Айжан\nКостанай\nКрем 2\nНал'
);
if (phraseSeller.seller_name !== 'Айжан') fail(`Заказ от must fill seller, got ${phraseSeller.seller_name}`);

const repay = normalizeParsedInvoice(
  {
    ...baseParsed({
      intent: 'create_order',
      seller_name: 'Айжан',
      items: [{ name: 'долг', qty: 15000, is_gift: false }],
    }),
  },
  'Айжан погасила долг 15000'
);
if (repay.intent !== 'unsupported' || repay.items.length) fail('debt repayment must not become an order');

const ru06Text = 'Даулет Шымкент\nПредзаказ\nПластырь 4\nвыдача 20.11.2026\nКаспи';
const ru06 = normalizeParsedInvoice(
  baseParsed({
    seller_name: 'Даулет',
    city_name: 'Шымкент',
    is_preorder: true,
    invoice_date: '',
    invoice_time: '',
    pickup_date: '',
    pickup_time: '',
    payment_raw: 'Каспи',
    items: [{ name: 'пластырь', qty: 4, is_gift: false }],
  }),
  ru06Text
);
if (!String(ru06.pickup_date).includes('20')) fail(`ru-06 pickup ${ru06.pickup_date}`);
if (ru06.invoice_date) fail(`ru-06 invoice_date must stay empty, got ${ru06.invoice_date}`);
if (ru06.intent !== 'create_order') fail('ru-06 intent');

const ru06Keep = normalizeParsedInvoice(
  baseParsed({
    seller_name: 'Даулет',
    is_preorder: true,
    invoice_date: '',
    pickup_date: '20.11.2026',
    items: [{ name: 'пластырь', qty: 4, is_gift: false }],
  }),
  ru06Text
);
if (ru06Keep.pickup_date !== '20.11.2026') fail('do not overwrite model pickup_date');

const ru07Text = 'Айжан\n09.11.2026 13:45\nПорошок 1\nТөленген';
const ru07 = normalizeParsedInvoice(
  baseParsed({
    seller_name: 'Айжан',
    is_preorder: false,
    invoice_date: '',
    invoice_time: '',
    pickup_date: '',
    pickup_time: '',
    payment_raw: 'Төленген',
    items: [{ name: 'порошок', qty: 1, is_gift: false }],
  }),
  ru07Text
);
if (!String(ru07.invoice_date).includes('09')) fail(`ru-07 invoice_date ${ru07.invoice_date}`);
if (!String(ru07.invoice_time).includes('13:45')) fail(`ru-07 invoice_time ${ru07.invoice_time}`);
if (ru07.pickup_date) fail(`ru-07 pickup must stay empty ${ru07.pickup_date}`);

const ru07Keep = normalizeParsedInvoice(
  baseParsed({
    seller_name: 'Айжан',
    is_preorder: false,
    invoice_date: '09.11.2026',
    invoice_time: '13:45',
    pickup_date: '',
    items: [{ name: 'порошок', qty: 1, is_gift: false }],
  }),
  ru07Text
);
if (ru07Keep.invoice_date !== '09.11.2026' || ru07Keep.invoice_time !== '13:45') {
  fail('do not overwrite model invoice datetime');
}

function debtHostile(text: string, items: ParsedInvoice['items']) {
  return normalizeParsedInvoice(
    baseParsed({
      intent: 'unsupported',
      seller_name: '',
      city_name: '',
      customer_name: '',
      is_debt: false,
      is_preorder: false,
      invoice_date: '',
      invoice_time: '',
      pickup_date: '',
      pickup_time: '',
      payment_raw: '',
      items,
    }),
    text
  );
}
const ru13 = debtHostile('Асем 87015550000\nПорошок 1\nДолг', [{ name: 'порошок', qty: 1, is_gift: false }]);
if (ru13.intent !== 'create_order' || ru13.is_debt !== true) fail(`ru-13 ${ru13.intent} debt=${ru13.is_debt}`);
if (ru13.seller_name) fail('ru-13 must not invent seller');
if (!ru13.items.some((i) => i.qty === 1 && /порошок/i.test(i.name))) fail('ru-13 keep items');

const mix03 = debtHostile('Жанарыс\nКлиент Асем\nШампунь 1шт\nқарыз / долг', [
  { name: 'шампунь', qty: 1, is_gift: false },
]);
if (mix03.intent !== 'create_order' || mix03.is_debt !== true) fail(`mix-03 ${mix03.intent}`);

const mix11 = debtHostile('Ербол Павлодар\nПорошок 1\nШай 1 сыйлық\nДолг', [
  { name: 'порошок', qty: 1, is_gift: false },
  { name: 'шай', qty: 1, is_gift: true },
]);
if (mix11.intent !== 'create_order' || mix11.is_debt !== true) fail(`mix-11 ${mix11.intent}`);

const kz12 = normalizeParsedInvoice(
  baseParsed({
    intent: 'create_order',
    seller_name: 'Айгерім',
    invoice_date: '',
    pickup_date: '',
    items: [{ name: 'товар', qty: 1, is_gift: false }],
  }),
  'Айгерім\nТөленген'
);
if (kz12.intent !== 'create_order') fail('kz-12 incomplete stays create_order');

const mix08 = normalizeParsedInvoice(
  baseParsed({
    seller_name: '',
    city_name: '',
    invoice_date: '',
    pickup_date: '',
    payment_raw: 'Нал',
    items: [{ name: 'крем', qty: 2, is_gift: false }],
  }),
  'Заказ от Айжан\nКостанай\nКрем 2\nНал'
);
if (mix08.seller_name !== 'Айжан') fail(`mix-08 seller ${mix08.seller_name}`);

const edge01 = debtHostile('Порошок 2\nШай 1\nНаличные', [
  { name: 'порошок', qty: 2, is_gift: false },
  { name: 'шай', qty: 1, is_gift: false },
]);
if (edge01.intent !== 'create_order' || edge01.seller_name) fail('edge-01 sellerless create_order');

const returnQty = normalizeParsedInvoice(
  baseParsed({
    intent: 'create_order',
    items: [{ name: 'порошок', qty: 1, is_gift: false }],
  }),
  'Возврат порошка 1 шт.'
);
if (returnQty.intent !== 'unsupported' || returnQty.items.length) fail('return with qty must stay unsupported');

const repayMoney = normalizeParsedInvoice(
  baseParsed({ intent: 'create_order', items: [] }),
  'Клиент погасил 7000 ₸ долга'
);
if (repayMoney.intent !== 'unsupported') fail('погасил 7000 must stay unsupported');

const C046 = `Жанарыс
Клиент: Тест Клиент 2
1 шампунь
2 порошок
15.11.2026
Қарызға`;
if (parseInvoiceItemLine('Клиент: Тест Клиент 2')) fail('labeled client line is not an item');
if (parseInvoiceItemLine('Клиенті: Тест Клиент 2')) fail('kz labeled client line is not an item');
if (parseInvoiceItemLine('Покупатель: Тест Клиент 2')) fail('buyer labeled line is not an item');
if (!isInvoiceCustomerLine('Customer: Test Client 2')) fail('customer: label');
const c046Lines = parseInvoiceItemLines(C046);
if (c046Lines.length !== 2) fail(`C000046 line items ${c046Lines.length}`);
if (c046Lines.some((i) => /тест|клиент/i.test(i.name))) fail('C000046 client name must not become a line item');
if (!c046Lines.some((i) => i.qty === 1 && /шампунь/i.test(i.name))) fail('C000046 shampoo 1');
if (!c046Lines.some((i) => i.qty === 2 && /порошок/i.test(i.name))) fail('C000046 powder 2');
if (itemLooksLikeLabeledCustomer('Тест клиент', C046) !== true) fail('LLM Тест клиент is the labeled customer');
if (itemLooksLikeLabeledCustomer('порошок', C046)) fail('powder is not the customer');

const numberedProduct = parseInvoiceItemLines('Жанарыс\nКлиент: Тест Клиент 2\nпластырь 500 1\nҚарызға');
if (!numberedProduct.some((i) => i.qty === 1 && /пластырь\s*500/i.test(i.name))) {
  fail('numbered SKU line must stay a product');
}

const c046Cust = extractInvoiceCustomer(C046, 'Zhanarys');
if (!/тест\s+клиент\s+2/i.test(c046Cust.name || '')) fail(`C000046 customer name ${c046Cust.name}`);
const c046Phone = extractInvoiceCustomer(
  `Жанарыс\nКлиент: Тест Клиент 2 87071234567\n1 шампунь\n2 порошок\nҚарызға`,
  'Zhanarys'
);
if (!/тест\s+клиент\s+2/i.test(c046Phone.name || '')) fail(`phone variant name ${c046Phone.name}`);
if (c046Phone.phone !== '+77071234567') fail(`phone variant ${c046Phone.phone}`);

const c046Norm = normalizeParsedInvoice(
  baseParsed({
    seller_name: 'Жанарыс',
    customer_name: 'Тест Клиент 2',
    payment_raw: 'Қарызға',
    is_debt: true,
    invoice_date: '15.11.2026',
    items: [
      { name: 'шампунь', qty: 1, is_gift: false },
      { name: 'порошок', qty: 2, is_gift: false },
      { name: 'Тест клиент', qty: 2, is_gift: false },
    ],
  }),
  C046
);
if (c046Norm.items.some((i) => /тест|клиент/i.test(i.name))) fail('normalize must drop labeled-customer item');
if (c046Norm.items.length !== 2) fail(`normalize C000046 items ${c046Norm.items.length}`);

const c046Catalog = [
  { id: 'p-shamp', name: 'ШАМПУНЬ', unit: 'pcs', price_retail: 8000, is_active: true },
  { id: 'p-pow', name: 'ПОРОШОК ОРГ 250г', unit: 'g', price_retail: 4000, is_active: true },
  { id: 'p-plast', name: 'ПЛАСТЫРЬ 500', unit: 'pcs', price_retail: 100, is_active: true },
];
const c046Stock = new Map([
  ['c1:p-shamp', 20],
  ['c1:p-pow', 20],
  ['c1:p-plast', 20],
]);
const c046Draft = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Zhanarys',
    customer_name: 'Тест Клиент 2',
    payment_raw: 'Қарызға',
    is_debt: true,
    invoice_date: '15.11.2026',
    items: [
      { name: 'шампунь', qty: 1, is_gift: false },
      { name: 'порошок', qty: 2, is_gift: false },
      { name: 'Тест клиент', qty: 2, is_gift: false },
    ],
  }),
  C046,
  [],
  { sellers: otherSellers, cities, products: c046Catalog, stockByCityProduct: c046Stock }
);
if (c046Draft.resolved.items.length !== 2) fail(`C000046 card items ${c046Draft.resolved.items.length}`);
if (c046Draft.resolved.items.some((i) => /тест|клиент/i.test(i.raw_name))) fail('card must not keep fake customer SKU');
if (c046Draft.resolved.total_sum !== 16000) fail(`C000046 sum ${c046Draft.resolved.total_sum}`);
if (!c046Draft.resolved.is_debt) fail('C000046 is debt');
if (!c046Draft.errors.some((e) => e.code === 'debt_phone')) fail('C000046 debt still requires phone');
if (c046Draft.can_confirm) fail('C000046 cannot confirm without customer phone');

const c046PaidPhone = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Zhanarys',
    customer_name: 'Тест Клиент 2',
    payment_raw: 'Қарызға',
    is_debt: true,
    invoice_date: '15.11.2026',
    items: [
      { name: 'шампунь', qty: 1, is_gift: false },
      { name: 'порошок', qty: 2, is_gift: false },
    ],
  }),
  `Жанарыс\nКлиент: Тест Клиент 2 87071234567\n1 шампунь\n2 порошок\n15.11.2026\nҚарызға`,
  ['+77071234567'],
  { sellers: otherSellers, cities, products: c046Catalog, stockByCityProduct: c046Stock }
);
if (c046PaidPhone.errors.some((e) => e.code === 'debt_phone')) fail('phone on labeled client clears debt_phone');
if (c046PaidPhone.resolved.total_sum !== 16000) fail(`phoned C000046 sum ${c046PaidPhone.resolved.total_sum}`);

const numberedDraft = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Zhanarys',
    payment_raw: 'Қарызға',
    is_debt: true,
    items: [{ name: 'пластырь 500', qty: 1, is_gift: false }],
  }),
  'Жанарыс\nКлиент: Тест Клиент 2\nпластырь 500 1\nҚарызға',
  [],
  { sellers: otherSellers, cities, products: c046Catalog, stockByCityProduct: c046Stock }
);
if (!numberedDraft.resolved.items.some((i) => i.product_id === 'p-plast' && i.qty === 1)) {
  fail('numbered product name must remain');
}

const C047 = `Жанарыс
Тест клиент 2
1 шампунь
2 порошок
15.11.2026
Қарызға`;
if (parseInvoiceItemLines(C047).some((i) => /тест|клиент/i.test(i.name))) {
  fail('C000047 unlabeled customer must not become an item');
}
const c047Cust = extractInvoiceCustomer(C047, 'Zhanarys');
if (!/тест\s+клиент\s+2/i.test(c047Cust.name || '')) fail(`C000047 customer ${c047Cust.name}`);
const c047Draft = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Zhanarys',
    customer_name: 'Тест клиент 2',
    payment_raw: 'Қарызға',
    is_debt: true,
    invoice_date: '15.11.2026',
    items: [
      { name: 'шампунь', qty: 1, is_gift: false },
      { name: 'порошок', qty: 2, is_gift: false },
      { name: 'Тест клиент', qty: 2, is_gift: false },
    ],
  }),
  C047,
  [],
  { sellers: otherSellers, cities, products: c046Catalog, stockByCityProduct: c046Stock }
);
if (c047Draft.resolved.items.length !== 2) fail(`C000047 items ${c047Draft.resolved.items.length}`);
if (c047Draft.resolved.total_sum !== 16000) fail(`C000047 sum ${c047Draft.resolved.total_sum}`);
if (!c047Draft.errors.some((e) => e.code === 'debt_phone')) fail('C000047 debt requires phone');
if (c047Draft.can_confirm) fail('C000047 cannot confirm without phone');

const completeText = `Марат Алматы
Анар 87071234567
1 шай
Kaspi`;
const complete = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Марат',
    city_name: 'Алматы',
    customer_name: 'Анар',
    payment_raw: 'Kaspi',
    is_preorder: false,
    invoice_date: '',
    invoice_time: '',
    pickup_date: '',
    pickup_time: '',
    items: [{ name: 'шай', qty: 1, is_gift: false }],
  }),
  completeText,
  ['+77071234567'],
  {
    sellers: otherSellers,
    cities,
    products,
    stockByCityProduct: stockOk,
  }
);
if (!complete.can_confirm) fail(`full invoice should confirm: ${complete.errors.map((e) => e.code).join(',')}`);
if (complete.resolved.payment_type !== 'kaspi') fail('kaspi method');
if (complete.resolved.seller_id !== 's2') fail('Марат seller');

const noSeller = resolveInvoiceFromCatalogs(baseParsed({ seller_name: '' }), SAMPLE, ['+77771234567'], {
  sellers: otherSellers,
  cities,
  products,
  stockByCityProduct: stockOk,
});
if (noSeller.resolved.seller_id) fail('must not invent seller from customer name');
if (!noSeller.errors.some((e) => e.code === 'seller_missing' || e.code === 'seller_not_found')) {
  fail('need seller_missing or seller_not_found');
}
if (noSeller.can_confirm) fail('no seller cannot confirm');

const twins = resolveInvoiceFromCatalogs(baseParsed({ seller_name: '' }), SAMPLE, ['+77771234567'], {
  sellers: twinSellers,
  cities,
  products,
  stockByCityProduct: stockOk,
});
if (twins.resolved.seller_id) fail('two Айгүл must not auto-pick');
if (!twins.errors.some((e) => e.code === 'seller_ambiguous')) fail('need seller_ambiguous');

const noPay = resolveInvoiceFromCatalogs(
  baseParsed({ payment_raw: '', is_preorder: false }),
  `Марат\n1 шай`,
  [],
  {
    sellers: otherSellers,
    cities,
    products,
    stockByCityProduct: stockOk,
  }
);
if (!noPay.errors.some((e) => e.code === 'payment_missing')) fail('missing method');
if (noPay.resolved.payment_type) fail('must not invent kaspi');

const ambCatalog = [
  ...products,
  { id: 'p-pow500', name: 'ПОРОШОК ОРГ 500г', unit: 'g', price_retail: 1500, is_active: true },
];
const amb = resolveProductQuery('порошок орг', ambCatalog);
if (amb.chosen) fail('two powder SKUs must not auto-pick');
if (amb.candidates.length < 2) fail('must offer SKU picker');

const inflect = resolveProductQuery('порошка', products);
if (inflect.chosen?.id !== 'p-pow') fail(`порошка → ${inflect.chosen?.name || inflect.reason}`);
const teaInflect = resolveProductQuery('чая', products);
if (teaInflect.chosen?.id !== 'p-tea') fail(`чая → ${teaInflect.chosen?.name || teaInflect.reason}`);

const missing = resolveProductQuery('несуществующий xyz', products);
if (missing.chosen || missing.candidates.length) fail('unknown product stays unresolved');

const lowStock = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Марат',
    payment_raw: 'нал',
    is_preorder: false,
    items: [{ name: 'шай', qty: 5, is_gift: false }],
  }),
  `Марат\n5 шай\nнал`,
  [],
  {
    sellers: otherSellers,
    cities,
    products,
    stockByCityProduct: new Map([['c2:p-tea', 1]]),
  }
);
if (!lowStock.warnings.some((e) => e.code === 'insufficient_stock')) fail('need insufficient_stock warning');
if (lowStock.resolved.items.some((i) => /шай/i.test(i.raw_name)) === false) fail('low stock must keep the tea line');
if (lowStock.can_confirm) fail('stock block confirm');

if (isAssistantRole('seller')) fail('seller has no assistant');
if (!isAssistantRole('manager') || !isAssistantRole('admin')) fail('manager/admin assistant');

const card = read('components/AssistantOrderDraftCard.tsx');
if (!card.includes('Закрыть без сохранения')) fail('cancel edit without DB write');
if (!card.includes("quickSetPayment('kaspi')")) fail('kaspi shortcut');
if (!card.includes("quickSetPayment('cash')")) fail('cash shortcut');
if (!card.includes('draftChoiceHints')) fail('choice hints');
if (!card.includes('Исходная строка')) fail('unresolved must show source line');
if (!card.includes('lookupSimilarOrders')) fail('similar lookup');
if (!card.includes('draft.can_confirm')) fail('prefetch similar after fields filled');
if (!card.includes('setEditing(false)') && !card.includes('closeEditWithoutSave')) fail('close edit');
if (card.includes("rpc('confirm_order'")) fail('card must not confirm via rpc');

const confirm = read('app/api/assistant/orders/confirm/route.ts');
if (!confirm.includes('idempotency_key')) fail('confirm idempotency');
if (!confirm.includes('revalidateResolved')) fail('double-stock guard via revalidate');
if (!confirm.includes("rpc('confirm_order'")) fail('confirm_order stays user JWT');

const chat = read('app/api/assistant/chat/route.ts');
if (!chat.includes('isAssistantRole')) fail('chat role guard');
if (!chat.includes('is_active === false')) fail('inactive denied');
if (!chat.includes("Продавец не имеет доступа")) fail('seller 403 copy');

const cancelRoute = read('app/api/assistant/orders/cancel/route.ts');
if (!cancelRoute.includes('cancel_assistant_order_draft')) fail('draft cancel RPC');
if (cancelRoute.includes("rpc('confirm_order'")) fail('draft cancel must not write orders');

const resolve = read('lib/assistant/resolveOrder.ts');
if (!resolve.includes('resolveInvoiceFromCatalogs')) fail('catalog resolve');
const handleTurnSrc = read('lib/assistant/handleTurn.ts');
if (!handleTurnSrc.includes('hasInvoiceDraftSignals')) fail('turn must open draft without customer phone');
if (!handleTurnSrc.includes('parseInvoiceItemLines')) fail('turn must use line items even if LLM intent=question');
if (!handleTurnSrc.includes('isUnsupportedChatOperation')) fail('turn must reject unsupported ops');
if (!read('lib/assistant/sanitize.ts').includes('DATE_RE')) fail('dates must not be masked as phones');
if (!read('components/AssistantOrderDraftCard.tsx').includes('data-draft-phone')) {
  fail('debt card must expose a phone field');
}
if (!handleTurnSrc.includes('UNSUPPORTED_CHAT_OPERATIONS_MESSAGE')) fail('unsupported copy');
if (!handleTurnSrc.includes('isIncompleteInvoiceWithoutItems')) fail('turn must ask for missing items');
if (!handleTurnSrc.includes('lineItems.length === 0) parsed.items = []')) {
  fail('turn must drop invented items when the text has no qty lines');
}
if (!handleTurnSrc.includes("parsed.intent === 'unsupported' && lineItems.length === 0")) {
  fail('model unsupported must not block qty invoices');
}
const handleTurnBody = handleTurnSrc.slice(handleTurnSrc.indexOf('export async function generateAssistantTurn'));
if (handleTurnBody.indexOf('parseCancelIntent') > handleTurnBody.indexOf('hasInvoiceDraftSignals')) {
  fail('cancel must run before invoice draft');
}
if (handleTurnBody.indexOf('isUnsupportedChatOperation') > handleTurnBody.indexOf('hasInvoiceDraftSignals')) {
  fail('unsupported ops must run before invoice draft');
}
if (!resolve.includes('availableQty')) fail('invoice stock must use reserved-aware available');
if (!resolve.includes('qty_reserved')) fail('invoice resolveOrder must select qty_reserved');
const invoiceResolveSrc = read('lib/assistant/invoiceResolve.ts');
if (!invoiceResolveSrc.includes('mergeLineAndLlmDraftItems')) fail('SKU-aware invoice merge');
if (!invoiceResolveSrc.includes('product_merge_ambiguous')) fail('merge-ambiguous must block confirm');
const AIGUL_INVOICE = `Айгүл
Анар 87071234567
Порошок 1
Шай 1
1 Пластырь
1 мазь
2 шампунь
Крем 3
Драже 2
Наличка`;

const aigulCatalog = [
  ...products,
  { id: 'p-plaster', name: 'ПЛАСТЫРЬ 50шт', unit: 'pcs', price_retail: 500, is_active: true },
  { id: 'p-maz', name: 'МАЗЬ', unit: 'pcs', price_retail: 300, is_active: true },
  { id: 'p-shamp', name: 'ШАМПУНЬ', unit: 'pcs', price_retail: 450, is_active: true },
  { id: 'p-krem1', name: 'Крем дневной', unit: 'pcs', price_retail: 200, is_active: true },
  { id: 'p-krem2', name: 'Крем ночной', unit: 'pcs', price_retail: 210, is_active: true },
  { id: 'p-drazhe', name: 'ДРАЖЕ 250г', unit: 'g', price_retail: 400, is_active: true },
];
const aigulStock = new Map([
  ...stockOk,
  ['c1:p-plaster', 20],
  ['c1:p-maz', 20],
  ['c1:p-shamp', 20],
  ['c1:p-krem1', 20],
  ['c1:p-krem2', 20],
  ['c1:p-drazhe', 20],
]);

const aigulEmptyAi: ParsedInvoice = {
  intent: 'create_order',
  seller_name: '',
  city_name: '',
  customer_name: 'Анар',
  payment_raw: 'Наличка',
  is_debt: false,
  is_preorder: false,
  invoice_date: '',
  invoice_time: '',
  pickup_date: '',
  pickup_time: '',
  note: '',
  items: [],
};

const aigulDraft = resolveInvoiceFromCatalogs(aigulEmptyAi, AIGUL_INVOICE, ['+77071234567'], {
  sellers: uniqueSellers,
  cities,
  products: aigulCatalog,
  stockByCityProduct: aigulStock,
});
if (aigulDraft.resolved.seller_id !== 's1') fail(`Айгүл must resolve as seller, got ${aigulDraft.resolved.seller_name}`);
if (aigulDraft.resolved.city_id !== 'c1') fail('unique seller city must fill');
if (aigulDraft.resolved.customer_name !== 'Анар') fail(`customer ${aigulDraft.resolved.customer_name}`);
if (aigulDraft.resolved.payment_type !== 'cash') fail('Наличка is cash');
if (aigulDraft.resolved.paid_status) fail('Наличка must not mark the order paid');
const aigulNames = aigulDraft.resolved.items.map((i) => `${i.raw_name}:${i.qty}`).sort().join(',');
if (!aigulNames.includes('Порошок:1') && !aigulNames.includes('порошок:1')) {
  if (!aigulDraft.resolved.items.some((i) => i.qty === 1 && /порошок/i.test(i.raw_name))) {
    fail(`qty/name lines: ${aigulNames}`);
  }
}
if (!aigulDraft.resolved.items.some((i) => i.qty === 1 && /пластыр/i.test(i.raw_name))) fail('qty-before plaster');
if (!aigulDraft.resolved.items.some((i) => i.qty === 2 && /шампун/i.test(i.raw_name))) fail('qty-before shampoo');
if (!aigulDraft.resolved.items.some((i) => i.qty === 3 && /крем/i.test(i.raw_name))) fail('qty-after cream');
const kremLine = aigulDraft.resolved.items.find((i) => /крем/i.test(i.raw_name));
if (!kremLine?.unresolved) fail('крем must stay ambiguous when several SKUs exist');
if ((kremLine?.candidates?.length || 0) < 2) fail('крем must offer SKU choices');
if (aigulDraft.can_confirm) fail('must not confirm while cream SKU is ambiguous');
if (!aigulDraft.errors.some((e) => e.code === 'product_ambiguous')) fail('need product_ambiguous for крем');
const shamp = aigulDraft.resolved.items.find((i) => /шампун/i.test(i.raw_name));
if (shamp?.unresolved || shamp?.product_id !== 'p-shamp') fail('unique shampoo must auto-pick');

const polluted = resolveInvoiceFromCatalogs(aigulEmptyAi, AIGUL_INVOICE, ['+77071234567'], {
  sellers: [
    { id: 's1', display_name: 'Айгүл', city_id: 'c1' },
    { id: 's5', display_name: 'Анар', city_id: 'c2' },
  ],
  cities,
  products: aigulCatalog,
  stockByCityProduct: aigulStock,
});
if (polluted.resolved.seller_id !== 's1') fail('customer Анар must not override seller Айгүл');

const aigulTwins = resolveInvoiceFromCatalogs(aigulEmptyAi, AIGUL_INVOICE, ['+77071234567'], {
  sellers: twinSellers,
  cities,
  products: aigulCatalog,
  stockByCityProduct: aigulStock,
});
if (aigulTwins.resolved.seller_id) fail('two Айгүл must not auto-pick');
if (!aigulTwins.errors.some((e) => e.code === 'seller_ambiguous')) fail('need seller_ambiguous for two Айгүл');
if (aigulTwins.resolved.city_id) fail('must not guess city when sellers are ambiguous');

const oneKrem = resolveInvoiceFromCatalogs(aigulEmptyAi, AIGUL_INVOICE, ['+77071234567'], {
  sellers: uniqueSellers,
  cities,
  products: aigulCatalog.filter((p) => p.id !== 'p-krem2'),
  stockByCityProduct: aigulStock,
});
const oneKremLine = oneKrem.resolved.items.find((i) => /крем/i.test(i.raw_name));
if (oneKremLine?.product_id !== 'p-krem1' || oneKremLine.unresolved) fail('single cream SKU must auto-pick');

if (invoiceHeaderSellerName('Айгүл\nпривет, какие остатки?')) {
  fail('first line must not become a seller outside an invoice');
}
if (looksLikeInvoice('Айгүл\nпривет, какие остатки?')) fail('chat question is not an invoice');
if (hasInvoiceDraftSignals('Айгүл\nпривет, какие остатки?')) fail('stock chat must not open a draft');
if (!looksLikeStockQuestion('Айгүл\nпривет, какие остатки?')) fail('остатки question');
if (!looksLikeStockQuestion('Сколько порошка в Астане?')) fail('stock question');
if (looksLikeInvoice('Сколько порошка в Астане?')) fail('stock question is not an invoice');
if (hasInvoiceDraftSignals('Сколько порошка в Астане?')) fail('stock question has no draft signals');
if (looksLikeStockQuestion('Айгүл\nшай 3шт\nТөленген')) fail('invoice with төленген is not a stock question');
if (invoiceHeaderSellerName('Айгүл 87771234567\n2 порошок') !== 'Айгүл') {
  fail('packed Айгүл 8777… must still be the seller');
}

const ownerPhoneInvoice = `E2E-LAB Seller
E2E-LAB
Клиент: Приёмка 15 сентября
тел 77019990001
1 E2E-LAB-6000
Оплата Kaspi
15.09.2026`;
if (invoiceHeaderSellerName(ownerPhoneInvoice) !== 'E2E-LAB Seller') {
  fail(`phone line must not become seller, got ${invoiceHeaderSellerName(ownerPhoneInvoice)}`);
}
if (!isContactOrPhoneLine('тел 77019990001')) fail('тел + digits is contact');
if (!isContactOrPhoneLine('телефон нөмірі 77019990001')) fail('kz phone label is contact');
if (!isContactOrPhoneLine('WhatsApp 77019990001')) fail('whatsapp is contact');
if (!isBareContactLabel(stripContactDecorators('тел 77019990001'))) fail('leftover тел after phone strip is not a name');

const labSellers = [{ id: 'slab', display_name: 'E2E-LAB Seller', city_id: 'clab' }];
const labCities = [
  { id: 'clab', name: 'E2E-LAB' },
  { id: 'c1', name: 'Астана' },
];
const labProducts = [
  { id: 'p6000', name: 'E2E-LAB-6000', unit: 'pcs' as const, price_retail: 6000, is_active: true },
];
const labStock = new Map([['clab:p6000', 100]]);
const labOpts = {
  sellers: labSellers,
  cities: labCities,
  products: labProducts,
  stockByCityProduct: labStock,
};

const telAsSeller = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'тел',
    city_name: 'тел',
    payment_raw: 'Kaspi',
    invoice_date: '15.09.2026',
    items: [{ name: 'E2E-LAB-6000', qty: 1, is_gift: false }],
  }),
  ownerPhoneInvoice,
  [],
  labOpts
);
if (telAsSeller.resolved.seller_id !== 'slab') {
  fail(`header seller wins over тел, got ${telAsSeller.resolved.seller_name} ${telAsSeller.errors.map((e) => e.code).join(',')}`);
}
if (telAsSeller.resolved.city_id !== 'clab') fail(`city must stay E2E-LAB not тел, got ${telAsSeller.resolved.city_name}`);

const kzHist = `E2E-LAB Seller
E2E-LAB
Клиент: Қабылдау 15 қыркүйек
телефон нөмірі 77019990001
1 E2E-LAB-6000
Kaspi
15.09.2026`;
if (invoiceHeaderSellerName(kzHist) !== 'E2E-LAB Seller') fail('kz phone label must not be seller');
const kzResolved = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'тел',
    payment_raw: 'Kaspi',
    invoice_date: '15.09.2026',
    items: [{ name: 'E2E-LAB-6000', qty: 1, is_gift: false }],
  }),
  kzHist,
  [],
  labOpts
);
if (kzResolved.resolved.seller_id !== 'slab') fail('kz historical header seller');

const noPrefixPhone = ownerPhoneInvoice.replace('тел 77019990001', '8 (701) 999-00-01');
if (invoiceHeaderSellerName(noPrefixPhone) !== 'E2E-LAB Seller') fail('bare phone must not be seller');

const opInvoice = `E2E-LAB Seller
E2E-LAB
Клиент: Оператив
тел 77019990001
1 E2E-LAB-6000
Оплата Kaspi`;
if (invoiceHeaderSellerName(opInvoice) !== 'E2E-LAB Seller') fail('operational invoice still uses catalog seller');

const unknownSeller = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Неизвестный продавец XYZ',
    payment_raw: 'Kaspi',
    items: [{ name: 'E2E-LAB-6000', qty: 1, is_gift: false }],
  }),
  `Неизвестный продавец XYZ
E2E-LAB
1 E2E-LAB-6000
Kaspi`,
  [],
  labOpts
);
if (unknownSeller.resolved.seller_id) fail('unknown seller must not auto-match');
if (!unknownSeller.errors.some((e) => e.code === 'seller_not_found' || e.code === 'seller_missing')) {
  fail('unknown seller still blocked');
}

const ambLab = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Айгүл',
    payment_raw: 'Kaspi',
    items: [{ name: 'E2E-LAB-6000', qty: 1, is_gift: false }],
  }),
  `Айгүл
E2E-LAB
1 E2E-LAB-6000
Kaspi`,
  [],
  {
    sellers: [
      { id: 's1', display_name: 'Айгүл', city_id: 'clab' },
      { id: 's2', display_name: 'Айгуль', city_id: 'c1' },
    ],
    cities: labCities,
    products: labProducts,
    stockByCityProduct: labStock,
  }
);
if (ambLab.resolved.seller_id) fail('ambiguous seller still not auto-picked');
if (!ambLab.errors.some((e) => e.code === 'seller_ambiguous')) fail('keep seller_ambiguous');

const shtLines = parseInvoiceItemLines('шай 3шт\nшампунь 2 шт\n2шт драже');
if (shtLines.length !== 3) fail(`шт trio length ${shtLines.length} ${JSON.stringify(shtLines)}`);
if (!shtLines.some((i) => i.qty === 3 && /^шай$/i.test(i.name))) fail(`шай 3шт parsed ${JSON.stringify(shtLines)}`);
if (!shtLines.some((i) => i.qty === 2 && /шампунь/i.test(i.name))) fail('шампунь 2 шт');
if (!shtLines.some((i) => i.qty === 2 && /драже/i.test(i.name))) fail('2шт драже');

const unitLines = parseInvoiceItemLines(
  'шай 3штук\nшампунь 2 штуки\nдраже 2дана\nпорошок 1 pcs\nмазь 3pcs\nпластырь 2 дана'
);
if (unitLines.length !== 6) fail(`unit variants ${unitLines.length} ${JSON.stringify(unitLines)}`);
for (const [name, qty] of [
  ['шай', 3],
  ['шампунь', 2],
  ['драже', 2],
  ['порошок', 1],
  ['мазь', 3],
  ['пластырь', 2],
] as const) {
  if (!unitLines.some((i) => i.qty === qty && i.name.toLowerCase() === name)) {
    fail(`unit ${name}×${qty}: ${JSON.stringify(unitLines)}`);
  }
}

const mergedQty = mergeParsedInvoiceItems(
  [{ name: 'шай', qty: 3, is_gift: false }],
  [{ name: 'Шай', qty: 99, is_gift: false }]
);
if (mergedQty.length !== 1 || mergedQty[0].qty !== 3) fail(`same-name merge must keep line qty ${JSON.stringify(mergedQty)}`);

const mergedExtra = mergeParsedInvoiceItems(
  [{ name: 'порошок', qty: 1, is_gift: false }],
  [
    { name: 'шампунь', qty: 2, is_gift: false },
    { name: 'порошок', qty: 9, is_gift: false },
  ]
);
if (mergedExtra.length !== 2) fail(`merge extra length ${mergedExtra.length}`);
if (!mergedExtra.some((i) => /шампунь/i.test(i.name) && i.qty === 2)) fail('LLM-only line kept');
if (!mergedExtra.some((i) => /порошок/i.test(i.name) && i.qty === 1)) fail('line qty wins over LLM');

const smokeCatalog = [
  ...aigulCatalog,
];
const smokeSellers = [
  { id: 's1', display_name: 'Айгүл', city_id: 'c1' },
  { id: 's-bakyt', display_name: 'Бақыт', city_id: 'c1' },
  { id: 's-arna', display_name: 'Арна', city_id: 'c1' },
  { id: 's-gafura', display_name: 'Гафура', city_id: 'c1' },
];
const smokeStock = new Map([
  ...aigulStock,
  ['c1:p-shamp', 20],
  ['c1:p-drazhe', 20],
]);

function smokeDraft(text: string, llmItems: ParsedInvoice['items'] = [], payment_raw = 'Наличка') {
  return resolveInvoiceFromCatalogs(
    {
      intent: 'create_order',
      seller_name: '',
      city_name: '',
      customer_name: '',
      payment_raw,
      is_debt: false,
      is_preorder: false,
      invoice_date: '',
      invoice_time: '',
      pickup_date: '',
      pickup_time: '',
      note: '',
      items: llmItems,
    },
    text,
    [],
    {
      sellers: smokeSellers,
      cities,
      products: smokeCatalog,
      stockByCityProduct: smokeStock,
    }
  );
}

const prodNoCustomer = `Айгүл
шай 3шт
шампунь 2шт
драже 2шт
Төленген`;
if (!looksLikeInvoice(prodNoCustomer)) fail('prod invoice without customer must look like invoice');
if (!hasInvoiceDraftSignals(prodNoCustomer)) fail('prod invoice without customer must open draft');
const prodNoCustomerDraft = smokeDraft(prodNoCustomer, [], 'Төленген');
if (prodNoCustomerDraft.resolved.items.length !== 3) {
  fail(`prod 3 lines: ${prodNoCustomerDraft.resolved.items.map((i) => i.raw_name).join(',')}`);
}
if (!prodNoCustomerDraft.resolved.items.some((i) => i.qty === 3 && i.product_id === 'p-tea' && !i.unresolved)) {
  fail('prod tea ×3');
}
if (!prodNoCustomerDraft.resolved.items.some((i) => i.qty === 2 && i.product_id === 'p-shamp' && !i.unresolved)) {
  fail('prod shampoo ×2');
}
if (!prodNoCustomerDraft.resolved.items.some((i) => i.qty === 2 && i.product_id === 'p-drazhe' && !i.unresolved)) {
  fail('prod drazhe ×2');
}
if (prodNoCustomerDraft.can_confirm) fail('төленген without method cannot confirm');
if (!prodNoCustomerDraft.errors.some((e) => e.code === 'payment_unspecified')) fail('need payment_unspecified not stock Q&A');
if (prodNoCustomerDraft.resolved.total_sum !== 3 * 800 + 2 * 450 + 2 * 400) {
  fail(`prod total ${prodNoCustomerDraft.resolved.total_sum}`);
}

const prodTwoTea = `Айгүл
шай 2шт
шай 1шт
Төленген`;
if (!looksLikeInvoice(prodTwoTea) || !hasInvoiceDraftSignals(prodTwoTea)) fail('two tea lines must be an invoice');
const prodTwoTeaDraft = smokeDraft(
  prodTwoTea,
  [{ name: 'ШАЙ ОРГ 500г', qty: 3, is_gift: false }],
  'Төленген'
);
const prodTeaLines = prodTwoTeaDraft.resolved.items.filter((i) => i.product_id === 'p-tea');
if (prodTeaLines.length !== 2 || prodTeaLines.reduce((s, i) => s + i.qty, 0) !== 3) {
  fail(`prod two tea lines ${JSON.stringify(prodTeaLines)}`);
}
if (prodTwoTeaDraft.can_confirm) fail('two tea төленген still needs payment method');

const prodWithCustomer = `Айгүл
Айдос 87751234567
шай 3шт
шампунь 2шт
драже 2шт
Төленген`;
if (!looksLikeInvoice(prodWithCustomer)) fail('customer line still invoice');
const prodWithCustomerDraft = smokeDraft(prodWithCustomer, [], 'Төленген');
if (prodWithCustomerDraft.resolved.items.length !== 3) fail('customer invoice keeps 3 items');
if (prodWithCustomerDraft.resolved.customer_phone !== '+77751234567') {
  fail(`customer phone ${prodWithCustomerDraft.resolved.customer_phone}`);
}
if (prodWithCustomerDraft.can_confirm) fail('төленген with customer still needs Kaspi/cash');

const aigulSht = smokeDraft(`Айгүл
Анар 87071234567
Порошок 2
шай 3шт
Наличка`);
if (aigulSht.resolved.items.length !== 2) fail(`Айгүл items ${aigulSht.resolved.items.map((i) => i.raw_name).join(',')}`);
if (!aigulSht.resolved.items.some((i) => i.qty === 3 && i.product_id === 'p-tea' && !i.unresolved)) {
  fail('Айгүл шай 3шт must stay as tea ×3');
}
if (!aigulSht.resolved.items.some((i) => i.qty === 2 && i.product_id === 'p-pow')) fail('Айгүл powder ×2');
if (aigulSht.resolved.payment_type !== 'cash' || aigulSht.resolved.paid_status) fail('Айгүл наличка is cash unpaid');
if (aigulSht.resolved.total_sum !== 2 * 1000 + 3 * 800) fail(`Айгүл total ${aigulSht.resolved.total_sum}`);

const bakytSht = smokeDraft(`Бақыт
Клиент 87071111111
шампунь 2шт
Наличка`);
if (bakytSht.resolved.items.length !== 1) fail('Бақыт must keep shampoo line');
if (bakytSht.resolved.items[0].qty !== 2 || bakytSht.resolved.items[0].product_id !== 'p-shamp' || bakytSht.resolved.items[0].unresolved) {
  fail('Бақыт шампунь 2шт');
}
if (bakytSht.resolved.total_sum !== 900) fail(`Бақыт total ${bakytSht.resolved.total_sum}`);
if (bakytSht.resolved.payment_type !== 'cash') fail('Бақыт cash');

const arnaSht = smokeDraft(`Арна
Клиент 87072222222
драже 2шт
Наличка`);
if (!arnaSht.resolved.items.some((i) => i.qty === 2 && i.product_id === 'p-drazhe' && !i.unresolved)) {
  fail('Арна драже 2шт');
}
if (arnaSht.resolved.total_sum !== 800) fail(`Арна total ${arnaSht.resolved.total_sum}`);

const gafuraOk = smokeDraft(`Гафура
Клиент 87073333333
Порошок 1
Шай 1
1 Пластырь
Наличка`);
if (gafuraOk.resolved.items.length !== 3) fail(`Гафура items ${gafuraOk.resolved.items.length}`);
if (gafuraOk.resolved.total_sum !== 1000 + 800 + 500) fail(`Гафура total ${gafuraOk.resolved.total_sum}`);
if (gafuraOk.resolved.payment_type !== 'cash' || gafuraOk.resolved.paid_status) fail('Гафура cash not paid-status');
if (gafuraOk.resolved.items.some((i) => i.unresolved)) fail('Гафура all SKUs unique');

const droppedRecovered = resolveInvoiceFromCatalogs(
  {
    intent: 'create_order',
    seller_name: 'Бақыт',
    city_name: '',
    customer_name: '',
    payment_raw: 'Наличка',
    is_debt: false,
    is_preorder: false,
    invoice_date: '',
    invoice_time: '',
    pickup_date: '',
    pickup_time: '',
    note: '',
    items: [
      { name: 'порошок', qty: 1, is_gift: false },
      { name: 'шампунь', qty: 2, is_gift: false },
    ],
  },
  `Бақыт\nПорошок 1\nНаличка`,
  [],
  { sellers: smokeSellers, cities, products: smokeCatalog, stockByCityProduct: smokeStock }
);
if (droppedRecovered.resolved.items.some((i) => i.product_id === 'p-shamp')) {
  fail('LLM-only shampoo without a qty line must not enter the draft');
}
if (droppedRecovered.resolved.items.filter((i) => i.product_id === 'p-pow').length !== 1) {
  fail('powder must not duplicate after LLM merge');
}

const aliasSku = smokeDraft(`Айгүл\nшай 3шт\nНаличка`, [{ name: 'ШАЙ ОРГ 500г', qty: 99, is_gift: false }]);
if (aliasSku.resolved.items.length !== 1) fail(`alias SKU merge length ${aliasSku.resolved.items.length}`);
if (aliasSku.resolved.items[0].product_id !== 'p-tea' || aliasSku.resolved.items[0].qty !== 3) {
  fail(`alias SKU must keep line qty 3, got ${JSON.stringify(aliasSku.resolved.items)}`);
}
if (aliasSku.resolved.total_sum !== 2400) fail(`alias SKU total ${aliasSku.resolved.total_sum}`);

const twoUserTea = smokeDraft(`Айгүл\nшай 2шт\nшай 1шт\nНаличка`, [
  { name: 'ШАЙ ОРГ 500г', qty: 3, is_gift: false },
]);
const twoUserTeaLines = twoUserTea.resolved.items.filter((i) => i.product_id === 'p-tea');
if (twoUserTeaLines.length !== 2) fail(`two user tea lines ${twoUserTeaLines.length}`);
if (twoUserTeaLines.reduce((s, i) => s + i.qty, 0) !== 3) fail('two user tea lines must total 3');
if (twoUserTea.warnings.some((w) => w.code === 'product_merge_ambiguous')) {
  fail('two explicit tea lines are not an LLM merge conflict');
}

const kremFilled = smokeDraft(`Айгүл\nКрем 3\nНаличка`, [
  { name: 'Крем дневной', qty: 99, is_gift: false },
]);
if (kremFilled.resolved.items.length !== 1) fail(`unique LLM SKU fill length ${kremFilled.resolved.items.length}`);
if (kremFilled.resolved.items[0].product_id !== 'p-krem1' || kremFilled.resolved.items[0].qty !== 3) {
  fail('unique LLM SKU may fill one ambiguous line but must keep line qty');
}
if (kremFilled.errors.some((e) => e.code === 'product_ambiguous')) {
  fail('unique cream SKU fill should clear product_ambiguous');
}

const kremConflict = smokeDraft(`Айгүл\nКрем 3\nНаличка`, [
  { name: 'Крем дневной', qty: 3, is_gift: false },
  { name: 'Крем ночной', qty: 3, is_gift: false },
]);
if (kremConflict.resolved.items.length !== 1) fail(`ambiguous cream must stay one line ${kremConflict.resolved.items.length}`);
if (!kremConflict.resolved.items[0].unresolved) fail('do not guess cream SKU when LLM lists both');
if (!kremConflict.warnings.some((w) => w.code === 'product_merge_ambiguous')) {
  fail('need product_merge_ambiguous when several SKUs map to one line');
}
if (kremConflict.can_confirm) fail('merge-ambiguous cream cannot confirm');

const twoPowCatalog = [
  ...smokeCatalog,
  { id: 'p-pow500', name: 'ПОРОШОК ОРГ 500г', unit: 'g', price_retail: 1500, is_active: true },
];
const twoPow = resolveInvoiceFromCatalogs(
  {
    intent: 'create_order',
    seller_name: '',
    city_name: '',
    customer_name: '',
    payment_raw: 'Наличка',
    is_debt: false,
    is_preorder: false,
    invoice_date: '',
    invoice_time: '',
    pickup_date: '',
    pickup_time: '',
    note: '',
    items: [{ name: 'ПОРОШОК ОРГ 250г', qty: 1, is_gift: false }],
  },
  `Айгүл\nПорошок 1\nПорошок 2\nНаличка`,
  [],
  { sellers: smokeSellers, cities, products: twoPowCatalog, stockByCityProduct: smokeStock }
);
if (twoPow.resolved.items.length !== 2) fail(`two powder lines ${twoPow.resolved.items.length}`);
if (twoPow.resolved.items.some((i) => !i.unresolved)) fail('do not assign one powder SKU to two unresolved lines');
if (!twoPow.warnings.some((w) => w.code === 'product_merge_ambiguous')) fail('two powder lines + one SKU is merge-ambiguous');
if (twoPow.can_confirm) fail('ambiguous powder merge cannot confirm');

const unknownKeep = smokeDraft(`Арна\nнесуществующийxyz 2шт\nНаличка`);
const unknownLine = unknownKeep.resolved.items.find((i) => /несуществующий/i.test(i.raw_name));
if (!unknownLine || !unknownLine.unresolved || unknownLine.qty !== 2) fail('unknown line must stay unresolved with source qty');
if (!unknownKeep.errors.some((e) => e.code === 'product_not_found')) fail('unknown needs correction error');
if (unknownKeep.can_confirm) fail('unknown cannot confirm');

const zeroStock = resolveInvoiceFromCatalogs(
  {
    intent: 'create_order',
    seller_name: 'Марат',
    city_name: 'Алматы',
    customer_name: '',
    payment_raw: 'нал',
    is_debt: false,
    is_preorder: false,
    invoice_date: '',
    invoice_time: '',
    pickup_date: '',
    pickup_time: '',
    note: '',
    items: [{ name: 'шай', qty: 3, is_gift: false }],
  },
  `Марат Алматы\nшай 3шт\nнал`,
  [],
  {
    sellers: otherSellers,
    cities,
    products,
    stockByCityProduct: new Map([['c2:p-tea', 0]]),
  }
);
if (!zeroStock.resolved.items.some((i) => i.product_id === 'p-tea' && i.qty === 3)) fail('zero stock keeps tea');
if (!zeroStock.warnings.some((w) => w.code === 'insufficient_stock')) fail('zero stock warning');
if (zeroStock.errors.some((e) => e.code === 'insufficient_stock')) fail('zero stock must not be a blocking error list hide');
if (zeroStock.can_confirm) fail('zero stock cannot confirm');

const reservedAvail = resolveInvoiceFromCatalogs(
  baseParsed({
    seller_name: 'Марат',
    payment_raw: 'нал',
    is_preorder: false,
    items: [{ name: 'шай', qty: 3, is_gift: false }],
  }),
  `Марат\nшай 3шт\nнал`,
  [],
  {
    sellers: otherSellers,
    cities,
    products,
    stockByCityProduct: new Map([['c2:p-tea', 1]]),
  }
);
if (!reservedAvail.warnings.some((w) => w.code === 'insufficient_stock')) {
  fail('available=1 must block sale of 3');
}
if (!reservedAvail.resolved.items.some((i) => i.product_id === 'p-tea' && i.qty === 3)) {
  fail('reserved-aware stock must keep the tea line');
}
if (reservedAvail.can_confirm) fail('available shortfall cannot confirm');

const dupLines = smokeDraft(`Айгүл\nшай 2шт\nшай 1шт\nНаличка`);
const dupTea = dupLines.resolved.items.filter((i) => i.product_id === 'p-tea');
if (dupTea.length !== 2 || dupTea.reduce((s, i) => s + i.qty, 0) !== 3) {
  fail(`duplicate tea lines ${JSON.stringify(dupTea)}`);
}

if (!parseInvoiceItemLines(SAMPLE).some((i) => i.qty === 2 && /порошок/i.test(i.name))) {
  fail('packed invoice qty-first lines must parse');
}

const updateRoute = read('app/api/assistant/orders/update/route.ts');
if (updateRoute.includes('parseInvoiceItemLines') || updateRoute.includes('invoiceHeaderSellerName')) {
  fail('card save must not re-parse the original invoice text');
}
if (!updateRoute.includes('applyDraftEdit') || !updateRoute.includes('qty: Number(row.qty)')) {
  fail('card save must keep edited qty');
}
if (!updateRoute.includes('payment_type')) fail('card save must keep edited payment');
if (updateRoute.includes("rpc('confirm_order'")) fail('update must not confirm');

if (resolve.includes('parsed.is_preorder === true || keywords.is_preorder')) {
  fail('must not trust LLM preorder from a date');
}

const parse = read('lib/assistant/invoiceParse.ts');
if (!parse.includes('invoiceModelName')) fail('invoice model split');
if (!parse.includes('OPENAI_INVOICE_MODEL') && !read('lib/assistant/runModel.ts').includes('OPENAI_INVOICE_MODEL')) {
  fail('OPENAI_INVOICE_MODEL must be readable for a quick revert');
}
if (!read('lib/assistant/limits.ts').includes("ASSISTANT_INVOICE_DEFAULT_MODEL = 'gpt-5.4-mini'")) {
  fail('invoice default model');
}
const corpus = read('scripts/invoice-parse-corpus.ts');
if ((corpus.match(/id: '/g) || []).length < 40) fail('invoice compare corpus must have 40+ cases');
if (!corpus.includes("lang: 'kz'") || !corpus.includes("lang: 'mix'")) fail('corpus must include kz and mixed invoices');
if (!read('scripts/compare-invoice-models.ts').includes('confirm_order')) {
  fail('compare script must explicitly avoid creating orders');
}
if (!read('lib/assistant/runModel.ts').includes("model: modelName()")) fail('Q&A still uses modelName');
if (!parse.includes('это НЕ Kaspi')) fail('parse prompt paid vs method');
if (!parse.includes('qty может стоять до или после')) fail('parse prompt qty both sides');
if (!parse.includes('Клиент и телефон НЕ обязательны')) fail('parse prompt customer optional');
if (!parse.includes('НЕ отвечай остатками')) fail('parse prompt must not route invoices to stock Q&A');
const lines = read('lib/assistant/invoiceLines.ts');
if (!lines.includes('invoiceHeaderSellerName')) fail('header seller extractor');
if (!lines.includes('mergeParsedInvoiceItems')) fail('keep mergeParsedInvoiceItems');
if (!lines.includes('штук(?:а|и)?')) fail('keep шт/штук unit token');
const invoiceSellerSrc = read('lib/assistant/invoiceSeller.ts');
if (!invoiceSellerSrc.includes('invoiceHeaderSellerName')) fail('seller resolve must prefer header line');
if (!parse.includes('НЕ делают предзаказ')) fail('parse prompt date is not preorder');
if (!parse.includes('invoice_date')) fail('parse schema invoice_date');
if (!parse.includes('invoice_date/invoice_time')) fail('parse prompt sale datetime fields');
if (parse.includes('запиши их в pickup_date/pickup_time как данные накладной')) {
  fail('sale datetime must not be written to pickup_*');
}
if (!parse.includes('Заказ от')) fail('parse prompt Заказ от seller');
if (!parse.includes('тапсырысы')) fail('parse prompt тапсырысы seller');
if (!parse.includes('unsupported')) fail('parse prompt unsupported ops');
if (!parse.includes('даже без продавца')) fail('create_order without seller');
if (!parse.includes('это данные клиента, не товар')) fail('parse prompt client label is not a product');
if (!parse.includes('строка 1 продавец')) fail('parse prompt positional format');
if (!read('lib/assistant/invoiceLayout.ts').includes('splitInvoiceLayout')) fail('positional layout splitter');
if (!read('lib/assistant/invoiceLines.ts').includes('splitInvoiceLayout')) fail('item parse must skip seller/customer lines');
if (!lines.includes('isInvoiceCustomerLine') || !lines.includes('itemLooksLikeLabeledCustomer')) {
  fail('customer labeled lines must not parse as items');
}
if (!invoiceResolveSrc.includes('itemLooksLikeLabeledCustomer')) fail('resolver must drop labeled-customer LLM items');
if (!lines.includes('retainInvoiceItemsWithQtyEvidence') || !lines.includes('peelInvoiceHeaderCity')) {
  fail('qty evidence and header city peel');
}
if (!parse.includes('retainInvoiceItemsWithQtyEvidence') || !parse.includes('peelInvoiceHeaderCity')) {
  fail('normalize must peel city and drop qty-less LLM items');
}
if (!invoiceResolveSrc.includes('retainInvoiceItemsWithQtyEvidence')) fail('resolver must drop qty-less LLM items');
if (!corpus.includes("id: 'edge-13'")) fail('C000046 regression belongs in the corpus');
if (!parse.includes('новая накладная в долг')) fail('parse prompt debt sale vs repayment');
if (!parse.includes('firstInvoiceDateInText') || !parse.includes('pickupDateFromIssueText')) {
  fail('normalize must reuse invoice date helpers');
}
if (!invoiceResolveSrc.includes('firstInvoiceDateInText') || !invoiceResolveSrc.includes('pickupDateFromIssueText')) {
  fail('resolver must reuse the same date helpers');
}
if (!corpus.includes("id: 'ru-06'") || !corpus.includes("id: 'ru-13'") || !corpus.includes("id: 'mix-11'")) {
  fail('corpus must keep date and debt regression ids');
}
if (!corpus.includes("id: 'kz-12'") || !corpus.includes("id: 'mix-08'") || !corpus.includes("id: 'edge-01'")) {
  fail('corpus must keep previously fixed ids');
}
const invoiceDateTimeFn = invoiceResolveSrc.slice(
  invoiceResolveSrc.indexOf('export function invoiceDateTime'),
  invoiceResolveSrc.indexOf('export function toDraftPreview')
);
if (/invoice_date\s*=\s*[^\n]*parsed\.pickup_date/.test(invoiceDateTimeFn)) {
  fail('invoiceDateTime must not use pickup as sale date');
}
if (!invoiceDateTimeFn.includes('parsed.invoice_date')) fail('invoiceDateTime must read invoice_date');
if (!read('lib/assistant/resolveOrder.ts').includes('Накладная:')) fail('invoice datetime comment');
if (!read('app/api/assistant/orders/update/route.ts').includes('invoice_date')) fail('update API invoice_date');
if (!corpus.includes('invoiceDateIncludes') || !corpus.includes('pickupDateIncludes')) {
  fail('corpus must split invoice vs pickup dates');
}
if (corpus.includes('dateIncludes')) fail('do not score sale date via pickup/note blob');
if (!corpus.includes("intent: 'unsupported'")) fail('corpus unsupported cases');
if (!read('scripts/compare-invoice-models.ts').includes('invoiceDateIncludes')) {
  fail('compare scorer must check invoice_date separately');
}
if (read('scripts/compare-invoice-models.ts').includes('${got.pickup_date} ${got.pickup_time} ${got.note}')) {
  fail('compare must not treat pickup as sale date');
}

console.log('assistant-invoice-daily checks ok');
