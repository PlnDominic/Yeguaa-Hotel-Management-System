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
REVOKE ALL ON public.checkout_settlements, public.alert_recipients, public.red_flag_alerts FROM authenticated;
GRANT SELECT, INSERT ON public.checkout_settlements TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.alert_recipients TO authenticated;
GRANT SELECT ON public.red_flag_alerts TO authenticated;
REVOKE ALL ON public.goods_receipts, public.goods_receipt_items, public.supplier_invoices, public.supplier_invoice_items, public.stock_counts FROM authenticated;
GRANT SELECT ON public.goods_receipts, public.goods_receipt_items, public.supplier_invoices, public.supplier_invoice_items, public.stock_counts TO authenticated;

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

-- =================== PROCUREMENT & RECIPES ===================
INSERT INTO inventory_suppliers (id, name) VALUES ('51000000-0000-0000-0000-000000000001', 'Acme Foods');
INSERT INTO inventory_items (id, name, unit_of_measure, current_stock, unit_cost) VALUES
  ('52000000-0000-0000-0000-000000000001', 'Rice', 'kg', 10, 5),
  ('52000000-0000-0000-0000-000000000002', 'Chicken', 'kg', 2, 20);
INSERT INTO inventory_purchase_orders (id, supplier_id, status, created_by) VALUES
  ('53000000-0000-0000-0000-000000000001', '51000000-0000-0000-0000-000000000001', 'draft', '00000000-0000-0000-0000-00000000000b');
INSERT INTO inventory_purchase_order_items (id, purchase_order_id, item_id, quantity, unit_price, total_price) VALUES
  ('54000000-0000-0000-0000-000000000001', '53000000-0000-0000-0000-000000000001', '52000000-0000-0000-0000-000000000001', 100, 5, 500),
  ('54000000-0000-0000-0000-000000000002', '53000000-0000-0000-0000-000000000001', '52000000-0000-0000-0000-000000000002', 10, 20, 200);

SELECT pg_temp.check('goods cannot be received on an unapproved order', :S, $$SELECT receive_goods('53000000-0000-0000-0000-000000000001', '[{"po_item_id":"54000000-0000-0000-0000-000000000001","quantity":10}]')$$, expect_error => true);
SELECT pg_temp.check('staff cannot approve an order', :S, $$SELECT approve_purchase_order('53000000-0000-0000-0000-000000000001')$$, expect_error => true);
SELECT pg_temp.check('manager approves the order', :M, $$SELECT approve_purchase_order('53000000-0000-0000-0000-000000000001')$$, expect_error => false);
SELECT pg_temp.check('an approved order cannot be approved twice', :M, $$SELECT approve_purchase_order('53000000-0000-0000-0000-000000000001')$$, expect_error => true);
SELECT pg_temp.check('cannot receive more than ordered', :S, $$SELECT receive_goods('53000000-0000-0000-0000-000000000001', '[{"po_item_id":"54000000-0000-0000-0000-000000000001","quantity":101}]')$$, expect_error => true);
SELECT pg_temp.check('receive part of the order', :S, $$SELECT receive_goods('53000000-0000-0000-0000-000000000001', '[{"po_item_id":"54000000-0000-0000-0000-000000000001","quantity":60},{"po_item_id":"54000000-0000-0000-0000-000000000002","quantity":10}]', NULL, 'WB-1')$$, expect_error => false);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF (SELECT current_stock FROM inventory_items WHERE name = 'Rice') <> 70 THEN RAISE EXCEPTION 'FAIL: stock not raised by receipt (got %)', (SELECT current_stock FROM inventory_items WHERE name = 'Rice'); END IF;
  IF (SELECT status FROM inventory_purchase_orders WHERE id = '53000000-0000-0000-0000-000000000001') <> 'ordered' THEN RAISE EXCEPTION 'FAIL: order should stay open'; END IF;
  RAISE NOTICE 'ok  receipt raises stock and leaves the order open';
