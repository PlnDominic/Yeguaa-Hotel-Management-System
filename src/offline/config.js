// Same-origin Next.js API routes (src/app/api). Override with NEXT_PUBLIC_API_URL to point elsewhere.
export const API_BASE_URL = process.env.NEXT_PUBLIC_API_URL || '/api';

// Offline behaviour, in one place.
//
// Reads: every successful Supabase REST GET is kept on the device and served when there is no connection.
// Writes: only tables listed here may be made offline. They are low-risk, one-row-at-a-time records that the
// server can validate again on upload. Everything else (payments, invoices, cash, accounting, reservations,
// room status, users, permissions, stock movements and every RPC) needs a connection, on purpose, so that
// two devices can never both sell the same room or settle the same bill.
// Every table can be written offline except these: who a user is and what they may do, and approvals (a second person
// must approve, so an approval cannot be made from a disconnected device). The server re-checks every upload; what it
// refuses lands in "need attention".
export const OFFLINE_DENY_TABLES = ['user_profiles', 'user_permissions', 'user_page_permissions', 'approval_requests', 'sessions', 'staff_credentials'];
export const tableQueueable = (table) => !!table && table !== 'rpc' && !OFFLINE_DENY_TABLES.includes(table);

// Server functions that only read are answered from the saved copy of their last result.
export const READ_RPC = /^(get_|list_|detect_|my_day_summary$|my_staff_profile$|stock_|kitchen_queue$|kitchen_day_report$|waiter_day_orders$|checkout_folio$|owner_dashboard$|recon_daily$|recipe_costing$|gl_|revenue_report$|over_short_report$|petty_cash_balance$|housekeeping_daily_report$|payroll_prepare_preview$)/;
// Server functions that must never run from the offline queue.
export const NEVER_OFFLINE_RPC = /^(run_sql_query|payroll_decide|payroll_pay|payroll_delete_draft|reopen_period|reopen_day|permanently_delete_guest|void_cash_up|inventory_remove_item|inventory_writeoff_and_remove|report_stay_change|inventory_set_unit_cost|inventory_set_stock|close_my_frontdesk_day|reopen_frontdesk_day|admin_delete_duplicate_payment|release_alert_dispatch|send_notification_to_users|settle_reservation_deposit|request_deposit_refund)$/;
export const rpcQueueable = (name) => !!name && !READ_RPC.test(name) && !NEVER_OFFLINE_RPC.test(name);

// Rows made offline keep the time they were made, not the time they were uploaded.
export const OFFLINE_STAMP_TABLES = ['restaurant_orders', 'restaurant_order_items', 'inventory_transactions'];

export const READ_CACHE_MAX_ENTRIES = 600;
export const READ_CACHE_MAX_BYTES = 2 * 1024 * 1024; // per response
export const READ_CACHE_MAX_AGE_MS = 14 * 24 * 60 * 60 * 1000; // two weeks
export const SMS_MAX_AGE_MS = 12 * 60 * 60 * 1000; // queued texts older than this are dropped
