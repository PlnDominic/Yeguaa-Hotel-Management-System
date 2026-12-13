const test = require('node:test');
const assert = require('node:assert/strict');
const { applyQueued, fromTableCopy } = require('../../offline/overlay');

const url = '/rest/v1/restaurant_orders?select=*&order=created_at.desc';
const post = (rows, at = '2026-12-12T10:00:00Z') => ({ kind: 'rest', table: 'restaurant_orders', method: 'POST', url: '/rest/v1/restaurant_orders', body: JSON.stringify(rows), createdAt: at });

test('a queued insert shows up, newest first, once', () => {
  const saved = [{ id: 'a', created_at: '2026-12-11T09:00:00Z', total_amount: 10 }];
  const q = [post({ id: 'b', total_amount: 25 })];
  const out = applyQueued(saved, 'restaurant_orders', url, q);
  assert.deepEqual(out.map((r) => r.id), ['b', 'a']);
  assert.equal(applyQueued(out, 'restaurant_orders', url, q).length, 2);
});

test('a queued update and delete are applied by id', () => {
  const saved = [{ id: 'a', status: 'pending' }, { id: 'b', status: 'pending' }];
  const q = [
    { kind: 'rest', table: 'restaurant_orders', method: 'PATCH', url: '/rest/v1/restaurant_orders?id=eq.a', body: JSON.stringify({ status: 'paid' }) },
    { kind: 'rest', table: 'restaurant_orders', method: 'DELETE', url: '/rest/v1/restaurant_orders?id=eq.b', body: null },
  ];
  assert.deepEqual(applyQueued(saved, 'restaurant_orders', '/rest/v1/restaurant_orders?select=*', q), [{ id: 'a', status: 'paid' }]);
});

test('eq filters on the read are respected and other tables are ignored', () => {
  const q = [post([{ id: 'x', order_type: 'dine-in' }, { id: 'y', order_type: 'bar' }])];
  const out = applyQueued([], 'restaurant_orders', '/rest/v1/restaurant_orders?order_type=eq.bar', q);
  assert.deepEqual(out.map((r) => r.id), ['y']);
  const saved = [{ id: 'k' }];
  assert.equal(applyQueued(saved, 'tasks', '/rest/v1/tasks', q), saved);
});

test('with no queued change the saved rows come back untouched', () => {
  const saved = [{ id: 'a' }];
  assert.equal(applyQueued(saved, 'restaurant_orders', url, []), saved);
});

test('another read of the same table can stand in, filtered', () => {
  const rows = [{ id: '1', room: 'A' }, { id: '2', room: 'B' }];
  assert.deepEqual(fromTableCopy(rows, '/rest/v1/rooms?room=eq.B&select=*'), [{ id: '2', room: 'B' }]);
});

test('a saved server call (check-in) changes the booking on screen until it uploads', () => {
  const { rpcEffects, optimisticRpc } = require('../../offline/rpc');
  const entry = { kind: 'rest', table: 'rpc', url: '/rest/v1/rpc/check_in_reservation', method: 'POST', body: '{}', effects: rpcEffects('check_in_reservation', { p_reservation: 'r1' }) };
  const out = applyQueued([{ id: 'r1', status: 'Reserved' }, { id: 'r2', status: 'Reserved' }], 'reservations', '/rest/v1/reservations?select=*', [entry]);
  assert.deepEqual(out.map((r) => r.status), ['Checked In', 'Reserved']);
  assert.equal(optimisticRpc('check_in_reservation', {}, () => 'x'), true);
  assert.equal(typeof optimisticRpc('record_reservation_deposit', {}, () => 'new-id'), 'string');
});

test('which tables and server functions may be saved offline', () => {
  // config.js is an ES module; check the rules through a tiny evaluation of its regexes
  const src = require('node:fs').readFileSync(require('node:path').join(__dirname, '../../offline/config.js'), 'utf8');
  const read = new RegExp(/READ_RPC = (\/.*\/);/.exec(src)[1].slice(1, -1));
  const never = new RegExp(/NEVER_OFFLINE_RPC = (\/.*\/);/.exec(src)[1].slice(1, -1));
  assert.ok(read.test('checkout_folio') && read.test('revenue_report') && !read.test('settle_checkout'));
  assert.ok(never.test('run_sql_query') && !never.test('check_in_reservation'));
  assert.ok(never.test("payroll_decide") && never.test("payroll_pay") && !never.test("payroll_submit"));
  assert.ok(never.test("void_cash_up"));
});

test('a deposit saved offline appears in the deposits list until it uploads', () => {
  const { rpcEffects } = require('../../offline/rpc');
  const entry = { kind: 'rest', table: 'rpc', url: '/rest/v1/rpc/record_reservation_deposit', method: 'POST', body: '{}', createdAt: 'now',
    effects: rpcEffects('record_reservation_deposit', { p_reservation: 'r1', p_amount: 150, p_method: 'Cash' }) };
  const out = applyQueued([], 'reservation_deposits', '/rest/v1/reservation_deposits?select=reservation_id,amount', [entry]);
  assert.deepEqual(out.map((d) => [d.reservation_id, d.amount]), [['r1', 150]]);
});
