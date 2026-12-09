const test = require('node:test');
const assert = require('node:assert');
const path = require('node:path');
// the handlers get their own fake clients; keep the real library (and its install quirks) out of the test
const supaPath = require.resolve('@supabase/supabase-js', { paths: [path.join(__dirname, '..')] });
require.cache[supaPath] = { id: supaPath, filename: supaPath, loaded: true, exports: { createClient: () => ({}) } };

const { handleSetPassword, handleDeleteUser, handleCreateUser } = require('../adminUserHandlers');

process.env.SUPABASE_SERVICE_KEY = 'service';

const makeAuth = (role, { admins = 2, target = { user_id: 't1', email: 'kofi@hotel.com', role: 'staff' } } = {}) => {
  const log = { passwords: [], flagged: [], deletedAuth: [], deletedRows: [], order: [] };
  const supabase = {
    auth: { admin: {
      updateUserById: async (id, attrs) => { log.passwords.push({ id, ...attrs }); return { error: null }; },
      deleteUser: async (id) => { log.deletedAuth.push(id); log.order.push('auth'); return { error: null }; },
    } },
    from: (table) => {
      const q = {
        select: (_c, opts) => { q._head = opts?.head; return q; },
        in: () => Promise.resolve({ count: admins, error: null }),
        eq: (_c, v) => {
          if (q._delete) { log.deletedRows.push({ table, v }); log.order.push(table); return Promise.resolve({ error: null }); }
          if (q._update) { log.flagged.push({ table, v, ...q._update }); return Promise.resolve({ error: null }); }
          q._id = v; return q;
        },
        maybeSingle: async () => ({ data: q._id === target.user_id ? target : null }),
        update: (row) => { q._update = row; return q; },
        delete: () => { q._delete = true; return q; },
      };
      return q;
    },
  };
  return { fn: async () => ({ supabase, user: { id: 'me' }, role }), log };
};

test('non-admins cannot set passwords or delete users', async () => {
  const { fn } = makeAuth('manager');
  assert.strictEqual((await handleSetPassword('Bearer x', { userId: 't1' }, fn)).status, 403);
  assert.strictEqual((await handleDeleteUser('Bearer x', { userId: 't1' }, fn)).status, 403);
});

test('reset generates a strong temporary password and forces a change', async () => {
  const { fn, log } = makeAuth('admin');
  const r = await handleSetPassword('Bearer x', { userId: 't1' }, fn);
  assert.strictEqual(r.status, 200);
  assert.ok(r.body.temporaryPassword.length >= 14);
  assert.strictEqual(log.passwords[0].password, r.body.temporaryPassword);
  assert.strictEqual(log.flagged[0].password_change_required, true);
});

test('an admin-chosen password must meet the policy', async () => {
  const { fn, log } = makeAuth('admin');
  assert.strictEqual((await handleSetPassword('Bearer x', { userId: 't1', password: 'short' }, fn)).status, 400);
  assert.strictEqual((await handleSetPassword('Bearer x', { userId: 't1', password: 'kofi-Strong-77x' }, fn)).status, 400); // contains email name
  const ok = await handleSetPassword('Bearer x', { userId: 't1', password: 'Violet-River-4821' }, fn);
  assert.strictEqual(ok.status, 200);
  assert.strictEqual(ok.body.temporaryPassword, undefined);
  assert.strictEqual(log.passwords.length, 1);
});

test('delete removes permissions, profile and sign-in account', async () => {
  const { fn, log } = makeAuth('admin');
  const r = await handleDeleteUser('Bearer x', { userId: 't1' }, fn);
  assert.strictEqual(r.status, 200);
  assert.deepStrictEqual(log.deletedRows.map((d) => d.table), ['user_permissions', 'user_profiles']);
  assert.deepStrictEqual(log.deletedAuth, ['t1']);
  assert.strictEqual(log.order[0], 'auth'); // the sign-in goes first, so a failure never leaves a working login without a profile
});

test('cannot delete yourself or the last admin', async () => {
  const self = makeAuth('admin', { target: { user_id: 'me', role: 'admin' } });
  assert.strictEqual((await handleDeleteUser('Bearer x', { userId: 'me' }, self.fn)).status, 400);
  const last = makeAuth('admin', { admins: 1, target: { user_id: 't2', email: 'a@b.c', role: 'admin' } });
  const r = await handleDeleteUser('Bearer x', { userId: 't2' }, last.fn);
  assert.strictEqual(r.status, 400);
  assert.strictEqual(last.log.deletedAuth.length, 0);
});

