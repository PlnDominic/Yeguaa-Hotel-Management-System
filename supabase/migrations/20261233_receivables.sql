-- =====================================================================================
-- Receivables: sales that are not paid upfront (customer owes the hotel).
--   1. An accountant, manager or admin records the credit sale (customer, department, amount, due date). It waits as
--      "pending_approval". Nothing is posted yet.
--   2. A DIFFERENT manager or admin approves it. Only then the ledger posts:
--        Dr 1100 Accounts receivable  /  Cr the department's revenue (net of levies)  /  Cr each levy payable account.
--      A rejection needs a reason and posts nothing.
--   3. Each part-payment is recorded against the balance (cash, mobile money, bank or card; a reference for the last three):
--        Dr cash / momo / bank / card  /  Cr 1100. It also shows in the day's payments so the cash-up sees the cash.
--   4. A balance that will never be collected is written off by an admin (not the person who recorded it), with a reason:
--        Dr 6095 Bad debts  /  Cr 1100.
-- All writes go through the functions below; the tables cannot be edited directly. Safe to run more than once.
-- Needs the ledger (20261102), tax components (20261122) and End of Day (20261126).
-- =====================================================================================

INSERT INTO public.gl_accounts (code, name, type, is_system) VALUES ('6095', 'Bad debts', 'expense', true) ON CONFLICT (code) DO NOTHING;

CREATE SEQUENCE IF NOT EXISTS public.receivable_seq;
CREATE TABLE IF NOT EXISTS public.receivables (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  ref_no         TEXT NOT NULL UNIQUE DEFAULT ('RC-' || lpad(nextval('public.receivable_seq')::TEXT, 5, '0')),
  customer_name  TEXT NOT NULL CHECK (char_length(btrim(customer_name)) >= 2),
  customer_phone TEXT,
  department     TEXT NOT NULL CHECK (department IN ('restaurant', 'bar', 'pool', 'services')),
  description    TEXT NOT NULL CHECK (char_length(btrim(description)) >= 3),
  order_ref      TEXT,
  amount         NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  amount_paid    NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (amount_paid >= 0),
  sale_date      DATE NOT NULL DEFAULT public.app_business_date(),
  due_date       DATE NOT NULL,
  status         TEXT NOT NULL DEFAULT 'pending_approval' CHECK (status IN ('pending_approval', 'open', 'part_paid', 'paid', 'rejected', 'written_off')),
  requested_by   UUID NOT NULL DEFAULT auth.uid(),
  approved_by    UUID,
  approved_at    TIMESTAMPTZ,
  decision_note  TEXT,
  written_off_by UUID,
  written_off_at TIMESTAMPTZ,
  write_off_note TEXT,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (amount_paid <= amount),
  CHECK (due_date >= sale_date)
);
CREATE INDEX IF NOT EXISTS receivables_status_idx ON public.receivables (status, due_date);

CREATE TABLE IF NOT EXISTS public.receivable_payments (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  receivable_id UUID NOT NULL REFERENCES public.receivables(id),
  amount        NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  method        TEXT NOT NULL CHECK (method IN ('cash', 'mobile_money', 'bank', 'card')),
  reference     TEXT,
  received_by   UUID NOT NULL DEFAULT auth.uid(),
  business_date DATE NOT NULL DEFAULT public.app_business_date(),
  paid_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (method = 'cash' OR char_length(btrim(coalesce(reference, ''))) >= 3)
);
CREATE INDEX IF NOT EXISTS receivable_payments_rc_idx ON public.receivable_payments (receivable_id);

ALTER TABLE public.receivables ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.receivable_payments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS receivables_select ON public.receivables;
CREATE POLICY receivables_select ON public.receivables FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS receivable_payments_select ON public.receivable_payments;
CREATE POLICY receivable_payments_select ON public.receivable_payments FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.receivables, public.receivable_payments FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.receivables, public.receivable_payments TO authenticated;

