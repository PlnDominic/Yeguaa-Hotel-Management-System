// What was sold between two business dates, loaded the same way for the Revenue page, the accounting Revenue report
// and the room report, so their figures match the Food & Beverage Daily Report.
import supabase from '../supabaseClient';
import { buildRoomRevenue, roomAccounts, withNightlyRooms } from '../utils/roomRevenue';
import { splitInclusive, departmentTaxed, DEFAULT_COMPONENTS, DEFAULT_DEPARTMENTS } from '../utils/tax';
import { accraDate } from '../hooks/useMyDay';

const PAGE = 1000;
const all = async (query) => {
  const out = [];
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await query().range(from, from + PAGE - 1);
    if (error) throw error;
    out.push(...(data || []));
    if (!data || data.length < PAGE) return out;
  }
};

/** Every order of the business days, cancelled ones left out, with its lines: the Daily Report's rule. */
export const fetchSalesOrders = async (from, to) => {
  const run = (extra) => all(() => supabase.from('restaurant_orders')
    .select(`id, created_at, business_date, status, payment_status, payment_method, total_amount, order_type, table_number, room_number, bar_location, ${extra}restaurant_order_items(menu_item_id, quantity, unit_price, total_price, status, restaurant_menu_items(name, station, restaurant_categories(name)))`)
    .gte('business_date', from).lte('business_date', to).neq('status', 'cancelled').order('created_at').order('id'));
  try {
    return await run('discount_amount, is_complimentary, ');
  } catch (e) {
    // The discount columns arrive with migration 20261237; until it is run, load without them.
    if (!/discount_amount|is_complimentary/.test(e?.message || '')) throw e;
    return run('');
  }
};

/** Room revenue by room for the period (see utils/roomRevenue). */
export const fetchRoomRevenue = async (from, to) => {
  const [rooms, guests, reservations, settlements, flat, invoices] = await Promise.all([
    all(() => supabase.from('rooms').select('id, room_number, type, price').order('id')),
    all(() => supabase.from('guests').select('*').eq('status', 'Checked In').order('id')),
    all(() => supabase.from('reservations').select('*').eq('status', 'Checked In').order('id')),
    all(() => supabase.from('checkout_settlements').select('*').gte('check_out_date', `${from}T00:00:00Z`).order('id')),
    supabase.from('stay_types').select('code').eq('kind', 'flat'),
    supabase.from('invoices').select('stay_id, room_rate, status').not('stay_id', 'is', null),
  ]);
  const revenue = buildRoomRevenue({
    rooms, guests, reservations, settlements, invoices: invoices.data || [], flatStayTypes: (flat.data || []).map((s) => s.code),
    from, to, today: accraDate(),
  });
  return { ...revenue, settlements, rooms };
};

/**
 * One business day for the Daily Report: each room's revenue, money received and amount owed, and revenue_report()'s
 * figures. booksByNight: the ledger already books rooms by the night (migration 20261239), so they are used as they are.
 */
export const fetchDailyRooms = async (date, rev, booksByNight) => {
  const { lines: staying, departed, total, settlements, rooms } = await fetchRoomRevenue(date, date);
  const lines = [...staying, ...departed];
  const stayIds = lines.map((l) => l.stayId).filter(Boolean);
  const receipts = stayIds.length ? await all(() => supabase.from('invoice_receipts').select('id, stay_id, amount, created_at').in('stay_id', stayIds).order('id')) : [];

  // The folio is what check-out would show today: its payments include deposits and Billing receipts.
  const folios = {};
  const settledIds = new Set(settlements.map((s) => s.id));
  await Promise.all(lines.filter((l) => !settledIds.has(l.key)).map(async (l) => {
    const room = rooms.find((r) => String(r.room_number) === l.room);
    if (!room) return;
    const { data } = await supabase.rpc('checkout_folio', { p_room: room.id });
    if (data && data.stay_id === l.stayId) folios[l.stayId] = data;
  }));

  let revenue = rev;
  if (!booksByNight) {
    const { data: settings } = await supabase.from('hotel_settings').select('key, value').in('key', ['tax_components', 'tax_departments']);
    const by = Object.fromEntries((settings || []).map((r) => [r.key, r.value]));
    const split = (amount) => splitInclusive(amount, by.tax_components || DEFAULT_COMPONENTS, departmentTaxed('rooms', by.tax_departments || DEFAULT_DEPARTMENTS));
    const booked = settlements
      .filter((s) => s.check_out_date && new Date(s.check_out_date).toISOString().slice(0, 10) === date)
      .map((s) => split(Number(s.room_total || 0) + Number(s.late_checkout_fee || 0)));
    revenue = withNightlyRooms(rev, { booked, nightly: split(total) });
  }

  return { total, revenue, booksByNight, lines: roomAccounts({ lines, settlements, receipts, folios, date }) };
};
