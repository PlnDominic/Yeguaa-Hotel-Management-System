import { HOTEL_NAME } from '../lib/hotelBrand';
import { esc, money, printHtml, PRINT_CSS } from './printDocument';

const METHOD = { cash: 'Cash', mobile_money: 'Mobile money', momo: 'Mobile money', card: 'Card', bank: 'Bank', room_charge: 'Room charge (to be settled)' };
const DEPT = { rooms: 'Rooms', restaurant: 'Restaurant', bar: 'Bar', pool: 'Pool', services: 'Services', deposit: 'Deposits', supermarket: 'Supermarket' };

// Everything a manager wants to see about one business day. Every part is optional: a part the user may not read is left out, not faked.
export const fetchDailyReport = async (supabase, date) => {
  const nextDay = new Date(`${date}T00:00:00Z`); nextDay.setUTCDate(nextDay.getUTCDate() + 1);
  const next = nextDay.toISOString().slice(0, 10);
  const ok = (r) => (r && !r.error ? r.data : null);
  const [rev, pay, arr, dep, inh, fd, bar, exp, rooms] = await Promise.all([
    supabase.rpc('revenue_report', { p_from: date, p_to: date }),
    supabase.from('payments').select('department, method, amount').eq('business_date', date),
    supabase.from('reservations').select('id', { count: 'exact', head: true }).gte('check_in_date', date).lt('check_in_date', next).neq('status', 'Cancelled'),
    supabase.from('reservations').select('id', { count: 'exact', head: true }).gte('check_out_date', date).lt('check_out_date', next).neq('status', 'Cancelled'),
    supabase.from('reservations').select('id', { count: 'exact', head: true }).eq('status', 'Checked In'),
    supabase.from('frontdesk_closes').select('*').eq('business_date', date).order('user_name'),
    supabase.from('waiter_day_closes').select('*').eq('business_date', date).order('server_name'),
    supabase.from('expenses').select('expense_no, payee, description, amount, paid_from, status').eq('expense_date', date).order('expense_no'),
    supabase.from('rooms').select('id', { count: 'exact', head: true }),
  ]);
  const payments = ok(pay) || [];
  const byDept = {}; const byMethod = {};
  for (const p of payments) {
    byDept[p.department] = (byDept[p.department] || 0) + Number(p.amount || 0);
    byMethod[p.method] = (byMethod[p.method] || 0) + Number(p.amount || 0);
  }
  return {
    date,
    revenue: ok(rev),
    payments: { count: payments.length, byDept, byMethod, total: payments.reduce((s, p) => s + Number(p.amount || 0), 0) },
    arrivals: arr?.error ? null : arr.count, departures: dep?.error ? null : dep.count,
    inHouse: inh?.error ? null : inh.count, totalRooms: rooms?.error ? null : rooms.count,
    frontdeskCloses: ok(fd) || [], barCloses: ok(bar) || [], expenses: ok(exp) || [],
  };
};

