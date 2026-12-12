import { useUser } from '../context/UserContext';

// Who signs housekeeping and maintenance work off: the housekeeping manager, and the hotel's managers and admins.
// The database enforces the same rule (app_is_housekeeping_authority); this only decides what the screens offer.
export const HOUSEKEEPING_AUTHORITY_ROLES = ['admin', 'administrator', 'manager', 'housekeeping_manager'];

const useHousekeepingAuthority = () => {
  const { currentUser } = useUser();
  return HOUSEKEEPING_AUTHORITY_ROLES.includes(currentUser?.role);
};

export default useHousekeepingAuthority;
