'use client';
import React, { useEffect, useState } from 'react';
import { Toaster } from 'react-hot-toast';
import SplashScreen from './SplashScreen';
import SyncStatus from './SyncStatus';
import ErrorBoundary from './ErrorBoundary';
import { UserProvider } from '../context/UserContext';
import { ThemeProvider } from '../context/ThemeContext';
import { RoomReservationProvider } from '../context/RoomReservationContext';
import { ModalProvider } from '../context/ModalContext';
import { GuestProvider } from '../context/GuestContext';
import { RoomProvider } from '../context/RoomContext';
import { ReservationProvider } from '../context/ReservationContext';
import { StaffProvider } from '../context/StaffContext';
import { InventoryProvider } from '../context/InventoryContext';
import { RestaurantProvider } from '../context/RestaurantContext';
import { NotificationProvider } from '../context/NotificationContext';

// Same provider nesting as the original App.js.
export default function AppProviders({ children }) {
  const [showSplash, setShowSplash] = useState(false);

  useEffect(() => {
    if (!sessionStorage.getItem('hasSeenSplash')) setShowSplash(true);
  }, []);

  const handleSplashComplete = () => {
    setShowSplash(false);
    sessionStorage.setItem('hasSeenSplash', 'true');
  };

  return (
    <ErrorBoundary>
      {showSplash && <SplashScreen onComplete={handleSplashComplete} />}
      <ThemeProvider>
        <UserProvider>
          <NotificationProvider>
            <RoomReservationProvider>
              <RoomProvider>
                <ReservationProvider>
                  <ModalProvider>
                    <GuestProvider>
                      <StaffProvider>
                        <InventoryProvider>
                          <RestaurantProvider>
                            {children}
                            <SyncStatus />
                            <Toaster position="top-right" toastOptions={{
                              style: { background: '#333', color: '#fff' },
                              success: { duration: 3000, style: { background: 'green' } },
                              error: { duration: 4000, style: { background: 'red' } },
                            }} />
                          </RestaurantProvider>
                        </InventoryProvider>
                      </StaffProvider>
                    </GuestProvider>
                  </ModalProvider>
                </ReservationProvider>
              </RoomProvider>
            </RoomReservationProvider>
          </NotificationProvider>
        </UserProvider>
      </ThemeProvider>
    </ErrorBoundary>
  );
}