END $$;
INSERT INTO inventory_purchase_orders (id, supplier_id, status, created_by) VALUES ('53000000-0000-0000-0000-0000000000aa', '51000000-0000-0000-0000-000000000001', 'draft', '00000000-0000-0000-0000-00000000000b');
SELECT pg_temp.check('a manager cannot mark an order approved by hand', :M, $$UPDATE inventory_purchase_orders SET status = 'approved' WHERE id = '53000000-0000-0000-0000-0000000000aa'$$, expect_error => true);
SELECT pg_temp.check('an approved order cannot be repriced', :M, $$UPDATE inventory_purchase_order_items SET unit_price = 1 WHERE purchase_order_id = '53000000-0000-0000-0000-000000000001'$$, expect_error => true);
SELECT pg_temp.check('received quantities cannot be typed in', :M, $$UPDATE inventory_purchase_order_items SET received_quantity = 100 WHERE purchase_order_id = '53000000-0000-0000-0000-000000000001'$$, expect_error => true);
SELECT pg_temp.check('an approved order cannot be deleted', :M, $$DELETE FROM inventory_purchase_orders WHERE id = '53000000-0000-0000-0000-000000000001'$$, expect_error => true);
SELECT pg_temp.check('receipts cannot be edited', :A, 'UPDATE goods_receipt_items SET quantity = 1', expect_error => true);

-- supplier invoices
SELECT pg_temp.check('staff cannot enter an invoice', :S, $$SELECT submit_supplier_invoice('51000000-0000-0000-0000-000000000001', '53000000-0000-0000-0000-000000000001', 'INV-1', current_date, '[{"po_item_id":"54000000-0000-0000-0000-000000000001","description":"Rice","quantity":60,"unit_price":5}]')$$, expect_error => true);
SELECT pg_temp.check('a matching invoice is accepted as matched', :M, $$SELECT submit_supplier_invoice('51000000-0000-0000-0000-000000000001', '53000000-0000-0000-0000-000000000001', 'INV-1', current_date, '[{"po_item_id":"54000000-0000-0000-0000-000000000001","description":"Rice","quantity":60,"unit_price":5},{"po_item_id":"54000000-0000-0000-0000-000000000002","description":"Chicken","quantity":10,"unit_price":20}]')$$, expect_error => false);
SELECT pg_temp.check('the same invoice number cannot be entered twice', :M, $$SELECT submit_supplier_invoice('51000000-0000-0000-0000-000000000001', NULL, ' inv-1 ', current_date, '[{"description":"x","quantity":1,"unit_price":1}]')$$, expect_error => true);
SELECT pg_temp.check('an over-priced, over-quantity invoice is flagged', :M, $$SELECT submit_supplier_invoice('51000000-0000-0000-0000-000000000001', '53000000-0000-0000-0000-000000000001', 'INV-2', current_date, '[{"po_item_id":"54000000-0000-0000-0000-000000000001","description":"Rice","quantity":90,"unit_price":6}]')$$, expect_error => false);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF (SELECT status FROM supplier_invoices WHERE invoice_no = 'INV-1') <> 'matched' THEN RAISE EXCEPTION 'FAIL: INV-1 should be matched'; END IF;
  IF (SELECT status FROM supplier_invoices WHERE invoice_no = 'INV-2') <> 'flagged' THEN RAISE EXCEPTION 'FAIL: INV-2 should be flagged'; END IF;
  IF jsonb_array_length((SELECT issues FROM supplier_invoices WHERE invoice_no = 'INV-2')) < 2 THEN RAISE EXCEPTION 'FAIL: expected price and quantity issues'; END IF;
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'supplier_invoice_flagged') THEN RAISE EXCEPTION 'FAIL: mismatch not red-flagged'; END IF;
  RAISE NOTICE 'ok  invoice matching flags price and quantity';
