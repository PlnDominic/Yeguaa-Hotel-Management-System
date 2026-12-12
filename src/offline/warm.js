// Opens every screen once, one after another, so its data and code are saved on the device while there is a connection.
// (Not done in hidden frames: the app's security headers forbid framing, on purpose.)
// The service worker keeps the screens, the read cache keeps the data each screen asks for.
import { PAGES } from '../lib/pageCatalog';
import { setStatus } from './index';
import supabase from '../supabaseClient';

const WARM_EVERY_MS = 24 * 60 * 60 * 1000;
const PAGE_WAIT_MS = 3500;
let running = false;

const keyFor = (uid) => `hms-warm-${uid}`;
export const isWarmFrame = () => typeof window !== 'undefined' && window.self !== window.top;

export const warmDue = (uid) => {
  try { return Date.now() - Number(localStorage.getItem(keyFor(uid)) || 0) > WARM_EVERY_MS; } catch (e) { return false; }
};

/**
 * Save every screen for offline use by opening each one in turn (navigate is the router's function), then return to
 * where the person was. Does nothing while offline or if already running.
 */
export const warmOffline = async (uid, navigate, returnTo) => {
  if (running || typeof window === 'undefined' || isWarmFrame() || navigator.onLine === false) return;
  running = true;
  const paths = [...new Set(PAGES.flatMap((p) => p.paths).filter((x) => x !== null && x !== undefined && x !== ''))];
  try {
    for (let i = 0; i < paths.length; i += 1) {
      if (navigator.onLine === false) return;
      setStatus({ warming: { done: i, total: paths.length } });
      navigate(`/${paths[i]}`);
      await new Promise((r) => setTimeout(r, PAGE_WAIT_MS));
    }
    try { localStorage.setItem(keyFor(uid), String(Date.now())); } catch (e) { /* ignore */ }
    await prefetchFolios();
  } finally {
    running = false;
    setStatus({ warming: null });
    navigate(returnTo || '/dashboard');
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
