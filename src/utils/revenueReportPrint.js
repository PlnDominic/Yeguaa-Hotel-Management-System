// Printable revenue report template (daily or any period). `r` is the JSON from revenue_report().
import { roomRowsHtml } from './roomReportPrint';

const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const m = (n) => `GH₵${(Number(n) || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const METHOD = { cash: 'Cash', mobile_money: 'Mobile money', card: 'Card', bank: 'Bank', room_charge: 'Room charge (to be settled)' };

export const revenueReportHtml = (r, preparedBy = '', sales = null) => {
  const rows = (items, a, b) => items.map((x) => `<tr><td>${esc(x[a])}</td><td class="r">${m(x[b])}</td></tr>`).join('');
  const period = r.from === r.to ? esc(r.from) : `${esc(r.from)} to ${esc(r.to)}`;
  const rooms = r.rooms || {};
  return `<!doctype html><html><head><meta charset="utf-8"><title>Revenue report ${period}</title>
<style>body{font:13px Arial,sans-serif;margin:24px;color:#111}h1{margin:0}h3{margin:18px 0 4px}table{width:100%;border-collapse:collapse}
th,td{border:1px solid #bbb;padding:5px 8px;text-align:left}.r{text-align:right}tfoot td,tfoot th{font-weight:bold;background:#f3f3f3}
.sig{display:flex;gap:24px;margin-top:48px}.sig div{flex:1;border-top:1px solid #111;padding-top:4px;font-size:12px}</style></head><body>
<h1>Yeguaa Hotel</h1><h2>Revenue report · ${period}</h2>
${sales ? `<h3>Sales for the period (what was sold, taxes included)</h3>
<table><tbody><tr><td>Rooms</td><td class="r">${m(sales.room.total)}</td></tr><tr><td>Food and drinks</td><td class="r">${m(sales.food.adjustments.net)}</td></tr><tr><td>Of which food and drinks not yet paid</td><td class="r">${m(sales.food.unpaid)}</td></tr></tbody></table>
<h3>Room report</h3>${roomRowsHtml(sales.room)}` : ''}
<h3>Revenue by department (money received, net of taxes and levies)</h3>
<table><tbody>${rows(r.departments || [], 'name', 'net')}</tbody><tfoot><tr><td>Net revenue</td><td class="r">${m(r.net_revenue)}</td></tr></tfoot></table>
<h3>Taxes and levies collected (payable to the authorities)</h3>
<table><tbody>${rows(r.taxes || [], 'name', 'amount')}</tbody><tfoot><tr><td>Total taxes and levies</td><td class="r">${m(r.tax_total)}</td></tr><tr><td>Gross revenue (what guests paid)</td><td class="r">${m(r.gross_revenue)}</td></tr></tfoot></table>
<h3>Receipts by method</h3>
<table><tbody>${Object.entries(r.receipts_by_method || {}).map(([k, v]) => `<tr><td>${esc(METHOD[k] || k)}</td><td class="r">${m(v)}</td></tr>`).join('')}</tbody></table>
<h3>Rooms</h3>
<table><tbody><tr><td>Room revenue (net)</td><td class="r">${m(rooms.rooms_net_revenue)}</td></tr>
<tr><td>Room nights sold / available</td><td class="r">${esc(rooms.room_nights_sold)} / ${esc(rooms.room_nights_available)}</td></tr>
<tr><td>Occupancy</td><td class="r">${rooms.occupancy_pct == null ? '-' : esc(rooms.occupancy_pct) + '%'}</td></tr>
<tr><td>Average daily rate</td><td class="r">${rooms.adr == null ? '-' : m(rooms.adr)}</td></tr>
<tr><td>Revenue per available room (RevPAR)</td><td class="r">${rooms.revpar == null ? '-' : m(rooms.revpar)}</td></tr></tbody></table>
<h3>Cash over / (short)</h3>
<table><tbody><tr><td>Booked from cash-ups</td><td class="r">${m(r.cash_over_short)}</td></tr><tr><td>Declared by waiters at End of Day (not booked)</td><td class="r">${m(r.bar_declared_over_short)}</td></tr></tbody></table>
<div class="sig"><div>Prepared by: ${esc(preparedBy)}</div><div>Checked by</div><div>Approved by (manager)</div></div>
<script>window.onload=function(){window.print()}</script></body></html>`;
};

export const printRevenueReport = (r, preparedBy, sales) => {
  const win = window.open('', '_blank', 'width=800,height=1000');
  if (!win) return false;
  win.document.write(revenueReportHtml(r, preparedBy, sales));
  win.document.close();
  return true;
};
