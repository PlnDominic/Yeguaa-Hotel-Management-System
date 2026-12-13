-- Stock corrections are for count errors only. A reason that mentions restocking is refused, because restocked goods are a purchase
-- (received through Procurement), not a correction: booking them as a correction credits Wastage and overstates profit.
CREATE OR REPLACE FUNCTION public.inventory_set_stock(p_id UUID, p_new_qty NUMERIC, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE it public.inventory_items; diff NUMERIC; v NUMERIC; jid UUID; cid UUID := gen_random_uuid();
BEGIN
  IF auth.uid() IS NULL THEN
    IF session_user NOT IN ('postgres', 'supabase_admin') THEN RAISE EXCEPTION 'Only a manager can correct stock' USING ERRCODE = '42501'; END IF;
  ELSIF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only an administrator or manager can correct stock' USING ERRCODE = '42501';
  END IF;
  IF p_new_qty IS NULL OR p_new_qty < 0 OR p_new_qty >= 99999999 THEN RAISE EXCEPTION 'Enter a stock quantity of zero or more' USING ERRCODE = '22023'; END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 5 THEN RAISE EXCEPTION 'Give a reason of at least 5 characters' USING ERRCODE = '22023'; END IF;
  -- Restocking is a purchase, not a correction: it must be received through Procurement so the invoice, supplier and payment are recorded.
  IF p_reason ~* 're[-_ ]?stock' THEN
    RAISE EXCEPTION 'Restocking cannot be recorded as a stock correction. Receive the goods through Procurement so the purchase is booked. Use a correction only for stock count errors.' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO it FROM public.inventory_items WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found' USING ERRCODE = '22023'; END IF;
  diff := round(p_new_qty - coalesce(it.current_stock, 0), 2);
  IF diff = 0 THEN RETURN jsonb_build_object('changed', false, 'value_change', 0); END IF;
  v := round(diff * coalesce(it.unit_cost, 0), 2);
  IF v <> 0 THEN
    jid := public.gl_post(current_date, 'Stock correction: ' || it.name || ' - ' || btrim(p_reason), 'inventory_stock_corrections', cid::TEXT,
      CASE WHEN v < 0
        THEN jsonb_build_array(jsonb_build_object('code', '5200', 'debit', -v), jsonb_build_object('code', '1200', 'credit', -v))
        ELSE jsonb_build_array(jsonb_build_object('code', '1200', 'debit', v), jsonb_build_object('code', '5200', 'credit', v)) END);
  END IF;
  UPDATE public.inventory_items SET current_stock = round(p_new_qty, 2) WHERE id = p_id;
  INSERT INTO public.inventory_stock_corrections (id, item_id, item_name, old_qty, new_qty, unit_cost, value_change, journal_id, reason)
  VALUES (cid, p_id, it.name, coalesce(it.current_stock, 0), round(p_new_qty, 2), coalesce(it.unit_cost, 0), v, jid, btrim(p_reason));
  RETURN jsonb_build_object('changed', true, 'value_change', v);
END $$;
REVOKE ALL ON FUNCTION public.inventory_set_stock(UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.inventory_set_stock(UUID, NUMERIC, TEXT) TO authenticated;
NOTIFY pgrst, 'reload schema';
