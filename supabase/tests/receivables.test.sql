\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$ SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), '')) $f$;
CREATE OR REPLACE FUNCTION pg_temp.act(u TEXT) RETURNS VOID LANGUAGE sql AS $$ SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', '1' || substr(u, 2), false); $$;
CREATE OR REPLACE FUNCTION pg_temp.fails(q TEXT) RETURNS BOOLEAN LANGUAGE plpgsql AS $$ BEGIN EXECUTE q; RETURN false; EXCEPTION WHEN OTHERS THEN RETURN true; END $$;
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000a1', 'admin@x'), ('00000000-0000-0000-0000-0000000000b1', 'mgr@x'), ('00000000-0000-0000-0000-0000000000c1', 'acct@x'), ('00000000-0000-0000-0000-0000000000d1', 'staff@x');
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email IN ('admin@x','mgr@x','acct@x','staff@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin', 'admin', 'Management'), ('00000000-0000-0000-0000-0000000000b1', 'Mgr', 'manager', 'Management'),
  ('00000000-0000-0000-0000-0000000000c1', 'Acct', 'accountant', 'Accounting'), ('00000000-0000-0000-0000-0000000000d1', 'Staff', 'staff', 'Front Desk');
DO $$ DECLARE rid UUID; ar0 NUMERIC; BEGIN
  PERFORM pg_temp.act('00000000-0000-0000-0000-0000000000d1');
  PERFORM pg_temp.check('ordinary staff cannot record a credit sale', pg_temp.fails($q$SELECT public.create_receivable('Kofi Ltd', NULL, 'restaurant', 100, 'Lunch for 10', current_date + 14)$q$));
  PERFORM pg_temp.act('00000000-0000-0000-0000-0000000000c1');
  rid := public.create_receivable('Kofi Ltd', '0244', 'restaurant', 121, 'Lunch for 10', public.app_business_date() + 14);
  PERFORM pg_temp.check('a recorded credit sale waits for approval', (SELECT status FROM public.receivables WHERE id = rid) = 'pending_approval');
  PERFORM pg_temp.check('nothing is posted before approval', NOT EXISTS (SELECT 1 FROM public.gl_journals WHERE source_table = 'receivables' AND source_id = rid::TEXT));
  PERFORM pg_temp.check('the person who recorded it cannot approve it', pg_temp.fails(format('SELECT public.decide_receivable(%L)', rid)));
  PERFORM pg_temp.check('an accountant cannot approve', pg_temp.fails(format('SELECT public.decide_receivable(%L)', rid)));
  PERFORM pg_temp.act('00000000-0000-0000-0000-0000000000b1');
  PERFORM pg_temp.check('a rejection needs a reason', pg_temp.fails(format('SELECT public.decide_receivable(%L, true, %L)', rid, '')));
  PERFORM public.decide_receivable(rid);
  PERFORM pg_temp.check('approval opens it', (SELECT status FROM public.receivables WHERE id = rid) = 'open');
  PERFORM pg_temp.check('approval posts Dr 1100 for the full amount', (SELECT sum(l.debit) FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id WHERE j.source_table = 'receivables' AND j.source_id = rid::TEXT AND a.code = '1100') = 121);
  PERFORM pg_temp.check('the approval journal balances', (SELECT sum(l.debit) - sum(l.credit) FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id WHERE j.source_table = 'receivables' AND j.source_id = rid::TEXT) = 0);
  PERFORM pg_temp.act('00000000-0000-0000-0000-0000000000c1');
  PERFORM pg_temp.check('a payment above the balance is refused', pg_temp.fails(format('SELECT public.record_receivable_payment(%L, 500, %L)', rid, 'cash')));
  PERFORM pg_temp.check('momo needs a reference', pg_temp.fails(format('SELECT public.record_receivable_payment(%L, 20, %L)', rid, 'mobile_money')));
  PERFORM public.record_receivable_payment(rid, 21, 'cash');
  PERFORM pg_temp.check('a part payment leaves it part paid', (SELECT status || amount_paid::TEXT FROM public.receivables WHERE id = rid) = 'part_paid21.00');
  PERFORM pg_temp.check('the payment is in the day payments without posting twice', (SELECT count(*) FROM public.payments WHERE source_table = 'receivable_payments' AND post_ledger = false) = 1);
  PERFORM pg_temp.check('the payment posts Dr cash Cr 1100', (SELECT sum(l.credit) FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id WHERE j.source_table = 'receivable_payments' AND a.code = '1100') = 21);
  PERFORM public.record_receivable_payment(rid, 100, 'mobile_money', 'MM-12345');
  PERFORM pg_temp.check('paying the balance marks it paid', (SELECT status FROM public.receivables WHERE id = rid) = 'paid');
  PERFORM pg_temp.check('the receivables balance on the ledger is back to zero', (SELECT coalesce(sum(l.debit - l.credit), 0) FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE a.code = '1100') = 0);
  PERFORM pg_temp.check('a paid credit sale cannot be paid again', pg_temp.fails(format('SELECT public.record_receivable_payment(%L, 1, %L)', rid, 'cash')));
  -- write-off
  rid := public.create_receivable('Ama Co', NULL, 'bar', 60, 'Drinks on account', public.app_business_date() + 7);
  PERFORM pg_temp.act('00000000-0000-0000-0000-0000000000b1'); PERFORM public.decide_receivable(rid);
  PERFORM pg_temp.check('a manager cannot write off', pg_temp.fails(format('SELECT public.write_off_receivable(%L, %L)', rid, 'customer cannot be found')));
  PERFORM pg_temp.act('00000000-0000-0000-0000-0000000000a1');
  PERFORM pg_temp.check('a write-off needs a reason', pg_temp.fails(format('SELECT public.write_off_receivable(%L, %L)', rid, 'x')));
  PERFORM public.write_off_receivable(rid, 'customer cannot be found');
  PERFORM pg_temp.check('the write-off clears the receivable to bad debts', (SELECT status FROM public.receivables WHERE id = rid) = 'written_off' AND (SELECT coalesce(sum(l.debit - l.credit), 0) FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE a.code = '1100') = 0);
  PERFORM pg_temp.check('bad debts took the loss', (SELECT sum(l.debit) FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE a.code = '6095') = 60);
  PERFORM pg_temp.check('the table cannot be edited directly', pg_temp.fails($q$SET LOCAL ROLE authenticated; UPDATE public.receivables SET amount = 1$q$));
END $$;
