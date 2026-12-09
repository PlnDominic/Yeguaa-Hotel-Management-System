-- Tests for the finance migrations 20261102..20261105 (run after the full setup on a mock-auth Postgres).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-00000000000a', 'admin@x'),
  ('00000000-0000-0000-0000-00000000000b', 'staff@x'),
  ('00000000-0000-0000-0000-00000000000c', 'mgr@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-00000000000a', 'Admin', 'admin', 'Management'),
  ('00000000-0000-0000-0000-00000000000b', 'Staff', 'staff', 'Front Desk'),
  ('00000000-0000-0000-0000-00000000000c', 'Mgr', 'manager', 'Management');
INSERT INTO rooms (id, room_number, type, status, price, capacity) VALUES (1, 101, 'Std', 'Occupied', 100, 2), (2, 102, 'Std', 'Available', 100, 2);
GRANT ALL ON ALL TABLES IN SCHEMA public TO authenticated;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO authenticated;
GRANT SELECT, INSERT ON public.pool_visits TO anon;
-- the blanket grant above must not hide the real privileges of the controls tables
-- restore the real privileges of the controls/finance tables (the blanket grant above would hide mistakes)
REVOKE ALL ON public.audit_log, public.red_flags, public.approval_requests FROM authenticated;
GRANT SELECT ON public.audit_log TO authenticated;
GRANT SELECT, UPDATE ON public.red_flags TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.approval_requests TO authenticated;
REVOKE ALL ON public.gl_accounts, public.gl_journals, public.gl_lines, public.gl_periods, public.payments, public.hotel_settings FROM authenticated;
GRANT SELECT, INSERT, UPDATE ON public.gl_accounts, public.hotel_settings TO authenticated;
GRANT SELECT ON public.gl_journals, public.gl_lines, public.gl_periods TO authenticated;
GRANT SELECT, INSERT ON public.payments TO authenticated;
-- FINANCE-GRANTS

CREATE FUNCTION pg_temp.act(u TEXT) RETURNS VOID LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.role', 'authenticated', false);
$$;
CREATE FUNCTION pg_temp.check(label TEXT, who TEXT, sql TEXT, expect_rows INT DEFAULT NULL, expect_error BOOLEAN DEFAULT false, db_role TEXT DEFAULT 'authenticated')
RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE n INT; failed BOOLEAN := false;
BEGIN
  PERFORM pg_temp.act(who);
  BEGIN
    EXECUTE 'SET LOCAL ROLE ' || db_role;
    EXECUTE sql;
    GET DIAGNOSTICS n = ROW_COUNT;
  EXCEPTION WHEN OTHERS THEN failed := true;
  END;
  EXECUTE 'RESET ROLE';
  IF expect_error AND NOT failed THEN RAISE EXCEPTION 'FAIL %: expected an error', label; END IF;
  IF NOT expect_error AND failed THEN RAISE EXCEPTION 'FAIL %: unexpected error', label; END IF;
  IF expect_rows IS NOT NULL AND NOT failed AND n <> expect_rows THEN RAISE EXCEPTION 'FAIL %: expected % rows, got %', label, expect_rows, n; END IF;
  RAISE NOTICE 'ok  %', label;
END $$;

\set A '''00000000-0000-0000-0000-00000000000a'''
\set S '''00000000-0000-0000-0000-00000000000b'''
\set M '''00000000-0000-0000-0000-00000000000c'''
\set NOBODY '''00000000-0000-0000-0000-0000000000ff'''


\set A '''00000000-0000-0000-0000-00000000000a'''
\set S '''00000000-0000-0000-0000-00000000000b'''
\set M '''00000000-0000-0000-0000-00000000000c'''

-- =================== LEDGER ===================
DO $$ BEGIN
  IF (SELECT count(*) FROM gl_accounts) < 25 THEN RAISE EXCEPTION 'FAIL: chart of accounts not seeded'; END IF;
  RAISE NOTICE 'ok  chart of accounts seeded';
