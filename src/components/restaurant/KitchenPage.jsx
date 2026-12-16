import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import toast from 'react-hot-toast';
import { FaBell, FaBellSlash, FaFire, FaCheckCircle, FaClock, FaUtensils } from 'react-icons/fa';
import supabase from '../../supabaseClient';
import { useTheme } from '../../context/ThemeContext';
import { accraDate } from '../../hooks/useMyDay';
import { playChime } from '../../utils/chime';
import '../../styles/Kitchen.css';
import { DateField } from '../ui/DateField';

const money = (n) => `₵${(Number(n) || 0).toFixed(2)}`;
const NEXT = { pending: ['preparing', 'Start cooking'], preparing: ['ready', 'Mark ready'], ready: ['delivered', 'Delivered'] };
const COLUMNS = [
  ['pending', 'New orders', FaBell, 'new'],
  ['preparing', 'Cooking', FaFire, 'cooking'],
  ['ready', 'Ready to serve', FaCheckCircle, 'ready'],
];
const urgency = (mins) => (mins >= 20 ? 'late' : mins >= 10 ? 'warn' : 'ok');
const place = (t) => (t.room_number ? `Room ${t.room_number}` : t.table_number ? `Table ${t.table_number}` : String(t.order_type || 'order').replace('-', ' '));

