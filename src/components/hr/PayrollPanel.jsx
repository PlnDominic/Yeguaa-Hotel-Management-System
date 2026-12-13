import React, { useState } from 'react';
import supabase from '../../supabaseClient';
import { printPayslip, printPayeSchedule } from '../../utils/payslipPrint';
import { Field, Grid, Notice, money, monthStart, useAction, useLoad } from '../finance/shared';
import { MonthField } from '../ui/DateField';

import Select from '../ui/Select';
const STATUS = { draft: 'Draft', submitted: 'Waiting for approval', approved: 'Approved - to be paid', paid: 'Paid' };

const LineEditor = ({ s, line, onSave, busy }) => {
  const [f, setF] = useState({ ot: line.overtime_hours, earn: line.other_earnings, ded: line.other_deductions, note: line.note || '' });
  return (
    <tr className="border-t" style={{ borderColor: s.rule }}>
      <td className="px-3 py-2" colSpan={2}>
        <div className="grid gap-2 md:grid-cols-5 items-end">
          <Field s={s} label={`Overtime hours to pay (clocked ${line.overtime_clocked})`}><input type="number" min="0" step="0.25" className={s.input} value={f.ot} onChange={(e) => setF({ ...f, ot: e.target.value })} /></Field>
          <Field s={s} label="Bonus / other earnings"><input type="number" min="0" step="0.01" className={s.input} value={f.earn} onChange={(e) => setF({ ...f, earn: e.target.value })} /></Field>
          <Field s={s} label="Other deductions (loan, advance)"><input type="number" min="0" step="0.01" className={s.input} value={f.ded} onChange={(e) => setF({ ...f, ded: e.target.value })} /></Field>
          <Field s={s} label="Reason (required with any of these)"><input className={s.input} value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} /></Field>
          <button type="button" className={s.primary} disabled={busy} onClick={() => onSave(line.id, f)}>Apply</button>
        </div>
      </td>
    </tr>
  );
};

