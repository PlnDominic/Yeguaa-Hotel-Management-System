'use client';
import { useEffect, useState } from 'react';
export default function useOfflineStatus() {
  const [online, setOnline] = useState(true);
  useEffect(() => {
    const sync = () => setOnline(navigator.onLine);
    sync();
    window.addEventListener('online', sync); window.addEventListener('offline', sync);
    return () => { window.removeEventListener('online', sync); window.removeEventListener('offline', sync); };
  }, []);
  return { online, forcedOffline: false, queued: 0, syncing: false, needsAttention: 0 };
}
