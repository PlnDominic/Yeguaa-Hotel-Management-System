-- Restaurant menu and bar/beverage price list (from the printed "Menu Sales Log" and "Beverage Sales & Inventory Record").
-- 30 food items + 63 beverages = 93 menu items, prices in GHS. The 63 beverages are also added to inventory (section 3).
--
-- Safe to run more than once: categories and items that already exist (matched by name, ignoring case) are skipped,
-- so existing prices and stock links are never overwritten. To change a price later, edit it in the app (managers only).
-- Run in the Supabase SQL editor (runs as the database owner, so row-level security and the price guard do not interfere).

BEGIN;

-- 1. Categories
INSERT INTO public.restaurant_categories (name)
SELECT v.name
FROM (VALUES
    ('Rice Dishes'),
    ('Other Mains'),
    ('Pizza'),
    ('Banku'),
    ('Fufu & Soup'),
    ('Spirits & Liqueurs'),
    ('Herbal Bitters (Torts)'),
    ('Energy Drinks'),
    ('Malt Drinks'),
    ('Soft Drinks'),
    ('Wine & Champagne'),
    ('Beer')
) AS v(name)
WHERE NOT EXISTS (
  SELECT 1 FROM public.restaurant_categories c WHERE lower(c.name) = lower(v.name)
);

