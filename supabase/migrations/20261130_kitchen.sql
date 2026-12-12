-- =====================================================================================
-- Kitchen page and End of Day split by waiter for the bar and the kitchen.
--   * Each menu item has a station: 'bar' (served at once, as before) or 'kitchen' (goes to the kitchen queue).
--   * A kitchen item moves pending -> preparing -> ready -> delivered. Kitchen staff cook it (preparing, ready); the waiter who
--     took the order (or kitchen staff or a manager) marks it delivered. Status can only change through kitchen_advance().
--   * kitchen_queue(): the open tickets, with the waiter's name.
--   * waiter_day_totals / waiter_day_closes now split each waiter's sales into bar and kitchen and count kitchen items not yet served,
--     so the close shows both departments per waiter.
--   * kitchen_day_report(date): per waiter and per cook (items, value, minutes to prepare, unserved).
-- Safe to run more than once. Needs 20261126 (End of Day).
-- =====================================================================================

ALTER TABLE public.restaurant_menu_items ADD COLUMN IF NOT EXISTS station TEXT NOT NULL DEFAULT 'bar';
DO $$ BEGIN
  ALTER TABLE public.restaurant_menu_items ADD CONSTRAINT restaurant_menu_items_station_check CHECK (station IN ('bar', 'kitchen'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

ALTER TABLE public.restaurant_order_items
  ADD COLUMN IF NOT EXISTS started_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS ready_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS served_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS prepared_by UUID,
  ADD COLUMN IF NOT EXISTS prepared_by_name TEXT,
  ADD COLUMN IF NOT EXISTS served_by UUID;

ALTER TABLE public.waiter_day_closes
  ADD COLUMN IF NOT EXISTS bar_total NUMERIC(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS kitchen_total NUMERIC(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS kitchen_unserved INTEGER NOT NULL DEFAULT 0;

-- Who counts as kitchen staff: chefs and cooks, the F&B manager, the hotel's managers, or anyone in the Kitchen department.
CREATE OR REPLACE FUNCTION public.app_is_kitchen_staff() RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.app_is_manager()
      OR coalesce(public.app_role(), '') IN ('fb_manager', 'chef', 'cook', 'kitchen', 'kitchen_staff')
      OR coalesce(public.app_dept_key(), '') = 'kitchen';
$$;
GRANT EXECUTE ON FUNCTION public.app_is_kitchen_staff() TO authenticated;

-- A new order line: kitchen items wait in the queue; everything else is served at once.
CREATE OR REPLACE FUNCTION public.order_item_station() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE st TEXT;
BEGIN
  SELECT station INTO st FROM public.restaurant_menu_items WHERE id = NEW.menu_item_id;
  IF coalesce(st, 'bar') = 'kitchen' THEN
    NEW.status := 'pending'; NEW.started_at := NULL; NEW.ready_at := NULL; NEW.served_at := NULL;
  ELSE
    NEW.status := 'delivered'; NEW.served_at := now();
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS order_item_station_trg ON public.restaurant_order_items;
CREATE TRIGGER order_item_station_trg BEFORE INSERT ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.order_item_station();

-- Kitchen progress can only be written by kitchen_advance(). (Other changes to a line, e.g. quantity, are unaffected.)
CREATE OR REPLACE FUNCTION public.order_item_status_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user IN ('anon', 'authenticated') AND coalesce(current_setting('app.kitchen_fn', true), '') <> '1'
     AND (NEW.status IS DISTINCT FROM OLD.status OR NEW.started_at IS DISTINCT FROM OLD.started_at OR NEW.ready_at IS DISTINCT FROM OLD.ready_at
          OR NEW.served_at IS DISTINCT FROM OLD.served_at OR NEW.prepared_by IS DISTINCT FROM OLD.prepared_by OR NEW.served_by IS DISTINCT FROM OLD.served_by) THEN
    RAISE EXCEPTION 'Kitchen status is changed from the Kitchen page' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS order_item_status_guard_trg ON public.restaurant_order_items;
CREATE TRIGGER order_item_status_guard_trg BEFORE UPDATE ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.order_item_status_guard();

-- Closed sales stay locked, but the kitchen can still finish and serve a ticket that was sold before the waiter closed.
CREATE OR REPLACE FUNCTION public.restaurant_order_items_lock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o public.restaurant_orders;
BEGIN
  IF TG_OP = 'UPDATE' AND coalesce(current_setting('app.kitchen_fn', true), '') = '1' THEN RETURN NEW; END IF;
  SELECT * INTO o FROM public.restaurant_orders WHERE id = CASE WHEN TG_OP = 'DELETE' THEN OLD.order_id ELSE NEW.order_id END;
  IF FOUND AND o.business_date IS NOT NULL AND public.day_is_closed(o.business_date, o.server_id)
     AND NOT public.order_is_open(o.status, o.payment_status, o.payment_method) THEN
    RAISE EXCEPTION 'This sale belongs to the closed day %. A manager must reopen the day first.', o.business_date USING ERRCODE = '22023';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

-- The open tickets (not yet served), oldest first.
CREATE OR REPLACE FUNCTION public.kitchen_queue() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_page_allows('bar', 'view') THEN RAISE EXCEPTION 'No access to the kitchen' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'item_id', i.id, 'order_id', o.id, 'order_ref', upper(left(o.id::text, 8)), 'name', mi.name, 'quantity', i.quantity,
      'note', nullif(concat_ws(' / ', i.special_instructions, o.special_instructions), ''),
      'status', i.status, 'waiter_id', o.server_id, 'waiter_name', coalesce(o.server_name, public.waiter_name_of(o.server_id)),
      'room_number', o.room_number, 'order_type', o.order_type, 'ordered_at', i.created_at, 'started_at', i.started_at, 'ready_at', i.ready_at,
      'prepared_by_name', i.prepared_by_name, 'minutes_waiting', round(extract(epoch FROM now() - i.created_at) / 60)
    ) ORDER BY i.created_at)
    FROM public.restaurant_order_items i
    JOIN public.restaurant_orders o ON o.id = i.order_id
    JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
    WHERE mi.station = 'kitchen' AND i.status IN ('pending', 'preparing', 'ready') AND o.status <> 'cancelled'
      AND i.created_at > now() - interval '2 days'), '[]'::jsonb);
