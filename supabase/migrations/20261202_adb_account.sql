-- =====================================================================================
-- ADB account (Agricultural Development Bank): the hotel's bank account in the ledger.
--   * Ledger account 1020 is renamed "ADB - Agricultural Development Bank". Everything that already posts to "Bank" (bank receipts,
--     bank-paid supplier invoices and expenses, salaries paid by bank) now lands in it, and a matching bank account is added for
--     statement reconciliation.
--   * Cash banked and cash drawn: requested by finance, decided by someone else (a manager or accountant); approving posts
--     Dr ADB / Cr Cash on hand (deposit) or the reverse (withdrawal). A deposit needs the bank slip number.
--   * adb_statement(from, to): opening balance, every movement with a running balance, closing balance.
-- Safe to run more than once. Needs 20261103 (bank accounts) and 20261201 (payroll, for the salary payment).
-- =====================================================================================

UPDATE public.gl_accounts SET name = 'ADB - Agricultural Development Bank' WHERE code = '1020';
INSERT INTO public.bank_accounts (name, kind) VALUES ('ADB - Agricultural Development Bank', 'bank') ON CONFLICT (name) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.bank_transfers (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transfer_no   BIGSERIAL UNIQUE,
  kind          TEXT NOT NULL CHECK (kind IN ('deposit', 'withdrawal')),     -- deposit: cash on hand -> ADB. withdrawal: ADB -> cash on hand
  amount        NUMERIC(14,2) NOT NULL CHECK (amount > 0),
  transfer_date DATE NOT NULL,
  reference     TEXT,                                                        -- bank deposit slip or cheque number
  note          TEXT,
  status        TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by  UUID NOT NULL, requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_by    UUID, decided_at TIMESTAMPTZ, decision_note TEXT
);
ALTER TABLE public.bank_transfers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS bank_transfers_read ON public.bank_transfers;
CREATE POLICY bank_transfers_read ON public.bank_transfers FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.bank_transfers FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.bank_transfers TO authenticated;

CREATE OR REPLACE FUNCTION public.bank_transfers_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF coalesce(current_setting('app.bank_fn', true), '') <> '1' THEN RAISE EXCEPTION 'Bank transfers are recorded from the ADB account page' USING ERRCODE = '42501'; END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS bank_transfers_guard_trg ON public.bank_transfers;
CREATE TRIGGER bank_transfers_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.bank_transfers FOR EACH ROW EXECUTE FUNCTION public.bank_transfers_guard();

