import React, { useState } from 'react';
import supabase from '../../supabaseClient';
import { Field, Grid, Notice, monthStart, useAction, useLoad } from '../finance/shared';
import { DateField, MonthField } from '../ui/DateField';

import Select from '../ui/Select';
const monthEnd = (first) => { const d = new Date(`${first}T00:00:00`); return new Date(d.getFullYear(), d.getMonth() + 1, 0).toLocaleDateString('en-CA'); };

/** What the clock and the roster say for a month: this is what payroll uses. */
export const AttendanceView = ({ s }) => {
  const [month, setMonth] = useState(monthStart());
  const [rows, , error] = useLoad(async () => {
    const { data, error: e } = await supabase.rpc('attendance_summary', { p_from: month, p_to: monthEnd(month) });
    if (e) throw e;
    return data;
  }, [month]);
  return (
    <div className="space-y-3">
      <div className="flex flex-wrap items-end gap-3">
        <Field s={s} label="Month"><MonthField className={s.input} value={month.slice(0, 7)} onChange={(e) => e.target.value && setMonth(`${e.target.value}-01`)} /></Field>
      </div>
      <Notice message={error ? { ok: false, text: error } : null} />
      <Grid s={s} head={['Name', 'Department', 'Rostered days', 'Present', 'Absent', 'Late', 'Paid leave', 'Unpaid leave', 'Hours', 'Overtime clocked']}
        rows={(rows || []).map((r) => [r.name, r.department, r.has_roster ? r.expected_days : <span key="n" className="text-amber-600">No roster</span>, r.days_present,
          <span key="a" className={r.absent_days > 0 ? 'text-red-600' : ''}>{r.absent_days}</span>, r.late_days > 0 ? <span key="l" className="text-amber-600">{r.late_days} day(s), {r.late_minutes} min</span> : 0, r.paid_leave_days, r.unpaid_leave_days, r.hours_worked, r.overtime_clocked])}
        empty="No active staff." />
      <p className={`text-xs ${s.muted}`}>Late = clock-in after the shift start plus the grace period (set in Rates & rules). Absent = a rostered day with no clock-in and no approved leave. Without a roster nothing is deducted for absence. Overtime is paid only after HR enters it on the payroll.</p>
    </div>
  );
};

/** Leave requests: record, approve or refuse. Nobody decides their own. */
export const LeavePanel = ({ s, canEdit }) => {
  const { busy, message, run } = useAction();
  const [form, setForm] = useState({ staff_id: '', leave_type: 'annual', start_date: '', end_date: '', reason: '' });
  const [data, reload, error] = useLoad(async () => {
    const [st, lv] = await Promise.all([
      supabase.from('staff').select('id, first_name, last_name').order('first_name'),
      supabase.from('staff_leaves').select('*').order('start_date', { ascending: false }).limit(100),
    ]);
    if (st.error) throw st.error;
    if (lv.error) throw lv.error;
    return { staff: st.data || [], leaves: lv.data || [] };
  }, []);
  const name = (id) => { const p = data?.staff.find((x) => x.id === id); return p ? `${p.first_name} ${p.last_name}` : '—'; };

  const add = () => run(async () => {
    const days = Math.round((new Date(form.end_date) - new Date(form.start_date)) / 86400000) + 1;
    if (!form.staff_id || !form.start_date || !form.end_date || days < 1) return { error: { message: 'Choose the person and valid dates' } };
    const res = await supabase.from('staff_leaves').insert([{ ...form, days_count: days, reason: form.reason || null }]);
    if (!res.error) { setForm({ staff_id: '', leave_type: 'annual', start_date: '', end_date: '', reason: '' }); reload(); }
    return res;
  }, 'Leave recorded as pending');
  const decide = (l, approve) => {
    let reason = null;
    if (!approve) { reason = window.prompt('Reason for refusing:'); if (!reason) return; }
    run(async () => { const res = await supabase.rpc('leave_decide', { p_leave: l.id, p_approve: approve, p_reason: reason }); if (!res.error) reload(); return res; }, approve ? 'Approved' : 'Refused');
  };

  return (
    <div className="space-y-4">
      <Notice message={message || (error ? { ok: false, text: error } : null)} />
      {canEdit && (
        <div className={`rounded-xl border p-4 grid gap-3 md:grid-cols-6 items-end ${s.card}`}>
          <Field s={s} label="Staff"><Select className={s.input} value={form.staff_id} onChange={(e) => setForm({ ...form, staff_id: e.target.value })}>
            <option value="">Choose…</option>{(data?.staff || []).map((p) => <option key={p.id} value={p.id}>{p.first_name} {p.last_name}</option>)}</Select></Field>
          <Field s={s} label="Type"><Select className={s.input} value={form.leave_type} onChange={(e) => setForm({ ...form, leave_type: e.target.value })}>
            {['annual', 'sick', 'personal', 'maternity', 'paternity', 'unpaid'].map((t) => <option key={t} value={t}>{t}</option>)}</Select></Field>
          <Field s={s} label="From"><DateField className={s.input} value={form.start_date} onChange={(e) => setForm({ ...form, start_date: e.target.value })} /></Field>
          <Field s={s} label="To"><DateField className={s.input} value={form.end_date} onChange={(e) => setForm({ ...form, end_date: e.target.value })} /></Field>
          <Field s={s} label="Reason"><input className={s.input} value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} /></Field>
          <button type="button" className={s.primary} disabled={busy} onClick={add}>Record leave</button>
        </div>
      )}
      <Grid s={s} head={['Staff', 'Type', 'From', 'To', 'Days', 'Status', '']}
        rows={(data?.leaves || []).map((l) => [name(l.staff_id), l.leave_type, l.start_date, l.end_date, l.days_count,
          l.status === 'rejected' ? `refused: ${l.rejection_reason || ''}` : l.status,
          canEdit && l.status === 'pending' ? <span key="d" className="flex gap-3"><button type="button" className="text-green-700" onClick={() => decide(l, true)}>Approve</button>
            <button type="button" className="text-red-600" onClick={() => decide(l, false)}>Refuse</button></span> : ''])}
        empty="No leave recorded." />
    </div>
  );
};
