-- =====================================================================================
-- Check-out block, alert delivery, finance red-flag rules and the owner dashboard
--   * a guest cannot be checked out (room freed, reservation closed) until a settlement is recorded
--   * the settlement is recomputed on the server; an outstanding balance needs an approved request
--   * the settlement posts its own journal (deposit applied, receivable for an approved balance, refund of excess deposit)
--   * alert recipients and a delivery log, so red flags can be sent by SMS / email exactly once
--   * extra detection rules for cash, petty cash, purchases and check-outs
--   * owner_dashboard(): one call that answers "how is the hotel doing"
-- Needs 20261102 .. 20261104. Safe to run more than once.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- Check-out settlement: server-side maths, balance approval, ledger posting
-- ---------------------------------------------------------------------------
ALTER TABLE public.checkout_settlements ADD COLUMN IF NOT EXISTS approval_id UUID UNIQUE REFERENCES public.approval_requests(id);

CREATE OR REPLACE FUNCTION public.checkout_settlement_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  line_sum NUMERIC; expected_total NUMERIC; expected_balance NUMERIC; dep NUMERIC; a RECORD;
BEGIN
  IF auth.uid() IS NOT NULL THEN NEW.settled_by := auth.uid(); END IF;
  IF NEW.room_id IS NULL THEN RAISE EXCEPTION 'A settlement must name the room' USING ERRCODE = '22023'; END IF;

  expected_total := ROUND(COALESCE(NEW.room_total, 0) + COALESCE(NEW.late_checkout_fee, 0) + COALESCE(NEW.extras_total, 0), 2);
  IF abs(expected_total - COALESCE(NEW.total_due, 0)) > 0.01 THEN
    RAISE EXCEPTION 'The total due does not add up (room + late fee + extras = %, entered %)', expected_total, NEW.total_due USING ERRCODE = '22023';
  END IF;
  SELECT COALESCE(sum((e ->> 'amount')::NUMERIC), 0) INTO line_sum FROM jsonb_array_elements(COALESCE(NEW.extras, '[]'::jsonb)) e;
  IF abs(line_sum - COALESCE(NEW.extras_total, 0)) > 0.01 THEN
    RAISE EXCEPTION 'The extras total does not match the extra charge lines' USING ERRCODE = '22023';
  END IF;
  expected_balance := ROUND(expected_total - COALESCE(NEW.deposit_paid, 0) - COALESCE(NEW.payment_received, 0), 2);
  IF abs(expected_balance - COALESCE(NEW.balance, 0)) > 0.01 THEN
    RAISE EXCEPTION 'The balance does not add up (expected %, entered %)', expected_balance, NEW.balance USING ERRCODE = '22023';
  END IF;

  -- the deposit used cannot exceed what was recorded at check-in for this stay
  SELECT COALESCE(deposit_amount, 0) INTO dep FROM public.checkin_records WHERE room_id = NEW.room_id ORDER BY created_at DESC LIMIT 1;
  IF COALESCE(NEW.deposit_paid, 0) > COALESCE(dep, 0) + 0.009 THEN
    RAISE EXCEPTION 'The deposit applied (%) is more than the deposit recorded at check-in (%)', NEW.deposit_paid, COALESCE(dep, 0) USING ERRCODE = '42501';
  END IF;

  -- an unpaid balance needs an approved request from a manager other than the requester
  IF expected_balance > 0.009 THEN
    SELECT * INTO a FROM public.approval_requests q
     WHERE q.kind = 'checkout_with_balance' AND q.status = 'approved' AND q.subject_id = NEW.room_id::TEXT
       AND q.decided_by IS NOT NULL AND q.decided_by <> q.requested_by
       AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements s WHERE s.approval_id = q.id)
     ORDER BY q.decided_at DESC LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'GH₵% is still owed. A manager must approve check-out with a balance (Control Centre > Approvals, kind "Check-out with balance", room %)', expected_balance, NEW.room_id USING ERRCODE = '42501';
    END IF;
    NEW.approval_id := a.id;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS checkout_settlement_before ON public.checkout_settlements;
