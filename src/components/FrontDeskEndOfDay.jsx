import React, { useCallback, useEffect, useState } from 'react';
import { FaLock, FaUnlock, FaMoon, FaPrint } from 'react-icons/fa';
import toast from 'react-hot-toast';
import supabase from '../supabaseClient';
import { useTheme } from '../context/ThemeContext';
import { useUser } from '../context/UserContext';
import useMyFrontDeskDay from '../hooks/useMyFrontDeskDay';
import { accraDate } from '../hooks/useMyDay';
import FrontDeskDayPayments from './FrontDeskDayPayments';
import { printEndOfDay } from '../utils/endOfDayPrint';

const PAY_DEPT = { rooms: 'Rooms', deposit: 'Deposit', services: 'Services' };

const money = (n) => `₵${(Number(n) || 0).toFixed(2)}`;
const METHOD_LABEL = { cash: 'Cash', card: 'Card', mobile_money: 'Mobile money', bank: 'Bank', room_charge: 'Room charge' };
const label = (m) => METHOD_LABEL[m] || String(m).replace('_', ' ');

// "Close my day": each receptionist closes only their own day. At 12:00 AM Ghana time every day closes by itself.
// Managers see everyone's closes and can reopen a day (with a reason, which is logged). Same flow as the bar's End of Day.
const FrontDeskEndOfDay = ({ onChanged }) => {
  const { theme } = useTheme();
  const { currentUser } = useUser();
  const dark = theme === 'dark';
  const { summary, reload, sweep } = useMyFrontDeskDay();
  const [counted, setCounted] = useState('');
  const [notes, setNotes] = useState('');
  const [busy, setBusy] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [closes, setCloses] = useState([]);
  const [log, setLog] = useState([]);
  const [viewing, setViewing] = useState(null);
  const isManager = ['admin', 'administrator', 'manager'].includes(currentUser?.role);
  const canSeeAll = isManager || currentUser?.role === 'accountant';

  const loadAll = useCallback(async () => {
    if (!canSeeAll) return;
    const since = new Date(Date.now() - 7 * 86400000).toISOString().slice(0, 10);
    const [{ data: c }, { data: l }] = await Promise.all([
      supabase.from('frontdesk_closes').select('*').gte('business_date', since).order('business_date', { ascending: false }).order('user_name'),
      supabase.from('frontdesk_close_log').select('*').order('at', { ascending: false }).limit(15),
    ]);
    setCloses(c || []); setLog(l || []);
  }, [canSeeAll]);
  useEffect(() => { loadAll(); }, [loadAll, summary?.closed]);

  // One slip for a receptionist's day: totals, cash and every payment they took.
  const printDay = async (s) => {
    const { data, error } = await supabase.rpc('frontdesk_day_payments', { p_date: s.business_date, p_user: s.user_id || null });
    if (error) toast.error(error.message);
    const rows = data || [];
    const methods = s.by_method || {};
    if (!printEndOfDay({
      title: 'Front desk End of Day', person: s.user_name || currentUser?.fullName, personLabel: 'Receptionist', date: s.business_date,
      kpis: [['Collected', money(s.gross_total)], ['Payments', s.payments_count], ['Check-ins', s.check_ins], ['Check-outs', s.check_outs], ['Still in house past check-out', s.departures_due]],
      methods, counted: s.cash_counted ?? null, overShort: s.over_short ?? null, notes: s.notes || '',
      closedLabel: s.closed || s.close_type ? (s.close_type === 'auto' ? 'Closed at midnight' : 'Closed') : 'Not closed yet',
      preparedBy: currentUser?.fullName,
      table: { title: 'Payments', head: ['Time', 'For', 'Guest / payer', 'Method', 'Reference', 'Amount'], right: [5],
        body: rows.map((r) => [new Date(r.at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }), PAY_DEPT[r.department] || r.department, r.payer || '', label(r.method), r.reference || '', money(r.amount)]) },
    })) toast.error('Could not open the print dialog');
  };

  const close = async () => {
    setBusy(true);
    const { error } = await supabase.rpc('close_my_frontdesk_day', { p_cash_counted: counted === '' ? null : Number(counted), p_notes: notes.trim() || null });
    setBusy(false); setConfirming(false);
    if (error) { toast.error(error.message); return; }
    toast.success('Your day is closed');
    setCounted(''); setNotes('');
    await reload(); loadAll(); onChanged?.();
  };

  const reopen = async (row) => {
    const reason = window.prompt(`Reopen ${row.user_name || 'this receptionist'}'s ${row.business_date}? Give a reason (it is logged):`);
    if (!reason) return;
    const { error } = await supabase.rpc('reopen_frontdesk_day', { p_date: row.business_date, p_user: row.user_id, p_reason: reason });
    if (error) { toast.error(error.message); return; }
    toast.success('Day reopened');
    await sweep(); loadAll(); onChanged?.();
  };

  const card = `rounded-xl shadow-sm p-4 sm:p-5 ${dark ? 'bg-gray-800 text-gray-100' : 'bg-white text-gray-900'}`;
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const field = `rounded-lg border px-3 py-2 text-sm ${dark ? 'bg-gray-700 border-gray-600 text-white' : 'bg-gray-50 border-gray-300'}`;
  const th = `px-3 py-2 text-left text-xs uppercase tracking-wider ${muted}`;
  const cash = Number(summary?.by_method?.cash) || 0;
  const diff = counted === '' ? null : Number(counted) - cash;

  return (
    <div className="mt-4 space-y-4">
      <div className={card}>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h2 className="text-lg font-bold flex items-center"><FaMoon className="mr-2" /> My day — {summary?.business_date || accraDate()}</h2>
          <span className="flex items-center gap-3">
            <span className={`text-xs ${muted}`}>All days close automatically at 12:00 AM (Ghana time).</span>
            <button type="button" disabled={!summary} onClick={() => printDay({ ...summary, notes: summary?.closed ? '' : notes, cash_counted: counted === '' ? null : Number(counted) })} className="px-3 py-1.5 rounded-lg border text-sm inline-flex items-center disabled:opacity-50"><FaPrint className="mr-2" /> Print</button>
          </span>
        </div>
        <p className={`text-sm mt-1 ${muted}`}>Receptionist: <strong>{summary?.user_name || currentUser?.fullName || '—'}</strong>. Only the payments you took are counted and closed.</p>

        {summary && (
          <div className="mt-4 grid grid-cols-2 sm:grid-cols-4 gap-3">
            <div><div className={`text-xs ${muted}`}>Collected</div><div className="text-xl font-bold">{money(summary.gross_total)}</div><div className={`text-xs ${muted}`}>{summary.payments_count} payments</div></div>
            {Object.entries(summary.by_method || {}).map(([m, v]) => (
              <div key={m}><div className={`text-xs ${muted}`}>{label(m)}</div><div className="text-xl font-bold">{money(v)}</div></div>
            ))}
            <div><div className={`text-xs ${muted}`}>Check-ins</div><div className="text-xl font-bold">{summary.check_ins}</div></div>
            <div><div className={`text-xs ${muted}`}>Check-outs</div><div className="text-xl font-bold">{summary.check_outs}</div></div>
            <div><div className={`text-xs ${muted}`}>In house</div><div className="text-xl font-bold">{summary.in_house}</div></div>
            <div><div className={`text-xs ${muted}`}>Arrivals waiting</div><div className="text-xl font-bold">{summary.arrivals_pending}</div></div>
            <div><div className={`text-xs ${muted}`}>Still in house past check-out</div><div className="text-xl font-bold">{summary.departures_due}</div><div className={`text-xs ${muted}`}>carry over</div></div>
          </div>
        )}

        {summary?.closed ? (
          <p className="mt-4 text-sm flex items-center text-green-600"><FaLock className="mr-2" /> You have closed your day. No more payments can be recorded until a manager reopens it.</p>
        ) : (
          <div className="mt-4 space-y-3">
            <div className="flex flex-wrap items-end gap-3">
              <label className="text-sm">
                <span className={`block text-xs mb-1 ${muted}`}>Cash in hand (optional)</span>
                <input type="number" min="0" step="0.01" value={counted} onChange={(e) => setCounted(e.target.value)} className={`${field} w-40`} placeholder={cash.toFixed(2)} />
              </label>
              {diff !== null && Number.isFinite(diff) && (
                <span className={`text-sm font-medium ${Math.abs(diff) < 0.005 ? 'text-green-600' : diff < 0 ? 'text-red-600' : 'text-amber-600'}`}>
                  {Math.abs(diff) < 0.005 ? 'Cash balances' : diff < 0 ? `Short ${money(-diff)}` : `Over ${money(diff)}`}
                </span>
              )}
              {!confirming ? (
                <button type="button" onClick={() => setConfirming(true)} disabled={!summary} className="px-4 py-2 rounded-lg bg-blue-600 hover:bg-blue-700 text-white font-medium disabled:opacity-50">Close my day</button>
              ) : (
                <span className="flex items-center gap-2 text-sm">
                  Close for good today?
                  <button type="button" onClick={close} disabled={busy} className="px-3 py-2 rounded-lg bg-red-600 hover:bg-red-700 text-white font-medium disabled:opacity-50">{busy ? 'Closing…' : 'Yes, close'}</button>
                  <button type="button" onClick={() => setConfirming(false)} className="px-3 py-2 rounded-lg border">Cancel</button>
                </span>
              )}
            </div>
            <label className="block text-sm">
              <span className={`block text-xs mb-1 ${muted}`}>Handover notes for the next shift and management (optional)</span>
              <textarea rows={2} value={notes} onChange={(e) => setNotes(e.target.value)} className={`${field} w-full`} placeholder="e.g. Room 12 guest will pay tomorrow" />
            </label>
          </div>
        )}
        {!summary?.closed && summary?.departures_due > 0 && <p className={`text-xs mt-2 ${muted}`}>{summary.departures_due} guest(s) are past their check-out date and still in house. They stay open for tomorrow.</p>}
      </div>

      <div className={card}>
        <h3 className="font-bold mb-3">My payments — {summary?.business_date || accraDate()}</h3>
        <FrontDeskDayPayments date={summary?.business_date || accraDate()} userId={summary?.user_id} dark={dark} reloadKey={`${summary?.payments_count}-${summary?.closed}`} />
      </div>

      {canSeeAll && (
        <div className={card}>
          <h3 className="font-bold mb-2">Front desk closes — last 7 days</h3>
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead><tr><th className={th}>Date</th><th className={th}>Receptionist</th><th className={th}>Collected</th><th className={th}>Cash</th><th className={th}>Counted</th><th className={th}>Over / short</th><th className={th}>Check-ins / outs</th><th className={th}>Handover</th><th className={th}>How</th><th className={th} /></tr></thead>
              <tbody>
                {closes.length === 0 && <tr><td colSpan={10} className={`px-3 py-4 ${muted}`}>No closes yet.</td></tr>}
                {closes.map((r) => (
                  <tr key={r.id} className={`border-t ${dark ? 'border-gray-700' : 'border-gray-100'}`}>
                    <td className="px-3 py-2">{r.business_date}</td>
                    <td className="px-3 py-2">{r.user_name || '—'}</td>
                    <td className="px-3 py-2">{money(r.gross_total)}</td>
                    <td className="px-3 py-2">{money(r.by_method?.cash)}</td>
                    <td className="px-3 py-2">{r.cash_counted == null ? '—' : money(r.cash_counted)}</td>
                    <td className={`px-3 py-2 ${r.over_short < 0 ? 'text-red-600' : ''}`}>{r.over_short == null ? '—' : money(r.over_short)}</td>
                    <td className="px-3 py-2">{r.check_ins} / {r.check_outs}</td>
                    <td className="px-3 py-2 max-w-[220px] truncate" title={r.notes || ''}>{r.notes || '—'}</td>
                    <td className="px-3 py-2">{r.close_type === 'auto' ? 'Midnight' : 'Manual'}</td>
                    <td className="px-3 py-2 whitespace-nowrap"><button type="button" onClick={() => setViewing(viewing?.id === r.id ? null : r)} className="text-blue-600 hover:underline mr-3">{viewing?.id === r.id ? 'Hide payments' : 'Payments'}</button><button type="button" onClick={() => printDay({ ...r, closed: true })} className="text-blue-600 hover:underline mr-3 inline-flex items-center"><FaPrint className="mr-1" size={11} /> Print</button>{isManager && <button type="button" onClick={() => reopen(r)} className="text-blue-600 hover:underline inline-flex items-center"><FaUnlock className="mr-1" size={11} /> Reopen</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {viewing && (
            <div className="mt-4">
              <h4 className="font-semibold mb-2">{viewing.user_name || 'Receptionist'} — payments on {viewing.business_date}</h4>
              <FrontDeskDayPayments date={viewing.business_date} userId={viewing.user_id} dark={dark} />
            </div>
          )}
          {log.length > 0 && (
            <details className="mt-4">
              <summary className={`cursor-pointer text-sm ${muted}`}>Audit log</summary>
              <ul className="mt-2 text-xs space-y-1">
                {log.map((l) => (
                  <li key={l.id} className={muted}>{new Date(l.at).toLocaleString()} · {l.business_date} · {l.action}{l.reason ? ` — ${l.reason}` : ''}</li>
                ))}
              </ul>
            </details>
          )}
        </div>
      )}
    </div>
  );
};

export default FrontDeskEndOfDay;
