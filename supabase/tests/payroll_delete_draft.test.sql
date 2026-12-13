-- Tests for 20261217_delete_draft_payroll.sql.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000c1', 'hr@x'), ('00000000-0000-0000-0000-0000000000c2', 'desk@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000c1', 'HR', 'manager', 'HR'), ('00000000-0000-0000-0000-0000000000c2', 'Desk', 'staff', 'Front Office');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
SELECT set_config('app.payroll_fn', '1', false);
INSERT INTO payroll_runs (id, month, status) VALUES ('bbbbbbbb-0000-0000-0000-000000000001', '2026-11-01', 'draft'), ('bbbbbbbb-0000-0000-0000-000000000002', '2026-10-01', 'approved');
SELECT set_config('app.payroll_fn', '', false);
DO $$
BEGIN
  SET LOCAL ROLE authenticated;
  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000c2');
  BEGIN PERFORM public.payroll_delete_draft('bbbbbbbb-0000-0000-0000-000000000001', 'wrong month'); RAISE EXCEPTION 'desk could delete'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN DELETE FROM payroll_runs WHERE id = 'bbbbbbbb-0000-0000-0000-000000000001'; RAISE EXCEPTION 'direct delete allowed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000c1');
  BEGIN PERFORM public.payroll_delete_draft('bbbbbbbb-0000-0000-0000-000000000002', 'x y z'); RAISE EXCEPTION 'approved run deleted'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  BEGIN PERFORM public.payroll_delete_draft('bbbbbbbb-0000-0000-0000-000000000001', ''); RAISE EXCEPTION 'no reason accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  PERFORM public.payroll_delete_draft('bbbbbbbb-0000-0000-0000-000000000001', 'wrong month');
  RESET ROLE;
  IF EXISTS (SELECT 1 FROM payroll_runs WHERE id = 'bbbbbbbb-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'draft still there'; END IF;
  IF NOT EXISTS (SELECT 1 FROM payroll_runs WHERE id = 'bbbbbbbb-0000-0000-0000-000000000002') THEN RAISE EXCEPTION 'approved run lost'; END IF;
  IF (SELECT count(*) FROM payroll_run_deletions) <> 1 THEN RAISE EXCEPTION 'no audit row'; END IF;
  RAISE NOTICE 'delete draft payroll ok';
END $$;
