-- Tests for 20261206_stock_sheet_kitchen_alerts_clock_in.sql. Run after all migrations on a mock-auth Postgres (see kitchen.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'ama@x'), ('00000000-0000-0000-0000-0000000000f2', 'chef@x'),
  ('00000000-0000-0000-0000-0000000000f3', 'new@x'), ('00000000-0000-0000-0000-0000000000f4', 'linked@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'Ama Mensah', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000f2', 'Chef Yaw', 'staff', 'Kitchen'),
  ('00000000-0000-0000-0000-0000000000f3', 'Efua Asante Boateng', 'staff', 'Housekeeping'),
  ('00000000-0000-0000-0000-0000000000f4', 'Linked Person', 'staff', 'Front Office');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
INSERT INTO restaurant_menu_items (id, name, price, station) VALUES ('00000000-0000-0000-0000-00000000e001', 'Jollof & chicken', 60, 'kitchen');
INSERT INTO staff (first_name, last_name, email, position, department) VALUES ('Linked', 'Person', 'LINKED@x', 'Receptionist', 'Front Office');

DO $$
DECLARE ama TEXT := '00000000-0000-0000-0000-0000000000f1'; chef TEXT := '00000000-0000-0000-0000-0000000000f2';
  newu TEXT := '00000000-0000-0000-0000-0000000000f3'; linked TEXT := '00000000-0000-0000-0000-0000000000f4';
  s staff; oid uuid; fid uuid; item uuid; sheet jsonb; r jsonb; n int;
