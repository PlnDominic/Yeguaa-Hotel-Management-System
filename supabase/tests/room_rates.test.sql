-- Tests for 20261205_room_rates_stay_types.sql. Run after all migrations on a mock-auth Postgres (see own_orders.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000e1', 'boss@x'), ('00000000-0000-0000-0000-0000000000e2', 'desk@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'The Manager', 'manager', 'Management'), ('00000000-0000-0000-0000-0000000000e2', 'Front Desk', 'staff', 'Front Office');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

GRANT ALL ON reservations, guests TO authenticated;
ALTER TABLE reservations DISABLE ROW LEVEL SECURITY;

DO $$
DECLARE boss TEXT := '00000000-0000-0000-0000-0000000000e1'; desk TEXT := '00000000-0000-0000-0000-0000000000e2';
  rid uuid; q jsonb; f jsonb; gid uuid;
BEGIN
  -- the card starts from the room list prices
  IF (SELECT rate FROM room_rates WHERE room_type = 'Standard' AND stay_type = 'overnight') <> 350 THEN RAISE EXCEPTION 'overnight rate not seeded'; END IF;

  -- only a manager sets rates
  PERFORM pg_temp.as_user(desk);
  BEGIN PERFORM room_rate_set('Standard', 'day_use', 150); RAISE EXCEPTION 'desk set a rate'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(boss);
  PERFORM room_rate_set('Standard', 'day_use', 150);
  PERFORM room_rate_set('Standard', 'long_stay', 280);
  BEGIN PERFORM room_rate_set('Standard', 'day_use', 0); RAISE EXCEPTION 'zero rate'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN PERFORM room_rate_remove('Standard', 'overnight'); RAISE EXCEPTION 'removed overnight'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  IF (SELECT count(*) FROM room_rates_log WHERE room_type = 'Standard') <> 2 THEN RAISE EXCEPTION 'rate changes not logged'; END IF;

  -- quotes
  q := quote_stay(201, 'day_use', 3);
  IF (q->>'rate')::numeric <> 150 OR (q->>'total')::numeric <> 150 THEN RAISE EXCEPTION 'day use quote wrong: %', q; END IF;
  q := quote_stay(201, 'long_stay', 10);
  IF (q->>'total')::numeric <> 2800 THEN RAISE EXCEPTION 'long stay quote wrong: %', q; END IF;
  BEGIN PERFORM quote_stay(202, 'day_use', 1); RAISE EXCEPTION 'quoted a missing rate'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- a booking takes the card rate whatever the client sends
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price, stay_type)
  VALUES (201, 201, 'Ama', now() - interval '3 days', now() + interval '1 day', 'Checked In', 'Standard', 1, 'long_stay') RETURNING id INTO rid;
  IF (SELECT room_price FROM reservations WHERE id = rid) <> 280 THEN RAISE EXCEPTION 'reservation price not stamped'; END IF;
  BEGIN INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price, stay_type)
    VALUES (202, 202, 'Kojo', now(), now() + interval '1 day', 'Reserved', 'Executive', 450, 'day_use'); RAISE EXCEPTION 'booked a day use with no rate'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- the desk cannot edit the price of an existing booking from the API
  PERFORM pg_temp.as_user(desk);
  EXECUTE 'SET LOCAL ROLE authenticated';
  UPDATE reservations SET room_price = 5 WHERE id = rid;
  EXECUTE 'RESET ROLE';
  IF (SELECT room_price FROM reservations WHERE id = rid) <> 280 THEN RAISE EXCEPTION 'desk changed the price'; END IF;
  PERFORM pg_temp.as_user(boss);

  -- 3 nights on a long stay (minimum 7): billed at the overnight rate
  f := checkout_folio_before_billing(201);
  IF (f->>'room_rate')::numeric <> 350 OR (f->>'nights')::int <> 3 OR f->>'stay_type' <> 'overnight' THEN RAISE EXCEPTION 'short long-stay should bill overnight: %', f; END IF;
  -- 8 nights: long stay rate
  UPDATE reservations SET check_in_date = now() - interval '8 days' + interval '1 hour', check_out_date = now() + interval '1 day' WHERE id = rid;
  f := checkout_folio_before_billing(201);
  IF (f->>'room_rate')::numeric <> 280 OR (f->>'nights')::int <> 8 OR (f->>'room_total')::numeric <> 2240 OR f->>'stay_type' <> 'long_stay' THEN RAISE EXCEPTION 'long stay bill wrong: %', f; END IF;

  -- day use inside the limit: one flat charge
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price, stay_type)
  VALUES (207, 207, 'Esi', now() - interval '4 hours', now() + interval '2 hours', 'Checked In', 'Standard', 1, 'day_use') RETURNING id INTO rid;
  PERFORM room_rate_set('Standard', 'day_use', 150);
  f := checkout_folio_before_billing(207);
  IF (f->>'room_total')::numeric <> 150 OR (f->>'nights')::int <> 1 THEN RAISE EXCEPTION 'day use bill wrong: %', f; END IF;
  -- stayed past the day-use limit: billed by the night
  UPDATE reservations SET check_in_date = now() - interval '12 hours' WHERE id = rid;
  f := checkout_folio_before_billing(207);
  IF (f->>'room_rate')::numeric <> 350 OR f->>'stay_type' <> 'overnight' THEN RAISE EXCEPTION 'overstayed day use should bill overnight: %', f; END IF;

  -- a walk-in guest gets the rate too, and a later rate change does not reprice an agreed stay
  INSERT INTO guests (name, room, status, check_in, folio_started_at, folio_stay_id, stay_type)
  VALUES ('Walk In', '221', 'Checked In', now() - interval '1 day', now() - interval '1 day', gen_random_uuid(), 'overnight') RETURNING id INTO gid;
  IF (SELECT agreed_rate FROM guests WHERE id = gid) <> 350 THEN RAISE EXCEPTION 'guest rate not stamped'; END IF;
  PERFORM room_rate_set('Standard', 'overnight', 400);
  IF (SELECT price FROM rooms WHERE id = 221) <> 400 THEN RAISE EXCEPTION 'room list price not synced'; END IF;
  f := checkout_folio_before_billing(221);
  IF (f->>'room_rate')::numeric <> 350 THEN RAISE EXCEPTION 'agreed rate should hold after a rate change: %', f; END IF;
END $$;
\echo room_rates: ok
