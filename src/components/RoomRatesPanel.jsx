import React, { useState } from 'react';
import supabase from '../supabaseClient';
import { Notice, useAction, useFinanceStyles, useLoad } from './finance/shared';

import Select from './ui/Select';
/** The rate card (price per room type and stay type) and the stay types themselves. Managers only; every change is logged. */
const RoomRatesPanel = () => {
  const s = useFinanceStyles();
  const { busy, message, run } = useAction();
  const [draft, setDraft] = useState({});
  const [form, setForm] = useState({ code: '', name: '', kind: 'nightly', max_hours: '10', min_nights: '1' });
  const [data, reload] = useLoad(async () => {
    const [rooms, types, rates, log] = await Promise.all([
      supabase.from('rooms').select('type'),
      supabase.from('stay_types').select('*').order('sort_order'),
      supabase.from('room_rates').select('room_type, stay_type, rate'),
      supabase.from('room_rates_log').select('*').order('changed_at', { ascending: false }).limit(15),
    ]);
    if (types.error) throw types.error;
    const roomTypes = [...new Set([...(rooms.data || []).map((r) => r.type), ...(rates.data || []).map((r) => r.room_type)].filter(Boolean))].sort();
    return { roomTypes, types: types.data || [], rates: rates.data || [], log: log.data || [] };
  }, []);
  if (!data) return <p className={s.muted}>Loading…</p>;
  if (!s.isManager) return <p className={s.muted}>Only a manager can change room rates.</p>;

  const current = (rt, st) => data.rates.find((r) => r.room_type === rt && r.stay_type === st)?.rate;
  const key = (rt, st) => `${rt}|${st}`;
  const save = (rt, st) => run(async () => {
    const value = Number(draft[key(rt, st)]);
    const result = value > 0 ? await supabase.rpc('room_rate_set', { p_room_type: rt, p_stay_type: st, p_rate: value })
      : await supabase.rpc('room_rate_remove', { p_room_type: rt, p_stay_type: st });
    if (!result.error) { setDraft((d) => { const n = { ...d }; delete n[key(rt, st)]; return n; }); await reload(); }
    return result;
  }, 'Rate saved. New bookings use it from now; stays already booked keep their agreed rate.');
  const saveType = () => run(async () => {
    const result = await supabase.rpc('stay_type_save', {
      p_code: form.code.trim().toLowerCase().replace(/[^a-z0-9]+/g, '_'), p_name: form.name.trim(), p_kind: form.kind,
      p_max_hours: form.kind === 'flat' ? Number(form.max_hours) : null, p_min_nights: Number(form.min_nights) || 1, p_active: true,
    });
    if (!result.error) { setForm({ code: '', name: '', kind: 'nightly', max_hours: '10', min_nights: '1' }); await reload(); }
    return result;
  }, 'Stay type saved.');
  const toggle = (t) => run(async () => {
    const result = await supabase.rpc('stay_type_save', { p_code: t.code, p_name: t.name, p_kind: t.kind, p_max_hours: t.max_hours, p_min_nights: t.min_nights, p_active: !t.is_active });
    if (!result.error) await reload();
    return result;
  });
  const describe = (t) => (t.kind === 'flat' ? `flat charge, up to ${t.max_hours} h` : t.min_nights > 1 ? `per night, minimum ${t.min_nights} nights` : 'per night');

  return (
    <div className="space-y-6">
      <Notice message={message} />
      <div>
        <h3 className="text-lg font-medium mb-1">Rate card</h3>
        <p className={`text-sm mb-3 ${s.muted}`}>One price per room type and stay type, in cedis, tax inclusive. Leave a cell empty if that stay is not offered for the room type. The overnight rate also becomes the room's list price.</p>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead><tr className="text-left"><th className="py-2 pr-4">Room type</th>{data.types.map((t) => <th key={t.code} className="py-2 pr-4">{t.name}<div className={`text-xs font-normal ${s.muted}`}>{describe(t)}</div></th>)}</tr></thead>
            <tbody>
              {data.roomTypes.map((rt) => (
                <tr key={rt} className="border-t" style={{ borderColor: s.rule }}>
                  <td className="py-2 pr-4 font-medium">{rt}</td>
                  {data.types.map((t) => {
                    const k = key(rt, t.code); const cur = current(rt, t.code);
                    const val = draft[k] ?? (cur ?? '');
                    const dirty = draft[k] !== undefined && Number(draft[k] || 0) !== Number(cur || 0);
                    return (
                      <td key={t.code} className="py-2 pr-4">
                        <div className="flex items-center gap-2">
                          <input type="number" min="0" step="0.01" className={`${s.input} max-w-[120px]`} value={val} onChange={(e) => setDraft({ ...draft, [k]: e.target.value })} />
                          {dirty && <button type="button" className={s.primary} disabled={busy} onClick={() => save(rt, t.code)}>Save</button>}
                        </div>
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      <div>
        <h3 className="text-lg font-medium mb-2">Stay types</h3>
        <ul className="space-y-1 text-sm mb-3">
          {data.types.map((t) => (
            <li key={t.code} className="flex items-center gap-3">
              <span className="font-medium">{t.name}</span><span className={s.muted}>{describe(t)}{t.is_active ? '' : ' · hidden'}</span>
              {t.code !== 'overnight' && <button type="button" className={s.ghost} disabled={busy} onClick={() => toggle(t)}>{t.is_active ? 'Hide' : 'Show'}</button>}
            </li>
          ))}
        </ul>
        <div className="flex flex-wrap items-end gap-2 text-sm">
          <label>Name<input className={`${s.input} max-w-[160px]`} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value, code: e.target.value })} placeholder="e.g. Weekend" /></label>
          <label>Charged<Select className={s.input} value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}><option value="nightly">Per night</option><option value="flat">One flat charge</option></Select></label>
          {form.kind === 'flat'
            ? <label>Up to (hours)<input type="number" min="1" className={`${s.input} max-w-[100px]`} value={form.max_hours} onChange={(e) => setForm({ ...form, max_hours: e.target.value })} /></label>
            : <label>Minimum nights<input type="number" min="1" className={`${s.input} max-w-[100px]`} value={form.min_nights} onChange={(e) => setForm({ ...form, min_nights: e.target.value })} /></label>}
          <button type="button" className={s.primary} disabled={busy || !form.name.trim()} onClick={saveType}>Add stay type</button>
        </div>
        <p className={`text-xs mt-2 ${s.muted}`}>A day-use stay that runs past its hours, or a long stay that ends before its minimum nights, is billed at the overnight rate per night.</p>
      </div>

      {data.log.length > 0 && (
        <div>
          <h3 className="text-lg font-medium mb-2">Recent changes</h3>
          <ul className={`text-sm space-y-1 ${s.muted}`}>
            {data.log.map((l) => <li key={l.id}>{new Date(l.changed_at).toLocaleString()} · {l.room_type} / {l.stay_type}: {l.old_rate ?? '—'} → {l.new_rate ?? 'removed'}</li>)}
          </ul>
        </div>
      )}
    </div>
  );
};

export default RoomRatesPanel;
