-- =====================================================================================
-- Accounting ledger (proposal section 5)
--   * hotel_settings            tax rates, petty-cash limit, ...
--   * gl_accounts               chart of accounts (seeded for Yeguaa; the accountant confirms it)
--   * gl_journals / gl_lines    double-entry books; append-only, balanced, period-locked
--   * payments                  every receipt by method with a unique reference
--   * automatic posting         payments, check-in deposits, check-out settlements, stock consumption
--   * manual journals           need a reason and a second person's approval
--   * period close / reopen     reopening needs the owner's approval
--   * statements                trial balance, balances as of a date, account ledger
-- Safe to run more than once. Needs 20261022 (roles) and 20261101 (approvals, audit).
-- =====================================================================================

-- Finance readers: managers and the accountant role.
CREATE OR REPLACE FUNCTION public.app_is_finance() RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator', 'manager', 'accountant'), false);
$$;
GRANT EXECUTE ON FUNCTION public.app_is_finance() TO authenticated;

-- More approval kinds used by the finance controls.
ALTER TABLE public.approval_requests DROP CONSTRAINT IF EXISTS approval_requests_kind_check;
ALTER TABLE public.approval_requests ADD CONSTRAINT approval_requests_kind_check CHECK (kind IN (
  'void', 'refund', 'discount', 'complimentary', 'cancellation', 'stock_adjustment', 'wastage', 'expense',
  'room_block', 'free_entry', 'price_override', 'late_checkout', 'other',
  'manual_journal', 'period_reopen', 'checkout_with_balance', 'supplier_invoice', 'petty_cash'));

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.hotel_settings (
  key        TEXT PRIMARY KEY,
  value      JSONB NOT NULL,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.hotel_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "settings_select" ON public.hotel_settings;
CREATE POLICY "settings_select" ON public.hotel_settings FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "settings_write" ON public.hotel_settings;
CREATE POLICY "settings_write" ON public.hotel_settings FOR ALL TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.hotel_settings FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.hotel_settings TO authenticated;

INSERT INTO public.hotel_settings (key, value) VALUES
  ('tax_rates', '{"rooms": 0, "restaurant": 0, "bar": 0, "pool": 0, "services": 0}'::jsonb),   -- % included in prices; accountant sets
  ('petty_cash_limit', '100'::jsonb),            -- vouchers above this need a manager
  ('expense_approval_limit', '200'::jsonb),      -- expenses above this need a manager
  ('cash_variance_tolerance', '0'::jsonb)        -- GH₵ difference tolerated at cash-up before a red flag
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.setting_num(p_key TEXT, p_default NUMERIC DEFAULT 0) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((SELECT (value #>> '{}')::NUMERIC FROM public.hotel_settings WHERE key = p_key), p_default);
$$;

CREATE OR REPLACE FUNCTION public.settings_touch() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  NEW.updated_at := now();
  IF auth.uid() IS NOT NULL THEN NEW.updated_by := auth.uid(); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS hotel_settings_touch ON public.hotel_settings;
CREATE TRIGGER hotel_settings_touch BEFORE INSERT OR UPDATE ON public.hotel_settings
  FOR EACH ROW EXECUTE FUNCTION public.settings_touch();

-- ---------------------------------------------------------------------------
-- Chart of accounts
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.gl_accounts (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code       TEXT NOT NULL UNIQUE,
  name       TEXT NOT NULL,
  type       TEXT NOT NULL CHECK (type IN ('asset', 'liability', 'equity', 'revenue', 'cogs', 'expense')),
  is_active  BOOLEAN NOT NULL DEFAULT true,
  is_system  BOOLEAN NOT NULL DEFAULT false,   -- used by automatic posting; cannot be deleted or re-typed
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
INSERT INTO public.gl_accounts (code, name, type, is_system) VALUES
  ('1000', 'Cash on hand', 'asset', true), ('1010', 'Mobile money', 'asset', true), ('1020', 'Bank', 'asset', true),
  ('1030', 'Card settlements', 'asset', true), ('1100', 'Accounts receivable', 'asset', true),
  ('1200', 'Inventory', 'asset', true), ('1300', 'Petty cash', 'asset', true),
  ('2000', 'Accounts payable', 'liability', true), ('2100', 'Taxes and levies payable', 'liability', true),
  ('2200', 'Guest deposits', 'liability', true),
  ('3000', 'Owner''s equity', 'equity', true), ('3100', 'Retained earnings', 'equity', true),
  ('4000', 'Rooms revenue', 'revenue', true), ('4100', 'Restaurant revenue', 'revenue', true),
  ('4200', 'Bar revenue', 'revenue', true), ('4300', 'Pool revenue', 'revenue', true),
  ('4400', 'Other services revenue', 'revenue', true),
  ('5000', 'Cost of sales: food', 'cogs', true), ('5100', 'Cost of sales: bar', 'cogs', true),
  ('5200', 'Wastage and staff meals', 'cogs', true),
  ('6000', 'Salaries and wages', 'expense', false), ('6010', 'Electricity', 'expense', false),
  ('6020', 'Water', 'expense', false), ('6030', 'Internet and phone', 'expense', false),
  ('6040', 'Repairs and maintenance', 'expense', false), ('6050', 'Fuel', 'expense', false),
  ('6060', 'Supplies', 'expense', false), ('6080', 'General expenses', 'expense', true),
  ('6090', 'Cash over and short', 'expense', true)
ON CONFLICT (code) DO NOTHING;

ALTER TABLE public.gl_accounts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "gl_accounts_select" ON public.gl_accounts;
CREATE POLICY "gl_accounts_select" ON public.gl_accounts FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "gl_accounts_manage" ON public.gl_accounts;
CREATE POLICY "gl_accounts_manage" ON public.gl_accounts FOR ALL TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.gl_accounts FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.gl_accounts TO authenticated;

CREATE OR REPLACE FUNCTION public.gl_accounts_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Accounts cannot be deleted; deactivate them instead' USING ERRCODE = '42501';
  END IF;
  IF OLD.is_system AND (NEW.code <> OLD.code OR NEW.type <> OLD.type OR NEW.is_active = false) THEN
    RAISE EXCEPTION 'Account % is used by automatic posting and cannot be changed or deactivated', OLD.code USING ERRCODE = '42501';
  END IF;
  IF NEW.code <> OLD.code AND EXISTS (SELECT 1 FROM public.gl_lines WHERE account_id = OLD.id) THEN
    RAISE EXCEPTION 'An account with postings cannot be renumbered' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

-- ---------------------------------------------------------------------------
-- Journals (append-only, balanced, period-locked)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.gl_journals (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  journal_no    BIGSERIAL UNIQUE,
  entry_date    DATE NOT NULL DEFAULT current_date,
  memo          TEXT NOT NULL,
  kind          TEXT NOT NULL DEFAULT 'auto' CHECK (kind IN ('auto', 'manual', 'reversal')),
  source_table  TEXT,
  source_id     TEXT,
  source_event  TEXT NOT NULL DEFAULT 'post',
  reason        TEXT,
  approval_id   UUID UNIQUE REFERENCES public.approval_requests(id),
  reversal_of   UUID UNIQUE REFERENCES public.gl_journals(id),
  created_by    UUID,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS gl_journals_source_once ON public.gl_journals (source_table, source_id, source_event)
  WHERE kind = 'auto' AND source_table IS NOT NULL;
CREATE INDEX IF NOT EXISTS gl_journals_date ON public.gl_journals (entry_date);

CREATE TABLE IF NOT EXISTS public.gl_lines (
  id         BIGSERIAL PRIMARY KEY,
  journal_id UUID NOT NULL REFERENCES public.gl_journals(id),
  account_id UUID NOT NULL REFERENCES public.gl_accounts(id),
  debit      NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (debit >= 0),
  credit     NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (credit >= 0),
  CHECK (debit = 0 OR credit = 0),
  CHECK (debit > 0 OR credit > 0)
);
CREATE INDEX IF NOT EXISTS gl_lines_journal ON public.gl_lines (journal_id);
CREATE INDEX IF NOT EXISTS gl_lines_account ON public.gl_lines (account_id);

DROP TRIGGER IF EXISTS gl_accounts_protect ON public.gl_accounts;
CREATE TRIGGER gl_accounts_protect BEFORE UPDATE OR DELETE ON public.gl_accounts
  FOR EACH ROW EXECUTE FUNCTION public.gl_accounts_guard();

ALTER TABLE public.gl_journals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gl_lines ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "gl_journals_select" ON public.gl_journals;
CREATE POLICY "gl_journals_select" ON public.gl_journals FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS "gl_lines_select" ON public.gl_lines;
CREATE POLICY "gl_lines_select" ON public.gl_lines FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.gl_journals, public.gl_lines FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.gl_journals, public.gl_lines TO authenticated;

CREATE OR REPLACE FUNCTION public.gl_immutable() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  RAISE EXCEPTION 'Ledger entries cannot be changed or deleted; post a reversal instead' USING ERRCODE = '42501';
END $$;
DROP TRIGGER IF EXISTS gl_journals_immutable ON public.gl_journals;
CREATE TRIGGER gl_journals_immutable BEFORE UPDATE OR DELETE ON public.gl_journals FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS gl_lines_immutable ON public.gl_lines;
CREATE TRIGGER gl_lines_immutable BEFORE UPDATE OR DELETE ON public.gl_lines FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS gl_journals_truncate ON public.gl_journals;
CREATE TRIGGER gl_journals_truncate BEFORE TRUNCATE ON public.gl_journals FOR EACH STATEMENT EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS gl_lines_truncate ON public.gl_lines;
CREATE TRIGGER gl_lines_truncate BEFORE TRUNCATE ON public.gl_lines FOR EACH STATEMENT EXECUTE FUNCTION public.gl_immutable();

-- Every journal must balance (checked at commit, after all its lines are in).
CREATE OR REPLACE FUNCTION public.gl_check_balanced() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE d NUMERIC; c NUMERIC;
BEGIN
  SELECT COALESCE(sum(debit), 0), COALESCE(sum(credit), 0) INTO d, c FROM public.gl_lines WHERE journal_id = NEW.journal_id;
  IF d <> c THEN
    RAISE EXCEPTION 'Journal does not balance: debits % vs credits %', d, c USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS gl_lines_balanced ON public.gl_lines;
CREATE CONSTRAINT TRIGGER gl_lines_balanced AFTER INSERT ON public.gl_lines
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.gl_check_balanced();

-- ---------------------------------------------------------------------------
-- Periods
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.gl_periods (
  month       DATE PRIMARY KEY CHECK (month = date_trunc('month', month)::DATE),
  status      TEXT NOT NULL DEFAULT 'closed' CHECK (status IN ('open', 'closed')),
  closed_by   UUID,
  closed_at   TIMESTAMPTZ,
  reopened_by UUID,
  reopened_at TIMESTAMPTZ,
  reopen_reason TEXT
);
ALTER TABLE public.gl_periods ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "gl_periods_select" ON public.gl_periods;
CREATE POLICY "gl_periods_select" ON public.gl_periods FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.gl_periods FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.gl_periods TO authenticated;

CREATE OR REPLACE FUNCTION public.gl_period_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.gl_periods WHERE month = date_trunc('month', NEW.entry_date)::DATE AND status = 'closed') THEN
    RAISE EXCEPTION 'The books for % are closed', to_char(NEW.entry_date, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS gl_journals_period ON public.gl_journals;
CREATE TRIGGER gl_journals_period BEFORE INSERT ON public.gl_journals FOR EACH ROW EXECUTE FUNCTION public.gl_period_guard();

CREATE OR REPLACE FUNCTION public.close_period(p_month DATE) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can close a period' USING ERRCODE = '42501';
  END IF;
  IF m >= date_trunc('month', current_date)::DATE THEN
    RAISE EXCEPTION 'A month can only be closed after it has ended' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.gl_periods (month, status, closed_by, closed_at) VALUES (m, 'closed', auth.uid(), now())
  ON CONFLICT (month) DO UPDATE SET status = 'closed', closed_by = auth.uid(), closed_at = now();
END $$;

-- Reopening needs an approved period_reopen request (subject_id = the month) decided by someone else.
CREATE OR REPLACE FUNCTION public.reopen_period(p_month DATE, p_approval_id UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE; a RECORD;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can reopen a closed month' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO a FROM public.approval_requests WHERE id = p_approval_id;
  IF NOT FOUND OR a.kind <> 'period_reopen' OR a.status <> 'approved' OR a.subject_id IS DISTINCT FROM m::TEXT
     OR a.decided_by IS NULL OR a.decided_by = a.requested_by THEN
    RAISE EXCEPTION 'An approved request from the owner for % is needed to reopen it', to_char(m, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  UPDATE public.gl_periods SET status = 'open', reopened_by = auth.uid(), reopened_at = now(), reopen_reason = a.reason WHERE month = m;
END $$;

-- ---------------------------------------------------------------------------
-- Internal posting helper (not callable by clients)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.gl_post(
  p_date DATE, p_memo TEXT, p_source_table TEXT, p_source_id TEXT, p_lines JSONB,
  p_event TEXT DEFAULT 'post', p_kind TEXT DEFAULT 'auto', p_reason TEXT DEFAULT NULL,
  p_approval UUID DEFAULT NULL, p_reversal_of UUID DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE jid UUID; l JSONB; acc UUID;
BEGIN
  INSERT INTO public.gl_journals (entry_date, memo, kind, source_table, source_id, source_event, reason, approval_id, reversal_of, created_by)
  VALUES (COALESCE(p_date, current_date), p_memo, p_kind, p_source_table, p_source_id, p_event, p_reason, p_approval, p_reversal_of, auth.uid())
  ON CONFLICT DO NOTHING
  RETURNING id INTO jid;
  IF jid IS NULL THEN RETURN NULL; END IF;   -- already posted for this event
  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    SELECT id INTO acc FROM public.gl_accounts WHERE code = l ->> 'code';
    IF acc IS NULL THEN RAISE EXCEPTION 'Unknown account %', l ->> 'code'; END IF;
    IF COALESCE((l ->> 'debit')::NUMERIC, 0) > 0 OR COALESCE((l ->> 'credit')::NUMERIC, 0) > 0 THEN
      INSERT INTO public.gl_lines (journal_id, account_id, debit, credit)
      VALUES (jid, acc, ROUND(COALESCE((l ->> 'debit')::NUMERIC, 0), 2), ROUND(COALESCE((l ->> 'credit')::NUMERIC, 0), 2));
    END IF;
  END LOOP;
  RETURN jid;
END $$;
REVOKE ALL ON FUNCTION public.gl_post(DATE, TEXT, TEXT, TEXT, JSONB, TEXT, TEXT, TEXT, UUID, UUID) FROM PUBLIC, anon, authenticated;

-- Map free-text payment methods used across the app to the ledger's methods.
CREATE OR REPLACE FUNCTION public.normalize_method(p TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN lower(coalesce(p, '')) ~ '(momo|mobile|mtn|vodafone|telecel|airtel|wallet)' THEN 'mobile_money'
    WHEN lower(coalesce(p, '')) ~ '(card|credit|debit|visa|master|pos)' THEN 'card'
    WHEN lower(coalesce(p, '')) ~ '(bank|transfer|cheque|check|wire)' THEN 'bank'
    WHEN lower(coalesce(p, '')) ~ '(room|folio|charge|account|credit account)' THEN 'room_charge'
    ELSE 'cash' END;
$$;

CREATE OR REPLACE FUNCTION public.method_account(p_method TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_method WHEN 'cash' THEN '1000' WHEN 'mobile_money' THEN '1010' WHEN 'bank' THEN '1020'
                       WHEN 'card' THEN '1030' ELSE '1100' END;
$$;

CREATE OR REPLACE FUNCTION public.department_account(p_dept TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_dept WHEN 'rooms' THEN '4000' WHEN 'restaurant' THEN '4100' WHEN 'bar' THEN '4200'
                     WHEN 'pool' THEN '4300' WHEN 'deposit' THEN '2200' ELSE '4400' END;
$$;

-- ---------------------------------------------------------------------------
-- Payments: every receipt by method, with a reference that can be checked against the bank / mobile-money record
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.payments (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  paid_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  business_date DATE NOT NULL DEFAULT current_date,
  department   TEXT NOT NULL CHECK (department IN ('rooms', 'restaurant', 'bar', 'pool', 'services', 'deposit')),
  method       TEXT NOT NULL CHECK (method IN ('cash', 'mobile_money', 'card', 'bank', 'room_charge')),
  amount       NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  reference    TEXT,
  payer        TEXT,
  received_by  UUID DEFAULT auth.uid(),
  source_table TEXT,
  source_id    TEXT,
  post_ledger  BOOLEAN NOT NULL DEFAULT true,   -- false when the source posts its own journal (check-out settlement)
  method_assumed BOOLEAN NOT NULL DEFAULT false,
  notes        TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (method NOT IN ('mobile_money', 'bank', 'card') OR reference IS NOT NULL OR source_table IS NOT NULL)
);
CREATE UNIQUE INDEX IF NOT EXISTS payments_reference_unique ON public.payments (method, lower(btrim(reference)))
  WHERE reference IS NOT NULL AND btrim(reference) <> '';
CREATE UNIQUE INDEX IF NOT EXISTS payments_source_once ON public.payments (source_table, source_id) WHERE source_table IS NOT NULL;
CREATE INDEX IF NOT EXISTS payments_day ON public.payments (business_date, department, method);
CREATE INDEX IF NOT EXISTS payments_cashier ON public.payments (received_by, business_date);

ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "payments_select" ON public.payments;
CREATE POLICY "payments_select" ON public.payments FOR SELECT TO authenticated
  USING (public.app_is_finance() OR received_by = auth.uid());
DROP POLICY IF EXISTS "payments_insert" ON public.payments;
CREATE POLICY "payments_insert" ON public.payments FOR INSERT TO authenticated WITH CHECK (received_by = auth.uid());
REVOKE ALL ON public.payments FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON public.payments TO authenticated;

CREATE OR REPLACE FUNCTION public.payments_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    RAISE EXCEPTION 'Payments cannot be changed or deleted; record a refund approved by a manager instead' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL THEN NEW.received_by := auth.uid(); END IF;   -- always the signed-in person
  IF NEW.reference IS NOT NULL THEN NEW.reference := btrim(NEW.reference); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS payments_protect ON public.payments;
CREATE TRIGGER payments_protect BEFORE INSERT OR UPDATE OR DELETE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.payments_guard();
DROP TRIGGER IF EXISTS payments_no_truncate ON public.payments;
CREATE TRIGGER payments_no_truncate BEFORE TRUNCATE ON public.payments FOR EACH STATEMENT EXECUTE FUNCTION public.gl_immutable();

-- Post a receipt: Dr cash/momo/bank/card (or receivable), Cr revenue (net of tax) and tax payable.
CREATE OR REPLACE FUNCTION public.payments_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rate NUMERIC; tax NUMERIC := 0; lines JSONB;
BEGIN
  IF NOT NEW.post_ledger THEN RETURN NEW; END IF;
  IF NEW.department <> 'deposit' THEN
    SELECT COALESCE((value ->> NEW.department)::NUMERIC, 0) INTO rate FROM public.hotel_settings WHERE key = 'tax_rates';
    tax := ROUND(NEW.amount * COALESCE(rate, 0) / (100 + COALESCE(rate, 0)), 2);
  END IF;
  lines := jsonb_build_array(
    jsonb_build_object('code', public.method_account(NEW.method), 'debit', NEW.amount),
    jsonb_build_object('code', public.department_account(NEW.department), 'credit', NEW.amount - tax));
  IF tax > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '2100', 'credit', tax)); END IF;
  PERFORM public.gl_post(NEW.business_date, format('%s receipt (%s)', initcap(NEW.department), NEW.method),
                         'payments', NEW.id::TEXT, lines);
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS payments_to_ledger ON public.payments;
CREATE TRIGGER payments_to_ledger AFTER INSERT ON public.payments FOR EACH ROW EXECUTE FUNCTION public.payments_post();

-- Receipts created by the screens that already exist -------------------------------------------------
ALTER TABLE public.checkin_records ADD COLUMN IF NOT EXISTS deposit_method TEXT DEFAULT 'cash';
ALTER TABLE public.checkin_records ADD COLUMN IF NOT EXISTS deposit_reference TEXT;

CREATE OR REPLACE FUNCTION public.src_pool_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m TEXT := public.normalize_method(NEW.payment_method);
BEGIN
  IF COALESCE(NEW.amount, 0) > 0 AND m <> 'room_charge' THEN
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, method_assumed, business_date)
    VALUES ('pool', m, NEW.amount, NEW.guest_name, 'pool_visits', NEW.id::TEXT, auth.uid(), NEW.payment_method IS NULL, current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.src_deposit_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF COALESCE(NEW.deposit_amount, 0) > 0 THEN
    INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, business_date)
    VALUES ('deposit', public.normalize_method(NEW.deposit_method), NEW.deposit_amount, NEW.deposit_reference, NEW.guest_name,
            'checkin_records', NEW.id::TEXT, COALESCE(NEW.checked_in_by, auth.uid()), current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.src_order_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m TEXT := public.normalize_method(NEW.payment_method);
BEGIN
  IF NEW.payment_status = 'paid' AND COALESCE(OLD.payment_status, '') <> 'paid' AND COALESCE(NEW.total_amount, 0) > 0
     AND m <> 'room_charge' THEN
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, method_assumed, business_date)
    VALUES ('restaurant', m, NEW.total_amount, NULL, 'restaurant_orders', NEW.id::TEXT, auth.uid(), NEW.payment_method IS NULL, current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

DO $$
BEGIN
  IF to_regclass('public.pool_visits') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS pool_visit_payment ON public.pool_visits;
    CREATE TRIGGER pool_visit_payment AFTER INSERT ON public.pool_visits FOR EACH ROW EXECUTE FUNCTION public.src_pool_payment();
  END IF;
  IF to_regclass('public.checkin_records') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS checkin_deposit_payment ON public.checkin_records;
    CREATE TRIGGER checkin_deposit_payment AFTER INSERT ON public.checkin_records FOR EACH ROW EXECUTE FUNCTION public.src_deposit_payment();
  END IF;
  IF to_regclass('public.restaurant_orders') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS restaurant_order_payment ON public.restaurant_orders;
    CREATE TRIGGER restaurant_order_payment AFTER UPDATE OF payment_status ON public.restaurant_orders FOR EACH ROW EXECUTE FUNCTION public.src_order_payment();
  END IF;
END $$;

-- Cash/momo/card taken by a cashier outside those screens (bar sales, services, invoices): record it here.
CREATE OR REPLACE FUNCTION public.record_payment(
  p_department TEXT, p_method TEXT, p_amount NUMERIC, p_reference TEXT DEFAULT NULL,
  p_payer TEXT DEFAULT NULL, p_notes TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE pid UUID;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  INSERT INTO public.payments (department, method, amount, reference, payer, notes, received_by)
  VALUES (p_department, p_method, p_amount, p_reference, p_payer, p_notes, auth.uid()) RETURNING id INTO pid;
  RETURN pid;
END $$;
GRANT EXECUTE ON FUNCTION public.record_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Manual journals (reason + approval by a different manager) and reversals
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.post_manual_journal(
  p_date DATE, p_memo TEXT, p_reason TEXT, p_lines JSONB, p_approval_id UUID
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a RECORD; jid UUID;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can post journals' USING ERRCODE = '42501'; END IF;
  IF char_length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'A reason is required for a manual journal' USING ERRCODE = '22023'; END IF;
  SELECT * INTO a FROM public.approval_requests WHERE id = p_approval_id;
  IF NOT FOUND OR a.kind <> 'manual_journal' OR a.status <> 'approved' OR a.requested_by <> auth.uid()
     OR a.decided_by IS NULL OR a.decided_by = auth.uid() THEN
    RAISE EXCEPTION 'An approved manual_journal request from you, decided by someone else, is required' USING ERRCODE = '42501';
  END IF;
  jid := public.gl_post(p_date, p_memo, 'manual', p_approval_id::TEXT, p_lines, 'post', 'manual', p_reason, p_approval_id);
  IF jid IS NULL THEN RAISE EXCEPTION 'This approval was already used' USING ERRCODE = '23505'; END IF;
  RETURN jid;
END $$;
GRANT EXECUTE ON FUNCTION public.post_manual_journal(DATE, TEXT, TEXT, JSONB, UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.reverse_journal(p_journal_id UUID, p_reason TEXT) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j RECORD; lines JSONB; rid UUID;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only management can reverse a journal' USING ERRCODE = '42501'; END IF;
  IF char_length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'A reason is required' USING ERRCODE = '22023'; END IF;
  SELECT * INTO j FROM public.gl_journals WHERE id = p_journal_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Journal not found'; END IF;
  IF j.kind = 'reversal' THEN RAISE EXCEPTION 'A reversal cannot be reversed'; END IF;
  SELECT jsonb_agg(jsonb_build_object('code', a.code, 'debit', l.credit, 'credit', l.debit)) INTO lines
  FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = j.id;
  rid := public.gl_post(current_date, 'Reversal of journal #' || j.journal_no, 'reversal', j.id::TEXT, lines, 'post', 'reversal', p_reason, NULL, j.id);
  IF rid IS NULL THEN RAISE EXCEPTION 'Journal #% was already reversed', j.journal_no USING ERRCODE = '23505'; END IF;
  RETURN rid;
END $$;
GRANT EXECUTE ON FUNCTION public.reverse_journal(UUID, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Statements
-- ---------------------------------------------------------------------------
-- Activity between two dates, per account.
CREATE OR REPLACE FUNCTION public.gl_trial_balance(p_from DATE, p_to DATE)
RETURNS TABLE (code TEXT, name TEXT, type TEXT, debit NUMERIC, credit NUMERIC)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT a.code, a.name, a.type, COALESCE(s.d, 0), COALESCE(s.c, 0)
  FROM public.gl_accounts a
  LEFT JOIN (
    SELECT l.account_id, sum(l.debit) AS d, sum(l.credit) AS c
    FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
    WHERE j.entry_date BETWEEN p_from AND p_to GROUP BY l.account_id
  ) s ON s.account_id = a.id
  ORDER BY a.code;
END $$;
GRANT EXECUTE ON FUNCTION public.gl_trial_balance(DATE, DATE) TO authenticated;

-- Cumulative balances up to a date (balance sheet).
CREATE OR REPLACE FUNCTION public.gl_balances_as_of(p_to DATE)
RETURNS TABLE (code TEXT, name TEXT, type TEXT, debit NUMERIC, credit NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT * FROM public.gl_trial_balance('1900-01-01'::DATE, p_to);
$$;
GRANT EXECUTE ON FUNCTION public.gl_balances_as_of(DATE) TO authenticated;

-- Account statement: every line with its journal, source and who posted it.
CREATE OR REPLACE FUNCTION public.gl_account_ledger(p_code TEXT, p_from DATE, p_to DATE)
RETURNS TABLE (entry_date DATE, journal_no BIGINT, memo TEXT, kind TEXT, source_table TEXT, source_id TEXT,
               debit NUMERIC, credit NUMERIC, created_by UUID)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT j.entry_date, j.journal_no, j.memo, j.kind, j.source_table, j.source_id, l.debit, l.credit, j.created_by
  FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id
  WHERE a.code = p_code AND j.entry_date BETWEEN p_from AND p_to
  ORDER BY j.entry_date, j.journal_no;
END $$;
GRANT EXECUTE ON FUNCTION public.gl_account_ledger(TEXT, DATE, DATE) TO authenticated;

-- Audit new tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['gl_accounts', 'gl_periods', 'hotel_settings', 'payments'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
  END LOOP;
END $$;
