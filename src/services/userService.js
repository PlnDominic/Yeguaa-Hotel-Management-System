import supabase from '../supabaseClient';
import { API_BASE_URL } from '../offline/config';
import { rowsToMap } from '../lib/pageCatalog';

/**
 * Create a new user account with profile. Runs on the server so the caller's own
 * browser session is never replaced by the new user's.
 * @param {Object} userData - email, password, fullName, role, department, position, contactNumber, permissions
 */
export const createUserAccount = async (userData) => {
  const result = await callAdminApi('create', userData);
  if (!result.success && result.error === 'User already registered') {
    return { ...result, code: 'USER_ALREADY_EXISTS', message: `A user with email ${userData.email} is already registered.` };
  }
  return result;
};

/**
 * Get all users with their profiles
 * @returns {Promise<Array>} - List of users or error
 */
export const getAllUsers = async () => {
  try {
    // Step 1: Get user profiles
    const { data: profiles, error: profilesError } = await supabase
      .from('user_profiles')
      .select('*')
      .order('created_at', { ascending: false });

    if (profilesError) throw profilesError;

    if (!profiles || profiles.length === 0) {
      return {
        success: true,
        data: []
      };
    }

    // Step 2: Get all user permissions
    // Get user IDs from profiles
    const userIds = profiles.map(p => p.user_id);

    // Fetch user_permissions for these users (just the IDs, no nested query)
    const { data: userPermissions, error: userPermError } = await supabase
      .from('user_permissions')
      .select('user_id, permission_id')
      .in('user_id', userIds);

    if (userPermError) {
      console.warn('Error fetching user permissions:', userPermError);
      // Continue even if permissions fetch fails - users will just have empty permissions
    }

    // Step 3: Get all permissions to map IDs to names
    const { data: allPermissions, error: permError } = await supabase
      .from('permissions')
      .select('id, name, description');

    if (permError) {
      console.warn('Error fetching permissions:', permError);
    }

    // Step 4: Create a map of permission_id -> permission name
    const permissionIdToName = {};
    if (allPermissions) {
      allPermissions.forEach(perm => {
        permissionIdToName[perm.id] = perm.name;
      });
    }

    // Step 5: Create a map of user_id -> permissions array (names)
    const permissionsMap = {};
    if (userPermissions) {
      userPermissions.forEach(up => {
        if (!permissionsMap[up.user_id]) {
          permissionsMap[up.user_id] = [];
        }
        const permissionName = permissionIdToName[up.permission_id];
        if (permissionName) {
          permissionsMap[up.user_id].push(permissionName);
        }
      });
    }

    // Step 6: Merge profiles with permissions
    // Note: Email may or may not be in user_profiles table depending on schema
    const usersWithPermissions = profiles.map(profile => ({
      ...profile,
      permissions: permissionsMap[profile.user_id] || []
    }));

    return {
      success: true,
      data: usersWithPermissions
    };
  } catch (error) {
    console.error('Error getting users:', error);
    return {
      success: false,
      error: error.message || 'Failed to get users'
    };
  }
};

/**
 * Update user profile
 * @param {string} userId - The user ID
 * @param {Object} profileData - The profile data to update
 * @returns {Promise<Object>} - The updated profile or error
 */
export const updateUserProfile = async (userId, profileData) => {
  try {
    const { data, error } = await supabase
      .from('user_profiles')
      .update({
        ...profileData,
        updated_at: new Date().toISOString()
      })
      .eq('user_id', userId)
      .select('*');

    if (error) throw error;

    // Check if any rows were updated
    if (!data || data.length === 0) {
      throw new Error('No profile found to update. You may not have permission to update this user or the user does not exist.');
    }

    return {
      success: true,
      data: data[0]
    };
  } catch (error) {
    console.error('Error updating user profile:', error);
    return {
      success: false,
      error: error.message || 'Failed to update user profile'
    };
  }
};

/**
 * Update user permissions
 * @param {string} userId - The user ID
 * @param {Array<string>} permissionNames - Array of permission names to assign
 * @returns {Promise<Object>} - Success status or error
 */
