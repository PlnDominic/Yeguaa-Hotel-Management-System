-- Pre-arrival deposits.
-- A receptionist can take a deposit against a reservation before the guest arrives. It is a normal receipt
-- (payments row, department 'deposit', Cr 2200 guest deposits), so cash-up and the ledger see it straight away.
-- At check-in every unapplied advance deposit of that reservation is attached to the check-in record, and the
-- checkout folio counts it as part of the deposit (advance + anything taken at the desk), so the guest is never
-- charged twice and the 2200 liability is cleared by the settlement exactly as before.
-- Needs 20261205.

CREATE TABLE IF NOT EXISTS public.reservation_deposits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  reservation_id UUID NOT NULL,
  amount NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  method TEXT NOT NULL,
  reference TEXT,
  payment_id UUID REFERENCES public.payments(id),
  applied_checkin_id UUID REFERENCES public.checkin_records(id),
  received_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS reservation_deposits_res ON public.reservation_deposits (reservation_id);
ALTER TABLE public.reservation_deposits ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS reservation_deposits_read ON public.reservation_deposits;
CREATE POLICY reservation_deposits_read ON public.reservation_deposits FOR SELECT TO authenticated USING (public.app_is_active_staff());
REVOKE ALL ON public.reservation_deposits FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.reservation_deposits TO authenticated;

CREATE OR REPLACE FUNCTION public.record_reservation_deposit(p_reservation UUID, p_amount NUMERIC, p_method TEXT DEFAULT 'cash', p_reference TEXT DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.reservations%ROWTYPE; dep UUID := gen_random_uuid(); pay UUID; m TEXT := public.normalize_method(p_method);
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 99999999.99 THEN RAISE EXCEPTION 'Enter a deposit amount above zero' USING ERRCODE = '22023'; END IF;
  IF m = 'room_charge' THEN RAISE EXCEPTION 'A deposit must be paid in cash, card, mobile money or bank transfer' USING ERRCODE = '22023'; END IF;
  IF m IN ('mobile_money', 'card', 'bank') AND coalesce(btrim(p_reference), '') = '' THEN
    RAISE EXCEPTION 'Enter the payment reference for this deposit' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO r FROM public.reservations WHERE id = p_reservation FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found' USING ERRCODE = '22023'; END IF;
  IF lower(coalesce(r.status, '')) ~ '(checked|cancel|no[ _-]*show)' THEN
    RAISE EXCEPTION 'Deposits can only be taken for reservations that have not arrived yet' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, business_date)
  VALUES ('deposit', m, round(p_amount, 2), nullif(btrim(p_reference), ''), r.guest_name, 'reservation_deposits', dep::TEXT, auth.uid(), current_date)
  RETURNING id INTO pay;
  INSERT INTO public.reservation_deposits (id, reservation_id, amount, method, reference, payment_id, received_by)
  VALUES (dep, p_reservation, round(p_amount, 2), m, nullif(btrim(p_reference), ''), pay, auth.uid());
  RETURN dep;
END $$;
REVOKE ALL ON FUNCTION public.record_reservation_deposit(UUID, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_reservation_deposit(UUID, NUMERIC, TEXT, TEXT) TO authenticated;

-- Check-in picks up the advance deposits.
CREATE OR REPLACE FUNCTION public.apply_advance_deposits() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.reservation_id IS NOT NULL THEN
    UPDATE public.reservation_deposits SET applied_checkin_id = NEW.id WHERE reservation_id = NEW.reservation_id AND applied_checkin_id IS NULL;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS checkin_apply_advance ON public.checkin_records;
CREATE TRIGGER checkin_apply_advance AFTER INSERT ON public.checkin_records FOR EACH ROW EXECUTE FUNCTION public.apply_advance_deposits();

-- Everything held for one check-in: the deposit taken at the desk plus the advance deposits.
CREATE OR REPLACE FUNCTION public.checkin_deposit_total(p_checkin UUID) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT p.amount FROM public.payments p WHERE p.source_table = 'checkin_records' AND p.source_id = p_checkin::TEXT), 0)
       + coalesce((SELECT sum(d.amount) FROM public.reservation_deposits d WHERE d.applied_checkin_id = p_checkin), 0);
$$;
-- The payment that stands for that deposit (so a settlement can mark it used): the desk payment, else the first advance one.
CREATE OR REPLACE FUNCTION public.checkin_deposit_ref(p_checkin UUID) RETURNS UUID
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(
    (SELECT p.id FROM public.payments p WHERE p.source_table = 'checkin_records' AND p.source_id = p_checkin::TEXT),
    (SELECT d.payment_id FROM public.reservation_deposits d WHERE d.applied_checkin_id = p_checkin ORDER BY d.created_at LIMIT 1));
$$;
REVOKE ALL ON FUNCTION public.checkin_deposit_total(UUID), public.checkin_deposit_ref(UUID) FROM PUBLIC, anon, authenticated;