/** The kitchen board: live tickets in three columns, newest alerts first, with sound; plus the day's report per waiter and per cook. */
const KitchenPage = ({ canReport }) => {
  const { theme } = useTheme();
  const dark = theme === 'dark';
  const [tickets, setTickets] = useState([]);
  const [busyId, setBusyId] = useState(null);
  const [date, setDate] = useState(accraDate());
  const [report, setReport] = useState(null);
  const [kitchenItems, setKitchenItems] = useState(null); // how many menu items are set to be served from the kitchen
  const [sound, setSound] = useState(() => (typeof window === 'undefined' ? true : window.localStorage.getItem('kitchenSound') !== 'off'));
  const [fresh, setFresh] = useState(() => new Set());
  const seen = useRef(null);
  const soundRef = useRef(sound);
  soundRef.current = sound;

  const load = useCallback(async () => {
    const { data, error } = await supabase.rpc('kitchen_queue');
    if (error) { toast.error(error.message, { id: 'kitchen-load' }); return; }
    const list = data || [];
    const ids = new Set(list.map((t) => `${t.item_id}:${t.status}`));
    if (seen.current) {
      const arrivals = list.filter((t) => t.status === 'pending' && !seen.current.has(`${t.item_id}:pending`));
      const ready = list.filter((t) => t.status === 'ready' && !seen.current.has(`${t.item_id}:ready`));
      if (arrivals.length) {
        setFresh((f) => new Set([...f, ...arrivals.map((t) => t.item_id)]));
        if (soundRef.current) playChime('new');
        setTimeout(() => setFresh((f) => { const n = new Set(f); arrivals.forEach((t) => n.delete(t.item_id)); return n; }), 12000);
      } else if (ready.length && soundRef.current) playChime('ready');
    }
    seen.current = ids;
    setTickets(list);
    // An empty board with no menu item set to "Kitchen" is a set-up problem, not a quiet shift: say so.
    if (list.length === 0) {
      const { count } = await supabase.from('restaurant_menu_items').select('id', { count: 'exact', head: true }).eq('station', 'kitchen');
      setKitchenItems(count ?? null);
    }
  }, []);
  const loadReport = useCallback(async () => {
    if (!canReport) return;
    const { data, error } = await supabase.rpc('kitchen_day_report', { p_date: date });
    if (error) { toast.error(error.message); return; }
    setReport(data);
  }, [canReport, date]);

  // Orders appear the moment they are placed (live updates), with a slower refresh as a safety net.
  useEffect(() => {
    load();
    const poll = setInterval(load, 10000);
    const channel = supabase.channel('kitchen-board')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'restaurant_order_items' }, () => load())
      .subscribe();
    return () => { clearInterval(poll); supabase.removeChannel?.(channel); };
  }, [load]);
  useEffect(() => { loadReport(); }, [loadReport]);

  const toggleSound = () => {
    const next = !sound;
    setSound(next);
    window.localStorage.setItem('kitchenSound', next ? 'on' : 'off');
    if (next) playChime('new');
  };

  const advance = async (t) => {
    setBusyId(t.item_id);
    const { error } = await supabase.rpc('kitchen_advance', { p_item: t.item_id, p_status: NEXT[t.status][0] });
    setBusyId(null);
    if (error) { toast.error(error.message); return; }
    await load(); loadReport();
  };

  const counts = useMemo(() => {
    const by = (s) => tickets.filter((t) => t.status === s);
    const waits = tickets.filter((t) => t.status !== 'ready').map((t) => Number(t.minutes_waiting) || 0);
    return { pending: by('pending').length, preparing: by('preparing').length, ready: by('ready').length, longest: waits.length ? Math.max(...waits) : 0 };
  }, [tickets]);

  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const th = `px-3 py-2 text-left text-xs uppercase tracking-wider ${muted}`;
  const panel = `kt-panel ${dark ? 'kt-dark' : ''}`;

  return (
    <div className={`kt ${dark ? 'kt-dark' : ''} mt-4 space-y-5`}>
      <div className="kt-hero">
        <div className="kt-hero-title"><FaUtensils /> <span>Kitchen</span></div>
        <div className="kt-stats">
          <div className="kt-stat"><b>{counts.pending}</b><span>New</span></div>
          <div className="kt-stat"><b>{counts.preparing}</b><span>Cooking</span></div>
          <div className="kt-stat"><b>{counts.ready}</b><span>Ready</span></div>
          <div className={`kt-stat ${counts.longest >= 20 ? 'kt-stat-late' : ''}`}><b>{counts.longest}<small>min</small></b><span>Longest wait</span></div>
        </div>
        <button type="button" className="kt-sound" onClick={toggleSound} aria-pressed={sound} title={sound ? 'Sound on' : 'Sound off'}>
          {sound ? <FaBell /> : <FaBellSlash />} <span>{sound ? 'Sound on' : 'Sound off'}</span>
        </button>
      </div>

      {tickets.length === 0 && kitchenItems === 0 && (
        <div className={`${panel} border-l-4 border-amber-500`} role="status">
          <p className="font-semibold">No menu item is set to be served from the Kitchen, so food orders are marked delivered straight away and never appear here.</p>
          <p className={`text-sm mt-1 ${muted}`}>Go to Restaurant, then Menu, edit each food item and set <b>Served from</b> to <b>Kitchen</b>. Drinks stay on <b>Bar</b>. New orders for those items will show here at once.</p>
        </div>
      )}

      <div className="kt-board">
        {COLUMNS.map(([status, title, Icon, tone]) => {
          const list = tickets.filter((t) => t.status === status);
          return (
            <section key={status} className={`kt-col kt-col-${tone}`} aria-label={title}>
              <header className="kt-col-head"><Icon /> <h3>{title}</h3><span className="kt-count">{list.length}</span></header>
              <div className="kt-list">
                {list.length === 0 && <p className="kt-empty">{status === 'pending' ? 'No new orders. New ones appear here with a chime.' : 'Nothing here.'}</p>}
                {list.map((t) => {
                  const mins = Number(t.minutes_waiting) || 0;
                  return (
                    <article key={t.item_id} className={`kt-ticket ${fresh.has(t.item_id) ? 'kt-new' : ''} kt-${urgency(mins)}`}>
                      <div className="kt-ticket-top">
                        <span className="kt-qty">{t.quantity}×</span>
                        <span className="kt-name">{t.name}</span>
                        <span className={`kt-timer kt-timer-${urgency(mins)}`}><FaClock /> {mins}m</span>
                      </div>
                      {t.note && <div className="kt-note">{t.note}</div>}
                      <div className="kt-meta">
                        <span className="kt-chip kt-chip-place">{place(t)}</span>
                        <span className="kt-chip">Waiter: <b>{t.waiter_name || '—'}</b></span>
                        {t.prepared_by_name && <span className="kt-chip">Cook: <b>{t.prepared_by_name}</b></span>}
                        <span className="kt-ref">#{t.order_ref}</span>
                      </div>
                      <button type="button" disabled={busyId === t.item_id} onClick={() => advance(t)} className={`kt-action kt-action-${tone}`}>{NEXT[t.status][1]}</button>
                    </article>
                  );
                })}
              </div>
            </section>
          );
        })}
      </div>
      <p className={`text-xs ${muted}`}>Cooking steps are for kitchen staff. Waiters are alerted the moment a ticket is ready and can mark it Delivered. The board updates live.</p>

      {canReport && (
        <div className={panel}>
          <div className="flex flex-wrap items-center justify-between gap-2 mb-3">
            <h3 className="font-bold text-lg">Kitchen day report</h3>
            <DateField value={date} max={accraDate()} onChange={(e) => e.target.value && setDate(e.target.value)} className={`kt-date ${dark ? 'kt-date-dark' : ''}`} />
          </div>
          {report && (
            <>
              <div className="kt-report-stats">
                <div><b>{report.totals.tickets}</b><span>Tickets</span></div><div><b>{report.totals.items}</b><span>Items</span></div>
                <div><b>{money(report.totals.value)}</b><span>Kitchen sales</span></div><div className={report.totals.unserved ? 'kt-bad' : ''}><b>{report.totals.unserved}</b><span>Not yet served</span></div>
              </div>
              <div className="grid gap-5 md:grid-cols-2 overflow-x-auto mt-4">
                <table className="w-full text-sm">
                  <thead><tr><th className={th}>Waiter</th><th className={th}>Tickets</th><th className={th}>Items</th><th className={th}>Kitchen sales</th><th className={th}>Unserved</th><th className={th}>Day</th></tr></thead>
                  <tbody>
                    {report.waiters.length === 0 && <tr><td colSpan={6} className={`px-3 py-3 ${muted}`}>No kitchen sales.</td></tr>}
                    {report.waiters.map((w) => (
                      <tr key={w.waiter_id} className="kt-row">
                        <td className="px-3 py-2">{w.waiter_name}</td><td className="px-3 py-2">{w.tickets}</td><td className="px-3 py-2">{w.items}</td>
                        <td className="px-3 py-2">{money(w.value)}</td><td className={`px-3 py-2 ${w.unserved ? 'text-red-600 font-semibold' : ''}`}>{w.unserved}</td>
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
                      <tr key={c.cook_id} className="kt-row">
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
