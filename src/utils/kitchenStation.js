// Menu items are served from the bar (handed over at once) or the kitchen (cooked, shown on the Kitchen page).
// A category name tells us which one is likely, so a new food item is not left on "Bar" by mistake.
const DRINK = /\b(drinks?|beers?|wines?|spirits?|liquors?|cocktails?|beverages?|juices?|sodas?|water|soft|minerals?|champagne|whisk(e)?y|vodka|gin|rum|brandy|cognac|tequila|liqueurs?|ciders?|stouts?|lagers?|energy|malt|tea|coffee|smoothies?|shots?|mixers?|alcohol)\b/i;
const FOOD = /\b(foods?|meals?|breakfast|brunch|lunch|dinner|supper|starters?|appetizers?|appetisers?|mains?|entrees?|sides?|desserts?|snacks?|soups?|salads?|grills?|bbq|barbecue|rice|pasta|pizzas?|burgers?|sandwich(es)?|wraps?|chicken|fish|seafood|beef|pork|goat|steaks?|local|continental|african|ghanaian|kitchen|dishes|platters?|noodles?|stews?|fries|pastr(y|ies)|bakery|buffet|chinese|indian|italian)\b/i;

export const looksLikeFood = (categoryName) => {
  const name = String(categoryName || '').trim();
  if (!name) return false;
  // "Food & Drinks" is ambiguous: leave it on the bar and let the person choose.
  return FOOD.test(name) && !DRINK.test(name);
};

// 'kitchen' for a food category, otherwise 'bar'.
export const stationForCategory = (categoryName) => (looksLikeFood(categoryName) ? 'kitchen' : 'bar');
