import { jsPDF } from 'jspdf';
import { format } from 'date-fns';
import { HOTEL_NAME } from '../lib/hotelBrand';
import { GHS, bullets, barChart, chartRow, coverPage, addFooters, heading, kpiTiles, paragraph, pieChart, plainTable, sectionHead } from './boardPdf';

// The daily and financial reports use the same design as the board report: a cover page, then one titled section per page
// (red rule, KPI tiles, charts, borderless tables) and a footer with page numbers.
const MARGIN = 20;
const num = (v) => Number(v) || 0;
const sum = (rows, f) => rows.reduce((t, r) => t + num(f(r)), 0);
const METHOD = { cash: 'Cash', mobile_money: 'Mobile money', momo: 'Mobile money', card: 'Card', bank: 'Bank', room_charge: 'Room charge' };
const DEPT = { rooms: 'Rooms', restaurant: 'Restaurant', bar: 'Bar', pool: 'Pool', services: 'Services', deposit: 'Deposits', supermarket: 'Supermarket' };
const whole = (v) => String(Math.round(v));

const renderSections = (doc, sections) => {
  sections.forEach(([title, fn], i) => {
    doc.addPage();
    fn(sectionHead(doc, MARGIN, i + 1, title));
  });
};

/** Daily report: `d` comes from fetchDailyReport(). Returns the jsPDF document. */
export const buildDailyReportPdf = (d, preparedBy = '', logo = null) => {
  const doc = new jsPDF();
  const rev = d.revenue;
  const occ = d.totalRooms ? `${Math.round(((d.inHouse || 0) / d.totalRooms) * 100)}%` : '-';
  const deps = (rev?.departments?.length ? rev.departments.map((x) => ({ label: x.name, value: num(x.net) })) : Object.entries(d.payments.byDept).map(([k, v]) => ({ label: DEPT[k] || k, value: num(v) })));
  const methods = Object.entries(d.payments.byMethod).map(([k, v]) => ({ label: METHOD[k] || k, value: num(v) }));
  const expTotal = sum(d.expenses.filter((e) => e.status !== 'rejected'), (e) => e.amount);
  const cashShort = sum(d.frontdeskCloses, (r) => r.over_short) + sum(d.barCloses, (r) => r.over_short);
  const dayText = format(new Date(`${d.date}T00:00:00`), 'EEEE, d MMMM yyyy');

  coverPage(doc, logo, dayText, preparedBy || 'Management', { titles: ['Daily', 'Operations Report'], note: 'CONFIDENTIAL - FOR MANAGEMENT' });

  const sections = [];
  sections.push(['The day at a glance', (y) => {
    y = kpiTiles(doc, MARGIN, y, [['Collected', GHS(d.payments.total)], ['Arrivals', d.arrivals ?? '-'], ['Departures', d.departures ?? '-'], ['Occupancy', occ]]);
    const top = [...deps].sort((a, b) => b.value - a.value)[0];
    y = heading(doc, MARGIN, y, 'The day in brief');
    y = paragraph(doc, MARGIN, y + 4, `On ${dayText}, ${HOTEL_NAME} collected ${GHS(d.payments.total)} across ${d.payments.count} payment${d.payments.count === 1 ? '' : 's'}` +
      `${rev ? `, with net revenue of ${GHS(rev.net_revenue)} and ${GHS(rev.tax_total)} of taxes and levies` : ''}. ` +
      `${top ? `${top.label} was the largest earner. ` : ''}` +
      `${d.inHouse != null ? `${d.inHouse} guest${d.inHouse === 1 ? ' was' : 's were'} in house${d.totalRooms ? ` of ${d.totalRooms} rooms` : ''}, with ${d.arrivals ?? 0} arrival${d.arrivals === 1 ? '' : 's'} and ${d.departures ?? 0} departure${d.departures === 1 ? '' : 's'}. ` : ''}` +
      `${d.expenses.length ? `Expenses recorded for the day total ${GHS(expTotal)}.` : 'No expenses were recorded.'}`);
    y = chartRow(doc, MARGIN, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, rev ? 'Net revenue by department' : 'Collections by department', deps, (v) => GHS(v).replace('.00', '')),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Receipts by method', methods));
    y = heading(doc, MARGIN, y, rev ? 'Revenue by department (net of taxes and levies)' : 'Collections by department');
    y = plainTable(doc, MARGIN, y + 2, ['Department', 'Amount'], [...deps.map((x) => [x.label, GHS(x.value)]), ...(rev ? [['Net revenue', GHS(rev.net_revenue)], ['Taxes and levies', GHS(rev.tax_total)], ['Gross (what guests paid)', GHS(rev.gross_revenue)]] : [])], { bold: rev ? [deps.length, deps.length + 2] : [] });
    y = heading(doc, MARGIN, y, 'Receipts by method');
    return plainTable(doc, MARGIN, y + 2, ['Method', 'Amount'], methods.map((x) => [x.label, GHS(x.value)]));
  }]);

  sections.push(['Cash and closes', (y) => {
    y = kpiTiles(doc, MARGIN, y, [['Front desk closes', String(d.frontdeskCloses.length)], ['Bar closes', String(d.barCloses.length)], ['Cash over / (short)', GHS(cashShort), cashShort < 0 ? 'bad' : undefined]]);
    y = heading(doc, MARGIN, y, 'Front desk');
    y = plainTable(doc, MARGIN, y + 2, ['Receptionist', 'Collected', 'Cash', 'Counted', 'Over / short', 'How'], d.frontdeskCloses.map((r) => [r.user_name || '-', GHS(r.gross_total), GHS(r.by_method?.cash), r.cash_counted == null ? '-' : GHS(r.cash_counted), r.over_short == null ? '-' : GHS(r.over_short), r.close_type === 'auto' ? 'Midnight' : 'Manual']), { numeric: [1, 2, 3, 4] });
    y = heading(doc, MARGIN, y, 'Bar and restaurant');
    return plainTable(doc, MARGIN, y + 2, ['Waiter', 'Sales', 'Bar', 'Kitchen', 'Counted', 'Over / short'], d.barCloses.map((r) => [r.server_name || '-', GHS(r.gross_total), GHS(r.bar_total), GHS(r.kitchen_total), r.cash_counted == null ? '-' : GHS(r.cash_counted), r.over_short == null ? '-' : GHS(r.over_short)]));
  }]);

  sections.push(['Expenses', (y) => {
    y = kpiTiles(doc, MARGIN, y, [['Expenses (pending and approved)', GHS(expTotal)], ['Items', String(d.expenses.length)]]);
    return plainTable(doc, MARGIN, y, ['No.', 'Payee', 'For', 'Paid from', 'Status', 'Amount'], d.expenses.map((e) => [`#${e.expense_no}`, e.payee, e.description, METHOD[e.paid_from] || e.paid_from, e.status, GHS(e.amount)]), { numeric: [5] });
  }]);

  sections.push(['Notes', (y) => bullets(doc, MARGIN, y, [
    'Figures are read live from the system when the report is generated. A part that shows nothing means nothing was recorded for the day, or the person generating the report cannot see that data.',
    'Revenue is net of taxes and levies (prices are tax-inclusive). Collections are the payments received on the business day.',
    'The business day closes at 12:00 AM Africa/Accra. Each receptionist and waiter closes their own day; unclosed days close automatically at midnight.',
    'Occupancy = guests currently in house / rooms in the hotel. Amounts are in Ghana cedis (shown as GHS in this PDF).'])]);

  renderSections(doc, sections);
  addFooters(doc, 'Daily Report', d.date);
  return doc;
};