END $$;
SELECT pg_temp.check('invoice status cannot be edited directly', :A, $$UPDATE supplier_invoices SET status = 'approved'$$, expect_error => true);
SELECT pg_temp.check('invoices cannot be deleted', :A, 'DELETE FROM supplier_invoices', expect_error => true);
SELECT pg_temp.check('the enterer cannot approve their own invoice', :M, $$SELECT approve_supplier_invoice((SELECT id FROM supplier_invoices WHERE invoice_no = 'INV-1'))$$, expect_error => true);
SELECT pg_temp.check('owner approves the matched invoice', :A, $$SELECT approve_supplier_invoice((SELECT id FROM supplier_invoices WHERE invoice_no = 'INV-1'))$$, expect_error => false);
SELECT pg_temp.check('a mismatched invoice needs an explanation', :A, $$SELECT approve_supplier_invoice((SELECT id FROM supplier_invoices WHERE invoice_no = 'INV-2'))$$, expect_error => true);
SELECT pg_temp.check('a mismatched invoice can be rejected', :A, $$SELECT approve_supplier_invoice((SELECT id FROM supplier_invoices WHERE invoice_no = 'INV-2'), 'wrong price', true)$$, expect_error => false);
SELECT pg_temp.check('an unapproved invoice cannot be paid', :M, $$SELECT pay_supplier_invoice((SELECT id FROM supplier_invoices WHERE invoice_no = 'INV-2'), 'cash')$$, expect_error => true);
SELECT pg_temp.check('a momo payment needs a reference', :M, $$SELECT pay_supplier_invoice((SELECT id FROM supplier_invoices WHERE invoice_no = 'INV-1'), 'mobile_money')$$, expect_error => true);
SELECT pg_temp.check('pay the approved invoice', :M, $$SELECT pay_supplier_invoice((SELECT id FROM supplier_invoices WHERE invoice_no = 'INV-1'), 'bank', 'CHQ-77')$$, expect_error => false);
SELECT pg_temp.check('a paid invoice cannot be paid again', :M, $$SELECT pay_supplier_invoice((SELECT id FROM supplier_invoices WHERE invoice_no = 'INV-1'), 'bank', 'CHQ-78')$$, expect_error => true);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF (SELECT debit - credit FROM gl_balances_as_of(current_date) WHERE code = '2000') <> 0 THEN RAISE EXCEPTION 'FAIL: payables should be cleared'; END IF;
  RAISE NOTICE 'ok  invoice approval and payment post to the ledger and clear payables';
END $$;

-- recipes and costing
INSERT INTO restaurant_categories (id, name) VALUES ('55000000-0000-0000-0000-000000000001', 'Mains');
INSERT INTO restaurant_menu_items (id, name, price, category_id) VALUES ('56000000-0000-0000-0000-000000000001', 'Jollof', 50, '55000000-0000-0000-0000-000000000001');
SELECT pg_temp.check('staff cannot write recipes', :S, $$INSERT INTO recipes (menu_item_id, yield_portions) VALUES ('56000000-0000-0000-0000-000000000001', 4)$$, expect_error => true);
SELECT pg_temp.check('manager writes a recipe', :M, $$INSERT INTO recipes (id, menu_item_id, yield_portions) VALUES ('57000000-0000-0000-0000-000000000001', '56000000-0000-0000-0000-000000000001', 4)$$, expect_rows => 1);
SELECT pg_temp.check('manager adds ingredients', :M, $$INSERT INTO recipe_ingredients (recipe_id, item_id, quantity) VALUES ('57000000-0000-0000-0000-000000000001', '52000000-0000-0000-0000-000000000001', 2), ('57000000-0000-0000-0000-000000000001', '52000000-0000-0000-0000-000000000002', 1)$$, expect_rows => 2);
SELECT pg_temp.act(:M);
DO $$ DECLARE c RECORD; BEGIN
  SELECT * INTO c FROM recipe_costing() WHERE name = 'Jollof';
  -- (2*5 + 1*20) / 4 = 7.50 ; 7.5/50 = 15%
  IF c.cost_per_portion <> 7.50 OR c.food_cost_pct <> 15.0 THEN RAISE EXCEPTION 'FAIL: costing wrong (% / %)', c.cost_per_portion, c.food_cost_pct; END IF;
  RAISE NOTICE 'ok  recipe costing: cost per portion and food-cost %%';
END $$;
SELECT pg_temp.check('staff cannot see costing', :S, 'SELECT * FROM recipe_costing()', expect_rows => 0);

