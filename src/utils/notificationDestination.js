const destinations = new Set([
  '/', '/billing', '/dashboard', '/inventory', '/reservations', '/restaurant',
  '/rooms', '/services', '/tasks', '/time-attendance',
]);

export function notificationDestination(value) {
  return destinations.has(value) ? value : null;
}
