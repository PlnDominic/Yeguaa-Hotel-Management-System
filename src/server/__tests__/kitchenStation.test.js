const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../../utils/kitchenStation.js'), 'utf8').replace(/export const /g, 'const ');
const { looksLikeFood, stationForCategory } = vm.runInNewContext(`${source}\n({ looksLikeFood, stationForCategory });`, { String });

test('food categories go to the kitchen', () => {
  for (const c of ['Breakfast', 'Main Course', 'Starters', 'Desserts', 'Local Dishes', 'Grills', 'Rice & Stews', 'Snacks', 'Soups', 'Pizza']) {
    assert.equal(stationForCategory(c), 'kitchen', c);
  }
});

test('drink categories stay on the bar', () => {
  for (const c of ['Beer', 'Wine', 'Spirits', 'Soft Drinks', 'Cocktails', 'Juices', 'Hot Beverages', 'Water']) {
    assert.equal(stationForCategory(c), 'bar', c);
  }
});

test('unknown, empty and mixed categories stay on the bar', () => {
  for (const c of ['', null, undefined, 'Specials', 'Food & Drinks']) assert.equal(stationForCategory(c), 'bar', String(c));
  assert.equal(looksLikeFood('Bar Snacks'), true);
});
