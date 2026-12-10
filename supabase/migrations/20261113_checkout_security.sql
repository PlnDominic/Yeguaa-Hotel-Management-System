
-- Post settlement and close the stay as one database transaction.
BEGIN;

ALTER TABLE public.checkout_settlements
  ADD COLUMN IF NOT EXISTS stay_id UUID,
  ADD COLUMN IF NOT EXISTS reservation_id UUID,
  ADD COLUMN IF NOT EXISTS guest_id UUID,
  ADD COLUMN IF NOT EXISTS deposit_payment_id UUID REFERENCES public.payments(id),
  ADD COLUMN IF NOT EXISTS payment_reference TEXT,
  ADD COLUMN IF NOT EXISTS payment_approval_id UUID REFERENCES public.approval_requests(id);
CREATE UNIQUE INDEX IF NOT EXISTS checkout_deposit_once ON public.checkout_settlements (deposit_payment_id);
CREATE UNIQUE INDEX IF NOT EXISTS checkout_stay_once ON public.checkout_settlements (stay_id);
CREATE UNIQUE INDEX IF NOT EXISTS checkout_payment_approval_once ON public.checkout_settlements (payment_approval_id);
ALTER TABLE public.approval_requests DROP CONSTRAINT IF EXISTS approval_requests_kind_check;
ALTER TABLE public.approval_requests ADD CONSTRAINT approval_requests_kind_check CHECK (kind IN (
  'void', 'refund', 'discount', 'complimentary', 'cancellation', 'stock_adjustment', 'wastage', 'expense',
  'room_block', 'free_entry', 'price_override', 'late_checkout', 'other',
  'manual_journal', 'period_reopen', 'checkout_with_balance', 'checkout_payment', 'supplier_invoice', 'petty_cash'));

ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS folio_started_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS folio_stay_id UUID;
UPDATE public.guests SET folio_started_at = least(coalesce(check_in, created_at, now()), now()),
  folio_stay_id = coalesce(folio_stay_id, gen_random_uuid())
  WHERE status = 'Checked In' AND folio_stay_id IS NULL;

CREATE OR REPLACE FUNCTION public.guard_guest_folio_start() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    NEW.folio_started_at := OLD.folio_started_at;
    NEW.folio_stay_id := OLD.folio_stay_id;
    IF NEW.status = 'Checked In' AND OLD.status IS DISTINCT FROM 'Checked In' THEN
      NEW.folio_started_at := now();
      NEW.folio_stay_id := gen_random_uuid();
    END IF;
  ELSIF NEW.status = 'Checked In' THEN
    NEW.folio_started_at := least(coalesce(NEW.check_in, now()), now());
    NEW.folio_stay_id := gen_random_uuid();
  ELSE
    NEW.folio_started_at := NULL;
    NEW.folio_stay_id := NULL;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.guard_guest_folio_start() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS guard_guest_folio_start ON public.guests;
CREATE TRIGGER guard_guest_folio_start BEFORE INSERT OR UPDATE ON public.guests
  FOR EACH ROW EXECUTE FUNCTION public.guard_guest_folio_start();

CREATE OR REPLACE FUNCTION public.checkout_folio(p_room BIGINT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  room_row public.rooms%ROWTYPE;
  guest_row public.guests%ROWTYPE;
  reservation_row public.reservations%ROWTYPE;
  stay UUID; arrived TIMESTAMPTZ; nights INTEGER; deposit NUMERIC; deposit_payment UUID; charges JSONB; extras NUMERIC;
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
    'check_in_date', arrived, 'check_out_date', now(), 'nights', nights, 'room_rate', room_row.price,
    'room_total', round(nights * room_row.price, 2), 'extras', charges, 'extras_total', extras,
    'deposit_paid', coalesce(deposit, 0), 'deposit_payment_id', deposit_payment, 'can_confirm_payment', public.app_is_finance());
END $$;

