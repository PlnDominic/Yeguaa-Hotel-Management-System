\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION public.app_is_active_staff() RETURNS BOOLEAN LANGUAGE sql AS $f$ SELECT true $f$;
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;
DO $$
DECLARE uid UUID := gen_random_uuid(); mid UUID := gen_random_uuid(); r JSONB; s JSONB; n INT;
BEGIN
  INSERT INTO auth.users (id) VALUES (uid), (mid);
  INSERT INTO public.user_profiles (user_id, full_name, role) VALUES (uid, 'Ama Desk', 'receptionist'), (mid, 'Kofi Boss', 'manager');
  PERFORM set_config('request.jwt.claim.sub', uid::text, true);
  INSERT INTO public.payments (department, method, amount, received_by, reference) VALUES ('rooms', 'cash', 200, uid, NULL), ('deposit', 'cash', 50, uid, NULL), ('rooms', 'card', 100, uid, 'T1'), ('bar', 'cash', 999, uid, NULL);
  s := public.frontdesk_day_snapshot();
  PERFORM pg_temp.check('snapshot counts only front desk payments', (s->>'payments_count')::INT = 3);
  r := public.frontdesk_end_of_day(240, 0, 100, 'Room 5 key lost');
  PERFORM pg_temp.check('expected cash 250, card 100, short 10', (r->>'expected_cash')::NUMERIC = 250 AND (r->>'cash_variance')::NUMERIC = -10 AND (r->>'variance')::NUMERIC = -10);
  PERFORM pg_temp.check('shortage posted to the ledger', EXISTS (SELECT 1 FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id WHERE j.source_table = 'frontdesk_day_closes' AND a.code = '6090' AND l.debit = 10));
  SELECT count(*) INTO n FROM public.notifications WHERE user_id = mid AND title = 'Front desk end of day' AND body LIKE '%SHORT GHS 10%' AND body LIKE '%Room 5 key lost%';
  PERFORM pg_temp.check('manager notified with variance and handover', n = 1);
  r := public.frontdesk_end_of_day(0, 0, 0, NULL);
  PERFORM pg_temp.check('the next close starts after the previous one', (r->>'expected_cash')::NUMERIC = 0);
END $$;
