-- A deposit taken when the room is booked must reach the check-out folio when the guest
-- is checked in with the reservation list's Check in button (check_in_reservation).
-- Known failure on 18th December 2026: check_in_reservation writes no checkin_records
-- row, so apply_advance_deposits never runs and the folio shows deposit_paid = 0.
-- Listed in KNOWN_FAILING in run-sql-tests.sh until that is fixed.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000f1', 'desk@deposit');
INSERT INTO auth.sessions (id, user_id) VALUES ('10000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-0000000000f1');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES ('00000000-0000-0000-0000-0000000000f1', 'Esi Front Desk', 'staff', 'Front Desk');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000f1', false),
       set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000f1","role":"authenticated","session_id":"10000000-0000-0000-0000-0000000000f1"}', false);
SET ROLE authenticated;
INSERT INTO reservations (room_id, room_number, room_type, guest_name, check_in_date, check_out_date, status, room_price)
VALUES (201, 201, 'Standard', 'Kojo Deposit', now(), now() + interval '1 day', 'Reserved', 350);
SELECT id AS reservation FROM reservations WHERE guest_name = 'Kojo Deposit' \gset
SELECT record_reservation_deposit(:'reservation', 200, 'Cash', NULL);
SELECT check_in_reservation(:'reservation');
SELECT (checkout_folio(201) ->> 'deposit_paid')::numeric AS deposit_on_folio \gset
RESET ROLE;
CREATE FUNCTION pg_temp.expect(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %', label; END IF;
  RAISE NOTICE 'PASS %', label;
END $f$;
SELECT pg_temp.expect('the GH₵200 advance deposit reaches the folio (folio shows ' || :'deposit_on_folio' || ')',
  :'deposit_on_folio'::numeric = 200);
