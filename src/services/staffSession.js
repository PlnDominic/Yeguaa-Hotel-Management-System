import supabase from '../supabaseClient';
import { rowsToMap } from '../lib/pageCatalog';

// Saved page overrides for the signed-in user: { [pageKey]: {view, create, edit, delete} }.
// null means none are saved (or the feature is not installed yet), so the role/department rules apply.
async function loadPagePermissions(userId) {
  try {
    const { data, error } = await supabase
      .from('user_page_permissions')
      .select('page_key, can_view, can_create, can_edit, can_delete')
      .eq('user_id', userId);
    if (error || !data?.length) return null;
    return rowsToMap(data);
  } catch {
    return null;
  }
}

export async function loadStaffUser(authUser) {
  const { data: profile, error } = await supabase
    .from('user_profiles')
    .select('*')
    .eq('user_id', authUser.id)
    .maybeSingle();

  if (error) throw error;
  if (!profile) throw new Error('This account has no active staff profile.');

  const pagePermissions = await loadPagePermissions(authUser.id);

  return {
    id: authUser.id,
    email: authUser.email,
    role: profile.role || 'staff',
    fullName: profile.full_name,
    position: profile.position,
    department: profile.department,
    contactNumber: profile.contact_number,
    permissions: profile.permissions || [],
    pagePermissions,
    avatar_url: profile.avatar_url,
    passwordChangeRequired: Boolean(profile.password_change_required),
  };
}
