-- =====================================================================================
-- Cash controls (proposal sections 5 and 6)
--   * expenses                receipt + category + approver; budgets per category
--   * petty cash              floats per department, numbered vouchers, shift counts
--   * daily cash-up           blind count per cashier; expected figures come from recorded receipts
--   * bank / mobile-money reconciliation: revenue earned vs money actually received
-- Needs 20261102_accounting_ledger.sql. Safe to run more than once.
-- =====================================================================================

-- Receipts bucket (private). Staff upload; finance reads.
INSERT INTO storage.buckets (id, name, public) VALUES ('receipts', 'receipts', false) ON CONFLICT (id) DO NOTHING;
DROP POLICY IF EXISTS "receipts_upload" ON storage.objects;
CREATE POLICY "receipts_upload" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'receipts');
DROP POLICY IF EXISTS "receipts_read" ON storage.objects;
CREATE POLICY "receipts_read" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'receipts' AND (public.app_is_finance() OR owner = auth.uid()));

-- Shared guard: rows here are never deleted.
CREATE OR REPLACE FUNCTION public.no_delete() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  RAISE EXCEPTION 'Records in % cannot be deleted', TG_TABLE_NAME USING ERRCODE = '42501';
END $$;

-- ---------------------------------------------------------------------------
-- Expenses and budgets
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.expense_budgets (
  account_id UUID NOT NULL REFERENCES public.gl_accounts(id),
  month      DATE NOT NULL CHECK (month = date_trunc('month', month)::DATE),
  amount     NUMERIC(14, 2) NOT NULL CHECK (amount >= 0),
  PRIMARY KEY (account_id, month)
);
ALTER TABLE public.expense_budgets ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "budgets_select" ON public.expense_budgets;
CREATE POLICY "budgets_select" ON public.expense_budgets FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS "budgets_write" ON public.expense_budgets;
CREATE POLICY "budgets_write" ON public.expense_budgets FOR ALL TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.expense_budgets FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.expense_budgets TO authenticated;

