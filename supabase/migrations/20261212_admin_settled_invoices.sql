-- Administrators may edit and delete invoices that were settled at check-out or already have payments.
--
-- Payments are NEVER removed. A payment is a cash-book and ledger record (payments, general ledger, End of Day,
-- the check-out settlement); the invoice is only the bill. Deleting a bill leaves the money trail intact.
--
-- 1. invoice_receipts no longer blocks deleting its invoice (the receipt keeps its stay_id and invoice number).
-- 2. invoice_stay_guard lets an administrator delete an invoice that has payments or a settlement,
--    except a bill with payments on a guest who has NOT checked out yet (checkout would then lose sight of the payment).
-- 3. admin_edit_settled_invoice edits the lines and amounts of a settled invoice. The settlement and the ledger are not changed;
--    the difference shows as a balance due, which is paid from Billing like any other invoice payment.
ALTER TABLE public.invoice_receipts DROP CONSTRAINT IF EXISTS invoice_receipts_invoice_id_fkey;

CREATE OR REPLACE FUNCTION public.invoice_stay_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE paid NUMERIC;
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.stay_id IS NOT NULL AND (public.stay_amount_paid(OLD.stay_id) > 0 OR OLD.settlement_id IS NOT NULL) THEN
      IF NOT public.app_is_admin() THEN
        RAISE EXCEPTION 'Invoices with payments or checkout settlements can only be deleted by an administrator' USING ERRCODE = '42501';
      END IF;
      IF OLD.settlement_id IS NULL AND EXISTS (SELECT 1 FROM public.invoice_receipts WHERE stay_id = OLD.stay_id) THEN
        RAISE EXCEPTION 'This guest has paid on this invoice and has not checked out yet. Check the guest out first, then delete the invoice.' USING ERRCODE = '42501';
      END IF;
    END IF;
    RETURN OLD;
  END IF;
  IF TG_OP = 'UPDATE' AND (NEW.stay_id,NEW.guest_id,NEW.room_id,NEW.legacy_paid) IS DISTINCT FROM
    (OLD.stay_id,OLD.guest_id,OLD.room_id,OLD.legacy_paid) THEN
    RAISE EXCEPTION 'Invoice stay identity and opening payment credit cannot be changed' USING ERRCODE = '42501';
  END IF;
  IF NEW.stay_id IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN NEW.legacy_paid := 0; END IF;
  paid := public.stay_amount_paid(NEW.stay_id);
  NEW.amount_paid := round(paid,2);
  NEW.balance_due := round(NEW.amount - paid,2);
  IF NEW.status = 'Cancelled' THEN
    IF paid > 0 OR NEW.settlement_id IS NOT NULL THEN RAISE EXCEPTION 'A paid or settled invoice cannot be cancelled'; END IF;
  ELSE
    NEW.status := CASE WHEN NEW.balance_due <= 0 THEN 'Paid' WHEN paid > 0 THEN 'Partially Paid' ELSE 'Pending' END;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.invoice_stay_guard() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_edit_settled_invoice(p_id BIGINT, p_invoice JSONB, p_items JSONB)
RETURNS public.invoices LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE bill public.invoices%ROWTYPE; nights_count INTEGER; rate NUMERIC; extras NUMERIC; entry JSONB;
BEGIN
  IF NOT (public.app_is_active_staff() AND public.app_is_admin()) THEN
    RAISE EXCEPTION 'Only an administrator can edit a settled invoice' USING ERRCODE = '42501'; END IF;
  SELECT * INTO bill FROM public.invoices WHERE id = p_id FOR UPDATE;
  IF bill.id IS NULL THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF bill.settlement_id IS NULL THEN RAISE EXCEPTION 'This invoice is not settled; edit it from Billing as usual'; END IF;
  IF bill.status = 'Cancelled' THEN RAISE EXCEPTION 'A cancelled invoice cannot be edited'; END IF;
  nights_count := (p_invoice->>'nights')::INTEGER; rate := (p_invoice->>'room_rate')::NUMERIC;
  IF nights_count IS NULL OR rate IS NULL OR nights_count NOT BETWEEN 1 AND 3650 OR rate NOT BETWEEN 0 AND 99999999.99
    OR round(rate,2) <> rate OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Check the invoice room charges and items'; END IF;
  IF jsonb_array_length(p_items) > 500 OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_items) item WHERE nullif(btrim(item->>'name'),'') IS NULL
    OR char_length(item->>'name') > 250 OR item->>'price' IS NULL OR (item->>'price')::NUMERIC NOT BETWEEN 0 AND 99999999.99
    OR round((item->>'price')::NUMERIC,2) <> (item->>'price')::NUMERIC) THEN RAISE EXCEPTION 'Check the invoice item descriptions and prices'; END IF;
  SELECT coalesce(sum((item->>'price')::NUMERIC),0) INTO extras FROM jsonb_array_elements(p_items) item;
  UPDATE public.invoices SET nights = nights_count, room_rate = rate, room_total = round(nights_count*rate,2),
    service_total = extras, amount = round(nights_count*rate + extras,2),
    check_out_date = coalesce(p_invoice->>'check_out_date', check_out_date),
    has_service_items = jsonb_array_length(p_items) > 0, updated_at = now()
    WHERE id = bill.id;
  DELETE FROM public.invoice_items WHERE invoice_id = bill.id;
  FOR entry IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO public.invoice_items(invoice_id,item_name,item_price,item_date,item_type,source,source_id)
    VALUES(bill.id,entry->>'name',(entry->>'price')::NUMERIC,entry->>'date','service',coalesce(entry->>'source','invoice'),entry->>'source_id');
  END LOOP;
  SELECT * INTO bill FROM public.invoices WHERE id = p_id;
  RETURN bill;
END $$;
REVOKE ALL ON FUNCTION public.admin_edit_settled_invoice(BIGINT,JSONB,JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_edit_settled_invoice(BIGINT,JSONB,JSONB) TO authenticated;
