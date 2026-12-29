// Daily sales report for the bar and restaurant: drinks (served from the bar) and food (served from the kitchen),
// each with its items, plus totals for the stock sheet. Pure functions with no imports, so they can be tested on their own.

// The same rule as the database's order_is_open(): not completed, or unpaid and not charged to a room.
export const orderIsOpen = (o) => {
  const status = String(o?.status || '');
  const paid = String(o?.payment_status || 'unpaid');
  const method = String(o?.payment_method || '');
  return !['completed', 'cancelled'].includes(status) || (status !== 'cancelled' && paid === 'unpaid' && method !== 'room_charge');
};

const toCents = (n) => Math.round((Number(n) || 0) * 100);
const fromCents = (c) => c / 100;

const emptySection = () => ({ items: [], quantity: 0, amount: 0, unpaid: 0, orders: 0 });

/**
 * orders: restaurant_orders rows for one business day, each with restaurant_order_items (and the line's menu item, with its station and category).
 * Cancelled orders and cancelled lines are left out. A line counts as food when its menu item is served from the kitchen, otherwise as a drink.
 * Each section lists one row per item and price (a price change during the day gives two rows), sorted by category, then name.
 */
export const buildSalesReport = (orders = [], mealOfOrder = null) => {
  const sections = { drinks: new Map(), food: new Map() };
  const sums = { drinks: { q: 0, c: 0, open: 0, orders: new Set() }, food: { q: 0, c: 0, open: 0, orders: new Set() } };
  let ordersCount = 0;
  // Optional breakdown by meal: mealOfOrder(order) returns 'breakfast' | 'lunch' | 'dinner' (or null).
  const mealSums = new Map();
  // Money taken off orders (discount) or given away (complimentary); orders hold the gross item total in their lines.
  const adj = { discountC: 0, compC: 0, discountOrders: 0, compOrders: 0 };
  for (const o of orders || []) {
    if (!o || o.status === 'cancelled') continue;
    const given = toCents(o.discount_amount);
    if (given > 0) {
      if (o.is_complimentary) { adj.compC += given; adj.compOrders += 1; } else { adj.discountC += given; adj.discountOrders += 1; }
    }
    const open = orderIsOpen(o);
    const meal = mealOfOrder ? mealOfOrder(o) : null;
    let counted = false;
    for (const line of o.restaurant_order_items || []) {
      if (!line || line.status === 'cancelled') continue;
      const menu = line.restaurant_menu_items || {};
      const key = menu.station === 'kitchen' ? 'food' : 'drinks';
      const qty = Number(line.quantity) || 0;
      const cents = line.total_price != null ? toCents(line.total_price) : toCents(line.unit_price) * qty;
      const id = `${line.menu_item_id || menu.name || '?'}|${toCents(line.unit_price)}`;
      const row = sections[key].get(id) || {
        name: menu.name || 'Item no longer on the menu',
        category: menu.restaurant_categories?.name || '',
        unit_price: fromCents(toCents(line.unit_price)),
        quantity: 0, cents: 0, unpaidCents: 0, meals: {},
      };
      row.quantity += qty; row.cents += cents; if (open) row.unpaidCents += cents;
      if (meal) {
        const m = row.meals[meal] || (row.meals[meal] = { quantity: 0, cents: 0 });
        m.quantity += qty; m.cents += cents;
        const t = mealSums.get(meal) || { cents: 0, quantity: 0, orders: new Set() };
        t.cents += cents; t.quantity += qty; t.orders.add(o.id); mealSums.set(meal, t);
      }
      sections[key].set(id, row);
      sums[key].q += qty; sums[key].c += cents; if (open) sums[key].open += cents; sums[key].orders.add(o.id);
      counted = true;
    }
    if (counted) ordersCount += 1;
  }
  const finish = (key) => {
    if (!sections[key].size) return emptySection();
    const items = [...sections[key].values()]
      .map(({ cents, unpaidCents, meals, ...r }) => ({
        ...r, amount: fromCents(cents), unpaid: fromCents(unpaidCents),
        meals: Object.fromEntries(Object.entries(meals).map(([k, v]) => [k, { quantity: v.quantity, amount: fromCents(v.cents) }])),
      }))
      .sort((a, b) => a.category.localeCompare(b.category) || a.name.localeCompare(b.name) || a.unit_price - b.unit_price);
    return { items, quantity: sums[key].q, amount: fromCents(sums[key].c), unpaid: fromCents(sums[key].open), orders: sums[key].orders.size };
  };
  const drinks = finish('drinks');
  const food = finish('food');
  return {
    drinks, food,
    total: fromCents(toCents(drinks.amount) + toCents(food.amount)),
    unpaid: fromCents(toCents(drinks.unpaid) + toCents(food.unpaid)),
    orders: ordersCount,
    adjustments: {
      discount: fromCents(adj.discountC), complimentary: fromCents(adj.compC),
      discountOrders: adj.discountOrders, complimentaryOrders: adj.compOrders,
      net: fromCents(toCents(drinks.amount) + toCents(food.amount) - adj.discountC - adj.compC),
    },
    // Sales per meal (drinks and food together); a meal with no sales is simply absent.
    meals: Object.fromEntries([...mealSums].map(([k, v]) => [k, { amount: fromCents(v.cents), quantity: v.quantity, orders: v.orders.size }])),
  };
};

/** Totals for one location's stock sheet rows (from stock_day_sheet). Values are at cost. */
export const stockSheetTotals = (rows = []) => rows.reduce((t, r) => {
  const cost = Number(r.unit_cost) || 0;
  const counted = r.counted !== null && r.counted !== undefined;
  return {
    items: t.items + 1,
    opening: t.opening + (Number(r.opening) || 0),
    received: t.received + (Number(r.received) || 0),
    sold: t.sold + (Number(r.sold) || 0),
    movedOut: t.movedOut + (Number(r.transferred_out) || 0),
    remaining: t.remaining + (Number(r.remaining) || 0),
    soldValue: fromCents(toCents(t.soldValue) + toCents((Number(r.sold) || 0) * cost)),
    remainingValue: fromCents(toCents(t.remainingValue) + toCents((Number(r.remaining) || 0) * cost)),
    counted: t.counted + (counted ? 1 : 0),
    short: t.short + (counted && Number(r.variance) < 0 ? 1 : 0),
    varianceValue: fromCents(toCents(t.varianceValue) + toCents(Number(r.variance_value) || 0)),
  };
}, { items: 0, opening: 0, received: 0, sold: 0, movedOut: 0, remaining: 0, soldValue: 0, remainingValue: 0, counted: 0, short: 0, varianceValue: 0 });
