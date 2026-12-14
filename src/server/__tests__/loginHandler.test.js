const test = require('node:test');
const assert = require('node:assert');
const { handleLogin } = require('../loginHandler');
const { resetLimits } = require('../rateLimit');

const makeDeps = ({ okPassword = 'Right-pass-1', locks = {} } = {}) => {
  const log = { signIns: 0, records: [] };
  return {
    log,
    pause: async () => {},
    signIn: async (email, password) => {
      log.signIns += 1;
      return password === okPassword ? { session: { access_token: 'a', refresh_token: 'r' }, error: null } : { session: null, error: { message: 'Invalid login credentials' } };
    },
    db: {
      rpc: async (fn, args) => {
        if (fn === 'login_lock_remaining') return { data: locks[args.p_identity] || 0, error: null };
        log.records.push(args);
        const f = log.records.filter((r) => r.p_identity === args.p_identity && !r.p_ok).length;
        if (f >= 5) locks[args.p_identity] = 300;
        return { data: null, error: null };
      },
    },
  };
};
const H = { 'x-real-ip': '9.9.9.9' };
test.beforeEach(() => resetLimits());

test('right password returns a session and clears the count', async () => {
  const d = makeDeps();
  const r = await handleLogin(H, { email: 'A@x.com', password: 'Right-pass-1' }, d);
  assert.equal(r.status, 200);
  assert.equal(r.body.session.access_token, 'a');
  assert.equal(d.log.records[0].p_ok, true);
});

test('a wrong password gets the same vague error and is recorded', async () => {
  const d = makeDeps();
  const r = await handleLogin(H, { email: 'a@x.com', password: 'nope' }, d);
  assert.equal(r.status, 401);
  assert.equal(r.body.error, 'Invalid email or password');
  assert.equal(d.log.records[0].p_ok, false);
});

test('after 5 failures the account locks and even the right password is refused without being tried', async () => {
  const d = makeDeps();
  for (let i = 0; i < 5; i += 1) await handleLogin(H, { email: 'a@x.com', password: `guess${i}` }, d);
  const before = d.log.signIns;
  const r = await handleLogin(H, { email: 'a@x.com', password: 'Right-pass-1' }, d);
  assert.equal(r.status, 429);
  assert.equal(r.body.locked, true);
  assert.equal(d.log.signIns, before);
});

test('one address trying many emails is cut off', async () => {
  const d = makeDeps();
  let last;
  for (let i = 0; i < 31; i += 1) last = await handleLogin(H, { email: `u${i}@x.com`, password: 'x' }, d);
  assert.equal(last.status, 429);
});

test('without the database, a per-email counter still stops guessing', async () => {
  const d = makeDeps();
  d.db = null;
  let last;
  for (let i = 0; i < 9; i += 1) last = await handleLogin({ 'x-real-ip': `1.1.1.${i}` }, { email: 'a@x.com', password: 'x' }, d);
  assert.equal(last.status, 429);
});

test('empty or oversized input is refused before anything is tried', async () => {
  const d = makeDeps();
  assert.equal((await handleLogin(H, { email: '', password: 'x' }, d)).status, 400);
  assert.equal((await handleLogin(H, { email: 'a@x.com', password: 'x'.repeat(300) }, d)).status, 400);
  assert.equal(d.log.signIns, 0);
});

test('if the lock functions are missing, sign-in still works (with the per-instance limit)', async () => {
  const d = makeDeps();
  d.db = { rpc: async () => ({ data: null, error: { message: 'function not found' } }) };
  const r = await handleLogin(H, { email: 'a@x.com', password: 'Right-pass-1' }, d);
  assert.equal(r.status, 200);
});
