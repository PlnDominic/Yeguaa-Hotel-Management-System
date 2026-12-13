import { useUser } from '../context/UserContext';
import { pageKeyForName, pageByKey, ROLE_PAGES, defaultAccess } from '../lib/pageCatalog';

// ROLE_PAGES uses page keys; the sidebar asks by page name.
const ROLE_PAGE_NAMES = Object.fromEntries(Object.entries(ROLE_PAGES).map(([role, keys]) => [role, keys.map((k) => pageByKey(k)?.legacy).filter(Boolean)]));

const usePermission = () => {
  const { currentUser } = useUser();

  // Helper function to check permissions array
  const checkPermissions = (userPermissions, requiredPermission) => {
    return userPermissions && userPermissions.includes(requiredPermission);
  };

  // Check if user has permission
  const hasPermission = (permission) => {
    if (!currentUser) return false;

    // Admin and manager have all permissions
    if (currentUser.role === 'admin' || currentUser.role === 'manager') return true;

    if (!currentUser.permissions) return false;

    return checkPermissions(currentUser.permissions, permission);
  };

  // Check if user has any of the permissions in the array
  const hasAnyPermission = (permissions) => {
    if (!permissions || !permissions.length) return false;
    if (!currentUser) return false;

    // Admin and manager have all permissions
    if (currentUser.role === 'admin' || currentUser.role === 'manager') return true;

    if (!currentUser.permissions) return false;

    // Check if user has any of the provided permissions
    return permissions.some(p => checkPermissions(currentUser.permissions, p));
  };

  // Check if user has all permissions in the array
  const hasAllPermissions = (permissions) => {
    if (!permissions || !permissions.length) return false;
    if (!currentUser) return false;

    // Admin and manager have all permissions
    if (currentUser.role === 'admin' || currentUser.role === 'manager') return true;

    if (!currentUser.permissions) return false;

    // Check if user has all of the provided permissions
    return permissions.every(p => checkPermissions(currentUser.permissions, p));
  };

  // An administrator's saved decision for this page and action, or undefined when none is saved
  // (then the older role/department rules apply). Administrators and managers are never restricted.
  const pageDecision = (pageKey, action = 'view') => {
    if (!currentUser || !pageKey) return undefined;
    if (['admin', 'administrator', 'manager'].includes(currentUser.role)) return undefined;
    const grant = currentUser.pagePermissions?.[pageKey];
    return grant ? Boolean(grant[action]) : undefined;
  };

  // Can the user do `action` (view | create | edit | delete) on the page? Use this to hide buttons.
  // Without a saved override, anyone who can open the page can use its actions, as before.
  const can = (pageKey, action = 'view') => {
    if (!currentUser) return false;
    if (['admin', 'administrator', 'manager'].includes(currentUser.role)) return true;
    const decided = pageDecision(pageKey, action);
    if (decided !== undefined) return decided;
    if (action !== 'view') return true;
    const legacyName = pageByKey(pageKey)?.legacy;
    return legacyName ? hasDepartmentAccess(legacyName) : true;
  };

  // Check if user has access to a page based on their department
  const hasDepartmentAccess = (page) => {
    if (!currentUser) return false;

    // Admin and manager have access to all pages
    if (currentUser.role === 'admin' || currentUser.role === 'manager') return true;

    // A saved page permission for this person wins over the department defaults
    const saved = pageDecision(pageKeyForName(page), 'view');
    if (saved !== undefined) return saved;

    // Department managers get their department's management pages on top of the department defaults
    const managerPages = ROLE_PAGE_NAMES[currentUser.role];
    if (managerPages?.includes(page)) return true;

    // Accountants: the finance pages (billing, accounting, reconciliation, procurement…)
    if (currentUser.role === 'accountant') {
      const key = pageKeyForName(page);
      if (key && defaultAccess(currentUser, key).view) return true;
    }

    // Universal pages everyone can access
    const universalPages = ['End Shift', 'Logout', 'Time & Attendance'];
    if (universalPages.includes(page)) return true;

    // Normalize department name (handle both formats: 'front_desk' and 'Front Desk')
    const normalizeDepartment = (dept) => {
      if (!dept) return '';

      // Remove '&' and extra spaces, replace with single space
      let normalized = dept.replace(/\s*&\s*/g, ' ').trim();

      // Convert 'front_desk' to 'Front Desk' format
      normalized = normalized
        .split('_')
        .map(word => word.charAt(0).toUpperCase() + word.slice(1))
        .join(' ');

      return normalized;
    };

    const normalizedDepartment = normalizeDepartment(currentUser.department);

    // Define department-specific access
    const departmentAccess = {
      'Front Desk': [
        'Dashboard', 'Reservations', 'Rooms', 'Guests', 'Billing',
        'Services', 'Bar', 'Settings'
      ],
      'Housekeeping': [
        'Rooms', 'Tasks', 'Settings'
      ],
      'Food Beverage': [ // Both 'Food & Beverage' and 'Food Beverage' supported. Stock and menu belong to the F&B manager.
        'Restaurant', 'Bar', 'Settings', 'Pool'
      ],
      'Management': [
        'Dashboard', 'Reservations', 'Rooms', 'Guests', 'Staff',
        'Tasks', 'Billing', 'Services', 'Inventory', 'Bar',
        'Reports', 'Settings', 'Staff Access', 'Pool'
      ],
      'Pool': [
        'Pool', 'Settings'
      ],
      'Maintenance': [
        'Dashboard', 'Tasks', 'Services', 'Settings'
      ],
      'Hr': [ // Human Resources
        'Dashboard', 'Staff', 'Reports', 'Settings', 'Staff Access'
      ],
    };

    // Check if user's department has access to the page
    return departmentAccess[normalizedDepartment]?.includes(page) || false;
  };

  return {
    hasPermission,
    can,
    pageDecision,
    hasAnyPermission,
    hasAllPermissions,
    hasDepartmentAccess
  };
};

export default usePermission;