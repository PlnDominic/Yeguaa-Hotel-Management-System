// The pages an administrator can grant or restrict, and the actions on each.
// Shared by the browser (navigation, buttons, the permission editor) and the server (validation),
// so it is plain CommonJS. Keys match the page_key values in user_page_permissions.
const ACTIONS = ['view', 'create', 'edit', 'delete'];

const PAGES = [
  { key: 'dashboard', label: 'Dashboard', group: 'Front Desk', paths: ['', 'dashboard'], legacy: 'Dashboard' },
  { key: 'reservations', label: 'Reservations', group: 'Front Desk', paths: ['reservations', 'bookings'], legacy: 'Reservations' },
  { key: 'rooms', label: 'Rooms', group: 'Front Desk', paths: ['rooms'], legacy: 'Rooms' },
  { key: 'guests', label: 'Guests', group: 'Front Desk', paths: ['guests', 'guest-profiles'], legacy: 'Guests' },
  { key: 'communications', label: 'Communications', group: 'Front Desk', paths: ['communications'], legacy: 'Communications' },
  { key: 'staff', label: 'Staff', group: 'Team', paths: ['staff'], legacy: 'Staff' },
  { key: 'hr', label: 'HR & Payroll', group: 'Team', paths: ['hr'], legacy: 'HR & Payroll' },
  { key: 'tasks', label: 'Tasks', group: 'Team', paths: ['tasks'], legacy: 'Tasks' },
  { key: 'billing', label: 'Billing', group: 'Money', paths: ['billing'], legacy: 'Billing' },
  { key: 'accounting', label: 'Accounting', group: 'Money', paths: ['accounting'], legacy: 'Accounting' },
  { key: 'cash', label: 'Cash & Expenses', group: 'Money', paths: ['cash'], legacy: 'Cash & Expenses' },
  { key: 'reconciliation', label: 'Reconciliation', group: 'Money', paths: ['reconciliation'], legacy: 'Reconciliation' },
  { key: 'operations', label: 'Operations', group: 'Operations', paths: ['operations'], legacy: 'Operations' },
  { key: 'services', label: 'Services', group: 'Operations', paths: ['services'], legacy: 'Services' },
  { key: 'inventory', label: 'Inventory', group: 'Operations', paths: ['inventory'], legacy: 'Inventory' },
  { key: 'procurement', label: 'Procurement', group: 'Operations', paths: ['procurement'], legacy: 'Procurement' },
  { key: 'recipes', label: 'Recipes', group: 'Operations', paths: ['recipes'], legacy: 'Recipes' },
  { key: 'bar', label: 'Bar & Restaurant', group: 'Operations', paths: ['restaurant', 'bar', 'kitchen'], legacy: 'Bar' },
  // A tab of the Bar & Restaurant page: add, edit and price menu items and categories. Kept apart from 'bar' so waiters can sell without changing the menu.
  { key: 'menu', label: 'Menu Management', group: 'Operations', paths: [], legacy: 'Menu Management' },
  { key: 'pool', label: 'Pool', group: 'Operations', paths: ['pool'], legacy: 'Pool' },
  { key: 'revenue', label: 'Revenue', group: 'Admin', paths: ['revenue'], legacy: 'Revenue' },
  { key: 'reports', label: 'Reports', group: 'Admin', paths: ['reports'], legacy: 'Reports' },
];

const PAGE_KEYS = PAGES.map((p) => p.key);
const pageByKey = (key) => PAGES.find((p) => p.key === key) || null;

/** The page a sidebar label or route name (e.g. "Bar", "Restaurant") belongs to, or null. */
const pageKeyForName = (name) => {
  if (name === 'Restaurant' || name === 'Kitchen') return 'bar';   // the kitchen is part of Bar & Restaurant access (the database checks the same page)
  return PAGES.find((p) => p.legacy === name)?.key || null;
};

/** The page a URL path belongs to, or null for pages that are not permission-controlled. */
const pageKeyForPath = (pathname) => {
  const parts = String(pathname || '').split('/').filter(Boolean);
  const first = (parts[0] === 'offline' ? parts[1] : parts[0])?.toLowerCase() || '';
  return PAGES.find((p) => p.paths.includes(first))?.key || null;
};

/** Actions imply view: a row can never allow create/edit/delete on a page the user cannot open. */
const normalizeGrant = (grant = {}) => {
  const create = Boolean(grant.create);
  const edit = Boolean(grant.edit);
  const del = Boolean(grant.delete);
  return { view: Boolean(grant.view) || create || edit || del, create, edit, delete: del };
};

const NO_ACCESS = Object.freeze({ view: false, create: false, edit: false, delete: false });
const FULL_ACCESS = Object.freeze({ view: true, create: true, edit: true, delete: true });

