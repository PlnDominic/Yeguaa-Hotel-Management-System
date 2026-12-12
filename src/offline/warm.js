// Visits every screen once in a hidden frame so its data and code are saved on the device while there is a connection.
// The service worker keeps the screens, the read cache keeps the data each screen asks for.
import { PAGES } from '../lib/pageCatalog';
import { setStatus } from './index';

const WARM_EVERY_MS = 12 * 60 * 60 * 1000;
const PAGE_WAIT_MS = 6000;
let running = false;

const keyFor = (uid) => `hms-warm-${uid}`;
export const isWarmFrame = () => typeof window !== 'undefined' && (window.self !== window.top || /[?&]warm=1\b/.test(window.location.search));

export const warmDue = (uid) => {
  try { return Date.now() - Number(localStorage.getItem(keyFor(uid)) || 0) > WARM_EVERY_MS; } catch (e) { return false; }
};

const visit = (path) => new Promise((resolve) => {
  const frame = document.createElement('iframe');
  frame.setAttribute('aria-hidden', 'true');
  frame.tabIndex = -1;
  frame.style.cssText = 'position:fixed;left:-9999px;top:0;width:1280px;height:800px;border:0;visibility:hidden;pointer-events:none';
  const done = () => { clearTimeout(t); frame.remove(); resolve(); };
  const t = setTimeout(done, PAGE_WAIT_MS * 2);
  frame.onload = () => setTimeout(done, PAGE_WAIT_MS);
  frame.src = `/${path}${path.includes('?') ? '&' : '?'}warm=1`;
  document.body.appendChild(frame);
});

/** Save every screen for offline use. Safe to call repeatedly; does nothing while offline or if already running. */
export const warmOffline = async (uid) => {
  if (running || typeof window === 'undefined' || isWarmFrame() || navigator.onLine === false) return;
  running = true;
  const paths = [...new Set(PAGES.flatMap((p) => p.paths).filter((x) => x !== null && x !== undefined))];
  try {
    for (let i = 0; i < paths.length; i += 1) {
      if (navigator.onLine === false) return;
      setStatus({ warming: { done: i, total: paths.length } });
      await visit(paths[i]);
    }
    try { localStorage.setItem(keyFor(uid), String(Date.now())); } catch (e) { /* ignore */ }
  } finally {
    running = false;
    setStatus({ warming: null });
  }
};
