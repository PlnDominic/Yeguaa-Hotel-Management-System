import React, { useState, useEffect } from 'react';
import { useNavigate, useLocation } from 'react-router-dom';
import { FontAwesomeIcon } from '@fortawesome/react-fontawesome';
import {
  faHome,
  faCalendar,
  faBed,
  faUsers,
  faUser,
  faCog,
  faSignOutAlt,
  faBars,
  faTimes,
  faBell,
  faBellSlash,
  faDoorOpen,
  faDoorClosed,
  faUtensils,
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
  faShoppingCart,
  faMoneyBillWave,
  faClock,
  faClipboardCheck,
  faAddressBook,
  faCommentSms,
  faShieldHalved,
  faBook,
  faCashRegister,
  faBuildingColumns,
  faTruck,
  faBookOpen,
  faGaugeHigh
} from '@fortawesome/free-solid-svg-icons';
import { useTheme } from '../context/ThemeContext';
import { useUser } from '../context/UserContext';
import { getOfflineState } from '../offline';
import { useRoomReservation } from '../context/RoomReservationContext';
import usePermission from '../hooks/usePermission';
import '../styles/Sidebar.css';

const NAV_ALIAS = { '/guest-profiles': '/guests', '/revenue': '/billing' };
const Sidebar = ({ activeLink, isOpen, toggleSidebar }) => {
  const navigate = useNavigate();
  const location = useLocation();
  const activePath = NAV_ALIAS[location.pathname] || location.pathname;
  const { theme, toggleTheme } = useTheme();
  const { user, logoutUser } = useUser();
  const { isShiftActive, endShift } = useRoomReservation();
  const { hasDepartmentAccess } = usePermission();
  // const [sidebarOpen, setSidebarOpen] = useState(true); // Removed local state
  const sidebarOpen = isOpen; // Use prop instead
  useEffect(() => {
    document.documentElement.style.setProperty('--am-sidebar-w', sidebarOpen ? '244px' : '100px');
  }, [sidebarOpen]);
  const [routeCache, setRouteCache] = useState({});

  const currentUser = user;

  const isAdmin = currentUser?.role === 'admin';
  const isManager = currentUser?.role === 'manager';
  const isAccountant = currentUser?.role === 'accountant';
  const isFinance = isAdmin || isManager || isAccountant || currentUser?.role === 'administrator';
  const isStaff = currentUser?.role === 'staff';

  // Define all possible sidebar links with their icons
  const allSidebarLinks = [
    { name: 'Dashboard', path: '/dashboard', icon: faHome },
    { name: 'Reservations', path: '/reservations', icon: faCalendar },
    { name: 'Rooms', path: '/rooms', icon: faBed },
    { name: 'Guests', path: '/guests', icon: faUsers },
    { name: 'Communications', path: '/communications', icon: faCommentSms, show: isAdmin || isManager },
    { name: 'Staff', path: '/staff', icon: faUser, show: isAdmin || isManager },
    { name: 'Time & Attendance', path: '/time-attendance', icon: faClock },
    { name: 'Tasks', path: '/tasks', icon: faClipboardList },
    { name: 'Billing', path: '/billing', icon: faFileInvoiceDollar },
    { name: 'Operations', path: '/operations', icon: faClipboardCheck, show: isAdmin || isManager },
    { name: 'Services', path: '/services', icon: faWrench },
    {
      name: 'Inventory',
      path: '/inventory',
      icon: faBox,
      show: isAdmin || isManager ||
        currentUser?.department === 'Housekeeping' ||
        currentUser?.department === 'Food & Beverage'
    },
    { name: 'Bar', path: '/restaurant', icon: faUtensils },
    { name: 'Supermarket', path: '/supermarket', icon: faShoppingCart },
    { name: 'Pool', path: '/pool', icon: faSwimmingPool },
    { name: 'Accounting', path: '/accounting', icon: faBook, show: isFinance },
    { name: 'Cash & Expenses', path: '/cash', icon: faCashRegister },
    { name: 'Reconciliation', path: '/reconciliation', icon: faBuildingColumns, show: isFinance },
    { name: 'Procurement', path: '/procurement', icon: faTruck, show: isFinance || currentUser?.department === 'Food & Beverage' },
    { name: 'Recipes', path: '/recipes', icon: faBookOpen, show: isFinance || currentUser?.department === 'Food & Beverage' },
    { name: 'Control Centre', path: '/controls', icon: faShieldHalved },
    { name: 'Owner', path: '/owner', icon: faGaugeHigh, show: isAdmin || isManager || currentUser?.role === 'administrator' },
    { name: 'Revenue', path: '/revenue', icon: faChartLine, show: isFinance },
    { name: 'Reports', path: '/reports', icon: faChartBar, show: isAdmin || isManager },
    { name: 'Settings', path: '/settings', icon: faCog },
    { name: 'Access Control', path: '/admin/access-control', icon: faUserShield, show: isAdmin },
    { name: 'Staff Access', path: '/manager/access-control', icon: faUserShield, show: isManager }
  ];

  // Filter links based on user's department access
  const sidebarLinks = allSidebarLinks.filter(link => {
    if (link.show !== undefined) return link.show;
    return hasDepartmentAccess(link.name);
  });

  // Apple Music style: small section headings above groups of links
  const SECTION_OF = {
    Dashboard: 'Hotel',
    Reservations: 'Front Desk', Rooms: 'Front Desk', Guests: 'Front Desk', 'Guest Profiles': 'Front Desk', Communications: 'Front Desk',
    Staff: 'Team', 'Time & Attendance': 'Team', Tasks: 'Team',
    Billing: 'Money', Accounting: 'Money', 'Cash & Expenses': 'Money', Reconciliation: 'Money',
    Operations: 'Operations', Services: 'Operations', Inventory: 'Operations', Procurement: 'Operations', Recipes: 'Operations', Bar: 'Operations', Supermarket: 'Operations', Pool: 'Operations',
    'Control Centre': 'Admin', Owner: 'Admin', Revenue: 'Admin', Reports: 'Admin', Settings: 'Admin', 'Access Control': 'Admin', 'Staff Access': 'Admin'
  };



  const handleNavigation = (path) => {
    navigate(path);
    // Auto-close sidebar on mobile after navigation
    if (window.innerWidth < 768 && isOpen) {
      toggleSidebar();
    }
  };

  const handleLogout = () => {
    const waiting = getOfflineState().queued;
    if (waiting > 0 && !window.confirm(`${waiting} change${waiting === 1 ? ' has' : 's have'} not been uploaded yet. They stay saved on this device and upload the next time you sign in with this account while online. Log out anyway?`)) {
      return;
    }
    logoutUser();
    navigate('/');
  };

  return (
    <div className={`sidebar-container ${theme === 'dark' ? 'dark-mode' : 'light-mode'} ${sidebarOpen ? 'expanded' : 'collapsed'}`}>
      <div className="sidebar-backdrop"></div>
      <div className="sidebar-content">
        <div className="sidebar-header">
          <div className="header-content">
            <button
              onClick={toggleSidebar}
              className="toggle-button"
              aria-label={sidebarOpen ? "Collapse sidebar" : "Expand sidebar"}
            >
              <div className="button-glow"></div>
              <FontAwesomeIcon icon={sidebarOpen ? faTimes : faBars} />
            </button>
            {sidebarOpen && (
              <h2 className="sidebar-title">
                <div className="title-with-logo">
                  <img
                    src="/logo.jpg"
                    alt="Yeguaa Hotel Logo"
                    className="hotel-logo"
                  />
                  <span className="title-glow">Yeguaa Hotel</span>
                </div>
              </h2>
            )}
          </div>
        </div>

        <div className="sidebar-navigation">
          <nav>
            <ul className="nav-links">
              {sidebarLinks.map((link, index) => (
                <React.Fragment key={link.name}>
                {sidebarOpen && SECTION_OF[link.name] && SECTION_OF[link.name] !== SECTION_OF[sidebarLinks[index - 1]?.name] && (
                  <li className="nav-section" aria-hidden="true">{SECTION_OF[link.name]}</li>
                )}
                <li className={activePath === link.path ? 'active' : ''}>
                  <a
                    href="#"
                    className={`nav-link ${activePath === link.path ? 'active' : ''}`}
                    onClick={(e) => {
                      e.preventDefault();
                      handleNavigation(link.path);
                    }}
                    data-name={link.name}
                  >
                    <div className="link-highlight"></div>
                    <div className="icon-container">
                      <FontAwesomeIcon icon={link.icon} />
                    </div>
                    {sidebarOpen && <span className="link-text">{link.name}</span>}
                  </a>
                </li>
                </React.Fragment>
              ))}
            </ul>
          </nav>
        </div>

        <div className="sidebar-footer">
          <button
            onClick={toggleTheme}
            className="footer-button theme-toggle"
          >
            <div className="button-glow"></div>
            <FontAwesomeIcon icon={theme === 'dark' ? faSun : faMoon} className={sidebarOpen ? 'with-text' : ''} />
            {sidebarOpen && <span>{theme === 'dark' ? 'Light Mode' : 'Dark Mode'}</span>}
          </button>

          <button
            onClick={handleLogout}
            className="footer-button logout"
          >
            <div className="button-glow"></div>
            <FontAwesomeIcon icon={faSignOutAlt} className={sidebarOpen ? 'with-text' : ''} />
            {sidebarOpen && <span>Logout</span>}
          </button>
        </div>
      </div>
    </div>
  );
};

export default Sidebar;
