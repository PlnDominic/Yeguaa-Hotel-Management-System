import React, { useState, useEffect, useContext, useRef } from 'react';
import RowActions from './RowActions';
import { format } from 'date-fns';
import { useTheme } from '../context/ThemeContext';
import { useGuests } from '../context/GuestContext';
import { useRoomReservation } from '../context/RoomReservationContext';
import { useUser } from '../context/UserContext';
import Sidebar from './Sidebar';
import Navbar from './Navbar';
import supabase from '../supabaseClient';
import ReservationViewModal from './ReservationViewModal';
import ReservationEditModal from './ReservationEditModal';
import { sendSmsNotification } from '../services/smsService';
import { sendReservationConfirmationEmail } from '../services/emailConfirmation';
import { isRoomReady } from '../services/operationsService';
import CheckoutSettlementModal from './CheckoutSettlementModal';
import ReservationDepositModal from './ReservationDepositModal';
import CancelledDepositsModal, { heldDeposits } from './CancelledDepositsModal';
import useStayRates from '../hooks/useStayRates';
import { reservationMoney } from '../utils/reservationMoney';

import usePermission from '../hooks/usePermission';
import { DateField } from './ui/DateField';
import Select from './ui/Select';
const ReservationsList = () => {
  const { can } = usePermission();
  const { theme } = useTheme();
  const isDarkMode = theme === 'dark';
  const {
    reservations,
    loading,
    error,
    cancelReservation,
    deleteCancelledReservation,
    rooms,
    refreshData,
    updateReservation
  } = useRoomReservation();
  const { refreshGuests } = useGuests();
  const { user: currentUser } = useUser();
  const canDeleteCancelled = ['admin', 'administrator', 'manager'].includes(currentUser?.role);
  const [filteredReservations, setFilteredReservations] = useState([]);
  const { allStayTypes } = useStayRates();
  const [moneyRows, setMoneyRows] = useState({ checkins: [], settlements: [], advances: [] });
  const [depositFor, setDepositFor] = useState(null);
  const [moneyTick, setMoneyTick] = useState(0);
  // Cancelled / no-show bookings whose deposits still have to be refunded or kept (from list_cancelled_deposits).
  const [toSettle, setToSettle] = useState([]);
  const [settleDepositsFor, setSettleDepositsFor] = useState(null);
  useEffect(() => {
    let live = true;
    (async () => {
      const [c, s, a, pending] = await Promise.all([
        supabase.from('checkin_records').select('reservation_id, deposit_amount'),
        supabase.from('checkout_settlements').select('reservation_id, total_due, deposit_paid, balance'),
        supabase.from('reservation_deposits').select('reservation_id, amount, applied_checkin_id, outcome'),
        supabase.rpc('list_cancelled_deposits'),
      ]);
      if (!live) return;
      setMoneyRows({ checkins: c.data || [], settlements: s.data || [], advances: a.data || [] });
      setToSettle(Array.isArray(pending.data) ? pending.data : []);
    })();
    return () => { live = false; };
  }, [reservations, moneyTick]);
  // Advance deposits a booking still holds: not applied to a stay, not refunded, not kept as a fee.
  const heldAdvance = (reservationId) => moneyRows.advances
    .filter((a) => String(a.reservation_id) === String(reservationId) && !a.applied_checkin_id && !a.outcome)
    .reduce((t, a) => t + Number(a.amount || 0), 0);
  const isGone = (status) => /cancel|no[\s_-]*show/i.test(status || '');
  // `known` (the row, the server's list, or the new status just set) wins over this screen's copy, which may predate the cancellation.
  const openDepositSettlement = (reservationId, known = {}) => {
    const found = reservations.find((r) => String(r.id) === String(reservationId)) || {};
    const merged = { ...found, ...known, id: reservationId };
    const room = rooms.find((r) => String(r.id) === String(merged.room_id));
    setSettleDepositsFor({ ...merged, room_number: room ? room.room_number : merged.room_number });
  };
  const ghs = (v) => `GH₵${Number(v || 0).toLocaleString('en-GH', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
  const [statusFilter, setStatusFilter] = useState('all');
  const [searchTerm, setSearchTerm] = useState('');
  const [showDebug, setShowDebug] = useState(false); // Hidden by default

  // Modal states for actions
  const [showRoomAvailabilityModal, setShowRoomAvailabilityModal] = useState(false);
  const [showCancellationModal, setShowCancellationModal] = useState(false);
  const [showGroupBookingModal, setShowGroupBookingModal] = useState(false);
  const [showViewModal, setShowViewModal] = useState(false);
  const [showEditModal, setShowEditModal] = useState(false);
  const [selectedCancellation, setSelectedCancellation] = useState(null);
  const [selectedReservation, setSelectedReservation] = useState(null);
  const [checkingInId, setCheckingInId] = useState(null);
  const checkInBusy = useRef(false);
  const [checkOutTarget, setCheckOutTarget] = useState(null);

  // Add animation state for list items
  const [animatedItems, setAnimatedItems] = useState({});

  // Add toast message state
  const [toastMessage, setToastMessage] = useState(null);

  useEffect(() => {
    // Debug logging
    console.log('ReservationsList - Raw reservations:', reservations);
    console.log('ReservationsList - Current status filter:', statusFilter);

    // Apply filters to reservations
    let filtered = reservations.filter(res => !/^checked[\s_-]*(in|out)$/i.test(String(res.status || '').trim()));

    // Apply status filter
    if (statusFilter === 'active') {
      // Only show active reservations (Reserved or Confirmed, not Checked In)
      filtered = filtered.filter(res => {
        const status = (res.status || '').toLowerCase();
        return status === 'reserved' || status === 'confirmed';
      });
    } else if (statusFilter === 'all') {
      // Cancelled bookings are kept in the database (fees, audit trail) but must not come back into the
      // main list after a refresh; they stay reachable through the Cancelled filter.
      filtered = filtered.filter(res => (res.status || '').toLowerCase() !== 'cancelled');
    } else {
      filtered = filtered.filter(res => {
        const status = (res.status || '').toLowerCase();
        return status === statusFilter.toLowerCase();
      });
    }

    // Apply search term filter
    if (searchTerm) {
      const term = searchTerm.toLowerCase();
      filtered = filtered.filter(res =>
        (res.guest_name && res.guest_name.toLowerCase().includes(term)) ||
        (res.room_id && res.room_id.toString().includes(term))
      );
    }

    // Enhance reservations with room details
    filtered = filtered.map(reservation => {
      // Find the corresponding room
      const room = rooms.find(r => r.id === reservation.room_id);

      // Create enhanced reservation with proper field mappings
      const enhancedReservation = {
        ...reservation,
        // Use the correct field for guest name - it might be in different properties
        guest_name: reservation.guestName || reservation.guest_name || 'Unknown Guest',
        // Map email properly
        guest_email: reservation.email || reservation.guest_email || '',
        // Map phone properly
        guest_phone: reservation.phoneNumber || reservation.guest_phone || '',
        // Add room details
        room_number: room ? room.room_number : reservation.room_id,
        room_name: room ? room.name : reservation.room_name,
        room_type: room ? room.type : (reservation.roomType || reservation.room_type || 'Standard'),
        // Map payment properly
        payment_method: reservation.paymentMethod || reservation.payment_method || 'Credit Card',
        payment_status: reservation.payment_status || 'Pending',
        // Ensure dates are properly formatted
        check_in_date: reservation.checkInDate || reservation.check_in_date,
        check_out_date: reservation.checkOutDate || reservation.check_out_date,
      };

      return enhancedReservation;
    });

    // Sort by check-in date (newest first)
    filtered.sort((a, b) => new Date(b.check_in_date) - new Date(a.check_in_date));

    setFilteredReservations(filtered);

    // Initialize animation states for new items
    const newAnimatedItems = {};
    filtered.forEach((res, index) => {
      if (!animatedItems[res.id]) {
        // Stagger the animations
        setTimeout(() => {
          setAnimatedItems(prev => ({
            ...prev,
            [res.id]: true
          }));
        }, index * 50);
      } else {
        newAnimatedItems[res.id] = true;
      }
    });
  // eslint-disable-next-line react-hooks/exhaustive-deps -- intentional: runs on the listed triggers only
  }, [reservations, statusFilter, searchTerm, rooms]);

  const handleDeleteCancelled = async (reservation) => {
    if (!window.confirm(`Permanently delete the cancelled reservation for ${reservation.guest_name || 'this guest'}? This cannot be undone.`)) return;
    const result = await deleteCancelledReservation(reservation.id);
    setToastMessage(result.success
      ? { text: 'Reservation deleted permanently', type: 'success' }
      : { text: result.error || 'Could not delete the reservation', type: 'error' });
  };

  const handleCancelReservation = async (id) => {
    // Confirm before cancellation; a booking holding a deposit says so, because the money has to be refunded or kept next
    const held = heldAdvance(id);
    const prompt = held > 0
      ? `This booking holds ${ghs(held)} in advance deposits. After cancelling you will be asked to refund it or keep it as a cancellation fee.\n\nCancel this reservation?`
      : "Are you sure you want to cancel this reservation?";
    if (!window.confirm(prompt)) {
      return;
    }

    try {
      const result = await cancelReservation(id);
      if (result.success) {
        setToastMessage({
          text: "Reservation cancelled successfully",
          type: "success"
        });
        // Check the server (not just this screen's copy) for deposits the cancelled booking still holds
        const deposits = await heldDeposits(id);
        if (deposits.total > 0 || held > 0) openDepositSettlement(id, { status: 'Cancelled' });
        setMoneyTick((t) => t + 1);

        // Update the animation state to fade out the item
        setAnimatedItems(prev => ({
          ...prev,
          [id]: true
        }));

        // Remove the reservation from the list after animation
        setTimeout(() => {
          setFilteredReservations(prevReservations =>
            prevReservations.filter(reservation => reservation.id !== id)
          );
        }, 300);
      } else {
        console.error("Error cancelling reservation:", result.error);
        setToastMessage({
          text: `Error cancelling reservation: ${result.error}`,
          type: "error"
        });
      }
    } catch (error) {
      console.error("Exception cancelling reservation:", error);
      setToastMessage({
        text: `Error: ${error.message || "Unknown error occurred"}`,
        type: "error"
      });
    }
  };

  const handleCheckIn = async (reservation) => {
    if (checkInBusy.current) return;
    const room = rooms.find(item => String(item.id) === String(reservation.room_id));
    if (!room || !isRoomReady(room) || room.status === 'Maintenance') {
      setToastMessage({ text: 'This room is not ready for check-in.', type: 'error' });
      return;
    }
    checkInBusy.current = true;
    setCheckingInId(reservation.id);
      try {
        const { data: checkedIn, error: checkInError } = await supabase.rpc('check_in_reservation', { p_reservation: reservation.id });
        if (checkInError) throw checkInError;
        if (!checkedIn) throw new Error('This reservation can no longer be checked in.');
        await Promise.all([refreshData(true), refreshGuests()]);

        // Step 6: Update local UI state
        setFilteredReservations(prev =>
          prev.filter(res => res.id !== reservation.id)
        );

        // Step 7: Trigger an update for the Dashboard's room status display
        const roomStatusEvent = new CustomEvent('hotelRoomStatusUpdate', {
          detail: {
            roomId: reservation.room_id,
            status: 'Occupied',
            forceRefresh: true  // Add a flag to force refresh
          }
        });
        document.dispatchEvent(roomStatusEvent);

        // Step 8: Notify that a guest was checked in (for other components that need to update)
        const guestCheckInEvent = new CustomEvent('hotelGuestCheckIn', {
          detail: {
            guestId: checkedIn.guest_id,
            guestName: reservation.guest_name,
            roomId: reservation.room_id,
            forceRefresh: true  // Add a flag to force refresh
          }
        });
        document.dispatchEvent(guestCheckInEvent);

        // Step 9: Update the room status in the occupancy overview
        const updateOccupancyEvent = new CustomEvent('hotelOccupancyUpdate', {
          detail: {
            roomId: reservation.room_id,
            status: 'Occupied',
            guestName: reservation.guest_name,
            forceRefresh: true  // Add a flag to force refresh
          }
        });
        document.dispatchEvent(updateOccupancyEvent);

        sendSmsNotification('checked_in', checkedIn.reservation_id);
          sendReservationConfirmationEmail({
            kind: 'checked_in', email: reservation.guest_email, guestName: reservation.guest_name,
            roomNumber: reservation.room_number, roomType: reservation.room_type,
            checkInDate: reservation.check_in_date, checkOutDate: reservation.check_out_date,
            adults: reservation.adults, children: reservation.children,
            nights: Math.max(1, Math.ceil((new Date(reservation.check_out_date) - new Date(reservation.check_in_date)) / 86400000) || 1),
            reference: String(checkedIn.reservation_id).slice(0, 8).toUpperCase(),
          }).then(result => { if (!result.success) setToastMessage({ text: 'Guest checked in, but a notification email failed.', type: 'error' }); });

        alert('Guest checked in successfully and moved to Guest Directory!');
      } catch (error) {
        console.error('Error during check-in process:', error);
        alert(`Error during check-in: ${error.message || error}`);
      } finally {
        checkInBusy.current = false;
        setCheckingInId(null);
      }
  };

  // Open the checkout folio for the active room.
  const handleCheckOut = (reservation) => setCheckOutTarget(reservation);

  // Helper function to safely format dates
  const formatDate = (dateString) => {
    if (!dateString) return 'No date provided';
    try {
      // Handle different date formats
      let date;
      if (typeof dateString === 'string') {
        date = new Date(dateString);
      } else {
        date = dateString;
      }

      if (isNaN(date.getTime())) {
        return 'Invalid date';
      }

      return format(date, 'MMM d, yyyy');
    } catch (error) {
      console.error('Error formatting date:', error, dateString);
      return String(dateString);
    }
  };

  const getStatusBadgeClass = (status) => {
    if (!status) return 'bg-gray-500';

    const baseClasses = 'status-badge';

    switch (status.toLowerCase()) {
      case 'confirmed':
        return `${baseClasses} confirmed`;
      case 'reserved':
        return `${baseClasses} reserved`;
      case 'checked in':
        return `${baseClasses} checked-in`;
      case 'checked out':
        return `${baseClasses} checked-out`;
      case 'cancelled':
        return `${baseClasses} cancelled`;
      case 'no-show':
        return `${baseClasses} no-show`;
      default:
        return `${baseClasses} other`;
    }
  };

  const getPaymentStatusBadgeClass = (status) => {
    if (!status) return 'bg-gray-500';

    const baseClasses = 'payment-badge';

    switch (status.toLowerCase()) {
      case 'paid':
        return `${baseClasses} paid`;
      case 'pending':
        return `${baseClasses} pending`;
      case 'refunded':
        return `${baseClasses} refunded`;
      case 'cancelled':
        return `${baseClasses} cancelled`;
      default:
        return `${baseClasses} other`;
    }
  };

  // Create a RoomAvailabilityModal component
  const RoomAvailabilityModal = ({ isOpen, onClose, rooms, isDarkMode }) => {
    const [dateFilter, setDateFilter] = useState(new Date().toISOString().split('T')[0]);
    const [roomTypeFilter, setRoomTypeFilter] = useState('all');

    // Only show available rooms
    const availableRooms = rooms.filter(room =>
      room.status === 'Available' &&
      (roomTypeFilter === 'all' || room.type === roomTypeFilter)
    );

    // Get unique room types
    const roomTypes = [...new Set(rooms.map(room => room.type))];

    if (!isOpen) return null;

    return (
      <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center z-50">
        <div className={`${isDarkMode ? 'bg-gray-800 text-white' : 'bg-white text-gray-800'} rounded-lg p-6 w-full max-w-4xl max-h-[90vh] overflow-y-auto`}>
          <div className="flex justify-between items-center mb-4">
            <h2 className="text-xl font-semibold">Room Availability</h2>
            <button
              onClick={onClose}
              className={`${isDarkMode ? 'text-gray-300 hover:text-white' : 'text-gray-600 hover:text-gray-800'} text-xl font-bold`}
            >
              ×
            </button>
          </div>

          {/* Filters */}
          <div className="flex flex-wrap gap-4 mb-6">
            <div>
              <label className="block text-sm font-medium mb-1">Date</label>
              <DateField
                value={dateFilter}
                onChange={(e) => setDateFilter(e.target.value)}
                className={`rounded border ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-white border-gray-300'} p-2`}
              />
            </div>

            <div>
              <label className="block text-sm font-medium mb-1">Room Type</label>
              <Select
                value={roomTypeFilter}
                onChange={(e) => setRoomTypeFilter(e.target.value)}
                className={`rounded border ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-white border-gray-300'} p-2`}
              >
                <option value="all">All Types</option>
                {roomTypes.map(type => (
                  <option key={type} value={type}>{type}</option>
                ))}
              </Select>
            </div>
          </div>

          {/* Room Grid */}
          <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
            {availableRooms.length === 0 ? (
              <div className="col-span-3 py-8 text-center">
                <p className="text-lg">No available rooms match your criteria</p>
                <p className="text-sm mt-2">Try adjusting your filters</p>
              </div>
            ) : (
              availableRooms.map(room => (
                <div
                  key={room.id}
                  className={`border rounded-lg p-4 ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-gray-50 border-gray-200'}`}
                >
                  <h3 className="font-semibold text-lg">{room.name || `Room ${room.room_number}`}</h3>
                  <div className={`text-sm mb-2 ${isDarkMode ? 'text-gray-300' : 'text-gray-600'}`}>{room.type}</div>
                  <div className="flex justify-between items-center mb-3">
                    <span className="font-bold text-lg">GH₵{room.price?.toFixed(2) || '0.00'}</span>
                    <span className={`px-2 py-1 text-xs rounded-full ${isDarkMode ? 'bg-green-900 text-green-200' : 'bg-green-100 text-green-800'}`}>
                      Available
                    </span>
                  </div>
                  <ul className={`text-sm mb-4 ${isDarkMode ? 'text-gray-400' : 'text-gray-500'}`}>
                    <li>• Max Capacity: {room.capacity || 2} people</li>
                    <li>• {room.amenities?.includes('wifi') ? 'Wi-Fi Included' : 'No Wi-Fi'}</li>
                    <li>• {room.amenities?.includes('breakfast') ? 'Breakfast Included' : 'No Breakfast'}</li>
                  </ul>
                  <button
                    className={`w-full py-2 rounded ${isDarkMode ? 'bg-blue-600 hover:bg-blue-700' : 'bg-blue-500 hover:bg-blue-600'} text-white`}
                    onClick={() => {
                      // Navigate to room booking
                      window.location.href = `/rooms?id=${room.id}`;
                    }}
                  >
                    Book Now
                  </button>
                </div>
              ))
            )}
          </div>
        </div>
      </div>
    );
  };

  // Create CancellationModal component
  const CancellationModal = ({ isOpen, onClose, isDarkMode, reservations, onCancelReservation }) => {
    const [selectedReservationId, setSelectedReservationId] = useState(null);
    const [reason, setReason] = useState('');
    const [isRefund, setIsRefund] = useState(false);
    const [isProcessing, setIsProcessing] = useState(false);

    const cancelledReservations = reservations.filter(res => res.status === 'Cancelled');

    const handleSubmit = async (e) => {
      e.preventDefault();
      if (!selectedReservationId) {
        alert('Please select a reservation to cancel');
        return;
      }

      setIsProcessing(true);

      try {
        const result = await onCancelReservation(selectedReservationId);

        if (result.success) {
          alert('Reservation cancelled successfully');
          // Log cancellation details
          console.log('Cancellation details:', {
            reservationId: selectedReservationId,
            reason,
            refundIssued: isRefund
          });
          onClose();
        } else {
          alert(`Error cancelling reservation: ${result.error}`);
        }
      } catch (error) {
        alert(`Error: ${error.message}`);
      } finally {
        setIsProcessing(false);
      }
    };

    if (!isOpen) return null;

    return (
      <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center z-50">
        <div className={`${isDarkMode ? 'bg-gray-800 text-white' : 'bg-white text-gray-800'} rounded-lg p-6 w-full max-w-4xl max-h-[90vh] overflow-y-auto`}>
          <div className="flex justify-between items-center mb-4">
            <h2 className="text-xl font-semibold">Manage Cancellations</h2>
            <button
              onClick={onClose}
              className={`${isDarkMode ? 'text-gray-300 hover:text-white' : 'text-gray-600 hover:text-gray-800'} text-xl font-bold`}
            >
              ×
            </button>
          </div>

          <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
            {/* Left: Cancellation Form */}
            <div>
              <h3 className="font-medium mb-4">Process New Cancellation</h3>
              <form onSubmit={handleSubmit}>
                <div className="mb-4">
                  <label className="block text-sm font-medium mb-1">Select Reservation</label>
                  <Select
                    value={selectedReservationId || ''}
                    onChange={(e) => setSelectedReservationId(e.target.value)}
                    className={`w-full rounded border ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-white border-gray-300'} p-2`}
                    required
                  >
                    <option value="">-- Select a reservation --</option>
                    {reservations
                      .filter(res => res.status === 'Reserved' || res.status === 'Confirmed')
                      .map(res => (
                        <option key={res.id} value={res.id}>
                          {res.room_name || (res.room_number || res.room_id ? `Room ${res.room_number || res.room_id}` : 'Unassigned')} - {res.guest_name} ({formatDate(res.check_in_date)})
                        </option>
                      ))
                    }
                  </Select>
                </div>

                <div className="mb-4">
                  <label className="block text-sm font-medium mb-1">Reason for Cancellation</label>
                  <textarea
                    value={reason}
                    onChange={(e) => setReason(e.target.value)}
                    className={`w-full rounded border ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-white border-gray-300'} p-2`}
                    rows="3"
                    placeholder="Enter the reason for cancellation"
                    required
                  ></textarea>
                </div>

                <div className="mb-4">
                  <label className="flex items-center">
                    <input
                      type="checkbox"
                      checked={isRefund}
                      onChange={(e) => setIsRefund(e.target.checked)}
                      className="mr-2"
                    />
                    <span>Process Refund</span>
                  </label>
                </div>

                <button
                  type="submit"
                  disabled={isProcessing}
                  className={`w-full py-2 rounded ${isDarkMode
                    ? 'bg-red-600 hover:bg-red-700 disabled:bg-red-800'
                    : 'bg-red-500 hover:bg-red-600 disabled:bg-red-300'
                    } text-white`}
                >
                  {isProcessing ? 'Processing...' : 'Cancel Reservation'}
                </button>
              </form>
            </div>

            {/* Right: Recent Cancellations */}
            <div>
              <h3 className="font-medium mb-4">Recent Cancellations</h3>
              {cancelledReservations.length === 0 ? (
                <div className="text-center py-4">
                  <p>No recent cancellations</p>
                </div>
              ) : (
                <div className="space-y-3">
                  {cancelledReservations.slice(0, 5).map(res => (
                    <div
                      key={res.id}
                      className={`p-3 rounded ${isDarkMode ? 'bg-gray-700' : 'bg-gray-100'}`}
                    >
                      <div className="flex justify-between">
                        <div className="font-medium">{res.guest_name}</div>
                        <div className={`text-sm ${isDarkMode ? 'text-gray-400' : 'text-gray-500'}`}>
                          {formatDate(res.updated_at || res.cancelled_at || res.check_in_date)}
                        </div>
                      </div>
                      <div className={`text-sm ${isDarkMode ? 'text-gray-400' : 'text-gray-500'}`}>
                        {res.room_name || (res.room_number || res.room_id ? `Room ${res.room_number || res.room_id}` : 'Unassigned')} • {formatDate(res.check_in_date)} to {formatDate(res.check_out_date)}
                      </div>
                      {res.cancellation_reason && (
                        <div className="mt-1 text-sm">
                          <span className="font-medium">Reason:</span> {res.cancellation_reason}
                        </div>
                      )}
                    </div>
                  ))}
                </div>
              )}
            </div>
          </div>
        </div>
      </div>
    );
  };

  // Create GroupBookingModal component
  const GroupBookingModal = ({ isOpen, onClose, isDarkMode, rooms }) => {
    const [groupName, setGroupName] = useState('');
    const [checkInDate, setCheckInDate] = useState(new Date().toISOString().split('T')[0]);
    const [checkOutDate, setCheckOutDate] = useState(new Date(Date.now() + 86400000 * 3).toISOString().split('T')[0]);
    const [selectedRooms, setSelectedRooms] = useState([{ type: 'Standard', count: 2 }]);
    const [contactEmail, setContactEmail] = useState('');
    const [contactPhone, setContactPhone] = useState('');
    const [isProcessing, setIsProcessing] = useState(false);

    // Get unique room types
    const roomTypes = [...new Set(rooms.map(room => room.type))];

    // Calculate available rooms for each type
    const availableRoomsByType = roomTypes.reduce((acc, type) => {
      acc[type] = rooms.filter(room => room.status === 'Available' && room.type === type).length;
      return acc;
    }, {});

    // Add another room type selection
    const addRoomType = () => {
      // Find a type that hasn't been selected yet, or use the first type
      const unusedTypes = roomTypes.filter(
        type => !selectedRooms.some(room => room.type === type)
      );

      const typeToAdd = unusedTypes.length > 0 ? unusedTypes[0] : roomTypes[0];

      setSelectedRooms([...selectedRooms, { type: typeToAdd, count: 1 }]);
    };

    // Remove a room type selection
    const removeRoomType = (index) => {
      const newRooms = [...selectedRooms];
      newRooms.splice(index, 1);
      setSelectedRooms(newRooms);
    };

    // Update a room selection
    const updateRoomSelection = (index, field, value) => {
      const newRooms = [...selectedRooms];
      newRooms[index][field] = value;
      setSelectedRooms(newRooms);
    };

    // Calculate total rooms and cost
    const totalRooms = selectedRooms.reduce((total, room) => total + room.count, 0);
    const totalCost = selectedRooms.reduce((total, room) => {
      const roomPrice = rooms.find(r => r.type === room.type)?.price || 100;
      return total + (room.count * roomPrice);
    }, 0) * Math.max(1, Math.floor((new Date(checkOutDate) - new Date(checkInDate)) / (1000 * 60 * 60 * 24)));

    // Check if we have any over-booking situations
    const hasOverbooking = selectedRooms.some(
      room => room.count > (availableRoomsByType[room.type] || 0)
    );

    const handleSubmit = async (e) => {
      e.preventDefault();

      // Check if there are enough rooms available
      if (hasOverbooking) {
        alert('Error: You have selected more rooms than are available for one or more room types.');
        return;
      }

      setIsProcessing(true);

      try {
        // Get available rooms for each type
        const roomBookings = [];

        // For each room type selected, get the available rooms
        for (const roomSelection of selectedRooms) {
          const availableRooms = rooms
            .filter(room => room.status === 'Available' && room.type === roomSelection.type)
            .slice(0, roomSelection.count);

          if (availableRooms.length < roomSelection.count) {
            throw new Error(`Not enough ${roomSelection.type} rooms available`);
          }

          // Add each room to our bookings
          for (const room of availableRooms) {
            roomBookings.push({
              room_id: room.id,
              room_type: room.type,
              price: room.price
            });
          }
        }

        // Create reservations for each room
        const reservationPromises = roomBookings.map(async (booking, index) => {
          // Create a unique guest name for each room (for tracking purposes)
          const roomNumber = index + 1;
          const guestName = `${groupName} - Room ${roomNumber}`;

          // Create the reservation in the database
          const { data, error } = await supabase
            .from('reservations')
            .insert({
              room_id: booking.room_id,
              guest_name: guestName,
              check_in_date: checkInDate,
              check_out_date: checkOutDate,
              status: 'Reserved',
              created_at: new Date().toISOString(),
              updated_at: new Date().toISOString(),
              payment_status: 'Pending',
              payment_method: 'Credit Card',
              special_requests: `Part of group booking: ${groupName}`,
              room_type: booking.room_type,
              guest_email: contactEmail,
              guest_phone: contactPhone
            })
            .select();

          if (error) {
            throw new Error(`Error creating reservation: ${error.message}`);
          }

          return data;
        });

        // Wait for all reservations to be created
        await Promise.all(reservationPromises);

        // Refresh reservation data
        await refreshData();

        // Build a summary of the booking
        const roomSummary = selectedRooms
          .map(room => `${room.count} × ${room.type}`)
          .join(', ');

        // Show success message
        alert(`Group booking for ${groupName} created successfully!\n${roomSummary} rooms reserved from ${checkInDate} to ${checkOutDate}`);

        // Close the modal
        onClose();

      } catch (error) {
        console.error('Error creating group booking:', error);
        alert(`Error creating group booking: ${error.message}`);
      } finally {
        setIsProcessing(false);
      }
    };

    if (!isOpen) return null;

    return (
      <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center z-50">
        <div className={`${isDarkMode ? 'bg-gray-800 text-white' : 'bg-white text-gray-800'} rounded-lg p-6 w-full max-w-3xl max-h-[90vh] overflow-y-auto`}>
          <div className="flex justify-between items-center mb-4">
            <h2 className="text-xl font-semibold">Group Booking</h2>
            <button
              onClick={onClose}
              className={`${isDarkMode ? 'text-gray-300 hover:text-white' : 'text-gray-600 hover:text-gray-800'} text-xl font-bold`}
            >
              ×
            </button>
          </div>

          <p className="mb-4">Create a group booking for multiple rooms with the same check-in and check-out dates.</p>

          <form onSubmit={handleSubmit}>
            <div className="grid grid-cols-1 md:grid-cols-2 gap-4 mb-4">
              <div>
                <label htmlFor="groupName" className="block text-sm font-medium mb-1">Group/Company Name</label>
                <input
                  id="groupName"
                  type="text"
                  value={groupName}
                  onChange={(e) => setGroupName(e.target.value)}
                  className={`w-full rounded border ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-white border-gray-300'} p-2`}
                  required
                  placeholder="Enter group or company name"
                />
              </div>

              <div>
                <label htmlFor="contactEmail" className="block text-sm font-medium mb-1">Contact Email</label>
                <input
                  id="contactEmail"
                  type="email"
                  value={contactEmail}
                  onChange={(e) => setContactEmail(e.target.value)}
                  className={`w-full rounded border ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-white border-gray-300'} p-2`}
                  placeholder="Contact email for the group"
                />
              </div>

              <div>
                <label htmlFor="contactPhone" className="block text-sm font-medium mb-1">Contact Phone</label>
                <input
                  id="contactPhone"
                  type="tel"
                  value={contactPhone}
                  onChange={(e) => setContactPhone(e.target.value)}
                  className={`w-full rounded border ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-white border-gray-300'} p-2`}
                  placeholder="Contact phone for the group"
                />
              </div>

              <div className="md:col-span-2 grid grid-cols-1 md:grid-cols-2 gap-4">
                <div>
                  <label htmlFor="checkInDate" className="block text-sm font-medium mb-1">Check-In Date</label>
                  <DateField
                    id="checkInDate"
                    value={checkInDate}
                    onChange={(e) => setCheckInDate(e.target.value)}
                    className={`w-full rounded border ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-white border-gray-300'} p-2`}
                    required
                  />
                </div>

                <div>
                  <label htmlFor="checkOutDate" className="block text-sm font-medium mb-1">Check-Out Date</label>
                  <DateField
                    id="checkOutDate"
                    value={checkOutDate}
                    min={checkInDate}
                    onChange={(e) => setCheckOutDate(e.target.value)}
                    className={`w-full rounded border ${isDarkMode ? 'bg-gray-700 border-gray-600' : 'bg-white border-gray-300'} p-2`}
                    required
                  />
                </div>
              </div>
            </div>

            <div className="mb-4">
              <div className="flex justify-between items-center mb-2">
                <h3 className="font-medium">Room Selection</h3>
                <button
                  type="button"
                  onClick={addRoomType}
                  disabled={selectedRooms.length >= roomTypes.length}
                  className={`px-2 py-1 rounded text-sm ${selectedRooms.length >= roomTypes.length
                    ? isDarkMode ? 'bg-gray-700 text-gray-500' : 'bg-gray-200 text-gray-400'
                    : isDarkMode ? 'bg-blue-700 hover:bg-blue-600' : 'bg-blue-100 hover:bg-blue-200 text-blue-800'
                    }`}
                >
                  <i className="fas fa-plus mr-1"></i> Add Room Type
                </button>
              </div>

              {selectedRooms.map((roomSelection, index) => (
                <div
                  key={index}
                  className={`p-3 rounded-lg mb-2 ${isDarkMode ? 'bg-gray-700' : 'bg-gray-100'} flex flex-wrap items-center gap-3`}
                >
                  <div className="flex-1 min-w-full sm:min-w-[200px]">
                    <label className="block text-sm font-medium mb-1">Room Type</label>
                    <Select
                      value={roomSelection.type}
                      onChange={(e) => updateRoomSelection(index, 'type', e.target.value)}
                      className={`w-full rounded border ${isDarkMode ? 'bg-gray-800 border-gray-600' : 'bg-white border-gray-300'} p-2`}
                    >
                      {roomTypes.map(type => (
                        <option key={type} value={type}>{type}</option>
                      ))}
                    </Select>
                  </div>

                  <div className="flex-1 min-w-full sm:min-w-[150px]">
                    <label className="block text-sm font-medium mb-1">Number of Rooms</label>
                    <div className="flex items-center">
                      <input
                        type="number"
                        min="1"
                        value={roomSelection.count}
                        onChange={(e) => updateRoomSelection(index, 'count', parseInt(e.target.value))}
                        className={`w-full rounded-l border-y border-l ${isDarkMode ? 'bg-gray-800 border-gray-600' : 'bg-white border-gray-300'} p-2`}
                      />
                      <div className={`inline-flex border-y border-r rounded-r px-3 items-center ${isDarkMode ? 'bg-gray-600 border-gray-600' : 'bg-gray-50 border-gray-300'}`}>
                        <span className={`text-xs ${roomSelection.count > (availableRoomsByType[roomSelection.type] || 0)
                          ? 'text-red-500 font-bold'
                          : isDarkMode ? 'text-gray-400' : 'text-gray-500'
                          }`}>
                          {availableRoomsByType[roomSelection.type] || 0} available
                        </span>
                      </div>
                    </div>
                  </div>

                  {selectedRooms.length > 1 && (
                    <button
                      type="button"
                      onClick={() => removeRoomType(index)}
                      className={`p-2 rounded-full ${isDarkMode ? 'text-red-300 hover:bg-red-900' : 'text-red-500 hover:bg-red-100'}`}
                      title="Remove this room type"
                    >
                      <i className="fas fa-times"></i>
                    </button>
                  )}
                </div>
              ))}
            </div>

            <div className={`p-4 rounded mb-4 ${isDarkMode ? 'bg-gray-700' : 'bg-gray-100'}`}>
              <h3 className="font-medium mb-2">Summary</h3>
              <div className="grid grid-cols-2 gap-2 text-sm">
                <div>Group Name:</div>
                <div className="font-medium">{groupName || '-'}</div>

                <div>Dates:</div>
                <div className="font-medium">{checkInDate} to {checkOutDate}</div>

                <div>Rooms:</div>
                <div className="font-medium">
                  {selectedRooms.map((room, i) => (
                    <div key={i} className={room.count > (availableRoomsByType[room.type] || 0) ? 'text-red-500' : ''}>
                      {room.count} × {room.type}
                    </div>
                  ))}
                  <div className="mt-1 border-t pt-1">Total: {totalRooms} rooms</div>
                </div>

                <div>Est. Total:</div>
                <div className="font-medium">
                  GH₵{totalCost.toFixed(2)}
                </div>
              </div>

              {hasOverbooking && (
                <div className="mt-3 text-red-500 text-sm border-t border-red-400 pt-2">
                  <i className="fas fa-exclamation-triangle mr-1"></i>
                  Warning: You've selected more rooms than are available for one or more room types.
                </div>
              )}
            </div>

            <div className="flex justify-end">
              <button
                type="button"
                onClick={onClose}
                className={`mr-2 px-4 py-2 rounded ${isDarkMode ? 'bg-gray-700 hover:bg-gray-600' : 'bg-gray-200 hover:bg-gray-300'}`}
              >
                Cancel
              </button>
              <button
                type="submit"
                disabled={hasOverbooking || isProcessing}
                className={`px-4 py-2 rounded ${hasOverbooking || isProcessing
                  ? isDarkMode ? 'bg-green-900 opacity-50' : 'bg-green-300 opacity-50'
                  : isDarkMode ? 'bg-green-600 hover:bg-green-700' : 'bg-green-500 hover:bg-green-600'
                  } text-white flex items-center justify-center`}
              >
                {isProcessing ? (
                  <>
                    <svg className="animate-spin -ml-1 mr-2 h-4 w-4 text-white" xmlns="http://www.w3.org/2000/svg" fill="none" viewBox="0 0 24 24" stroke="currentColor">
                      <circle className="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" strokeWidth="4"></circle>
                      <path className="opacity-75" fill="currentColor" d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"></path>
                    </svg>
                    Processing...
                  </>
                ) : (
                  'Create Group Booking'
                )}
              </button>
            </div>
          </form>
        </div>
      </div>
    );
  };

  const reservationForModal = (reservation) => ({
    ...reservation,
    guestName: reservation.guest_name ?? reservation.guestName,
    email: reservation.guest_email ?? reservation.email,
    phoneNumber: reservation.guest_phone ?? reservation.phoneNumber,
    roomType: reservation.room_type ?? reservation.roomType,
    roomNumber: reservation.room_number ?? reservation.roomNumber,
    roomPrice: reservation.room_price ?? reservation.roomPrice,
    checkInDate: reservation.check_in_date ?? reservation.checkInDate,
    checkOutDate: reservation.check_out_date ?? reservation.checkOutDate,
    paymentMethod: reservation.payment_method ?? reservation.paymentMethod,
    paymentStatus: reservation.payment_status ?? reservation.paymentStatus,
    specialRequests: reservation.special_requests ?? reservation.specialRequests
  });

  // Handle view reservation
  const handleViewReservation = (reservation) => {
    setSelectedReservation(reservationForModal(reservation));
    setShowViewModal(true);

    // Log activity
    console.log(`Viewing reservation details for ${reservation.guestName}, Room: ${reservation.roomNumber}`);
  };

  // Handle edit reservation
  const handleEditReservation = (reservation) => {
    setSelectedReservation(reservationForModal(reservation));
    setShowEditModal(true);

    // Log activity
    console.log(`Editing reservation for ${reservation.guestName}, Room: ${reservation.roomNumber}`);
  };

  // Handle update reservation
  const handleUpdateReservation = async (updatedReservation, reason) => {
    try {
      // Call the context method to update reservation
      const result = await updateReservation(updatedReservation, { reason });

      if (result.needsReason) {
        const err = new Error(result.needsReason.summary);
        err.needsReason = result.needsReason;
        return Promise.reject(err);
      }

      if (result.success) {
        // Refresh the reservations list
        refreshData();
        return Promise.resolve();
      } else {
        return Promise.reject(new Error(result.error || 'Failed to update reservation'));
      }
    } catch (error) {
      console.error('Error updating reservation:', error);
      return Promise.reject(error);
    }
  };

  // Toast message component
  const Toast = ({ message, type, onClose }) => {
    return (
      <div className={`fixed bottom-4 right-4 px-4 py-3 rounded-lg shadow-lg z-50 
        ${type === 'success' ? 'bg-green-600' : 'bg-red-600'} text-white`}>
        <div className="flex items-center">
          <span className="mr-2">
            {type === 'success' ?
              <i className="fas fa-check-circle"></i> :
              <i className="fas fa-exclamation-circle"></i>}
          </span>
          <p>{message}</p>
          <button
            onClick={onClose}
            className="ml-4 text-white focus:outline-none"
          >
            <i className="fas fa-times"></i>
          </button>
        </div>
      </div>
    );
  };

  // Clear toast after delay
  useEffect(() => {
    if (toastMessage) {
      const timer = setTimeout(() => {
        setToastMessage(null);
      }, 5000);

      return () => clearTimeout(timer);
    }
  }, [toastMessage]);

  if (loading) {
    return (
      <div className="reservations-loader">
        <div className="loader-ring"></div>
        <span>Loading reservations data...</span>
      </div>
    );
  }

  if (error) {
    return (
      <div className="reservations-error">
        <div className="error-container">
          <i className="fas fa-exclamation-triangle error-icon"></i>
          <h3>Error Loading Reservations</h3>
          <p>{error}</p>
          <button
            className="retry-button"
            onClick={refreshData}
          >
            <i className="fas fa-sync-alt"></i> Retry
          </button>
        </div>
      </div>
    );
  }

  return (
    <div className="reservations-list-wrapper">
      {/* Advanced Filter Panel */}
      {toSettle.length > 0 && (
        <div className="am-raised mb-4 rounded-xl border border-amber-300 bg-amber-50 p-4 text-sm text-amber-900" role="status">
          <p className="font-semibold">
            <i className="fas fa-triangle-exclamation mr-2" aria-hidden="true"></i>
            {toSettle.length === 1 ? '1 cancelled or no-show booking still holds' : `${toSettle.length} cancelled or no-show bookings still hold`}{' '}
            {ghs(toSettle.reduce((t, r) => t + Number(r.amount || 0), 0))} in deposits. Refund each one or keep it as a cancellation fee.
          </p>
          <div className="mt-2 flex flex-wrap gap-2">
            {toSettle.slice(0, 8).map((r) => (
              <button key={r.reservation_id} type="button"
                onClick={() => openDepositSettlement(r.reservation_id, { guest_name: r.guest_name, status: r.status })}
                className="rounded-lg border border-amber-400 bg-white px-3 py-1 text-xs font-semibold text-amber-900 hover:bg-amber-100">
                {r.guest_name || 'Booking'} · {r.status} · {ghs(r.amount)}
              </button>
            ))}
            {toSettle.length > 8 && <span className="self-center text-xs">and {toSettle.length - 8} more</span>}
          </div>
        </div>
      )}

      <div className="filter-panel am-raised">
        <div className="search-container">
          <div className="search-input-group">
            <i className="fas fa-search search-icon"></i>
            <input
              type="text"
              value={searchTerm}
              onChange={(e) => setSearchTerm(e.target.value)}
              placeholder="Search guest or room..."
              className="search-input"
            />
            {searchTerm && (
              <button
                onClick={() => setSearchTerm('')}
                className="clear-search"
              >
                <i className="fas fa-times"></i>
              </button>
            )}
          </div>
        </div>

        <div className="filter-options">
          <div className="status-filter">
            <button
              className={`filter-btn ${statusFilter === 'active' ? 'active' : ''}`}
              onClick={() => setStatusFilter('active')}
            >
              <i className="fas fa-clock"></i>
              <span>Active</span>
            </button>

            <button
              className={`filter-btn ${statusFilter === 'Confirmed' ? 'active' : ''}`}
              onClick={() => setStatusFilter('Confirmed')}
            >
              <i className="fas fa-check-circle"></i>
              <span>Confirmed</span>
            </button>

            <button
              className={`filter-btn ${statusFilter === 'Reserved' ? 'active' : ''}`}
              onClick={() => setStatusFilter('Reserved')}
            >
              <i className="fas fa-calendar-check"></i>
              <span>Reserved</span>
            </button>

            <button
              className={`filter-btn ${statusFilter === 'Cancelled' ? 'active' : ''}`}
              onClick={() => setStatusFilter('Cancelled')}
            >
              <i className="fas fa-ban"></i>
              <span>Cancelled</span>
            </button>

            <button
              className={`filter-btn ${statusFilter === 'all' ? 'active' : ''}`}
              onClick={() => setStatusFilter('all')}
            >
              <i className="fas fa-th-list"></i>
              <span>All</span>
            </button>
          </div>

          <div className="advanced-actions">
            <button
              className="action-btn"
              onClick={() => refreshData()}
            >
              <i className="fas fa-sync-alt"></i>
              <span>Refresh</span>
            </button>
          </div>
        </div>
      </div>

      {/* Empty State */}
      {!loading && filteredReservations.length === 0 && (
        <div className="empty-reservations">
          <div className="empty-container">
            <i className="fas fa-calendar-times empty-icon"></i>
            <h3>No Reservations Found</h3>
            <p>
              {searchTerm
                ? `No reservations match "${searchTerm}"`
                : statusFilter === 'all'
                  ? "There are no reservations in the system"
                  : `No ${statusFilter.toLowerCase()} reservations found`
              }
            </p>
            {(searchTerm || statusFilter !== 'all') && (
              <button
                className="clear-filters-btn"
                onClick={() => {
                  setSearchTerm('');
                  setStatusFilter('all');
                }}
              >
                <i className="fas fa-filter-circle-xmark"></i>
                Clear Filters
              </button>
            )}
          </div>
        </div>
      )}

      {/* Reservations Table */}
      {!loading && filteredReservations.length > 0 && (
        <div className="am-raised overflow-x-auto p-4">
          <table className="min-w-full am-stack">
            <thead>
              <tr style={{ borderBottom: isDarkMode ? '1px solid rgba(75, 85, 99, 0.5)' : '1px solid rgba(229, 231, 235, 0.7)' }}>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>
                  Guest Name
                </th>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>
                  Room
                </th>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>
                  Check In
                </th>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>
                  Check Out
                </th>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>
                  Status
                </th>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>
                  Payment
                </th>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>Deposit</th>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>Total</th>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>Balance</th>
                <th style={{ padding: '0.75rem 1.5rem', textAlign: 'left', fontSize: 12, fontWeight: '500', color: isDarkMode ? '#d1d5db' : '#6b7280', textTransform: 'uppercase', letterSpacing: '0.05em' }}>
                  Actions
                </th>
              </tr>
            </thead>
            <tbody>
              {filteredReservations.map((reservation) => (
                <tr
                  key={reservation.id}
                  style={{
                    borderBottom: '1px solid rgba(229, 231, 235, 0.1)',
                    transition: 'background-color 0.15s',
                    cursor: 'pointer'
                  }}
                  onMouseEnter={(e) => e.currentTarget.style.backgroundColor = isDarkMode ? 'rgba(44, 44, 46, 0.5)' : 'rgba(249, 250, 251, 1)'}
                  onMouseLeave={(e) => e.currentTarget.style.backgroundColor = 'transparent'}
                  onClick={() => handleViewReservation(reservation)}
                >
                  <td data-label="Guest" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap' }}>
                    <div style={{ display: 'flex', alignItems: 'center' }}>
                      <div style={{
                        height: '2.5rem',
                        width: '2.5rem',
                        borderRadius: '9999px',
                        background: 'var(--am-select)',
                        display: 'flex',
                        alignItems: 'center',
                        justifyContent: 'center',
                        color: 'var(--am-text)',
                        fontWeight: '500',
                        boxShadow: '0 4px 6px -1px rgba(0, 0, 0, 0.1)'
                      }}>
                        {reservation.guest_name.split(' ').map(n => n[0]).join('')}
                      </div>
                      <div style={{ marginLeft: '1rem' }}>
                        <div style={{ fontSize: 14, fontWeight: '500', color: isDarkMode ? 'white' : '#1C1C1E' }}>
                          {reservation.guest_name}
                        </div>
                        {reservation.guest_email && (
                          <div style={{ fontSize: 12, color: isDarkMode ? '#9ca3af' : '#6b7280' }}>
                            {reservation.guest_email}
                          </div>
                        )}
                      </div>
                    </div>
                  </td>
                  <td data-label="Room" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap', fontSize: 14, color: isDarkMode ? '#d1d5db' : '#48484A' }}>
                    <div style={{ display: 'flex', flexDirection: 'column', gap: '0.25rem' }}>
                      <span style={{
                        display: 'inline-block',
                        padding: '0.125rem 0.5rem',
                        background: 'var(--am-select)',
                        color: 'var(--am-text)',
                        borderRadius: '9999px',
                        fontSize: 12,
                        fontWeight: '600',
                        width: 'fit-content'
                      }}>
                        {reservation.room_name || (reservation.room_number ? `Room ${reservation.room_number}` : 'Unassigned')}
                      </span>
                      <span style={{ fontSize: 12, color: isDarkMode ? '#9ca3af' : '#6b7280' }}>
                        {reservation.room_type}
                      </span>
                    </div>
                  </td>
                  <td data-label="Check in" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap', fontSize: 14, color: isDarkMode ? '#d1d5db' : '#48484A' }}>
                    {formatDate(reservation.check_in_date)}
                  </td>
                  <td data-label="Check out" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap', fontSize: 14, color: isDarkMode ? '#d1d5db' : '#48484A' }}>
                    {formatDate(reservation.check_out_date)}
                  </td>
                  <td data-label="Status" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap' }}>
                    <span style={{
                      padding: '0.125rem 0.5rem',
                      fontSize: 12,
                      borderRadius: '9999px',
                      border: '1px solid',
                      fontWeight: '600',
                      ...(reservation.status === 'Checked In'
                        ? { background: isDarkMode ? 'rgba(5, 150, 105, 0.3)' : 'rgba(209, 250, 229, 1)', color: isDarkMode ? '#6ee7b7' : '#065f46', borderColor: isDarkMode ? 'rgba(5, 150, 105, 0.5)' : 'rgba(167, 243, 208, 1)' }
                        : reservation.status === 'Checked Out'
                          ? { background: 'var(--am-select)', color: 'var(--am-text)', borderColor: 'transparent' }
                          : reservation.status === 'Reserved' || reservation.status === 'Confirmed'
                            ? { background: isDarkMode ? 'rgba(217, 119, 6, 0.3)' : 'rgba(254, 243, 199, 1)', color: isDarkMode ? '#fcd34d' : '#92400e', borderColor: isDarkMode ? 'rgba(217, 119, 6, 0.5)' : 'rgba(253, 224, 71, 1)' }
                            : { background: isDarkMode ? 'rgba(107, 114, 128, 0.3)' : 'rgba(243, 244, 246, 1)', color: isDarkMode ? '#d1d5db' : '#2C2C2E', borderColor: isDarkMode ? 'rgba(107, 114, 128, 0.5)' : 'rgba(209, 213, 219, 1)' })
                    }}>
                      {reservation.status}
                    </span>
                  </td>
                  <td data-label="Payment" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap' }}>
                    <div style={{ display: 'flex', flexDirection: 'column', gap: '0.25rem' }}>
                      <span style={{
                        padding: '0.125rem 0.5rem',
                        fontSize: 12,
                        borderRadius: '9999px',
                        border: '1px solid',
                        fontWeight: '600',
                        width: 'fit-content',
                        ...(reservation.payment_status === 'Paid'
                          ? { background: isDarkMode ? 'rgba(5, 150, 105, 0.3)' : 'rgba(209, 250, 229, 1)', color: isDarkMode ? '#6ee7b7' : '#065f46', borderColor: isDarkMode ? 'rgba(5, 150, 105, 0.5)' : 'rgba(167, 243, 208, 1)' }
                          : { background: isDarkMode ? 'rgba(217, 119, 6, 0.3)' : 'rgba(254, 243, 199, 1)', color: isDarkMode ? '#fcd34d' : '#92400e', borderColor: isDarkMode ? 'rgba(217, 119, 6, 0.5)' : 'rgba(253, 224, 71, 1)' })
                      }}>
                        {reservation.payment_status}
                      </span>
                      <span style={{ fontSize: 12, color: isDarkMode ? '#9ca3af' : '#6b7280' }}>
                        {reservation.payment_method}
                      </span>
                    </div>
                  </td>
                  <td data-label="Deposit" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap', fontSize: 14, color: isDarkMode ? '#d1d5db' : '#48484A' }}>{ghs(reservationMoney(reservation, { ...moneyRows, stayTypes: allStayTypes }).deposit)}</td>
                  <td data-label="Total" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap', fontSize: 14, color: isDarkMode ? '#d1d5db' : '#48484A' }}>{ghs(reservationMoney(reservation, { ...moneyRows, stayTypes: allStayTypes }).total)}</td>
                  <td data-label="Balance" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap', fontSize: 14, color: isDarkMode ? '#d1d5db' : '#48484A', fontWeight: 600 }}>{ghs(reservationMoney(reservation, { ...moneyRows, stayTypes: allStayTypes }).balance)}</td>
                  <td data-label="Actions" style={{ padding: '1rem 1.5rem', whiteSpace: 'nowrap' }} onClick={(e) => e.stopPropagation()}>
                    <RowActions
                      primary={(reservation.status === 'Reserved' || reservation.status === 'Confirmed') && can('reservations', 'edit')
                        ? { label: checkingInId === reservation.id ? 'Checking in…' : 'Check in', disabled: checkingInId !== null, onClick: () => handleCheckIn(reservation) }
                        : isGone(reservation.status) && heldAdvance(reservation.id) > 0
                          ? { label: 'Refund or keep deposit', onClick: () => openDepositSettlement(reservation.id, reservation) }
                          : { label: 'View', onClick: () => handleViewReservation(reservation) }}
                      items={[
                        { label: 'View details', icon: 'fa-eye', onClick: () => handleViewReservation(reservation) },
                        isGone(reservation.status) && moneyRows.advances.some((a) => String(a.reservation_id) === String(reservation.id))
                          ? { label: 'Deposits', icon: 'fa-hand-holding-dollar', onClick: () => openDepositSettlement(reservation.id, reservation) } : null,
                        can('reservations', 'edit') && !/^(checked|cancel|no[\s_-]*show)/i.test(reservation.status || '') ? { label: 'Take deposit', icon: 'fa-money-bill', onClick: () => setDepositFor(reservation) } : null,
                        can('reservations', 'edit') ? { label: 'Edit reservation', icon: 'fa-pen', onClick: () => handleEditReservation(reservation) } : null,
                        reservation.status === 'Cancelled'
                          ? (canDeleteCancelled && can('reservations', 'delete') ? { label: 'Delete permanently', icon: 'fa-trash', danger: true, onClick: () => handleDeleteCancelled(reservation) } : null)
                          : (can('reservations', 'edit') ? { label: 'Cancel reservation', icon: 'fa-ban', danger: true, onClick: () => handleCancelReservation(reservation.id) } : null),
                      ].filter(Boolean)}
                    />
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {settleDepositsFor && (
        <CancelledDepositsModal
          reservation={settleDepositsFor}
          dark={isDarkMode}
          onClose={() => setSettleDepositsFor(null)}
          onChanged={() => setMoneyTick((t) => t + 1)}
        />
      )}

      {depositFor && (
        <ReservationDepositModal
          reservation={depositFor}
          dark={isDarkMode}
          onClose={() => setDepositFor(null)}
          onSaved={(v) => { setMoneyTick((t) => t + 1); setToastMessage({ text: `Deposit of GH₵${v.toFixed(2)} recorded`, type: 'success' }); }}
        />
      )}

      {/* Modals */}
      <RoomAvailabilityModal
        isOpen={showRoomAvailabilityModal}
        onClose={() => setShowRoomAvailabilityModal(false)}
        rooms={rooms}
        isDarkMode={isDarkMode}
      />

      <CancellationModal
        isOpen={showCancellationModal}
        onClose={() => setShowCancellationModal(false)}
        reservations={reservations}
        onCancelReservation={handleCancelReservation}
        isDarkMode={isDarkMode}
      />

      <GroupBookingModal
        isOpen={showGroupBookingModal}
        onClose={() => setShowGroupBookingModal(false)}
        rooms={rooms}
        isDarkMode={isDarkMode}
      />

      <ReservationViewModal
        isOpen={showViewModal}
        onClose={() => setShowViewModal(false)}
        reservation={selectedReservation}
      />

      <ReservationEditModal
        isOpen={showEditModal}
        onClose={() => setShowEditModal(false)}
        reservation={selectedReservation}
        onUpdate={handleUpdateReservation}
        rooms={rooms}
      />

      {checkOutTarget && (
        <CheckoutSettlementModal
          roomId={checkOutTarget.room_id}
          onCancel={() => setCheckOutTarget(null)}
          onSettled={async () => {
            setCheckOutTarget(null);
            await refreshData(true);
            alert('Guest checked out successfully');
          }}
        />
      )}

      {/* Toast Message */}
      {toastMessage && (
        <Toast
          message={toastMessage.text}
          type={toastMessage.type}
          onClose={() => setToastMessage(null)}
        />
      )}
    </div>
  );
};

export default ReservationsList;
