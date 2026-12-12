const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../../services/operationsService.js'), 'utf8');
const start = source.indexOf('export const calculateFolio =');
const end = source.indexOf('\n};', start) + 3;
const calculateFolio = vm.runInNewContext(source.slice(start, end).replace('export const', 'const') + '\ncalculateFolio;', {
  round2: value => Math.round(value * 100) / 100,
  calculateNights: () => { throw new Error('The server supplied the invoice nights'); },
});

test('checkout uses the invoice room total and credits prior Billing payments once', () => {
  const folio = calculateFolio({
    checkIn: '2026-12-12T08:00:00Z', checkOut: '2026-12-12T10:00:00Z',
    roomRate: 450, roomTotal: 900, nights: 2, extras: [{ amount: 80 }], depositPaid: 400, paymentReceived: 580,
  });
  assert.equal(folio.nights, 2);
  assert.equal(folio.totalDue, 980);
  assert.equal(folio.balance, 0);
});

test('unsaved checkout extras and late fees add to the same quoted invoice total', () => {
  const folio = calculateFolio({ roomRate: 350, roomTotal: 350, nights: 1,
    lateCheckoutFee: 50, extras: [{ amount: 30 }], depositPaid: 100, paymentReceived: 200 });
  assert.equal(folio.totalDue, 430);
  assert.equal(folio.balance, 130);
});
