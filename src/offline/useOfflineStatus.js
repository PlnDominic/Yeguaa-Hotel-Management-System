'use client';
import { useEffect, useState } from 'react';
import { getSnapshot, subscribe } from './index';

export default function useOfflineStatus() {
  const [online, setOnline] = useState(true);
  const [snap, setSnap] = useState(getSnapshot);
  useEffect(() => {
    const sync = () => setOnline(navigator.onLine);
    sync();
    window.addEventListener('online', sync);
    window.addEventListener('offline', sync);
    const unsub = subscribe(setSnap);
    setSnap(getSnapshot());
    return () => { window.removeEventListener('online', sync); window.removeEventListener('offline', sync); unsub(); };
  }, []);
  return { online, forcedOffline: false, ...snap };
}
