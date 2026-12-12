const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '../../..');
const routes = (dir, base = '') => fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
  if (e.isDirectory()) return e.name === 'api' ? [] : routes(path.join(dir, e.name), `${base}/${e.name}`);
  return /^page\.(js|jsx|tsx)$/.test(e.name) ? [base || '/'] : [];
});

test('the offline service worker saves every screen of the app', () => {
  const sw = fs.readFileSync(path.join(root, 'public/service-worker.js'), 'utf8');
  const listed = new Set([...sw.slice(sw.indexOf('const PAGES'), sw.indexOf('];', sw.indexOf('const PAGES'))).matchAll(/'(\/[^']*)'/g)].map((m) => m[1]));
  const missing = routes(path.join(root, 'src/app')).filter((r) => !listed.has(r));
  assert.deepEqual(missing, [], `add these routes to PAGES in public/service-worker.js: ${missing.join(', ')}`);
});
