import React, { useCallback, useEffect, useMemo, useState } from 'react';
import DashboardLayout from './DashboardLayout';
import supabase from '../supabaseClient';
import { useTheme } from '../context/ThemeContext';
import { useUser } from '../context/UserContext';

import Select from './ui/Select';
const KINDS = [
  ['void', 'Void an order or bill'], ['refund', 'Refund'], ['discount', 'Discount'],
  ['complimentary', 'Complimentary item / room'], ['cancellation', 'Cancellation'],
  ['stock_adjustment', 'Stock adjustment'], ['wastage', 'Wastage / staff meal'], ['expense', 'Expense'],
  ['room_block', 'Block a room'], ['free_entry', 'Free pool entry'], ['price_override', 'Price override'],
  ['late_checkout', 'Late check-out'],
  ['manual_journal', 'Manual accounting journal'], ['period_reopen', 'Reopen a closed month'],
  ['supplier_invoice', 'Supplier invoice'], ['petty_cash', 'Petty cash'], ['other', 'Other']
];
// Kinds that must point at a specific record so the database can tie the approval to one action.
const NEEDS_ITEM = ['stock_adjustment', 'wastage'];
const kindLabel = { ...Object.fromEntries(KINDS), checkout_payment: 'Confirm checkout payment', checkout_with_balance: 'Check-out with unpaid balance' };
const SEVERITY = { high: 'bg-red-600 text-white', medium: 'bg-amber-500 text-white', low: 'bg-gray-500 text-white' };
const fmtTime = (v) => (v ? new Date(v).toLocaleString() : '');
const money = (v) => (v == null ? '' : `GH₵${Number(v).toLocaleString(undefined, { minimumFractionDigits: 2 })}`);

