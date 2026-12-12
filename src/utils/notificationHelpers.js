import supabase from '../supabaseClient';

async function sendNotification(rpc, args) {
  const { error } = await supabase.rpc(rpc, args);
  if (error) throw error;
}

/**
 * Notification Helpers for Yeguaa Hotel Management System
 * Common notification scenarios for hotel operations
 */

// ============================================
// RESERVATION NOTIFICATIONS
// ============================================

/**
 * Notify staff about new reservation
 */
export const notifyNewReservation = async (reservationData) => {
  try {
    // Notify reception staff
    await sendNotification('send_notification_to_department', {
      department_name: 'Reception',
      notification_title: 'New Reservation',
      notification_body: `New reservation for Room ${reservationData.roomNumber} - ${reservationData.guestName}`,
      notification_type: 'info',
      notification_url: '/reservations',
      notification_data: { reservationId: reservationData.id }
    });

    // Notify managers
    await sendNotification('send_notification_to_role', {
      user_role: 'manager',
      notification_title: 'New Reservation',
      notification_body: `${reservationData.guestName} - Room ${reservationData.roomNumber}`,
      notification_type: 'info',
      notification_url: '/reservations'
    });

    return true;
  } catch (error) {
    console.error('Error sending reservation notification:', error);
    return false;
  }
};

/**
 * Notify about check-in
 */
export const notifyCheckIn = async (guestName, roomNumber) => {
  try {
    await sendNotification('send_notification_to_department', {
      department_name: 'Housekeeping',
      notification_title: 'Guest Checked In',
      notification_body: `${guestName} checked into Room ${roomNumber}`,
      notification_type: 'success',
      notification_url: '/dashboard'
    });

    return true;
  } catch (error) {
    console.error('Error sending check-in notification:', error);
    return false;
  }
};

/**
 * Notify about check-out
 */
export const notifyCheckOut = async (guestName, roomNumber) => {
  try {
    await sendNotification('send_notification_to_department', {
      department_name: 'Housekeeping',
      notification_title: 'Guest Checked Out',
      notification_body: `Room ${roomNumber} needs cleaning - ${guestName} checked out`,
      notification_type: 'warning',
      notification_url: '/tasks'
    });

    return true;
  } catch (error) {
    console.error('Error sending check-out notification:', error);
    return false;
  }
};

// ============================================
// HOUSEKEEPING NOTIFICATIONS
// ============================================

/**
 * Notify about new cleaning task
 */
export const notifyNewTask = async (taskData, assigneeId) => {
  try {
    await sendNotification('send_notification_to_users', {
      user_ids: [assigneeId],
      notification_title: 'New Task Assigned',
      notification_body: `${taskData.description} - Room ${taskData.room}`,
      notification_type: taskData.priority === 'High' ? 'warning' : 'info',
      notification_url: '/tasks',
      notification_data: { taskId: taskData.id }
    });
    return true;
  } catch (error) {
    console.error('Error sending task notification:', error);
    return false;
  }
};

/**
 * Notify about task completion
 */
export const notifyTaskCompleted = async (taskData, managerId) => {
  try {
    await sendNotification('send_notification_to_users', {
      user_ids: [managerId],
      notification_title: 'Task Completed',
      notification_body: `${taskData.description} - Room ${taskData.room} completed`,
      notification_type: 'success',
      notification_url: '/tasks',
      notification_data: { taskId: taskData.id }
    });
    return true;
  } catch (error) {
    console.error('Error sending task completion notification:', error);
    return false;
  }
};

// ============================================
// INVENTORY NOTIFICATIONS
// ============================================

/**
 * Notify about low stock
 */
export const notifyLowStock = async (itemName, currentStock, reorderPoint) => {
  try {
    await sendNotification('send_notification_to_role', {
      user_role: 'manager',
      notification_title: 'Low Stock Alert',
      notification_body: `${itemName} is low (${currentStock}/${reorderPoint})`,
      notification_type: 'warning',
      notification_url: '/inventory'
    });

    return true;
  } catch (error) {
    console.error('Error sending low stock notification:', error);
    return false;
  }
};

/**
 * Notify about inventory request
 */
export const notifyInventoryRequest = async (requestData) => {
  try {
    await sendNotification('send_notification_to_role', {
      user_role: 'manager',
      notification_title: 'New Inventory Request',
      notification_body: `${requestData.requesterName} requested ${requestData.itemCount} items`,
      notification_type: 'info',
      notification_url: '/inventory',
      notification_data: { requestId: requestData.id }
    });

    return true;
  } catch (error) {
    console.error('Error sending inventory request notification:', error);
    return false;
  }
};

/**
 * Notify about inventory request approval
 */
export const notifyInventoryRequestApproved = async (requestData, requesterId) => {
  try {
    await sendNotification('send_notification_to_users', {
      user_ids: [requesterId],
      notification_title: 'Request Approved',
      notification_body: `Your inventory request has been approved`,
      notification_type: 'success',
      notification_url: '/tasks',
      notification_data: { requestId: requestData.id }
    });
    return true;
  } catch (error) {
    console.error('Error sending approval notification:', error);
    return false;
  }
};

// ============================================
// RESTAURANT/BAR NOTIFICATIONS
// ============================================

/**
 * Notify about new order
 */
