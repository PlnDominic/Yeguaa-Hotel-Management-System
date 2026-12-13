import React, { useCallback, useEffect, useMemo, useState } from 'react';
import toast from 'react-hot-toast';
import { useTheme } from '../context/ThemeContext';
import { useRoomReservation } from '../context/RoomReservationContext';
import useHousekeepingAuthority from '../hooks/useHousekeepingAuthority';
import { createMaintenanceTicket, getMaintenanceTickets, updateMaintenanceTicket } from '../services/operationsService';

import Select from './ui/Select';
const PRIORITIES = ['Low', 'Medium', 'High', 'Urgent'];
const FILTERS = [['active', 'Open & in progress'], ['Open', 'Open'], ['In Progress', 'In progress'], ['Resolved', 'Resolved'], ['Cancelled', 'Cancelled'], ['all', 'All']];
const PRIORITY_TONE = { Low: 'slate', Medium: 'blue', High: 'amber', Urgent: 'red' };
const STATUS_TONE = { Open: 'amber', 'In Progress': 'blue', Resolved: 'green', Cancelled: 'slate' };

const age = (iso) => {
  const mins = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 60000));
  if (mins < 60) return `${mins} min`;
  if (mins < 1440) return `${Math.round(mins / 60)} h`;
  return `${Math.round(mins / 1440)} d`;
};

/**
 * Maintenance tickets, under Tasks. Anyone can report a fault and start work on it; only the housekeeping manager
 * (or a manager) resolves, cancels or reopens a ticket - the database enforces that too. A room with an open ticket is out of service.
 */
