import { HOTEL_NAME } from '../lib/hotelBrand';
import { esc, money, printHtml, PRINT_CSS } from './printDocument';
import { stockSheetTotals } from './salesReport';
import { MEAL_PERIODS, mealLabel } from './mealPeriod';

const qty = (n) => (n === null || n === undefined ? '—' : Number(n).toLocaleString(undefined, { maximumFractionDigits: 2 }));
// "16th December 2026"
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
export const longDate = (d) => {
  const [y, m, day] = String(d || '').split('-').map(Number);
  if (!y || !m || !day) return String(d || '');
  const sfx = day % 100 >= 11 && day % 100 <= 13 ? 'th' : ({ 1: 'st', 2: 'nd', 3: 'rd' }[day % 10] || 'th');
  return `${day}${sfx} ${MONTHS[m - 1]} ${y}`;
};

const sectionHtml = (title, s, emptyText, showMeals = false) => {
  if (!s.items.length) return `<h3>${esc(title)}</h3><p class="note">${esc(emptyText)}</p>`;
  return `<h3>${esc(title)}</h3><table><thead><tr><th>Item</th><th>Category</th><th class="r">Qty</th>${showMeals ? MEAL_PERIODS.map((p) => `<th class="r">${esc(p.label)}</th>`).join('') : ''}<th class="r">Unit price</th><th class="r">Amount</th></tr></thead><tbody>${
    s.items.map((i) => `<tr><td>${esc(i.name)}</td><td>${esc(i.category || '—')}</td><td class="r">${qty(i.quantity)}</td>${showMeals ? MEAL_PERIODS.map((p) => `<td class="r">${i.meals?.[p.key] ? qty(i.meals[p.key].quantity) : '—'}</td>`).join('') : ''}<td class="r">${money(i.unit_price)}</td><td class="r">${money(i.amount)}</td></tr>`).join('')
  }</tbody><tfoot><tr><td colspan="2">Total ${esc(title.toLowerCase())}</td><td class="r">${qty(s.quantity)}</td>${showMeals ? MEAL_PERIODS.map((p) => `<td class="r">${qty(s.items.reduce((a, i) => a + (i.meals?.[p.key]?.quantity || 0), 0))}</td>`).join('') : ''}<td></td><td class="r">${money(s.amount)}</td></tr></tfoot></table>`;
};

const stockHtml = (sheet) => {
  const t = stockSheetTotals(sheet.rows);
  if (!sheet.rows.length) return `<h3>Stock sheet: ${esc(sheet.location)}</h3><p class="note">No stock recorded at this location.</p>`;
  return `<h3>Stock sheet: ${esc(sheet.location)}</h3><table><thead><tr><th>Item</th><th class="r">Opening</th><th class="r">Received</th><th class="r">Sold</th><th class="r">Moved out</th><th class="r">Closing</th><th class="r">Counted</th><th class="r">Variance</th></tr></thead><tbody>${
    sheet.rows.map((r) => `<tr><td>${esc(r.name)}${r.unit ? ` (${esc(r.unit)})` : ''}</td><td class="r">${qty(r.opening)}</td><td class="r">${Number(r.received) ? qty(r.received) : '—'}</td><td class="r">${qty(r.sold)}</td><td class="r">${Number(r.transferred_out) ? qty(r.transferred_out) : '—'}</td><td class="r">${qty(r.remaining)}</td><td class="r">${qty(r.counted)}</td><td class="r">${r.variance == null ? '—' : `${Number(r.variance) > 0 ? '+' : ''}${qty(r.variance)}`}</td></tr>`).join('')
  }</tbody><tfoot><tr><td>Total (${t.items} items)</td><td class="r">${qty(t.opening)}</td><td class="r">${qty(t.received)}</td><td class="r">${qty(t.sold)}</td><td class="r">${qty(t.movedOut)}</td><td class="r">${qty(t.remaining)}</td><td class="r">${t.counted}</td><td class="r">${money(t.varianceValue)}</td></tr></tfoot></table>
<p class="note">Closing stock at cost ${money(t.remainingValue)}. Sold at cost ${money(t.soldValue)}. ${t.counted} of ${t.items} items counted${t.short ? `, ${t.short} short` : ''}. Variance total is at cost.</p>`;
};

