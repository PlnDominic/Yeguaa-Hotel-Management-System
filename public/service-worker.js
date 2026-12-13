// Yeguaa HMS service worker: (1) lets the app open and navigate with no connection, (2) push notifications.
//
// Only same-origin GET requests are cached. API routes (/api), Supabase and every non-GET request always
// go to the network: saved data and queued changes are handled in the page by src/offline, never here.
const VERSION = 'v2';
const SHELL_CACHE = `hms-shell-${VERSION}`;   // page HTML + RSC payloads
const ASSET_CACHE = `hms-assets-${VERSION}`;  // hashed JS/CSS/fonts and public images
const MAX_ASSET_ENTRIES = 1200;

// Every screen of the app, so each one opens offline after a single online visit to the site.
const PUBLIC_FILES = [
  '/hotel-hero.webp', '/hotel-wordmark.png', '/logo.jpg', '/logo192.png', '/logo512.png', '/apple-touch-icon.png',
  '/favicon.ico', '/manifest.json', '/grid.svg',
];
const PAGES = [
  '/', '/login', '/landing', '/dashboard', '/bookings', '/hr', '/reservations', '/billing', '/guests', '/guest-profiles',
  '/inventory', '/restaurant', '/kitchen', '/pool', '/pool-checkin', '/services', '/tasks', '/staff', '/time-attendance',
  '/reports', '/revenue', '/operations', '/communications', '/settings', '/profile', '/procurement', '/recipes',
  '/accounting', '/reconciliation', '/cash', '/controls', '/owner', '/request-access', '/forgot-password',
  '/reset-password', '/change-password', '/admin/access-control', '/manager/access-control',
];

const notificationDestinations = new Set([
  '/', '/billing', '/dashboard', '/inventory', '/reservations', '/restaurant',
  '/rooms', '/services', '/tasks', '/time-attendance',
]);

function safeNotificationDestination(value) {
  return notificationDestinations.has(value) ? value : '/';
}

// A new version waits until the user taps "Reload" in the app (SKIP_WAITING), so a deploy never swaps
// code under a half-finished form. The very first install activates immediately.
self.addEventListener('install', (event) => {
  // Install stays tiny so the first page load is not slowed down: the full download of every screen
  // starts later, when the app asks for it (message PRECACHE, sent once the user is signed in and idle).
  event.waitUntil((async () => {
    const cache = await caches.open(SHELL_CACHE);
    await Promise.all(['/', '/login', '/landing'].map((p) => cache.add(new Request(p, { credentials: 'same-origin' })).catch(() => {})));
    if (!self.registration.active) await self.skipWaiting();
  })());
});

// Saves every screen, its code and the public images, so each page opens offline.
let precaching = null;
const precacheEverything = () => {
  if (precaching) return precaching;
  precaching = (async () => {
    const cache = await caches.open(SHELL_CACHE);
    const assets = await caches.open(ASSET_CACHE);
    const wanted = new Set();
    await Promise.all(PAGES.map(async (p) => {
      try {
        const res = await fetch(new Request(p, { credentials: 'same-origin' }));
        if (!res.ok) return;
        await cache.put(p, res.clone());
        // Each page names the script/style/font files it needs (also inside its streamed payload): save them too,
        // so a page the user has never opened still works offline.
        const html = await res.text();
        for (const m of html.matchAll(/(?:\/_next\/)?(static\/(?:chunks|css|media)\/[A-Za-z0-9_\-./\[\]()%@~]+?\.(?:js|css|woff2?))/g)) wanted.add(`/_next/${m[1]}`);
      } catch (e) { /* offline during install: the page is picked up on a later visit */ }
    }));
    // Lazy page code is only named inside webpack's runtime (id -> hash maps), not in the page HTML: read it from there.
    const runtimeUrl = [...wanted].find((u) => /\/chunks\/webpack-[A-Za-z0-9]+\.js$/.test(u));
    if (runtimeUrl) {
      try {
        const rt = await (await fetch(runtimeUrl)).text();
        const js = /"static\/chunks\/"\+\(\(\{([^}]*)\}\)\[e\]\|\|e\)\+"\."\+\(\{([^}]*)\}\)\[e\]\+"\.js"/.exec(rt);
        if (js) {
          const names = new Map([...js[1].matchAll(/(\d+):"([^"]+)"/g)].map((m) => [m[1], m[2]]));
          for (const m of js[2].matchAll(/(\d+):"([^"]+)"/g)) wanted.add(`/_next/static/chunks/${names.get(m[1]) || m[1]}.${m[2]}.js`);
        }
        for (const m of rt.matchAll(/"(static\/chunks\/[^"]+\.js)"/g)) wanted.add(`/_next/${m[1]}`);
        const css = /"static\/css\/"\+\(\{([^}]*)\}\)\[e\]\+"\.css"/.exec(rt);
        if (css) for (const m of css[1].matchAll(/(\d+):"([^"]+)"/g)) wanted.add(`/_next/static/css/${m[2]}.css`);
      } catch (e) { /* fall back to files saved as pages are visited */ }
    }
    PUBLIC_FILES.forEach((u) => wanted.add(u));
    const list = [...wanted];
    for (let i = 0; i < list.length; i += 12) {
      await Promise.all(list.slice(i, i + 12).map((u) => assets.match(u).then((hit) => (hit ? null : assets.add(u))).catch(() => {})));
    }
  })().finally(() => { precaching = null; });
  return precaching;
};