CREATE TRIGGER checkout_settlement_before BEFORE INSERT ON public.checkout_settlements FOR EACH ROW EXECUTE FUNCTION public.checkout_settlement_guard();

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
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, post_ledger, business_date)
    VALUES ('rooms', m, NEW.payment_received, NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, COALESCE(NEW.settled_by, auth.uid()), false, current_date)
    ON CONFLICT DO NOTHING;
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
DROP TRIGGER IF EXISTS checkout_settlement_after ON public.checkout_settlements;
CREATE TRIGGER checkout_settlement_after AFTER INSERT ON public.checkout_settlements FOR EACH ROW EXECUTE FUNCTION public.checkout_settlement_post();

-- Has this room been settled since its latest check-in?
CREATE OR REPLACE FUNCTION public.room_is_settled(p_room BIGINT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.checkout_settlements s
    WHERE s.room_id = p_room
      AND s.created_at >= COALESCE((SELECT max(c.created_at) FROM public.checkin_records c WHERE c.room_id = p_room), '-infinity'::timestamptz)
  );
$$;

CREATE OR REPLACE FUNCTION public.checkout_gate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rid BIGINT; leaving BOOLEAN := false; occupied BOOLEAN;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;   -- migrations and server jobs
  IF TG_TABLE_NAME = 'reservations' THEN
    leaving := NEW.status = 'Checked Out' AND OLD.status IS DISTINCT FROM 'Checked Out' AND OLD.status = 'Checked In';
    rid := NEW.room_id;
  ELSE
    leaving := OLD.status = 'Occupied' AND NEW.status IN ('Available', 'Dirty', 'Cleaning');
    rid := NEW.id;
    IF leaving THEN   -- a room with nobody in it (stale status) may be corrected freely
      SELECT EXISTS (SELECT 1 FROM public.reservations WHERE room_id = rid AND status = 'Checked In')
          OR EXISTS (SELECT 1 FROM public.guests WHERE room = rid::TEXT AND status = 'Checked In') INTO occupied;
      leaving := occupied;
    END IF;
  END IF;
  IF NOT leaving OR rid IS NULL THEN RETURN NEW; END IF;
  IF public.room_is_settled(rid) THEN RETURN NEW; END IF;
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Room % cannot be checked out until the bill is settled. Open the check-out settlement first.', rid USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, summary)
  VALUES ('checkout_override:' || rid || ':' || to_char(now(), 'YYYYMMDDHH24MISS'), 'checkout_without_settlement', 'high', TG_TABLE_NAME, rid::TEXT, auth.uid(),
          format('Room %s was checked out by a manager without a settlement', rid))
  ON CONFLICT (flag_key) DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS reservations_checkout_gate ON public.reservations;
CREATE TRIGGER reservations_checkout_gate BEFORE UPDATE OF status ON public.reservations FOR EACH ROW EXECUTE FUNCTION public.checkout_gate();
DROP TRIGGER IF EXISTS rooms_checkout_gate ON public.rooms;
CREATE TRIGGER rooms_checkout_gate BEFORE UPDATE OF status ON public.rooms FOR EACH ROW EXECUTE FUNCTION public.checkout_gate();

