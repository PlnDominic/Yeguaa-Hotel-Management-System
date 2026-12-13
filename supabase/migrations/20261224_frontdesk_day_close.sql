-- Front desk End of Day, built the same way as the bar's (20261126_end_of_day.sql).
--   * Each receptionist closes ONLY their own day: what they collected (rooms, deposits, services), their check-ins and check-outs.
--   * Business day = Ghana calendar day (Africa/Accra). It closes at 12:00 AM: close_overdue_frontdesk_days() closes every earlier
--     day for everybody; pg_cron runs it when available and the app runs it whenever someone opens the End of Day tab.
--   * Cash in hand is optional; over / short is recorded (the accountant's Cash-up page remains the route to the ledger).
--   * Once a receptionist has closed, no more payments can be recorded under their name that day. Only a manager can reopen it,
--     with a reason, and every close and reopen is logged.
-- Replaces the first version of this feature (frontdesk_day_closes / frontdesk_end_of_day), which is removed here.
DROP FUNCTION IF EXISTS public.frontdesk_end_of_day(NUMERIC, NUMERIC, NUMERIC, TEXT);
DROP FUNCTION IF EXISTS public.frontdesk_day_snapshot();
DROP TABLE IF EXISTS public.frontdesk_day_closes;

CREATE TABLE IF NOT EXISTS public.frontdesk_closes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_date DATE NOT NULL,
  user_id UUID NOT NULL,
  user_name TEXT,
  close_type TEXT NOT NULL CHECK (close_type IN ('manual', 'auto')),
  payments_count INTEGER NOT NULL DEFAULT 0,
  gross_total NUMERIC(14, 2) NOT NULL DEFAULT 0,
  by_method JSONB NOT NULL DEFAULT '{}'::jsonb,
  by_dept JSONB NOT NULL DEFAULT '{}'::jsonb,
  check_ins INTEGER NOT NULL DEFAULT 0,
  check_outs INTEGER NOT NULL DEFAULT 0,
  departures_due INTEGER NOT NULL DEFAULT 0,   -- guests still in house past their check-out date: carried to tomorrow
  cash_counted NUMERIC(14, 2),
  over_short NUMERIC(14, 2),
  notes TEXT,
  closed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_date, user_id)
);
CREATE TABLE IF NOT EXISTS public.frontdesk_close_log (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  business_date DATE NOT NULL,
  user_id UUID,
  action TEXT NOT NULL CHECK (action IN ('close', 'auto_close', 'reopen')),
  reason TEXT,
  actor UUID,
  at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.frontdesk_closes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.frontdesk_close_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS frontdesk_closes_read ON public.frontdesk_closes;
CREATE POLICY frontdesk_closes_read ON public.frontdesk_closes FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.app_is_manager() OR public.app_role() = 'accountant');
DROP POLICY IF EXISTS frontdesk_close_log_read ON public.frontdesk_close_log;
CREATE POLICY frontdesk_close_log_read ON public.frontdesk_close_log FOR SELECT TO authenticated
  USING (public.app_is_manager() OR public.app_role() = 'accountant');
REVOKE ALL ON public.frontdesk_closes, public.frontdesk_close_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.frontdesk_closes, public.frontdesk_close_log TO authenticated;

-- One receptionist's figures for one day.
CREATE OR REPLACE FUNCTION public.frontdesk_totals(p_date DATE, p_user UUID) RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH p AS (
    SELECT * FROM public.payments WHERE received_by = p_user AND business_date = p_date AND department IN ('rooms', 'deposit', 'services')
  ), m AS (SELECT method, sum(amount) AS amount FROM p GROUP BY method), d AS (SELECT department, sum(amount) AS amount FROM p GROUP BY department)
  SELECT jsonb_build_object(
    'payments_count', (SELECT count(*) FROM p),
    'gross_total', coalesce((SELECT sum(amount) FROM p), 0),
    'by_method', coalesce((SELECT jsonb_object_agg(method, round(amount, 2)) FROM m), '{}'::jsonb),
    'by_dept', coalesce((SELECT jsonb_object_agg(department, round(amount, 2)) FROM d), '{}'::jsonb),
    'check_ins', (SELECT count(*) FROM public.checkin_records WHERE checked_in_by = p_user AND public.app_business_date(created_at) = p_date),
    'check_outs', (SELECT count(*) FROM public.checkout_settlements WHERE settled_by = p_user AND public.app_business_date(created_at) = p_date),
    'departures_due', (SELECT count(*) FROM public.reservations WHERE check_out_date::DATE <= p_date AND status = 'Checked In')
  );