END $$;
SELECT pg_temp.check('staff cannot read the ledger', :S, 'SELECT * FROM gl_journals', expect_rows => 0);
SELECT pg_temp.check('staff cannot add an account', :S, $$INSERT INTO gl_accounts (code, name, type) VALUES ('7000', 'x', 'expense')$$, expect_error => true);
SELECT pg_temp.check('manager adds an account', :M, $$INSERT INTO gl_accounts (code, name, type) VALUES ('6100', 'Laundry', 'expense')$$, expect_rows => 1);
SELECT pg_temp.check('system accounts cannot be deactivated', :A, $$UPDATE gl_accounts SET is_active = false WHERE code = '1000'$$, expect_error => true);
SELECT pg_temp.check('accounts cannot be deleted', :A, $$DELETE FROM gl_accounts WHERE code = '6100'$$, expect_error => true);

-- cash receipt posts a balanced journal
SELECT pg_temp.check('cashier records a cash sale', :S, $$SELECT record_payment('restaurant', 'cash', 100)$$, expect_error => false);
DO $$ BEGIN
  IF (SELECT debit FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '1000') <> 100 THEN RAISE EXCEPTION 'FAIL: cash not debited'; END IF;
  IF (SELECT credit FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '4100') <> 100 THEN RAISE EXCEPTION 'FAIL: restaurant revenue not credited'; END IF;
  IF (SELECT received_by FROM payments LIMIT 1) <> '00000000-0000-0000-0000-00000000000b'::uuid THEN RAISE EXCEPTION 'FAIL: cashier not recorded'; END IF;
  RAISE NOTICE 'ok  sale posted Dr cash / Cr restaurant revenue, cashier recorded';
END $$;

-- tax split
UPDATE hotel_settings SET value = '{"rooms":0,"restaurant":12.5,"bar":0,"pool":0,"services":0}' WHERE key = 'tax_rates';
SELECT pg_temp.check('sale with tax', :S, $$SELECT record_payment('restaurant', 'cash', 112.50)$$, expect_error => false);
DO $$ BEGIN
  IF (SELECT sum(credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '2100') <> 12.50 THEN RAISE EXCEPTION 'FAIL: tax not split out'; END IF;
  RAISE NOTICE 'ok  tax included in the price is posted to taxes payable';
END $$;
UPDATE hotel_settings SET value = '{"rooms":0,"restaurant":0,"bar":0,"pool":0,"services":0}' WHERE key = 'tax_rates';

-- references
SELECT pg_temp.check('momo needs a reference', :S, $$SELECT record_payment('bar', 'mobile_money', 50)$$, expect_error => true);
SELECT pg_temp.check('momo with reference', :S, $$SELECT record_payment('bar', 'mobile_money', 50, 'TXN-1001')$$, expect_error => false);
SELECT pg_temp.check('duplicate reference blocked', :S, $$SELECT record_payment('bar', 'mobile_money', 50, ' txn-1001 ')$$, expect_error => true);
SELECT pg_temp.check('payments cannot be edited', :A, 'UPDATE payments SET amount = 1', expect_error => true);
SELECT pg_temp.check('payments cannot be deleted', :A, 'DELETE FROM payments', expect_error => true);
SELECT pg_temp.check('cashier cannot forge the receiver', :S,
  $$INSERT INTO payments (department, method, amount, received_by) VALUES ('bar', 'cash', 5, '00000000-0000-0000-0000-00000000000c')$$, expect_rows => 1);
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM payments WHERE amount = 5 AND received_by <> '00000000-0000-0000-0000-00000000000b'::uuid) THEN RAISE EXCEPTION 'FAIL: receiver forged'; END IF;
  RAISE NOTICE 'ok  receiver is always the signed-in person';
END $$;

-- ledger is append-only
SELECT pg_temp.check('journals cannot be edited', :A, $$UPDATE gl_journals SET memo = 'x'$$, expect_error => true);
SELECT pg_temp.check('lines cannot be deleted', :A, 'DELETE FROM gl_lines', expect_error => true);
SELECT pg_temp.check('manager reads the ledger', :M, 'SELECT * FROM gl_journals', expect_error => false);
DO $$ BEGIN
  BEGIN EXECUTE 'DELETE FROM gl_lines'; RAISE EXCEPTION 'FAIL: owner could delete ledger lines';
  EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok  even the database owner cannot delete ledger lines'; END;
END $$;

