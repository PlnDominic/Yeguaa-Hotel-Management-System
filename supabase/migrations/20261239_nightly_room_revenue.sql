-- =====================================================================================
-- Room revenue by the night.
--   * Each night of a stay is booked as soon as it starts, paid or not: Dr 1100 receivable, Cr 4000 rooms and the taxes.
--   * Check-out clears that receivable and books only the difference from the final bill, so no night is counted twice.
--   * Check-out bills calendar nights (Monday to Thursday is 3).
--   * Running this file also books the past nights of every guest who is in the house now.
-- Needs 20261209 and 20261123. Safe to run more than once. Deploy the app together with it.
-- =====================================================================================

CREATE TABLE IF NOT EXISTS public.room_night_postings (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  stay_id UUID NOT NULL,
  night DATE NOT NULL,
  room_id BIGINT,
  amount NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  guest_name TEXT,
  room_number TEXT,
  room_type TEXT,
  night_no INTEGER,
  nights_planned INTEGER,
  list_rate NUMERIC(12, 2),
  net NUMERIC(12, 2),
  tax NUMERIC(12, 2),
  taxes JSONB,
  checked_in_by TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (stay_id, night)
);
ALTER TABLE public.room_night_postings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS room_night_postings_read ON public.room_night_postings;
CREATE POLICY room_night_postings_read ON public.room_night_postings FOR SELECT TO authenticated USING (public.app_is_active_staff());
REVOKE ALL ON public.room_night_postings FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.room_night_postings TO authenticated;

-- Who checked the guest in. Earlier check-ins stay blank.
ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS checked_in_by UUID;
ALTER TABLE public.guests ALTER COLUMN checked_in_by SET DEFAULT auth.uid();

-- Books every night not yet booked, for one room or all of them. The day a guest is due to leave is not a night
-- (unless they arrived that day); if they stay on, the next run books it.
CREATE OR REPLACE FUNCTION public.post_room_nights_internal(p_room BIGINT DEFAULT NULL) RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  s RECORD; d DATE; today DATE := (now() AT TIME ZONE 'Africa/Accra')::DATE; pid UUID; split JSONB; comp JSONB; lines JSONB;
  entry DATE; done INTEGER := 0; no INTEGER; planned INTEGER; listed NUMERIC; by_name TEXT; memo TEXT;
