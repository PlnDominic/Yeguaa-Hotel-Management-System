const test = require('node:test');
const assert = require('node:assert');
const path = require('node:path');
const supaPath = require.resolve('@supabase/supabase-js', { paths: [path.join(__dirname, '..')] });
require.cache[supaPath] = { id: supaPath, filename: supaPath, loaded: true, exports: { createClient: () => ({}) } };

const catalog = require('../../lib/pageCatalog');
const { handleSetPagePermissions, handleCreateUser } = require('../adminUserHandlers');
const { pageAllows } = require('../auth');

process.env.SUPABASE_SERVICE_KEY = 'service';

test('catalog: paths and names resolve to page keys', () => {
  assert.strictEqual(catalog.pageKeyForPath('/restaurant'), 'bar');
  assert.strictEqual(catalog.pageKeyForPath('/offline/rooms'), 'rooms');
  assert.strictEqual(catalog.pageKeyForPath('/guest-profiles'), 'guests');
  assert.strictEqual(catalog.pageKeyForPath('/bookings'), 'reservations');
  assert.strictEqual(catalog.pageKeyForPath('/'), 'dashboard');
  assert.strictEqual(catalog.pageKeyForPath('/time-attendance'), null);
  assert.strictEqual(catalog.pageKeyForName('Bar'), 'bar');
  assert.strictEqual(catalog.pageKeyForName('Access Control'), null);
});

test('catalog: actions always imply view', () => {
  assert.deepStrictEqual(catalog.normalizeGrant({ edit: true }), { view: true, create: false, edit: true, delete: false });
  assert.deepStrictEqual(catalog.normalizeGrant({}), { view: false, create: false, edit: false, delete: false });
});

test('catalog: rows round-trip and unknown pages are rejected', () => {
  const rows = catalog.mapToRows('u1', { rooms: { view: true, edit: true } }, 'admin1');
  assert.deepStrictEqual(rows, [{ user_id: 'u1', page_key: 'rooms', can_view: true, can_create: false, can_edit: true, can_delete: false, updated_by: 'admin1' }]);
  assert.deepStrictEqual(catalog.rowsToMap(rows), { rooms: { view: true, create: false, edit: true, delete: false } });
  assert.throws(() => catalog.mapToRows('u1', { payroll: { view: true } }), /Unknown page/);
  assert.throws(() => catalog.mapToRows('u1', [1]), /object/);
});

test('catalog: defaults follow role and department', () => {
  assert.strictEqual(catalog.defaultAccess({ role: 'staff', department: 'Front Desk' }, 'reservations').view, true);
  assert.strictEqual(catalog.defaultAccess({ role: 'staff', department: 'Front Desk' }, 'staff').view, false);
  assert.strictEqual(catalog.defaultAccess({ role: 'staff', department: 'Food & Beverage' }, 'bar').delete, true);
  assert.strictEqual(catalog.defaultAccess({ role: 'manager' }, 'accounting').edit, true);
});

test('catalog: Food & Beverage staff cannot manage the menu, stock, purchasing or recipes; the F&B manager can', () => {
  const waiter = { role: 'staff', department: 'Food & Beverage' };
  for (const page of ['menu', 'inventory', 'procurement', 'recipes']) {
    assert.strictEqual(catalog.defaultAccess(waiter, page).view, false, `waiter ${page}`);
  }
  assert.strictEqual(catalog.defaultAccess(waiter, 'bar').create, true);
  assert.strictEqual(catalog.defaultAccess(waiter, 'pool').edit, true);
  const fbm = { role: 'fb_manager', department: 'Food & Beverage' };
  for (const page of ['menu', 'inventory', 'recipes', 'bar', 'pool']) assert.strictEqual(catalog.defaultAccess(fbm, page).delete, true, `fb manager ${page}`);
  // purchasing and money stay with finance and the hotel's managers; the F&B manager is not a hotel manager
  assert.strictEqual(catalog.defaultAccess(fbm, 'procurement').view, false);
  assert.strictEqual(catalog.defaultAccess(fbm, 'accounting').view, false);
  assert.strictEqual(catalog.isFullAccessRole('fb_manager'), false);
  assert.ok(catalog.PAGE_KEYS.includes('menu'));
  assert.strictEqual(catalog.pageKeyForPath('/restaurant'), 'bar');
});

