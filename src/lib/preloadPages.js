// Warm every page chunk after the first paint so navigating is instant (no blank/loading frame).
const loaders = [
  () => import('@/components/AccountingPage'),
  () => import('@/components/BillingPage'),
  () => import('@/components/CashPage'),
  () => import('@/components/CommunicationCenterPage'),
  () => import('@/components/ConditionalProfileModal'),
  () => import('@/components/ControlCentrePage'),
  () => import('@/components/Dashboard'),
  () => import('@/components/DebugUserContext'),
  () => import('@/components/GuestProfilesPage'),
  () => import('@/components/GuestsPage'),
  () => import('@/components/LandingPage'),
  () => import('@/components/OwnerDashboardPage'),
  () => import('@/components/PoolPage'),
  () => import('@/components/ProcurementPage'),
  () => import('@/components/RealAccountSetup'),
  () => import('@/components/RecipesPage'),
  () => import('@/components/ReconciliationPage'),
  () => import('@/components/Reports'),
  () => import('@/components/ReservationOperationsPage'),
  () => import('@/components/ReservationsPage'),
  () => import('@/components/RoomsPage'),
  () => import('@/components/ServicesPage'),
  () => import('@/components/SettingsPage'),
  () => import('@/components/StaffPage'),
  () => import('@/components/TasksPage'),
  () => import('@/components/inventory/InventoryPage'),
  () => import('@/components/pool/PoolCheckInForm'),
  () => import('@/components/restaurant/RestaurantPage'),
  () => import('@/components/revenue/RevenuePage'),
  () => import('@/components/staff/StaffTimeAttendancePage'),
  () => import('@/components/supermarket/SupermarketPage')
];

export function preloadAllPages() {
  const run = () => loaders.forEach((load, i) => setTimeout(() => { load().catch(() => {}); }, i * 40));
  if (typeof window === 'undefined') return;
  if ('requestIdleCallback' in window) window.requestIdleCallback(run, { timeout: 3000 });
  else setTimeout(run, 1500);
}
