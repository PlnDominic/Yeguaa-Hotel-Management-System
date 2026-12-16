-- Tests for 20261230_owner_purge_test_payment.sql. Run as the database owner after all migrations on a mock-auth Postgres
-- (see admin_delete_duplicate_payment.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000a1', 'adm@x'), ('00000000-0000-0000-0000-0000000000a2', 'desk@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin', 'admin', 'Management'), ('00000000-0000-0000-0000-0000000000a2', 'Front Desk', 'staff', 'Front Office');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
GRANT ALL ON reservations, checkin_records TO authenticated;
ALTER TABLE reservations DISABLE ROW LEVEL SECURITY;

DO $$
DECLARE adm TEXT := '00000000-0000-0000-0000-0000000000a1'; desk TEXT := '00000000-0000-0000-0000-0000000000a2';
  r1 uuid; r2 uuid; dt uuid; dk uuid; dx uuid; pt uuid; pk uuid; px uuid; cid uuid; res jsonb; jn bigint; n int; liab numeric;
BEGIN
  PERFORM pg_temp.as_user(desk);
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (201, 201, 'Test Booking', now() + interval '1 day', now() + interval '2 days', 'Reserved', 'Standard', 300) RETURNING id INTO r1;
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (202, 202, 'Real Guest', now() + interval '1 day', now() + interval '2 days', 'Reserved', 'Standard', 300) RETURNING id INTO r2;
  dt := record_reservation_deposit(r1, 500, 'Cash', NULL);   -- the test deposit
  dk := record_reservation_deposit(r2, 200, 'Cash', NULL);   -- a real deposit that must not be touched
  dx := record_reservation_deposit(r1, 120, 'MTN MoMo', 'TEST-1');  -- a second test deposit, first removed as a duplicate
  SELECT payment_id INTO pt FROM reservation_deposits WHERE id = dt;
  SELECT payment_id INTO pk FROM reservation_deposits WHERE id = dk;
  SELECT payment_id INTO px FROM reservation_deposits WHERE id = dx;
  SELECT max(journal_no) INTO jn FROM gl_journals;

  -- Nobody can run it from the app, not even an administrator.
  PERFORM pg_temp.as_user(adm);
  BEGIN PERFORM owner_purge_test_payment(pt, 'test'); RAISE EXCEPTION 'app user could purge'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM admin_delete_duplicate_payment(px, 'test entry');
  PERFORM pg_temp.as_user('');

  -- The owner, from the SQL editor.
  BEGIN PERFORM owner_purge_test_payment(pt, ''); RAISE EXCEPTION 'no reason accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  res := owner_purge_test_payment(pt, 'Test deposit while setting up');
  IF (res ->> 'journals_removed')::int <> 1 THEN RAISE EXCEPTION 'expected 1 journal removed: %', res; END IF;
  -- A payment already removed as a duplicate: its receipt and reversal journals and the deletion copy go too.
  res := owner_purge_test_payment(px, 'Test deposit while setting up');
  IF (res ->> 'journals_removed')::int <> 2 THEN RAISE EXCEPTION 'expected receipt + reversal removed: %', res; END IF;

  IF EXISTS (SELECT 1 FROM payments WHERE id IN (pt, px)) OR EXISTS (SELECT 1 FROM reservation_deposits WHERE id IN (dt, dx)) THEN RAISE EXCEPTION 'test rows left'; END IF;
  IF EXISTS (SELECT 1 FROM gl_journals WHERE source_id IN (pt::TEXT, px::TEXT)) THEN RAISE EXCEPTION 'test journals left'; END IF;
  IF EXISTS (SELECT 1 FROM payment_deletions WHERE payment_id = px) THEN RAISE EXCEPTION 'deletion copy left'; END IF;
  IF (SELECT count(*) FROM test_data_purges WHERE payment_id IN (pt, px)) <> 2 THEN RAISE EXCEPTION 'purge not logged'; END IF;
  -- The real deposit and its journal are untouched, and the ledger is exactly the real deposit.
  IF NOT EXISTS (SELECT 1 FROM payments WHERE id = pk) OR NOT EXISTS (SELECT 1 FROM gl_journals WHERE source_id = pk::TEXT) THEN RAISE EXCEPTION 'real deposit touched'; END IF;
  SELECT COALESCE(sum(l.credit - l.debit), 0) INTO liab FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '2200';
  IF liab <> 200 THEN RAISE EXCEPTION 'guest deposits should be 200, got %', liab; END IF;

  -- The guards are back on.
  BEGIN DELETE FROM gl_lines WHERE true; RAISE EXCEPTION 'gl_lines unlocked'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN DELETE FROM gl_journals WHERE true; RAISE EXCEPTION 'gl_journals unlocked'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN DELETE FROM payments WHERE id = pk; RAISE EXCEPTION 'payments unlocked'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN DELETE FROM test_data_purges WHERE true; RAISE EXCEPTION 'purge log unlocked'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  -- The purge switch only opens the rows of the payment it names.
  PERFORM set_config('app.purging_test_payment', pt::TEXT, true);
  BEGIN DELETE FROM gl_lines WHERE journal_id IN (SELECT id FROM gl_journals WHERE source_id = pk::TEXT); RAISE EXCEPTION 'other payment lines deletable'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN UPDATE gl_journals SET memo = 'x' WHERE source_id = pk::TEXT; RAISE EXCEPTION 'journal editable'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM set_config('app.purging_test_payment', '', true);

  -- A deposit counted at check-out is refused.
  INSERT INTO checkin_records (reservation_id, room_id, guest_name, id_type, id_number, deposit_amount, deposit_method, payment_confirmed, policy_acknowledged)
  VALUES (r2, 202, 'Real Guest', 'Passport', 'R1', 0, 'Cash', true, true) RETURNING id INTO cid;
  INSERT INTO checkout_settlements (room_id, guest_name, deposit_paid, stay_id, deposit_payment_id) VALUES (202, 'Real Guest', 200, gen_random_uuid(), pk);
  BEGIN PERFORM owner_purge_test_payment(pk, 'try'); RAISE EXCEPTION 'settled deposit erased'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  BEGIN PERFORM owner_purge_test_payment(gen_random_uuid(), 'nothing'); RAISE EXCEPTION 'unknown id accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  RAISE NOTICE 'owner purge test payment ok';
END $$;
