import { fetchDailyRooms } from '../services/salesData';

// Everything a manager wants to see about one business day. Every part is optional: a part the user may not read is left out, not faked.
export const fetchDailyReport = async (supabase, date) => {
  const nextDay = new Date(`${date}T00:00:00Z`); nextDay.setUTCDate(nextDay.getUTCDate() + 1);
  const next = nextDay.toISOString().slice(0, 10);
  const ok = (r) => (r && !r.error ? r.data : null);
  // Book any nights not yet in the ledger. It fails until migration 20261239 is run.
  const booksByNight = !(await supabase.rpc('post_room_nights')).error;
  const [rev, pay, arr, dep, inh, fd, bar, exp, rooms] = await Promise.all([
    supabase.rpc('revenue_report', { p_from: date, p_to: date }),
    supabase.from('payments').select('department, method, amount').eq('business_date', date),
    supabase.from('reservations').select('id', { count: 'exact', head: true }).gte('check_in_date', date).lt('check_in_date', next).neq('status', 'Cancelled'),
    supabase.from('reservations').select('id', { count: 'exact', head: true }).gte('check_out_date', date).lt('check_out_date', next).neq('status', 'Cancelled'),
    supabase.from('reservations').select('id', { count: 'exact', head: true }).eq('status', 'Checked In'),
    supabase.from('frontdesk_closes').select('*').eq('business_date', date).order('user_name'),
    supabase.from('waiter_day_closes').select('*').eq('business_date', date).order('server_name'),
    supabase.from('expenses').select('expense_no, payee, description, amount, paid_from, status').eq('expense_date', date).order('expense_no'),
    supabase.from('rooms').select('id', { count: 'exact', head: true }),
  ]);
  const payments = ok(pay) || [];
  const byDept = {}; const byMethod = {};
  for (const p of payments) {
    byDept[p.department] = (byDept[p.department] || 0) + Number(p.amount || 0);
    byMethod[p.method] = (byMethod[p.method] || 0) + Number(p.amount || 0);
  }
  const day = await fetchDailyRooms(date, ok(rev), booksByNight);
  const details = booksByNight ? ok(await supabase.rpc('room_day_details', { p_date: date })) : null;
  return {
    date,
    revenue: day.revenue,
    rooms: { total: day.total, lines: day.lines, booksByNight, details },
    payments: { count: payments.length, byDept, byMethod, total: payments.reduce((s, p) => s + Number(p.amount || 0), 0) },
    arrivals: arr?.error ? null : arr.count, departures: dep?.error ? null : dep.count,
    inHouse: inh?.error ? null : inh.count, totalRooms: rooms?.error ? null : rooms.count,
    frontdeskCloses: ok(fd) || [], barCloses: ok(bar) || [], expenses: ok(exp) || [],
  };
};

// The printed and saved daily report are the same PDF.
export { buildDailyReportPdf as dailyReportPdf } from './reportPdf';
