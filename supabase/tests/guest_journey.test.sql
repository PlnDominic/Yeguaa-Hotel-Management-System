-- Acceptance test: one guest's stay from booking to check-out, run against the full
-- migrated schema the way the screens drive it. Each step runs as the staff member who
-- does it in the hotel, through the same table writes and RPCs the app calls, with row
-- level security on (SET ROLE authenticated). Run with: npm run test:sql
--
--   1. Front desk books room 201 for Akosua and takes a GH₵200 cash deposit.
--   2. Front desk checks her in (housekeeping must have the room Clean first).
--   3. A waiter sends a room-service order: one kitchen dish and one drink.
--   4. The kitchen cooks the dish and the waiter delivers it.
--   5. The accountant opens the folio and settles the stay, paying what it shows in cash.
--   6. The room is freed and sent to housekeeping; the books balance.
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'desk@journey'),
  ('00000000-0000-0000-0000-0000000000f2', 'waiter@journey'),
  ('00000000-0000-0000-0000-0000000000f3', 'chef@journey'),
  ('00000000-0000-0000-0000-0000000000f4', 'accounts@journey');
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@journey';
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'Esi Front Desk', 'staff', 'Front Desk'),
  ('00000000-0000-0000-0000-0000000000f2', 'Kwesi Waiter', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000f3', 'Chef Yaw', 'staff', 'Kitchen'),
  ('00000000-0000-0000-0000-0000000000f4', 'Abena Accounts', 'accountant', 'Accounting');
INSERT INTO restaurant_menu_items (id, name, price, station) VALUES
  ('00000000-0000-0000-0000-00000000aa01', 'Banku & tilapia', 80, 'kitchen'),
  ('00000000-0000-0000-0000-00000000aa02', 'Malt drink', 15, 'bar');

-- Act as a staff member: the JWT claims PostgREST would set, and the API role.
CREATE FUNCTION pg_temp.as_staff(u TEXT) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', u, 'role', 'authenticated',
    'session_id', '1' || substr(u, 2))::text, false);
  PERFORM set_config('request.jwt.claim.sub', u, false);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', false);
  PERFORM set_config('request.jwt.claim.session_id', '1' || substr(u, 2), false);
  PERFORM set_config('role', 'authenticated', false);
END $f$;
-- Back to the test's own superuser with no request claims, for setup and checks.
CREATE FUNCTION pg_temp.as_system() RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM set_config('role', 'none', false);
  PERFORM set_config('request.jwt.claims', '', false);
  PERFORM set_config('request.jwt.claim.sub', '', false);
  PERFORM set_config('request.jwt.claim.role', '', false);
  PERFORM set_config('request.jwt.claim.session_id', '', false);
