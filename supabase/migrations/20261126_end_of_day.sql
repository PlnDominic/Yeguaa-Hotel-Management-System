-- Bar End of Day and waiter names.
--
--   * Every restaurant/bar order records WHO sold it: server_id (forced to the signed-in user for non-managers) and server_name.
--   * Business day = Ghana calendar day (Africa/Accra, UTC+0, no daylight saving). It closes at 12:00 AM.
--   * A waiter closes ONLY their own sales (close_my_day). Midnight is a hard cut: close_overdue_days() closes every earlier
--     day for everybody; it is run by pg_cron when available and also by the app whenever someone opens the bar.
--   * Orders still open at the cut (not served/paid) are flagged carried_over and stay editable; everything else on a closed
--     day is locked. Only a manager can reopen a day (reopen_day), and every close and reopen is written to day_close_log.
--   * A waiter who has closed cannot ring up new sales that day.

ALTER TABLE public.restaurant_orders
  ADD COLUMN IF NOT EXISTS server_name   TEXT,
  ADD COLUMN IF NOT EXISTS business_date DATE,
  ADD COLUMN IF NOT EXISTS carried_over  BOOLEAN NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION public.app_business_date(ts timestamptz DEFAULT now()) RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (ts AT TIME ZONE 'Africa/Accra')::date $$;

UPDATE public.restaurant_orders SET business_date = public.app_business_date(created_at) WHERE business_date IS NULL;
UPDATE public.restaurant_orders o SET server_name = p.full_name
  FROM public.user_profiles p WHERE p.user_id = o.server_id AND o.server_name IS NULL;
CREATE INDEX IF NOT EXISTS restaurant_orders_day_server_idx ON public.restaurant_orders (business_date, server_id);

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.waiter_day_closes (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_date DATE NOT NULL,
  server_id     UUID NOT NULL,
  server_name   TEXT,
  close_type    TEXT NOT NULL CHECK (close_type IN ('manual', 'auto')),
  orders_count  INTEGER NOT NULL DEFAULT 0,
  gross_total   NUMERIC(12,2) NOT NULL DEFAULT 0,
  by_method     JSONB NOT NULL DEFAULT '{}'::jsonb,   -- {"cash": 120.00, "card": 40.00, "room_charge": 15.00}
  open_orders   INTEGER NOT NULL DEFAULT 0,           -- carried over to the next day
  open_amount   NUMERIC(12,2) NOT NULL DEFAULT 0,
  cash_counted  NUMERIC(12,2),                        -- what the waiter handed in (optional)
  over_short    NUMERIC(12,2),                        -- cash_counted - cash sales; negative = short
  closed_by     UUID,
  closed_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_date, server_id)
);

