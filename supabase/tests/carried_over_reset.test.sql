\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000e1', 'lin@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES ('00000000-0000-0000-0000-0000000000e1', 'Lin', 'staff', 'Food & Beverage');
DO $$ DECLARE yday date := public.app_business_date() - 1; s uuid := '00000000-0000-0000-0000-0000000000e1'; BEGIN
  ALTER TABLE restaurant_orders DISABLE TRIGGER restaurant_orders_waiter_trg;
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status, payment_method, server_id, server_name, business_date)
    VALUES ('takeaway', 'completed', 80, 'unpaid', 'cash', s, 'Lin', yday);
  ALTER TABLE restaurant_orders ENABLE TRIGGER restaurant_orders_waiter_trg;
  PERFORM public.waiter_close_internal(yday, s, 'auto', NULL, NULL);
  PERFORM pg_temp.check('an unpaid order is tagged carried over at the close', (SELECT carried_over FROM restaurant_orders WHERE total_amount = 80));
  UPDATE restaurant_orders SET payment_status = 'paid' WHERE total_amount = 80;
  DELETE FROM waiter_day_closes WHERE business_date = yday;
  PERFORM public.waiter_close_internal(yday, s, 'auto', NULL, NULL);
  PERFORM pg_temp.check('after it is paid, the next close clears the tag', NOT (SELECT carried_over FROM restaurant_orders WHERE total_amount = 80));
  PERFORM pg_temp.check('the close row now shows nothing carried over', (SELECT open_orders FROM waiter_day_closes WHERE business_date = yday AND server_id = s) = 0);
  PERFORM pg_temp.check('the order itself is unchanged', (SELECT status || payment_status || total_amount::TEXT FROM restaurant_orders WHERE total_amount = 80) = 'completedpaid80.00');
END $$;
DO $$ BEGIN
  BEGIN UPDATE restaurant_orders SET total_amount = 1 WHERE total_amount = 80; PERFORM pg_temp.check('closed-day sale cannot be edited', false);
  EXCEPTION WHEN SQLSTATE '22023' THEN PERFORM pg_temp.check('closed-day sale cannot be edited', true); END;
END $$;