INSERT INTO restaurant_orders (id, status, order_type, total_amount) VALUES ('58000000-0000-0000-0000-000000000001', 'pending', 'dine-in', 100);
SELECT pg_temp.check('an order line deducts recipe stock', :S, $$INSERT INTO restaurant_order_items (order_id, menu_item_id, quantity, unit_price, total_price) VALUES ('58000000-0000-0000-0000-000000000001', '56000000-0000-0000-0000-000000000001', 2, 50, 100)$$, expect_rows => 1);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  -- 2 portions of 4 => rice 1, chicken 0.5
  IF (SELECT current_stock FROM inventory_items WHERE name = 'Rice') <> 69 THEN RAISE EXCEPTION 'FAIL: rice not deducted (%)', (SELECT current_stock FROM inventory_items WHERE name = 'Rice'); END IF;
  IF (SELECT current_stock FROM inventory_items WHERE name = 'Chicken') <> 11.5 THEN RAISE EXCEPTION 'FAIL: chicken not deducted (%)', (SELECT current_stock FROM inventory_items WHERE name = 'Chicken'); END IF;
  IF NOT EXISTS (SELECT 1 FROM gl_journals WHERE source_table = 'inventory_transactions') THEN RAISE EXCEPTION 'FAIL: cost of sales not posted'; END IF;
  RAISE NOTICE 'ok  recipe deduction lowers stock and posts cost of sales';
END $$;

-- adjustments and negative stock
SELECT pg_temp.check('a stock adjustment without approval is refused', :S, $$INSERT INTO inventory_transactions (item_id, transaction_type, quantity, notes, performed_by) VALUES ('52000000-0000-0000-0000-000000000001', 'adjustment', -5, 'spoiled sacks', '00000000-0000-0000-0000-00000000000b')$$, expect_error => true);
SELECT pg_temp.check('staff cannot use more than is in stock', :S, $$INSERT INTO inventory_transactions (item_id, transaction_type, quantity, notes, performed_by) VALUES ('52000000-0000-0000-0000-000000000002', 'consumption', 999, 'kitchen use', '00000000-0000-0000-0000-00000000000b')$$, expect_error => true);
SELECT pg_temp.check('staff raise an adjustment request', :S, $$INSERT INTO approval_requests (kind, subject_table, subject_id, reason, requested_by) VALUES ('stock_adjustment', 'inventory_items', '52000000-0000-0000-0000-000000000001', 'spoiled sacks, 5kg', '00000000-0000-0000-0000-00000000000b')$$, expect_rows => 1);
SELECT pg_temp.check('manager approves the request', :M, $$UPDATE approval_requests SET status = 'approved' WHERE kind = 'stock_adjustment'$$, expect_rows => 1);
SELECT pg_temp.check('the approved adjustment goes through', :S, $$INSERT INTO inventory_transactions (item_id, transaction_type, quantity, notes, performed_by) VALUES ('52000000-0000-0000-0000-000000000001', 'adjustment', -5, 'spoiled sacks', '00000000-0000-0000-0000-00000000000b')$$, expect_rows => 1);
SELECT pg_temp.check('the approval cannot be reused', :S, $$INSERT INTO inventory_transactions (item_id, transaction_type, quantity, notes, performed_by) VALUES ('52000000-0000-0000-0000-000000000001', 'adjustment', -5, 'spoiled again', '00000000-0000-0000-0000-00000000000b')$$, expect_error => true);

-- stock counts
SELECT pg_temp.check('a stock count with a shortage is recorded', :S, $$SELECT record_stock_count('52000000-0000-0000-0000-000000000001', 60, 'monthly count')$$, expect_error => false);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'stock_shortage') THEN RAISE EXCEPTION 'FAIL: shortage not flagged'; END IF;
  IF (SELECT difference FROM stock_counts LIMIT 1) <> -4 THEN RAISE EXCEPTION 'FAIL: wrong difference (%)', (SELECT difference FROM stock_counts LIMIT 1); END IF;
  RAISE NOTICE 'ok  stock count difference flagged';
END $$;
SELECT pg_temp.check('stock counts cannot be edited', :A, 'UPDATE stock_counts SET counted = 99', expect_error => true);

