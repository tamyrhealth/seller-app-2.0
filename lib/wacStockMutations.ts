/**
 * 5.21E-B5: catalog of stock qty mutation paths and WAC lock protocol.
 * Does not rewrite Production RPCs. Guards fire only when WAC is active.
 */

export const WAC_STOCK_CATALOG_RPC = 'admin_wac_stock_mutation_catalog' as const;
export const WAC_STOCK_ADJUST_RPC = 'admin_wac_inventory_adjust' as const;
export const WAC_LOCK_FOR_STOCK = 'wac_lock_for_stock' as const;

/** Take these locks in this order to avoid deadlock with city sku locks. */
export const WAC_LOCK_PROTOCOL = [
  'wac_lock_product(product_id) in sorted product_id order',
  'inventory_lock_sku(city_id, product_id) / hashtext inv:city (existing RPCs)',
  'row FOR UPDATE on inventory',
] as const;

export type WacStockMutationKind =
  | 'purchase'
  | 'restock_legacy'
  | 'adjust'
  | 'sale'
  | 'preorder_reserve'
  | 'preorder_fulfill'
  | 'sale_cancel'
  | 'goods_issue'
  | 'goods_return'
  | 'transfer_send'
  | 'transfer_receive'
  | 'transfer_shortage'
  | 'transfer_cancel'
  | 'opening'
  | 'direct_sql';

export type WacStockMutationPath = {
  kind: WacStockMutationKind;
  actors: string[];
  qty: string;
  valueToday: string;
  valueWhenWacActive: string;
  idempotency: string;
  bypassRestockType: boolean;
};