/** Financial report: invoices and pool takings for a period. `f` = { periodText, invoices, poolVisits, from, to } */
export const buildFinancialReportPdf = (f, preparedBy = '', logo = null) => {
  const doc = new jsPDF();
  const inv = f.invoices || []; const pool = f.poolVisits || [];
  const room = sum(inv, (i) => i.room_total); const service = sum(inv, (i) => i.service_total); const poolTotal = sum(pool, (v) => v.amount);
  const total = room + service + poolTotal;
  const sources = [{ label: 'Rooms', value: room }, { label: 'Restaurant / bar & services', value: service }, { label: 'Pool', value: poolTotal }];
  const pctOf = (v) => (total > 0 ? `${((v / total) * 100).toFixed(1)}%` : '-');
  const status = {};
  inv.forEach((i) => { const k = i.status || 'Unspecified'; status[k] = status[k] || { n: 0, amount: 0 }; status[k].n += 1; status[k].amount += num(i.amount); });
  const paid = sum(inv.filter((i) => /^paid$/i.test(i.status || '')), (i) => i.amount);
  const invoiced = sum(inv, (i) => i.amount);
  const byDay = {};
  inv.forEach((i) => { const k = String(i.created_at || '').slice(0, 10); if (k) byDay[k] = (byDay[k] || 0) + num(i.room_total) + num(i.service_total); });
  pool.forEach((v) => { const k = String(v.visit_date || '').slice(0, 10); if (k) byDay[k] = (byDay[k] || 0) + num(v.amount); });
  const dayRows = Object.entries(byDay).sort(([a], [b]) => (a < b ? -1 : 1));

  coverPage(doc, logo, f.periodText, preparedBy || 'Management', { titles: ['Financial', 'Report'], note: 'CONFIDENTIAL - FOR MANAGEMENT' });
  const sections = [];
  sections.push(['Financial overview', (y) => {
    y = kpiTiles(doc, MARGIN, y, [['Total revenue', GHS(total)], ['Rooms', GHS(room)], ['Restaurant / bar & services', GHS(service)], ['Pool', GHS(poolTotal)]]);
    y = heading(doc, MARGIN, y, 'The period in brief');
    const top = [...sources].sort((a, b) => b.value - a.value)[0];
    y = paragraph(doc, MARGIN, y + 4, `For ${f.periodText}, ${HOTEL_NAME} billed ${GHS(total)} across ${inv.length} invoice${inv.length === 1 ? '' : 's'} and ${pool.length} pool visit${pool.length === 1 ? '' : 's'}. ` +
      `${top && top.value > 0 ? `${top.label} was the largest source at ${pctOf(top.value)} of the total. ` : ''}${invoiced > 0 ? `${GHS(paid)} of the ${GHS(invoiced)} invoiced has been paid.` : ''}`);
    y = chartRow(doc, MARGIN, y, (x, yy, w, h) => pieChart(doc, x, yy, w, h, 'Revenue by source', sources, (v) => GHS(v).replace('.00', '')),
      (x, yy, w, h) => barChart(doc, x, yy, w, h, 'Amount by source', sources));
    y = heading(doc, MARGIN, y, 'Revenue by source');
    return plainTable(doc, MARGIN, y + 2, ['Source', 'Amount', 'Share'], [...sources.map((s) => [s.label, GHS(s.value), pctOf(s.value)]), ['Total revenue', GHS(total), total > 0 ? '100%' : '-']], { bold: 'last' });
  }]);
  sections.push(['Invoices', (y) => {
    y = kpiTiles(doc, MARGIN, y, [['Invoiced', GHS(invoiced)], ['Paid', GHS(paid), 'good'], ['Outstanding', GHS(invoiced - paid), invoiced - paid > 0 ? 'bad' : undefined], ['Invoices', String(inv.length)]]);
    y = heading(doc, MARGIN, y, 'Invoices by status');
    y = plainTable(doc, MARGIN, y + 2, ['Status', 'Invoices', 'Amount'], Object.entries(status).map(([k, v]) => [k, String(v.n), GHS(v.amount)]));
    y = heading(doc, MARGIN, y, 'Revenue by day');
    return plainTable(doc, MARGIN, y + 2, ['Date', 'Revenue'], dayRows.slice(-45).map(([k, v]) => [k, GHS(v)]));
  }]);
  sections.push(['Notes', (y) => bullets(doc, MARGIN, y, [
    'Figures are read live from billing invoices and pool visits for the period. Room, restaurant / bar & service amounts come from each invoice; pool amounts from pool visits.',
    'For revenue net of taxes and levies, taxes payable and the ledger-based profit and loss, see the Accounting page and the Board-Level Executive Report.',
    'Amounts are in Ghana cedis (shown as GHS in this PDF).'])]);
  renderSections(doc, sections);
  addFooters(doc, 'Financial Report', format(new Date(), 'd MMMM yyyy'));
  return doc;
};
