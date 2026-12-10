-- POS sales, stock movements and payment posting commit together.
ALTER TABLE public.payments DROP CONSTRAINT IF EXISTS payments_department_check;
ALTER TABLE public.payments ADD CONSTRAINT payments_department_check
  CHECK (department IN ('rooms', 'restaurant', 'bar', 'pool', 'services', 'deposit', 'supermarket'));

CREATE OR REPLACE FUNCTION public.app_staff_department()
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT lower(btrim(department)) FROM public.user_profiles
  WHERE user_id = auth.uid() AND public.app_is_active_staff();
$$;
REVOKE ALL ON FUNCTION public.app_staff_department() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.app_staff_department() TO authenticated;

CREATE OR REPLACE FUNCTION public.checkout_supermarket(
  p_sale_id UUID, p_method TEXT, p_items JSONB
) RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sale public.supermarket_sales%ROWTYPE;
  item public.inventory_items%ROWTYPE;
  line RECORD;
  total NUMERIC := 0;
  receipt TEXT;
BEGIN
  IF NOT public.app_is_active_staff()
     OR NOT coalesce(public.app_is_manager() OR public.app_staff_department() = 'supermarket', false) THEN
    RAISE EXCEPTION 'Supermarket checkout requires authorized staff' USING ERRCODE = '42501';
  END IF;
  IF p_sale_id IS NULL OR p_method IS NULL OR p_method NOT IN ('cash', 'card')
     OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Select a cash or card payment and enter the items sold' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Add between 1 and 100 items' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_sale_id::TEXT, 0));
  SELECT * INTO sale FROM public.supermarket_sales WHERE id = p_sale_id;
  IF FOUND THEN
    IF sale.created_by IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'This checkout reference belongs to another cashier' USING ERRCODE = '42501';
    END IF;
    RETURN to_jsonb(sale) || jsonb_build_object('items', (
      SELECT jsonb_agg(to_jsonb(i) ORDER BY i.item_name, i.id)
      FROM public.supermarket_sale_items i WHERE i.sale_id = sale.id
    ));
  END IF;

  receipt := 'RCP-' || upper(replace(p_sale_id::TEXT, '-', ''));
  INSERT INTO public.supermarket_sales (id, receipt_number, total_amount, payment_method, created_by)
  VALUES (p_sale_id, receipt, 0, p_method, auth.uid());

  FOR line IN SELECT x.item_id, sum(x.quantity) AS quantity, min(x.unit_price) AS unit_price,
      count(*) AS matches
    FROM jsonb_to_recordset(p_items) AS x(item_id UUID, quantity INTEGER, unit_price NUMERIC)
    GROUP BY x.item_id ORDER BY x.item_id
  LOOP
    IF line.item_id IS NULL OR line.quantity IS NULL OR line.quantity NOT BETWEEN 1 AND 100000
       OR line.matches <> 1 THEN
      RAISE EXCEPTION 'Enter a positive quantity for each distinct item' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO item FROM public.inventory_items WHERE id = line.item_id AND is_for_sale FOR UPDATE;
    IF NOT FOUND OR item.selling_price IS NULL OR item.selling_price < 0
       OR item.selling_price IS DISTINCT FROM line.unit_price THEN
      RAISE EXCEPTION 'An item or price changed. Refresh stock and rebuild the cart.' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.supermarket_sale_items (sale_id, item_id, item_name, quantity, unit_price, total_price)
    VALUES (p_sale_id, item.id, item.name, line.quantity, item.selling_price, line.quantity * item.selling_price);
    INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, reference_number, notes, department_name)
    VALUES (item.id, 'sale', line.quantity, receipt, 'POS sale', 'Supermarket');
    total := total + line.quantity * item.selling_price;
  END LOOP;

  UPDATE public.supermarket_sales SET total_amount = total WHERE id = p_sale_id RETURNING * INTO sale;
  IF total > 0 THEN
    INSERT INTO public.payments (department, method, amount, source_table, source_id, notes)
    VALUES ('supermarket', p_method, total, 'supermarket_sales', sale.id::TEXT, receipt);
  END IF;
  RETURN to_jsonb(sale) || jsonb_build_object('items', (
    SELECT jsonb_agg(to_jsonb(i) ORDER BY i.item_name, i.id)
    FROM public.supermarket_sale_items i WHERE i.sale_id = sale.id
  ));
