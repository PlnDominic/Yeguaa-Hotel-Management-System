import React, { useCallback, useEffect, useState } from 'react';
import { useTheme } from '../../context/ThemeContext';
import { useUser } from '../../context/UserContext';
import supabase from '../../supabaseClient';
import { collectBlocks, printBlocks, downloadPdf, downloadCsv } from '../../utils/accountingExport';

export const money = (v) => (v == null || v === '' ? '' : `GH₵${Number(v).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`);
export const today = () => new Date().toISOString().slice(0, 10);
export const daysAgo = (n) => new Date(Date.now() - n * 86400000).toISOString().slice(0, 10);
export const monthStart = (d = new Date()) => new Date(d.getFullYear(), d.getMonth(), 1).toLocaleDateString('en-CA');
export const fmtTime = (v) => (v ? new Date(v).toLocaleString() : '');

export const FINANCE_ROLES = ['admin', 'administrator', 'manager', 'accountant'];
export const MANAGER_ROLES = ['admin', 'administrator', 'manager'];

/** Theme-aware class names and role flags shared by the finance pages. */
export const useFinanceStyles = () => {
  const { theme } = useTheme();
  const { currentUser } = useUser();
  const dark = theme === 'dark';
  const role = currentUser?.role;
  return {
    dark,
    user: currentUser,
    isManager: MANAGER_ROLES.includes(role),
    isFinance: FINANCE_ROLES.includes(role),
    isAdmin: ['admin', 'administrator'].includes(role),
    card: 'am-surface',
    muted: 'am-muted',
    input: 'am-field',
    primary: 'am-btn am-btn-primary',
    ghost: 'am-btn am-btn-ghost',
    rule: dark ? '#3A3A3C' : '#E5E5E5'
  };
};

export const Tabs = ({ tabs, value, onChange }) => (
  <div className="am-fin-tabs" role="tablist">
    {tabs.map(([id, label]) => (
      <button key={id} type="button" role="tab" aria-selected={value === id} onClick={() => onChange(id)}
        className={`am-fin-tab${value === id ? ' is-on' : ''}`}>{label}</button>
    ))}
  </div>
);

/** Segmented control for views that live inside one tab (for example Trial balance / Profit & loss / Balance sheet). */
export const SubTabs = ({ tabs, value, onChange }) => (
  <div className="am-seg" role="tablist">
    {tabs.map(([id, label]) => (
      <button key={id} type="button" role="tab" aria-selected={value === id} onClick={() => onChange(id)}
        className={`am-seg-btn${value === id ? ' is-on' : ''}`}>{label}</button>
    ))}
  </div>
);

export const Notice = ({ message }) => !message ? null : (
  <div role="alert" className={`rounded-lg border p-3 text-sm ${message.ok ? 'border-emerald-300 bg-emerald-50 text-emerald-800' : 'border-red-300 bg-red-50 text-red-800'}`}>{message.text}</div>
);

export const Field = ({ label, children, s }) => (
  <label className="block text-sm">
    <span className={`mb-1 block ${s.muted}`}>{label}</span>
    {children}
  </label>
);

/** Table with a header row; `rows` are arrays of cell values (strings or nodes). Money columns are right-aligned; totals rows are emphasised. */
const NUMERIC_HEAD = /amount|debit|credit|balance|total|variance|gross|net|paye|ssnit|basic|expected|counted|^#$/i;
const isNumeric = (c) => typeof c === 'string' && /^-?\s*GH₵[\d,.]+$/.test(c.trim());
const isTotal = (r) => typeof r[0] === 'string' && /^(total|gross profit|net profit|profit to date)\b/i.test(r[0].trim());
export const Grid = ({ head, rows, empty = 'Nothing to show.' }) => (
  <div className="am-grid">
    <table>
      <thead><tr>{head.map((h, i) => <th key={i} className={NUMERIC_HEAD.test(h) ? 'num' : ''}>{h}</th>)}</tr></thead>
      <tbody>
        {rows.length === 0 && <tr><td colSpan={head.length} className="am-grid-empty">{empty}</td></tr>}
        {rows.map((r, i) => (
          <tr key={i} className={isTotal(r) ? 'is-total' : ''}>
            {r.map((c, j) => <td key={j} className={NUMERIC_HEAD.test(head[j] || '') || isNumeric(c) ? 'num' : ''}>{c}</td>)}
          </tr>
        ))}
      </tbody>
    </table>
  </div>
);

/** Headline figures above a statement. items: [{ label, value, tone: 'good' | 'bad' | undefined, note }] */
export const Kpis = ({ items }) => (
  <div className="am-kpis">
    {items.map((k) => (
      <div key={k.label} className="am-kpi">
        <span className="am-kpi-label">{k.label}</span>
        <strong className={`am-kpi-value${k.tone ? ` is-${k.tone}` : ''}`}>{k.value}</strong>
        {k.note && <span className="am-kpi-note">{k.note}</span>}
      </div>
    ))}
  </div>
);

