import React, { useState } from 'react';
import { Link } from 'react-router-dom';
import DashboardLayout from './DashboardLayout';
import supabase from '../supabaseClient';
import { Notice, Section, StatCard, daysAgo, money, monthStart, today, useFinanceStyles, useLoad } from './finance/shared';

const RANGES = { today: ['Today', () => today()], week: ['7 days', () => daysAgo(6)], month: ['This month', () => monthStart()] };
const METHOD_LABEL = { cash: 'Cash', mobile_money: 'Mobile money', card: 'Card', bank: 'Bank', room_charge: 'Room charge' };
const DEPT_LABEL = { '4000': 'Rooms', '4100': 'Restaurant', '4200': 'Bar', '4300': 'Pool', '4400': 'Other' };

// One row per item with a bar showing its share of the total.
const BarList = ({ s, rows, empty, color }) => {
  const total = rows.reduce((sum, r) => sum + (Number(r.amount) || 0), 0);
  if (rows.length === 0) return <p className={`text-sm ${s.muted}`}>{empty}</p>;
  return (
    <div className="space-y-4">
      {rows.map((r) => {
        const amount = Number(r.amount) || 0;
        const pct = total > 0 ? Math.max(0, Math.min(100, (amount / total) * 100)) : 0;
        return (
          <div key={r.label}>
            <div className="flex justify-between text-sm mb-1">
              <span>{r.label}</span>
              <span className="tabular-nums font-medium">{money(amount) || 'GH₵0.00'}</span>
            </div>
            <div className={`h-2 rounded-full ${s.dark ? 'bg-slate-700' : 'bg-gray-200'}`}>
              <div className={`h-2 rounded-full ${color}`} style={{ width: `${pct}%` }}></div>
            </div>
          </div>
        );
      })}
    </div>
  );
};

const CheckRow = ({ s, label, value, bad }) => (
  <div className={`flex items-center justify-between py-2 border-b last:border-b-0 ${s.dark ? 'border-slate-700' : 'border-gray-200'}`}>
    <span className="text-sm">{label}</span>
    <span className={`text-sm font-semibold tabular-nums px-2 py-0.5 rounded-full ${bad ? 'bg-red-500/15 text-red-500' : s.dark ? 'bg-slate-700 text-gray-200' : 'bg-gray-100 text-gray-700'}`}>{value}</span>
  </div>
);

