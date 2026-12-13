-- Tests for 20261211_accountant_billing_edit.sql. Run after all migrations on a mock-auth Postgres.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000a2', 'acc2@x'), ('00000000-0000-0000-0000-0000000000a3', 'mgr2@x'), ('00000000-0000-0000-0000-0000000000a4', 'desk2@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000a2', 'Accountant', 'accountant', 'Front Office'),
  ('00000000-0000-0000-0000-0000000000a3', 'Manager', 'manager', 'Management'), ('00000000-0000-0000-0000-0000000000a4', 'Desk', 'staff', 'Housekeeping');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
DO $$
BEGIN
  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000a2');
  IF NOT app_notification_scope('manage_billing', ARRAY['frontdesk','finance','accounting']) THEN RAISE EXCEPTION 'accountant cannot edit billing'; END IF;
  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000a3');
  IF NOT app_notification_scope('manage_billing', ARRAY['frontdesk','finance','accounting']) THEN RAISE EXCEPTION 'manager cannot edit billing'; END IF;
  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000a4');
  IF app_notification_scope('manage_billing', ARRAY['finance','accounting']) THEN RAISE EXCEPTION 'housekeeping staff can edit finance'; END IF;
END $$;
SELECT 'ok';