test('catalog: the housekeeping manager gets rooms, tasks, services and stock, but not the hotel-wide pages', () => {
  const hk = { role: 'housekeeping_manager', department: 'Housekeeping' };
  for (const page of ['rooms', 'tasks', 'services', 'inventory', 'dashboard']) assert.strictEqual(catalog.defaultAccess(hk, page).edit, true, page);
  for (const page of ['billing', 'accounting', 'staff', 'reports', 'menu']) assert.strictEqual(catalog.defaultAccess(hk, page).view, false, page);
  assert.strictEqual(catalog.isFullAccessRole('housekeeping_manager'), false);
  assert.deepStrictEqual([...catalog.DEPARTMENT_MANAGER_ROLES].sort(), ['fb_manager', 'housekeeping_manager']);
});

const makeAdmin = (role, { target = { user_id: 't1', email: 'a@b.com', role: 'staff' } } = {}) => {
  const log = { upserts: [], deletes: [] };
  const supabase = {
    from: (table) => {
      const q = {
        select: () => q,
        eq: (c, v) => { q._eq = [c, v]; return q; },
        maybeSingle: async () => ({ data: q._eq?.[1] === target.user_id ? target : null }),
        upsert: async (rows, opts) => { log.upserts.push({ table, rows, opts }); return { error: null }; },
        delete: () => { q._delete = true; return q; },
        not: async (c, op, v) => { log.deletes.push({ table, not: [c, op, v], eq: q._eq }); return { error: null }; },
        then: (resolve) => { log.deletes.push({ table, all: true, eq: q._eq }); resolve({ error: null }); },
      };
      return q;
    },
  };
  return { fn: async () => ({ supabase, user: { id: 'admin1' }, role }), log };
};

test('only administrators can save page permissions', async () => {
  for (const role of ['manager', 'staff']) {
    const { fn } = makeAdmin(role);
    assert.strictEqual((await handleSetPagePermissions('Bearer x', { userId: 't1', permissions: {} }, fn)).status, 403);
  }
});

test('saves the matrix and removes pages that are no longer sent', async () => {
  const { fn, log } = makeAdmin('admin');
  const r = await handleSetPagePermissions('Bearer x', { userId: 't1', permissions: { rooms: { view: true }, tasks: { view: true, edit: true } } }, fn);
  assert.strictEqual(r.status, 200);
  assert.strictEqual(log.upserts[0].rows.length, 2);
  assert.strictEqual(log.upserts[0].rows[0].updated_by, 'admin1');
  assert.deepStrictEqual(log.deletes[0].not, ['page_key', 'in', '(rooms,tasks)']);
});

test('null permissions clear the overrides', async () => {
  const { fn, log } = makeAdmin('admin');
  const r = await handleSetPagePermissions('Bearer x', { userId: 't1', permissions: null }, fn);
  assert.strictEqual(r.status, 200);
  assert.strictEqual(log.upserts.length, 0);
  assert.strictEqual(log.deletes[0].all, true);
});

test('rejects unknown pages, missing users, and overrides for managers', async () => {
  const { fn } = makeAdmin('admin');
  assert.strictEqual((await handleSetPagePermissions('Bearer x', { userId: 't1', permissions: { payroll: { view: true } } }, fn)).status, 400);
  assert.strictEqual((await handleSetPagePermissions('Bearer x', { userId: 'nope', permissions: {} }, fn)).status, 404);
  assert.strictEqual((await handleSetPagePermissions('Bearer x', { permissions: {} }, fn)).status, 400);
  const mgr = makeAdmin('admin', { target: { user_id: 't1', email: 'a@b.com', role: 'manager' } });
  assert.strictEqual((await handleSetPagePermissions('Bearer x', { userId: 't1', permissions: { rooms: { view: true } } }, mgr.fn)).status, 400);
  assert.strictEqual((await handleSetPagePermissions('Bearer x', { userId: 't1', permissions: null }, mgr.fn)).status, 200); // clearing is always allowed
});

const authWith = (role, row, error = null) => ({
  role, user: { id: 'u1' },
  callerSupabase: { from: () => { const q = { select: () => q, eq: () => q, maybeSingle: async () => ({ data: row, error }) }; return q; } },
});

