\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;
DO $$ BEGIN
  PERFORM pg_temp.check('a fresh email is not locked', public.login_lock_remaining('a@x.com') = 0);
  FOR i IN 1..4 LOOP PERFORM public.login_record('A@x.com', '1.1.1.1', false); END LOOP;
  PERFORM pg_temp.check('4 failures: still open', public.login_lock_remaining('a@x.com') = 0);
  PERFORM public.login_record('a@x.com', '1.1.1.1', false);
  PERFORM pg_temp.check('5th failure locks for about 5 minutes (case-insensitive)', public.login_lock_remaining('A@X.com') BETWEEN 290 AND 300);
  PERFORM pg_temp.check('another email is unaffected', public.login_lock_remaining('b@x.com') = 0);
  FOR i IN 1..3 LOOP PERFORM public.login_record('a@x.com', NULL, false); END LOOP;
  PERFORM pg_temp.check('8 failures lock for 30 minutes', public.login_lock_remaining('a@x.com') BETWEEN 1790 AND 1800);
  FOR i IN 1..4 LOOP PERFORM public.login_record('a@x.com', NULL, false); END LOOP;
  PERFORM pg_temp.check('12 failures lock for 24 hours', public.login_lock_remaining('a@x.com') > 86000);
  PERFORM public.login_record('a@x.com', NULL, true);
  PERFORM pg_temp.check('a successful sign-in clears the count', public.login_lock_remaining('a@x.com') = 0);
END $$;
DO $$ DECLARE uid UUID; r JSONB; BEGIN
  INSERT INTO auth.users (email) VALUES ('hook@x.com') RETURNING id INTO uid;
  IF uid IS NULL THEN RAISE NOTICE 'SKIP : no auth.users row in scratch DB'; RETURN; END IF;
  FOR i IN 1..5 LOOP r := public.hook_password_verification_attempt(jsonb_build_object('user_id', uid, 'valid', false)); END LOOP;
  r := public.hook_password_verification_attempt(jsonb_build_object('user_id', uid, 'valid', true));
  PERFORM pg_temp.check('hook rejects even the right password while locked', r->>'decision' = 'reject');
END $$;
