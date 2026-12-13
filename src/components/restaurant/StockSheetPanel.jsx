import React, { useCallback, useEffect, useMemo, useState } from 'react';
import toast from 'react-hot-toast';
import supabase from '../../supabaseClient';
import { accraDate } from '../../hooks/useMyDay';
import { DateField } from '../ui/DateField';

import Select from '../ui/Select';
const money = (n) => `₵${(Number(n) || 0).toFixed(2)}`;
const qty = (n) => (n === null || n === undefined ? '—' : Number(n).toLocaleString(undefined, { maximumFractionDigits: 2 }));

/**
 * End of Day stock sheet for one stock location (a bar, the supermarket...): stock at the start of the day, what came in, what was sold,
 * what the books say is left, and the physical count with its variance (counted minus remaining; negative is a shortage).
 */
const StockSheetPanel = ({ dark }) => {
  const [locations, setLocations] = useState([]);
  const [place, setPlace] = useState('');
  const [date, setDate] = useState(accraDate());
  const [rows, setRows] = useState([]);
  const [counts, setCounts] = useState({});
  const [busy, setBusy] = useState(false);
  const [loading, setLoading] = useState(false);

  useEffect(() => {
    supabase.rpc('stock_locations').then(({ data }) => {
      const list = data || [];
      setLocations(list);
      setPlace((cur) => cur || list.find((l) => /bar|pub|restaurant/i.test(l)) || list[0] || '');
    });
  }, []);

  const load = useCallback(async () => {
    if (!place) return;
    setLoading(true);
    const { data, error } = await supabase.rpc('stock_day_sheet', { p_date: date, p_department: place });
    setLoading(false);
    if (error) { toast.error(error.message); return; }
    setRows(data?.rows || []);
    setCounts({});
  }, [place, date]);
  useEffect(() => { load(); }, [load]);

  const totals = useMemo(() => rows.reduce((t, r) => ({
    sold: t.sold + Number(r.sold || 0),
    soldValue: t.soldValue + Number(r.sold || 0) * Number(r.unit_cost || 0),
    shortValue: t.shortValue + Math.min(0, Number(r.variance_value || 0)),
  }), { sold: 0, soldValue: 0, shortValue: 0 }), [rows]);

  const entered = Object.entries(counts).filter(([, v]) => v !== '' && v !== undefined);
  const save = async () => {
    setBusy(true);
    const { data, error } = await supabase.rpc('record_day_stock_count', {
      p_date: date, p_department: place,
      p_counts: entered.map(([item_id, counted]) => ({ item_id, counted: Number(counted) })),
    });
    setBusy(false);
    if (error) { toast.error(error.message); return; }
    toast.success(data?.shortages ? `Count saved. ${data.shortages} item${data.shortages > 1 ? 's' : ''} short.` : 'Count saved.');
    load();
  };

  const card = `rounded-xl shadow-sm p-4 sm:p-5 ${dark ? 'bg-gray-800 text-gray-100' : 'bg-white text-gray-900'}`;
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const th = `px-3 py-2 text-right text-xs uppercase tracking-wider ${muted}`;
  const field = `rounded-lg border px-3 py-2 text-sm ${dark ? 'bg-gray-700 border-gray-600 text-white' : 'bg-gray-50 border-gray-300'}`;

  return (
    <div className={card}>
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <h2 className="text-lg font-bold">Stock sheet</h2>
          <p className={`text-sm ${muted}`}>Opening stock, what was sold, what should be left, and what was actually counted.</p>
        </div>
        <div className="flex flex-wrap gap-2">
          <Select className={field} value={place} onChange={(e) => setPlace(e.target.value)} aria-label="Stock location">
            {locations.length === 0 && <option value="">No stock locations</option>}
            {locations.map((l) => <option key={l} value={l}>{l}</option>)}
          </Select>
          <DateField className={field} value={date} max={accraDate()} onChange={(e) => e.target.value && setDate(e.target.value)} aria-label="Business date" />
        </div>
      </div>

      {rows.length > 0 && (
        <div className="mt-4 grid grid-cols-2 sm:grid-cols-3 gap-3">
          <div><div className={`text-xs ${muted}`}>Units sold</div><div className="text-xl font-bold">{qty(totals.sold)}</div></div>
          <div><div className={`text-xs ${muted}`}>Sold, at cost</div><div className="text-xl font-bold">{money(totals.soldValue)}</div></div>
          <div><div className={`text-xs ${muted}`}>Shortages, at cost</div><div className={`text-xl font-bold ${totals.shortValue < 0 ? 'text-red-600' : ''}`}>{money(totals.shortValue)}</div></div>
        </div>
      )}

      <div className="mt-4 overflow-x-auto">
        <table className="w-full text-sm">
          <thead>
            <tr>
              <th className={`${th} !text-left`}>Item</th><th className={th}>Opening</th><th className={th}>Received</th><th className={th}>Sold</th>
              <th className={th}>Moved out</th><th className={th}>Remaining</th><th className={th}>Counted</th><th className={th}>Variance</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((r) => {
              const typed = counts[r.item_id];
              const live = typed !== undefined && typed !== '' ? Number(typed) - Number(r.remaining) : null;
              const v = live ?? (r.variance === null ? null : Number(r.variance));
              return (
                <tr key={r.item_id} className={`border-t ${dark ? 'border-gray-700' : 'border-gray-100'}`}>
                  <td className="px-3 py-2">{r.name}<span className={`ml-1 text-xs ${muted}`}>{r.unit}</span></td>
                  <td className="px-3 py-2 text-right">{qty(r.opening)}</td>
                  <td className="px-3 py-2 text-right">{Number(r.received) ? qty(r.received) : '—'}</td>
                  <td className="px-3 py-2 text-right font-medium">{qty(r.sold)}</td>
                  <td className="px-3 py-2 text-right">{Number(r.transferred_out) ? qty(r.transferred_out) : '—'}</td>
                  <td className="px-3 py-2 text-right font-semibold">{qty(r.remaining)}</td>
                  <td className="px-3 py-2 text-right">
                    <input type="number" min="0" step="0.01" inputMode="decimal" aria-label={`Count of ${r.name}`}
                      className={`${field} w-24 text-right`} value={typed ?? ''} placeholder={r.counted === null ? '' : qty(r.counted)}
                      onChange={(e) => setCounts({ ...counts, [r.item_id]: e.target.value })} />
                  </td>
                  <td className={`px-3 py-2 text-right font-semibold ${v === null ? '' : v < 0 ? 'text-red-600' : v > 0 ? 'text-amber-600' : 'text-emerald-600'}`}>
                    {v === null ? '—' : `${v > 0 ? '+' : ''}${qty(v)}`}
                  </td>
                </tr>
              );
            })}
            {!loading && rows.length === 0 && (
              <tr><td colSpan={8} className={`px-3 py-6 text-center ${muted}`}>{place ? 'No stock recorded at this location.' : 'No stock locations yet. Transfer stock to a bar first.'}</td></tr>
            )}
          </tbody>
        </table>
      </div>
      <div className="mt-3 flex flex-wrap items-center justify-between gap-2">
        <p className={`text-xs ${muted}`}>Remaining = opening + received − sold − moved out. Variance = counted − remaining. A shortage is reported to management and cannot be edited afterwards.</p>
        <button type="button" disabled={busy || entered.length === 0} onClick={save}
          className="rounded-lg bg-orange-500 px-4 py-2 text-sm font-semibold text-white shadow-sm hover:bg-orange-600 disabled:opacity-50">
          {busy ? 'Saving…' : `Save count${entered.length ? ` (${entered.length})` : ''}`}
        </button>
      </div>
    </div>
  );
};

export default StockSheetPanel;
