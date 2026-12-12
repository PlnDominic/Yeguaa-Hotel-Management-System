-- Tests for 20261130_kitchen.sql. Run after all migrations on a mock-auth Postgres (see end_of_day.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000c1', 'ama@x'), ('00000000-0000-0000-0000-0000000000c2', 'kofi@x'),
  ('00000000-0000-0000-0000-0000000000c3', 'chef@x'), ('00000000-0000-0000-0000-0000000000c4', 'boss@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000c1', 'Ama Mensah', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000c2', 'Kofi Boateng', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000c3', 'Chef Yaw', 'staff', 'Kitchen'),
  ('00000000-0000-0000-0000-0000000000c4', 'The Manager', 'manager', 'Management');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

GRANT ALL ON restaurant_order_items TO authenticated;
ALTER TABLE restaurant_order_items DISABLE ROW LEVEL SECURITY;
INSERT INTO restaurant_menu_items (id, name, price, station) VALUES
  ('00000000-0000-0000-0000-00000000d001', 'Jollof & chicken', 60, 'kitchen'),
  ('00000000-0000-0000-0000-00000000d002', 'Star beer', 20, 'bar');

DO $$
DECLARE
  ama TEXT := '00000000-0000-0000-0000-0000000000c1'; kofi TEXT := '00000000-0000-0000-0000-0000000000c2';
  chef TEXT := '00000000-0000-0000-0000-0000000000c3'; boss TEXT := '00000000-0000-0000-0000-0000000000c4';
  food uuid := '00000000-0000-0000-0000-00000000d001'; beer uuid := '00000000-0000-0000-0000-00000000d002';
  oid uuid; fid uuid; bid uuid; q jsonb; r jsonb; sm jsonb;
BEGIN
  -- Ama sells a plate of food and a beer
  PERFORM pg_temp.as_user(ama);
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method) VALUES ('dine-in', 'completed', 140, 'unpaid', 'cash') RETURNING id INTO oid;
  INSERT INTO restaurant_order_items (order_id, menu_item_id, quantity, unit_price, total_price) VALUES (oid, food, 2, 60, 120) RETURNING id INTO fid;
  INSERT INTO restaurant_order_items (order_id, menu_item_id, quantity, unit_price, total_price) VALUES (oid, beer, 1, 20, 20) RETURNING id INTO bid;
  UPDATE restaurant_orders SET payment_status = 'paid' WHERE id = oid;
  IF (SELECT status FROM restaurant_order_items WHERE id = fid) <> 'pending' THEN RAISE EXCEPTION 'food not queued'; END IF;
  IF (SELECT status FROM restaurant_order_items WHERE id = bid) <> 'delivered' THEN RAISE EXCEPTION 'beer not served at once'; END IF;

  -- the queue shows food only, with the waiter's name
  q := public.kitchen_queue();
  IF jsonb_array_length(q) <> 1 OR q -> 0 ->> 'waiter_name' <> 'Ama Mensah' OR q -> 0 ->> 'name' <> 'Jollof & chicken' THEN RAISE EXCEPTION 'queue wrong: %', q; END IF;

  -- status cannot be written directly, and a waiter cannot cook
  -- (the guard applies to the API roles, so the update is tried as one)
  BEGIN
    SET LOCAL ROLE authenticated;
    UPDATE restaurant_order_items SET status = 'ready' WHERE id = fid;
    RESET ROLE; RAISE EXCEPTION 'direct status update allowed';
  EXCEPTION WHEN SQLSTATE '42501' THEN RESET ROLE; IF SQLERRM NOT LIKE 'Kitchen status%' THEN RAISE EXCEPTION 'blocked by something else: %', SQLERRM; END IF; END;
  BEGIN PERFORM public.kitchen_advance(fid, 'preparing'); RAISE EXCEPTION 'waiter cooked';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN PERFORM public.kitchen_advance(fid, 'delivered'); RAISE EXCEPTION 'skipped steps';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- the waiter's End of Day split before the food is served
  sm := public.my_day_summary();
  IF (sm ->> 'bar_total')::numeric <> 20 OR (sm ->> 'kitchen_total')::numeric <> 120 OR (sm ->> 'kitchen_unserved')::int <> 1 THEN RAISE EXCEPTION 'split wrong: %', sm; END IF;

  -- the chef cooks it
  PERFORM pg_temp.as_user(chef);
  PERFORM public.kitchen_advance(fid, 'preparing');
  PERFORM public.kitchen_advance(fid, 'ready');
  IF (SELECT prepared_by_name FROM restaurant_order_items WHERE id = fid) <> 'Chef Yaw' THEN RAISE EXCEPTION 'cook not recorded'; END IF;

  -- another waiter cannot serve Ama's table; Ama can, even after closing her day
  PERFORM pg_temp.as_user(kofi);
  BEGIN PERFORM public.kitchen_advance(fid, 'delivered'); RAISE EXCEPTION 'wrong waiter served';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(ama);
  r := public.close_my_day(NULL);
  IF (r ->> 'bar_total')::numeric <> 20 OR (r ->> 'kitchen_total')::numeric <> 120 OR (r ->> 'kitchen_unserved')::int <> 1 THEN RAISE EXCEPTION 'close split wrong: %', r; END IF;
  PERFORM public.kitchen_advance(fid, 'delivered');
  IF (SELECT served_by::text FROM restaurant_order_items WHERE id = fid) <> ama THEN RAISE EXCEPTION 'served_by wrong'; END IF;
  IF jsonb_array_length(public.kitchen_queue()) <> 0 THEN RAISE EXCEPTION 'served ticket still queued'; END IF;
  -- but a closed sale line is still locked against other edits
  BEGIN UPDATE restaurant_order_items SET quantity = 1 WHERE id = fid; RAISE EXCEPTION 'closed line edited';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- the report: per waiter and per cook; waiters cannot read it
  BEGIN PERFORM public.kitchen_day_report(); RAISE EXCEPTION 'waiter read report';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(boss);
  r := public.kitchen_day_report();
  IF (r -> 'totals' ->> 'items')::int <> 2 OR (r -> 'totals' ->> 'value')::numeric <> 120 OR (r -> 'totals' ->> 'unserved')::int <> 0
     OR r -> 'waiters' -> 0 ->> 'waiter_name' <> 'Ama Mensah' OR r -> 'cooks' -> 0 ->> 'cook_name' <> 'Chef Yaw' THEN RAISE EXCEPTION 'report wrong: %', r; END IF;
  RAISE NOTICE 'kitchen: ok';
END $$;
