-- Removing a ledger journal left behind by test data.
-- Automatic journals point at the record that produced them (source_table / source_id: a payment, a check-out settlement, ...).
-- When test data was cleared but its journal was not, the journal stays in the books pointing at nothing. The project owner
-- can erase such a leftover from the Supabase SQL editor:
--     SELECT public.owner_purge_orphan_journal(<journal no>, 'Left over from a QA test check-out');
-- It removes the journal, its lines, any reversal posted against it, and payments still pointing at the same missing record
-- (for a check-out settlement: the payment recorded for the cash-up). One row in test_data_purges records it.
-- It refuses: a journal whose source record still exists (use owner_purge_test_payment or the Guests page instead),
-- a manual journal or a reversal on its own, a journal in a closed month, and payments matched to a bank line.
-- It only runs in the SQL editor (no signed-in app user). Safe to run more than once. Needs 20261230.

ALTER TABLE public.test_data_purges ALTER COLUMN payment_id DROP NOT NULL;
ALTER TABLE public.test_data_purges ADD COLUMN IF NOT EXISTS payments JSONB;

-- The row guard from 20261230 also lets through the owner's purge of one leftover journal (and its reversals).
CREATE OR REPLACE FUNCTION public.gl_immutable_unless_test_purge() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE v TEXT := nullif(current_setting('app.purging_test_payment', true), '');
  vj TEXT := nullif(current_setting('app.purging_test_journal', true), ''); jid UUID;
BEGIN
  IF TG_OP = 'DELETE' AND (v IS NOT NULL OR vj IS NOT NULL) AND current_user IN ('postgres', 'supabase_admin') THEN
    IF TG_TABLE_NAME = 'payment_deletions' THEN
      IF OLD.payment_id::TEXT = v THEN RETURN OLD; END IF;
    ELSE
      jid := CASE WHEN TG_TABLE_NAME = 'gl_lines' THEN (to_jsonb(OLD) ->> 'journal_id')::UUID ELSE (to_jsonb(OLD) ->> 'id')::UUID END;
      IF v IS NOT NULL AND EXISTS (SELECT 1 FROM public.gl_journals j WHERE j.id = jid AND ((j.source_table = 'payments' AND j.source_id = v)
           OR EXISTS (SELECT 1 FROM public.gl_journals o WHERE o.id = j.reversal_of AND o.source_table = 'payments' AND o.source_id = v))) THEN
        RETURN OLD;
      END IF;
      IF vj IS NOT NULL AND EXISTS (SELECT 1 FROM public.gl_journals j WHERE j.id = jid AND (j.id::TEXT = vj OR j.reversal_of::TEXT = vj)) THEN
        RETURN OLD;
      END IF;
    END IF;
  END IF;
  RAISE EXCEPTION 'Ledger entries cannot be changed or deleted; post a reversal instead' USING ERRCODE = '42501';
