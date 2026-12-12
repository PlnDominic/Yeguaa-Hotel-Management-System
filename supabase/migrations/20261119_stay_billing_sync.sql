BEGIN;

ALTER TABLE public.invoices
  ADD COLUMN IF NOT EXISTS stay_id UUID,
  ADD COLUMN IF NOT EXISTS room_id BIGINT REFERENCES public.rooms(id),
  ADD COLUMN IF NOT EXISTS settlement_id UUID UNIQUE REFERENCES public.checkout_settlements(id),
  ADD COLUMN IF NOT EXISTS amount_paid NUMERIC(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS balance_due NUMERIC(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS legacy_paid NUMERIC(14,2) NOT NULL DEFAULT 0;
ALTER TABLE public.invoice_items ADD COLUMN IF NOT EXISTS source TEXT,
  ADD COLUMN IF NOT EXISTS source_id TEXT;
ALTER TABLE public.checkout_settlements ADD COLUMN IF NOT EXISTS billing_paid_applied NUMERIC(14,2) NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS public.invoice_receipts (
  id UUID PRIMARY KEY,
  invoice_id BIGINT NOT NULL REFERENCES public.invoices(id),
  stay_id UUID NOT NULL,
  amount NUMERIC(14,2) NOT NULL CHECK (amount > 0),
  method TEXT NOT NULL CHECK (method IN ('cash','mobile_money','card','bank')),
  reference TEXT,
  received_by UUID NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS invoice_receipts_stay ON public.invoice_receipts(stay_id);
ALTER TABLE public.invoice_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.invoice_receipts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.invoice_receipts TO authenticated;
CREATE POLICY invoice_receipts_read ON public.invoice_receipts FOR SELECT TO authenticated USING (public.app_is_active_staff());
CREATE TRIGGER invoice_receipts_immutable BEFORE UPDATE OR DELETE ON public.invoice_receipts
  FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

UPDATE public.invoices i SET stay_id=s.stay_id, room_id=s.room_id, settlement_id=s.id
FROM public.checkout_settlements s
WHERE s.stay_id IS NOT NULL AND s.guest_id=i.guest_id AND left(i.check_in_date,10)=left(s.check_in_date::TEXT,10)
  AND (SELECT count(*) FROM public.invoices other WHERE other.guest_id=i.guest_id AND left(other.check_in_date,10)=left(i.check_in_date,10))=1
  AND (SELECT count(*) FROM public.checkout_settlements other WHERE other.guest_id=s.guest_id AND left(other.check_in_date::TEXT,10)=left(s.check_in_date::TEXT,10))=1;

UPDATE public.invoices i SET stay_id = g.folio_stay_id, room_id = r.id,
  legacy_paid = CASE WHEN i.status = 'Paid' THEN i.amount ELSE 0 END
FROM public.guests g JOIN public.rooms r ON r.id::TEXT = g.room
WHERE i.stay_id IS NULL AND i.guest_id = g.id AND g.folio_stay_id IS NOT NULL
  AND left(i.check_in_date,10) = left(g.check_in::TEXT,10)
  AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements settled WHERE settled.guest_id=g.id
    AND left(settled.check_in_date::TEXT,10)=left(i.check_in_date,10))
  AND (SELECT count(*) FROM public.invoices other WHERE other.guest_id = g.id
    AND left(other.check_in_date,10) = left(i.check_in_date,10)) = 1;
CREATE UNIQUE INDEX IF NOT EXISTS invoices_one_per_stay ON public.invoices(stay_id) WHERE stay_id IS NOT NULL;

ALTER FUNCTION public.checkout_folio(BIGINT) RENAME TO checkout_folio_before_billing;
REVOKE ALL ON FUNCTION public.checkout_folio_before_billing(BIGINT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.stay_amount_paid(p_stay UUID) RETURNS NUMERIC
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE settled public.checkout_settlements%ROWTYPE; paid NUMERIC; legacy NUMERIC; room_key BIGINT; folio JSONB;
BEGIN
  SELECT coalesce(sum(amount),0) INTO paid FROM public.invoice_receipts WHERE stay_id = p_stay;
  SELECT coalesce(max(legacy_paid),0) INTO legacy FROM public.invoices WHERE stay_id = p_stay;
  SELECT * INTO settled FROM public.checkout_settlements WHERE stay_id = p_stay;
  IF FOUND THEN RETURN settled.deposit_paid + settled.payment_received + paid - settled.billing_paid_applied + least(settled.balance,0); END IF;
  SELECT room_id INTO room_key FROM public.invoices WHERE stay_id = p_stay;
  IF room_key IS NULL THEN RETURN paid + legacy; END IF;
  BEGIN
    folio := public.checkout_folio_before_billing(room_key);
  EXCEPTION WHEN invalid_parameter_value OR insufficient_privilege THEN RETURN paid + legacy;
  END;
  IF (folio->>'stay_id')::UUID IS DISTINCT FROM p_stay THEN RETURN paid + legacy; END IF;
  RETURN paid + greatest(legacy,coalesce((folio->>'deposit_paid')::NUMERIC,0));
END $$;
REVOKE ALL ON FUNCTION public.stay_amount_paid(UUID) FROM PUBLIC, anon, authenticated;

CREATE UNIQUE INDEX IF NOT EXISTS invoice_item_source_once ON public.invoice_items(invoice_id,source,source_id)
  WHERE source IN ('restaurant','service');

CREATE OR REPLACE FUNCTION public.sync_stay_invoice_extras(p_room BIGINT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE folio JSONB; bill public.invoices%ROWTYPE; line JSONB; item_total NUMERIC; changed BOOLEAN:=false;
BEGIN
  PERFORM 1 FROM public.rooms WHERE id=p_room FOR UPDATE;
  BEGIN folio:=public.checkout_folio_before_billing(p_room);
  EXCEPTION WHEN invalid_parameter_value THEN RETURN; END;
  SELECT * INTO bill FROM public.invoices WHERE stay_id=(folio->>'stay_id')::UUID AND status<>'Cancelled';
  IF NOT FOUND OR bill.settlement_id IS NOT NULL THEN RETURN; END IF;
  SELECT coalesce(sum(item_price),0) INTO item_total FROM public.invoice_items WHERE invoice_id=bill.id;
  IF bill.service_total>item_total THEN
    INSERT INTO public.invoice_items(invoice_id,item_name,item_price,source)
      VALUES(bill.id,'Invoice charges',bill.service_total-item_total,'invoice');
    changed:=true;
  END IF;
  DELETE FROM public.invoice_items item WHERE invoice_id=bill.id AND source IN ('service','restaurant')
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(folio->'extras') extra
      WHERE extra->>'source'=item.source AND extra->>'source_id'=item.source_id);
  changed:=changed OR FOUND;
  FOR line IN SELECT * FROM jsonb_array_elements(folio->'extras') LOOP
    INSERT INTO public.invoice_items AS item(invoice_id,item_name,item_price,item_date,source,source_id)
    VALUES(bill.id,line->>'description',(line->>'amount')::NUMERIC,current_date::TEXT,line->>'source',line->>'source_id')
    ON CONFLICT (invoice_id,source,source_id) WHERE source IN ('restaurant','service')
    DO UPDATE SET item_price=excluded.item_price,item_name=excluded.item_name
    WHERE (item.item_price,item.item_name) IS DISTINCT FROM (excluded.item_price,excluded.item_name);
    changed:=changed OR FOUND;
  END LOOP;
  SELECT coalesce(sum(item_price),0) INTO item_total FROM public.invoice_items WHERE invoice_id=bill.id;
  IF changed OR (bill.service_total,bill.amount) IS DISTINCT FROM (item_total,bill.room_total+item_total) THEN
    UPDATE public.invoices SET service_total=item_total,amount=room_total+item_total,
      has_service_items=item_total>0,updated_at=now() WHERE id=bill.id;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.sync_stay_invoice_extras(BIGINT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_billing_invoices() RETURNS SETOF public.invoices
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE bill public.invoices%ROWTYPE; paid NUMERIC;
BEGIN
  IF NOT public.app_notification_scope('manage_billing', ARRAY['frontdesk','finance','accounting']) THEN RAISE EXCEPTION 'Billing access is required' USING ERRCODE='42501'; END IF;
  PERFORM public.sync_stay_invoice_extras(i.room_id) FROM public.invoices i
    WHERE i.stay_id IS NOT NULL AND i.settlement_id IS NULL ORDER BY i.room_id;
  FOR bill IN SELECT * FROM public.invoices ORDER BY created_at DESC LOOP
    IF bill.stay_id IS NOT NULL THEN
      paid:=public.stay_amount_paid(bill.stay_id);
      bill.amount_paid:=paid; bill.balance_due:=bill.amount-paid;
      IF bill.status<>'Cancelled' THEN
        bill.status:=CASE WHEN bill.balance_due<=0 THEN 'Paid' WHEN paid>0 THEN 'Partially Paid' ELSE 'Pending' END;
      END IF;
    END IF;
    RETURN NEXT bill;
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION public.get_billing_invoices() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_billing_invoices() TO authenticated;

CREATE OR REPLACE FUNCTION public.invoice_stay_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE paid NUMERIC;
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.stay_id IS NOT NULL AND (public.stay_amount_paid(OLD.stay_id) > 0 OR OLD.settlement_id IS NOT NULL) THEN
      RAISE EXCEPTION 'Invoices with payments or checkout settlements cannot be deleted separately' USING ERRCODE = '42501';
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
CREATE TRIGGER invoice_stay_guard BEFORE INSERT OR UPDATE OR DELETE ON public.invoices
  FOR EACH ROW EXECUTE FUNCTION public.invoice_stay_guard();

CREATE OR REPLACE FUNCTION public.checkout_folio(p_room BIGINT) RETURNS JSONB
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = '' AS $$
DECLARE folio JSONB; bill public.invoices%ROWTYPE; paid NUMERIC; lines JSONB; missing NUMERIC;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  PERFORM public.sync_stay_invoice_extras(p_room);
  folio := public.checkout_folio_before_billing(p_room);
  SELECT * INTO bill FROM public.invoices WHERE stay_id = (folio->>'stay_id')::UUID AND status <> 'Cancelled';
  IF NOT FOUND THEN RETURN folio || jsonb_build_object('billing_paid',0); END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object('source',coalesce(item.source,'invoice'),
    'source_id',coalesce(item.source_id,item.id::TEXT),'description',item.item_name,'amount',item.item_price)), '[]'::JSONB)
    INTO lines FROM public.invoice_items item WHERE item.invoice_id = bill.id;
  SELECT greatest(bill.service_total - coalesce(sum(item_price),0),0) INTO missing
    FROM public.invoice_items WHERE invoice_id = bill.id;
  IF missing > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('source','invoice',
    'source_id',bill.id::TEXT,'description','Invoice charges','amount',missing)); END IF;
  lines := lines || (SELECT coalesce(jsonb_agg(extra),'[]'::JSONB) FROM jsonb_array_elements(folio->'extras') extra
    WHERE NOT EXISTS (SELECT 1 FROM public.invoice_items item WHERE item.invoice_id = bill.id
      AND item.source = extra->>'source' AND item.source_id = extra->>'source_id'));
  SELECT coalesce(sum((line->>'amount')::NUMERIC),0) INTO missing FROM jsonb_array_elements(lines) line;
  SELECT coalesce(sum(amount),0) + greatest(bill.legacy_paid-(folio->>'deposit_paid')::NUMERIC,0)
    INTO paid FROM public.invoice_receipts WHERE stay_id = bill.stay_id;
  RETURN folio || jsonb_build_object('invoice_id',bill.id,'room_rate',bill.room_rate,'nights',bill.nights,
    'room_total',bill.room_total,'extras',lines,'extras_total',missing,'billing_paid',paid,
    'deposit_paid',(folio->>'deposit_paid')::NUMERIC + paid);
END $$;
REVOKE ALL ON FUNCTION public.checkout_folio(BIGINT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.checkout_folio(BIGINT) TO authenticated;

CREATE OR REPLACE FUNCTION public.save_stay_invoice(p_invoice JSONB, p_items JSONB, p_id BIGINT DEFAULT NULL)
RETURNS public.invoices LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE guest public.guests%ROWTYPE; room public.rooms%ROWTYPE; bill public.invoices%ROWTYPE;
  stay UUID; invoice_key BIGINT; nights_count INTEGER; rate NUMERIC; extras NUMERIC; entry JSONB;
BEGIN
  IF NOT public.app_notification_scope('manage_billing', ARRAY['frontdesk','finance','accounting']) THEN RAISE EXCEPTION 'Billing access is required' USING ERRCODE = '42501'; END IF;
  SELECT * INTO guest FROM public.guests WHERE id = (p_invoice->>'guest_id')::UUID;
  IF guest.id IS NULL OR guest.folio_stay_id IS NULL THEN RAISE EXCEPTION 'Select a guest with a saved stay'; END IF;
  SELECT * INTO room FROM public.rooms WHERE id::TEXT = guest.room FOR UPDATE;
  stay := guest.folio_stay_id;
  IF p_id IS NOT NULL THEN
    SELECT * INTO bill FROM public.invoices WHERE id = p_id;
    IF bill.id IS NULL OR bill.guest_id IS DISTINCT FROM guest.id THEN RAISE EXCEPTION 'Invoice does not belong to this guest'; END IF;
    IF bill.stay_id IS NULL THEN RAISE EXCEPTION 'This legacy invoice needs its stay linked before it can be edited'; END IF;
    stay := coalesce(bill.stay_id,guest.folio_stay_id);
  ELSE
    SELECT * INTO bill FROM public.invoices WHERE stay_id = stay;
  END IF;
  IF EXISTS (SELECT 1 FROM public.checkout_settlements WHERE stay_id = stay) THEN
    RAISE EXCEPTION 'This stay has been settled. Record any outstanding payment from Billing.';
  END IF;
  IF room.id IS NULL OR stay IS DISTINCT FROM guest.folio_stay_id THEN RAISE EXCEPTION 'The guest stay changed. Refresh Billing.'; END IF;
  nights_count := (p_invoice->>'nights')::INTEGER; rate := (p_invoice->>'room_rate')::NUMERIC;
  IF nights_count NOT BETWEEN 1 AND 3650 OR rate NOT BETWEEN 0 AND 99999999.99 OR round(rate,2)<>rate OR nights_count IS NULL OR rate IS NULL
    OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Check the invoice room charges and items'; END IF;
  IF jsonb_array_length(p_items)>500 OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_items) item WHERE nullif(btrim(item->>'name'),'') IS NULL
    OR char_length(item->>'name')>250 OR (item->>'price')::NUMERIC NOT BETWEEN 0 AND 99999999.99
    OR round((item->>'price')::NUMERIC,2)<>(item->>'price')::NUMERIC OR item->>'price' IS NULL) THEN RAISE EXCEPTION 'Check the invoice item descriptions and prices'; END IF;
  SELECT coalesce(sum((item->>'price')::NUMERIC),0) INTO extras FROM jsonb_array_elements(p_items) item;
  IF bill.id IS NULL THEN
    INSERT INTO public.invoices(guest_id,stay_id,room_id,guest_name,room_number,room_name,check_in_date,check_out_date,
      room_type,nights,room_rate,room_total,service_total,amount,status,has_service_items)
    VALUES(guest.id,stay,room.id,guest.name,room.room_number::TEXT,room.room_number::TEXT,guest.folio_started_at::TEXT,
      p_invoice->>'check_out_date',room.type,nights_count,rate,round(nights_count*rate,2),extras,round(nights_count*rate+extras,2),
      'Pending',jsonb_array_length(p_items)>0) RETURNING id INTO invoice_key;
  ELSE
    UPDATE public.invoices SET nights=nights_count,room_rate=rate,room_total=round(nights_count*rate,2),
      service_total=extras,amount=round(nights_count*rate+extras,2),check_out_date=p_invoice->>'check_out_date',
      has_service_items=jsonb_array_length(p_items)>0,status='Pending',updated_at=now()
      WHERE id=bill.id RETURNING id INTO invoice_key;
    DELETE FROM public.invoice_items WHERE invoice_id=invoice_key;
  END IF;
  FOR entry IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO public.invoice_items(invoice_id,item_name,item_price,item_date,item_type,source,source_id)
    VALUES(invoice_key,entry->>'name',(entry->>'price')::NUMERIC,entry->>'date','service',entry->>'source',entry->>'source_id');
  END LOOP;
  PERFORM public.sync_stay_invoice_extras(room.id);
  UPDATE public.invoices SET updated_at=now() WHERE id=invoice_key RETURNING * INTO bill;
  RETURN bill;
