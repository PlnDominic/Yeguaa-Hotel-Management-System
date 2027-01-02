import React, { useState } from 'react';
import supabase from '../../supabaseClient';
import { printRevenueReport } from '../../utils/revenueReportPrint';
import { Field, Grid, Kpis, Notice, money, today, useAction, useLoad } from './shared';
import { DateField } from '../ui/DateField';
import RoomReportTable from '../revenue/RoomReportTable';
import { fetchRoomRevenue, fetchSalesOrders } from '../../services/salesData';
import { buildSalesReport } from '../../utils/salesReport';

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
  // What was sold on those days (rooms by the night from check-in; food and drinks as the Daily Report counts them).
  const [sales, , salesError] = useLoad(async () => {
    if (!range.from || !range.to || range.to < range.from) return null;
    const [room, orders] = await Promise.all([fetchRoomRevenue(range.from, range.to), fetchSalesOrders(range.from, range.to)]);
    return { from: range.from, to: range.to, room, food: buildSalesReport(orders) };
  }, [range.from, range.to]);

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-end gap-3">
        <RangeFields s={s} range={range} />
        <button type="button" className={s.ghost} disabled={!r || !sales || sales.from !== r.from || sales.to !== r.to} onClick={() => { if (!printRevenueReport(r, s.user?.fullName || s.user?.email, sales)) setMessage({ ok: false, text: 'Allow pop-ups to print the report.' }); }}>Print report</button>
      </div>
      <Notice message={message || (error || salesError ? { ok: false, text: error || salesError } : null)} />
      {sales && (
        <section aria-label="Sales for the period" className="space-y-3">
          <h3 className="font-bold">Sales for the period (what was sold, taxes included)</h3>
          <Kpis items={[{ label: 'Rooms', value: money(sales.room.total) }, { label: 'Food and drinks', value: money(sales.food.adjustments.net) }, { label: 'Of which not yet paid (food and drinks)', value: money(sales.food.unpaid) }]} />
          <RoomReportTable room={sales.room} />
          <h3 className="font-bold pt-2">Money received and booked to the accounts</h3>
          <p className={`text-xs ${s.muted}`}>The figures below count money when it is taken, with taxes and levies shown separately, so they can differ from sales.</p>
        </section>
      )}
      {r && (
        <>
          <Kpis items={[{ label: 'Net revenue', value: money(r.net_revenue) }, { label: 'Taxes and levies', value: money(r.tax_total) }, { label: 'Gross (guests paid)', value: money(r.gross_revenue) }, { label: 'Room revenue (net)', value: money(rooms.rooms_net_revenue) }]} />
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
          <Kpis items={[['Cash-ups (booked to Cash over and short)', r.cash_up_total], ['Declared at bar End of Day (not booked)', r.bar_close_total], ['Stock counts, valued at cost (not booked)', r.stock_total]].map(([label, v]) => ({ label, value: money(v), tone: Number(v) < 0 ? 'bad' : undefined }))} />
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
