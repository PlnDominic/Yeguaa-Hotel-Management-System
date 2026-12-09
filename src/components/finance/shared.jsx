import React, { useCallback, useEffect, useState } from 'react';
import { useTheme } from '../../context/ThemeContext';
import { useUser } from '../../context/UserContext';
import supabase from '../../supabaseClient';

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
    card: dark ? 'bg-gray-800 border-gray-700 text-gray-100' : 'bg-white border-gray-200 text-gray-900',
    muted: dark ? 'text-gray-400' : 'text-gray-500',
    input: `w-full rounded-lg border px-3 py-2 text-sm ${dark ? 'bg-gray-900 border-gray-700 text-gray-100' : 'bg-white border-gray-300 text-gray-900'}`,
    primary: 'rounded-lg px-3 py-1.5 text-sm font-medium bg-orange-500 text-white hover:bg-orange-600 disabled:opacity-50',
    ghost: `rounded-lg px-3 py-1.5 text-sm font-medium border ${dark ? 'border-gray-600 hover:bg-gray-700' : 'border-gray-300 hover:bg-gray-100'}`,
    rule: dark ? '#3A3A3C' : '#E5E5E5'
  };
};

export const Tabs = ({ tabs, value, onChange, s }) => (
  <div className="flex flex-wrap gap-2 border-b pb-2" style={{ borderColor: s.rule }}>
    {tabs.map(([id, label]) => (
      <button key={id} type="button" onClick={() => onChange(id)}
        className={`rounded-lg px-3 py-1.5 text-sm font-medium ${value === id ? 'bg-orange-500 text-white' : s.ghost}`}>{label}</button>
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

/** Table with a header row; `rows` are arrays of cell values (strings or nodes). */
export const Grid = ({ head, rows, s, empty = 'Nothing to show.' }) => (
  <div className={`overflow-x-auto rounded-xl border ${s.card}`}>
    <table className="min-w-full text-sm">
      <thead><tr className={s.muted}>{head.map((h, i) => <th key={i} className={`px-3 py-2 text-left font-medium ${/amount|debit|credit|balance|total|^#$/i.test(h) ? 'text-right' : ''}`}>{h}</th>)}</tr></thead>
      <tbody>
        {rows.length === 0 && <tr><td colSpan={head.length} className={`px-3 py-6 text-center ${s.muted}`}>{empty}</td></tr>}
        {rows.map((r, i) => (
          <tr key={i} className="border-t" style={{ borderColor: s.rule }}>
            {r.map((c, j) => <td key={j} className={`px-3 py-2 ${/amount|debit|credit|balance|total/i.test(head[j] || '') ? 'text-right tabular-nums' : ''}`}>{c}</td>)}
          </tr>
        ))}
      </tbody>
    </table>
  </div>
);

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
export const useLoad = (loader, deps = []) => {
  const [data, setData] = useState(null);
  const [error, setError] = useState(null);
  const reload = useCallback(async () => {
    try { setData(await loader()); setError(null); } catch (e) { setError(e?.message || String(e)); }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);
  useEffect(() => { reload(); }, [reload]);
  return [data, reload, error];
};

export const names = async () => {
  const { data } = await supabase.from('user_profiles').select('user_id, full_name');
  return Object.fromEntries((data || []).map((p) => [p.user_id, p.full_name]));
};
