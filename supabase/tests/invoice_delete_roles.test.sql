-- Tests for 20261210_invoice_delete_roles.sql. Run after all migrations on a mock-auth Postgres.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000f1', 'adm@x'), ('00000000-0000-0000-0000-0000000000f2', 'acc@x'),
  ('00000000-0000-0000-0000-0000000000f3', 'mgr@x'), ('00000000-0000-0000-0000-0000000000f4', 'desk@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'Admin', 'admin', 'Management'), ('00000000-0000-0000-0000-0000000000f2', 'Accountant', 'accountant', 'Accounting'),
  ('00000000-0000-0000-0000-0000000000f3', 'Manager', 'manager', 'Management'), ('00000000-0000-0000-0000-0000000000f4', 'Desk', 'staff', 'Front Office');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
DO $$
DECLARE u TEXT; n INT; id1 BIGINT;
BEGIN
  FOREACH u IN ARRAY ARRAY['00000000-0000-0000-0000-0000000000f1','00000000-0000-0000-0000-0000000000f2','00000000-0000-0000-0000-0000000000f3'] LOOP
    id1 := 900000 + floor(random()*90000)::int;
    INSERT INTO invoices (id, guest_name, room_number, check_in_date, check_out_date, amount, status) VALUES (id1, 'T', '1', current_date, current_date, 10, 'Pending');
    SET LOCAL ROLE authenticated;
    PERFORM pg_temp.as_user(u);
    DELETE FROM invoices WHERE id = id1;
    GET DIAGNOSTICS n = ROW_COUNT;
    RESET ROLE;
    IF n <> 1 THEN RAISE EXCEPTION 'user % could not delete an invoice', u; END IF;
  END LOOP;
  id1 := 900000 + floor(random()*90000)::int;
  INSERT INTO invoices (id, guest_name, room_number, check_in_date, check_out_date, amount, status) VALUES (id1, 'T', '1', current_date, current_date, 10, 'Pending');
  SET LOCAL ROLE authenticated;
  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000f4');
  DELETE FROM invoices WHERE id = id1;
  GET DIAGNOSTICS n = ROW_COUNT;
  RESET ROLE;
  IF n <> 0 THEN RAISE EXCEPTION 'front desk staff deleted an invoice'; END IF;
END $$;
SELECT 'ok';
