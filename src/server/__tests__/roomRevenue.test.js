const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../../utils/roomRevenue.js'), 'utf8').replace(/export const /g, 'const ');
const { buildRoomRevenue } = vm.runInNewContext(`${source}\n({ buildRoomRevenue });`, { Math, Number, String, Map, Set, Date, Array, Boolean });

const rooms = [{ id: 1, room_number: 101, type: 'Standard', price: 300 }, { id: 2, room_number: 102, type: 'Executive', price: 450 }];
const guest = (extra = {}) => ({ id: 'g1', name: 'Ama', room: '2', status: 'Checked In', folio_stay_id: 's1', folio_started_at: '2026-12-31T14:00:00Z', check_out: '2027-01-02T12:00:00Z', agreed_rate: 450, created_at: '2026-12-31T14:00:00Z', ...extra });
const run = (input, from, to = from, today = '2027-01-02') => buildRoomRevenue({ rooms, from, to, today, ...input });

test('a guest counts on the day they check in, before check-out', () => {
  const r = run({ guests: [guest()] }, '2026-12-31');
  assert.equal(r.total, 450);
  assert.equal(r.lines[0].room, '102');
  assert.equal(r.lines[0].status, 'In house');
});

test('no charge for the night of the day they are due to leave', () => {
  assert.equal(run({ guests: [guest()] }, '2027-01-02').total, 0);
  assert.equal(run({ guests: [guest()] }, '2026-12-31', '2027-01-02').total, 900);
});

test('a guest who stays past the due date keeps counting', () => {
  assert.equal(run({ guests: [guest({ check_out: '2027-01-01T12:00:00Z' })] }, '2027-01-02').total, 450);
});

test('a settled stay is split over its nights and not counted twice', () => {
  const settlement = { id: 'c1', stay_id: 's1', room_id: 2, guest_name: 'Ama', check_in_date: '2026-12-31T14:00:00Z', check_out_date: '2027-01-02T10:00:00Z', nights: 2, room_rate: 450, room_total: 900, late_checkout_fee: 50 };
  const r = run({ guests: [guest()], settlements: [settlement] }, '2026-12-31');
  assert.equal(r.total, 450);
  assert.equal(r.lines.length, 1);
  assert.equal(run({ settlements: [settlement] }, '2026-12-31', '2027-01-02').total, 950);
});

test('a day-use stay is one charge and a reservation price wins', () => {
  assert.equal(run({ guests: [guest({ stay_type: 'day_use', agreed_rate: 200 })], flatStayTypes: ['day_use'] }, '2026-12-31', '2027-01-02').total, 200);
  assert.equal(run({ guests: [guest()], reservations: [{ room_id: 2, room_price: 400, check_out_date: '2027-01-02' }] }, '2026-12-31').total, 400);
});

const extra = vm.runInNewContext(`${source}\n({ roomAccounts, withNightlyRooms });`, { Math, Number, String, Map, Set, Date, Array, Boolean });

const day = (date, input) => {
  const r = run(input, date);
  return extra.roomAccounts({ lines: [...r.lines, ...r.departed], date, ...input })[0];
};

test('the three-night example: owed grows each night and is cleared at check-out', () => {
  const inHouse = { guests: [guest({ check_out: '2027-01-07T12:00:00Z', folio_started_at: '2027-01-04T14:00:00Z', agreed_rate: 350 })], folios: { s1: { deposit_paid: 0 } } };
  const third = extra.roomAccounts({ lines: run(inHouse, '2027-01-06', '2027-01-06', '2027-01-06').lines, date: '2027-01-06', ...inHouse })[0];
  assert.deepEqual([third.owedBefore, third.amount, third.received, third.owed], [700, 350, 0, 1050]);
  const s = { id: 'c1', stay_id: 's1', room_id: 2, check_in_date: '2027-01-04T14:00:00Z', check_out_date: '2027-01-07T15:00:00Z', nights: 3, room_total: 1050, deposit_paid: 0, payment_received: 1050, balance: 0 };
  const r = run({ settlements: [s] }, '2027-01-07', '2027-01-07', '2027-01-07');
  const out = extra.roomAccounts({ lines: r.departed, settlements: [s], date: '2027-01-07' })[0];
  assert.deepEqual([out.owedBefore, out.amount, out.received, out.owed], [1050, 0, 1050, 0]);
});

test('a deposit counts from check-in and an unreadable folio stays unknown', () => {
  const line = day('2026-12-31', { guests: [guest()], folios: { s1: { deposit_paid: 500 } } });
  assert.deepEqual([line.received, line.owed], [500, -50]);
  assert.equal(day('2026-12-31', { guests: [guest()] }).owed, null);
});

test('nightly rooms replace the rooms booked at check-out, tax included', () => {
  const rev = { departments: [{ code: '4000', name: 'Rooms revenue', net: 800 }, { code: '4100', name: 'Restaurant revenue', net: 100 }], net_revenue: 900, tax_total: 180, gross_revenue: 1080 };
  const out = extra.withNightlyRooms(rev, { booked: [{ net: 800, tax: 160 }], nightly: { net: 400, tax: 80 } });
  assert.equal(out.net_revenue, 500);
  assert.equal(out.tax_total, 100);
  assert.equal(out.gross_revenue, 600);
});
