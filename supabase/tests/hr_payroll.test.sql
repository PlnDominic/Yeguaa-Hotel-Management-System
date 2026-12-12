-- Tests for 20261201_hr_payroll.sql. Run after all migrations on a mock-auth Postgres (see end_of_day.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'hr@x'), ('00000000-0000-0000-0000-0000000000e2', 'boss@x'),
  ('00000000-0000-0000-0000-0000000000e3', 'acct@x'), ('00000000-0000-0000-0000-0000000000e4', 'ama@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'Hannah HR', 'hr', 'Human Resources'),
  ('00000000-0000-0000-0000-0000000000e2', 'The Manager', 'manager', 'Management'),
  ('00000000-0000-0000-0000-0000000000e3', 'Alex Accountant', 'accountant', 'Finance'),
  ('00000000-0000-0000-0000-0000000000e4', 'Ama Mensah', 'staff', 'Food & Beverage');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

INSERT INTO staff (id, first_name, last_name, email, position, department, salary, bank_account, status) VALUES
  ('00000000-0000-0000-0000-00000000f001', 'Kwame', 'Asare', 'kwame@h', 'Waiter', 'Food & Beverage', 5000, '123', 'Active'),
  ('00000000-0000-0000-0000-00000000f002', 'Esi', 'Owusu', 'esi@h', 'Cleaner', 'Housekeeping', NULL, NULL, 'Active'),
  ('00000000-0000-0000-0000-00000000f003', 'Yaw', 'Nobody', 'yaw@h', 'Guard', 'Security', NULL, NULL, 'Active'),
  ('00000000-0000-0000-0000-00000000f004', 'Left', 'Staff', 'left@h', 'Cook', 'Kitchen', NULL, NULL, 'Terminated'),
  ('00000000-0000-0000-0000-00000000f005', 'Late', 'Comer', 'late@h', 'Waiter', 'Food & Beverage', NULL, NULL, 'Active');

DO $$
DECLARE
  hr TEXT := '00000000-0000-0000-0000-0000000000e1'; boss TEXT := '00000000-0000-0000-0000-0000000000e2';
  acct TEXT := '00000000-0000-0000-0000-0000000000e3'; ama TEXT := '00000000-0000-0000-0000-0000000000e4';
  a uuid := '00000000-0000-0000-0000-00000000f001'; b uuid := '00000000-0000-0000-0000-00000000f002';
  run uuid; run2 uuid; run3 uuid; la uuid; lb uuid; r public.payroll_runs; l public.payroll_lines; summ jsonb; tot_d numeric; tot_c numeric; got date; m date := '2026-11-01'; m2 date := '2026-10-01';
BEGIN
  -- pay data was moved off the staff table and stays off it
  IF (SELECT salary FROM staff WHERE id = a) IS NOT NULL OR (SELECT bank_account FROM staff WHERE id = a) IS NOT NULL THEN RAISE EXCEPTION 'pay still on staff'; END IF;
  IF (SELECT count(*) FROM staff_hr) <> 5 THEN RAISE EXCEPTION 'hr records not created'; END IF;
  UPDATE staff SET salary = 9999 WHERE id = a;
  IF (SELECT salary FROM staff WHERE id = a) IS NOT NULL THEN RAISE EXCEPTION 'salary written to staff'; END IF;

  -- HR record rules
  UPDATE staff_hr SET ghana_card_no = 'GHA-123456789-0', ssnit_no = 'C1234567890', basic_salary = 2600,
    allowances = '[{"name":"Transport","amount":200,"taxable":true},{"name":"Meals","amount":100,"taxable":false}]' WHERE staff_id = a;
  UPDATE staff_hr SET basic_salary = 1000 WHERE staff_id = b;
  BEGIN UPDATE staff_hr SET ghana_card_no = 'GH-123' WHERE staff_id = b; RAISE EXCEPTION 'bad card accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
  BEGIN UPDATE staff_hr SET ghana_card_no = 'GHA-123456789-0' WHERE staff_id = b; RAISE EXCEPTION 'duplicate card accepted'; EXCEPTION WHEN unique_violation THEN NULL; END;
  IF (SELECT count(*) FROM staff_hr_log WHERE staff_id = a) < 2 THEN RAISE EXCEPTION 'salary change not logged'; END IF;

  -- PAYE on the bands
  IF public.paye_for(2600) <> 345.75 OR public.paye_for(400) <> 0 OR public.paye_for(945) <> 56.13 THEN RAISE EXCEPTION 'paye wrong: % %', public.paye_for(2600), public.paye_for(945); END IF;

  -- roster and clock for Kwame in Nov 2026: 5 shifts; present Nov 2-5 (Nov 5 is 10 hours); absent Nov 6
  PERFORM pg_temp.as_user(boss);
  INSERT INTO staff_schedules (staff_id, shift_date, start_time, end_time, department) SELECT a, d::date, '08:00', '16:00', 'Food & Beverage' FROM generate_series('2026-11-02'::date, '2026-11-06', '1 day') d;
  INSERT INTO time_entries (staff_id, entry_type, entry_date, entry_time, entry_timestamp)
    SELECT a, t, d::date, tm::time, d + tm::time FROM (VALUES ('in', '08:00'), ('out', '16:00')) v(t, tm), generate_series('2026-11-02'::date, '2026-11-04', '1 day') d;
  INSERT INTO time_entries (staff_id, entry_type, entry_date, entry_time, entry_timestamp) VALUES
    (a, 'in', '2026-11-05', '08:00', '2026-11-05 08:00'), (a, 'out', '2026-11-05', '18:00', '2026-11-05 18:00');
  summ := public.attendance_summary(m, '2026-11-30');
  IF (SELECT (x ->> 'absent_days')::int FROM jsonb_array_elements(summ) x WHERE x ->> 'staff_id' = a::text) <> 1
     OR (SELECT (x ->> 'overtime_clocked')::numeric FROM jsonb_array_elements(summ) x WHERE x ->> 'staff_id' = a::text) <> 2
     OR (SELECT (x ->> 'days_present')::int FROM jsonb_array_elements(summ) x WHERE x ->> 'staff_id' = a::text) <> 4 THEN RAISE EXCEPTION 'attendance wrong: %', summ; END IF;

  -- a staff member cannot back-date or edit clock entries
  PERFORM pg_temp.as_user(ama);
  INSERT INTO time_entries (staff_id, entry_type, entry_date, entry_time, entry_timestamp) VALUES (a, 'in', '2020-01-01', '01:00', '2020-01-01 01:00') RETURNING entry_date INTO got;
  IF (SELECT max(entry_timestamp) FROM time_entries WHERE entry_type = 'in') < now() - interval '1 minute' THEN RAISE EXCEPTION 'clock entry back-dated'; END IF;
  BEGIN UPDATE time_entries SET entry_time = '00:00'; RAISE EXCEPTION 'staff edited clock'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(boss);
  DELETE FROM time_entries WHERE entry_date > '2026-12-01' OR entry_timestamp > now() - interval '1 hour';

  -- HR prepares
  PERFORM pg_temp.as_user(ama);
  BEGIN PERFORM public.payroll_prepare(m); RAISE EXCEPTION 'staff prepared payroll'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(hr);
  run := public.payroll_prepare(m);
  IF (SELECT count(*) FROM payroll_lines WHERE run_id = run) <> 2 THEN RAISE EXCEPTION 'expected 2 lines (no salary / terminated excluded)'; END IF;
  SELECT id INTO la FROM payroll_lines WHERE run_id = run AND staff_id = a; SELECT id INTO lb FROM payroll_lines WHERE run_id = run AND staff_id = b;
  SELECT * INTO l FROM payroll_lines WHERE id = la;
  -- overtime is not paid until HR enters it
  IF l.overtime_pay <> 0 OR l.overtime_clocked <> 2 OR l.absence_deduction <> 100 OR l.gross <> 2800 THEN RAISE EXCEPTION 'line before adjustment wrong: %', to_jsonb(l); END IF;
  BEGIN PERFORM public.payroll_adjust_line(la, 2, 0, 0, ''); RAISE EXCEPTION 'overtime without a note'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  l := public.payroll_adjust_line(la, 2, 0, 0, 'Banquet night 5 Nov');
  IF l.overtime_pay <> 37.5 OR l.gross <> 2837.5 OR l.ssnit_employee <> 137.5 OR l.ssnit_employer <> 325 OR l.taxable <> 2600 OR l.paye <> 345.75 OR l.net <> 2354.25 THEN
    RAISE EXCEPTION 'Kwame wrong: %', to_jsonb(l); END IF;
  SELECT * INTO l FROM payroll_lines WHERE id = lb;
  IF l.gross <> 1000 OR l.ssnit_employee <> 55 OR l.paye <> 56.13 OR l.net <> 888.87 OR l.absence_deduction <> 0 THEN RAISE EXCEPTION 'Esi wrong: %', to_jsonb(l); END IF;
  SELECT * INTO r FROM payroll_runs WHERE id = run;
  IF r.total_gross <> 3837.5 OR r.total_net <> 3243.12 OR r.total_paye <> 401.88 OR r.total_ssnit_employee <> 192.5 OR r.total_ssnit_employer <> 455 THEN RAISE EXCEPTION 'totals wrong: %', to_jsonb(r); END IF;

  -- nobody can edit payroll directly
  BEGIN UPDATE payroll_lines SET net = 9999 WHERE id = la; RAISE EXCEPTION 'direct edit'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN UPDATE payroll_runs SET status = 'paid' WHERE id = run; RAISE EXCEPTION 'direct status'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;

  -- refresh keeps the adjustments
  PERFORM public.payroll_prepare(m);
  IF (SELECT overtime_pay FROM payroll_lines WHERE id = la) <> 37.5 THEN RAISE EXCEPTION 'refresh lost the adjustment'; END IF;

  -- submit; HR cannot approve; a draft cannot be approved
  BEGIN PERFORM public.payroll_decide(run, true); RAISE EXCEPTION 'approved a draft'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; WHEN SQLSTATE '22023' THEN NULL; END;
  PERFORM public.payroll_submit(run);
  BEGIN PERFORM public.payroll_adjust_line(la, 0, 0, 0, ''); RAISE EXCEPTION 'edited after submit'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN PERFORM public.payroll_decide(run, true); RAISE EXCEPTION 'HR approved'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;

  -- the manager sends it back with a reason, HR resubmits, the manager approves
  PERFORM pg_temp.as_user(boss);
  BEGIN PERFORM public.payroll_decide(run, false, ''); RAISE EXCEPTION 'rejected without reason'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  PERFORM public.payroll_decide(run, false, 'Check the overtime');
  IF (SELECT status FROM payroll_runs WHERE id = run) <> 'draft' THEN RAISE EXCEPTION 'not sent back'; END IF;
  PERFORM pg_temp.as_user(hr);
  PERFORM public.payroll_submit(run);
  PERFORM pg_temp.as_user(boss);
  PERFORM public.payroll_decide(run, true);
  SELECT coalesce(sum(debit), 0), coalesce(sum(credit), 0) INTO tot_d, tot_c FROM gl_lines gl JOIN gl_journals j ON j.id = gl.journal_id WHERE j.source_table = 'payroll_runs' AND j.source_id = run::text;
  IF tot_d <> 4292.5 OR tot_c <> 4292.5 THEN RAISE EXCEPTION 'journal wrong: % %', tot_d, tot_c; END IF;
  IF (SELECT sum(credit - debit) FROM gl_lines gl JOIN gl_accounts a ON a.id = gl.account_id WHERE a.code = '2170') <> 3243.12 THEN RAISE EXCEPTION 'net payable wrong'; END IF;

  -- only finance pays, once
  PERFORM pg_temp.as_user(hr);
  BEGIN PERFORM public.payroll_pay(run, 'bank'); RAISE EXCEPTION 'hr paid'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(acct);
  BEGIN PERFORM public.payroll_pay(run, 'cheque'); RAISE EXCEPTION 'bad method'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  PERFORM public.payroll_pay(run, 'bank');
  IF (SELECT sum(credit - debit) FROM gl_lines gl JOIN gl_accounts a ON a.id = gl.account_id WHERE a.code = '2170') <> 0 THEN RAISE EXCEPTION 'net payable not cleared'; END IF;
  BEGIN PERFORM public.payroll_pay(run, 'bank'); RAISE EXCEPTION 'paid twice'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  PERFORM pg_temp.as_user(hr);
  BEGIN PERFORM public.payroll_prepare(m); RAISE EXCEPTION 'paid month re-prepared'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- lateness: a 40-minute-late clock-in on a rostered day (grace 15) costs 40/60 of the hourly rate; the 10-minute one is within grace
  PERFORM pg_temp.as_user(boss);
  UPDATE staff_hr SET basic_salary = 2600 WHERE staff_id = '00000000-0000-0000-0000-00000000f005';
  INSERT INTO staff_schedules (staff_id, shift_date, start_time, end_time, department) SELECT '00000000-0000-0000-0000-00000000f005', d::date, '08:00', '16:00', 'Food & Beverage'
    FROM generate_series('2026-09-01'::date, '2026-09-02', '1 day') d;
  INSERT INTO time_entries (staff_id, entry_type, entry_date, entry_time, entry_timestamp) VALUES
    ('00000000-0000-0000-0000-00000000f005', 'in', '2026-09-01', '08:40', '2026-09-01 08:40'), ('00000000-0000-0000-0000-00000000f005', 'out', '2026-09-01', '16:00', '2026-09-01 16:00'),
    ('00000000-0000-0000-0000-00000000f005', 'in', '2026-09-02', '08:10', '2026-09-02 08:10'), ('00000000-0000-0000-0000-00000000f005', 'out', '2026-09-02', '16:00', '2026-09-02 16:00');
  PERFORM pg_temp.as_user(hr);
  run3 := public.payroll_prepare('2026-09-01');
  SELECT * INTO l FROM payroll_lines WHERE run_id = run3 AND staff_id = '00000000-0000-0000-0000-00000000f005';
  IF l.late_minutes <> 40 OR l.late_deduction <> 8.33 OR l.absence_deduction <> 0 OR l.net IS NULL THEN RAISE EXCEPTION 'lateness wrong: %', to_jsonb(l); END IF;
  BEGIN PERFORM public.payroll_waive_late(l.id, true, ''); RAISE EXCEPTION 'waived without reason'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  l := public.payroll_waive_late(l.id, true, 'Bus broke down, confirmed by supervisor');
  IF l.late_deduction <> 0 OR l.gross <> 2600 THEN RAISE EXCEPTION 'waiver not applied: %', to_jsonb(l); END IF;
  PERFORM public.payroll_prepare('2026-09-01');
  IF (SELECT late_deduction FROM payroll_lines WHERE id = l.id) <> 0 THEN RAISE EXCEPTION 'refresh lost the waiver'; END IF;
  l := public.payroll_waive_late(l.id, false, NULL);
  IF l.late_deduction <> 8.33 OR l.gross <> 2591.67 THEN RAISE EXCEPTION 'lateness not restored: %', to_jsonb(l); END IF;
  -- emergency contacts are kept off the staff table
  UPDATE staff SET emergency_contact = 'Mum', emergency_phone = '0244000000' WHERE id = '00000000-0000-0000-0000-00000000f005';
  IF (SELECT emergency_contact FROM staff WHERE id = '00000000-0000-0000-0000-00000000f005') IS NOT NULL THEN RAISE EXCEPTION 'emergency contact written to staff'; END IF;

  -- a manager who prepared a payroll cannot approve it
  PERFORM pg_temp.as_user(boss);
  run2 := public.payroll_prepare(m2);
  PERFORM public.payroll_submit(run2);
  BEGIN PERFORM public.payroll_decide(run2, true); RAISE EXCEPTION 'approved own payroll'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  RAISE NOTICE 'hr_payroll: ok';
END $$;
