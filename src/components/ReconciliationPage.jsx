import React, { useRef, useState } from 'react';
import DashboardLayout from './DashboardLayout';
import supabase from '../supabaseClient';
import { Field, Grid, Notice, daysAgo, money, today, useAction, useFinanceStyles, useLoad } from './finance/shared';
import { DateField } from './ui/DateField';

import Select from './ui/Select';
// Minimal CSV reader: handles quoted fields; first row is the header.
export const parseCsv = (text) => {
  const rows = []; let row = []; let cell = ''; let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { cell += '"'; i++; } else if (c === '"') quoted = false; else cell += c;
    } else if (c === '"') quoted = true;
    else if (c === ',') { row.push(cell); cell = ''; }
    else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; row.push(cell); rows.push(row); row = []; cell = ''; }
    else cell += c;
  }
  if (cell !== '' || row.length) { row.push(cell); rows.push(row); }
  return rows.filter((r) => r.some((x) => x.trim() !== ''));
};

const toDate = (v) => {
  const t = String(v).trim();
  if (/^\d{4}-\d{2}-\d{2}/.test(t)) return t.slice(0, 10);
  const m = t.match(/^(\d{1,2})[/-](\d{1,2})[/-](\d{4})/);   // day/month/year
  return m ? `${m[3]}-${m[2].padStart(2, '0')}-${m[1].padStart(2, '0')}` : null;
};

