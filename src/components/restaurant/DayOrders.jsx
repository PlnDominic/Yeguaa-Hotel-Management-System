import React, { useEffect, useState } from 'react';
import toast from 'react-hot-toast';
import supabase from '../../supabaseClient';

const money = (n) => `₵${(Number(n) || 0).toFixed(2)}`;
const METHOD = { cash: 'Cash', card: 'Card', room_charge: 'Room charge', momo: 'Mobile money' };
const place = (o) => (o.room_number ? `Room ${o.room_number}` : o.table_number ? `Table ${o.table_number}` : String(o.order_type || 'order').replace('-', ' '));

/** Every order one waiter took on a business day, with the items, time, payment and status. Used in End of Day. */
const DayOrders = ({ date, serverId, dark, reloadKey }) => {
  const [orders, setOrders] = useState(null);
  const [openId, setOpenId] = useState(null);

  useEffect(() => {
    let alive = true;
    setOrders(null);
    supabase.rpc('waiter_day_orders', { p_date: date, p_server: serverId || null }).then(({ data, error }) => {
      if (!alive) return;
      if (error) { toast.error(error.message); setOrders([]); return; }
      setOrders(data || []);
    });
    return () => { alive = false; };
  }, [date, serverId, reloadKey]);

  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const th = `px-3 py-2 text-left text-xs uppercase tracking-wider ${muted}`;
  if (!orders) return <p className={`text-sm ${muted}`}>Loading orders…</p>;
  if (orders.length === 0) return <p className={`text-sm ${muted}`}>No orders on this day.</p>;
  const live = orders.filter((o) => o.status !== 'cancelled');
  const total = live.filter((o) => !o.open).reduce((s, o) => s + Number(o.total || 0), 0);

  return (
    <div>
      <p className={`text-sm mb-2 ${muted}`}>{orders.length} order{orders.length > 1 ? 's' : ''} · {money(total)} settled</p>
      <div className="overflow-x-auto">
        <table className="w-full text-sm">
          <thead><tr><th className={th}>Time</th><th className={th}>Order</th><th className={th}>For</th><th className={th}>Items</th><th className={th}>Payment</th><th className={th}>Status</th><th className={`${th} text-right`}>Amount</th></tr></thead>
          <tbody>
            {orders.map((o) => (
              <React.Fragment key={o.id}>
                <tr className={`border-t cursor-pointer ${dark ? 'border-gray-700 hover:bg-gray-700/40' : 'border-gray-100 hover:bg-gray-50'} ${o.status === 'cancelled' ? 'opacity-50 line-through' : ''}`}
                  onClick={() => setOpenId(openId === o.id ? null : o.id)}>
                  <td className="px-3 py-2 whitespace-nowrap">{new Date(o.at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}</td>
                  <td className="px-3 py-2">#{o.ref}</td>
                  <td className="px-3 py-2 capitalize">{place(o)}</td>
                  <td className="px-3 py-2">{o.items.map((i) => `${i.quantity}× ${i.name}`).join(', ') || '—'}</td>
                  <td className="px-3 py-2">{METHOD[o.payment_method] || o.payment_method || '—'} · {o.payment_status}</td>
                  <td className="px-3 py-2 capitalize">{o.status}{o.open ? ' (open)' : ''}</td>
                  <td className="px-3 py-2 text-right font-semibold">{money(o.total)}</td>
                </tr>
                {openId === o.id && (
                  <tr className={dark ? 'bg-gray-700/30' : 'bg-gray-50'}>
                    <td colSpan={7} className="px-4 py-3">
                      <table className="w-full text-xs">
                        <thead><tr><th className={th}>Item</th><th className={th}>Served from</th><th className={th}>Qty</th><th className={th}>Price</th><th className={th}>Total</th><th className={th}>Status</th></tr></thead>
                        <tbody>
                          {o.items.map((i, n) => (
                            <tr key={n}><td className="px-3 py-1">{i.name}</td><td className="px-3 py-1 capitalize">{i.station}</td><td className="px-3 py-1">{i.quantity}</td>
                              <td className="px-3 py-1">{money(i.unit_price)}</td><td className="px-3 py-1">{money(i.total)}</td><td className="px-3 py-1 capitalize">{i.status}</td></tr>
                          ))}
                        </tbody>
                      </table>
                      {o.note && <p className={`mt-2 text-xs ${muted}`}>Note: {o.note}</p>}
                    </td>
                  </tr>
                )}
              </React.Fragment>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
};

export default DayOrders;
