// Tax-inclusive price split, shared by receipts, invoices and the tests. Prices already include VAT and the levies:
//   net = gross / (1 + sum of rates / 100), and each component = net x its rate.
// The rates live in hotel_settings (tax_components, tax_departments); the database function tax_split() does the same
// arithmetic when a payment is posted, so what a receipt shows is what is booked to each payable account.
// Plain CommonJS so the browser and node --test can both load it.

const DEFAULT_COMPONENTS = [
  { code: 'vat', name: 'VAT', rate: 15, account: '2110' },
  { code: 'nhil', name: 'NHIL', rate: 2.5, account: '2120' },
  { code: 'getfund', name: 'GETFund Levy', rate: 2.5, account: '2130' },
  { code: 'tourism', name: 'Tourism Levy', rate: 1, account: '2140' },
];

const DEFAULT_DEPARTMENTS = { rooms: true, restaurant: true, bar: true, pool: false, services: false };

const round2 = (n) => {
  const v = Number(n);
  return Number.isFinite(v) ? Math.round((v + Number.EPSILON) * 100) / 100 : 0;
};

/**
 * Split a tax-inclusive amount into its net value and one line per tax component.
 * Pesewas are rounded per component and the net takes the remainder, so the parts always add up to the gross.
 * A department with tax switched off returns the whole amount as net.
 */
const splitInclusive = (gross, components = DEFAULT_COMPONENTS, enabled = true) => {
  const total = round2(gross);
  const rates = (components || []).map((c) => ({ ...c, rate: Math.max(0, Number(c.rate) || 0) }));
  const sum = rates.reduce((t, c) => t + c.rate, 0);
  if (!enabled || sum <= 0 || !(total > 0)) return { gross: total, net: total, tax: 0, ratePercent: 0, components: [] };
  const netExact = total / (1 + sum / 100);
  const parts = rates.map((c) => ({ code: c.code, name: c.name, rate: c.rate, account: c.account, amount: round2((netExact * c.rate) / 100) }));
  const tax = round2(parts.reduce((t, c) => t + c.amount, 0));
  return { gross: total, net: round2(total - tax), tax, ratePercent: round2(sum), components: parts };
};

/** Is tax charged on this department (rooms, restaurant, bar, pool, services)? */
const departmentTaxed = (department, departments = DEFAULT_DEPARTMENTS) => Boolean((departments || {})[String(department || '').toLowerCase()]);

/** Which tax department a folio or invoice line belongs to (mirrors the database function tax_department). */
const departmentForSource = (source) => {
  const s = String(source || '').toLowerCase();
  if (s === 'restaurant' || s === 'bar' || s === 'pool' || s === 'rooms') return s;
  return 'services';
};

/**
 * Tax breakdown for a document made of several parts, e.g. [{ department: 'rooms', amount }, { department: 'restaurant', amount }].
 * Parts in the same department are added first and split once, exactly as the ledger does at check-out, then the
 * components are merged by code so the document shows one line per tax.
 */
const splitByDepartment = (parts = [], components = DEFAULT_COMPONENTS, departments = DEFAULT_DEPARTMENTS) => {
  const byDept = {};
  parts.forEach((p) => { const d = String(p.department || 'services').toLowerCase(); byDept[d] = round2((byDept[d] || 0) + round2(p.amount)); });
  const merged = {};
  let gross = 0; let net = 0; let tax = 0;
  Object.entries(byDept).forEach(([dept, amount]) => {
    const r = splitInclusive(amount, components, departmentTaxed(dept, departments));
    gross = round2(gross + r.gross); net = round2(net + r.net); tax = round2(tax + r.tax);
    r.components.forEach((c) => { merged[c.code] = merged[c.code] ? { ...merged[c.code], amount: round2(merged[c.code].amount + c.amount) } : { ...c }; });
  });
  const list = (components || []).map((c) => merged[c.code]).filter(Boolean);
  const ratePercent = round2((components || []).reduce((t, c) => t + Math.max(0, Number(c.rate) || 0), 0));
  return { gross, net, tax, ratePercent, components: list };
};

const escapeHtml = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

/**
 * Table rows for a printed document: "Net amount" then one row per tax. `labelSpan` is how many columns the label covers
 * (the amount goes in the last cell); `amountClass` is an optional class for the amount cell. Empty when nothing is taxed.
 */
const taxRowsHtml = (b, { labelSpan = 1, amountClass = '', format = (n) => Number(n).toFixed(2) } = {}) => {
  if (!b || !b.components || b.components.length === 0) return '';
  const label = labelSpan > 1 ? ` colspan="${labelSpan}" style="text-align: right;"` : '';
  const cls = amountClass ? ` class="${amountClass}"` : '';
  const row = (l, a) => `<tr><td${label}>${escapeHtml(l)}</td><td${cls}>${format(a)}</td></tr>`;
  return [row('Net amount (before taxes and levies)', b.net), ...b.components.map((c) => row(`${c.name} (${c.rate}%)`, c.amount))].join('');
};

/** The name to print as issuer: the signed-in staff member's full name, else username, else email. */
const issuerName = (user) => (user && (user.fullName || user.full_name || user.name || user.username || user.email)) || '';

module.exports = { DEFAULT_COMPONENTS, DEFAULT_DEPARTMENTS, splitInclusive, departmentTaxed, departmentForSource, splitByDepartment, taxRowsHtml, issuerName, round2 };
