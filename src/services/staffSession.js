import supabase from '../supabaseClient';

export async function loadStaffUser(authUser) {
  const { data: profile, error } = await supabase
    .from('user_profiles')
    .select('*')
    .eq('user_id', authUser.id)
    .maybeSingle();

  if (error) throw error;
  if (!profile) throw new Error('This account has no active staff profile.');

  return {
    id: authUser.id,
    email: authUser.email,
    role: profile.role || 'staff',
    fullName: profile.full_name,
    position: profile.position,
    department: profile.department,
    contactNumber: profile.contact_number,
    permissions: profile.permissions || [],
    avatar_url: profile.avatar_url,
    passwordChangeRequired: Boolean(profile.password_change_required),
  };
}
