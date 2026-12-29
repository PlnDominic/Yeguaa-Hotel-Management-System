// Warm every page chunk after the first paint so navigating is instant (no blank/loading frame).
const loaders = [
  () => import('@/views/LoginPage'),
  () => import('@/views/ChangePasswordPage'),
  () => import('@/views/RequestAccessPage'),
  () => import('@/components/AccountingPage'),
  () => import('@/components/BillingPage'),
  () => import('@/components/CashPage'),
  () => import('@/components/CommunicationCenterPage'),
  () => import('@/components/ConditionalProfileModal'),
  () => import('@/components/ControlCentrePage'),
  () => import('@/components/Dashboard'),
  () => import('@/components/GuestProfilesPage'),
  () => import('@/components/GuestsPage'),
  () => import('@/components/LandingPage'),
  () => import('@/components/PoolPage'),
  () => import('@/components/ProcurementPage'),
  () => import('@/components/RecipesPage'),
  () => import('@/components/ReconciliationPage'),
  () => import('@/components/Reports'),
  () => import('@/components/ReservationOperationsPage'),
  () => import('@/components/ReservationsPage'),
  () => import('@/components/ServicesPage'),
  () => import('@/components/SettingsPage'),
  () => import('@/components/StaffPage'),
  () => import('@/components/TasksPage'),
  () => import('@/components/inventory/InventoryPage'),
  () => import('@/components/pool/PoolCheckInForm'),
  () => import('@/components/kitchen/KitchenDepartmentPage'),
  () => import('@/components/restaurant/RestaurantPage'),
  () => import('@/components/revenue/RevenuePage'),
  () => import('@/components/staff/StaffTimeAttendancePage')
];

// Weak signal or data-saver on: do not spend the user's bandwidth warming 27 pages they may never open.
const slowConnection = () => {
  const c = typeof navigator !== 'undefined' && (navigator.connection || navigator.mozConnection || navigator.webkitConnection);
  return !!c && (c.saveData || /(^|-)2g$/.test(c.effectiveType || ''));
};

export function preloadAllPages() {
  if (slowConnection()) return;
  const run = () => loaders.forEach((load, i) => setTimeout(() => { load().catch(() => {}); }, i * 40));
  if (typeof window === 'undefined') return;
  if ('requestIdleCallback' in window) window.requestIdleCallback(run, { timeout: 3000 });
  else setTimeout(run, 1500);
}
