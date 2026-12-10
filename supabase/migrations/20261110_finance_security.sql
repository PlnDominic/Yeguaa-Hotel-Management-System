-- Enforce finance authorization at the database entry points.
BEGIN;

CREATE OR REPLACE FUNCTION public.petty_cash_balance_internal(p_float UUID) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT COALESCE((SELECT sum(amount) FROM public.petty_cash_topups WHERE float_id = p_float), 0)
       + COALESCE((SELECT sum(difference) FROM public.petty_cash_counts WHERE float_id = p_float), 0)
       - COALESCE((SELECT sum(amount) FROM public.petty_cash_vouchers WHERE float_id = p_float AND status = 'approved'), 0);
$$;

CREATE OR REPLACE FUNCTION public.petty_cash_balance(p_float UUID) RETURNS NUMERIC
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.app_is_active_staff() OR NOT EXISTS (
    SELECT 1 FROM public.petty_cash_floats f
    WHERE f.id = p_float AND (public.app_is_finance() OR f.custodian = auth.uid())
  ) THEN
    RAISE EXCEPTION 'Only finance or the cash custodian can view this balance' USING ERRCODE = '42501';
  END IF;
  RETURN public.petty_cash_balance_internal(p_float);
END $$;

CREATE OR REPLACE FUNCTION public.close_period(p_month DATE) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can close a period' USING ERRCODE = '42501';
  END IF;
  IF m >= date_trunc('month', current_date)::DATE THEN
    RAISE EXCEPTION 'A month can only be closed after it has ended' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.gl_periods (month, status, closed_by, closed_at) VALUES (m, 'closed', auth.uid(), now())
  ON CONFLICT (month) DO UPDATE SET status = 'closed', closed_by = auth.uid(), closed_at = now();
END $$;

CREATE OR REPLACE FUNCTION public.reopen_period(p_month DATE, p_approval_id UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE; a RECORD;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can reopen a closed month' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO a FROM public.approval_requests WHERE id = p_approval_id;
  IF NOT FOUND OR a.kind <> 'period_reopen' OR a.status <> 'approved' OR a.subject_id IS DISTINCT FROM m::TEXT
     OR a.decided_by IS NULL OR a.decided_by = a.requested_by THEN
    RAISE EXCEPTION 'An approved request from the owner for % is needed to reopen it', to_char(m, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  UPDATE public.gl_periods SET status = 'open', reopened_by = auth.uid(), reopened_at = now(), reopen_reason = a.reason WHERE month = m;
END $$;

CREATE OR REPLACE FUNCTION public.reconcile_payments(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE matched INT := 0; n INT; flags_before BIGINT; flags_after BIGINT;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can reconcile' USING ERRCODE = '42501';
  END IF;
  SELECT count(*) INTO flags_before FROM public.red_flags;

  -- 1. Same reference, same amount, same kind of account.
  UPDATE public.bank_statement_lines s SET status = 'matched', payment_id = p.id, match_method = 'reference'
  FROM public.payments p, public.bank_accounts b
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to
    AND b.id = s.bank_account_id AND p.method = b.kind
    AND p.reference IS NOT NULL AND s.reference IS NOT NULL
    AND lower(btrim(p.reference)) = lower(btrim(s.reference)) AND p.amount = s.amount
    AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = p.id);
  GET DIAGNOSTICS n = ROW_COUNT; matched := matched + n;

  -- 2. Receipts that carry no reference (e.g. the pool form): same day, same amount, one to one.
  WITH cand AS (
    SELECT DISTINCT ON (s.id) s.id AS sid, p.id AS pid
    FROM public.bank_statement_lines s
    JOIN public.bank_accounts b ON b.id = s.bank_account_id
    JOIN public.payments p ON p.method = b.kind AND p.reference IS NULL AND p.amount = s.amount AND p.business_date = s.txn_date
    WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to
      AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = p.id)
    ORDER BY s.id, p.created_at)
  UPDATE public.bank_statement_lines s SET status = 'matched', payment_id = c.pid, match_method = 'amount_and_date'
  FROM cand c WHERE s.id = c.sid AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = c.pid);
  GET DIAGNOSTICS n = ROW_COUNT; matched := matched + n;

  -- 3. Same reference but a different amount.
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'amount_mismatch:' || s.id, 'amount_mismatch', 'high', 'bank_statement_lines', s.id::TEXT, p.received_by, s.amount - p.amount,
         format('Reference %s: recorded %s but %s received (%s)', s.reference, p.amount, s.amount, b.name)
  FROM public.bank_statement_lines s
  JOIN public.bank_accounts b ON b.id = s.bank_account_id
  JOIN public.payments p ON p.method = b.kind AND lower(btrim(p.reference)) = lower(btrim(s.reference))
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to AND p.amount <> s.amount
  ON CONFLICT (flag_key) DO NOTHING;

  -- 4. Recorded as received but nothing arrived (older than a day, so settlement delays do not raise alarms).
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'not_received:' || p.id, 'payment_not_received', 'high', 'payments', p.id::TEXT, p.received_by, p.amount,
         format('%s of %s recorded (ref %s) was not found on the statement', replace(p.method, '_', ' '), p.amount, COALESCE(p.reference, 'none'))
  FROM public.payments p
  WHERE p.method IN ('mobile_money', 'bank', 'card') AND p.business_date BETWEEN p_from AND p_to
    AND p.business_date < current_date - 1
    AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines s WHERE s.payment_id = p.id)
  ON CONFLICT (flag_key) DO NOTHING;

  -- 5. Money received that nobody recorded.
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'not_recorded:' || s.id, 'received_not_recorded', 'high', 'bank_statement_lines', s.id::TEXT, s.amount,
         format('%s received on %s (ref %s) with no matching receipt in the system (%s)', s.amount, s.txn_date, COALESCE(s.reference, 'none'), b.name)
  FROM public.bank_statement_lines s JOIN public.bank_accounts b ON b.id = s.bank_account_id
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to AND s.txn_date < current_date - 1
  ON CONFLICT (flag_key) DO NOTHING;

  SELECT count(*) INTO flags_after FROM public.red_flags;
  RETURN jsonb_build_object('matched', matched, 'new_flags', flags_after - flags_before);
