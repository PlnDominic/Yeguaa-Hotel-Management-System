import React, { useState } from 'react';
import supabase from '../../supabaseClient';
import { printRevenueReport } from '../../utils/revenueReportPrint';
import { Field, Grid, Notice, money, today, useAction, useLoad } from './shared';
import { DateField } from '../ui/DateField';

const METHOD = { cash: 'Cash', mobile_money: 'Mobile money', card: 'Card', bank: 'Bank', room_charge: 'Room charge' };
const SOURCE = { cash_up: 'Cash-up', bar_close: 'Bar End of Day', stock_count: 'Stock count' };

const useRange = () => {
  const [from, setFrom] = useState(today());
  const [to, setTo] = useState(today());
  return { from, to, setFrom, setTo };
};
const RangeFields = ({ s, range }) => (
  <>
    <Field s={s} label="From"><DateField className={s.input} value={range.from} onChange={(e) => range.setFrom(e.target.value)} /></Field>
    <Field s={s} label="To"><DateField className={s.input} value={range.to} onChange={(e) => range.setTo(e.target.value)} /></Field>
  </>
);

/** Revenue report for a day or any period, with the printable template. */
export const RevenueReportPanel = ({ s }) => {
  const range = useRange();
  const { message, setMessage } = useAction();
  const [r, , error] = useLoad(async () => {
    if (!range.from || !range.to || range.to < range.from) return null;
    const { data, error: e } = await supabase.rpc('revenue_report', { p_from: range.from, p_to: range.to });
    if (e) throw e;
    return data;
  }, [range.from, range.to]);
  const rooms = r?.rooms || {};

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-end gap-3">
        <RangeFields s={s} range={range} />
        <button type="button" className={s.ghost} disabled={!r} onClick={() => { if (!printRevenueReport(r, s.user?.fullName || s.user?.email)) setMessage({ ok: false, text: 'Allow pop-ups to print the report.' }); }}>Print report</button>
      </div>
      <Notice message={message || (error ? { ok: false, text: error } : null)} />
      {r && (
        <>
          <div className="grid gap-3 md:grid-cols-4">
            {[['Net revenue', r.net_revenue], ['Taxes and levies', r.tax_total], ['Gross (guests paid)', r.gross_revenue], ['Room revenue (net)', rooms.rooms_net_revenue]].map(([label, v]) => (
              <div key={label} className={`rounded-xl border p-4 ${s.card}`}><div className={`text-xs uppercase ${s.muted}`}>{label}</div><div className="mt-1 text-2xl font-semibold">{money(v)}</div></div>
            ))}
          </div>
          <div className="grid gap-4 md:grid-cols-2">
            <Grid s={s} head={['Department', 'Net revenue']} rows={[...(r.departments || []).map((d) => [d.name, money(d.net)]), ['Total', money(r.net_revenue)]]} />
            <Grid s={s} head={['Tax or levy', 'Collected']} rows={[...(r.taxes || []).map((t) => [t.name, money(t.amount)]), ['Total', money(r.tax_total)]]} />
            <Grid s={s} head={['Receipts by method', 'Amount']} rows={Object.entries(r.receipts_by_method || {}).map(([k, v]) => [METHOD[k] || k, money(v)])} empty="No receipts." />
            <Grid s={s} head={['Rooms', '']} rows={[
              ['Room nights sold / available', `${rooms.room_nights_sold} / ${rooms.room_nights_available}`],
              ['Occupancy', rooms.occupancy_pct == null ? '—' : `${rooms.occupancy_pct}%`],
              ['Average daily rate', rooms.adr == null ? '—' : money(rooms.adr)],
              ['RevPAR', rooms.revpar == null ? '—' : money(rooms.revpar)],
              ['Cash over / (short), cash-ups', money(r.cash_over_short)],
              ['Declared by waiters at End of Day', money(r.bar_declared_over_short)]]} />
          </div>
          <p className={`text-xs ${s.muted}`}>Room nights are counted from guest check-outs in the period.</p>
        </>
      )}
    </div>
  );
};

/** Every difference found in one list: cash-ups, bar End of Day declarations and stock counts. */
export const OverShortPanel = ({ s }) => {
  const range = useRange();
  const [r, , error] = useLoad(async () => {
    if (!range.from || !range.to || range.to < range.from) return null;
    const { data, error: e } = await supabase.rpc('over_short_report', { p_from: range.from, p_to: range.to });
    if (e) throw e;
    return data;
  }, [range.from, range.to]);

  // Who keeps coming up short: total by person.
  const byPerson = {};
  (r?.rows || []).forEach((x) => {
    const p = (byPerson[x.person_name] = byPerson[x.person_name] || { short: 0, over: 0, count: 0 });
    p.count += 1; if (Number(x.difference) < 0) p.short += Number(x.difference); else p.over += Number(x.difference);
  });

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-end gap-3"><RangeFields s={s} range={range} /></div>
      <Notice message={error ? { ok: false, text: error } : null} />
      {r && (
        <>
          <div className="grid gap-3 md:grid-cols-3">
            {[['Cash-ups (booked to Cash over and short)', r.cash_up_total], ['Declared at bar End of Day (not booked)', r.bar_close_total], ['Stock counts, valued at cost (not booked)', r.stock_total]].map(([label, v]) => (
              <div key={label} className={`rounded-xl border p-4 ${s.card}`}><div className={`text-xs uppercase ${s.muted}`}>{label}</div>
                <div className={`mt-1 text-2xl font-semibold ${Number(v) < 0 ? 'text-red-600' : ''}`}>{money(v)}</div></div>
            ))}
          </div>
          <Grid s={s} head={['Date', 'Source', 'Person', 'Area', 'Expected', 'Counted', 'Difference', 'Detail']}
            rows={r.rows.map((x) => [x.business_date, SOURCE[x.source] || x.source, x.person_name, x.area, money(x.expected), money(x.counted),
              <span key={x.business_date + x.person_id + x.source + x.detail} className={Number(x.difference) < 0 ? 'text-red-600' : 'text-amber-600'}>{money(x.difference)} {Number(x.difference) < 0 ? 'short' : 'over'}</span>, x.detail || ''])}
            empty="No differences in this period." />
          <Grid s={s} head={['Person', 'Times', 'Total short', 'Total over']}
            rows={Object.entries(byPerson).sort((a, b) => a[1].short - b[1].short).map(([name, p]) => [name, p.count, money(p.short), money(p.over)])} empty="" />
        </>
      )}
    </div>
  );
};
