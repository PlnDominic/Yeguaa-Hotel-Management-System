-- =====================================================================================
-- Food orders did not show on the Kitchen page.
-- The Kitchen page only lists lines whose menu item is set to "Kitchen" (station = 'kitchen'). Every menu item starts on "Bar",
-- so food that was never switched was treated as served at once and went straight to Delivered.
-- This moves the menu items in food categories (Breakfast, Main Course, Starters, Desserts, Grills ...) to the Kitchen.
-- Drinks and anything unclear stay on the Bar. Change a single item any time from Restaurant -> Menu -> Edit -> Served from.
-- Orders already sold are not touched. Safe to run more than once.
-- =====================================================================================

WITH food AS (
  SELECT m.id
  FROM public.restaurant_menu_items m
  JOIN public.restaurant_categories c ON c.id = m.category_id
  WHERE m.station = 'bar'
    AND c.name ~* '\y(foods?|meals?|breakfast|brunch|lunch|dinner|supper|starters?|appetizers?|appetisers?|mains?|entrees?|sides?|desserts?|snacks?|soups?|salads?|grills?|bbq|barbecue|rice|pasta|pizzas?|burgers?|sandwich(es)?|wraps?|chicken|fish|seafood|beef|pork|goat|steaks?|local|continental|african|ghanaian|kitchen|dishes|platters?|noodles?|stews?|fries|pastr(y|ies)|bakery|buffet|chinese|indian|italian)\y'
    AND c.name !~* '\y(drinks?|beers?|wines?|spirits?|liquors?|cocktails?|beverages?|juices?|sodas?|water|soft|minerals?|champagne|whisk(e)?y|vodka|gin|rum|brandy|cognac|tequila|liqueurs?|ciders?|stouts?|lagers?|energy|malt|tea|coffee|smoothies?|shots?|mixers?|alcohol)\y'
)
UPDATE public.restaurant_menu_items m SET station = 'kitchen' FROM food WHERE m.id = food.id;

-- What each category is now served from (check this after running: a food category still on "bar" needs its items switched by hand).
SELECT coalesce(c.name, '(no category)') AS category, m.station, count(*) AS menu_items
FROM public.restaurant_menu_items m LEFT JOIN public.restaurant_categories c ON c.id = m.category_id
GROUP BY 1, 2 ORDER BY 1, 2;