// What the app gives each department before an administrator customises anything.
const DEPARTMENT_PAGES = {
  front_desk: ['dashboard', 'reservations', 'rooms', 'guests', 'billing', 'services', 'bar'],
  housekeeping: ['rooms', 'tasks', 'inventory'],
  // Waiters and bar staff sell and take orders; stock, menu, purchasing and recipes belong to the F&B manager.
  food_beverage: ['bar', 'pool'],
  management: ['dashboard', 'reservations', 'rooms', 'guests', 'staff', 'hr', 'tasks', 'billing', 'services', 'inventory', 'bar', 'reports', 'pool'],
  maintenance: ['dashboard', 'tasks', 'services'],
  pool: ['pool'],
  hr: ['dashboard', 'staff', 'hr', 'reports'],
  human_resources: ['dashboard', 'staff', 'hr', 'reports'],
  // Accounting department: the finance pages plus reports and cash. Database access still follows the 'accountant' role.
  accounting: ['dashboard', 'billing', 'accounting', 'cash', 'reconciliation', 'procurement', 'recipes', 'revenue', 'hr', 'reports', 'tasks'],
};
const FINANCE_PAGES = ['billing', 'accounting', 'reconciliation', 'procurement', 'recipes', 'revenue', 'hr'];

// Department managers: a role of their own, so they get their department's management pages without the hotel-wide
// access of the 'manager' role. Their pages are added to whatever their department already gives them.
const ROLE_PAGES = {
  fb_manager: ['dashboard', 'bar', 'menu', 'inventory', 'recipes', 'pool', 'tasks'],
  housekeeping_manager: ['dashboard', 'rooms', 'tasks', 'services', 'inventory'],
};
// HR staff by role (as well as by department): the HR page, staff records and reports.
const HR_ROLES = ['hr', 'hr_manager', 'human_resources'];
const HR_ROLE_PAGES = ['dashboard', 'staff', 'hr', 'reports', 'tasks'];
const DEPARTMENT_MANAGER_ROLES = Object.keys(ROLE_PAGES);
// Pages Food & Beverage staff do not get by default. The F&B manager manages the menu, stock and recipes; purchasing stays with
// the hotel's managers and finance until the procurement workflow (requisitions, goods received notes) is rebuilt.
const FB_MANAGER_ONLY_PAGES = ['menu', 'inventory', 'procurement', 'recipes'];

const normalizeDepartment = (department) => String(department || '')
  .replace(/\s*&\s*/g, ' ').trim().toLowerCase().replace(/\s+/g, '_');

const isFullAccessRole = (role) => ['admin', 'administrator', 'manager'].includes(role);

/** Starting point shown in the editor: what this user can do today without any saved override. */
const defaultAccess = (user, pageKey) => {
  if (isFullAccessRole(user?.role)) return { ...FULL_ACCESS };
  if (user?.role === 'accountant' && (FINANCE_PAGES.includes(pageKey) || ['dashboard', 'cash', 'reports', 'tasks'].includes(pageKey))) return { ...FULL_ACCESS };
  if (ROLE_PAGES[user?.role]?.includes(pageKey)) return { ...FULL_ACCESS };
  if (HR_ROLES.includes(user?.role) && HR_ROLE_PAGES.includes(pageKey)) return { ...FULL_ACCESS };
  return DEPARTMENT_PAGES[normalizeDepartment(user?.department)]?.includes(pageKey) ? { ...FULL_ACCESS } : { ...NO_ACCESS };
};

/** Turn saved rows ([{page_key, can_view, ...}]) into { [pageKey]: {view, create, edit, delete} }. */
const rowsToMap = (rows) => {
  const map = {};
  for (const row of rows || []) {
    if (!PAGE_KEYS.includes(row.page_key)) continue;
    map[row.page_key] = normalizeGrant({ view: row.can_view, create: row.can_create, edit: row.can_edit, delete: row.can_delete });
  }
  return map;
};

/** Validate an editor payload { [pageKey]: {view, create, edit, delete} } and return table rows. */
const mapToRows = (userId, map, updatedBy = null) => {
  if (!map || typeof map !== 'object' || Array.isArray(map)) throw new Error('Permissions must be an object keyed by page');
  return Object.entries(map).map(([pageKey, grant]) => {
    if (!PAGE_KEYS.includes(pageKey)) throw new Error(`Unknown page: ${pageKey}`);
    const g = normalizeGrant(grant);
    return { user_id: userId, page_key: pageKey, can_view: g.view, can_create: g.create, can_edit: g.edit, can_delete: g.delete, updated_by: updatedBy };
  });
};

module.exports = {
  ACTIONS, PAGES, PAGE_KEYS, FULL_ACCESS, NO_ACCESS, ROLE_PAGES, DEPARTMENT_MANAGER_ROLES, FB_MANAGER_ONLY_PAGES,
  pageByKey, pageKeyForName, pageKeyForPath, normalizeGrant, defaultAccess, isFullAccessRole, rowsToMap, mapToRows,
};
