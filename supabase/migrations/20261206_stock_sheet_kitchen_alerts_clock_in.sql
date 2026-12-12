-- =====================================================================================
-- 1. Clock-in fix: a signed-in staff member with no staff record gets one made for them by the server
--    (the old screen inserted into the staff table directly, which only managers may do).
-- 2. End of Day stock sheet for a bar/store location: opening stock, received, sold, transferred out,
--    remaining (system) and the physical count with its variance.
-- 3. Kitchen alerts: a new kitchen order notifies the kitchen; a ticket marked ready notifies the waiter who took the order.
-- Safe to run more than once. Needs 20261130 (kitchen) and the notifications table.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- 1. My staff record
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.my_staff_profile() RETURNS public.staff
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE me uuid := auth.uid(); s public.staff; p public.user_profiles; em text; fn text; ln text;
BEGIN
  IF me IS NULL OR NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  SELECT * INTO s FROM public.staff WHERE user_id = me ORDER BY created_at LIMIT 1;
  IF FOUND THEN RETURN s; END IF;
  SELECT email INTO em FROM auth.users WHERE id = me;
  SELECT * INTO p FROM public.user_profiles WHERE user_id = me;
  -- a record made by HR with the same email and not yet linked to a login
  UPDATE public.staff SET user_id = me WHERE user_id IS NULL AND em IS NOT NULL AND lower(email) = lower(em) RETURNING * INTO s;
  IF FOUND THEN RETURN s; END IF;
  IF em IS NOT NULL AND EXISTS (SELECT 1 FROM public.staff WHERE lower(email) = lower(em)) THEN
    RAISE EXCEPTION 'Your email is already on another staff record. Ask HR to link it to your login.' USING ERRCODE = '23505';
  END IF;
  fn := coalesce(nullif(split_part(btrim(coalesce(p.full_name, '')), ' ', 1), ''), 'Staff');
  ln := btrim(substr(btrim(coalesce(p.full_name, '')), length(split_part(btrim(coalesce(p.full_name, '')), ' ', 1)) + 1));
  INSERT INTO public.staff (user_id, first_name, last_name, email, position, department, status, hire_date)
  VALUES (me, fn, ln, coalesce(em, me::text || '@staff.local'), coalesce(nullif(p.position, ''), 'Staff'), coalesce(nullif(p.department, ''), 'General'), 'Active', current_date)
  RETURNING * INTO s;
  RETURN s;
END $$;
REVOKE ALL ON FUNCTION public.my_staff_profile() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_staff_profile() TO authenticated;

-- ---------------------------------------------------------------------------
-- 2. End of Day stock sheet (per stock location, e.g. a bar)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.day_stock_counts (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_date    DATE NOT NULL,
  department       TEXT NOT NULL,
  item_id          UUID NOT NULL REFERENCES public.inventory_items(id),
  system_remaining NUMERIC(12,2) NOT NULL,      -- what the books said was left when it was counted
  counted          NUMERIC(12,2) NOT NULL CHECK (counted >= 0),
  variance         NUMERIC(12,2) NOT NULL,      -- counted minus system_remaining; negative is a shortage
  note             TEXT,
  counted_by       UUID NOT NULL DEFAULT auth.uid(),
  counted_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS day_stock_counts_lookup ON public.day_stock_counts (business_date, department, item_id, counted_at DESC);
ALTER TABLE public.day_stock_counts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.day_stock_counts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.day_stock_counts TO authenticated;
DROP POLICY IF EXISTS day_stock_counts_read ON public.day_stock_counts;
CREATE POLICY day_stock_counts_read ON public.day_stock_counts FOR SELECT TO authenticated USING (public.app_is_active_staff());
DROP TRIGGER IF EXISTS day_stock_counts_immutable ON public.day_stock_counts;
CREATE TRIGGER day_stock_counts_immutable BEFORE UPDATE OR DELETE ON public.day_stock_counts FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

-- The stock locations that hold stock (bars, supermarket, housekeeping...).
CREATE OR REPLACE FUNCTION public.stock_locations() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE WHEN public.app_is_active_staff() THEN coalesce(array_agg(DISTINCT department_name ORDER BY department_name), '{}') END FROM public.department_stock;
$$;

-- One row per item for a location and business day. Opening and remaining are worked back from today's stock
-- using the movements recorded (sales, transfers in and out), so past days are shown as they stood.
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
  ORDER BY b.name;
$$;
REVOKE ALL ON FUNCTION public.stock_day_rows(date, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.stock_day_sheet(p_date date, p_department text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF p_department IS NULL OR btrim(p_department) = '' THEN RAISE EXCEPTION 'Choose a stock location' USING ERRCODE = '22023'; END IF;
  RETURN jsonb_build_object('date', p_date, 'department', p_department, 'rows', coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'item_id', r.item_id, 'name', r.item_name, 'unit', r.unit, 'unit_cost', r.unit_cost, 'opening', r.opening, 'received', r.received,
      'sold', r.sold, 'transferred_out', r.transferred_out, 'remaining', r.remaining, 'counted', r.counted, 'variance', r.variance,
      'variance_value', CASE WHEN r.variance IS NULL THEN NULL ELSE round(r.variance * coalesce(r.unit_cost, 0), 2) END,
      'counted_at', r.counted_at, 'counted_by_name', public.waiter_name_of(r.counted_by)) ORDER BY r.item_name)
    FROM public.stock_day_rows(p_date, p_department) r), '[]'::jsonb));
