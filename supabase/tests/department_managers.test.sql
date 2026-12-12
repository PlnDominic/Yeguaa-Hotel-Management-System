-- Tests for 20261125_department_managers.sql. Run after all migrations on a mock-auth Postgres (see finance.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'waiter@x'), ('00000000-0000-0000-0000-0000000000a2', 'fbm@x'),
  ('00000000-0000-0000-0000-0000000000a3', 'front@x'),  ('00000000-0000-0000-0000-0000000000a4', 'hkm@x'),
  ('00000000-0000-0000-0000-0000000000a5', 'boss@x'),   ('00000000-0000-0000-0000-0000000000a6', 'custom@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Waiter', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000a2', 'F&B Manager', 'fb_manager', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000a3', 'Front desk', 'staff', 'Front Desk'),
  ('00000000-0000-0000-0000-0000000000a4', 'HK Manager', 'housekeeping_manager', 'Housekeeping'),
  ('00000000-0000-0000-0000-0000000000a5', 'Manager', 'manager', 'Management'),
  ('00000000-0000-0000-0000-0000000000a6', 'Waiter with override', 'staff', 'food_beverage');
-- An administrator saved an override that grants this waiter Inventory: it must win over the default.
INSERT INTO user_page_permissions (user_id, page_key, can_view, can_create, can_edit, can_delete)
VALUES ('00000000-0000-0000-0000-0000000000a6', 'inventory', true, true, true, false);

