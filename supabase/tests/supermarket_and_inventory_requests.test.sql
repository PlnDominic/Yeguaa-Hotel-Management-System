BEGIN;

INSERT INTO auth.users (id, email) VALUES
  ('98001800-0000-0000-0000-000000000001', 'qa-cashier@example.invalid'),
  ('98001800-0000-0000-0000-000000000002', 'qa-housekeeping@example.invalid');
INSERT INTO auth.sessions (id, user_id) VALUES
  ('98001800-0000-0000-0000-000000000003', '98001800-0000-0000-0000-000000000001'),
  ('98001800-0000-0000-0000-000000000004', '98001800-0000-0000-0000-000000000002');
INSERT INTO public.user_profiles (user_id, full_name, department, role) VALUES
  ('98001800-0000-0000-0000-000000000001', 'QA Cashier', 'Supermarket', 'staff'),
  ('98001800-0000-0000-0000-000000000002', 'QA Housekeeping', 'Housekeeping', 'staff');
INSERT INTO public.inventory_items (id, name, sku, unit_of_measure, is_for_sale, selling_price) VALUES
  ('98001800-0000-0000-0000-000000000005', 'QA Supermarket fixture', 'QA-SUPERMARKET-TEST', 'piece', true, 1);
INSERT INTO public.department_stock (item_id, department_name, current_stock) VALUES
  ('98001800-0000-0000-0000-000000000005', 'Supermarket', 2);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"98001800-0000-0000-0000-000000000001","session_id":"98001800-0000-0000-0000-000000000003","role":"authenticated"}', true);

DO $$
DECLARE
  sale_id UUID := '98001800-0000-0000-0000-000000000006';
  item_data JSONB := '[{"item_id":"98001800-0000-0000-0000-000000000005","quantity":1,"unit_price":1}]';
  receipt JSONB;
BEGIN
  receipt := public.checkout_supermarket(sale_id, 'cash', item_data);
  IF receipt->>'total_amount' <> '1.00' OR jsonb_array_length(receipt->'items') <> 1
    OR public.checkout_supermarket(sale_id, 'cash', item_data) <> receipt THEN
    RAISE EXCEPTION 'A retry did not return the original complete receipt';
  END IF;
  BEGIN
    PERFORM public.checkout_supermarket('98001800-0000-0000-0000-000000000007', 'cash',
      jsonb_set(item_data, '{0,quantity}', '2'));
    RAISE EXCEPTION 'Insufficient stock unexpectedly checked out';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  IF (SELECT current_stock FROM public.department_stock WHERE department_name = 'Supermarket'
      AND item_id = '98001800-0000-0000-0000-000000000005') <> 1
    OR EXISTS (SELECT 1 FROM public.supermarket_sales WHERE id = '98001800-0000-0000-0000-000000000007')
    OR (SELECT count(*) FROM public.payments WHERE source_table = 'supermarket_sales' AND source_id = sale_id::TEXT AND amount = 1) <> 1 THEN
    RAISE EXCEPTION 'The sale, stock and payment did not commit atomically';
  END IF;
END $$;

RESET ROLE;
DO $$ BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.payments p JOIN public.gl_journals j ON j.source_table = 'payments' AND j.source_id = p.id::TEXT
    WHERE p.source_table = 'supermarket_sales' AND p.source_id = '98001800-0000-0000-0000-000000000006'
  ) THEN RAISE EXCEPTION 'Missing ledger entry for supermarket receipt'; END IF;
END $$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"98001800-0000-0000-0000-000000000002","session_id":"98001800-0000-0000-0000-000000000004","role":"authenticated"}', true);

DO $$
DECLARE request_uuid UUID;
BEGIN
  request_uuid := public.submit_housekeeping_inventory_request(
    '[{"item_id":"98001800-0000-0000-0000-000000000005","quantity":1}]', 'QA pending staff request');
  IF NOT EXISTS (
    SELECT 1 FROM public.inventory_requests r JOIN public.inventory_request_items i ON i.request_id = r.id
    WHERE r.id = request_uuid AND r.requested_by = auth.uid() AND r.department = 'Housekeeping'
      AND r.status = 'pending' AND i.quantity_requested = 1
  ) THEN RAISE EXCEPTION 'Housekeeping staff cannot read the saved request and its item'; END IF;
END $$;

ROLLBACK;
