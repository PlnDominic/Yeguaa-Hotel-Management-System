import React, { useRef, useState } from 'react';
import DashboardLayout from './DashboardLayout';
import supabase from '../supabaseClient';
import TaxPanel from './finance/TaxPanel';
import AdbPanel from './finance/AdbPanel';
import ReceivablesPanel from './finance/ReceivablesPanel';
import { OverShortPanel, RevenueReportPanel } from './finance/ReportsPanel';
import { ExportBar, Field, Grid, Kpis, Notice, Statement, SubTabs, Tabs, TrialCard, daysAgo, fmtTime, money, monthStart, names, today, useAction, useFinanceStyles, useLoad } from './finance/shared';
import { DateField } from './ui/DateField';

import Select from './ui/Select';
const AccountingPage = () => {
  const s = useFinanceStyles();
  const [tab, setTab] = useState('tb');
  const [tbView, setTbView] = useState('tb');   // Trial balance, Profit & loss and Balance sheet live together under one tab
  const view = tab === 'tb' ? tbView : tab;
  const pageRef = useRef(null);
  const TITLES = { tb: 'Trial balance', pl: 'Profit & loss', bs: 'Balance sheet', adb: 'ADB account', revenue: 'Revenue report', overshort: 'Over & short', journals: 'Journals', tax: 'Taxes & levies', chart: 'Chart of accounts', periods: 'Month close' };
  const [from, setFrom] = useState(monthStart());
  const [to, setTo] = useState(today());
  const { busy, message, setMessage, run } = useAction();

  const [tb, reloadTb, tbError] = useLoad(async () => {
    const { data, error } = await supabase.rpc('gl_trial_balance', { p_from: from, p_to: to });
    if (error) throw error;
    return data;
  }, [from, to]);
  const [bs, , bsError] = useLoad(async () => {
    const { data, error } = await supabase.rpc('gl_balances_as_of', { p_to: to });
    if (error) throw error;
    return data;
  }, [to]);
  const [accounts, reloadAccounts] = useLoad(async () => (await supabase.from('gl_accounts').select('*').order('code')).data || [], []);
  const [journals, reloadJournals] = useLoad(async () => {
    const { data, error } = await supabase.from('gl_journals').select('id, journal_no, entry_date, memo, kind, reason, created_by, created_at')
      .gte('entry_date', from).lte('entry_date', to).order('journal_no', { ascending: false }).limit(200);
    if (error) throw error;
    return data;
  }, [from, to]);
  const [periods, reloadPeriods] = useLoad(async () => (await supabase.from('gl_periods').select('*').order('month', { ascending: false })).data || [], []);
  const [approved] = useLoad(async () => (await supabase.from('approval_requests').select('*').eq('status', 'approved').in('kind', ['manual_journal', 'period_reopen']).order('decided_at', { ascending: false })).data || [], [tab]);
  const [who] = useLoad(names, []);
  const [detail, setDetail] = useState(null);
  const [form, setForm] = useState({ date: today(), memo: '', reason: '', approval: '', lines: [{ code: '', debit: '', credit: '' }, { code: '', debit: '', credit: '' }] });
  const [newAccount, setNewAccount] = useState({ code: '', name: '', type: 'expense' });
  const [closeMonth, setCloseMonth] = useState(monthStart(new Date(new Date().getFullYear(), new Date().getMonth() - 1, 1)));
  const [reopenApproval, setReopenApproval] = useState('');

  const rows = tb || [];
  const sum = (list, side) => list.reduce((t, r) => t + Number(r[side] || 0), 0);
  const net = (r) => (['asset', 'cogs', 'expense'].includes(r.type) ? Number(r.debit) - Number(r.credit) : Number(r.credit) - Number(r.debit));
  const of = (type) => rows.filter((r) => r.type === type && (Number(r.debit) || Number(r.credit)));
  const revenue = of('revenue'); const cogs = of('cogs'); const expenses = of('expense');
  const totalRevenue = revenue.reduce((t, r) => t + net(r), 0);
  const totalCogs = cogs.reduce((t, r) => t + net(r), 0);
  const totalExp = expenses.reduce((t, r) => t + net(r), 0);
  const bsRows = (bs || []);
  const bsOf = (type) => bsRows.filter((r) => r.type === type && (Number(r.debit) || Number(r.credit)));
  const earnings = bsRows.filter((r) => ['revenue', 'cogs', 'expense'].includes(r.type)).reduce((t, r) => t + (Number(r.credit) - Number(r.debit)), 0);

  const openJournal = async (j) => {
    const { data } = await supabase.from('gl_lines').select('*, gl_accounts(code, name)').eq('journal_id', j.id);
    setDetail({ journal: j, lines: data || [] });
  };

  const reverse = (j) => {
    const reason = window.prompt('Why is this journal being reversed? (required)');
    if (!reason || reason.trim().length < 5) return;
    run(() => supabase.rpc('reverse_journal', { p_journal_id: j.id, p_reason: reason.trim() }), 'Journal reversed.').then(() => { reloadJournals(); reloadTb(); });
  };

  const postManual = (e) => {
    e.preventDefault();
    const lines = form.lines.filter((l) => l.code).map((l) => ({ code: l.code, debit: Number(l.debit) || 0, credit: Number(l.credit) || 0 }));
    run(() => supabase.rpc('post_manual_journal', { p_date: form.date, p_memo: form.memo, p_reason: form.reason, p_lines: lines, p_approval_id: form.approval || null }), 'Journal posted.')
      .then((r) => { if (r) { setForm({ ...form, memo: '', reason: '', approval: '', lines: [{ code: '', debit: '', credit: '' }, { code: '', debit: '', credit: '' }] }); reloadJournals(); reloadTb(); } });
  };

  const requestApproval = (kind) => {
    const reason = window.prompt(kind === 'manual_journal' ? 'Describe the journal you want approved' : 'Why must this month be reopened?');
    if (!reason) return;
    run(() => supabase.from('approval_requests').insert({ kind, reason: reason.trim() }), 'Request sent. A different manager must approve it in the Control Centre.');
  };

  const addAccount = (e) => {
    e.preventDefault();
    run(() => supabase.from('gl_accounts').insert(newAccount), 'Account added.').then((r) => { if (r) { setNewAccount({ code: '', name: '', type: 'expense' }); reloadAccounts(); } });
  };

  if (!s.isFinance) {
    return <DashboardLayout activeLink="Accounting" title="Accounting"><div className="p-6">Accounting is open to the owner, managers and accountants.</div></DashboardLayout>;
  }

  return (
    <DashboardLayout activeLink="Accounting" title="Accounting">
      <div ref={pageRef} className="space-y-4 p-4 md:p-6">
        <Tabs s={s} value={tab} onChange={(t) => { setTab(t); setMessage(null); }}
          tabs={[['tb', 'Trial balance'], ['adb', 'ADB account'], ['receivables', 'Receivables'], ['revenue', 'Revenue report'], ['overshort', 'Over & short'], ['journals', 'Journals'], ['manual', 'Manual journal'], ['tax', 'Taxes & levies'], ['chart', 'Chart of accounts'], ['periods', 'Month close']]} />
        <div className="flex flex-wrap items-center justify-between gap-3">
          {tab === 'tb' ? <SubTabs s={s} value={tbView} onChange={setTbView} tabs={[['tb', 'Trial balance'], ['pl', 'Profit & loss'], ['bs', 'Balance sheet']]} /> : <span />}
          {tab !== 'manual' && <ExportBar targetRef={pageRef} title={TITLES[view] || 'Accounting'}
            subtitle={view === 'bs' ? `As at ${to}` : ['tb', 'pl', 'journals'].includes(view) ? `${from} to ${to}` : ''} />}
        </div>
        {['tb', 'pl', 'journals', 'bs'].includes(view) && (
          <div className="flex flex-wrap items-end gap-3">
            {view !== 'bs' && <Field s={s} label="From"><DateField className={s.input} value={from} onChange={(e) => setFrom(e.target.value)} /></Field>}
            <Field s={s} label={view === 'bs' ? 'As at' : 'To'}><DateField className={s.input} value={to} onChange={(e) => setTo(e.target.value)} /></Field>
            <button type="button" className={s.ghost} onClick={() => { setFrom(daysAgo(30)); setTo(today()); }}>Last 30 days</button>
          </div>
        )}
        <Notice message={message} />
        {(tbError || bsError) && <Notice message={{ ok: false, text: tbError || bsError }} />}

        {view === 'tb' && (() => {
          const TYPES = [['asset', 'Assets'], ['liability', 'Liabilities'], ['equity', 'Equity'], ['revenue', 'Revenue'], ['cogs', 'Cost of sales'], ['expense', 'Expenses']];
          const shown = rows.filter((r) => Number(r.debit) || Number(r.credit));
          const cell = (v) => (Number(v) ? money(v) : '');
          const groups = TYPES.map(([type, heading]) => {
            const list = shown.filter((r) => r.type === type);
            return { heading, rows: list.map((r) => ({ code: r.code, name: r.name, debit: cell(r.debit), credit: cell(r.credit) })), debit: money(sum(list, 'debit')), credit: money(sum(list, 'credit')) };
          }).filter((g) => g.rows.length);
          const balanced = Math.abs(sum(rows, 'debit') - sum(rows, 'credit')) < 0.005;
          return <TrialCard groups={groups} caption={`${from} to ${to}`} totals={{ debit: money(sum(rows, 'debit')), credit: money(sum(rows, 'credit')), balanced }} />;
        })()}

        {view === 'pl' && (() => {
          const gross = totalRevenue - totalCogs;
          const profit = gross - totalExp;
          const acct = (r) => [{ code: r.code, name: r.name }, money(net(r))];
          return (
            <div className="space-y-4">
              <Kpis items={[
                { label: 'Revenue', value: money(totalRevenue) },
                { label: 'Gross profit', value: money(gross), note: totalRevenue ? `${((gross / totalRevenue) * 100).toFixed(1)}% margin` : undefined },
                { label: 'Net profit', value: money(profit), tone: profit < 0 ? 'bad' : profit > 0 ? 'good' : undefined, note: totalRevenue ? `${((profit / totalRevenue) * 100).toFixed(1)}% of revenue` : undefined },
              ]} />
              <Statement title="Profit & loss" caption={`${from} to ${to}`}
                sections={[
                  { heading: 'Revenue', rows: revenue.map(acct), total: ['Total revenue', money(totalRevenue)] },
                  { heading: 'Cost of sales', rows: cogs.map(acct), total: ['Total cost of sales', money(totalCogs)], subtotal: ['Gross profit', money(gross)] },
                  { heading: 'Expenses', rows: expenses.map(acct), total: ['Total expenses', money(totalExp)] },
                ]}
                grand={['Net profit', money(profit), profit < 0 ? 'bad' : 'good']} />
            </div>
          );
        })()}

        {view === 'bs' && (() => {
          const bal = (r, debitNormal) => (debitNormal ? Number(r.debit) - Number(r.credit) : Number(r.credit) - Number(r.debit));
          const assets = bsOf('asset'); const liabilities = bsOf('liability'); const equity = bsOf('equity');
          const totalAssets = assets.reduce((t, r) => t + bal(r, true), 0);
          const totalLiab = liabilities.reduce((t, r) => t + bal(r, false), 0);
          const totalEquity = equity.reduce((t, r) => t + bal(r, false), 0) + earnings;
          const balanced = Math.abs(totalAssets - (totalLiab + totalEquity)) < 0.005;
          const acct = (debitNormal) => (r) => [{ code: r.code, name: r.name }, money(bal(r, debitNormal))];
          return (
            <div className="space-y-4">
              <Kpis items={[
                { label: 'Total assets', value: money(totalAssets) },
                { label: 'Liabilities', value: money(totalLiab) },
                { label: 'Equity (with profit to date)', value: money(totalEquity), note: balanced ? 'Balanced' : 'OUT OF BALANCE', tone: balanced ? undefined : 'bad' },
              ]} />
              <div className="grid gap-4 md:grid-cols-2 items-start">
                <Statement title="Assets" caption={`As at ${to}`}
                  sections={[{ heading: 'Assets', rows: assets.map(acct(true)) }]}
                  grand={['Total assets', money(totalAssets)]} />
                <Statement title="Liabilities and equity" caption={`As at ${to}`}
                  sections={[
                    { heading: 'Liabilities', rows: liabilities.map(acct(false)), total: ['Total liabilities', money(totalLiab)] },
                    { heading: 'Equity', rows: [...equity.map(acct(false)), ['Profit to date', money(earnings)]], total: ['Total equity', money(totalEquity)] },
                  ]}
                  grand={['Total liabilities and equity', money(totalLiab + totalEquity)]} />
              </div>
            </div>
          );
        })()}

        {tab === 'journals' && (
          <>
            <Grid s={s} head={['#', 'Date', 'Memo', 'Kind', 'By', '']}
              rows={(journals || []).map((j) => [j.journal_no, j.entry_date, j.memo, j.kind, who?.[j.created_by] || 'System',
                <span key={j.id} className="flex gap-2"><button type="button" className={s.ghost} onClick={() => openJournal(j)}>View</button>
                  {s.isManager && j.kind !== 'reversal' && <button type="button" className={s.ghost} onClick={() => reverse(j)}>Reverse</button>}</span>])} />
            {detail && (
              <div className={`rounded-xl border p-4 ${s.card}`}>
                <div className="mb-2 flex justify-between"><strong>Journal {detail.journal.journal_no}: {detail.journal.memo}</strong><button type="button" className={s.ghost} onClick={() => setDetail(null)}>Close</button></div>
                {detail.journal.reason && <p className={`mb-2 text-sm ${s.muted}`}>Reason: {detail.journal.reason}</p>}
                <Grid s={s} head={['Account', 'Debit', 'Credit']} rows={detail.lines.map((l) => [`${l.gl_accounts?.code} ${l.gl_accounts?.name}`, l.debit > 0 ? money(l.debit) : '', l.credit > 0 ? money(l.credit) : ''])} />
                <p className={`mt-2 text-xs ${s.muted}`}>Posted {fmtTime(detail.journal.created_at)}. Journals are never edited: mistakes are reversed and re-posted.</p>
              </div>
            )}
          </>
        )}

        {tab === 'manual' && (
          <form onSubmit={postManual} className={`space-y-3 rounded-xl border p-4 ${s.card}`}>
            <p className={`text-sm ${s.muted}`}>A manual journal needs a reason and an approval from a different manager. Ask for approval first, then choose it below.</p>
            <div className="grid gap-3 md:grid-cols-3">
              <Field s={s} label="Date"><DateField className={s.input} value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></Field>
              <Field s={s} label="Memo"><input className={s.input} value={form.memo} onChange={(e) => setForm({ ...form, memo: e.target.value })} required /></Field>
              <Field s={s} label="Approved request">
                <Select className={s.input} value={form.approval} onChange={(e) => setForm({ ...form, approval: e.target.value })} required>
                  <option value="">Choose…</option>
                  {(approved || []).filter((a) => a.kind === 'manual_journal').map((a) => <option key={a.id} value={a.id}>{a.reason?.slice(0, 50)}</option>)}
                </Select>
              </Field>
            </div>
            <Field s={s} label="Reason"><input className={s.input} value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} required /></Field>
            {form.lines.map((l, i) => (
              <div key={i} className="grid grid-cols-5 gap-2">
                <Select className={`${s.input} col-span-3`} value={l.code} onChange={(e) => setForm({ ...form, lines: form.lines.map((x, k) => k === i ? { ...x, code: e.target.value } : x) })}>
                  <option value="">Account…</option>{(accounts || []).filter((a) => a.is_active).map((a) => <option key={a.id} value={a.code}>{a.code} {a.name}</option>)}
                </Select>
                <input className={s.input} type="number" step="0.01" min="0" placeholder="Debit" value={l.debit} onChange={(e) => setForm({ ...form, lines: form.lines.map((x, k) => k === i ? { ...x, debit: e.target.value, credit: '' } : x) })} />
                <input className={s.input} type="number" step="0.01" min="0" placeholder="Credit" value={l.credit} onChange={(e) => setForm({ ...form, lines: form.lines.map((x, k) => k === i ? { ...x, credit: e.target.value, debit: '' } : x) })} />
              </div>
            ))}
            <div className="flex flex-wrap gap-2">
              <button type="button" className={s.ghost} onClick={() => setForm({ ...form, lines: [...form.lines, { code: '', debit: '', credit: '' }] })}>Add line</button>
              <button type="button" className={s.ghost} onClick={() => requestApproval('manual_journal')}>Ask for approval</button>
              <button type="submit" className={s.primary} disabled={busy}>Post journal</button>
            </div>
          </form>
        )}

        {tab === 'tax' && <TaxPanel s={s} />}
        {tab === 'adb' && <AdbPanel s={s} />}
        {tab === 'receivables' && <ReceivablesPanel s={s} />}
        {tab === 'revenue' && <RevenueReportPanel s={s} />}
        {tab === 'overshort' && <OverShortPanel s={s} />}

        {tab === 'chart' && (
          <>
            <Grid s={s} head={['Code', 'Account', 'Type', 'Status']} rows={(accounts || []).map((a) => [a.code, a.name, a.type, `${a.is_active ? 'Active' : 'Inactive'}${a.is_system ? ' · system' : ''}`])} />
            {s.isManager && (
              <form onSubmit={addAccount} className={`grid gap-3 rounded-xl border p-4 md:grid-cols-4 ${s.card}`}>
                <Field s={s} label="Code"><input className={s.input} value={newAccount.code} onChange={(e) => setNewAccount({ ...newAccount, code: e.target.value })} required /></Field>
                <Field s={s} label="Name"><input className={s.input} value={newAccount.name} onChange={(e) => setNewAccount({ ...newAccount, name: e.target.value })} required /></Field>
                <Field s={s} label="Type"><Select className={s.input} value={newAccount.type} onChange={(e) => setNewAccount({ ...newAccount, type: e.target.value })}>{['asset', 'liability', 'equity', 'revenue', 'cogs', 'expense'].map((t) => <option key={t}>{t}</option>)}</Select></Field>
                <div className="flex items-end"><button type="submit" className={s.primary} disabled={busy}>Add account</button></div>
              </form>
            )}
          </>
        )}

        {tab === 'periods' && (
          <>
            <p className={`text-sm ${s.muted}`}>Closing a month stops anyone posting into it. Reopening needs the owner and an approved request from another manager.</p>
            <Grid s={s} head={['Month', 'Status', 'Closed', 'Reopen reason']} rows={(periods || []).map((p) => [p.month, p.status, fmtTime(p.closed_at), p.reopen_reason || ''])} />
            <div className="flex flex-wrap items-end gap-3">
              <Field s={s} label="Month"><DateField className={s.input} value={closeMonth} onChange={(e) => setCloseMonth(e.target.value)} /></Field>
              {s.isManager && <button type="button" className={s.primary} disabled={busy} onClick={() => run(() => supabase.rpc('close_period', { p_month: closeMonth }), 'Month closed.').then(reloadPeriods)}>Close month</button>}
              <button type="button" className={s.ghost} onClick={() => requestApproval('period_reopen')}>Ask to reopen</button>
              {s.isAdmin && (
                <>
                  <Select className={`${s.input} w-64`} value={reopenApproval} onChange={(e) => setReopenApproval(e.target.value)}>
                    <option value="">Approved reopen request…</option>
                    {(approved || []).filter((a) => a.kind === 'period_reopen').map((a) => <option key={a.id} value={a.id}>{a.reason?.slice(0, 40)}</option>)}
                  </Select>
                  <button type="button" className={s.ghost} disabled={busy || !reopenApproval} onClick={() => run(() => supabase.rpc('reopen_period', { p_month: closeMonth, p_approval_id: reopenApproval }), 'Month reopened.').then(reloadPeriods)}>Reopen month</button>
                </>
              )}
            </div>
          </>
        )}
      </div>
    </DashboardLayout>
  );
};

export default AccountingPage;