$$;
REVOKE ALL ON FUNCTION public.frontdesk_totals(DATE, UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.frontdesk_name_of(p_user UUID) RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(nullif(btrim(full_name), ''), (SELECT email FROM auth.users u WHERE u.id = p_user)) FROM public.user_profiles WHERE user_id = p_user
$$;
REVOKE ALL ON FUNCTION public.frontdesk_name_of(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.frontdesk_my_day() RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE uid UUID := auth.uid(); d DATE := public.app_business_date();
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  RETURN public.frontdesk_totals(d, uid) || jsonb_build_object(
    'business_date', d, 'user_id', uid, 'user_name', public.frontdesk_name_of(uid),
    'closed', EXISTS (SELECT 1 FROM public.frontdesk_closes WHERE business_date = d AND user_id = uid),
    'in_house', (SELECT count(*) FROM public.rooms WHERE status = 'Occupied'),
    'arrivals_pending', (SELECT count(*) FROM public.reservations WHERE check_in_date::DATE = d AND status IN ('Reserved', 'Confirmed')));
END $$;
REVOKE ALL ON FUNCTION public.frontdesk_my_day() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.frontdesk_my_day() TO authenticated;

CREATE OR REPLACE FUNCTION public.close_my_frontdesk_day(p_cash_counted NUMERIC DEFAULT NULL, p_notes TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE uid UUID := auth.uid(); d DATE := public.app_business_date(); t JSONB; cash NUMERIC; os NUMERIC; who TEXT; note TEXT := nullif(btrim(p_notes), '');
BEGIN
  IF uid IS NULL OR NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  IF p_cash_counted IS NOT NULL AND p_cash_counted < 0 THEN RAISE EXCEPTION 'Cash in hand cannot be negative' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.frontdesk_closes WHERE business_date = d AND user_id = uid) THEN RAISE EXCEPTION 'Your day is already closed' USING ERRCODE = '22023'; END IF;
  t := public.frontdesk_totals(d, uid);
  cash := coalesce((t->'by_method'->>'cash')::NUMERIC, 0);
  os := CASE WHEN p_cash_counted IS NULL THEN NULL ELSE round(p_cash_counted - cash, 2) END;
  who := public.frontdesk_name_of(uid);
  INSERT INTO public.frontdesk_closes (business_date, user_id, user_name, close_type, payments_count, gross_total, by_method, by_dept, check_ins, check_outs, departures_due, cash_counted, over_short, notes)
  VALUES (d, uid, who, 'manual', (t->>'payments_count')::INT, (t->>'gross_total')::NUMERIC, t->'by_method', t->'by_dept', (t->>'check_ins')::INT, (t->>'check_outs')::INT,
          (t->>'departures_due')::INT, p_cash_counted, os, note);
  INSERT INTO public.frontdesk_close_log (business_date, user_id, action, actor) VALUES (d, uid, 'close', uid);
  IF coalesce(os, 0) <> 0 OR note IS NOT NULL THEN
    INSERT INTO public.notifications (user_id, title, body, type, data, url)
    SELECT up.user_id, 'Front desk end of day',
      who || ' closed ' || d || '. Collected GHS ' || (t->>'gross_total')
        || CASE WHEN os IS NULL OR os = 0 THEN '' WHEN os < 0 THEN ' - cash SHORT GHS ' || (-os) ELSE ' - cash OVER GHS ' || os END
        || coalesce('. Handover: ' || note, ''),
      CASE WHEN coalesce(os, 0) = 0 THEN 'info' ELSE 'warning' END, '{}'::jsonb, '/reservations'
    FROM public.user_profiles up WHERE up.role IN ('admin', 'administrator', 'manager');
  END IF;
  RETURN jsonb_build_object('business_date', d, 'over_short', os, 'gross_total', t->'gross_total');
END $$;
REVOKE ALL ON FUNCTION public.close_my_frontdesk_day(NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_my_frontdesk_day(NUMERIC, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.reopen_frontdesk_day(p_date DATE, p_user UUID, p_reason TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can reopen a day' USING ERRCODE = '42501'; END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 3 THEN RAISE EXCEPTION 'Give a reason' USING ERRCODE = '22023'; END IF;
  DELETE FROM public.frontdesk_closes WHERE business_date = p_date AND user_id = p_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'That day is not closed' USING ERRCODE = '22023'; END IF;
  INSERT INTO public.frontdesk_close_log (business_date, user_id, action, reason, actor) VALUES (p_date, p_user, 'reopen', btrim(p_reason), auth.uid());
END $$;
REVOKE ALL ON FUNCTION public.reopen_frontdesk_day(DATE, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reopen_frontdesk_day(DATE, UUID, TEXT) TO authenticated;

-- Midnight is a hard cut: every earlier day (last 14) is closed for each receptionist who worked it. A day a manager reopened is left alone.
CREATE OR REPLACE FUNCTION public.close_overdue_frontdesk_days() RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r RECORD; t JSONB; n INTEGER := 0;
BEGIN
  FOR r IN
    SELECT d.business_date, d.user_id FROM (
      SELECT business_date, received_by AS user_id FROM public.payments
        WHERE received_by IS NOT NULL AND department IN ('rooms', 'deposit', 'services') AND business_date < public.app_business_date() AND business_date >= public.app_business_date() - 14
      UNION
      SELECT public.app_business_date(created_at), checked_in_by FROM public.checkin_records
        WHERE checked_in_by IS NOT NULL AND public.app_business_date(created_at) < public.app_business_date() AND created_at > now() - interval '15 days'
    ) d
    WHERE NOT EXISTS (SELECT 1 FROM public.frontdesk_closes c WHERE c.business_date = d.business_date AND c.user_id = d.user_id)
      AND NOT EXISTS (SELECT 1 FROM public.frontdesk_close_log l WHERE l.business_date = d.business_date AND l.user_id = d.user_id AND l.action = 'reopen')
  LOOP
    t := public.frontdesk_totals(r.business_date, r.user_id);
    INSERT INTO public.frontdesk_closes (business_date, user_id, user_name, close_type, payments_count, gross_total, by_method, by_dept, check_ins, check_outs, departures_due)
    VALUES (r.business_date, r.user_id, public.frontdesk_name_of(r.user_id), 'auto', (t->>'payments_count')::INT, (t->>'gross_total')::NUMERIC, t->'by_method', t->'by_dept',
            (t->>'check_ins')::INT, (t->>'check_outs')::INT, (t->>'departures_due')::INT)
    ON CONFLICT DO NOTHING;
    INSERT INTO public.frontdesk_close_log (business_date, user_id, action) VALUES (r.business_date, r.user_id, 'auto_close');
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.close_overdue_frontdesk_days() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_overdue_frontdesk_days() TO authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('frontdesk-end-of-day', '1 0 * * *', 'SELECT public.close_overdue_frontdesk_days()');
  END IF;
EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'pg_cron schedule skipped: %', SQLERRM;
END $$;

-- What was collected on a day: your own, or anyone's for a manager / accountant.
CREATE OR REPLACE FUNCTION public.frontdesk_day_payments(p_date DATE, p_user UUID DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE who UUID := coalesce(p_user, auth.uid());
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF who <> auth.uid() AND NOT (public.app_is_manager() OR public.app_role() = 'accountant') THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('at', paid_at, 'department', department, 'method', method, 'amount', amount, 'payer', payer, 'reference', reference) ORDER BY paid_at)
    FROM public.payments WHERE received_by = who AND business_date = p_date AND department IN ('rooms', 'deposit', 'services')), '[]'::jsonb);
END $$;
REVOKE ALL ON FUNCTION public.frontdesk_day_payments(DATE, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.frontdesk_day_payments(DATE, UUID) TO authenticated;

-- A receptionist who has closed cannot record more payments that day.
CREATE OR REPLACE FUNCTION public.payments_frontdesk_closed_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.received_by IS NOT NULL AND NEW.department IN ('rooms', 'deposit', 'services')
     AND EXISTS (SELECT 1 FROM public.frontdesk_closes WHERE business_date = NEW.business_date AND user_id = NEW.received_by) THEN
    RAISE EXCEPTION 'Your front desk day is closed - no more payments can be recorded for % until a manager reopens it', NEW.business_date USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS payments_frontdesk_closed ON public.payments;
CREATE TRIGGER payments_frontdesk_closed BEFORE INSERT ON public.payments FOR EACH ROW EXECUTE FUNCTION public.payments_frontdesk_closed_guard();

NOTIFY pgrst, 'reload schema';
