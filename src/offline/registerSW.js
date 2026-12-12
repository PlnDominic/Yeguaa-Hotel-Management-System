import { setStatus } from './index';

let registration = null;

const watch = (reg) => {
  const flagIfWaiting = () => { if (reg.waiting && navigator.serviceWorker.controller) setStatus({ updateAvailable: true }); };
  flagIfWaiting();
  reg.addEventListener('updatefound', () => {
    const sw = reg.installing;
    if (sw) sw.addEventListener('statechange', () => { if (sw.state === 'installed') flagIfWaiting(); });
  });
};

// Download every screen for offline use once the app is idle, and only on a connection that can afford it.
// Runs once per browser tab session and per worker version.
const askForPrecache = (reg) => {
  const c = navigator.connection;
  if (c && (c.saveData || /(^|-)2g$/.test(c.effectiveType || ''))) return;
  const key = 'hms-precache-asked';
  if (sessionStorage.getItem(key)) return;
  const go = () => {
    const sw = reg.active || reg.waiting || reg.installing;
    if (!sw) return;
    sessionStorage.setItem(key, '1');
    sw.postMessage({ type: 'PRECACHE' });
  };
  setTimeout(() => ('requestIdleCallback' in window ? window.requestIdleCallback(go, { timeout: 8000 }) : go()), 6000);
};

export const registerServiceWorker = () => {
  if (typeof window === 'undefined' || !('serviceWorker' in navigator)) return;
  if (process.env.NODE_ENV !== 'production') return; // a caching worker makes `next dev` confusing
  const go = () => navigator.serviceWorker.register('/service-worker.js')
    .then((reg) => {
      registration = reg;
      watch(reg);
      askForPrecache(reg);
      setInterval(() => reg.update().catch(() => {}), 60 * 60 * 1000);
    })
    .catch((e) => console.warn('Service worker registration failed:', e));
  if (document.readyState === 'complete') go(); else window.addEventListener('load', go, { once: true });
  let reloading = false;
  navigator.serviceWorker.addEventListener('controllerchange', () => {
    if (reloading || !registration) return;
    reloading = true;
    window.location.reload();
  });
};

export const applyUpdate = () => {
  const waiting = registration && registration.waiting;
  if (waiting) waiting.postMessage({ type: 'SKIP_WAITING' });
  else window.location.reload();
};
