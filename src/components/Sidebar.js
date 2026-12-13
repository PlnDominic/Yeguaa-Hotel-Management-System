import React, { useEffect } from 'react';
import HotelWordmark from './HotelWordmark';
import { Link, useLocation } from 'react-router-dom';
import { FontAwesomeIcon } from '@fortawesome/react-fontawesome';
import {
  faHome,
  faCalendar,
  faUsers,
  faUser,
  faCog,
  faSignOutAlt,
  faBars,
  faUtensils,
  faFire,
  faClipboardList,
  faFileInvoiceDollar,
  faBox,
  faChartBar,
  faChartLine,
  faUserShield,
  faWrench,
  faSun,
  faMoon,
  faSwimmingPool,
  faClock,
  faClipboardCheck,
  faCommentSms,
  faShieldHalved,
  faBook,
  faCashRegister,
  faBuildingColumns,
  faTruck,
  faBookOpen,
  faEllipsis
} from '@fortawesome/free-solid-svg-icons';
import { useTheme } from '../context/ThemeContext';
import { useUser } from '../context/UserContext';
import { getOfflineState } from '../offline';
import usePermission from '../hooks/usePermission';
import { pageKeyForName } from '../lib/pageCatalog';
import '../styles/Sidebar.css';

const NAV_ALIAS = { '/reservations': '/bookings', '/guests': '/bookings', '/guest-profiles': '/bookings' };

