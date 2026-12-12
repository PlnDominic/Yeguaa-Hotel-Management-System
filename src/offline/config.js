// Same-origin Next.js API routes (src/app/api). Override with NEXT_PUBLIC_API_URL to point elsewhere.
export const API_BASE_URL = process.env.NEXT_PUBLIC_API_URL || '/api';

// Offline behaviour, in one place.
//
// Reads: every successful Supabase REST GET is kept on the device and served when there is no connection.
// Writes: only tables listed here may be made offline. They are low-risk, one-row-at-a-time records that the
// server can validate again on upload. Everything else (payments, invoices, cash, accounting, reservations,
// room status, users, permissions, stock movements and every RPC) needs a connection, on purpose, so that
// two devices can never both sell the same room or settle the same bill.
export const OFFLINE_WRITE_TABLES = [
  'tasks', 'housekeeping_log', 'service_requests', 'notifications',
  // Point of sale: a bar or restaurant sale is an order, its lines and the stock it uses. They upload in that order; the server
  // re-checks everything (day closed, staff, stock) and anything it refuses lands in "need attention".
  'restaurant_orders', 'restaurant_order_items', 'inventory_transactions',
  // Bookings: the server's no-overlap rule decides on upload, so two devices can never both keep the same room and dates.
  'reservations',
];
// Rows made offline keep the time they were made, not the time they were uploaded.
export const OFFLINE_STAMP_TABLES = ['restaurant_orders', 'restaurant_order_items', 'inventory_transactions'];

export const READ_CACHE_MAX_ENTRIES = 600;
export const READ_CACHE_MAX_BYTES = 2 * 1024 * 1024; // per response
export const READ_CACHE_MAX_AGE_MS = 14 * 24 * 60 * 60 * 1000; // two weeks
export const SMS_MAX_AGE_MS = 12 * 60 * 60 * 1000; // queued texts older than this are dropped
