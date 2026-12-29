const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const src = fs.readFileSync(path.join(__dirname, '../../utils/orderAdjustment.js'), 'utf8').replace(/export const /g, 'const ');
const { applyAdjustment, adjustmentColumns } = vm.runInNewContext(`${src}\n({ applyAdjustment, adjustmentColumns });`, { Math, Number, String });
// vm contexts have their own Object prototype, so compare plain copies
const plain = (o) => JSON.parse(JSON.stringify(o));

test('no adjustment leaves the total alone', () => {
  assert.equal(applyAdjustment(100, { mode: 'none' }).total, 100);
  assert.equal(applyAdjustment(100, undefined).discount, 0);
});

test('percentage discount', () => {
  const r = applyAdjustment(80, { mode: 'percent', value: '10', reason: 'Regular guest' });
  assert.equal(r.discount, 8); assert.equal(r.total, 72); assert.equal(r.error, '');
});

test('amount discount, capped at the total', () => {
  assert.equal(applyAdjustment(50, { mode: 'amount', value: '20', reason: 'Apology' }).total, 30);
  assert.match(applyAdjustment(50, { mode: 'amount', value: '60', reason: 'Apology' }).error, /more than/);
});

test('a reason is required', () => {
  assert.match(applyAdjustment(50, { mode: 'percent', value: '10', reason: '' }).error, /reason/i);
  assert.match(applyAdjustment(50, { mode: 'comp', reason: 'no' }).error, /reason/i);
});

test('complimentary makes the total zero and keeps the value', () => {
  const r = applyAdjustment(55, { mode: 'comp', reason: 'Guest of the manager' });
  assert.equal(r.total, 0); assert.equal(r.discount, 55); assert.equal(r.isComplimentary, true);
  assert.deepEqual(plain(adjustmentColumns(r)), { total_amount: 0, gross_amount: 55, discount_amount: 55, is_complimentary: true, adjustment_reason: 'Guest of the manager' });
});

test('a percentage over 100 is refused; a zero discount needs no reason', () => {
  assert.match(applyAdjustment(50, { mode: 'percent', value: '120', reason: 'x'.repeat(6) }).error, /0 and 100/);
  assert.equal(applyAdjustment(50, { mode: 'percent', value: '', reason: '' }).error, '');
});

test('rounds to 2 places', () => {
  const r = applyAdjustment(33.33, { mode: 'percent', value: '15', reason: 'Staff meal' });
  assert.equal(r.discount, 5); assert.equal(r.total, 28.33);
});

test('adjustmentTotals adds up discounts and complimentary, skipping cancelled orders', () => {
  const src2 = fs.readFileSync(path.join(__dirname, '../../utils/orderAdjustment.js'), 'utf8').replace(/export const /g, 'const ');
  const { adjustmentTotals } = vm.runInNewContext(`${src2}\n({ adjustmentTotals });`, { Math, Number, String });
  const t = adjustmentTotals([
    { status: 'completed', discount: 20 }, { status: 'completed', discount_amount: 5.5 },
    { status: 'completed', discount: 50, complimentary: true }, { status: 'cancelled', discount: 99 }, { status: 'completed', discount: 0 },
  ]);
  assert.equal(t.discount, 25.5); assert.equal(t.discountOrders, 2); assert.equal(t.complimentary, 50); assert.equal(t.complimentaryOrders, 1);
});
