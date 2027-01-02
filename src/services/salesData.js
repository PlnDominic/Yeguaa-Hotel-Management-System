// What was sold between two business dates, loaded the same way for the Revenue page, the accounting Revenue report
// and the room report, so their figures match the Food & Beverage Daily Report.
import supabase from '../supabaseClient';
import { buildRoomRevenue } from '../utils/roomRevenue';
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
  const [rooms, guests, reservations, settlements, flat] = await Promise.all([
    all(() => supabase.from('rooms').select('id, room_number, type, price').order('id')),
    all(() => supabase.from('guests').select('*').eq('status', 'Checked In').order('id')),
    all(() => supabase.from('reservations').select('*').eq('status', 'Checked In').order('id')),
    all(() => supabase.from('checkout_settlements').select('*').gte('check_out_date', `${from}T00:00:00Z`).order('id')),
    supabase.from('stay_types').select('code').eq('kind', 'flat'),
  ]);
  return buildRoomRevenue({
    rooms, guests, reservations, settlements, flatStayTypes: (flat.data || []).map((s) => s.code),
    from, to, today: accraDate(),
  });
};
