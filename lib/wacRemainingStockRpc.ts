/**
 * 5.21E-B6.3: WAC wiring for cancel, goods issue/return, transfers, shortage.
 * Does not activate WAC. Phase 2 wrappers stay. Restock stays blocked when active.
 */

export const WAC_CANCEL_REPORT = 'apply_order_cancel_report' as const;
export const WAC_GOODS_ISSUE_POST = 'admin_seller_goods_issue_post' as const;
export const WAC_GOODS_RETURN_BODY = 'admin_seller_goods_return__session_body' as const;
export const WAC_TRANSFER_CREATE_BODY = 'create_stock_transfer__session_body' as const;
export const WAC_TRANSFER_RECEIVE_BODY = 'receive_stock_transfer__session_body' as const;
export const WAC_TRANSFER_CANCEL_BODY = 'cancel_stock_transfer__session_body' as const;
export const WAC_TRANSFER_SHORTAGE_BODY = 'write_off_stock_transfer_shortage__session_body' as const;