-- =================== CHECK-OUT, ALERTS, DASHBOARD ===================
UPDATE rooms SET status = 'Available' WHERE id = 2;
INSERT INTO reservations (id, room_id, room_number, guest_name, status, check_in_date, check_out_date, room_type, room_price) VALUES
  ('61000000-0000-0000-0000-000000000001', 1, 101, 'Ama Mensah', 'Checked In', now() - interval '3 days', now(), 'Std', 100),
  ('61000000-0000-0000-0000-000000000002', 2, 102, 'Kofi Boateng', 'Checked In', now() - interval '1 day', now(), 'Std', 100);
UPDATE rooms SET status = 'Occupied' WHERE id IN (1, 2);
INSERT INTO checkin_records (reservation_id, room_id, guest_name, id_type, id_number, deposit_amount, deposit_method, checked_in_by) VALUES
  ('61000000-0000-0000-0000-000000000001', 1, 'Ama Mensah', 'Passport', 'G1', 100, 'cash', '00000000-0000-0000-0000-00000000000b'),
  ('61000000-0000-0000-0000-000000000002', 2, 'Kofi Boateng', 'Passport', 'G2', 100, 'cash', '00000000-0000-0000-0000-00000000000b');

SELECT pg_temp.check('staff cannot free an unsettled room', :S, $$UPDATE rooms SET status = 'Available' WHERE id = 1$$, expect_error => true);
SELECT pg_temp.check('staff cannot close an unsettled reservation', :S, $$UPDATE reservations SET status = 'Checked Out' WHERE id = '61000000-0000-0000-0000-000000000001'$$, expect_error => true);

SELECT pg_temp.check('a settlement whose total does not add up is refused', :S, $$INSERT INTO checkout_settlements (room_id, guest_name, room_total, late_checkout_fee, extras_total, deposit_paid, payment_received, payment_method, total_due, balance)
  VALUES (1, 'Ama Mensah', 300, 0, 0, 100, 200, 'Cash', 250, -50)$$, expect_error => true);
SELECT pg_temp.check('a deposit larger than the recorded one is refused', :S, $$INSERT INTO checkout_settlements (room_id, guest_name, room_total, late_checkout_fee, extras_total, deposit_paid, payment_received, payment_method, total_due, balance)
  VALUES (1, 'Ama Mensah', 300, 0, 0, 250, 50, 'Cash', 300, 0)$$, expect_error => true);
SELECT pg_temp.check('an unpaid balance is refused without approval', :S, $$INSERT INTO checkout_settlements (room_id, guest_name, room_total, late_checkout_fee, extras_total, deposit_paid, payment_received, payment_method, total_due, balance)
  VALUES (1, 'Ama Mensah', 300, 0, 0, 100, 100, 'Cash', 300, 100)$$, expect_error => true);
SELECT pg_temp.check('the cashier asks for approval', :S, $$INSERT INTO approval_requests (kind, subject_table, subject_id, amount, reason, requested_by) VALUES ('checkout_with_balance', 'rooms', '1', 100, 'Company will pay by invoice', '00000000-0000-0000-0000-00000000000b')$$, expect_rows => 1);
SELECT pg_temp.check('a manager approves it', :M, $$UPDATE approval_requests SET status = 'approved' WHERE kind = 'checkout_with_balance'$$, expect_rows => 1);
SELECT pg_temp.check('the approved balance goes through', :S, $$INSERT INTO checkout_settlements (room_id, guest_name, room_total, late_checkout_fee, extras, extras_total, deposit_paid, payment_received, payment_method, total_due, balance)
  VALUES (1, 'Ama Mensah', 250, 0, '[{"description":"Minibar","amount":50}]'::jsonb, 50, 100, 100, 'Cash', 300, 100)$$, expect_rows => 1);
SELECT pg_temp.check('the approval cannot be reused', :S, $$INSERT INTO checkout_settlements (room_id, guest_name, room_total, late_checkout_fee, extras_total, deposit_paid, payment_received, payment_method, total_due, balance)
  VALUES (1, 'Ama Mensah', 300, 0, 0, 100, 100, 'Cash', 300, 100)$$, expect_error => true);
