-- Tests for 20261229_reservation_deposit_cancellation.sql. Run after all migrations on a mock-auth Postgres (see own_orders.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000f1', 'boss@x'), ('00000000-0000-0000-0000-0000000000f2', 'desk@x'),
  ('00000000-0000-0000-0000-0000000000f3', 'acct@x'), ('00000000-0000-0000-0000-0000000000f4', 'owner@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'The Manager', 'manager', 'Management'), ('00000000-0000-0000-0000-0000000000f2', 'Front Desk', 'staff', 'Front Office'),
  ('00000000-0000-0000-0000-0000000000f3', 'The Accountant', 'accountant', 'Finance'), ('00000000-0000-0000-0000-0000000000f4', 'The Owner', 'admin', 'Management');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
-- Balance (credit - debit) of an account, optionally only for journals of the given deposits (their receipt and their settlement).
CREATE OR REPLACE FUNCTION pg_temp.bal(code TEXT, deps UUID[] DEFAULT NULL) RETURNS NUMERIC LANGUAGE sql AS $f$
  SELECT coalesce(sum(l.credit - l.debit), 0) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id JOIN gl_journals j ON j.id = l.journal_id
   WHERE a.code = $1 AND ($2 IS NULL
     OR (j.source_table = 'reservation_deposits' AND j.source_id = ANY (SELECT x::TEXT FROM unnest($2) x))
     OR (j.source_table = 'payments' AND j.source_id IN (SELECT d.payment_id::TEXT FROM reservation_deposits d WHERE d.id = ANY ($2))));
$f$;

GRANT ALL ON reservations, guests TO authenticated;
ALTER TABLE reservations DISABLE ROW LEVEL SECURITY;

DO $$
DECLARE boss TEXT := '00000000-0000-0000-0000-0000000000f1'; desk TEXT := '00000000-0000-0000-0000-0000000000f2';
  acct TEXT := '00000000-0000-0000-0000-0000000000f3'; owner TEXT := '00000000-0000-0000-0000-0000000000f4';
  ra uuid; rb uuid; rc uuid; rd uuid; da uuid; db_momo uuid; db_cash uuid; dc uuid; dd uuid; ap uuid; ap2 uuid; cid uuid; j jsonb; tax NUMERIC;
BEGIN
  PERFORM pg_temp.as_user(desk);
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (301, 301, 'Akosua', now() + interval '3 days', now() + interval '5 days', 'Reserved', 'Standard', 350) RETURNING id INTO ra;
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (302, 302, 'Kwabena', now() - interval '1 day', now() + interval '1 day', 'Confirmed', 'Standard', 350) RETURNING id INTO rb;
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (303, 303, 'Efua', now() - interval '1 hour', now() + interval '2 days', 'Reserved', 'Standard', 350) RETURNING id INTO rc;
  INSERT INTO reservations (room_id, room_number, guest_name, check_in_date, check_out_date, status, room_type, room_price)
  VALUES (304, 304, 'Yaw', now() + interval '7 days', now() + interval '8 days', 'Reserved', 'Standard', 350) RETURNING id INTO rd;
  da := record_reservation_deposit(ra, 300, 'Cash', NULL);
  db_momo := record_reservation_deposit(rb, 200, 'MTN MoMo', 'MM-CXL-1');
  db_cash := record_reservation_deposit(rb, 100, 'Cash', NULL);
  dc := record_reservation_deposit(rc, 150, 'Cash', NULL);
  dd := record_reservation_deposit(rd, 50, 'Cash', NULL);
  IF pg_temp.bal('2200') <> 800 THEN RAISE EXCEPTION 'deposits not held in 2200: %', pg_temp.bal('2200'); END IF;

  -- a live booking keeps its deposit for check-in
  PERFORM pg_temp.as_user(boss);
  BEGIN PERFORM settle_reservation_deposit(dc, 'forfeit', 'Guest changed their mind'); RAISE EXCEPTION 'settled a live booking'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- A and D are cancelled, B is a no-show
  UPDATE reservations SET status = 'Cancelled', cancellation_reason = 'Guest cancelled', cancelled_at = now() WHERE id IN (ra, rd);
  UPDATE reservations SET status = 'No-Show', no_show_at = now() WHERE id = rb;
  IF (SELECT count(*) FROM list_cancelled_deposits()) <> 3 OR (SELECT sum(amount) FROM list_cancelled_deposits()) <> 650 THEN
    RAISE EXCEPTION 'to-settle list wrong: %', (SELECT jsonb_agg(x) FROM list_cancelled_deposits() x);
  END IF;
  IF (SELECT count(*) FROM get_reservation_deposits(rb) WHERE outcome IS NULL AND refund_request = 'none') <> 2 THEN RAISE EXCEPTION 'status list wrong'; END IF;

  -- front desk can ask but cannot settle
  PERFORM pg_temp.as_user(desk);
  BEGIN PERFORM settle_reservation_deposit(da, 'forfeit', 'Late cancellation'); RAISE EXCEPTION 'desk settled a deposit'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN PERFORM request_deposit_refund(da, 'no'); RAISE EXCEPTION 'refund request without a reason'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- REFUND: needs an approved refund request, decided by someone other than the requester and the person paying out
  PERFORM pg_temp.as_user(acct);
  BEGIN PERFORM settle_reservation_deposit(da, 'refund', 'Cancelled in good time'); RAISE EXCEPTION 'refund without approval'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(desk);
  ap := request_deposit_refund(da, 'Cancelled three days before arrival');
  IF request_deposit_refund(da, 'Asked again by mistake') <> ap THEN RAISE EXCEPTION 'a second request was filed while one is pending'; END IF;
  IF (SELECT refund_request FROM get_reservation_deposits(ra)) <> 'pending' THEN RAISE EXCEPTION 'pending request not shown'; END IF;
  PERFORM pg_temp.as_user(boss);
  UPDATE approval_requests SET status = 'approved' WHERE id = ap;
  BEGIN PERFORM settle_reservation_deposit(da, 'refund', 'Cancelled in good time'); RAISE EXCEPTION 'approver paid out their own approval'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(acct);
  j := settle_reservation_deposit(da, 'refund', 'Cancelled in good time');
  IF j->>'outcome' <> 'refunded' OR (j->>'refund_approval_id')::uuid <> ap OR j->>'settled_at' IS NULL THEN RAISE EXCEPTION 'refund not recorded: %', j; END IF;
  IF pg_temp.bal('2200', ARRAY[da]) <> 0 OR pg_temp.bal('1000', ARRAY[da]) <> 0 THEN RAISE EXCEPTION 'refund journal wrong'; END IF;
  IF (SELECT count(*) FROM gl_journals WHERE source_table = 'reservation_deposits' AND source_id = da::TEXT AND source_event = 'refund' AND approval_id = ap) <> 1 THEN
    RAISE EXCEPTION 'refund journal not linked to its approval';
  END IF;

  -- no second settlement of any kind
  BEGIN PERFORM settle_reservation_deposit(da, 'refund', 'Trying it twice'); RAISE EXCEPTION 'refunded twice'; EXCEPTION WHEN SQLSTATE '23505' THEN NULL; END;
  BEGIN PERFORM settle_reservation_deposit(da, 'forfeit', 'Trying to keep it too'); RAISE EXCEPTION 'refunded then kept'; EXCEPTION WHEN SQLSTATE '23505' THEN NULL; END;
  BEGIN PERFORM request_deposit_refund(da, 'Another refund please'); RAISE EXCEPTION 'refund requested after refund'; EXCEPTION WHEN SQLSTATE '23505' THEN NULL; END;

  -- a rejected request does not pay out; a fresh approved one does, back to mobile money
  ap := request_deposit_refund(db_momo, 'No-show, but the guest was hospitalised');
  PERFORM pg_temp.as_user(boss);
  UPDATE approval_requests SET status = 'rejected', decision_note = 'Policy says no refund' WHERE id = ap;
  PERFORM pg_temp.as_user(acct);
  BEGIN PERFORM settle_reservation_deposit(db_momo, 'refund', 'Hospitalised'); RAISE EXCEPTION 'paid on a rejected request'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  ap2 := request_deposit_refund(db_momo, 'Hospital letter received, asking again');
  IF ap2 = ap THEN RAISE EXCEPTION 'rejected request reused'; END IF;
  PERFORM pg_temp.as_user(owner);
  UPDATE approval_requests SET status = 'approved' WHERE id = ap2;
  PERFORM pg_temp.as_user(boss);
  PERFORM settle_reservation_deposit(db_momo, 'refund', 'Hospital letter received');
  IF pg_temp.bal('1010', ARRAY[db_momo]) <> 0 OR pg_temp.bal('2200', ARRAY[db_momo]) <> 0 THEN RAISE EXCEPTION 'momo refund not credited back to 1010'; END IF;
  IF pg_temp.bal('1000', ARRAY[db_momo]) <> 0 THEN RAISE EXCEPTION 'momo refund touched cash'; END IF;

  -- FORFEIT: kept as a cancellation fee, taxed like room revenue
  PERFORM pg_temp.as_user(acct);
  j := settle_reservation_deposit(db_cash, 'forfeit', 'No-show: deposit kept under the policy');
  IF j->>'outcome' <> 'forfeited' OR j->>'refund_approval_id' IS NOT NULL THEN RAISE EXCEPTION 'forfeit not recorded: %', j; END IF;
  tax := (tax_split(100, 'rooms')->>'tax')::NUMERIC;
  IF tax <= 0 THEN RAISE EXCEPTION 'rooms should be taxed in the default settings'; END IF;
  IF pg_temp.bal('4050', ARRAY[db_cash]) <> 100 - tax THEN RAISE EXCEPTION '4050 got %, expected %', pg_temp.bal('4050', ARRAY[db_cash]), 100 - tax; END IF;
  IF pg_temp.bal('2110', ARRAY[db_cash]) <= 0 OR pg_temp.bal('2140', ARRAY[db_cash]) <= 0 THEN RAISE EXCEPTION 'tax components not credited'; END IF;
  IF pg_temp.bal('2200', ARRAY[db_cash]) <> 0 THEN RAISE EXCEPTION 'forfeit left money in 2200'; END IF;
  IF (SELECT sum(l.debit) - sum(l.credit) FROM gl_lines l JOIN gl_journals g ON g.id = l.journal_id WHERE g.source_table = 'reservation_deposits') <> 0 THEN
    RAISE EXCEPTION 'unbalanced settlement journal';
  END IF;
  BEGIN PERFORM settle_reservation_deposit(db_cash, 'forfeit', 'Again'); RAISE EXCEPTION 'kept twice'; EXCEPTION WHEN SQLSTATE '23505' THEN NULL; END;
  BEGIN PERFORM settle_reservation_deposit(db_cash, 'refund', 'Now refund it'); RAISE EXCEPTION 'kept then refunded'; EXCEPTION WHEN SQLSTATE '23505' THEN NULL; END;
  BEGIN PERFORM settle_reservation_deposit(dd, 'maybe', 'Not a choice'); RAISE EXCEPTION 'unknown outcome accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- a settled deposit is final, even for the database owner
  BEGIN UPDATE reservation_deposits SET settle_reason = 'edited' WHERE id = da; RAISE EXCEPTION 'settled deposit edited'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN DELETE FROM reservation_deposits WHERE id = dd; RAISE EXCEPTION 'deposit deleted'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;

  -- a cancelled booking holding a deposit cannot be deleted until the deposit is settled
  BEGIN DELETE FROM reservations WHERE id = rd; RAISE EXCEPTION 'booking with a held deposit deleted'; EXCEPTION WHEN SQLSTATE '23503' THEN NULL; END;
  PERFORM settle_reservation_deposit(dd, 'keep', 'Cancelled the day before arrival');
  DELETE FROM reservations WHERE id = rd;

  -- 2200 nets to zero for every cancelled / no-show booking and holds only the live booking's deposit
  IF pg_temp.bal('2200', ARRAY[da, db_momo, db_cash, dd]) <> 0 THEN RAISE EXCEPTION '2200 not cleared: %', pg_temp.bal('2200', ARRAY[da, db_momo, db_cash, dd]); END IF;
  IF pg_temp.bal('2200') <> 150 THEN RAISE EXCEPTION '2200 holds % instead of the live 150', pg_temp.bal('2200'); END IF;
  IF EXISTS (SELECT 1 FROM list_cancelled_deposits()) THEN RAISE EXCEPTION 'to-settle list not empty'; END IF;

  -- a settled deposit is never applied at a later check-in, even if the booking comes back
  UPDATE reservations SET status = 'Reserved' WHERE id = rb;
  INSERT INTO checkin_records (reservation_id, room_id, guest_name, id_type, id_number, deposit_amount, payment_confirmed, policy_acknowledged)
  VALUES (rb, 302, 'Kwabena', 'Passport', 'K1', 0, true, true) RETURNING id INTO cid;
  IF EXISTS (SELECT 1 FROM reservation_deposits WHERE reservation_id = rb AND applied_checkin_id IS NOT NULL) THEN RAISE EXCEPTION 'settled deposit applied at check-in'; END IF;
  IF checkin_deposit_total(cid) <> 0 THEN RAISE EXCEPTION 'settled deposit counted on the folio: %', checkin_deposit_total(cid); END IF;
  -- the live booking still gets its deposit, and once applied it cannot be settled as a cancellation
  INSERT INTO checkin_records (reservation_id, room_id, guest_name, id_type, id_number, deposit_amount, payment_confirmed, policy_acknowledged)
  VALUES (rc, 303, 'Efua', 'Passport', 'E1', 0, true, true) RETURNING id INTO cid;
  IF checkin_deposit_total(cid) <> 150 THEN RAISE EXCEPTION 'live deposit not applied'; END IF;
  UPDATE reservations SET status = 'Cancelled' WHERE id = rc;
  BEGIN PERFORM settle_reservation_deposit(dc, 'forfeit', 'Applied already'); RAISE EXCEPTION 'applied deposit settled'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
END $$;
\echo reservation_deposit_cancellation: ok
