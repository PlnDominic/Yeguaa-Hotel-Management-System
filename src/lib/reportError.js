// Sends browser errors to /api/client-errors (deduplicated, capped per page load). Never throws.
const seen = new Set();
let sent = 0;

export function reportError(err, source = 'window') {
  try {
    if (typeof window === 'undefined' || sent >= 10) return;
    const message = (err && err.message) || String(err);
    if (/ResizeObserver loop|Script error/i.test(message)) return;
    const key = source + message;
    if (seen.has(key)) return;
    seen.add(key);
    sent += 1;
    const body = JSON.stringify({ message, stack: err && err.stack, url: location.pathname, source });
    if (navigator.sendBeacon) navigator.sendBeacon('/api/client-errors', new Blob([body], { type: 'application/json' }));
    else fetch('/api/client-errors', { method: 'POST', body, keepalive: true, headers: { 'content-type': 'application/json' } });
  } catch { /* reporting must never break the app */ }
}

export function installErrorReporting() {
  if (typeof window === 'undefined' || window.__hmsErrors) return;
  window.__hmsErrors = true;
  window.addEventListener('error', (e) => reportError(e.error || e.message, 'window'));
  window.addEventListener('unhandledrejection', (e) => reportError(e.reason, 'promise'));
}
