const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../../services/guestService.js'), 'utf8');
const deletionSource = source.slice(source.indexOf('export const deleteGuest ='), source.indexOf('// Get guests for a specific room'));

const deleteWith = (response) => {
  const supabase = {
    from: (table) => {
      assert.equal(table, 'guests');
      return { delete: () => ({ eq: (column, id) => {
        assert.equal(column, 'id');
        assert.equal(id, 'guest-1');
        return { select: (columns) => {
          assert.equal(columns, 'id');
          return { maybeSingle: async () => response };
        } };
      } }) };
    },
  };
  return vm.runInNewContext(deletionSource.replace('export const deleteGuest =', 'const deleteGuest =') + '\ndeleteGuest;', { supabase, clearOfflineData: async () => {}, console: { error() {} } });
};

test('guest deletion succeeds only after the database returns the deleted row', async () => {
  const result = await deleteWith({ data: { id: 'guest-1' }, error: null })('guest-1');
  assert.equal(result.success, true);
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
