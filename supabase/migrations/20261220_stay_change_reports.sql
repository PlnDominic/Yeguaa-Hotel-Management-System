-- Reception must give a reason when a reservation's check-out date is shortened or its room is changed.
-- The reason is kept permanently and sent as a notification to every admin and manager.

CREATE TABLE IF NOT EXISTS public.stay_change_reports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  reservation_id UUID,
  guest_name TEXT,
  kind TEXT NOT NULL CHECK (kind IN ('room_change', 'checkout_shortened')),
  detail JSONB NOT NULL DEFAULT '{}',
  reason TEXT NOT NULL CHECK (length(btrim(reason)) >= 5),
  reported_by UUID DEFAULT auth.uid(),
  reported_by_name TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.stay_change_reports ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS stay_change_reports_read ON public.stay_change_reports;
CREATE POLICY stay_change_reports_read ON public.stay_change_reports FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE INSERT, UPDATE, DELETE ON public.stay_change_reports FROM anon, authenticated;
DROP TRIGGER IF EXISTS stay_change_reports_immutable ON public.stay_change_reports;
CREATE TRIGGER stay_change_reports_immutable BEFORE UPDATE OR DELETE ON public.stay_change_reports FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.report_stay_change(p_reservation UUID, p_kind TEXT, p_reason TEXT, p_detail JSONB DEFAULT '{}')
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.reservations%ROWTYPE; id UUID := gen_random_uuid(); who TEXT; title TEXT; body TEXT;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  IF p_kind NOT IN ('room_change', 'checkout_shortened') THEN RAISE EXCEPTION 'Unknown change type' USING ERRCODE = '22023'; END IF;
  IF length(btrim(coalesce(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Give a reason of at least 5 characters' USING ERRCODE = '22023'; END IF;
  SELECT * INTO r FROM public.reservations WHERE reservations.id = p_reservation;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found' USING ERRCODE = '22023'; END IF;
  SELECT coalesce(full_name, 'Staff') INTO who FROM public.user_profiles WHERE user_id = auth.uid();

  INSERT INTO public.stay_change_reports (id, reservation_id, guest_name, kind, detail, reason, reported_by, reported_by_name)
  VALUES (id, p_reservation, r.guest_name, p_kind, coalesce(p_detail, '{}'), btrim(p_reason), auth.uid(), who);

  title := CASE p_kind WHEN 'room_change' THEN 'Room changed' ELSE 'Check-out date shortened' END;
  body := coalesce(who, 'Reception') || ' - ' || coalesce(r.guest_name, 'Guest') || ': '
       || CASE p_kind
            WHEN 'room_change' THEN 'room ' || coalesce(p_detail->>'from', '?') || ' to ' || coalesce(p_detail->>'to', '?')
            ELSE 'check-out ' || coalesce(p_detail->>'from', '?') || ' to ' || coalesce(p_detail->>'to', '?')
          END
       || '. Reason: ' || btrim(p_reason);
  INSERT INTO public.notifications (user_id, title, body, type, data, url)
  SELECT up.user_id, title, body, 'warning', jsonb_build_object('reservationId', p_reservation, 'reportId', id), '/reservations'
  FROM public.user_profiles up WHERE up.role IN ('admin', 'administrator', 'manager');
  RETURN id;
END $$;
REVOKE ALL ON FUNCTION public.report_stay_change(UUID, TEXT, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_stay_change(UUID, TEXT, TEXT, JSONB) TO authenticated;
NOTIFY pgrst, 'reload schema';
