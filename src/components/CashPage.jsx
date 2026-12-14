import React, { useState } from 'react';
import DashboardLayout from './DashboardLayout';
import supabase from '../supabaseClient';
import { Field, Grid, Notice, Tabs, fmtTime, money, names, today, useAction, useFinanceStyles, useLoad } from './finance/shared';
import { DateField } from './ui/DateField';
import { useUser } from '../context/UserContext';

import Select from './ui/Select';
const DEPARTMENTS = ['rooms', 'restaurant', 'bar', 'pool', 'services'];

// Upload a receipt photo to the private bucket and return its path.
const uploadReceipt = async (file, userId) => {
  if (!file) throw new Error('Attach the receipt (photo or PDF) first');
  const path = `${userId || 'anon'}/${Date.now()}-${file.name.replace(/[^\w.-]/g, '_')}`;
  const { error } = await supabase.storage.from('receipts').upload(path, file);
  if (error) throw error;
  return path;
};

const CashPage = () => {
  const s = useFinanceStyles();
  const [tab, setTab] = useState('cashup');
  const { busy, message, setMessage, run } = useAction();
  const [who] = useLoad(names, []);
  const { currentUser } = useUser();
  const isAdmin = ['admin', 'administrator'].includes(currentUser?.role);

  // --- payments (administrators only): find and remove a payment that was recorded twice ---
  const [payments, reloadPayments] = useLoad(async () => (isAdmin ? (await supabase.from('payments').select('*').order('paid_at', { ascending: false }).limit(150)).data || [] : []), [isAdmin]);
  const likelyDuplicate = (p, list) => list.some((o) => o.id !== p.id && o.department === p.department && o.method === p.method && Number(o.amount) === Number(p.amount)
    && (o.payer || '') === (p.payer || '') && Math.abs(new Date(o.paid_at) - new Date(p.paid_at)) < 10 * 60 * 1000);
  const deletePayment = (p) => {
    const reason = window.prompt(`Delete this payment as a duplicate?\n${p.department} · ${p.method.replace('_', ' ')} · ${money(p.amount)}${p.payer ? ` · ${p.payer}` : ''}\n\nIts ledger entry is reversed and a permanent copy is kept. Reason:`, 'duplicate entry');
    if (!reason || reason.trim().length < 3) return;
    run(async () => { const res = await supabase.rpc('admin_delete_duplicate_payment', { p_id: p.id, p_reason: reason.trim() }); if (!res.error) await reloadPayments(); return res; }, 'Duplicate payment deleted');
  };

  const voidCashUp = (c) => {
    const reason = window.prompt('Void this cash-up? It stays on record as voided and its cash over/short entry is reversed.\n\nReason (for example: duplicate entry):');
    if (!reason || reason.trim().length < 3) return;
    run(async () => { const res = await supabase.rpc('void_cash_up', { p_id: c.id, p_reason: reason.trim() }); if (!res.error) { await reloadVoids(); await reloadCashUps(); } return res; }, 'Cash-up voided');
  };

  // --- cash-up ---
  const [cu, setCu] = useState({ department: 'restaurant', date: today(), shift: 'day', cash: '', momo: '', card: '', notes: '' });
  const [result, setResult] = useState(null);
  const [voids, reloadVoids] = useLoad(async () => Object.fromEntries(((await supabase.from('cash_up_voids').select('cash_up_id, reason')).data || []).map((v) => [v.cash_up_id, v.reason])), []);
  const [cashUps, reloadCashUps] = useLoad(async () => (await supabase.from('cash_ups').select('*').order('created_at', { ascending: false }).limit(50)).data || [], []);
  const submitCashUp = (e) => {
    e.preventDefault();
    if (!window.confirm('Submit this cash-up? It cannot be changed afterwards.')) return;
    run(() => supabase.rpc('submit_cash_up', { p_department: cu.department, p_business_date: cu.date, p_shift: cu.shift,
      p_counted_cash: Number(cu.cash) || 0, p_counted_momo: Number(cu.momo) || 0, p_counted_card: Number(cu.card) || 0, p_notes: cu.notes || null }), 'Cash-up submitted.')
      .then((r) => { if (r?.data) { setResult(r.data); setCu({ ...cu, cash: '', momo: '', card: '', notes: '' }); reloadCashUps(); } });
  };

  // --- petty cash ---
  const [floats, reloadFloats] = useLoad(async () => (await supabase.from('petty_cash_floats').select('*').eq('is_active', true)).data || [], []);
  const [accounts] = useLoad(async () => (await supabase.from('gl_accounts').select('id, code, name').eq('type', 'expense').eq('is_active', true).order('code')).data || [], []);
  const [vouchers, reloadVouchers] = useLoad(async () => (await supabase.from('petty_cash_vouchers').select('*').order('created_at', { ascending: false }).limit(100)).data || [], []);
  const [balances, reloadBalances] = useLoad(async () => {
    const out = {};
    for (const f of (floats || [])) { const { data } = await supabase.rpc('petty_cash_balance', { p_float: f.id }); out[f.id] = data; }
    return out;
  }, [floats]);
  const [pv, setPv] = useState({ float_id: '', account_id: '', amount: '', payee: '', description: '', file: null });
  const [count, setCount] = useState({ float_id: '', counted: '' });
  const [newFloat, setNewFloat] = useState({ department: '', custodian: '', float_size: '' });
  const [topup, setTopup] = useState({ float_id: '', amount: '', note: '' });
  const [staff] = useLoad(async () => (await supabase.from('user_profiles').select('user_id, full_name').order('full_name')).data || [], []);

  const submitVoucher = (e) => {
    e.preventDefault();
    run(async () => {
      const path = await uploadReceipt(pv.file, s.user?.id);
      return supabase.from('petty_cash_vouchers').insert({ float_id: pv.float_id, account_id: pv.account_id, amount: Number(pv.amount), payee: pv.payee, description: pv.description, receipt_path: path });
    }, 'Voucher recorded. It waits for a manager or admin to approve it before any cash is paid out.').then((r) => { if (r) { setPv({ ...pv, amount: '', payee: '', description: '', file: null }); reloadVouchers(); reloadBalances(); } });
  };
  const decide = (table, row, status, reload) => {
    const note = window.prompt(status === 'approved' ? 'Note (optional)' : 'Why is it rejected?', '');
    if (note === null) return;
    run(() => supabase.from(table).update({ status, decision_note: note || null }).eq('id', row.id), `Marked ${status}.`).then(() => { reload(); reloadBalances(); });
  };
  const doCount = (e) => {
    e.preventDefault();
    run(() => supabase.rpc('count_petty_cash', { p_float: count.float_id, p_counted: Number(count.counted), p_shift: 'day' }),
      (r) => `Counted ${money(r.data?.counted)} against ${money(r.data?.expected)} expected (difference ${money(r.data?.difference)}).`).then(() => { setCount({ ...count, counted: '' }); reloadBalances(); });
  };

  // --- expenses ---
  const [expenses, reloadExpenses] = useLoad(async () => (await supabase.from('expenses').select('*').order('created_at', { ascending: false }).limit(100)).data || [], []);
  const [ex, setEx] = useState({ account_id: '', amount: '', payee: '', description: '', paid_from: 'cash', payment_ref: '', file: null });
  const submitExpense = (e) => {
    e.preventDefault();
    run(async () => {
      const path = await uploadReceipt(ex.file, s.user?.id);
      return supabase.from('expenses').insert({ account_id: ex.account_id, amount: Number(ex.amount), payee: ex.payee, description: ex.description, paid_from: ex.paid_from, payment_ref: ex.payment_ref || null, receipt_path: path });
    }, 'Expense submitted for approval.').then((r) => { if (r) { setEx({ ...ex, amount: '', payee: '', description: '', payment_ref: '', file: null }); reloadExpenses(); } });
  };

  const accountName = (id) => (accounts || []).find((a) => a.id === id)?.name || '';

  return (
    <DashboardLayout activeLink="Cash & Expenses" title="Cash & Expenses">
      <div className="space-y-4 p-4 md:p-6">
        <Tabs s={s} value={tab} onChange={(t) => { setTab(t); setMessage(null); }} tabs={[['cashup', 'Daily cash-up'], ['petty', 'Petty cash'], ['expenses', 'Expenses'], ...(isAdmin ? [['payments', 'Payments']] : [])]} />
        <Notice message={message} />

        {tab === 'cashup' && (
          <>
            <form onSubmit={submitCashUp} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
              <p className={`text-sm ${s.muted}`}>Count what is in your till and enter it. You will not see what the system expects until you submit, and a submitted cash-up cannot be changed.</p>
              <div className="grid gap-3 md:grid-cols-4">
                <Field s={s} label="Department"><Select className={s.input} value={cu.department} onChange={(e) => setCu({ ...cu, department: e.target.value })}>{DEPARTMENTS.map((d) => <option key={d}>{d}</option>)}</Select></Field>
                <Field s={s} label="Business date"><DateField className={s.input} value={cu.date} onChange={(e) => setCu({ ...cu, date: e.target.value })} /></Field>
                <Field s={s} label="Shift"><Select className={s.input} value={cu.shift} onChange={(e) => setCu({ ...cu, shift: e.target.value })}>{['day', 'evening', 'night'].map((d) => <option key={d}>{d}</option>)}</Select></Field>
              </div>
              <div className="grid gap-3 md:grid-cols-3">
                <Field s={s} label="Cash counted (GH₵)"><input type="number" min="0" step="0.01" className={s.input} value={cu.cash} onChange={(e) => setCu({ ...cu, cash: e.target.value })} required /></Field>
                <Field s={s} label="Mobile money received (GH₵)"><input type="number" min="0" step="0.01" className={s.input} value={cu.momo} onChange={(e) => setCu({ ...cu, momo: e.target.value })} /></Field>
                <Field s={s} label="Card slips total (GH₵)"><input type="number" min="0" step="0.01" className={s.input} value={cu.card} onChange={(e) => setCu({ ...cu, card: e.target.value })} /></Field>
              </div>
              <Field s={s} label="Notes"><input className={s.input} value={cu.notes} onChange={(e) => setCu({ ...cu, notes: e.target.value })} /></Field>
              <button type="submit" className={s.primary} disabled={busy}>Submit cash-up</button>
            </form>
            {result?.queued && (
              <div className={`rounded-xl border p-4 ${s.card}`}>
                <strong>Saved on this device</strong>
                <p className="mt-1 text-sm">The cash-up is sent when the connection returns. The expected totals and any difference are worked out then.</p>
              </div>
            )}
            {result && !result.queued && (
              <div className={`rounded-xl border p-4 ${s.card}`}>
                <strong>Result</strong>
                <p className="mt-1 text-sm">Expected cash {money(result.expected_cash)} · expected mobile money {money(result.expected_momo)} · expected card {money(result.expected_card)}</p>
                <p className={`mt-1 text-sm font-semibold ${Number(result.variance) === 0 ? 'text-emerald-600' : 'text-red-600'}`}>
                  {Number(result.variance) === 0 ? 'Balanced.' : `Difference ${money(result.variance)} (${Number(result.variance) < 0 ? 'short' : 'over'}). Management has been told.`}
                </p>
              </div>
            )}
            <Grid s={s} head={['Date', 'Dept', 'Shift', 'Cashier', 'Expected cash', 'Counted cash', 'Variance', '']}
              rows={(cashUps || []).map((c) => [c.business_date, c.department, c.shift, who?.[c.cashier] || '', money(c.expected_cash), money(c.counted_cash), money(c.variance),
                voids?.[c.id] !== undefined
                  ? <span key="v" className="text-xs text-red-600" title={voids[c.id]}>Voided · {voids[c.id]}</span>
                  : isAdmin && <button key="b" type="button" className="text-blue-600 text-sm" disabled={busy} onClick={() => voidCashUp(c)}>Void</button>])} />
          </>
        )}

        {tab === 'petty' && (
          <>
            <div className="grid gap-3 md:grid-cols-3">
              {(floats || []).map((f) => (
                <div key={f.id} className={`rounded-xl border p-4 ${s.card}`}>
                  <div className={`text-xs uppercase ${s.muted}`}>{f.department} · custodian {who?.[f.custodian] || ''}</div>
                  <div className="mt-1 text-2xl font-semibold">{money(balances?.[f.id])}</div>
                  <div className={`text-xs ${s.muted}`}>Float size {money(f.float_size)}</div>
                </div>
              ))}
              {floats && floats.length === 0 && <p className={`text-sm ${s.muted}`}>No petty cash float has been set up yet.</p>}
            </div>

            <form onSubmit={submitVoucher} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
              <strong>New petty cash voucher</strong>
              <div className="grid gap-3 md:grid-cols-3">
                <Field s={s} label="Float"><Select className={s.input} value={pv.float_id} onChange={(e) => setPv({ ...pv, float_id: e.target.value })} required><option value="">Choose…</option>{(floats || []).map((f) => <option key={f.id} value={f.id}>{f.department}</option>)}</Select></Field>
                <Field s={s} label="Expense category"><Select className={s.input} value={pv.account_id} onChange={(e) => setPv({ ...pv, account_id: e.target.value })} required><option value="">Choose…</option>{(accounts || []).map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</Select></Field>
                <Field s={s} label="Amount (GH₵)"><input type="number" min="0.01" step="0.01" className={s.input} value={pv.amount} onChange={(e) => setPv({ ...pv, amount: e.target.value })} required /></Field>
                <Field s={s} label="Paid to"><input className={s.input} value={pv.payee} onChange={(e) => setPv({ ...pv, payee: e.target.value })} required /></Field>
                <Field s={s} label="What for"><input className={s.input} value={pv.description} onChange={(e) => setPv({ ...pv, description: e.target.value })} required /></Field>
                <Field s={s} label="Receipt (photo or PDF)"><input type="file" accept="image/*,application/pdf" className={s.input} onChange={(e) => setPv({ ...pv, file: e.target.files?.[0] || null })} required /></Field>
              </div>
              <button type="submit" className={s.primary} disabled={busy}>Record voucher</button>
            </form>

            <Grid s={s} head={['Voucher', 'Date', 'Float', 'Category', 'Payee', 'Amount', 'Status', '']}
              rows={(vouchers || []).map((v) => [v.voucher_no, fmtTime(v.created_at), (floats || []).find((f) => f.id === v.float_id)?.department || '', accountName(v.account_id), v.payee, money(v.amount), v.status,
                v.status === 'pending' && s.isManager ? <span key={v.id} className="flex gap-2"><button type="button" className={s.ghost} onClick={() => decide('petty_cash_vouchers', v, 'approved', reloadVouchers)}>Approve</button><button type="button" className={s.ghost} onClick={() => decide('petty_cash_vouchers', v, 'rejected', reloadVouchers)}>Reject</button></span> : ''])} />

            <form onSubmit={doCount} className={`flex flex-wrap items-end gap-3 rounded-xl border p-4 ${s.card}`}>
              <Field s={s} label="Count the float"><Select className={s.input} value={count.float_id} onChange={(e) => setCount({ ...count, float_id: e.target.value })} required><option value="">Choose…</option>{(floats || []).map((f) => <option key={f.id} value={f.id}>{f.department}</option>)}</Select></Field>
              <Field s={s} label="Cash in the box (GH₵)"><input type="number" min="0" step="0.01" className={s.input} value={count.counted} onChange={(e) => setCount({ ...count, counted: e.target.value })} required /></Field>
              <button type="submit" className={s.primary} disabled={busy}>Record count</button>
            </form>

            {s.isManager && (
              <div className="grid gap-4 md:grid-cols-2">
                <form onSubmit={(e) => { e.preventDefault(); run(() => supabase.from('petty_cash_floats').insert({ department: newFloat.department, custodian: newFloat.custodian, float_size: Number(newFloat.float_size) }), 'Float created.').then(() => { setNewFloat({ department: '', custodian: '', float_size: '' }); reloadFloats(); }); }} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
                  <strong>Set up a float</strong>
                  <Field s={s} label="Department"><input className={s.input} value={newFloat.department} onChange={(e) => setNewFloat({ ...newFloat, department: e.target.value })} required /></Field>
                  <Field s={s} label="Custodian"><Select className={s.input} value={newFloat.custodian} onChange={(e) => setNewFloat({ ...newFloat, custodian: e.target.value })} required><option value="">Choose…</option>{(staff || []).map((p) => <option key={p.user_id} value={p.user_id}>{p.full_name}</option>)}</Select></Field>
                  <Field s={s} label="Float size (GH₵)"><input type="number" min="0" step="0.01" className={s.input} value={newFloat.float_size} onChange={(e) => setNewFloat({ ...newFloat, float_size: e.target.value })} required /></Field>
                  <button type="submit" className={s.primary} disabled={busy}>Create float</button>
                </form>
                <form onSubmit={(e) => { e.preventDefault(); run(() => supabase.from('petty_cash_topups').insert({ float_id: topup.float_id, amount: Number(topup.amount), note: topup.note || null }), 'Float topped up from the main cash.').then(() => { setTopup({ float_id: '', amount: '', note: '' }); reloadBalances(); }); }} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
                  <strong>Top up a float</strong>
                  <Field s={s} label="Float"><Select className={s.input} value={topup.float_id} onChange={(e) => setTopup({ ...topup, float_id: e.target.value })} required><option value="">Choose…</option>{(floats || []).map((f) => <option key={f.id} value={f.id}>{f.department}</option>)}</Select></Field>
                  <Field s={s} label="Amount (GH₵)"><input type="number" min="0.01" step="0.01" className={s.input} value={topup.amount} onChange={(e) => setTopup({ ...topup, amount: e.target.value })} required /></Field>
                  <Field s={s} label="Note"><input className={s.input} value={topup.note} onChange={(e) => setTopup({ ...topup, note: e.target.value })} /></Field>
                  <button type="submit" className={s.primary} disabled={busy}>Top up</button>
                </form>
              </div>
            )}
          </>
        )}

        {tab === 'payments' && isAdmin && (
          <>
            <p className={`text-sm ${s.muted}`}>The 150 most recent payments. Payments are locked, so a payment recorded twice can only be removed here. Possible duplicates (same department, method, amount and payer within 10 minutes) are marked.</p>
            <Grid s={s} head={['When', 'Dept', 'Method', 'Amount', 'Payer', 'Reference', 'Received by', '']}
              rows={(payments || []).map((p) => [fmtTime(p.paid_at), p.department, p.method.replace('_', ' '), money(p.amount), p.payer || '', p.reference || '', who?.[p.received_by] || '',
                <span key={p.id} className="whitespace-nowrap">{likelyDuplicate(p, payments) && <span className="mr-2 text-xs text-amber-600">Possible duplicate</span>}
                  <button type="button" className="text-red-600 text-sm" disabled={busy} onClick={() => deletePayment(p)}>Delete duplicate</button></span>])} />
          </>
        )}

        {tab === 'expenses' && (
          <>
            <form onSubmit={submitExpense} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
              <strong>New expense</strong>
              <div className="grid gap-3 md:grid-cols-3">
                <Field s={s} label="Category"><Select className={s.input} value={ex.account_id} onChange={(e) => setEx({ ...ex, account_id: e.target.value })} required><option value="">Choose…</option>{(accounts || []).map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</Select></Field>
                <Field s={s} label="Amount (GH₵)"><input type="number" min="0.01" step="0.01" className={s.input} value={ex.amount} onChange={(e) => setEx({ ...ex, amount: e.target.value })} required /></Field>
                <Field s={s} label="Paid from"><Select className={s.input} value={ex.paid_from} onChange={(e) => setEx({ ...ex, paid_from: e.target.value })}><option value="cash">Cash</option><option value="mobile_money">Mobile money</option><option value="bank">Bank</option></Select></Field>
                <Field s={s} label="Paid to"><input className={s.input} value={ex.payee} onChange={(e) => setEx({ ...ex, payee: e.target.value })} required /></Field>
                <Field s={s} label="What for"><input className={s.input} value={ex.description} onChange={(e) => setEx({ ...ex, description: e.target.value })} required /></Field>
                <Field s={s} label="Payment reference (momo / bank)"><input className={s.input} value={ex.payment_ref} onChange={(e) => setEx({ ...ex, payment_ref: e.target.value })} /></Field>
              </div>
              <Field s={s} label="Receipt (photo or PDF)"><input type="file" accept="image/*,application/pdf" className={s.input} onChange={(e) => setEx({ ...ex, file: e.target.files?.[0] || null })} required /></Field>
              <button type="submit" className={s.primary} disabled={busy}>Submit expense</button>
            </form>
            <Grid s={s} head={['No.', 'Date', 'Category', 'Payee', 'Amount', 'Paid from', 'By', 'Status', '']}
              rows={(expenses || []).map((x) => [x.expense_no, x.expense_date, accountName(x.account_id), x.payee, money(x.amount), x.paid_from, who?.[x.requested_by] || '', x.status,
                x.status === 'pending' && s.isManager ? <span key={x.id} className="flex gap-2"><button type="button" className={s.ghost} onClick={() => decide('expenses', x, 'approved', reloadExpenses)}>Approve</button><button type="button" className={s.ghost} onClick={() => decide('expenses', x, 'rejected', reloadExpenses)}>Reject</button></span> : ''])} />
          </>
        )}
      </div>
    </DashboardLayout>
  );
};

export default CashPage;