-- 1. Record a credit sale (waits for approval)
CREATE OR REPLACE FUNCTION public.create_receivable(
  p_customer TEXT, p_phone TEXT, p_department TEXT, p_amount NUMERIC, p_description TEXT, p_due_date DATE, p_order_ref TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rid UUID; due DATE := coalesce(p_due_date, public.app_business_date() + 30);
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff, managers and admins can record a credit sale' USING ERRCODE = '42501'; END IF;
  IF due < public.app_business_date() THEN RAISE EXCEPTION 'The due date cannot be in the past' USING ERRCODE = '22023'; END IF;
  INSERT INTO public.receivables (customer_name, customer_phone, department, amount, description, order_ref, due_date, requested_by)
  VALUES (btrim(p_customer), nullif(btrim(p_phone), ''), p_department, round(p_amount, 2), btrim(p_description), nullif(btrim(p_order_ref), ''), due, auth.uid())
  RETURNING id INTO rid;
  RETURN rid;
END $$;

-- 2. Approve or reject (a different manager or admin)
CREATE OR REPLACE FUNCTION public.decide_receivable(p_id UUID, p_reject BOOLEAN DEFAULT false, p_note TEXT DEFAULT NULL) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.receivables; split JSONB; comp JSONB; lines JSONB;
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager or admin can approve a credit sale' USING ERRCODE = '42501'; END IF;
  SELECT * INTO r FROM public.receivables WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Credit sale not found'; END IF;
  IF r.status <> 'pending_approval' THEN RAISE EXCEPTION 'This credit sale is already %', replace(r.status, '_', ' ') USING ERRCODE = '22023'; END IF;
  IF r.requested_by = auth.uid() THEN RAISE EXCEPTION 'You cannot approve a credit sale you recorded' USING ERRCODE = '42501'; END IF;
  IF p_reject AND char_length(btrim(coalesce(p_note, ''))) < 3 THEN RAISE EXCEPTION 'Say why it is rejected' USING ERRCODE = '22023'; END IF;
  IF NOT p_reject THEN
    split := public.tax_split(r.amount, r.department);
    lines := jsonb_build_array(
      jsonb_build_object('code', '1100', 'debit', r.amount),
      jsonb_build_object('code', public.department_account(r.department), 'credit', (split ->> 'net')::NUMERIC));
    FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
      IF (comp ->> 'amount')::NUMERIC > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', comp ->> 'account', 'credit', (comp ->> 'amount')::NUMERIC)); END IF;
    END LOOP;
    PERFORM public.gl_post(r.sale_date, format('Credit sale %s: %s (%s)', r.ref_no, r.customer_name, r.department), 'receivables', r.id::TEXT, lines, 'approve');
  END IF;
  UPDATE public.receivables SET status = CASE WHEN p_reject THEN 'rejected' ELSE 'open' END, approved_by = auth.uid(), approved_at = now(), decision_note = nullif(btrim(p_note), '') WHERE id = p_id;
END $$;

-- 3. Record a payment against the balance
CREATE OR REPLACE FUNCTION public.record_receivable_payment(p_id UUID, p_amount NUMERIC, p_method TEXT, p_reference TEXT DEFAULT NULL) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.receivables; pid UUID; bal NUMERIC; amt NUMERIC := round(p_amount, 2); ref TEXT := nullif(btrim(coalesce(p_reference, '')), '');
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff, managers and admins can record a payment' USING ERRCODE = '42501'; END IF;
  IF p_method NOT IN ('cash', 'mobile_money', 'bank', 'card') THEN RAISE EXCEPTION 'Pay by cash, mobile money, bank or card' USING ERRCODE = '22023'; END IF;
  IF p_method <> 'cash' AND char_length(coalesce(ref, '')) < 3 THEN RAISE EXCEPTION 'A payment reference is required' USING ERRCODE = '22023'; END IF;
  SELECT * INTO r FROM public.receivables WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Credit sale not found'; END IF;
  IF r.status NOT IN ('open', 'part_paid') THEN RAISE EXCEPTION 'Payments can only be recorded on an approved, unpaid credit sale (this one is %)', replace(r.status, '_', ' ') USING ERRCODE = '22023'; END IF;
  bal := r.amount - r.amount_paid;
  IF amt IS NULL OR amt <= 0 OR amt > bal THEN RAISE EXCEPTION 'The payment must be more than 0 and at most the balance of %', bal USING ERRCODE = '22023'; END IF;
  INSERT INTO public.receivable_payments (receivable_id, amount, method, reference, received_by) VALUES (p_id, amt, p_method, ref, auth.uid()) RETURNING id INTO pid;
  -- shown in the day's payments (cash-up, reconciliation); the journal below posts it, so the payment row does not post again
  INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, post_ledger, business_date, notes)
  VALUES (r.department, p_method, amt, ref, r.customer_name, 'receivable_payments', pid::TEXT, auth.uid(), false, public.app_business_date(), 'Payment of credit sale ' || r.ref_no);
  PERFORM public.gl_post(public.app_business_date(), format('Payment of credit sale %s: %s', r.ref_no, r.customer_name), 'receivable_payments', pid::TEXT,
    jsonb_build_array(jsonb_build_object('code', public.method_account(p_method), 'debit', amt), jsonb_build_object('code', '1100', 'credit', amt)), 'pay');
  UPDATE public.receivables SET amount_paid = amount_paid + amt, status = CASE WHEN amount_paid + amt >= amount THEN 'paid' ELSE 'part_paid' END WHERE id = p_id;
  RETURN pid;
