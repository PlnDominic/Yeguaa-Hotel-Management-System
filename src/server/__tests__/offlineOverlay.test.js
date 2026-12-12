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
