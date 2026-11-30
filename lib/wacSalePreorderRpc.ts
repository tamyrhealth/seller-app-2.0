/**
 * 5.21E-B6.2: WAC wiring inside existing sale/preorder session bodies.
 * Does not wrap Phase 2 RPCs. Does not activate WAC. Cancel/goods/transfer are B6.3.
 */

export const WAC_CONFIRM_SESSION_BODY = 'confirm_order__session_body' as const;
export const WAC_FULFILL_SESSION_BODY = 'fulfill_preorder__session_body' as const;
export const WAC_CONFIRM_WRAPPER = 'confirm_order' as const;
export const WAC_FULFILL_WRAPPER = 'fulfill_preorder' as const;
