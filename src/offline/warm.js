// Background saving for offline use. Never opens pages or shows anything: the service worker keeps the screens,
// the read cache keeps the data each screen asked for.
import supabase from '../supabaseClient';

const WARM_EVERY_MS = 24 * 60 * 60 * 1000;
let running = false;

const keyFor = (uid) => `hms-warm-${uid}`;
export const isWarmFrame = () => typeof window !== 'undefined' && window.self !== window.top;

export const warmDue = (uid) => {
  try { return Date.now() - Number(localStorage.getItem(keyFor(uid)) || 0) > WARM_EVERY_MS; } catch (e) { return false; }
};

/**
 * Quietly save the app's screens and their code on this device while online. Nothing is opened, nothing is shown:
 * the service worker downloads every page in the background. Screens fill with data as they are visited.
 */
export const warmOffline = async (uid) => {
  if (running || typeof window === 'undefined' || isWarmFrame() || navigator.onLine === false) return;
  running = true;
  try {
    const reg = await navigator.serviceWorker?.ready;
    reg?.active?.postMessage({ type: 'PRECACHE' });
    try { localStorage.setItem(keyFor(uid), String(Date.now())); } catch (e) { /* ignore */ }
    await prefetchFolios();
  } catch (e) { /* best effort */ } finally {
    running = false;
  }
};

/**
 * Save the check-out bill of every occupied room, so a guest can be checked out with no connection.
 * (The server works the bill out again when the check-out is uploaded; this copy only lets the screen open.)
 */
export const prefetchFolios = async () => {
  if (typeof window === 'undefined' || isWarmFrame() || navigator.onLine === false) return;
  try {
    const { data: rooms } = await supabase.from('rooms').select('id').eq('status', 'Occupied').limit(300);
    for (const r of rooms || []) {
      if (navigator.onLine === false) return;
      await supabase.rpc('checkout_folio', { p_room: r.id });
    }
  } catch (e) { /* best effort */ }
};
