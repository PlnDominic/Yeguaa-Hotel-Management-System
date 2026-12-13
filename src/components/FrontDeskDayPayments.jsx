import React, { useEffect, useState } from 'react';
import toast from 'react-hot-toast';
import supabase from '../supabaseClient';

const money = (n) => `₵${(Number(n) || 0).toFixed(2)}`;
const METHOD = { cash: 'Cash', card: 'Card', mobile_money: 'Mobile money', bank: 'Bank', room_charge: 'Room charge' };
const DEPT = { rooms: 'Rooms', deposit: 'Deposit', services: 'Services' };

/** Every payment one receptionist took on a business day. Used in the front desk End of Day. */
const FrontDeskDayPayments = ({ date, userId, dark, reloadKey }) => {
  const [rows, setRows] = useState(null);
  useEffect(() => {
    let alive = true;
    setRows(null);
    supabase.rpc('frontdesk_day_payments', { p_date: date, p_user: userId || null }).then(({ data, error }) => {
      if (!alive) return;
      if (error) { toast.error(error.message); setRows([]); return; }
      setRows(data || []);
    });
    return () => { alive = false; };
  }, [date, userId, reloadKey]);

  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const th = `px-3 py-2 text-left text-xs uppercase tracking-wider ${muted}`;
  if (!rows) return <p className={`text-sm ${muted}`}>Loading payments…</p>;
  if (rows.length === 0) return <p className={`text-sm ${muted}`}>No payments on this day.</p>;
  const total = rows.reduce((s, r) => s + Number(r.amount || 0), 0);
  return (
    <div>
      <p className={`text-sm mb-2 ${muted}`}>{rows.length} payment{rows.length > 1 ? 's' : ''} · {money(total)}</p>
      <div className="overflow-x-auto">
        <table className="w-full text-sm">
          <thead><tr><th className={th}>Time</th><th className={th}>For</th><th className={th}>Guest / payer</th><th className={th}>Method</th><th className={th}>Reference</th><th className={`${th} text-right`}>Amount</th></tr></thead>
          <tbody>
            {rows.map((r, i) => (
              <tr key={i} className={`border-t ${dark ? 'border-gray-700' : 'border-gray-100'}`}>
                <td className="px-3 py-2 whitespace-nowrap">{new Date(r.at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}</td>
                <td className="px-3 py-2">{DEPT[r.department] || r.department}</td>
                <td className="px-3 py-2">{r.payer || '—'}</td>
                <td className="px-3 py-2">{METHOD[r.method] || r.method}</td>
                <td className="px-3 py-2">{r.reference || '—'}</td>
                <td className="px-3 py-2 text-right font-semibold">{money(r.amount)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
};

export default FrontDeskDayPayments;
