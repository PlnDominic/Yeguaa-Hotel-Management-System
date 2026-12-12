const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../../services/guestService.js'), 'utf8');
const deletionSource = source.slice(source.indexOf('export const deleteGuest ='), source.indexOf('// Get guests for a specific room'));

const deleteWith = (response) => {
  const supabase = { rpc: async (name, args) => {
    assert.equal(name, 'permanently_delete_guest');
    assert.equal(args.p_guest, 'guest-1');
    return response;
  } };
  return vm.runInNewContext(deletionSource.replace('export const deleteGuest =', 'const deleteGuest =') + '\ndeleteGuest;', { supabase, clearSessionReadCache() {}, clearOfflineData: async () => {}, console: { error() {} } });
};

test('guest deletion succeeds only after the database returns the deleted row', async () => {
  const result = await deleteWith({ data: { success: true, deleted_guest_ids: ['guest-1', 'guest-2'] }, error: null })('guest-1');
  assert.equal(result.success, true);
  assert.deepEqual(Array.from(result.deletedGuestIds), ['guest-1', 'guest-2']);
});

test('a deletion blocked by row policies is reported as a failure', async () => {
  const result = await deleteWith({ data: null, error: null })('guest-1');
  assert.equal(result.success, false);
  assert.match(result.error.message, /Guest was not deleted/);
});

test('database errors are returned so the guest stays visible and can be retried', async () => {
  const error = { message: 'Guest has linked records' };
  const result = await deleteWith({ data: null, error })('guest-1');
  assert.equal(result.success, false);
  assert.equal(result.error, error);
});