END $f$;
CREATE FUNCTION pg_temp.expect(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL %', label; END IF;
  RAISE NOTICE 'PASS %', label;
END $f$;

CREATE FUNCTION pg_temp.raises(q TEXT) RETURNS BOOLEAN LANGUAGE plpgsql AS $f$
BEGIN EXECUTE q; RETURN false; EXCEPTION WHEN OTHERS THEN RETURN true; END $f$;

\set desk '''00000000-0000-0000-0000-0000000000f1'''
\set waiter '''00000000-0000-0000-0000-0000000000f2'''
\set chef '''00000000-0000-0000-0000-0000000000f3'''
\set accounts '''00000000-0000-0000-0000-0000000000f4'''

-- 1. Booking and deposit (NewReservationModal -> reservations insert + record_reservation_deposit)
SELECT pg_temp.as_staff(:desk);
INSERT INTO reservations (room_id, room_number, room_type, guest_name, guest_phone, check_in_date, check_out_date,
  status, payment_method, payment_status, adults, room_price)
VALUES (201, 201, 'Standard', 'Akosua Journey', '0240000001', now(), now() + interval '2 days',
  'Reserved', 'Cash', 'Pending', 1, 350);
SELECT id AS reservation FROM reservations WHERE guest_name = 'Akosua Journey' \gset
SELECT record_reservation_deposit(:'reservation', 200, 'Cash', NULL);
SELECT pg_temp.as_system();
SELECT pg_temp.expect('booking marks the room Reserved', (SELECT status FROM rooms WHERE id = 201) = 'Reserved');
SELECT pg_temp.expect('deposit is receipted and held as a guest deposit',
  (SELECT count(*) FROM payments WHERE source_table = 'reservation_deposits' AND amount = 200) = 1
  AND (SELECT sum(l.credit - l.debit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '2200') = 200);

-- 2. Check-in (ReservationsList -> check_in_reservation). A dirty room is refused first.
UPDATE rooms SET housekeeping_status = 'Dirty' WHERE id = 201;
SELECT pg_temp.as_staff(:desk);
DO $$ BEGIN
  PERFORM check_in_reservation((SELECT id FROM reservations WHERE guest_name = 'Akosua Journey'));
  RAISE EXCEPTION 'FAIL a dirty room was checked into';
EXCEPTION WHEN OTHERS THEN
  IF SQLERRM LIKE 'FAIL%' THEN RAISE; END IF;
  RAISE NOTICE 'PASS a room that is not clean cannot be checked into';
END $$;
SELECT pg_temp.as_system();
UPDATE rooms SET housekeeping_status = 'Clean' WHERE id = 201;
SELECT pg_temp.as_staff(:desk);
SELECT check_in_reservation(:'reservation') IS NOT NULL AS checked_in \gset
SELECT pg_temp.as_system();
SELECT pg_temp.expect('check-in returns a result', :'checked_in'::boolean);
SELECT pg_temp.expect('reservation is Checked In and the room Occupied',
  (SELECT status FROM reservations WHERE id = :'reservation') = 'Checked In'
  AND (SELECT status FROM rooms WHERE id = 201) = 'Occupied');
SELECT pg_temp.expect('the guest is in house on room 201', public.room_has_checked_in_guest('201'));

-- 3. Room-service order from the bar screen: one kitchen dish, one drink
SELECT pg_temp.as_staff(:waiter);
INSERT INTO restaurant_orders (order_type, room_number, status, total_amount, payment_status, payment_method)
VALUES ('room-service', 201, 'pending', 95, 'unpaid', 'Room charge');
SELECT id AS order_id FROM restaurant_orders WHERE room_number = 201 AND order_type = 'room-service' \gset
INSERT INTO restaurant_order_items (order_id, menu_item_id, quantity, unit_price, total_price) VALUES
  (:'order_id', '00000000-0000-0000-0000-00000000aa01', 1, 80, 80),
  (:'order_id', '00000000-0000-0000-0000-00000000aa02', 1, 15, 15);
SELECT pg_temp.as_system();
SELECT id AS dish FROM restaurant_order_items WHERE order_id = :'order_id' AND menu_item_id = '00000000-0000-0000-0000-00000000aa01' \gset
SELECT pg_temp.expect('the dish goes to the kitchen queue and the drink is served at once',
  (SELECT status FROM restaurant_order_items WHERE id = :'dish') = 'pending'
  AND (SELECT status FROM restaurant_order_items WHERE order_id = :'order_id' AND id <> :'dish') = 'delivered');

-- 4. Kitchen screen (KitchenPage -> kitchen_queue / kitchen_advance): the chef cooks,
--    the waiter who took the order carries it to the room.
SELECT pg_temp.as_staff(:chef);
SELECT pg_temp.expect('the chef sees only the dish in the queue',
  (SELECT jsonb_agg(q ->> 'item_id') FROM jsonb_array_elements(kitchen_queue()) q) = jsonb_build_array(:'dish'));
SELECT kitchen_advance(:'dish', 'preparing');
SELECT kitchen_advance(:'dish', 'ready');
SELECT pg_temp.as_staff(:waiter);
SELECT kitchen_advance(:'dish', 'delivered');
SELECT pg_temp.as_system();
SELECT pg_temp.expect('the dish ends up delivered', (SELECT status FROM restaurant_order_items WHERE id = :'dish') = 'delivered');

-- 5. Check-out (CheckoutSettlementModal -> checkout_folio + settle_checkout)
SELECT pg_temp.as_staff(:accounts);
SELECT checkout_folio(201) AS folio \gset
SELECT (:'folio'::jsonb ->> 'stay_id') AS stay,
       (:'folio'::jsonb ->> 'room_total')::numeric + (:'folio'::jsonb ->> 'extras_total')::numeric
         - (:'folio'::jsonb ->> 'deposit_paid')::numeric AS balance \gset
SELECT pg_temp.as_system();
SELECT pg_temp.expect('the folio holds the night at GH₵350 and the GH₵95 room-service order',
  (:'folio'::jsonb ->> 'room_total')::numeric = 350
  AND (:'folio'::jsonb ->> 'extras_total')::numeric = 95);
-- The GH₵200 advance deposit should also be on the folio. It is not today, so that
-- check lives in advance_deposit_on_folio.test.sql (listed as a known failure).
-- Front desk takes the full payment itself: no manager confirmation needed when it settles the bill.
SELECT pg_temp.as_staff(:desk);
SELECT pg_temp.expect('front desk cannot check out with a part payment unless a manager confirms it',
  pg_temp.raises(format('SELECT settle_checkout(201, %L, 0, ''[]''::jsonb, 10, ''Cash'', NULL)', :'stay')));
SELECT settle_checkout(201, :'stay', 0, '[]'::jsonb, :'balance', 'Cash', NULL) AS settlement \gset
SELECT pg_temp.as_system();

-- 6. After check-out
SELECT pg_temp.expect('the stay is settled with nothing owing', (:'settlement'::jsonb ->> 'balance')::numeric = 0);
SELECT pg_temp.expect('reservation is Checked Out', (SELECT status FROM reservations WHERE id = :'reservation') = 'Checked Out');
SELECT pg_temp.expect('the room is Available and waiting for housekeeping',
  (SELECT status = 'Available' AND housekeeping_status = 'Dirty' FROM rooms WHERE id = 201));
SELECT pg_temp.expect('the room-service order is paid from the folio',
  (SELECT payment_status FROM restaurant_orders WHERE id = :'order_id') = 'paid');
SELECT pg_temp.expect('the guest is no longer in house', NOT public.room_has_checked_in_guest('201'));
SELECT pg_temp.expect('every journal balances',
  NOT EXISTS (SELECT 1 FROM gl_lines GROUP BY journal_id HAVING sum(debit) <> sum(credit)));
SELECT pg_temp.as_staff(:accounts);
SELECT settle_checkout(201, :'stay', 0, '[]'::jsonb, 0, NULL, NULL) ->> 'id' AS second_settlement \gset
SELECT pg_temp.as_system();
SELECT pg_temp.expect('pressing Settle again returns the same settlement and records nothing new',
  :'second_settlement' = (:'settlement'::jsonb ->> 'id')
  AND (SELECT count(*) FROM checkout_settlements WHERE stay_id = :'stay') = 1);

\echo guest_journey: ok
