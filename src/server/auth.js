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

/**
 * Page-level permission check (view / create / edit / delete) for one page.
 * Administrators and managers always pass. Other users follow their saved override row for the page;
 * with no row, the role rules above already decided (same rule as app_page_allows() in the database).
 * If the table is not there yet (migration not applied) the older behaviour is kept.
 */
const pageAllows = async (auth, pageKey, action = 'view') => {
  if (isManager(auth)) return true;
  const client = auth.callerSupabase || auth.supabase;
  const { data, error } = await client
    .from('user_page_permissions')
    .select('can_view, can_create, can_edit, can_delete')
    .eq('user_id', auth.user.id)
    .eq('page_key', pageKey)
    .maybeSingle();
  if (error) {
    if (error.code === '42P01' || error.code === 'PGRST205') return true;
    throw new Error('Could not load page permissions', { cause: error });
  }
  if (!data) return true;
  return Boolean({ view: data.can_view, create: data.can_create, edit: data.can_edit, delete: data.can_delete }[action]);
};

/** Authenticate, then require a page permission. Returns the auth object, or { error } like authorize(). */
const authorizePage = async (authHeader, pageKey, action = 'view') => {
  const auth = await authenticate(authHeader);
  if (auth.error) return auth;
  if (!(await pageAllows(auth, pageKey, action))) return deny(403, 'You do not have permission to do this');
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

module.exports = { serviceKeyFromEnv, authenticate, authorize, authorizePage, pageAllows, requireAuth, isManager, isAdmin, MANAGER_ROLES, ADMIN_ROLES };