CREATE OR REPLACE FUNCTION public.bank_transfer_request(p_kind text, p_amount numeric, p_date date, p_reference text, p_note text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE tid uuid;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance can record bank transfers' USING ERRCODE = '42501'; END IF;
  IF p_kind NOT IN ('deposit', 'withdrawal') THEN RAISE EXCEPTION 'Choose deposit or withdrawal' USING ERRCODE = '22023'; END IF;
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount' USING ERRCODE = '22023'; END IF;
  IF p_date IS NULL OR p_date > (now() AT TIME ZONE 'Africa/Accra')::date THEN RAISE EXCEPTION 'The date cannot be in the future' USING ERRCODE = '22023'; END IF;
  IF length(btrim(coalesce(p_reference, ''))) < 3 THEN RAISE EXCEPTION 'Enter the bank slip or cheque number' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.bank_fn', '1', true);
  INSERT INTO public.bank_transfers (kind, amount, transfer_date, reference, note, requested_by)
  VALUES (p_kind, round(p_amount, 2), p_date, btrim(p_reference), nullif(btrim(coalesce(p_note, '')), ''), auth.uid()) RETURNING id INTO tid;
  PERFORM set_config('app.bank_fn', '', true);
  RETURN tid;
END $$;

CREATE OR REPLACE FUNCTION public.bank_transfer_decide(p_id uuid, p_approve boolean, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE t public.bank_transfers;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only a manager or accountant can decide' USING ERRCODE = '42501'; END IF;
  SELECT * INTO t FROM public.bank_transfers WHERE id = p_id FOR UPDATE;
  IF NOT FOUND OR t.status <> 'pending' THEN RAISE EXCEPTION 'Only a pending transfer can be decided' USING ERRCODE = '22023'; END IF;
  IF t.requested_by = auth.uid() THEN RAISE EXCEPTION 'Someone else must approve a transfer you recorded' USING ERRCODE = '42501'; END IF;
  IF NOT p_approve AND length(btrim(coalesce(p_note, ''))) < 3 THEN RAISE EXCEPTION 'Give a reason for rejecting' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.bank_fn', '1', true);
  IF p_approve THEN
    PERFORM public.gl_post(t.transfer_date, format('%s (ref %s)', CASE t.kind WHEN 'deposit' THEN 'Cash banked to ADB' ELSE 'Cash drawn from ADB' END, t.reference),
      'bank_transfers', t.id::text,
      CASE t.kind
        WHEN 'deposit' THEN jsonb_build_array(jsonb_build_object('code', '1020', 'debit', t.amount), jsonb_build_object('code', '1000', 'credit', t.amount))
        ELSE jsonb_build_array(jsonb_build_object('code', '1000', 'debit', t.amount), jsonb_build_object('code', '1020', 'credit', t.amount)) END, 'approved');
  END IF;
  UPDATE public.bank_transfers SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, decided_by = auth.uid(), decided_at = now(),
         decision_note = nullif(btrim(coalesce(p_note, '')), '') WHERE id = p_id;
  PERFORM set_config('app.bank_fn', '', true);
END $$;

-- The ADB ledger account for a period: opening balance, each movement with a running balance, closing balance.
CREATE OR REPLACE FUNCTION public.adb_statement(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE acc uuid; opening numeric; rows jsonb; closing numeric; unm jsonb;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Finance only' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid period' USING ERRCODE = '22023'; END IF;
  SELECT id INTO acc FROM public.gl_accounts WHERE code = '1020';
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO opening FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
   WHERE l.account_id = acc AND j.entry_date < p_from;
  SELECT coalesce(jsonb_agg(jsonb_build_object('date', entry_date, 'memo', memo, 'source', source_table, 'in', debit, 'out', credit,
           'balance', opening + running) ORDER BY entry_date, created_at, id), '[]'::jsonb)
    INTO rows FROM (
      SELECT j.entry_date, j.memo, j.source_table, j.created_at, j.id, l.debit, l.credit,
             sum(l.debit - l.credit) OVER (ORDER BY j.entry_date, j.created_at, j.id, l.id) AS running
        FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
       WHERE l.account_id = acc AND j.entry_date BETWEEN p_from AND p_to) q;
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO closing FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
   WHERE l.account_id = acc AND j.entry_date <= p_to;
  SELECT jsonb_build_object('count', count(*), 'amount', coalesce(sum(s.amount), 0)) INTO unm
    FROM public.bank_statement_lines s JOIN public.bank_accounts b ON b.id = s.bank_account_id
   WHERE b.name = 'ADB - Agricultural Development Bank' AND s.status = 'unmatched';
  RETURN jsonb_build_object('from', p_from, 'to', p_to, 'opening', opening, 'rows', rows, 'closing', closing,
    'money_in', (SELECT coalesce(sum((x ->> 'in')::numeric), 0) FROM jsonb_array_elements(rows) x),
    'money_out', (SELECT coalesce(sum((x ->> 'out')::numeric), 0) FROM jsonb_array_elements(rows) x), 'unmatched_statement_lines', unm);
END $$;
GRANT EXECUTE ON FUNCTION public.bank_transfer_request(text, numeric, date, text, text), public.bank_transfer_decide(uuid, boolean, text), public.adb_statement(date, date) TO authenticated;
