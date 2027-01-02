-- Nightly room revenue: nights are booked while the guest is in house, check-out clears them and books nothing twice.
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'desk@nights'), ('00000000-0000-0000-0000-0000000000e4', 'accounts@nights');
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@nights';
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'Esi Desk', 'staff', 'Front Desk'),
  ('00000000-0000-0000-0000-0000000000e4', 'Abena Accounts', 'accountant', 'Accounting');

CREATE FUNCTION pg_temp.as_staff(u TEXT) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', u, 'role', 'authenticated', 'session_id', '1' || substr(u, 2))::text, false);
  PERFORM set_config('request.jwt.claim.sub', u, false);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', false);
  PERFORM set_config('request.jwt.claim.session_id', '1' || substr(u, 2), false);
  PERFORM set_config('role', 'authenticated', false);
END $f$;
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
CREATE FUNCTION pg_temp.bal(c TEXT) RETURNS NUMERIC LANGUAGE sql AS $f$
  SELECT coalesce(sum(l.debit - l.credit), 0) FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE a.code = c;
$f$;

\set desk '''00000000-0000-0000-0000-0000000000e1'''
\set accounts '''00000000-0000-0000-0000-0000000000e4'''
UPDATE rooms SET price = 350, housekeeping_status = 'Clean' WHERE id IN (201, 202);

-- A guest who arrived three days ago and is due out today (the scenario: 3 nights at 350).
SELECT pg_temp.as_staff(:desk);
INSERT INTO guests (name, last_name, phone, room, check_in, check_out, status)
VALUES ('Kofi Nights', 'Nights', '0240000009', '201', now() - interval '3 days', now(), 'Checked In');
SELECT pg_temp.as_system();
SELECT pg_temp.expect('three nights are booked at check-in, not the leaving day', (SELECT count(*) = 3 AND sum(amount) = 1050 FROM room_night_postings));
SELECT pg_temp.expect('the guest owes 1,050 and the books balance', pg_temp.bal('1100') = 1050
  AND NOT EXISTS (SELECT 1 FROM gl_lines GROUP BY journal_id HAVING sum(debit) <> sum(credit)));
SELECT pg_temp.expect('each night says who, where and which night', EXISTS (SELECT 1 FROM gl_journals
  WHERE memo LIKE 'Room night 1 of 3: room %Kofi Nights%rate GHS 350.00%checked in by Esi Desk'));
SELECT pg_temp.as_staff(:desk);
SELECT pg_temp.expect('running again books nothing', post_room_nights() = 0);

SELECT checkout_folio(201) AS folio \gset
SELECT pg_temp.as_system();
SELECT pg_temp.expect('check-out bills three calendar nights', (:'folio'::jsonb ->> 'room_total')::numeric = 1050);
SELECT pg_temp.as_staff(:desk);
SELECT settle_checkout(201, (:'folio'::jsonb ->> 'stay_id')::uuid, 0, '[]'::jsonb, 1050, 'Cash', NULL);
SELECT pg_temp.as_system();
SELECT pg_temp.expect('the debt is cleared and cash received', pg_temp.bal('1100') = 0 AND pg_temp.bal('1000') = 1050);
SELECT pg_temp.expect('revenue and tax add to 1,050 once only',
  -(pg_temp.bal('4000') + pg_temp.bal('2110') + pg_temp.bal('2120') + pg_temp.bal('2130') + pg_temp.bal('2140') + pg_temp.bal('2100')) = 1050);
SELECT pg_temp.expect('the payment entry says how it was taken', EXISTS (SELECT 1 FROM gl_journals
  WHERE source_table = 'checkout_settlements' AND memo LIKE '%received GHS 1050.00 by cash%taken by Esi Desk'));
SELECT pg_temp.as_staff(:accounts);
SELECT room_day_details(current_date) AS details \gset
SELECT pg_temp.as_system();
SELECT pg_temp.expect('the day lists the money with the room', :'details'::jsonb -> 'money' -> 0 ->> 'taken_by' = 'Esi Desk'
  AND :'details'::jsonb -> 'money' -> 0 ->> 'room_number' IS NOT NULL);

-- A late fee is the only new revenue at check-out; a deleted check-in is reversed.
SELECT pg_temp.as_staff(:desk);
INSERT INTO guests (name, last_name, room, check_in, check_out, status)
VALUES ('Yaa Delete', 'Delete', '202', now() - interval '1 day', now() + interval '1 day', 'Checked In');
SELECT pg_temp.as_system();
SELECT pg_temp.expect('two nights booked so far', (SELECT count(*) FROM room_night_postings n JOIN guests g ON g.folio_stay_id = n.stay_id WHERE g.name = 'Yaa Delete') = 2);
DELETE FROM guests WHERE name = 'Yaa Delete';
SELECT pg_temp.expect('deleting the check-in reverses its nights', pg_temp.bal('1100') = 0);

\echo nightly_room_revenue: ok