-- unbalanced journals are refused
DO $$
DECLARE jid UUID := gen_random_uuid();
BEGIN
  SET CONSTRAINTS ALL IMMEDIATE;
  BEGIN
    INSERT INTO gl_journals (id, memo) VALUES (jid, 'bad');
    INSERT INTO gl_lines (journal_id, account_id, debit) SELECT jid, id, 10 FROM gl_accounts WHERE code = '1000';
    RAISE EXCEPTION 'FAIL: unbalanced journal accepted';
  EXCEPTION WHEN check_violation THEN RAISE NOTICE 'ok  unbalanced journal refused'; END;
END $$;

-- trial balance
SELECT pg_temp.check('accountant-level read of trial balance', :M, 'SELECT * FROM gl_trial_balance(current_date - 30, current_date)', expect_error => false);
SELECT pg_temp.check('staff cannot read the trial balance', :S, 'SELECT * FROM gl_trial_balance(current_date - 30, current_date)', expect_error => true);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF (SELECT sum(debit) - sum(credit) FROM gl_trial_balance('1900-01-01', current_date + 1)) <> 0 THEN RAISE EXCEPTION 'FAIL: trial balance does not balance'; END IF;
  RAISE NOTICE 'ok  trial balance balances';
END $$;

-- manual journals need a reason and an approval from someone else
SELECT pg_temp.check('staff cannot post a manual journal', :S,
  $$SELECT post_manual_journal(current_date, 'x', 'because', '[{"code":"1000","debit":5},{"code":"6080","credit":5}]'::jsonb, gen_random_uuid())$$, expect_error => true);
SELECT pg_temp.check('manager files a journal request', :M, $$INSERT INTO approval_requests (id, kind, reason) VALUES ('11111111-1111-1111-1111-111111111111', 'manual_journal', 'Correct opening cash')$$, expect_rows => 1);
SELECT pg_temp.check('journal not allowed before approval', :M,
  $$SELECT post_manual_journal(current_date, 'Opening cash', 'Correct opening cash', '[{"code":"1000","debit":50},{"code":"3000","credit":50}]'::jsonb, '11111111-1111-1111-1111-111111111111')$$, expect_error => true);
SELECT pg_temp.check('admin approves the request', :A, $$UPDATE approval_requests SET status = 'approved' WHERE id = '11111111-1111-1111-1111-111111111111'$$, expect_rows => 1);
SELECT pg_temp.check('another manager cannot use it', :A,
  $$SELECT post_manual_journal(current_date, 'x', 'Correct opening cash', '[{"code":"1000","debit":50},{"code":"3000","credit":50}]'::jsonb, '11111111-1111-1111-1111-111111111111')$$, expect_error => true);
SELECT pg_temp.check('requester posts after approval', :M,
  $$SELECT post_manual_journal(current_date, 'Opening cash', 'Correct opening cash', '[{"code":"1000","debit":50},{"code":"3000","credit":50}]'::jsonb, '11111111-1111-1111-1111-111111111111')$$, expect_error => false);
SELECT pg_temp.check('approval cannot be reused', :M,
  $$SELECT post_manual_journal(current_date, 'Again', 'Correct opening cash', '[{"code":"1000","debit":50},{"code":"3000","credit":50}]'::jsonb, '11111111-1111-1111-1111-111111111111')$$, expect_error => true);

-- reversal
SELECT pg_temp.check('reversal needs a reason', :M, $$SELECT reverse_journal((SELECT id FROM gl_journals WHERE kind = 'manual'), '')$$, expect_error => true);
SELECT pg_temp.check('manager reverses a journal', :M, $$SELECT reverse_journal((SELECT id FROM gl_journals WHERE kind = 'manual'), 'Posted to wrong account')$$, expect_error => false);
SELECT pg_temp.check('a journal is reversed only once', :M, $$SELECT reverse_journal((SELECT id FROM gl_journals WHERE kind = 'manual'), 'Again please')$$, expect_error => true);

-- periods
INSERT INTO gl_journals (entry_date, memo) VALUES (date_trunc('month', current_date - interval '45 days')::date + 3, 'old')
  ON CONFLICT DO NOTHING;
SELECT pg_temp.check('current month cannot be closed', :M, 'SELECT close_period(current_date)', expect_error => true);
SELECT pg_temp.check('staff cannot close a month', :S, $$SELECT close_period(current_date - 60)$$, expect_error => true);
SELECT pg_temp.check('manager closes a past month', :M, $$SELECT close_period(current_date - 60)$$, expect_error => false);
SELECT pg_temp.check('posting into a closed month is blocked', :S,
  $$INSERT INTO payments (department, method, amount, business_date) VALUES ('bar', 'cash', 9, (date_trunc('month', current_date - 60) + interval '2 days')::date)$$, expect_error => true);