BEGIN
  -- 1. clock-in profile: created once, linked by email when HR already made one
  PERFORM pg_temp.as_user(newu);
  s := my_staff_profile();
  IF s.first_name <> 'Efua' OR s.last_name <> 'Asante Boateng' OR s.user_id <> newu::uuid OR s.department <> 'Housekeeping' THEN RAISE EXCEPTION 'profile wrong: %', s; END IF;
  IF (my_staff_profile()).id <> s.id THEN RAISE EXCEPTION 'created twice'; END IF;
  PERFORM pg_temp.as_user(linked);
  s := my_staff_profile();
  IF s.position <> 'Receptionist' OR s.user_id <> linked::uuid THEN RAISE EXCEPTION 'not linked to the existing record: %', s; END IF;
  IF (SELECT count(*) FROM staff WHERE lower(email) = 'linked@x') <> 1 THEN RAISE EXCEPTION 'duplicate staff row'; END IF;
  PERFORM pg_temp.as_user('');
  BEGIN PERFORM my_staff_profile(); RAISE EXCEPTION 'anonymous got a profile'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;

  -- 2. stock sheet: 10 beers moved to the bar, 3 sold, counted 6
  INSERT INTO inventory_items (name, unit_of_measure, current_stock, unit_cost) VALUES ('Star beer', 'bottle', 100, 8) RETURNING id INTO item;
  PERFORM pg_temp.as_user(ama);
  PERFORM transfer_inventory_stock(item, 10, 'Main Store', 'Main Bar', 'opening');
  INSERT INTO inventory_transactions (item_id, transaction_type, quantity, department_name, notes) VALUES (item, 'sale', 3, 'Main Bar', 'test');
  IF 'Main Bar' <> ALL (stock_locations()) THEN RAISE EXCEPTION 'location missing'; END IF;
  sheet := stock_day_sheet((now() AT TIME ZONE 'Africa/Accra')::date, 'Main Bar');
  r := sheet -> 'rows' -> 0;
  IF (r ->> 'opening')::numeric <> 0 OR (r ->> 'received')::numeric <> 10 OR (r ->> 'sold')::numeric <> 3 OR (r ->> 'remaining')::numeric <> 7 OR r -> 'counted' <> 'null'::jsonb THEN RAISE EXCEPTION 'sheet wrong: %', r; END IF;
  -- yesterday: nothing had moved yet, so it opened and closed at zero
  r := stock_day_sheet((now() AT TIME ZONE 'Africa/Accra')::date - 1, 'Main Bar') -> 'rows' -> 0;
  IF (r ->> 'remaining')::numeric <> 0 OR (r ->> 'sold')::numeric <> 0 THEN RAISE EXCEPTION 'yesterday wrong: %', r; END IF;
  -- the count: 6 against 7 expected is one short
  PERFORM record_day_stock_count((now() AT TIME ZONE 'Africa/Accra')::date, 'Main Bar', jsonb_build_array(jsonb_build_object('item_id', item, 'counted', 6)));
  r := stock_day_sheet((now() AT TIME ZONE 'Africa/Accra')::date, 'Main Bar') -> 'rows' -> 0;
  IF (r ->> 'counted')::numeric <> 6 OR (r ->> 'variance')::numeric <> -1 OR (r ->> 'variance_value')::numeric <> -8 OR r ->> 'counted_by_name' <> 'Ama Mensah' THEN RAISE EXCEPTION 'variance wrong: %', r; END IF;
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'stock_shortage' AND amount = -1) THEN RAISE EXCEPTION 'shortage not flagged'; END IF;
  BEGIN PERFORM record_day_stock_count((now() AT TIME ZONE 'Africa/Accra')::date + 1, 'Main Bar', jsonb_build_array(jsonb_build_object('item_id', item, 'counted', 1))); RAISE EXCEPTION 'future count'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN UPDATE day_stock_counts SET counted = 7; RAISE EXCEPTION 'count edited'; EXCEPTION WHEN OTHERS THEN IF SQLERRM LIKE 'count edited' THEN RAISE; END IF; END;

  -- 3. alerts: kitchen is told of a new order, the waiter is told when it is ready
  PERFORM pg_temp.as_user(ama);
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method, table_number) VALUES ('dine-in', 'pending', 120, 'unpaid', 'cash', 4) RETURNING id INTO oid;
  INSERT INTO restaurant_order_items (order_id, menu_item_id, quantity, unit_price, total_price) VALUES (oid, '00000000-0000-0000-0000-00000000e001', 2, 60, 120) RETURNING id INTO fid;
  SELECT count(*) INTO n FROM notifications WHERE user_id = chef::uuid AND data ->> 'kind' = 'kitchen_new';
  IF n <> 1 THEN RAISE EXCEPTION 'kitchen not told (%)', n; END IF;
  IF (SELECT body FROM notifications WHERE user_id = chef::uuid AND data ->> 'kind' = 'kitchen_new') NOT LIKE '2× Jollof & chicken · Table 4 · from Ama Mensah%' THEN
    RAISE EXCEPTION 'bad text: %', (SELECT body FROM notifications WHERE user_id = chef::uuid AND data ->> 'kind' = 'kitchen_new'); END IF;
  IF EXISTS (SELECT 1 FROM notifications WHERE user_id = ama::uuid) THEN RAISE EXCEPTION 'waiter notified of own order'; END IF;
  -- a second line on the same order joins the same alert
  INSERT INTO restaurant_order_items (order_id, menu_item_id, quantity, unit_price, total_price) VALUES (oid, '00000000-0000-0000-0000-00000000e001', 1, 60, 60);
  IF (SELECT count(*) FROM notifications WHERE user_id = chef::uuid AND data ->> 'kind' = 'kitchen_new') <> 1 THEN RAISE EXCEPTION 'duplicate alert'; END IF;

  PERFORM pg_temp.as_user(chef);
  PERFORM kitchen_advance(fid, 'preparing');
  IF EXISTS (SELECT 1 FROM notifications WHERE user_id = ama::uuid) THEN RAISE EXCEPTION 'told too early'; END IF;
  PERFORM kitchen_advance(fid, 'ready');
  IF (SELECT body FROM notifications WHERE user_id = ama::uuid AND data ->> 'kind' = 'kitchen_ready') <> '2× Jollof & chicken ready · Table 4' THEN
    RAISE EXCEPTION 'ready alert wrong: %', (SELECT string_agg(body, '|') FROM notifications WHERE user_id = ama::uuid); END IF;
END $$;
\echo stock_sheet_alerts: ok
