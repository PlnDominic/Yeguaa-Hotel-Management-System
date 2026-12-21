-- The "carried over" tag on an order was set at the day close and never cleared. An order paid and completed afterwards kept the tag
-- (and the closed-day lock stopped anyone clearing it). Now:
--   * the lock lets the end-of-day routine change only the tag on an order;
--   * every close recounts the tag from the orders as they are at that moment (set on open ones, cleared on settled ones);
--   * a one-off tidy clears the tag on orders that are already paid and completed.
-- Money, status, payment and the ledger are not touched.

CREATE OR REPLACE FUNCTION public.restaurant_orders_lock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  -- the end-of-day routine may flip the carried-over tag and nothing else
  IF TG_OP = 'UPDATE' AND coalesce(current_setting('app.eod_internal', true), '') = '1'
     AND NEW.total_amount IS NOT DISTINCT FROM OLD.total_amount AND NEW.status IS NOT DISTINCT FROM OLD.status
     AND NEW.payment_status IS NOT DISTINCT FROM OLD.payment_status AND NEW.payment_method IS NOT DISTINCT FROM OLD.payment_method THEN
    RETURN NEW;
  END IF;
  -- A room charge is settled at the guest's checkout, long after the day closed: that one change is always allowed.
  IF TG_OP = 'UPDATE' AND OLD.payment_method = 'room_charge' AND coalesce(OLD.payment_status, 'unpaid') = 'unpaid'
     AND NEW.total_amount IS NOT DISTINCT FROM OLD.total_amount AND NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;
  IF OLD.business_date IS NOT NULL AND public.day_is_closed(OLD.business_date, OLD.server_id)
     AND NOT public.order_is_open(OLD.status, OLD.payment_status, OLD.payment_method) THEN
    RAISE EXCEPTION 'This sale belongs to the closed day %. A manager must reopen the day first.', OLD.business_date USING ERRCODE = '22023';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

CREATE OR REPLACE FUNCTION public.waiter_close_internal(p_date date, p_server uuid, p_type text, p_actor uuid, p_cash_counted numeric)
RETURNS public.waiter_day_closes LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE t jsonb; cash numeric; r public.waiter_day_closes;
BEGIN
  t := public.waiter_day_totals(p_date, p_server);
  cash := coalesce((t -> 'by_method' ->> 'cash')::numeric, 0);
  INSERT INTO public.waiter_day_closes (business_date, server_id, server_name, close_type, orders_count, gross_total, by_method,
                                        open_orders, open_amount, cash_counted, over_short, closed_by, bar_total, kitchen_total, kitchen_unserved)
  VALUES (p_date, p_server, public.waiter_name_of(p_server), p_type, (t ->> 'orders_count')::int, (t ->> 'gross_total')::numeric,
          t -> 'by_method', (t ->> 'open_orders')::int, (t ->> 'open_amount')::numeric, p_cash_counted,
          CASE WHEN p_cash_counted IS NULL THEN NULL ELSE round(p_cash_counted - cash, 2) END, p_actor,
          (t ->> 'bar_total')::numeric, (t ->> 'kitchen_total')::numeric, (t ->> 'kitchen_unserved')::int)
  RETURNING * INTO r;
  PERFORM set_config('app.eod_internal', '1', true);
  UPDATE public.restaurant_orders SET carried_over = public.order_is_open(status, payment_status, payment_method)
   WHERE business_date = p_date AND server_id = p_server AND status <> 'cancelled'
     AND carried_over IS DISTINCT FROM public.order_is_open(status, payment_status, payment_method);
  PERFORM set_config('app.eod_internal', '', true);
  INSERT INTO public.day_close_log (business_date, server_id, action, actor)
  VALUES (p_date, p_server, CASE WHEN p_type = 'auto' THEN 'auto_close' ELSE 'close' END, p_actor);
  RETURN r;
END $$;
REVOKE ALL ON FUNCTION public.waiter_close_internal(date, uuid, text, uuid, numeric) FROM PUBLIC, anon, authenticated;

-- One-off tidy: orders already settled (paid and completed) that still carry the tag.
DO $$
BEGIN
  PERFORM set_config('app.eod_internal', '1', true);
  UPDATE public.restaurant_orders SET carried_over = false
   WHERE carried_over AND NOT public.order_is_open(status, payment_status, payment_method);
  PERFORM set_config('app.eod_internal', '', true);
END $$;
