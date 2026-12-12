import React, { useCallback, useEffect, useState } from 'react';
import toast from 'react-hot-toast';
import supabase from '../../supabaseClient';
import { useTheme } from '../../context/ThemeContext';
import { accraDate } from '../../hooks/useMyDay';

const money = (n) => `₵${(Number(n) || 0).toFixed(2)}`;
const NEXT = { pending: ['preparing', 'Start cooking'], preparing: ['ready', 'Mark ready'], ready: ['delivered', 'Delivered'] };
const COLUMNS = [['pending', 'New'], ['preparing', 'Cooking'], ['ready', 'Ready to serve']];

/** Kitchen tickets, grouped by status, with the waiter's name on each, plus the day's report per waiter and per cook. */
const KitchenPage = ({ canReport }) => {
  const { theme } = useTheme();
  const dark = theme === 'dark';
  const [tickets, setTickets] = useState([]);
  const [busyId, setBusyId] = useState(null);
  const [date, setDate] = useState(accraDate());
  const [report, setReport] = useState(null);

  const load = useCallback(async () => {
    const { data, error } = await supabase.rpc('kitchen_queue');
    if (error) { toast.error(error.message); return; }
    setTickets(data || []);
  }, []);
  const loadReport = useCallback(async () => {
    if (!canReport) return;
    const { data, error } = await supabase.rpc('kitchen_day_report', { p_date: date });
    if (error) { toast.error(error.message); return; }
    setReport(data);
  }, [canReport, date]);

  useEffect(() => { load(); const t = setInterval(load, 15000); return () => clearInterval(t); }, [load]);
  useEffect(() => { loadReport(); }, [loadReport]);

  const advance = async (t) => {
    setBusyId(t.item_id);
    const { error } = await supabase.rpc('kitchen_advance', { p_item: t.item_id, p_status: NEXT[t.status][0] });
    setBusyId(null);
    if (error) { toast.error(error.message); return; }
    await load(); loadReport();
  };

  const card = `rounded-xl shadow-sm p-4 ${dark ? 'bg-gray-800 text-gray-100' : 'bg-white text-gray-900'}`;
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const th = `px-3 py-2 text-left text-xs uppercase tracking-wider ${muted}`;

  return (
    <div className="mt-4 space-y-4">
      <div className="grid gap-4 md:grid-cols-3">
        {COLUMNS.map(([status, title]) => {
          const list = tickets.filter((t) => t.status === status);
          return (
            <div key={status} className={card}>
              <h3 className="font-bold mb-3">{title} <span className={`text-sm font-normal ${muted}`}>({list.length})</span></h3>
              <div className="space-y-3">
                {list.length === 0 && <p className={`text-sm ${muted}`}>Nothing here.</p>}
                {list.map((t) => (
                  <div key={t.item_id} className={`rounded-lg border p-3 ${dark ? 'border-gray-700' : 'border-gray-200'} ${Number(t.minutes_waiting) > 20 ? 'ring-1 ring-red-400' : ''}`}>
                    <div className="flex justify-between gap-2">
                      <div className="font-semibold">{t.quantity} × {t.name}</div>
                      <div className={`text-xs ${muted}`}>#{t.order_ref}</div>
                    </div>
                    <div className={`text-xs mt-1 ${muted}`}>
                      Waiter: <strong>{t.waiter_name || '—'}</strong>{t.room_number ? ` · Room ${t.room_number}` : ''} · {t.minutes_waiting} min ago
                      {t.prepared_by_name ? ` · Cook: ${t.prepared_by_name}` : ''}
                    </div>
                    {t.note && <div className="text-sm mt-1 text-amber-600">Note: {t.note}</div>}
                    <button type="button" disabled={busyId === t.item_id} onClick={() => advance(t)}
                      className="mt-2 px-3 py-1.5 rounded-lg bg-blue-600 hover:bg-blue-700 text-white text-sm disabled:opacity-50">{NEXT[t.status][1]}</button>
                  </div>
                ))}
              </div>
            </div>
          );
        })}
      </div>
      <p className={`text-xs ${muted}`}>Cooking steps are for kitchen staff. A waiter can mark their own ready tickets Delivered. The list refreshes every 15 seconds.</p>

      {canReport && (
        <div className={card}>
          <div className="flex flex-wrap items-center justify-between gap-2 mb-3">
            <h3 className="font-bold">Kitchen day report</h3>
            <input type="date" value={date} onChange={(e) => setDate(e.target.value)} className={`rounded-lg border px-3 py-1.5 text-sm ${dark ? 'bg-gray-700 border-gray-600' : 'bg-gray-50 border-gray-300'}`} />
          </div>
          {report && (
            <>
              <p className="text-sm mb-3">{report.totals.tickets} tickets · {report.totals.items} items · {money(report.totals.value)} · {report.totals.unserved} not yet served</p>
              <div className="grid gap-4 md:grid-cols-2 overflow-x-auto">
                <table className="w-full text-sm">
                  <thead><tr><th className={th}>Waiter</th><th className={th}>Tickets</th><th className={th}>Items</th><th className={th}>Kitchen sales</th><th className={th}>Unserved</th><th className={th}>Day</th></tr></thead>
                  <tbody>
                    {report.waiters.length === 0 && <tr><td colSpan={6} className={`px-3 py-3 ${muted}`}>No kitchen sales.</td></tr>}
                    {report.waiters.map((w) => (
                      <tr key={w.waiter_id} className={`border-t ${dark ? 'border-gray-700' : 'border-gray-100'}`}>
                        <td className="px-3 py-2">{w.waiter_name}</td><td className="px-3 py-2">{w.tickets}</td><td className="px-3 py-2">{w.items}</td>
                        <td className="px-3 py-2">{money(w.value)}</td><td className={`px-3 py-2 ${w.unserved ? 'text-red-600' : ''}`}>{w.unserved}</td>
                        <td className="px-3 py-2">{w.closed ? 'Closed' : 'Open'}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
                <table className="w-full text-sm">
                  <thead><tr><th className={th}>Cook</th><th className={th}>Items cooked</th><th className={th}>Avg minutes to ready</th></tr></thead>
                  <tbody>
                    {report.cooks.length === 0 && <tr><td colSpan={3} className={`px-3 py-3 ${muted}`}>Nothing cooked.</td></tr>}
                    {report.cooks.map((c) => (
                      <tr key={c.cook_id} className={`border-t ${dark ? 'border-gray-700' : 'border-gray-100'}`}>
                        <td className="px-3 py-2">{c.cook_name}</td><td className="px-3 py-2">{c.items}</td><td className="px-3 py-2">{c.avg_minutes_to_ready ?? '—'}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </>
          )}
        </div>
      )}
    </div>
  );
};

export default KitchenPage;
