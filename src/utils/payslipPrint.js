import { HOTEL_NAME, HOTEL_LOCATION, HOTEL_LOGO } from '../lib/hotelBrand';

// Printable payslip and PAYE schedule, laid out like the hotel's existing paper forms.
// `l` is a payroll_lines row, `month` the first day of the pay month (YYYY-MM-DD).
const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const amt = (n) => (Number(n) ? Number(n).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 }) : '-');
const val = (v) => (v === null || v === undefined || v === '' ? '-' : esc(v));
const monthTitle = (month) => new Date(`${month}T00:00:00`).toLocaleDateString('en-US', { month: 'long', year: 'numeric' }).replace(' ', ', ');
const origin = () => (typeof window !== 'undefined' ? window.location.origin : '');
const earnedOf = (l) => Number(l.gross) - Number(l.allowances) - Number(l.overtime_pay) - Number(l.other_earnings);
const printScript = '<script>window.onload=function(){window.print()}</script>';

export const payslipHtml = (l, month) => {
  const title = monthTitle(month);
  const totalAllow = Number(l.allowances) + Number(l.other_earnings);
  const totalDed = Number(l.ssnit_employee) + Number(l.paye) + Number(l.other_deductions);
  return `<!doctype html><html><head><meta charset="utf-8"><title>Payslip ${esc(l.name)} ${esc(title)}</title>
<style>
@page{size:A4 portrait;margin:14mm 12mm}
*{box-sizing:border-box}
body{font:11px Arial,Helvetica,sans-serif;color:#000;margin:0;width:186mm}
.top{display:flex;justify-content:space-between;align-items:flex-end;height:30mm}
.top img{height:30mm;width:auto}
.title{text-align:center;font-weight:bold;border-bottom:1px solid #000;padding-bottom:1px}
.title span{border-bottom:1px solid #000}
.row{display:flex;align-items:baseline;margin:0}
.row b{font-weight:bold}
.g{display:grid;grid-template-columns:30mm 40mm 30mm 38mm 27mm 21mm;align-items:baseline}
.r1{margin-top:4mm;height:8mm}.r2{height:10mm}
.line{border-bottom:1px solid #000}
.u{text-decoration:underline}
.sal{display:grid;grid-template-columns:56mm 36mm 22mm 36mm 20mm 16mm;margin-top:6mm}
.sal b{white-space:nowrap}
.rt{text-align:right}
.tot{display:grid;grid-template-columns:30mm 32mm 22mm 32mm 26mm 20mm 24mm;margin-top:9mm}
.tot i{display:block;border-bottom:3px double #000;text-align:right;font-style:normal;margin-right:3mm}
.loans{margin-top:22mm}
.lh{display:grid;grid-template-columns:36mm 30mm 33mm 28mm 33mm;font-weight:bold;text-decoration:underline}
.dots{margin-left:36mm;font-size:10px}
</style></head><body>
<div class="top"><div>Location: ${esc(HOTEL_LOCATION)}</div><img src="${origin()}${HOTEL_LOGO}" alt="${esc(HOTEL_NAME)}"></div>
<div class="title"><span>Payslip for ${esc(title)}</span></div>
<div class="g r1"><b>Name:</b><span>${val(l.name)}</span><b>Bank:</b><span>${val(l.bank_name)}</span><b>SSNIT No.</b><span>${val(l.ssnit_no)}</span></div>
<div class="g r2"><b>Employee ID:</b><span>${val(l.staff_no)}</span><b>Bank A/C No.</b><span>${val(l.bank_account)}</span><b>Job Title:</b><span>${val(l.position)}</span></div>
<div class="g line" style="margin-top:2mm"><b class="u">Dept:</b><span>${val(l.department)}</span><b class="u">Branch:</b><span>${val(l.bank_branch)}</span></div>
<div class="g" style="margin-top:1mm"><span>Days Worked:</span><span>${val(Number(l.days_present) || '')}</span><span>SSNIT Employer:</span><span>${amt(l.ssnit_employer)}</span></div>
<div class="line" style="margin-top:6mm;padding-bottom:2px"><span class="u">Basic Pay:</span><span style="margin-left:36mm">${amt(l.basic)}</span></div>
<div style="margin-top:6mm"><b>Currency:</b><b style="margin-left:14mm">GHC</b></div>
<div class="sal" style="margin-top:8mm">
 <b>Earned Salary</b><b>Allowances Due</b><b>Amount</b><b>Deductions</b><b>Amount</b><b>Net Salary</b>
 <span class="rt" style="padding-right:12mm">${amt(earnedOf(l))}</span>
 <span>Overtime Allowance<br>Other Allowance<br><br><br><br><b>Total Allowance</b></span>
 <span class="rt" style="padding-right:5mm">${amt(l.overtime_pay)}<br>${amt(totalAllow)}<br><br><br><br><b>${amt(Number(l.overtime_pay) + totalAllow)}</b></span>
 <span>PAYE<br>Social Secuirty (5.5%)<br>Salary Advance<br>Rent Loan<br>P/F${Number(l.other_deductions) ? '<br>Other Deductions' : ''}</span>
 <span class="rt" style="padding-right:5mm">${amt(l.paye)}<br>${amt(l.ssnit_employee)}<br>-<br>-<br>-${Number(l.other_deductions) ? `<br>${amt(l.other_deductions)}` : ''}</span>
 <span></span>
</div>
<div class="tot">
 <span>Earned Salary</span><i>${amt(earnedOf(l))}</i><span>&nbsp;Taxable Pay</span><i>${amt(l.taxable)}</i><span>&nbsp;Total Deductions</span><i>${amt(totalDed)}</i><i style="margin-left:6mm">${amt(l.net)}</i>
</div>
${l.note ? `<p style="margin-top:6mm"><b>Note:</b> ${esc(l.note)}</p>` : ''}
<div class="loans"><div class="dots">...........Loans.............</div>
<div class="lh"><span>Loan Description</span><span>Loan Amount</span><span>Opening Balance</span><span>Repayment</span><span>Closing Balance</span></div>
<div style="margin-top:6mm">Rent Loan</div>
<div style="width:120mm;margin:8mm 0 0 62mm;border-top:1px solid #000;border-bottom:3px double #000;height:3mm"></div></div>
${printScript}</body></html>`;
};

