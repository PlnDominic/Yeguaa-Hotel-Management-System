-- Front-desk staff can take a payment that settles the guest's bill at check-out without a manager confirming it.
-- Still required: manager confirmation of a part payment, approval of any unpaid balance, a method and reference for
-- non-cash payments, and the payment goes through the day's cash-up and the ledger as before.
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
    -- A payment that settles the bill needs no manager confirmation. Only a part payment (which leaves a balance and
    -- needs its own manager approval below) still has to be confirmed by a manager.
    IF balance_due > 0 AND NOT public.app_is_finance() THEN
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

REVOKE ALL ON FUNCTION public.settle_checkout(BIGINT, UUID, NUMERIC, JSONB, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.settle_checkout(BIGINT, UUID, NUMERIC, JSONB, NUMERIC, TEXT, TEXT) TO authenticated;
