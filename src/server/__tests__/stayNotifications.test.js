const test = require('node:test');
const assert = require('node:assert/strict');
const { sendStayNotifications } = require('../emailService');

const details = { guestName: 'Test Guest', email: 'guest@example.invalid', roomNumber: '223', checkInDate: '2026-12-12', checkOutDate: '2026-12-14' };

test('reservation and check-in notify the hotel as well as the guest', async () => {
  const previous = process.env.HOTEL_NOTIFICATION_EMAIL;
  process.env.HOTEL_NOTIFICATION_EMAIL = 'hotel@example.invalid';
  try {
    for (const kind of ['reservation', 'checked_in']) {
      const calls = [];
      const result = await sendStayNotifications({ ...details, kind }, async value => { calls.push(['guest', value.email]); return { success: true }; }, async value => { calls.push(['hotel', value.to]); assert.match(value.text, /Room: 223/); return { success: true }; });
      assert.deepEqual(calls, [['guest', details.email], ['hotel', 'hotel@example.invalid']]);
      assert.equal(result.hotel.success, true);
    }
  } finally { if (previous === undefined) delete process.env.HOTEL_NOTIFICATION_EMAIL; else process.env.HOTEL_NOTIFICATION_EMAIL = previous; }
});

test('hotel is notified even without a guest email or when guest delivery fails', async () => {
  const previous = process.env.HOTEL_NOTIFICATION_EMAIL;
  process.env.HOTEL_NOTIFICATION_EMAIL = 'hotel@example.invalid';
  try {
    let count = 0;
    const sendHotel = async () => { count += 1; return { success: true }; };
    const missing = await sendStayNotifications({ ...details, email: '', kind: 'checked_in' }, async () => { throw Error('unexpected'); }, sendHotel);
    const failed = await sendStayNotifications(details, async () => ({ success: false, error: 'failed' }), sendHotel);
    assert.equal(missing.guest.skipped, true);
    assert.equal(failed.guest.success, false);
    assert.equal(count, 2);
  } finally { if (previous === undefined) delete process.env.HOTEL_NOTIFICATION_EMAIL; else process.env.HOTEL_NOTIFICATION_EMAIL = previous; }
});

test('checkout remains a guest-only message', async () => {
  const result = await sendStayNotifications({ ...details, kind: 'checked_out' }, async () => ({ success: true }), async () => { throw Error('unexpected'); });
  assert.equal(result.hotel.skipped, true);
});

test('hotel check-in email uses the reservation design and escapes guest details', async () => {
  const previous = process.env.HOTEL_NOTIFICATION_EMAIL;
  process.env.HOTEL_NOTIFICATION_EMAIL = 'hotel@example.invalid';
  try {
    await sendStayNotifications({ ...details, guestName: '<script>Guest</script>', kind: 'checked_in' },
      async () => ({ success: true }), async message => {
        assert.match(message.html, /background:#FA243C/);
        assert.match(message.html, /Guest checked in/);
        assert.match(message.html, /&lt;script&gt;Guest&lt;\/script&gt;/);
        assert.doesNotMatch(message.html, /<script>Guest<\/script>/);
        assert.match(message.text, /Room: 223/);
        return { success: true };
      });
  } finally { if (previous === undefined) delete process.env.HOTEL_NOTIFICATION_EMAIL; else process.env.HOTEL_NOTIFICATION_EMAIL = previous; }
});
