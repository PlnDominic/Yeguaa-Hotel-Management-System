-- =====================================================================================
-- Procurement and recipe costing (proposal sections 2, 4.5 and 5)
--   * purchase orders: approved by a second person before goods can be received
--   * goods receipts: quantities received against the order; stock goes up from the receipt
--   * supplier invoices: matched to order and receipt, flagged when higher; approval posts Dr Inventory / Cr Payables
--   * recipes and costing: every menu item's ingredients, cost per portion and food-cost %
--   * automatic ingredient deduction when an order line is entered; consumption posts cost of sales
--   * stock counts with difference reports; adjustments and wastage need an approved request
-- Needs 20261102 and 20261103. Safe to run more than once.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- Purchase orders: second-person approval
-- ---------------------------------------------------------------------------
ALTER TABLE public.inventory_purchase_orders ADD COLUMN IF NOT EXISTS approved_by UUID;
ALTER TABLE public.inventory_purchase_orders ADD COLUMN IF NOT EXISTS approved_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.approve_purchase_order(p_po UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE po RECORD; total NUMERIC;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve purchases' USING ERRCODE = '42501'; END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('draft', 'pending') THEN RAISE EXCEPTION 'This order is already %', po.status USING ERRCODE = '22023'; END IF;
  IF po.created_by IS NOT NULL AND po.created_by = auth.uid() THEN
    RAISE EXCEPTION 'You cannot approve a purchase order you created' USING ERRCODE = '42501';
  END IF;
  SELECT COALESCE(sum(quantity * unit_price), 0) INTO total FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po;
  IF total <= 0 THEN RAISE EXCEPTION 'The order has no priced lines' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.po_fn', 'on', true);
  UPDATE public.inventory_purchase_orders
     SET status = 'approved', approved_by = auth.uid(), approved_at = now(), total_amount = total, updated_at = now()
   WHERE id = p_po;
  PERFORM set_config('app.po_fn', 'off', true);
END $$;
GRANT EXECUTE ON FUNCTION public.approve_purchase_order(UUID) TO authenticated;


-- Orders move through approval and receipt only via approve_purchase_order() and receive_goods().
-- (Managers can still create and edit draft orders; after approval the order is frozen.)
CREATE OR REPLACE FUNCTION public.po_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL OR current_setting('app.po_fn', true) = 'on' THEN RETURN COALESCE(NEW, OLD); END IF;
  IF TG_OP = 'DELETE' THEN
    IF OLD.status NOT IN ('draft', 'pending', 'cancelled') THEN RAISE EXCEPTION 'An approved purchase order cannot be deleted' USING ERRCODE = '42501'; END IF;
    RETURN OLD;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('approved', 'ordered', 'received') THEN
    RAISE EXCEPTION 'Purchase orders are approved with the Approve button and marked received by receiving goods' USING ERRCODE = '42501';
  END IF;
  IF NEW.approved_by IS DISTINCT FROM OLD.approved_by OR NEW.approved_at IS DISTINCT FROM OLD.approved_at THEN
    RAISE EXCEPTION 'Approval details cannot be edited' USING ERRCODE = '42501';
  END IF;
  IF OLD.status IN ('approved', 'ordered', 'received') AND (NEW.supplier_id IS DISTINCT FROM OLD.supplier_id OR NEW.total_amount IS DISTINCT FROM OLD.total_amount) THEN
    RAISE EXCEPTION 'An approved purchase order cannot be changed' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS po_guard_trg ON public.inventory_purchase_orders;
CREATE TRIGGER po_guard_trg BEFORE UPDATE OR DELETE ON public.inventory_purchase_orders FOR EACH ROW EXECUTE FUNCTION public.po_guard();

CREATE OR REPLACE FUNCTION public.po_item_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE st TEXT; pid UUID;
BEGIN
  IF auth.uid() IS NULL OR current_setting('app.po_fn', true) = 'on' THEN RETURN COALESCE(NEW, OLD); END IF;
  pid := COALESCE(NEW.purchase_order_id, OLD.purchase_order_id);
  SELECT status INTO st FROM public.inventory_purchase_orders WHERE id = pid;
  IF st IN ('approved', 'ordered', 'received') THEN
    RAISE EXCEPTION 'The lines of an approved purchase order cannot be changed' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'INSERT' AND COALESCE(NEW.received_quantity, 0) <> 0 THEN
    RAISE EXCEPTION 'Received quantities are set by receiving goods' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.received_quantity IS DISTINCT FROM OLD.received_quantity THEN
    RAISE EXCEPTION 'Received quantities are set by receiving goods' USING ERRCODE = '42501';
  END IF;
  RETURN COALESCE(NEW, OLD);
END $$;
DROP TRIGGER IF EXISTS po_item_guard_trg ON public.inventory_purchase_order_items;
CREATE TRIGGER po_item_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_purchase_order_items FOR EACH ROW EXECUTE FUNCTION public.po_item_guard();

-- ---------------------------------------------------------------------------
-- Goods receipts
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.goods_receipts (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  grn_no      BIGSERIAL UNIQUE,
  purchase_order_id UUID NOT NULL REFERENCES public.inventory_purchase_orders(id),
  received_by UUID NOT NULL DEFAULT auth.uid(),
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  note        TEXT
);
CREATE TABLE IF NOT EXISTS public.goods_receipt_items (
  id         BIGSERIAL PRIMARY KEY,
  receipt_id UUID NOT NULL REFERENCES public.goods_receipts(id),
  po_item_id UUID NOT NULL REFERENCES public.inventory_purchase_order_items(id),
  quantity   NUMERIC(12, 2) NOT NULL CHECK (quantity > 0)
);
CREATE INDEX IF NOT EXISTS goods_receipt_items_po_item ON public.goods_receipt_items (po_item_id);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['goods_receipts', 'goods_receipt_items'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (true)', t, t);
    EXECUTE format('DROP TRIGGER IF EXISTS %I_immutable ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER %I_immutable BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.gl_immutable()', t, t);
  END LOOP;
END $$;

-- Stock transaction columns used by the controls below
ALTER TABLE public.inventory_transactions ADD COLUMN IF NOT EXISTS approval_id UUID UNIQUE REFERENCES public.approval_requests(id);

CREATE OR REPLACE FUNCTION public.receive_goods(p_po UUID, p_items JSONB, p_note TEXT DEFAULT NULL) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  po RECORD; rid UUID; it JSONB; pi RECORD; qty NUMERIC; already NUMERIC; open_lines INT; grn BIGINT;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('approved', 'ordered') THEN
    RAISE EXCEPTION 'Goods can only be received against an approved purchase order (this one is %)', po.status USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023'; END IF;

  PERFORM set_config('app.po_fn', 'on', true);
  INSERT INTO public.goods_receipts (purchase_order_id, received_by, note) VALUES (p_po, auth.uid(), p_note) RETURNING id, grn_no INTO rid, grn;
  FOR it IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    qty := (it ->> 'quantity')::NUMERIC;
    IF qty IS NULL OR qty <= 0 THEN RAISE EXCEPTION 'Quantities must be positive' USING ERRCODE = '22023'; END IF;
    SELECT * INTO pi FROM public.inventory_purchase_order_items WHERE id = (it ->> 'po_item_id')::UUID AND purchase_order_id = p_po FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'A line does not belong to this order' USING ERRCODE = '22023'; END IF;
    already := COALESCE(pi.received_quantity, 0);
    IF already + qty > pi.quantity THEN
      RAISE EXCEPTION 'Only % more can be received on this line (ordered %, already received %)', pi.quantity - already, pi.quantity, already USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.goods_receipt_items (receipt_id, po_item_id, quantity) VALUES (rid, pi.id, qty);
    UPDATE public.inventory_purchase_order_items SET received_quantity = already + qty, updated_at = now() WHERE id = pi.id;
    -- Stock goes up here (the existing stock trigger adds it).
    INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, unit_price, total_price, reference_number, notes, department, performed_by)
    VALUES (pi.item_id, 'purchase', qty, pi.unit_price, ROUND(qty * pi.unit_price, 2), 'GRN-' || grn, COALESCE(p_note, 'Goods received'), 'Store', auth.uid());
  END LOOP;

  SELECT count(*) INTO open_lines FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po AND COALESCE(received_quantity, 0) < quantity;
  UPDATE public.inventory_purchase_orders
     SET status = CASE WHEN open_lines = 0 THEN 'received' ELSE 'ordered' END,
         actual_delivery_date = CASE WHEN open_lines = 0 THEN now() ELSE actual_delivery_date END, updated_at = now()
   WHERE id = p_po;
  PERFORM set_config('app.po_fn', 'off', true);
  RETURN rid;
END $$;
GRANT EXECUTE ON FUNCTION public.receive_goods(UUID, JSONB, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Supplier invoices: matched to the order and the goods actually received
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.supplier_invoices (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id  UUID NOT NULL REFERENCES public.inventory_suppliers(id),
  purchase_order_id UUID REFERENCES public.inventory_purchase_orders(id),
  invoice_no   TEXT NOT NULL CHECK (char_length(btrim(invoice_no)) >= 1),
  invoice_date DATE NOT NULL DEFAULT current_date,
  total        NUMERIC(14, 2) NOT NULL CHECK (total > 0),
  status       TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'matched', 'flagged', 'approved', 'rejected', 'paid')),
  issues       JSONB NOT NULL DEFAULT '[]'::jsonb,
  entered_by   UUID NOT NULL DEFAULT auth.uid(),
  approved_by  UUID, approved_at TIMESTAMPTZ, approval_note TEXT,
  paid_by      UUID, paid_at TIMESTAMPTZ, paid_method TEXT, paid_reference TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS supplier_invoice_once ON public.supplier_invoices (supplier_id, lower(btrim(invoice_no)));
CREATE TABLE IF NOT EXISTS public.supplier_invoice_items (
  id          BIGSERIAL PRIMARY KEY,
  invoice_id  UUID NOT NULL REFERENCES public.supplier_invoices(id),
  po_item_id  UUID REFERENCES public.inventory_purchase_order_items(id),
  description TEXT NOT NULL,
  quantity    NUMERIC(12, 2) NOT NULL CHECK (quantity > 0),
  unit_price  NUMERIC(12, 2) NOT NULL CHECK (unit_price >= 0)
);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['supplier_invoices', 'supplier_invoice_items'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (public.app_is_finance())', t, t);
  END LOOP;
END $$;
DROP TRIGGER IF EXISTS supplier_invoice_items_immutable ON public.supplier_invoice_items;
CREATE TRIGGER supplier_invoice_items_immutable BEFORE UPDATE OR DELETE ON public.supplier_invoice_items FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS supplier_invoices_no_delete ON public.supplier_invoices;
CREATE TRIGGER supplier_invoices_no_delete BEFORE DELETE ON public.supplier_invoices FOR EACH ROW EXECUTE FUNCTION public.no_delete();

-- Status moves only through the functions below.
CREATE OR REPLACE FUNCTION public.supplier_invoice_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_setting('app.supplier_invoice_fn', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Supplier invoices are changed through the matching, approval and payment steps only' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS supplier_invoices_guard ON public.supplier_invoices;
CREATE TRIGGER supplier_invoices_guard BEFORE UPDATE ON public.supplier_invoices FOR EACH ROW EXECUTE FUNCTION public.supplier_invoice_guard();

-- Enter an invoice with its lines; it is matched on the way in.
CREATE OR REPLACE FUNCTION public.submit_supplier_invoice(
  p_supplier UUID, p_po UUID, p_invoice_no TEXT, p_invoice_date DATE, p_items JSONB
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv UUID; it JSONB; pi RECORD; po RECORD; total NUMERIC := 0; iss JSONB := '[]'::jsonb; received NUMERIC; st TEXT;
  tol NUMERIC := public.setting_num('invoice_price_tolerance_pct', 0); line_total NUMERIC; ordered_total NUMERIC;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can enter supplier invoices' USING ERRCODE = '42501'; END IF;
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Add at least one invoice line' USING ERRCODE = '22023'; END IF;
  IF p_po IS NOT NULL THEN
    SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po;
    IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
    IF po.supplier_id IS DISTINCT FROM p_supplier THEN
      iss := iss || jsonb_build_array('The order belongs to a different supplier');
    END IF;
  ELSE
    iss := iss || jsonb_build_array('No purchase order: this purchase was not approved in advance');
  END IF;

  SELECT COALESCE(sum((x ->> 'quantity')::NUMERIC * (x ->> 'unit_price')::NUMERIC), 0) INTO total FROM jsonb_array_elements(p_items) x;
  INSERT INTO public.supplier_invoices (supplier_id, purchase_order_id, invoice_no, invoice_date, total, entered_by)
  VALUES (p_supplier, p_po, btrim(p_invoice_no), COALESCE(p_invoice_date, current_date), ROUND(total, 2), auth.uid()) RETURNING id INTO inv;

  FOR it IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO public.supplier_invoice_items (invoice_id, po_item_id, description, quantity, unit_price)
    VALUES (inv, NULLIF(it ->> 'po_item_id', '')::UUID, COALESCE(NULLIF(it ->> 'description', ''), 'Item'), (it ->> 'quantity')::NUMERIC, (it ->> 'unit_price')::NUMERIC);
    IF NULLIF(it ->> 'po_item_id', '') IS NULL THEN
      iss := iss || jsonb_build_array(format('"%s" is not on the purchase order', COALESCE(it ->> 'description', 'Item')));
      CONTINUE;
    END IF;
    SELECT * INTO pi FROM public.inventory_purchase_order_items WHERE id = (it ->> 'po_item_id')::UUID;
    IF NOT FOUND OR (p_po IS NOT NULL AND pi.purchase_order_id <> p_po) THEN
      iss := iss || jsonb_build_array(format('"%s" is not a line of this order', COALESCE(it ->> 'description', 'Item')));
      CONTINUE;
    END IF;
    IF (it ->> 'unit_price')::NUMERIC > pi.unit_price * (1 + tol / 100) THEN
      iss := iss || jsonb_build_array(format('Price %s is above the ordered price %s for "%s"', it ->> 'unit_price', pi.unit_price, COALESCE(it ->> 'description', 'Item')));
    END IF;
    SELECT COALESCE(sum(quantity), 0) INTO received FROM public.goods_receipt_items WHERE po_item_id = pi.id;
    IF (it ->> 'quantity')::NUMERIC > received THEN
      iss := iss || jsonb_build_array(format('Invoiced %s of "%s" but only %s were received', it ->> 'quantity', COALESCE(it ->> 'description', 'Item'), received));
    END IF;
  END LOOP;

  IF p_po IS NOT NULL THEN
    SELECT COALESCE(sum(quantity * unit_price), 0) INTO ordered_total FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po;
    IF total > ordered_total * (1 + tol / 100) THEN
      iss := iss || jsonb_build_array(format('Invoice total %s is above the order total %s', ROUND(total, 2), ordered_total));
    END IF;
  END IF;

  st := CASE WHEN jsonb_array_length(iss) = 0 THEN 'matched' ELSE 'flagged' END;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices SET status = st, issues = iss WHERE id = inv;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  IF st = 'flagged' THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    VALUES ('supplier_invoice:' || inv, 'supplier_invoice_flagged', 'high', 'supplier_invoices', inv::TEXT, auth.uid(), ROUND(total, 2),
            format('Supplier invoice %s does not match the order: %s', btrim(p_invoice_no), iss ->> 0))
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('id', inv, 'status', st, 'issues', iss, 'total', ROUND(total, 2));
END $$;
GRANT EXECUTE ON FUNCTION public.submit_supplier_invoice(UUID, UUID, TEXT, DATE, JSONB) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_supplier_invoice(p_invoice UUID, p_note TEXT DEFAULT NULL, p_reject BOOLEAN DEFAULT false) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE inv RECORD;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve supplier invoices' USING ERRCODE = '42501'; END IF;
  SELECT * INTO inv FROM public.supplier_invoices WHERE id = p_invoice FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status NOT IN ('matched', 'flagged') THEN RAISE EXCEPTION 'This invoice is already %', inv.status USING ERRCODE = '22023'; END IF;
  IF inv.entered_by = auth.uid() THEN RAISE EXCEPTION 'You cannot approve an invoice you entered' USING ERRCODE = '42501'; END IF;
  IF inv.status = 'flagged' AND NOT p_reject THEN
    IF NOT public.app_is_admin() THEN RAISE EXCEPTION 'Only the owner can approve an invoice that does not match its order' USING ERRCODE = '42501'; END IF;
    IF char_length(btrim(COALESCE(p_note, ''))) < 5 THEN RAISE EXCEPTION 'Explain why this mismatched invoice is accepted' USING ERRCODE = '22023'; END IF;
  END IF;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices
     SET status = CASE WHEN p_reject THEN 'rejected' ELSE 'approved' END, approved_by = auth.uid(), approved_at = now(), approval_note = p_note
   WHERE id = p_invoice;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  IF NOT p_reject THEN
    PERFORM public.gl_post(inv.invoice_date, 'Supplier invoice ' || inv.invoice_no, 'supplier_invoices', inv.id::TEXT,
      jsonb_build_array(jsonb_build_object('code', '1200', 'debit', inv.total), jsonb_build_object('code', '2000', 'credit', inv.total)), 'approve');
  END IF;
END $$;
GRANT EXECUTE ON FUNCTION public.approve_supplier_invoice(UUID, TEXT, BOOLEAN) TO authenticated;

CREATE OR REPLACE FUNCTION public.pay_supplier_invoice(p_invoice UUID, p_method TEXT, p_reference TEXT DEFAULT NULL) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE inv RECORD;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can record supplier payments' USING ERRCODE = '42501'; END IF;
  IF p_method NOT IN ('cash', 'mobile_money', 'bank') THEN RAISE EXCEPTION 'Pay by cash, mobile money or bank' USING ERRCODE = '22023'; END IF;
  IF p_method <> 'cash' AND char_length(btrim(COALESCE(p_reference, ''))) < 3 THEN RAISE EXCEPTION 'A payment reference is required' USING ERRCODE = '22023'; END IF;
  SELECT * INTO inv FROM public.supplier_invoices WHERE id = p_invoice FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status <> 'approved' THEN RAISE EXCEPTION 'Only approved invoices can be paid (this one is %)', inv.status USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices SET status = 'paid', paid_by = auth.uid(), paid_at = now(), paid_method = p_method, paid_reference = p_reference WHERE id = p_invoice;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  PERFORM public.gl_post(current_date, 'Payment of supplier invoice ' || inv.invoice_no, 'supplier_invoices', inv.id::TEXT,
    jsonb_build_array(jsonb_build_object('code', '2000', 'debit', inv.total), jsonb_build_object('code', public.method_account(p_method), 'credit', inv.total)), 'pay');
END $$;
GRANT EXECUTE ON FUNCTION public.pay_supplier_invoice(UUID, TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Recipes and costing
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.recipes (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  menu_item_id   UUID NOT NULL UNIQUE REFERENCES public.restaurant_menu_items(id),
  yield_portions NUMERIC(10, 2) NOT NULL DEFAULT 1 CHECK (yield_portions > 0),
  notes          TEXT,
  updated_by     UUID,
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.recipe_ingredients (
  id        BIGSERIAL PRIMARY KEY,
  recipe_id UUID NOT NULL REFERENCES public.recipes(id) ON DELETE CASCADE,
  item_id   UUID NOT NULL REFERENCES public.inventory_items(id),
  quantity  NUMERIC(12, 4) NOT NULL CHECK (quantity > 0),   -- for the whole recipe (yield_portions portions)
  UNIQUE (recipe_id, item_id)
);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['recipes', 'recipe_ingredients'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (true)', t, t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_manage" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_manage" ON public.%I FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager())', t, t);
  END LOOP;
END $$;
CREATE OR REPLACE FUNCTION public.recipes_touch() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  NEW.updated_at := now(); IF auth.uid() IS NOT NULL THEN NEW.updated_by := auth.uid(); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS recipes_touch_trg ON public.recipes;
CREATE TRIGGER recipes_touch_trg BEFORE INSERT OR UPDATE ON public.recipes FOR EACH ROW EXECUTE FUNCTION public.recipes_touch();

-- Cost per portion and food-cost % for every costed menu item.
CREATE OR REPLACE FUNCTION public.recipe_costing()
RETURNS TABLE (menu_item_id UUID, name TEXT, price NUMERIC, cost_per_portion NUMERIC, food_cost_pct NUMERIC, margin NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT m.id, m.name, m.price,
         ROUND(COALESCE(sum(ri.quantity * i.unit_cost), 0) / r.yield_portions, 2),
         CASE WHEN m.price > 0 THEN ROUND(100 * COALESCE(sum(ri.quantity * i.unit_cost), 0) / r.yield_portions / m.price, 1) END,
         ROUND(m.price - COALESCE(sum(ri.quantity * i.unit_cost), 0) / r.yield_portions, 2)
  FROM public.recipes r
  JOIN public.restaurant_menu_items m ON m.id = r.menu_item_id
  LEFT JOIN public.recipe_ingredients ri ON ri.recipe_id = r.id
  LEFT JOIN public.inventory_items i ON i.id = ri.item_id
  WHERE public.app_is_finance()
  GROUP BY m.id, m.name, m.price, r.yield_portions
  ORDER BY 5 DESC NULLS LAST;
$$;
GRANT EXECUTE ON FUNCTION public.recipe_costing() TO authenticated;

-- ---------------------------------------------------------------------------
-- Stock controls: adjustments need an approved request; consumption posts cost of sales
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_txn_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a RECORD; it RECORD; stock NUMERIC;
BEGIN
  SELECT * INTO it FROM public.inventory_items WHERE id = NEW.item_id;
  IF NEW.unit_price IS NULL THEN NEW.unit_price := it.unit_cost; END IF;
  IF NEW.total_price IS NULL AND NEW.unit_price IS NOT NULL THEN NEW.total_price := ROUND(abs(NEW.quantity) * NEW.unit_price, 2); END IF;

  IF auth.uid() IS NOT NULL AND NEW.transaction_type = 'adjustment' THEN
    IF char_length(btrim(COALESCE(NEW.notes, ''))) < 5 THEN
      RAISE EXCEPTION 'A reason is required for a stock adjustment' USING ERRCODE = '22023';
    END IF;
    -- find an approved, unused request raised by this person for this item
    SELECT * INTO a FROM public.approval_requests q
     WHERE q.kind IN ('stock_adjustment', 'wastage') AND q.status = 'approved' AND q.requested_by = auth.uid()
       AND q.subject_id = NEW.item_id::TEXT AND q.decided_by IS NOT NULL AND q.decided_by <> q.requested_by
       AND NOT EXISTS (SELECT 1 FROM public.inventory_transactions t WHERE t.approval_id = q.id)
     ORDER BY q.decided_at LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stock adjustments and wastage need an approved request for this item (Control Centre > Approvals, kind "Stock adjustment" or "Wastage", item id %)', NEW.item_id USING ERRCODE = '42501';
    END IF;
    NEW.approval_id := a.id;
  END IF;

  -- No negative stock without approval (recipe deductions are allowed through and flagged instead).
  IF auth.uid() IS NOT NULL AND current_setting('app.recipe_deduction', true) IS DISTINCT FROM 'on'
     AND NEW.transaction_type IN ('consumption', 'adjustment', 'transfer') THEN
    stock := COALESCE(it.current_stock, 0) + CASE WHEN NEW.transaction_type = 'consumption' THEN -NEW.quantity ELSE NEW.quantity END;
    IF stock < 0 AND NEW.approval_id IS NULL THEN
      RAISE EXCEPTION 'This would take % below zero (in stock: %). Raise an approved stock adjustment first.', it.name, it.current_stock USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stock_txn_before ON public.inventory_transactions;
CREATE TRIGGER stock_txn_before BEFORE INSERT ON public.inventory_transactions FOR EACH ROW EXECUTE FUNCTION public.stock_txn_guard();

CREATE OR REPLACE FUNCTION public.stock_txn_ledger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v NUMERIC := ROUND(abs(COALESCE(NEW.total_price, 0)), 2); cogs TEXT;
BEGIN
  IF v <= 0 THEN RETURN NEW; END IF;
  IF NEW.transaction_type = 'consumption' THEN
    cogs := CASE WHEN lower(COALESCE(NEW.department, '')) LIKE '%bar%' THEN '5100' ELSE '5000' END;
    PERFORM public.gl_post(current_date, 'Stock used: ' || COALESCE(NEW.notes, NEW.reference_number, 'consumption'), 'inventory_transactions', NEW.id::TEXT,
      jsonb_build_array(jsonb_build_object('code', cogs, 'debit', v), jsonb_build_object('code', '1200', 'credit', v)));
  ELSIF NEW.transaction_type = 'adjustment' THEN
    PERFORM public.gl_post(current_date, 'Stock adjustment: ' || COALESCE(NEW.notes, ''), 'inventory_transactions', NEW.id::TEXT,
      CASE WHEN NEW.quantity < 0
        THEN jsonb_build_array(jsonb_build_object('code', '5200', 'debit', v), jsonb_build_object('code', '1200', 'credit', v))
        ELSE jsonb_build_array(jsonb_build_object('code', '1200', 'debit', v), jsonb_build_object('code', '5200', 'credit', v)) END);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stock_txn_after ON public.inventory_transactions;
CREATE TRIGGER stock_txn_after AFTER INSERT ON public.inventory_transactions FOR EACH ROW EXECUTE FUNCTION public.stock_txn_ledger();

-- Automatic ingredient deduction when an order line is entered (or its quantity raised).
CREATE OR REPLACE FUNCTION public.deduct_recipe_stock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r RECORD; ing RECORD; qty NUMERIC; dept TEXT; cat TEXT; delta NUMERIC;
BEGIN
  IF TG_OP = 'UPDATE' THEN delta := NEW.quantity - OLD.quantity; ELSE delta := NEW.quantity; END IF;
  IF delta IS NULL OR delta <= 0 THEN RETURN NEW; END IF;
  SELECT * INTO r FROM public.recipes WHERE menu_item_id = NEW.menu_item_id;
  IF NOT FOUND THEN RETURN NEW; END IF;
  -- items linked straight to one stock item are already deducted by the bar order screen
  IF EXISTS (SELECT 1 FROM public.restaurant_menu_items WHERE id = NEW.menu_item_id AND inventory_item_id IS NOT NULL) THEN RETURN NEW; END IF;
  SELECT c.name INTO cat FROM public.restaurant_menu_items m LEFT JOIN public.restaurant_categories c ON c.id = m.category_id WHERE m.id = NEW.menu_item_id;
  dept := CASE WHEN lower(COALESCE(cat, '')) ~ '(bar|drink|beverage|beer|wine|spirit|cocktail)' THEN 'Bar' ELSE 'Kitchen' END;
  PERFORM set_config('app.recipe_deduction', 'on', true);
  FOR ing IN SELECT ri.item_id, ri.quantity, i.unit_cost, i.name FROM public.recipe_ingredients ri JOIN public.inventory_items i ON i.id = ri.item_id WHERE ri.recipe_id = r.id LOOP
    qty := ROUND(ing.quantity * delta / r.yield_portions, 2);
    IF qty > 0 THEN
      INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, unit_price, total_price, reference_number, notes, department, performed_by)
      VALUES (ing.item_id, 'consumption', qty, ing.unit_cost, ROUND(qty * COALESCE(ing.unit_cost, 0), 2), 'ORD-' || NEW.order_id, 'Recipe deduction', dept, auth.uid());
    END IF;
  END LOOP;
  PERFORM set_config('app.recipe_deduction', 'off', true);
  RETURN NEW;
END $$;
DO $$
BEGIN
  IF to_regclass('public.restaurant_order_items') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS order_item_recipe_deduction ON public.restaurant_order_items;
    CREATE TRIGGER order_item_recipe_deduction AFTER INSERT OR UPDATE OF quantity ON public.restaurant_order_items
      FOR EACH ROW EXECUTE FUNCTION public.deduct_recipe_stock();
  END IF;
END $$;

-- Stock counts: what was counted against what the books expect. Differences go to the owner.
CREATE TABLE IF NOT EXISTS public.stock_counts (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id    UUID NOT NULL REFERENCES public.inventory_items(id),
  counted    NUMERIC(12, 2) NOT NULL CHECK (counted >= 0),
  expected   NUMERIC(12, 2) NOT NULL,
  difference NUMERIC(12, 2) NOT NULL,
  note       TEXT,
  counted_by UUID NOT NULL DEFAULT auth.uid(),
  counted_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.stock_counts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.stock_counts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.stock_counts TO authenticated;
DROP POLICY IF EXISTS "stock_counts_select" ON public.stock_counts;
CREATE POLICY "stock_counts_select" ON public.stock_counts FOR SELECT TO authenticated USING (public.app_is_finance() OR counted_by = auth.uid());
DROP TRIGGER IF EXISTS stock_counts_immutable ON public.stock_counts;
CREATE TRIGGER stock_counts_immutable BEFORE UPDATE OR DELETE ON public.stock_counts FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.record_stock_count(p_item UUID, p_counted NUMERIC, p_note TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE it RECORD; diff NUMERIC; cid UUID;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  SELECT * INTO it FROM public.inventory_items WHERE id = p_item;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  diff := ROUND(p_counted - COALESCE(it.current_stock, 0), 2);
  INSERT INTO public.stock_counts (item_id, counted, expected, difference, note, counted_by)
  VALUES (p_item, p_counted, COALESCE(it.current_stock, 0), diff, p_note, auth.uid()) RETURNING id INTO cid;
  IF diff <> 0 THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    VALUES ('stock_count:' || cid, CASE WHEN diff < 0 THEN 'stock_shortage' ELSE 'stock_surplus' END, CASE WHEN diff < 0 THEN 'high' ELSE 'medium' END,
            'stock_counts', cid::TEXT, auth.uid(), diff,
            format('%s counted %s but the books expect %s (difference %s)', it.name, p_counted, COALESCE(it.current_stock, 0), diff))
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('id', cid, 'expected', COALESCE(it.current_stock, 0), 'difference', diff);
END $$;
GRANT EXECUTE ON FUNCTION public.record_stock_count(UUID, NUMERIC, TEXT) TO authenticated;

-- Audit the new tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['goods_receipts', 'goods_receipt_items', 'supplier_invoices', 'supplier_invoice_items',
                           'recipes', 'recipe_ingredients', 'stock_counts', 'inventory_purchase_orders', 'inventory_purchase_order_items'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
  END LOOP;
END $$;
