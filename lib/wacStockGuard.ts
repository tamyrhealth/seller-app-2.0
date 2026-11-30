/**
 * 5.21E-B6.5: WAC mutation grant (not client set_config).
 * Qty changes when active require a server-side grant for this statement + product_ids.
 */

export const WAC_ENTER_STOCK_OP = 'wac_enter_stock_op' as const;
export const WAC_LEAVE_STOCK_OP = 'wac_leave_stock_op' as const;
export const WAC_ADJUST_CONFIRM_ZERO = 'p_confirm_zero_value' as const;
