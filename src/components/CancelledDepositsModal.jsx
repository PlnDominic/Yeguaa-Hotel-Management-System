import React, { useCallback, useEffect, useState } from 'react';
import supabase from '../supabaseClient';
import { useUser } from '../context/UserContext';

// Same roles as app_is_finance() in the database: they may refund a deposit or keep it.
const FINANCE_ROLES = ['admin', 'administrator', 'manager', 'accountant'];
const ghs = (v) => `GH₵${Number(v || 0).toLocaleString('en-GH', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const METHOD_LABEL = { cash: 'Cash', mobile_money: 'Mobile money', card: 'Card', bank: 'Bank transfer' };
const day = (v) => (v ? new Date(v).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' }) : '');

/** Advance deposits a booking still holds (not applied to a stay, not refunded or kept). */
export const heldDeposits = async (reservationId) => {
  const { data, error } = await supabase.rpc('get_reservation_deposits', { p_reservation: reservationId });
  if (error) return { rows: [], total: 0, error };
  const rows = (data || []).filter((d) => !d.applied && !d.outcome);
  return { rows, total: rows.reduce((t, d) => t + Number(d.amount || 0), 0), error: null };
};

/**
 * After a booking is cancelled or marked a no-show: refund each advance deposit or keep it as a cancellation fee.
 * Anyone at the desk can ask a manager to approve a refund; a manager or the accountant records the outcome.
 */
const CancelledDepositsModal = ({ reservation, dark, onClose, onChanged }) => {
  const { user } = useUser();
  const isFinance = FINANCE_ROLES.includes(user?.role);
  const [rows, setRows] = useState(null);
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(null);
  const [error, setError] = useState('');
  const [note, setNote] = useState('');

  const reservationId = reservation?.id;
  const load = useCallback(async () => {
    if (!reservationId) return;
    const { data, error: err } = await supabase.rpc('get_reservation_deposits', { p_reservation: reservationId });
    if (err) { setError(err.message); setRows([]); return; }
    setRows(data || []);
  }, [reservationId]);
  useEffect(() => { load(); }, [load]);

  if (!reservation) return null;
  const guest = reservation.guest_name || 'the guest';
  const room = reservation.room_number || reservation.room_id;
  const fee = Number(reservation.cancellation_fee || 0);
  const held = (rows || []).filter((d) => !d.applied && !d.outcome);
  const reasonOk = reason.trim().length >= 5;

  const run = async (key, fn, done) => {
    setError(''); setNote('');
    if (!reasonOk) { setError('Write a short reason first (at least 5 characters).'); return; }
    setBusy(key);
    const { error: err } = await fn();
    setBusy(null);
    if (err) { setError(err.message); return; }
    setNote(done);
    await load();
    onChanged?.();
  };

  const requestRefund = (d) => run(`req-${d.id}`,
    () => supabase.rpc('request_deposit_refund', {
      p_deposit: d.id,
      p_reason: `Refund ${METHOD_LABEL[d.method] || d.method} deposit of ${ghs(d.amount)} to ${guest} (room ${room}, booking ${String(reservation.status || 'cancelled').toLowerCase()}): ${reason.trim()}`,
    }),
    'Refund sent to a manager for approval (Control Centre > Approvals).');

  const settle = (d, outcome) => {
    if (!reasonOk) { setNote(''); setError('Write a short reason first (at least 5 characters).'); return; }
    const what = outcome === 'refund'
      ? `Pay ${ghs(d.amount)} back to ${guest} by ${METHOD_LABEL[d.method] || d.method}? This takes it out of Guest deposits and ${METHOD_LABEL[d.method] || d.method}.`
      : `Keep ${ghs(d.amount)} as a cancellation fee? It moves from Guest deposits to Cancellation fees revenue (with VAT and levies set aside).`;
    if (!window.confirm(`${what} This cannot be undone.`)) return;
    run(`${outcome}-${d.id}`, () => supabase.rpc('settle_reservation_deposit', { p_deposit: d.id, p_outcome: outcome, p_reason: reason.trim() }),
      outcome === 'refund' ? 'Refund recorded.' : 'Deposit kept as a cancellation fee.');
  };

  const status = (d) => {
    if (d.applied) return { text: 'Applied to the stay', tone: 'muted' };
    if (d.outcome === 'refunded') return { text: `Refunded ${day(d.settled_at)}`, tone: 'muted' };
    if (d.outcome === 'forfeited') return { text: `Kept as cancellation fee ${day(d.settled_at)}`, tone: 'muted' };
    if (d.refund_request === 'pending') return { text: "Refund waiting for a manager's approval", tone: 'warn' };
    if (d.refund_request === 'approved') return { text: 'Refund approved', tone: 'ok' };
    if (d.refund_request === 'rejected') return { text: 'Refund request was rejected', tone: 'bad' };
    return { text: 'Held in Guest deposits', tone: 'warn' };
  };
  const toneClass = { muted: 'opacity-60', warn: 'text-amber-600', ok: 'text-green-600', bad: 'text-red-500' };
  const btn = 'rounded-lg px-3 py-1.5 text-xs font-semibold disabled:opacity-50';
  const field = `w-full rounded-lg border px-3 py-2 text-sm ${dark ? 'border-gray-600 bg-gray-700 text-white' : 'border-gray-300 bg-white text-gray-900'}`;

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/60 p-4" onClick={onClose}>
      <div onClick={(e) => e.stopPropagation()} className={`w-full max-w-lg space-y-3 rounded-xl p-5 shadow-2xl ${dark ? 'bg-gray-800 text-white' : 'bg-white text-gray-900'}`}>
        <h3 className="text-lg font-bold">Deposits on a cancelled booking</h3>
        <p className="text-sm opacity-70">
          {guest} · Room {room} · {reservation.status || 'Cancelled'}. Refund each deposit or keep it as a cancellation fee, so Guest deposits only holds money for live bookings.
        </p>
        {fee > 0 && <p className="text-sm">Cancellation fee under the policy: <strong>{ghs(fee)}</strong>.</p>}

        {rows === null ? <p className="text-sm opacity-70">Loading deposits…</p> : rows.length === 0 ? <p className="text-sm opacity-70">This booking has no advance deposits.</p> : (
          <ul className="space-y-2">
            {rows.map((d) => {
              const s = status(d);
              const open = !d.applied && !d.outcome;
              const iApproved = d.refund_request === 'approved' && d.refund_decided_by === user?.id;
              return (
                <li key={d.id} className={`rounded-lg border p-3 ${dark ? 'border-gray-600' : 'border-gray-200'}`}>
                  <div className="flex flex-wrap items-baseline justify-between gap-2">
                    <span className="font-semibold">{ghs(d.amount)} <span className="text-sm font-normal opacity-70">{METHOD_LABEL[d.method] || d.method}{d.reference ? ` · ${d.reference}` : ''} · {day(d.created_at)}</span></span>
                    <span className={`text-xs font-medium ${toneClass[s.tone]}`}>{s.text}</span>
                  </div>
                  {d.outcome && d.settle_reason && <p className="mt-1 text-xs opacity-60">{d.settle_reason}</p>}
                  {open && (
                    <div className="mt-2 flex flex-wrap gap-2">
                      {(d.refund_request === 'none' || d.refund_request === 'rejected') && (
                        <button type="button" disabled={!!busy} onClick={() => requestRefund(d)} className={`${btn} border ${dark ? 'border-gray-500' : 'border-gray-300'}`}>
                          {busy === `req-${d.id}` ? 'Sending…' : 'Ask to refund'}
                        </button>
                      )}
                      {isFinance && d.refund_request === 'approved' && (
                        <button type="button" disabled={!!busy || iApproved} title={iApproved ? 'You approved this refund, so someone else must pay it out' : undefined}
                          onClick={() => settle(d, 'refund')} className={`${btn} bg-blue-600 text-white hover:bg-blue-700`}>
                          {busy === `refund-${d.id}` ? 'Saving…' : 'Record refund'}
                        </button>
                      )}
                      {isFinance && (
                        <button type="button" disabled={!!busy} onClick={() => settle(d, 'forfeit')} className={`${btn} bg-red-600 text-white hover:bg-red-700`}>
                          {busy === `forfeit-${d.id}` ? 'Saving…' : 'Keep as cancellation fee'}
                        </button>
                      )}
                    </div>
                  )}
                  {open && iApproved && <p className="mt-1 text-xs opacity-70">You approved this refund, so another manager or the accountant must pay it out.</p>}
                </li>
              );
            })}
          </ul>
        )}

        {held.length > 0 && (
          <label className="block text-sm">Reason
            <textarea rows={2} value={reason} onChange={(e) => setReason(e.target.value)} className={field}
              placeholder="e.g. Cancelled 3 days before arrival, full refund agreed" />
          </label>
        )}
        {held.length > 0 && !isFinance && (
          <p className="text-xs opacity-70">A manager approves refunds; a manager or the accountant then records the refund or keeps the deposit as a cancellation fee.</p>
        )}
        {error && <p className="text-sm text-red-500">{error}</p>}
        {note && <p className="text-sm text-green-600">{note}</p>}
        <div className="flex justify-end pt-1">
          <button type="button" onClick={onClose} className={`rounded-lg border px-4 py-2 text-sm ${dark ? 'border-gray-600' : 'border-gray-300'}`}>
            {held.length > 0 ? 'Decide later' : 'Done'}
          </button>
        </div>
      </div>
    </div>
  );
};

export default CancelledDepositsModal;
