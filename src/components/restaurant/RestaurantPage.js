import React, { useState, useEffect } from 'react';
import { FaSearch, FaPlus, FaChartBar, FaUtensils, FaGlassMartiniAlt, FaFolder, FaTimes, FaEdit, FaTrash, FaMoneyBillWave, FaShoppingCart, FaStar, FaChartLine, FaMoon, FaClipboardList } from 'react-icons/fa';
import { motion, AnimatePresence } from 'framer-motion';
import { useRestaurant } from '../../context/RestaurantContext';
import { useInventory } from '../../context/InventoryContext';
import { useTheme } from '../../context/ThemeContext';
import { useUser } from '../../context/UserContext';
import MenuItemModal from './MenuItemModal';
import CategoryModal from './CategoryModal';
import OrderManagement from './OrderManagement';
import BarPOS from './BarPOS';
import EndOfDayPanel from './EndOfDayPanel';
import DailySalesReport from './DailySalesReport';
import StoreRequisitions from '../inventory/StoreRequisitions';
import DashboardLayout from '../DashboardLayout';
import toast from 'react-hot-toast';
import supabase from '../../supabaseClient';
import { categoryHues, categoryTone } from '../../utils/categoryColors';
import usePermission from '../../hooks/usePermission';
import useLiveStock from '../../hooks/useLiveStock';

