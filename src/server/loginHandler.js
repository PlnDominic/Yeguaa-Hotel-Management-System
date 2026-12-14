// Server-side sign-in: the browser sends email + password here instead of straight to Supabase, so we can
// slow down and lock out password guessing (brute force and dictionary attacks).
//   1. per-IP limit (a script cycling through many emails from one address is stopped)
//   2. per-email lock that grows with each failure (a script guessing one account's password is stopped);
//      stored in the database when the service key is set, so it holds across all server instances
//   3. the same vague error for a wrong password and an unknown email, and a short pause on every failure
const { createClient } = require('@supabase/supabase-js');
const { checkLimit, clientIp } = require('./rateLimit');

const supabaseUrl = () => process.env.SUPABASE_URL || process.env.NEXT_PUBLIC_SUPABASE_URL;
const anonKey = () => process.env.SUPABASE_ANON_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  || process.env.SUPABASE_PUBLISHABLE_KEY || process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;
const serviceKey = () => process.env.SUPABASE_SERVICE_KEY || process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY;
const plain = { auth: { persistSession: false, autoRefreshToken: false } };

const GENERIC = 'Invalid email or password';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const minutes = (s) => Math.max(1, Math.ceil(s / 60));

const defaultDeps = () => ({
  signIn: async (email, password) => {
    const { data, error } = await createClient(supabaseUrl(), anonKey(), plain).auth.signInWithPassword({ email, password });
    return { session: data?.session || null, error };
  },
  db: serviceKey() ? createClient(supabaseUrl(), serviceKey(), plain) : null,
  pause: sleep,
});

async function handleLogin(headers, payload, deps = defaultDeps()) {
  const email = String(payload?.email || '').trim().toLowerCase();
  const password = String(payload?.password || '');
  if (!email || !password || email.length > 254 || password.length > 256) return { status: 400, body: { success: false, error: GENERIC } };

  const ip = clientIp(headers);
  const ipLimit = checkLimit(`login-ip|${ip}`, 30, 10 * 60 * 1000);
  if (!ipLimit.ok) return { status: 429, headers: { 'Retry-After': String(ipLimit.retryAfter) }, body: { success: false, error: `Too many sign-in attempts from this device. Try again in ${minutes(ipLimit.retryAfter)} minute(s).` } };

  // With the database lock a wrong guess is counted there; otherwise fall back to a per-instance counter.
  let wait = 0;
  let dbOk = false;
  if (deps.db) {
    const { data, error } = await deps.db.rpc('login_lock_remaining', { p_identity: email });
    if (error) console.error('Login lock check failed (is migration 20261228_login_protection.sql run?):', error.message);
    else { dbOk = true; wait = Number(data) || 0; }
  }
  if (!dbOk) {
    // No database lock available: keep guessing slow with a per-instance counter instead of blocking everyone.
    const mem = checkLimit(`login-id|${email}`, 8, 15 * 60 * 1000);
    if (!mem.ok) wait = mem.retryAfter;
  }
  if (wait > 0) return { status: 429, headers: { 'Retry-After': String(wait) }, body: { success: false, locked: true, error: `Too many failed attempts. Try again in ${minutes(wait)} minute(s).` } };

  const { session, error } = await deps.signIn(email, password);
  if (error || !session) {
    // When the Supabase Auth hook is on it already counts this failure; set LOGIN_HOOK_ENABLED=true to avoid counting twice.
    if (dbOk && process.env.LOGIN_HOOK_ENABLED !== 'true') await deps.db.rpc('login_record', { p_identity: email, p_ip: ip, p_ok: false });
    await deps.pause(700 + Math.floor(Math.random() * 400));
    const unconfirmed = /not confirmed/i.test(error?.message || '');
    return { status: 401, body: { success: false, error: unconfirmed ? 'Confirm your email address first.' : GENERIC } };
  }
  if (dbOk && process.env.LOGIN_HOOK_ENABLED !== 'true') await deps.db.rpc('login_record', { p_identity: email, p_ip: ip, p_ok: true });
  return { status: 200, body: { success: true, session: { access_token: session.access_token, refresh_token: session.refresh_token } } };
}

module.exports = { handleLogin, GENERIC };
