-- Tests for 20261126_end_of_day.sql. Run after all migrations on a mock-auth Postgres (see finance.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000b1', 'ama@x'), ('00000000-0000-0000-0000-0000000000b2', 'kofi@x'),
  ('00000000-0000-0000-0000-0000000000b3', 'boss@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000b1', 'Ama Mensah', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000b2', 'Kofi Boateng', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000b3', 'The Manager', 'manager', 'Management');

CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

DO $$
DECLARE
  ama TEXT := '00000000-0000-0000-0000-0000000000b1'; kofi TEXT := '00000000-0000-0000-0000-0000000000b2'; boss TEXT := '00000000-0000-0000-0000-0000000000b3';
  r jsonb; oid uuid; n int; sm jsonb; today date := public.app_business_date(); yday date := public.app_business_date() - 1;
BEGIN
  -- waiter name and date are stamped; a waiter cannot sell under someone else's name
  PERFORM pg_temp.as_user(ama);
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method, server_id)
    VALUES ('dine-in', 'completed', 50, 'paid', 'cash', kofi::uuid);
  IF (SELECT server_id::text || '|' || server_name || '|' || business_date FROM restaurant_orders) <> ama || '|Ama Mensah|' || today THEN
    RAISE EXCEPTION 'order not stamped with the signed-in waiter: %', (SELECT server_id || server_name FROM restaurant_orders); END IF;
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method) VALUES ('dine-in', 'completed', 30, 'paid', 'card');
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method) VALUES ('dine-in', 'pending', 20, 'unpaid', NULL);   -- open tab
  UPDATE restaurant_orders SET server_name = 'Someone else', business_date = '2020-01-01' WHERE total_amount = 20;
  IF (SELECT server_name || business_date FROM restaurant_orders WHERE total_amount = 20) <> 'Ama Mensah' || today THEN RAISE EXCEPTION 'name/date editable'; END IF;

  -- Kofi sells too
  PERFORM pg_temp.as_user(kofi);
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method) VALUES ('dine-in', 'completed', 80, 'paid', 'cash');

  -- preview: own figures only
  PERFORM pg_temp.as_user(ama);
  sm := public.my_day_summary();
  IF (sm ->> 'gross_total')::numeric <> 80 OR (sm ->> 'orders_count')::int <> 2 OR (sm ->> 'open_orders')::int <> 1 OR (sm ->> 'open_amount')::numeric <> 20
     OR (sm -> 'by_method' ->> 'cash')::numeric <> 50 THEN RAISE EXCEPTION 'summary wrong: %', sm; END IF;
  BEGIN PERFORM public.my_day_summary(kofi::uuid); RAISE EXCEPTION 'saw another waiter';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;

  -- manual close: own sales only, over/short from counted cash
  r := public.close_my_day(45);
  IF (r ->> 'gross_total')::numeric <> 80 OR (r ->> 'over_short')::numeric <> -5 OR r ->> 'close_type' <> 'manual' OR (r ->> 'open_orders')::int <> 1 THEN
    RAISE EXCEPTION 'close wrong: %', r; END IF;
  IF (SELECT count(*) FROM waiter_day_closes) <> 1 THEN RAISE EXCEPTION 'someone else was closed'; END IF;
  IF NOT (SELECT carried_over FROM restaurant_orders WHERE total_amount = 20) THEN RAISE EXCEPTION 'open tab not flagged carried over'; END IF;
  BEGIN PERFORM public.close_my_day(); RAISE EXCEPTION 'closed twice'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- after closing: no new sales, closed sales are locked, the open tab can still be paid and then is locked
  BEGIN INSERT INTO restaurant_orders (order_type, status, total_amount) VALUES ('dine-in', 'completed', 10);
        RAISE EXCEPTION 'sale accepted after close'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN UPDATE restaurant_orders SET total_amount = 1 WHERE total_amount = 50; RAISE EXCEPTION 'closed sale edited';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN DELETE FROM restaurant_orders WHERE total_amount = 30; RAISE EXCEPTION 'closed sale deleted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  UPDATE restaurant_orders SET status = 'completed', payment_status = 'paid', payment_method = 'cash' WHERE total_amount = 20;
  BEGIN UPDATE restaurant_orders SET payment_method = 'card' WHERE total_amount = 20; RAISE EXCEPTION 'settled carry-over still editable';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- Kofi is unaffected by Ama's close
  PERFORM pg_temp.as_user(kofi);
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method) VALUES ('dine-in', 'completed', 5, 'paid', 'cash');

  -- only managers reopen, with a reason, and it is logged
  PERFORM pg_temp.as_user(ama);
  BEGIN PERFORM public.reopen_day(today, ama::uuid, 'please let me'); RAISE EXCEPTION 'waiter reopened';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(boss);
  BEGIN PERFORM public.reopen_day(today, ama::uuid, ''); RAISE EXCEPTION 'reopened without reason'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  PERFORM public.reopen_day(today, ama::uuid, 'Wrong cash count entered');
  IF (SELECT count(*) FROM day_close_log WHERE action = 'reopen' AND actor = boss::uuid AND reason LIKE 'Wrong%') <> 1 THEN RAISE EXCEPTION 'reopen not logged'; END IF;
  PERFORM pg_temp.as_user(ama);
  UPDATE restaurant_orders SET total_amount = 55 WHERE total_amount = 50;   -- editable again

  -- the midnight cut: backdate Kofi's and Ama's rows to yesterday, then sweep
  PERFORM pg_temp.as_user('');
  ALTER TABLE restaurant_orders DISABLE TRIGGER restaurant_orders_waiter_trg;
  ALTER TABLE restaurant_orders DISABLE TRIGGER restaurant_orders_lock_trg;
  DELETE FROM waiter_day_closes;
  UPDATE restaurant_orders SET business_date = yday, carried_over = false;
  UPDATE restaurant_orders SET payment_status = 'unpaid', status = 'preparing', payment_method = NULL WHERE total_amount = 5;   -- Kofi's last sale still open at midnight
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method, server_id, business_date) VALUES ('dine-in', 'completed', 12, 'unpaid', 'room_charge', ama::uuid, yday);
  ALTER TABLE restaurant_orders ENABLE TRIGGER restaurant_orders_waiter_trg;
  ALTER TABLE restaurant_orders ENABLE TRIGGER restaurant_orders_lock_trg;
  UPDATE hotel_settings SET value = to_jsonb((yday - 3)::text) WHERE key = 'eod_start';
  n := public.close_overdue_days();
  IF n <> 4 THEN RAISE EXCEPTION 'expected 4 days swept, got %', n; END IF;
  IF (SELECT count(*) FROM waiter_day_closes WHERE business_date = yday AND close_type = 'auto') <> 2 THEN RAISE EXCEPTION 'both waiters not auto-closed'; END IF;
  IF (SELECT open_orders FROM waiter_day_closes WHERE business_date = yday AND server_id = kofi::uuid) <> 1 THEN RAISE EXCEPTION 'carry-over not counted'; END IF;
  IF NOT EXISTS (SELECT 1 FROM business_days WHERE business_date = yday) THEN RAISE EXCEPTION 'day not closed'; END IF;
  IF public.close_overdue_days() <> 0 THEN RAISE EXCEPTION 'sweep not idempotent'; END IF;
  BEGIN UPDATE restaurant_orders SET total_amount = 2 WHERE total_amount = 80; RAISE EXCEPTION 'swept sale editable';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  -- a room charge from a closed day can still be settled at checkout, but not edited otherwise
  UPDATE restaurant_orders SET payment_status = 'paid', payment_method = 'Room folio' WHERE total_amount = 12;
  BEGIN UPDATE restaurant_orders SET total_amount = 1 WHERE total_amount = 12; RAISE EXCEPTION 'settled sale edited'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  -- today is untouched: the sweep cannot close the running day
  BEGIN PERFORM public.close_business_day(today); RAISE EXCEPTION 'running day closed'; EXCEPTION WHEN SQLSTATE '42501' OR SQLSTATE '22023' THEN NULL; END;

  -- a reopened past day stays open through later sweeps until a manager closes it
  PERFORM pg_temp.as_user(boss);
  PERFORM public.reopen_day(yday, NULL, 'Late cash declaration');
  PERFORM pg_temp.as_user('');
  IF public.close_overdue_days() <> 0 THEN RAISE EXCEPTION 'sweep re-closed a reopened day'; END IF;
  PERFORM pg_temp.as_user(boss);
  PERFORM public.close_day(yday);
  IF NOT EXISTS (SELECT 1 FROM business_days WHERE business_date = yday) THEN RAISE EXCEPTION 'manager close failed'; END IF;
  PERFORM pg_temp.as_user(ama);
  BEGIN PERFORM public.close_day(yday); RAISE EXCEPTION 'waiter used manager close'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;

  RAISE NOTICE 'end_of_day: ok';
END $$;
