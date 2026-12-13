import React, { useRef, useState } from 'react';
import supabase from '../supabaseClient';
import { useTheme } from '../context/ThemeContext';
import { notifyBillingChanged } from '../services/stayBilling';

import Select from './ui/Select';
export default function InvoicePaymentModal({ invoice, onClose, onSaved }) {
  const { theme } = useTheme();
  const dark = theme === 'dark';
  const [amount, setAmount] = useState(String(Math.max(0, invoice.balanceDue)));
  const [method, setMethod] = useState('Cash');
  const [reference, setReference] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const request = useRef(null);
  const pending = useRef(false);
  const input = `w-full rounded-lg border p-2 ${dark ? 'bg-gray-900 border-gray-600' : 'bg-white border-gray-300'}`;

  const submit = async (event) => {
    event.preventDefault();
    if (pending.current) return;
    pending.current = true;
    setBusy(true);
    setError('');
    const signature = JSON.stringify([Number(amount), method, reference.trim()]);
    if (request.current?.signature !== signature) request.current = { signature, id: crypto.randomUUID() };
    try {
      const { error: paymentError } = await supabase.rpc('record_invoice_payment', {
        p_invoice: invoice.id, p_amount: Number(amount), p_method: method,
        p_reference: reference.trim() || null, p_request: request.current.id,
      });
      if (paymentError) throw paymentError;
      await notifyBillingChanged();
      await onSaved();
    } catch (paymentError) {
      setError(paymentError.message || 'Payment could not be recorded');
    } finally {
      pending.current = false;
      setBusy(false);
    }
  };

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/50 p-4" role="dialog" aria-modal="true" aria-labelledby="invoice-payment-title">
      <form onSubmit={submit} className={`w-full max-w-md space-y-4 rounded-xl p-6 ${dark ? 'bg-gray-800 text-white' : 'bg-white text-gray-900'}`}>
        <h2 id="invoice-payment-title" className="text-xl font-semibold">Record invoice payment</h2>
        <p>{invoice.guest} · Room {invoice.room}</p>
        <p className="text-sm">Outstanding balance: GH₵{invoice.balanceDue.toFixed(2)}</p>
        {error && <p role="alert" className="text-sm text-red-500">{error}</p>}
        <label className="block text-sm">Amount received
          <input className={input} type="number" min="0.01" max={invoice.balanceDue} step="0.01" value={amount} onChange={event => setAmount(event.target.value)} required disabled={busy} />
        </label>
        <label className="block text-sm">Payment method
          <Select className={input} value={method} onChange={event => setMethod(event.target.value)} disabled={busy}>
            {['Cash', 'Mobile Money', 'Card', 'Bank Transfer'].map(value => <option key={value}>{value}</option>)}
          </Select>
        </label>
        <label className="block text-sm">Transaction reference{method === 'Cash' ? ' (optional)' : ''}
          <input className={input} value={reference} onChange={event => setReference(event.target.value)} required={method !== 'Cash'} maxLength={100} disabled={busy} />
        </label>
        <div className="flex justify-end gap-2">
          <button type="button" onClick={onClose} disabled={busy} className="rounded-lg border px-4 py-2">Cancel</button>
          <button type="submit" disabled={busy} className="rounded-lg bg-green-600 px-4 py-2 text-white">{busy ? 'Recording…' : 'Record payment'}</button>
        </div>
      </form>
    </div>
  );
}
