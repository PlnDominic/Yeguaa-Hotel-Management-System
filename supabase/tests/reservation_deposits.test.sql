-- Tests for 20261209_reservation_deposits.sql. Run after all migrations on a mock-auth Postgres (see own_orders.test.sql).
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
  rid uuid; cid uuid; f jsonb; d uuid;
BEGIN
  PERFORM pg_temp.as_user(desk);
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (201, 201, 'Adwoa', now() - interval '1 day', now() + interval '2 days', 'Reserved', 'Standard', 350) RETURNING id INTO rid;

  d := record_reservation_deposit(rid, 200, 'Cash', NULL);
  IF (SELECT count(*) FROM payments WHERE source_table = 'reservation_deposits' AND department = 'deposit' AND amount = 200 AND method = 'cash') <> 1 THEN RAISE EXCEPTION 'no receipt'; END IF;
  IF (SELECT sum(credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '2200') IS DISTINCT FROM 200 THEN RAISE EXCEPTION 'not credited to 2200'; END IF;
  BEGIN PERFORM record_reservation_deposit(rid, 50, 'MTN MoMo', NULL); RAISE EXCEPTION 'took momo without reference'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN PERFORM record_reservation_deposit(rid, 0, 'Cash', NULL); RAISE EXCEPTION 'zero deposit'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  PERFORM record_reservation_deposit(rid, 50, 'MTN MoMo', 'MM123');

  -- check-in with another 100 at the desk
  INSERT INTO checkin_records (reservation_id, room_id, guest_name, id_type, id_number, deposit_amount, deposit_method, payment_confirmed, policy_acknowledged)
  VALUES (rid, 201, 'Adwoa', 'Passport', 'G1', 100, 'Cash', true, true) RETURNING id INTO cid;
  IF (SELECT count(*) FROM reservation_deposits WHERE reservation_id = rid AND applied_checkin_id = cid) <> 2 THEN RAISE EXCEPTION 'advance not applied'; END IF;
  IF checkin_deposit_total(cid) <> 350 THEN RAISE EXCEPTION 'total held wrong: %', checkin_deposit_total(cid); END IF;
  -- no more deposits once the guest has arrived
  UPDATE reservations SET status = 'Checked In' WHERE id = rid;
  BEGIN PERFORM record_reservation_deposit(rid, 10, 'Cash', NULL); RAISE EXCEPTION 'deposit after arrival'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  -- the cash received is counted once: 200 + 50 + 100
  IF (SELECT sum(amount) FROM payments WHERE department = 'deposit') <> 350 THEN RAISE EXCEPTION 'cash double counted'; END IF;

  f := checkout_folio_before_billing(201);
  IF (f->>'deposit_paid')::numeric <> 350 THEN RAISE EXCEPTION 'folio deposit wrong: %', f; END IF;

  -- a deposit that is all advance (nothing at the desk) still reaches the folio
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (207, 207, 'Yaw', now() - interval '1 day', now() + interval '2 days', 'Reserved', 'Standard', 350) RETURNING id INTO rid;
  PERFORM record_reservation_deposit(rid, 120, 'Cash', NULL);
  INSERT INTO checkin_records (reservation_id, room_id, guest_name, id_type, id_number, deposit_amount, payment_confirmed, policy_acknowledged)
  VALUES (rid, 207, 'Yaw', 'Passport', 'G2', 0, true, true);
  UPDATE reservations SET status = 'Checked In' WHERE id = rid;
  f := checkout_folio_before_billing(207);
  IF (f->>'deposit_paid')::numeric <> 120 OR f->>'deposit_payment_id' IS NULL THEN RAISE EXCEPTION 'advance-only deposit lost: %', f; END IF;
END $$;
\echo reservation_deposits: ok