/** Monthly payroll: HR prepares and submits, another manager or accountant approves, finance pays. */
const PayrollPanel = ({ s, isHr, canApprove, canPay }) => {
  const { busy, message, run } = useAction();
  const [month, setMonth] = useState(monthStart());
  const [editing, setEditing] = useState(null);
  const [method, setMethod] = useState('bank');
  const [data, reload, error] = useLoad(async () => {
    const { data: runRow, error: e1 } = await supabase.from('payroll_runs').select('*').eq('month', month).maybeSingle();
    if (e1) throw e1;
    let lines = [];
    if (runRow) {
      const res = await supabase.from('payroll_lines').select('*').eq('run_id', runRow.id).order('name');
      if (res.error) throw res.error;
      lines = res.data;
      const ids = [...new Set(lines.map((l) => l.staff_id))];
      const { data: nos } = ids.length ? await supabase.from('staff').select('id, staff_no').in('id', ids) : { data: [] };
      const byId = Object.fromEntries((nos || []).map((x) => [x.id, x.staff_no]));
      lines = lines.map((l) => ({ ...l, staff_no: byId[l.staff_id] || null }));
    }
    const { data: all } = await supabase.from('payroll_runs').select('month, status, total_gross, total_net').order('month', { ascending: false }).limit(12);
    return { run: runRow, lines, history: all || [] };
  }, [month]);
  const r = data?.run;
  const after = (fn, ok) => run(async () => { const res = await fn(); if (!res.error) await reload(); return res; }, ok);

  const prepare = () => after(() => supabase.rpc('payroll_prepare', { p_month: month }), 'Payroll refreshed from attendance');
  const deleteDraft = () => {
    const reason = window.prompt(`Delete the draft payroll for ${month.slice(0, 7)}? Nothing has been posted to the accounts. A copy is kept.\n\nReason (for example: wrong month, duplicate):`);
    if (reason && reason.trim().length >= 3) after(() => supabase.rpc('payroll_delete_draft', { p_run: r.id, p_reason: reason.trim() }), 'Draft payroll deleted');
  };
  const submit = () => after(() => supabase.rpc('payroll_submit', { p_run: r.id }), 'Submitted for approval');
  const approve = () => after(() => supabase.rpc('payroll_decide', { p_run: r.id, p_approve: true, p_note: null }), 'Approved and posted to the ledger');
  const sendBack = () => { const note = window.prompt('Why is it being sent back?'); if (note) after(() => supabase.rpc('payroll_decide', { p_run: r.id, p_approve: false, p_note: note }), 'Sent back to HR'); };
  const pay = () => { if (window.confirm(`Mark ${money(r.total_net)} as paid by ${method.replace('_', ' ')}?`)) after(() => supabase.rpc('payroll_pay', { p_run: r.id, p_method: method }), 'Payment recorded'); };
  const waive = (l) => {
    let note = null;
    if (!l.late_waived) { note = window.prompt('Why is the lateness waived?'); if (!note) return; }
    after(() => supabase.rpc('payroll_waive_late', { p_line: l.id, p_waive: !l.late_waived, p_note: note }), l.late_waived ? 'Lateness charged again' : 'Lateness waived');
  };
  const adjust = (id, f) => after(() => supabase.rpc('payroll_adjust_line', { p_line: id, p_overtime_hours: Number(f.ot) || 0, p_other_earnings: Number(f.earn) || 0, p_other_deductions: Number(f.ded) || 0, p_note: f.note }), 'Line updated')
    .then(() => setEditing(null));

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-end gap-3">
        <Field s={s} label="Pay month"><MonthField className={s.input} value={month.slice(0, 7)} onChange={(e) => e.target.value && setMonth(`${e.target.value}-01`)} /></Field>
        {r && data.lines.length > 0 && <button type="button" className={s.ghost} onClick={() => printPayeSchedule(data.lines, r.month)}>PAYE schedule</button>}
        {isHr && (!r || r.status === 'draft') && <button type="button" className={s.primary} disabled={busy} onClick={prepare}>{r ? 'Refresh from attendance' : 'Prepare payroll'}</button>}
        {isHr && r?.status === 'draft' && <button type="button" className={s.ghost} disabled={busy} onClick={deleteDraft}>Delete draft</button>}
        {isHr && r?.status === 'draft' && data.lines.length > 0 && <button type="button" className={s.ghost} disabled={busy} onClick={submit}>Submit for approval</button>}
        {canApprove && r?.status === 'submitted' && <>
          <button type="button" className={s.primary} disabled={busy} onClick={approve}>Approve</button>
          <button type="button" className={s.ghost} disabled={busy} onClick={sendBack}>Send back</button></>}
        {canPay && r?.status === 'approved' && <>
          <Select className={`${s.input} max-w-[160px]`} value={method} onChange={(e) => setMethod(e.target.value)}>
            <option value="bank">Bank</option><option value="mobile_money">Mobile money</option><option value="cash">Cash</option></Select>
          <button type="button" className={s.primary} disabled={busy} onClick={pay}>Mark as paid</button></>}
      </div>
      <Notice message={message || (error ? { ok: false, text: error } : null)} />
      {r && (
        <>
          <p className="text-sm"><strong>{STATUS[r.status]}</strong>{r.decision_note && r.status === 'draft' ? ` · sent back: ${r.decision_note}` : ''}</p>
          <div className="grid gap-3 md:grid-cols-5">
            {[['Gross pay', r.total_gross], ['Net pay', r.total_net], ['PAYE to GRA', r.total_paye], ['SSNIT employee (5.5%)', r.total_ssnit_employee], ['SSNIT employer (13%)', r.total_ssnit_employer]].map(([label, v]) => (
              <div key={label} className={`rounded-xl border p-3 ${s.card}`}><div className={`text-xs uppercase ${s.muted}`}>{label}</div><div className="text-xl font-semibold mt-1">{money(v)}</div></div>
            ))}
          </div>
          <div className={`overflow-x-auto rounded-xl border ${s.card}`}>
            <table className="min-w-full text-sm">
              <thead><tr className={s.muted}>{['Name', 'Days', 'Basic', 'Allow.', 'Absence / late', 'Overtime', 'Other', 'Gross', 'SSNIT', 'PAYE', 'Net pay', ''].map((h) => <th key={h} className="px-3 py-2 text-left font-medium">{h}</th>)}</tr></thead>
              <tbody>
                {data.lines.length === 0 && <tr><td colSpan={12} className={`px-3 py-6 text-center ${s.muted}`}>No staff with a salary and an active status. Set salaries on the Staff page (HR record).</td></tr>}
                {data.lines.flatMap((l) => [
                  <tr key={l.id} className="border-t" style={{ borderColor: s.rule }}>
                    <td className="px-3 py-2">{l.name}{l.note ? <div className={`text-xs ${s.muted}`}>{l.note}</div> : null}</td>
                    <td className="px-3 py-2">{l.days_present}/{l.expected_days || '—'}</td>
                    <td className="px-3 py-2">{money(l.basic)}</td><td className="px-3 py-2">{money(l.allowances)}</td>
                    <td className="px-3 py-2">{Number(l.absence_deduction) + Number(l.late_deduction) > 0 ? `-${money(Number(l.absence_deduction) + Number(l.late_deduction))}` : '—'}
                      {l.late_minutes > 0 && <div className={`text-xs ${l.late_waived ? 'text-green-600' : 'text-amber-600'}`}>{l.late_minutes} min late{l.late_waived ? ' (waived)' : ''}</div>}</td>
                    <td className="px-3 py-2">{money(l.overtime_pay)}</td>
                    <td className="px-3 py-2">{money(l.other_earnings - l.other_deductions)}</td>
                    <td className="px-3 py-2">{money(l.gross)}</td><td className="px-3 py-2">{money(l.ssnit_employee)}</td><td className="px-3 py-2">{money(l.paye)}</td>
                    <td className="px-3 py-2 font-semibold">{money(l.net)}</td>
                    <td className="px-3 py-2 whitespace-nowrap">
                      {isHr && r.status === 'draft' && <button type="button" className="text-blue-600 mr-2" onClick={() => setEditing(editing === l.id ? null : l.id)}>Adjust</button>}
                      {isHr && r.status === 'draft' && l.late_minutes > 0 && <button type="button" className="text-blue-600 mr-2" onClick={() => waive(l)}>{l.late_waived ? 'Charge late' : 'Waive late'}</button>}
                      <button type="button" className="text-blue-600" onClick={() => printPayslip(l, r.month)}>Payslip</button>
                    </td>
                  </tr>,
                  editing === l.id ? <LineEditor key={`${l.id}-e`} s={s} line={l} busy={busy} onSave={adjust} /> : null,
                ])}
              </tbody>
            </table>
          </div>
          <p className={`text-xs ${s.muted}`}>Absence is deducted for rostered days with no clock-in and no approved leave. Lateness beyond the grace period is deducted at the hourly rate unless HR waives it with a reason. Overtime clocked is shown but only the hours HR enters are paid. Approval posts the salary cost, PAYE and SSNIT payable to the ledger; marking it paid posts the payment.</p>
        </>
      )}
      {!r && !error && <p className={`text-sm ${s.muted}`}>No payroll prepared for this month.</p>}
      <Grid s={s} head={['Month', 'Status', 'Gross total', 'Net total']}
        rows={(data?.history || []).map((h) => [h.month.slice(0, 7), STATUS[h.status], money(h.total_gross), money(h.total_net)])} empty="No payrolls yet." />
    </div>
  );
};

export default PayrollPanel;
