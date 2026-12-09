// Builds the link emailed to a newly approved staff member so they choose their own
// password. Passwords are never put in email.
const { createClient } = require('@supabase/supabase-js');
const { serviceKeyFromEnv } = require('./auth');

const baseUrl = (origin) => {
  const configured = process.env.FRONTEND_URL;
  const candidate = configured || origin || '';
  return String(candidate).replace(/\/+$/, '');
};

/**
 * Single-use Supabase recovery link (needs the service key). Falls back to the
 * public "forgot password" page, which lets the user request the same link themselves.
 */
const buildSetupLink = async (email, origin) => {
  const base = baseUrl(origin);
  const fallback = `${base}/forgot-password`;
  const serviceKey = serviceKeyFromEnv();
  const url = process.env.SUPABASE_URL || process.env.NEXT_PUBLIC_SUPABASE_URL;
  if (!serviceKey || !url || !base) return fallback;
  try {
    const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data, error } = await admin.auth.admin.generateLink({
      type: 'recovery',
      email,
      options: { redirectTo: `${base}/reset-password` },
    });
    return error || !data?.properties?.action_link ? fallback : data.properties.action_link;
  } catch (e) {
    return fallback;
  }
};

module.exports = { buildSetupLink };
