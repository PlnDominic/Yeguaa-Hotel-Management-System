-- Tests for 20261237_discounts_complimentary.sql. Run after all migrations on a mock-auth Postgres.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
CREATE OR REPLACE FUNCTION public.app_is_active_staff() RETURNS boolean LANGUAGE sql AS $$ SELECT true $$;

DO $$
DECLARE o UUID; v UUID;
BEGIN
  -- discount: total is gross minus the discount, reason required
  INSERT INTO restaurant_orders (order_type, status, total_amount, gross_amount, discount_amount, adjustment_reason, payment_status, payment_method)
  VALUES ('dine-in', 'completed', 100, 100, 20, 'Loyal guest', 'unpaid', 'cash') RETURNING id INTO o;
  IF (SELECT total_amount || '|' || gross_amount || '|' || discount_amount FROM restaurant_orders WHERE id = o) <> '80.00|100.00|20.00' THEN RAISE EXCEPTION 'discount not applied'; END IF;
  BEGIN INSERT INTO restaurant_orders (order_type, status, total_amount, gross_amount, discount_amount, payment_status) VALUES ('dine-in', 'completed', 100, 100, 20, 'unpaid'); RAISE EXCEPTION 'discount without reason accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN INSERT INTO restaurant_orders (order_type, status, total_amount, gross_amount, discount_amount, adjustment_reason, payment_status) VALUES ('dine-in', 'completed', 100, 100, 150, 'too much', 'unpaid'); RAISE EXCEPTION 'discount above total accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  -- paying a discounted order posts the discounted amount
  UPDATE restaurant_orders SET payment_status = 'paid' WHERE id = o;
  IF (SELECT amount FROM payments WHERE source_table = 'restaurant_orders' AND source_id = o::TEXT) <> 80 THEN RAISE EXCEPTION 'wrong amount posted'; END IF;

  -- complimentary: total 0, value kept, nothing posted
  INSERT INTO restaurant_orders (order_type, status, total_amount, gross_amount, is_complimentary, adjustment_reason, payment_status, payment_method)
  VALUES ('dine-in', 'completed', 55, 55, true, 'Manager guest', 'unpaid', 'cash') RETURNING id INTO o;
  UPDATE restaurant_orders SET payment_status = 'paid' WHERE id = o;
  IF (SELECT total_amount || '|' || discount_amount || '|' || is_complimentary FROM restaurant_orders WHERE id = o) <> '0.00|55.00|true' THEN RAISE EXCEPTION 'complimentary not applied'; END IF;
  IF EXISTS (SELECT 1 FROM payments WHERE source_id = o::TEXT) THEN RAISE EXCEPTION 'payment posted for a complimentary order'; END IF;
  BEGIN INSERT INTO restaurant_orders (order_type, status, total_amount, gross_amount, is_complimentary, payment_status) VALUES ('dine-in', 'completed', 55, 55, true, 'unpaid'); RAISE EXCEPTION 'complimentary without reason accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- plain order untouched
  INSERT INTO restaurant_orders (order_type, status, total_amount, payment_status) VALUES ('dine-in', 'completed', 40, 'unpaid') RETURNING id INTO o;
  IF (SELECT gross_amount || '|' || discount_amount FROM restaurant_orders WHERE id = o) <> '40.00|0.00' THEN RAISE EXCEPTION 'plain order changed'; END IF;

  -- editing the items of a discounted order keeps the discount
  INSERT INTO restaurant_orders (order_type, status, total_amount, gross_amount, discount_amount, adjustment_reason, payment_status) VALUES ('dine-in', 'completed', 80, 100, 20, 'Loyal guest', 'unpaid') RETURNING id INTO o;
  UPDATE restaurant_orders SET gross_amount = 150, total_amount = 150 WHERE id = o;
  IF (SELECT total_amount FROM restaurant_orders WHERE id = o) <> 130 THEN RAISE EXCEPTION 'discount lost on edit'; END IF;
  INSERT INTO restaurant_orders (order_type, status, total_amount, gross_amount, is_complimentary, adjustment_reason, payment_status) VALUES ('dine-in', 'completed', 0, 55, true, 'Manager guest', 'unpaid') RETURNING id INTO o;
  UPDATE restaurant_orders SET gross_amount = 90, total_amount = 90 WHERE id = o;
  IF (SELECT total_amount || '|' || discount_amount FROM restaurant_orders WHERE id = o) <> '0.00|90.00' THEN RAISE EXCEPTION 'complimentary lost on edit'; END IF;

  -- pool rates
  v := public.record_pool_payment('Ama', 'Pool Entry', 30, 'Cash');
  v := public.record_pool_payment('Kojo', 'Child Rate', 25, 'Cash');
  IF (SELECT amount FROM pool_visits WHERE id = v) <> 25 THEN RAISE EXCEPTION 'child rate'; END IF;
  v := public.record_pool_payment('Efua', 'Female Rate', 25, 'Mobile Money');
  BEGIN PERFORM public.record_pool_payment('Kofi', 'Child Rate', 30, 'Cash'); RAISE EXCEPTION 'child at 30 accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN PERFORM public.record_pool_payment('Kofi', 'Pool Entry', 25, 'Cash'); RAISE EXCEPTION 'standard at 25 accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN PERFORM public.record_pool_payment('Kofi', 'Complimentary', 0, 'Cash'); RAISE EXCEPTION 'complimentary without reason accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  v := public.record_pool_payment('Kofi', 'Complimentary', 0, 'Cash', 'Guest of the manager');
  IF EXISTS (SELECT 1 FROM payments WHERE source_id = v::TEXT) THEN RAISE EXCEPTION 'payment posted for free entry'; END IF;
END $$;
SELECT 'discounts_complimentary OK';
