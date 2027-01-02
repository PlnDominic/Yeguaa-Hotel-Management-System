// Room revenue by the night. A stay earns its nightly rate on the check-in day and on every night after it,
// so a guest who checks in today is in today's figure. Pure functions with no imports, so they can be tested on their own.
// Hotel time is Ghana (UTC), so a date is the first ten characters of an ISO timestamp.

const DAY = 86400000;
const day = (ts) => (ts ? new Date(ts).toISOString().slice(0, 10) : null);
const addDays = (d, n) => new Date(Date.parse(`${d}T00:00:00Z`) + n * DAY).toISOString().slice(0, 10);
const toCents = (n) => Math.round((Number(n) || 0) * 100);

// Check-out bills the whole bill split over the nights; any odd pesewas go on the first night.
const settledNights = (s) => {
  const first = day(s.check_in_date);
  const count = Math.max(1, Number(s.nights) || 1);
  const total = toCents(s.room_total);
  const each = Math.floor(total / count);
  return Array.from({ length: count }, (_, i) => ({ date: addDays(first, i), cents: i === 0 ? total - each * (count - 1) : each }));
};

// A guest still in the house: every night from check-in up to today. Nothing for tonight on the day they are due to leave.
const inHouseNights = ({ arrived, leaves, rate, flat }, today) => {
  const first = day(arrived);
  if (first > today) return [];
  if (flat) return [{ date: first, cents: toCents(rate) }];
  const out = day(leaves);
  const nights = [];
  for (let d = first; d <= today; d = addDays(d, 1)) {
    if (d !== first && d === today && out === today) break;
    nights.push({ date: d, cents: toCents(rate) });
  }
  return nights;
};

/**
 * guests and reservations: rows with status 'Checked In'. settlements: checkout_settlements rows. rooms: rooms rows.
 * from / to / today: 'YYYY-MM-DD'. Returns one line per room stay with revenue in the period, every room-night, and the total.
 */
export const buildRoomRevenue = ({ guests = [], reservations = [], settlements = [], invoices = [], rooms = [], flatStayTypes = [], from, to, today }) => {
  const roomById = new Map(rooms.map((r) => [String(r.id), r]));
  const settled = new Set(settlements.map((s) => s.stay_id).filter(Boolean));
  const stays = [];

  for (const s of settlements) {
    if (!s.check_in_date) continue;
    const nights = settledNights(s);
    const late = toCents(s.late_checkout_fee);
    if (late > 0) nights.push({ date: day(s.check_out_date) || nights[nights.length - 1].date, cents: late, late: true });
    stays.push({ key: s.id, stayId: s.stay_id, left: day(s.check_out_date), roomId: s.room_id, guest: s.guest_name, arrived: s.check_in_date, rate: Number(s.room_rate) || 0, status: 'Checked out', nights });
  }

  // One current guest per room: the newest record, as check-out does.
  const current = new Map();
  [...guests].sort((a, b) => String(b.created_at).localeCompare(String(a.created_at)))
    .forEach((g) => { if (!current.has(String(g.room))) current.set(String(g.room), g); });
  for (const [roomId, g] of current) {
    if (g.folio_stay_id && settled.has(g.folio_stay_id)) continue;
    const booking = reservations.find((r) => String(r.room_id) === roomId);
    const arrived = g.folio_started_at || g.check_in || g.created_at;
    const billed = invoices.find((v) => v.stay_id && v.stay_id === (g.folio_stay_id || booking?.id) && v.status !== 'Cancelled');
    const rate = Number(billed?.room_rate) || Number(booking?.room_price) || Number(g.agreed_rate) || Number(roomById.get(roomId)?.price) || 0;
    const flat = flatStayTypes.includes(booking?.stay_type || g.stay_type);
    stays.push({
      key: g.id, stayId: g.folio_stay_id || booking?.id, roomId, guest: g.name, arrived, rate, status: 'In house',
      nights: inHouseNights({ arrived, leaves: booking?.check_out_date || g.check_out, rate, flat }, today),
    });
  }

  const lines = [];
  const departed = [];
  const nightly = [];
  for (const stay of stays) {
    const inRange = stay.nights.filter((n) => n.date >= from && n.date <= to && n.date <= today);
    const room = roomById.get(String(stay.roomId));
    const base = {
      room: String(room?.room_number ?? stay.roomId ?? '?'), type: room?.type || '', guest: stay.guest || 'Guest',
      checkIn: day(stay.arrived), rate: stay.rate, status: stay.status,
    };
    const cents = inRange.reduce((a, n) => a + n.cents, 0);
    const before = stay.nights.filter((n) => n.date < from).reduce((a, n) => a + n.cents, 0) / 100;
    const line = { ...base, key: stay.key, stayId: stay.stayId, before, nights: inRange.filter((n) => !n.late).length, amount: cents / 100 };
    // A guest who leaves in the period may have no night in it, but the money they pay belongs on that day's report.
    if (!inRange.length) { if (stay.left >= from && stay.left <= to) departed.push(line); continue; }
    lines.push(line);
    inRange.forEach((n, i) => nightly.push({ ...base, id: `${stay.key}-${i}`, date: n.date, amount: n.cents / 100, late: !!n.late }));
  }
  lines.sort((a, b) => a.room.localeCompare(b.room, undefined, { numeric: true }) || a.checkIn.localeCompare(b.checkIn));
  return { lines, departed, nightly, total: lines.reduce((a, l) => a + toCents(l.amount), 0) / 100 };
};

