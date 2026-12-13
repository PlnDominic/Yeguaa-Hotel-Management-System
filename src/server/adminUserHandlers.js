// Admin-only staff account actions: set / reset a password and delete an account.
// These need the Supabase service key (auth.admin API), so they run on the server only.
const crypto = require('node:crypto');
const { authenticate, isAdmin, isManager, serviceKeyFromEnv } = require('./auth');

const { passwordProblems } = require('./passwordRules');
const { PAGE_KEYS, mapToRows, isFullAccessRole } = require('../lib/pageCatalog');

const generateTempPassword = (length = 14) => {
  const upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  const lower = 'abcdefghijkmnopqrstuvwxyz';
  const digits = '23456789';
  const all = upper + lower + digits;
  const pick = (set) => set[crypto.randomInt(set.length)];
  const chars = [pick(upper), pick(lower), pick(digits)];
  while (chars.length < length) chars.push(pick(all));
  for (let i = chars.length - 1; i > 0; i -= 1) { const j = crypto.randomInt(i + 1); [chars[i], chars[j]] = [chars[j], chars[i]]; }
  return chars.join('');
};

const fail = (status, error) => ({ status, body: { success: false, error } });

const requireAdmin = async (authHeader, authenticateFn) => {
  const auth = await authenticateFn(authHeader);
  if (auth.error) return { response: auth.error };
  if (!isAdmin(auth)) return { response: fail(403, 'Only administrators can manage staff accounts') };
  if (!serviceKeyFromEnv()) {
    return { response: fail(503, 'Account management is not configured: add SUPABASE_SERVICE_KEY to the server environment.') };
  }
  return { auth };
};

const loadTarget = async (supabase, userId) => {
  const { data } = await supabase.from('user_profiles').select('user_id, email, role').eq('user_id', userId).maybeSingle();
  return data;
};

// POST /api/admin/users/password  { userId, password? }  (no password = generate a temporary one)
const handleSetPassword = async (authHeader, payload = {}, authenticateFn = authenticate) => {
  const { response, auth } = await requireAdmin(authHeader, authenticateFn);
  if (response) return response;

  const { userId } = payload;
  if (!userId) return fail(400, 'Missing user');
  const target = await loadTarget(auth.supabase, userId);
  if (!target) return fail(404, 'User not found');

  const generated = !payload.password;
  const password = generated ? generateTempPassword() : String(payload.password);
  if (!generated) {
    const problems = passwordProblems(password, target.email);
    if (problems.length) return fail(400, `Password too weak. ${problems.join(' ')}`);
  }

  // Auth writes this administrator-only marker in the password reset transaction.
  const { error } = await auth.supabase.auth.admin.updateUserById(userId, {
    password,
    app_metadata: { hms_temporary_password_reset: crypto.randomUUID() },
  });
  if (error) return fail(500, error.message || 'Could not update the password');

  return { status: 200, body: { success: true, ...(generated ? { temporaryPassword: password } : {}) } };
};

// POST /api/admin/users/page-permissions  { userId, permissions }
// permissions: { [pageKey]: { view, create, edit, delete } } replaces everything saved for the user;
// null (or an empty object) removes the overrides so the role/department defaults apply again.
// Administrators and managers always have full access, so they cannot be given overrides.
const handleSetPagePermissions = async (authHeader, payload = {}, authenticateFn = authenticate) => {
  const { response, auth } = await requireAdmin(authHeader, authenticateFn);
  if (response) return response;

  const { userId, permissions } = payload;
  if (!userId) return fail(400, 'Missing user');
  const target = await loadTarget(auth.supabase, userId);
  if (!target) return fail(404, 'User not found');
  const clearing = permissions === null || permissions === undefined || Object.keys(permissions).length === 0;
  if (isFullAccessRole(target.role) && !clearing) {
    return fail(400, 'Administrators and managers always have full access. Change their role first to restrict pages.');
  }

  let rows = [];
  if (permissions !== null && permissions !== undefined) {
    try { rows = mapToRows(userId, permissions, auth.user.id); } catch (e) { return fail(400, e.message); }
  }

  if (rows.length) {
    const { error } = await auth.supabase.from('user_page_permissions').upsert(rows, { onConflict: 'user_id,page_key' });
    if (error) return fail(500, error.message || 'Could not save page permissions');
  }
  // Drop any page the editor no longer sends, so what is saved is exactly what the administrator sees.
  const keep = rows.map((r) => r.page_key);
  const stale = auth.supabase.from('user_page_permissions').delete().eq('user_id', userId);
  const { error: cleanupError } = await (keep.length ? stale.not('page_key', 'in', `(${keep.join(',')})`) : stale);
  if (cleanupError) return fail(500, cleanupError.message || 'Could not clear old page permissions');

  return { status: 200, body: { success: true, saved: keep.length, pages: PAGE_KEYS.length } };
};

