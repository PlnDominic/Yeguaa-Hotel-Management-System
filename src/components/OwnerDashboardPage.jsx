import React, { useState } from 'react';
import { Link } from 'react-router-dom';
import DashboardLayout from './DashboardLayout';
import supabase from '../supabaseClient';
import { Notice, daysAgo, money, monthStart, today, useFinanceStyles, useLoad } from './finance/shared';

const RANGES = { today: ['Today', () => today()], week: ['7 days', () => daysAgo(6)], month: ['This month', () => monthStart()] };
const METHOD_LABEL = { cash: 'Cash', mobile_money: 'Mobile money', card: 'Card', bank: 'Bank', room_charge: 'Room charge' };
const DEPT_LABEL = { '4000': 'Rooms', '4100': 'Restaurant', '4200': 'Bar', '4300': 'Pool', '4400': 'Other' };

const Tile = ({ label, value, sub, tone, s }) => (
  <div className={`rounded-2xl border p-4 ${s.card}`}>
    <div className={`text-xs uppercase tracking-wide ${s.muted}`}>{label}</div>
    <div className={`mt-1 text-2xl font-semibold tabular-nums ${tone === 'bad' ? 'text-red-600' : tone === 'good' ? 'text-emerald-600' : ''}`}>{value}</div>
    {sub && <div className={`mt-1 text-xs ${s.muted}`}>{sub}</div>}
  </div>
);

const OwnerDashboardPage = () => {
  const s = useFinanceStyles();
  const [range, setRange] = useState('today');
  const [d, reload, error] = useLoad(async () => {
    const { data, error: e } = await supabase.rpc('owner_dashboard', { p_from: RANGES[range][1](), p_to: today() });
    if (e) throw e;
    return data;
  }, [range]);

  if (!s.isManager) return <DashboardLayout activeLink="Owner" title="Owner dashboard"><div className="p-6">The owner dashboard is open to the owner and managers.</div></DashboardLayout>;

  const flags = d?.red_flags || {};
  const occ = d?.occupancy || {};
  const collections = Object.entries(d?.collections_by_method || {});
  const revenue = Object.entries(d?.revenue_by_account || {});
  const foodCost = d?.food_cost_pct;

  return (
    <DashboardLayout activeLink="Owner" title="Owner dashboard">
      <div className="mx-auto max-w-3xl space-y-4 p-4">
        <div className="flex gap-2">
          {Object.entries(RANGES).map(([id, [label]]) => (
            <button key={id} type="button" onClick={() => setRange(id)} className={`flex-1 rounded-xl px-3 py-2 text-sm font-medium ${range === id ? 'bg-orange-500 text-white' : s.ghost}`}>{label}</button>
          ))}
          <button type="button" onClick={reload} className={s.ghost} aria-label="Refresh">↻</button>
        </div>
        {error && <Notice message={{ ok: false, text: error }} />}
        {!d && !error && <p className={s.muted}>Loading…</p>}

        {d && (
          <>
            {(Number(flags.open) > 0 || Number(d.pending_approvals) > 0) && (
              <Link to="/controls" className="block rounded-2xl border border-red-300 bg-red-50 p-4 text-red-800">
                <strong>{flags.open || 0} open red flag{Number(flags.open) === 1 ? '' : 's'}</strong>
                {Number(flags.high) > 0 && <span> ({flags.high} high)</span>}
                {Number(d.pending_approvals) > 0 && <span> · {d.pending_approvals} approval{Number(d.pending_approvals) === 1 ? '' : 's'} waiting</span>}
                <span className="float-right">Review →</span>
              </Link>
            )}

            <div className="grid grid-cols-2 gap-3">
              <Tile s={s} label="Revenue" value={money(d.revenue)} />
              <Tile s={s} label="Net profit" value={money(d.net_profit)} tone={Number(d.net_profit) < 0 ? 'bad' : 'good'} sub={`Cost of sales ${money(d.cost_of_sales)} · expenses ${money(d.expenses)}`} />
              <Tile s={s} label="Occupancy" value={`${occ.rate ?? 0}%`} sub={`${occ.occupied ?? 0} of ${occ.rooms ?? 0} rooms`} />
              <Tile s={s} label="Food cost" value={foodCost == null ? '–' : `${foodCost}%`} tone={foodCost > 40 ? 'bad' : undefined} sub="Cost of sales ÷ restaurant + bar sales" />
              <Tile s={s} label="Owed to us" value={money(d.receivables)} sub="Approved balances at check-out" />
              <Tile s={s} label="We owe suppliers" value={money(d.payables)} />
              <Tile s={s} label="Cash-up difference" value={money(d.cash_up_variance)} tone={Number(d.cash_up_variance) < 0 ? 'bad' : undefined} />
              <Tile s={s} label="Pool visitors" value={d.pool_visitors} />
            </div>

            <div className={`rounded-2xl border p-4 ${s.card}`}>
              <div className={`mb-2 text-xs uppercase tracking-wide ${s.muted}`}>Sales by department</div>
              {revenue.length === 0 && <p className={`text-sm ${s.muted}`}>No sales recorded in this period.</p>}
              {revenue.map(([code, v]) => (
                <div key={code} className="flex justify-between py-1 text-sm"><span>{DEPT_LABEL[code] || v.name}</span><span className="tabular-nums">{money(v.amount)}</span></div>
              ))}
            </div>

            <div className={`rounded-2xl border p-4 ${s.card}`}>
              <div className={`mb-2 text-xs uppercase tracking-wide ${s.muted}`}>Money received by method</div>
              {collections.length === 0 && <p className={`text-sm ${s.muted}`}>No payments recorded in this period.</p>}
              {collections.map(([m, v]) => (
                <div key={m} className="flex justify-between py-1 text-sm"><span>{METHOD_LABEL[m] || m}</span><span className="tabular-nums">{money(v)}</span></div>
              ))}
            </div>

            <div className="grid grid-cols-3 gap-3">
              <Tile s={s} label="Low stock" value={d.stock?.low ?? 0} tone={Number(d.stock?.low) > 0 ? 'bad' : undefined} />
              <Tile s={s} label="Negative stock" value={d.stock?.negative ?? 0} tone={Number(d.stock?.negative) > 0 ? 'bad' : undefined} />
              <Tile s={s} label="Unmatched bank lines" value={d.unreconciled_statement_lines ?? 0} />
            </div>
          </>
        )}
      </div>
    </DashboardLayout>
  );
};

export default OwnerDashboardPage;
