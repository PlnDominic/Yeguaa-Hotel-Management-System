-- Tests for 20261229_delete_duplicate_deposit.sql. Run after all migrations on a mock-auth Postgres (see admin_delete_duplicate_payment.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000f1', 'adm@x'), ('00000000-0000-0000-0000-0000000000f2', 'desk@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'Admin', 'admin', 'Management'), ('00000000-0000-0000-0000-0000000000f2', 'Front Desk', 'staff', 'Front Office');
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
DECLARE adm TEXT := '00000000-0000-0000-0000-0000000000f1'; desk TEXT := '00000000-0000-0000-0000-0000000000f2';
  r1 uuid; r2 uuid; d1 uuid; d2 uuid; d3 uuid; d4 uuid; p2 uuid; p4 uuid; cid uuid; net numeric; liab numeric;
BEGIN
  -- Booking 1: the same advance deposit recorded twice, guest not arrived yet.
  PERFORM pg_temp.as_user(desk);
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (201, 201, 'Esi', now() + interval '1 day', now() + interval '3 days', 'Reserved', 'Standard', 300) RETURNING id INTO r1;
  d1 := record_reservation_deposit(r1, 300, 'Cash', NULL);
  d2 := record_reservation_deposit(r1, 300, 'Cash', NULL);
  SELECT payment_id INTO p2 FROM reservation_deposits WHERE id = d2;

  SET LOCAL ROLE authenticated;
  BEGIN PERFORM admin_delete_duplicate_payment(p2, 'duplicate'); RAISE EXCEPTION 'front desk could delete'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM pg_temp.as_user(adm);
  PERFORM admin_delete_duplicate_payment(p2, 'Recorded twice');
  RESET ROLE;

  IF EXISTS (SELECT 1 FROM payments WHERE id = p2) OR EXISTS (SELECT 1 FROM reservation_deposits WHERE id = d2) THEN RAISE EXCEPTION 'duplicate deposit not removed'; END IF;
  IF (SELECT count(*) FROM reservation_deposits WHERE reservation_id = r1) <> 1 THEN RAISE EXCEPTION 'the real deposit must stay'; END IF;
  SELECT COALESCE(sum(l.credit - l.debit), 0) INTO net FROM gl_lines l JOIN gl_journals j ON j.id = l.journal_id JOIN gl_accounts a ON a.id = l.account_id
   WHERE j.source_table = 'payments' AND j.source_id = p2::TEXT AND a.code = '2200';
  IF net <> 0 THEN RAISE EXCEPTION 'guest deposits not netted to zero: %', net; END IF;
  IF (SELECT reservation_deposit ->> 'id' FROM payment_deletions WHERE payment_id = p2) IS DISTINCT FROM d2::TEXT THEN RAISE EXCEPTION 'deposit not kept in the audit copy'; END IF;

  -- Booking 2: duplicate found after check-in but before check-out: still removable, and the folio counts only what is left.
  PERFORM pg_temp.as_user(desk);
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (202, 202, 'Kwame', now() - interval '1 hour', now() + interval '2 days', 'Reserved', 'Standard', 300) RETURNING id INTO r2;
  d3 := record_reservation_deposit(r2, 150, 'Cash', NULL);
  d4 := record_reservation_deposit(r2, 150, 'Cash', NULL);
  SELECT payment_id INTO p4 FROM reservation_deposits WHERE id = d4;
  INSERT INTO checkin_records (reservation_id, room_id, guest_name, id_type, id_number, deposit_amount, deposit_method, payment_confirmed, policy_acknowledged)
  VALUES (r2, 202, 'Kwame', 'Passport', 'K1', 0, 'Cash', true, true) RETURNING id INTO cid;
  IF checkin_deposit_total(cid) <> 300 THEN RAISE EXCEPTION 'setup: expected 300 held, got %', checkin_deposit_total(cid); END IF;
  PERFORM pg_temp.as_user(adm);
  PERFORM admin_delete_duplicate_payment(p4, 'Recorded twice');
  IF checkin_deposit_total(cid) <> 150 THEN RAISE EXCEPTION 'folio still counts the duplicate: %', checkin_deposit_total(cid); END IF;

  -- After check-out the deposit is part of the settlement: refused.
  INSERT INTO checkout_settlements (room_id, guest_name, deposit_paid, stay_id, deposit_payment_id)
  VALUES (202, 'Kwame', 150, gen_random_uuid(), checkin_deposit_ref(cid));
  BEGIN PERFORM admin_delete_duplicate_payment(checkin_deposit_ref(cid), 'try'); RAISE EXCEPTION 'settled deposit deleted'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;

  -- The ledger's guest-deposit liability equals the deposits still held.
  SELECT COALESCE(sum(l.credit - l.debit), 0) INTO liab FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id
    JOIN gl_journals j ON j.id = l.journal_id WHERE a.code = '2200' AND j.source_table = 'payments';
  IF liab <> (SELECT sum(amount) FROM reservation_deposits WHERE reservation_id IN (r1, r2)) THEN RAISE EXCEPTION 'liability % does not match deposits held', liab; END IF;
  RAISE NOTICE 'delete duplicate deposit ok';
END $$;
