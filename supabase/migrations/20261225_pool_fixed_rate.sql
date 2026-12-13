-- Pool entry is a single fixed rate of GH₵30.00. The amount can no longer be typed in: the database refuses any other amount,
-- so a changed screen or a hand-made request cannot undercharge or overcharge.
-- Old pass names are still accepted so existing records stay valid, but every new payment must be exactly 30.00.
CREATE OR REPLACE FUNCTION public.record_pool_payment(
  p_guest_name TEXT, p_pass_type TEXT, p_amount NUMERIC, p_payment_method TEXT,
  p_notes TEXT DEFAULT NULL, p_checkin_request UUID DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  visit_id UUID;
  guest TEXT := btrim(p_guest_name);
  request public.pool_checkin_requests%ROWTYPE;
  fixed_rate CONSTANT NUMERIC := 30.00;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can record pool payments' USING ERRCODE = '42501';
  END IF;
  IF p_payment_method IS NULL OR p_payment_method NOT IN ('Cash', 'Mobile Money', 'Card')
     OR p_pass_type IS NULL OR p_pass_type NOT IN ('Pool Entry', 'Adult Day Pass', 'Child Day Pass', 'Family Pass (4)', 'Weekend Special') THEN
    RAISE EXCEPTION 'A valid payment method is required' USING ERRCODE = '22023';
  END IF;
  IF p_amount IS DISTINCT FROM fixed_rate THEN
    RAISE EXCEPTION 'The pool rate is fixed at GH₵30.00' USING ERRCODE = '22023';
  END IF;

  IF p_checkin_request IS NOT NULL THEN
    SELECT * INTO request FROM public.pool_checkin_requests WHERE id = p_checkin_request FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pool check-in request not found'; END IF;
    IF request.completed_at IS NOT NULL THEN
      RAISE EXCEPTION 'Payment has already been recorded for this check-in' USING ERRCODE = '22023';
    END IF;
    guest := request.guest_name;
  END IF;
  IF guest IS NULL OR char_length(guest) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Enter the guest name' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.pool_visits (guest_name, pass_type, amount, payment_method, notes, checkin_request_id)
  VALUES (guest, p_pass_type, fixed_rate, p_payment_method, p_notes, p_checkin_request)
  RETURNING id INTO visit_id;

  IF p_checkin_request IS NOT NULL THEN
    UPDATE public.pool_checkin_requests SET completed_at = now() WHERE id = p_checkin_request;
  END IF;
  RETURN visit_id;
END $$;

REVOKE ALL ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) TO authenticated;