END $$;

-- pending -> preparing -> ready (kitchen staff); ready -> delivered (the waiter who took the order, or kitchen staff).
CREATE OR REPLACE FUNCTION public.kitchen_advance(p_item uuid, p_status text) RETURNS public.restaurant_order_items
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE i public.restaurant_order_items; o public.restaurant_orders; st TEXT; me uuid := auth.uid();
BEGIN
  IF me IS NULL OR NOT public.app_page_allows('bar', 'view') THEN RAISE EXCEPTION 'No access to the kitchen' USING ERRCODE = '42501'; END IF;
  SELECT * INTO i FROM public.restaurant_order_items WHERE id = p_item FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO o FROM public.restaurant_orders WHERE id = i.order_id;
  SELECT station INTO st FROM public.restaurant_menu_items WHERE id = i.menu_item_id;
  IF st <> 'kitchen' THEN RAISE EXCEPTION 'This is not a kitchen item' USING ERRCODE = '22023'; END IF;
  IF NOT ((i.status = 'pending' AND p_status = 'preparing') OR (i.status = 'preparing' AND p_status = 'ready') OR (i.status = 'ready' AND p_status = 'delivered')) THEN
    RAISE EXCEPTION 'A ticket cannot go from % to %', i.status, p_status USING ERRCODE = '22023';
  END IF;
  IF p_status IN ('preparing', 'ready') AND NOT public.app_is_kitchen_staff() THEN
    RAISE EXCEPTION 'Only kitchen staff prepare food' USING ERRCODE = '42501';
  END IF;
  IF p_status = 'delivered' AND NOT (public.app_is_kitchen_staff() OR o.server_id = me) THEN
    RAISE EXCEPTION 'Only the waiter who took the order or kitchen staff can mark it delivered' USING ERRCODE = '42501';
  END IF;
  PERFORM set_config('app.kitchen_fn', '1', true);
  UPDATE public.restaurant_order_items SET
    status = p_status,
    started_at = CASE WHEN p_status = 'preparing' THEN now() ELSE started_at END,
    prepared_by = CASE WHEN p_status = 'preparing' THEN me ELSE prepared_by END,
    prepared_by_name = CASE WHEN p_status = 'preparing' THEN public.waiter_name_of(me) ELSE prepared_by_name END,
    ready_at = CASE WHEN p_status = 'ready' THEN now() ELSE ready_at END,
    served_at = CASE WHEN p_status = 'delivered' THEN now() ELSE served_at END,
    served_by = CASE WHEN p_status = 'delivered' THEN me ELSE served_by END
  WHERE id = p_item RETURNING * INTO i;
  PERFORM set_config('app.kitchen_fn', '', true);
  RETURN i;
END $$;
GRANT EXECUTE ON FUNCTION public.kitchen_queue(), public.kitchen_advance(uuid, text) TO authenticated;

