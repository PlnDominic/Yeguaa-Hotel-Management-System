-- Run after the consolidated setup on a disposable PostgreSQL with the test auth schema.
BEGIN;

INSERT INTO auth.users (id, email) VALUES
  ('99400000-0000-0000-0000-000000000001', 'stock-manager@example.test'),
  ('99400000-0000-0000-0000-000000000002', 'stock-admin@example.test'),
  ('99400000-0000-0000-0000-000000000003', 'stock-staff@example.test');
INSERT INTO public.user_profiles (user_id, full_name, role, department) VALUES
  ('99400000-0000-0000-0000-000000000001', 'Stock manager', 'manager', 'Management'),
  ('99400000-0000-0000-0000-000000000002', 'Stock admin', 'admin', 'Management'),
  ('99400000-0000-0000-0000-000000000003', 'Stock staff', 'staff', 'Store');
INSERT INTO auth.sessions (id, user_id) VALUES
  ('99410000-0000-0000-0000-000000000001', '99400000-0000-0000-0000-000000000001'),
  ('99410000-0000-0000-0000-000000000002', '99400000-0000-0000-0000-000000000002'),
  ('99410000-0000-0000-0000-000000000003', '99400000-0000-0000-0000-000000000003');
INSERT INTO public.inventory_suppliers (id, name)
VALUES ('99420000-0000-0000-0000-000000000001', 'Stock workflow supplier');

CREATE FUNCTION pg_temp.stock_actor(p_number INT) RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
  user_id TEXT := '99400000-0000-0000-0000-00000000000' || p_number;
  session_id TEXT := '99410000-0000-0000-0000-00000000000' || p_number;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', user_id, true);
  PERFORM set_config('request.jwt.claim.role', 'authenticated', true);
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', user_id, 'session_id', session_id, 'role', 'authenticated')::TEXT, true);
END $$;

SELECT pg_temp.stock_actor(1);
SET LOCAL ROLE authenticated;
INSERT INTO public.inventory_items (id, name, unit_of_measure, current_stock, unit_cost)
VALUES ('99430000-0000-0000-0000-000000000001', 'Stock workflow item', 'kg', 4, 10);
SELECT public.create_purchase_order('99420000-0000-0000-0000-000000000001',
  '[{"item_id":"99430000-0000-0000-0000-000000000001","quantity":4,"unit_price":12}]');
RESET ROLE;

SELECT pg_temp.stock_actor(2);
SET LOCAL ROLE authenticated;
SELECT public.approve_purchase_order((SELECT id FROM public.inventory_purchase_orders WHERE supplier_id = '99420000-0000-0000-0000-000000000001'));
RESET ROLE;

SELECT pg_temp.stock_actor(3);
SET LOCAL ROLE authenticated;
SELECT public.receive_goods((SELECT id FROM public.inventory_purchase_orders WHERE supplier_id = '99420000-0000-0000-0000-000000000001'), jsonb_build_array(jsonb_build_object('po_item_id', (SELECT id FROM public.inventory_purchase_order_items WHERE item_id = '99430000-0000-0000-0000-000000000001'), 'quantity', 4)), NULL, 'WB-TEST');
INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, notes)
VALUES ('99430000-0000-0000-0000-000000000001', 'consumption', 1, 'Normal stock usage');
SELECT public.transfer_inventory_stock('99430000-0000-0000-0000-000000000001', 2, 'Main Store', 'Supermarket');
INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, department_name)
VALUES ('99430000-0000-0000-0000-000000000001', 'sale', 1, 'Supermarket');
SELECT public.record_stock_count('99430000-0000-0000-0000-000000000001', 5, 'Stock workflow count');
RESET ROLE;

DO $$
DECLARE item UUID := '99430000-0000-0000-0000-000000000001';
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.inventory_items WHERE id = item AND current_stock = 5 AND unit_cost = 11) THEN
    RAISE EXCEPTION 'Approved receipt and usage did not update stock or cost as expected';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.inventory_transactions t
    JOIN public.goods_receipt_items gr ON gr.id = t.goods_receipt_item_id
    WHERE t.item_id = item AND t.transaction_type = 'purchase' AND t.quantity = gr.quantity AND t.unit_price = 12) THEN
    RAISE EXCEPTION 'The purchase movement is missing receipt provenance';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.inventory_transactions
    WHERE item_id = item AND transaction_type = 'consumption' AND total_price = 11
      AND performed_by = '99400000-0000-0000-0000-000000000003') THEN
    RAISE EXCEPTION 'Consumption did not use the recorded cost and authenticated staff member';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.department_stock WHERE item_id = item AND department_name = 'Supermarket' AND current_stock = 1)
     OR NOT EXISTS (SELECT 1 FROM public.stock_counts WHERE item_id = item AND expected = 5 AND difference = 0) THEN
    RAISE EXCEPTION 'Stock transfer, sale or count did not use the recorded balances';
  END IF;
END $$;

SELECT set_config('request.jwt.claim.sub', '', true);
SELECT set_config('request.jwt.claim.role', 'anon', true);
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
SET LOCAL ROLE anon;
SELECT public.request_pool_checkin('Stock workflow guest');
RESET ROLE;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.pool_visits WHERE guest_name = 'Stock workflow guest')
     OR EXISTS (SELECT 1 FROM public.payments WHERE payer = 'Stock workflow guest') THEN
    RAISE EXCEPTION 'A public check-in must remain outside the pool visit and payment records';
  END IF;
  IF has_function_privilege('anon', 'public.record_pool_payment(text,text,numeric,text,text,uuid)', 'EXECUTE')
     OR has_table_privilege('anon', 'public.pool_visits', 'INSERT')
     OR has_column_privilege('authenticated', 'public.inventory_transactions', 'goods_receipt_item_id', 'INSERT') THEN
    RAISE EXCEPTION 'Stock receipt or pool payment write privileges are too broad';
  END IF;
END $$;

SELECT pg_temp.stock_actor(3);
SET LOCAL ROLE authenticated;
SELECT public.record_pool_payment(NULL, 'Adult Day Pass', 50, 'Mobile Money', NULL, (SELECT id FROM public.pool_checkin_requests WHERE guest_name = 'Stock workflow guest' AND completed_at IS NULL));
RESET ROLE;

DO $$
BEGIN
  IF (SELECT count(*) FROM public.payments p
      JOIN public.pool_visits v ON p.source_table = 'pool_visits' AND p.source_id = v.id::TEXT
      JOIN public.pool_checkin_requests r ON r.id = v.checkin_request_id
      WHERE r.guest_name = 'Stock workflow guest' AND r.completed_at IS NOT NULL
        AND p.amount = 50 AND p.method = 'mobile_money'
        AND p.received_by = '99400000-0000-0000-0000-000000000003') <> 1 THEN
    RAISE EXCEPTION 'A staff-confirmed check-in must complete the request and record exactly one attributed payment';
  END IF;
END $$;

ROLLBACK;