export const notifyNewOrder = async (orderData, barLocation) => {
  try {
    await sendNotification('send_notification_to_department', {
      department_name: 'Food & Beverage',
      notification_title: 'New Order',
      notification_body: `New order at ${barLocation} - ${orderData.itemCount} items`,
      notification_type: 'info',
      notification_url: '/restaurant',
      notification_data: { orderId: orderData.id }
    });

    return true;
  } catch (error) {
    console.error('Error sending order notification:', error);
    return false;
  }
};

/**
 * Notify about order ready
 */
export const notifyOrderReady = async (orderData, guestId) => {
  try {
    await sendNotification('send_notification_to_users', {
      user_ids: [guestId],
      notification_title: 'Order Ready',
      notification_body: `Your order is ready for pickup/delivery`,
      notification_type: 'success',
      notification_url: '/restaurant',
      notification_data: { orderId: orderData.id }
    });
    return true;
  } catch (error) {
    console.error('Error sending order ready notification:', error);
    return false;
  }
};

// ============================================
// MAINTENANCE NOTIFICATIONS
// ============================================

/**
 * Notify about maintenance request
 */
export const notifyMaintenanceRequest = async (requestData) => {
  try {
    await sendNotification('send_notification_to_department', {
      department_name: 'Maintenance',
      notification_title: 'Maintenance Request',
      notification_body: `${requestData.description} - Room ${requestData.roomNumber}`,
      notification_type: 'warning',
      notification_url: '/services',
      notification_data: { requestId: requestData.id }
    });

    return true;
  } catch (error) {
    console.error('Error sending maintenance notification:', error);
    return false;
  }
};

// ============================================
// BILLING NOTIFICATIONS
// ============================================

/**
 * Notify about payment received
 */
export const notifyPaymentReceived = async (paymentData, managerId) => {
  try {
    await sendNotification('send_notification_to_users', {
      user_ids: [managerId],
      notification_title: 'Payment Received',
      notification_body: `GH₵${paymentData.amount} received from ${paymentData.guestName}`,
      notification_type: 'success',
      notification_url: '/billing',
      notification_data: { paymentId: paymentData.id }
    });
    return true;
  } catch (error) {
    console.error('Error sending payment notification:', error);
    return false;
  }
};

/**
 * Notify about overdue payment
 */
export const notifyOverduePayment = async (invoiceData) => {
  try {
    await sendNotification('send_notification_to_role', {
      user_role: 'manager',
      notification_title: 'Overdue Payment',
      notification_body: `Invoice #${invoiceData.invoiceNumber} is overdue - GH₵${invoiceData.amount}`,
      notification_type: 'error',
      notification_url: '/billing',
      notification_data: { invoiceId: invoiceData.id }
    });

    return true;
  } catch (error) {
    console.error('Error sending overdue payment notification:', error);
    return false;
  }
};

// ============================================
// STAFF NOTIFICATIONS
// ============================================

/**
 * Notify about shift start
 */
export const notifyShiftStart = async (staffId, shiftData) => {
  try {
    await sendNotification('send_notification_to_users', {
      user_ids: [staffId],
      notification_title: 'Shift Starting Soon',
      notification_body: `Your shift starts in 30 minutes - ${shiftData.startTime}`,
      notification_type: 'info',
      notification_url: '/time-attendance',
      notification_data: { shiftId: shiftData.id }
    });
    return true;
  } catch (error) {
    console.error('Error sending shift notification:', error);
    return false;
  }
};

/**
 * Notify about shift end
 */
export const notifyShiftEnd = async (staffId) => {
  try {
    await sendNotification('send_notification_to_users', {
      user_ids: [staffId],
      notification_title: 'Shift Ending Soon',
      notification_body: `Your shift ends in 15 minutes. Please complete handover.`,
      notification_type: 'warning',
      notification_url: '/time-attendance'
    });
    return true;
  } catch (error) {
    console.error('Error sending shift end notification:', error);
    return false;
  }
};

// ============================================
// SYSTEM NOTIFICATIONS
// ============================================

/**
 * Notify about system update
 */
export const notifySystemUpdate = async () => {
  try {
    await sendNotification('send_notification_to_role', {
      user_role: 'all_staff',
      notification_title: 'System Update Available',
      notification_body: 'A new version is available. Please refresh to update.',
      notification_type: 'info',
      notification_url: '/'
    });

    return true;
  } catch (error) {
    console.error('Error sending system update notification:', error);
    return false;
  }
};

/**
 * Notify about scheduled maintenance
 */
export const notifyScheduledMaintenance = async (maintenanceData) => {
  try {
    await sendNotification('send_notification_to_role', {
      user_role: 'all_staff',
      notification_title: 'Scheduled Maintenance',
      notification_body: `System maintenance scheduled for ${maintenanceData.date} at ${maintenanceData.time}`,
      notification_type: 'warning',
      notification_url: '/'
    });

    return true;
  } catch (error) {
    console.error('Error sending maintenance notification:', error);
    return false;
  }
};

const notificationHelpers = {
  // Reservations
  notifyNewReservation,
  notifyCheckIn,
  notifyCheckOut,
  
  // Housekeeping
  notifyNewTask,
  notifyTaskCompleted,
  
  // Inventory
  notifyLowStock,
  notifyInventoryRequest,
  notifyInventoryRequestApproved,
  
  // Restaurant/Bar
  notifyNewOrder,
  notifyOrderReady,
  
  // Maintenance
  notifyMaintenanceRequest,
  
  // Billing
  notifyPaymentReceived,
  notifyOverduePayment,
  
  // Staff
  notifyShiftStart,
  notifyShiftEnd,
  
  // System
  notifySystemUpdate,
  notifyScheduledMaintenance
};

export default notificationHelpers;
