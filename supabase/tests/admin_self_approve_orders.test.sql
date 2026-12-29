-- Tests for 20261236_admin_self_approve_orders.sql: an admin may approve (and then receive) their own purchase order;
-- a manager may not. Run after all migrations on a mock-auth Postgres (see procurement_workflow.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000e1', 'adm@x'), ('00000000-0000-0000-0000-0000000000e2', 'mgr@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000e1', 'The Admin', 'admin', 'Management'),
  ('00000000-0000-0000-0000-0000000000e2', 'The Manager', 'manager', 'Management');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
INSERT INTO inventory_suppliers (id, name) VALUES ('aaaaaaaa-0000-0000-0000-0000000000e1', 'Speedway');
INSERT INTO inventory_items (id, name, unit_of_measure, current_stock, unit_cost) VALUES ('bbbbbbbb-0000-0000-0000-0000000000e1', 'Rice', 'bag', 0, 10);

DO $$
DECLARE adm TEXT := '00000000-0000-0000-0000-0000000000e1'; mgr TEXT := '00000000-0000-0000-0000-0000000000e2';
  sup UUID := 'aaaaaaaa-0000-0000-0000-0000000000e1'; rice UUID := 'bbbbbbbb-0000-0000-0000-0000000000e1';
  po UUID; poi UUID;
BEGIN
  -- a manager cannot approve an order they created
  INSERT INTO inventory_purchase_orders (supplier_id, status, created_by) VALUES (sup, 'pending', mgr::uuid) RETURNING id INTO po;
  INSERT INTO inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price, total_price) VALUES (po, rice, 5, 10, 0);
  PERFORM pg_temp.as_user(mgr);
  BEGIN PERFORM public.approve_purchase_order(po); RAISE EXCEPTION 'manager approved own order'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;

  -- an admin can approve their own order, and the goods can then be received
  INSERT INTO inventory_purchase_orders (supplier_id, status, created_by) VALUES (sup, 'pending', adm::uuid) RETURNING id INTO po;
  INSERT INTO inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price, total_price) VALUES (po, rice, 5, 10, 0);
  SELECT id INTO poi FROM inventory_purchase_order_items WHERE purchase_order_id = po;
  PERFORM pg_temp.as_user(adm);
  PERFORM public.approve_purchase_order(po);
  IF (SELECT status FROM inventory_purchase_orders WHERE id = po) <> 'approved' THEN RAISE EXCEPTION 'admin self-approval did not approve'; END IF;
  PERFORM public.receive_goods(po, jsonb_build_array(jsonb_build_object('po_item_id', poi, 'quantity', 5)), 'x', 'WB-1', NULL, 'Driver');
  IF (SELECT current_stock FROM inventory_items WHERE id = rice) <> 5 THEN RAISE EXCEPTION 'goods not received on a self-approved order'; END IF;
  -- editing an unapproved order: new lines in, old lines out; refused once approved
  INSERT INTO inventory_purchase_orders (supplier_id, status, created_by) VALUES (sup, 'pending', adm::uuid) RETURNING id INTO po;
  INSERT INTO inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price, total_price) VALUES (po, rice, 5, 10, 0);
  PERFORM pg_temp.as_user(adm);
  SET LOCAL ROLE authenticated;
  INSERT INTO inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price) VALUES (po, rice, 8, 12);
  DELETE FROM inventory_purchase_order_items WHERE purchase_order_id = po AND quantity = 5;
  IF (SELECT count(*) || '|' || sum(total_price) FROM inventory_purchase_order_items WHERE purchase_order_id = po) <> '1|96.00' THEN RAISE EXCEPTION 'order lines not edited'; END IF;
  PERFORM public.approve_purchase_order(po);
  BEGIN INSERT INTO inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price) VALUES (po, rice, 1, 1); RAISE EXCEPTION 'edited an approved order';
  EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  RESET ROLE;
  -- deleting: allowed while unapproved, refused once approved
  INSERT INTO inventory_purchase_orders (supplier_id, status, created_by) VALUES (sup, 'pending', adm::uuid) RETURNING id INTO po;
  INSERT INTO inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price, total_price) VALUES (po, rice, 2, 3, 6);
  SET LOCAL ROLE authenticated;
  DELETE FROM inventory_purchase_order_items WHERE purchase_order_id = po;
  DELETE FROM inventory_purchase_orders WHERE id = po;
  IF EXISTS (SELECT 1 FROM inventory_purchase_orders WHERE id = po) THEN RAISE EXCEPTION 'pending order not deleted'; END IF;
  RESET ROLE;
  INSERT INTO inventory_purchase_orders (supplier_id, status, created_by) VALUES (sup, 'pending', adm::uuid) RETURNING id INTO po;
  INSERT INTO inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price, total_price) VALUES (po, rice, 2, 3, 6);
  SET LOCAL ROLE authenticated;
  PERFORM public.approve_purchase_order(po);
  BEGIN DELETE FROM inventory_purchase_orders WHERE id = po; RAISE EXCEPTION 'deleted an approved order'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  RESET ROLE;
END $$;
SELECT 'admin_self_approve_orders OK';
