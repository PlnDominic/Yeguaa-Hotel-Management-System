import { MEAL_PERIODS, mealOf, mealLabel } from '../../utils/mealPeriod';
import React, { useState, useEffect } from 'react';
import { escapePrintText } from '../../utils/printText';
import { motion } from 'framer-motion';
import { useTheme } from '../../context/ThemeContext';
import { useUser } from '../../context/UserContext';
import supabase from '../../supabaseClient';
import { FaFileExcel, FaClipboardList, FaSearch, FaFilter, FaEye, FaPrint, FaUtensils, FaSync, FaPlus, FaChartLine, FaMoneyBillWave, FaShoppingCart, FaStar, FaTrash, FaEdit } from 'react-icons/fa';
import toast from 'react-hot-toast';
import OrderModal from './OrderModal';
import OrderDetailsModal from './OrderDetailsModal';

import Select from '../ui/Select';
import { DateField } from '../ui/DateField';
import { HOTEL_BAR_RESTAURANT_PHONE } from '../../lib/hotelBrand';
import useTaxSettings from '../../hooks/useTaxSettings';
const OrderManagement = ({ activeBar }) => {
  const { split: taxSplit } = useTaxSettings();
  const { theme } = useTheme();
  const { currentUser } = useUser();
  const [orders, setOrders] = useState([]);
  
  // Check if user is Food & Beverage staff
  const isFoodBeverageStaff = currentUser?.department === 'Food & Beverage' || 
                               currentUser?.department === 'Food Beverage';
  const isManagerRole = ['admin', 'administrator', 'manager'].includes(currentUser?.role);
  const [payDay, setPayDay] = useState('');
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState(null);
  const [searchTerm, setSearchTerm] = useState('');
  const [statusFilter, setStatusFilter] = useState('');
  const [orderTypeFilter, setOrderTypeFilter] = useState('');
  const [mealFilter, setMealFilter] = useState('');
  // An order can be changed or deleted only by the waiter who took it, a manager or the F&B manager.
  const canChangeOrder = (order) => !order?.server_id || order.server_id === currentUser?.id
    || ['admin', 'administrator', 'manager', 'fb_manager'].includes(currentUser?.role);
  const notYoursMessage = (order) => `This order was taken by ${order?.server_name || 'a colleague'}. Only that person or a manager can change it.`;
  const [selectedOrder, setSelectedOrder] = useState(null);
  const [showOrderDetails, setShowOrderDetails] = useState(false);
  const [detailsMode, setDetailsMode] = useState('view');
  const [isOrderModalOpen, setIsOrderModalOpen] = useState(false);
  const [showStatsDashboard, setShowStatsDashboard] = useState(false);
  const [statsData, setStatsData] = useState({
    totalRevenue: 0,
    totalOrders: 0,
    avgOrderValue: 0,
    popularItems: []
  });
  const [dateRange, setDateRange] = useState('all'); // 'today', 'week', 'month', 'all'

  // Fetch orders from the database
  const fetchOrders = async () => {
    try {
      let query = supabase
        .from('restaurant_orders')
        .select(`
          *,
          restaurant_order_items(
            *,
            restaurant_menu_items(name, price)
          )
        `)
        .order('created_at', { ascending: false });

      const { data, error } = await query;

      if (error) throw error;
      setOrders(data || []);

      // Calculate statistics
      calculateStats(data || []);
    } catch (error) {
      console.error('Error fetching orders:', error);
      setError(error.message);
      toast.error('Failed to load orders');
    } finally {
      setLoading(false);
    }
  };

  // Calculate statistics from orders
  const calculateStats = (ordersData) => {
    if (!ordersData || ordersData.length === 0) {
      setStatsData({
        totalRevenue: 0,
        totalOrders: 0,
        avgOrderValue: 0,
        popularItems: []
      });
      return;
    }

    // Filter orders based on date range
    const filteredOrders = filterOrdersByDateRange(ordersData, dateRange);

    // Only consider completed orders for revenue calculation
    const completedOrders = filteredOrders.filter(order =>
      order.status === 'completed' || order.status === 'delivered'
    );

    // Calculate total revenue
    const totalRevenue = completedOrders.reduce((sum, order) => {
      return sum + (parseFloat(order.total_amount) || 0);
    }, 0);

    // Calculate average order value
    const avgOrderValue = completedOrders.length > 0
      ? totalRevenue / completedOrders.length
      : 0;

    // Find popular items
    const itemCounts = {};
    completedOrders.forEach(order => {
      if (order.restaurant_order_items && order.restaurant_order_items.length > 0) {
        order.restaurant_order_items.forEach(item => {
          const itemName = item.restaurant_menu_items ? item.restaurant_menu_items.name : item.name;
          if (itemName) {
            itemCounts[itemName] = (itemCounts[itemName] || 0) + item.quantity;
          }
        });
      }
    });

    // Convert to array and sort by count
    const popularItems = Object.entries(itemCounts)
      .map(([name, count]) => ({ name, count }))
      .sort((a, b) => b.count - a.count)
      .slice(0, 5); // Top 5 items

    setStatsData({
      totalRevenue,
      totalOrders: completedOrders.length,
      avgOrderValue,
      popularItems
    });
  };

  // Filter orders based on date range
  const filterOrdersByDateRange = (ordersData, range) => {
    const now = new Date();
    const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const startOfWeek = new Date(today);
    startOfWeek.setDate(today.getDate() - today.getDay()); // Start of week (Sunday)
    const startOfMonth = new Date(now.getFullYear(), now.getMonth(), 1);

    switch (range) {
      case 'today':
        return ordersData.filter(order => {
          const orderDate = new Date(order.created_at);
          return orderDate >= today;
        });
      case 'week':
        return ordersData.filter(order => {
          const orderDate = new Date(order.created_at);
          return orderDate >= startOfWeek;
        });
      case 'month':
        return ordersData.filter(order => {
          const orderDate = new Date(order.created_at);
          return orderDate >= startOfMonth;
        });
      case 'all':
      default:
        return ordersData;
    }
  };

  // Handle date range change
  const handleDateRangeChange = (range) => {
    setDateRange(range);
    calculateStats(orders);
  };

  // Update order status
  const updateOrderStatus = async (orderId, newStatus) => {
    const target = orders.find((o) => o.id === orderId);
    if (target && !canChangeOrder(target)) { toast.error(notYoursMessage(target)); return; }
    try {
      const updates = {
        status: newStatus,
        updated_at: new Date(),
        completed_at: newStatus === 'completed' ? new Date() : null
      };

      const { data, error } = await supabase
        .from('restaurant_orders')
        .update(updates)
        .eq('id', orderId)
        .select();

      if (error) throw error;

      // Update local state
      setOrders(prev =>
        prev.map(order => order.id === orderId ? { ...order, ...updates } : order)
      );

      // Recalculate statistics
      calculateStats(orders.map(order =>
        order.id === orderId ? { ...order, ...updates } : order
      ));

      toast.success(`Order status updated to ${newStatus}`);
      return data[0];
    } catch (error) {
      console.error('Error updating order status:', error);
      toast.error(`Failed to update order status: ${error.message}`);
      throw error;
    }
  };

  const isPaid = (o) => String(o?.payment_status || '').toLowerCase() === 'paid';

  // Manager only: an order that was settled at the till but never marked paid. Marking it paid records the payment (today's cash-up) and the ledger entry.
  const markOrderPaid = async (order) => {
    if (!isManagerRole) { toast.error('Only a manager or admin can mark an order as paid'); return; }
    let method = String(order.payment_method || '').toLowerCase();
    if (!method) {
      const answer = window.prompt(`How was ${order.order_number || 'this order'} paid? Type cash, mobile_money or card:`, 'cash');
      if (!answer) return;
      method = answer.trim().toLowerCase();
      if (!['cash', 'mobile_money', 'card'].includes(method)) { toast.error('Type cash, mobile_money or card'); return; }
    }
    const amount = Number(order.total_amount || 0).toFixed(2);
    if (!window.confirm(`Mark this order as PAID by ${method.replace('_', ' ')}, GH₵${amount}?\n\nThis records the payment in today's takings and in the ledger. Only do it if the money was really received.`)) return;
    try {
      const { error } = await supabase.from('restaurant_orders').update({ payment_status: 'paid', payment_method: method }).eq('id', order.id);
      if (error) throw error;
      setOrders((prev) => prev.map((o) => (o.id === order.id ? { ...o, payment_status: 'paid', payment_method: method } : o)));
      toast.success('Marked as paid');
    } catch (e) {
      console.error('Mark paid failed:', e);
      toast.error(`Could not mark as paid: ${e.message}`);
    }
  };

  // Manager only: mark every unpaid order currently listed (after search and filters) as paid, with one confirmation.
  const markAllPaid = async () => {
    if (!isManagerRole) { toast.error('Only a manager or admin can mark orders as paid'); return; }
    if (!payDay) { toast.error('Pick the day first'); return; }
    if (payableOrders.length === 0) { toast(`No unpaid orders on ${payDay} in this list`); return; }
    const total = payableOrders.reduce((t, o) => t + Number(o.total_amount || 0), 0);
    let fallback = 'cash';
    if (payableOrders.some((o) => !o.payment_method)) {
      const answer = window.prompt('Some of these orders have no payment method recorded. How were they paid? Type cash, mobile_money or card:', 'cash');
      if (!answer) return;
      fallback = answer.trim().toLowerCase();
      if (!['cash', 'mobile_money', 'card'].includes(fallback)) { toast.error('Type cash, mobile_money or card'); return; }
    }
    if (!window.confirm(`Mark ${payableOrders.length} order(s) from ${payDay} as PAID, GH₵${total.toFixed(2)} in all?\n\nThis records the payments in today's takings and in the ledger. Only do it if the money was really received. Only orders from that day that match your search and filters are included.`)) return;
    let done = 0; const failed = [];
    for (const o of payableOrders) {
      const method = o.payment_method || fallback;
      const { error } = await supabase.from('restaurant_orders').update({ payment_status: 'paid', payment_method: method }).eq('id', o.id);
      if (error) failed.push(error.message); else done += 1;
    }
    if (done) {
      fetchOrders();
      toast.success(`${done} order(s) marked as paid`);
    }
    if (failed.length) toast.error(`${failed.length} could not be marked: ${failed[0]}`);
  };

  // Edit an order: status, notes and (while unpaid) item quantities / removed lines. The total is recalculated.
  const saveOrderEdits = async (orderId, edits) => {
    const target = orders.find((o) => o.id === orderId);
    if (target && !canChangeOrder(target)) { toast.error(notYoursMessage(target)); throw new Error('not allowed'); }
    try {
      const items = target?.restaurant_order_items || [];
      const itemEdits = isPaid(target) ? [] : (edits.items || []);
      const removed = new Set(isPaid(target) ? [] : (edits.removed || []));
      const kept = items.filter((it) => !removed.has(it.id)).map((it) => {
        const e = itemEdits.find((x) => x.id === it.id);
        return { ...it, quantity: e ? e.quantity : it.quantity, unit_price: e && isManagerRole && Number.isFinite(e.unit_price) ? e.unit_price : it.unit_price };
      });
      if (items.length > 0 && kept.length === 0) throw new Error('An order needs at least one item. To remove the whole order, delete it.');
      for (const it of kept) {
        const orig = items.find((x) => x.id === it.id);
        if (!Number.isInteger(it.quantity) || it.quantity < 1) throw new Error('Quantities must be whole numbers of 1 or more.');
        if (!(Number(it.unit_price) >= 0)) throw new Error('Prices must be 0 or more.');
        if (orig && (orig.quantity !== it.quantity || Number(orig.unit_price) !== Number(it.unit_price))) {
          const { error } = await supabase.from('restaurant_order_items').update({ quantity: it.quantity, unit_price: Number(it.unit_price), total_price: Math.round(Number(it.unit_price) * it.quantity * 100) / 100 }).eq('id', it.id);
          if (error) throw error;
        }
      }
      for (const id of removed) {
        const { error } = await supabase.from('restaurant_order_items').delete().eq('id', id);
        if (error) throw error;
      }
      const total = Math.round(kept.reduce((sum, it) => sum + Number(it.unit_price) * it.quantity, 0) * 100) / 100;
      const updates = { notes: edits.notes ?? target?.notes ?? null, status: edits.status, updated_at: new Date(), completed_at: edits.status === 'completed' ? new Date() : null };
      if (!isPaid(target) && items.length > 0) {
        // an order with a discount keeps it: send the new gross amount and the database works out what the guest pays
        const adjusted = target?.is_complimentary || Number(target?.discount_amount) > 0;
        updates.gross_amount = total;
        updates.total_amount = target?.is_complimentary ? 0 : adjusted ? Math.max(0, Math.round((total - Number(target.discount_amount)) * 100) / 100) : total;
        updates.price = updates.total_amount;
      }
      const { error } = await supabase.from('restaurant_orders').update(updates).eq('id', orderId);
      if (error) throw error;
      toast.success('Order updated');
      await fetchOrders();
    } catch (error) {
      console.error('Error saving order:', error);
      toast.error(`Failed to update order: ${error.message}`);
      throw error;
    }
  };

  // Delete order
  const deleteOrder = async (orderId) => {
    const target = orders.find((o) => o.id === orderId);
    if (target && !canChangeOrder(target)) { toast.error(notYoursMessage(target)); return; }
    // Security check: Prevent Food & Beverage staff from deleting orders
    if (isFoodBeverageStaff && !isManagerRole) {
      toast.error('You do not have permission to delete orders');
      return;
    }
    if (target && isPaid(target)) {
      toast.error('A paid order cannot be deleted because its payment is already recorded. Edit it and set the status to Cancelled instead.');
      return;
    }

    if (window.confirm('Are you sure you want to delete this order? This action cannot be undone.')) {
      try {
        // First delete order items
        const { error: itemsError } = await supabase
          .from('restaurant_order_items')
          .delete()
          .match({ order_id: orderId });

        if (itemsError) throw itemsError;

        // Then delete the order
        const { error } = await supabase
          .from('restaurant_orders')
          .delete()
          .match({ id: orderId });

        if (error) throw error;

        // Update local state
        setOrders(prev => prev.filter(order => order.id !== orderId));

        // Recalculate statistics
        calculateStats(orders.filter(order => order.id !== orderId));

        toast.success('Order deleted successfully');
      } catch (error) {
        console.error('Error deleting order:', error);
        toast.error(`Failed to delete order: ${error.message}`);
      }
    }
  };

  // Handle print order
  const printOrder = (order) => {
    // Create a new window with order details for printing
    const printWindow = window.open('', '_blank');

    if (!printWindow) {
      toast.error('Please allow pop-ups to print orders');
      return;
    }

    printWindow.opener = null;

    // Format order items
    const itemsHtml = order.restaurant_order_items.map(item => {
      const itemName = item.restaurant_menu_items ? item.restaurant_menu_items.name : item.name;
      const itemPrice = item.restaurant_menu_items ? item.restaurant_menu_items.price : item.price;
      return `
        <tr>
          <td>${escapePrintText(itemName)}</td>
          <td>${escapePrintText(item.quantity)}</td>
          <td>GH₵${(itemPrice * item.quantity).toFixed(2)}</td>
        </tr>
      `;
    }).join('');

    // Tax breakdown (prices include the taxes and levies)
    const orderDept = /restaurant/i.test(order.bar_location || '') ? 'restaurant' : 'bar';
    const tax = taxSplit(order.total_amount, orderDept);
    const taxHtml = tax.components.length ? `
      <div class="tax">
        <div class="row"><span>Net amount</span><span>GH₵${tax.net.toFixed(2)}</span></div>
        ${tax.components.map((c) => `<div class="row"><span>${escapePrintText(c.name)} (${escapePrintText(c.rate)}%)</span><span>GH₵${c.amount.toFixed(2)}</span></div>`).join('')}
        <div class="row"><span>Total tax</span><span>GH₵${tax.tax.toFixed(2)}</span></div>
        <div class="note">Prices include ${escapePrintText(tax.ratePercent)}% taxes and levies.</div>
      </div>` : '';

    // Print document content (80 mm receipt roll, no wasted paper)
    printWindow.document.write(`
      <!DOCTYPE html>
      <html>
        <head>
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
          <title>Order #${escapePrintText(order.id.slice(0, 8))}</title>
          <style>
            @page { size: 80mm auto; margin: 0; }
            html, body { margin: 0; padding: 0; }
            body { width: 76mm; padding: 2mm; font-family: Arial, sans-serif; line-height: 1.25; color: #000; font-weight: 700; font-size: 15px; }
            .hotel-name { text-align: center; font-size: 22px; font-weight: 900; text-transform: uppercase; }
            .tel { text-align: center; font-size: 16px; font-weight: 900; margin-bottom: 4px; }
            .title { text-align: center; font-weight: 800; border-top: 2px dashed #000; border-bottom: 2px dashed #000; padding: 2px 0; margin-bottom: 4px; }
            .row { display: flex; justify-content: space-between; gap: 6px; }
            table { width: 100%; border-collapse: collapse; margin: 4px 0; }
            th, td { border-bottom: 1px solid #000; padding: 2px 0; text-align: left; font-weight: 700; }
            th { border-top: 1px solid #000; font-weight: 900; }
            td:nth-child(2), th:nth-child(2) { text-align: center; }
            td:last-child, th:last-child { text-align: right; }
            .tax { margin: 4px 0; }
            .note { font-size: 13px; }
            .total { font-weight: 900; font-size: 20px; border-top: 2px solid #000; padding-top: 2px; display: flex; justify-content: space-between; }
            .footer { margin-top: 6px; text-align: center; font-size: 13px; font-weight: 800; }
          </style>
        </head>
        <body>
          <div class="hotel-name">Yeguaa Hotel</div>
          <div class="tel">Tel: ${escapePrintText(HOTEL_BAR_RESTAURANT_PHONE)}</div>
          <div class="title">Order Receipt</div>
          <div class="row"><span>Order:</span><span>#${escapePrintText(order.id.slice(0, 8).toUpperCase())}</span></div>
          <div class="row"><span>Date:</span><span>${escapePrintText(formatDate(order.created_at))}</span></div>
          <div class="row"><span>Type:</span><span style="text-transform:uppercase;font-weight:700">${escapePrintText(order.order_type.replace('-', ' '))}</span></div>
          <div class="row"><span>Location:</span><span>${escapePrintText(order.table_number ? `Table ${order.table_number}` : order.room_number ? `Room ${order.room_number}` : 'N/A')}</span></div>
          <div class="row"><span>Bar:</span><span>${escapePrintText(order.bar_location || 'N/A')}</span></div>
          <div class="row"><span>Waiter:</span><span>${escapePrintText(order.server_name || 'N/A')}</span></div>
          <table>
            <thead>
              <tr><th>Item</th><th>Qty</th><th>Amount</th></tr>
            </thead>
            <tbody>
              ${itemsHtml}
            </tbody>
          </table>
          ${taxHtml}
          <div class="total"><span>TOTAL</span><span>GH₵${order.total_amount.toFixed(2)}</span></div>
          <div class="footer">Thank you for your order!</div>
        </body>
      </html>
    `);

    // Wait for content to load then print
    printWindow.addEventListener('load', () => printWindow.print(), { once: true });
    printWindow.document.close();

    toast.success('Print preview generated');
  };

  // Initialize data
  useEffect(() => {
    fetchOrders();

    // Set up real-time subscription for orders
    const orderSubscription = supabase
      .channel('restaurant_orders_changes')
      .on(
        'postgres_changes',
        {
          event: '*', // Listen to all events (INSERT, UPDATE, DELETE)
          schema: 'public',
          table: 'restaurant_orders'
        },
        (payload) => {
          console.log('Received order change:', payload);
          // Refresh orders when any order changes
          fetchOrders();
        }
      )
      .subscribe();

    // Cleanup subscription on unmount
    return () => {
      orderSubscription.unsubscribe();
    };
  // eslint-disable-next-line react-hooks/exhaustive-deps -- intentional: runs on the listed triggers only
  }, [activeBar]); // Add activeBar as dependency

  // Update stats when date range changes
  useEffect(() => {
    if (orders.length > 0) {
      calculateStats(orders);
    }
  // eslint-disable-next-line react-hooks/exhaustive-deps -- intentional: runs on the listed triggers only
  }, [dateRange]);

  const orderDay = (o) => o.business_date || (o.created_at ? new Date(o.created_at).toLocaleDateString('en-CA', { timeZone: 'Africa/Accra' }) : '');

  // Filter orders based on search and filters (and the day chosen next to Mark all paid)
  const filteredOrders = orders.filter(order => {
    const matchesSearch = searchTerm === '' ||
      (order.id && order.id.toLowerCase().includes(searchTerm.toLowerCase())) ||
      (order.room_number && order.room_number.toString().includes(searchTerm)) ||
      (order.server_name && order.server_name.toLowerCase().includes(searchTerm.toLowerCase()));

    const matchesStatus = statusFilter === '' || order.status === statusFilter;
    const matchesOrderType = orderTypeFilter === '' || order.order_type === orderTypeFilter;
    const matchesMeal = mealFilter === '' || mealOf(order.created_at) === mealFilter;

    const matchesDay = !payDay || orderDay(order) === payDay;

    return matchesSearch && matchesStatus && matchesOrderType && matchesMeal && matchesDay;
  });

  // Excel file of the orders currently listed (after search, filters and meal), one row per order.
  const exportOrders = async () => {
    if (filteredOrders.length === 0) { toast.error('There are no orders to export'); return; }
    try {
      const { downloadXlsx } = await import('../../utils/exportXlsx');
      const place = (o) => (o.table_number ? `Table ${o.table_number}` : o.room_number ? `Room ${o.room_number}` : '');
      const rows = [
        ['Order ID', 'Date', 'Time', 'Meal', 'Type', 'Location', 'Waiter', 'Items', 'Total', 'Status', 'Payment', 'Payment method'],
        ...filteredOrders.map((o) => {
          const d = o.created_at ? new Date(o.created_at) : null;
          return [
            o.id, orderDay(o), d ? d.toLocaleTimeString('en-GB', { timeZone: 'Africa/Accra', hour: '2-digit', minute: '2-digit' }) : '',
            mealLabel(mealOf(o.created_at)), String(o.order_type || '').replace('-', ' '), place(o), o.server_name || '',
            getTotalItems(o.restaurant_order_items), Number(o.total_amount) || 0, o.status || '', o.payment_status || '', String(o.payment_method || '').replace('_', ' '),
          ];
        }),
        ['Total', '', '', '', '', '', '', filteredOrders.reduce((a, o) => a + getTotalItems(o.restaurant_order_items), 0),
          filteredOrders.reduce((a, o) => a + (o.status === 'cancelled' ? 0 : Number(o.total_amount) || 0), 0), '', '', ''],
      ];
      const tag = [mealFilter && mealLabel(mealFilter), statusFilter, orderTypeFilter, payDay].filter(Boolean).join(' ');
      await downloadXlsx(`Orders${tag ? ` ${tag}` : ''}.xlsx`, [{ name: 'Orders', widths: [38, 12, 8, 11, 13, 12, 18, 7, 12, 11, 10, 15], rows }]);
    } catch (e) {
      toast.error('Could not create the Excel file');
    }
  };

  // Bulk marking is limited to one chosen day, so old and new orders are never paid together by accident.
  const payableOrders = !payDay ? [] : filteredOrders.filter((o) => !isPaid(o) && o.status !== 'cancelled' && o.payment_method !== 'room_charge' && Number(o.total_amount || 0) > 0);

  // Format date
  const formatDate = (dateString) => {
    const date = new Date(dateString);
    return new Intl.DateTimeFormat('en-US', {
      year: 'numeric',
      month: 'short',
      day: 'numeric',
      hour: '2-digit',
      minute: '2-digit'
    }).format(date);
  };

  // Calculate total items in an order
  const getTotalItems = (orderItems) => {
    return orderItems.reduce((total, item) => total + item.quantity, 0);
  };

  // View order details
  const viewOrderDetails = (order, mode = 'view') => {
    setSelectedOrder(order);
    setDetailsMode(mode);
    setShowOrderDetails(true);
  };

  // Close order details modal
  const closeOrderDetails = () => {
    setShowOrderDetails(false);
  };

  // Open order modal to add new order
  const openOrderModal = () => {
    setIsOrderModalOpen(true);
  };

  // Close order modal
  const closeOrderModal = () => {
    setIsOrderModalOpen(false);
    fetchOrders(); // Refresh orders after modal closes
  };

  // Get status color
  const getStatusColor = (status) => {
    switch (status) {
      case 'pending':
        return theme === 'dark' ? 'bg-yellow-800/30 text-yellow-400' : 'bg-yellow-100 text-yellow-800';
      case 'preparing':
        return theme === 'dark' ? 'bg-blue-800/30 text-blue-400' : 'bg-blue-100 text-blue-800';
      case 'ready':
        return theme === 'dark' ? 'bg-green-800/30 text-green-400' : 'bg-green-100 text-green-800';
      case 'delivered':
        return theme === 'dark' ? 'bg-purple-800/30 text-purple-400' : 'bg-purple-100 text-purple-800';
      case 'completed':
        return theme === 'dark' ? 'bg-green-800/30 text-green-400' : 'bg-green-100 text-green-800';
      case 'cancelled':
        return theme === 'dark' ? 'bg-red-800/30 text-red-400' : 'bg-red-100 text-red-800';
      default:
        return theme === 'dark' ? 'bg-gray-800/30 text-gray-400' : 'bg-gray-100 text-gray-800';
    }
  };

  return (
    <div className="order-management">
      {/* Action buttons row */}
      <div className="mb-6 flex flex-wrap justify-between items-center gap-4">
        <div className="flex gap-2">
          <button
            onClick={openOrderModal}
            className={`flex items-center justify-center px-4 py-2 rounded-lg shadow-sm transition-colors ${theme === 'dark'
                ? 'bg-blue-600 hover:bg-blue-700 text-white'
                : 'bg-blue-500 hover:bg-blue-600 text-white'
              }`}
          >
            <FaPlus className="mr-2" />
            Add Order
          </button>

          <button
            onClick={() => setShowStatsDashboard(!showStatsDashboard)}
            className={`flex items-center justify-center px-4 py-2 rounded-lg shadow-sm transition-colors ${theme === 'dark'
                ? 'bg-gray-700 hover:bg-gray-600 text-white'
                : 'bg-gray-200 hover:bg-gray-300 text-gray-800'
              }`}
          >
            <FaChartLine className="mr-2" />
            {showStatsDashboard ? 'Hide Stats' : 'Show Stats'}
          </button>
        </div>
      </div>

      {/* Search and filter controls */}
      <div className="flex flex-wrap gap-4 mb-6">
        <div className={`flex-1 min-w-full sm:min-w-[300px] relative ${theme === 'dark' ? 'text-white' : 'text-gray-800'}`}>
          <FaSearch
            className="absolute left-3 top-1/2 transform -translate-y-1/2 text-gray-400"
          />
          <input
            type="text"
            placeholder="Search orders..."
            value={searchTerm}
            onChange={(e) => setSearchTerm(e.target.value)}
            className={`w-full pl-10 pr-4 py-2 rounded-lg ${theme === 'dark'
                ? 'bg-gray-800 border-gray-700 text-white placeholder-gray-500'
                : 'bg-white border-gray-300 text-gray-800 placeholder-gray-400'
              } border focus:outline-none focus:ring-2 focus:ring-blue-500 transition-colors`}
          />
        </div>

        <div className="flex-1 min-w-full sm:min-w-[200px]">
          <Select
            value={statusFilter}
            onChange={(e) => setStatusFilter(e.target.value)}
            className={`w-full px-4 py-2 rounded-lg appearance-none ${theme === 'dark'
                ? 'bg-gray-800 border-gray-700 text-white'
                : 'bg-white border-gray-300 text-gray-800'
              } border focus:outline-none focus:ring-2 focus:ring-blue-500 transition-colors`}
          >
            <option value="">All Statuses</option>
            <option value="pending">Pending</option>
            <option value="preparing">Preparing</option>
            <option value="ready">Ready</option>
            <option value="delivered">Delivered</option>
            <option value="completed">Completed</option>
            <option value="cancelled">Cancelled</option>
          </Select>
        </div>

        <div className="flex-1 min-w-full sm:min-w-[200px]">
          <Select
            value={orderTypeFilter}
            onChange={(e) => setOrderTypeFilter(e.target.value)}
            className={`w-full px-4 py-2 rounded-lg appearance-none ${theme === 'dark'
                ? 'bg-gray-800 border-gray-700 text-white'
                : 'bg-white border-gray-300 text-gray-800'
              } border focus:outline-none focus:ring-2 focus:ring-blue-500 transition-colors`}
          >
            <option value="">All Order Types</option>
            <option value="dine-in">Dine-in</option>
            <option value="room-service">Room Service</option>
            <option value="takeaway">Take Away</option>
                        <option value="delivery">Delivery</option>
          </Select>
        </div>

        <div className="flex-1 min-w-full sm:min-w-[200px]">
          <Select
            value={mealFilter}
            onChange={(e) => setMealFilter(e.target.value)}
            aria-label="Meal"
            className={`w-full px-4 py-2 rounded-lg appearance-none ${theme === 'dark'
                ? 'bg-gray-800 border-gray-700 text-white'
                : 'bg-white border-gray-300 text-gray-800'
              } border focus:outline-none focus:ring-2 focus:ring-blue-500 transition-colors`}
          >
            <option value="">All Meals</option>
            {MEAL_PERIODS.map((p) => <option key={p.key} value={p.key}>{p.label} ({p.hours})</option>)}
          </Select>
        </div>

        <button
          onClick={fetchOrders}
          className={`px-4 py-2 rounded-lg flex items-center ${theme === 'dark'
              ? 'bg-gray-700 hover:bg-gray-600 text-white'
              : 'bg-gray-200 hover:bg-gray-300 text-gray-800'
            }`}
        >
          <FaSync className="mr-2" />
          Refresh
        </button>
        <button
          onClick={exportOrders}
          className={`px-4 py-2 rounded-lg flex items-center ${theme === 'dark'
              ? 'bg-gray-700 hover:bg-gray-600 text-white'
              : 'bg-gray-200 hover:bg-gray-300 text-gray-800'
            }`}
          title="Download the orders listed below as an Excel file"
        >
          <FaFileExcel className="mr-2" />
          Export
        </button>
        {isManagerRole && (
          <div className="flex items-center gap-2">
            <DateField
              value={payDay}
              max={new Date().toLocaleDateString('en-CA', { timeZone: 'Africa/Accra' })}
              onChange={(e) => setPayDay(e.target.value)}
              placeholder="Day to mark paid"
              className={`px-3 py-2 rounded-lg w-44 ${theme === 'dark' ? 'bg-gray-700 text-white' : 'bg-gray-200 text-gray-800'}`}
            />
            {payDay && <button onClick={() => setPayDay('')} className="px-3 py-2 rounded-lg text-sm bg-gray-500/30" title="Show all days again">Clear</button>}
            <button
              onClick={markAllPaid}
              disabled={!payDay || payableOrders.length === 0}
              className={`px-4 py-2 rounded-lg flex items-center text-white ${(!payDay || payableOrders.length === 0) ? 'bg-gray-500 cursor-not-allowed' : 'bg-emerald-600 hover:bg-emerald-700'}`}
              title="Mark every unpaid order from the chosen day (and matching your search) as paid"
            >
              <FaMoneyBillWave className="mr-2" />
              Mark all paid{payDay ? ` (${payableOrders.length})` : ''}
            </button>
          </div>
        )}
      </div>

      {/* Orders list */}
      {loading ? (
        <div className="flex justify-center items-center p-12">
          <div className="animate-spin rounded-full h-12 w-12 border-b-2 border-blue-500"></div>
        </div>
      ) : error ? (
        <div className={`p-6 text-center ${theme === 'dark' ? 'text-red-400' : 'text-red-600'}`}>
          <p>Error loading orders. Please try again later.</p>
        </div>
      ) : filteredOrders.length > 0 ? (
        <div className="overflow-x-auto">
          <table className={`w-full ${theme === 'dark' ? 'text-gray-200' : 'text-gray-800'}`}>
            <thead className={theme === 'dark' ? 'bg-gray-700' : 'bg-gray-50'}>
              <tr>
                <th className="px-3 py-3 text-left text-xs font-medium uppercase tracking-wider">
                  Order ID
                </th>
                <th className="px-3 py-3 text-left text-xs font-medium uppercase tracking-wider">
                  Type
                </th>
                <th className="px-3 py-3 text-left text-xs font-medium uppercase tracking-wider">
                  Location
                </th>
                <th className="px-3 py-3 text-left text-xs font-medium uppercase tracking-wider">
                  Waiter
                </th>
                <th className="px-3 py-3 text-left text-xs font-medium uppercase tracking-wider">
                  Items
                </th>
                <th className="px-3 py-3 text-left text-xs font-medium uppercase tracking-wider">
                  Total
                </th>
                <th className="px-3 py-3 text-left text-xs font-medium uppercase tracking-wider">
                  Status
                </th>
                <th className="px-3 py-3 text-left text-xs font-medium uppercase tracking-wider">
                  Created
                </th>
                <th className="px-3 py-3 text-left text-xs font-medium uppercase tracking-wider">
                  Meal
                </th>
                <th className={`px-3 py-3 text-left text-xs font-medium uppercase tracking-wider sticky right-0 z-10 ${theme === 'dark' ? 'bg-gray-700' : 'bg-gray-50'}`}>
                  Actions
                </th>
              </tr>
            </thead>
            <tbody className={`divide-y ${theme === 'dark' ? 'divide-gray-700' : 'divide-gray-200'}`}>
              {filteredOrders.map(order => (
                <tr
                  key={order.id}
                  className={theme === 'dark' ? 'hover:bg-gray-700' : 'hover:bg-gray-50'}
                >
                  <td className="px-3 py-4 whitespace-nowrap text-sm">
                    {order.id.slice(0, 8)}...
                  </td>
                  <td className="px-3 py-4 whitespace-nowrap text-sm">
                    <span className={`px-2 py-1 text-xs rounded-full ${order.order_type === 'dine-in'
                        ? theme === 'dark' ? 'bg-blue-900/30 text-blue-400' : 'bg-blue-100 text-blue-800'
                        : order.order_type === 'room-service'
                          ? theme === 'dark' ? 'bg-purple-900/30 text-purple-400' : 'bg-purple-100 text-purple-800'
                          : theme === 'dark' ? 'bg-green-900/30 text-green-400' : 'bg-green-100 text-green-800'
                      }`}>
                      {order.order_type.replace('-', ' ')}
                    </span>
                  </td>
                  <td className="px-3 py-4 whitespace-nowrap text-sm">
                    {order.table_number ? `Table ${order.table_number}` : order.room_number ? `Room ${order.room_number}` : 'N/A'}
                  </td>
                  <td className="px-3 py-4 whitespace-nowrap text-sm">
                    {order.server_name || '—'}
                    {order.carried_over && <span className="ml-2 px-1.5 py-0.5 text-[11px] rounded-full bg-amber-100 text-amber-800" title="Still open when the day closed">carried over</span>}
                  </td>
                  <td className="px-3 py-4 whitespace-nowrap text-sm">
                    {getTotalItems(order.restaurant_order_items)}
                  </td>
                  <td className="px-3 py-4 whitespace-nowrap text-sm">
                    GH₵{order.total_amount.toFixed(2)}
                    {order.is_complimentary && <span className="ml-2 px-1.5 py-0.5 text-[11px] rounded-full bg-purple-100 text-purple-800" title={`Complimentary: ${order.adjustment_reason || ''}`}>comp</span>}
                    {!order.is_complimentary && Number(order.discount_amount) > 0 && <span className="ml-2 px-1.5 py-0.5 text-[11px] rounded-full bg-amber-100 text-amber-800" title={`Discount GH₵${Number(order.discount_amount).toFixed(2)}: ${order.adjustment_reason || ''}`}>-GH₵{Number(order.discount_amount).toFixed(2)}</span>}
                  </td>
                  <td className="px-3 py-4 whitespace-nowrap text-sm">
                    <span className={`px-2 py-1 text-xs rounded-full ${getStatusColor(order.status)}`}>
                      {order.status.charAt(0).toUpperCase() + order.status.slice(1)}
                    </span>
                  </td>
                  <td className="px-3 py-4 whitespace-nowrap text-sm">
                    {formatDate(order.created_at)}
                    {order.business_date && order.business_date !== new Date(order.created_at).toLocaleDateString('en-CA', { timeZone: 'Africa/Accra' }) && <div className="text-xs opacity-70">Counted on {order.business_date}</div>}
                  </td>
                  <td className="px-3 py-4 whitespace-nowrap text-sm">{mealLabel(mealOf(order.created_at)) || '—'}</td>
                  <td className={`px-3 py-4 whitespace-nowrap text-sm sticky right-0 z-10 ${theme === 'dark' ? 'bg-gray-800' : 'bg-white'}`}>
                    <div className="flex space-x-2 min-w-max [&>button]:shrink-0 [&_svg]:shrink-0">
                      <button
                        onClick={() => viewOrderDetails(order)}
                        className={`p-2 rounded-full ${theme === 'dark' ? 'hover:bg-gray-600' : 'hover:bg-gray-200'
                          }`}
                        title="View Details"
                      >
                        <FaEye />
                      </button>
                      <button
                        onClick={() => viewOrderDetails(order, 'edit')}
                        disabled={!canChangeOrder(order)}
                        className={`p-2 rounded-full ${canChangeOrder(order)
                            ? theme === 'dark' ? 'hover:bg-gray-600 text-green-400' : 'hover:bg-gray-200 text-green-600'
                            : theme === 'dark' ? 'text-gray-600 cursor-not-allowed' : 'text-gray-400 cursor-not-allowed'
                          }`}
                        title={canChangeOrder(order) ? 'Edit order' : notYoursMessage(order)}
                      >
                        <FaEdit />
                      </button>
                      {isManagerRole && !isPaid(order) && order.status !== 'cancelled' && order.payment_method !== 'room_charge' && (
                        <button
                          onClick={() => markOrderPaid(order)}
                          className={`p-2 rounded-full ${theme === 'dark' ? 'hover:bg-gray-600 text-emerald-400' : 'hover:bg-gray-200 text-emerald-600'}`}
                          title="Mark as paid"
                        >
                          <FaMoneyBillWave />
                        </button>
                      )}
                      <button
                        onClick={() => printOrder(order)}
                        className={`p-2 rounded-full ${theme === 'dark' ? 'hover:bg-gray-600 text-blue-400' : 'hover:bg-gray-200 text-blue-600'
                          }`}
                        title="Print Order"
                      >
                        <FaPrint />
                      </button>
                      <button
                        onClick={() => deleteOrder(order.id)}
                        disabled={(isFoodBeverageStaff && !isManagerRole) || !canChangeOrder(order)}
                        className={`p-2 rounded-full ${
                          (isFoodBeverageStaff && !isManagerRole) || !canChangeOrder(order)
                            ? theme === 'dark' ? 'text-gray-600 cursor-not-allowed' : 'text-gray-400 cursor-not-allowed'
                            : theme === 'dark' ? 'hover:bg-gray-600 text-red-400' : 'hover:bg-gray-200 text-red-600'
                        }`}
                        title={!canChangeOrder(order) ? notYoursMessage(order) : (isFoodBeverageStaff && !isManagerRole) ? "Delete not allowed for Food & Beverage staff" : isPaid(order) ? "Paid orders cannot be deleted. Edit and cancel instead." : "Delete Order"}
                      >
                        <FaTrash />
                      </button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : (
        <div className={`p-12 text-center ${theme === 'dark' ? 'text-gray-400' : 'text-gray-500'}`}>
          <FaClipboardList className="mx-auto text-4xl mb-4" />
          <p className="text-xl font-medium mb-2">No orders found</p>
          <p>Try adjusting your search or filter criteria</p>
        </div>
      )}

      {showOrderDetails && (
        <OrderDetailsModal
          order={selectedOrder}
          mode={detailsMode}
          dark={theme === 'dark'}
          canChange={selectedOrder ? canChangeOrder(selectedOrder) : false}
          canEditPrice={isManagerRole}
          onClose={closeOrderDetails}
          onSave={saveOrderEdits}
        />
      )}

      {/* OrderModal for adding new orders */}
      <OrderModal
        isOpen={isOrderModalOpen}
        onClose={closeOrderModal}
        activeBar={activeBar}
      />
    </div>
  );
};

export default OrderManagement;
