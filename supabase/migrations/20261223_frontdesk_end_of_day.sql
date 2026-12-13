-- Front desk End of Day.
-- The receptionist counts the cash, mobile money and card they hold (blind: the expected figures are only shown after submitting),
-- adds handover notes and closes the shift. What they collected since their previous close is compared with the count; a cash
-- difference is posted to the ledger (shortage 6090 / Cash 1000) exactly like a normal cash-up. Admins and managers are notified
-- with the figures and the handover. The business day is the Ghana day (it rolls over at 12:00 AM Africa/Accra).
CREATE TABLE IF NOT EXISTS public.frontdesk_day_closes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_date DATE NOT NULL,
  closed_by UUID NOT NULL DEFAULT auth.uid(),
  closed_by_name TEXT,
  from_at TIMESTAMPTZ NOT NULL,
  through_at TIMESTAMPTZ NOT NULL,
  expected_cash NUMERIC(14, 2) NOT NULL, counted_cash NUMERIC(14, 2) NOT NULL,
  expected_momo NUMERIC(14, 2) NOT NULL, counted_momo NUMERIC(14, 2) NOT NULL,
  expected_card NUMERIC(14, 2) NOT NULL, counted_card NUMERIC(14, 2) NOT NULL,
  variance NUMERIC(14, 2) NOT NULL,
  cash_variance NUMERIC(14, 2) NOT NULL,
  activity JSONB NOT NULL DEFAULT '{}',
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS frontdesk_day_closes_lookup ON public.frontdesk_day_closes (closed_by, through_at DESC);
ALTER TABLE public.frontdesk_day_closes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS frontdesk_day_closes_select ON public.frontdesk_day_closes;
CREATE POLICY frontdesk_day_closes_select ON public.frontdesk_day_closes FOR SELECT TO authenticated
  USING (closed_by = auth.uid() OR public.app_is_manager() OR public.app_role() = 'accountant');
REVOKE ALL ON public.frontdesk_day_closes FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.frontdesk_day_closes TO authenticated;
DROP TRIGGER IF EXISTS frontdesk_day_closes_immutable ON public.frontdesk_day_closes;
CREATE TRIGGER frontdesk_day_closes_immutable BEFORE UPDATE OR DELETE ON public.frontdesk_day_closes FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

-- Where the shift stands before closing. No expected cash is shown: the count is blind.
CREATE OR REPLACE FUNCTION public.frontdesk_day_snapshot() RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE uid UUID := auth.uid(); d DATE := public.app_business_date(); since TIMESTAMPTZ; last_close TIMESTAMPTZ;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  SELECT max(through_at) INTO last_close FROM public.frontdesk_day_closes WHERE closed_by = uid;
  since := coalesce(last_close, (d::TEXT || ' 00:00')::TIMESTAMP AT TIME ZONE 'Africa/Accra');
  RETURN jsonb_build_object(
    'business_date', d,
    'since', since,
    'last_close', last_close,
    'payments_count', (SELECT count(*) FROM public.payments WHERE received_by = uid AND department IN ('rooms', 'deposit', 'services') AND paid_at > since),
    'check_ins', (SELECT count(*) FROM public.checkin_records WHERE created_at > since),
    'check_outs', (SELECT count(*) FROM public.checkout_settlements WHERE created_at > since),
    'new_reservations', (SELECT count(*) FROM public.reservations WHERE created_at > since),
    'in_house', (SELECT count(*) FROM public.rooms WHERE status = 'Occupied'),
    'arrivals_pending', (SELECT count(*) FROM public.reservations WHERE check_in_date::DATE = d AND status IN ('Reserved', 'Confirmed')),
    'departures_due', (SELECT count(*) FROM public.reservations WHERE check_out_date::DATE <= d AND status = 'Checked In')
  );
END $$;
REVOKE ALL ON FUNCTION public.frontdesk_day_snapshot() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.frontdesk_day_snapshot() TO authenticated;

