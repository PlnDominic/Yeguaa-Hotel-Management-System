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

module.exports = { DEFAULT_COMPONENTS, DEFAULT_DEPARTMENTS, splitInclusive, departmentTaxed, round2 };
