import React, { useCallback, useEffect, useState } from 'react';
import { FaLock, FaUnlock, FaMoon, FaPrint } from 'react-icons/fa';
import toast from 'react-hot-toast';
import supabase from '../../supabaseClient';
import { useTheme } from '../../context/ThemeContext';
import { useUser } from '../../context/UserContext';
import useMyDay, { accraDate } from '../../hooks/useMyDay';
import StockSheetPanel from './StockSheetPanel';
import DayOrders from './DayOrders';
import { mealOf, mealLabel, mealTotals } from '../../utils/mealPeriod';
import { adjustmentTotals } from '../../utils/orderAdjustment';
import { printEndOfDay } from '../../utils/endOfDayPrint';
import { DateField } from '../ui/DateField';

const money = (n) => `₵${(Number(n) || 0).toFixed(2)}`;
const METHOD_LABEL = { cash: 'Cash', card: 'Card', room_charge: 'Room charge', momo: 'Mobile money', unknown: 'Other' };
const label = (m) => METHOD_LABEL[m] || String(m).replace('_', ' ');

// "Close my day": each waiter closes only their own sales. At 12:00 AM Ghana time every waiter's day closes by itself.
// Managers see everyone's closes and can reopen a day (with a reason, which is logged).
const EndOfDayPanel = ({ onChanged }) => {
  const { theme } = useTheme();
  const { currentUser } = useUser();
  const dark = theme === 'dark';
  const { summary, reload, sweep } = useMyDay();
  const [counted, setCounted] = useState('');
  const [busy, setBusy] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [closes, setCloses] = useState([]);
  const [log, setLog] = useState([]);
  const [closeDate, setCloseDate] = useState('');
  const [viewing, setViewing] = useState(null);   // a waiter's close whose orders a manager is looking at
  const isManager = ['admin', 'administrator', 'manager'].includes(currentUser?.role);
  const canSeeAll = isManager || ['fb_manager', 'accountant'].includes(currentUser?.role);

  const loadAll = useCallback(async () => {
    if (!canSeeAll) return;
    const since = new Date(Date.now() - 7 * 86400000).toISOString().slice(0, 10);
    const [{ data: c }, { data: l }] = await Promise.all([
      supabase.from('waiter_day_closes').select('*').gte('business_date', since).order('business_date', { ascending: false }).order('server_name'),
      supabase.from('day_close_log').select('*').order('at', { ascending: false }).limit(15),
    ]);
    setCloses(c || []); setLog(l || []);
  }, [canSeeAll]);
  useEffect(() => { loadAll(); }, [loadAll, summary?.closed]);

  // One slip for a waiter's day: sales, cash and every order taken.
  const printDay = async (s) => {
    const { data, error } = await supabase.rpc('waiter_day_orders', { p_date: s.business_date, p_server: s.server_id || null });
    if (error) toast.error(error.message);
    const orders = (data || []).filter((o) => o.status !== 'cancelled');
    if (!printEndOfDay({
      title: 'Bar & Restaurant End of Day', person: s.server_name || currentUser?.fullName, personLabel: 'Waiter', date: s.business_date,
      kpis: [['Sales', money(s.gross_total)], ['Orders', s.orders_count ?? orders.length], ['Bar', money(s.bar_total)], ['Kitchen', money(s.kitchen_total)], ['Still open', `${money(s.open_amount)} (${s.open_orders || 0})`], ...mealTotals(orders).map((m) => [m.label, `${money(m.amount)} (${m.orders})`]), ...(() => { const a = adjustmentTotals(orders); return a.discount > 0 || a.complimentary > 0 ? [['Discounts given', `${money(a.discount)} (${a.discountOrders})`], ['Complimentary', `${money(a.complimentary)} (${a.complimentaryOrders})`]] : []; })()],
      methods: s.by_method || {}, counted: s.cash_counted ?? null, overShort: s.over_short ?? null,
      closedLabel: s.closed || s.close_type ? (s.close_type === 'auto' ? 'Closed at midnight' : 'Closed') : 'Not closed yet',
      preparedBy: currentUser?.fullName,
      table: { title: 'Orders', head: ['Time', 'Meal', 'Order', 'For', 'Items', 'Payment', 'Status', 'Amount'], right: [7],
        body: orders.map((o) => [new Date(o.at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }), mealLabel(mealOf(o.at)) || '', String(o.ref || o.id || '').slice(0, 8).toUpperCase(),
          o.room_number ? `Room ${o.room_number}` : o.table_number ? `Table ${o.table_number}` : String(o.order_type || 'order').replace('-', ' '),
          (o.items || []).map((i) => `${i.quantity}× ${i.name}`).join(', '), label(o.payment_method), o.open ? 'Open' : o.status, money(o.total)]) },
    })) toast.error('Could not open the print dialog');
  };

  const close = async () => {
    setBusy(true);
    const arg = counted === '' ? null : Number(counted);
    const { error } = await supabase.rpc('close_my_day', { p_cash_counted: arg });
    setBusy(false); setConfirming(false);
    if (error) { toast.error(error.message); return; }
    toast.success('Your day is closed');
    setCounted('');
    await reload(); loadAll(); onChanged?.();
  };

  const reopen = async (row) => {
    const reason = window.prompt(`Reopen ${row.server_name || 'this waiter'}'s ${row.business_date}? Give a reason (it is logged):`);
    if (!reason) return;
    const { error } = await supabase.rpc('reopen_day', { p_date: row.business_date, p_server: row.server_id, p_reason: reason });
    if (error) { toast.error(error.message); return; }
    toast.success('Day reopened');
    await sweep(); loadAll(); onChanged?.();
  };

  // After a reopen the day stays open until a manager closes it again; this recounts it from the orders as they are now.
  const closeOpenDay = async () => {
    if (!closeDate) { toast.error('Pick the day to close'); return; }
    if (!window.confirm(`Close ${closeDate} now? Every waiter's sales for that day are recounted from their orders as they are today.`)) return;
    const { data, error } = await supabase.rpc('close_day', { p_date: closeDate });
    if (error) { toast.error(error.message); return; }
    toast.success(data === 0 ? 'That day was already closed' : `Day closed (${data} waiter close${data === 1 ? '' : 's'} added)`);
    await sweep(); loadAll(); onChanged?.();
  };

  const card = `rounded-xl shadow-sm p-4 sm:p-5 ${dark ? 'bg-gray-800 text-gray-100' : 'bg-white text-gray-900'}`;
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const field = `rounded-lg border px-3 py-2 text-sm w-40 ${dark ? 'bg-gray-700 border-gray-600 text-white' : 'bg-gray-50 border-gray-300'}`;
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
            <button type="button" disabled={!summary} onClick={() => printDay({ ...summary, cash_counted: counted === '' ? null : Number(counted) })} className="px-3 py-1.5 rounded-lg border text-sm inline-flex items-center disabled:opacity-50"><FaPrint className="mr-2" /> Print</button>
          </span>
        </div>
        <p className={`text-sm mt-1 ${muted}`}>Waiter: <strong>{summary?.server_name || currentUser?.fullName || '—'}</strong>. Only your own sales are counted and closed.</p>

        {summary && (
          <div className="mt-4 grid grid-cols-2 sm:grid-cols-4 gap-3">
            <div><div className={`text-xs ${muted}`}>Sales</div><div className="text-xl font-bold">{money(summary.gross_total)}</div><div className={`text-xs ${muted}`}>{summary.orders_count} orders</div></div>
            {Object.entries(summary.by_method || {}).map(([m, v]) => (
              <div key={m}><div className={`text-xs ${muted}`}>{label(m)}</div><div className="text-xl font-bold">{money(v)}</div></div>
            ))}
            <div><div className={`text-xs ${muted}`}>Bar</div><div className="text-xl font-bold">{money(summary.bar_total)}</div></div>
            <div><div className={`text-xs ${muted}`}>Kitchen</div><div className="text-xl font-bold">{money(summary.kitchen_total)}</div>{summary.kitchen_unserved > 0 && <div className="text-xs text-red-600">{summary.kitchen_unserved} not yet served</div>}</div>
            <div><div className={`text-xs ${muted}`}>Still open</div><div className="text-xl font-bold">{money(summary.open_amount)}</div><div className={`text-xs ${muted}`}>{summary.open_orders} carry over</div></div>
          </div>
        )}

        {summary?.closed ? (
          <p className="mt-4 text-sm flex items-center text-green-600"><FaLock className="mr-2" /> You have closed your day. No more sales can be added until a manager reopens it.</p>
        ) : (
          <div className="mt-4 flex flex-wrap items-end gap-3">
            <label className="text-sm">
              <span className={`block text-xs mb-1 ${muted}`}>Cash in hand (optional)</span>
              <input type="number" min="0" step="0.01" value={counted} onChange={(e) => setCounted(e.target.value)} className={field} placeholder={cash.toFixed(2)} />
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
        )}
        {!summary?.closed && summary?.open_orders > 0 && <p className={`text-xs mt-2 ${muted}`}>{summary.open_orders} unpaid order(s) will carry over to tomorrow and stay open.</p>}
      </div>

      <div className={card}>
        <h3 className="font-bold mb-3">My orders — {summary?.business_date || accraDate()}</h3>
        <DayOrders date={summary?.business_date || accraDate()} serverId={summary?.server_id} dark={dark} reloadKey={`${summary?.orders_count}-${summary?.open_orders}-${summary?.closed}`} />
      </div>

      <StockSheetPanel dark={dark} />

      {canSeeAll && (
        <div className={card}>
          <h3 className="font-bold mb-2">Waiter closes — last 7 days</h3>
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead><tr><th className={th}>Date</th><th className={th}>Waiter</th><th className={th}>Sales</th><th className={th}>Bar</th><th className={th}>Kitchen</th><th className={th}>Cash</th><th className={th}>Counted</th><th className={th}>Over / short</th><th className={th}>Carried over</th><th className={th}>How</th><th className={th} /></tr></thead>
              <tbody>
                {closes.length === 0 && <tr><td colSpan={11} className={`px-3 py-4 ${muted}`}>No closes yet.</td></tr>}
                {closes.map((r) => (
                  <tr key={r.id} className={`border-t ${dark ? 'border-gray-700' : 'border-gray-100'}`}>
                    <td className="px-3 py-2">{r.business_date}</td>
                    <td className="px-3 py-2">{r.server_name || '—'}</td>
                    <td className="px-3 py-2">{money(r.gross_total)}</td>
                    <td className="px-3 py-2">{money(r.bar_total)}</td>
                    <td className="px-3 py-2">{money(r.kitchen_total)}{r.kitchen_unserved > 0 ? ` (${r.kitchen_unserved} unserved)` : ''}</td>
                    <td className="px-3 py-2">{money(r.by_method?.cash)}</td>
                    <td className="px-3 py-2">{r.cash_counted == null ? '—' : money(r.cash_counted)}</td>
                    <td className={`px-3 py-2 ${r.over_short < 0 ? 'text-red-600' : ''}`}>{r.over_short == null ? '—' : money(r.over_short)}</td>
                    <td className="px-3 py-2">{r.open_orders ? `${r.open_orders} · ${money(r.open_amount)}` : '—'}</td>
                    <td className="px-3 py-2">{r.close_type === 'auto' ? 'Midnight' : 'Manual'}</td>
                    <td className="px-3 py-2"><button type="button" onClick={() => setViewing(viewing?.id === r.id ? null : r)} className="text-blue-600 hover:underline mr-3">{viewing?.id === r.id ? 'Hide orders' : 'Orders'}</button><button type="button" onClick={() => printDay({ ...r, closed: true })} className="text-blue-600 hover:underline mr-3 inline-flex items-center"><FaPrint className="mr-1" size={11} /> Print</button>{isManager && <button type="button" onClick={() => reopen(r)} className="text-blue-600 hover:underline inline-flex items-center"><FaUnlock className="mr-1" size={11} /> Reopen</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {isManager && (
            <div className="mt-4 flex flex-wrap items-end gap-3">
              <div>
                <div className={`text-xs ${muted}`}>Close a reopened day</div>
                <DateField value={closeDate} max={accraDate()} onChange={(e) => setCloseDate(e.target.value)} placeholder="Pick the day" className={`px-3 py-2 rounded-lg w-44 ${dark ? 'bg-gray-700 text-white' : 'bg-gray-100 text-gray-900'}`} />
              </div>
              <button type="button" onClick={closeOpenDay} disabled={!closeDate} className={`px-4 py-2 rounded-lg text-white ${closeDate ? 'bg-blue-600 hover:bg-blue-700' : 'bg-gray-500 cursor-not-allowed'}`}>Close this day</button>
            </div>
          )}
          {viewing && (
            <div className="mt-4">
              <h4 className="font-semibold mb-2">{viewing.server_name || 'Waiter'} — orders on {viewing.business_date}</h4>
              <DayOrders date={viewing.business_date} serverId={viewing.server_id} dark={dark} />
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

export default EndOfDayPanel;