CREATE OR REPLACE FUNCTION public.frontdesk_end_of_day(p_counted_cash NUMERIC, p_counted_momo NUMERIC, p_counted_card NUMERIC, p_notes TEXT DEFAULT NULL)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  uid UUID := auth.uid(); d DATE := public.app_business_date(); since TIMESTAMPTZ; upto TIMESTAMPTZ := now();
  ec NUMERIC; em NUMERIC; ek NUMERIC; var NUMERIC; cvar NUMERIC; cid UUID := gen_random_uuid(); snap JSONB; who TEXT; msg TEXT;
BEGIN
  IF uid IS NULL OR NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  IF LEAST(coalesce(p_counted_cash, 0), coalesce(p_counted_momo, 0), coalesce(p_counted_card, 0)) < 0 THEN RAISE EXCEPTION 'Counts cannot be negative' USING ERRCODE = '22023'; END IF;
  snap := public.frontdesk_day_snapshot();
  since := (snap->>'since')::TIMESTAMPTZ;
  SELECT coalesce(sum(amount) FILTER (WHERE method = 'cash'), 0), coalesce(sum(amount) FILTER (WHERE method = 'mobile_money'), 0), coalesce(sum(amount) FILTER (WHERE method = 'card'), 0)
    INTO ec, em, ek FROM public.payments WHERE received_by = uid AND department IN ('rooms', 'deposit', 'services') AND paid_at > since AND paid_at <= upto;
  cvar := round(coalesce(p_counted_cash, 0) - ec, 2);
  var := round(coalesce(p_counted_cash, 0) - ec + coalesce(p_counted_momo, 0) - em + coalesce(p_counted_card, 0) - ek, 2);
  SELECT coalesce(full_name, 'Front desk') INTO who FROM public.user_profiles WHERE user_id = uid;
  INSERT INTO public.frontdesk_day_closes (id, business_date, closed_by, closed_by_name, from_at, through_at, expected_cash, counted_cash, expected_momo, counted_momo,
    expected_card, counted_card, variance, cash_variance, activity, notes)
  VALUES (cid, d, uid, who, since, upto, ec, coalesce(p_counted_cash, 0), em, coalesce(p_counted_momo, 0), ek, coalesce(p_counted_card, 0), var, cvar, snap, nullif(btrim(p_notes), ''));
  IF cvar <> 0 THEN
    PERFORM public.gl_post(d, 'Front desk end of day difference - ' || who, 'frontdesk_day_closes', cid::TEXT,
      CASE WHEN cvar < 0
        THEN jsonb_build_array(jsonb_build_object('code', '6090', 'debit', -cvar), jsonb_build_object('code', '1000', 'credit', -cvar))
        ELSE jsonb_build_array(jsonb_build_object('code', '1000', 'debit', cvar), jsonb_build_object('code', '6090', 'credit', cvar)) END);
  END IF;
  msg := who || ' closed the front desk for ' || d || '. Collected GHS ' || (ec + em + ek) || ', counted GHS ' || (coalesce(p_counted_cash, 0) + coalesce(p_counted_momo, 0) + coalesce(p_counted_card, 0))
      || CASE WHEN var = 0 THEN ' (balanced).' WHEN var < 0 THEN ' (SHORT GHS ' || (-var) || ').' ELSE ' (OVER GHS ' || var || ').' END
      || coalesce(' Handover: ' || nullif(btrim(p_notes), ''), '');
  INSERT INTO public.notifications (user_id, title, body, type, data, url)
  SELECT up.user_id, 'Front desk end of day', msg, CASE WHEN var = 0 THEN 'info' ELSE 'warning' END, jsonb_build_object('closeId', cid), '/dashboard'
  FROM public.user_profiles up WHERE up.role IN ('admin', 'administrator', 'manager');
  RETURN jsonb_build_object('id', cid, 'expected_cash', ec, 'expected_momo', em, 'expected_card', ek, 'variance', var, 'cash_variance', cvar);
END $$;
REVOKE ALL ON FUNCTION public.frontdesk_end_of_day(NUMERIC, NUMERIC, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.frontdesk_end_of_day(NUMERIC, NUMERIC, NUMERIC, TEXT) TO authenticated;
NOTIFY pgrst, 'reload schema';
