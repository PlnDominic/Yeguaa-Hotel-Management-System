const test = require('node:test');
const assert = require('node:assert/strict');
const { splitInclusive, departmentTaxed, DEFAULT_COMPONENTS } = require('../../utils/tax');

test('GH₵121 inclusive splits into net 100 and 21 of tax across the four components', () => {
  const r = splitInclusive(121);
  assert.equal(r.net, 100);
  assert.equal(r.tax, 21);
  assert.equal(r.ratePercent, 21);
  const by = Object.fromEntries(r.components.map((c) => [c.code, c.amount]));
  assert.deepEqual(by, { vat: 15, nhil: 2.5, getfund: 2.5, tourism: 1 });
});

test('the parts always add back to the gross, whatever the rounding', () => {
  for (const gross of [0.01, 1, 9.99, 33.33, 100, 250.5, 1234.56, 99999.99]) {
    const r = splitInclusive(gross);
    const parts = r.components.reduce((t, c) => t + c.amount, 0);
    assert.equal(Math.round((r.net + parts) * 100), Math.round(gross * 100), `gross ${gross}`);
  }
});

test('GH₵100 inclusive: pesewas are rounded per component and the net takes the remainder', () => {
  const r = splitInclusive(100);
  assert.deepEqual(r.components.map((c) => c.amount), [12.4, 2.07, 2.07, 0.83]);
  assert.equal(r.tax, 17.37);
  assert.equal(r.net, 82.63);
});

test('tax switched off, zero or bad amounts, and no components all return the amount untaxed', () => {
  assert.deepEqual(splitInclusive(50, DEFAULT_COMPONENTS, false), { gross: 50, net: 50, tax: 0, ratePercent: 0, components: [] });
  assert.equal(splitInclusive(0).tax, 0);
  assert.equal(splitInclusive('abc').net, 0);
  assert.equal(splitInclusive(50, []).net, 50);
});

test('a changed rate flows through, and a negative rate counts as zero', () => {
  const r = splitInclusive(115, [{ code: 'vat', name: 'VAT', rate: 15, account: '2110' }, { code: 'x', name: 'X', rate: -5, account: '2140' }]);
  assert.equal(r.net, 100);
  assert.equal(r.tax, 15);
});

test('rooms, restaurant and bar are taxed by default; pool, services and deposits are not', () => {
  assert.equal(departmentTaxed('rooms'), true);
  assert.equal(departmentTaxed('Bar'), true);
  assert.equal(departmentTaxed('pool'), false);
  assert.equal(departmentTaxed('deposit'), false);
});
