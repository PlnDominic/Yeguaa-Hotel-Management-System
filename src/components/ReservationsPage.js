import React, { useEffect, useState, useMemo } from 'react';
import DashboardLayout from './PageShell';
import { useTheme } from '../context/ThemeContext';
import NewReservationModal from './NewReservationModal';
import ReservationsList from './ReservationsList';
import { useRoomReservation } from '../context/RoomReservationContext';
import usePermission from '../hooks/usePermission';
import FrontDeskEndOfDay from './FrontDeskEndOfDay';
import '../styles/Reservations.css'; // Import new styles

const ReservationsPage = () => {
  const { can } = usePermission();
  const { theme } = useTheme();
  const isDarkMode = theme === 'dark';
  const [isModalOpen, setIsModalOpen] = useState(false);
  const [tab, setTab] = useState(() => (typeof window !== 'undefined' && new URLSearchParams(window.location.search).get('tab') === 'eod' ? 'eod' : 'reservations'));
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
          <div className="am-seg mb-4" role="tablist" aria-label="Reservations sections">
            <button type="button" role="tab" aria-selected={tab === 'reservations'} className={`am-seg-btn${tab === 'reservations' ? ' is-on' : ''}`} onClick={() => setTab('reservations')}>Reservations</button>
            <button type="button" role="tab" aria-selected={tab === 'eod'} className={`am-seg-btn${tab === 'eod' ? ' is-on' : ''}`} onClick={() => setTab('eod')}>
              <i className="fas fa-moon" /> End of Day
            </button>
          </div>
          {tab === 'eod' && <FrontDeskEndOfDay />}
          {tab === 'reservations' && (<>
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
          </>)}
        </div>
      </div>

      <NewReservationModal isOpen={isModalOpen} onRequestClose={() => setIsModalOpen(false)} onAddReservation={handleAddReservation} />
    </DashboardLayout>
  );
};

export default React.memo(ReservationsPage);
