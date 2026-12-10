BEGIN;

-- Only approval and goods receipt functions can move an order into an approved state.
CREATE OR REPLACE FUNCTION public.po_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN
    RETURN COALESCE(NEW, OLD);
  END IF;

  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can write purchase orders' USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.status NOT IN ('draft', 'pending') OR NEW.approved_by IS NOT NULL
       OR NEW.approved_at IS NOT NULL OR NEW.actual_delivery_date IS NOT NULL
       OR COALESCE(NEW.total_amount, 0) <> 0 THEN
      RAISE EXCEPTION 'New purchase orders must be unapproved' USING ERRCODE = '42501';
    END IF;
    NEW.created_by := auth.uid();
    RETURN NEW;
  END IF;

  IF OLD.status NOT IN ('draft', 'pending') OR OLD.approved_by IS NOT NULL OR OLD.approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only unapproved, open orders can be edited or deleted' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;

  IF NEW.status NOT IN ('draft', 'pending', 'cancelled')
     OR NEW.created_by IS DISTINCT FROM OLD.created_by
     OR NEW.approved_by IS DISTINCT FROM OLD.approved_by
     OR NEW.approved_at IS DISTINCT FROM OLD.approved_at
     OR NEW.actual_delivery_date IS DISTINCT FROM OLD.actual_delivery_date
     OR NEW.total_amount IS DISTINCT FROM OLD.total_amount THEN
    RAISE EXCEPTION 'Creator, approval, and receipt details are set by procurement' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS po_guard_trg ON public.inventory_purchase_orders;
CREATE TRIGGER po_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_purchase_orders
FOR EACH ROW EXECUTE FUNCTION public.po_guard();

CREATE OR REPLACE FUNCTION public.po_item_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE po public.inventory_purchase_orders%ROWTYPE;
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN COALESCE(NEW, OLD); END IF;
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can write purchase orders' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.purchase_order_id IS DISTINCT FROM OLD.purchase_order_id THEN
    RAISE EXCEPTION 'Purchase order lines cannot be moved to another order' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders
    WHERE id = COALESCE(NEW.purchase_order_id, OLD.purchase_order_id) FOR UPDATE;
  IF NOT FOUND OR po.status NOT IN ('draft', 'pending') OR po.approved_by IS NOT NULL OR po.approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only unapproved, open orders can have their lines changed' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  IF COALESCE(NEW.received_quantity, 0) <> 0 THEN
    RAISE EXCEPTION 'Received quantities are set when receiving goods' USING ERRCODE = '42501';
  END IF;
  IF NOT (NEW.quantity > 0 AND NEW.quantity < 'Infinity'::NUMERIC
          AND NEW.unit_price >= 0 AND NEW.unit_price < 'Infinity'::NUMERIC) THEN
    RAISE EXCEPTION 'Order lines require a positive quantity and nonnegative price' USING ERRCODE = '22023';
  END IF;
  NEW.total_price := ROUND(NEW.quantity * NEW.unit_price, 2);
  RETURN NEW;
END $$;

DROP POLICY IF EXISTS "Allow staff to create purchase orders" ON public.inventory_purchase_orders;
DROP POLICY IF EXISTS "Allow staff to update purchase orders" ON public.inventory_purchase_orders;
DROP POLICY IF EXISTS "Allow staff to delete purchase orders" ON public.inventory_purchase_orders;
DROP POLICY IF EXISTS "Managers can write purchase orders" ON public.inventory_purchase_orders;
CREATE POLICY "Managers can write purchase orders" ON public.inventory_purchase_orders
  FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

DROP POLICY IF EXISTS "Allow staff to create purchase order items" ON public.inventory_purchase_order_items;
DROP POLICY IF EXISTS "Allow staff to update purchase order items" ON public.inventory_purchase_order_items;
DROP POLICY IF EXISTS "Allow staff to delete purchase order items" ON public.inventory_purchase_order_items;
DROP POLICY IF EXISTS "Managers can write purchase order items" ON public.inventory_purchase_order_items;
CREATE POLICY "Managers can write purchase order items" ON public.inventory_purchase_order_items
  FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