-- ---------------------------------------------------------------------------
-- Alerts: who is told, and a log so nothing is sent twice
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.alert_recipients (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name         TEXT NOT NULL CHECK (char_length(btrim(name)) >= 1),
  channel      TEXT NOT NULL CHECK (channel IN ('sms', 'email')),
  destination  TEXT NOT NULL CHECK (char_length(btrim(destination)) >= 5),
  min_severity TEXT NOT NULL DEFAULT 'high' CHECK (min_severity IN ('low', 'medium', 'high')),
  active       BOOLEAN NOT NULL DEFAULT true,
  created_by   UUID DEFAULT auth.uid(),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (channel, destination)
);
CREATE TABLE IF NOT EXISTS public.red_flag_alerts (
  id           BIGSERIAL PRIMARY KEY,
  flag_id      BIGINT NOT NULL REFERENCES public.red_flags(id),
  recipient_id UUID NOT NULL REFERENCES public.alert_recipients(id),
  channel      TEXT NOT NULL,
  status       TEXT NOT NULL CHECK (status IN ('sent', 'failed')),
  error        TEXT,
  sent_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS red_flag_alert_once ON public.red_flag_alerts (flag_id, recipient_id) WHERE status = 'sent';

ALTER TABLE public.alert_recipients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.red_flag_alerts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.alert_recipients, public.red_flag_alerts FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.alert_recipients TO authenticated;
GRANT SELECT ON public.red_flag_alerts TO authenticated;
GRANT USAGE ON SEQUENCE public.red_flag_alerts_id_seq TO authenticated;
DROP POLICY IF EXISTS "alert_recipients_read" ON public.alert_recipients;
CREATE POLICY "alert_recipients_read" ON public.alert_recipients FOR SELECT TO authenticated USING (public.app_is_manager());
DROP POLICY IF EXISTS "alert_recipients_write" ON public.alert_recipients;
CREATE POLICY "alert_recipients_write" ON public.alert_recipients FOR ALL TO authenticated USING (public.app_is_admin()) WITH CHECK (public.app_is_admin());
DROP POLICY IF EXISTS "red_flag_alerts_read" ON public.red_flag_alerts;
CREATE POLICY "red_flag_alerts_read" ON public.red_flag_alerts FOR SELECT TO authenticated USING (public.app_is_manager());
DROP TRIGGER IF EXISTS red_flag_alerts_immutable ON public.red_flag_alerts;
CREATE TRIGGER red_flag_alerts_immutable BEFORE UPDATE OR DELETE ON public.red_flag_alerts FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS audit_alert_recipients ON public.alert_recipients;
CREATE TRIGGER audit_alert_recipients AFTER INSERT OR UPDATE OR DELETE ON public.alert_recipients FOR EACH ROW EXECUTE FUNCTION public.audit_row();

-- Open flags a recipient has not yet been told about, at or above their severity. Server (service role) use only.
CREATE OR REPLACE FUNCTION public.alert_digest(p_recipient UUID)
RETURNS TABLE (flag_id BIGINT, rule TEXT, severity TEXT, summary TEXT, amount NUMERIC, detected_at TIMESTAMPTZ)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT f.id, f.rule, f.severity, f.summary, f.amount, f.detected_at
  FROM public.red_flags f
  JOIN public.alert_recipients r ON r.id = p_recipient AND r.active
  WHERE f.status = 'open'
    AND (CASE f.severity WHEN 'high' THEN 3 WHEN 'medium' THEN 2 ELSE 1 END) >= (CASE r.min_severity WHEN 'high' THEN 3 WHEN 'medium' THEN 2 ELSE 1 END)
    AND NOT EXISTS (SELECT 1 FROM public.red_flag_alerts a WHERE a.flag_id = f.id AND a.recipient_id = r.id AND a.status = 'sent')
  ORDER BY f.detected_at;
$$;
REVOKE ALL ON FUNCTION public.alert_digest(UUID) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Finance red-flag rules; detect_red_flags() now runs the original rules and these
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regprocedure('public.detect_core_flags(integer)') IS NULL THEN
    ALTER FUNCTION public.detect_red_flags(INT) RENAME TO detect_core_flags;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.detect_core_flags(INT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.detect_finance_flags(p_days INT DEFAULT 7) RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  since TIMESTAMPTZ := now() - make_interval(days => GREATEST(COALESCE(p_days, 7), 1));
  tol NUMERIC := public.setting_num('cash_variance_tolerance', 0);
  b BIGINT; a BIGINT;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only management can run red-flag checks' USING ERRCODE = '42501'; END IF;
  SELECT count(*) INTO b FROM public.red_flags;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'cashup:' || c.id, 'cash_up_variance', CASE WHEN abs(c.cash_variance) >= 50 THEN 'high' ELSE 'medium' END, 'cash_ups', c.id::TEXT, c.cashier, c.cash_variance,
         format('%s cash-up on %s: counted %s against %s expected (%s)', initcap(c.department), c.business_date, c.counted_cash, c.expected_cash,
                CASE WHEN c.cash_variance < 0 THEN 'short ' || abs(c.cash_variance) ELSE 'over ' || c.cash_variance END)
  FROM public.cash_ups c WHERE c.created_at >= since AND abs(c.cash_variance) > tol
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'pettycount:' || p.id, 'petty_cash_difference', 'high', 'petty_cash_counts', p.id::TEXT, p.counted_by, p.difference,
         format('Petty cash count was %s against %s expected', p.counted, p.expected)
  FROM public.petty_cash_counts p WHERE p.created_at >= since AND p.difference <> 0
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'stale_voucher:' || v.id, 'voucher_waiting', 'low', 'petty_cash_vouchers', v.id::TEXT, v.requested_by, v.amount,
         format('Petty cash voucher %s for GH₵%s has waited over 24 hours for approval', v.voucher_no, v.amount)
  FROM public.petty_cash_vouchers v WHERE v.status = 'pending' AND v.created_at < now() - interval '24 hours'
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'stale_expense:' || e.id, 'expense_waiting', 'low', 'expenses', e.id::TEXT, e.requested_by, e.amount,
         format('Expense %s (%s) has waited over 24 hours for approval', e.expense_no, e.payee)
  FROM public.expenses e WHERE e.status = 'pending' AND e.created_at < now() - interval '24 hours'
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'nopo:' || t.id, 'purchase_without_po', 'medium', 'inventory_transactions', t.id::TEXT, t.performed_by, t.total_price,
         format('%s x %s purchased without a purchase order', t.quantity, COALESCE(i.name, 'item'))
  FROM public.inventory_transactions t LEFT JOIN public.inventory_items i ON i.id = t.item_id
  WHERE t.transaction_type = 'purchase' AND COALESCE(t.reference_number, '') NOT LIKE 'GRN-%' AND t.transaction_date >= since
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, summary)
  SELECT 'nosettle:' || r.id, 'checkout_without_settlement', 'high', 'reservations', r.id::TEXT, NULL,
         format('%s (room %s) is checked out but has no settlement on record', r.guest_name, COALESCE(r.room_number::TEXT, r.room_id::TEXT))
  FROM public.reservations r
  WHERE r.status = 'Checked Out' AND r.room_id IS NOT NULL AND r.updated_at >= since
    AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements s WHERE s.room_id = r.room_id AND s.created_at >= r.check_in_date - interval '1 day')
  ON CONFLICT (flag_key) DO NOTHING;

  SELECT count(*) INTO a FROM public.red_flags;
  RETURN (a - b)::INT;