/**
 * Each room line's account for one business day: owed at the start, the day's revenue, room money received, owed at the
 * end (negative = paid ahead). receipts: invoice_receipts rows. folios: stayId -> checkout_folio() result for guests still
 * in the house (its deposit_paid is every payment taken on the stay so far). Deposits count from the check-in day.
 * Money at check-out goes to food and other charges first, the rest to the room. Figures are null when they cannot be read.
 */
export const roomAccounts = ({ lines = [], settlements = [], receipts = [], folios = {}, date }) => {
  const settlementById = new Map(settlements.map((s) => [s.id, s]));
  return lines.map((line) => {
    const s = settlementById.get(line.key);
    const own = receipts.filter((r) => line.stayId && r.stay_id === line.stayId).map((r) => ({ date: day(r.created_at), cents: toCents(r.amount) }));
    const receiptCents = own.reduce((a, r) => a + r.cents, 0);
    let paid;
    if (s) {
      const left = day(s.check_out_date);
      const deposit = toCents(s.deposit_paid) - toCents(s.billing_paid_applied);
      const atDesk = toCents(s.payment_received) + Math.min(0, toCents(s.balance)) - toCents(s.extras_total);
      paid = [...own, { date: line.checkIn, cents: deposit }, { date: left, cents: atDesk }];
    } else {
      const folio = folios[line.stayId];
      if (!folio) return { ...line, owedBefore: null, received: null, owed: null };
      paid = [...own, { date: line.checkIn, cents: toCents(folio.deposit_paid) - receiptCents }];
    }
    const sumOf = (test) => paid.filter((p) => test(p.date)).reduce((a, p) => a + p.cents, 0);
    const owedBefore = toCents(line.before) - sumOf((d) => d < date);
    const received = sumOf((d) => d === date);
    return { ...line, owedBefore: owedBefore / 100, received: received / 100, owed: (owedBefore + toCents(line.amount) - received) / 100 };
  });
};

/**
 * Until migration 20261239 is run, revenue_report() books a room only at check-out. This swaps that for the nightly room revenue of the day.
 * booked: the tax splits of the stays checked out that day (what the ledger holds for rooms). nightly: the tax split of the day's room revenue.
 * Each split is { net, tax }.
 */
export const withNightlyRooms = (rev, { booked = [], nightly }) => {
  if (!rev) return rev;
  const old = (rev.departments || []).find((d) => d.code === '4000');
  const net = toCents(rev.net_revenue) - toCents(old?.net) + toCents(nightly.net);
  const tax = toCents(rev.tax_total) - booked.reduce((a, b) => a + toCents(b.tax), 0) + toCents(nightly.tax);
  const departments = [{ code: '4000', name: old?.name || 'Rooms revenue', net: nightly.net }, ...(rev.departments || []).filter((d) => d.code !== '4000')];
  return { ...rev, departments, net_revenue: net / 100, tax_total: tax / 100, gross_revenue: (net + tax) / 100 };
};