const ControlCentrePage = () => {
  const { theme } = useTheme();
  const dark = theme === 'dark';
  const { currentUser } = useUser();
  const isManager = ['admin', 'administrator', 'manager'].includes(currentUser?.role);
  const [tab, setTab] = useState(isManager ? 'flags' : 'approvals');
  const [flags, setFlags] = useState([]);
  const [flagFilter, setFlagFilter] = useState('open');
  const [approvals, setApprovals] = useState([]);
  const [audit, setAudit] = useState([]);
  const [auditTable, setAuditTable] = useState('');
  const [names, setNames] = useState({});
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState(null);
  const [form, setForm] = useState({ kind: 'void', amount: '', reason: '', subject: '' });
  const [items, setItems] = useState([]);
  const [recipients, setRecipients] = useState([]);
  const [deliveries, setDeliveries] = useState([]);
  const [recipientForm, setRecipientForm] = useState({ name: '', channel: 'sms', destination: '', min_severity: 'high' });
  const isAdmin = ['admin', 'administrator'].includes(currentUser?.role);

  const card = dark ? 'bg-gray-800 border-gray-700 text-gray-100' : 'bg-white border-gray-200 text-gray-900';
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const input = `w-full rounded-lg border px-3 py-2 text-sm ${dark ? 'bg-gray-900 border-gray-700 text-gray-100' : 'bg-white border-gray-300 text-gray-900'}`;
  const btn = 'rounded-lg px-3 py-1.5 text-sm font-medium';
  const primary = `${btn} bg-orange-500 text-white hover:bg-orange-600 disabled:opacity-50`;
  const ghost = `${btn} border ${dark ? 'border-gray-600 hover:bg-gray-700' : 'border-gray-300 hover:bg-gray-100'}`;

  const who = useCallback((id) => names[id] || (id ? `${String(id).slice(0, 8)}…` : 'System'), [names]);
  const fail = (error) => setMessage({ ok: false, text: error?.name === 'TypeError' || /failed to fetch|networkerror|load failed/i.test(error?.message || '') ? "You're offline. Sending alerts and test emails needs a connection; try again once it returns." : (error?.message || String(error)) });

  const loadNames = useCallback(async () => {
    const { data } = await supabase.from('user_profiles').select('user_id, full_name');
    setNames(Object.fromEntries((data || []).map((p) => [p.user_id, p.full_name])));
  }, []);

  const loadFlags = useCallback(async () => {
    let q = supabase.from('red_flags').select('*').order('detected_at', { ascending: false }).limit(300);
    if (flagFilter !== 'all') q = q.eq('status', flagFilter);
    const { data, error } = await q;
    if (error) return fail(error);
    setFlags(data || []);
  }, [flagFilter]);

  const loadApprovals = useCallback(async () => {
    const { data, error } = await supabase.from('approval_requests').select('*')
      .order('requested_at', { ascending: false }).limit(200);
    if (error) return fail(error);
    setApprovals(data || []);
  }, []);

  const loadAudit = useCallback(async () => {
    let q = supabase.from('audit_log').select('*').order('at', { ascending: false }).limit(200);
    if (auditTable) q = q.eq('table_name', auditTable);
    const { data, error } = await q;
    if (error) return fail(error);
    setAudit(data || []);
  }, [auditTable]);

  useEffect(() => { loadNames(); }, [loadNames]);
  useEffect(() => {
    if (tab !== 'approvals') return;
    supabase.from('inventory_items').select('*').order('name').then(({ data }) => setItems((data || []).filter((i) => i.is_active !== false)));
  }, [tab]);

  const loadAlerts = useCallback(async () => {
    const [r, d] = await Promise.all([
      supabase.from('alert_recipients').select('*').order('created_at'),
      supabase.from('red_flag_alerts').select('*').order('sent_at', { ascending: false }).limit(30)
    ]);
    if (r.error) return fail(r.error);
    setRecipients(r.data || []); setDeliveries(d.data || []);
  }, []);
  useEffect(() => { if (isManager && tab === 'alerts') loadAlerts(); }, [isManager, tab, loadAlerts]);

  const sendAlertsNow = async () => {
    setBusy(true); setMessage(null);
    try {
      const { data: sessionData } = await supabase.auth.getSession();
      const res = await fetch('/api/alerts/dispatch', { method: 'POST', headers: { Authorization: `Bearer ${sessionData?.session?.access_token || ''}` } });
      const body = await res.json().catch(() => ({}));
      if (!res.ok || !body.success) throw new Error(body.error || `Request failed (${res.status})`);
      if (body.busy) { setMessage({ ok: false, text: 'An alert run is already in progress. Try again in a few minutes.' }); setBusy(false); return; }
      setMessage({ ok: true, text: `${body.detected} new flag${body.detected === 1 ? '' : 's'} found. ${body.sent} alert${body.sent === 1 ? '' : 's'} sent${body.failed ? `, ${body.failed} failed` : ''}${body.skipped ? `, ${body.skipped} not sent because SMS or email is not set up on the server` : ''}.` });
      loadAlerts(); loadFlags();
    } catch (e) { fail(e); }
    setBusy(false);
  };

  const [testTo, setTestTo] = useState('');
  const sendTestEmail = async (e) => {
    e.preventDefault();
    setBusy(true); setMessage(null);
    try {
      const { data: sessionData } = await supabase.auth.getSession();
      const res = await fetch('/api/test-email', { method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${sessionData?.session?.access_token || ''}` }, body: JSON.stringify({ to: testTo }) });
      const body = await res.json().catch(() => ({}));
      if (!res.ok || !body.success) throw new Error(body.error || `Request failed (${res.status})`);
      setMessage({ ok: true, text: body.message });
    } catch (err) { fail(err); }
    setBusy(false);
  };

  const addRecipient = async (e) => {
    e.preventDefault();
    const { error } = await supabase.from('alert_recipients').insert({ ...recipientForm, destination: recipientForm.destination.trim() });
    if (error) return fail(error);
    setRecipientForm({ ...recipientForm, name: '', destination: '' });
    setMessage({ ok: true, text: 'Recipient added.' });
    loadAlerts();
  };
  const toggleRecipient = async (r) => {
    const { error } = await supabase.from('alert_recipients').update({ active: !r.active }).eq('id', r.id);
    if (error) return fail(error);
    loadAlerts();
  };
  const removeRecipient = async (r) => {
    if (!window.confirm(`Remove ${r.name}?`)) return;
    const { error } = await supabase.from('alert_recipients').delete().eq('id', r.id);
    if (error) return fail(error);
    loadAlerts();
  };
  useEffect(() => { if (isManager && tab === 'flags') loadFlags(); }, [isManager, tab, loadFlags]);
  useEffect(() => { if (tab === 'approvals') loadApprovals(); }, [tab, loadApprovals]);
  useEffect(() => { if (isManager && tab === 'audit') loadAudit(); }, [isManager, tab, loadAudit]);

  const runChecks = async () => {
    setBusy(true); setMessage(null);
    const { data, error } = await supabase.rpc('detect_red_flags', { p_days: 7 });
    setBusy(false);
    if (error) return fail(error);
    setMessage({ ok: true, text: data ? `${data} new red flag${data === 1 ? '' : 's'} found.` : 'No new red flags.' });
    loadFlags();
  };

  const updateFlag = async (flag, status) => {
    let note = flag.note || '';
    if (status === 'resolved') {
      note = window.prompt('How was this resolved? (required)', note) || '';
      if (!note.trim()) return;
    }
    const { error } = await supabase.from('red_flags').update({ status, note: note || null }).eq('id', flag.id);
    if (error) return fail(error);
    loadFlags();
  };

  const decide = async (request, status) => {
    const note = window.prompt(status === 'approved' ? 'Note for the approval (optional)' : 'Why is this rejected?', '') ?? null;
    if (note === null) return;
    const { error } = await supabase.from('approval_requests').update({ status, decision_note: note || null }).eq('id', request.id);
    if (error) return fail(error);
    loadApprovals();
  };

  const submitRequest = async (e) => {
    e.preventDefault();
    setBusy(true); setMessage(null);
    const needsItem = NEEDS_ITEM.includes(form.kind);
    if (needsItem && !form.subject) { setBusy(false); return fail(new Error('Choose the stock item.')); }
    const { error } = await supabase.from('approval_requests').insert({
      kind: form.kind,
      amount: form.amount === '' ? null : Number(form.amount),
      reason: form.reason.trim(),
      ...(needsItem ? { subject_table: 'inventory_items', subject_id: form.subject } : {})
    });
    setBusy(false);
    if (error) return fail(error);
    setForm({ kind: form.kind, amount: '', reason: '', subject: '' });
    setMessage({ ok: true, text: 'Request sent to management.' });
    loadApprovals();
  };

  const pending = useMemo(() => approvals.filter((a) => a.status === 'pending'), [approvals]);
  const openFlagCount = flags.filter((f) => f.status === 'open').length;
  const tabs = [
    ...(isManager ? [['flags', `Red flags${flagFilter === 'open' && openFlagCount ? ` (${openFlagCount})` : ''}`]] : []),
    ['approvals', `Approvals${pending.length ? ` (${pending.length})` : ''}`],
    ...(isManager ? [['audit', 'Audit trail'], ['alerts', 'Alerts']] : [])
  ];

  return (
    <DashboardLayout activeLink="Control Centre" title="Control Centre">
      <div className="p-4 md:p-6 space-y-4">
        <div className="flex flex-wrap gap-2 border-b pb-2" style={{ borderColor: dark ? '#3A3A3C' : '#E5E5E5' }}>
          {tabs.map(([id, label]) => (
            <button key={id} onClick={() => { setTab(id); setMessage(null); }}
              className={`${btn} ${tab === id ? 'bg-orange-500 text-white' : ghost}`}>{label}</button>
          ))}
        </div>

        {message && (
          <div role="status" className={`rounded-lg px-3 py-2 text-sm ${message.ok ? 'bg-green-100 text-green-800' : 'bg-red-100 text-red-800'}`}>
            {message.text}
          </div>
        )}

        {tab === 'flags' && isManager && (
          <section className="space-y-3">
            <div className="flex flex-wrap items-center gap-2">
              <button className={primary} disabled={busy} onClick={runChecks}>{busy ? 'Checking…' : 'Run checks now'}</button>
              <Select className={`${input} !w-auto`} value={flagFilter} onChange={(e) => setFlagFilter(e.target.value)}>
                <option value="open">Open</option><option value="acknowledged">Acknowledged</option>
                <option value="resolved">Resolved</option><option value="all">All</option>
              </Select>
              <span className={`text-sm ${muted}`}>Looks back 7 days: deletions, price changes, unbilled rooms, unpaid check-outs, stock and pool exceptions.</span>
            </div>
            {flags.length === 0 && <p className={`text-sm ${muted}`}>Nothing here.</p>}
            {flags.map((f) => (
              <div key={f.id} className={`rounded-xl border p-3 ${card}`}>
                <div className="flex flex-wrap items-center gap-2">
                  <span className={`text-xs px-2 py-0.5 rounded-full uppercase ${SEVERITY[f.severity]}`}>{f.severity}</span>
                  <span className="font-medium">{f.summary}</span>
                </div>
                <div className={`text-xs mt-1 ${muted}`}>
                  {fmtTime(f.detected_at)} · {f.rule.replace(/_/g, ' ')}
                  {f.staff_id ? ` · ${who(f.staff_id)}` : ''}{f.amount != null && f.table_name !== 'audit_log' ? ` · ${f.amount}` : ''}
                  {f.status !== 'open' ? ` · ${f.status}${f.resolved_by ? ` by ${who(f.resolved_by)}` : ''}` : ''}
                </div>
                {f.note && <div className="text-sm mt-1">Note: {f.note}</div>}
                {f.status !== 'resolved' && (
                  <div className="flex gap-2 mt-2">
                    {f.status === 'open' && <button className={ghost} onClick={() => updateFlag(f, 'acknowledged')}>Acknowledge</button>}
                    <button className={ghost} onClick={() => updateFlag(f, 'resolved')}>Resolve…</button>
                  </div>
                )}
              </div>
            ))}
          </section>
        )}

        {tab === 'approvals' && (
          <section className="grid gap-4 lg:grid-cols-3">
            <form onSubmit={submitRequest} className={`rounded-xl border p-4 space-y-3 h-fit ${card}`}>
              <h3 className="font-semibold">Ask for approval</h3>
              <p className={`text-xs ${muted}`}>Voids, refunds, discounts, complimentary items, adjustments and write-offs need a manager's decision. You cannot approve your own request.</p>
              <Select className={input} value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value, subject: '' })}>
                {KINDS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </Select>
              {NEEDS_ITEM.includes(form.kind) && (
                <Select className={input} value={form.subject} onChange={(e) => setForm({ ...form, subject: e.target.value })} required>
                  <option value="">Which stock item?</option>{items.map((i) => <option key={i.id} value={i.id}>{i.name}</option>)}
                </Select>
              )}
              <input className={input} type="number" min="0" step="0.01" placeholder="Amount (GH₵), if any"
                value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} />
              <textarea className={input} rows={3} required minLength={5} placeholder="Reason (required): what, where and why"
                value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} />
              <button className={primary} disabled={busy || form.reason.trim().length < 5}>Send request</button>
            </form>
            <div className="lg:col-span-2 space-y-3">
              {approvals.length === 0 && <p className={`text-sm ${muted}`}>No requests yet.</p>}
              {approvals.map((a) => (
                <div key={a.id} className={`rounded-xl border p-3 ${card}`}>
                  <div className="flex flex-wrap items-center gap-2">
                    <span className="font-medium">{kindLabel[a.kind] || a.kind}</span>
                    {a.amount != null && <span>{money(a.amount)}</span>}
                    <span className={`text-xs px-2 py-0.5 rounded-full ${a.status === 'pending' ? 'bg-amber-100 text-amber-800' : a.status === 'approved' ? 'bg-green-100 text-green-800' : 'bg-red-100 text-red-800'}`}>{a.status}</span>
                  </div>
                  <div className="text-sm mt-1">{a.reason}</div>
                  <div className={`text-xs mt-1 ${muted}`}>
                    {a.kind === 'checkout_payment' && a.subject_table?.startsWith('checkout_payment:') && (
                      <span>{a.subject_table.slice('checkout_payment:'.length)} · </span>
                    )}
                    Requested by {who(a.requested_by)} · {fmtTime(a.requested_at)}
                    {a.decided_by ? ` · ${a.status} by ${who(a.decided_by)} ${fmtTime(a.decided_at)}` : ''}
                    {a.decision_note ? ` · "${a.decision_note}"` : ''}
                  </div>
                  {a.status === 'pending' && isManager && a.requested_by !== currentUser?.id && (
                    <div className="flex gap-2 mt-2">
                      <button className={primary} onClick={() => decide(a, 'approved')}>Approve</button>
                      <button className={ghost} onClick={() => decide(a, 'rejected')}>Reject</button>
                    </div>
                  )}
                  {a.status === 'pending' && a.requested_by === currentUser?.id && (
                    <div className={`text-xs mt-2 ${muted}`}>Waiting for another manager to decide.</div>
                  )}
                </div>
              ))}
            </div>
          </section>
        )}


        {tab === 'alerts' && isManager && (
          <section className="space-y-4">
            <div className={`rounded-xl border p-4 space-y-2 ${card}`}>
              <h3 className="font-semibold">Send red flags to a phone or inbox</h3>
              <p className={`text-sm ${muted}`}>New flags at or above each person's chosen level are sent once by SMS or email. The system also checks and sends every morning. SMS needs the Arkesel key and email needs the mail login set on the server.</p>
              <button className={primary} disabled={busy} onClick={sendAlertsNow}>{busy ? 'Sending…' : 'Check and send alerts now'}</button>
            </div>
            {isAdmin && (
              <form onSubmit={sendTestEmail} className={`rounded-xl border p-4 space-y-2 ${card}`}>
                <h3 className="font-semibold">Test the email login</h3>
                <p className={`text-sm ${muted}`}>Sends one test message from the server's mail account, to prove email works.</p>
                <div className="flex flex-wrap gap-2">
                  <input className={`${input} max-w-sm`} type="email" placeholder="Send the test to…" value={testTo} onChange={(e) => setTestTo(e.target.value)} required />
                  <button className={primary} disabled={busy}>{busy ? 'Sending…' : 'Send test email'}</button>
                </div>
              </form>
            )}
            <div className={`rounded-xl border overflow-x-auto ${card}`}>
              <table className="w-full text-sm">
                <thead className={muted}><tr className="text-left"><th className="p-2">Name</th><th className="p-2">Channel</th><th className="p-2">Sent to</th><th className="p-2">Level</th><th className="p-2">Status</th><th className="p-2" /></tr></thead>
                <tbody>
                  {recipients.map((r) => (
                    <tr key={r.id} className="border-t" style={{ borderColor: dark ? '#3A3A3C' : '#E5E5E5' }}>
                      <td className="p-2">{r.name}</td><td className="p-2">{r.channel.toUpperCase()}</td><td className="p-2">{r.destination}</td>
                      <td className="p-2">{r.min_severity} and above</td><td className="p-2">{r.active ? 'Active' : 'Paused'}</td>
                      <td className="p-2 whitespace-nowrap">{isAdmin && <><button className={ghost} onClick={() => toggleRecipient(r)}>{r.active ? 'Pause' : 'Resume'}</button> <button className={ghost} onClick={() => removeRecipient(r)}>Remove</button></>}</td>
                    </tr>
                  ))}
                  {recipients.length === 0 && <tr><td className={`p-3 ${muted}`} colSpan={6}>Nobody receives alerts yet.</td></tr>}
                </tbody>
              </table>
            </div>
            {isAdmin ? (
              <form onSubmit={addRecipient} className={`rounded-xl border p-4 grid gap-3 md:grid-cols-5 ${card}`}>
                <input className={input} placeholder="Name" value={recipientForm.name} onChange={(e) => setRecipientForm({ ...recipientForm, name: e.target.value })} required />
                <Select className={input} value={recipientForm.channel} onChange={(e) => setRecipientForm({ ...recipientForm, channel: e.target.value })}><option value="sms">SMS</option><option value="email">Email</option></Select>
                <input className={input} placeholder={recipientForm.channel === 'sms' ? 'Phone, e.g. +233240000000' : 'Email address'} value={recipientForm.destination} onChange={(e) => setRecipientForm({ ...recipientForm, destination: e.target.value })} required />
                <Select className={input} value={recipientForm.min_severity} onChange={(e) => setRecipientForm({ ...recipientForm, min_severity: e.target.value })}><option value="high">High only</option><option value="medium">Medium and above</option><option value="low">Everything</option></Select>
                <button className={primary}>Add</button>
              </form>
            ) : <p className={`text-sm ${muted}`}>Only the owner can add or remove recipients.</p>}
            <h3 className="font-semibold">Recent deliveries</h3>
            <div className={`rounded-xl border overflow-x-auto ${card}`}>
              <table className="w-full text-sm">
                <thead className={muted}><tr className="text-left"><th className="p-2">When</th><th className="p-2">Flag</th><th className="p-2">Channel</th><th className="p-2">Result</th></tr></thead>
                <tbody>
                  {deliveries.map((d) => <tr key={d.id} className="border-t" style={{ borderColor: dark ? '#3A3A3C' : '#E5E5E5' }}><td className="p-2">{fmtTime(d.sent_at)}</td><td className="p-2">#{d.flag_id}</td><td className="p-2">{d.channel}</td><td className="p-2">{d.status}{d.error ? `: ${d.error}` : ''}</td></tr>)}
                  {deliveries.length === 0 && <tr><td className={`p-3 ${muted}`} colSpan={4}>Nothing sent yet.</td></tr>}
                </tbody>
              </table>
            </div>
          </section>
        )}

        {tab === 'audit' && isManager && (
          <section className="space-y-3">
            <div className="flex flex-wrap items-center gap-2">
              <Select className={`${input} !w-auto`} value={auditTable} onChange={(e) => setAuditTable(e.target.value)}>
                <option value="">All records</option>
                {['rooms', 'reservations', 'guests', 'invoices', 'invoice_items', 'restaurant_orders', 'restaurant_order_items', 'restaurant_menu_items',
                  'inventory_items', 'inventory_transactions', 'checkin_records', 'checkout_settlements', 'pool_visits', 'rate_plans',
                  'user_profiles', 'user_permissions', 'approval_requests'].map((t) => <option key={t} value={t}>{t.replace(/_/g, ' ')}</option>)}
              </Select>
              <button className={ghost} onClick={loadAudit}>Refresh</button>
              <span className={`text-sm ${muted}`}>Latest 200 changes. This log cannot be edited or deleted by anyone.</span>
            </div>
            <div className={`rounded-xl border overflow-x-auto ${card}`}>
              <table className="w-full text-sm">
                <thead className={muted}>
                  <tr className="text-left"><th className="p-2">When</th><th className="p-2">Who</th><th className="p-2">Action</th><th className="p-2">Record</th><th className="p-2">Changed</th></tr>
                </thead>
                <tbody>
                  {audit.map((r) => (
                    <tr key={r.id} className="border-t" style={{ borderColor: dark ? '#3A3A3C' : '#E5E5E5' }}>
                      <td className="p-2 whitespace-nowrap">{fmtTime(r.at)}</td>
                      <td className="p-2">{r.actor_email || r.actor_role || 'System'}</td>
                      <td className="p-2">{r.action}</td>
                      <td className="p-2">{r.table_name.replace(/_/g, ' ')} {r.row_id ? `#${String(r.row_id).slice(0, 8)}` : ''}</td>
                      <td className="p-2">{r.changed_cols ? r.changed_cols.map((c) => `${c}: ${JSON.stringify(r.old_data?.[c])} → ${JSON.stringify(r.new_data?.[c])}`).join('; ') : ''}</td>
                    </tr>
                  ))}
                  {audit.length === 0 && <tr><td className={`p-3 ${muted}`} colSpan={5}>No entries.</td></tr>}
                </tbody>
              </table>
            </div>
          </section>
        )}
      </div>
    </DashboardLayout>
  );
};

export default ControlCentrePage;