const RestaurantPage = () => {
  const { menuItems, categories, loading, error, fetchMenuItems, deleteMenuItem } = useRestaurant();
  const { theme } = useTheme();
  const { can } = usePermission();
  const canSeeMenu = can('menu', 'view');          // Menu Management tab: the F&B manager and the hotel's managers
  const canSeeStock = can('inventory', 'view');    // Bar Inventory tab
  const { currentUser } = useUser();
  // Daily sales and stock report: the same people who see every waiter's close (managers, the F&B manager, the accountant).
  const canSeeReport = ['admin', 'administrator', 'manager', 'fb_manager', 'accountant'].includes(currentUser?.role);
  const dark = theme === 'dark';
  const [searchTerm, setSearchTerm] = useState('');
  const [categoryFilter, setCategoryFilter] = useState('');
  const [activeTab, setActiveTab] = useState('pos');
  const [isMenuItemModalOpen, setIsMenuItemModalOpen] = useState(false);
  const [isCategoryModalOpen, setIsCategoryModalOpen] = useState(false);
  const [selectedMenuItem, setSelectedMenuItem] = useState(null);
  const [selectedCategory, setSelectedCategory] = useState(null);

  // The hotel has one bar; its stock is kept under this department name.
  const activeBarTab = 'VIP pub';
  const { stock: barStock } = useLiveStock(activeBarTab);
  const [isCategoriesSectionExpanded, setIsCategoriesSectionExpanded] = useState(false);


  // Modal functions for Menu Items
  const openAddMenuItemModal = () => {
    setSelectedMenuItem(null);
    setIsMenuItemModalOpen(true);
  };

  // Filter menu items based on search term and category using useMemo to prevent unnecessary recalculations
  const filteredMenuItems = React.useMemo(() => {
    return menuItems.filter(item => {
      const matchesSearch = item.name.toLowerCase().includes(searchTerm.toLowerCase()) ||
        (item.description && item.description.toLowerCase().includes(searchTerm.toLowerCase()));
      const matchesCategory = categoryFilter === '' || item.category_id === categoryFilter;
      // Filter by active bar tab. Assuming item.bar_location exists. 
      // If it doesn't exist on old items, we might want to default them to 'VIP pub' or show them in all?
      // For now, strict filtering:
      return matchesSearch && matchesCategory;
    });
  }, [menuItems, searchTerm, categoryFilter]);

  // Group the filtered items by category (uncategorised last) so a long menu reads as sections.
  const menuGroups = React.useMemo(() => {
    const byId = new Map();
    filteredMenuItems.forEach((it) => {
      const key = it.category_id || '';
      if (!byId.has(key)) byId.set(key, []);
      byId.get(key).push(it);
    });
    const ordered = categories.filter((c) => byId.has(c.id)).map((c) => ({ id: c.id, name: c.name, items: byId.get(c.id) }));
    if (byId.has('')) ordered.push({ id: '', name: 'Uncategorised', items: byId.get('') });
    return ordered;
  }, [filteredMenuItems, categories]);
  const hues = React.useMemo(() => categoryHues(categories), [categories]);


  // Refresh menu items when the component mounts, with proper dependency handling
  useEffect(() => {
    let isMounted = true;

    const loadMenuItems = async () => {
      if (isMounted) {
        await fetchMenuItems();
      }
    };

    loadMenuItems();

    // Cleanup function to prevent state updates after unmount
    return () => {
      isMounted = false;
    };
  // eslint-disable-next-line react-hooks/exhaustive-deps -- intentional: runs on the listed triggers only
  }, []); // Empty dependency array since fetchMenuItems is from context


  const openEditMenuItemModal = (item) => {
    setSelectedMenuItem(item);
    setIsMenuItemModalOpen(true);
  };

  const closeMenuItemModal = React.useCallback(() => {
    // Close the modal first
    setIsMenuItemModalOpen(false);
    setSelectedMenuItem(null);

    // Use setTimeout to allow the modal closing animation to complete
    // before refreshing the data to avoid UI jank
    setTimeout(() => {
      fetchMenuItems(); // Refresh menu items after modal closes to get latest data
    }, 300);
  }, [fetchMenuItems]);

  // Handle delete menu item
  const handleDeleteMenuItem = async (itemId) => {
    if (window.confirm('Are you sure you want to delete this menu item?')) {
      try {
        await deleteMenuItem(itemId);
        toast.success('Menu item deleted successfully');
      } catch (error) {
        console.error('Error deleting menu item:', error);
        toast.error('Failed to delete menu item');
      }
    }
  };

  // Modal functions for Categories
  const openAddCategoryModal = () => {
    setSelectedCategory(null);
    setIsCategoryModalOpen(true);
  };

  const openEditCategoryModal = (category) => {
    setSelectedCategory(category);
    setIsCategoryModalOpen(true);
  };

  const closeCategoryModal = () => {
    setIsCategoryModalOpen(false);
    setSelectedCategory(null);
  };

  // Content for the Restaurant page
  const pageContent = (
    <div className="flex flex-col h-full">
      {/* Tabs Navigation */}
      <div className="mb-6">
        <div className={`border-b ${theme === 'dark' ? 'border-gray-700' : 'border-gray-300'}`}>
          <nav className="flex -mb-px space-x-4 overflow-x-auto">
            {canSeeMenu && <button
              onClick={() => setActiveTab('menu')}
              className={`py-3 px-4 font-medium text-sm inline-flex items-center whitespace-nowrap ${activeTab === 'menu'
                ? `border-b-2 border-blue-500 ${theme === 'dark' ? 'text-blue-400' : 'text-blue-600'}`
                : `${theme === 'dark' ? 'text-gray-400 hover:text-gray-300' : 'text-gray-600 hover:text-gray-800'}`
                }`}
            >
              <FaUtensils className="mr-2" />
              Menu Management
            </button>}
            <button
              onClick={() => setActiveTab('pos')}
              className={`py-3 px-4 font-medium text-sm inline-flex items-center whitespace-nowrap ${activeTab === 'pos'
                ? `border-b-2 border-blue-500 ${theme === 'dark' ? 'text-blue-400' : 'text-blue-600'}`
                : `${theme === 'dark' ? 'text-gray-400 hover:text-gray-300' : 'text-gray-600 hover:text-gray-800'}`
                }`}
            >
              <FaShoppingCart className="mr-2" />
              Point of Sale
            </button>
            <button
              onClick={() => setActiveTab('orders')}
              className={`py-3 px-4 font-medium text-sm inline-flex items-center whitespace-nowrap ${activeTab === 'orders'
                ? `border-b-2 border-blue-500 ${theme === 'dark' ? 'text-blue-400' : 'text-blue-600'}`
                : `${theme === 'dark' ? 'text-gray-400 hover:text-gray-300' : 'text-gray-600 hover:text-gray-800'}`
                }`}
            >
              <FaChartBar className="mr-2" />
              Orders
            </button>
            <button
              onClick={() => setActiveTab('eod')}
              className={`py-3 px-4 font-medium text-sm inline-flex items-center whitespace-nowrap ${activeTab === 'eod'
                ? `border-b-2 border-blue-500 ${theme === 'dark' ? 'text-blue-400' : 'text-blue-600'}`
                : `${theme === 'dark' ? 'text-gray-400 hover:text-gray-300' : 'text-gray-600 hover:text-gray-800'}`
                }`}
            >
              <FaMoon className="mr-2" />
              End of Day
            </button>
            {canSeeReport && <button
              onClick={() => setActiveTab('report')}
              className={`py-3 px-4 font-medium text-sm inline-flex items-center whitespace-nowrap ${activeTab === 'report'
                ? `border-b-2 border-blue-500 ${theme === 'dark' ? 'text-blue-400' : 'text-blue-600'}`
                : `${theme === 'dark' ? 'text-gray-400 hover:text-gray-300' : 'text-gray-600 hover:text-gray-800'}`
                }`}
            >
              <FaChartLine className="mr-2" />
              Daily Report
            </button>}
            <button
              onClick={() => setActiveTab('requests')}
              className={`py-3 px-4 font-medium text-sm inline-flex items-center whitespace-nowrap ${activeTab === 'requests'
                ? `border-b-2 border-blue-500 ${theme === 'dark' ? 'text-blue-400' : 'text-blue-600'}`
                : `${theme === 'dark' ? 'text-gray-400 hover:text-gray-300' : 'text-gray-600 hover:text-gray-800'}`
                }`}
            >
              <FaClipboardList className="mr-2" />
              Inventory Request
            </button>
            {canSeeStock && <button
              onClick={() => setActiveTab('inventory')}
              className={`py-3 px-4 font-medium text-sm inline-flex items-center whitespace-nowrap ${activeTab === 'inventory'
                ? `border-b-2 border-blue-500 ${theme === 'dark' ? 'text-blue-400' : 'text-blue-600'}`
                : `${theme === 'dark' ? 'text-gray-400 hover:text-gray-300' : 'text-gray-600 hover:text-gray-800'}`
                }`}
            >
              <FaGlassMartiniAlt className="mr-2" />
              Bar Inventory
            </button>}
          </nav>
        </div>

        {activeTab === 'menu' && canSeeMenu && (
          <div className="mt-6 space-y-4">
            <div className="flex flex-col sm:flex-row gap-3">
              <div className="flex-1 relative">
                <FaSearch className={`absolute left-3 top-1/2 -translate-y-1/2 ${dark ? 'text-gray-500' : 'text-gray-400'}`} />
                <input
                  type="text"
                  placeholder="Search menu items..."
                  value={searchTerm}
                  onChange={(e) => setSearchTerm(e.target.value)}
                  className={`w-full pl-10 pr-10 py-2.5 rounded-xl border shadow-sm focus:outline-none focus:ring-2 focus:ring-blue-500/50 ${dark ? 'bg-gray-800 border-gray-700 text-white placeholder-gray-500' : 'bg-white border-gray-300 text-gray-800 placeholder-gray-400'}`}
                />
                {searchTerm && (
                  <button type="button" aria-label="Clear search" onClick={() => setSearchTerm('')}
                    className={`absolute right-3 top-1/2 -translate-y-1/2 p-1 rounded-full ${dark ? 'text-gray-400 hover:text-white' : 'text-gray-500 hover:text-gray-700'}`}>
                    <FaTimes className="text-xs" />
                  </button>
                )}
              </div>
              <button type="button" onClick={openAddMenuItemModal}
                className="inline-flex items-center justify-center gap-2 px-5 py-2.5 rounded-xl bg-blue-600 hover:bg-blue-700 text-white font-medium shadow-sm transition-colors">
                <FaPlus /> Add Menu Item
              </button>
            </div>

            <div className="flex flex-wrap items-center gap-2">
              {[{ id: '', name: 'All', count: menuItems.length }, ...categories.map((c) => ({ ...c, count: menuItems.filter((i) => i.category_id === c.id).length }))].map((c) => {
                const active = categoryFilter === c.id;
                return (
                  <span key={c.id || 'all'} className={`inline-flex items-center rounded-full border text-sm transition-colors ${active
                    ? 'bg-blue-600 border-blue-600 text-white'
                    : dark ? 'border-gray-700 text-gray-300 hover:bg-gray-800' : 'border-gray-300 text-gray-700 hover:bg-gray-100'}`}>
                    <button type="button" onClick={() => setCategoryFilter(c.id)} className="px-3 py-1.5">
                      {c.id && <span className="inline-block w-2 h-2 rounded-full mr-1.5 align-middle" style={{ background: active ? '#fff' : categoryTone(hues, c.id, dark).accent }} />}
                      {c.name} <span className={active ? 'opacity-80' : 'opacity-60'}>· {c.count}</span>
                    </button>
                    {active && c.id && (
                      <button type="button" title="Edit category" aria-label="Edit category" onClick={() => openEditCategoryModal(c)} className="pr-3 pl-1 py-1.5 opacity-80 hover:opacity-100">
                        <FaEdit className="text-xs" />
                      </button>
                    )}
                  </span>
                );
              })}
              <button type="button" onClick={openAddCategoryModal}
                className={`inline-flex items-center gap-1 px-3 py-1.5 rounded-full border border-dashed text-sm ${dark ? 'border-gray-600 text-gray-400 hover:text-blue-400 hover:border-blue-500' : 'border-gray-300 text-gray-500 hover:text-blue-600 hover:border-blue-400'}`}>
                <FaPlus className="text-xs" /> Category
              </button>
            </div>
          </div>
        )}
      </div>

      {/* Content based on active tab */}
      <div className="content-area flex-1 overflow-y-auto">
        {activeTab === 'menu' && canSeeMenu && (
          <div>
            {/* Menu items grid */}
            {loading ? (
              <div className="flex justify-center items-center p-12">
                <div className="animate-spin rounded-full h-12 w-12 border-b-2 border-blue-500"></div>
              </div>
            ) : error ? (
              <div className={`p-6 text-center ${theme === 'dark' ? 'text-red-400' : 'text-red-600'}`}>
                <p>Error loading menu items. Please try again later.</p>
              </div>
            ) : filteredMenuItems.length > 0 ? (
              <div className="space-y-8">
                {menuGroups.map((g) => (
                  <section key={g.id || 'none'}>
                    {!categoryFilter && (
                      <div className="flex items-center gap-3 mb-3">
                        <span className="w-2.5 h-2.5 rounded-full" style={{ background: categoryTone(hues, g.id, dark).accent }} />
                        <h2 className={`text-base font-semibold ${dark ? 'text-gray-100' : 'text-gray-900'}`}>{g.name}</h2>
                        <span className={`text-xs px-2 py-0.5 rounded-full ${dark ? 'bg-gray-700 text-gray-300' : 'bg-gray-100 text-gray-600'}`}>{g.items.length}</span>
                        <div className={`flex-1 h-px ${dark ? 'bg-gray-700' : 'bg-gray-200'}`} />
                      </div>
                    )}
                    <div className="grid grid-cols-2 md:grid-cols-3 lg:grid-cols-4 2xl:grid-cols-6 gap-2.5 sm:gap-3">
                      {g.items.map((item) => (
                        <MenuItemCard
                          key={`menu-item-card-${item.id}`}
                          item={item}
                          units={barStock[item.inventory_item_id]}
                          theme={theme}
                          tone={categoryTone(hues, item.category_id, dark)}
                          openEditMenuItemModal={openEditMenuItemModal}
                          handleDeleteMenuItem={handleDeleteMenuItem}
                        />
                      ))}
                    </div>
                  </section>
                ))}
              </div>
            ) : (
              <div className={`p-12 text-center ${theme === 'dark' ? 'text-gray-400' : 'text-gray-500'}`}>
                <FaSearch className="mx-auto text-4xl mb-4" />
                <p className="text-xl font-medium mb-2">{(searchTerm || categoryFilter !== '') ? 'No results for your filters' : 'No menu items yet'}</p>
                <p>{(searchTerm || categoryFilter !== '') ? 'Try a different search or category.' : 'Use "Add Menu Item" to create the first one.'}</p>
              </div>
            )}
          </div>
        )}

        {activeTab === 'pos' && <BarPOS activeBar={activeBarTab} />}

        {activeTab === 'orders' && (
          <div>
            <OrderManagement activeBar={activeBarTab} />
          </div>
        )}

        {activeTab === 'requests' && <StoreRequisitions location={activeBarTab} title="Request stock from the Main Store" />}

        {activeTab === 'eod' && <EndOfDayPanel />}

        {activeTab === 'report' && canSeeReport && <DailySalesReport />}

        {activeTab === 'inventory' && canSeeStock && (
          <BarInventoryView activeBar={activeBarTab} />
        )}
      </div>
      {isMenuItemModalOpen && (
        <MenuItemModal
          isOpen={isMenuItemModalOpen}
          onClose={closeMenuItemModal}
          menuItem={selectedMenuItem}
        />
      )}
      {isCategoryModalOpen && (
        <CategoryModal
          isOpen={isCategoryModalOpen}
          onClose={closeCategoryModal}
          category={selectedCategory}
        />
      )}
    </div>
  );

  return (
    <DashboardLayout activeLink="Bar" title="Bar & Restaurant">
      {pageContent}
    </DashboardLayout>
  );
};

