const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../../utils/salesReport.js'), 'utf8').replace(/export const /g, 'const ');
const { buildSalesReport, stockSheetTotals, orderIsOpen } = vm.runInNewContext(
  `${source}\n({ buildSalesReport, stockSheetTotals, orderIsOpen });`, { Math, Number, String, Map, Set },
);

const item = (name, station, category, quantity, unit_price, extra = {}) => ({
  menu_item_id: `${name}-id`, quantity, unit_price, total_price: quantity * unit_price, status: station === 'kitchen' ? 'pending' : 'delivered',
  restaurant_menu_items: { name, station, restaurant_categories: { name: category } }, ...extra,
});

test('drinks and food are split by where the item is served from, with item detail', () => {
  const r = buildSalesReport([
    { id: 'a', status: 'completed', payment_status: 'paid', payment_method: 'cash', restaurant_order_items: [
      item('Club Beer', 'bar', 'Beers', 2, 15), item('Jollof Rice', 'kitchen', 'Main Course', 1, 60.5),
    ] },
    { id: 'b', status: 'completed', payment_status: 'paid', payment_method: 'momo', restaurant_order_items: [item('Club Beer', 'bar', 'Beers', 3, 15)] },
  ]);
  assert.equal(r.drinks.amount, 75);
  assert.equal(r.drinks.quantity, 5);
  assert.equal(r.drinks.items.length, 1);
  assert.equal(r.drinks.items[0].quantity, 5);
  assert.equal(r.drinks.orders, 2);
  assert.equal(r.food.amount, 60.5);
  assert.equal(r.food.items[0].name, 'Jollof Rice');
  assert.equal(r.total, 135.5);
  assert.equal(r.orders, 2);
  assert.equal(r.unpaid, 0);
});

test('cancelled orders and cancelled lines are left out; unpaid orders are counted and shown as unpaid', () => {
  const r = buildSalesReport([
    { id: 'a', status: 'cancelled', restaurant_order_items: [item('Malt', 'bar', 'Soft drinks', 4, 10)] },
    { id: 'b', status: 'pending', payment_status: 'unpaid', restaurant_order_items: [
      item('Malt', 'bar', 'Soft drinks', 1, 10), item('Fanta', 'bar', 'Soft drinks', 1, 8, { status: 'cancelled' }),
    ] },
  ]);
  assert.equal(r.drinks.amount, 10);
  assert.equal(r.drinks.unpaid, 10);
  assert.equal(r.unpaid, 10);
  assert.equal(r.orders, 1);
  assert.equal(r.food.items.length, 0);
});

test('a price change during the day gives a separate row, and money adds up without drift', () => {
  const r = buildSalesReport([
    { id: 'a', status: 'completed', payment_status: 'paid', restaurant_order_items: [item('Water', 'bar', 'Water', 3, 0.1)] },
    { id: 'b', status: 'completed', payment_status: 'paid', restaurant_order_items: [item('Water', 'bar', 'Water', 1, 0.2)] },
  ]);
  assert.equal(r.drinks.items.length, 2);
  assert.equal(r.drinks.amount, 0.5);
});

test('items without a station (menu not migrated) count as drinks, like the End of Day bar total', () => {
  const r = buildSalesReport([{ id: 'a', status: 'completed', payment_status: 'paid', restaurant_order_items: [
    { menu_item_id: 'x', quantity: 1, unit_price: 5, total_price: 5, restaurant_menu_items: { name: 'Pie' } },
  ] }]);
  assert.equal(r.drinks.amount, 5);
  assert.equal(r.drinks.items[0].category, '');
});

test('order open rule matches the database', () => {
  assert.equal(orderIsOpen({ status: 'completed', payment_status: 'paid' }), false);
  assert.equal(orderIsOpen({ status: 'completed', payment_status: 'unpaid', payment_method: 'room_charge' }), false);
  assert.equal(orderIsOpen({ status: 'completed', payment_status: 'unpaid', payment_method: 'cash' }), true);
  assert.equal(orderIsOpen({ status: 'served', payment_status: 'paid' }), true);
});

test('stock sheet totals add up the columns and value at cost', () => {
  const t = stockSheetTotals([
    { opening: 10, received: 5, sold: 4, transferred_out: 0, remaining: 11, unit_cost: 7.5, counted: 10, variance: -1, variance_value: -7.5 },
    { opening: 3, received: 0, sold: 1, transferred_out: 1, remaining: 1, unit_cost: 2, counted: null, variance: null, variance_value: null },
  ]);
  assert.equal(t.items, 2);
  assert.equal(t.opening, 13);
  assert.equal(t.sold, 5);
  assert.equal(t.remaining, 12);
  assert.equal(t.remainingValue, 84.5);
  assert.equal(t.soldValue, 32);
  assert.equal(t.counted, 1);
  assert.equal(t.short, 1);
  assert.equal(t.varianceValue, -7.5);
});
