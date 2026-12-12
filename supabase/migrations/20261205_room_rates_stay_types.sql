-- Room rates and stay types.
--   * stay_types: overnight, day use (one flat charge for a few hours), long stay (cheaper per night, minimum nights).
--   * room_rates: a rate card, one price per room type and stay type. Only managers change it, every change is logged.
--   * Reservations and walk-in guests carry a stay type; the price is stamped by the server from the rate card,
--     so a client can no longer type its own price. The checkout bill follows the booked rate and stay type.

CREATE TABLE IF NOT EXISTS public.stay_types (
  code       TEXT PRIMARY KEY CHECK (code ~ '^[a-z][a-z0-9_]*$'),
  name       TEXT NOT NULL,
  kind       TEXT NOT NULL CHECK (kind IN ('nightly', 'flat')),
  max_hours  NUMERIC CHECK (max_hours IS NULL OR max_hours > 0),     -- flat stays: longest time covered by the flat charge
  min_nights INTEGER NOT NULL DEFAULT 1 CHECK (min_nights >= 1),     -- nightly stays: fewer nights are billed at the overnight rate
  sort_order INTEGER NOT NULL DEFAULT 0,
  is_active  BOOLEAN NOT NULL DEFAULT true,
  CHECK (kind <> 'flat' OR max_hours IS NOT NULL)
);
INSERT INTO public.stay_types (code, name, kind, max_hours, min_nights, sort_order) VALUES
  ('overnight', 'Overnight', 'nightly', NULL, 1, 1),
  ('day_use',   'Day use',   'flat',    10,   1, 2),
  ('long_stay', 'Long stay', 'nightly', NULL, 7, 3)
ON CONFLICT (code) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.room_rates (
  room_type  TEXT NOT NULL,
  stay_type  TEXT NOT NULL REFERENCES public.stay_types(code),
  rate       NUMERIC(12,2) NOT NULL CHECK (rate > 0),
  updated_by UUID, updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (room_type, stay_type)
);
CREATE TABLE IF NOT EXISTS public.room_rates_log (
  id BIGSERIAL PRIMARY KEY, room_type TEXT NOT NULL, stay_type TEXT NOT NULL,
  old_rate NUMERIC(12,2), new_rate NUMERIC(12,2), changed_by UUID, changed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Start the rate card from what the rooms already charge.
INSERT INTO public.room_rates (room_type, stay_type, rate)
SELECT type, 'overnight', max(price) FROM public.rooms WHERE type IS NOT NULL AND price > 0 GROUP BY type
ON CONFLICT DO NOTHING;

ALTER TABLE public.stay_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.room_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.room_rates_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS stay_types_read ON public.stay_types;
CREATE POLICY stay_types_read ON public.stay_types FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS room_rates_read ON public.room_rates;
CREATE POLICY room_rates_read ON public.room_rates FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS room_rates_log_read ON public.room_rates_log;
CREATE POLICY room_rates_log_read ON public.room_rates_log FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE ALL ON public.stay_types, public.room_rates, public.room_rates_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.stay_types, public.room_rates TO authenticated;
GRANT SELECT ON public.room_rates_log TO authenticated;

-- Rate card changes only through these functions (managers).
CREATE OR REPLACE FUNCTION public.room_rate_set(p_room_type text, p_stay_type text, p_rate numeric) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE old_rate numeric;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can change room rates' USING ERRCODE = '42501'; END IF;
  IF nullif(btrim(p_room_type), '') IS NULL THEN RAISE EXCEPTION 'Room type is required' USING ERRCODE = '22023'; END IF;
  IF p_rate IS NULL OR p_rate <= 0 THEN RAISE EXCEPTION 'The rate must be more than zero' USING ERRCODE = '22023'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.stay_types WHERE code = p_stay_type) THEN RAISE EXCEPTION 'Unknown stay type' USING ERRCODE = '22023'; END IF;
  SELECT rate INTO old_rate FROM public.room_rates WHERE room_type = p_room_type AND stay_type = p_stay_type;
  INSERT INTO public.room_rates (room_type, stay_type, rate, updated_by, updated_at)
  VALUES (p_room_type, p_stay_type, round(p_rate, 2), auth.uid(), now())
  ON CONFLICT (room_type, stay_type) DO UPDATE SET rate = EXCLUDED.rate, updated_by = auth.uid(), updated_at = now();
  INSERT INTO public.room_rates_log (room_type, stay_type, old_rate, new_rate, changed_by) VALUES (p_room_type, p_stay_type, old_rate, round(p_rate, 2), auth.uid());
  -- Keep the room list price in step with the overnight rate, since older screens still show it.
  IF p_stay_type = 'overnight' THEN UPDATE public.rooms SET price = round(p_rate, 2) WHERE type = p_room_type; END IF;
