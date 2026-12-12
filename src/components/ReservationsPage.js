import React, { useEffect, useState, useMemo } from 'react';
import DashboardLayout from './DashboardLayout';
import { useTheme } from '../context/ThemeContext';
import NewReservationModal from './NewReservationModal';
import ReservationsList from './ReservationsList';
import { useRoomReservation } from '../context/RoomReservationContext';
import usePermission from '../hooks/usePermission';
import '../styles/Reservations.css'; // Import new styles

const ReservationsPage = () => {
  const { can } = usePermission();
  const { theme } = useTheme();
  const isDarkMode = theme === 'dark';
  const [isModalOpen, setIsModalOpen] = useState(false);
  const { refreshData } = useRoomReservation();

  const handleAddReservation = (newReservation) => {
    refreshData(); // Refresh data after adding a new reservation
  };

  // Use a ref to avoid unnecessary refreshes
  const hasInitiallyLoaded = React.useRef(false);

  useEffect(() => {
    // Fetch reservations only once when component mounts
    if (!hasInitiallyLoaded.current) {
      refreshData();
      hasInitiallyLoaded.current = true;
    }
  }, [refreshData]);

  return (
    <DashboardLayout title="Reservations" activeLink="Reservations">
      <div className="reservations-backdrop h-full">
        <div className="reservations-glass-panel">
          <div className="reservations-header">
            {can('reservations', 'create') && (
<button
              className="new-reservation-button"
              onClick={() => setIsModalOpen(true)}
            >
              <div className="button-glow"></div>
              <i className="fas fa-plus-circle"></i>
              <span>New Reservation</span>
            </button>
)}
          </div>

          <div className="reservations-list-container">
            <ReservationsList key="reservation-list" />
          </div>
        </div>
      </div>

      <NewReservationModal isOpen={isModalOpen} onRequestClose={() => setIsModalOpen(false)} onAddReservation={handleAddReservation} />
    </DashboardLayout>
  );
};

export default React.memo(ReservationsPage);
