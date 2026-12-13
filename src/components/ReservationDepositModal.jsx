import React, { useState } from 'react';
import supabase from '../supabaseClient';

import Select from './ui/Select';
const METHODS = [['Cash', 'Cash'], ['Mobile money', 'Mobile money'], ['Card', 'Card'], ['Bank transfer', 'Bank transfer']];

/** Takes a deposit before the guest arrives. The database posts the receipt and it is deducted at check-out. */
const ReservationDepositModal = ({ reservation, dark, onClose, onSaved }) => {
  const [amount, setAmount] = useState('');
  const [method, setMethod] = useState('Cash');
  const [reference, setReference] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  if (!reservation) return null;
  const needsRef = method !== 'Cash';

  const save = async (e) => {
    e.preventDefault();
    setError('');
    const value = Number(amount);
    if (!(value > 0)) { setError('Enter a deposit amount above zero.'); return; }
    if (needsRef && !reference.trim()) { setError('Enter the payment reference.'); return; }
    setBusy(true);
    const { error: err } = await supabase.rpc('record_reservation_deposit', {
      p_reservation: reservation.id, p_amount: value, p_method: method, p_reference: reference.trim() || null,
    });
    setBusy(false);
    if (err) { setError(err.message); return; }
    onSaved?.(value);
    onClose();
  };

  const field = `w-full rounded-lg border px-3 py-2 text-sm ${dark ? 'border-gray-600 bg-gray-700 text-white' : 'border-gray-300 bg-white text-gray-900'}`;
  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/60 p-4" onClick={onClose}>
      <form onSubmit={save} onClick={(e) => e.stopPropagation()} className={`w-full max-w-sm space-y-3 rounded-xl p-5 shadow-2xl ${dark ? 'bg-gray-800 text-white' : 'bg-white text-gray-900'}`}>
        <h3 className="text-lg font-bold">Take a deposit</h3>
        <p className="text-sm opacity-70">{reservation.guest_name} · Room {reservation.room_number}. It is deducted from the bill at check-out.</p>
        <label className="block text-sm">Amount (GH₵)
          <input type="number" min="0" step="0.01" value={amount} onChange={(e) => setAmount(e.target.value)} className={field} autoFocus />
        </label>
        <label className="block text-sm">Paid by
          <Select value={method} onChange={(e) => setMethod(e.target.value)} className={field}>{METHODS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</Select>
        </label>
        {needsRef && (
          <label className="block text-sm">Payment reference
            <input value={reference} onChange={(e) => setReference(e.target.value)} className={field} />
          </label>
        )}
        {error && <p className="text-sm text-red-500">{error}</p>}
        <div className="flex gap-3 pt-1">
          <button type="submit" disabled={busy} className="flex-1 rounded-lg bg-red-600 py-2 font-semibold text-white hover:bg-red-700 disabled:opacity-50">{busy ? 'Saving…' : 'Record deposit'}</button>
          <button type="button" onClick={onClose} className={`flex-1 rounded-lg border py-2 ${dark ? 'border-gray-600' : 'border-gray-300'}`}>Cancel</button>
        </div>
      </form>
    </div>
  );
};

export default ReservationDepositModal;
