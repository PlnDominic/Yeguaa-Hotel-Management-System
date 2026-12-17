import React, { useState, useEffect } from 'react';
import { FaTimes, FaTrash } from 'react-icons/fa';

import Select from '../ui/Select';
const STATUSES = ['pending', 'preparing', 'ready', 'delivered', 'completed', 'cancelled'];
const money = (n) => `₵${Number(n || 0).toFixed(2)}`;

/** Read-only order details, or (mode="edit") the same view with a status selector. */
const OrderDetailsModal = ({ order, mode = 'view', dark, canChange = true, canEditPrice = false, onClose, onSave }) => {
  const [status, setStatus] = useState(order?.status || 'pending');
  const [notes, setNotes] = useState(order?.notes || '');
  const [qty, setQty] = useState({});
  const [prices, setPrices] = useState({});
  const [removed, setRemoved] = useState([]);
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    setStatus(order?.status || 'pending'); setNotes(order?.notes || ''); setRemoved([]);
    setQty(Object.fromEntries((order?.restaurant_order_items || []).map((it) => [it.id, it.quantity])));
    setPrices(Object.fromEntries((order?.restaurant_order_items || []).map((it) => [it.id, it.unit_price ?? it.restaurant_menu_items?.price ?? 0])));
  }, [order]);
  if (!order) return null;

  const items = order.restaurant_order_items || [];
  const edit = mode === 'edit';
  const paid = String(order.payment_status || '').toLowerCase() === 'paid';
  const lines = items.filter((it) => !removed.includes(it.id));
  const priceOf = (it) => (canEditPrice ? Number(prices[it.id]) || 0 : Number(it.unit_price ?? it.restaurant_menu_items?.price ?? 0));
  const liveTotal = edit && !paid ? lines.reduce((sum, it) => sum + priceOf(it) * (Number(qty[it.id]) || 0), 0) : null;
  const panel = dark ? 'bg-gray-800 text-white' : 'bg-white text-gray-900';
  const line = dark ? 'border-gray-700' : 'border-gray-200';
  const muted = dark ? 'text-gray-400' : 'text-gray-500';

  const save = async () => {
    setBusy(true);
    try {
      const items = (order.restaurant_order_items || []).filter((it) => !removed.includes(it.id)).map((it) => ({ id: it.id, quantity: Number(qty[it.id]), unit_price: Number(prices[it.id]) }));
      await onSave(order.id, { status, notes, items, removed });
      onClose();
    }
    catch { /* the parent already showed the error */ }
    finally { setBusy(false); }
  };

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/60 p-4" onClick={onClose}>
      <div className={`w-full max-w-lg rounded-xl shadow-2xl ${panel}`} onClick={(e) => e.stopPropagation()}>
        <div className={`flex items-center justify-between border-b p-4 ${line}`}>
          <h3 className="text-lg font-bold">{edit ? 'Edit order' : 'Order details'} · #{String(order.id).slice(0, 8)}</h3>
          <button onClick={onClose} className={`rounded-full p-2 ${muted}`} aria-label="Close"><FaTimes /></button>
        </div>
        <div className="max-h-[70vh] space-y-4 overflow-y-auto p-4 text-sm">
          <div className="grid grid-cols-2 gap-2">
            <div><span className={muted}>Type</span><div className="font-medium">{order.order_type || '—'}</div></div>
            <div><span className={muted}>Room / table</span><div className="font-medium">{order.room_number || order.table_number || '—'}</div></div>
            <div><span className={muted}>Placed</span><div className="font-medium">{order.created_at ? new Date(order.created_at).toLocaleString() : '—'}</div></div>
            <div><span className={muted}>Bar</span><div className="font-medium">{order.bar_location || '—'}</div></div>
          </div>
          <table className="w-full text-left">
            <thead><tr className={`border-b ${line} ${muted}`}><th className="py-1">Item</th><th className="py-1 text-center">Qty</th><th className="py-1 text-right">Price</th><th className="py-1 text-right">Total</th>{edit && !paid && <th className="py-1" />}</tr></thead>
            <tbody>
              {lines.map((it) => (
                <tr key={it.id} className={`border-b last:border-0 ${line}`}>
                  <td className="py-1">{it.restaurant_menu_items?.name || it.name || 'Item'}{it.notes ? <div className={`text-xs ${muted}`}>{it.notes}</div> : null}</td>
                  <td className="py-1 text-center">{edit && !paid && canChange
                    ? <input type="number" min="1" step="1" value={qty[it.id] ?? it.quantity} onChange={(e) => setQty({ ...qty, [it.id]: e.target.value })} className={`w-16 rounded border px-1 py-0.5 text-center ${dark ? 'border-gray-600 bg-gray-700' : 'border-gray-300'}`} aria-label="Quantity" />
                    : it.quantity}</td>
                  <td className="py-1 text-right">{edit && !paid && canChange && canEditPrice
                    ? <input type="number" min="0" step="0.01" value={prices[it.id] ?? ''} onChange={(e) => setPrices({ ...prices, [it.id]: e.target.value })} className={`w-24 rounded border px-1 py-0.5 text-right ${dark ? 'border-gray-600 bg-gray-700' : 'border-gray-300'}`} aria-label="Unit price" />
                    : money(it.unit_price ?? it.restaurant_menu_items?.price)}</td>
                  <td className="py-1 text-right">{money(edit && !paid ? priceOf(it) * (Number(qty[it.id]) || 0) : (it.total_price ?? (it.unit_price || 0) * it.quantity))}</td>
                  {edit && !paid && <td className="py-1 pl-2 text-right"><button type="button" disabled={!canChange || lines.length < 2} onClick={() => setRemoved([...removed, it.id])} title={lines.length < 2 ? 'An order needs at least one item. Delete the order instead.' : 'Remove this item'} className="text-red-500 disabled:opacity-30" aria-label="Remove item"><FaTrash /></button></td>}
                </tr>
              ))}
              {items.length === 0 && <tr><td colSpan={4} className={`py-3 text-center ${muted}`}>No items recorded.</td></tr>}
            </tbody>
          </table>
          {edit ? (
            <div>
              <label className={`mb-1 block ${muted}`}>Notes</label>
              <textarea value={notes} onChange={(e) => setNotes(e.target.value)} disabled={!canChange} rows={2} className={`w-full rounded-lg border px-3 py-2 ${dark ? 'border-gray-600 bg-gray-700 text-white' : 'border-gray-300 bg-white'}`} />
            </div>
          ) : (order.notes && <p><span className={muted}>Notes: </span>{order.notes}</p>)}
          {edit && paid && <p className={`text-xs ${muted}`}>This order is paid, so its items and total are locked. You can still change the status or notes.</p>}
          <div className="flex justify-between text-base font-bold"><span>Total</span><span>{money(liveTotal ?? order.total_amount ?? order.price)}</span></div>
          <div>
            <label className={`mb-1 block ${muted}`}>Status</label>
            {edit ? (
              <Select value={status} onChange={(e) => setStatus(e.target.value)} disabled={!canChange}
                className={`w-full rounded-lg border px-3 py-2 ${dark ? 'border-gray-600 bg-gray-700 text-white' : 'border-gray-300 bg-white'}`}>
                {STATUSES.map((s) => <option key={s} value={s}>{s.charAt(0).toUpperCase() + s.slice(1)}</option>)}
              </Select>
            ) : <span className="font-medium capitalize">{order.status}</span>}
          </div>
        </div>
        <div className={`flex gap-3 border-t p-4 ${line}`}>
          {edit && <button onClick={save} disabled={busy || !canChange} className="flex-1 rounded-lg bg-red-600 py-2 font-semibold text-white hover:bg-red-700 disabled:opacity-50">{busy ? 'Saving…' : 'Save changes'}</button>}
          <button onClick={onClose} className={`flex-1 rounded-lg border py-2 font-medium ${dark ? 'border-gray-600 text-gray-300 hover:bg-gray-700' : 'border-gray-300 text-gray-700 hover:bg-gray-100'}`}>{edit ? 'Cancel' : 'Close'}</button>
        </div>
      </div>
    </div>
  );
};

export default OrderDetailsModal;