// Menu Item Card Component - memoized to prevent unnecessary re-renders
const MenuItemCard = React.memo(function MenuItemCard({ item, units, theme, tone, openEditMenuItemModal, handleDeleteMenuItem }) {
  const dark = theme === 'dark';
  const muted = dark ? 'text-gray-400' : 'text-gray-500';
  const tones = {
    purple: dark ? 'bg-purple-900/30 text-purple-400' : 'bg-purple-100 text-purple-800',
    green: dark ? 'bg-green-900/30 text-green-400' : 'bg-green-100 text-green-800',
    blue: dark ? 'bg-blue-900/30 text-blue-400' : 'bg-blue-100 text-blue-800',
    red: dark ? 'bg-red-900/30 text-red-400' : 'bg-red-100 text-red-800',
  };
  const badge = (color) => `px-2 py-0.5 text-xs rounded-full ${tones[color]}`;
  const diet = [item.is_vegetarian && 'Vegetarian', item.is_vegan && 'Vegan', item.is_gluten_free && 'Gluten free'].filter(Boolean);

  const unavailable = item.is_available === false;

  return (
    <div style={{ background: tone.bg }}
      className={`group relative flex flex-col rounded-2xl p-3 sm:p-4 shadow-[0_1px_2px_rgba(16,24,40,0.06),0_6px_16px_rgba(16,24,40,0.10)] transition-all duration-200 hover:-translate-y-0.5 hover:shadow-[0_2px_4px_rgba(16,24,40,0.08),0_14px_28px_rgba(16,24,40,0.16)] ${unavailable ? 'opacity-60' : ''}`}>
      {item.image_url && (
        <img src={item.image_url} alt="" className="h-24 sm:h-28 w-full object-cover rounded-xl mb-3" loading="lazy" />
      )}

      <div className="flex-1 min-w-0">
        <h3 className="font-semibold text-sm sm:text-base leading-snug line-clamp-2 pr-14 min-h-[2.5rem]">{item.name}</h3>
        {item.description && <p className={`mt-1 text-xs sm:text-sm line-clamp-2 ${muted}`}>{item.description}</p>}
      </div>

      <div className="mt-3 flex items-end justify-between gap-2">
        <span className={`text-lg sm:text-xl font-bold tabular-nums ${dark ? 'text-green-400' : 'text-green-600'}`}>₵{Number(item.price).toFixed(2)}</span>
        <div className="flex flex-wrap justify-end gap-1">
          {unavailable && <span className={badge('red')}>Unavailable</span>}
          {item.station === 'kitchen' && <span className={badge('purple')} title="Orders go to the Kitchen page">Kitchen</span>}
          {item.inventory_item_id && (units === undefined
            ? <span className={badge('blue')} title="Sales reduce stock">Stock</span>
            : <span className={badge(units < 1 ? 'red' : 'blue')} title="Left in stock">{units < 1 ? 'Out of stock' : `${Math.floor(units / (Number(item.inventory_quantity_needed) || 1))} left`}</span>)}
          {diet.map((d) => <span key={d} className={badge('green')}>{d}</span>)}
        </div>
      </div>

      {item.preparation_time ? <p className={`mt-1 text-xs ${muted}`}>{item.preparation_time} mins</p> : null}

      <div className="absolute top-2 right-2 flex gap-0.5 md:opacity-0 md:group-hover:opacity-100 md:group-focus-within:opacity-100 transition-opacity">
        <button type="button" title="Edit" aria-label={`Edit ${item.name}`} onClick={() => openEditMenuItemModal(item)}
          className={`p-2 rounded-full ${dark ? 'hover:bg-gray-700 text-gray-300' : 'hover:bg-gray-100 text-gray-600'}`}><FaEdit className="h-3.5 w-3.5" /></button>
        <button type="button" title="Delete" aria-label={`Delete ${item.name}`} onClick={() => handleDeleteMenuItem(item.id)}
          className={`p-2 rounded-full ${dark ? 'hover:bg-gray-700 text-red-400' : 'hover:bg-gray-100 text-red-600'}`}><FaTrash className="h-3.5 w-3.5" /></button>
      </div>
    </div>
  );
});

