-- Tests for 20261208_end_of_day_orders_bar_stock.sql. Run after all migrations on a mock-auth Postgres.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000b1', 'ama@x'), ('00000000-0000-0000-0000-0000000000b2', 'kofi@x'), ('00000000-0000-0000-0000-0000000000b3', 'boss@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000b1', 'Ama Mensah', 'staff', 'Food & Beverage'), ('00000000-0000-0000-0000-0000000000b2', 'Kofi Boateng', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000b3', 'The Manager', 'manager', 'Management');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
INSERT INTO restaurant_menu_items (id, name, price, station) VALUES ('00000000-0000-0000-0000-00000000b001', 'Star beer', 20, 'bar'), ('00000000-0000-0000-0000-00000000b002', 'Jollof', 60, 'kitchen');
INSERT INTO inventory_items (id, name, unit_of_measure, current_stock) VALUES ('00000000-0000-0000-0000-00000000b0a1', 'Star beer', 'bottle', 50), ('00000000-0000-0000-0000-00000000b0a2', 'Soap', 'bar', 50);
DO $$
DECLARE ama TEXT := '00000000-0000-0000-0000-0000000000b1'; kofi TEXT := '00000000-0000-0000-0000-0000000000b2'; boss TEXT := '00000000-0000-0000-0000-0000000000b3';
  d date := (now() AT TIME ZONE 'Africa/Accra')::date; o jsonb; oid uuid;
BEGIN
  -- stock locations: bar and restaurant only
  PERFORM pg_temp.as_user(ama);
  PERFORM transfer_inventory_stock('00000000-0000-0000-0000-00000000b0a1', 10, 'Main Store', 'VIP pub');
  PERFORM transfer_inventory_stock('00000000-0000-0000-0000-00000000b0a1', 5, 'Main Store', 'Supermarket');
  PERFORM transfer_inventory_stock('00000000-0000-0000-0000-00000000b0a2', 5, 'Main Store', 'Housekeeping');
  IF stock_locations() <> ARRAY['VIP pub'] THEN RAISE EXCEPTION 'locations wrong: %', stock_locations(); END IF;
  BEGIN PERFORM stock_day_sheet(d, 'Supermarket'); RAISE EXCEPTION 'supermarket sheet'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN PERFORM record_day_stock_count(d, 'Housekeeping', '[{"item_id":"00000000-0000-0000-0000-00000000b0a2","counted":1}]'); RAISE EXCEPTION 'housekeeping count'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  IF jsonb_array_length(stock_day_sheet(d, 'VIP pub') -> 'rows') <> 1 THEN RAISE EXCEPTION 'bar sheet empty'; END IF;
  UPDATE hotel_settings SET value = value WHERE false;
  INSERT INTO hotel_settings (key, value) VALUES ('restaurant_stock_locations', '["Terrace store"]') ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;
  IF NOT is_restaurant_stock_location('terrace store') THEN RAISE EXCEPTION 'setting ignored'; END IF;

  -- orders: Ama's list
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method, table_number) VALUES ('dine-in', 'completed', 80, 'paid', 'cash', 7) RETURNING id INTO oid;
  INSERT INTO restaurant_order_items (order_id, menu_item_id, quantity, unit_price, total_price) VALUES (oid, '00000000-0000-0000-0000-00000000b001', 1, 20, 20), (oid, '00000000-0000-0000-0000-00000000b002', 1, 60, 60);
  o := waiter_day_orders(d);
  IF jsonb_array_length(o) <> 1 OR (o -> 0 ->> 'table_number') <> '7' OR jsonb_array_length(o -> 0 -> 'items') <> 2 OR (o -> 0 ->> 'total')::numeric <> 80 THEN RAISE EXCEPTION 'orders wrong: %', o; END IF;
  IF (o -> 0 ->> 'discount')::numeric <> 0 OR (o -> 0 ->> 'complimentary')::boolean THEN RAISE EXCEPTION 'plain order shows a discount: %', o; END IF;
  UPDATE restaurant_orders SET total_amount = 70, discount_amount = 10, adjustment_reason = 'Loyal guest', gross_amount = 80 WHERE id = oid;
  o := waiter_day_orders(d);
  IF (o -> 0 ->> 'discount')::numeric <> 10 OR (o -> 0 ->> 'total')::numeric <> 70 THEN RAISE EXCEPTION 'discount not in the day orders: %', o; END IF;
  -- a colleague cannot read them; a manager can
  PERFORM pg_temp.as_user(kofi);
  BEGIN PERFORM waiter_day_orders(d, ama::uuid); RAISE EXCEPTION 'colleague read orders'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  IF jsonb_array_length(waiter_day_orders(d)) <> 0 THEN RAISE EXCEPTION 'kofi sees ama orders'; END IF;
  PERFORM pg_temp.as_user(boss);
  IF jsonb_array_length(waiter_day_orders(d, ama::uuid)) <> 1 THEN RAISE EXCEPTION 'manager cannot see'; END IF;
END $$;
\echo end_of_day_orders: ok
