// Which meal a sale belongs to, from the hour it was rung up (Accra time, no daylight saving).
// Change the hours here and every report follows. Times are the hour the meal STARTS, 24h clock.
//   Breakfast 05:00 - 11:59, Lunch 12:00 - 16:59, Dinner 17:00 - 04:59 (late night still counts as the evening before).
export const MEAL_PERIODS = [
  { key: 'breakfast', label: 'Breakfast', from: 5, to: 12, hours: '5am – 12pm' },
  { key: 'lunch', label: 'Lunch', from: 12, to: 17, hours: '12pm – 5pm' },
  { key: 'dinner', label: 'Dinner', from: 17, to: 5, hours: '5pm – 5am' },
];

const hourFmt = new Intl.DateTimeFormat('en-GB', { hour: '2-digit', hourCycle: 'h23', timeZone: 'Africa/Accra' });

/** 'breakfast' | 'lunch' | 'dinner' for an ISO timestamp, or null when there is no usable time. */
export const mealOf = (timestamp) => {
  const t = timestamp ? new Date(timestamp) : null;
  if (!t || Number.isNaN(t.getTime())) return null;
  const h = Number(hourFmt.format(t));
  const hit = MEAL_PERIODS.find((p) => (p.from < p.to ? h >= p.from && h < p.to : h >= p.from || h < p.to));
  return hit ? hit.key : null;
};

export const mealLabel = (key) => MEAL_PERIODS.find((p) => p.key === key)?.label || '';

/** Sales per meal for a list of orders ({ at | created_at, total | total_amount, status }); cancelled orders are left out. */
export const mealTotals = (orders = []) => MEAL_PERIODS.map((p) => {
  const mine = orders.filter((o) => o && o.status !== 'cancelled' && mealOf(o.at || o.created_at) === p.key);
  return { ...p, orders: mine.length, amount: mine.reduce((s, o) => s + (Number(o.total ?? o.total_amount) || 0), 0) };
});