BEGIN
  FOR s IN
    SELECT g.room_id, coalesce(g.folio_stay_id, r.id) AS stay,
           (coalesce(g.folio_started_at, r.check_in_date) AT TIME ZONE 'Africa/Accra')::DATE AS arrived,
           (coalesce(r.check_out_date, g.check_out) AT TIME ZONE 'Africa/Accra')::DATE AS due,
           coalesce(i.room_rate, nullif(r.room_price, 0), nullif(g.agreed_rate, 0), rm.price) AS rate,
           t.kind AS kind, rm.room_number, rm.type AS room_type, coalesce(g.name, r.guest_name) AS guest_name,
           coalesce(public.room_rate_for(g.room_id, coalesce(CASE WHEN r.id IS NULL THEN g.stay_type ELSE r.stay_type END, 'overnight')), rm.price) AS list_rate,
           coalesce(g.checked_in_by, (SELECT c.checked_in_by FROM public.checkin_records c
                      WHERE c.room_id = g.room_id AND c.guest_name = g.name ORDER BY c.created_at DESC LIMIT 1)) AS checked_in_by
      FROM (SELECT DISTINCT ON (room) room::BIGINT AS room_id, name, checked_in_by, folio_stay_id, folio_started_at, check_out, agreed_rate, stay_type
              FROM public.guests WHERE status = 'Checked In' AND room ~ '^[0-9]+$' ORDER BY room, created_at DESC, id) g
      JOIN public.rooms rm ON rm.id = g.room_id
      LEFT JOIN LATERAL (SELECT * FROM public.reservations x WHERE x.room_id = g.room_id AND x.status = 'Checked In'
                          ORDER BY x.check_in_date DESC, x.id LIMIT 1) r ON true
      LEFT JOIN LATERAL (SELECT v.room_rate FROM public.invoices v WHERE v.stay_id = coalesce(g.folio_stay_id, r.id)
                          AND v.status <> 'Cancelled' LIMIT 1) i ON true
      LEFT JOIN public.stay_types t ON t.code = CASE WHEN r.id IS NULL THEN g.stay_type ELSE r.stay_type END
     WHERE p_room IS NULL OR g.room_id = p_room
  LOOP
    CONTINUE WHEN s.stay IS NULL OR s.arrived IS NULL OR coalesce(s.rate, 0) <= 0;
    CONTINUE WHEN EXISTS (SELECT 1 FROM public.checkout_settlements c WHERE c.stay_id = s.stay);
    FOR d IN SELECT gs::DATE FROM generate_series(s.arrived, CASE WHEN s.kind = 'flat' THEN least(s.arrived, today) ELSE today END, INTERVAL '1 day') gs LOOP
      CONTINUE WHEN d > s.arrived AND d = today AND s.due = today;
      split := public.tax_split(round(s.rate, 2), 'rooms');
      no := d - s.arrived + 1;
      planned := greatest(no, coalesce(s.due - s.arrived, 1));
      listed := coalesce(s.list_rate, s.rate);
      SELECT full_name INTO by_name FROM public.user_profiles WHERE user_id = s.checked_in_by;
      pid := NULL;
      INSERT INTO public.room_night_postings (stay_id, night, room_id, amount, guest_name, room_number, room_type, night_no,
          nights_planned, list_rate, net, tax, taxes, checked_in_by)
        VALUES (s.stay, d, s.room_id, round(s.rate, 2), s.guest_name, s.room_number::TEXT, s.room_type, no, planned, listed,
          (split ->> 'net')::NUMERIC, round(s.rate, 2) - (split ->> 'net')::NUMERIC, split -> 'components', by_name)
        ON CONFLICT (stay_id, night) DO NOTHING RETURNING id INTO pid;
      CONTINUE WHEN pid IS NULL;
      memo := 'Room night ' || no || ' of ' || planned || ': room ' || s.room_number || coalesce(' (' || s.room_type || ')', '')
        || ', ' || coalesce(s.guest_name, 'Guest') || ', ' || d || ', rate GHS ' || round(s.rate, 2)
        || CASE WHEN listed > s.rate THEN ', discount GHS ' || round(listed - s.rate, 2) ELSE '' END
        || ', net GHS ' || (split ->> 'net') || ', tax GHS ' || (round(s.rate, 2) - (split ->> 'net')::NUMERIC)
        || coalesce(', checked in by ' || by_name, '');
      lines := jsonb_build_array(jsonb_build_object('code', '1100', 'debit', round(s.rate, 2)),
                                 jsonb_build_object('code', '4000', 'credit', (split ->> 'net')::NUMERIC));
      FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
        IF (comp ->> 'amount')::NUMERIC > 0 THEN
          lines := lines || jsonb_build_array(jsonb_build_object('code', comp ->> 'account', 'credit', (comp ->> 'amount')::NUMERIC));
        END IF;
      END LOOP;
      -- A night in a month already closed is booked today instead.
      entry := CASE WHEN EXISTS (SELECT 1 FROM public.gl_periods p WHERE p.month = date_trunc('month', d)::DATE AND p.status = 'closed') THEN today ELSE d END;
      PERFORM public.gl_post(entry, memo, 'room_night_postings', pid::TEXT, lines);
      done := done + 1;
    END LOOP;
  END LOOP;
  RETURN done;
