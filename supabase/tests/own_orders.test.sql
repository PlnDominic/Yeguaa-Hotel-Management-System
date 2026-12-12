-- Tests for 20261204_own_orders_only.sql. Run after all migrations on a mock-auth Postgres (see end_of_day.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000d1', 'ama@x'), ('00000000-0000-0000-0000-0000000000d2', 'kofi@x'),
  ('00000000-0000-0000-0000-0000000000d3', 'boss@x'), ('00000000-0000-0000-0000-0000000000d4', 'fbm@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000d1', 'Ama Mensah', 'staff', 'Food & Beverage'), ('00000000-0000-0000-0000-0000000000d2', 'Kofi Boateng', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000d3', 'The Manager', 'manager', 'Management'), ('00000000-0000-0000-0000-0000000000d4', 'Fiona FB', 'fb_manager', 'Food & Beverage');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
GRANT ALL ON restaurant_orders, restaurant_order_items, restaurant_menu_items TO authenticated;
ALTER TABLE restaurant_orders DISABLE ROW LEVEL SECURITY; ALTER TABLE restaurant_order_items DISABLE ROW LEVEL SECURITY;
INSERT INTO restaurant_menu_items (id, name, price, station) VALUES ('00000000-0000-0000-0000-00000000d101', 'Star beer', 20, 'bar');

DO $$
DECLARE ama TEXT := '00000000-0000-0000-0000-0000000000d1'; kofi TEXT := '00000000-0000-0000-0000-0000000000d2'; boss TEXT := '00000000-0000-0000-0000-0000000000d3';
  fbm TEXT := '00000000-0000-0000-0000-0000000000d4'; oid uuid; rc uuid; lid uuid; ok boolean;
BEGIN
  PERFORM pg_temp.as_user(ama);
  SET LOCAL ROLE authenticated;
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method) VALUES ('dine-in', 'pending', 20, 'unpaid', 'cash') RETURNING id INTO oid;
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method, room_number) VALUES ('dine-in', 'completed', 20, 'unpaid', 'room_charge', NULL) RETURNING id INTO rc;
  INSERT INTO restaurant_order_items (order_id, menu_item_id, quantity, unit_price, total_price) VALUES (oid, '00000000-0000-0000-0000-00000000d101', 1, 20, 20) RETURNING id INTO lid;
  -- the owner can change and add items
  UPDATE restaurant_orders SET special_instructions = 'no ice' WHERE id = oid;
  UPDATE restaurant_order_items SET quantity = 2, total_price = 40 WHERE id = lid;
  RESET ROLE;

  -- a colleague cannot change, delete, or empty it
  PERFORM pg_temp.as_user(kofi);
  SET LOCAL ROLE authenticated;
  BEGIN UPDATE restaurant_orders SET status = 'ready' WHERE id = oid; RAISE EXCEPTION 'colleague changed order'; EXCEPTION WHEN SQLSTATE '42501' THEN IF SQLERRM NOT LIKE 'This order was taken by Ama Mensah%' THEN RAISE EXCEPTION 'wrong error: %', SQLERRM; END IF; END;
  BEGIN DELETE FROM restaurant_orders WHERE id = oid; RAISE EXCEPTION 'colleague deleted order'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN DELETE FROM restaurant_order_items WHERE order_id = oid; RAISE EXCEPTION 'colleague emptied order'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN UPDATE restaurant_order_items SET quantity = 9 WHERE id = lid; RAISE EXCEPTION 'colleague edited line'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN INSERT INTO restaurant_order_items (order_id, menu_item_id, quantity, unit_price, total_price) VALUES (oid, '00000000-0000-0000-0000-00000000d101', 1, 20, 20);
        RAISE EXCEPTION 'colleague added a line'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  -- but can settle a room charge
  UPDATE restaurant_orders SET payment_status = 'paid' WHERE id = rc;
  RESET ROLE;

  -- managers and the F&B manager can
  PERFORM pg_temp.as_user(boss); SET LOCAL ROLE authenticated; UPDATE restaurant_orders SET special_instructions = 'manager edit' WHERE id = oid; RESET ROLE;
  PERFORM pg_temp.as_user(fbm); SET LOCAL ROLE authenticated; UPDATE restaurant_order_items SET quantity = 3, total_price = 60 WHERE id = lid; RESET ROLE;

  -- the owner can delete their own
  PERFORM pg_temp.as_user(ama); SET LOCAL ROLE authenticated;
  DELETE FROM restaurant_order_items WHERE order_id = oid; DELETE FROM restaurant_orders WHERE id = oid;
  RESET ROLE;
  IF EXISTS (SELECT 1 FROM restaurant_orders WHERE id = oid) THEN RAISE EXCEPTION 'owner delete failed'; END IF;
  RAISE NOTICE 'own_orders: ok';
END $$;