const ACTIONS = [
  ['/controls', 'fa-shield-alt', 'Control Centre', 'from-blue-500 to-blue-700 border-blue-400/40 hover:from-blue-700 hover:to-blue-900', 'bg-blue-400/40'],
  ['/accounting', 'fa-book', 'Accounting', 'from-green-500 to-green-700 border-green-400/40 hover:from-green-700 hover:to-green-900', 'bg-green-400/40'],
  ['/cash', 'fa-cash-register', 'Cash', 'from-yellow-500 to-amber-700 border-yellow-400/40 hover:from-yellow-700 hover:to-amber-900', 'bg-yellow-400/40'],
];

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
  const foodCost = d?.food_cost_pct;
  const profitBad = Number(d?.net_profit) < 0;
  const cashBad = Number(d?.cash_up_variance) < 0;
  const departments = Object.entries(d?.revenue_by_account || {}).map(([code, v]) => ({ label: DEPT_LABEL[code] || v.name, amount: v.amount }));
  const methods = Object.entries(d?.collections_by_method || {}).map(([m, v]) => ({ label: METHOD_LABEL[m] || m, amount: v }));

  return (
    <DashboardLayout activeLink="Owner" title="Owner dashboard">
      <div className="relative z-10">
        <div className="max-w-[1440px] mx-auto">
          <div className="flex flex-wrap items-center gap-2 mb-6">
            {Object.entries(RANGES).map(([id, [label]]) => (
              <button key={id} type="button" onClick={() => setRange(id)} className={`rounded-lg px-4 py-2 text-sm font-medium ${range === id ? 'bg-orange-500 text-white' : s.ghost}`}>{label}</button>
            ))}
            <button type="button" onClick={reload} className={s.ghost} aria-label="Refresh">↻</button>
          </div>
          {error && <div className="mb-6"><Notice message={{ ok: false, text: error }} /></div>}
          {!d && !error && <p className={s.muted}>Loading…</p>}

          {d && (
            <>
              {(Number(flags.open) > 0 || Number(d.pending_approvals) > 0) && (
                <Link to="/controls" className="block rounded-xl border border-red-300 bg-red-50 p-4 text-red-800 mb-6 shadow-lg">
                  <strong>{flags.open || 0} open red flag{Number(flags.open) === 1 ? '' : 's'}</strong>
                  {Number(flags.high) > 0 && <span> ({flags.high} high)</span>}
                  {Number(d.pending_approvals) > 0 && <span> · {d.pending_approvals} approval{Number(d.pending_approvals) === 1 ? '' : 's'} waiting</span>}
                  <span className="float-right">Review →</span>
                </Link>
              )}

              <div className="grid grid-cols-1 md:grid-cols-4 gap-4 mb-6 am-overview">
                <StatCard color="blue" icon="fa-money-bill-wave" label="Revenue" value={money(d.revenue) || 'GH₵0.00'} sub="All departments" />
                <StatCard color={profitBad ? 'red' : 'green'} icon="fa-chart-line" label="Net profit" value={money(d.net_profit) || 'GH₵0.00'} sub={`Cost of sales ${money(d.cost_of_sales) || 'GH₵0.00'} · expenses ${money(d.expenses) || 'GH₵0.00'}`} />
                <StatCard color="purple" icon="fa-bed" label="Occupancy" value={`${occ.rate ?? 0}%`} sub={`${occ.occupied ?? 0} of ${occ.rooms ?? 0} rooms`} />
                <StatCard color={foodCost > 40 ? 'red' : 'amber'} icon="fa-utensils" label="Food cost" value={foodCost == null ? '–' : `${foodCost}%`} sub="Cost of sales ÷ restaurant + bar sales" />
              </div>

              <div className="grid grid-cols-1 md:grid-cols-4 gap-4 mb-6 am-overview">
                <StatCard color="cyan" icon="fa-hand-holding-usd" label="Owed to us" value={money(d.receivables) || 'GH₵0.00'} sub="Approved balances at check-out" />
                <StatCard color="amber" icon="fa-file-invoice-dollar" label="We owe suppliers" value={money(d.payables) || 'GH₵0.00'} sub="Accounts payable balance" />
                <StatCard color={cashBad ? 'red' : 'blue'} icon="fa-cash-register" label="Cash-up difference" value={money(d.cash_up_variance) || 'GH₵0.00'} sub="Cash counted minus expected" />
                <StatCard color="cyan" icon="fa-swimming-pool" label="Pool visitors" value={d.pool_visitors ?? 0} sub="In this period" />
              </div>

              <div className="grid grid-cols-1 md:grid-cols-3 gap-6 mb-8">
                {ACTIONS.map(([to, icon, label, look, iconBg]) => (
                  <Link key={to} to={to} className={`bg-gradient-to-r ${look} text-white rounded-lg p-4 flex items-center justify-center space-x-2 transition-all duration-300 shadow-lg border backdrop-blur-sm`}>
                    <div className={`${iconBg} p-2 rounded-lg mr-2`}><i className={`fas ${icon}`}></i></div>
                    <span>{label}</span>
                  </Link>
                ))}
              </div>

              <div className="grid grid-cols-1 lg:grid-cols-3 gap-8">
                <Section s={s} icon="fa-chart-pie" title="Sales by department">
                  <BarList s={s} rows={departments} empty="No sales recorded in this period." color="bg-blue-500" />
                </Section>
                <Section s={s} icon="fa-wallet" title="Money received by method">
                  <BarList s={s} rows={methods} empty="No payments recorded in this period." color="bg-green-500" />
                </Section>
                <Section s={s} icon="fa-clipboard-check" title="Stock and reconciliation">
                  <CheckRow s={s} label="Low stock items" value={d.stock?.low ?? 0} bad={Number(d.stock?.low) > 0} />
                  <CheckRow s={s} label="Negative stock items" value={d.stock?.negative ?? 0} bad={Number(d.stock?.negative) > 0} />
                  <CheckRow s={s} label="Unmatched bank lines" value={d.unreconciled_statement_lines ?? 0} bad={Number(d.unreconciled_statement_lines) > 0} />
                </Section>
              </div>
            </>
          )}
        </div>
      </div>
    </DashboardLayout>
  );
};

export default OwnerDashboardPage;