END $$;

-- Record the physical count at the end of the day. p_counts: [{"item_id": "...", "counted": 12, "note": "..."}].
CREATE OR REPLACE FUNCTION public.record_day_stock_count(p_date date, p_department text, p_counts jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c jsonb; r record; cid uuid; today date := (now() AT TIME ZONE 'Africa/Accra')::date; saved integer := 0; short integer := 0; cnt numeric;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF p_date IS NULL OR p_date > today THEN RAISE EXCEPTION 'Choose today or an earlier day' USING ERRCODE = '22023'; END IF;
  IF p_date < today - 1 AND NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can count for an earlier day' USING ERRCODE = '42501'; END IF;
  IF jsonb_typeof(p_counts) <> 'array' OR jsonb_array_length(p_counts) = 0 THEN RAISE EXCEPTION 'Enter at least one count' USING ERRCODE = '22023'; END IF;
  FOR c IN SELECT * FROM jsonb_array_elements(p_counts) LOOP
    cnt := (c ->> 'counted')::numeric;
    IF cnt IS NULL OR cnt < 0 OR cnt <> round(cnt, 2) THEN RAISE EXCEPTION 'Counts must be zero or more' USING ERRCODE = '22023'; END IF;
    SELECT * INTO r FROM public.stock_day_rows(p_date, p_department) x WHERE x.item_id = (c ->> 'item_id')::uuid;
    IF NOT FOUND THEN RAISE EXCEPTION 'That item is not stocked at %', p_department USING ERRCODE = '22023'; END IF;
    INSERT INTO public.day_stock_counts (business_date, department, item_id, system_remaining, counted, variance, note, counted_by)
    VALUES (p_date, p_department, r.item_id, r.remaining, cnt, round(cnt - r.remaining, 2), nullif(btrim(c ->> 'note'), ''), auth.uid()) RETURNING id INTO cid;
    saved := saved + 1;
    IF cnt < r.remaining THEN
      short := short + 1;
      INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
      VALUES ('day_stock:' || cid, 'stock_shortage', 'high', 'day_stock_counts', cid::text, auth.uid(), round(cnt - r.remaining, 2),
              format('%s at %s on %s: counted %s but the books show %s left (short %s)', r.item_name, p_department, p_date, cnt, r.remaining, round(r.remaining - cnt, 2)))
      ON CONFLICT (flag_key) DO NOTHING;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('saved', saved, 'shortages', short);
END $$;
GRANT EXECUTE ON FUNCTION public.stock_locations(), public.stock_day_sheet(date, text), public.record_day_stock_count(date, text, jsonb) TO authenticated;

-- ---------------------------------------------------------------------------
-- 3. Kitchen alerts
-- ---------------------------------------------------------------------------
-- Add (or extend, if one for this order was sent in the last half minute) a notification for each recipient.
CREATE OR REPLACE FUNCTION public.kitchen_alert(p_users uuid[], p_kind text, p_order uuid, p_title text, p_line text, p_type text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE u uuid; n public.notifications;
BEGIN
  FOREACH u IN ARRAY coalesce(p_users, '{}') LOOP
    SELECT * INTO n FROM public.notifications
     WHERE user_id = u AND data ->> 'kind' = p_kind AND data ->> 'order_id' = p_order::text AND created_at > now() - interval '30 seconds'
     ORDER BY created_at DESC LIMIT 1;
    IF FOUND THEN
      UPDATE public.notifications SET body = body || E'\n' || p_line WHERE id = n.id;
    ELSE
      INSERT INTO public.notifications (user_id, title, body, type, data, url)
      VALUES (u, p_title, p_line, p_type, jsonb_build_object('kind', p_kind, 'order_id', p_order), '/restaurant');
    END IF;
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION public.kitchen_alert(uuid[], text, uuid, text, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.order_place_text(o public.restaurant_orders) RETURNS text
LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT CASE WHEN o.room_number IS NOT NULL THEN 'Room ' || o.room_number
              WHEN o.table_number IS NOT NULL THEN 'Table ' || o.table_number
              ELSE initcap(replace(coalesce(o.order_type, 'order'), '-', ' ')) END;
$$;

-- A kitchen item is ordered: tell the kitchen straight away.
CREATE OR REPLACE FUNCTION public.kitchen_notify_new() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o public.restaurant_orders; mi public.restaurant_menu_items; users uuid[]; who text;
BEGIN
  SELECT * INTO mi FROM public.restaurant_menu_items WHERE id = NEW.menu_item_id;
  IF mi.station IS DISTINCT FROM 'kitchen' THEN RETURN NEW; END IF;
  SELECT * INTO o FROM public.restaurant_orders WHERE id = NEW.order_id;
  who := coalesce(o.server_name, public.waiter_name_of(o.server_id), 'a waiter');
  SELECT array_agg(user_id) INTO users FROM public.user_profiles
   WHERE (role IN ('chef', 'cook', 'kitchen', 'kitchen_staff', 'fb_manager') OR lower(coalesce(department, '')) LIKE '%kitchen%')
     AND user_id IS DISTINCT FROM auth.uid();
  PERFORM public.kitchen_alert(users, 'kitchen_new', NEW.order_id, 'New kitchen order',
    format('%s× %s · %s · from %s%s', NEW.quantity, mi.name, public.order_place_text(o), who,
           CASE WHEN nullif(btrim(coalesce(NEW.special_instructions, '')), '') IS NOT NULL THEN ' (' || btrim(NEW.special_instructions) || ')' ELSE '' END), 'warning');
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS kitchen_notify_new_trg ON public.restaurant_order_items;
CREATE TRIGGER kitchen_notify_new_trg AFTER INSERT ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.kitchen_notify_new();

-- A ticket is marked ready: tell the waiter who took the order (or the food and beverage team if the order has no waiter).
CREATE OR REPLACE FUNCTION public.kitchen_notify_ready() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o public.restaurant_orders; mi public.restaurant_menu_items; users uuid[];
BEGIN
  IF NEW.status IS DISTINCT FROM 'ready' OR OLD.status IS NOT DISTINCT FROM 'ready' THEN RETURN NEW; END IF;
  SELECT * INTO mi FROM public.restaurant_menu_items WHERE id = NEW.menu_item_id;
  IF mi.station IS DISTINCT FROM 'kitchen' THEN RETURN NEW; END IF;
  SELECT * INTO o FROM public.restaurant_orders WHERE id = NEW.order_id;
  IF o.server_id IS NOT NULL THEN users := ARRAY[o.server_id];
  ELSE
    SELECT array_agg(user_id) INTO users FROM public.user_profiles
     WHERE role IN ('fb_manager', 'waiter', 'waitress') OR lower(coalesce(department, '')) ~ '(food|beverage|restaurant|bar)';
  END IF;
  PERFORM public.kitchen_alert(users, 'kitchen_ready', NEW.order_id, 'Order ready for pickup',
    format('%s× %s ready · %s', NEW.quantity, mi.name, public.order_place_text(o)), 'success');
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS kitchen_notify_ready_trg ON public.restaurant_order_items;
CREATE TRIGGER kitchen_notify_ready_trg AFTER UPDATE OF status ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.kitchen_notify_ready();

-- The kitchen board also shows the table.
CREATE OR REPLACE FUNCTION public.kitchen_queue() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_page_allows('bar', 'view') THEN RAISE EXCEPTION 'No access to the kitchen' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'item_id', i.id, 'order_id', o.id, 'order_ref', upper(left(o.id::text, 8)), 'name', mi.name, 'quantity', i.quantity,
      'note', nullif(concat_ws(' / ', i.special_instructions, o.special_instructions), ''),
      'status', i.status, 'waiter_id', o.server_id, 'waiter_name', coalesce(o.server_name, public.waiter_name_of(o.server_id)),
      'room_number', o.room_number, 'table_number', o.table_number, 'order_type', o.order_type, 'ordered_at', i.created_at, 'started_at', i.started_at, 'ready_at', i.ready_at,
      'prepared_by_name', i.prepared_by_name, 'minutes_waiting', round(extract(epoch FROM now() - i.created_at) / 60)
    ) ORDER BY i.created_at)
    FROM public.restaurant_order_items i
    JOIN public.restaurant_orders o ON o.id = i.order_id
    JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
    WHERE mi.station = 'kitchen' AND i.status IN ('pending', 'preparing', 'ready') AND o.status <> 'cancelled'
      AND i.created_at > now() - interval '2 days'), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION public.kitchen_queue() TO authenticated;

-- Live updates for the notification bell and the kitchen board.
DO $$
DECLARE t text;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime' AND NOT puballtables) THEN
    FOREACH t IN ARRAY ARRAY['notifications', 'restaurant_order_items'] LOOP
      IF to_regclass('public.' || t) IS NOT NULL
         AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t) THEN
        EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
      END IF;
    END LOOP;
  END IF;
END $$;