REVOKE TRUNCATE ON public.inventory_purchase_orders, public.inventory_purchase_order_items, public.inventory_items
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_purchase_order(p_supplier UUID, p_items JSONB) RETURNS UUID
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE order_id UUID;
BEGIN
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can create purchase orders' USING ERRCODE = '42501';
  END IF;
  IF p_supplier IS NULL OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Choose a supplier and enter at least one item' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Enter at least one item' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.inventory_purchase_orders (supplier_id, status)
  VALUES (p_supplier, 'pending') RETURNING id INTO order_id;

  INSERT INTO public.inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price, total_price)
  SELECT order_id, item.item_id, item.quantity, item.unit_price, 0
  FROM jsonb_to_recordset(p_items) AS item(item_id UUID, quantity NUMERIC, unit_price NUMERIC);
  RETURN order_id;
END $$;

CREATE OR REPLACE FUNCTION public.approve_purchase_order(p_po UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE po public.inventory_purchase_orders%ROWTYPE; total NUMERIC;
BEGIN
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can approve purchases' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('draft', 'pending') OR po.approved_by IS NOT NULL OR po.approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only unapproved, open orders can be approved' USING ERRCODE = '22023';
  END IF;
  IF po.created_by IS NULL OR po.created_by = auth.uid() THEN
    RAISE EXCEPTION 'A purchase order needs approval by a manager other than its recorded creator' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po
      AND (quantity <= 0 OR quantity >= 'Infinity'::NUMERIC OR unit_price < 0
           OR unit_price >= 'Infinity'::NUMERIC OR COALESCE(received_quantity, 0) <> 0)
  ) THEN
    RAISE EXCEPTION 'The order has invalid lines' USING ERRCODE = '22023';
  END IF;
  SELECT COALESCE(sum(ROUND(quantity * unit_price, 2)), 0) INTO total
  FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po;
  IF total <= 0 THEN RAISE EXCEPTION 'The order has no priced lines' USING ERRCODE = '22023'; END IF;

  UPDATE public.inventory_purchase_orders
    SET status = 'approved', approved_by = auth.uid(), approved_at = now(),
        total_amount = total, updated_at = now()
    WHERE id = p_po;
END $$;

ALTER TABLE public.inventory_transactions
  ADD COLUMN IF NOT EXISTS goods_receipt_item_id BIGINT UNIQUE REFERENCES public.goods_receipt_items(id);

CREATE OR REPLACE FUNCTION public.receive_goods(p_po UUID, p_items JSONB, p_note TEXT DEFAULT NULL) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  po public.inventory_purchase_orders%ROWTYPE;
  line public.inventory_purchase_order_items%ROWTYPE;
  new_receipt_id UUID;
  receipt_line_id BIGINT;
  line_input RECORD;
  received NUMERIC;
  grn BIGINT;
  complete BOOLEAN;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can receive goods' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('approved', 'ordered') OR po.created_by IS NULL
     OR po.approved_by IS NULL OR po.approved_at IS NULL OR po.approved_by = po.created_by THEN
    RAISE EXCEPTION 'Goods can only be received against a separately approved order' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.goods_receipts (purchase_order_id, received_by, note)
  VALUES (p_po, auth.uid(), p_note) RETURNING id, grn_no INTO new_receipt_id, grn;
  FOR line_input IN
    SELECT parsed.* FROM jsonb_to_recordset(p_items) AS parsed(po_item_id UUID, quantity NUMERIC)
    JOIN public.inventory_purchase_order_items AS item ON item.id = parsed.po_item_id AND item.purchase_order_id = p_po
    ORDER BY item.item_id, item.id
  LOOP
    IF line_input.quantity IS NULL OR line_input.quantity <= 0 OR line_input.quantity >= 'Infinity'::NUMERIC
       OR line_input.quantity <> ROUND(line_input.quantity, 2) THEN
      RAISE EXCEPTION 'Received quantities must be positive with at most two decimal places' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO STRICT line FROM public.inventory_purchase_order_items WHERE id = line_input.po_item_id FOR UPDATE;
    received := COALESCE(line.received_quantity, 0) + line_input.quantity;
    IF received > line.quantity THEN
      RAISE EXCEPTION 'Only % more can be received on this line', line.quantity - COALESCE(line.received_quantity, 0)
        USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.goods_receipt_items (receipt_id, po_item_id, quantity)
    VALUES (new_receipt_id, line.id, line_input.quantity) RETURNING id INTO receipt_line_id;

    UPDATE public.inventory_purchase_order_items SET received_quantity = received, updated_at = now() WHERE id = line.id;
    INSERT INTO public.inventory_transactions
      (item_id, transaction_type, quantity, reference_number, notes, department_name, goods_receipt_item_id)
    VALUES (line.item_id, 'purchase', line_input.quantity, 'GRN-' || grn,
            COALESCE(p_note, 'Goods received'), 'Main Store', receipt_line_id);
  END LOOP;

  IF (SELECT count(*) FROM public.goods_receipt_items AS item WHERE item.receipt_id = new_receipt_id)
     <> jsonb_array_length(p_items) THEN
    RAISE EXCEPTION 'Every received line must belong to the order' USING ERRCODE = '22023';
  END IF;

  SELECT NOT EXISTS (
    SELECT 1 FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po AND COALESCE(received_quantity, 0) < quantity
  ) INTO complete;
  UPDATE public.inventory_purchase_orders
    SET status = CASE WHEN complete THEN 'received' ELSE 'ordered' END,
        actual_delivery_date = CASE WHEN complete THEN now() ELSE actual_delivery_date END, updated_at = now()
    WHERE id = p_po;
  RETURN new_receipt_id;