-- app_role() only answers for a live session, so the mock needs a session per user and a jwt() that reports it.
-- The session id is the user id with the first digit changed, so the helpers below can derive it.
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id)
  SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.sign_in(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', '1' || substr(u, 2), false);
$f$;
CREATE OR REPLACE FUNCTION pg_temp.allows(u TEXT, pg TEXT, act TEXT) RETURNS BOOLEAN LANGUAGE plpgsql AS $f$
DECLARE r BOOLEAN;
BEGIN
  PERFORM pg_temp.sign_in(u);
  SELECT public.app_page_allows(pg, act) INTO r;
  PERFORM set_config('request.jwt.claim.sub', '', false);
  RETURN r;
END $f$;

DO $$
DECLARE
  w TEXT := '00000000-0000-0000-0000-0000000000a1'; f TEXT := '00000000-0000-0000-0000-0000000000a2';
  fd TEXT := '00000000-0000-0000-0000-0000000000a3'; h TEXT := '00000000-0000-0000-0000-0000000000a4';
  b TEXT := '00000000-0000-0000-0000-0000000000a5'; c TEXT := '00000000-0000-0000-0000-0000000000a6';
  pg TEXT;
BEGIN
  -- F&B staff: cannot touch the menu, stock, purchasing or recipes; can still use the bar and orders
  FOREACH pg IN ARRAY ARRAY['menu', 'inventory', 'procurement', 'recipes'] LOOP
    IF pg_temp.allows(w, pg, 'create') OR pg_temp.allows(w, pg, 'edit') OR pg_temp.allows(w, pg, 'delete') OR pg_temp.allows(w, pg, 'view') THEN
      RAISE EXCEPTION 'F&B staff should not have % access', pg;
    END IF;
  END LOOP;
  IF NOT (pg_temp.allows(w, 'bar', 'create') AND pg_temp.allows(w, 'pool', 'edit')) THEN RAISE EXCEPTION 'F&B staff lost the bar'; END IF;

  -- F&B manager, hotel manager and other departments keep access
  FOREACH pg IN ARRAY ARRAY['menu', 'inventory', 'procurement', 'recipes'] LOOP
    IF NOT (pg_temp.allows(f, pg, 'create') AND pg_temp.allows(f, pg, 'delete')) THEN RAISE EXCEPTION 'F&B manager should have %', pg; END IF;
    IF NOT pg_temp.allows(b, pg, 'delete') THEN RAISE EXCEPTION 'manager should have %', pg; END IF;
  END LOOP;
  IF NOT (pg_temp.allows(fd, 'inventory', 'edit') AND pg_temp.allows(h, 'inventory', 'edit')) THEN
    RAISE EXCEPTION 'other departments should be unaffected';
  END IF;

  -- a saved override beats the default, in both directions: inventory create/edit granted, delete refused
  IF NOT (pg_temp.allows(c, 'inventory', 'create') AND pg_temp.allows(c, 'inventory', 'edit')) OR pg_temp.allows(c, 'inventory', 'delete') THEN
    RAISE EXCEPTION 'override should decide for this waiter';
  END IF;
  IF pg_temp.allows(c, 'menu', 'create') THEN RAISE EXCEPTION 'no override on menu, default denies'; END IF;
END $$;

-- The department managers are not hotel managers.
DO $$
BEGIN
  PERFORM pg_temp.sign_in('00000000-0000-0000-0000-0000000000a2');
  IF public.app_is_manager() THEN RAISE EXCEPTION 'F&B manager must not be a hotel manager'; END IF;
  PERFORM pg_temp.sign_in('00000000-0000-0000-0000-0000000000a4');
  IF public.app_is_manager() THEN RAISE EXCEPTION 'housekeeping manager must not be a hotel manager'; END IF;
  PERFORM set_config('request.jwt.claim.sub', '', false);
END $$;

-- Enforced on the tables themselves, not just by the helper.
INSERT INTO inventory_categories (id, name) VALUES ('00000000-0000-0000-0000-000000009100', 'Test category') ON CONFLICT DO NOTHING;
INSERT INTO inventory_items (id, name, category_id, unit_of_measure, current_stock) VALUES ('00000000-0000-0000-0000-000000009101', 'Test item', '00000000-0000-0000-0000-000000009100', 'unit', 100) ON CONFLICT DO NOTHING;
INSERT INTO department_stock (item_id, department_name, current_stock) VALUES ('00000000-0000-0000-0000-000000009101', 'VIP pub', 100) ON CONFLICT DO NOTHING;
GRANT ALL ON ALL TABLES IN SCHEMA public TO authenticated;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO authenticated;

CREATE OR REPLACE FUNCTION pg_temp.refused(u TEXT, sql TEXT) RETURNS BOOLEAN LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM pg_temp.sign_in(u);
  SET LOCAL ROLE authenticated;
  BEGIN EXECUTE sql; RESET ROLE; RETURN false;
  EXCEPTION WHEN insufficient_privilege THEN RESET ROLE; RETURN true; END;
END $f$;

DO $$
DECLARE w TEXT := '00000000-0000-0000-0000-0000000000a1'; f TEXT := '00000000-0000-0000-0000-0000000000a2';
        h TEXT := '00000000-0000-0000-0000-0000000000a4'; r BOOLEAN;
BEGIN
  -- waiter: refused on the menu and on stock, allowed to sell (a 'sale' stock movement) and to take orders
  IF NOT pg_temp.refused(w, 'INSERT INTO restaurant_categories (name) VALUES (''Waiter category'')') THEN RAISE EXCEPTION 'waiter added a menu category'; END IF;
  IF NOT pg_temp.refused(w, 'UPDATE restaurant_menu_items SET price = price') AND EXISTS (SELECT 1 FROM restaurant_menu_items) THEN RAISE EXCEPTION 'waiter changed a menu item'; END IF;
  IF NOT pg_temp.refused(w, 'INSERT INTO inventory_items (name, category_id, unit_of_measure) VALUES (''Waiter item'', ''00000000-0000-0000-0000-000000009100'', ''unit'')') THEN RAISE EXCEPTION 'waiter added a stock item'; END IF;
  IF NOT pg_temp.refused(w, 'INSERT INTO inventory_transactions (item_id, transaction_type, quantity) VALUES (''00000000-0000-0000-0000-000000009101'', ''consumption'', 1)') THEN RAISE EXCEPTION 'waiter used up stock'; END IF;
  IF NOT pg_temp.refused(w, 'INSERT INTO inventory_transactions (item_id, transaction_type, quantity) VALUES (''00000000-0000-0000-0000-000000009101'', ''purchase'', 1)') THEN RAISE EXCEPTION 'waiter received stock'; END IF;
  IF pg_temp.refused(w, 'INSERT INTO inventory_transactions (item_id, transaction_type, quantity, department_name) VALUES (''00000000-0000-0000-0000-000000009101'', ''sale'', 1, ''VIP pub'')') THEN RAISE EXCEPTION 'waiter could not record a sale'; END IF;
  IF pg_temp.refused(w, 'INSERT INTO restaurant_orders (order_type, status, total_amount) VALUES (''dine-in'', ''pending'', 10)') THEN RAISE EXCEPTION 'waiter could not take an order'; END IF;

  -- F&B manager: menu, stock and orders are open to them
  IF pg_temp.refused(f, 'INSERT INTO restaurant_categories (name) VALUES (''Manager category'')') THEN RAISE EXCEPTION 'F&B manager refused on the menu'; END IF;
  IF pg_temp.refused(f, 'INSERT INTO inventory_items (name, category_id, unit_of_measure) VALUES (''Manager item'', ''00000000-0000-0000-0000-000000009100'', ''unit'')') THEN RAISE EXCEPTION 'F&B manager refused on stock items'; END IF;
  IF pg_temp.refused(f, 'INSERT INTO inventory_transactions (item_id, transaction_type, quantity) VALUES (''00000000-0000-0000-0000-000000009101'', ''consumption'', 1)') THEN RAISE EXCEPTION 'F&B manager refused on recording stock use'; END IF;
  IF pg_temp.refused(f, 'INSERT INTO restaurant_orders (order_type, status, total_amount) VALUES (''dine-in'', ''pending'', 10)') THEN RAISE EXCEPTION 'F&B manager refused on orders'; END IF;
  -- but still not purchasing: purchase orders stay with the hotel's managers
  IF NOT pg_temp.refused(f, 'INSERT INTO inventory_purchase_orders (status) VALUES (''x'')') THEN RAISE EXCEPTION 'F&B manager raised a purchase order'; END IF;

  -- housekeeping manager: stock items yes, the menu no
  IF pg_temp.refused(h, 'INSERT INTO inventory_items (name, category_id, unit_of_measure) VALUES (''Linen'', ''00000000-0000-0000-0000-000000009100'', ''unit'')') THEN RAISE EXCEPTION 'housekeeping manager refused on stock items'; END IF;
  IF NOT pg_temp.refused(h, 'INSERT INTO restaurant_categories (name) VALUES (''HK category'')') THEN RAISE EXCEPTION 'housekeeping manager added a menu category'; END IF;
END $$;
\echo department_managers: ok
