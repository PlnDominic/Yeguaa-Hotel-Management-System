-- Tests for 20261235_function_access.sql. Run after all migrations on a mock-auth Postgres (see end_of_day.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000f1', 'waiter@x'), ('00000000-0000-0000-0000-0000000000f2', 'boss@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'Ama Mensah', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000f2', 'The Manager', 'manager', 'Management');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

-- Every SECURITY DEFINER function, as a call with NULL arguments, except the ones meant for signed-out use.
CREATE TEMP TABLE guarded AS
SELECT p.oid, p.proname,
  format('SELECT * FROM public.%I(%s)', p.proname,
    coalesce((SELECT string_agg('NULL::' || format_type(t.type, NULL), ', ' ORDER BY t.pos)
              FROM unnest(p.proargtypes) WITH ORDINALITY AS t(type, pos)), '')) AS call
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.prokind = 'f' AND p.prosecdef AND p.prorettype <> 'trigger'::regtype
  AND p.proname NOT IN (
    'request_pool_checkin',
    'app_default_allows', 'app_dept_key', 'app_has_live_staff_session', 'app_is_active_staff', 'app_is_admin',
    'app_is_housekeeping_authority', 'app_is_hr', 'app_is_kitchen_staff', 'app_is_manager',
    'app_is_provisioned_staff', 'app_page_allows', 'app_role');
GRANT SELECT ON guarded TO anon;

-- A new function that signed-out callers can run fails here: revoke EXECUTE from PUBLIC and anon in its migration.
DO $$
DECLARE open_to_anon text;
BEGIN
  SELECT string_agg(oid::regprocedure::text, ', ') INTO open_to_anon FROM guarded WHERE has_function_privilege('anon', oid, 'EXECUTE');
  IF open_to_anon IS NOT NULL THEN RAISE EXCEPTION 'FAIL signed-out callers can execute: %', open_to_anon; END IF;
END $$;

-- Signed out: every call is refused before it runs.
DO $$
DECLARE g record; n int := 0;
BEGIN
  PERFORM pg_temp.as_user('');
  SET LOCAL ROLE anon;
  FOR g IN SELECT call FROM guarded LOOP
    BEGIN
      EXECUTE g.call;
      RAISE EXCEPTION 'FAIL ran while signed out: %', g.call;
    EXCEPTION WHEN insufficient_privilege THEN n := n + 1;
    END;
  END LOOP;
  -- The public pool check-in still works.
  PERFORM public.request_pool_checkin('Walk-in guest');
  RESET ROLE;
  IF n < 50 THEN RAISE EXCEPTION 'FAIL only % functions were checked', n; END IF;
  IF NOT EXISTS (SELECT 1 FROM pool_checkin_requests WHERE guest_name = 'Walk-in guest') THEN RAISE EXCEPTION 'FAIL pool check-in request was not saved'; END IF;
END $$;

-- The public access request form still works signed out.
DO $$
BEGIN
  PERFORM pg_temp.as_user('');
  SET LOCAL ROLE anon;
  INSERT INTO access_requests (full_name, email, position, department, status) VALUES ('New Person', 'new@x', 'Waiter', 'Food & Beverage', 'pending');
  RESET ROLE;
END $$;

-- Signed-in staff keep what the app calls for them.
DO $$
DECLARE waiter text := '00000000-0000-0000-0000-0000000000f1'; boss text := '00000000-0000-0000-0000-0000000000f2';
BEGIN
  PERFORM pg_temp.as_user(waiter);
  SET LOCAL ROLE authenticated;
  PERFORM public.close_overdue_days();
  PERFORM public.my_day_summary();
  PERFORM public.waiter_day_orders(current_date);
  PERFORM public.stock_locations();
  PERFORM public.get_or_create_user_settings(waiter::uuid);
  PERFORM public.waiter_day_totals(current_date, waiter::uuid);
  RESET ROLE;

  PERFORM pg_temp.as_user(boss);
  SET LOCAL ROLE authenticated;
  PERFORM public.payroll_settings();
  PERFORM public.gl_balances_as_of(current_date);
  PERFORM public.revenue_report(current_date, current_date);
  RESET ROLE;
  RAISE NOTICE 'function_access: ok';
END $$;
