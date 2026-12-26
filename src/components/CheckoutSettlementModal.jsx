import React, { useEffect, useRef, useState } from 'react';
import supabase from '../supabaseClient';
import { useTheme } from '../context/ThemeContext';
import { calculateFolio } from '../services/operationsService';
import { notifyBillingChanged } from '../services/stayBilling';
import { sendSmsNotification } from '../services/smsService';
import { sendReservationConfirmationEmail } from '../services/emailConfirmation';
import useTaxSettings from '../hooks/useTaxSettings';
import { useUser } from '../context/UserContext';
import { departmentForSource, issuerName, taxRowsHtml } from '../utils/tax';

import Select from './ui/Select';
const PAYMENT_METHODS = { Cash: 'cash', 'Mobile Money': 'mobile_money', Card: 'card', 'Bank Transfer': 'bank' };

const escapeHtml = (value) => String(value ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

// Opens a print-ready receipt in its own window (prints only the folio, not the app).
const printReceipt = ({ guestName, roomNumber, checkIn, checkOut, folio, room, lines, depositPaid, paymentReceived, paymentMethod, tax, issuedBy }) => {
  const money = (n) => `GH₵${Number(n || 0).toFixed(2)}`;
  const day = (d) => new Date(d).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
  const rows = [
    [`Room ${roomNumber} · ${folio.nights} night${folio.nights === 1 ? '' : 's'} × ${money(room?.price)}`, folio.roomTotal],
    ...lines.map((l) => [l.description, l.amount])
  ].map(([label, amount]) => `<tr><td>${escapeHtml(label)}</td><td class="r">${money(amount)}</td></tr>`).join('');
  const win = window.open('', '_blank', 'width=480,height=700');
  if (!win) return;
  win.document.write(`<!doctype html><html><head><meta charset="utf-8"><title>Receipt · ${escapeHtml(guestName)}</title>
<style>body{font-family:Inter,system-ui,sans-serif;color:#0A0A0A;margin:32px;font-size:14px}h1{font-size:20px;margin:0}
.muted{color:#64748b}table{width:100%;border-collapse:collapse;margin-top:20px}td{padding:6px 0;border-bottom:1px solid #e2e8f0}
.r{text-align:right}.total td{font-weight:700;border-bottom:2px solid #0A0A0A}.bal td{font-size:16px;font-weight:700;border:0}</style></head>
<body><h1>Yeguaa Hotel</h1><div class="muted">Guest receipt</div>
<p><strong>${escapeHtml(guestName)}</strong><br>Room ${escapeHtml(roomNumber)} · ${day(checkIn)} – ${day(checkOut)}</p>
<table>${rows}${taxRowsHtml(tax, { amountClass: 'r', format: money })}<tr class="total"><td>Total (includes taxes and levies)</td><td class="r">${money(folio.totalDue)}</td></tr>
<tr><td>Previously paid (deposit and Billing)</td><td class="r">− ${money(depositPaid)}</td></tr>
<tr><td>Paid at check-out${paymentMethod ? ` (${escapeHtml(paymentMethod)})` : ''}</td><td class="r">− ${money(paymentReceived)}</td></tr>
<tr class="bal"><td>Balance</td><td class="r">${money(folio.balance)}</td></tr></table>
<p class="muted">Issued ${new Date().toLocaleString()}${issuedBy ? ` by ${escapeHtml(issuedBy)}` : ''}. Thank you for staying with us.</p>
<script>window.onload=function(){window.print()}</script></body></html>`);
  win.document.close();
};

/**
 * Final folio before check-out. Loads the room, in-house guest and check-in
 * deposit, lets staff add late-checkout fees / extras, records the settlement
 * and calls onSettled() so the caller can finish the check-out.
 */
const CheckoutSettlementModal = ({ roomId, onCancel, onSettled }) => {
  const { theme } = useTheme();
  const { splitParts } = useTaxSettings();
  const { currentUser } = useUser();
  const dark = theme === 'dark';
  const [loading, setLoading] = useState(true);
  const [quote, setQuote] = useState(null);
  const [lateFee, setLateFee] = useState('');
  const [extras, setExtras] = useState([]);
  const [extraForm, setExtraForm] = useState({ description: '', amount: '' });
  const [payment, setPayment] = useState({ amount: '', method: 'Cash', reference: '' });
  const [error, setError] = useState(null);
  const [saving, setSaving] = useState(false);
  const [needsApproval, setNeedsApproval] = useState(null);
  const quoteSequence = useRef(0);

  useEffect(() => {
    let active = true;
    setLoading(true);
    setQuote(null);
    setError(null);
    const refresh = () => {
      const sequence = ++quoteSequence.current;
      supabase.rpc('checkout_folio', { p_room: roomId }).then(({ data, error: quoteError }) => {
        if (!active || sequence !== quoteSequence.current) return;
        setQuote(data);
        setError(quoteError?.message || null);
        setLoading(false);
      });
    };
    refresh();
    const channel = supabase.channel(`checkout-billing-${roomId}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'invoices' }, refresh)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'invoice_items' }, refresh)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'restaurant_orders' }, refresh)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'service_requests' }, refresh)
      .subscribe();
    window.addEventListener('billing-updated', refresh);
    window.addEventListener('focus', refresh);
    return () => {
      active = false;
      supabase.removeChannel(channel);
      window.removeEventListener('billing-updated', refresh);
      window.removeEventListener('focus', refresh);
    };
  }, [roomId]);

  const room = { price: quote?.room_rate, room_number: quote?.room_number };
  const guest = { name: quote?.guest_name };
  const checkIn = quote?.check_in_date;
  const checkOut = quote?.check_out_date;
  const depositPaid = Number(quote?.deposit_paid) || 0;
  const roomCharges = quote?.extras || [];
  const allLines = [...roomCharges, ...extras];
  const folio = calculateFolio({
    checkIn, checkOut, roomRate: quote?.room_rate, roomTotal: quote?.room_total, nights: quote?.nights, lateCheckoutFee: lateFee,
    extras: allLines, depositPaid, paymentReceived: payment.amount
  });

  // Room charge and late fee are 'rooms'; each extra is taxed by what it is (restaurant, bar, pool, other service).
  const folioTax = splitParts([
    { department: 'rooms', amount: folio.roomTotal },
    ...(Number(lateFee) > 0 ? [{ department: 'rooms', amount: Number(lateFee) }] : []),
    ...allLines.map((l) => ({ department: departmentForSource(l.source), amount: l.amount })),
  ]);

  const receiptLines = () => [
    ...(Number(lateFee) > 0 ? [{ description: 'Late check-out', amount: Number(lateFee) }] : []),
    ...allLines
  ];

  const input = `rounded-lg border px-3 py-2 text-sm outline-none focus:ring-2 focus:ring-blue-500 ${dark ? 'border-slate-600 bg-slate-800 text-white' : 'border-slate-300 bg-white text-slate-900'}`;
  const money = (n) => `GH₵${Number(n || 0).toFixed(2)}`;

  const addExtra = () => {
    if (!extraForm.description || !(Number(extraForm.amount) > 0)) return;
    setExtras((current) => [...current, { description: extraForm.description, amount: Number(extraForm.amount) }]);
    setExtraForm({ description: '', amount: '' });
  };

  const requestApproval = async () => {
    const paymentApproval = needsApproval === 'checkout_payment';
    const amount = paymentApproval ? Number(payment.amount) : folio.balance;
    const note = window.prompt(paymentApproval
      ? 'Provide the payment confirmation details for the manager.'
      : 'Why is the guest leaving with an outstanding balance?');
    if (!note || note.trim().length < 5) return;
    const subject = paymentApproval
      ? 'checkout_payment:' + PAYMENT_METHODS[payment.method] + ':' + payment.reference.trim()
      : 'checkout_stays';
    const label = paymentApproval ? payment.method + ' checkout payment' : 'Outstanding checkout balance';
    const { error: requestError } = await supabase.from('approval_requests').insert({
      kind: needsApproval, subject_table: subject, subject_id: quote.stay_id,
      amount, reason: label + ' for room ' + room.room_number + ' (' + guest.name + '). ' + note.trim()
    });
    if (requestError) { setError(requestError.message); return; }
    setNeedsApproval(null);
    setError('Request sent. Once a manager approves it in the Control Centre, select Settle & check out again.');
  };

  const confirm = async () => {
    setError(null);
    setNeedsApproval(null);
    setSaving(true);
    const { data, error: saveError } = await supabase.rpc('settle_checkout', {
      p_room: roomId, p_stay: quote.stay_id, p_late_fee: Number(lateFee) || 0, p_extras: extras,
      p_payment: Number(payment.amount) || 0, p_method: payment.method, p_reference: payment.reference.trim()
    });
    setSaving(false);
    if (saveError) {
      if (['checkout_payment', 'checkout_with_balance'].includes(saveError.details)) setNeedsApproval(saveError.details);
      setError(saveError.message);
      return;
    }
    if (data.reservation_id) sendSmsNotification('checked_out', data.reservation_id);
    else if (data.guest_id) sendSmsNotification('checked_out', data.guest_id, { source: 'guest' });
    const stayId = data.reservation_id || data.guest_id;
    if (stayId) {
      supabase.from(data.reservation_id ? 'reservations' : 'guests').select('*').eq('id', stayId).maybeSingle().then(({ data: stay }) => {
        const to = stay?.email || stay?.guest_email;
        if (to) {
          sendReservationConfirmationEmail({
            kind: 'checked_out', email: to, guestName: quote?.guest_name || stay?.guest_name || stay?.name, roomNumber: quote?.room_number,
            checkInDate: checkIn, checkOutDate: checkOut, nights: folio.nights, totalCharges: folio.totalDue, balance: folio.balance,
            reference: String(stayId).slice(0, 8).toUpperCase(),
          });
        }
      });
    }
    await notifyBillingChanged();
    onSettled(data);
  };

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/50 p-4" role="dialog" aria-modal="true" aria-labelledby="settle-title">
      <div className={`max-h-[90vh] w-full max-w-lg overflow-y-auto rounded-2xl p-6 shadow-xl ${dark ? 'bg-slate-900 text-white' : 'bg-white text-slate-900'}`}>
        <h2 id="settle-title" className="text-lg font-bold">Check-out settlement</h2>
        {loading ? <p className="py-6 text-sm opacity-70">Loading folio…</p> : !quote ? (
          <><p className="my-4 text-sm" role="alert">{error || 'No active stay was found.'}</p><button type="button" onClick={onCancel}>Close</button></>
        ) : (
          <>
            <p className="mb-4 text-sm opacity-70">{guest?.name || 'Guest'} · Room {room?.room_number ?? roomId}</p>
            {error && (
              <div className="mb-3 rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700" role="alert">
                {error}
                {needsApproval && <button type="button" onClick={requestApproval} className="ml-2 rounded border border-red-300 px-2 py-0.5 font-semibold">Ask a manager</button>}
              </div>
            )}

            <dl className="space-y-1 text-sm">
              <div className="flex justify-between"><dt>Room ({folio.nights} night{folio.nights === 1 ? '' : 's'} × {money(room?.price)})</dt><dd>{money(folio.roomTotal)}</dd></div>
              <div className="flex justify-between"><dt>Late check-out fee</dt><dd>{money(lateFee)}</dd></div>
              {roomCharges.map((c) => (
                <div key={c.source + ':' + c.source_id} className="flex justify-between">
                  <dt>{c.description}</dt><dd>{money(c.amount)}</dd>
                </div>
              ))}
              {extras.map((item, index) => <div key={`${item.description}-${index}`} className="flex justify-between"><dt>{item.description}</dt><dd>{money(item.amount)}</dd></div>)}
              {folioTax.components.length > 0 && (
                <div className="border-t pt-1 text-xs opacity-80">
                  <div className="flex justify-between"><dt>Net amount</dt><dd>{money(folioTax.net)}</dd></div>
                  {folioTax.components.map((c) => <div key={c.code} className="flex justify-between"><dt>{c.name} ({c.rate}%)</dt><dd>{money(c.amount)}</dd></div>)}
                </div>
              )}
              <div className="flex justify-between border-t pt-1 font-semibold"><dt>Total due{folioTax.components.length > 0 ? ' (includes taxes)' : ''}</dt><dd>{money(folio.totalDue)}</dd></div>
              <div className="flex justify-between"><dt>Previously paid (deposit and Billing)</dt><dd>− {money(depositPaid)}</dd></div>
              <div className="flex justify-between"><dt>Payment received now</dt><dd>− {money(payment.amount)}</dd></div>
              <div className={`flex justify-between border-t pt-1 text-base font-bold ${folio.balance > 0.009 ? 'text-red-600' : 'text-emerald-600'}`}><dt>Balance</dt><dd>{money(folio.balance)}</dd></div>
            </dl>

            <div className="mt-4 space-y-3">
              <input aria-label="Late check-out fee" type="number" min="0" step="0.01" placeholder="Late check-out fee (GH₵)" value={lateFee} onChange={(event) => setLateFee(event.target.value)} className={`${input} w-full`} />
              <div className="grid grid-cols-5 gap-2">
                <input aria-label="Extra charge description" placeholder="Minibar / service" value={extraForm.description} onChange={(event) => setExtraForm({ ...extraForm, description: event.target.value })} className={`${input} col-span-3`} />
                <input aria-label="Extra charge amount" type="number" min="0" step="0.01" placeholder="Amount" value={extraForm.amount} onChange={(event) => setExtraForm({ ...extraForm, amount: event.target.value })} className={`${input} col-span-1`} />
                <button type="button" onClick={addExtra} className="rounded-lg bg-slate-700 px-2 text-sm font-semibold text-white">Add</button>
              </div>
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                <input aria-label="Payment received" type="number" min="0" step="0.01" placeholder="Payment received now (GH₵)" value={payment.amount} onChange={(event) => setPayment({ ...payment, amount: event.target.value })} className={input} />
                <Select aria-label="Payment method" value={payment.method} onChange={(event) => setPayment({ ...payment, method: event.target.value })} className={input}>{Object.keys(PAYMENT_METHODS).map((method) => <option key={method}>{method}</option>)}</Select>
              </div>
              {payment.method !== 'Cash' && Number(payment.amount) > 0 && (
                <input aria-label="Payment reference" maxLength={100} placeholder="Payment reference" value={payment.reference} onChange={(event) => setPayment({ ...payment, reference: event.target.value })} className={input + ' w-full'} />
              )}
              {!quote.can_confirm_payment && Number(payment.amount) > 0 && folio.balance > 0.009 && <p className="text-sm opacity-70">This part payment leaves a balance, so a manager must confirm it before checkout.</p>}
            </div>

            <div className="mt-5 flex justify-end gap-2">
              <button type="button" onClick={() => printReceipt({ guestName: guest?.name || 'Guest', roomNumber: room?.room_number ?? roomId, checkIn, checkOut, folio, room, lines: receiptLines(), depositPaid, paymentReceived: payment.amount, paymentMethod: Number(payment.amount) > 0 ? payment.method : null, tax: folioTax, issuedBy: issuerName(currentUser) })} className="rounded-lg border px-4 py-2 text-sm">Print receipt</button>
              <button type="button" onClick={onCancel} className="rounded-lg border px-4 py-2 text-sm">Cancel</button>
              <button type="button" onClick={confirm} disabled={saving} className="rounded-lg bg-blue-600 px-4 py-2 text-sm font-semibold text-white disabled:opacity-60">{saving ? 'Saving…' : 'Settle & check out'}</button>
            </div>
          </>
        )}
      </div>
    </div>
  );
};

export default CheckoutSettlementModal;