END $$;
REVOKE ALL ON FUNCTION public.detect_finance_flags(INT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.detect_red_flags(p_days INT DEFAULT 7) RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can run red-flag checks' USING ERRCODE = '42501';
  END IF;
  RETURN public.detect_core_flags(p_days) + public.detect_finance_flags(p_days);
END $$;
REVOKE ALL ON FUNCTION public.detect_red_flags(INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.detect_red_flags(INT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Owner dashboard: one call, everything the owner checks from a phone
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.owner_dashboard(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  rev JSONB; coll JSONB; occ JSONB; flags JSONB; res JSONB;
  revenue NUMERIC; cogs NUMERIC; opex NUMERIC; food_rev NUMERIC; ar NUMERIC;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only management can open the owner dashboard' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range' USING ERRCODE = '22023'; END IF;

  SELECT COALESCE(jsonb_object_agg(code, jsonb_build_object('name', name, 'amount', credit - debit)), '{}'::jsonb) INTO rev
    FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'revenue' AND (credit - debit) <> 0;
  SELECT COALESCE(sum(credit - debit), 0) INTO revenue FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'revenue';
  SELECT COALESCE(sum(debit - credit), 0) INTO cogs    FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'cogs';
  SELECT COALESCE(sum(debit - credit), 0) INTO opex    FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'expense';
  SELECT COALESCE(sum(credit - debit), 0) INTO food_rev FROM public.gl_trial_balance(p_from, p_to) WHERE code IN ('4100', '4200');
  SELECT COALESCE(sum(debit - credit), 0) INTO ar FROM public.gl_balances_as_of(p_to) WHERE code = '1100';

  SELECT COALESCE(jsonb_object_agg(method, total), '{}'::jsonb) INTO coll
    FROM (SELECT method, sum(amount) AS total FROM public.payments WHERE business_date BETWEEN p_from AND p_to GROUP BY method) x;

  SELECT jsonb_build_object(
           'rooms', count(*),
           'occupied', count(*) FILTER (WHERE status = 'Occupied'),
           'available', count(*) FILTER (WHERE status = 'Available'),
           'rate', CASE WHEN count(*) > 0 THEN ROUND(100.0 * count(*) FILTER (WHERE status = 'Occupied') / count(*), 1) ELSE 0 END)
    INTO occ FROM public.rooms;

  SELECT jsonb_build_object('open', count(*) FILTER (WHERE status = 'open'),
                            'high', count(*) FILTER (WHERE status = 'open' AND severity = 'high'),
                            'medium', count(*) FILTER (WHERE status = 'open' AND severity = 'medium'),
                            'low', count(*) FILTER (WHERE status = 'open' AND severity = 'low'))
    INTO flags FROM public.red_flags;

  res := jsonb_build_object(
    'from', p_from, 'to', p_to,
    'revenue', ROUND(revenue, 2), 'revenue_by_account', rev,
    'cost_of_sales', ROUND(cogs, 2), 'expenses', ROUND(opex, 2),
    'net_profit', ROUND(revenue - cogs - opex, 2),
    'food_cost_pct', CASE WHEN food_rev > 0 THEN ROUND(100 * cogs / food_rev, 1) END,
    'collections_by_method', coll,
    'cash_up_variance', COALESCE((SELECT sum(cash_variance) FROM public.cash_ups WHERE business_date BETWEEN p_from AND p_to), 0),
    'receivables', ROUND(ar, 2),
    'payables', ROUND(COALESCE((SELECT credit - debit FROM public.gl_balances_as_of(p_to) WHERE code = '2000'), 0), 2),
    'occupancy', occ,
    'stock', jsonb_build_object(
      'low', (SELECT count(*) FROM public.inventory_items WHERE current_stock <= COALESCE(minimum_stock, 0) AND current_stock >= 0),
      'negative', (SELECT count(*) FROM public.inventory_items WHERE current_stock < 0)),
    'pending_approvals', (SELECT count(*) FROM public.approval_requests WHERE status = 'pending'),
    'red_flags', flags,
    'pool_visitors', (SELECT count(*) FROM public.pool_visits WHERE created_at::DATE BETWEEN p_from AND p_to),
    'unreconciled_statement_lines', (SELECT count(*) FROM public.bank_statement_lines WHERE status = 'unmatched'));
  RETURN res;
END $$;
GRANT EXECUTE ON FUNCTION public.owner_dashboard(DATE, DATE) TO authenticated;

-- The server (service role) runs detection and builds alert digests
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    GRANT EXECUTE ON FUNCTION public.alert_digest(UUID) TO service_role;
    GRANT EXECUTE ON FUNCTION public.detect_red_flags(INT) TO service_role;
    GRANT SELECT ON public.alert_recipients TO service_role;
    GRANT SELECT, INSERT ON public.red_flag_alerts TO service_role;
    GRANT USAGE ON SEQUENCE public.red_flag_alerts_id_seq TO service_role;
  END IF;
END $$;
