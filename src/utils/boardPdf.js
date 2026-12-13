import { format } from 'date-fns';
import autoTable from 'jspdf-autotable';
import { HOTEL_NAME, HOTEL_LOCATION, addReportLogo } from '../lib/hotelBrand';

// Board-level report: drawing helpers, the data the report needs, and every section.
// Pages are white with a red rule, light KPI tiles and plain tables, like the rest of the app.

export const C = { primary: [250, 36, 60], dark: [29, 29, 31], grey: [110, 110, 115], line: [226, 226, 230], light: [245, 245, 247], good: [30, 150, 70] };
export const GHS = (v) => `GHS ${Number(v || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const num = (v) => Number(v) || 0;
const sum = (rows, f) => rows.reduce((t, r) => t + num(f(r)), 0);
const pct = (a, b) => (b > 0 ? `${((a / b) * 100).toFixed(1)}%` : '-');
const count = (n) => Number(n || 0).toLocaleString();
const by = (rows, key) => rows.reduce((o, r) => { const k = key(r) || 'Unspecified'; (o[k] = o[k] || []).push(r); return o; }, {});
const inHouse = (r) => /^checked[\s_-]?in$/i.test(r.status || '');
const is = (v, w) => new RegExp(`^${w}$`, 'i').test(v || '');
const accountTypes = [['asset', 'Assets'], ['liability', 'Liabilities'], ['equity', 'Equity'], ['revenue', 'Revenue'], ['cogs', 'Cost of sales'], ['expense', 'Expenses']];

// ---------- drawing helpers ----------
export const sectionHead = (doc, margin, no, title) => {
  const w = doc.internal.pageSize.width;
  doc.setFont('helvetica', 'normal'); doc.setFontSize(9); doc.setTextColor(...C.grey);
  doc.text(`${HOTEL_NAME.toUpperCase()}  |  SECTION ${no}`, margin, margin);
  doc.setFont('helvetica', 'bold'); doc.setFontSize(22); doc.setTextColor(...C.dark);
  doc.text(title, margin, margin + 11);
  doc.setDrawColor(...C.primary); doc.setLineWidth(0.8);
  doc.line(margin, margin + 16, w - margin, margin + 16);
  return margin + 26;
};

// Start a new page when fewer than `need` mm remain.
const room = (doc, margin, y, need) => {
  if (y > doc.internal.pageSize.height - 22 - need) { doc.addPage(); return margin; }
  return y;
};

export const kpiTiles = (doc, margin, y, items) => {
  y = room(doc, margin, y, 34);
  const w = doc.internal.pageSize.width;
  const gap = 4;
  const tw = (w - margin * 2 - gap * (items.length - 1)) / items.length;
  items.forEach(([label, value, tone], i) => {
    const x = margin + i * (tw + gap);
    doc.setFillColor(...C.light); doc.roundedRect(x, y, tw, 24, 3, 3, 'F');
    doc.setFont('helvetica', 'normal'); doc.setFontSize(7.5); doc.setTextColor(...C.grey);
    doc.text(String(label).toUpperCase(), x + 4, y + 8, { maxWidth: tw - 8 });
    doc.setFont('helvetica', 'bold'); doc.setFontSize(String(value).length > 12 ? 11 : 14);
    doc.setTextColor(...(tone === 'bad' ? C.primary : tone === 'good' ? C.good : C.dark));
    doc.text(String(value), x + 4, y + 18, { maxWidth: tw - 8 });
  });
  return y + 34;
};

export const heading = (doc, margin, y, text) => {
  y = room(doc, margin, y, 30);
  doc.setFont('helvetica', 'bold'); doc.setFontSize(12); doc.setTextColor(...C.dark);
  doc.text(text, margin, y);
  return y + 4;
};

// Plain table. `bold` is a set of row indexes (or 'last') to emphasise, `numeric` columns are right-aligned (all but the first by default).
export const plainTable = (doc, margin, y, head, body, opts = {}) => {
  const { bold = [], numeric } = opts;
  const rightCols = numeric || head.map((_, i) => i).filter((i) => i > 0);
  const boldRows = bold === 'last' ? [body.length - 1] : bold;
  if (!body.length) body = [[...head.map((_, i) => (i === 0 ? 'Nothing recorded in this period.' : ''))]];
  autoTable(doc, {
    startY: y, head: [head], body, theme: 'plain',
    styles: { fontSize: 9.5, cellPadding: { top: 2, bottom: 2, left: 2, right: 2 }, textColor: C.dark, lineColor: C.line, lineWidth: { bottom: 0.2 } },
    headStyles: { fontSize: 8, fontStyle: 'bold', textColor: C.grey, lineWidth: { bottom: 0.5 }, lineColor: C.dark },
    columnStyles: rightCols.reduce((o, i) => ({ ...o, [i]: { halign: 'right' } }), {}),
    didParseCell: (d) => {
      if (d.section === 'head' && rightCols.includes(d.column.index)) d.cell.styles.halign = 'right';
      if (d.section === 'body' && boldRows.includes(d.row.index)) { d.cell.styles.fontStyle = 'bold'; d.cell.styles.fillColor = C.light; }
    },
    margin: { left: margin, right: margin, bottom: 22 }
  });
  return doc.lastAutoTable.finalY + 9;
};

export const bullets = (doc, margin, y, items) => {
  doc.setFont('helvetica', 'normal'); doc.setFontSize(10.5); doc.setTextColor(...C.dark);
  items.forEach((t) => {
    y = room(doc, margin, y, 14);
    const lines = doc.splitTextToSize(t, doc.internal.pageSize.width - margin * 2 - 8);
    doc.setFillColor(...C.primary); doc.circle(margin + 1.5, y - 1.2, 0.9, 'F');
    doc.text(lines, margin + 6, y);
    y += lines.length * 5.5 + 2;
  });
  return y + 4;
};

const paragraph = (doc, margin, y, text) => {
  doc.setFont('helvetica', 'normal'); doc.setFontSize(10.5); doc.setTextColor(...C.dark);
  const lines = doc.splitTextToSize(text, doc.internal.pageSize.width - margin * 2);
  y = room(doc, margin, y, lines.length * 5.5 + 4);
  doc.text(lines, margin, y);
  return y + lines.length * 5.5 + 6;
};

export const coverPage = (doc, logo, periodText, preparedBy) => {
  const w = doc.internal.pageSize.width; const h = doc.internal.pageSize.height;
  doc.setFillColor(...C.primary); doc.rect(0, 0, w, 6, 'F');
  if (logo) { try { addReportLogo(doc, logo, w / 2 - 60, 40, 120, 48); } catch (e) { /* logo is optional */ } }
  doc.setTextColor(...C.dark); doc.setFont('helvetica', 'bold'); doc.setFontSize(30);
  doc.text('Board of Directors', w / 2, 130, { align: 'center' });
  doc.text('Executive Report', w / 2, 144, { align: 'center' });
  doc.setDrawColor(...C.primary); doc.setLineWidth(1.2); doc.line(w / 2 - 18, 154, w / 2 + 18, 154);
  doc.setFont('helvetica', 'normal'); doc.setFontSize(13); doc.setTextColor(...C.grey);
  doc.text(HOTEL_NAME, w / 2, 168, { align: 'center' });
  doc.text(HOTEL_LOCATION, w / 2, 176, { align: 'center' });
  doc.setFontSize(12); doc.setTextColor(...C.dark);
  doc.text(periodText, w / 2, 198, { align: 'center' });
  doc.setFontSize(11); doc.setTextColor(...C.grey);
  doc.text(`Prepared by ${preparedBy}  -  ${format(new Date(), 'd MMMM yyyy, HH:mm')}`, w / 2, 207, { align: 'center' });
  doc.setFontSize(9);
  doc.text('CONFIDENTIAL - FOR BOARD MEMBERS ONLY', w / 2, h - 24, { align: 'center' });
};

export const addFooters = (doc) => {
  const total = doc.internal.getNumberOfPages();
  const w = doc.internal.pageSize.width; const h = doc.internal.pageSize.height;
  for (let i = 2; i <= total; i += 1) {
    doc.setPage(i);
    doc.setDrawColor(...C.line); doc.setLineWidth(0.3); doc.line(20, h - 16, w - 20, h - 16);
    doc.setTextColor(...C.grey); doc.setFontSize(8.5); doc.setFont('helvetica', 'normal');
    doc.text(`${HOTEL_NAME} - Board Report`, 20, h - 9);
    doc.text(format(new Date(), 'MMMM yyyy'), w / 2, h - 9, { align: 'center' });
    doc.text(`Page ${i - 1} of ${total - 1}`, w - 20, h - 9, { align: 'right' });
  }
};

// ---------- data ----------
const rows = async (q) => { try { const { data, error } = await q; return error ? [] : (data || []); } catch (e) { return []; } };
const one = async (q) => { try { const { data, error } = await q; return error ? null : data; } catch (e) { return null; } };

/** Everything the report reads, fetched live when the report is generated. Each source is optional: a table the user cannot read is left empty. */
export async function fetchBoardData(supabase, startDate, endDate) {
  const from = format(startDate, 'yyyy-MM-dd'); const to = format(endDate, 'yyyy-MM-dd');
  const a = startDate.toISOString(); const b = endDate.toISOString();
  const range = (t) => supabase.from(t).select('*').gte('created_at', a).lte('created_at', b);
  const [ledger, overShort, tb, bs, periods, rooms, reservations, guests, invoices, invoiceItems, tasks, services, orders, orderItems, inventory, inventoryTx,
    staff, schedules, pool, supermarket, tickets, housekeeping, supplierInvoices, payrollRuns, leaves, expenses, flags, deptStock, accounts, bankAccounts] = await Promise.all([
    one(supabase.rpc('revenue_report', { p_from: from, p_to: to })),
    one(supabase.rpc('over_short_report', { p_from: from, p_to: to })),
    rows(supabase.rpc('gl_trial_balance', { p_from: from, p_to: to })),
    rows(supabase.rpc('gl_balances_as_of', { p_to: to })),
    rows(supabase.from('gl_periods').select('*').order('month', { ascending: false }).limit(12)),
    rows(supabase.from('rooms').select('*')),
    rows(range('reservations')),
    rows(range('guests')),
    rows(range('invoices')),
    rows(range('invoice_items')),
    rows(range('tasks')),
    rows(range('service_requests')),
    rows(range('restaurant_orders')),
    rows(supabase.from('restaurant_order_items').select('quantity, total_price, status, created_at, restaurant_menu_items(name)').gte('created_at', a).lte('created_at', b)),
    rows(supabase.from('inventory_items').select('*')),
    rows(range('inventory_transactions')),
    rows(supabase.from('staff').select('*')),
    rows(supabase.from('staff_schedules').select('*').gte('shift_date', from).lte('shift_date', to)),
    rows(range('pool_visits')),
    rows(range('supermarket_sales')),
    rows(supabase.from('maintenance_tickets').select('*')),
    rows(range('housekeeping_log')),
    rows(supabase.from('supplier_invoices').select('*')),
    rows(supabase.from('payroll_runs').select('*').order('month', { ascending: false }).limit(6)),
    rows(supabase.from('staff_leaves').select('*').gte('start_date', from).lte('start_date', to)),
    rows(supabase.from('expenses').select('*').gte('expense_date', from).lte('expense_date', to)),
    rows(supabase.from('red_flags').select('*')),
    rows(supabase.from('department_stock').select('*')),
    rows(supabase.from('gl_accounts').select('id, code, name, type')),
    rows(supabase.from('bank_accounts').select('*'))
  ]);
  return { from, to, ledger, overShort, tb, bs, periods, rooms, reservations, guests, invoices, invoiceItems, tasks, services, orders, orderItems, inventory, inventoryTx,
    staff, schedules, pool, supermarket, tickets, housekeeping, supplierInvoices, payrollRuns, leaves, expenses, flags, deptStock, accounts, bankAccounts };
}

// ---------- sections ----------
const trialByType = (tb) => accountTypes.map(([type, label]) => {
  const list = (tb || []).filter((r) => r.type === type && (num(r.debit) || num(r.credit)));
  const side = type === 'asset' || type === 'cogs' || type === 'expense' ? 'debit' : 'credit';
  const other = side === 'debit' ? 'credit' : 'debit';
  return { type, label, list, side, total: sum(list, (r) => num(r[side]) - num(r[other])) };
});

export function renderBoardSections(doc, margin, d) {
  const sections = [];
  const add = (title, fn) => sections.push([title, fn]);
  const L = d.ledger;
  const groups = trialByType(d.tb);
  const T = (t) => groups.find((g) => g.type === t)?.total || 0;
  const revenue = T('revenue'); const cogs = T('cogs'); const expenses = T('expense');
  const grossProfit = revenue - cogs; const netProfit = grossProfit - expenses;
  const roomsTotal = d.rooms.length;
  const rs = L?.rooms || {};
  const occ = rs.occupancy_pct != null ? `${rs.occupancy_pct}%` : pct(d.rooms.filter((r) => is(r.status, 'occupied')).length, roomsTotal);
  const invoiceTotal = sum(d.invoices, (i) => i.amount);
  const invoicePaid = sum(d.invoices.filter((i) => is(i.status, 'paid')), (i) => i.amount);
  const orderRevenue = sum(d.orders, (o) => o.total_amount);

  // 1 Overview
  add('Executive overview', (y) => {
    y = kpiTiles(doc, margin, y, [
      ['Net revenue', GHS(L ? L.net_revenue : revenue)], ['Net profit', GHS(netProfit), netProfit < 0 ? 'bad' : 'good'], ['Occupancy', occ], ['Cash over / (short)', GHS(L?.cash_over_short), num(L?.cash_over_short) < 0 ? 'bad' : undefined]]);
    y = heading(doc, margin, y, 'Summary');
    y = paragraph(doc, margin, y + 4, `Between ${d.from} and ${d.to}, ${HOTEL_NAME} recorded net revenue of ${GHS(L ? L.net_revenue : revenue)} ` +
      `(${GHS(L?.gross_revenue)} including taxes and levies). The books show gross profit of ${GHS(grossProfit)} and a ${netProfit < 0 ? 'loss' : 'net profit'} of ${GHS(Math.abs(netProfit))}. ` +
      `Room occupancy was ${occ}${rs.adr != null ? ` at an average daily rate of ${GHS(rs.adr)}` : ''}. ` +
      `${d.guests.length} new guest records, ${d.reservations.length} reservations and ${d.orders.length} restaurant and bar orders were handled.`);
    y = heading(doc, margin, y, 'Revenue by department');
    const deps = L?.departments || [];
    y = plainTable(doc, margin, y + 2, ['Department', 'Net revenue', 'Share'], [...deps.map((x) => [x.name, GHS(x.net), pct(num(x.net), num(L.net_revenue))]), ['Total', GHS(L?.net_revenue), deps.length ? '100.0%' : '-']], { bold: 'last' });
    y = heading(doc, margin, y, 'Contents');
    return bullets(doc, margin, y + 2, ['Financial performance and detailed accounting: profit and loss, balance sheet, trial balance, cash and payables, month close',
      'Departments: rooms and front office, restaurant and bar, other outlets, housekeeping and maintenance, inventory and procurement, human resources and payroll, guest experience',
      'Controls and risk: red flags, cash differences and notes on how the figures are produced']);
  });

  // 2 Financial performance
  add('Financial performance', (y) => {
    y = kpiTiles(doc, margin, y, [['Net revenue', GHS(L?.net_revenue)], ['Taxes & levies', GHS(L?.tax_total)], ['Gross (guests paid)', GHS(L?.gross_revenue)], ['Invoices paid', pct(invoicePaid, invoiceTotal)]]);
    y = heading(doc, margin, y, 'Taxes and levies collected');
    y = plainTable(doc, margin, y + 2, ['Tax or levy', 'Collected'], [...(L?.taxes || []).map((t) => [t.name, GHS(t.amount)]), ['Total', GHS(L?.tax_total)]], { bold: 'last' });
    const METHOD = { cash: 'Cash', mobile_money: 'Mobile money', card: 'Card', bank: 'Bank', room_charge: 'Room charge' };
    y = heading(doc, margin, y, 'Receipts by method');
    const rec = Object.entries(L?.receipts_by_method || {});
    y = plainTable(doc, margin, y + 2, ['Method', 'Amount', 'Share'], rec.map(([k, v]) => [METHOD[k] || k, GHS(v), pct(num(v), sum(rec, (r) => r[1]))]));
    y = heading(doc, margin, y, 'Department by payment method');
    return plainTable(doc, margin, y + 2, ['Department', 'Method', 'Amount'], (L?.receipts_matrix || []).map((m) => [m.department, METHOD[m.method] || m.method, GHS(m.amount)]), { numeric: [2] });
  });

  // 3 P&L
  add('Profit and loss', (y) => {
    y = kpiTiles(doc, margin, y, [['Revenue', GHS(revenue)], ['Gross profit', GHS(grossProfit)], ['Expenses', GHS(expenses)], ['Net profit', GHS(netProfit), netProfit < 0 ? 'bad' : 'good']]);
    const body = []; const bold = [];
    [['revenue', 'Revenue'], ['cogs', 'Cost of sales']].forEach(([t, label]) => {
      const g = groups.find((x) => x.type === t);
      body.push([label.toUpperCase(), '']); bold.push(body.length - 1);
      g.list.forEach((r) => body.push([`${r.code}  ${r.name}`, GHS(num(r[g.side]) - num(r[g.side === 'debit' ? 'credit' : 'debit']))]));
      body.push([`Total ${label.toLowerCase()}`, GHS(g.total)]); bold.push(body.length - 1);
      if (t === 'cogs') { body.push(['Gross profit', GHS(grossProfit)]); bold.push(body.length - 1); }
    });
    const ex = groups.find((x) => x.type === 'expense');
    body.push(['EXPENSES', '']); bold.push(body.length - 1);
    ex.list.forEach((r) => body.push([`${r.code}  ${r.name}`, GHS(num(r.debit) - num(r.credit))]));
    body.push(['Total expenses', GHS(expenses)]); bold.push(body.length - 1);
    body.push(['Net profit', GHS(netProfit)]); bold.push(body.length - 1);
    y = plainTable(doc, margin, y, ['Account', 'Amount'], body, { bold });
    return paragraph(doc, margin, y, `Margins: gross ${pct(grossProfit, revenue)}, net ${pct(netProfit, revenue)} of revenue. Figures come from the general ledger for ${d.from} to ${d.to}.`);
  });

  // 4 Balance sheet
  add('Balance sheet', (y) => {
    const bsg = trialByType(d.bs);
    const B = (t) => bsg.find((g) => g.type === t)?.total || 0;
    const earnings = B('revenue') - B('cogs') - B('expense');
    const assets = B('asset'); const liabilities = B('liability'); const equity = B('equity') + earnings;
    y = kpiTiles(doc, margin, y, [['Total assets', GHS(assets)], ['Liabilities', GHS(liabilities)], ['Equity', GHS(equity)], ['Balanced', Math.abs(assets - liabilities - equity) < 0.01 ? 'Yes' : 'No', Math.abs(assets - liabilities - equity) < 0.01 ? 'good' : 'bad']]);
    const body = []; const bold = [];
    [['asset', 'Assets'], ['liability', 'Liabilities'], ['equity', 'Equity']].forEach(([t, label]) => {
      const g = bsg.find((x) => x.type === t);
      body.push([`${label.toUpperCase()}  (as at ${d.to})`, '']); bold.push(body.length - 1);
      g.list.forEach((r) => body.push([`${r.code}  ${r.name}`, GHS(num(r[g.side]) - num(r[g.side === 'debit' ? 'credit' : 'debit']))]));
      if (t === 'equity') body.push(['Earnings to date', GHS(earnings)]);
      body.push([`Total ${label.toLowerCase()}`, GHS(t === 'equity' ? equity : g.total)]); bold.push(body.length - 1);
    });
    return plainTable(doc, margin, y, ['Account', 'Balance'], body, { bold });
  });

  // 5 Trial balance
  add('Trial balance', (y) => {
    const body = []; const bold = [];
    let dr = 0; let cr = 0;
    groups.forEach((g) => {
      if (!g.list.length) return;
      body.push([g.label.toUpperCase(), '', '']); bold.push(body.length - 1);
      g.list.forEach((r) => { dr += num(r.debit); cr += num(r.credit); body.push([`${r.code}  ${r.name}`, num(r.debit) ? GHS(r.debit) : '', num(r.credit) ? GHS(r.credit) : '']); });
    });
    body.push([Math.abs(dr - cr) < 0.01 ? 'Totals (balanced)' : 'Totals (OUT OF BALANCE)', GHS(dr), GHS(cr)]); bold.push(body.length - 1);
    y = kpiTiles(doc, margin, y, [['Total debits', GHS(dr)], ['Total credits', GHS(cr)], ['Difference', GHS(dr - cr), Math.abs(dr - cr) < 0.01 ? 'good' : 'bad']]);
    return plainTable(doc, margin, y, ['Account', 'Debit', 'Credit'], body, { bold });
  });

  // 6 Cash, expenses, payables, close
  add('Cash, expenses and payables', (y) => {
    const os = d.overShort || { rows: [] };
    y = kpiTiles(doc, margin, y, [['Cash-up differences', GHS(os.cash_up_total), num(os.cash_up_total) < 0 ? 'bad' : undefined], ['Bar end-of-day', GHS(os.bar_close_total)], ['Stock count', GHS(os.stock_total)], ['Expenses claimed', GHS(sum(d.expenses.filter((e) => e.status !== 'rejected'), (e) => e.amount))]]);
    y = heading(doc, margin, y, 'Cash, bar and stock differences');
    y = plainTable(doc, margin, y + 2, ['Date', 'Source', 'Person', 'Expected', 'Counted', 'Difference'],
      (os.rows || []).slice(0, 40).map((r) => [r.business_date, ({ cash_up: 'Cash-up', bar_close: 'Bar End of Day', stock_count: 'Stock count' })[r.source] || r.source, r.person_name, GHS(r.expected), GHS(r.counted), GHS(r.difference)]), { numeric: [3, 4, 5] });
    y = heading(doc, margin, y, 'Expenses by status');
    const es = by(d.expenses, (e) => e.status);
    y = plainTable(doc, margin, y + 2, ['Status', 'Count', 'Amount'], Object.entries(es).map(([k, v]) => [k, count(v.length), GHS(sum(v, (e) => e.amount))]));
    const acct = Object.fromEntries(d.accounts.map((a) => [a.id, `${a.code} ${a.name}`]));
    y = heading(doc, margin, y, 'Approved expenses by account');
    const ea = by(d.expenses.filter((e) => e.status === 'approved'), (e) => acct[e.account_id]);
    y = plainTable(doc, margin, y + 2, ['Account', 'Count', 'Amount'], Object.entries(ea).map(([k, v]) => [k, count(v.length), GHS(sum(v, (e) => e.amount))]));
    y = heading(doc, margin, y, 'Supplier invoices (payables)');
    const si = by(d.supplierInvoices, (s) => s.status);
    y = plainTable(doc, margin, y + 2, ['Status', 'Invoices', 'Amount'], [...Object.entries(si).map(([k, v]) => [k, count(v.length), GHS(sum(v, (s) => s.total))]),
      ['Unpaid and approved or pending', count(d.supplierInvoices.filter((s) => !s.paid_at && s.status !== 'rejected').length), GHS(sum(d.supplierInvoices.filter((s) => !s.paid_at && s.status !== 'rejected'), (s) => s.total))]], { bold: 'last' });
    y = heading(doc, margin, y, 'Month close');
    return plainTable(doc, margin, y + 2, ['Month', 'Status', 'Closed'], d.periods.map((p) => [String(p.month).slice(0, 7), p.status, p.closed_at ? format(new Date(p.closed_at), 'd MMM yyyy') : '-']), { numeric: [] });
  });

  // 7 Rooms & front office
  add('Rooms and front office', (y) => {
    y = kpiTiles(doc, margin, y, [['Occupancy', occ], ['Average daily rate', rs.adr == null ? '-' : GHS(rs.adr)], ['RevPAR', rs.revpar == null ? '-' : GHS(rs.revpar)], ['Room revenue (net)', GHS(rs.rooms_net_revenue)]]);
    y = heading(doc, margin, y, 'Room inventory right now');
    const st = by(d.rooms, (r) => r.status);
    y = plainTable(doc, margin, y + 2, ['Status', 'Rooms'], [...Object.entries(st).map(([k, v]) => [k, count(v.length)]), ['Total rooms', count(roomsTotal)]], { bold: 'last' });
    y = heading(doc, margin, y, 'Housekeeping status');
    const hk = by(d.rooms, (r) => r.housekeeping_status);
    y = plainTable(doc, margin, y + 2, ['Housekeeping status', 'Rooms'], Object.entries(hk).map(([k, v]) => [k, count(v.length)]));
    y = heading(doc, margin, y, 'Reservations created in the period');
    const rv = by(d.reservations, (r) => r.status);
    y = plainTable(doc, margin, y + 2, ['Status', 'Reservations', 'Value'], [...Object.entries(rv).map(([k, v]) => [k, count(v.length), GHS(sum(v, (r) => r.room_price))]), ['Total', count(d.reservations.length), GHS(sum(d.reservations, (r) => r.room_price))]], { bold: 'last' });
    y = heading(doc, margin, y, 'Room types');
    const rt = by(d.rooms, (r) => r.type);
    y = plainTable(doc, margin, y + 2, ['Room type', 'Rooms', 'Standard rate'], Object.entries(rt).map(([k, v]) => [k, count(v.length), GHS(v[0]?.price)]));
    y = kpiTiles(doc, margin, y, [['In house', count(d.rooms.filter((r) => is(r.status, 'occupied')).length || d.reservations.filter(inHouse).length)], ['Room nights sold', count(rs.room_nights_sold)], ['Room nights available', count(rs.room_nights_available)], ['New guests', count(d.guests.length)]]);
    return y;
  });

  // 8 Restaurant & bar
  add('Restaurant and bar', (y) => {
    const done = d.orders.filter((o) => is(o.status, 'completed') || is(o.status, 'paid') || is(o.status, 'delivered'));
    y = kpiTiles(doc, margin, y, [['Sales', GHS(orderRevenue)], ['Orders', count(d.orders.length)], ['Average order', GHS(d.orders.length ? orderRevenue / d.orders.length : 0)], ['Completed', pct(done.length, d.orders.length)]]);
    y = heading(doc, margin, y, 'Orders by type');
    const ot = by(d.orders, (o) => o.order_type);
    y = plainTable(doc, margin, y + 2, ['Order type', 'Orders', 'Sales', 'Share'], [...Object.entries(ot).map(([k, v]) => [k, count(v.length), GHS(sum(v, (o) => o.total_amount)), pct(sum(v, (o) => o.total_amount), orderRevenue)]), ['Total', count(d.orders.length), GHS(orderRevenue), d.orders.length ? '100.0%' : '-']], { bold: 'last' });
    y = heading(doc, margin, y, 'Orders by status');
    y = plainTable(doc, margin, y + 2, ['Status', 'Orders', 'Sales'], Object.entries(by(d.orders, (o) => o.status)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (o) => o.total_amount))]));
    y = heading(doc, margin, y, 'Best-selling items');
    const items = by(d.orderItems.filter((i) => !is(i.status, 'cancelled')), (i) => i.restaurant_menu_items?.name);
    const top = Object.entries(items).map(([k, v]) => [k, sum(v, (i) => i.quantity), sum(v, (i) => i.total_price)]).sort((p, q) => q[2] - p[2]).slice(0, 15);
    return plainTable(doc, margin, y + 2, ['Item', 'Quantity', 'Sales'], top.map(([k, q, t]) => [k, count(q), GHS(t)]));
  });

  // 9 Other outlets
  add('Other outlets: pool and supermarket', (y) => {
    const poolTotal = sum(d.pool, (p) => p.amount); const smTotal = sum(d.supermarket, (s) => s.total_amount);
    y = kpiTiles(doc, margin, y, [['Pool takings', GHS(poolTotal)], ['Pool visits', count(d.pool.length)], ['Supermarket sales', GHS(smTotal)], ['Supermarket receipts', count(d.supermarket.length)]]);
    y = heading(doc, margin, y, 'Pool by pass type');
    y = plainTable(doc, margin, y + 2, ['Pass type', 'Visits', 'Takings'], Object.entries(by(d.pool, (p) => p.pass_type)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (p) => p.amount))]));
    y = heading(doc, margin, y, 'Pool by payment method');
    y = plainTable(doc, margin, y + 2, ['Method', 'Visits', 'Takings'], Object.entries(by(d.pool, (p) => p.payment_method)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (p) => p.amount))]));
    y = heading(doc, margin, y, 'Supermarket by payment method');
    return plainTable(doc, margin, y + 2, ['Method', 'Receipts', 'Sales'], Object.entries(by(d.supermarket, (s) => s.payment_method)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (s) => s.total_amount))]));
  });

  // 10 Housekeeping & maintenance
  add('Housekeeping, maintenance and tasks', (y) => {
    const open = d.tickets.filter((t) => is(t.status, 'open') || is(t.status, 'in progress'));
    const inRange = d.tickets.filter((t) => t.created_at >= d.from);
    const doneT = d.tasks.filter((t) => is(t.status, 'completed'));
    y = kpiTiles(doc, margin, y, [['Open tickets', count(open.length), open.length ? 'bad' : 'good'], ['Raised in period', count(inRange.length)], ['Room status changes', count(d.housekeeping.length)], ['Tasks completed', pct(doneT.length, d.tasks.length)]]);
    y = heading(doc, margin, y, 'Maintenance tickets by status');
    y = plainTable(doc, margin, y + 2, ['Status', 'Tickets'], Object.entries(by(d.tickets, (t) => t.status)).map(([k, v]) => [k, count(v.length)]));
    y = heading(doc, margin, y, 'Open tickets by priority');
    y = plainTable(doc, margin, y + 2, ['Priority', 'Open tickets'], Object.entries(by(open, (t) => t.priority)).map(([k, v]) => [k, count(v.length)]));
    y = heading(doc, margin, y, 'Tasks by status');
    return plainTable(doc, margin, y + 2, ['Status', 'Tasks'], Object.entries(by(d.tasks, (t) => t.status)).map(([k, v]) => [k, count(v.length)]));
  });

  // 11 Inventory & procurement
  add('Inventory and procurement', (y) => {
    const value = sum(d.inventory, (i) => num(i.current_stock) * num(i.unit_cost));
    const low = d.inventory.filter((i) => num(i.current_stock) <= num(i.minimum_stock));
    y = kpiTiles(doc, margin, y, [['Stock value', GHS(value)], ['Items', count(d.inventory.length)], ['At or below minimum', count(low.length), low.length ? 'bad' : 'good'], ['Stock movements', count(d.inventoryTx.length)]]);
    y = heading(doc, margin, y, 'Stock value by category');
    y = plainTable(doc, margin, y + 2, ['Category', 'Items', 'Value'], Object.entries(by(d.inventory, (i) => i.category)).map(([k, v]) => [k, count(v.length), GHS(sum(v, (i) => num(i.current_stock) * num(i.unit_cost)))]));
    y = heading(doc, margin, y, 'Items needing reorder');
    y = plainTable(doc, margin, y + 2, ['Item', 'In stock', 'Minimum'], low.slice(0, 30).map((i) => [i.name, count(i.current_stock), count(i.minimum_stock)]));
    y = heading(doc, margin, y, 'Stock held by department');
    return plainTable(doc, margin, y + 2, ['Department', 'Lines', 'Units'], Object.entries(by(d.deptStock, (s) => s.department_name)).map(([k, v]) => [k, count(v.length), count(sum(v, (s) => s.current_stock))]));
  });

  // 12 HR & payroll
  add('Human resources and payroll', (y) => {
    const active = d.staff.filter((s) => is(s.status, 'active'));
    const last = d.payrollRuns[0];
    y = kpiTiles(doc, margin, y, [['Active staff', count(active.length)], ['Staff per room', roomsTotal ? (active.length / roomsTotal).toFixed(2) : '-'], ['Shifts scheduled', count(d.schedules.length)], ['Latest payroll (net)', last ? GHS(last.total_net) : '-']]);
    y = heading(doc, margin, y, 'Headcount by department');
    y = plainTable(doc, margin, y + 2, ['Department', 'Active', 'Total on record'], Object.entries(by(d.staff, (s) => s.department)).map(([k, v]) => [k, count(v.filter((s) => is(s.status, 'active')).length), count(v.length)]));
    y = heading(doc, margin, y, 'Payroll runs');
    y = plainTable(doc, margin, y + 2, ['Month', 'Status', 'Gross', 'PAYE', 'SSNIT (employee)', 'Net'], d.payrollRuns.map((r) => [String(r.month).slice(0, 7), r.status, GHS(r.total_gross), GHS(r.total_paye), GHS(r.total_ssnit_employee), GHS(r.total_net)]), { numeric: [2, 3, 4, 5] });
    y = heading(doc, margin, y, 'Leave in the period');
    return plainTable(doc, margin, y + 2, ['Leave type', 'Requests', 'Days'], Object.entries(by(d.leaves, (l) => l.leave_type)).map(([k, v]) => [k, count(v.length), count(sum(v, (l) => l.days_count))]));
  });

  // 13 Guest experience
  add('Guest experience', (y) => {
    const doneS = d.services.filter((s) => is(s.status, 'completed'));
    y = kpiTiles(doc, margin, y, [['Service requests', count(d.services.length)], ['Completed', pct(doneS.length, d.services.length)], ['New guests', count(d.guests.length)], ['Reservations', count(d.reservations.length)]]);
    y = heading(doc, margin, y, 'Service requests by status');
    y = plainTable(doc, margin, y + 2, ['Status', 'Requests'], Object.entries(by(d.services, (s) => s.status)).map(([k, v]) => [k, count(v.length)]));
    y = heading(doc, margin, y, 'Service requests by type');
    return plainTable(doc, margin, y + 2, ['Type', 'Requests'], Object.entries(by(d.services, (s) => s.service_type || s.type || s.category)).map(([k, v]) => [k, count(v.length)]));
  });

  // 14 Controls & risk
  add('Controls and risk', (y) => {
    const open = d.flags.filter((f) => f.status === 'open');
    y = kpiTiles(doc, margin, y, [['Open red flags', count(open.length), open.length ? 'bad' : 'good'], ['High severity', count(open.filter((f) => f.severity === 'high').length), open.some((f) => f.severity === 'high') ? 'bad' : 'good'], ['Resolved', count(d.flags.filter((f) => f.status === 'resolved').length)], ['Cash differences', GHS(L?.cash_over_short)]]);
    y = heading(doc, margin, y, 'Open red flags');
    y = plainTable(doc, margin, y + 2, ['Detected', 'Rule', 'Severity', 'Summary', 'Amount'], open.slice(0, 25).map((f) => [format(new Date(f.detected_at), 'd MMM'), String(f.rule).replace(/_/g, ' '), f.severity, f.summary, f.amount == null ? '' : GHS(f.amount)]), { numeric: [4] });
    y = heading(doc, margin, y, 'Red flags by rule');
    return plainTable(doc, margin, y + 2, ['Rule', 'Flags', 'Open'], Object.entries(by(d.flags, (f) => String(f.rule).replace(/_/g, ' '))).map(([k, v]) => [k, count(v.length), count(v.filter((f) => f.status === 'open').length)]));
  });

  // 15 Notes
  add('Notes and definitions', (y) => bullets(doc, margin, y, [
    'Figures are read live from the system when this report is generated. A page that shows nothing means nothing was recorded for the period, or the person generating the report cannot see that data.',
    'Revenue, taxes, receipts, occupancy, ADR and RevPAR come from the same ledger-backed report as the Accounting page. Prices are tax-inclusive; levies are shown separately.',
    'Profit and loss, balance sheet and trial balance are taken from the general ledger. The balance sheet is as at the last day of the period.',
    'Occupancy = room nights sold / room nights available. ADR = room revenue / room nights sold. RevPAR = room revenue / room nights available. Room nights are counted from guest check-outs.',
    'Amounts are in Ghana cedis (shown as GHS in this PDF). The accounting day closes at 12:00 AM Africa/Accra.']));

  sections.forEach(([title, fn], i) => {
    doc.addPage();
    const y = sectionHead(doc, margin, i + 1, title);
    fn(y);
  });
}
