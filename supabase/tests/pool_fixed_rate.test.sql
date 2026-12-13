\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;
CREATE OR REPLACE FUNCTION public.app_is_active_staff() RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;
DO $$ DECLARE v UUID; BEGIN
  v := public.record_pool_payment('Ama', 'Pool Entry', 30, 'Cash');
  PERFORM pg_temp.check('30.00 is accepted', (SELECT amount FROM public.pool_visits WHERE id = v) = 30);
END $$;
DO $$ BEGIN PERFORM public.record_pool_payment('Kofi', 'Pool Entry', 50, 'Cash'); RAISE NOTICE 'FAIL : 50 refused'; EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'PASS : any other amount is refused'; END $$;
DO $$ BEGIN PERFORM public.record_pool_payment('Kofi', 'Pool Entry', NULL, 'Cash'); RAISE NOTICE 'FAIL : null refused'; EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'PASS : a missing amount is refused'; END $$;
DO $$ BEGIN PERFORM public.record_pool_payment('Kofi', 'Pool Entry', 30, 'Cheque'); RAISE NOTICE 'FAIL : method'; EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'PASS : bad method refused'; END $$;