CREATE OR REPLACE FUNCTION public.checkout_settlement_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.app_is_active_staff() OR NEW.stay_id IS NULL THEN
    RAISE EXCEPTION 'Use the authorized checkout operation' USING ERRCODE = '42501';
  END IF;
  NEW.settled_by := auth.uid();
  NEW.created_at := now();
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.settle_checkout(
  p_room BIGINT, p_stay UUID, p_late_fee NUMERIC DEFAULT 0, p_extras JSONB DEFAULT '[]'::JSONB,
  p_payment NUMERIC DEFAULT 0, p_method TEXT DEFAULT NULL, p_reference TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  folio JSONB; settlement public.checkout_settlements%ROWTYPE; stay_guest UUID; stay_reservation UUID;
  line_total NUMERIC; total NUMERIC; balance_due NUMERIC; method TEXT; payment_subject TEXT;
  payment_approval UUID; balance_approval UUID; prior_housekeeping TEXT;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501';
  END IF;
  SELECT housekeeping_status INTO prior_housekeeping FROM public.rooms WHERE id = p_room FOR UPDATE;
  SELECT * INTO settlement FROM public.checkout_settlements WHERE stay_id = p_stay AND room_id = p_room;
  IF FOUND THEN RETURN to_jsonb(settlement); END IF;
  folio := public.checkout_folio(p_room);
  IF (folio->>'stay_id')::UUID IS DISTINCT FROM p_stay THEN
    RAISE EXCEPTION 'The stay changed. Reopen the checkout folio.' USING ERRCODE = '22023';
  END IF;
  stay_guest := (folio->>'guest_id')::UUID;
  stay_reservation := (folio->>'reservation_id')::UUID;
  IF p_late_fee IS NULL OR p_late_fee NOT BETWEEN 0 AND 99999999.99
    OR p_payment IS NULL OR p_payment NOT BETWEEN 0 AND 99999999.99
    OR p_extras IS NULL OR jsonb_typeof(p_extras) <> 'array' THEN
    RAISE EXCEPTION 'Check the payment and additional charges' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_extras) e
    WHERE coalesce(e->>'description', '') = '' OR char_length(e->>'description') > 250
       OR jsonb_typeof(e->'amount') IS DISTINCT FROM 'number' OR (e->>'amount')::NUMERIC NOT BETWEEN 0.01 AND 99999999.99
       OR round((e->>'amount')::NUMERIC, 2) <> (e->>'amount')::NUMERIC) THEN
    RAISE EXCEPTION 'Each additional charge needs a description and a positive amount' USING ERRCODE = '22023';
  END IF;
  p_late_fee := round(p_late_fee, 2);
  p_payment := round(p_payment, 2);
  SELECT (folio->>'extras_total')::NUMERIC + coalesce(sum((e->>'amount')::NUMERIC), 0)
    INTO line_total FROM jsonb_array_elements(p_extras) e;
  total := (folio->>'room_total')::NUMERIC + line_total + p_late_fee;
  balance_due := total - (folio->>'deposit_paid')::NUMERIC - p_payment;
  IF p_payment > greatest(total - (folio->>'deposit_paid')::NUMERIC, 0) THEN
    RAISE EXCEPTION 'Payment exceeds the outstanding balance' USING ERRCODE = '22023';
  END IF;

  IF p_payment > 0 THEN
    method := CASE lower(btrim(p_method)) WHEN 'cash' THEN 'cash' WHEN 'mobile money' THEN 'mobile_money'
      WHEN 'card' THEN 'card' WHEN 'bank transfer' THEN 'bank' END;
    p_reference := nullif(btrim(p_reference), '');
    IF method IS NULL OR (method <> 'cash' AND p_reference IS NULL) OR char_length(p_reference) > 100 THEN
      RAISE EXCEPTION 'Select a payment method and enter the provider reference for noncash payments' USING ERRCODE = '22023';
    END IF;
    payment_subject := 'checkout_payment:' || method || ':' || coalesce(p_reference, '');
    IF NOT public.app_is_finance() THEN
      SELECT id INTO payment_approval FROM public.approval_requests
       WHERE kind = 'checkout_payment' AND subject_table = payment_subject AND subject_id = p_stay::TEXT
         AND amount = p_payment AND status = 'approved' AND decided_by IS DISTINCT FROM requested_by AND decided_by IS NOT NULL
       ORDER BY decided_at DESC LIMIT 1;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Checkout payment requires manager confirmation' USING ERRCODE = '42501', DETAIL = 'checkout_payment';
      END IF;
    END IF;
  END IF;
  IF balance_due > 0 THEN
    SELECT id INTO balance_approval FROM public.approval_requests
     WHERE kind = 'checkout_with_balance' AND subject_table = 'checkout_stays' AND subject_id = p_stay::TEXT
       AND amount = balance_due AND status = 'approved' AND decided_by IS DISTINCT FROM requested_by AND decided_by IS NOT NULL
     ORDER BY decided_at DESC LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'The outstanding balance requires manager approval' USING ERRCODE = '42501', DETAIL = 'checkout_with_balance';
    END IF;
  END IF;

  INSERT INTO public.checkout_settlements (room_id, stay_id, reservation_id, guest_id, guest_name, check_in_date, check_out_date, nights, room_rate,
    room_total, late_checkout_fee, extras, extras_total, deposit_paid, payment_received, payment_method,
    total_due, balance, approval_id, payment_approval_id, payment_reference, deposit_payment_id)
  VALUES (p_room, p_stay, stay_reservation, stay_guest, folio->>'guest_name', (folio->>'check_in_date')::TIMESTAMPTZ, now(),
    (folio->>'nights')::INTEGER, (folio->>'room_rate')::NUMERIC, (folio->>'room_total')::NUMERIC, p_late_fee,
    (folio->'extras') || (SELECT coalesce(jsonb_agg(jsonb_build_object('description', e->>'description',
      'amount', (e->>'amount')::NUMERIC, 'source', 'manual')), '[]'::JSONB) FROM jsonb_array_elements(p_extras) e),
    line_total, (folio->>'deposit_paid')::NUMERIC, p_payment, method, total, balance_due, balance_approval, payment_approval, p_reference, (folio->>'deposit_payment_id')::UUID)
  RETURNING * INTO settlement;

  UPDATE public.restaurant_orders SET payment_status = 'paid', payment_method = 'Room folio', updated_at = now()
    WHERE id IN (SELECT (e->>'source_id')::UUID FROM jsonb_array_elements(folio->'extras') e WHERE e->>'source' = 'restaurant');
  UPDATE public.rooms SET status = 'Available', guest = NULL, housekeeping_status = 'Dirty', updated_at = now() WHERE id = p_room;
  INSERT INTO public.housekeeping_log (room_id, from_status, to_status, note, changed_by)
    VALUES (p_room, prior_housekeeping, 'Dirty', 'Guest checked out', auth.uid());
  UPDATE public.reservations SET status = 'Checked Out', updated_at = now() WHERE id = stay_reservation;
  UPDATE public.guests SET status = 'Checked Out', check_out = now(), updated_at = now() WHERE id = stay_guest;

  RETURN to_jsonb(settlement);
