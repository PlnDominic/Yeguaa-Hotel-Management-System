'use client';
import { installErrorReporting } from '@/lib/reportError';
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
import { isSupabaseConfigured } from '../supabaseClient';
import { preloadAllPages } from '../lib/preloadPages';
import { startOffline } from '../offline';
import { registerServiceWorker } from '../offline/registerSW';
import NavigationMarker from './NavigationMarker';

// Same provider nesting as the original App.js.
function ConfigError() {
  useEffect(() => { document.documentElement.classList.add('hms-ready'); }, []);
  return (
    <div style={{ minHeight: '100vh', display: 'flex', alignItems: 'center', justifyContent: 'center', background: '#fff', color: '#1C1C1E', fontFamily: 'system-ui, sans-serif', padding: '2rem' }}>
      <div style={{ maxWidth: 520 }}>
        <h1 style={{ color: '#FA243C', fontSize: 20, marginBottom: '0.75rem' }}>Setup incomplete</h1>
        <p style={{ marginBottom: '0.75rem' }}>
          This deployment has no database connection. Set <code>NEXT_PUBLIC_SUPABASE_URL</code> and{' '}
          <code>NEXT_PUBLIC_SUPABASE_ANON_KEY</code> in the hosting environment, then redeploy
          (these values are read at build time).
        </p>
      </div>
    </div>
  );
}

function ConfiguredProviders({ children }) {
  const [showSplash, setShowSplash] = useState(false);

  useEffect(() => {
    if (!sessionStorage.getItem('hasSeenSplash')) setShowSplash(true);
    preloadAllPages();
    document.documentElement.classList.add('hms-ready');
    startOffline(); installErrorReporting();
    registerServiceWorker();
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
                            <NavigationMarker />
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

export default function AppProviders({ children }) {
  if (process.env.NODE_ENV === 'production' && !isSupabaseConfigured) return <ConfigError />;
  return <ConfiguredProviders>{children}</ConfiguredProviders>;
}
