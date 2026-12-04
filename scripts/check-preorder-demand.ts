import { buildPreorderDemandRows, countUncoveredPreorderOrders } from '../lib/preorderDemand';
import { readFileSync } from 'fs';
import { join } from 'path';
import { availableQty } from '../lib/inventoryAvailable';

function fail(msg: string): never {
  console.error('FAIL', msg);
  process.exit(1);
}

if (availableQty(5, 2) !== 3) fail('available 5-2');
if (availableQty(-1, 0) !== 0) fail('negative on-hand available 0');

const rows = buildPreorderDemandRows([
  {
    id: 'o1',
    order_number: 'A-1',
    seller_id: 's1',
    city_id: 'c1',
    seller_name: 'Galia',
    city_name: 'Almaty',
    order_items: [
      { product_id: 'p1', product_name_snapshot: 'Oil', qty: 5, qty_reserved: 2 },
      { product_id: 'p2', product_name_snapshot: 'Gift', qty: 1, qty_reserved: 1 },
    ],
  },
]);
if (rows.length !== 2) fail('two item rows');
const oil = rows.find((r) => r.product_id === 'p1');
if (!oil || oil.uncovered !== 3 || oil.reserved !== 2 || oil.qty !== 5) fail('uncovered is not reserved');
const gift = rows.find((r) => r.product_id === 'p2');
if (!gift || gift.uncovered !== 0) fail('fully reserved is not demand');
const uncoveredOnly = rows.filter((r) => r.uncovered > 0);
if (uncoveredOnly.length !== 1) fail('demand list hides covered lines');
if (oil.seller_name !== 'Galia' || oil.city_name !== 'Almaty' || oil.order_number !== 'A-1') {
  fail('demand must keep seller/city/order');
}

if (
  countUncoveredPreorderOrders([
    {
      id: 'o1',
      seller_id: 's1',
      city_id: 'c1',
      order_items: [
        { product_id: 'p1', qty: 5, qty_reserved: 2 },
        { product_id: 'p2', qty: 1, qty_reserved: 1 },
      ],
    },
    {
      id: 'o2',
      seller_id: 's2',
      city_id: 'c2',
      order_items: [{ product_id: 'p1', qty: 2, qty_reserved: 0 }],
    },
    {
      id: 'o3',
      seller_id: 's1',
      city_id: 'c1',
      order_items: [{ product_id: 'p1', qty: 1, qty_reserved: 1 }],
    },
  ]) !== 2
) {
  fail('badge counts unique uncovered orders across all cities');
}

const loc = readFileSync(join(process.cwd(), 'app/admin/locations/page.tsx'), 'utf8');
if (!loc.includes("locationsTab === 'preorders'")) fail('locations uncovered preorders tab');
if (!loc.includes('countUncoveredPreorderOrders')) fail('tab badge uses unique order count');
const stockIdx = loc.indexOf("{locationsTab === 'stock' ? (");
const panelIdx = loc.lastIndexOf('<PreorderDemandPanel');
if (panelIdx < 0) fail('demand panel missing');
if (stockIdx > 0 && panelIdx > stockIdx) fail('demand panel must not sit in the stock tab');
if (!loc.includes('locations.tabUncoveredPreorders')) fail('preorders tab i18n');
if (!loc.includes('bg-red-600') || !loc.includes('ring-red-400')) fail('alert styling when uncovered exist');

console.log('OK');
