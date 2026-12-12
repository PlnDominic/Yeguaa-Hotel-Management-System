-- Tests for 20261128_procurement_workflow.sql. Run after all migrations on a mock-auth Postgres (see finance.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000d1', 'm1@x'), ('00000000-0000-0000-0000-0000000000d2', 'm2@x'), ('00000000-0000-0000-0000-0000000000d3', 'acct@x'),
  ('00000000-0000-0000-0000-0000000000d4', 'hkm@x'), ('00000000-0000-0000-0000-0000000000d5', 'maid@x'), ('00000000-0000-0000-0000-0000000000d6', 'waiter@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000d1', 'Manager One', 'manager', 'Management'),
  ('00000000-0000-0000-0000-0000000000d2', 'Manager Two', 'manager', 'Management'),
  ('00000000-0000-0000-0000-0000000000d3', 'The Accountant', 'accountant', 'Finance'),
  ('00000000-0000-0000-0000-0000000000d4', 'HK Manager', 'housekeeping_manager', 'Housekeeping'),
  ('00000000-0000-0000-0000-0000000000d5', 'The Maid', 'staff', 'Housekeeping'),
  ('00000000-0000-0000-0000-0000000000d6', 'The Waiter', 'staff', 'Food & Beverage');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;

INSERT INTO inventory_suppliers (id, name) VALUES ('aaaaaaaa-0000-0000-0000-000000000001', 'Acme Foods');
INSERT INTO inventory_items (id, name, unit_of_measure, current_stock, unit_cost) VALUES
  ('bbbbbbbb-0000-0000-0000-000000000001', 'Soap', 'box', 0, 10), ('bbbbbbbb-0000-0000-0000-000000000002', 'Towels', 'pcs', 0, 20);

DO $$
DECLARE m1 TEXT := '00000000-0000-0000-0000-0000000000d1'; m2 TEXT := '00000000-0000-0000-0000-0000000000d2'; ac TEXT := '00000000-0000-0000-0000-0000000000d3';
  hkm TEXT := '00000000-0000-0000-0000-0000000000d4'; maid TEXT := '00000000-0000-0000-0000-0000000000d5'; wtr TEXT := '00000000-0000-0000-0000-0000000000d6';
  sup UUID := 'aaaaaaaa-0000-0000-0000-000000000001'; soap UUID := 'bbbbbbbb-0000-0000-0000-000000000001';
  po UUID; poi UUID; grn UUID; inv jsonb; invid UUID; rq UUID; l1 UUID; r jsonb;
BEGIN
  -- ===== GRN =====
  PERFORM pg_temp.as_user(m1);
  -- the creation guard only applies to the API roles, so record the order (and its creator) directly
  INSERT INTO inventory_purchase_orders (supplier_id, status, created_by) VALUES (sup, 'pending', m1::uuid) RETURNING id INTO po;
  INSERT INTO inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price, total_price) VALUES (po, soap, 10, 10, 0);
  PERFORM pg_temp.as_user(m2);
  PERFORM public.approve_purchase_order(po);
  SELECT id INTO poi FROM inventory_purchase_order_items WHERE purchase_order_id = po;
  PERFORM pg_temp.as_user(ac);
  BEGIN PERFORM public.receive_goods(po, jsonb_build_array(jsonb_build_object('po_item_id', poi, 'quantity', 6)), 'x'); RAISE EXCEPTION 'received without a waybill';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  grn := public.receive_goods(po, jsonb_build_array(jsonb_build_object('po_item_id', poi, 'quantity', 6)), 'first drop', 'WB-100', NULL, 'Driver Yaw');
  IF (SELECT waybill_no || '|' || delivered_by || '|' || received_by_name FROM goods_receipts WHERE id = grn) <> 'WB-100|Driver Yaw|The Accountant' THEN RAISE EXCEPTION 'GRN details not stored'; END IF;
  IF (SELECT current_stock FROM inventory_items WHERE id = soap) <> 6 THEN RAISE EXCEPTION 'stock not increased by the GRN'; END IF;
  PERFORM public.receive_goods(po, jsonb_build_array(jsonb_build_object('po_item_id', poi, 'quantity', 4)), NULL, NULL, 'DN-7', 'Driver Yaw');
  BEGIN UPDATE goods_receipts SET waybill_no = 'x' WHERE id = grn; RAISE EXCEPTION 'GRN edited'; EXCEPTION WHEN OTHERS THEN IF SQLERRM LIKE 'GRN edited' THEN RAISE; END IF; END;

  -- ===== document checks before payment =====
  inv := public.submit_supplier_invoice(sup, po, 'INV-1', current_date, jsonb_build_array(jsonb_build_object('po_item_id', poi, 'description', 'Soap', 'quantity', 10, 'unit_price', 10)));
  invid := (inv ->> 'id')::uuid;
  IF inv ->> 'status' <> 'matched' THEN RAISE EXCEPTION 'invoice should match: %', inv; END IF;
  PERFORM pg_temp.as_user(m1);
  PERFORM public.approve_supplier_invoice(invid);
  PERFORM pg_temp.as_user(ac);
  BEGIN PERFORM public.pay_supplier_invoice(invid, 'bank', 'REF123'); RAISE EXCEPTION 'paid without documents'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN PERFORM public.set_invoice_documents(invid, true, 'PF-1', true, '', true, 'WB-100'); RAISE EXCEPTION 'ticked without reference'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  r := public.set_invoice_documents(invid, true, 'PF-1', true, 'TAX-9', false, NULL);
  IF (r ->> 'complete')::boolean THEN RAISE EXCEPTION 'complete without waybill'; END IF;
  BEGIN PERFORM public.pay_supplier_invoice(invid, 'bank', 'REF123'); RAISE EXCEPTION 'paid with a missing waybill'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  r := public.set_invoice_documents(invid, true, 'PF-1', true, 'TAX-9', true, 'WB-999');
  IF jsonb_array_length(r -> 'warnings') <> 1 THEN RAISE EXCEPTION 'waybill mismatch not warned'; END IF;
  r := public.set_invoice_documents(invid, true, 'PF-1', true, 'TAX-9', true, 'wb-100');
  IF jsonb_array_length(r -> 'warnings') <> 0 OR NOT (r ->> 'complete')::boolean THEN RAISE EXCEPTION 'matching waybill not accepted: %', r; END IF;
  PERFORM public.pay_supplier_invoice(invid, 'bank', 'REF123');
  IF (SELECT status FROM supplier_invoices WHERE id = invid) <> 'paid' THEN RAISE EXCEPTION 'not paid'; END IF;
  PERFORM pg_temp.as_user(maid);
  BEGIN PERFORM public.set_invoice_documents(invid, true, 'a1', true, 'a2', true, 'a3'); RAISE EXCEPTION 'staff ticked documents'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;

  -- ===== store requisition =====
  PERFORM pg_temp.as_user(maid);
  rq := public.submit_store_requisition(jsonb_build_array(jsonb_build_object('item_id', soap, 'quantity', 4)), 'Housekeeping', 'room supplies');
  SELECT id INTO l1 FROM inventory_request_items WHERE request_id = rq;
  BEGIN PERFORM public.decide_store_requisition(rq); RAISE EXCEPTION 'requester approved own'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN UPDATE inventory_requests SET status = 'approved' WHERE id = rq; RAISE EXCEPTION 'status edited directly'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(wtr);
  BEGIN PERFORM public.decide_store_requisition(rq); RAISE EXCEPTION 'waiter approved'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(hkm);
  BEGIN PERFORM public.issue_store_requisition(rq); RAISE EXCEPTION 'issued before approval'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN PERFORM public.decide_store_requisition(rq, false, NULL, jsonb_build_array(jsonb_build_object('line_id', l1, 'quantity', 9))); RAISE EXCEPTION 'approved more than requested'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  PERFORM public.decide_store_requisition(rq, false, 'ok', jsonb_build_array(jsonb_build_object('line_id', l1, 'quantity', 3)));
  IF (SELECT quantity_approved FROM inventory_request_items WHERE id = l1) <> 3 THEN RAISE EXCEPTION 'approved qty not saved'; END IF;
  PERFORM pg_temp.as_user(maid);
  BEGIN PERFORM public.issue_store_requisition(rq); RAISE EXCEPTION 'requester issued own'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  PERFORM pg_temp.as_user(m1);
  PERFORM public.issue_store_requisition(rq, jsonb_build_array(jsonb_build_object('line_id', l1, 'quantity', 2)));
  IF (SELECT status FROM inventory_requests WHERE id = rq) <> 'approved' THEN RAISE EXCEPTION 'partial issue should stay approved'; END IF;
  PERFORM public.issue_store_requisition(rq);
  IF (SELECT status FROM inventory_requests WHERE id = rq) <> 'fulfilled' THEN RAISE EXCEPTION 'not fulfilled'; END IF;
  IF (SELECT current_stock FROM department_stock WHERE item_id = soap AND department_name = 'Housekeeping') <> 3 THEN RAISE EXCEPTION 'department stock not moved'; END IF;
  IF (SELECT current_stock FROM inventory_items WHERE id = soap) <> 7 THEN RAISE EXCEPTION 'main store not reduced: %', (SELECT current_stock FROM inventory_items WHERE id = soap); END IF;
  BEGIN PERFORM public.issue_store_requisition(rq); RAISE EXCEPTION 'issued twice'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

  -- rejection needs a reason; out-of-stock issue fails
  PERFORM pg_temp.as_user(maid);
  rq := public.submit_store_requisition(jsonb_build_array(jsonb_build_object('item_id', soap, 'quantity', 500)), 'Housekeeping');
  PERFORM pg_temp.as_user(hkm);
  BEGIN PERFORM public.decide_store_requisition(rq, true, ''); RAISE EXCEPTION 'rejected without reason'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  PERFORM public.decide_store_requisition(rq);
  PERFORM pg_temp.as_user(m1);
  BEGIN PERFORM public.issue_store_requisition(rq); RAISE EXCEPTION 'issued more than the store has'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  IF (SELECT status FROM inventory_requests WHERE id = rq) <> 'approved' THEN RAISE EXCEPTION 'failed issue changed the status'; END IF;

  RAISE NOTICE 'procurement_workflow: ok';
END $$;
