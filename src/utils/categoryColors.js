// Pale, distinct colour per menu category. Colours follow the order categories were created, so a category keeps its
// colour when others are added; the golden-angle spacing keeps any number of categories visibly different.
const GOLDEN_ANGLE = 137.508;
const NEUTRAL = { hue: 220, sat: 8 };

export function categoryHues(categories = []) {
  const ordered = [...categories].sort((a, b) =>
    String(a.created_at || '').localeCompare(String(b.created_at || '')) || String(a.id).localeCompare(String(b.id)));
  const map = new Map();
  ordered.forEach((c, i) => map.set(c.id, { hue: Math.round((i * GOLDEN_ANGLE + 205) % 360), sat: 70 }));
  return map;
}

// Inline-style colours for one category in light or dark mode.
export function categoryTone(hues, categoryId, dark) {
  const { hue, sat } = hues.get(categoryId) || NEUTRAL;
  return dark
    ? { bg: `hsla(${hue}, ${sat}%, 55%, 0.14)`, border: `hsla(${hue}, ${sat}%, 60%, 0.32)`, accent: `hsl(${hue}, ${sat}%, 68%)` }
    : { bg: `hsl(${hue}, ${Math.min(sat + 15, 90)}%, 96%)`, border: `hsl(${hue}, ${sat - 10}%, 86%)`, accent: `hsl(${hue}, ${sat - 15}%, 42%)` };
}
