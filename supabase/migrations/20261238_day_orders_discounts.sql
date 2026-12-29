-- End of Day: the order list (waiter_day_orders) now also returns each order's discount and whether it was complimentary,
-- so the End of Day panel and its printout can total them. Same function as 20261208 with two extra fields.
-- Needs 20261237 (discount columns). Safe to run more than once.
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
      'total', o.total_amount, 'discount', o.discount_amount, 'complimentary', o.is_complimentary,
      'open', public.order_is_open(o.status, o.payment_status, o.payment_method), 'note', o.special_instructions,
      'items', coalesce((SELECT jsonb_agg(jsonb_build_object('name', mi.name, 'quantity', i.quantity, 'unit_price', i.unit_price, 'total', i.total_price,
                          'station', mi.station, 'status', i.status) ORDER BY i.created_at)
                         FROM public.restaurant_order_items i JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id WHERE i.order_id = o.id), '[]'::jsonb)
    ) ORDER BY o.created_at)
    FROM public.restaurant_orders o WHERE o.business_date = p_date AND o.server_id = sid), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION public.waiter_day_orders(date, uuid) TO authenticated;
