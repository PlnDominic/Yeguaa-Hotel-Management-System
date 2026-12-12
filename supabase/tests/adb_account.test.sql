-- Tests for 20261202_adb_account.sql. Run after all migrations on a mock-auth Postgres (see end_of_day.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000a1', 'acct@x'), ('00000000-0000-0000-0000-0000000000a2', 'boss@x'), ('00000000-0000-0000-0000-0000000000a3', 'ama@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Alex Accountant', 'accountant', 'Finance'), ('00000000-0000-0000-0000-0000000000a2', 'The Manager', 'manager', 'Management'),
  ('00000000-0000-0000-0000-0000000000a3', 'Ama Mensah', 'staff', 'Food & Beverage');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

DO $$
DECLARE acct TEXT := '00000000-0000-0000-0000-0000000000a1'; boss TEXT := '00000000-0000-0000-0000-0000000000a2'; ama TEXT := '00000000-0000-0000-0000-0000000000a3';
  t1 uuid; t2 uuid; st jsonb; today date := (now() AT TIME ZONE 'Africa/Accra')::date;
BEGIN
  IF (SELECT name FROM gl_accounts WHERE code = '1020') NOT LIKE 'ADB%' THEN RAISE EXCEPTION 'account not renamed'; END IF;
  IF NOT EXISTS (SELECT 1 FROM bank_accounts WHERE name LIKE 'ADB%' AND kind = 'bank') THEN RAISE EXCEPTION 'no bank account row'; END IF;
  -- a bank receipt already lands in it
  PERFORM public.gl_post(today - 2, 'Bank receipt', 'test', 'r1', jsonb_build_array(jsonb_build_object('code', '1020', 'debit', 500), jsonb_build_object('code', '4400', 'credit', 500)));
  PERFORM public.gl_post(today - 2, 'Cash sales', 'test', 'r2', jsonb_build_array(jsonb_build_object('code', '1000', 'debit', 1000), jsonb_build_object('code', '4400', 'credit', 1000)));

  PERFORM pg_temp.as_user(ama);
  BEGIN PERFORM public.bank_transfer_request('deposit', 100, today, 'SLIP1'); RAISE EXCEPTION 'waiter recorded a transfer'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(acct);
  BEGIN PERFORM public.bank_transfer_request('deposit', 400, today, ''); RAISE EXCEPTION 'no slip number'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN PERFORM public.bank_transfer_request('deposit', 400, today + 3, 'SLIP1'); RAISE EXCEPTION 'future date'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  t1 := public.bank_transfer_request('deposit', 400, today - 1, 'SLIP-0001', 'Weekend takings');
  BEGIN UPDATE bank_transfers SET status = 'approved' WHERE id = t1; RAISE EXCEPTION 'direct approval'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN PERFORM public.bank_transfer_decide(t1, true); RAISE EXCEPTION 'approved own transfer'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(ama);
  BEGIN PERFORM public.bank_transfer_decide(t1, true); RAISE EXCEPTION 'waiter approved'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(boss);
  PERFORM public.bank_transfer_decide(t1, true);
  BEGIN PERFORM public.bank_transfer_decide(t1, true); RAISE EXCEPTION 'decided twice'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- a withdrawal that is rejected posts nothing
  PERFORM pg_temp.as_user(acct);
  t2 := public.bank_transfer_request('withdrawal', 50, today, 'CHQ-77');
  PERFORM pg_temp.as_user(boss);
  BEGIN PERFORM public.bank_transfer_decide(t2, false, ''); RAISE EXCEPTION 'rejected without reason'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  PERFORM public.bank_transfer_decide(t2, false, 'Not needed');

  st := public.adb_statement(today - 1, today);
  IF (st ->> 'opening')::numeric <> 500 OR (st ->> 'closing')::numeric <> 900 OR (st ->> 'money_in')::numeric <> 400 OR jsonb_array_length(st -> 'rows') <> 1
     OR (st -> 'rows' -> 0 ->> 'balance')::numeric <> 900 THEN RAISE EXCEPTION 'statement wrong: %', st; END IF;
  IF (SELECT sum(l.debit - l.credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '1000') <> 600 THEN RAISE EXCEPTION 'cash not reduced'; END IF;
  PERFORM pg_temp.as_user(ama);
  BEGIN PERFORM public.adb_statement(today - 1, today); RAISE EXCEPTION 'waiter read statement'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  RAISE NOTICE 'adb_account: ok';
END $$;
