-- Tests for 20261129_finance_reports.sql. Run after all migrations on a mock-auth Postgres (see finance.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'acct@x'), ('00000000-0000-0000-0000-0000000000e2', 'waiter@x'), ('00000000-0000-0000-0000-0000000000e3', 'cashier@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'The Accountant', 'accountant', 'Finance'),
  ('00000000-0000-0000-0000-0000000000e2', 'Ama Waiter', 'staff', 'Food & Beverage'),
  ('00000000-0000-0000-0000-0000000000e3', 'Kojo Cashier', 'staff', 'Front Desk');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

DO $$
DECLARE ac TEXT := '00000000-0000-0000-0000-0000000000e1'; wt TEXT := '00000000-0000-0000-0000-0000000000e2'; cs TEXT := '00000000-0000-0000-0000-0000000000e3';
  d DATE := current_date; rep JSONB; os JSONB; item UUID := 'cccccccc-0000-0000-0000-000000000001'; rid bigint := (SELECT id FROM rooms ORDER BY id LIMIT 1);
BEGIN
  -- ledger revenue: 1000 rooms net 850 + 150 tax split (VAT 100, NHIL 25, GETFund 25) ; bar 200 net
  PERFORM public.gl_post(d, 'test rooms', 'test', 'r1', jsonb_build_array(
    jsonb_build_object('code', '1000', 'debit', 1000), jsonb_build_object('code', '4000', 'credit', 850),
    jsonb_build_object('code', '2110', 'credit', 100), jsonb_build_object('code', '2120', 'credit', 25), jsonb_build_object('code', '2130', 'credit', 25)));
  PERFORM public.gl_post(d, 'test bar', 'test', 'b1', jsonb_build_array(jsonb_build_object('code', '1000', 'debit', 200), jsonb_build_object('code', '4200', 'credit', 200)));
  INSERT INTO payments (business_date, department, method, amount, reference, received_by, source_table, source_id, post_ledger) VALUES   -- post_ledger false: the journals above already carry the revenue
    (d, 'rooms', 'cash', 600, NULL, cs::uuid, 'test', 'p1', false), (d, 'rooms', 'card', 400, 'CARD1', cs::uuid, 'test', 'p2', false), (d, 'bar', 'cash', 200, NULL, wt::uuid, 'test', 'p3', false);
  ALTER TABLE checkout_settlements DISABLE TRIGGER USER;   -- only the nights column is wanted here, not a posted settlement
  INSERT INTO checkout_settlements (room_id, guest_name, check_in_date, check_out_date, nights) VALUES (rid, 'G', now() - interval '2 days', now(), 2);

  -- over/short sources
  INSERT INTO cash_ups (cashier, department, business_date, from_at, through_at, expected_cash, counted_cash, expected_momo, counted_momo, expected_card, counted_card, variance, cash_variance)
    VALUES (cs::uuid, 'rooms', d, now() - interval '1 hour', now(), 600, 590, 0, 0, 400, 400, -10, -10);
  INSERT INTO waiter_day_closes (business_date, server_id, server_name, close_type, by_method, cash_counted, over_short) VALUES (d, wt::uuid, 'Ama Waiter', 'manual', '{"cash":200}', 195, -5);
  INSERT INTO inventory_items (id, name, unit_of_measure, current_stock, unit_cost) VALUES (item, 'Rice', 'kg', 10, 8);
  INSERT INTO stock_counts (item_id, counted, expected, difference, counted_by) VALUES (item, 8, 10, -2, ac::uuid);

  PERFORM pg_temp.as_user(ac);
  rep := public.revenue_report(d, d);
  IF (rep ->> 'net_revenue')::numeric <> 1050 OR (rep ->> 'tax_total')::numeric <> 150 OR (rep ->> 'gross_revenue')::numeric <> 1200 THEN RAISE EXCEPTION 'revenue totals wrong: %', rep; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(rep -> 'taxes') t WHERE t ->> 'code' = '2110' AND (t ->> 'amount')::numeric = 100) THEN RAISE EXCEPTION 'VAT line missing'; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(rep -> 'departments') t WHERE t ->> 'code' = '4000' AND (t ->> 'net')::numeric = 850) THEN RAISE EXCEPTION 'rooms revenue missing'; END IF;
  IF (rep -> 'receipts_by_method' ->> 'cash')::numeric <> 800 OR (rep -> 'receipts_by_method' ->> 'card')::numeric <> 400 THEN RAISE EXCEPTION 'receipts by method wrong: %', rep -> 'receipts_by_method'; END IF;
  IF (rep -> 'rooms' ->> 'room_nights_sold')::numeric <> 2 OR (rep -> 'rooms' ->> 'adr')::numeric <> 425 THEN RAISE EXCEPTION 'room stats wrong: %', rep -> 'rooms'; END IF;
  IF (rep ->> 'cash_over_short')::numeric <> -10 OR (rep ->> 'bar_declared_over_short')::numeric <> -5 THEN RAISE EXCEPTION 'over/short in revenue report wrong'; END IF;
  -- a day with nothing in it is empty, not an error
  rep := public.revenue_report(d + 40, d + 40);
  IF (rep ->> 'gross_revenue')::numeric <> 0 THEN RAISE EXCEPTION 'empty day not zero'; END IF;

  os := public.over_short_report(d, d);
  IF jsonb_array_length(os -> 'rows') <> 3 THEN RAISE EXCEPTION 'expected 3 rows: %', os; END IF;
  IF (os ->> 'cash_up_total')::numeric <> -10 OR (os ->> 'bar_close_total')::numeric <> -5 OR (os ->> 'stock_total')::numeric <> -16 THEN RAISE EXCEPTION 'over/short totals wrong: %', os; END IF;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(os -> 'rows') r WHERE r ->> 'source' = 'cash_up' AND r ->> 'person_name' = 'Kojo Cashier' AND (r ->> 'booked')::boolean) THEN RAISE EXCEPTION 'cash-up row wrong'; END IF;
  BEGIN PERFORM public.over_short_report(d, d - 1); RAISE EXCEPTION 'bad range accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  PERFORM pg_temp.as_user(wt);
  BEGIN PERFORM public.revenue_report(d, d); RAISE EXCEPTION 'staff saw revenue'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN PERFORM public.over_short_report(d, d); RAISE EXCEPTION 'staff saw over/short'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  RAISE NOTICE 'finance_reports: ok';
END $$;