export const dailyReportHtml = (d, preparedBy = '') => {
  const rev = d.revenue;
  const kv = (rows) => rows.map(([k, v]) => `<tr><td>${esc(k)}</td><td class="r">${v}</td></tr>`).join('');
  const dash = (v) => (v == null ? '—' : esc(v));
  const occ = d.totalRooms ? `${Math.round(((d.inHouse || 0) / d.totalRooms) * 100)}%` : '—';
  const deptRows = rev?.departments?.length
    ? kv(rev.departments.map((x) => [x.name, money(x.net)]))
    : kv(Object.entries(d.payments.byDept).map(([k, v]) => [DEPT[k] || k, money(v)]));
  const expTotal = d.expenses.filter((e) => e.status !== 'rejected').reduce((s, e) => s + Number(e.amount || 0), 0);
  return `<!doctype html><html><head><meta charset="utf-8"><title>Daily report ${esc(d.date)}</title><style>${PRINT_CSS}</style></head><body>
<h1>${esc(HOTEL_NAME)}</h1><h2>Daily report · ${esc(d.date)}</h2><p class="sub">Printed ${esc(new Date().toLocaleString())}</p>
<div class="kpis"><div class="kpi">Collected<b>${money(d.payments.total)}</b></div><div class="kpi">Arrivals<b>${dash(d.arrivals)}</b></div><div class="kpi">Departures<b>${dash(d.departures)}</b></div><div class="kpi">In house<b>${dash(d.inHouse)}</b></div><div class="kpi">Occupancy<b>${occ}</b></div></div>
<h3>${rev?.departments?.length ? 'Revenue by department (net of taxes and levies)' : 'Collections by department'}</h3>
<table><tbody>${deptRows || '<tr><td>No takings</td><td class="r">—</td></tr>'}</tbody>${rev ? `<tfoot><tr><td>Net revenue</td><td class="r">${money(rev.net_revenue)}</td></tr><tr><td>Taxes and levies</td><td class="r">${money(rev.tax_total)}</td></tr><tr><td>Gross (what guests paid)</td><td class="r">${money(rev.gross_revenue)}</td></tr></tfoot>` : ''}</table>
<h3>Receipts by method</h3><table><tbody>${kv(Object.entries(d.payments.byMethod).map(([k, v]) => [METHOD[k] || k, money(v)])) || '<tr><td>None</td><td class="r">—</td></tr>'}</tbody></table>
<h3>Front desk closes</h3>${d.frontdeskCloses.length ? `<table><thead><tr><th>Receptionist</th><th class="r">Collected</th><th class="r">Cash</th><th class="r">Counted</th><th class="r">Over / short</th><th>How</th></tr></thead><tbody>${d.frontdeskCloses.map((r) => `<tr><td>${esc(r.user_name || '—')}</td><td class="r">${money(r.gross_total)}</td><td class="r">${money(r.by_method?.cash)}</td><td class="r">${r.cash_counted == null ? '—' : money(r.cash_counted)}</td><td class="r">${r.over_short == null ? '—' : money(r.over_short)}</td><td>${r.close_type === 'auto' ? 'Midnight' : 'Manual'}</td></tr>`).join('')}</tbody></table>` : '<p class="note">No front desk closes for this day.</p>'}
<h3>Bar and restaurant closes</h3>${d.barCloses.length ? `<table><thead><tr><th>Waiter</th><th class="r">Sales</th><th class="r">Bar</th><th class="r">Kitchen</th><th class="r">Counted</th><th class="r">Over / short</th><th class="r">Carried over</th></tr></thead><tbody>${d.barCloses.map((r) => `<tr><td>${esc(r.server_name || '—')}</td><td class="r">${money(r.gross_total)}</td><td class="r">${money(r.bar_total)}</td><td class="r">${money(r.kitchen_total)}</td><td class="r">${r.cash_counted == null ? '—' : money(r.cash_counted)}</td><td class="r">${r.over_short == null ? '—' : money(r.over_short)}</td><td class="r">${r.open_orders ? `${esc(r.open_orders)} · ${money(r.open_amount)}` : '—'}</td></tr>`).join('')}</tbody></table>` : '<p class="note">No bar or restaurant closes for this day.</p>'}
<h3>Expenses</h3>${d.expenses.length ? `<table><thead><tr><th>No.</th><th>Payee</th><th>For</th><th>Paid from</th><th>Status</th><th class="r">Amount</th></tr></thead><tbody>${d.expenses.map((e) => `<tr><td>${esc(e.expense_no)}</td><td>${esc(e.payee)}</td><td>${esc(e.description)}</td><td>${esc(METHOD[e.paid_from] || e.paid_from)}</td><td>${esc(e.status)}</td><td class="r">${money(e.amount)}</td></tr>`).join('')}</tbody><tfoot><tr><td colspan="5">Total (pending and approved)</td><td class="r">${money(expTotal)}</td></tr></tfoot></table>` : '<p class="note">No expenses recorded for this day.</p>'}
<div class="sig"><div>Prepared by: ${esc(preparedBy)}</div><div>Checked by</div><div>Approved by (manager)</div></div></body></html>`;
};

export const printDailyReport = (d, preparedBy) => printHtml(dailyReportHtml(d, preparedBy));