// PAYE schedule for the whole payroll: one row per employee, grouped by department, like the hotel's monthly PAYE sheet.
export const payeScheduleHtml = (lines, month) => {
  const title = monthTitle(month).toUpperCase();
  const groups = new Map();
  [...lines].sort((a, b) => String(a.department || '').localeCompare(String(b.department || '')) || String(a.name).localeCompare(String(b.name)))
    .forEach((l) => { const k = (l.department || 'UNASSIGNED').toUpperCase(); if (!groups.has(k)) groups.set(k, []); groups.get(k).push(l); });
  const cols = 13;
  const blank = `<tr class="b">${'<td></td>'.repeat(cols)}</tr>`;
  let n = 0;
  const body = [...groups].map(([dept, rows]) => `<tr><td></td><td></td><td class="bold">${esc(dept)}</td>${'<td></td>'.repeat(cols - 3)}</tr>`
    + rows.map((l) => {
      n += 1;
      const earned = earnedOf(l);
      return `<tr><td class="c">${n}</td><td class="c">${esc(l.staff_no || '')}</td><td>${esc(l.name)}</td><td class="c u">${Number(l.days_present) ? esc(l.days_present) : '-'}</td>`
        + `<td class="r u">${amt(l.basic)}</td><td class="r">${Number(earned) ? amt(earned) : ''}</td><td class="r">${Number(l.overtime_pay) ? amt(l.overtime_pay) : ''}</td>`
        + `<td class="r">${Number(l.allowances) + Number(l.other_earnings) ? amt(Number(l.allowances) + Number(l.other_earnings)) : ''}</td><td class="r">${amt(l.gross)}</td>`
        + `<td class="r">${amt(l.ssnit_employee)}</td><td class="r"></td><td class="r">${amt(l.taxable)}</td><td class="r">${amt(l.paye)}</td></tr>`;
    }).join('') + blank).join('');
  const sum = (k) => lines.reduce((s, l) => s + (Number(l[k]) || 0), 0);
  const totals = `<tr class="bold"><td></td><td></td><td>TOTAL</td><td></td><td class="r">${amt(sum('basic'))}</td><td class="r">${amt(lines.reduce((s, l) => s + earnedOf(l), 0))}</td><td class="r">${amt(sum('overtime_pay'))}</td><td class="r">${amt(sum('allowances') + sum('other_earnings'))}</td><td class="r">${amt(sum('gross'))}</td><td class="r">${amt(sum('ssnit_employee'))}</td><td></td><td class="r">${amt(sum('taxable'))}</td><td class="r">${amt(sum('paye'))}</td></tr>`;
  return `<!doctype html><html><head><meta charset="utf-8"><title>PAYE ${esc(title)}</title>
<style>
@page{size:A4 landscape;margin:8mm}
body{font:9px "Century Gothic",Arial,Helvetica,sans-serif;color:#000;margin:0}
table{border-collapse:collapse;width:100%;table-layout:fixed}
td{border:1px solid #444;padding:1px 3px;height:12px;overflow:hidden;white-space:nowrap}
.bold{font-weight:bold}.c{text-align:center}.r{text-align:right}.u{text-decoration:underline}
th{border:1px solid #444;font-weight:bold;text-align:center;vertical-align:bottom;padding:1px 3px;font-size:9px}
th.l{text-align:left}
</style></head><body>
<table>
<colgroup><col style="width:3%"><col style="width:6%"><col style="width:20%"><col style="width:6%"><col style="width:7%"><col style="width:7%"><col style="width:7%"><col style="width:7%"><col style="width:8%"><col style="width:8%"><col style="width:8%"><col style="width:8%"><col style="width:5%"></colgroup>
<tr><td></td><td></td><td class="bold" colspan="2">${esc(HOTEL_NAME.toUpperCase())}</td>${'<td></td>'.repeat(9)}</tr>
<tr>${'<td></td>'.repeat(13)}</tr>
<tr><td></td><td></td><td class="bold" colspan="3">PAYE - ${esc(title)} PERMANENT STAFF</td>${'<td></td>'.repeat(8)}</tr>
<tr><th></th><th class="l" style="vertical-align:bottom">STAFF NO.</th><th class="l">DEPT / NAME</th><th>DAYS<br>WORKED</th><th>BASIC<br>SALARY</th><th>EARNED<br>SALARY</th><th>OVERTIME<br>ALLOWANCE</th><th>OTHER<br>ALLOWANCE</th><th>GROSS SALARY</th><th>EMPLOYEE<br>SSNIT 5.5%<br>SSF</th><th>EMPLOYEE<br>P/F 10%</th><th>TAXABLE<br>INCOME</th><th>PAYE</th></tr>
${blank}
${body}
${totals}
</table>${printScript}</body></html>`;
};

const open = (html, features) => {
  const win = window.open('', '_blank', features);
  if (!win) return false;
  win.document.write(html);
  win.document.close();
  return true;
};
export const printPayslip = (l, month) => open(payslipHtml(l, month), 'width=820,height=1000');
export const printPayeSchedule = (lines, month) => open(payeScheduleHtml(lines, month), 'width=1200,height=800');