const Sidebar = ({ isOpen, toggleSidebar }) => {
  const { pathname } = useLocation();
  const activePath = NAV_ALIAS[pathname] || pathname;
  const { theme, toggleTheme } = useTheme();
  const { user: currentUser, logoutUser } = useUser();
  const { hasDepartmentAccess, pageDecision, can } = usePermission();

  useEffect(() => {
    document.documentElement.style.setProperty('--am-sidebar-w', isOpen ? '260px' : '80px');
  }, [isOpen]);

  const isAdmin = currentUser?.role === 'admin';
  const isManager = currentUser?.role === 'manager';
  const isAccountant = currentUser?.role === 'accountant';   // the Accounting department gets the accountant role
  const isFinance = isAdmin || isManager || isAccountant || currentUser?.role === 'administrator';
  const isFbManager = currentUser?.role === 'fb_manager';
  const isDepartmentManager = isFbManager || currentUser?.role === 'housekeeping_manager';

  // Define all possible sidebar links with their icons
  const allSidebarLinks = [
    { name: 'Dashboard', path: '/dashboard', icon: faHome },
    { name: 'Reservations', label: 'Bookings', path: '/bookings', icon: faCalendar },
    { name: 'Communications', path: '/communications', icon: faCommentSms, show: isAdmin || isManager },
    { name: 'Staff', path: '/staff', icon: faUser, show: isAdmin || isManager || ['hr', 'hr_manager', 'human_resources'].includes(currentUser?.role) },
    { name: 'HR & Payroll', path: '/hr', icon: faUser, show: isAdmin || isManager || isAccountant || ['hr', 'hr_manager'].includes(currentUser?.role) },
    { name: 'Time & Attendance', path: '/time-attendance', icon: faClock },
    { name: 'Tasks', path: '/tasks', icon: faClipboardList },
    { name: 'Billing', path: '/billing', icon: faFileInvoiceDollar },
    { name: 'Operations', path: '/operations', icon: faClipboardCheck, show: isAdmin || isManager },
    { name: 'Services', path: '/services', icon: faWrench },
    {
      name: 'Inventory',
      path: '/inventory',
      icon: faBox,
      show: isAdmin || isManager || isDepartmentManager ||
        currentUser?.department === 'Housekeeping'
    },
    { name: 'Bar', label: 'Bar & Restaurant', path: '/restaurant', icon: faUtensils },
    { name: 'Kitchen', path: '/kitchen', icon: faFire, show: can('bar', 'view') },
    { name: 'Pool', path: '/pool', icon: faSwimmingPool },
    { name: 'Accounting', path: '/accounting', icon: faBook, show: isFinance },
    { name: 'Cash & Expenses', path: '/cash', icon: faCashRegister },
    { name: 'Reconciliation', path: '/reconciliation', icon: faBuildingColumns, show: isFinance },
    { name: 'Procurement', path: '/procurement', icon: faTruck, show: isFinance },
    { name: 'Recipes', path: '/recipes', icon: faBookOpen, show: isFinance || isFbManager },
    { name: 'Control Centre', path: '/controls', icon: faShieldHalved },
    { name: 'Revenue', path: '/revenue', icon: faChartLine, show: isFinance },
    { name: 'Reports', path: '/reports', icon: faChartBar, show: isAdmin || isManager },
    { name: 'Settings', path: '/settings', icon: faCog },
    { name: 'Access Control', path: '/admin/access-control', icon: faUserShield, show: isAdmin },
    { name: 'Staff Access', path: '/manager/access-control', icon: faUserShield, show: isManager }
  ];

  // Filter links based on user's department access
  const sidebarLinks = allSidebarLinks.filter(link => {
    // A page permission saved by an administrator decides first: it can hide a page or reveal one.
    const saved = pageDecision(pageKeyForName(link.name), 'view');
    if (saved !== undefined) return saved;
    if (link.show !== undefined) return link.show;
    return hasDepartmentAccess(link.name);
  });

  // Keep related destinations together.
  const SECTION_OF = {
    Dashboard: 'Front Desk',
    Reservations: 'Front Desk', Rooms: 'Front Desk', Guests: 'Front Desk', 'Guest Profiles': 'Front Desk', Communications: 'Front Desk',
    Staff: 'Team', 'HR & Payroll': 'Team', 'Time & Attendance': 'Team', Tasks: 'Team',
    Billing: 'Money', Accounting: 'Money', 'Cash & Expenses': 'Money', Reconciliation: 'Money',
    Operations: 'Operations', Services: 'Operations', Inventory: 'Operations', Procurement: 'Operations', Recipes: 'Operations', Bar: 'Operations', Kitchen: 'Operations', Pool: 'Operations',
    'Control Centre': 'Admin', Revenue: 'Admin', Reports: 'Admin', Settings: 'Admin', 'Access Control': 'Admin', 'Staff Access': 'Admin'
  };



  const linkGroups = new Map();
  for (const link of sidebarLinks) {
    const section = SECTION_OF[link.name];
    if (!linkGroups.has(section)) linkGroups.set(section, []);
    linkGroups.get(section).push(link);
  }

  const closeMobileSidebar = () => {
    if (window.innerWidth < 768 && isOpen) toggleSidebar();
  };

  const handleLogout = () => {
    const waiting = getOfflineState().queued;
    if (waiting > 0 && !window.confirm(`${waiting} change${waiting === 1 ? ' has' : 's have'} not been uploaded yet. They stay saved on this device and upload the next time you sign in with this account while online. Log out anyway?`)) {
      return;
    }
    logoutUser('/');
  };

  const accountName = currentUser?.fullName || currentUser?.username || 'Staff account';
  const initials = accountName.trim().split(/\s+/).slice(0, 2).map(word => word[0]).join('').toUpperCase();

  return (
    <>
      {isOpen && <button type="button" className="hotel-sidebar-scrim" aria-label="Close navigation" onClick={toggleSidebar} />}
      <aside className={`hotel-sidebar ${isOpen ? 'is-expanded' : 'is-collapsed'}`} data-theme={theme} aria-label="Hotel sidebar">
        <header className="hotel-sidebar-header">
          <button type="button" className="hotel-sidebar-toggle" onClick={toggleSidebar}
            aria-controls="hotel-sidebar-navigation" aria-expanded={isOpen} aria-label={isOpen ? 'Collapse sidebar' : 'Expand sidebar'}>
            <FontAwesomeIcon icon={faBars} />
          </button>
          {isOpen && <HotelWordmark className="hotel-sidebar-wordmark" />}
        </header>

        <nav id="hotel-sidebar-navigation" className="hotel-sidebar-navigation" aria-label="Hotel navigation">
          {[...linkGroups].map(([section, links]) => (
            <ul key={section} aria-label={section}>
              {isOpen && <li className="hotel-sidebar-heading" aria-hidden="true">{section}</li>}
              {links.map(link => (
                <li key={link.path}>
                  <Link to={link.path} onClick={closeMobileSidebar} title={isOpen ? undefined : (link.label || link.name)}
                    aria-current={activePath === link.path ? 'page' : undefined} aria-label={link.label || link.name}>
                    <FontAwesomeIcon icon={link.icon} />
                    {isOpen && <span>{link.label || link.name}</span>}
                  </Link>
                </li>
              ))}
            </ul>
          ))}
        </nav>

        <footer className="hotel-sidebar-footer">
          <div className="hotel-sidebar-theme" role="group" aria-label="Color theme">
            <button type="button" aria-label="Light theme" title="Light theme" aria-pressed={theme === 'light'}
              onClick={() => { if (theme !== 'light') toggleTheme(); }}>
              <FontAwesomeIcon icon={faSun} />
            </button>
            <button type="button" aria-label="Dark theme" title="Dark theme" aria-pressed={theme === 'dark'}
              onClick={() => { if (theme !== 'dark') toggleTheme(); }}>
              <FontAwesomeIcon icon={faMoon} />
            </button>
          </div>

          <details className="hotel-sidebar-account" onKeyDown={event => {
            if (event.key === 'Escape' && event.currentTarget.open) {
              event.currentTarget.open = false;
              event.currentTarget.querySelector('summary')?.focus();
            }
          }}>
            <summary aria-label={`Account options for ${accountName}`}>
              <span className="hotel-sidebar-avatar" aria-hidden="true">
                {currentUser?.avatar_url ? <img src={currentUser.avatar_url} alt="" /> : initials}
              </span>
              {isOpen && <><span className="hotel-sidebar-account-name">{accountName}</span><FontAwesomeIcon icon={faEllipsis} /></>}
            </summary>
            <div className="hotel-sidebar-account-menu">
              <Link to="/profile" onClick={event => {
                event.currentTarget.closest('details').open = false;
                closeMobileSidebar();
              }}><FontAwesomeIcon icon={faUser} /> Profile</Link>
              <button type="button" onClick={handleLogout}><FontAwesomeIcon icon={faSignOutAlt} /> Log out</button>
            </div>
          </details>
        </footer>
      </aside>
    </>
  );
};

export default Sidebar;
