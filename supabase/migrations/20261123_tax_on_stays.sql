-- =====================================================================================
-- Tax on room stays: split VAT, NHIL, GETFund and Tourism levy when a stay is settled at check-out.
-- Before this, checkout_settlement_post() credited the whole room bill to 4000 and every extra to 4400, so the tax
-- on the hotel's biggest source of revenue was never set aside for the authorities. Now:
--   * room charge + late-check-out fee are split as the 'rooms' department
--   * each extra is split by what it is (restaurant / bar / pool / other service) using the rates in hotel_settings
--   * the net still posts to 4000 (rooms) and 4400 (extras); each tax component posts to its own payable account
--   * the journal still balances: net + tax = the amount credited before
-- Payments, deposits and the 2200 / 1100 handling are unchanged. Needs 20261113 and 20261122.
-- Safe to run more than once.
-- =====================================================================================

-- Which tax department a folio line belongs to.
CREATE OR REPLACE FUNCTION public.tax_department(p_source TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE lower(coalesce(p_source, '')) WHEN 'restaurant' THEN 'restaurant' WHEN 'bar' THEN 'bar'
                                            WHEN 'pool' THEN 'pool' WHEN 'rooms' THEN 'rooms' ELSE 'services' END;
$$;

CREATE OR REPLACE FUNCTION public.checkout_settlement_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  m TEXT := public.normalize_method(NEW.payment_method); lines JSONB := '[]'::jsonb; rev NUMERIC;
  ex NUMERIC := COALESCE(NEW.extras_total, 0); refund NUMERIC := 0;
  split JSONB; comp JSONB; grp RECORD; ex_net NUMERIC := 0; ex_listed NUMERIC := 0;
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

  -- Rooms: net to 4000, each tax to its own payable account.
  IF rev > 0 THEN
    split := public.tax_split(rev, 'rooms');
    lines := lines || jsonb_build_array(jsonb_build_object('code', '4000', 'credit', (split ->> 'net')::NUMERIC));
    FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
      IF (comp ->> 'amount')::NUMERIC > 0 THEN
        lines := lines || jsonb_build_array(jsonb_build_object('code', comp ->> 'account', 'credit', (comp ->> 'amount')::NUMERIC));
      END IF;
    END LOOP;
  END IF;

  -- Extras: add up each tax department's lines, split each once; the net of all of them goes to 4400.
  IF ex > 0 THEN
    FOR grp IN
      SELECT public.tax_department(x ->> 'source') AS dept, SUM(COALESCE((x ->> 'amount')::NUMERIC, 0)) AS amount
      FROM jsonb_array_elements(COALESCE(NEW.extras, '[]'::jsonb)) x GROUP BY 1
    LOOP
      ex_listed := ex_listed + grp.amount;
      split := public.tax_split(grp.amount, grp.dept);
      ex_net := ex_net + (split ->> 'net')::NUMERIC;
      FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
        IF (comp ->> 'amount')::NUMERIC > 0 THEN
          lines := lines || jsonb_build_array(jsonb_build_object('code', comp ->> 'account', 'credit', (comp ->> 'amount')::NUMERIC));
        END IF;
      END LOOP;
    END LOOP;
    ex_net := ex_net + (ex - ex_listed);   -- anything not itemised stays untaxed so the journal still balances
    IF ex_net > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4400', 'credit', ex_net)); END IF;
  END IF;

  IF NEW.balance < -0.009 THEN
    refund := -NEW.balance;   -- deposit larger than the bill: the excess goes back to the guest
    lines := lines || jsonb_build_array(jsonb_build_object('code', '1000', 'credit', refund));
  END IF;
  IF jsonb_array_length(lines) >= 2 THEN
    PERFORM public.gl_post(COALESCE(NEW.check_out_date::DATE, current_date), 'Check-out settlement: ' || NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, lines);
  END IF;
  RETURN NEW;
END $$;

NOTIFY pgrst, 'reload schema';