END $$;
REVOKE ALL ON FUNCTION public.save_stay_invoice(JSONB,JSONB,BIGINT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_stay_invoice(JSONB,JSONB,BIGINT) TO authenticated;

CREATE OR REPLACE FUNCTION public.record_invoice_payment(p_invoice BIGINT,p_amount NUMERIC,p_method TEXT,
  p_reference TEXT,p_request UUID) RETURNS public.invoices
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE bill public.invoices%ROWTYPE; receipt public.invoice_receipts%ROWTYPE; method TEXT; credit TEXT; paid NUMERIC;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_finance() THEN
    RAISE EXCEPTION 'A manager or finance user must confirm invoice payments' USING ERRCODE = '42501'; END IF;
  SELECT * INTO bill FROM public.invoices WHERE id=p_invoice;
  IF bill.id IS NULL OR bill.stay_id IS NULL THEN RAISE EXCEPTION 'This invoice must be linked to a guest stay before receiving payment'; END IF;
  PERFORM 1 FROM public.rooms WHERE id=bill.room_id FOR UPDATE;
  PERFORM public.sync_stay_invoice_extras(bill.room_id);
  SELECT * INTO bill FROM public.invoices WHERE id=p_invoice FOR UPDATE;
  method := public.normalize_method(p_method); p_reference:=nullif(btrim(p_reference),'');
  SELECT * INTO receipt FROM public.invoice_receipts WHERE id=p_request;
  IF FOUND THEN
    IF (receipt.invoice_id,receipt.amount,receipt.method,receipt.reference) IS DISTINCT FROM
      (p_invoice,p_amount,method,p_reference) THEN RAISE EXCEPTION 'Payment retry details changed'; END IF;
    RETURN bill;
  END IF;
  paid := public.stay_amount_paid(bill.stay_id);
  IF bill.status='Cancelled' OR p_request IS NULL OR p_amount IS NULL OR p_amount <= 0 OR round(p_amount,2)<>p_amount
    OR p_amount > bill.amount-paid OR method NOT IN ('cash','mobile_money','card','bank')
    OR p_method IS NULL OR lower(p_method) NOT IN ('cash','mobile money','mobile_money','card','bank transfer','bank')
    OR char_length(p_reference)>100 OR (method<>'cash' AND p_reference IS NULL) THEN RAISE EXCEPTION 'Check the payment amount, method and reference'; END IF;
  INSERT INTO public.invoice_receipts(id,invoice_id,stay_id,amount,method,reference,received_by)
    VALUES(p_request,bill.id,bill.stay_id,p_amount,method,p_reference,auth.uid());
  INSERT INTO public.payments(department,method,amount,reference,payer,source_table,source_id,received_by,post_ledger)
    VALUES('rooms',method,p_amount,p_reference,bill.guest_name,'invoice_receipts',p_request::TEXT,auth.uid(),false);
  credit := CASE WHEN EXISTS (SELECT 1 FROM public.checkout_settlements WHERE stay_id=bill.stay_id) THEN '1100' ELSE '2200' END;
  PERFORM public.gl_post(current_date,'Invoice payment: '||bill.guest_name,'invoice_receipts',p_request::TEXT,
    jsonb_build_array(jsonb_build_object('code',public.method_account(method),'debit',p_amount),jsonb_build_object('code',credit,'credit',p_amount)));
  UPDATE public.invoices SET updated_at=now() WHERE id=bill.id RETURNING * INTO bill;
  RETURN bill;
END $$;
REVOKE ALL ON FUNCTION public.record_invoice_payment(BIGINT,NUMERIC,TEXT,TEXT,UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_invoice_payment(BIGINT,NUMERIC,TEXT,TEXT,UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.checkout_billing_credit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  SELECT coalesce(sum(amount),0)
    INTO NEW.billing_paid_applied FROM public.invoice_receipts WHERE stay_id=NEW.stay_id;
  RETURN NEW;
END $$;
CREATE TRIGGER checkout_billing_credit BEFORE INSERT ON public.checkout_settlements FOR EACH ROW EXECUTE FUNCTION public.checkout_billing_credit();

CREATE OR REPLACE FUNCTION public.apply_settlement_invoice(settled public.checkout_settlements) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE bill public.invoices%ROWTYPE; room public.rooms%ROWTYPE; invoice_key BIGINT; line JSONB;
BEGIN
  SELECT * INTO room FROM public.rooms WHERE id=settled.room_id;
  SELECT * INTO bill FROM public.invoices WHERE stay_id=settled.stay_id;
  IF bill.id IS NULL THEN
    INSERT INTO public.invoices(guest_id,stay_id,room_id,settlement_id,guest_name,room_number,check_in_date,check_out_date,
      room_type,nights,room_rate,room_total,service_total,amount,status,has_service_items)
    VALUES((SELECT id FROM public.guests WHERE id=settled.guest_id),settled.stay_id,room.id,settled.id,settled.guest_name,
      coalesce(room.room_number::TEXT,settled.room_id::TEXT,'Unknown'),settled.check_in_date::TEXT,
      settled.check_out_date::TEXT,coalesce(room.type,'Standard'),settled.nights,settled.room_rate,settled.room_total,settled.extras_total+settled.late_checkout_fee,
      settled.total_due,'Pending',settled.extras_total+settled.late_checkout_fee>0) RETURNING id INTO invoice_key;
  ELSE
    UPDATE public.invoices SET settlement_id=settled.id,nights=settled.nights,room_rate=settled.room_rate,room_total=settled.room_total,
      service_total=settled.extras_total+settled.late_checkout_fee,amount=settled.total_due,check_out_date=settled.check_out_date::TEXT,
      has_service_items=settled.extras_total+settled.late_checkout_fee>0,status='Pending',updated_at=now()
      WHERE id=bill.id RETURNING id INTO invoice_key;
    DELETE FROM public.invoice_items WHERE invoice_id=invoice_key;
  END IF;
  FOR line IN SELECT * FROM jsonb_array_elements(settled.extras) LOOP
    INSERT INTO public.invoice_items(invoice_id,item_name,item_price,item_date,source,source_id)
      VALUES(invoice_key,line->>'description',(line->>'amount')::NUMERIC,settled.check_out_date::DATE::TEXT,line->>'source',line->>'source_id');
  END LOOP;
  IF settled.late_checkout_fee>0 THEN
    INSERT INTO public.invoice_items(invoice_id,item_name,item_price,item_date,source,source_id)
      VALUES(invoice_key,'Late check-out',settled.late_checkout_fee,settled.check_out_date::DATE::TEXT,'checkout',settled.id::TEXT);
  END IF;
  RETURN;
END $$;
REVOKE ALL ON FUNCTION public.apply_settlement_invoice(public.checkout_settlements) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.checkout_invoice_sync() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  PERFORM public.apply_settlement_invoice(NEW);
  RETURN NEW;
END $$;
CREATE TRIGGER zz_checkout_invoice_sync AFTER INSERT ON public.checkout_settlements FOR EACH ROW EXECUTE FUNCTION public.checkout_invoice_sync();
REVOKE ALL ON FUNCTION public.checkout_billing_credit(),public.checkout_invoice_sync() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.cancel_stay_invoice(p_invoice BIGINT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE bill public.invoices%ROWTYPE;
BEGIN
  IF NOT public.app_notification_scope('manage_billing', ARRAY['frontdesk','finance','accounting']) THEN RAISE EXCEPTION 'Billing access is required' USING ERRCODE = '42501'; END IF;
  SELECT * INTO bill FROM public.invoices WHERE id=p_invoice;
  PERFORM 1 FROM public.rooms WHERE id=bill.room_id FOR UPDATE;
  IF bill.id IS NULL THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF bill.stay_id IS NOT NULL AND (public.stay_amount_paid(bill.stay_id)>0 OR bill.settlement_id IS NOT NULL) THEN
    RAISE EXCEPTION 'An invoice with payments or a settlement cannot be cancelled'; END IF;
  UPDATE public.invoices SET status='Cancelled',updated_at=now() WHERE id=p_invoice;
END $$;
REVOKE ALL ON FUNCTION public.cancel_stay_invoice(BIGINT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_stay_invoice(BIGINT) TO authenticated;
REVOKE INSERT,UPDATE ON public.invoices,public.invoice_items FROM authenticated;

DO $$
DECLARE settled public.checkout_settlements%ROWTYPE; target_table TEXT;
BEGIN
  FOR settled IN SELECT * FROM public.checkout_settlements WHERE stay_id IS NOT NULL LOOP
    IF NOT EXISTS (SELECT 1 FROM public.invoices i WHERE i.stay_id IS NULL AND i.guest_id=settled.guest_id
      AND left(i.check_in_date,10)=left(settled.check_in_date::TEXT,10)) THEN
      PERFORM public.apply_settlement_invoice(settled);
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname='supabase_realtime') THEN
    FOREACH target_table IN ARRAY ARRAY['invoices','invoice_items','restaurant_orders','service_requests'] LOOP
      IF NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname='supabase_realtime' AND schemaname='public' AND tablename=target_table) THEN
        EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I',target_table);
      END IF;
    END LOOP;
  END IF;
END $$;

COMMIT;