END $$;

CREATE OR REPLACE FUNCTION public.record_payment(
  p_department TEXT, p_method TEXT, p_amount NUMERIC, p_reference TEXT DEFAULT NULL,
  p_payer TEXT DEFAULT NULL, p_notes TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE pid UUID;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  INSERT INTO public.payments (department, method, amount, reference, payer, notes, received_by)
  VALUES (p_department, p_method, p_amount, p_reference, p_payer, p_notes, auth.uid()) RETURNING id INTO pid;
  RETURN pid;
END $$;

CREATE OR REPLACE FUNCTION public.voucher_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE lim NUMERIC := public.setting_num('petty_cash_limit', 100); bal NUMERIC; acc RECORD; code TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT * INTO acc FROM public.gl_accounts WHERE id = NEW.account_id;
    IF acc.type NOT IN ('expense', 'cogs') OR NOT acc.is_active THEN RAISE EXCEPTION 'Choose an active expense category' USING ERRCODE = '22023'; END IF;
    IF auth.uid() IS NOT NULL THEN NEW.requested_by := auth.uid(); END IF;
    NEW.approved_by := NULL; NEW.decided_at := NULL; NEW.status := 'pending';
    IF NEW.amount <= lim THEN
      bal := public.petty_cash_balance_internal(NEW.float_id);
      IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
      NEW.status := 'approved'; NEW.decided_at := now(); NEW.decision_note := 'Within the petty cash limit';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'pending' THEN RAISE EXCEPTION 'This voucher was already % and cannot be changed', OLD.status USING ERRCODE = '42501'; END IF;
  IF to_jsonb(NEW) - 'status' - 'approved_by' - 'decided_at' - 'decision_note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'approved_by' - 'decided_at' - 'decision_note' THEN
    RAISE EXCEPTION 'Only the decision can be recorded on a voucher' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'pending' THEN RETURN NEW; END IF;
  IF auth.uid() IS NOT NULL THEN
    IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve vouchers' USING ERRCODE = '42501'; END IF;
    IF auth.uid() = OLD.requested_by THEN RAISE EXCEPTION 'You cannot approve your own voucher' USING ERRCODE = '42501'; END IF;
    NEW.approved_by := auth.uid();
  END IF;
  NEW.decided_at := now();
  IF NEW.status = 'approved' THEN
    bal := public.petty_cash_balance_internal(NEW.float_id);
    IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.count_petty_cash(p_float UUID, p_counted NUMERIC, p_shift TEXT DEFAULT 'day') RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE f RECORD; exp NUMERIC; diff NUMERIC; cid UUID;
BEGIN
  SELECT * INTO f FROM public.petty_cash_floats WHERE id = p_float;
  IF NOT FOUND THEN RAISE EXCEPTION 'Float not found'; END IF;
  IF NOT public.app_is_active_staff() OR (f.custodian IS DISTINCT FROM auth.uid() AND NOT public.app_is_manager()) THEN
    RAISE EXCEPTION 'Only the custodian or a manager can count this float' USING ERRCODE = '42501';
  END IF;
  exp := public.petty_cash_balance_internal(p_float);
  diff := ROUND(p_counted - exp, 2);
  INSERT INTO public.petty_cash_counts (float_id, shift, counted, expected, difference, counted_by)
  VALUES (p_float, COALESCE(NULLIF(btrim(p_shift), ''), 'day'), p_counted, exp, diff, auth.uid()) RETURNING id INTO cid;
  IF diff <> 0 THEN
    PERFORM public.gl_post(current_date, format('Petty cash count difference (%s)', f.department), 'petty_cash_counts', cid::TEXT,
      CASE WHEN diff < 0
        THEN jsonb_build_array(jsonb_build_object('code', '6090', 'debit', -diff), jsonb_build_object('code', '1300', 'credit', -diff))
        ELSE jsonb_build_array(jsonb_build_object('code', '1300', 'debit', diff), jsonb_build_object('code', '6090', 'credit', diff)) END);
  END IF;
  RETURN jsonb_build_object('counted', p_counted, 'expected', exp, 'difference', diff);
END $$;

REVOKE INSERT ON public.payments FROM PUBLIC, anon, authenticated;
DROP POLICY IF EXISTS payments_insert ON public.payments;
REVOKE ALL ON FUNCTION public.petty_cash_balance_internal(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.close_period(DATE), public.reopen_period(DATE, UUID),
  public.reconcile_payments(DATE, DATE), public.petty_cash_balance(UUID),
  public.count_petty_cash(UUID, NUMERIC, TEXT), public.record_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_period(DATE), public.reopen_period(DATE, UUID),
  public.reconcile_payments(DATE, DATE), public.petty_cash_balance(UUID),
  public.count_petty_cash(UUID, NUMERIC, TEXT), public.record_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT)
  TO authenticated;

COMMIT;
