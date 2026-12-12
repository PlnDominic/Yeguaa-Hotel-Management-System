// Small fixed-window rate limiter for the API routes.
//
// State lives in this server instance's memory. On Vercel each warm serverless instance keeps its own counters,
// so this stops a script hammering one endpoint (and a stuck client retry loop) but is not a hard global cap.
// For a hard cap across all instances, swap `hits` for a shared store (Upstash Redis / a Supabase table).
const crypto = require('node:crypto');

const hits = new Map(); // key -> { count, resetAt }
const MAX_KEYS = 5000;

const sweep = (now) => {
  for (const [k, v] of hits) if (v.resetAt <= now) hits.delete(k);
  // Still too many distinct keys (an attack with spoofed addresses): drop the oldest so memory stays bounded.
  if (hits.size > MAX_KEYS) for (const k of [...hits.keys()].slice(0, hits.size - MAX_KEYS)) hits.delete(k);
};

// Counts one request for `key`. Returns { ok, remaining, retryAfter } (retryAfter in whole seconds).
function checkLimit(key, limit, windowMs, now = Date.now()) {
  if (hits.size >= MAX_KEYS) sweep(now);
  let entry = hits.get(key);
  if (!entry || entry.resetAt <= now) {
    entry = { count: 0, resetAt: now + windowMs };
    hits.set(key, entry);
  }
  entry.count += 1;
  if (entry.count > limit) return { ok: false, remaining: 0, retryAfter: Math.max(1, Math.ceil((entry.resetAt - now) / 1000)) };
  return { ok: true, remaining: limit - entry.count, retryAfter: 0 };
}

const clientIp = (headers) => {
  const get = (n) => (typeof headers.get === 'function' ? headers.get(n) : headers[n]) || '';
  return get('x-real-ip').trim() || get('x-forwarded-for').split(',')[0].trim() || 'unknown';
};

// Limit per signed-in user when there is a token (so one busy front desk behind a shared IP is not locked out
// by another), per IP otherwise. The token is hashed, never stored.
function rateLimitKey(name, headers) {
  const auth = (typeof headers.get === 'function' ? headers.get('authorization') : headers.authorization) || '';
  const who = auth ? `u:${crypto.createHash('sha256').update(auth).digest('hex').slice(0, 16)}` : `ip:${clientIp(headers)}`;
  return `${name}|${who}`;
}

// For route handlers: returns a ready-made 429 Response, or null when the request may go ahead.
function limitRequest(request, name, limit, windowMs) {
  const result = checkLimit(rateLimitKey(name, request.headers), limit, windowMs);
  if (result.ok) return null;
  return new Response(JSON.stringify({ success: false, error: 'Too many requests. Please wait a moment and try again.' }), {
    status: 429,
    headers: { 'Content-Type': 'application/json', 'Retry-After': String(result.retryAfter) },
  });
}

const resetLimits = () => hits.clear();

module.exports = { checkLimit, limitRequest, rateLimitKey, clientIp, resetLimits };
