const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../../services/stayBilling.js'), 'utf8')
  .replace(/^import .*$/gm, '').replace(/export const /g, 'const ');

const client = (response) => {
  const events = [];
  const save = vm.runInNewContext(source + '\nsaveStayInvoice;', {
    supabase: { rpc: async () => response },
    clearSessionReadCache: () => events.push('memory'),
    clearOfflineData: async () => events.push('offline'),
    window: { dispatchEvent: event => events.push(event.type) },
    Event,
  });
  return { save, events };
};

test('saving an invoice accepts a PostgREST composite row response and refreshes both screens', async () => {
  for (const data of [{ id: 1, amount: 500 }, [{ id: 1, amount: 500 }]]) {
    const { save, events } = client({ data, error: null });
    const saved = await save({ guest_id: 'guest' }, []);
    assert.equal(saved.id, 1);
    assert.deepEqual(events, ['memory', 'offline', 'billing-updated']);
  }
});

test('a failed invoice save does not announce a billing update or create a local invoice', async () => {
  const { save, events } = client({ data: null, error: new Error('Stay changed') });
  await assert.rejects(save({}, []), /Stay changed/);
  assert.deepEqual(events, []);
});