-- The folio now counts advance deposits (otherwise identical to 20261205).
CREATE OR REPLACE FUNCTION public.checkout_folio_before_billing(p_room BIGINT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  room_row public.rooms%ROWTYPE;
  guest_row public.guests%ROWTYPE;
  reservation_row public.reservations%ROWTYPE;
  stay UUID; arrived TIMESTAMPTZ; nights INTEGER; stype TEXT; agreed NUMERIC; rate NUMERIC; srow public.stay_types%ROWTYPE; elapsed_h NUMERIC; deposit NUMERIC; deposit_payment UUID; charges JSONB; extras NUMERIC;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO room_row FROM public.rooms WHERE id = p_room;
  SELECT * INTO guest_row FROM public.guests
   WHERE room = p_room::TEXT AND status = 'Checked In' ORDER BY created_at DESC, id LIMIT 1;
  SELECT * INTO reservation_row FROM public.reservations
   WHERE room_id = p_room AND status = 'Checked In' ORDER BY check_in_date DESC, id LIMIT 1;
  stay := coalesce(guest_row.folio_stay_id, reservation_row.id);
  arrived := coalesce(guest_row.folio_started_at, reservation_row.check_in_date);
  IF room_row.id IS NULL OR stay IS NULL OR arrived IS NULL THEN
    RAISE EXCEPTION 'There is no active stay in this room' USING ERRCODE = '22023';
  END IF;
  nights := greatest(1, ceil(extract(epoch FROM (now() - arrived)) / 86400)::INTEGER);
  -- The stay type and the rate agreed when the guest booked or checked in. A reservation wins over the walk-in record.
  elapsed_h := extract(epoch FROM (now() - arrived)) / 3600;
  IF reservation_row.id IS NOT NULL THEN stype := reservation_row.stay_type; agreed := nullif(reservation_row.room_price, 0);
  ELSE stype := guest_row.stay_type; agreed := nullif(guest_row.agreed_rate, 0); END IF;
  stype := coalesce(stype, 'overnight'); agreed := coalesce(agreed, room_row.price); rate := agreed;
  SELECT * INTO srow FROM public.stay_types WHERE code = stype;
  IF srow.kind = 'flat' THEN
    IF elapsed_h <= srow.max_hours THEN nights := 1;                                     -- one flat charge
    ELSE rate := coalesce(public.room_rate_for(p_room, 'overnight'), room_row.price); stype := 'overnight'; END IF;   -- stayed past the day-use limit: billed by the night
  ELSIF srow.min_nights > 1 AND nights < srow.min_nights THEN
    rate := coalesce(public.room_rate_for(p_room, 'overnight'), room_row.price); stype := 'overnight';                 -- left before the long-stay minimum
  END IF;

  SELECT public.checkin_deposit_total(c.id), public.checkin_deposit_ref(c.id) INTO deposit, deposit_payment
    FROM public.checkin_records c
   WHERE c.room_id = p_room AND public.checkin_deposit_ref(c.id) IS NOT NULL AND NOT EXISTS (
     SELECT 1 FROM public.checkout_settlements s WHERE s.deposit_payment_id = public.checkin_deposit_ref(c.id)
        OR (s.stay_id IS NULL AND s.room_id = p_room AND s.deposit_paid > 0 AND s.created_at >= c.created_at)
   )
     AND (guest_row.id IS NULL OR c.created_at <= greatest(guest_row.created_at, guest_row.folio_started_at) + interval '10 minutes') AND (
     (c.reservation_id = reservation_row.id AND c.created_at >= reservation_row.created_at)
     OR (guest_row.id IS NOT NULL AND c.guest_name = guest_row.name AND c.created_at >= greatest(guest_row.created_at, guest_row.folio_started_at) - interval '10 minutes')
   )
   ORDER BY c.created_at DESC LIMIT 1;

  SELECT coalesce(jsonb_agg(line ORDER BY source, id), '[]'::JSONB), coalesce(sum(amount), 0)
    INTO charges, extras
  FROM (
    SELECT 'restaurant' AS source, o.id::TEXT AS id, o.total_amount AS amount,
           jsonb_build_object('source','restaurant','source_id',o.id,'description','Room service','amount',o.total_amount) AS line
      FROM public.restaurant_orders o
     WHERE o.order_type = 'room-service' AND o.room_number = room_row.room_number
       AND o.payment_status IS DISTINCT FROM 'paid' AND o.status <> 'cancelled'
       AND o.created_at >= arrived AND o.total_amount > 0
    UNION ALL
    SELECT 'service', r.id::TEXT, s.price,
           jsonb_build_object('source','service','source_id',r.id,'description',r.service_name,'amount',s.price)
      FROM public.service_requests r JOIN public.services s ON s.id = r.service_id
     WHERE r.status = 'Completed' AND regexp_replace(lower(btrim(r.room)), '^room[[:space:]]*', '') IN (p_room::TEXT, room_row.room_number::TEXT)
       AND coalesce(r.created_at, r.requested_at) >= arrived AND s.price > 0
  ) billable;

  RETURN jsonb_build_object('stay_id', stay, 'guest_id', guest_row.id, 'reservation_id', reservation_row.id,
    'guest_name', coalesce(guest_row.name, reservation_row.guest_name), 'room_number', room_row.room_number,
    'check_in_date', arrived, 'check_out_date', now(), 'nights', nights, 'room_rate', rate, 'stay_type', stype,
    'room_total', round(nights * rate, 2), 'extras', charges, 'extras_total', extras,
    'deposit_paid', coalesce(deposit, 0), 'deposit_payment_id', deposit_payment, 'can_confirm_payment', public.app_is_finance());
END $$;

-- Live stock numbers on the menu cards: stock movements are pushed to every open screen.
DO $$
DECLARE t text;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime' AND NOT puballtables) THEN
    FOREACH t IN ARRAY ARRAY['department_stock'] LOOP
      IF to_regclass('public.' || t) IS NOT NULL
         AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t) THEN
        EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
      END IF;
    END LOOP;
  END IF;
END $$;
