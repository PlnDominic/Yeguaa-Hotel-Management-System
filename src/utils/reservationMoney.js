/** Deposit / total / balance for one reservation, from what the database already records. */
const num = (v) => { const n = Number(v); return Number.isFinite(n) ? n : 0; };
const r2 = (v) => Math.round(v * 100) / 100;

const nightsFor = (res, stayTypes = []) => {
  const st = stayTypes.find((s) => s.code === res.stay_type);
  if (st && st.kind === 'flat') return 1;
  const a = new Date(res.check_in_date), b = new Date(res.check_out_date);
  if (Number.isNaN(a) || Number.isNaN(b)) return 1;
  return Math.max(1, Math.ceil((b - a) / 86400000));
};

function reservationMoney(res, { checkins = [], settlements = [], stayTypes = [], advances = [] } = {}) {
  const settled = settlements.find((s) => s.reservation_id != null && String(s.reservation_id) === String(res.id));
  if (settled) {
    const deposit = num(settled.deposit_paid);
    return { total: r2(num(settled.total_due)), deposit: r2(deposit), balance: r2(num(settled.balance)), settled: true };
  }
  const status = String(res.status || '').toLowerCase();
  const nights = nightsFor(res, stayTypes);
  const total = /cancel|no[\s_-]*show/.test(status) ? num(res.cancellation_fee) : num(res.room_price) * nights;
  const mine = (r) => r.reservation_id != null && String(r.reservation_id) === String(res.id);
  // the deposit taken at the desk plus anything paid before arrival (a deposit refunded after a cancellation no longer counts;
  // one kept as a cancellation fee does, against that fee)
  const deposit = checkins.filter(mine).reduce((t, c) => t + num(c.deposit_amount), 0)
    + advances.filter((d) => mine(d) && d.outcome !== 'refunded').reduce((t, d) => t + num(d.amount), 0);
  return { total: r2(total), deposit: r2(deposit), balance: r2(Math.max(0, total - deposit)), settled: false };
}

module.exports = { reservationMoney, nightsFor };
