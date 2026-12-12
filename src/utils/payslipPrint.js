// Printable payslip. `l` is a payroll_lines row, `month` the first day of the pay month (YYYY-MM-DD).
const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const m = (n) => `GH₵${(Number(n) || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const mask = (v) => (v ? `${'*'.repeat(Math.max(String(v).length - 4, 0))}${String(v).slice(-4)}` : '-');

export const payslipHtml = (l, month) => {
  const row = (label, amount, cls = '') => (Number(amount) ? `<tr class="${cls}"><td>${esc(label)}</td><td class="r">${m(amount)}</td></tr>` : '');
  const title = new Date(`${month}T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
  return `<!doctype html><html><head><meta charset="utf-8"><title>Payslip ${esc(l.name)} ${esc(title)}</title>
<style>body{font:13px Arial,sans-serif;margin:24px;color:#111;max-width:640px}h1{margin:0}table{width:100%;border-collapse:collapse;margin-top:10px}
td{border-bottom:1px solid #ddd;padding:5px 6px}.r{text-align:right}.tot td{font-weight:bold;border-top:2px solid #111}.meta td{border:none;padding:2px 8px 2px 0}h3{margin:16px 0 0}
.sig{display:flex;gap:24px;margin-top:40px}.sig div{flex:1;border-top:1px solid #111;padding-top:4px;font-size:12px}</style></head><body>
<h1>Yeguaa Hotel</h1><h2>Payslip · ${esc(title)}</h2>
<table class="meta"><tr><td><strong>Name</strong></td><td>${esc(l.name)}</td><td><strong>Position</strong></td><td>${esc(l.position || '-')}</td></tr>
<tr><td><strong>Department</strong></td><td>${esc(l.department || '-')}</td><td><strong>SSNIT no.</strong></td><td>${esc(l.ssnit_no || '-')}</td></tr>
<tr><td><strong>TIN</strong></td><td>${esc(l.tin_no || '-')}</td><td><strong>Ghana Card</strong></td><td>${esc(mask(l.ghana_card_no))}</td></tr>
<tr><td><strong>Days present</strong></td><td>${esc(l.days_present)} of ${esc(l.expected_days)} rostered</td><td><strong>Hours worked</strong></td><td>${esc(l.hours_worked)}</td></tr></table>
<h3>Earnings</h3><table>${row('Basic salary', l.basic)}${row('Allowances', l.allowances)}${row(`Overtime (${l.overtime_hours} h)`, l.overtime_pay)}${row('Other earnings', l.other_earnings)}
${Number(l.absence_deduction) ? `<tr><td>Less: absence (${esc(Number(l.absent_days) + Number(l.unpaid_leave_days))} day(s))</td><td class="r">-${m(l.absence_deduction)}</td></tr>` : ''}
${Number(l.late_deduction) ? `<tr><td>Less: late arrival (${esc(l.late_minutes)} min)</td><td class="r">-${m(l.late_deduction)}</td></tr>` : ''}
<tr class="tot"><td>Gross pay</td><td class="r">${m(l.gross)}</td></tr></table>
<h3>Deductions</h3><table>${row('SSNIT (employee 5.5%)', l.ssnit_employee)}${row('PAYE income tax', l.paye)}${row('Other deductions', l.other_deductions)}
<tr class="tot"><td>Net pay</td><td class="r">${m(l.net)}</td></tr></table>
${l.note ? `<p><strong>Note:</strong> ${esc(l.note)}</p>` : ''}
<p style="font-size:11px;color:#555">Employer SSNIT contribution this month: ${m(l.ssnit_employer)} (not deducted from your pay).</p>
<div class="sig"><div>Prepared by HR</div><div>Employee's signature</div></div>
<script>window.onload=function(){window.print()}</script></body></html>`;
};

export const printPayslip = (l, month) => {
  const win = window.open('', '_blank', 'width=720,height=900');
  if (!win) return false;
  win.document.write(payslipHtml(l, month));
  win.document.close();
  return true;
};