END $$;

-- 4. Write off what will not be collected (admin, not the person who recorded it)
CREATE OR REPLACE FUNCTION public.write_off_receivable(p_id UUID, p_note TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.receivables; bal NUMERIC;
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_is_admin() THEN RAISE EXCEPTION 'Only an administrator can write off a debt' USING ERRCODE = '42501'; END IF;
  IF char_length(btrim(coalesce(p_note, ''))) < 5 THEN RAISE EXCEPTION 'Explain why this debt is written off' USING ERRCODE = '22023'; END IF;
  SELECT * INTO r FROM public.receivables WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Credit sale not found'; END IF;
  IF r.status NOT IN ('open', 'part_paid') THEN RAISE EXCEPTION 'Only an unpaid credit sale can be written off (this one is %)', replace(r.status, '_', ' ') USING ERRCODE = '22023'; END IF;
  IF r.requested_by = auth.uid() THEN RAISE EXCEPTION 'You cannot write off a credit sale you recorded' USING ERRCODE = '42501'; END IF;
  bal := r.amount - r.amount_paid;
  PERFORM public.gl_post(public.app_business_date(), format('Write-off of credit sale %s: %s', r.ref_no, r.customer_name), 'receivables', r.id::TEXT,
    jsonb_build_array(jsonb_build_object('code', '6095', 'debit', bal), jsonb_build_object('code', '1100', 'credit', bal)), 'writeoff');
  UPDATE public.receivables SET status = 'written_off', written_off_by = auth.uid(), written_off_at = now(), write_off_note = btrim(p_note) WHERE id = p_id;
END $$;

REVOKE ALL ON FUNCTION public.create_receivable(TEXT, TEXT, TEXT, NUMERIC, TEXT, DATE, TEXT), public.decide_receivable(UUID, BOOLEAN, TEXT),
  public.record_receivable_payment(UUID, NUMERIC, TEXT, TEXT), public.write_off_receivable(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_receivable(TEXT, TEXT, TEXT, NUMERIC, TEXT, DATE, TEXT), public.decide_receivable(UUID, BOOLEAN, TEXT),
  public.record_receivable_payment(UUID, NUMERIC, TEXT, TEXT), public.write_off_receivable(UUID, TEXT) TO authenticated;
