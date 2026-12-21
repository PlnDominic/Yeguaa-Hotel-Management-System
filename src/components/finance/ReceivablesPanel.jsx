import React, { useState } from 'react';
import supabase from '../../supabaseClient';
import { Field, Grid, Kpis, Notice, MANAGER_ROLES, money, names, today, useAction, useLoad } from './shared';
import { DateField } from '../ui/DateField';
import Select from '../ui/Select';

const STATUS = { pending_approval: 'Waiting for approval', open: 'Open', part_paid: 'Part paid', paid: 'Paid', rejected: 'Rejected', written_off: 'Written off' };
const DEPARTMENTS = [['restaurant', 'Restaurant'], ['bar', 'Bar'], ['pool', 'Pool'], ['services', 'Other services']];
const addDays = (d, n) => new Date(new Date(`${d}T00:00:00`).getTime() + n * 86400000).toLocaleDateString('en-CA');
const balanceOf = (r) => Number(r.amount) - Number(r.amount_paid);
const daysOverdue = (r) => Math.floor((new Date(`${today()}T00:00:00`) - new Date(`${r.due_date}T00:00:00`)) / 86400000);

/** Credit sales: sales not paid upfront. Recorded, approved by a different manager/admin, collected in parts, written off by an admin. */
const ReceivablesPanel = ({ s }) => {
  const { busy, message, run } = useAction();
  const [filter, setFilter] = useState('outstanding');
  const [form, setForm] = useState({ customer: '', phone: '', department: 'restaurant', amount: '', description: '', due: addDays(today(), 14), order: '' });
  const [pay, setPay] = useState(null);
  const [data, reload, error] = useLoad(async () => {
    const [rows, { data: u }, who] = await Promise.all([
      supabase.from('receivables').select('*').order('created_at', { ascending: false }).limit(300),
      supabase.auth.getUser(),
      names(),
    ]);
    if (rows.error) throw rows.error;
    let role = '';
    if (u?.user?.id) {
      const p = await supabase.from('user_profiles').select('role').eq('user_id', u.user.id).maybeSingle();
      role = String(p.data?.role || '').toLowerCase();
    }
    return { rows: rows.data || [], me: u?.user?.id, role, who };
  }, []);
  const rows = data?.rows || [];
  const isManager = MANAGER_ROLES.includes(data?.role);
  const isAdmin = ['admin', 'administrator'].includes(data?.role);

  const live = rows.filter((r) => ['open', 'part_paid'].includes(r.status));
  const owed = live.reduce((t, r) => t + balanceOf(r), 0);
  const overdue = live.filter((r) => daysOverdue(r) > 0);
  const bucket = (lo, hi) => overdue.filter((r) => daysOverdue(r) >= lo && daysOverdue(r) <= hi).reduce((t, r) => t + balanceOf(r), 0);
  const pending = rows.filter((r) => r.status === 'pending_approval');
  const shown = rows.filter((r) => filter === 'all' || (filter === 'outstanding' ? ['pending_approval', 'open', 'part_paid'].includes(r.status) : r.status === filter));

  const create = () => run(async () => {
    const res = await supabase.rpc('create_receivable', {
      p_customer: form.customer, p_phone: form.phone || null, p_department: form.department, p_amount: Number(form.amount),
      p_description: form.description, p_due_date: form.due, p_order_ref: form.order || null,
    });
    if (!res.error) { setForm({ ...form, customer: '', phone: '', amount: '', description: '', order: '' }); reload(); }
    return res;
  }, 'Recorded. A different manager or admin must approve it before it counts as a receivable.');
  const decide = (r, reject) => {
    let note = null;
    if (reject) { note = window.prompt('Reason for rejecting:'); if (!note) return; }
    run(async () => { const res = await supabase.rpc('decide_receivable', { p_id: r.id, p_reject: reject, p_note: note }); if (!res.error) reload(); return res; }, reject ? 'Rejected' : 'Approved and posted to the ledger');
  };
  const collect = () => run(async () => {
    const res = await supabase.rpc('record_receivable_payment', { p_id: pay.id, p_amount: Number(pay.amount), p_method: pay.method, p_reference: pay.reference || null });
    if (!res.error) { setPay(null); reload(); }
    return res;
  }, 'Payment recorded');
  const writeOff = (r) => {
    const note = window.prompt(`Write off ${money(balanceOf(r))} owed by ${r.customer_name}? Reason (at least 5 characters):`);
    if (!note) return;
    run(async () => { const res = await supabase.rpc('write_off_receivable', { p_id: r.id, p_note: note }); if (!res.error) reload(); return res; }, 'Written off to bad debts');
  };

  return (
    <div className="space-y-4">
      <Kpis items={[
        { label: 'Total owed', value: money(owed), note: `${live.length} open` },
        { label: 'Overdue', value: money(overdue.reduce((t, r) => t + balanceOf(r), 0)), tone: overdue.length ? 'bad' : undefined, note: `${overdue.length} account(s)` },
        { label: 'Waiting for approval', value: String(pending.length), note: money(pending.reduce((t, r) => t + Number(r.amount), 0)) },
      ]} />
      <Grid s={s} head={['Overdue by', '1–30 days', '31–60 days', '61–90 days', 'Over 90 days']}
        rows={[['Amount', money(bucket(1, 30)), money(bucket(31, 60)), money(bucket(61, 90)), money(bucket(91, 100000))]]} />
      <Notice message={message || (error ? { ok: false, text: error } : null)} />

      <div className={`rounded-xl border p-4 space-y-3 ${s.card}`}>
        <h3 className="font-semibold">Record a credit sale</h3>
        <div className="grid gap-3 md:grid-cols-4 items-end">
          <Field s={s} label="Customer / company"><input className={s.input} value={form.customer} onChange={(e) => setForm({ ...form, customer: e.target.value })} /></Field>
          <Field s={s} label="Phone"><input className={s.input} value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></Field>
          <Field s={s} label="Department"><Select className={s.input} value={form.department} onChange={(e) => setForm({ ...form, department: e.target.value })}>
            {DEPARTMENTS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</Select></Field>
          <Field s={s} label="Amount (GH₵, tax included)"><input type="number" min="0" step="0.01" className={s.input} value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></Field>
          <Field s={s} label="What was sold"><input className={s.input} value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></Field>
          <Field s={s} label="Due date"><DateField className={s.input} value={form.due} onChange={(e) => setForm({ ...form, due: e.target.value })} /></Field>
          <Field s={s} label="Order / bill no. (optional)"><input className={s.input} value={form.order} onChange={(e) => setForm({ ...form, order: e.target.value })} /></Field>
          <button type="button" className={s.primary} disabled={busy || !form.customer || !(Number(form.amount) > 0)} onClick={create}>Record</button>
        </div>
        <p className={`text-xs ${s.muted}`}>Nothing reaches the ledger until a different manager or admin approves it. Approval books the sale (revenue and levies) against Accounts receivable.</p>
      </div>

      <div className="flex flex-wrap items-end gap-3">
        <Field s={s} label="Show"><Select className={s.input} value={filter} onChange={(e) => setFilter(e.target.value)}>
          <option value="outstanding">Outstanding</option><option value="all">All</option>
          {Object.entries(STATUS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</Select></Field>
      </div>

      {pay && (
        <div className={`rounded-xl border p-4 space-y-3 ${s.card}`}>
          <h3 className="font-semibold">Receive payment · {pay.ref_no} · {pay.customer}</h3>
          <div className="grid gap-3 md:grid-cols-4 items-end">
            <Field s={s} label={`Amount (balance ${money(pay.balance)})`}><input type="number" min="0" step="0.01" className={s.input} value={pay.amount} onChange={(e) => setPay({ ...pay, amount: e.target.value })} /></Field>
            <Field s={s} label="Method"><Select className={s.input} value={pay.method} onChange={(e) => setPay({ ...pay, method: e.target.value })}>
              <option value="cash">Cash</option><option value="mobile_money">Mobile money</option><option value="bank">Bank transfer</option><option value="card">Card</option></Select></Field>
            <Field s={s} label={pay.method === 'cash' ? 'Reference (optional)' : 'Reference (required)'}><input className={s.input} value={pay.reference} onChange={(e) => setPay({ ...pay, reference: e.target.value })} /></Field>
            <span className="flex gap-3"><button type="button" className={s.primary} disabled={busy || !(Number(pay.amount) > 0)} onClick={collect}>Save payment</button>
              <button type="button" onClick={() => setPay(null)}>Cancel</button></span>
          </div>
        </div>
      )}

      <Grid s={s} head={['No.', 'Customer', 'Department', 'Sale date', 'Due', 'Amount', 'Paid', 'Balance', 'Status', 'Actions']}
        rows={shown.map((r) => {
          const od = ['open', 'part_paid'].includes(r.status) ? daysOverdue(r) : 0;
          const mine = r.requested_by === data?.me;
          return [r.ref_no, <span key="c">{r.customer_name}{r.customer_phone ? ` · ${r.customer_phone}` : ''}<br /><small>{r.description}</small></span>,
            r.department, r.sale_date, od > 0 ? `${r.due_date} (${od}d late)` : r.due_date, money(r.amount), money(r.amount_paid),
            ['open', 'part_paid', 'pending_approval'].includes(r.status) ? money(balanceOf(r)) : '', r.status === 'rejected' ? `Rejected: ${r.decision_note || ''}` : (STATUS[r.status] || r.status),
            <span key="a" className="flex flex-wrap gap-3">
              {r.status === 'pending_approval' && isManager && !mine && <button type="button" className="text-green-700" disabled={busy} onClick={() => decide(r, false)}>Approve</button>}
              {r.status === 'pending_approval' && isManager && !mine && <button type="button" className="text-red-600" disabled={busy} onClick={() => decide(r, true)}>Reject</button>}
              {r.status === 'pending_approval' && mine && <small>Needs another approver</small>}
              {['open', 'part_paid'].includes(r.status) && <button type="button" disabled={busy} onClick={() => setPay({ id: r.id, ref_no: r.ref_no, customer: r.customer_name, balance: balanceOf(r), amount: balanceOf(r).toFixed(2), method: 'cash', reference: '' })}>Receive payment</button>}
              {['open', 'part_paid'].includes(r.status) && isAdmin && !mine && <button type="button" className="text-red-600" disabled={busy} onClick={() => writeOff(r)}>Write off</button>}
            </span>];
        })} empty="No credit sales to show." />
    </div>
  );
};

export default ReceivablesPanel;