-- ---------------------------------------------------------------------------
-- End of Day: bar and kitchen figures for each waiter
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.waiter_day_totals(p_date date, p_server uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH o AS (
    SELECT * FROM public.restaurant_orders
    WHERE business_date = p_date AND server_id = p_server AND status <> 'cancelled'
  ), m AS (
    SELECT coalesce(nullif(payment_method, ''), 'unknown') AS method, sum(total_amount) AS amount
    FROM o WHERE NOT public.order_is_open(status, payment_status, payment_method) GROUP BY 1
  ), li AS (
    SELECT i.total_price, i.status, mi.station, public.order_is_open(o.status, o.payment_status, o.payment_method) AS is_open
    FROM o JOIN public.restaurant_order_items i ON i.order_id = o.id JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
  )
  SELECT jsonb_build_object(
    'orders_count', (SELECT count(*) FROM o WHERE NOT public.order_is_open(status, payment_status, payment_method)),
    'gross_total',  coalesce((SELECT sum(amount) FROM m), 0),
    'by_method',    coalesce((SELECT jsonb_object_agg(method, round(amount, 2)) FROM m), '{}'::jsonb),
    'open_orders',  (SELECT count(*) FROM o WHERE public.order_is_open(status, payment_status, payment_method)),
    'open_amount',  coalesce((SELECT sum(total_amount) FROM o WHERE public.order_is_open(status, payment_status, payment_method)), 0),
    'bar_total',     coalesce((SELECT sum(total_price) FROM li WHERE NOT is_open AND station <> 'kitchen'), 0),
    'kitchen_total', coalesce((SELECT sum(total_price) FROM li WHERE NOT is_open AND station = 'kitchen'), 0),
    'kitchen_unserved', (SELECT count(*) FROM li WHERE station = 'kitchen' AND status IN ('pending', 'preparing', 'ready'))
  );
$$;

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
  UPDATE public.restaurant_orders SET carried_over = true
   WHERE business_date = p_date AND server_id = p_server AND status <> 'cancelled'
     AND public.order_is_open(status, payment_status, payment_method);
  PERFORM set_config('app.eod_internal', '', true);
  INSERT INTO public.day_close_log (business_date, server_id, action, actor)
  VALUES (p_date, p_server, CASE WHEN p_type = 'auto' THEN 'auto_close' ELSE 'close' END, p_actor);
  RETURN r;
END $$;
REVOKE ALL ON FUNCTION public.waiter_close_internal(date, uuid, text, uuid, numeric) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Kitchen day report: per waiter and per cook
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.kitchen_day_report(p_date date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE d date := coalesce(p_date, public.app_business_date()); w jsonb; c jsonb; tot jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT (public.app_is_kitchen_staff() OR public.app_is_finance()) THEN
    RAISE EXCEPTION 'Only kitchen managers and finance can see the kitchen report' USING ERRCODE = '42501';
  END IF;
  SELECT coalesce(jsonb_agg(x ORDER BY x ->> 'waiter_name'), '[]'::jsonb) INTO w FROM (
    SELECT jsonb_build_object('waiter_id', o.server_id, 'waiter_name', coalesce(max(o.server_name), public.waiter_name_of(o.server_id)),
             'tickets', count(DISTINCT o.id), 'items', sum(i.quantity), 'value', round(sum(i.total_price), 2),
             'unserved', count(*) FILTER (WHERE i.status IN ('pending', 'preparing', 'ready')),
             'closed', public.day_is_closed(d, o.server_id)) AS x
    FROM public.restaurant_orders o JOIN public.restaurant_order_items i ON i.order_id = o.id
    JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
    WHERE o.business_date = d AND o.status <> 'cancelled' AND mi.station = 'kitchen' GROUP BY o.server_id) q;
  SELECT coalesce(jsonb_agg(x ORDER BY x ->> 'cook_name'), '[]'::jsonb) INTO c FROM (
    SELECT jsonb_build_object('cook_id', i.prepared_by, 'cook_name', max(i.prepared_by_name), 'items', sum(i.quantity),
             'avg_minutes_to_ready', round(avg(extract(epoch FROM i.ready_at - i.started_at) / 60)::numeric, 1)) AS x
    FROM public.restaurant_orders o JOIN public.restaurant_order_items i ON i.order_id = o.id
    WHERE o.business_date = d AND i.prepared_by IS NOT NULL GROUP BY i.prepared_by) q;
  SELECT jsonb_build_object('tickets', count(DISTINCT o.id), 'items', coalesce(sum(i.quantity), 0), 'value', coalesce(round(sum(i.total_price), 2), 0),
           'unserved', count(*) FILTER (WHERE i.status IN ('pending', 'preparing', 'ready'))) INTO tot
    FROM public.restaurant_orders o JOIN public.restaurant_order_items i ON i.order_id = o.id
    JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
    WHERE o.business_date = d AND o.status <> 'cancelled' AND mi.station = 'kitchen';
  RETURN jsonb_build_object('business_date', d, 'waiters', w, 'cooks', c, 'totals', tot);
END $$;
GRANT EXECUTE ON FUNCTION public.kitchen_day_report(date) TO authenticated;
