-- Tests for 20261230_guest_delete_scope.sql. Run after all migrations on a mock-auth Postgres (see own_orders.test.sql).
-- Deleting one guest must never remove another guest, even when they share a phone, an email or a name.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000e1', 'owner@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES ('00000000-0000-0000-0000-0000000000e1', 'The Owner', 'admin', 'Management');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

INSERT INTO rooms (id, room_number, type, status, price, capacity, housekeeping_status) VALUES
  (401, 401, 'Standard', 'Available', 300, 2, 'Clean'), (402, 402, 'Standard', 'Available', 300, 2, 'Clean'),
  (403, 403, 'Standard', 'Available', 300, 2, 'Clean'), (404, 404, 'Standard', 'Available', 300, 2, 'Clean');

DO $$
DECLARE owner TEXT := '00000000-0000-0000-0000-0000000000e1'; g RECORD; rid uuid; ok jsonb;
BEGIN
  PERFORM pg_temp.as_user(owner);
  -- Four unrelated guests that share contact details: one phone, one placeholder email, and one with nothing.
  FOR g IN SELECT * FROM (VALUES (401, 'Ama Mensah', '0240000000', 'none@x.com', 100),
                                 (402, 'Kofi Boateng', '0240000000', 'none@x.com', 0),
                                 (403, 'Efua Owusu', '0240000000', '', 50),
                                 (404, 'Yaw Darko', '', '', 0)) v(room, name, phone, email, dep) LOOP
    INSERT INTO reservations (room_id, room_number, guest_name, guest_phone, guest_email, check_in_date, check_out_date, status, room_type, room_price)
    VALUES (g.room, g.room, g.name, g.phone, g.email, now() - interval '1 hour', now() + interval '2 days', 'Reserved', 'Standard', 300) RETURNING id INTO rid;
    IF g.dep > 0 THEN PERFORM record_reservation_deposit(rid, g.dep, 'Cash', NULL); END IF;
    ok := check_in_reservation(rid);
    IF ok IS NULL THEN RAISE EXCEPTION 'check-in failed for %', g.name; END IF;
  END LOOP;
  IF (SELECT count(*) FROM guests) <> 4 THEN RAISE EXCEPTION 'expected four guests'; END IF;
END $$;

SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000e1', false),
       set_config('request.jwt.claim.session_id', '10000000-0000-0000-0000-0000000000e1', false) \gset
SELECT id AS ama FROM guests WHERE name = 'Ama Mensah' \gset
SELECT id AS kofi FROM guests WHERE name = 'Kofi Boateng' \gset
SELECT id AS efua FROM guests WHERE name = 'Efua Owusu' \gset
SELECT id AS yaw FROM guests WHERE name = 'Yaw Darko' \gset
SELECT set_config('t.ama', :'ama', false), set_config('t.kofi', :'kofi', false), set_config('t.efua', :'efua', false), set_config('t.yaw', :'yaw', false) \gset

-- 1. Deleting Ama removes Ama (her booking, deposit, payments and ledger entries) and nobody else.
SELECT permanently_delete_guest(:'ama') AS res \gset
SELECT set_config('t.res', :'res', false) \gset
DO $$
DECLARE res jsonb := current_setting('t.res')::jsonb; ama TEXT := current_setting('t.ama');
BEGIN
  IF res->'deleted_guest_ids' <> jsonb_build_array(ama) THEN RAISE EXCEPTION 'deleted more than the selected guest: %', res; END IF;
  IF (SELECT count(*) FROM guests) <> 3 THEN RAISE EXCEPTION 'other guests were removed'; END IF;
  IF EXISTS (SELECT 1 FROM guests WHERE id = ama::uuid) THEN RAISE EXCEPTION 'Ama still exists'; END IF;
  IF EXISTS (SELECT 1 FROM reservations WHERE guest_name = 'Ama Mensah') THEN RAISE EXCEPTION 'Ama booking remained'; END IF;
  IF (SELECT count(*) FROM reservations) <> 3 THEN RAISE EXCEPTION 'other bookings were removed'; END IF;
  IF (SELECT coalesce(sum(amount), 0) FROM reservation_deposits) <> 50 THEN RAISE EXCEPTION 'deposits wrong: %', (SELECT sum(amount) FROM reservation_deposits); END IF;
  IF (SELECT count(*) FROM payments) < 1 THEN RAISE EXCEPTION 'other payments were removed'; END IF;
  IF (SELECT status FROM rooms WHERE id = 401) <> 'Available' THEN RAISE EXCEPTION 'room 401 not freed'; END IF;
  IF (SELECT status FROM rooms WHERE id = 402) <> 'Occupied' THEN RAISE EXCEPTION 'room 402 freed'; END IF;
END $$;

-- 2. Same for a guest with no contact details at all.
SELECT permanently_delete_guest(:'yaw') AS res \gset
SELECT set_config('t.res', :'res', false) \gset
DO $$
BEGIN
  IF current_setting('t.res')::jsonb->'deleted_guest_ids' <> jsonb_build_array(current_setting('t.yaw')) THEN RAISE EXCEPTION 'Yaw delete touched others: %', current_setting('t.res'); END IF;
  IF (SELECT count(*) FROM guests) <> 2 THEN RAISE EXCEPTION 'expected two guests left'; END IF;
END $$;

-- 3. Kofi and Efua still share a phone; deleting Kofi leaves Efua with her booking and deposit.
SELECT permanently_delete_guest(:'kofi') AS res \gset
SELECT set_config('t.res', :'res', false) \gset
DO $$
BEGIN
  IF current_setting('t.res')::jsonb->'deleted_guest_ids' <> jsonb_build_array(current_setting('t.kofi')) THEN RAISE EXCEPTION 'Kofi delete touched others: %', current_setting('t.res'); END IF;
  IF NOT EXISTS (SELECT 1 FROM guests WHERE id = current_setting('t.efua')::uuid) THEN RAISE EXCEPTION 'Efua was removed'; END IF;
  IF NOT EXISTS (SELECT 1 FROM reservations WHERE guest_name = 'Efua Owusu') THEN RAISE EXCEPTION 'Efua booking removed'; END IF;
  IF (SELECT coalesce(sum(amount), 0) FROM reservation_deposits) <> 50 THEN RAISE EXCEPTION 'Efua deposit removed'; END IF;
END $$;

-- 4. A guest's own other booking (same name and phone) is still erased with the guest: that is the point of the function.
INSERT INTO reservations (room_id, room_number, guest_name, guest_phone, guest_email, check_in_date, check_out_date, status, room_type, room_price)
VALUES (403, 403, 'Efua Owusu', '0240000000', '', now() + interval '30 days', now() + interval '31 days', 'Reserved', 'Standard', 300);
SELECT permanently_delete_guest(:'efua') AS res \gset
SELECT set_config('t.res', :'res', false) \gset
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM reservations WHERE guest_name = 'Efua Owusu') THEN RAISE EXCEPTION 'Efua own bookings remained'; END IF;
  IF (SELECT count(*) FROM guests) <> 0 THEN RAISE EXCEPTION 'guests left over'; END IF;
END $$;

SELECT 'guest_delete_scope tests passed' AS result;