test('server page check: managers pass, no row falls back, rows decide per action', async () => {
  assert.strictEqual(await pageAllows(authWith('manager', null), 'rooms', 'delete'), true);
  assert.strictEqual(await pageAllows(authWith('staff', null), 'rooms', 'delete'), true);
  const viewOnly = { can_view: true, can_create: false, can_edit: false, can_delete: false };
  assert.strictEqual(await pageAllows(authWith('staff', viewOnly), 'rooms', 'view'), true);
  assert.strictEqual(await pageAllows(authWith('staff', viewOnly), 'rooms', 'edit'), false);
  assert.strictEqual(await pageAllows(authWith('staff', { ...viewOnly, can_view: false }), 'rooms', 'view'), false);
  assert.strictEqual(await pageAllows(authWith('staff', null, { code: '42P01' }), 'rooms', 'view'), true); // migration not applied yet
  await assert.rejects(pageAllows(authWith('staff', null, { code: 'XX000' }), 'rooms', 'view'));
});

const makeCreate = (role, { pageInsertError = null } = {}) => {
  const log = { inserts: [], deletedAuth: [], deletedRows: [] };
  const supabase = {
    auth: { admin: {
      createUser: async () => ({ data: { user: { id: 'new1' } }, error: null }),
      deleteUser: async (id) => { log.deletedAuth.push(id); return { error: null }; },
    } },
    from: (table) => ({
      insert: (rows) => {
        log.inserts.push({ table, rows });
        const result = { error: table === 'user_page_permissions' ? pageInsertError : null };
        return Object.assign(Promise.resolve(result), { select: () => ({ single: async () => ({ data: { user_id: 'new1' }, error: null }) }) });
      },
      select: () => ({ in: async () => ({ data: [] }) }),
      delete: () => ({ eq: async () => { log.deletedRows.push(table); return { error: null }; } }),
    }),
  };
  return { fn: async () => ({ supabase, user: { id: 'admin1' }, role }), log };
};
const newUser = { email: 'new@hotel.com', password: 'Violet-River-4821', fullName: 'New Person', role: 'staff', department: 'Front Desk' };

test('creating an account can set page permissions in the same request', async () => {
  const { fn, log } = makeCreate('admin');
  const r = await handleCreateUser('Bearer x', { ...newUser, pagePermissions: { rooms: { view: true } } }, fn);
  assert.strictEqual(r.status, 200);
  const page = log.inserts.find((i) => i.table === 'user_page_permissions');
  assert.deepStrictEqual(page.rows.map((x) => [x.user_id, x.page_key, x.can_view, x.can_edit]), [['new1', 'rooms', true, false]]);
});

test('create: invalid or unauthorised page permissions are refused before anything is created', async () => {
  const bad = makeCreate('admin');
  assert.strictEqual((await handleCreateUser('Bearer x', { ...newUser, pagePermissions: { payroll: { view: true } } }, bad.fn)).status, 400);
  assert.strictEqual(bad.log.inserts.length, 0);
  const mgr = makeCreate('manager');
  assert.strictEqual((await handleCreateUser('Bearer x', { ...newUser, pagePermissions: { rooms: { view: true } } }, mgr.fn)).status, 403);
  const adminRole = makeCreate('admin');
  assert.strictEqual((await handleCreateUser('Bearer x', { ...newUser, role: 'manager', pagePermissions: { rooms: { view: true } } }, adminRole.fn)).status, 400);
});

test('create: the account is rolled back if page permissions cannot be saved', async () => {
  const { fn, log } = makeCreate('admin', { pageInsertError: { message: 'boom' } });
  const r = await handleCreateUser('Bearer x', { ...newUser, pagePermissions: { rooms: { view: true } } }, fn);
  assert.strictEqual(r.status, 500);
  assert.deepStrictEqual(log.deletedAuth, ['new1']);
  assert.ok(log.deletedRows.includes('user_profiles'));
});

test('catalog: accounting department and accountant role get the finance pages', () => {
  assert.strictEqual(catalog.defaultAccess({ role: 'staff', department: 'Accounting' }, 'accounting').view, true);
  assert.strictEqual(catalog.defaultAccess({ role: 'staff', department: 'accounting' }, 'reconciliation').edit, true);
  assert.strictEqual(catalog.defaultAccess({ role: 'staff', department: 'Accounting' }, 'rooms').view, false);
  assert.strictEqual(catalog.defaultAccess({ role: 'accountant', department: 'Accounting' }, 'reports').view, true);
  assert.strictEqual(catalog.defaultAccess({ role: 'accountant' }, 'bar').view, false);
});
