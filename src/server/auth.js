// Server-side authentication and role checks shared by the Express server
// and the Vercel functions. Never trust a role sent by the browser: the role
// is read from user_profiles for the user that owns the bearer token.
const { createClient } = require('@supabase/supabase-js');

const MANAGER_ROLES = ['admin', 'administrator', 'manager'];
const ADMIN_ROLES = ['admin', 'administrator'];

// Accepts the names used by the Supabase<->Vercel integration as well as ours.
const serviceKeyFromEnv = () => process.env.SUPABASE_SERVICE_KEY || process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_SECRET_KEY;
const supabaseUrl = () => process.env.SUPABASE_URL || process.env.NEXT_PUBLIC_SUPABASE_URL;

const getCallerClient = (token) => {
  const key = process.env.SUPABASE_ANON_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
    || process.env.SUPABASE_PUBLISHABLE_KEY || process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY;
  return createClient(supabaseUrl(), key, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
};

const deny = (status, error) => ({ error: { status, body: { success: false, error } } });

/**
 * Resolve the caller from an Authorization header.
 * Returns the caller-scoped client and, for server-owned operations, the service client if configured.
 */
const authenticate = async (authHeader) => {
  const token = String(authHeader || '').replace(/^Bearer\s+/i, '').trim();
  if (!token) return deny(401, 'Authentication required');

  const callerSupabase = getCallerClient(token);
  const { data, error } = await callerSupabase.auth.getUser(token);
  if (error || !data?.user) return deny(401, 'Invalid session');

  // The self-read policy also verifies that the session has not been revoked.
  const { data: profile, error: profileError } = await callerSupabase
    .from('user_profiles')
    .select('role, department, password_change_required')
    .eq('user_id', data.user.id)
    .maybeSingle();

  if (profileError) throw new Error('Could not load the staff profile', { cause: profileError });
  if (!profile) return deny(403, 'No staff profile for this account');
  if (profile.password_change_required) return deny(403, 'Change your temporary password to continue');

  const serviceKey = serviceKeyFromEnv();
  return {
    supabase: serviceKey ? createClient(supabaseUrl(), serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    }) : callerSupabase,
    callerSupabase,
    user: data.user,
    role: profile.role || 'staff',
    department: profile.department || null,
  };
};

const isManager = (auth) => MANAGER_ROLES.includes(auth?.role);
const isAdmin = (auth) => ADMIN_ROLES.includes(auth?.role);

/** Authenticate and require one of `roles` (omit roles to allow any signed-in staff). */
const authorize = async (authHeader, roles = null) => {
  const auth = await authenticate(authHeader);
  if (auth.error) return auth;
  if (roles && !roles.includes(auth.role)) return deny(403, 'You do not have permission to do this');
  return auth;
};

/** Express middleware: req.auth is set on success. */
const requireAuth = (roles = null) => async (req, res, next) => {
  try {
    const auth = await authorize(req.headers.authorization, roles);
    if (auth.error) return res.status(auth.error.status).json(auth.error.body);
    req.auth = auth;
    return next();
  } catch (error) {
    console.error('Authorization check failed:', error);
    return res.status(500).json({ success: false, error: 'Authorization check failed' });
  }
};

module.exports = { serviceKeyFromEnv, authenticate, authorize, requireAuth, isManager, isAdmin, MANAGER_ROLES, ADMIN_ROLES };
