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

export const registerServiceWorker = () => {
  if (typeof window === 'undefined' || !('serviceWorker' in navigator)) return;
  if (process.env.NODE_ENV !== 'production') return; // a caching worker makes `next dev` confusing
  const go = () => navigator.serviceWorker.register('/service-worker.js')
    .then((reg) => {
      registration = reg;
      watch(reg);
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