END $$;
REVOKE ALL ON FUNCTION public.post_room_nights_internal(BIGINT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.post_room_nights() RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  RETURN public.post_room_nights_internal();
END $$;
REVOKE ALL ON FUNCTION public.post_room_nights() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.post_room_nights() TO authenticated;

-- The first night is booked at check-in. Deferred, so the reservation and its agreed price are already saved.
CREATE OR REPLACE FUNCTION public.guest_room_night() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  BEGIN
    PERFORM public.post_room_nights_internal(CASE WHEN NEW.room ~ '^[0-9]+$' THEN NEW.room::BIGINT END)
      WHERE NEW.room ~ '^[0-9]+$';
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Room night not booked yet: %', SQLERRM;   -- never stop a check-in; the daily run books it
  END;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS guest_room_night ON public.guests;
CREATE CONSTRAINT TRIGGER guest_room_night AFTER INSERT OR UPDATE ON public.guests
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (NEW.status = 'Checked In') EXECUTE FUNCTION public.guest_room_night();

-- A deleted or cancelled check-in is not revenue: its nights are reversed.
CREATE OR REPLACE FUNCTION public.guest_room_nights_reverse() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE n RECORD; lines JSONB;
BEGIN
  FOR n IN SELECT p.id, p.night, j.id AS journal FROM public.room_night_postings p
             LEFT JOIN public.gl_journals j ON j.source_table = 'room_night_postings' AND j.source_id = p.id::TEXT AND j.kind = 'auto'
            WHERE p.stay_id = OLD.folio_stay_id LOOP
    SELECT jsonb_agg(jsonb_build_object('code', a.code, 'debit', l.credit, 'credit', l.debit)) INTO lines
      FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = n.journal;
    IF lines IS NOT NULL THEN
      PERFORM public.gl_post(current_date, 'Room night removed: ' || n.night, 'room_night_postings', n.id::TEXT, lines,
                             'reverse', 'reversal', 'Check-in deleted or cancelled', NULL, n.journal);
    END IF;
    DELETE FROM public.room_night_postings WHERE id = n.id;
  END LOOP;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS guest_room_nights_delete ON public.guests;
CREATE TRIGGER guest_room_nights_delete AFTER DELETE ON public.guests
  FOR EACH ROW EXECUTE FUNCTION public.guest_room_nights_reverse();
DROP TRIGGER IF EXISTS guest_room_nights_cancel ON public.guests;
CREATE TRIGGER guest_room_nights_cancel AFTER UPDATE OF status ON public.guests
  FOR EACH ROW WHEN (NEW.status = 'Cancelled' AND OLD.status IS DISTINCT FROM 'Cancelled') EXECUTE FUNCTION public.guest_room_nights_reverse();

-- Check-out bills calendar nights (otherwise identical to 20261209).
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
  -- Calendar nights: Monday to Thursday is 3, whatever the hour of arrival or departure.
  nights := greatest(1, (now() AT TIME ZONE 'Africa/Accra')::DATE - (arrived AT TIME ZONE 'Africa/Accra')::DATE);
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

-- Check-out clears the nights already booked.
CREATE OR REPLACE FUNCTION public.checkout_settlement_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  m TEXT := public.normalize_method(NEW.payment_method); lines JSONB := '[]'::jsonb; rev NUMERIC;
  ex NUMERIC := COALESCE(NEW.extras_total, 0); refund NUMERIC := 0;
  split JSONB; comp JSONB; grp RECORD; ex_net NUMERIC := 0; ex_listed NUMERIC := 0;
  posted NUMERIC := 0; want JSONB := '{}'::jsonb; acct RECORD;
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

  -- Rooms: the nights are already booked (Dr 1100, Cr 4000 and taxes), so clear that debt here and book only
  -- what the final bill differs by (a late check-out fee, an early departure, a changed rate).
  SELECT COALESCE(SUM(amount), 0) INTO posted FROM public.room_night_postings WHERE stay_id = NEW.stay_id;
  IF posted > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '1100', 'credit', posted)); END IF;
  IF rev > 0 THEN
    split := public.tax_split(rev, 'rooms');
    want := jsonb_build_object('4000', (split ->> 'net')::NUMERIC);
    FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
      want := want || jsonb_build_object(comp ->> 'account', COALESCE((want ->> (comp ->> 'account'))::NUMERIC, 0) + (comp ->> 'amount')::NUMERIC);
    END LOOP;
  END IF;
  FOR acct IN
    SELECT code, SUM(amount) AS amount FROM (
      SELECT key AS code, value::NUMERIC AS amount FROM jsonb_each_text(want)
      UNION ALL
      SELECT a.code, l.debit - l.credit
        FROM public.room_night_postings n
        JOIN public.gl_journals j ON j.source_table = 'room_night_postings' AND j.source_id = n.id::TEXT AND j.kind = 'auto'
        JOIN public.gl_lines l ON l.journal_id = j.id
        JOIN public.gl_accounts a ON a.id = l.account_id
       WHERE n.stay_id = NEW.stay_id AND a.code <> '1100'
    ) d GROUP BY code ORDER BY code
  LOOP
    IF acct.amount > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', acct.code, 'credit', acct.amount));
    ELSIF acct.amount < 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', acct.code, 'debit', -acct.amount)); END IF;
  END LOOP;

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

