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

const { splitByDepartment, taxRowsHtml, departmentForSource, issuerName } = require('../../utils/tax');

test('a stay document taxes rooms and food but not untaxed services, and the lines add back to the total', () => {
  const b = splitByDepartment([
    { department: 'rooms', amount: 242 },        // room + late fee: 200 net + 42 tax
    { department: 'rooms', amount: 0 },
    { department: 'restaurant', amount: 121 },   // 100 net + 21 tax
    { department: 'services', amount: 30 },      // not taxed by default
  ]);
  assert.equal(b.gross, 393);
  assert.equal(b.tax, 63);
  assert.equal(b.net, 330);
  const by = Object.fromEntries(b.components.map((c) => [c.code, c.amount]));
  assert.deepEqual(by, { vat: 45, nhil: 7.5, getfund: 7.5, tourism: 3 });
});

test('parts in the same department are added before splitting, so rounding matches the ledger', () => {
  const together = splitByDepartment([{ department: 'rooms', amount: 33.33 }, { department: 'rooms', amount: 33.33 }, { department: 'rooms', amount: 33.34 }]);
  const once = splitInclusive(100);
  assert.equal(together.tax, once.tax);
  assert.deepEqual(together.components.map((c) => c.amount), once.components.map((c) => c.amount));
});

test('nothing taxed gives no tax rows; taxed gives a net row and one row per tax, escaped', () => {
  assert.equal(taxRowsHtml(splitByDepartment([{ department: 'services', amount: 40 }])), '');
  const html = taxRowsHtml(splitByDepartment([{ department: 'rooms', amount: 121 }], [{ code: 'x', name: '<b>X</b>', rate: 21, account: '2110' }]), { labelSpan: 2 });
  assert.match(html, /Net amount/);
  assert.match(html, /&lt;b&gt;X&lt;\/b&gt; \(21%\)/);
  assert.equal((html.match(/<tr>/g) || []).length, 2);
});

test('line sources map to tax departments, and the issuer is the staff member\'s full name', () => {
  assert.equal(departmentForSource('restaurant'), 'restaurant');
  assert.equal(departmentForSource('service'), 'services');
  assert.equal(departmentForSource('manual'), 'services');
  assert.equal(departmentForSource(null), 'services');
  assert.equal(issuerName({ fullName: 'Ama Mensah', email: 'a@b.c' }), 'Ama Mensah');
  assert.equal(issuerName({ email: 'a@b.c' }), 'a@b.c');
  assert.equal(issuerName(null), '');
});