/**
 * A financial statement card. sections: [{ heading, rows: [[label, amount]], total?: [label, amount], subtotal?: [label, amount] }],
 * grand: [label, amount, tone]. Account rows may pass { code, name } as the label.
 */
export const Statement = ({ title, caption, sections, grand, empty = 'No entries in this period.' }) => (
  <div className="am-stmt">
    <div className="am-stmt-head"><h3>{title}</h3>{caption && <span>{caption}</span>}</div>
    {sections.every((sec) => sec.rows.length === 0) && <p className="am-stmt-empty">{empty}</p>}
    {sections.map((sec) => (
      <div key={sec.heading} className="am-stmt-sec">
        <div className="am-stmt-h">{sec.heading}</div>
        {sec.rows.map(([label, amount], i) => (
          <div key={i} className="am-stmt-row">
            <span>{label && typeof label === 'object' ? <><span className="am-stmt-code">{label.code}</span>{label.name}</> : label}</span>
            <span className="num">{amount}</span>
          </div>
        ))}
        {sec.total && <div className="am-stmt-row is-total"><span>{sec.total[0]}</span><span className="num">{sec.total[1]}</span></div>}
        {sec.subtotal && <div className="am-stmt-row is-sub"><span>{sec.subtotal[0]}</span><span className="num">{sec.subtotal[1]}</span></div>}
      </div>
    ))}
    {grand && <div className={`am-stmt-grand${grand[2] ? ` is-${grand[2]}` : ''}`}><span>{grand[0]}</span><span className="num">{grand[1]}</span></div>}
  </div>
);

/** Trial balance as a statement card: accounts grouped by type, Debit and Credit columns, a totals band that says whether it balances. */
export const TrialCard = ({ groups, totals, caption, empty = 'No entries in this period.' }) => (
  <div className="am-stmt am-tb">
    <div className="am-stmt-head"><h3>Trial balance</h3>{caption && <span>{caption}</span>}</div>
    <div className="am-tb-row is-colhead"><span /><span className="num">Debit</span><span className="num">Credit</span></div>
    {groups.length === 0 && <p className="am-stmt-empty">{empty}</p>}
    {groups.map((g) => (
      <div key={g.heading} className="am-stmt-sec">
        <div className="am-stmt-h">{g.heading}</div>
        {g.rows.map((r) => (
          <div key={r.code} className="am-tb-row">
            <span><span className="am-stmt-code">{r.code}</span>{r.name}</span>
            <span className="num">{r.debit}</span>
            <span className="num">{r.credit}</span>
          </div>
        ))}
        <div className="am-tb-row is-total"><span>Total {g.heading.toLowerCase()}</span><span className="num">{g.debit}</span><span className="num">{g.credit}</span></div>
      </div>
    ))}
    <div className={`am-tb-grand ${totals.balanced ? 'is-good' : 'is-bad'}`}>
      <span>{totals.balanced ? 'Balanced' : 'OUT OF BALANCE'}</span>
      <span className="num">{totals.debit}</span><span className="num">{totals.credit}</span>
    </div>
  </div>
);

/** Print and Download PDF for whatever statements and tables are inside `targetRef`. */
export const ExportBar = ({ targetRef, title, subtitle }) => {
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState('');
  const synced = useLastSync();
  const blocks = () => {
    const b = collectBlocks(targetRef.current);
    if (!b.length) { setNote('Nothing to export on this page yet.'); return null; }
    setNote('');
    return b;
  };
  const print = () => { const b = blocks(); if (b && !printBlocks({ title, subtitle, blocks: b })) setNote('Allow pop-ups to print.'); };
  const csv = () => { const b = blocks(); if (b) downloadCsv({ title, subtitle, blocks: b }); };
  const pdf = async () => {
    const b = blocks();
    if (!b) return;
    setBusy(true);
    try { await downloadPdf({ title, subtitle, blocks: b }); } catch (e) { setNote(`Could not make the PDF: ${e?.message || e}`); } finally { setBusy(false); }
  };
  return (
    <div className="am-export">
      <button type="button" className="am-export-btn" onClick={print}><i className="fas fa-print" aria-hidden="true" /> Print</button>
      <button type="button" className="am-export-btn" onClick={pdf} disabled={busy}><i className="fas fa-file-pdf" aria-hidden="true" /> {busy ? 'Preparing…' : 'Download PDF'}</button>
      <button type="button" className="am-export-btn" onClick={csv}><i className="fas fa-file-excel" aria-hidden="true" /> Export Excel</button>
      {synced && <span className="am-live"><i /> Live · updated {synced.toLocaleTimeString('en-GB')}</span>}
      {note && <span className="am-export-note">{note}</span>}
    </div>
  );
};

/** Run an async action, showing a notice with the server's own message on failure. */
export const useAction = () => {
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState(null);
  const run = useCallback(async (fn, okText) => {
    setBusy(true); setMessage(null);
    try {
      const result = await fn();
      if (result?.error) throw result.error;
      if (okText) setMessage({ ok: true, text: typeof okText === 'function' ? okText(result) : okText });
      return result;
    } catch (e) {
      setMessage({ ok: false, text: e?.message || String(e) });
      return null;
    } finally { setBusy(false); }
  }, []);
  return { busy, message, setMessage, run };
};