export const WAC_STOCK_MUTATION_CATALOG: WacStockMutationPath[] = [
  {
    kind: 'purchase',
    actors: ['wac_receive_lot_apply', 'admin_purchase_lot_receive'],
    qty: 'qty_on_hand + on SKLAD only',
    valueToday: 'ledger + landed; blocked while preparing',
    valueWhenWacActive: 'purchase event + inventory_value',
    idempotency: 'purchase_lots.operation_id + lot status received',
    bypassRestockType: false,
  },
  {
    kind: 'restock_legacy',
    actors: ['apply_inventory_restock', 'apply_inventory_restock__session_body', 'inventory_add_physical'],
    qty: 'qty_on_hand + any city',
    valueToday: 'no ledger; admin locations UI',
    valueWhenWacActive: 'must be forbidden; use purchase lot',
    idempotency: 'client_operations (actor_id, operation_id)',
    bypassRestockType: true,
  },
  {
    kind: 'adjust',
    actors: ['apply_inventory_adjust', 'apply_inventory_adjust__session_body', 'inventory_set_physical'],
    qty: 'qty_on_hand set (must stay >= qty_reserved)',
    valueToday: 'no reason, no ledger',
    valueWhenWacActive: 'admin_wac_inventory_adjust with reason + value_delta',
    idempotency: 'client_operations',
    bypassRestockType: true,
  },
  {
    kind: 'sale',
    actors: ['confirm_order', 'confirm_order__session_body', 'inventory_deduct_available'],
    qty: 'qty_on_hand - (available, not reserved bucket)',
    valueToday: 'cost_price_snapshot on items; no WAC ledger',
    valueWhenWacActive: 'sale event; inventory_value -= qty * unit_wac',
    idempotency: 'confirm_order (idempotency_actor_id, idempotency_key)',
    bypassRestockType: false,
  },
  {
    kind: 'preorder_reserve',
    actors: ['inventory_reserve_up_to', 'inventory_allocate_pending_preorders'],
    qty: 'qty_reserved only; qty_on_hand unchanged',
    valueToday: 'no value change',
    valueWhenWacActive: 'no value change (reserved already in on_hand)',
    idempotency: 'order line reserve',
    bypassRestockType: false,
  },
  {
    kind: 'preorder_fulfill',
    actors: ['fulfill_preorder', 'fulfill_preorder__session_body', 'inventory_fulfill_sku'],
    qty: 'qty_on_hand - and qty_reserved -',
    valueToday: 'snapshot already at confirm; stock drops at fulfill',
    valueWhenWacActive: 'sale/cogs at fulfill not confirm',
    idempotency: 'preorder_status',
    bypassRestockType: false,
  },
  {
    kind: 'sale_cancel',
    actors: ['apply_order_cancel', 'apply_order_cancel_report', 'cancel_order', 'inventory_release_reserve'],
    qty: 'restore on_hand if deducted; release reserve if preorder pending',
    valueToday: 'no WAC ledger restore',
    valueWhenWacActive: 'cancel_restore event + inventory_value +',
    idempotency: 'order status canceled',
    bypassRestockType: false,
  },
  {
    kind: 'goods_issue',
    actors: ['admin_seller_goods_issue', 'admin_seller_goods_issue_post', 'admin_seller_goods_advance'],
    qty: 'qty_on_hand -',
    valueToday: 'no WAC ledger',
    valueWhenWacActive: 'goods_out event',
    idempotency: 'client_operations / issue id',
    bypassRestockType: false,
  },
  {
    kind: 'goods_return',
    actors: ['admin_seller_goods_return', 'admin_seller_goods_return__session_body'],
    qty: 'qty_on_hand +',
    valueToday: 'no WAC ledger',
    valueWhenWacActive: 'goods_in event; not a purchase',
    idempotency: 'issue return flag',
    bypassRestockType: true,
  },
  {
    kind: 'transfer_send',
    actors: ['create_stock_transfer', 'create_stock_transfer__session_body'],
    qty: 'from qty_on_hand - ; in-transit remaining +',
    valueToday: 'company qty unchanged',
    valueWhenWacActive: 'inventory_value unchanged',
    idempotency: 'client_operations + transfer id',
    bypassRestockType: false,
  },
  {
    kind: 'transfer_receive',
    actors: ['receive_stock_transfer', 'receive_stock_transfer__session_body'],
    qty: 'in-transit - ; to qty_on_hand +',
    valueToday: 'company qty unchanged',
    valueWhenWacActive: 'inventory_value unchanged',
    idempotency: 'client_operations',
    bypassRestockType: false,
  },
  {
    kind: 'transfer_shortage',
    actors: ['write_off_stock_transfer_shortage'],
    qty: 'in-transit remaining - (lost)',
    valueToday: 'company qty down; no WAC ledger',
    valueWhenWacActive: 'shortage event; inventory_value -',
    idempotency: 'transfer shortage write-off',
    bypassRestockType: false,
  },
  {
    kind: 'transfer_cancel',
    actors: ['cancel_stock_transfer', 'cancel_stock_transfer__session_body'],
    qty: 'in-transit - ; from qty_on_hand +',
    valueToday: 'company qty unchanged',
    valueWhenWacActive: 'inventory_value unchanged',
    idempotency: 'transfer status cancelled',
    bypassRestockType: false,
  },
  {
    kind: 'opening',
    actors: ['admin_wac_opening_apply'],
    qty: 'no physical qty change',
    valueToday: 'sets inventory_value; blocked from activating WAC',
    valueWhenWacActive: 'must already be applied before active',
    idempotency: 'fixed opening operation_id + events unique',
    bypassRestockType: false,
  },
  {
    kind: 'direct_sql',
    actors: ['service_role', 'table owner', 'postgres'],
    qty: 'any',
    valueToday: 'P0 revokes authenticated/anon table writes',
    valueWhenWacActive: 'circuit-breaker unless wac_mutation_grant for this statement+product',
    idempotency: 'none',
    bypassRestockType: true,
  },
];

export const WAC_RESTOCK_BYPASSES = WAC_STOCK_MUTATION_CATALOG.filter((p) => p.bypassRestockType).map((p) => p.kind);
