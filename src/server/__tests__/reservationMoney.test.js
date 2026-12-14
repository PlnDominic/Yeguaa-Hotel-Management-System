const test = require('node:test');
const assert = require('node:assert/strict');
const { reservationMoney } = require('../../utils/reservationMoney');

const res = { id: 'r1', room_price: 200, check_in_date: '2026-12-10', check_out_date: '2026-12-13', status: 'Confirmed' };

test('total is rate x nights; balance is total less the deposit taken at check-in', () => {
  const m = reservationMoney(res, { checkins: [{ reservation_id: 'r1', deposit_amount: 150 }, { reservation_id: 'x', deposit_amount: 999 }] });
  assert.deepEqual(m, { total: 600, deposit: 150, balance: 450, settled: false });
});

test('flat stay types are one charge', () => {
  const m = reservationMoney({ ...res, stay_type: 'day_use' }, { stayTypes: [{ code: 'day_use', kind: 'flat' }] });
  assert.equal(m.total, 200);
});

test('a settled check-out reports the settled figures', () => {
  const m = reservationMoney(res, { settlements: [{ reservation_id: 'r1', total_due: 700, deposit_paid: 200, balance: 0 }] });
  assert.deepEqual(m, { total: 700, deposit: 200, balance: 0, settled: true });
});

test('cancelled reservations owe only the cancellation fee; balance never goes negative', () => {
  assert.equal(reservationMoney({ ...res, status: 'Cancelled', cancellation_fee: 50 }).total, 50);
  assert.equal(reservationMoney(res, { checkins: [{ reservation_id: 'r1', deposit_amount: 900 }] }).balance, 0);
});

test('deposits paid before arrival count towards the deposit', () => {
  const m = reservationMoney(res, { advances: [{ reservation_id: 'r1', amount: 200 }, { reservation_id: 'r1', amount: 50 }, { reservation_id: 'z', amount: 9 }], checkins: [{ reservation_id: 'r1', deposit_amount: 100 }] });
  assert.deepEqual(m, { total: 600, deposit: 350, balance: 250, settled: false });
});

test('a deposit refunded after a cancellation no longer counts; one kept as a cancellation fee does', () => {
  const gone = { ...res, status: 'Cancelled', cancellation_fee: 100 };
  const advances = [{ reservation_id: 'r1', amount: 200, outcome: 'refunded' }, { reservation_id: 'r1', amount: 100, outcome: 'forfeited' }];
  assert.deepEqual(reservationMoney(gone, { advances }), { total: 100, deposit: 100, balance: 0, settled: false });
});