CREATE TABLE IF NOT EXISTS public.business_days (
  business_date DATE PRIMARY KEY,
  close_type    TEXT NOT NULL CHECK (close_type IN ('manual', 'auto')),
  closed_by     UUID,
  closed_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.day_close_log (
  id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  business_date DATE NOT NULL,
  server_id     UUID,                                  -- null = the whole business day
  action        TEXT NOT NULL CHECK (action IN ('close', 'auto_close', 'reopen')),
  reason        TEXT,
  actor         UUID,
  at            TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.waiter_day_closes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.business_days     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.day_close_log     ENABLE ROW LEVEL SECURITY;

-- Everything is written through the functions below; the app only reads.
DROP POLICY IF EXISTS waiter_closes_read ON public.waiter_day_closes;
CREATE POLICY waiter_closes_read ON public.waiter_day_closes FOR SELECT TO authenticated
  USING (server_id = auth.uid() OR public.app_is_manager() OR public.app_role() IN ('fb_manager', 'accountant'));
DROP POLICY IF EXISTS business_days_read ON public.business_days;
CREATE POLICY business_days_read ON public.business_days FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS close_log_read ON public.day_close_log;
CREATE POLICY close_log_read ON public.day_close_log FOR SELECT TO authenticated
  USING (public.app_is_manager() OR public.app_role() IN ('fb_manager', 'accountant'));
REVOKE INSERT, UPDATE, DELETE ON public.waiter_day_closes, public.business_days, public.day_close_log FROM anon, authenticated;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
-- An order is "open" while it still needs work: not finished, or finished but not yet paid (a room charge settles at checkout).
CREATE OR REPLACE FUNCTION public.order_is_open(status TEXT, payment_status TEXT, payment_method TEXT) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
  SELECT coalesce(status, '') NOT IN ('completed', 'cancelled')
      OR (coalesce(status, '') <> 'cancelled' AND coalesce(payment_status, 'unpaid') = 'unpaid' AND coalesce(payment_method, '') <> 'room_charge')
$$;

CREATE OR REPLACE FUNCTION public.day_is_closed(p_date date, p_server uuid DEFAULT NULL) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM public.business_days WHERE business_date = p_date)
      OR (p_server IS NOT NULL AND EXISTS (SELECT 1 FROM public.waiter_day_closes WHERE business_date = p_date AND server_id = p_server));
$$;

-- Totals for one waiter and day, as JSON. Open orders are listed apart and are not part of the sales total.
CREATE OR REPLACE FUNCTION public.waiter_day_totals(p_date date, p_server uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH o AS (
    SELECT * FROM public.restaurant_orders
    WHERE business_date = p_date AND server_id = p_server AND status <> 'cancelled'
  ), m AS (
    SELECT coalesce(nullif(payment_method, ''), 'unknown') AS method, sum(total_amount) AS amount
    FROM o WHERE NOT public.order_is_open(status, payment_status, payment_method) GROUP BY 1
  )
  SELECT jsonb_build_object(
    'orders_count', (SELECT count(*) FROM o WHERE NOT public.order_is_open(status, payment_status, payment_method)),
    'gross_total',  coalesce((SELECT sum(amount) FROM m), 0),
    'by_method',    coalesce((SELECT jsonb_object_agg(method, round(amount, 2)) FROM m), '{}'::jsonb),
    'open_orders',  (SELECT count(*) FROM o WHERE public.order_is_open(status, payment_status, payment_method)),
    'open_amount',  coalesce((SELECT sum(total_amount) FROM o WHERE public.order_is_open(status, payment_status, payment_method)), 0)
  );
$$;

CREATE OR REPLACE FUNCTION public.waiter_name_of(p_user uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(nullif(trim(p.full_name), ''), (SELECT email FROM auth.users u WHERE u.id = p_user)) FROM (SELECT p_user) x
  LEFT JOIN public.user_profiles p ON p.user_id = x.p_user;
$$;

-- ---------------------------------------------------------------------------
-- Orders: stamp the waiter and the business date; refuse sales after the waiter or the day has closed; lock closed sales
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.restaurant_orders_waiter() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- A waiter's sales are theirs: only managers may record a sale under someone else's name.
    IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN NEW.server_id := auth.uid();
    ELSE NEW.server_id := coalesce(NEW.server_id, auth.uid());
    END IF;
    NEW.business_date := public.app_business_date();
    IF NEW.server_id IS NOT NULL AND (NEW.server_name IS NULL OR trim(NEW.server_name) = '') THEN
      NEW.server_name := public.waiter_name_of(NEW.server_id);
    END IF;
    IF public.day_is_closed(NEW.business_date, NEW.server_id) THEN
      RAISE EXCEPTION 'Your day is closed - no new sales can be added for % until a manager reopens it', NEW.business_date USING ERRCODE = '22023';
    END IF;
    RETURN NEW;
  END IF;

  -- UPDATE: waiter, date and carry flag are not editable by hand
  NEW.server_id := OLD.server_id; NEW.server_name := OLD.server_name; NEW.business_date := OLD.business_date;
  IF coalesce(current_setting('app.eod_internal', true), '') <> '1' THEN NEW.carried_over := OLD.carried_over; END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.restaurant_orders_lock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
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

DROP TRIGGER IF EXISTS restaurant_orders_waiter_trg ON public.restaurant_orders;
CREATE TRIGGER restaurant_orders_waiter_trg BEFORE INSERT OR UPDATE ON public.restaurant_orders
  FOR EACH ROW EXECUTE FUNCTION public.restaurant_orders_waiter();
DROP TRIGGER IF EXISTS restaurant_orders_lock_trg ON public.restaurant_orders;
CREATE TRIGGER restaurant_orders_lock_trg BEFORE UPDATE OR DELETE ON public.restaurant_orders
  FOR EACH ROW EXECUTE FUNCTION public.restaurant_orders_lock();

CREATE OR REPLACE FUNCTION public.restaurant_order_items_lock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o public.restaurant_orders;
BEGIN
  SELECT * INTO o FROM public.restaurant_orders WHERE id = CASE WHEN TG_OP = 'DELETE' THEN OLD.order_id ELSE NEW.order_id END;
  IF FOUND AND o.business_date IS NOT NULL AND public.day_is_closed(o.business_date, o.server_id)
     AND NOT public.order_is_open(o.status, o.payment_status, o.payment_method) THEN
    RAISE EXCEPTION 'This sale belongs to the closed day %. A manager must reopen the day first.', o.business_date USING ERRCODE = '22023';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

DROP TRIGGER IF EXISTS restaurant_order_items_lock_trg ON public.restaurant_order_items;
CREATE TRIGGER restaurant_order_items_lock_trg BEFORE UPDATE OR DELETE ON public.restaurant_order_items
  FOR EACH ROW EXECUTE FUNCTION public.restaurant_order_items_lock();

-- ---------------------------------------------------------------------------
-- Closing
-- ---------------------------------------------------------------------------
-- Writes one waiter's close row, flags their open orders as carried over, logs it. Internal.
CREATE OR REPLACE FUNCTION public.waiter_close_internal(p_date date, p_server uuid, p_type text, p_actor uuid, p_cash_counted numeric)
RETURNS public.waiter_day_closes LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE t jsonb; cash numeric; r public.waiter_day_closes;
BEGIN
  t := public.waiter_day_totals(p_date, p_server);
  cash := coalesce((t -> 'by_method' ->> 'cash')::numeric, 0);
  INSERT INTO public.waiter_day_closes (business_date, server_id, server_name, close_type, orders_count, gross_total, by_method,
                                        open_orders, open_amount, cash_counted, over_short, closed_by)
  VALUES (p_date, p_server, public.waiter_name_of(p_server), p_type, (t ->> 'orders_count')::int, (t ->> 'gross_total')::numeric,
          t -> 'by_method', (t ->> 'open_orders')::int, (t ->> 'open_amount')::numeric, p_cash_counted,
          CASE WHEN p_cash_counted IS NULL THEN NULL ELSE round(p_cash_counted - cash, 2) END, p_actor)
  RETURNING * INTO r;
  -- Open orders are never locked, so they can be flagged after the close row exists.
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

-- Preview of the waiter's own day (managers may look at anyone's).
CREATE OR REPLACE FUNCTION public.my_day_summary(p_server uuid DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE sid uuid := coalesce(p_server, auth.uid()); d date := public.app_business_date();
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF sid <> auth.uid() AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'You can only see your own sales' USING ERRCODE = '42501';
  END IF;
  RETURN public.waiter_day_totals(d, sid) || jsonb_build_object(
    'business_date', d, 'server_id', sid, 'server_name', public.waiter_name_of(sid), 'closed', public.day_is_closed(d, sid));
END $$;

-- A waiter's own manual close. Cannot touch anybody else's sales.
CREATE OR REPLACE FUNCTION public.close_my_day(p_cash_counted numeric DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE d date := public.app_business_date(); r public.waiter_day_closes;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF p_cash_counted IS NOT NULL AND p_cash_counted < 0 THEN RAISE EXCEPTION 'Cash counted cannot be negative' USING ERRCODE = '22023'; END IF;
  IF public.day_is_closed(d, auth.uid()) THEN RAISE EXCEPTION 'Your day is already closed' USING ERRCODE = '22023'; END IF;
  r := public.waiter_close_internal(d, auth.uid(), 'manual', auth.uid(), p_cash_counted);
  RETURN to_jsonb(r);
END $$;

-- The midnight cut for one earlier day: closes every waiter who sold that day and had not closed, then the day itself.
CREATE OR REPLACE FUNCTION public.close_business_day(p_date date) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s uuid; n integer := 0;
BEGIN
  IF p_date >= public.app_business_date() THEN RAISE EXCEPTION 'Only a finished day can be closed' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.business_days WHERE business_date = p_date) THEN RETURN 0; END IF;
  FOR s IN SELECT DISTINCT server_id FROM public.restaurant_orders
           WHERE business_date = p_date AND server_id IS NOT NULL
             AND NOT EXISTS (SELECT 1 FROM public.waiter_day_closes c WHERE c.business_date = p_date AND c.server_id = restaurant_orders.server_id)
  LOOP
    PERFORM public.waiter_close_internal(p_date, s, 'auto', NULL, NULL);
    n := n + 1;
  END LOOP;
  INSERT INTO public.business_days (business_date, close_type, closed_by) VALUES (p_date, 'auto', NULL) ON CONFLICT DO NOTHING;
  INSERT INTO public.day_close_log (business_date, server_id, action) VALUES (p_date, NULL, 'auto_close');
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.close_business_day(date) FROM PUBLIC, anon, authenticated;

-- Closes every finished day not closed yet, starting from the day this feature was installed. Safe for anyone to call:
-- it can only do what midnight does anyway. Run by pg_cron at 00:00 and by the app as a catch-up.
INSERT INTO public.hotel_settings (key, value) VALUES ('eod_start', to_jsonb(public.app_business_date()::text))
ON CONFLICT (key) DO NOTHING;

GRANT EXECUTE ON FUNCTION public.my_day_summary(uuid), public.close_my_day(numeric) TO authenticated;

-- Manager-only. Reopens one waiter's day (p_server given) or the whole business day (null), with a mandatory reason.
CREATE OR REPLACE FUNCTION public.reopen_day(p_date date, p_server uuid, p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can reopen a day' USING ERRCODE = '42501'; END IF;
  IF p_reason IS NULL OR length(trim(p_reason)) < 5 THEN RAISE EXCEPTION 'Give a reason for reopening' USING ERRCODE = '22023'; END IF;
  IF p_server IS NULL THEN
    DELETE FROM public.business_days WHERE business_date = p_date;
    DELETE FROM public.waiter_day_closes WHERE business_date = p_date;
  ELSE
    DELETE FROM public.waiter_day_closes WHERE business_date = p_date AND server_id = p_server;
    -- one waiter reopened: the day as a whole is open again too, or his sales would stay locked
    DELETE FROM public.business_days WHERE business_date = p_date;
  END IF;
  INSERT INTO public.day_close_log (business_date, server_id, action, reason, actor) VALUES (p_date, p_server, 'reopen', trim(p_reason), auth.uid());
END $$;
GRANT EXECUTE ON FUNCTION public.reopen_day(date, uuid, text) TO authenticated;

-- A reopened day stays open until a manager closes it again (close_day); the midnight sweep leaves it alone.
CREATE OR REPLACE FUNCTION public.close_overdue_days_guard(d date) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT NOT EXISTS (
    SELECT 1 FROM public.day_close_log r
    WHERE r.business_date = d AND r.action = 'reopen'
      AND NOT EXISTS (SELECT 1 FROM public.day_close_log c WHERE c.business_date = d AND c.server_id IS NULL AND c.action <> 'reopen' AND c.id > r.id));
$$;

CREATE OR REPLACE FUNCTION public.close_day(p_date date) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can close a past day' USING ERRCODE = '42501'; END IF;
  RETURN public.close_business_day(p_date);
END $$;
GRANT EXECUTE ON FUNCTION public.close_day(date) TO authenticated;

CREATE OR REPLACE FUNCTION public.close_overdue_days() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE start_d date; d date; n integer := 0;
BEGIN
  SELECT (value #>> '{}')::date INTO start_d FROM public.hotel_settings WHERE key = 'eod_start';
  start_d := coalesce(start_d, public.app_business_date());
  FOR d IN SELECT g::date FROM generate_series(start_d, public.app_business_date() - 1, interval '1 day') g
  LOOP
    IF NOT EXISTS (SELECT 1 FROM public.business_days WHERE business_date = d) AND public.close_overdue_days_guard(d) THEN
      PERFORM public.close_business_day(d);
      n := n + 1;
    END IF;
  END LOOP;
  RETURN n;
END $$;
GRANT EXECUTE ON FUNCTION public.close_overdue_days() TO authenticated;

-- Midnight, Ghana time (UTC+0 all year). Skipped quietly where pg_cron is not installed; the app's catch-up covers it.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('bar-end-of-day', '0 0 * * *', 'SELECT public.close_overdue_days()');
  END IF;
EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'pg_cron schedule skipped: %', SQLERRM;
END $$;
