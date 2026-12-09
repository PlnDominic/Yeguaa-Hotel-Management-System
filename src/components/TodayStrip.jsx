import React, { useEffect, useState, useCallback } from 'react';
import { useNavigate } from 'react-router-dom';
import supabase from '../supabaseClient';

// "Today" strip: what needs doing right now, each tile links to the page that fixes it.
const today = () => new Date().toISOString().slice(0, 10);
const money = (n) => `GH₵${Number(n || 0).toLocaleString(undefined, { maximumFractionDigits: 0 })}`;

export default function TodayStrip() {
  const navigate = useNavigate();
  const [t, setT] = useState(null);

  const load = useCallback(async () => {
    const d = today();
    const safe = async (q) => { try { const r = await q; return r.error ? null : r; } catch { return null; } };
    const [arr, dep, clean, inv, flags] = await Promise.all([
      safe(supabase.from('reservations').select('id', { count: 'exact', head: true }).eq('check_in_date', d).not('status', 'in', '("Cancelled","Checked In","Checked-in","Checked Out")')),
      safe(supabase.from('guests').select('id', { count: 'exact', head: true }).eq('check_out_date', d).eq('status', 'Checked In')),
      safe(supabase.from('rooms').select('id', { count: 'exact', head: true }).eq('status', 'Cleaning')),
      safe(supabase.from('invoices').select('amount').eq('status', 'Pending')),
      safe(supabase.from('red_flags').select('id', { count: 'exact', head: true }).eq('status', 'open')),
    ]);
    setT({
      arrivals: arr?.count ?? 0,
      departures: dep?.count ?? 0,
      cleaning: clean?.count ?? 0,
      unpaidCount: inv?.data?.length ?? 0,
      unpaidSum: (inv?.data || []).reduce((s, r) => s + Number(r.amount || 0), 0),
      flags: flags ? (flags.count ?? 0) : null, // null = not allowed to see
    });
  }, []);

  useEffect(() => { load(); const i = setInterval(load, 60000); return () => clearInterval(i); }, [load]);

  const tiles = [
    { key: 'arr', label: 'Arrivals today', value: t?.arrivals, icon: 'fa-door-open', to: '/reservations', hint: 'Expected check-ins' },
    { key: 'dep', label: 'Departures today', value: t?.departures, icon: 'fa-suitcase-rolling', to: '/guests', hint: 'Check-outs due' },
    { key: 'cln', label: 'Rooms to clean', value: t?.cleaning, icon: 'fa-broom', to: '/rooms', hint: 'Marked "Cleaning"' },
    { key: 'unp', label: 'Unpaid invoices', value: t?.unpaidCount, sub: t && t.unpaidCount ? money(t.unpaidSum) + ' owing' : 'All settled', icon: 'fa-file-invoice-dollar', to: '/billing', hint: 'Pending payment', warn: t?.unpaidCount > 0 },
  ];
  if (t && t.flags !== null) tiles.push({ key: 'flg', label: 'Open red flags', value: t.flags, icon: 'fa-flag', to: '/controls', hint: 'Needs review', warn: t.flags > 0 });

  return (
    <section aria-label="Today" className="am-today">
      <div className="am-today-head">
        <h2>Today</h2>
        <span>{new Date().toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long' })}</span>
      </div>
      <div className="am-today-grid">
        {tiles.map((x) => (
          <button key={x.key} type="button" className={`am-today-tile${x.warn ? ' warn' : ''}`} onClick={() => navigate(x.to)}>
            <i className={`fas ${x.icon}`} aria-hidden="true"></i>
            <span className="am-today-num">{x.value ?? '–'}</span>
            <span className="am-today-label">{x.label}</span>
            <span className="am-today-sub">{x.sub || x.hint}</span>
          </button>
        ))}
      </div>
    </section>
  );
}