/** Load once and reload on demand. */
// Every finance load refreshes itself every 30 seconds and whenever the tab comes back into view, so reports follow what is
// happening in the hotel without a manual reload. `lastSync` feeds the "Live" stamp.
const syncListeners = new Set();
let lastSync = null;
const markSynced = () => { lastSync = new Date(); syncListeners.forEach((f) => f(lastSync)); };
export const useLastSync = () => {
  const [t, setT] = useState(lastSync);
  useEffect(() => { syncListeners.add(setT); return () => syncListeners.delete(setT); }, []);
  return t;
};
export const useLoad = (loader, deps = []) => {
  const [data, setData] = useState(null);
  const [error, setError] = useState(null);
  const reload = useCallback(async () => {
    try { setData(await loader()); setError(null); markSynced(); } catch (e) { setError(e?.message || String(e)); }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);
  useEffect(() => { reload(); }, [reload]);
  useEffect(() => {
    const tick = () => { if (document.visibilityState === 'visible' && navigator.onLine !== false) reload(); };
    const id = setInterval(tick, 30000);
    document.addEventListener('visibilitychange', tick);
    return () => { clearInterval(id); document.removeEventListener('visibilitychange', tick); };
  }, [reload]);
  return [data, reload, error];
};

export const names = async () => {
  const { data } = await supabase.from('user_profiles').select('user_id, full_name');
  return Object.fromEntries((data || []).map((p) => [p.user_id, p.full_name]));
};

// Full class names (not built from strings) so Tailwind keeps them. Same look as the main dashboard's stat cards.
const COLORS = {
  blue: { card: 'from-blue-500/80 to-blue-700/80 border-blue-500/30 hover:shadow-blue-500/40', glow: 'from-blue-600 to-blue-600', icon: 'bg-blue-500/30 text-blue-400', label: 'text-blue-100', sub: 'text-blue-200' },
  purple: { card: 'from-purple-500/80 to-purple-700/80 border-purple-500/30 hover:shadow-purple-500/40', glow: 'from-purple-600 to-purple-600', icon: 'bg-purple-500/30 text-purple-400', label: 'text-purple-100', sub: 'text-purple-200' },
  amber: { card: 'from-amber-500/80 to-amber-700/80 border-amber-500/30 hover:shadow-amber-500/40', glow: 'from-amber-600 to-amber-600', icon: 'bg-amber-500/30 text-amber-400', label: 'text-amber-100', sub: 'text-amber-200' },
  cyan: { card: 'from-cyan-500/80 to-cyan-700/80 border-cyan-500/30 hover:shadow-cyan-500/40', glow: 'from-cyan-600 to-cyan-600', icon: 'bg-cyan-500/30 text-cyan-400', label: 'text-cyan-100', sub: 'text-cyan-200' },
  green: { card: 'from-green-500/80 to-green-700/80 border-green-500/30 hover:shadow-green-500/40', glow: 'from-green-600 to-green-600', icon: 'bg-green-500/30 text-green-400', label: 'text-green-100', sub: 'text-green-200' },
  red: { card: 'from-red-500/80 to-red-700/80 border-red-500/30 hover:shadow-red-500/40', glow: 'from-red-600 to-red-600', icon: 'bg-red-500/30 text-red-400', label: 'text-red-100', sub: 'text-red-200' },
};

export const StatCard = ({ color, icon, label, value, sub }) => {
  const c = COLORS[color];
  return (
    <div className={`am-statcolor bg-gradient-to-br ${c.card} backdrop-blur-lg rounded-xl p-6 shadow-custom border relative overflow-hidden group hover:shadow-lg transition-all duration-300`}>
      <div className={`absolute -inset-0.5 bg-gradient-to-r ${c.glow} rounded-xl opacity-0 group-hover:opacity-50 blur-xl transition-all duration-500`}></div>
      <div className="relative z-10 flex flex-col items-center justify-center text-center">
        <div className={`${c.icon} p-3 rounded-full h-12 w-12 flex items-center justify-center mb-2`}>
          <i className={`fas ${icon} text-xl`}></i>
        </div>
        <h3 className={`text-sm font-medium ${c.label}`}>{label}</h3>
        <p className="text-3xl font-bold text-white mt-1">{value}</p>
        {sub && <span className={`text-xs ${c.sub} mt-1`}>{sub}</span>}
      </div>
    </div>
  );
};

export const Section = ({ s, icon, title, children }) => (
  <div className={`${s.dark ? 'bg-slate-800/80 border-slate-700' : 'bg-white/80 border-gray-200'} backdrop-blur-md rounded-xl p-6 shadow-lg border`}>
    <h3 className={`text-xl font-semibold ${s.dark ? 'text-white' : 'text-gray-800'} mb-4 flex items-center`}>
      <i className={`fas ${icon} mr-2 ${s.dark ? 'text-blue-400' : 'text-blue-500'}`}></i>
      {title}
    </h3>
    {children}
  </div>
);
