-- Tests for 20261216_admin_delete_duplicate_payment.sql.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000d1', 'adm@x'), ('00000000-0000-0000-0000-0000000000d2', 'cash@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000d1', 'Admin', 'admin', 'Management'), ('00000000-0000-0000-0000-0000000000d2', 'Cashier', 'staff', 'Front Office');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
INSERT INTO payments (id, department, method, amount, reference, payer, received_by) VALUES
  ('aaaaaaaa-0000-0000-0000-000000000001', 'bar', 'cash', 40, NULL, 'T', '00000000-0000-0000-0000-0000000000d2'),
  ('aaaaaaaa-0000-0000-0000-000000000002', 'bar', 'cash', 40, NULL, 'T', '00000000-0000-0000-0000-0000000000d2');
DO $$
DECLARE net numeric; n int;
BEGIN
  SET LOCAL ROLE authenticated;
  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000d2');
  BEGIN PERFORM public.admin_delete_duplicate_payment('aaaaaaaa-0000-0000-0000-000000000002', 'duplicate'); RAISE EXCEPTION 'cashier could delete'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN DELETE FROM payments WHERE id = 'aaaaaaaa-0000-0000-0000-000000000002'; RAISE EXCEPTION 'direct delete allowed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM pg_temp.as_user('00000000-0000-0000-0000-0000000000d1');
  BEGIN PERFORM public.admin_delete_duplicate_payment('aaaaaaaa-0000-0000-0000-000000000002', ''); RAISE EXCEPTION 'no reason accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  PERFORM public.admin_delete_duplicate_payment('aaaaaaaa-0000-0000-0000-000000000002', 'duplicate entry');
  RESET ROLE;
  SELECT count(*) INTO n FROM payments WHERE id IN ('aaaaaaaa-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000002');
  IF n <> 1 THEN RAISE EXCEPTION 'expected one payment left, got %', n; END IF;
  SELECT COALESCE(sum(l.debit - l.credit), 0) INTO net FROM gl_lines l JOIN gl_journals j ON j.id = l.journal_id JOIN gl_accounts a ON a.id = l.account_id
   WHERE j.source_table = 'payments' AND j.source_id = 'aaaaaaaa-0000-0000-0000-000000000002' AND a.code = '1000';
  IF net <> 0 THEN RAISE EXCEPTION 'ledger not netted to zero: %', net; END IF;
  IF (SELECT count(*) FROM payment_deletions WHERE payment_id = 'aaaaaaaa-0000-0000-0000-000000000002') <> 1 THEN RAISE EXCEPTION 'no audit row'; END IF;
  -- the other payment is still locked
  BEGIN DELETE FROM payments WHERE id = 'aaaaaaaa-0000-0000-0000-000000000001'; RAISE EXCEPTION 'guard open after delete'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'admin delete duplicate payment ok';
END $$;
