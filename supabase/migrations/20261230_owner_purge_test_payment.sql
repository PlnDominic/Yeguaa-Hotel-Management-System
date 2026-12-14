-- Removing a test payment that was recorded in the live system.
-- A real mistake is corrected with a reversal (admin_delete_duplicate_payment), which leaves the original and the reversal
-- in the books. A payment made only to test the system should not be in the books at all, so the project owner can erase it
-- completely from the Supabase SQL editor:
--     SELECT public.owner_purge_test_payment('<payment id>', 'Test deposit made while setting up');
-- It removes, in one transaction:
--   * the payment and, for a booking deposit, its reservation_deposits row,
--   * every ledger journal for that payment (the receipt, a duplicate-removal reversal, any manual reversal of them) and their lines,
--   * the payment_deletions copy, if the payment was already removed as a duplicate (pass the same payment id),
-- and resolves any red flag raised for it. One row in test_data_purges records what was erased, when and why.
-- It refuses a payment that something real depends on: matched to a bank line, used in a check-out settlement, or a deposit
-- counted in a stay that has checked out (delete that test guest from the Guests page instead), and journals in a closed month.
-- It only runs in the SQL editor (no signed-in app user): nobody can call it from the app.
-- Safe to run more than once. Needs 20261209, 20261216 and 20261229.