self.addEventListener('activate', (event) => event.waitUntil((async () => {
  const keep = new Set([SHELL_CACHE, ASSET_CACHE]);
  await Promise.all((await caches.keys()).filter((k) => k.startsWith('hms-') && !keep.has(k)).map((k) => caches.delete(k)));
  await self.clients.claim();
})()));

const trim = async (cacheName, max) => {
  const cache = await caches.open(cacheName);
  const keys = await cache.keys();
  for (let i = 0; i < keys.length - max; i += 1) await cache.delete(keys[i]);
};

const networkFirst = async (request, cacheName, timeoutMs, fallbackUrl) => {
  const cache = await caches.open(cacheName);
  try {
    const res = await Promise.race([
      fetch(request),
      new Promise((_, reject) => setTimeout(() => reject(new Error('timeout')), timeoutMs)),
    ]);
    if (res && res.ok) cache.put(request, res.clone());
    return res;
  } catch (e) {
    const hit = await cache.match(request, { ignoreSearch: request.mode === 'navigate' });
    if (hit) return hit;
    if (fallbackUrl) { const fb = await cache.match(fallbackUrl); if (fb) return fb; }
    throw e;
  }
};

const cacheFirst = async (request) => {
  const cache = await caches.open(ASSET_CACHE);
  const hit = await cache.match(request);
  if (hit) return hit;
  const res = await fetch(request);
  if (res && res.ok) { cache.put(request, res.clone()); trim(ASSET_CACHE, MAX_ASSET_ENTRIES); }
  return res;
};

const staleWhileRevalidate = async (request) => {
  const cache = await caches.open(ASSET_CACHE);
  const hit = await cache.match(request);
  const refresh = fetch(request).then((res) => { if (res && res.ok) cache.put(request, res.clone()); return res; }).catch(() => hit);
  return hit || refresh;
};

self.addEventListener('fetch', (event) => {
  const { request } = event;
  if (request.method !== 'GET') return;
  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;
  if (url.pathname.startsWith('/api/') || url.pathname === '/service-worker.js') return;

  // Page loads: fresh when the network answers, the saved page when it does not.
  if (request.mode === 'navigate') {
    event.respondWith(networkFirst(request, SHELL_CACHE, 4000, '/'));
    return;
  }
  // Next.js client-side navigation payloads.
  if (url.searchParams.has('_rsc') || request.headers.get('RSC')) {
    event.respondWith(networkFirst(request, SHELL_CACHE, 4000));
    return;
  }
  // Hashed build files never change, so the saved copy is always right.
  if (url.pathname.startsWith('/_next/static/')) { event.respondWith(cacheFirst(request)); return; }
  // Logos, icons, manifest.
  if (/\.(png|jpe?g|webp|svg|ico|gif|woff2?|json)$/i.test(url.pathname)) event.respondWith(staleWhileRevalidate(request));
});

self.addEventListener('message', (event) => {
  if (event.data && event.data.type === 'SKIP_WAITING') self.skipWaiting();
  if (event.data && event.data.type === 'PRECACHE') event.waitUntil(precacheEverything());
  if (event.data && event.data.type === 'SHOW_NOTIFICATION') {
    const { title, options = {} } = event.data;
    self.registration.showNotification(title, {
      ...options,
      icon: options.icon || '/logo192.png',
      badge: options.badge || '/logo192.png',
      data: { ...options.data, url: safeNotificationDestination(options.data?.url) },
    });
  }
});

self.addEventListener('push', (event) => {
  let n = { title: 'Yeguaa HMS', body: 'You have a new notification', tag: 'default', requireInteraction: false, data: { url: '/' } };
  if (event.data) {
    try {
      const d = event.data.json();
      n = { ...n, ...d, data: { ...d.data, url: safeNotificationDestination(d.url ?? d.data?.url) } };
    } catch (e) { console.error('[Service Worker] Error parsing push data:', e); }
  }
  event.waitUntil(self.registration.showNotification(n.title, {
    body: n.body,
    icon: n.icon || '/logo192.png',
    badge: n.badge || '/logo192.png',
    vibrate: n.vibrate || [200, 100, 200],
    tag: n.tag,
    requireInteraction: !!n.requireInteraction,
    data: n.data,
    actions: n.actions || [],
  }));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const path = safeNotificationDestination(event.notification.data?.url);
  const urlToOpen = new URL(path, self.location.origin).href;
  event.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((wins) => {
    for (const c of wins) if (c.url === urlToOpen && 'focus' in c) return c.focus();
    return self.clients.openWindow ? self.clients.openWindow(urlToOpen) : undefined;
  }));
});
