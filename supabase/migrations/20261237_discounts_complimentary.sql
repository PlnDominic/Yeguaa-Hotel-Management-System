-- =====================================================================================
-- Discounts and complimentary items for food, drinks and the pool.
--
-- Food and drinks (restaurant_orders, used by the restaurant, the bars and the order screen):
--   gross_amount     what the items cost before any adjustment
--   discount_amount  money taken off (for a complimentary order, the whole gross amount)
--   is_complimentary the order is on the house (total_amount is 0)
--   adjustment_reason  required whenever a discount or complimentary is given
--   adjusted_by      who gave it (set by the database, cannot be faked)
--   total_amount stays what the guest pays, so payments, the ledger and reports keep working.
--   A complimentary order has a total of 0, so no payment is posted for it; stock is still used.
--
-- Pool: the standard rate stays GH₵30.00. Child and Female rates are GH₵25.00. Complimentary is GH₵0.00 and needs a reason in Notes.
--   Complimentary pool entries are already listed as "free entry" in the red-flag alerts.
--
-- Safe to run more than once. Needs 20261225 (pool fixed rate) and 20261204 (own orders).
-- =====================================================================================

ALTER TABLE public.restaurant_orders
  ADD COLUMN IF NOT EXISTS gross_amount       NUMERIC(12, 2),
  ADD COLUMN IF NOT EXISTS discount_amount    NUMERIC(12, 2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS is_complimentary   BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS adjustment_reason  TEXT,
  ADD COLUMN IF NOT EXISTS adjusted_by        UUID;

CREATE OR REPLACE FUNCTION public.restaurant_orders_adjustment_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE gross NUMERIC(12, 2);
BEGIN
  IF TG_OP = 'UPDATE' THEN
    -- once an order is made, its discount can only be changed by a manager
    IF (NEW.discount_amount IS DISTINCT FROM OLD.discount_amount
        OR NEW.is_complimentary IS DISTINCT FROM OLD.is_complimentary OR NEW.adjustment_reason IS DISTINCT FROM OLD.adjustment_reason
        OR NEW.adjusted_by IS DISTINCT FROM OLD.adjusted_by)
       AND current_user IN ('anon', 'authenticated') AND NOT public.app_is_manager() THEN
      RAISE EXCEPTION 'Only a manager can change a discount after the order is made' USING ERRCODE = '42501';
    END IF;
    IF NEW.is_complimentary IS NOT DISTINCT FROM OLD.is_complimentary AND NEW.discount_amount IS NOT DISTINCT FROM OLD.discount_amount THEN
      -- items edited on an adjusted order: keep the discount, work the new total out from the new gross amount
      IF NEW.is_complimentary THEN
        IF NEW.gross_amount IS NOT NULL THEN NEW.discount_amount := NEW.gross_amount; END IF;
        NEW.total_amount := 0;
      ELSIF NEW.discount_amount > 0 THEN
        NEW.total_amount := GREATEST(COALESCE(NEW.gross_amount, OLD.gross_amount) - NEW.discount_amount, 0);
      ELSIF NEW.total_amount IS DISTINCT FROM OLD.total_amount THEN
        NEW.gross_amount := NEW.total_amount;
      END IF;
      RETURN NEW;
    END IF;
  END IF;

  NEW.discount_amount := ROUND(COALESCE(NEW.discount_amount, 0), 2);
  IF NEW.discount_amount < 0 THEN
    RAISE EXCEPTION 'A discount cannot be negative' USING ERRCODE = '22023';
  END IF;

  IF NEW.is_complimentary OR NEW.discount_amount > 0 THEN
    IF char_length(btrim(COALESCE(NEW.adjustment_reason, ''))) < 5 THEN
      RAISE EXCEPTION 'Give a reason (at least 5 characters) for the % ', CASE WHEN NEW.is_complimentary THEN 'complimentary order' ELSE 'discount' END USING ERRCODE = '22023';
    END IF;
    gross := ROUND(COALESCE(NEW.gross_amount, COALESCE(NEW.total_amount, 0) + NEW.discount_amount), 2);
    IF NEW.is_complimentary THEN
      NEW.discount_amount := gross;
      NEW.total_amount := 0;
    ELSE
      IF NEW.discount_amount > gross THEN
        RAISE EXCEPTION 'The discount cannot be more than the order total' USING ERRCODE = '22023';
      END IF;
      NEW.total_amount := gross - NEW.discount_amount;
    END IF;
    NEW.gross_amount := gross;
    IF auth.uid() IS NOT NULL THEN NEW.adjusted_by := auth.uid(); END IF;
  ELSE
    NEW.is_complimentary := false;
    NEW.adjustment_reason := NULL;
    NEW.adjusted_by := NULL;
    NEW.gross_amount := COALESCE(NEW.gross_amount, NEW.total_amount);
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS restaurant_orders_adjustment_trg ON public.restaurant_orders;
CREATE TRIGGER restaurant_orders_adjustment_trg BEFORE INSERT OR UPDATE ON public.restaurant_orders
  FOR EACH ROW EXECUTE FUNCTION public.restaurant_orders_adjustment_guard();

-- Pool rates ---------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.record_pool_payment(
  p_guest_name TEXT, p_pass_type TEXT, p_amount NUMERIC, p_payment_method TEXT,
  p_notes TEXT DEFAULT NULL, p_checkin_request UUID DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  visit_id UUID;
  guest TEXT := btrim(p_guest_name);
  request public.pool_checkin_requests%ROWTYPE;
  rate NUMERIC;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can record pool payments' USING ERRCODE = '42501';
  END IF;
  IF p_payment_method IS NULL OR p_payment_method NOT IN ('Cash', 'Mobile Money', 'Card') THEN
    RAISE EXCEPTION 'A valid payment method is required' USING ERRCODE = '22023';
  END IF;
  rate := CASE p_pass_type
    WHEN 'Pool Entry' THEN 30.00
    WHEN 'Child Rate' THEN 25.00
    WHEN 'Female Rate' THEN 25.00
    WHEN 'Complimentary' THEN 0.00
    WHEN 'Adult Day Pass' THEN 30.00 WHEN 'Child Day Pass' THEN 30.00
    WHEN 'Family Pass (4)' THEN 30.00 WHEN 'Weekend Special' THEN 30.00
    ELSE NULL END;
  IF rate IS NULL THEN
    RAISE EXCEPTION 'Choose a valid pool rate' USING ERRCODE = '22023';
  END IF;
  IF p_amount IS DISTINCT FROM rate THEN
    RAISE EXCEPTION 'The % rate is fixed at GH₵%', p_pass_type, to_char(rate, 'FM999990.00') USING ERRCODE = '22023';
  END IF;
  IF p_pass_type = 'Complimentary' AND char_length(btrim(COALESCE(p_notes, ''))) < 5 THEN
    RAISE EXCEPTION 'Give a reason (at least 5 characters) for the complimentary entry' USING ERRCODE = '22023';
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
  VALUES (guest, p_pass_type, rate, p_payment_method, p_notes, p_checkin_request)
  RETURNING id INTO visit_id;

  IF p_checkin_request IS NOT NULL THEN
    UPDATE public.pool_checkin_requests SET completed_at = now() WHERE id = p_checkin_request;
  END IF;
  RETURN visit_id;
END $$;

REVOKE ALL ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) TO authenticated;