CREATE TABLE IF NOT EXISTS public.test_data_purges (
  id          BIGSERIAL PRIMARY KEY,
  payment_id  UUID NOT NULL,
  payment     JSONB,
  reservation_deposit JSONB,
  journals    JSONB NOT NULL DEFAULT '[]',
  reason      TEXT NOT NULL CHECK (length(btrim(reason)) >= 3),
  purged_by   TEXT NOT NULL DEFAULT session_user,
  purged_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.test_data_purges ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS test_data_purges_select ON public.test_data_purges;
CREATE POLICY test_data_purges_select ON public.test_data_purges FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.test_data_purges FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.test_data_purges TO authenticated;
DROP TRIGGER IF EXISTS test_data_purges_immutable ON public.test_data_purges;
CREATE TRIGGER test_data_purges_immutable BEFORE UPDATE OR DELETE ON public.test_data_purges FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

-- gl_journals, gl_lines and payment_deletions refuse every edit and delete. Their row guard is replaced by one that lets through
-- exactly one thing: the owner's purge (running as the database owner) deleting the rows of the one test payment it was given.
CREATE OR REPLACE FUNCTION public.gl_immutable_unless_test_purge() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE v TEXT := nullif(current_setting('app.purging_test_payment', true), ''); jid UUID;
BEGIN
  IF TG_OP = 'DELETE' AND v IS NOT NULL AND current_user IN ('postgres', 'supabase_admin') THEN
    IF TG_TABLE_NAME = 'payment_deletions' THEN
      IF OLD.payment_id::TEXT = v THEN RETURN OLD; END IF;
    ELSE
      jid := CASE WHEN TG_TABLE_NAME = 'gl_lines' THEN (to_jsonb(OLD) ->> 'journal_id')::UUID ELSE (to_jsonb(OLD) ->> 'id')::UUID END;
      IF EXISTS (SELECT 1 FROM public.gl_journals j WHERE j.id = jid AND ((j.source_table = 'payments' AND j.source_id = v)
           OR EXISTS (SELECT 1 FROM public.gl_journals o WHERE o.id = j.reversal_of AND o.source_table = 'payments' AND o.source_id = v))) THEN
        RETURN OLD;
      END IF;
    END IF;
  END IF;
  RAISE EXCEPTION 'Ledger entries cannot be changed or deleted; post a reversal instead' USING ERRCODE = '42501';
END $$;
REVOKE ALL ON FUNCTION public.gl_immutable_unless_test_purge() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS gl_journals_immutable ON public.gl_journals;
CREATE TRIGGER gl_journals_immutable BEFORE UPDATE OR DELETE ON public.gl_journals FOR EACH ROW EXECUTE FUNCTION public.gl_immutable_unless_test_purge();
DROP TRIGGER IF EXISTS gl_lines_immutable ON public.gl_lines;
CREATE TRIGGER gl_lines_immutable BEFORE UPDATE OR DELETE ON public.gl_lines FOR EACH ROW EXECUTE FUNCTION public.gl_immutable_unless_test_purge();
DROP TRIGGER IF EXISTS payment_deletions_immutable ON public.payment_deletions;
CREATE TRIGGER payment_deletions_immutable BEFORE UPDATE OR DELETE ON public.payment_deletions FOR EACH ROW EXECUTE FUNCTION public.gl_immutable_unless_test_purge();

CREATE OR REPLACE FUNCTION public.owner_purge_test_payment(p_id UUID, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p public.payments; pd public.payment_deletions; d public.reservation_deposits; c public.checkin_records;
  dep JSONB; jids UUID[]; jdump JSONB; closed DATE; nj INT; nl INT; nf INT;
BEGIN
  IF auth.uid() IS NOT NULL OR session_user NOT IN ('postgres', 'supabase_admin') THEN
    RAISE EXCEPTION 'Only the project owner can erase a test payment, from the Supabase SQL editor' USING ERRCODE = '42501';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 3 THEN RAISE EXCEPTION 'Give a reason' USING ERRCODE = '22023'; END IF;

  SELECT * INTO p FROM public.payments WHERE id = p_id FOR UPDATE;
  SELECT * INTO pd FROM public.payment_deletions WHERE payment_id = p_id;
  SELECT array_agg(id) INTO jids FROM public.gl_journals WHERE source_table = 'payments' AND source_id = p_id::TEXT;
  IF p.id IS NULL AND pd.payment_id IS NULL AND jids IS NULL THEN
    RAISE EXCEPTION 'No payment, removed payment or ledger entry found for %', p_id USING ERRCODE = '22023';
  END IF;
  IF p.id IS NOT NULL AND NOT p.post_ledger THEN
    RAISE EXCEPTION 'This payment belongs to a check-out settlement; delete that test guest from the Guests page instead' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM public.bank_statement_lines WHERE payment_id = p_id) THEN
    RAISE EXCEPTION 'This payment is matched to a bank statement line; unmatch it first' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM public.checkout_settlements WHERE deposit_payment_id = p_id) THEN
    RAISE EXCEPTION 'This deposit was used at check-out; delete that test guest from the Guests page instead' USING ERRCODE = '22023';
  END IF;

  -- The booking deposit behind it: live, or the copy kept when it was removed as a duplicate.
  SELECT * INTO d FROM public.reservation_deposits WHERE payment_id = p_id FOR UPDATE;
  dep := CASE WHEN d.id IS NOT NULL THEN to_jsonb(d) ELSE pd.reservation_deposit END;
  IF d.applied_checkin_id IS NOT NULL THEN
    SELECT * INTO c FROM public.checkin_records WHERE id = d.applied_checkin_id;
    IF EXISTS (SELECT 1 FROM public.checkout_settlements s
                WHERE s.deposit_payment_id = public.checkin_deposit_ref(c.id)
                   OR (s.stay_id IS NULL AND s.room_id = c.room_id AND s.deposit_paid > 0 AND s.created_at >= c.created_at)) THEN
      RAISE EXCEPTION 'This deposit was counted when the guest checked out; delete that test guest from the Guests page instead' USING ERRCODE = '22023';
    END IF;
  END IF;

  -- Every journal for the payment, plus any reversal posted against one of them.
  SELECT array_agg(id) INTO jids FROM public.gl_journals
   WHERE (source_table = 'payments' AND source_id = p_id::TEXT)
      OR reversal_of IN (SELECT id FROM public.gl_journals WHERE source_table = 'payments' AND source_id = p_id::TEXT);
  jids := coalesce(jids, '{}');
  SELECT min(g.month) INTO closed FROM public.gl_journals j JOIN public.gl_periods g ON g.month = date_trunc('month', j.entry_date)::DATE AND g.status = 'closed'
   WHERE j.id = ANY (jids);
  IF closed IS NOT NULL THEN
    RAISE EXCEPTION 'The books for % are closed; reopen that month first', to_char(closed, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  SELECT coalesce(jsonb_agg(to_jsonb(j) || jsonb_build_object('lines',
           (SELECT jsonb_agg(jsonb_build_object('code', a.code, 'debit', l.debit, 'credit', l.credit))
              FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = j.id)) ORDER BY j.journal_no), '[]')
    INTO jdump FROM public.gl_journals j WHERE j.id = ANY (jids);

  INSERT INTO public.test_data_purges (payment_id, payment, reservation_deposit, journals, reason)
  VALUES (p_id, CASE WHEN p.id IS NOT NULL THEN to_jsonb(p) ELSE pd.payment END, dep, jdump, btrim(p_reason));

  PERFORM set_config('app.purging_test_payment', p_id::TEXT, true);
  DELETE FROM public.gl_lines WHERE journal_id = ANY (jids);
  GET DIAGNOSTICS nl = ROW_COUNT;
  DELETE FROM public.gl_journals WHERE id = ANY (jids) AND reversal_of IS NOT NULL;
  DELETE FROM public.gl_journals WHERE id = ANY (jids);
  nj := cardinality(jids);
  DELETE FROM public.payment_deletions WHERE payment_id = p_id;
  PERFORM set_config('app.purging_test_payment', '', true);

  IF d.id IS NOT NULL THEN DELETE FROM public.reservation_deposits WHERE id = d.id; END IF;
  IF p.id IS NOT NULL THEN
    PERFORM set_config('app.deleting_payment', p_id::TEXT, true);
    DELETE FROM public.payments WHERE id = p_id;
    PERFORM set_config('app.deleting_payment', '', true);
  END IF;
  UPDATE public.red_flags SET status = 'resolved', note = 'Test payment erased: ' || btrim(p_reason)
   WHERE table_name = 'payments' AND row_id = p_id::TEXT AND status <> 'resolved';
  GET DIAGNOSTICS nf = ROW_COUNT;

  RETURN jsonb_build_object('erased_payment', p_id, 'booking_deposit', dep ->> 'id', 'journals_removed', nj, 'ledger_lines_removed', nl,
                            'red_flags_resolved', nf);
END $$;
REVOKE ALL ON FUNCTION public.owner_purge_test_payment(UUID, TEXT) FROM PUBLIC, anon, authenticated;
