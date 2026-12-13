import React, { useCallback, useEffect, useState } from 'react';
import toast from 'react-hot-toast';
import supabase from '../supabaseClient';

const money = (n) => `₵${(Number(n) || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

/** Front desk End of Day: blind count of cash / mobile money / card, handover notes, then close the shift. */
const FrontDeskEndOfDay = ({ onClose, dark, inline = false }) => {
  const [snap, setSnap] = useState(null);
  const [counts, setCounts] = useState({ cash: '', momo: '', card: '' });
  const [notes, setNotes] = useState('');
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState(null);
  const [error, setError] = useState('');
  const [history, setHistory] = useState([]);

  const load = useCallback(async () => {
    const { data, error: err } = await supabase.rpc('frontdesk_day_snapshot');
    if (err) setError(err.message); else setSnap(data);
  }, []);
  const loadHistory = useCallback(async () => {
    const { data } = await supabase.from('frontdesk_day_closes').select('*').order('created_at', { ascending: false }).limit(30);
    setHistory(data || []);
  }, []);
  useEffect(() => { load(); loadHistory(); }, [load, loadHistory]);

  const submit = async (e) => {
    e.preventDefault();
    if (!window.confirm('Close your end of day? The count cannot be changed afterwards.')) return;
    setBusy(true); setError('');
    const { data, error: err } = await supabase.rpc('frontdesk_end_of_day', {
      p_counted_cash: Number(counts.cash) || 0, p_counted_momo: Number(counts.momo) || 0, p_counted_card: Number(counts.card) || 0, p_notes: notes.trim() || null,
    });
    setBusy(false);
    if (err) { setError(err.message); return; }
    setResult(data);
    toast.success('End of day submitted. Management has been notified.');
    loadHistory();
  };

  const field = `w-full rounded-lg border px-3 py-2 text-sm ${dark ? 'border-gray-600 bg-gray-700 text-white' : 'border-gray-300 bg-white text-gray-900'}`;
  const stat = (label, value) => (
    <div className={`rounded-lg px-3 py-2 ${dark ? 'bg-gray-700' : 'bg-gray-100'}`}><div className="text-xs opacity-70">{label}</div><div className="text-lg font-semibold">{value ?? '-'}</div></div>
  );

  const body = (
    <>
        <h3 className="text-lg font-bold">Front desk end of day</h3>
        {result ? (
          <div className="mt-3 space-y-3 text-sm">
            <div className="grid grid-cols-2 gap-2">
              {stat('Expected cash', money(result.expected_cash))}
              {stat('Expected mobile money', money(result.expected_momo))}
              {stat('Expected card', money(result.expected_card))}
              {stat('Difference', money(result.variance))}
            </div>
            <p className={Number(result.variance) === 0 ? 'text-green-600' : 'text-red-500'}>
              {Number(result.variance) === 0 ? 'Your count balances.' : Number(result.variance) < 0 ? `You are short by ${money(-result.variance)}.` : `You are over by ${money(result.variance)}.`}
            </p>
            <button type="button" onClick={() => { if (inline) { setResult(null); setCounts({ cash: '', momo: '', card: '' }); setNotes(''); load(); } else onClose(); }} className="w-full rounded-lg bg-red-600 py-2 font-semibold text-white hover:bg-red-700">{inline ? 'Start another close' : 'Done'}</button>
          </div>
        ) : (
          <form onSubmit={submit} className="mt-3 space-y-3">
            <p className="text-sm opacity-70">Since {snap?.last_close ? 'your last close' : 'the start of today'}. Count what you are holding, then close the shift.</p>
            {snap && (
              <div className="grid grid-cols-3 gap-2">
                {stat('Payments taken', snap.payments_count)}
                {stat('Check-ins', snap.check_ins)}
                {stat('Check-outs', snap.check_outs)}
                {stat('New bookings', snap.new_reservations)}
                {stat('In house', snap.in_house)}
                {stat('Arrivals waiting', snap.arrivals_pending)}
              </div>
            )}
            {snap && Number(snap.departures_due) > 0 && <p className="text-sm text-amber-500">{snap.departures_due} guest(s) are due to leave and not checked out yet. Mention them in the handover.</p>}
            <div className="grid grid-cols-3 gap-2">
              <label className="text-sm">Cash (₵)<input className={field} type="number" min="0" step="0.01" value={counts.cash} onChange={(e) => setCounts({ ...counts, cash: e.target.value })} placeholder="0.00" /></label>
              <label className="text-sm">Mobile money (₵)<input className={field} type="number" min="0" step="0.01" value={counts.momo} onChange={(e) => setCounts({ ...counts, momo: e.target.value })} placeholder="0.00" /></label>
              <label className="text-sm">Card (₵)<input className={field} type="number" min="0" step="0.01" value={counts.card} onChange={(e) => setCounts({ ...counts, card: e.target.value })} placeholder="0.00" /></label>
            </div>
            <label className="block text-sm">Handover notes for the next shift and management (optional)
              <textarea className={field} rows={3} value={notes} onChange={(e) => setNotes(e.target.value)} placeholder="e.g. Room 12 guest will pay tomorrow; AC in room 5 reported" />
            </label>
            {error && <p className="text-sm text-red-500">{error}</p>}
            <div className="flex gap-3">
              <button type="submit" disabled={busy || !snap} className="flex-1 rounded-lg bg-red-600 py-2 font-semibold text-white hover:bg-red-700 disabled:opacity-50">{busy ? 'Closing…' : 'Close end of day'}</button>
              {!inline && <button type="button" onClick={onClose} className={`flex-1 rounded-lg border py-2 ${dark ? 'border-gray-600' : 'border-gray-300'}`}>Cancel</button>}
            </div>
          </form>
        )}
    </>
  );

  const historyList = history.length > 0 && (
    <div className="mt-6">
      <h4 className="mb-2 text-sm font-semibold opacity-80">Previous closes</h4>
      <div className="space-y-2">
        {history.map((h) => (
          <div key={h.id} className={`rounded-lg px-3 py-2 text-sm ${dark ? 'bg-gray-700' : 'bg-gray-100'}`}>
            <div className="flex flex-wrap items-center justify-between gap-2">
              <b>{h.business_date} · {new Date(h.created_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })} · {h.closed_by_name || 'Front desk'}</b>
              <span className={Number(h.variance) === 0 ? 'text-green-600' : 'text-red-500'}>
                {Number(h.variance) === 0 ? 'Balanced' : Number(h.variance) < 0 ? `Short ${money(-h.variance)}` : `Over ${money(h.variance)}`}
              </span>
            </div>
            <div className="opacity-70">Counted {money(Number(h.counted_cash) + Number(h.counted_momo) + Number(h.counted_card))} of {money(Number(h.expected_cash) + Number(h.expected_momo) + Number(h.expected_card))}{h.notes ? ` · ${h.notes}` : ''}</div>
          </div>
        ))}
      </div>
    </div>
  );

  if (inline) {
    return (
      <div className={`mx-auto max-w-2xl rounded-xl p-5 ${dark ? 'bg-gray-800 text-white' : 'bg-white text-gray-900'}`}>
        {body}
        {historyList}
      </div>
    );
  }
  return (
    <div className="fixed inset-0 z-[70] flex items-center justify-center bg-black/60 p-4" onClick={onClose}>
      <div onClick={(e) => e.stopPropagation()} className={`max-h-[92vh] w-full max-w-lg overflow-y-auto rounded-xl p-5 shadow-2xl ${dark ? 'bg-gray-800 text-white' : 'bg-white text-gray-900'}`}>
        {body}
      </div>
    </div>
  );
};

export default FrontDeskEndOfDay;