// POST /api/admin/users/delete  { userId }
const handleDeleteUser = async (authHeader, payload = {}, authenticateFn = authenticate) => {
  const { response, auth } = await requireAdmin(authHeader, authenticateFn);
  if (response) return response;

  const { userId } = payload;
  if (!userId) return fail(400, 'Missing user');
  if (userId === auth.user.id) return fail(400, 'You cannot delete your own account');
  const target = await loadTarget(auth.supabase, userId);
  if (!target) return fail(404, 'User not found');

  if (['admin', 'administrator'].includes(target.role)) {
    const { count } = await auth.supabase.from('user_profiles').select('user_id', { count: 'exact', head: true }).in('role', ['admin', 'administrator']);
    if (count !== null && count <= 1) return fail(400, 'You cannot delete the last administrator');
  }

  // Remove the sign-in first: if the profile went first and this step failed, the person could still log in.
  const { error } = await auth.supabase.auth.admin.deleteUser(userId);
  if (error && !/not found/i.test(error.message || '')) return fail(500, error.message || 'Could not delete the sign-in account');

  await auth.supabase.from('user_permissions').delete().eq('user_id', userId);
  const { error: profileError } = await auth.supabase.from('user_profiles').delete().eq('user_id', userId);
  if (profileError) return fail(500, profileError.message || 'Could not delete the staff profile');

  return { status: 200, body: { success: true } };
};

// POST /api/admin/users/create  { email, password, fullName, role, department, position, contactNumber, permissions[] }
// Managers may create staff and managers; only administrators may create administrators.
// Done here (service key) because signUp from the browser would sign the caller in as the new user.
const handleCreateUser = async (authHeader, payload = {}, authenticateFn = authenticate) => {
  const auth = await authenticateFn(authHeader);
  if (auth.error) return auth.error;
  if (!isManager(auth)) return fail(403, 'Only managers and administrators can create staff accounts');
  if (!serviceKeyFromEnv()) {
    return fail(503, 'Account management is not configured: add SUPABASE_SERVICE_KEY to the server environment.');
  }

  const email = String(payload.email || '').trim().toLowerCase();
  const role = payload.role || 'staff';
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return fail(400, 'Enter a valid email address');
  if (!['staff', 'fb_manager', 'housekeeping_manager', 'accountant', 'manager', 'admin'].includes(role)) return fail(400, 'Unknown role');
  // Same limits the database sets for managers: only administrators create managers or administrators, or grant extra permissions.
  const names = Array.isArray(payload.permissions) ? payload.permissions : [];
  if (!isAdmin(auth)) {
    if (role !== 'staff') return fail(403, 'Only administrators can create managers or administrators');   // department managers included
    if (names.length) return fail(403, 'Only administrators can grant extra permissions');
  }
  // Optional page access (same shape as the page-permissions endpoint). Validated before anything is created.
  let pageRows = [];
  if (payload.pagePermissions !== null && payload.pagePermissions !== undefined && Object.keys(payload.pagePermissions).length) {
    if (!isAdmin(auth)) return fail(403, 'Only administrators can set page permissions');
    if (isFullAccessRole(role)) return fail(400, 'Administrators and managers always have full access');
    try { pageRows = mapToRows('pending', payload.pagePermissions, auth.user.id); } catch (e) { return fail(400, e.message); }
  }
  const problems = passwordProblems(payload.password, email);
  if (problems.length) return fail(400, `Password too weak. ${problems.join(' ')}`);

  const { data: created, error: createError } = await auth.supabase.auth.admin.createUser({
    email,
    password: String(payload.password),
    email_confirm: true,
    user_metadata: { full_name: payload.fullName, role },
  });
  if (createError || !created?.user) {
    if (/already (been )?registered|already exists/i.test(createError?.message || '')) {
      return fail(409, 'User already registered');
    }
    return fail(500, createError?.message || 'Could not create the sign-in account');
  }
  const userId = created.user.id;

  const { data: profile, error: profileError } = await auth.supabase.from('user_profiles').insert({
    user_id: userId,
    full_name: payload.fullName,
    role,
    position: payload.position,
    department: payload.department,
    contact_number: payload.contactNumber,
    password_change_required: true,
    email,
  }).select('*').single();
  if (profileError) {
    // Do not leave a sign-in account without a profile behind.
    await auth.supabase.auth.admin.deleteUser(userId);
    return profileError.code === '23505'
      ? fail(409, 'User already registered')
      : fail(500, profileError.message || 'Could not create the staff profile');
  }

  if (names.length) {
    const { data: perms } = await auth.supabase.from('permissions').select('id, name').in('name', names);
    const { error: permError } = perms?.length
      ? await auth.supabase.from('user_permissions').insert(perms.map((p) => ({ user_id: userId, permission_id: p.id })))
      : { error: null };
    if (permError) {
      // Do not report success for an account that lacks the access the admin chose.
      await auth.supabase.auth.admin.deleteUser(userId);
      await auth.supabase.from('user_profiles').delete().eq('user_id', userId);
      return fail(500, permError.message || 'Could not save the permissions');
    }
  }

  if (pageRows.length) {
    const { error: pageError } = await auth.supabase.from('user_page_permissions')
      .insert(pageRows.map((r) => ({ ...r, user_id: userId })));
    if (pageError) {
      await auth.supabase.auth.admin.deleteUser(userId);
      await auth.supabase.from('user_permissions').delete().eq('user_id', userId);
      await auth.supabase.from('user_profiles').delete().eq('user_id', userId);
      return fail(500, pageError.message || 'Could not save the page permissions');
    }
  }

  return { status: 200, body: { success: true, user: { ...created.user, profile }, message: `User account for ${email} created successfully` } };
};

module.exports = { handleSetPassword, handleDeleteUser, handleSetPagePermissions, handleCreateUser, passwordProblems, generateTempPassword };