-- Nights sold in the Revenue report follow the nights booked.
CREATE OR REPLACE FUNCTION public.revenue_report(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  depts JSONB; taxes JSONB; by_method JSONB; matrix JSONB; net NUMERIC; tax_total NUMERIC;
  room_count INT; day_count INT; n_sold NUMERIC; rooms_net NUMERIC; cash_over_short NUMERIC; bar_declared NUMERIC;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can see this report' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range' USING ERRCODE = '22023'; END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'net', amt) ORDER BY code), '[]'::jsonb), coalesce(sum(amt), 0) INTO depts, net
  FROM (SELECT a.code, a.name, coalesce(sum(l.credit - l.debit), 0) AS amt
          FROM public.gl_accounts a
          LEFT JOIN public.gl_lines l ON l.account_id = a.id
          LEFT JOIN public.gl_journals j ON j.id = l.journal_id AND j.entry_date BETWEEN p_from AND p_to
         WHERE a.type = 'revenue' AND (l.id IS NULL OR j.id IS NOT NULL) GROUP BY a.code, a.name) q;

  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'amount', amt) ORDER BY code), '[]'::jsonb), coalesce(sum(amt), 0) INTO taxes, tax_total
  FROM (SELECT a.code, a.name, coalesce(sum(l.credit), 0) AS amt
          FROM public.gl_accounts a
          LEFT JOIN public.gl_lines l ON l.account_id = a.id
          LEFT JOIN public.gl_journals j ON j.id = l.journal_id AND j.entry_date BETWEEN p_from AND p_to
         WHERE a.code BETWEEN '2110' AND '2149' AND (l.id IS NULL OR j.id IS NOT NULL) GROUP BY a.code, a.name) q;

  SELECT coalesce(jsonb_object_agg(method, amt), '{}'::jsonb) INTO by_method
    FROM (SELECT method, sum(amount) AS amt FROM public.payments WHERE business_date BETWEEN p_from AND p_to AND department <> 'deposit' GROUP BY method) q;
  SELECT coalesce(jsonb_agg(jsonb_build_object('department', department, 'method', method, 'amount', amt) ORDER BY department, method), '[]'::jsonb) INTO matrix
    FROM (SELECT department, method, sum(amount) AS amt FROM public.payments WHERE business_date BETWEEN p_from AND p_to GROUP BY department, method) q;

  SELECT count(*) INTO room_count FROM public.rooms;
  day_count := (p_to - p_from) + 1;
  -- Nights posted in the period (without one posted for the day a guest then left), plus older stays settled in it.
  SELECT count(*) INTO n_sold FROM public.room_night_postings n
   WHERE n.night BETWEEN p_from AND p_to AND NOT EXISTS (
     SELECT 1 FROM public.checkout_settlements cs WHERE cs.stay_id = n.stay_id
        AND n.night >= (cs.check_out_date AT TIME ZONE 'Africa/Accra')::DATE
        AND n.night > (cs.check_in_date AT TIME ZONE 'Africa/Accra')::DATE);
  SELECT n_sold + coalesce(sum(cs.nights), 0) INTO n_sold FROM public.checkout_settlements cs
   WHERE (cs.check_out_date AT TIME ZONE 'Africa/Accra')::DATE BETWEEN p_from AND p_to
     AND NOT EXISTS (SELECT 1 FROM public.room_night_postings n WHERE n.stay_id = cs.stay_id);
  SELECT coalesce(sum(l.credit - l.debit), 0) INTO rooms_net
    FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id
   WHERE a.code = '4000' AND j.entry_date BETWEEN p_from AND p_to;

  SELECT coalesce(sum(cash_variance), 0) INTO cash_over_short FROM public.cash_ups WHERE business_date BETWEEN p_from AND p_to;
  SELECT coalesce(sum(over_short), 0) INTO bar_declared FROM public.waiter_day_closes WHERE business_date BETWEEN p_from AND p_to;

  RETURN jsonb_build_object(
    'from', p_from, 'to', p_to, 'days', day_count,
    'departments', depts, 'net_revenue', net, 'taxes', taxes, 'tax_total', tax_total, 'gross_revenue', net + tax_total,
    'receipts_by_method', by_method, 'receipts_matrix', matrix,
    'cash_over_short', cash_over_short, 'bar_declared_over_short', bar_declared,
    'rooms', jsonb_build_object(
      'room_count', room_count, 'room_nights_available', room_count * day_count, 'room_nights_sold', n_sold, 'rooms_net_revenue', rooms_net,
      'occupancy_pct', CASE WHEN room_count * day_count > 0 THEN round(100 * n_sold / (room_count * day_count), 1) END,
      'adr', CASE WHEN n_sold > 0 THEN round(rooms_net / n_sold, 2) END,
      'revpar', CASE WHEN room_count * day_count > 0 THEN round(rooms_net / (room_count * day_count), 2) END));