const BarInventoryView = ({ activeBar }) => {
  const { fetchDepartmentStock } = useInventory(); // We need to import useInventory
  const { theme } = useTheme();
  const [stockItems, setStockItems] = useState([]);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    const loadStock = async () => {
      const data = await fetchDepartmentStock(activeBar);
      setStockItems(data);
      setLoading(false);
    };
    loadStock();
  // eslint-disable-next-line react-hooks/exhaustive-deps -- intentional: runs on the listed triggers only
  }, [activeBar]);

  if (loading) return <div className="p-8 text-center">Loading inventory...</div>;

  return (
    <div className={`rounded-xl shadow-sm overflow-hidden ${theme === 'dark' ? 'bg-gray-800' : 'bg-white'}`}>
      <div className="p-6 border-b border-gray-200 dark:border-gray-700">
        <h3 className="text-lg font-bold">Bar inventory</h3>
      </div>
      {stockItems.length > 0 ? (
        <div className="overflow-x-auto">
          <table className={`w-full ${theme === 'dark' ? 'text-gray-200' : 'text-gray-800'}`}>
            <thead className={theme === 'dark' ? 'bg-gray-700' : 'bg-gray-50'}>
              <tr>
                <th className="px-6 py-3 text-left text-xs font-medium uppercase tracking-wider">Item Name</th>
                <th className="px-6 py-3 text-left text-xs font-medium uppercase tracking-wider">SKU</th>
                <th className="px-6 py-3 text-left text-xs font-medium uppercase tracking-wider">Current Stock</th>
                <th className="px-6 py-3 text-left text-xs font-medium uppercase tracking-wider">Last Updated</th>
              </tr>
            </thead>
            <tbody className={`divide-y ${theme === 'dark' ? 'divide-gray-700' : 'divide-gray-200'}`}>
              {stockItems.map(stock => (
                <tr key={stock.id}>
                  <td className="px-6 py-4 whitespace-nowrap font-medium">{stock.item?.name}</td>
                  <td className="px-6 py-4 whitespace-nowrap text-sm text-gray-500">{stock.item?.sku}</td>
                  <td className="px-6 py-4 whitespace-nowrap font-bold">{stock.current_stock}</td>
                  <td className="px-6 py-4 whitespace-nowrap text-sm text-gray-500">
                    {new Date(stock.last_updated).toLocaleDateString()}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : (
        <div className="p-8 text-center text-gray-500">
          No inventory items found for this location.
        </div>
      )}
    </div>
  );
};

export default RestaurantPage;
