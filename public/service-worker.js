// Notifications-only service worker (offline caching from the original build is not ported yet).
const notificationDestinations = new Set([
  '/', '/billing', '/dashboard', '/inventory', '/reservations', '/restaurant',
  '/rooms', '/services', '/tasks', '/time-attendance',
]);

function safeNotificationDestination(value) {
  return notificationDestinations.has(value) ? value : '/';
}

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

self.addEventListener('message', (event) => {
  if (event.data && event.data.type === 'SKIP_WAITING') self.skipWaiting();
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