END $$;

CREATE OR REPLACE FUNCTION public.room_rate_remove(p_room_type text, p_stay_type text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE old_rate numeric;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can change room rates' USING ERRCODE = '42501'; END IF;
  IF p_stay_type = 'overnight' THEN RAISE EXCEPTION 'The overnight rate cannot be removed' USING ERRCODE = '22023'; END IF;
  DELETE FROM public.room_rates WHERE room_type = p_room_type AND stay_type = p_stay_type RETURNING rate INTO old_rate;
  IF old_rate IS NOT NULL THEN INSERT INTO public.room_rates_log (room_type, stay_type, old_rate, new_rate, changed_by) VALUES (p_room_type, p_stay_type, old_rate, NULL, auth.uid()); END IF;
END $$;

CREATE OR REPLACE FUNCTION public.stay_type_save(p_code text, p_name text, p_kind text, p_max_hours numeric, p_min_nights integer, p_active boolean DEFAULT true) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can change stay types' USING ERRCODE = '42501'; END IF;
  IF p_code = 'overnight' AND (p_kind <> 'nightly' OR NOT coalesce(p_active, true)) THEN RAISE EXCEPTION 'Overnight is the standard stay and stays active' USING ERRCODE = '22023'; END IF;
  INSERT INTO public.stay_types (code, name, kind, max_hours, min_nights, is_active, sort_order)
  VALUES (p_code, btrim(p_name), p_kind, CASE WHEN p_kind = 'flat' THEN p_max_hours END, greatest(1, coalesce(p_min_nights, 1)), coalesce(p_active, true),
          (SELECT coalesce(max(sort_order), 0) + 1 FROM public.stay_types))
  ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, kind = EXCLUDED.kind, max_hours = EXCLUDED.max_hours,
                                   min_nights = EXCLUDED.min_nights, is_active = EXCLUDED.is_active;
END $$;

-- The rate for a room (id) and stay type; NULL when the card has none.
CREATE OR REPLACE FUNCTION public.room_rate_for(p_room bigint, p_stay_type text) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT rr.rate FROM public.rooms r JOIN public.room_rates rr ON rr.room_type = r.type AND rr.stay_type = coalesce(p_stay_type, 'overnight')
   WHERE r.id = p_room;
$$;

-- What the screens show before a booking is saved; the saved price is stamped by the server again.
CREATE OR REPLACE FUNCTION public.quote_stay(p_room bigint, p_stay_type text, p_nights integer DEFAULT 1) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st public.stay_types%ROWTYPE; rate numeric; n integer := greatest(1, coalesce(p_nights, 1));
BEGIN
  SELECT * INTO st FROM public.stay_types WHERE code = coalesce(p_stay_type, 'overnight');
  IF st.code IS NULL THEN RAISE EXCEPTION 'Unknown stay type' USING ERRCODE = '22023'; END IF;
  rate := coalesce(public.room_rate_for(p_room, st.code), CASE WHEN st.code = 'overnight' THEN (SELECT price FROM public.rooms WHERE id = p_room) END);
  IF rate IS NULL OR rate <= 0 THEN RAISE EXCEPTION 'No % rate is set for this room type', st.name USING ERRCODE = '22023'; END IF;
  IF st.kind = 'flat' THEN n := 1; END IF;
  RETURN jsonb_build_object('stay_type', st.code, 'stay_name', st.name, 'kind', st.kind, 'rate', rate, 'nights', n, 'total', round(rate * n, 2),
                            'max_hours', st.max_hours, 'min_nights', st.min_nights,
                            'note', CASE WHEN st.kind = 'nightly' AND st.min_nights > n THEN format('Minimum %s nights; fewer are charged at the overnight rate', st.min_nights) END);
END $$;

ALTER TABLE public.reservations ADD COLUMN IF NOT EXISTS stay_type TEXT NOT NULL DEFAULT 'overnight' REFERENCES public.stay_types(code);
ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS stay_type TEXT NOT NULL DEFAULT 'overnight' REFERENCES public.stay_types(code);
ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS agreed_rate NUMERIC(12,2);

-- The server sets the price of a booking from the rate card.
CREATE OR REPLACE FUNCTION public.stamp_reservation_rate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rate numeric;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.room_id IS NOT DISTINCT FROM OLD.room_id AND NEW.stay_type IS NOT DISTINCT FROM OLD.stay_type THEN
    -- Same room and stay type: the price only changes with the rate card, never from a form.
    IF NEW.room_price IS DISTINCT FROM OLD.room_price AND auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN NEW.room_price := OLD.room_price; END IF;
    RETURN NEW;
  END IF;
  IF NEW.room_id IS NULL THEN RETURN NEW; END IF;
  rate := public.room_rate_for(NEW.room_id, NEW.stay_type);
  IF rate IS NULL AND coalesce(NEW.stay_type, 'overnight') = 'overnight' THEN SELECT price INTO rate FROM public.rooms WHERE id = NEW.room_id; END IF;
  IF rate IS NULL OR rate <= 0 THEN RAISE EXCEPTION 'No % rate is set for this room type', coalesce(NEW.stay_type, 'overnight') USING ERRCODE = '22023'; END IF;
  NEW.room_price := rate;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stamp_reservation_rate_trg ON public.reservations;
CREATE TRIGGER stamp_reservation_rate_trg BEFORE INSERT OR UPDATE ON public.reservations FOR EACH ROW EXECUTE FUNCTION public.stamp_reservation_rate();

CREATE OR REPLACE FUNCTION public.stamp_guest_rate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rid bigint; rate numeric;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.room IS NOT DISTINCT FROM OLD.room AND NEW.stay_type IS NOT DISTINCT FROM OLD.stay_type THEN
    IF NEW.agreed_rate IS DISTINCT FROM OLD.agreed_rate AND auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN NEW.agreed_rate := OLD.agreed_rate; END IF;
    RETURN NEW;
  END IF;
  rid := CASE WHEN NEW.room ~ '^[0-9]+$' THEN NEW.room::bigint END;
  IF rid IS NULL THEN RETURN NEW; END IF;
  rate := public.room_rate_for(rid, NEW.stay_type);
  IF rate IS NULL AND coalesce(NEW.stay_type, 'overnight') = 'overnight' THEN SELECT price INTO rate FROM public.rooms WHERE id = rid; END IF;
  IF rate IS NULL OR rate <= 0 THEN RAISE EXCEPTION 'No % rate is set for this room type', coalesce(NEW.stay_type, 'overnight') USING ERRCODE = '22023'; END IF;
  NEW.agreed_rate := rate;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stamp_guest_rate_trg ON public.guests;
CREATE TRIGGER stamp_guest_rate_trg BEFORE INSERT OR UPDATE ON public.guests FOR EACH ROW EXECUTE FUNCTION public.stamp_guest_rate();

-- Checkout bills the rate and stay type agreed at booking.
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

  SELECT p.amount, p.id INTO deposit, deposit_payment
    FROM public.checkin_records c
    LEFT JOIN public.payments p ON p.source_table = 'checkin_records' AND p.source_id = c.id::TEXT
   WHERE c.room_id = p_room AND p.id IS NOT NULL AND NOT EXISTS (
     SELECT 1 FROM public.checkout_settlements s WHERE s.deposit_payment_id = p.id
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

GRANT EXECUTE ON FUNCTION public.room_rate_set(text, text, numeric), public.room_rate_remove(text, text),
  public.stay_type_save(text, text, text, numeric, integer, boolean), public.room_rate_for(bigint, text), public.quote_stay(bigint, text, integer) TO authenticated;