-- 2. Menu items
INSERT INTO public.restaurant_menu_items (name, price, category_id, is_available)
SELECT v.item, v.price, c.id, TRUE
FROM (VALUES
    ('Rice Dishes', 'Jollof & Chicken', 80.00),
    ('Rice Dishes', 'Jollof & Fish', 100.00),
    ('Rice Dishes', 'Jollof & Tilapia', 150.00),
    ('Rice Dishes', 'Jollof & Egg', 70.00),
    ('Rice Dishes', 'Jollof Only', 40.00),
    ('Other Mains', 'Tilapia Only', 120.00),
    ('Rice Dishes', 'Fried Rice & Chicken', 80.00),
    ('Rice Dishes', 'Fried Rice & Tilapia', 150.00),
    ('Rice Dishes', 'Fried Rice & Fish', 100.00),
    ('Rice Dishes', 'Fried Rice & Egg', 70.00),
    ('Rice Dishes', 'Fried Rice Only', 40.00),
    ('Rice Dishes', 'Assorted Jollof Rice', 150.00),
    ('Rice Dishes', 'Assorted Fried Rice', 150.00),
    ('Other Mains', 'Chicken Only', 40.00),
    ('Pizza', 'Chicken Pizza', 120.00),
    ('Pizza', 'All Season Pizza', 150.00),
    ('Pizza', 'Beef Pizza', 120.00),
    ('Banku', 'Banku & Fish', 100.00),
    ('Banku', 'Banku & Tilapia', 150.00),
    ('Banku', 'Banku & Chicken', 80.00),
    ('Banku', 'Banku Only', 10.00),
    ('Fufu & Soup', 'Fufu & Light Soup', 100.00),
    ('Fufu & Soup', 'Fufu & Tilapia', 150.00),
    ('Fufu & Soup', 'Fufu Only', 40.00),
    ('Fufu & Soup', 'Soup Only', 50.00),
    ('Rice Dishes', 'Rice & Palava Sauce', 150.00),
    ('Rice Dishes', 'Rice & Soup', 100.00),
    ('Other Mains', 'Potato & Tilapia', 150.00),
    ('Other Mains', 'Potato & Chicken', 80.00),
    ('Banku', 'Banku & Soup', 80.00),
    ('Spirits & Liqueurs', 'Alvaro', 20.00),
    ('Herbal Bitters (Torts)', 'Amuzu (Torts)', 7.00),
    ('Herbal Bitters (Torts)', 'Alomo (Torts)', 7.00),
    ('Energy Drinks', 'Awake', 10.00),
    ('Energy Drinks', 'Afrik Bull', 15.00),
    ('Malt Drinks', 'Bottled Malt', 20.00),
    ('Soft Drinks', 'Big Coke', 50.00),
    ('Soft Drinks', 'Big Fanta', 50.00),
    ('Spirits & Liqueurs', 'Big Red Label', 50.00),
    ('Spirits & Liqueurs', 'Big Black Label', 50.00),
    ('Spirits & Liqueurs', 'Blue Jeans', 30.00),
    ('Wine & Champagne', 'Ceres', 70.00),
    ('Beer', 'Club', 30.00),
    ('Wine & Champagne', 'Champagne', 200.00),
    ('Spirits & Liqueurs', 'Captain', 25.00),
    ('Malt Drinks', 'Canned Malt', 25.00),
    ('Soft Drinks', 'Canned Coke', 20.00),
    ('Soft Drinks', 'Canned Fanta', 20.00),
    ('Beer', 'Bullet', 30.00),
    ('Spirits & Liqueurs', 'Baileys', 600.00),
    ('Wine & Champagne', 'Don Simon', 60.00),
    ('Herbal Bitters (Torts)', 'Eden Yuan', 7.00),
    ('Beer', 'Freedom', 20.00),
    ('Beer', 'Gulder', 30.00),
    ('Beer', 'Guinness', 25.00),
    ('Beer', 'Hunter', 30.00),
    ('Beer', 'Eagle', 20.00),
    ('Beer', 'Heineken', 30.00),
    ('Herbal Bitters (Torts)', 'Herbal (Torts)', 7.00),
    ('Soft Drinks', 'Hollandia', 50.00),
    ('Spirits & Liqueurs', 'Jagermeister', 30.00),
    ('Spirits & Liqueurs', 'Kiss', 40.00),
    ('Herbal Bitters (Torts)', 'Lime (Torts)', 7.00),
    ('Herbal Bitters (Torts)', 'Lawson (Torts)', 7.00),
    ('Herbal Bitters (Torts)', 'Mandiago (Torts)', 7.00),
    ('Beer', 'Mini Club', 20.00),
    ('Wine & Champagne', 'Nederburg', 400.00),
    ('Herbal Bitters (Torts)', 'Origin Bitters (Torts)', 7.00),
    ('Beer', 'Origin Beer', 30.00),
    ('Beer', 'Panache', 20.00),
    ('Malt Drinks', 'Plastic Malt', 15.00),
    ('Beer', 'Rox', 30.00),
    ('Soft Drinks', 'Sprite', 20.00),
    ('Beer', 'Star', 30.00),
    ('Beer', 'Savanna', 30.00),
    ('Herbal Bitters (Torts)', 'Strawberry (Torts)', 7.00),
    ('Spirits & Liqueurs', 'Small - Red Label', 200.00),
    ('Spirits & Liqueurs', 'Small - Black Label', 200.00),
    ('Beer', 'Smirnoff Ice', 30.00),
    ('Spirits & Liqueurs', 'Smirnoff Vodka', 25.00),
    ('Beer', 'Shandy Small', 20.00),
    ('Beer', 'Shandy Big', 30.00),
    ('Soft Drinks', 'Vody', 30.00),
    ('Soft Drinks', 'Voltic', 15.00),
    ('Soft Drinks', 'Vitamilk', 25.00),
    ('Wine & Champagne', 'Welch', 200.00),
    ('Spirits & Liqueurs', '8PM Small', 25.00),
    ('Spirits & Liqueurs', '8PM Medium', 50.00),
    ('Spirits & Liqueurs', '8PM Large', 200.00),
    ('Herbal Bitters (Torts)', 'Obuase (Torts)', 7.00),
    ('Spirits & Liqueurs', '4th Street', 200.00),
    ('Spirits & Liqueurs', 'Black & White Small', 120.00),
    ('Spirits & Liqueurs', 'Black & White (Torts)', 25.00)
) AS v(category, item, price)
JOIN LATERAL (
  SELECT id FROM public.restaurant_categories
  WHERE lower(name) = lower(v.category) ORDER BY created_at LIMIT 1
) c ON TRUE
WHERE NOT EXISTS (
  SELECT 1 FROM public.restaurant_menu_items m WHERE lower(m.name) = lower(v.item)
);

COMMIT;

-- Check: should list 93 items across the categories above (more if you already had other items).
-- SELECT c.name AS category, count(*) AS items
-- FROM public.restaurant_menu_items m JOIN public.restaurant_categories c ON c.id = m.category_id
-- GROUP BY c.name ORDER BY c.name;

-- ---------------------------------------------------------------------------------------------------------------------
-- 3. Inventory: every beverage also becomes a stock item (63 items), so bar stock can be received, counted and tracked.
--    Opening stock and cost are left at 0: enter real quantities through Inventory (purchase / stock count), because
--    the system only lets stock change through recorded movements. Food dishes are NOT added here: they are cooked from
--    ingredients, so link them through Recipes instead.
-- ---------------------------------------------------------------------------------------------------------------------
BEGIN;