END $$;

REVOKE ALL ON FUNCTION public.create_purchase_order(UUID, JSONB),
  public.approve_purchase_order(UUID), public.receive_goods(UUID, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_purchase_order(UUID, JSONB),
  public.approve_purchase_order(UUID), public.receive_goods(UUID, JSONB, TEXT) TO authenticated;

-- Stock and valuation fields are set by the movement trigger, with a manager opening-balance allowance.
CREATE OR REPLACE FUNCTION public.inventory_item_write_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN COALESCE(NEW, OLD); END IF;
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can write inventory items' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN
    IF COALESCE(OLD.current_stock, 0) <> 0 OR EXISTS (
      SELECT 1 FROM public.department_stock WHERE item_id = OLD.id AND COALESCE(current_stock, 0) <> 0
    ) THEN
      RAISE EXCEPTION 'Items with stock on hand cannot be deleted' USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.current_stock := COALESCE(NEW.current_stock, 0);
    NEW.unit_cost := COALESCE(NEW.unit_cost, 0);
    IF NEW.current_stock < 0 OR NEW.current_stock >= 'Infinity'::NUMERIC
       OR NEW.unit_cost < 0 OR NEW.unit_cost >= 'Infinity'::NUMERIC THEN
      RAISE EXCEPTION 'Opening stock and cost must be nonnegative' USING ERRCODE = '22023';
    END IF;
    IF (NEW.current_stock <> 0 OR NEW.unit_cost <> 0) AND NOT public.app_is_manager() THEN
      RAISE EXCEPTION 'Only managers can enter opening stock or cost' USING ERRCODE = '42501';
    END IF;
    IF NEW.last_ordered_date IS NOT NULL THEN
      RAISE EXCEPTION 'Last order date is set when receiving goods' USING ERRCODE = '42501';
    END IF;
  ELSIF NEW.current_stock IS DISTINCT FROM OLD.current_stock OR NEW.unit_cost IS DISTINCT FROM OLD.unit_cost
        OR NEW.last_ordered_date IS DISTINCT FROM OLD.last_ordered_date THEN
    RAISE EXCEPTION 'Stock and cost are set by approved receipts and stock movements' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS inventory_item_write_guard_trg ON public.inventory_items;
CREATE TRIGGER inventory_item_write_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_items
FOR EACH ROW EXECUTE FUNCTION public.inventory_item_write_guard();

DROP POLICY IF EXISTS "Allow staff to create inventory transactions" ON public.inventory_transactions;
DROP POLICY IF EXISTS "Allow staff to update inventory transactions" ON public.inventory_transactions;
DROP POLICY IF EXISTS "Allow staff to delete inventory transactions" ON public.inventory_transactions;
DROP POLICY IF EXISTS "Allow active staff to record stock usage and approved adjustments" ON public.inventory_transactions;
CREATE POLICY "Allow active staff to record stock usage and approved adjustments"
  ON public.inventory_transactions FOR INSERT TO authenticated
  WITH CHECK (public.app_is_active_staff() AND transaction_type IN ('consumption', 'adjustment', 'sale'));

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.inventory_transactions FROM PUBLIC, anon, authenticated;
GRANT INSERT (item_id, transaction_type, quantity, reference_number, notes, department, department_name)
  ON public.inventory_transactions TO authenticated;
DROP POLICY IF EXISTS "Enable insert/update for authenticated users" ON public.department_stock;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.department_stock FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.stock_txn_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  item public.inventory_items%ROWTYPE;
  approval UUID;
  receipt RECORD;
BEGIN
  IF NEW.quantity = 0 OR abs(NEW.quantity) >= 'Infinity'::NUMERIC
     OR (NEW.transaction_type <> 'adjustment' AND NEW.quantity < 0) THEN
    RAISE EXCEPTION 'Enter a valid stock quantity' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO item FROM public.inventory_items WHERE id = NEW.item_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item not found' USING ERRCODE = '22023'; END IF;

  NEW.performed_by := auth.uid();
  NEW.transaction_date := now();
  NEW.approval_id := NULL;
  NEW.unit_price := COALESCE(item.unit_cost, 0);
  NEW.department_name := COALESCE(NULLIF(btrim(NEW.department_name), ''), 'Main Store');

  IF NEW.transaction_type = 'purchase' THEN
    SELECT line.quantity, po_line.unit_price, goods.received_by
    INTO receipt
    FROM public.goods_receipt_items AS line
    JOIN public.goods_receipts AS goods ON goods.id = line.receipt_id
    JOIN public.inventory_purchase_order_items AS po_line ON po_line.id = line.po_item_id
      AND po_line.purchase_order_id = goods.purchase_order_id
    WHERE line.id = NEW.goods_receipt_item_id AND po_line.item_id = NEW.item_id;

    IF NOT FOUND OR receipt.quantity <> NEW.quantity OR receipt.received_by IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'A purchase movement requires a matching goods receipt line' USING ERRCODE = '42501';
    END IF;
    NEW.unit_price := receipt.unit_price;

  ELSIF NEW.goods_receipt_item_id IS NOT NULL THEN
    RAISE EXCEPTION 'Goods receipt lines belong to purchase movements' USING ERRCODE = '42501';

  ELSIF NEW.transaction_type = 'adjustment' THEN
    IF char_length(btrim(COALESCE(NEW.notes, ''))) < 5 THEN
      RAISE EXCEPTION 'A reason is required for a stock adjustment' USING ERRCODE = '22023';
    END IF;
    SELECT q.id INTO approval FROM public.approval_requests AS q
    WHERE (q.kind = 'stock_adjustment' OR (q.kind = 'wastage' AND NEW.quantity < 0)) AND q.status = 'approved'
      AND q.subject_table = 'inventory_items' AND q.subject_id = NEW.item_id::TEXT
      AND q.requested_by = auth.uid() AND q.decided_by <> q.requested_by
      AND NOT EXISTS (SELECT 1 FROM public.inventory_transactions t WHERE t.approval_id = q.id)
    ORDER BY q.decided_at, q.id LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stock adjustments require an unused approval for this item' USING ERRCODE = '42501';
    END IF;
    NEW.approval_id := approval;

  ELSIF NEW.transaction_type = 'consumption' THEN
    NEW.department := COALESCE(NULLIF(btrim(NEW.department), ''), NEW.department_name);
  ELSIF NEW.transaction_type = 'sale' THEN
    IF NEW.department_name = 'Supermarket' THEN
      NEW.unit_price := COALESCE(item.selling_price, 0);
    END IF;
  ELSIF NEW.transaction_type <> 'transfer_out' THEN
    RAISE EXCEPTION 'Unsupported stock movement' USING ERRCODE = '22023';
  END IF;

  NEW.total_price := ROUND(abs(NEW.quantity) * NEW.unit_price, 2);
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.update_inventory_stock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  stock_delta NUMERIC;
  source_location TEXT := 'Main Store';
  can_overdraw BOOLEAN := NEW.transaction_type = 'adjustment'
    OR (NEW.transaction_type = 'consumption' AND pg_trigger_depth() > 1
        AND current_setting('app.recipe_deduction', true) IS NOT DISTINCT FROM 'on');
BEGIN
  CASE NEW.transaction_type
    WHEN 'purchase', 'adjustment' THEN stock_delta := NEW.quantity;
    WHEN 'consumption' THEN stock_delta := -NEW.quantity;
    WHEN 'sale' THEN stock_delta := -NEW.quantity; source_location := NEW.department_name;
    WHEN 'transfer_out' THEN stock_delta := -NEW.quantity; source_location := NEW.transfer_from;
  END CASE;

  IF source_location = 'Main Store' THEN
    UPDATE public.inventory_items
    SET current_stock = COALESCE(current_stock, 0) + stock_delta,
        unit_cost = CASE WHEN NEW.transaction_type = 'purchase' THEN
          ROUND((GREATEST(COALESCE(current_stock, 0), 0) * COALESCE(unit_cost, 0) + NEW.total_price)
            / (GREATEST(COALESCE(current_stock, 0), 0) + NEW.quantity), 2)
          ELSE unit_cost END,
        last_ordered_date = CASE WHEN NEW.transaction_type = 'purchase' THEN now() ELSE last_ordered_date END,
        updated_at = now()
    WHERE id = NEW.item_id
      AND (stock_delta > 0 OR can_overdraw OR COALESCE(current_stock, 0) + stock_delta >= 0);
  ELSE
    UPDATE public.department_stock SET current_stock = current_stock + stock_delta, last_updated = now()
    WHERE item_id = NEW.item_id AND department_name = source_location AND current_stock + stock_delta >= 0;
  END IF;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Insufficient stock at % for this movement', source_location USING ERRCODE = '22023';
  END IF;

  IF NEW.transaction_type = 'transfer_out' THEN
    IF NEW.transfer_to = 'Main Store' THEN
      UPDATE public.inventory_items SET current_stock = COALESCE(current_stock, 0) + NEW.quantity, updated_at = now()
      WHERE id = NEW.item_id;
    ELSE
      INSERT INTO public.department_stock AS stock (item_id, department_name, current_stock, last_updated)
      VALUES (NEW.item_id, NEW.transfer_to, NEW.quantity, now())
      ON CONFLICT (item_id, department_name) DO UPDATE
        SET current_stock = COALESCE(stock.current_stock, 0) + EXCLUDED.current_stock, last_updated = now();
    END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.transfer_inventory_stock(
  p_item UUID, p_quantity NUMERIC, p_from TEXT, p_to TEXT, p_note TEXT DEFAULT NULL
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can transfer stock' USING ERRCODE = '42501';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity >= 'Infinity'::NUMERIC
     OR p_quantity <> ROUND(p_quantity, 2) OR p_from IS NULL OR p_to IS NULL
     OR char_length(btrim(p_from)) NOT BETWEEN 1 AND 100 OR char_length(btrim(p_to)) NOT BETWEEN 1 AND 100
     OR lower(btrim(p_from)) = lower(btrim(p_to)) THEN
    RAISE EXCEPTION 'Enter a quantity and choose two different stock locations' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.inventory_transactions
    (item_id, transaction_type, quantity, department_name, transfer_from, transfer_to, notes)
  VALUES (p_item, 'transfer_out', p_quantity, btrim(p_from), btrim(p_from), btrim(p_to), p_note);
END $$;

REVOKE ALL ON FUNCTION public.transfer_inventory_stock(UUID, NUMERIC, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_inventory_stock(UUID, NUMERIC, TEXT, TEXT, TEXT) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.stock_txn_guard(), public.update_inventory_stock() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.record_stock_count(p_item UUID, p_counted NUMERIC, p_note TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE item public.inventory_items%ROWTYPE; diff NUMERIC; count_id UUID;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can record stock counts' USING ERRCODE = '42501';
  END IF;
  IF p_counted IS NULL OR p_counted < 0 OR p_counted >= 'Infinity'::NUMERIC OR p_counted <> ROUND(p_counted, 2) THEN
    RAISE EXCEPTION 'Enter a nonnegative count with at most two decimal places' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO item FROM public.inventory_items WHERE id = p_item FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  diff := p_counted - COALESCE(item.current_stock, 0);
  INSERT INTO public.stock_counts (item_id, counted, expected, difference, note, counted_by)
  VALUES (p_item, p_counted, COALESCE(item.current_stock, 0), diff, p_note, auth.uid()) RETURNING id INTO count_id;
  IF diff <> 0 THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    VALUES ('stock_count:' || count_id, CASE WHEN diff < 0 THEN 'stock_shortage' ELSE 'stock_surplus' END,
            CASE WHEN diff < 0 THEN 'high' ELSE 'medium' END, 'stock_counts', count_id::TEXT, auth.uid(), diff,
            format('%s counted %s but the books expect %s (difference %s)', item.name, p_counted, item.current_stock, diff))
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('id', count_id, 'expected', COALESCE(item.current_stock, 0), 'difference', diff);
END $$;

REVOKE EXECUTE ON FUNCTION public.record_stock_count(UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_stock_count(UUID, NUMERIC, TEXT) TO authenticated;

-- Public pool check-ins are requests. Only a cashier-facing staff operation creates a paid visit.
CREATE TABLE IF NOT EXISTS public.pool_checkin_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  guest_name TEXT NOT NULL CHECK (char_length(btrim(guest_name)) BETWEEN 1 AND 120),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at TIMESTAMPTZ
);
ALTER TABLE public.pool_checkin_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.pool_checkin_requests FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.pool_checkin_requests TO authenticated;
DROP POLICY IF EXISTS "Active staff can read pool check-ins" ON public.pool_checkin_requests;
CREATE POLICY "Active staff can read pool check-ins" ON public.pool_checkin_requests
  FOR SELECT TO authenticated USING (public.app_is_active_staff());
CREATE INDEX IF NOT EXISTS pool_checkin_requests_pending ON public.pool_checkin_requests (created_at)
  WHERE completed_at IS NULL;

ALTER TABLE public.pool_visits
  ADD COLUMN IF NOT EXISTS checkin_request_id UUID UNIQUE REFERENCES public.pool_checkin_requests(id);
DROP POLICY IF EXISTS "Authenticated can manage pool visits" ON public.pool_visits;
DROP POLICY IF EXISTS "Enable insert for public users" ON public.pool_visits;
DROP POLICY IF EXISTS "Active staff can read pool visits" ON public.pool_visits;
CREATE POLICY "Active staff can read pool visits" ON public.pool_visits
  FOR SELECT TO authenticated USING (public.app_is_active_staff());
REVOKE ALL ON public.pool_visits FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.pool_visits TO authenticated;

CREATE OR REPLACE FUNCTION public.request_pool_checkin(p_guest_name TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.pool_checkin_requests (guest_name) VALUES (btrim(p_guest_name));
END $$;

CREATE OR REPLACE FUNCTION public.record_pool_payment(
  p_guest_name TEXT, p_pass_type TEXT, p_amount NUMERIC, p_payment_method TEXT,
  p_notes TEXT DEFAULT NULL, p_checkin_request UUID DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  visit_id UUID;
  guest TEXT := btrim(p_guest_name);
  request public.pool_checkin_requests%ROWTYPE;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can record pool payments' USING ERRCODE = '42501';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount >= 'Infinity'::NUMERIC OR p_amount <> ROUND(p_amount, 2)
     OR p_payment_method IS NULL OR p_payment_method NOT IN ('Cash', 'Mobile Money', 'Card')
     OR p_pass_type IS NULL OR p_pass_type NOT IN ('Adult Day Pass', 'Child Day Pass', 'Family Pass (4)', 'Weekend Special') THEN
    RAISE EXCEPTION 'A valid pass, payment method and positive amount are required' USING ERRCODE = '22023';
  END IF;

  IF p_checkin_request IS NOT NULL THEN
    SELECT * INTO request FROM public.pool_checkin_requests WHERE id = p_checkin_request FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pool check-in request not found'; END IF;
    IF request.completed_at IS NOT NULL THEN
      RAISE EXCEPTION 'Payment has already been recorded for this check-in' USING ERRCODE = '22023';
    END IF;
    guest := request.guest_name;
  END IF;
  IF guest IS NULL OR char_length(guest) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Enter the guest name' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.pool_visits (guest_name, pass_type, amount, payment_method, notes, checkin_request_id)
  VALUES (guest, p_pass_type, p_amount, p_payment_method, p_notes, p_checkin_request)
  RETURNING id INTO visit_id;

  IF p_checkin_request IS NOT NULL THEN
    UPDATE public.pool_checkin_requests SET completed_at = now() WHERE id = p_checkin_request;
  END IF;
  RETURN visit_id;
END $$;

CREATE OR REPLACE FUNCTION public.src_pool_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can confirm pool payments' USING ERRCODE = '42501';
  END IF;
  IF NEW.amount > 0 AND NEW.payment_method IN ('Cash', 'Mobile Money', 'Card') THEN
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, business_date)
    VALUES ('pool', public.normalize_method(NEW.payment_method), NEW.amount, NEW.guest_name,
            'pool_visits', NEW.id::TEXT, auth.uid(), current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

REVOKE ALL ON FUNCTION public.request_pool_checkin(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.request_pool_checkin(TEXT) TO anon, authenticated;
REVOKE ALL ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.src_pool_payment() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime' AND NOT puballtables)
     AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime'
                     AND schemaname = 'public' AND tablename = 'pool_checkin_requests') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.pool_checkin_requests;
  END IF;
END $$;

COMMIT;