CREATE TABLE IF NOT EXISTS public.expenses (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expense_no    BIGSERIAL UNIQUE,
  expense_date  DATE NOT NULL DEFAULT current_date,
  account_id    UUID NOT NULL REFERENCES public.gl_accounts(id),
  amount        NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  payee         TEXT NOT NULL CHECK (char_length(btrim(payee)) >= 2),
  description   TEXT NOT NULL CHECK (char_length(btrim(description)) >= 3),
  receipt_path  TEXT NOT NULL CHECK (char_length(btrim(receipt_path)) >= 3),
  paid_from     TEXT NOT NULL CHECK (paid_from IN ('cash', 'mobile_money', 'bank')),
  payment_ref   TEXT,
  status        TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by  UUID NOT NULL DEFAULT auth.uid(),
  approved_by   UUID,
  decided_at    TIMESTAMPTZ,
  decision_note TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS expenses_status ON public.expenses (status, expense_date DESC);
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "expenses_select" ON public.expenses;
CREATE POLICY "expenses_select" ON public.expenses FOR SELECT TO authenticated USING (public.app_is_finance() OR requested_by = auth.uid());
DROP POLICY IF EXISTS "expenses_insert" ON public.expenses;
CREATE POLICY "expenses_insert" ON public.expenses FOR INSERT TO authenticated WITH CHECK (requested_by = auth.uid());
DROP POLICY IF EXISTS "expenses_decide" ON public.expenses;
CREATE POLICY "expenses_decide" ON public.expenses FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.expenses FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.expenses TO authenticated;

CREATE OR REPLACE FUNCTION public.expenses_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE acc RECORD; spent NUMERIC; budget NUMERIC; paid_account TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT * INTO acc FROM public.gl_accounts WHERE id = NEW.account_id;
    IF acc.type NOT IN ('expense', 'cogs') OR NOT acc.is_active THEN
      RAISE EXCEPTION 'Choose an active expense category' USING ERRCODE = '22023';
    END IF;
    IF auth.uid() IS NOT NULL THEN NEW.requested_by := auth.uid(); END IF;
    NEW.status := 'pending'; NEW.approved_by := NULL; NEW.decided_at := NULL;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'pending' THEN
    RAISE EXCEPTION 'This expense was already % and cannot be changed', OLD.status USING ERRCODE = '42501';
  END IF;
  IF to_jsonb(NEW) - 'status' - 'approved_by' - 'decided_at' - 'decision_note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'approved_by' - 'decided_at' - 'decision_note' THEN
    RAISE EXCEPTION 'Only the decision can be recorded on an expense' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'pending' THEN RETURN NEW; END IF;

  IF auth.uid() IS NOT NULL THEN
    IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve expenses' USING ERRCODE = '42501'; END IF;
    IF auth.uid() = OLD.requested_by THEN RAISE EXCEPTION 'You cannot approve your own expense' USING ERRCODE = '42501'; END IF;
    NEW.approved_by := auth.uid();
  END IF;
  NEW.decided_at := now();

  IF NEW.status = 'approved' THEN
    -- Budget: spending beyond the month's budget needs an administrator (the owner).
    SELECT amount INTO budget FROM public.expense_budgets WHERE account_id = NEW.account_id AND month = date_trunc('month', NEW.expense_date)::DATE;
    IF budget IS NOT NULL THEN
      SELECT COALESCE(sum(amount), 0) INTO spent FROM public.expenses
      WHERE account_id = NEW.account_id AND status = 'approved' AND id <> NEW.id
        AND date_trunc('month', expense_date) = date_trunc('month', NEW.expense_date);
      IF spent + NEW.amount > budget AND auth.uid() IS NOT NULL AND NOT public.app_is_admin() THEN
        RAISE EXCEPTION 'This would take the category over its monthly budget (% of %); the owner must approve it', spent + NEW.amount, budget USING ERRCODE = '42501';
      END IF;
    END IF;
    paid_account := public.method_account(NEW.paid_from);
    PERFORM public.gl_post(NEW.expense_date, format('Expense #%s: %s', NEW.expense_no, NEW.description), 'expenses', NEW.id::TEXT,
      jsonb_build_array(
        jsonb_build_object('code', (SELECT code FROM public.gl_accounts WHERE id = NEW.account_id), 'debit', NEW.amount),
        jsonb_build_object('code', paid_account, 'credit', NEW.amount)));
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS expenses_protect ON public.expenses;
CREATE TRIGGER expenses_protect BEFORE INSERT OR UPDATE ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.expenses_guard();
DROP TRIGGER IF EXISTS expenses_no_delete ON public.expenses;
CREATE TRIGGER expenses_no_delete BEFORE DELETE ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.no_delete();

-- ---------------------------------------------------------------------------
-- Petty cash
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.petty_cash_floats (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  department  TEXT NOT NULL UNIQUE,
  custodian   UUID NOT NULL,
  float_size  NUMERIC(12, 2) NOT NULL CHECK (float_size >= 0),   -- the agreed imprest amount
  is_active   BOOLEAN NOT NULL DEFAULT true,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.petty_cash_topups (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  float_id   UUID NOT NULL REFERENCES public.petty_cash_floats(id),
  amount     NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  note       TEXT,
  topped_up_by UUID NOT NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE SEQUENCE IF NOT EXISTS public.petty_cash_voucher_seq;
CREATE TABLE IF NOT EXISTS public.petty_cash_vouchers (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  voucher_no   TEXT NOT NULL UNIQUE DEFAULT ('PV-' || lpad(nextval('public.petty_cash_voucher_seq')::TEXT, 6, '0')),
  float_id     UUID NOT NULL REFERENCES public.petty_cash_floats(id),
  account_id   UUID NOT NULL REFERENCES public.gl_accounts(id),
  amount       NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  payee        TEXT NOT NULL CHECK (char_length(btrim(payee)) >= 2),
  description  TEXT NOT NULL CHECK (char_length(btrim(description)) >= 3),
  receipt_path TEXT NOT NULL CHECK (char_length(btrim(receipt_path)) >= 3),
  status       TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by UUID NOT NULL DEFAULT auth.uid(),
  approved_by  UUID,
  decided_at   TIMESTAMPTZ,
  decision_note TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.petty_cash_counts (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  float_id      UUID NOT NULL REFERENCES public.petty_cash_floats(id),
  shift         TEXT NOT NULL DEFAULT 'day',
  counted       NUMERIC(12, 2) NOT NULL CHECK (counted >= 0),
  expected      NUMERIC(12, 2) NOT NULL,
  difference    NUMERIC(12, 2) NOT NULL,
  counted_by    UUID NOT NULL DEFAULT auth.uid(),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['petty_cash_floats', 'petty_cash_topups', 'petty_cash_vouchers', 'petty_cash_counts'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON public.petty_cash_floats TO authenticated;
GRANT SELECT, INSERT ON public.petty_cash_topups, public.petty_cash_counts TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.petty_cash_vouchers TO authenticated;

CREATE OR REPLACE FUNCTION public.petty_cash_balance(p_float UUID) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((SELECT sum(amount) FROM public.petty_cash_topups WHERE float_id = p_float), 0)
       + COALESCE((SELECT sum(difference) FROM public.petty_cash_counts WHERE float_id = p_float), 0)
       - COALESCE((SELECT sum(amount) FROM public.petty_cash_vouchers WHERE float_id = p_float AND status = 'approved'), 0);
$$;

DROP POLICY IF EXISTS "floats_select" ON public.petty_cash_floats;
CREATE POLICY "floats_select" ON public.petty_cash_floats FOR SELECT TO authenticated USING (public.app_is_finance() OR custodian = auth.uid());
DROP POLICY IF EXISTS "floats_manage" ON public.petty_cash_floats;
CREATE POLICY "floats_manage" ON public.petty_cash_floats FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "topups_select" ON public.petty_cash_topups;
CREATE POLICY "topups_select" ON public.petty_cash_topups FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS "topups_insert" ON public.petty_cash_topups;
CREATE POLICY "topups_insert" ON public.petty_cash_topups FOR INSERT TO authenticated WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "vouchers_select" ON public.petty_cash_vouchers;
CREATE POLICY "vouchers_select" ON public.petty_cash_vouchers FOR SELECT TO authenticated
  USING (public.app_is_finance() OR requested_by = auth.uid()
         OR EXISTS (SELECT 1 FROM public.petty_cash_floats f WHERE f.id = float_id AND f.custodian = auth.uid()));
DROP POLICY IF EXISTS "vouchers_insert" ON public.petty_cash_vouchers;
CREATE POLICY "vouchers_insert" ON public.petty_cash_vouchers FOR INSERT TO authenticated
  WITH CHECK (requested_by = auth.uid()
              AND EXISTS (SELECT 1 FROM public.petty_cash_floats f WHERE f.id = float_id AND f.is_active AND (f.custodian = auth.uid() OR public.app_is_manager())));
DROP POLICY IF EXISTS "vouchers_decide" ON public.petty_cash_vouchers;
CREATE POLICY "vouchers_decide" ON public.petty_cash_vouchers FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "counts_select" ON public.petty_cash_counts;
CREATE POLICY "counts_select" ON public.petty_cash_counts FOR SELECT TO authenticated
  USING (public.app_is_finance() OR counted_by = auth.uid());

-- Top-ups come from cash on hand into petty cash.
CREATE OR REPLACE FUNCTION public.petty_topup_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL THEN NEW.topped_up_by := auth.uid(); END IF;
  RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.petty_topup_ledger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.gl_post(current_date, 'Petty cash top-up', 'petty_cash_topups', NEW.id::TEXT,
    jsonb_build_array(jsonb_build_object('code', '1300', 'debit', NEW.amount), jsonb_build_object('code', '1000', 'credit', NEW.amount)));
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS petty_topup_before ON public.petty_cash_topups;
CREATE TRIGGER petty_topup_before BEFORE INSERT ON public.petty_cash_topups FOR EACH ROW EXECUTE FUNCTION public.petty_topup_post();
DROP TRIGGER IF EXISTS petty_topup_after ON public.petty_cash_topups;
CREATE TRIGGER petty_topup_after AFTER INSERT ON public.petty_cash_topups FOR EACH ROW EXECUTE FUNCTION public.petty_topup_ledger();

-- Vouchers: within the limit and the float balance they post at once; above the limit a manager must approve.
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
      bal := public.petty_cash_balance(NEW.float_id);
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
    bal := public.petty_cash_balance(NEW.float_id);
    IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
  END IF;
  RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.voucher_ledger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status = 'approved' AND (TG_OP = 'INSERT' OR OLD.status <> 'approved') THEN
    PERFORM public.gl_post(current_date, format('Petty cash %s: %s', NEW.voucher_no, NEW.description), 'petty_cash_vouchers', NEW.id::TEXT,
      jsonb_build_array(
        jsonb_build_object('code', (SELECT code FROM public.gl_accounts WHERE id = NEW.account_id), 'debit', NEW.amount),
        jsonb_build_object('code', '1300', 'credit', NEW.amount)));
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS voucher_before ON public.petty_cash_vouchers;
CREATE TRIGGER voucher_before BEFORE INSERT OR UPDATE ON public.petty_cash_vouchers FOR EACH ROW EXECUTE FUNCTION public.voucher_guard();
DROP TRIGGER IF EXISTS voucher_after ON public.petty_cash_vouchers;
CREATE TRIGGER voucher_after AFTER INSERT OR UPDATE ON public.petty_cash_vouchers FOR EACH ROW EXECUTE FUNCTION public.voucher_ledger();

-- Shift count: the custodian counts the drawer; the expected balance is worked out here, not typed in.
CREATE OR REPLACE FUNCTION public.count_petty_cash(p_float UUID, p_counted NUMERIC, p_shift TEXT DEFAULT 'day') RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE f RECORD; exp NUMERIC; diff NUMERIC; cid UUID;
BEGIN
  SELECT * INTO f FROM public.petty_cash_floats WHERE id = p_float;
  IF NOT FOUND THEN RAISE EXCEPTION 'Float not found'; END IF;
  IF auth.uid() IS NULL OR (f.custodian <> auth.uid() AND NOT public.app_is_manager()) THEN
    RAISE EXCEPTION 'Only the custodian or a manager can count this float' USING ERRCODE = '42501';
  END IF;
  exp := public.petty_cash_balance(p_float);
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
GRANT EXECUTE ON FUNCTION public.count_petty_cash(UUID, NUMERIC, TEXT) TO authenticated;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['petty_cash_topups', 'petty_cash_counts'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS %I_immutable ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER %I_immutable BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.gl_immutable()', t, t);
  END LOOP;
  DROP TRIGGER IF EXISTS vouchers_no_delete ON public.petty_cash_vouchers;
  CREATE TRIGGER vouchers_no_delete BEFORE DELETE ON public.petty_cash_vouchers FOR EACH ROW EXECUTE FUNCTION public.no_delete();
  DROP TRIGGER IF EXISTS floats_no_delete ON public.petty_cash_floats;
  CREATE TRIGGER floats_no_delete BEFORE DELETE ON public.petty_cash_floats FOR EACH ROW EXECUTE FUNCTION public.no_delete();
END $$;

-- ---------------------------------------------------------------------------
-- Daily cash-up (blind count)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.cash_ups (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  cashier       UUID NOT NULL,
  department    TEXT NOT NULL CHECK (department IN ('rooms', 'restaurant', 'bar', 'pool', 'services', 'deposit')),
  business_date DATE NOT NULL,
  shift         TEXT NOT NULL DEFAULT 'day',
  from_at       TIMESTAMPTZ NOT NULL,          -- receipts counted: after the previous cash-up
  through_at    TIMESTAMPTZ NOT NULL,
  expected_cash NUMERIC(14, 2) NOT NULL, counted_cash NUMERIC(14, 2) NOT NULL,
  expected_momo NUMERIC(14, 2) NOT NULL, counted_momo NUMERIC(14, 2) NOT NULL,
  expected_card NUMERIC(14, 2) NOT NULL, counted_card NUMERIC(14, 2) NOT NULL,
  variance      NUMERIC(14, 2) NOT NULL,       -- counted minus expected, all methods
  cash_variance NUMERIC(14, 2) NOT NULL,
  notes         TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS cash_ups_lookup ON public.cash_ups (cashier, department, through_at DESC);
ALTER TABLE public.cash_ups ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "cash_ups_select" ON public.cash_ups;
CREATE POLICY "cash_ups_select" ON public.cash_ups FOR SELECT TO authenticated USING (public.app_is_finance() OR cashier = auth.uid());
REVOKE ALL ON public.cash_ups FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.cash_ups TO authenticated;   -- rows arrive only through submit_cash_up()
DROP TRIGGER IF EXISTS cash_ups_immutable ON public.cash_ups;
CREATE TRIGGER cash_ups_immutable BEFORE UPDATE OR DELETE ON public.cash_ups FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.submit_cash_up(
  p_department TEXT, p_business_date DATE, p_shift TEXT, p_counted_cash NUMERIC, p_counted_momo NUMERIC, p_counted_card NUMERIC,
  p_notes TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  uid UUID := auth.uid(); since TIMESTAMPTZ; upto TIMESTAMPTZ := now();
  ec NUMERIC; em NUMERIC; ek NUMERIC; var NUMERIC; cvar NUMERIC; cid UUID;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF LEAST(p_counted_cash, p_counted_momo, p_counted_card) < 0 THEN RAISE EXCEPTION 'Counts cannot be negative' USING ERRCODE = '22023'; END IF;
  SELECT COALESCE(max(through_at), '-infinity') INTO since FROM public.cash_ups WHERE cashier = uid AND department = p_department;
  SELECT COALESCE(sum(amount) FILTER (WHERE method = 'cash'), 0),
         COALESCE(sum(amount) FILTER (WHERE method = 'mobile_money'), 0),
         COALESCE(sum(amount) FILTER (WHERE method = 'card'), 0)
    INTO ec, em, ek
  FROM public.payments WHERE received_by = uid AND department = p_department AND paid_at > since AND paid_at <= upto;
  cvar := ROUND(p_counted_cash - ec, 2);
  var := ROUND(p_counted_cash - ec + p_counted_momo - em + p_counted_card - ek, 2);
  INSERT INTO public.cash_ups (cashier, department, business_date, shift, from_at, through_at, expected_cash, counted_cash,
                               expected_momo, counted_momo, expected_card, counted_card, variance, cash_variance, notes)
  VALUES (uid, p_department, COALESCE(p_business_date, current_date), COALESCE(NULLIF(btrim(p_shift), ''), 'day'),
          since, upto, ec, p_counted_cash, em, p_counted_momo, ek, p_counted_card, var, cvar, p_notes)
  RETURNING id INTO cid;
  -- Cash shortage or overage is booked so the cash account shows what is really in the drawer.
  IF cvar <> 0 THEN
    PERFORM public.gl_post(COALESCE(p_business_date, current_date), format('Cash-up difference (%s)', p_department), 'cash_ups', cid::TEXT,
      CASE WHEN cvar < 0
        THEN jsonb_build_array(jsonb_build_object('code', '6090', 'debit', -cvar), jsonb_build_object('code', '1000', 'credit', -cvar))
        ELSE jsonb_build_array(jsonb_build_object('code', '1000', 'debit', cvar), jsonb_build_object('code', '6090', 'credit', cvar)) END);
  END IF;
  RETURN jsonb_build_object('id', cid, 'expected_cash', ec, 'expected_momo', em, 'expected_card', ek, 'variance', var, 'cash_variance', cvar);
END $$;
GRANT EXECUTE ON FUNCTION public.submit_cash_up(TEXT, DATE, TEXT, NUMERIC, NUMERIC, NUMERIC, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Bank / mobile-money reconciliation
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.bank_accounts (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name       TEXT NOT NULL UNIQUE,
  kind       TEXT NOT NULL CHECK (kind IN ('bank', 'mobile_money', 'card')),
  is_active  BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.bank_statement_lines (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  bank_account_id UUID NOT NULL REFERENCES public.bank_accounts(id),
  txn_date        DATE NOT NULL,
  description     TEXT,
  reference       TEXT,
  amount          NUMERIC(14, 2) NOT NULL,          -- money in is positive
  status          TEXT NOT NULL DEFAULT 'unmatched' CHECK (status IN ('unmatched', 'matched', 'ignored')),
  payment_id      UUID UNIQUE REFERENCES public.payments(id),
  match_method    TEXT,
  note            TEXT,
  imported_by     UUID DEFAULT auth.uid(),
  imported_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS statement_ref_once ON public.bank_statement_lines (bank_account_id, lower(btrim(reference)), amount)
  WHERE reference IS NOT NULL AND btrim(reference) <> '';
CREATE INDEX IF NOT EXISTS statement_lookup ON public.bank_statement_lines (bank_account_id, txn_date, status);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['bank_accounts', 'bank_statement_lines'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (public.app_is_finance())', t, t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON public.bank_accounts TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.bank_statement_lines TO authenticated;
DROP POLICY IF EXISTS "bank_accounts_write" ON public.bank_accounts;
CREATE POLICY "bank_accounts_write" ON public.bank_accounts FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "statement_import" ON public.bank_statement_lines;
CREATE POLICY "statement_import" ON public.bank_statement_lines FOR INSERT TO authenticated WITH CHECK (public.app_is_finance());
DROP POLICY IF EXISTS "statement_update" ON public.bank_statement_lines;
CREATE POLICY "statement_update" ON public.bank_statement_lines FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

-- Statement lines are evidence: they can be matched or ignored (with a note), never edited or deleted.
CREATE OR REPLACE FUNCTION public.statement_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'Statement lines cannot be deleted' USING ERRCODE = '42501'; END IF;
  IF to_jsonb(NEW) - 'status' - 'payment_id' - 'match_method' - 'note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'payment_id' - 'match_method' - 'note' THEN
    RAISE EXCEPTION 'Statement lines cannot be edited' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'ignored' AND OLD.status <> 'ignored' AND char_length(btrim(COALESCE(NEW.note, ''))) < 5 THEN
    RAISE EXCEPTION 'Say why this line is ignored' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS statement_protect ON public.bank_statement_lines;
CREATE TRIGGER statement_protect BEFORE UPDATE OR DELETE ON public.bank_statement_lines FOR EACH ROW EXECUTE FUNCTION public.statement_guard();

-- Matches statement lines to recorded receipts and raises red flags for what does not agree.
CREATE OR REPLACE FUNCTION public.reconcile_payments(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE matched INT := 0; n INT; flags_before BIGINT; flags_after BIGINT;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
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
GRANT EXECUTE ON FUNCTION public.reconcile_payments(DATE, DATE) TO authenticated;

-- Earned vs received, per day and method.
CREATE OR REPLACE FUNCTION public.recon_daily(p_from DATE, p_to DATE)
RETURNS TABLE (day DATE, method TEXT, recorded NUMERIC, recorded_count BIGINT, received NUMERIC, unmatched_payments BIGINT, unmatched_lines BIGINT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  WITH pay AS (
    SELECT p.business_date AS d, p.method AS m, sum(p.amount) AS amt, count(*) AS n,
           count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM public.bank_statement_lines s WHERE s.payment_id = p.id)) AS unm
    FROM public.payments p WHERE p.business_date BETWEEN p_from AND p_to AND p.method IN ('cash', 'mobile_money', 'card', 'bank')
    GROUP BY 1, 2),
  stm AS (
    SELECT s.txn_date AS d, b.kind AS m, sum(s.amount) FILTER (WHERE s.amount > 0) AS amt,
           count(*) FILTER (WHERE s.status = 'unmatched' AND s.amount > 0) AS unm
    FROM public.bank_statement_lines s JOIN public.bank_accounts b ON b.id = s.bank_account_id
    WHERE s.txn_date BETWEEN p_from AND p_to GROUP BY 1, 2)
  SELECT COALESCE(pay.d, stm.d), COALESCE(pay.m, stm.m), COALESCE(pay.amt, 0), COALESCE(pay.n, 0),
         COALESCE(stm.amt, 0), COALESCE(pay.unm, 0), COALESCE(stm.unm, 0)
  FROM pay FULL JOIN stm ON stm.d = pay.d AND stm.m = pay.m
  ORDER BY 1 DESC, 2;
END $$;
GRANT EXECUTE ON FUNCTION public.recon_daily(DATE, DATE) TO authenticated;

-- Audit trail on the new tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['expenses', 'expense_budgets', 'petty_cash_floats', 'petty_cash_topups', 'petty_cash_vouchers',
                           'petty_cash_counts', 'cash_ups', 'bank_accounts', 'bank_statement_lines'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
  END LOOP;
END $$;
