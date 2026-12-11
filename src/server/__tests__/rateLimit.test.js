const test = require('node:test');
const assert = require('node:assert');
const { checkLimit, rateLimitKey, limitRequest, resetLimits } = require('../rateLimit');

test.beforeEach(() => resetLimits());

test('allows up to the limit, then blocks with a retry time', () => {
  const t0 = 1_000_000;
  for (let i = 0; i < 3; i += 1) assert.equal(checkLimit('k', 3, 60_000, t0 + i).ok, true);
  const blocked = checkLimit('k', 3, 60_000, t0 + 10);
  assert.equal(blocked.ok, false);
  assert.equal(blocked.retryAfter, 60);
});

test('the window resets after it passes', () => {
  const t0 = 5_000;
  checkLimit('k', 1, 1000, t0);
  assert.equal(checkLimit('k', 1, 1000, t0 + 10).ok, false);
  assert.equal(checkLimit('k', 1, 1000, t0 + 1001).ok, true);
});

test('keys are independent', () => {
  checkLimit('a', 1, 60_000);
  assert.equal(checkLimit('a', 1, 60_000).ok, false);
  assert.equal(checkLimit('b', 1, 60_000).ok, true);
});

test('signed-in users are limited per token, anonymous callers per IP', () => {
  const user1 = new Headers({ authorization: 'Bearer one', 'x-forwarded-for': '9.9.9.9' });
  const user2 = new Headers({ authorization: 'Bearer two', 'x-forwarded-for': '9.9.9.9' });
  assert.notEqual(rateLimitKey('sms', user1), rateLimitKey('sms', user2));
  assert.ok(!rateLimitKey('sms', user1).includes('Bearer one'), 'token must not be stored in the key');
  const anon1 = new Headers({ 'x-forwarded-for': '1.1.1.1, 2.2.2.2' });
  const anon2 = new Headers({ 'x-forwarded-for': '3.3.3.3' });
  assert.notEqual(rateLimitKey('sms', anon1), rateLimitKey('sms', anon2));
  assert.equal(rateLimitKey('sms', anon1), 'sms|ip:1.1.1.1');
});

test('limitRequest returns a 429 JSON response with Retry-After once over the limit', async () => {
  const request = { headers: new Headers({ authorization: 'Bearer x' }) };
  assert.equal(limitRequest(request, 'bulk', 2, 60_000), null);
  assert.equal(limitRequest(request, 'bulk', 2, 60_000), null);
  const res = limitRequest(request, 'bulk', 2, 60_000);
  assert.equal(res.status, 429);
  assert.ok(Number(res.headers.get('retry-after')) >= 1);
  assert.equal((await res.json()).success, false);
});
