-- Tests for 20261215_void_cash_up.sql. Run after all migrations on a mock-auth Postgres.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000e1', 'adm@x'), ('00000000-0000-0000-0000-0000000000e2', 'cash@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'Admin', 'admin', 'Management'), ('00000000-0000-0000-0000-0000000000e2', 'Cashier', 'staff', 'Front Office');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
DO $$
DECLARE r jsonb; c1 uuid; c2 uuid; n int; net numeric;
BEGIN
  SET LOCAL ROLE authenticated;
  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000e2');
  r := public.submit_cash_up('restaurant', current_date, 'day', 0, 0, 0, 'first');            c1 := (r->>'id')::uuid;
  r := public.submit_cash_up('restaurant', current_date, 'day', 25, 0, 0, 'duplicate, over'); c2 := (r->>'id')::uuid;   -- books a 25.00 over entry
  BEGIN PERFORM public.void_cash_up(c2, 'duplicate entry'); RAISE EXCEPTION 'cashier could void'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;

  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000e1');
  BEGIN PERFORM public.void_cash_up(c2, ''); RAISE EXCEPTION 'no reason accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  PERFORM public.void_cash_up(c2, 'duplicate entry');
  BEGIN PERFORM public.void_cash_up(c2, 'again'); RAISE EXCEPTION 'voided twice'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  SELECT count(*) INTO n FROM public.cash_ups_live WHERE id IN (c1, c2);
  IF n <> 1 THEN RAISE EXCEPTION 'live cash-ups should be 1, got %', n; END IF;
  RESET ROLE;
  SELECT COALESCE(sum(l.debit - l.credit), 0) INTO net FROM gl_lines l JOIN gl_journals j ON j.id = l.journal_id JOIN gl_accounts a ON a.id = l.account_id
   WHERE j.source_table = 'cash_ups' AND j.source_id = c2::text AND a.code = '1000';
  IF net <> 0 THEN RAISE EXCEPTION 'ledger not netted to zero: %', net; END IF;
  IF (SELECT count(*) FROM gl_journals WHERE source_table = 'cash_ups' AND source_id = c2::text) <> 2 THEN RAISE EXCEPTION 'expected original + reversal journals'; END IF;
  BEGIN DELETE FROM public.cash_ups WHERE id = c2; RAISE EXCEPTION 'delete allowed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'void cash-up ok';
END $$;