SELECT pg_temp.act(:M);
DO $$ DECLARE d NUMERIC; c NUMERIC; ar NUMERIC; BEGIN
  SELECT COALESCE(sum(l.debit),0), COALESCE(sum(l.credit),0) INTO d, c FROM gl_lines l JOIN gl_journals j ON j.id = l.journal_id WHERE j.source_table = 'checkout_settlements';
  IF d <> c OR d <> 300 THEN RAISE EXCEPTION 'FAIL: settlement journal wrong (dr %, cr %)', d, c; END IF;
  SELECT COALESCE(sum(l.debit - l.credit),0) INTO ar FROM gl_lines l JOIN gl_journals j ON j.id = l.journal_id JOIN gl_accounts a ON a.id = l.account_id WHERE j.source_table = 'checkout_settlements' AND a.code = '1100';
  IF ar <> 100 THEN RAISE EXCEPTION 'FAIL: receivable not posted (%)', ar; END IF;
  IF NOT EXISTS (SELECT 1 FROM payments WHERE source_table = 'checkout_settlements' AND amount = 100 AND department = 'rooms') THEN RAISE EXCEPTION 'FAIL: room payment not recorded for cash-up'; END IF;
  RAISE NOTICE 'ok  settlement posts room revenue, extras, deposit applied and the approved receivable';
END $$;
SELECT pg_temp.check('once settled the room can be freed', :S, $$UPDATE rooms SET status = 'Available' WHERE id = 1$$, expect_rows => 1);
SELECT pg_temp.check('once settled the reservation can be closed', :S, $$UPDATE reservations SET status = 'Checked Out' WHERE id = '61000000-0000-0000-0000-000000000001'$$, expect_rows => 1);

-- refund of an excess deposit
SELECT pg_temp.check('an overpaid deposit is refunded through the ledger', :S, $$INSERT INTO checkout_settlements (room_id, guest_name, room_total, late_checkout_fee, extras_total, deposit_paid, payment_received, total_due, balance)
  VALUES (2, 'Kofi Boateng', 60, 0, 0, 100, 0, 60, -40)$$, expect_rows => 1);
SELECT pg_temp.check('a manager may override but it is flagged', :M, $$UPDATE rooms SET status = 'Occupied' WHERE id = 1$$, expect_rows => 1);
INSERT INTO reservations (id, room_id, room_number, guest_name, status, check_in_date, check_out_date, room_type, room_price) VALUES ('61000000-0000-0000-0000-000000000003', 1, 101, 'Walk In', 'Checked In', now(), now(), 'Std', 100);
INSERT INTO checkin_records (reservation_id, room_id, guest_name, id_type, id_number, deposit_amount, deposit_method, checked_in_by) VALUES ('61000000-0000-0000-0000-000000000003', 1, 'Walk In', 'Passport', 'G3', 0, 'cash', '00000000-0000-0000-0000-00000000000b');
SELECT pg_temp.check('manager override of a new unsettled stay is allowed', :M, $$UPDATE rooms SET status = 'Available' WHERE id = 1$$, expect_rows => 1);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'checkout_without_settlement') THEN RAISE EXCEPTION 'FAIL: manager override not flagged'; END IF;
  RAISE NOTICE 'ok  manager override is flagged';
END $$;

-- finance detection rules
INSERT INTO inventory_transactions (item_id, transaction_type, quantity, unit_price, total_price, reference_number, department, performed_by)
  VALUES ('52000000-0000-0000-0000-000000000001', 'purchase', 5, 5, 25, 'cash buy', 'Store', '00000000-0000-0000-0000-00000000000b');
SELECT pg_temp.check('staff cannot run detection', :S, 'SELECT detect_red_flags(7)', expect_error => true);
SELECT pg_temp.check('manager runs detection', :M, 'SELECT detect_red_flags(7)', expect_error => false);
SELECT pg_temp.act(:M);
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'purchase_without_po') THEN RAISE EXCEPTION 'FAIL: purchase without PO not flagged'; END IF;
  IF NOT EXISTS (SELECT 1 FROM red_flags WHERE rule = 'cash_up_variance') THEN RAISE EXCEPTION 'FAIL: cash-up variance not flagged'; END IF;
  RAISE NOTICE 'ok  finance rules flag purchases without a PO and cash-up differences';