INSERT INTO public.inventory_categories (name, description)
SELECT 'Beverages', 'Bar and restaurant drinks'
WHERE NOT EXISTS (SELECT 1 FROM public.inventory_categories WHERE lower(name) = 'beverages');

INSERT INTO public.inventory_items
  (name, category_id, unit_of_measure, minimum_stock, reorder_point, current_stock, unit_cost, selling_price, is_for_sale)
SELECT v.item,
       (SELECT id FROM public.inventory_categories WHERE lower(name) = 'beverages' ORDER BY created_at LIMIT 1),
       'unit', 0, 0, 0, 0, v.price, TRUE
FROM (VALUES
    ('Alvaro', 20.00),
    ('Amuzu (Torts)', 7.00),
    ('Alomo (Torts)', 7.00),
    ('Awake', 10.00),
    ('Afrik Bull', 15.00),
    ('Bottled Malt', 20.00),
    ('Big Coke', 50.00),
    ('Big Fanta', 50.00),
    ('Big Red Label', 50.00),
    ('Big Black Label', 50.00),
    ('Blue Jeans', 30.00),
    ('Ceres', 70.00),
    ('Club', 30.00),
    ('Champagne', 200.00),
    ('Captain', 25.00),
    ('Canned Malt', 25.00),
    ('Canned Coke', 20.00),
    ('Canned Fanta', 20.00),
    ('Bullet', 30.00),
    ('Baileys', 600.00),
    ('Don Simon', 60.00),
    ('Eden Yuan', 7.00),
    ('Freedom', 20.00),
    ('Gulder', 30.00),
    ('Guinness', 25.00),
    ('Hunter', 30.00),
    ('Eagle', 20.00),
    ('Heineken', 30.00),
    ('Herbal (Torts)', 7.00),
    ('Hollandia', 50.00),
    ('Jagermeister', 30.00),
    ('Kiss', 40.00),
    ('Lime (Torts)', 7.00),
    ('Lawson (Torts)', 7.00),
    ('Mandiago (Torts)', 7.00),
    ('Mini Club', 20.00),
    ('Nederburg', 400.00),
    ('Origin Bitters (Torts)', 7.00),
    ('Origin Beer', 30.00),
    ('Panache', 20.00),
    ('Plastic Malt', 15.00),
    ('Rox', 30.00),
    ('Sprite', 20.00),
    ('Star', 30.00),
    ('Savanna', 30.00),
    ('Strawberry (Torts)', 7.00),
    ('Small - Red Label', 200.00),
    ('Small - Black Label', 200.00),
    ('Smirnoff Ice', 30.00),
    ('Smirnoff Vodka', 25.00),
    ('Shandy Small', 20.00),
    ('Shandy Big', 30.00),
    ('Vody', 30.00),
    ('Voltic', 15.00),
    ('Vitamilk', 25.00),
    ('Welch', 200.00),
    ('8PM Small', 25.00),
    ('8PM Medium', 50.00),
    ('8PM Large', 200.00),
    ('Obuase (Torts)', 7.00),
    ('4th Street', 200.00),
    ('Black & White Small', 120.00),
    ('Black & White (Torts)', 25.00)
) AS v(item, price)
WHERE NOT EXISTS (SELECT 1 FROM public.inventory_items i WHERE lower(i.name) = lower(v.item));

-- Link each beverage menu item to its stock item (1 sale = 1 unit) so sales deduct stock.
-- Items that are already linked are left alone.
UPDATE public.restaurant_menu_items m
SET inventory_item_id = i.id, inventory_quantity_needed = 1
FROM public.inventory_items i
WHERE lower(i.name) = lower(m.name)
  AND m.inventory_item_id IS NULL
  AND m.category_id IN (
    SELECT id FROM public.restaurant_categories
    WHERE name IN ('Beer', 'Energy Drinks', 'Herbal Bitters (Torts)', 'Malt Drinks', 'Soft Drinks', 'Spirits & Liqueurs', 'Wine & Champagne')
  );

COMMIT;

-- Check: 63 beverages linked.
-- SELECT count(*) FROM public.restaurant_menu_items WHERE inventory_item_id IS NOT NULL;