END $$;

CREATE OR REPLACE FUNCTION public.checkout_gate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE stay UUID; room_key BIGINT;
BEGIN
  IF TG_TABLE_NAME = 'rooms' THEN
    IF OLD.status IS DISTINCT FROM 'Occupied' OR NEW.status = 'Occupied' THEN RETURN NEW; END IF;
    room_key := OLD.id;
    SELECT g.folio_stay_id INTO stay FROM public.guests g WHERE g.room = room_key::TEXT AND g.status = 'Checked In'
      ORDER BY created_at DESC, id LIMIT 1;
    IF stay IS NULL THEN
      SELECT r.id INTO stay FROM public.reservations r WHERE r.room_id = room_key AND r.status = 'Checked In'
        ORDER BY check_in_date DESC, id LIMIT 1;
    END IF;
  ELSIF TG_TABLE_NAME = 'reservations' THEN
    IF OLD.status IS DISTINCT FROM 'Checked In' OR NEW.status = 'Checked In' THEN RETURN NEW; END IF;
    room_key := OLD.room_id;
    SELECT g.folio_stay_id INTO stay FROM public.guests g WHERE g.room = room_key::TEXT AND g.status = 'Checked In'
      ORDER BY created_at DESC, id LIMIT 1;
    stay := coalesce(stay, OLD.id);
  ELSE
    IF OLD.status IS DISTINCT FROM 'Checked In' OR NEW.status = 'Checked In' OR OLD.room !~ '^[0-9]+$' THEN RETURN NEW; END IF;
    room_key := OLD.room::BIGINT;
    stay := OLD.folio_stay_id;
  END IF;
  IF stay IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements s WHERE s.stay_id = stay AND s.room_id = room_key) THEN
    RAISE EXCEPTION 'Use the checkout folio to settle the current stay first' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
