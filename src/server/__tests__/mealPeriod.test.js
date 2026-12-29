const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (f) => fs.readFileSync(path.join(__dirname, '../../utils', f), 'utf8').replace(/export const /g, 'const ');
const { mealOf } = vm.runInNewContext(`${read('mealPeriod.js')}\n({ mealOf });`, { Intl, Date, Number, Math });
const { buildSalesReport } = vm.runInNewContext(`${read('salesReport.js')}\n({ buildSalesReport });`, { Math, Number, String, Map, Set, Object });

test('sales are put under breakfast, lunch or dinner by the hour they were rung up (Accra time)', () => {
  assert.equal(mealOf('2026-12-29T09:00:00Z'), 'breakfast');
  assert.equal(mealOf('2026-12-29T05:00:00Z'), 'breakfast');
  assert.equal(mealOf('2026-12-29T11:59:00Z'), 'breakfast');
  assert.equal(mealOf('2026-12-29T12:00:00Z'), 'lunch');
  assert.equal(mealOf('2026-12-29T13:00:00Z'), 'lunch');
  assert.equal(mealOf('2026-12-29T16:59:00Z'), 'lunch');
  assert.equal(mealOf('2026-12-29T17:00:00Z'), 'dinner');
  assert.equal(mealOf('2026-12-29T19:00:00Z'), 'dinner');
  assert.equal(mealOf('2026-12-30T01:30:00Z'), 'dinner'); // a late-night sale still belongs to the evening
  assert.equal(mealOf('2026-12-30T04:59:00Z'), 'dinner');
  assert.equal(mealOf(null), null);
  assert.equal(mealOf('not a date'), null);
});

const line = (name, station, qty, price) => ({
  menu_item_id: name, quantity: qty, unit_price: price, total_price: qty * price, status: 'delivered',
  restaurant_menu_items: { name, station, restaurant_categories: { name: 'X' } },
});

test('the report totals each meal and shows every item\'s quantity per meal', () => {
  const orders = [
    { id: 'a', created_at: '2026-12-29T09:00:00Z', status: 'completed', payment_status: 'paid', restaurant_order_items: [line('Tea', 'bar', 2, 5), line('Eggs', 'kitchen', 1, 20)] },
    { id: 'b', created_at: '2026-12-29T13:10:00Z', status: 'completed', payment_status: 'paid', restaurant_order_items: [line('Tea', 'bar', 1, 5)] },
    { id: 'c', created_at: '2026-12-29T19:00:00Z', status: 'completed', payment_status: 'paid', restaurant_order_items: [line('Tea', 'bar', 4, 5), line('Jollof', 'kitchen', 2, 60)] },
  ];
  const r = buildSalesReport(orders, (o) => (o.created_at.includes('T09') ? 'breakfast' : o.created_at.includes('T13') ? 'lunch' : 'dinner'));
  assert.deepEqual(JSON.parse(JSON.stringify(r.meals)), {
    breakfast: { amount: 30, quantity: 3, orders: 1 },
    lunch: { amount: 5, quantity: 1, orders: 1 },
    dinner: { amount: 140, quantity: 6, orders: 1 },
  });
  const tea = r.drinks.items.find((i) => i.name === 'Tea');
  assert.equal(tea.quantity, 7);
  assert.equal(tea.meals.breakfast.quantity, 2);
  assert.equal(tea.meals.lunch.quantity, 1);
  assert.equal(tea.meals.dinner.quantity, 4);
  assert.equal(r.total, 175);
});

test('without a meal function the report is unchanged', () => {
  const r = buildSalesReport([{ id: 'a', status: 'completed', payment_status: 'paid', restaurant_order_items: [line('Tea', 'bar', 1, 5)] }]);
  assert.deepEqual(JSON.parse(JSON.stringify(r.meals)), {});
  assert.equal(r.total, 5);
});

test('the sales report totals discounts and complimentary orders and works out net takings', () => {
  const line = (price) => ({ quantity: 1, unit_price: price, total_price: price, restaurant_menu_items: { name: 'X', station: 'bar', restaurant_categories: { name: 'Beer' } } });
  const r = buildSalesReport([
    { id: 1, status: 'completed', payment_status: 'paid', total_amount: 80, discount_amount: 20, restaurant_order_items: [line(100)] },
    { id: 2, status: 'completed', payment_status: 'paid', total_amount: 0, discount_amount: 50, is_complimentary: true, restaurant_order_items: [line(50)] },
    { id: 3, status: 'cancelled', payment_status: 'unpaid', total_amount: 0, discount_amount: 99, restaurant_order_items: [line(99)] },
    { id: 4, status: 'completed', payment_status: 'paid', total_amount: 30, discount_amount: 0, restaurant_order_items: [line(30)] },
  ]);
  assert.equal(r.total, 180);
  assert.equal(r.adjustments.discount, 20);
  assert.equal(r.adjustments.complimentary, 50);
  assert.equal(r.adjustments.discountOrders, 1);
  assert.equal(r.adjustments.net, 110);
});
