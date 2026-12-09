const test = require('node:test');
const assert = require('node:assert/strict');
const { dispatchAlerts, buildDigest } = require('../alertDispatch');

const fakeSupabase = ({ recipients, flagsFor, logged, busy = false }) => ({
  rpc: async (name, args) => {
    if (name === 'claim_alert_dispatch') return { data: !busy, error: null };
    if (name === 'release_alert_dispatch') return { data: null, error: null };
    if (name === 'detect_red_flags') return { data: 3, error: null };
    if (name === 'alert_digest') return { data: flagsFor[args.p_recipient] || [], error: null };
    return { data: null, error: { message: 'unknown rpc' } };
  },
  from: (table) => ({
    select: () => ({ eq: async () => ({ data: recipients, error: null }) }),
    insert: async (rows) => { logged.push(...rows.map((r) => ({ ...r, table }))); return { error: null }; },
  }),
});

const flag = (id, severity = 'high') => ({ flag_id: id, severity, summary: `Flag ${id}`, amount: 10 });

test('digest is short for SMS and complete for email', () => {
  const flags = [flag(1), flag(2), flag(3), flag(4), flag(5)];
  const d = buildDigest(flags, 'Hotel');
  assert.match(d.sms, /5 red flags/);
  assert.match(d.sms, /\+2 more/);
  assert.ok(d.email.includes('Flag 5'));
});

test('sends each recipient their flags and logs every delivery', async () => {
  const logged = [];
  const sent = [];
  const supabase = fakeSupabase({
    recipients: [{ id: 'r1', channel: 'sms', destination: '+233240000000' }, { id: 'r2', channel: 'email', destination: 'owner@example.com' }],
    flagsFor: { r1: [flag(1), flag(2)], r2: [flag(1)] }, logged,
  });
  const result = await dispatchAlerts({
    supabase,
    sendSms: async (m) => { sent.push(['sms', m.phone]); return { success: true }; },
    sendAlertEmail: async (m) => { sent.push(['email', m.to]); return { success: true }; },
  });
  assert.deepEqual(sent, [['sms', '+233240000000'], ['email', 'owner@example.com']]);
  assert.equal(result.sent, 3);
  assert.equal(result.detected, 3);
  assert.equal(logged.length, 3);
  assert.ok(logged.every((row) => row.status === 'sent' && row.table === 'red_flag_alerts'));
});

test('a failed send is logged as failed and does not hide the others', async () => {
  const logged = [];
  const supabase = fakeSupabase({
    recipients: [{ id: 'r1', channel: 'sms', destination: '1' }, { id: 'r2', channel: 'email', destination: 'a@b.c' }],
    flagsFor: { r1: [flag(1)], r2: [flag(1)] }, logged,
  });
  const result = await dispatchAlerts({
    supabase,
    sendSms: async () => ({ success: false, error: 'bad number' }),
    sendAlertEmail: async () => ({ success: true }),
  });
  assert.equal(result.failed, 1);
  assert.equal(result.sent, 1);
  assert.equal(logged.find((r) => r.recipient_id === 'r1').status, 'failed');
});

test('an unconfigured channel logs nothing, so the flags are retried later', async () => {
  const logged = [];
  const supabase = fakeSupabase({ recipients: [{ id: 'r1', channel: 'sms', destination: '1' }], flagsFor: { r1: [flag(1)] }, logged });
  const result = await dispatchAlerts({ supabase, sendSms: async () => ({ success: false, skipped: true }), sendAlertEmail: async () => ({}) });
  assert.equal(result.skipped, 1);
  assert.equal(logged.length, 0);
});

test('recipients with nothing new are not messaged', async () => {
  const logged = [];
  let calls = 0;
  const supabase = fakeSupabase({ recipients: [{ id: 'r1', channel: 'sms', destination: '1' }], flagsFor: {}, logged });
  await dispatchAlerts({ supabase, sendSms: async () => { calls++; return { success: true }; }, sendAlertEmail: async () => ({}) });
  assert.equal(calls, 0);
});

test('a second run while one is in progress does nothing', async () => {
  const logged = [];
  let calls = 0;
  const supabase = fakeSupabase({ recipients: [{ id: 'r1', channel: 'sms', destination: '1' }], flagsFor: { r1: [flag(1)] }, logged, busy: true });
  const result = await dispatchAlerts({ supabase, sendSms: async () => { calls++; return { success: true }; }, sendAlertEmail: async () => ({}) });
  assert.equal(result.busy, true);
  assert.equal(calls, 0);
});
