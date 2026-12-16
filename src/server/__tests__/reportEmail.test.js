const test = require('node:test');
const assert = require('node:assert');
const { reportRecipientsFromEnv } = require('../emailService');

test('report recipients come from REPORT_RECIPIENTS, valid and trimmed only', () => {
  process.env.REPORT_RECIPIENTS = 'owner@example.com, bad, director@example.com;  x@y';
  assert.deepStrictEqual(reportRecipientsFromEnv(), ['owner@example.com', 'director@example.com']);
  delete process.env.REPORT_RECIPIENTS;
  assert.deepStrictEqual(reportRecipientsFromEnv(), []);
});

test('reservation emails carry the developer credit with its link', async () => {
  const { sendStayNotifications } = require('../emailService');
  const sent = [];
  process.env.HOTEL_NOTIFICATION_EMAIL = 'hotel@example.com';
  const r = await sendStayNotifications(
    { kind: 'reservation', email: 'g@example.com', guestName: 'Ama', checkInDate: '2026-12-20', checkOutDate: '2026-12-22' },
    async () => ({ success: true }),
    async (m) => { sent.push(m); return { success: true }; });
  assert.equal(r.hotel.success, true);
  assert.match(sent[0].html, /Developed by: <a href="https:\/\/www\.ecstasytechnologies\.com"[^>]*>Ecstasy Technologies<\/a>/);
  assert.match(sent[0].text, /Developed by: Ecstasy Technologies/);
  delete process.env.HOTEL_NOTIFICATION_EMAIL;
});