test('reports a clear error when the service key is missing', async () => {
  const { fn } = makeAuth('admin');
  delete process.env.SUPABASE_SERVICE_KEY;
  const r = await handleSetPassword('Bearer x', { userId: 't1' }, fn);
  process.env.SUPABASE_SERVICE_KEY = 'service';
  assert.strictEqual(r.status, 503);
});

const makeCreate = (role, { authError = null, profileError = null, permError = null } = {}) => {
  const log = { created: [], deletedAuth: [], profiles: [], perms: [] };
  const supabase = {
    auth: { admin: {
      createUser: async (attrs) => { log.created.push(attrs); return authError ? { data: null, error: authError } : { data: { user: { id: 'new1', email: attrs.email } }, error: null }; },
      deleteUser: async (id) => { log.deletedAuth.push(id); return { error: null }; },
    } },
    from: (table) => ({
      insert: (row) => {
        if (table === 'user_permissions') { log.perms.push(row); return Promise.resolve({ error: permError }); }
        log.profiles.push(row);
        return { select: () => ({ single: async () => (profileError ? { data: null, error: profileError } : { data: row, error: null }) }) };
      },
      select: () => ({ in: async () => ({ data: [{ id: 7, name: 'view_reports' }] }) }),
      delete: () => ({ eq: async () => { log.profilesDeleted = (log.profilesDeleted || 0) + 1; return { error: null }; } }),
    }),
  };
  return { fn: async () => ({ supabase, user: { id: 'me' }, role }), log };
};
const newUser = { email: 'Ama@hotel.com', password: 'Violet-River-4821', fullName: 'Ama', role: 'staff', permissions: ['view_reports'] };

test('create: staff cannot create accounts; managers cannot create administrators', async () => {
  assert.strictEqual((await handleCreateUser('Bearer x', newUser, makeCreate('staff').fn)).status, 403);
  assert.strictEqual((await handleCreateUser('Bearer x', { ...newUser, role: 'admin' }, makeCreate('manager').fn)).status, 403);
});

test('create: a manager may add plain staff only, with no extra permissions', async () => {
  const asManager = (over) => handleCreateUser('Bearer x', { ...newUser, permissions: [], ...over }, makeCreate('manager').fn);
  assert.strictEqual((await asManager({ role: 'manager' })).status, 403);
  assert.strictEqual((await asManager({ permissions: ['view_reports'] })).status, 403);
  const { fn, log } = makeCreate('manager');
  assert.strictEqual((await handleCreateUser('Bearer x', { ...newUser, permissions: [] }, fn)).status, 200);
  assert.strictEqual(log.profiles[0].role, 'staff');
});

test('create: makes a confirmed account, profile with the chosen role, and permissions', async () => {
  const { fn, log } = makeCreate('admin');
  const r = await handleCreateUser('Bearer x', { ...newUser, role: 'manager' }, fn);
  assert.strictEqual(r.status, 200);
  assert.strictEqual(log.created[0].email, 'ama@hotel.com');
  assert.strictEqual(log.created[0].email_confirm, true);
  assert.strictEqual(log.profiles[0].role, 'manager');
  assert.strictEqual(log.profiles[0].password_change_required, true);
  assert.deepStrictEqual(log.perms[0], [{ user_id: 'new1', permission_id: 7 }]);
});

test('create: weak password and duplicate email are rejected', async () => {
  assert.strictEqual((await handleCreateUser('Bearer x', { ...newUser, password: 'short' }, makeCreate('admin').fn)).status, 400);
  const dup = await handleCreateUser('Bearer x', newUser, makeCreate('admin', { authError: { message: 'User already registered' } }).fn);
  assert.strictEqual(dup.status, 409);
  assert.strictEqual(dup.body.error, 'User already registered');
});

test('create: a failed profile insert removes the sign-in account again', async () => {
  const { fn, log } = makeCreate('admin', { profileError: { message: 'boom' } });
  assert.strictEqual((await handleCreateUser('Bearer x', newUser, fn)).status, 500);
  assert.deepStrictEqual(log.deletedAuth, ['new1']);
});

test('create: if permissions cannot be saved, the account is removed and the request fails', async () => {
  const { fn, log } = makeCreate('admin', { permError: { message: 'denied' } });
  assert.strictEqual((await handleCreateUser('Bearer x', newUser, fn)).status, 500);
  assert.deepStrictEqual(log.deletedAuth, ['new1']);
  assert.strictEqual(log.profilesDeleted, 1);
});
