\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION public.app_is_active_staff() RETURNS BOOLEAN LANGUAGE sql AS $f$ SELECT true $f$;
CREATE OR REPLACE FUNCTION public.app_role() RETURNS TEXT LANGUAGE sql AS $f$ SELECT role FROM public.user_profiles WHERE user_id = auth.uid() $f$;
CREATE OR REPLACE FUNCTION public.app_is_manager() RETURNS BOOLEAN LANGUAGE sql AS $f$ SELECT coalesce(public.app_role() IN ('admin','administrator','manager'), false) $f$;
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;
DO $$
DECLARE uid UUID := gen_random_uuid(); uid2 UUID := gen_random_uuid(); mid UUID := gen_random_uuid(); s JSONB; r JSONB; ok BOOLEAN; n INT; y DATE := public.app_business_date() - 1;
BEGIN
  INSERT INTO auth.users (id) VALUES (uid), (uid2), (mid);
  INSERT INTO public.user_profiles (user_id, full_name, role) VALUES (uid, 'Ama Desk', 'receptionist'), (uid2, 'Yaw Night', 'receptionist'), (mid, 'Kofi Boss', 'manager');
  -- yesterday's payment by uid2 (never closed by hand)
  INSERT INTO public.payments (department, method, amount, received_by, business_date, reference) VALUES ('rooms', 'cash', 80, uid2, y, NULL);
  PERFORM set_config('request.jwt.claim.sub', uid::text, true);
  INSERT INTO public.payments (department, method, amount, received_by, reference) VALUES ('rooms', 'cash', 200, uid, NULL), ('deposit', 'cash', 50, uid, NULL), ('rooms', 'card', 100, uid, 'T1'), ('bar', 'cash', 999, uid, NULL);
  s := public.frontdesk_my_day();
  PERFORM pg_temp.check('my day counts only my front desk payments', (s->>'payments_count')::INT = 3 AND (s->>'gross_total')::NUMERIC = 350 AND (s->'by_method'->>'cash')::NUMERIC = 250 AND (s->>'closed')::BOOLEAN = false);
  r := public.close_my_frontdesk_day(240, 'Room 5 key lost');
  PERFORM pg_temp.check('cash short by 10 is recorded', (r->>'over_short')::NUMERIC = -10 AND EXISTS (SELECT 1 FROM public.frontdesk_closes WHERE user_id = uid AND cash_counted = 240 AND over_short = -10));
  PERFORM pg_temp.check('the day shows as closed', (public.frontdesk_my_day()->>'closed')::BOOLEAN);
  ok := false; BEGIN PERFORM public.close_my_frontdesk_day(NULL, NULL); EXCEPTION WHEN OTHERS THEN ok := true; END;
  PERFORM pg_temp.check('closing twice is refused', ok);
  ok := false; BEGIN INSERT INTO public.payments (department, method, amount, received_by) VALUES ('rooms', 'cash', 10, uid); EXCEPTION WHEN OTHERS THEN ok := true; END;
  PERFORM pg_temp.check('no more payments after closing', ok);
  INSERT INTO public.payments (department, method, amount, received_by) VALUES ('bar', 'cash', 5, uid);
  PERFORM pg_temp.check('other departments are not blocked', true);
  SELECT count(*) INTO n FROM public.notifications WHERE user_id = mid AND body LIKE '%SHORT GHS 10%' AND body LIKE '%Room 5 key lost%';
  PERFORM pg_temp.check('manager notified of shortage and handover', n = 1);
  -- midnight sweep closes yesterday for uid2
  PERFORM public.close_overdue_frontdesk_days();
  PERFORM pg_temp.check('midnight closes an earlier day automatically', EXISTS (SELECT 1 FROM public.frontdesk_closes WHERE user_id = uid2 AND business_date = y AND close_type = 'auto' AND gross_total = 80));
  -- reopen
  PERFORM set_config('request.jwt.claim.sub', mid::text, true);
  PERFORM public.reopen_frontdesk_day(public.app_business_date(), uid, 'Missed a payment');
  PERFORM set_config('request.jwt.claim.sub', uid::text, true);
  INSERT INTO public.payments (department, method, amount, received_by) VALUES ('rooms', 'cash', 10, uid);
  PERFORM pg_temp.check('after a manager reopens, payments work again', NOT (public.frontdesk_my_day()->>'closed')::BOOLEAN);
  ok := false; BEGIN PERFORM public.reopen_frontdesk_day(y, uid2, 'x'); EXCEPTION WHEN OTHERS THEN ok := true; END;
  PERFORM pg_temp.check('a receptionist cannot reopen', ok);
END $$;
