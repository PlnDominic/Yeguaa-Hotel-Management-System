import React, { useState } from 'react';
import supabase from '../../supabaseClient';
import { Field, Grid, Notice, money, monthStart, today, useAction, useLoad } from './shared';
import { DateField } from '../ui/DateField';

import Select from '../ui/Select';
/** The ADB (Agricultural Development Bank) account: ledger balance and movements, and cash banked or drawn with a second person's approval. */
const AdbPanel = ({ s }) => {
  const { busy, message, run } = useAction();
  const [from, setFrom] = useState(monthStart());
  const [to, setTo] = useState(today());
  const [form, setForm] = useState({ kind: 'deposit', amount: '', date: today(), reference: '', note: '' });
  const [data, reload, error] = useLoad(async () => {
    if (!from || !to || to < from) return null;
    const [st, tr] = await Promise.all([
      supabase.rpc('adb_statement', { p_from: from, p_to: to }),
      supabase.from('bank_transfers').select('*').order('requested_at', { ascending: false }).limit(30),
    ]);
    if (st.error) throw st.error;
    if (tr.error) throw tr.error;
    return { statement: st.data, transfers: tr.data || [] };
  }, [from, to]);
  const st = data?.statement;

  const request = () => run(async () => {
    const res = await supabase.rpc('bank_transfer_request', { p_kind: form.kind, p_amount: Number(form.amount), p_date: form.date, p_reference: form.reference, p_note: form.note });
    if (!res.error) { setForm({ ...form, amount: '', reference: '', note: '' }); reload(); }
    return res;
  }, 'Recorded. Another manager or accountant must approve it before it reaches the ledger.');
  const decide = (t, approve) => {
    let note = null;
    if (!approve) { note = window.prompt('Reason for rejecting:'); if (!note) return; }
    run(async () => { const res = await supabase.rpc('bank_transfer_decide', { p_id: t.id, p_approve: approve, p_note: note }); if (!res.error) reload(); return res; }, approve ? 'Approved and posted' : 'Rejected');
  };

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-end gap-3">
        <Field s={s} label="From"><DateField className={s.input} value={from} onChange={(e) => setFrom(e.target.value)} /></Field>
        <Field s={s} label="To"><DateField className={s.input} value={to} onChange={(e) => setTo(e.target.value)} /></Field>
      </div>
      <Notice message={message || (error ? { ok: false, text: error } : null)} />
      {st && (
        <>
          <div className="grid gap-3 md:grid-cols-4">
            {[['Opening balance', st.opening], ['Money in', st.money_in], ['Money out', st.money_out], ['Closing balance (ledger)', st.closing]].map(([label, v]) => (
              <div key={label} className={`rounded-xl border p-3 ${s.card}`}><div className={`text-xs uppercase ${s.muted}`}>{label}</div><div className="text-xl font-semibold mt-1">{money(v)}</div></div>
            ))}
          </div>
          {st.unmatched_statement_lines.count > 0 && (
            <p className="text-sm text-amber-600">{st.unmatched_statement_lines.count} imported ADB statement line(s) are not matched yet ({money(st.unmatched_statement_lines.amount)}). Match them under Reconciliation.</p>
          )}
          <Grid s={s} head={['Date', 'Description', 'Source', 'Money in', 'Money out', 'Balance']}
            rows={st.rows.map((r) => [r.date, r.memo, r.source, Number(r.in) ? money(r.in) : '', Number(r.out) ? money(r.out) : '', money(r.balance)])} empty="No movements in this period." />
        </>
      )}

      <div className={`rounded-xl border p-4 space-y-3 ${s.card}`}>
        <h3 className="font-semibold">Cash banked or drawn</h3>
        <div className="grid gap-3 md:grid-cols-6 items-end">
          <Field s={s} label="Type"><Select className={s.input} value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
            <option value="deposit">Cash banked into ADB</option><option value="withdrawal">Cash drawn from ADB</option></Select></Field>
          <Field s={s} label="Amount (GH₵)"><input type="number" min="0" step="0.01" className={s.input} value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></Field>
          <Field s={s} label="Date"><DateField max={today()} className={s.input} value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></Field>
          <Field s={s} label="Bank slip / cheque no."><input className={s.input} value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} /></Field>
          <Field s={s} label="Note"><input className={s.input} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></Field>
          <button type="button" className={s.primary} disabled={busy} onClick={request}>Record</button>
        </div>
        <Grid s={s} head={['No.', 'Date', 'Type', 'Amount', 'Slip / cheque', 'Status', '']}
          rows={(data?.transfers || []).map((t) => [t.transfer_no, t.transfer_date, t.kind === 'deposit' ? 'Banked' : 'Drawn', money(t.amount), t.reference,
            t.status === 'rejected' ? `rejected: ${t.decision_note || ''}` : t.status,
            t.status === 'pending' ? <span key="d" className="flex gap-3"><button type="button" className="text-green-700" disabled={busy} onClick={() => decide(t, true)}>Approve</button>
              <button type="button" className="text-red-600" disabled={busy} onClick={() => decide(t, false)}>Reject</button></span> : ''])}
          empty="No transfers recorded." />
        <p className={`text-xs ${s.muted}`}>The person who records a transfer cannot approve it. Approving posts it to the ledger (cash on hand and ADB).</p>
      </div>
    </div>
  );
};

export default AdbPanel;
