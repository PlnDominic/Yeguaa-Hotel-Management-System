-- Restaurant menu and bar/beverage price list (from the printed "Menu Sales Log" and "Beverage Sales & Inventory Record").
-- 30 food items + 63 beverages = 93 items, prices in GHS.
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
