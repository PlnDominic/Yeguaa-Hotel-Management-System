// Invoice arithmetic kept out of the screens so it can be tested. Amounts are rounded to whole pesewas (cents).
const toCents = (n) => Math.round((Number(n) || 0) * 100) / 100;

/** Whole nights between two dates; 0 when either is missing (a same-day stay is 0 nights). */
const calculateNights = (startDate, endDate) => {
  if (!startDate || !endDate) return 0;
  // Calendar nights (Ghana time is UTC): Monday to Thursday is 3, whatever the hours.
  const day = (v) => Math.floor(new Date(v).getTime() / (1000 * 60 * 60 * 24));
  return Math.abs(day(endDate) - day(startDate));
};

/** Sum of item prices; a missing or non-numeric price counts as 0. */
const sumServiceItems = (items = []) => toCents(items.reduce((total, item) => total + (parseFloat(item.price) || 0), 0));

const roomTotal = (rate, nights) => toCents((parseFloat(rate) || 0) * nights);

module.exports = { calculateNights, sumServiceItems, roomTotal, toCents };
