const test = require('node:test');
const assert = require('node:assert/strict');
const { calculateNights, sumServiceItems, roomTotal } = require('../../utils/invoiceMath');

test('nights: normal stay, same day, and missing dates', () => {
  assert.equal(calculateNights('2026-12-01', '2026-12-04'), 3);
  assert.equal(calculateNights('2026-12-01', '2026-12-01'), 0);
  assert.equal(calculateNights(null, '2026-12-04'), 0);
});

test('service items add up in pesewas without floating-point drift', () => {
  assert.equal(sumServiceItems([{ price: 0.1 }, { price: 0.2 }]), 0.3);
  assert.equal(sumServiceItems([{ price: '12.50' }, { price: 'abc' }, {}]), 12.5);
  assert.equal(sumServiceItems([]), 0);
});

test('room total is rate times nights, and zero for a bad rate', () => {
  assert.equal(roomTotal(350.5, 3), 1051.5);
  assert.equal(roomTotal('x', 3), 0);
});