END $$;

-- Payment entries in the books say how much, how, the reference, who took it and the room.
CREATE OR REPLACE FUNCTION public.gl_room_payment_memo() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p public.payments%ROWTYPE; s public.checkout_settlements%ROWTYPE; room TEXT; who TEXT; extra TEXT := '';
BEGIN
  IF NEW.source_table = 'payments' THEN
    SELECT * INTO p FROM public.payments WHERE id::TEXT = NEW.source_id;
  ELSE
    SELECT * INTO p FROM public.payments WHERE source_table = NEW.source_table AND source_id = NEW.source_id;
  END IF;
  IF NEW.source_table = 'checkout_settlements' THEN
    SELECT * INTO s FROM public.checkout_settlements WHERE id::TEXT = NEW.source_id;
    SELECT room_number::TEXT INTO room FROM public.rooms WHERE id = s.room_id;
    extra := ' · ' || s.nights || ' night(s) at GHS ' || s.room_rate || ', bill GHS ' || s.total_due
             || ', deposit GHS ' || s.deposit_paid || ', balance GHS ' || s.balance;
  ELSIF p.source_table = 'invoice_receipts' THEN
    SELECT v.room_number INTO room FROM public.invoice_receipts r JOIN public.invoices v ON v.id = r.invoice_id WHERE r.id::TEXT = p.source_id;
  ELSIF p.source_table = 'checkin_records' THEN
    SELECT m.room_number::TEXT INTO room FROM public.checkin_records c JOIN public.rooms m ON m.id = c.room_id WHERE c.id::TEXT = p.source_id;
  ELSIF p.source_table = 'reservation_deposits' THEN
    SELECT x.room_number::TEXT INTO room FROM public.reservation_deposits d JOIN public.reservations x ON x.id = d.reservation_id WHERE d.id::TEXT = p.source_id;
  END IF;
  IF p.id IS NULL AND s.id IS NULL THEN RETURN NEW; END IF;
  IF p.id IS NULL AND s.settled_by IS NOT NULL THEN SELECT full_name INTO who FROM public.user_profiles WHERE user_id = s.settled_by;
  ELSE SELECT full_name INTO who FROM public.user_profiles WHERE user_id = p.received_by; END IF;
  NEW.memo := NEW.memo || coalesce(' · room ' || room, '') || extra
    || coalesce(' · received GHS ' || p.amount || ' by ' || replace(p.method, '_', ' '), '')
    || coalesce(', ref ' || p.reference, '') || coalesce(', taken by ' || who, '');
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS gl_room_payment_memo ON public.gl_journals;
CREATE TRIGGER gl_room_payment_memo BEFORE INSERT ON public.gl_journals FOR EACH ROW
  WHEN (NEW.kind = 'auto' AND NEW.source_table IN ('payments', 'invoice_receipts', 'checkout_settlements'))
  EXECUTE FUNCTION public.gl_room_payment_memo();