const MaintenancePanel = () => {
  const { theme } = useTheme();
  const dark = theme === 'dark';
  const { rooms, refreshData } = useRoomReservation();
  const isAuthority = useHousekeepingAuthority();
  const [tickets, setTickets] = useState([]);
  const [loading, setLoading] = useState(true);
  const [filter, setFilter] = useState('active');
  const [form, setForm] = useState({ room_id: '', title: '', description: '', priority: 'Medium' });
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    const { data, error } = await getMaintenanceTickets();
    if (error) toast.error(error.message);
    setTickets(data || []);
    setLoading(false);
  }, []);
  useEffect(() => { load(); }, [load]);

  const shown = useMemo(() => tickets.filter((t) => (filter === 'all' ? true : filter === 'active' ? ['Open', 'In Progress'].includes(t.status) : t.status === filter)), [tickets, filter]);
  const count = (s) => tickets.filter((t) => (Array.isArray(s) ? s.includes(t.status) : t.status === s)).length;
  const urgent = tickets.filter((t) => ['Open', 'In Progress'].includes(t.status) && t.priority === 'Urgent').length;

  const run = async (fn, ok) => {
    setBusy(true);
    const result = await fn();
    setBusy(false);
    if (result?.error) { toast.error(result.error.message); return false; }
    if (ok) toast.success(ok);
    await load(); refreshData?.(true);
    return true;
  };
  const submit = async (e) => {
    e.preventDefault();
    if (!form.room_id || !form.title.trim()) { toast.error('Choose the room and describe the fault.'); return; }
    const done = await run(() => createMaintenanceTicket({ ...form, title: form.title.trim(), description: form.description.trim() }), 'Ticket opened. The room is out of service.');
    if (done) setForm({ room_id: '', title: '', description: '', priority: 'Medium' });
  };
  const start = (t) => run(() => updateMaintenanceTicket(t.id, { status: 'In Progress' }), 'Marked in progress.');
  const resolve = (t) => {
    const note = window.prompt(`What was done to fix "${t.title}"? (recorded with the ticket)`);
    if (note === null) return;
    return run(() => updateMaintenanceTicket(t.id, { status: 'Resolved', resolved_at: new Date().toISOString(), resolution_note: note.trim() || null }), 'Resolved. The room goes back to housekeeping for inspection.');
  };
  const cancel = (t) => {
    if (!window.confirm(`Cancel the ticket "${t.title}"?`)) return;
    return run(() => updateMaintenanceTicket(t.id, { status: 'Cancelled' }), 'Ticket cancelled.');
  };
  const reopen = (t) => run(() => updateMaintenanceTicket(t.id, { status: 'Open' }), 'Ticket reopened.');

  const surface = dark ? 'bg-gray-800 text-gray-100' : 'bg-white text-gray-900';
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const shadow = 'shadow-[0_1px_2px_rgba(16,24,40,0.06),0_6px_16px_rgba(16,24,40,0.08)]';
  const field = `rounded-lg px-3 py-2 text-sm outline-none focus:ring-2 focus:ring-blue-500 ${dark ? 'bg-gray-700 text-white placeholder-gray-400' : 'bg-gray-100 text-gray-900 placeholder-gray-500'}`;
  const pill = (tone) => ({
    slate: dark ? 'bg-gray-700 text-gray-300' : 'bg-gray-100 text-gray-700', blue: dark ? 'bg-blue-900/40 text-blue-300' : 'bg-blue-100 text-blue-800',
    amber: dark ? 'bg-amber-900/40 text-amber-300' : 'bg-amber-100 text-amber-800', red: dark ? 'bg-red-900/40 text-red-300' : 'bg-red-100 text-red-800',
    green: dark ? 'bg-green-900/40 text-green-300' : 'bg-green-100 text-green-800',
  }[tone]);
  const stat = (label, value, tone) => (
    <div className={`rounded-2xl p-4 ${surface} ${shadow}`}>
      <div className={`text-xs uppercase tracking-wider ${muted}`}>{label}</div>
      <div className={`text-3xl font-bold mt-1 ${tone || ''}`}>{value}</div>
    </div>
  );

  return (
    <div className="space-y-6">
      <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
        {stat('Open', count('Open'), 'text-amber-500')}
        {stat('In progress', count('In Progress'), 'text-blue-500')}
        {stat('Urgent', urgent, urgent ? 'text-red-500' : '')}
        {stat('Resolved', count('Resolved'), 'text-green-500')}
      </div>

      {(
        <form onSubmit={submit} className={`rounded-2xl p-5 ${surface} ${shadow} grid gap-3 md:grid-cols-4`}>
          <h3 className="font-bold md:col-span-4">Report a fault</h3>
          <Select className={field} value={form.room_id} onChange={(e) => setForm({ ...form, room_id: e.target.value })} aria-label="Room">
            <option value="">Room…</option>
            {(rooms || []).map((r) => <option key={r.id} value={r.id}>Room {r.room_number} · {r.type}{r.status === 'Maintenance' ? ' (out of service)' : ''}</option>)}
          </Select>
          <input className={`${field} md:col-span-2`} placeholder="What is wrong? e.g. Air conditioner not cooling" value={form.title} maxLength={200} onChange={(e) => setForm({ ...form, title: e.target.value })} />
          <Select className={field} value={form.priority} onChange={(e) => setForm({ ...form, priority: e.target.value })} aria-label="Priority">{PRIORITIES.map((p) => <option key={p}>{p}</option>)}</Select>
          <textarea className={`${field} md:col-span-4`} rows={2} placeholder="Details (optional)" value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} />
          <div className="md:col-span-4 flex items-center justify-between gap-3">
            <p className={`text-xs ${muted}`}>The room is taken out of service until the ticket is resolved.</p>
            <button type="submit" disabled={busy} className="rounded-lg bg-orange-500 px-4 py-2 text-sm font-semibold text-white hover:bg-orange-600 disabled:opacity-50">Open ticket</button>
          </div>
        </form>
      )}

      <div className="flex flex-wrap gap-2">
        {FILTERS.map(([id, label]) => (
          <button key={id} type="button" onClick={() => setFilter(id)}
            className={`rounded-full px-3.5 py-1.5 text-sm transition-colors ${filter === id ? 'bg-blue-600 text-white' : dark ? 'bg-gray-800 text-gray-300 hover:bg-gray-700' : 'bg-white text-gray-700 hover:bg-gray-100 shadow-sm'}`}>{label}</button>
        ))}
      </div>

      <div className="space-y-3">
        {loading && <p className={muted}>Loading…</p>}
        {!loading && shown.length === 0 && <div className={`rounded-2xl p-8 text-center ${surface} ${shadow} ${muted}`}>No tickets here.</div>}
        {shown.map((t) => (
          <article key={t.id} className={`rounded-2xl p-4 ${surface} ${shadow}`}>
            <div className="flex flex-wrap items-start justify-between gap-3">
              <div className="min-w-0">
                <div className="flex flex-wrap items-center gap-2">
                  <h4 className="font-semibold">{t.title}</h4>
                  <span className={`px-2 py-0.5 text-xs rounded-full ${pill(PRIORITY_TONE[t.priority])}`}>{t.priority}</span>
                  <span className={`px-2 py-0.5 text-xs rounded-full ${pill(STATUS_TONE[t.status])}`}>{t.status}</span>
                </div>
                <p className={`text-sm mt-1 ${muted}`}>Room {t.rooms?.room_number || t.room_id}{t.rooms?.type ? ` · ${t.rooms.type}` : ''} · opened {age(t.created_at)} ago</p>
                {t.description && <p className="text-sm mt-2">{t.description}</p>}
                {t.resolution_note && <p className={`text-sm mt-2 ${dark ? 'text-green-300' : 'text-green-700'}`}>Fix: {t.resolution_note}</p>}
              </div>
              <div className="flex flex-wrap gap-2">
                {t.status === 'Open' && <button type="button" disabled={busy} onClick={() => start(t)} className="rounded-lg bg-blue-600 px-3 py-1.5 text-sm font-semibold text-white hover:bg-blue-700 disabled:opacity-50">Start work</button>}
                {isAuthority && ['Open', 'In Progress'].includes(t.status) && <>
                  <button type="button" disabled={busy} onClick={() => resolve(t)} className="rounded-lg bg-emerald-600 px-3 py-1.5 text-sm font-semibold text-white hover:bg-emerald-700 disabled:opacity-50">Resolve</button>
                  <button type="button" disabled={busy} onClick={() => cancel(t)} className={`rounded-lg px-3 py-1.5 text-sm font-semibold ${dark ? 'bg-gray-700 text-gray-200 hover:bg-gray-600' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>Cancel</button>
                </>}
                {isAuthority && ['Resolved', 'Cancelled'].includes(t.status) && <button type="button" disabled={busy} onClick={() => reopen(t)} className={`rounded-lg px-3 py-1.5 text-sm font-semibold ${dark ? 'bg-gray-700 text-gray-200 hover:bg-gray-600' : 'bg-gray-100 text-gray-700 hover:bg-gray-200'}`}>Reopen</button>}
              </div>
            </div>
          </article>
        ))}
      </div>
      {!isAuthority && <p className={`text-xs ${muted}`}>Only the housekeeping manager or a manager can resolve, cancel or reopen a ticket.</p>}
    </div>
  );
};

export default MaintenancePanel;