const ReconciliationPage = () => {
  const s = useFinanceStyles();
  const { busy, message, setMessage, run } = useAction();
  const [from, setFrom] = useState(daysAgo(14));
  const [to, setTo] = useState(today());
  const [accountId, setAccountId] = useState('');
  const [preview, setPreview] = useState(null);
  const fileRef = useRef(null);
  const [newAccount, setNewAccount] = useState({ name: '', kind: 'mobile_money' });

  const [accounts, reloadAccounts] = useLoad(async () => (await supabase.from('bank_accounts').select('*').eq('is_active', true).order('name')).data || [], []);
  const [lines, reloadLines] = useLoad(async () => {
    let q = supabase.from('bank_statement_lines').select('*').order('txn_date', { ascending: false }).limit(300);
    if (accountId) q = q.eq('bank_account_id', accountId);
    return (await q).data || [];
  }, [accountId]);
  const [daily, reloadDaily, dailyError] = useLoad(async () => {
    const { data, error } = await supabase.rpc('recon_daily', { p_from: from, p_to: to });
    if (error) throw error;
    return data;
  }, [from, to]);
  const [flags, reloadFlags] = useLoad(async () => (await supabase.from('red_flags').select('*').in('rule', ['amount_mismatch', 'payment_not_received', 'received_not_recorded']).eq('status', 'open').order('detected_at', { ascending: false }).limit(100)).data || [], []);

  const readFile = async (file) => {
    if (!file) return;
    const rows = parseCsv(await file.text());
    if (rows.length < 2) return setMessage({ ok: false, text: 'The file has no data rows.' });
    const head = rows[0].map((h) => h.trim().toLowerCase());
    const col = (...names) => head.findIndex((h) => names.some((n) => h.includes(n)));
    const iDate = col('date'); const iRef = col('reference', 'ref', 'transaction id', 'txn'); const iAmt = col('credit', 'amount', 'money in'); const iDesc = col('description', 'narration', 'details');
    if (iDate < 0 || iAmt < 0) return setMessage({ ok: false, text: 'The file needs a date column and an amount (or credit) column.' });
    const parsed = rows.slice(1).map((r) => ({
      txn_date: toDate(r[iDate]), reference: iRef >= 0 ? r[iRef]?.trim() || null : null,
      amount: Number(String(r[iAmt] || '').replace(/[^0-9.-]/g, '')), description: iDesc >= 0 ? r[iDesc]?.trim() || null : null
    }));
    const good = parsed.filter((p) => p.txn_date && p.amount > 0);
    setPreview({ good, skipped: parsed.length - good.length });
    setMessage(null);
  };

  const doImport = () => {
    if (!accountId) return setMessage({ ok: false, text: 'Choose the account this statement belongs to.' });
    run(() => supabase.from('bank_statement_lines').insert(preview.good.map((l) => ({ ...l, bank_account_id: accountId }))), `${preview.good.length} lines imported.`)
      .then((r) => { if (r) { setPreview(null); if (fileRef.current) fileRef.current.value = ''; reloadLines(); } });
  };
  const reconcile = () => run(() => supabase.rpc('reconcile_payments', { p_from: from, p_to: to }),
    (r) => `Matched ${r.data?.matched ?? 0} lines. ${r.data?.new_flags ?? 0} new red flags.`).then(() => { reloadLines(); reloadDaily(); reloadFlags(); });
  const ignore = (line) => {
    const note = window.prompt('Why is this line being ignored? (required)');
    if (!note || note.trim().length < 3) return;
    run(() => supabase.from('bank_statement_lines').update({ status: 'ignored', note: note.trim() }).eq('id', line.id), 'Line ignored.').then(reloadLines);
  };

  if (!s.isFinance) return <DashboardLayout activeLink="Reconciliation" title="Reconciliation"><div className="p-6">Reconciliation is open to the owner, managers and accountants.</div></DashboardLayout>;

  return (
    <DashboardLayout activeLink="Reconciliation" title="Reconciliation">
      <div className="space-y-4 p-4 md:p-6">
        <p className={`text-sm ${s.muted}`}>Import the bank or mobile-money statement, then reconcile. Every payment recorded in the system is matched to money that actually arrived; anything that does not match is flagged.</p>
        <Notice message={message} />
        <div className="flex flex-wrap items-end gap-3">
          <Field s={s} label="From"><DateField className={s.input} value={from} onChange={(e) => setFrom(e.target.value)} /></Field>
          <Field s={s} label="To"><DateField className={s.input} value={to} onChange={(e) => setTo(e.target.value)} /></Field>
          <button type="button" className={s.primary} disabled={busy || !s.isManager} onClick={reconcile}>Reconcile now</button>
        </div>

        <div className={`rounded-xl border p-4 ${s.card}`}>
          <strong>Statement import</strong>
          <div className="mt-3 flex flex-wrap items-end gap-3">
            <Field s={s} label="Account"><Select className={s.input} value={accountId} onChange={(e) => setAccountId(e.target.value)}><option value="">All / choose…</option>{(accounts || []).map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</Select></Field>
            <Field s={s} label="CSV file (date, reference, amount, description)"><input ref={fileRef} type="file" accept=".csv,text/csv" className={s.input} onChange={(e) => readFile(e.target.files?.[0])} /></Field>
            {preview && <button type="button" className={s.primary} disabled={busy} onClick={doImport}>Import {preview.good.length} lines</button>}
          </div>
          {preview && <p className={`mt-2 text-sm ${s.muted}`}>{preview.good.length} usable money-in lines{preview.skipped ? `, ${preview.skipped} skipped (no date or not money in)` : ''}. Lines already imported (same reference and amount) are refused.</p>}
          {s.isManager && (
            <form className="mt-3 flex flex-wrap items-end gap-3" onSubmit={(e) => { e.preventDefault(); run(() => supabase.from('bank_accounts').insert(newAccount), 'Account added.').then(() => { setNewAccount({ name: '', kind: 'mobile_money' }); reloadAccounts(); }); }}>
              <Field s={s} label="New account name"><input className={s.input} value={newAccount.name} onChange={(e) => setNewAccount({ ...newAccount, name: e.target.value })} required /></Field>
              <Field s={s} label="Kind"><Select className={s.input} value={newAccount.kind} onChange={(e) => setNewAccount({ ...newAccount, kind: e.target.value })}><option value="mobile_money">Mobile money</option><option value="bank">Bank</option><option value="card">Card settlement</option></Select></Field>
              <button type="submit" className={s.ghost} disabled={busy}>Add account</button>
            </form>
          )}
        </div>

        <h3 className="font-semibold">Earned vs received</h3>
        {dailyError && <Notice message={{ ok: false, text: dailyError }} />}
        <Grid s={s} head={['Date', 'Method', 'Recorded', 'Received', 'Difference', 'Unmatched payments', 'Unmatched lines']}
          rows={(daily || []).map((d) => [d.day, d.method, money(d.recorded), money(d.received), money(Number(d.received) - Number(d.recorded)), d.unmatched_payments, d.unmatched_lines])} empty="No payments or statement lines in this range." />

        <h3 className="font-semibold">Open reconciliation flags</h3>
        <Grid s={s} head={['Detected', 'Rule', 'Details', 'Amount']} rows={(flags || []).map((f) => [new Date(f.detected_at).toLocaleDateString(), f.rule.replace(/_/g, ' '), f.summary, money(f.amount)])} empty="Nothing outstanding." />

        <h3 className="font-semibold">Statement lines</h3>
        <Grid s={s} head={['Date', 'Reference', 'Description', 'Amount', 'Status', '']}
          rows={(lines || []).map((l) => [l.txn_date, l.reference || '', l.description || '', money(l.amount), l.status + (l.match_method ? ` (${l.match_method})` : ''),
            l.status === 'unmatched' && s.isManager ? <button key={l.id} type="button" className={s.ghost} onClick={() => ignore(l)}>Ignore</button> : ''])} />
      </div>
    </DashboardLayout>
  );
};

export default ReconciliationPage;