-- The day's room nights and room money, line by line, for the Daily Report. Staff who are not finance see only money they took.
CREATE OR REPLACE FUNCTION public.room_day_details(p_date DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE nights JSONB; money JSONB;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  SELECT coalesce(jsonb_agg(to_jsonb(n) ORDER BY n.room_number, n.guest_name), '[]'::jsonb) INTO nights
    FROM public.room_night_postings n WHERE n.night = p_date;
  SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.paid_at), '[]'::jsonb) INTO money FROM (
    SELECT p.paid_at, p.department, p.method, p.reference, p.amount, p.payer AS guest_name, u.full_name AS taken_by,
           coalesce(
             (SELECT m.room_number::TEXT FROM public.checkout_settlements s JOIN public.rooms m ON m.id = s.room_id WHERE p.source_table = 'checkout_settlements' AND s.id::TEXT = p.source_id),
             (SELECT v.room_number::TEXT FROM public.invoice_receipts r JOIN public.invoices v ON v.id = r.invoice_id WHERE p.source_table = 'invoice_receipts' AND r.id::TEXT = p.source_id),
             (SELECT m.room_number::TEXT FROM public.checkin_records c JOIN public.rooms m ON m.id = c.room_id WHERE p.source_table = 'checkin_records' AND c.id::TEXT = p.source_id),
             (SELECT x.room_number::TEXT FROM public.reservation_deposits d JOIN public.reservations x ON x.id = d.reservation_id WHERE p.source_table = 'reservation_deposits' AND d.id::TEXT = p.source_id)
           ) AS room_number
      FROM public.payments p LEFT JOIN public.user_profiles u ON u.user_id = p.received_by
     WHERE p.business_date = p_date AND p.source_table IN ('checkout_settlements', 'invoice_receipts', 'checkin_records', 'reservation_deposits')
       AND (public.app_is_finance() OR p.received_by = auth.uid())
  ) q;
  RETURN jsonb_build_object('nights', nights, 'money', money);
END $$;
REVOKE ALL ON FUNCTION public.room_day_details(DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.room_day_details(DATE) TO authenticated;

-- Midnight run, Ghana time. Skipped quietly where pg_cron is not installed; the Daily Report also runs it.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('room-nights', '1 0 * * *', 'SELECT public.post_room_nights_internal()');
  END IF;
EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'pg_cron schedule skipped: %', SQLERRM;
END $$;

-- Book the nights so far for the guests in the house now.
SELECT public.post_room_nights_internal();

NOTIFY pgrst, 'reload schema';