END $$;

REVOKE ALL ON FUNCTION public.checkout_supermarket(UUID, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.checkout_supermarket(UUID, TEXT, JSONB) TO authenticated;
REVOKE INSERT ON public.supermarket_sales, public.supermarket_sale_items FROM PUBLIC, anon, authenticated;

-- Resolve request identity from the staff profile and save the header and lines together.
CREATE OR REPLACE FUNCTION public.submit_housekeeping_inventory_request(p_items JSONB, p_notes TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  request_id UUID;
  requester TEXT;
  line RECORD;
BEGIN
  IF NOT public.app_is_active_staff()
     OR NOT coalesce(public.app_is_manager() OR public.app_staff_department() = 'housekeeping', false) THEN
    RAISE EXCEPTION 'This inventory request is for Housekeeping staff' USING ERRCODE = '42501';
  END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR char_length(p_notes) > 2000 THEN
    RAISE EXCEPTION 'Check the requested items and notes' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Add between 1 and 100 items' USING ERRCODE = '22023';
  END IF;
  SELECT coalesce(nullif(btrim(full_name), ''), 'Housekeeping staff') INTO requester
  FROM public.user_profiles WHERE user_id = auth.uid();
  INSERT INTO public.inventory_requests (requested_by, requester_name, department, notes)
  VALUES (auth.uid(), requester, 'Housekeeping', nullif(btrim(p_notes), ''))
  RETURNING id INTO request_id;
  FOR line IN SELECT x.item_id, sum(x.quantity) AS quantity, count(*) AS matches
    FROM jsonb_to_recordset(p_items) AS x(item_id UUID, quantity NUMERIC)
    GROUP BY x.item_id
  LOOP
    IF line.item_id IS NULL OR line.quantity IS NULL OR line.quantity NOT BETWEEN 0.01 AND 100000
       OR line.quantity <> round(line.quantity, 2) OR line.matches <> 1 THEN
      RAISE EXCEPTION 'Enter a valid quantity for each distinct item' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.inventory_request_items (request_id, item_id, item_name, quantity_requested, unit_of_measure)
    SELECT request_id, i.id, i.name, line.quantity, i.unit_of_measure
    FROM public.inventory_items i WHERE i.id = line.item_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'An inventory item was not found' USING ERRCODE = '22023'; END IF;
  END LOOP;
  RETURN request_id;
END $$;

REVOKE ALL ON FUNCTION public.submit_housekeeping_inventory_request(JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_housekeeping_inventory_request(JSONB, TEXT) TO authenticated;
REVOKE INSERT ON public.inventory_requests, public.inventory_request_items FROM PUBLIC, anon, authenticated;

DROP POLICY IF EXISTS "Users can view their own department requests" ON public.inventory_requests;
DROP POLICY IF EXISTS "Users can create requests for their department" ON public.inventory_requests;
DROP POLICY IF EXISTS "Admins and managers can update requests" ON public.inventory_requests;
CREATE POLICY "Users can view their own department requests" ON public.inventory_requests FOR SELECT TO authenticated
  USING (public.app_is_active_staff() AND (
    requested_by = auth.uid() OR public.app_is_manager() OR lower(btrim(department)) = public.app_staff_department()
  ));
CREATE POLICY "Admins and managers can update requests" ON public.inventory_requests FOR UPDATE TO authenticated
  USING (public.app_is_active_staff() AND public.app_is_manager())
  WITH CHECK (public.app_is_active_staff() AND public.app_is_manager());

DROP POLICY IF EXISTS "Users can view request items they have access to" ON public.inventory_request_items;
DROP POLICY IF EXISTS "Users can insert request items for their requests" ON public.inventory_request_items;
DROP POLICY IF EXISTS "Admins and managers can update request items" ON public.inventory_request_items;
CREATE POLICY "Users can view request items they have access to" ON public.inventory_request_items FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.inventory_requests r WHERE r.id = request_id));
CREATE POLICY "Admins and managers can update request items" ON public.inventory_request_items FOR UPDATE TO authenticated
  USING (public.app_is_active_staff() AND public.app_is_manager())
  WITH CHECK (public.app_is_active_staff() AND public.app_is_manager());

NOTIFY pgrst, 'reload schema';