END $$;
SELECT pg_temp.check('detecting again adds nothing new', :M, 'SELECT detect_red_flags(7)', expect_error => false);

-- alerts
SELECT pg_temp.check('staff cannot see recipients', :S, 'SELECT * FROM alert_recipients', expect_rows => 0);
SELECT pg_temp.check('a manager cannot add a recipient', :M, $$INSERT INTO alert_recipients (name, channel, destination) VALUES ('X', 'sms', '0240000000')$$, expect_error => true);
SELECT pg_temp.check('the owner adds an SMS recipient', :A, $$INSERT INTO alert_recipients (id, name, channel, destination, min_severity) VALUES ('71000000-0000-0000-0000-000000000001', 'Owner phone', 'sms', '+233240000000', 'high')$$, expect_rows => 1);
SELECT pg_temp.check('the same number cannot be added twice', :A, $$INSERT INTO alert_recipients (name, channel, destination) VALUES ('Dup', 'sms', '+233240000000')$$, expect_error => true);
SELECT pg_temp.check('the digest is not open to signed-in users', :A, $$SELECT * FROM alert_digest('71000000-0000-0000-0000-000000000001')$$, expect_error => true);
DO $$ DECLARE n INT; m INT; BEGIN
  SELECT count(*) INTO n FROM alert_digest('71000000-0000-0000-0000-000000000001');
  IF n = 0 THEN RAISE EXCEPTION 'FAIL: digest is empty'; END IF;
  IF EXISTS (SELECT 1 FROM alert_digest('71000000-0000-0000-0000-000000000001') WHERE severity <> 'high') THEN RAISE EXCEPTION 'FAIL: digest ignores minimum severity'; END IF;
  INSERT INTO red_flag_alerts (flag_id, recipient_id, channel, status) SELECT flag_id, '71000000-0000-0000-0000-000000000001', 'sms', 'sent' FROM alert_digest('71000000-0000-0000-0000-000000000001');
  SELECT count(*) INTO m FROM alert_digest('71000000-0000-0000-0000-000000000001');
  IF m <> 0 THEN RAISE EXCEPTION 'FAIL: flags would be sent twice'; END IF;
  BEGIN
    INSERT INTO red_flag_alerts (flag_id, recipient_id, channel, status) SELECT id, '71000000-0000-0000-0000-000000000001', 'sms', 'sent' FROM red_flags WHERE severity = 'high' LIMIT 1;
    RAISE EXCEPTION 'FAIL: duplicate delivery accepted';
  EXCEPTION WHEN unique_violation THEN NULL; END;
  RAISE NOTICE 'ok  digest respects severity and every flag is delivered once';
END $$;
SELECT pg_temp.check('the delivery log cannot be edited', :A, 'UPDATE red_flag_alerts SET status = ''failed''', expect_error => true);

-- owner dashboard
SELECT pg_temp.check('staff cannot open the owner dashboard', :S, 'SELECT owner_dashboard(current_date - 7, current_date)', expect_error => true);
SELECT pg_temp.check('an invalid range is refused', :M, 'SELECT owner_dashboard(current_date, current_date - 7)', expect_error => true);
SELECT pg_temp.act(:M);
DO $$ DECLARE d JSONB; BEGIN
  d := owner_dashboard(current_date - 7, current_date);
  IF (d ->> 'revenue')::NUMERIC <= 0 THEN RAISE EXCEPTION 'FAIL: no revenue in dashboard'; END IF;
  IF d -> 'occupancy' ->> 'rooms' IS NULL OR d -> 'red_flags' ->> 'open' IS NULL OR d ->> 'net_profit' IS NULL THEN RAISE EXCEPTION 'FAIL: dashboard keys missing: %', d; END IF;
  IF (d ->> 'receivables')::NUMERIC <> 100 THEN RAISE EXCEPTION 'FAIL: receivables should be 100, got %', d ->> 'receivables'; END IF;
  RAISE NOTICE 'ok  owner dashboard returns revenue, profit, occupancy, receivables and flags';
END $$;
\echo ALL FINANCE TESTS DONE
