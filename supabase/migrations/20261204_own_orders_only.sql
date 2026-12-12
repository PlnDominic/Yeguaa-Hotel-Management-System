-- =====================================================================================
-- Restaurant orders: a staff member can only change or delete an order they took themselves.
--   * Managers (admin, administrator, manager) and the F&B manager can change any order.
--   * Applies to the order and to its lines (adding, changing or removing items), so an order cannot be emptied line by line either.
--   * Still allowed for anyone: settling a room-charge order at checkout, and the kitchen page moving a ticket along (both go through
--     functions that run with their own rights). Orders with no waiter recorded (old data) stay open to everyone.
-- Enforced for the API roles only, so the system's own routines (End of Day, checkout) are not affected.
-- Safe to run more than once. Needs 20261126 (End of Day) and 20261130 (kitchen).
-- =====================================================================================

CREATE OR REPLACE FUNCTION public.can_change_order_of(p_server uuid) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT auth.uid() IS NULL OR p_server IS NULL OR p_server = auth.uid()
      OR public.app_is_manager() OR coalesce(public.app_role(), '') = 'fb_manager';
$$;
GRANT EXECUTE ON FUNCTION public.can_change_order_of(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.restaurant_orders_owner_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END; END IF;
  -- settling a room charge at checkout: only the payment fields change
  IF TG_OP = 'UPDATE' AND OLD.payment_method = 'room_charge' AND coalesce(OLD.payment_status, 'unpaid') = 'unpaid'
     AND NEW.total_amount IS NOT DISTINCT FROM OLD.total_amount AND NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;
  IF NOT public.can_change_order_of(OLD.server_id) THEN
    RAISE EXCEPTION 'This order was taken by %. Only that person or a manager can % it.', coalesce(OLD.server_name, 'a colleague'),
      CASE WHEN TG_OP = 'DELETE' THEN 'delete' ELSE 'change' END USING ERRCODE = '42501';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS restaurant_orders_owner_trg ON public.restaurant_orders;
CREATE TRIGGER restaurant_orders_owner_trg BEFORE UPDATE OR DELETE ON public.restaurant_orders FOR EACH ROW EXECUTE FUNCTION public.restaurant_orders_owner_guard();

CREATE OR REPLACE FUNCTION public.restaurant_order_items_owner_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE o RECORD; oid uuid := CASE WHEN TG_OP = 'DELETE' THEN OLD.order_id ELSE NEW.order_id END;
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END; END IF;
  -- a line being added to an order that is still being created by its own waiter is that waiter's; anyone else adding to it is changing it
  SELECT server_id, server_name INTO o FROM public.restaurant_orders WHERE id = oid;
  IF FOUND AND NOT public.can_change_order_of(o.server_id) THEN
    RAISE EXCEPTION 'This order was taken by %. Only that person or a manager can change its items.', coalesce(o.server_name, 'a colleague') USING ERRCODE = '42501';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS restaurant_order_items_owner_trg ON public.restaurant_order_items;
CREATE TRIGGER restaurant_order_items_owner_trg BEFORE INSERT OR UPDATE OR DELETE ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.restaurant_order_items_owner_guard();
