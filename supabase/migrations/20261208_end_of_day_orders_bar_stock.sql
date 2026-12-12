-- =====================================================================================
-- End of Day refinements:
--   * The stock sheet only covers the bar and restaurant stock locations (names containing bar, pub, restaurant, kitchen,
--     lounge or grill, plus any listed under Settings key 'restaurant_stock_locations'). Supermarket, housekeeping, pool and
--     the main store are not part of it.
--   * waiter_day_orders(date, waiter): every order a waiter took that business day, with its items, for the End of Day view.
--     A waiter sees their own; managers, the F&B manager and the accountant can see anyone's.
-- Safe to run more than once. Needs 20261206.
-- =====================================================================================

CREATE OR REPLACE FUNCTION public.is_restaurant_stock_location(p_name text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(lower(p_name) ~ '(bar|pub|restaurant|kitchen|lounge|grill)', false)
      OR coalesce(EXISTS (SELECT 1 FROM public.hotel_settings s, jsonb_array_elements_text(CASE WHEN jsonb_typeof(s.value) = 'array' THEN s.value ELSE '[]'::jsonb END) e
                          WHERE s.key = 'restaurant_stock_locations' AND lower(e) = lower(p_name)), false);
$$;
GRANT EXECUTE ON FUNCTION public.is_restaurant_stock_location(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.stock_locations() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE WHEN public.app_is_active_staff() THEN coalesce(array_agg(DISTINCT department_name ORDER BY department_name), '{}') END
  FROM public.department_stock WHERE public.is_restaurant_stock_location(department_name);
$$;

CREATE OR REPLACE FUNCTION public.stock_day_rows(p_date date, p_department text)
RETURNS TABLE (item_id uuid, item_name text, unit text, unit_cost numeric, opening numeric, received numeric, sold numeric, transferred_out numeric,
               remaining numeric, counted numeric, variance numeric, counted_at timestamptz, counted_by uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH mv AS (
    SELECT t.item_id,
           (t.transaction_date AT TIME ZONE 'Africa/Accra')::date AS d,
           CASE WHEN t.transaction_type = 'sale' AND t.department_name = p_department THEN -t.quantity
                WHEN t.transaction_type = 'transfer_out' AND t.transfer_from = p_department THEN -t.quantity
                WHEN t.transaction_type = 'transfer_out' AND t.transfer_to = p_department THEN t.quantity END AS delta,
           CASE WHEN t.transaction_type = 'sale' AND t.department_name = p_department THEN t.quantity ELSE 0 END AS sold,
           CASE WHEN t.transaction_type = 'transfer_out' AND t.transfer_to = p_department THEN t.quantity ELSE 0 END AS rec,
           CASE WHEN t.transaction_type = 'transfer_out' AND t.transfer_from = p_department THEN t.quantity ELSE 0 END AS outq
    FROM public.inventory_transactions t
    WHERE (t.department_name = p_department OR t.transfer_from = p_department OR t.transfer_to = p_department)
      AND t.transaction_type IN ('sale', 'transfer_out')
  ), agg AS (
    SELECT item_id,
           coalesce(sum(delta) FILTER (WHERE d > p_date), 0) AS after_delta,
           coalesce(sum(sold) FILTER (WHERE d = p_date), 0) AS sold,
           coalesce(sum(rec) FILTER (WHERE d = p_date), 0) AS rec,
           coalesce(sum(outq) FILTER (WHERE d = p_date), 0) AS outq
    FROM mv GROUP BY item_id
  ), base AS (
    SELECT i.id AS item_id, i.name, i.unit_of_measure, i.unit_cost,
           coalesce(ds.current_stock, 0) - coalesce(a.after_delta, 0) AS remaining,
           coalesce(a.sold, 0) AS sold, coalesce(a.rec, 0) AS rec, coalesce(a.outq, 0) AS outq
    FROM public.inventory_items i
    LEFT JOIN public.department_stock ds ON ds.item_id = i.id AND ds.department_name = p_department
    LEFT JOIN agg a ON a.item_id = i.id
    WHERE ds.item_id IS NOT NULL OR a.item_id IS NOT NULL
  ), latest AS (
    SELECT DISTINCT ON (c.item_id) c.item_id, c.counted, c.variance, c.counted_at, c.counted_by
    FROM public.day_stock_counts c WHERE c.business_date = p_date AND c.department = p_department
    ORDER BY c.item_id, c.counted_at DESC
  )
  SELECT b.item_id, b.name, b.unit_of_measure, b.unit_cost,
         round(b.remaining - b.rec + b.sold + b.outq, 2), round(b.rec, 2), round(b.sold, 2), round(b.outq, 2),
         round(b.remaining, 2), l.counted, l.variance, l.counted_at, l.counted_by
  FROM base b LEFT JOIN latest l ON l.item_id = b.item_id
  WHERE public.is_restaurant_stock_location(p_department)
  ORDER BY b.name;
$$;
REVOKE ALL ON FUNCTION public.stock_day_rows(date, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.stock_day_sheet(p_date date, p_department text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF p_department IS NULL OR NOT public.is_restaurant_stock_location(p_department) THEN
    RAISE EXCEPTION 'The stock sheet covers the bar and restaurant only' USING ERRCODE = '22023';
  END IF;
  RETURN jsonb_build_object('date', p_date, 'department', p_department, 'rows', coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'item_id', r.item_id, 'name', r.item_name, 'unit', r.unit, 'unit_cost', r.unit_cost, 'opening', r.opening, 'received', r.received,
      'sold', r.sold, 'transferred_out', r.transferred_out, 'remaining', r.remaining, 'counted', r.counted, 'variance', r.variance,
      'variance_value', CASE WHEN r.variance IS NULL THEN NULL ELSE round(r.variance * coalesce(r.unit_cost, 0), 2) END,
      'counted_at', r.counted_at, 'counted_by_name', public.waiter_name_of(r.counted_by)) ORDER BY r.item_name)
    FROM public.stock_day_rows(p_date, p_department) r), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION public.waiter_day_orders(p_date date, p_server uuid DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE sid uuid := coalesce(p_server, auth.uid());
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF sid <> auth.uid() AND NOT (public.app_is_manager() OR coalesce(public.app_role(), '') IN ('fb_manager', 'accountant')) THEN
    RAISE EXCEPTION 'You can only see your own orders' USING ERRCODE = '42501';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'id', o.id, 'ref', upper(left(o.id::text, 8)), 'at', o.created_at, 'order_type', o.order_type, 'table_number', o.table_number,
      'room_number', o.room_number, 'status', o.status, 'payment_status', o.payment_status, 'payment_method', o.payment_method,
      'total', o.total_amount, 'open', public.order_is_open(o.status, o.payment_status, o.payment_method), 'note', o.special_instructions,
      'items', coalesce((SELECT jsonb_agg(jsonb_build_object('name', mi.name, 'quantity', i.quantity, 'unit_price', i.unit_price, 'total', i.total_price,
                          'station', mi.station, 'status', i.status) ORDER BY i.created_at)
                         FROM public.restaurant_order_items i JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id WHERE i.order_id = o.id), '[]'::jsonb)
    ) ORDER BY o.created_at)
    FROM public.restaurant_orders o WHERE o.business_date = p_date AND o.server_id = sid), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION public.waiter_day_orders(date, uuid) TO authenticated;
