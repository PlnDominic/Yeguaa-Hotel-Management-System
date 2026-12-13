-- Removing a duplicate payment. Payments are locked against edits and deletes, so the only door is this function, which an
-- administrator (or the project owner in the Supabase SQL editor) can use for a payment that was recorded twice. It:
--   * reverses the payment's ledger entry (a reversal journal; the original stays in the books),
--   * keeps a permanent copy of the payment and the reason in payment_deletions,
--   * refuses a payment that something else depends on (matched to a bank line, a reservation deposit, or a check-out settlement).
CREATE TABLE IF NOT EXISTS public.payment_deletions (
  payment_id  UUID PRIMARY KEY,
  payment     JSONB NOT NULL,
  reason      TEXT NOT NULL CHECK (length(btrim(reason)) >= 3),
  reversal_journals UUID[] NOT NULL DEFAULT '{}',
  deleted_by  UUID DEFAULT auth.uid(),
  deleted_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.payment_deletions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS payment_deletions_select ON public.payment_deletions;
CREATE POLICY payment_deletions_select ON public.payment_deletions FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.payment_deletions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.payment_deletions TO authenticated;
DROP TRIGGER IF EXISTS payment_deletions_immutable ON public.payment_deletions;
CREATE TRIGGER payment_deletions_immutable BEFORE UPDATE OR DELETE ON public.payment_deletions FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

-- The guard still refuses every edit and delete, except the one delete the function below is making.
CREATE OR REPLACE FUNCTION public.payments_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' AND current_setting('app.deleting_payment', true) = OLD.id::TEXT THEN RETURN OLD; END IF;
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    RAISE EXCEPTION 'Payments cannot be changed or deleted; record a refund approved by a manager instead' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL THEN NEW.received_by := auth.uid(); END IF;   -- always the signed-in person
  IF NEW.reference IS NOT NULL THEN NEW.reference := btrim(NEW.reference); END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.admin_delete_duplicate_payment(p_id UUID, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p public.payments; j public.gl_journals; ln RECORD; lines JSONB; rj UUID; revs UUID[] := '{}';
BEGIN
  IF auth.uid() IS NULL THEN
    IF session_user NOT IN ('postgres', 'supabase_admin') THEN RAISE EXCEPTION 'Only an administrator can delete a payment' USING ERRCODE = '42501'; END IF;
  ELSIF NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can delete a payment' USING ERRCODE = '42501';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 3 THEN RAISE EXCEPTION 'Give a reason' USING ERRCODE = '22023'; END IF;
  SELECT * INTO p FROM public.payments WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found' USING ERRCODE = '22023'; END IF;
  IF NOT p.post_ledger THEN RAISE EXCEPTION 'This payment belongs to a check-out settlement; cancel or correct the settlement instead' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.bank_statement_lines WHERE payment_id = p_id) THEN RAISE EXCEPTION 'This payment is matched to a bank statement line; unmatch it first' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.reservation_deposits WHERE payment_id = p_id) OR EXISTS (SELECT 1 FROM public.checkout_settlements WHERE deposit_payment_id = p_id) THEN
    RAISE EXCEPTION 'This payment is a deposit for a booking or part of a check-out settlement; it cannot be deleted as a duplicate' USING ERRCODE = '22023';
  END IF;

  FOR j IN SELECT * FROM public.gl_journals WHERE source_table = 'payments' AND source_id = p_id::TEXT AND kind = 'auto'
           AND NOT EXISTS (SELECT 1 FROM public.gl_journals r WHERE r.reversal_of = gl_journals.id) LOOP
    lines := '[]'::jsonb;
    FOR ln IN SELECT a.code, l.debit, l.credit FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = j.id LOOP
      lines := lines || jsonb_build_array(jsonb_build_object('code', ln.code, 'debit', ln.credit, 'credit', ln.debit));
    END LOOP;
    rj := public.gl_post(current_date, format('Duplicate payment removed (%s %s): %s', p.department, p.method, btrim(p_reason)),
                         'payments', p_id::TEXT, lines, 'delete', 'reversal', btrim(p_reason), NULL, j.id);
    IF rj IS NOT NULL THEN revs := revs || rj; END IF;
  END LOOP;

  INSERT INTO public.payment_deletions (payment_id, payment, reason, reversal_journals) VALUES (p_id, to_jsonb(p), btrim(p_reason), revs);
  PERFORM set_config('app.deleting_payment', p_id::TEXT, true);
  DELETE FROM public.payments WHERE id = p_id;
  PERFORM set_config('app.deleting_payment', '', true);
  RETURN jsonb_build_object('deleted', p_id, 'reversal_journals', revs);
END $$;
REVOKE ALL ON FUNCTION public.admin_delete_duplicate_payment(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_delete_duplicate_payment(UUID, TEXT) TO authenticated;