export const updateUserPermissions = async (userId, permissionNames) => {
  try {
    // Step 1: Get permission IDs from permission names
    const { data: permissionsData, error: permError } = await supabase
      .from('permissions')
      .select('id, name')
      .in('name', permissionNames);

    if (permError) throw permError;

    if (!permissionsData || permissionsData.length === 0) {
      // If no permissions found, just clear all permissions for this user
      const { error: deleteError } = await supabase
        .from('user_permissions')
        .delete()
        .eq('user_id', userId);

      if (deleteError) throw deleteError;

      return {
        success: true,
        message: 'User permissions cleared'
      };
    }

    // Step 2: Delete existing permissions for this user
    const { error: deleteError } = await supabase
      .from('user_permissions')
      .delete()
      .eq('user_id', userId);

    if (deleteError) {
      console.warn('Warning: Could not delete existing permissions:', deleteError);
      // Continue anyway - we'll use upsert below
    }

    // Step 3: Insert new permissions
    const permissionInserts = permissionsData.map(perm => ({
      user_id: userId,
      permission_id: perm.id
    }));

    if (permissionInserts.length > 0) {
      const { error: insertError } = await supabase
        .from('user_permissions')
        .insert(permissionInserts);

      if (insertError) throw insertError;
    }

    return {
      success: true,
      message: `Updated ${permissionInserts.length} permissions for user`
    };
  } catch (error) {
    console.error('Error updating user permissions:', error);
    return {
      success: false,
      error: error.message || 'Failed to update user permissions'
    };
  }
};

/**
 * Update user profile and permissions
 * @param {string} userId - The user ID
 * @param {Object} profileData - The profile data to update
 * @param {Array<string>} permissions - Array of permission names to assign
 * @returns {Promise<Object>} - Success status or error
 */
export const updateUser = async (userId, profileData, permissions = null) => {
  try {
    // Update profile
    const profileResult = await updateUserProfile(userId, profileData);
    if (!profileResult.success) {
      return profileResult;
    }

    // Update permissions if provided
    if (permissions !== null) {
      const permResult = await updateUserPermissions(userId, permissions);
      if (!permResult.success) {
        console.warn('Warning: Profile updated but permissions update failed:', permResult.error);
        // Return success for profile update, but note the permission issue
        return {
          success: true,
          warning: permResult.error,
          data: profileResult.data
        };
      }
    }

    return {
      success: true,
      data: profileResult.data
    };
  } catch (error) {
    console.error('Error updating user:', error);
    return {
      success: false,
      error: error.message || 'Failed to update user'
    };
  }
};

// Admin-only account actions run on the server (they need the Supabase service key)
const callAdminApi = async (path, payload) => {
  const { data: sessionData } = await supabase.auth.getSession();
  const token = sessionData?.session?.access_token;
  if (!token) return { success: false, error: 'Not authenticated' };
  try {
    const response = await fetch(`${API_BASE_URL}/admin/users/${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
      body: JSON.stringify(payload)
    });
    const result = await response.json().catch(() => ({}));
    if (!response.ok) return { success: false, error: result.error || `Request failed (HTTP ${response.status})` };
    return result;
  } catch (error) {
    return { success: false, error: error.name === 'TypeError' ? "You're offline. Account changes need a connection." : error.message };
  }
};

/**
 * Delete a staff account (profile, permissions and sign-in). Administrators only.
 * @param {string} userId - The user ID to delete
 */
export const deleteUserAccount = (userId) => callAdminApi('delete', { userId });

/**
 * Set a staff member's password, or reset it when `password` is omitted (a temporary
 * password is generated and returned once as `temporaryPassword`). The staff member must
 * choose a new password at next sign-in. Administrators only.
 */
export const setUserPassword = (userId, password) => callAdminApi('password', { userId, ...(password ? { password } : {}) });

/**
 * Save which pages a staff member can open and what they can do on each (view/create/edit/delete).
 * `permissions` is { [pageKey]: { view, create, edit, delete } }; pass null to go back to the
 * role and department defaults. Administrators only; enforced by the server and the database.
 */
export const savePagePermissions = (userId, permissions) => callAdminApi('page-permissions', { userId, permissions });

/** Read a user's saved page permissions as { [pageKey]: grant }; null when none are saved (defaults apply). */
export const getPagePermissions = async (userId) => {
  const { data, error } = await supabase
    .from('user_page_permissions')
    .select('page_key, can_view, can_create, can_edit, can_delete')
    .eq('user_id', userId);
  if (error) {
    // The migration has not been applied yet: behave as if nothing is saved.
    if (error.code === '42P01' || error.code === 'PGRST205') return { success: true, data: null, unavailable: true };
    return { success: false, error: error.message };
  }
  return { success: true, data: data?.length ? rowsToMap(data) : null };
};