SELECT pg_temp.check('reopen needs approval', :A, $$SELECT reopen_period(current_date - 60, gen_random_uuid())$$, expect_error => true);
SELECT pg_temp.check('manager files a reopen request', :M,
  $$INSERT INTO approval_requests (id, kind, subject_id, reason) VALUES ('22222222-2222-2222-2222-222222222222', 'period_reopen', date_trunc('month', current_date - 60)::date::text, 'Missing invoices found')$$, expect_rows => 1);
SELECT pg_temp.check('admin approves reopen', :A, $$UPDATE approval_requests SET status = 'approved' WHERE id = '22222222-2222-2222-2222-222222222222'$$, expect_rows => 1);
SELECT pg_temp.check('manager cannot reopen (admin only)', :M, $$SELECT reopen_period(current_date - 60, '22222222-2222-2222-2222-222222222222')$$, expect_error => true);

-- source screens feed the books
SELECT pg_temp.check('admin reopens the month with an approval from someone else', :A, $$SELECT reopen_period(current_date - 60, '22222222-2222-2222-2222-222222222222')$$, expect_error => false);
SELECT pg_temp.check('mobile money pool entry is recorded', :S, $$INSERT INTO pool_visits (guest_name, amount, payment_method) VALUES ('Visitor 2', 15, 'MTN MoMo')$$, expect_rows => 1);
INSERT INTO pool_visits (guest_name, amount, payment_method) VALUES ('Visitor', 20, 'cash');
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM payments WHERE source_table = 'pool_visits' AND department = 'pool' AND method = 'cash' AND amount = 20) THEN RAISE EXCEPTION 'FAIL: pool visit not turned into a payment'; END IF;
  IF (SELECT sum(credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '4300') <> 35 THEN RAISE EXCEPTION 'FAIL: pool revenue not posted'; END IF;
  IF NOT EXISTS (SELECT 1 FROM payments WHERE source_table = 'pool_visits' AND method = 'mobile_money') THEN RAISE EXCEPTION 'FAIL: momo pool entry method wrong'; END IF;
  RAISE NOTICE 'ok  pool takings reach the ledger';
END $$;

-- =================== CASH CONTROLS ===================
REVOKE ALL ON public.expenses, public.expense_budgets, public.petty_cash_floats, public.petty_cash_topups, public.petty_cash_vouchers,
  public.petty_cash_counts, public.cash_ups, public.bank_accounts, public.bank_statement_lines FROM authenticated;
GRANT SELECT, INSERT, UPDATE ON public.expenses, public.expense_budgets, public.petty_cash_floats, public.petty_cash_vouchers, public.bank_accounts, public.bank_statement_lines TO authenticated;
GRANT SELECT, INSERT ON public.petty_cash_topups, public.petty_cash_counts TO authenticated;
GRANT SELECT ON public.cash_ups TO authenticated;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated;

-- expenses
SELECT pg_temp.check('expense needs a receipt', :S, $$INSERT INTO expenses (account_id, amount, payee, description, receipt_path, paid_from) SELECT id, 80, 'ECG', 'Power bill', '', 'cash' FROM gl_accounts WHERE code = '6010'$$, expect_error => true);
SELECT pg_temp.check('staff files an expense', :S, $$INSERT INTO expenses (account_id, amount, payee, description, receipt_path, paid_from) SELECT id, 120, 'ECG', 'Power bill', 'r/ecg.jpg', 'cash' FROM gl_accounts WHERE code = '6010'$$, expect_rows => 1);
SELECT pg_temp.check('revenue accounts are not expense categories', :S, $$INSERT INTO expenses (account_id, amount, payee, description, receipt_path, paid_from) SELECT id, 5, 'X', 'Nothing', 'r/x.jpg', 'cash' FROM gl_accounts WHERE code = '4000'$$, expect_error => true);
SELECT pg_temp.check('staff cannot approve an expense', :S, $$UPDATE expenses SET status = 'approved'$$, expect_rows => 0);
SELECT pg_temp.check('budget set for electricity', :M, $$INSERT INTO expense_budgets SELECT id, date_trunc('month', current_date)::date, 100 FROM gl_accounts WHERE code = '6010'$$, expect_rows => 1);
SELECT pg_temp.check('manager cannot go over budget', :M, $$UPDATE expenses SET status = 'approved' WHERE payee = 'ECG'$$, expect_error => true);
SELECT pg_temp.check('owner can approve over budget', :A, $$UPDATE expenses SET status = 'approved' WHERE payee = 'ECG'$$, expect_rows => 1);
SELECT pg_temp.check('expense decision is final', :A, $$UPDATE expenses SET status = 'rejected' WHERE payee = 'ECG'$$, expect_error => true);
SELECT pg_temp.check('expense cannot be deleted', :A, 'DELETE FROM expenses', expect_error => true);
SELECT pg_temp.check('manager cannot approve own expense', :M,
  $$WITH e AS (INSERT INTO expenses (account_id, amount, payee, description, receipt_path, paid_from) SELECT id, 10, 'Shop', 'Cleaning supplies', 'r/s.jpg', 'cash' FROM gl_accounts WHERE code = '6060' RETURNING id)
    UPDATE expenses SET status = 'approved' WHERE id IN (SELECT id FROM e)$$, expect_rows => 0);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM gl_journals WHERE source_table = 'expenses') THEN RAISE EXCEPTION 'FAIL: approved expense not posted'; END IF;
  IF (SELECT sum(debit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '6010') <> 120 THEN RAISE EXCEPTION 'FAIL: electricity not debited'; END IF;
  RAISE NOTICE 'ok  approved expense posted Dr expense / Cr cash';
END $$;

-- petty cash
SELECT pg_temp.check('manager sets up a float', :M, $$INSERT INTO petty_cash_floats (id, department, custodian, float_size) VALUES ('33333333-3333-3333-3333-333333333333', 'Front Desk', '00000000-0000-0000-0000-00000000000b', 500)$$, expect_rows => 1);
SELECT pg_temp.check('staff cannot create a float', :S, $$INSERT INTO petty_cash_floats (department, custodian, float_size) VALUES ('Bar', '00000000-0000-0000-0000-00000000000b', 500)$$, expect_error => true);
SELECT pg_temp.check('staff cannot top up', :S, $$INSERT INTO petty_cash_topups (float_id, amount) VALUES ('33333333-3333-3333-3333-333333333333', 500)$$, expect_error => true);
SELECT pg_temp.check('manager tops up the float', :M, $$INSERT INTO petty_cash_topups (float_id, amount) VALUES ('33333333-3333-3333-3333-333333333333', 500)$$, expect_rows => 1);
SELECT pg_temp.check('voucher needs a receipt', :S, $$INSERT INTO petty_cash_vouchers (float_id, account_id, amount, payee, description, receipt_path) SELECT '33333333-3333-3333-3333-333333333333', id, 20, 'Vendor', 'Light bulbs', '' FROM gl_accounts WHERE code = '6040'$$, expect_error => true);
SELECT pg_temp.check('small voucher is approved at once', :S, $$INSERT INTO petty_cash_vouchers (float_id, account_id, amount, payee, description, receipt_path) SELECT '33333333-3333-3333-3333-333333333333', id, 60, 'Vendor', 'Light bulbs', 'r/pv1.jpg' FROM gl_accounts WHERE code = '6040'$$, expect_rows => 1);
SELECT pg_temp.check('large voucher waits for a manager', :S, $$INSERT INTO petty_cash_vouchers (float_id, account_id, amount, payee, description, receipt_path) SELECT '33333333-3333-3333-3333-333333333333', id, 300, 'Plumber', 'Pipe repair', 'r/pv2.jpg' FROM gl_accounts WHERE code = '6040'$$, expect_rows => 1);
DO $$ BEGIN
  IF (SELECT status FROM petty_cash_vouchers WHERE amount = 60) <> 'approved' THEN RAISE EXCEPTION 'FAIL: small voucher not auto-approved'; END IF;
  IF (SELECT status FROM petty_cash_vouchers WHERE amount = 300) <> 'pending' THEN RAISE EXCEPTION 'FAIL: large voucher not pending'; END IF;
  IF (SELECT count(DISTINCT voucher_no) FROM petty_cash_vouchers) <> 2 THEN RAISE EXCEPTION 'FAIL: voucher numbers not unique'; END IF;
  IF petty_cash_balance('33333333-3333-3333-3333-333333333333') <> 440 THEN RAISE EXCEPTION 'FAIL: balance should be 440'; END IF;
  RAISE NOTICE 'ok  vouchers numbered, small one posted, balance 440';
END $$;
SELECT pg_temp.check('custodian cannot approve own voucher', :S, $$UPDATE petty_cash_vouchers SET status = 'approved' WHERE amount = 300$$, expect_rows => 0);
SELECT pg_temp.check('manager approves the large voucher', :M, $$UPDATE petty_cash_vouchers SET status = 'approved' WHERE amount = 300$$, expect_rows => 1);
SELECT pg_temp.check('voucher beyond the float is refused', :S, $$INSERT INTO petty_cash_vouchers (float_id, account_id, amount, payee, description, receipt_path) SELECT '33333333-3333-3333-3333-333333333333', id, 90, 'X', 'Too much', 'r/pv3.jpg' FROM gl_accounts WHERE code = '6040'$$, expect_error => true);
SELECT pg_temp.check('custodian counts the drawer', :S, $$SELECT count_petty_cash('33333333-3333-3333-3333-333333333333', 130, 'day')$$, expect_error => false);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF (SELECT difference FROM petty_cash_counts) <> -10 THEN RAISE EXCEPTION 'FAIL: expected a 10 shortage'; END IF;
  IF (SELECT sum(debit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '6090') <> 10 THEN RAISE EXCEPTION 'FAIL: shortage not booked'; END IF;
  IF petty_cash_balance('33333333-3333-3333-3333-333333333333') <> 130 THEN RAISE EXCEPTION 'FAIL: balance should now equal the count'; END IF;
  RAISE NOTICE 'ok  petty cash shortage recorded and booked';
END $$;
SELECT pg_temp.check('counts cannot be edited', :A, 'UPDATE petty_cash_counts SET counted = 1', expect_error => true);
SELECT pg_temp.check('vouchers cannot be deleted', :A, 'DELETE FROM petty_cash_vouchers', expect_error => true);

-- cash-up (the cashier earlier recorded 212.50 cash in restaurant)
SELECT pg_temp.check('cashier cannot insert a cash-up directly', :S, $$INSERT INTO cash_ups (cashier, department, business_date, from_at, through_at, expected_cash, counted_cash, expected_momo, counted_momo, expected_card, counted_card, variance, cash_variance) VALUES ('00000000-0000-0000-0000-00000000000b', 'restaurant', current_date, now(), now(), 0, 0, 0, 0, 0, 0, 0, 0)$$, expect_error => true);
SELECT pg_temp.check('cashier submits a blind count', :S, $$SELECT submit_cash_up('restaurant', current_date, 'day', 200, 0, 0)$$, expect_error => false);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF (SELECT expected_cash FROM cash_ups WHERE department = 'restaurant') <> 212.50 THEN RAISE EXCEPTION 'FAIL: expected cash wrong: %', (SELECT expected_cash FROM cash_ups WHERE department = 'restaurant'); END IF;
  IF (SELECT cash_variance FROM cash_ups WHERE department = 'restaurant') <> -12.50 THEN RAISE EXCEPTION 'FAIL: variance wrong'; END IF;
  IF (SELECT cashier FROM cash_ups WHERE department = 'restaurant') <> '00000000-0000-0000-0000-00000000000b'::uuid THEN RAISE EXCEPTION 'FAIL: cashier wrong'; END IF;
  RAISE NOTICE 'ok  expected cash comes from recorded receipts; shortage of 12.50 captured';
END $$;
SELECT pg_temp.check('second cash-up starts after the first', :S, $$SELECT submit_cash_up('restaurant', current_date, 'night', 0, 0, 0)$$, expect_error => false);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF (SELECT expected_cash FROM cash_ups WHERE shift = 'night') <> 0 THEN RAISE EXCEPTION 'FAIL: receipts counted twice'; END IF;
  RAISE NOTICE 'ok  receipts are never counted in two cash-ups';
END $$;
SELECT pg_temp.check('cash-up cannot be edited', :A, 'UPDATE cash_ups SET counted_cash = 999', expect_error => true);

-- reconciliation
SELECT pg_temp.check('manager adds the momo account', :M, $$INSERT INTO bank_accounts (id, name, kind) VALUES ('44444444-4444-4444-4444-444444444444', 'MTN MoMo', 'mobile_money')$$, expect_rows => 1);
SELECT pg_temp.check('staff cannot add a bank account', :S, $$INSERT INTO bank_accounts (name, kind) VALUES ('Mine', 'bank')$$, expect_error => true);
INSERT INTO payments (department, method, amount, reference, business_date, received_by) VALUES
  ('bar', 'mobile_money', 30, 'TXN-2002', current_date - 5, '00000000-0000-0000-0000-00000000000b'),
  ('bar', 'mobile_money', 40, 'TXN-3003', current_date - 5, '00000000-0000-0000-0000-00000000000b'),
  ('bar', 'mobile_money', 25, 'TXN-4004', current_date - 5, '00000000-0000-0000-0000-00000000000b');
SELECT pg_temp.check('manager imports statement lines', :M, $$INSERT INTO bank_statement_lines (bank_account_id, txn_date, reference, amount, description) VALUES
  ('44444444-4444-4444-4444-444444444444', current_date, 'TXN-1001', 50, 'ok line'),
  ('44444444-4444-4444-4444-444444444444', current_date - 5, 'TXN-4004', 25, 'ok old line'),
  ('44444444-4444-4444-4444-444444444444', current_date - 5, 'TXN-3003', 45, 'wrong amount'),
  ('44444444-4444-4444-4444-444444444444', current_date - 5, 'TXN-9999', 75, 'nobody recorded this')$$, expect_rows => 4);
SELECT pg_temp.check('the same reference cannot be imported twice', :M, $$INSERT INTO bank_statement_lines (bank_account_id, txn_date, reference, amount) VALUES ('44444444-4444-4444-4444-444444444444', current_date, 'txn-1001', 50)$$, expect_error => true);
SELECT pg_temp.check('staff cannot reconcile', :S, 'SELECT reconcile_payments(current_date - 10, current_date)', expect_error => true);
SELECT pg_temp.check('manager reconciles', :M, 'SELECT reconcile_payments(current_date - 10, current_date)', expect_error => false);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF (SELECT count(*) FROM bank_statement_lines WHERE status = 'matched') <> 2 THEN RAISE EXCEPTION 'FAIL: expected 2 matched lines, got %', (SELECT count(*) FROM bank_statement_lines WHERE status = 'matched'); END IF;
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'amount_mismatch') THEN RAISE EXCEPTION 'FAIL: amount mismatch not flagged'; END IF;
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'payment_not_received' AND summary LIKE '%TXN-2002%') THEN RAISE EXCEPTION 'FAIL: unreceived payment not flagged'; END IF;
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'received_not_recorded' AND summary LIKE '%TXN-9999%') THEN RAISE EXCEPTION 'FAIL: unrecorded receipt not flagged'; END IF;
  IF EXISTS (SELECT 1 FROM red_flags WHERE rule = 'payment_not_received' AND summary LIKE '%TXN-4004%') THEN RAISE EXCEPTION 'FAIL: matched payment wrongly flagged'; END IF;
  RAISE NOTICE 'ok  reconciliation matched 2 and flagged mismatch, missing payment and unrecorded receipt';
END $$;
SELECT pg_temp.check('reconciling again adds nothing', :M, 'SELECT reconcile_payments(current_date - 10, current_date)', expect_error => false);
SELECT pg_temp.check('statement lines cannot be edited', :M, $$UPDATE bank_statement_lines SET amount = 1$$, expect_error => true);
SELECT pg_temp.check('ignoring a line needs a reason', :M, $$UPDATE bank_statement_lines SET status = 'ignored' WHERE reference = 'TXN-9999'$$, expect_error => true);
SELECT pg_temp.check('statement lines cannot be deleted', :A, 'DELETE FROM bank_statement_lines', expect_error => true);
SELECT pg_temp.check('daily earned-vs-received report', :M, 'SELECT * FROM recon_daily(current_date - 10, current_date)', expect_error => false);
SELECT pg_temp.check('staff cannot read the report', :S, 'SELECT * FROM recon_daily(current_date - 10, current_date)', expect_error => true);
\echo CASH TESTS DONE