/** report: buildSalesReport(); stock: [{ location, rows }] from stock_day_sheet. */
export const salesReportHtml = ({ date, report, dayReport = null, meal = 'all', stock = [], preparedBy = '' }) => `<!doctype html><html><head><meta charset="utf-8"><title>Daily sales and stock ${esc(date)}</title><style>${PRINT_CSS}</style></head><body>
<h1>${esc(HOTEL_NAME)}</h1><h2>Bar &amp; Restaurant daily sales and stock · ${esc(longDate(date))}</h2>
<p class="sub">Business day ${esc(date)}${meal !== 'all' ? ` · ${esc(mealLabel(meal))} only` : ''} · Printed ${esc(new Date().toLocaleString())}</p>
<div class="kpis"><div class="kpi">Drinks sold<b>${money(report.drinks.amount)}</b></div><div class="kpi">Food sold<b>${money(report.food.amount)}</b></div><div class="kpi">Total sales<b>${money(report.total)}</b></div><div class="kpi">Orders<b>${esc(report.orders)}</b></div><div class="kpi">Still unpaid<b>${money(report.unpaid)}</b></div></div>
${report.adjustments && (report.adjustments.discount > 0 || report.adjustments.complimentary > 0) ? `<div class="kpis"><div class="kpi">Discounts given (${esc(report.adjustments.discountOrders)})<b>${money(report.adjustments.discount)}</b></div><div class="kpi">Complimentary (${esc(report.adjustments.complimentaryOrders)})<b>${money(report.adjustments.complimentary)}</b></div><div class="kpi">Net takings<b>${money(report.adjustments.net)}</b></div></div>` : ''}
${meal === 'all' && dayReport ? `<table><thead><tr><th>Meal</th><th class="r">Items</th><th class="r">Orders</th><th class="r">Sales</th></tr></thead><tbody>${MEAL_PERIODS.map((p) => `<tr><td>${esc(p.label)} (${esc(p.hours)})</td><td class="r">${qty(dayReport.meals?.[p.key]?.quantity || 0)}</td><td class="r">${dayReport.meals?.[p.key]?.orders || 0}</td><td class="r">${money(dayReport.meals?.[p.key]?.amount || 0)}</td></tr>`).join('')}</tbody></table>` : ''}
${sectionHtml('Drinks', report.drinks, 'No drinks sold on this day.', meal === 'all')}
${sectionHtml('Food', report.food, 'No food recorded on this day. Food shows here when its menu items are set to Served from Kitchen.', meal === 'all')}
<p class="note">Sales include orders not yet paid (carried over). Cancelled orders and lines are left out.</p>
${stock.map(stockHtml).join('')}
<div class="sig"><div>Prepared by: ${esc(preparedBy)}</div><div>Checked by</div><div>Approved by (manager)</div></div></body></html>`;

export const printSalesReport = (opts) => printHtml(salesReportHtml(opts));

// Sheets for downloadXlsx(): a summary, drinks, food and one stock sheet per location.
export const salesReportSheets = ({ date, report, dayReport = null, meal = 'all', stock = [] }) => {
  const m = meal === 'all';
  const itemRows = (s) => [
    ['Item', 'Category', 'Quantity', ...(m ? MEAL_PERIODS.map((p) => `${p.label} qty`) : []), 'Unit price', 'Amount', 'Of which unpaid'],
    ...s.items.map((i) => [i.name, i.category || '', i.quantity, ...(m ? MEAL_PERIODS.map((p) => i.meals?.[p.key]?.quantity || 0) : []), i.unit_price, i.amount, i.unpaid]),
    ['Total', '', s.quantity, ...(m ? MEAL_PERIODS.map((p) => s.items.reduce((a, i) => a + (i.meals?.[p.key]?.quantity || 0), 0)) : []), '', s.amount, s.unpaid],
  ];
  const sheetName = (name, used) => {
    let base = String(name).replace(/[\\/?*[\]:]/g, ' ').trim().slice(0, 31) || 'Stock';
    let n = 2; let out = base;
    while (used.has(out.toLowerCase())) { const sfx = ` ${n++}`; out = base.slice(0, 31 - sfx.length) + sfx; }
    used.add(out.toLowerCase());
    return out;
  };
  const used = new Set(['summary', 'drinks', 'food']);
  return [
    { name: 'Summary', widths: [28, 16], rows: [
      ['Business day', date], ['Meal', m ? 'Whole day' : mealLabel(meal)], ['Drinks sold', report.drinks.amount], ['Food sold', report.food.amount], ['Total sales', report.total],
      ['Orders', report.orders], ['Still unpaid (included above)', report.unpaid],
      ...(report.adjustments && (report.adjustments.discount > 0 || report.adjustments.complimentary > 0) ? [['Discounts given', report.adjustments.discount], ['Complimentary', report.adjustments.complimentary], ['Net takings', report.adjustments.net]] : []),
      ...(m && dayReport ? MEAL_PERIODS.map((p) => [`${p.label} sales`, dayReport.meals?.[p.key]?.amount || 0]) : []),
    ] },
    { name: 'Drinks', widths: [30, 20, 10, 12, 12, 12, 12, 12, 14], rows: itemRows(report.drinks) },
    { name: 'Food', widths: [30, 20, 10, 12, 12, 12, 12, 12, 14], rows: itemRows(report.food) },
    ...stock.map((s) => {
      const t = stockSheetTotals(s.rows);
      return {
        name: sheetName(`Stock ${s.location}`, used), widths: [30, 10, 10, 10, 10, 10, 10, 10, 10, 12],
        rows: [
          ['Item', 'Unit', 'Opening', 'Received', 'Sold', 'Moved out', 'Closing', 'Counted', 'Variance', 'Variance at cost'],
          ...s.rows.map((r) => [r.name, r.unit || '', Number(r.opening) || 0, Number(r.received) || 0, Number(r.sold) || 0, Number(r.transferred_out) || 0,
            Number(r.remaining) || 0, r.counted == null ? null : Number(r.counted), r.variance == null ? null : Number(r.variance),
            r.variance_value == null ? null : Number(r.variance_value)]),
          ['Total', '', t.opening, t.received, t.sold, t.movedOut, t.remaining, null, null, t.varianceValue],
        ],
      };
    }),
  ];
};