END $$;
REVOKE ALL ON FUNCTION public.gl_immutable_unless_test_purge() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.owner_purge_orphan_journal(p_journal_no BIGINT, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j public.gl_journals; still_there BOOLEAN := false; jids UUID[]; jdump JSONB; pdump JSONB; pids UUID[]; closed DATE; nl INT; np INT := 0;
BEGIN
  IF auth.uid() IS NOT NULL OR session_user NOT IN ('postgres', 'supabase_admin') THEN
    RAISE EXCEPTION 'Only the project owner can erase a ledger journal, from the Supabase SQL editor' USING ERRCODE = '42501';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 3 THEN RAISE EXCEPTION 'Give a reason' USING ERRCODE = '22023'; END IF;
  SELECT * INTO j FROM public.gl_journals WHERE journal_no = p_journal_no;
  IF NOT FOUND THEN RAISE EXCEPTION 'Journal #% not found', p_journal_no USING ERRCODE = '22023'; END IF;
  IF j.kind <> 'auto' OR j.source_table IS NULL OR j.source_id IS NULL THEN
    RAISE EXCEPTION 'Journal #% is a % journal, not an automatic one; reverse it instead', p_journal_no, j.kind USING ERRCODE = '22023';
  END IF;
  IF to_regclass('public.' || quote_ident(j.source_table)) IS NOT NULL AND EXISTS (
       SELECT 1 FROM pg_attribute WHERE attrelid = to_regclass('public.' || quote_ident(j.source_table)) AND attname = 'id' AND NOT attisdropped) THEN
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE id::TEXT = $1)', j.source_table) INTO still_there USING j.source_id;
  END IF;
  IF still_there THEN
    RAISE EXCEPTION 'The % record behind journal #% still exists; remove the test record itself instead (owner_purge_test_payment for a payment, Guests > Delete permanently for a stay)',
      j.source_table, p_journal_no USING ERRCODE = '22023';
  END IF;

  SELECT array_agg(id) INTO jids FROM public.gl_journals WHERE id = j.id OR reversal_of = j.id;
  SELECT min(g.month) INTO closed FROM public.gl_journals x JOIN public.gl_periods g ON g.month = date_trunc('month', x.entry_date)::DATE AND g.status = 'closed'
   WHERE x.id = ANY (jids);
  IF closed IS NOT NULL THEN
    RAISE EXCEPTION 'The books for % are closed; reopen that month first', to_char(closed, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;

  -- Payments that point at the same missing record and post no journal of their own (a check-out's cash-up row).
  SELECT array_agg(id), coalesce(jsonb_agg(to_jsonb(p)), '[]') INTO pids, pdump FROM public.payments p
   WHERE p.source_table = j.source_table AND p.source_id = j.source_id;
  pids := coalesce(pids, '{}');
  IF EXISTS (SELECT 1 FROM public.payments WHERE id = ANY (pids) AND post_ledger) THEN
    RAISE EXCEPTION 'A payment for this record posts its own journal; erase it with owner_purge_test_payment first' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM public.bank_statement_lines WHERE payment_id = ANY (pids)) THEN
    RAISE EXCEPTION 'A payment for this record is matched to a bank statement line; unmatch it first' USING ERRCODE = '22023';
  END IF;

  SELECT coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object('lines',
           (SELECT jsonb_agg(jsonb_build_object('code', a.code, 'debit', l.debit, 'credit', l.credit))
              FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = x.id)) ORDER BY x.journal_no), '[]')
    INTO jdump FROM public.gl_journals x WHERE x.id = ANY (jids);
  INSERT INTO public.test_data_purges (payment_id, payments, journals, reason) VALUES (NULL, pdump, jdump, btrim(p_reason));

  PERFORM set_config('app.purging_test_journal', j.id::TEXT, true);
  DELETE FROM public.gl_lines WHERE journal_id = ANY (jids);
  GET DIAGNOSTICS nl = ROW_COUNT;
  DELETE FROM public.gl_journals WHERE id = ANY (jids) AND reversal_of IS NOT NULL;
  DELETE FROM public.gl_journals WHERE id = ANY (jids);
  PERFORM set_config('app.purging_test_journal', '', true);

  IF cardinality(pids) > 0 THEN
    FOR i IN 1 .. cardinality(pids) LOOP
      PERFORM set_config('app.deleting_payment', pids[i]::TEXT, true);
      DELETE FROM public.payments WHERE id = pids[i];
      PERFORM set_config('app.deleting_payment', '', true);
      np := np + 1;
    END LOOP;
  END IF;
  UPDATE public.red_flags SET status = 'resolved', note = 'Leftover test record erased: ' || btrim(p_reason)
   WHERE ((table_name = j.source_table AND row_id = j.source_id) OR (table_name = 'payments' AND row_id = ANY (SELECT unnest(pids)::TEXT)))
     AND status <> 'resolved';

  RETURN jsonb_build_object('erased_journal', p_journal_no, 'memo', j.memo, 'source', j.source_table || ' ' || j.source_id,
                            'journals_removed', cardinality(jids), 'ledger_lines_removed', nl, 'payments_removed', np);
END $$;
REVOKE ALL ON FUNCTION public.owner_purge_orphan_journal(BIGINT, TEXT) FROM PUBLIC, anon, authenticated;
