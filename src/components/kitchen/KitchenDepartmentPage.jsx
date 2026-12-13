import React, { useState } from 'react';
import { FaFire, FaClipboardList } from 'react-icons/fa';
import DashboardLayout from '../DashboardLayout';
import KitchenPage from '../restaurant/KitchenPage';
import StoreRequisitions from '../inventory/StoreRequisitions';
import { useTheme } from '../../context/ThemeContext';
import { useUser } from '../../context/UserContext';

const KITCHEN_LOCATION = 'Kitchen';
const REPORT_ROLES = ['admin', 'administrator', 'manager', 'fb_manager', 'accountant', 'chef', 'cook', 'kitchen', 'kitchen_staff'];

// The kitchen department: the live order board and the kitchen's own stock requests to the Main Store.
const KitchenDepartmentPage = () => {
  const { theme } = useTheme();
  const { currentUser } = useUser();
  const dark = theme === 'dark';
  const [tab, setTab] = useState('orders');
  const tabs = [['orders', 'Kitchen Orders', FaFire], ['requests', 'Inventory Request', FaClipboardList]];

  return (
    <DashboardLayout activeLink="Kitchen" title="Kitchen">
      <div className="flex flex-col h-full">
        <div className={`mb-6 border-b ${dark ? 'border-gray-700' : 'border-gray-300'}`}>
          <nav className="flex -mb-px space-x-4 overflow-x-auto">
            {tabs.map(([key, label, Icon]) => (
              <button key={key} type="button" onClick={() => setTab(key)}
                className={`py-3 px-4 font-medium text-sm inline-flex items-center whitespace-nowrap ${tab === key
                  ? `border-b-2 border-blue-500 ${dark ? 'text-blue-400' : 'text-blue-600'}`
                  : `${dark ? 'text-gray-400 hover:text-gray-300' : 'text-gray-600 hover:text-gray-800'}`}`}>
                <Icon className="mr-2" />{label}
              </button>
            ))}
          </nav>
        </div>
        {tab === 'orders' && <KitchenPage canReport={REPORT_ROLES.includes(currentUser?.role)} />}
        {tab === 'requests' && <StoreRequisitions location={KITCHEN_LOCATION} title="Request stock from the Main Store" />}
      </div>
    </DashboardLayout>
  );
};

export default KitchenDepartmentPage;