-- Keep established front-desk guest writes available only to active staff.
-- The earlier anonymous cleanup removed PUBLIC-scoped guest write policies.
GRANT SELECT, INSERT, UPDATE, DELETE ON public.guests TO authenticated;
DROP POLICY IF EXISTS hms_guest_insert ON public.guests;
CREATE POLICY hms_guest_insert ON public.guests FOR INSERT TO authenticated
  WITH CHECK (public.app_is_active_staff());
DROP POLICY IF EXISTS hms_guest_update ON public.guests;
CREATE POLICY hms_guest_update ON public.guests FOR UPDATE TO authenticated
  USING (public.app_is_active_staff()) WITH CHECK (public.app_is_active_staff());
DROP POLICY IF EXISTS hms_guest_delete ON public.guests;
CREATE POLICY hms_guest_delete ON public.guests FOR DELETE TO authenticated
  USING (public.app_is_manager() AND status IS DISTINCT FROM 'Checked In');

DROP TRIGGER IF EXISTS guests_checkout_gate ON public.guests;
CREATE TRIGGER guests_checkout_gate BEFORE UPDATE OF status ON public.guests FOR EACH ROW EXECUTE FUNCTION public.checkout_gate();

REVOKE INSERT, UPDATE, DELETE ON public.checkout_settlements FROM PUBLIC, anon, authenticated;
DROP FUNCTION IF EXISTS public.room_is_settled(BIGINT);
REVOKE ALL ON FUNCTION public.checkout_folio(BIGINT), public.settle_checkout(BIGINT, UUID, NUMERIC, JSONB, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.checkout_folio(BIGINT), public.settle_checkout(BIGINT, UUID, NUMERIC, JSONB, NUMERIC, TEXT, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.checkout_settlement_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  m TEXT := public.normalize_method(NEW.payment_method); lines JSONB := '[]'::jsonb; rev NUMERIC;
  ex NUMERIC := COALESCE(NEW.extras_total, 0); refund NUMERIC := 0;
BEGIN
  IF m = 'room_charge' THEN m := 'cash'; END IF;
  rev := COALESCE(NEW.room_total, 0) + COALESCE(NEW.late_checkout_fee, 0);
  IF COALESCE(NEW.payment_received, 0) > 0 THEN
    -- recorded as a payment so the day's cash-up and reconciliation see it; the journal below posts it
    INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, post_ledger, business_date)
    VALUES ('rooms', m, NEW.payment_received, NEW.payment_reference, NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, COALESCE(NEW.settled_by, auth.uid()), false, current_date);
    lines := lines || jsonb_build_array(jsonb_build_object('code', public.method_account(m), 'debit', NEW.payment_received));
  END IF;
  IF COALESCE(NEW.deposit_paid, 0) > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '2200', 'debit', NEW.deposit_paid)); END IF;
  IF NEW.balance > 0.009 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '1100', 'debit', NEW.balance)); END IF;
  IF rev > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4000', 'credit', rev)); END IF;
  IF ex > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4400', 'credit', ex)); END IF;
  IF NEW.balance < -0.009 THEN
    refund := -NEW.balance;   -- deposit larger than the bill: the excess goes back to the guest
    lines := lines || jsonb_build_array(jsonb_build_object('code', '1000', 'credit', refund));
  END IF;
  IF jsonb_array_length(lines) >= 2 THEN
    PERFORM public.gl_post(COALESCE(NEW.check_out_date::DATE, current_date), 'Check-out settlement: ' || NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, lines);
  END IF;
  RETURN NEW;
END $$;

COMMIT;
