-- Tests for 20261231_owner_purge_orphan_journal.sql. Run as the database owner after all migrations on a mock-auth Postgres.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
DO $$
DECLARE gone TEXT := 'd9ed83ef-0000-0000-0000-00000000c0de'; jorph UUID; jreal UUID; pay UUID; real_pay UUID; res JSONB; n BIGINT; real_no BIGINT;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', '', false);
  -- A check-out whose settlement row is gone: its journal and its cash-up payment are left behind.
  jorph := gl_post(current_date, 'Check-out settlement: QA MOCK', 'checkout_settlements', gone,
                   '[{"code": "1000", "debit": 1}, {"code": "4400", "credit": 1}]'::jsonb);
  INSERT INTO payments (department, method, amount, payer, source_table, source_id, post_ledger) VALUES ('rooms', 'cash', 1, 'QA MOCK', 'checkout_settlements', gone, false)
    RETURNING id INTO pay;
  -- A real receipt that must stay.
  INSERT INTO payments (department, method, amount, payer) VALUES ('bar', 'cash', 30, 'Real') RETURNING id INTO real_pay;
  SELECT journal_no INTO real_no FROM gl_journals WHERE source_table = 'payments' AND source_id = real_pay::TEXT;
  SELECT journal_no INTO n FROM gl_journals WHERE id = jorph;

  -- Not from the app.
  PERFORM set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000aa', false);
  BEGIN PERFORM owner_purge_orphan_journal(n, 'qa'); RAISE EXCEPTION 'app user could purge'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM set_config('request.jwt.claim.sub', '', false);
  -- Refused while the source record exists.
  BEGIN PERFORM owner_purge_orphan_journal(real_no, 'qa'); RAISE EXCEPTION 'live journal erased'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
  BEGIN PERFORM owner_purge_orphan_journal(999999, 'qa'); RAISE EXCEPTION 'unknown journal'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;

  res := owner_purge_orphan_journal(n, 'Left over from a QA test check-out');
  IF (res ->> 'ledger_lines_removed')::int <> 2 OR (res ->> 'payments_removed')::int <> 1 THEN RAISE EXCEPTION 'unexpected result %', res; END IF;
  IF EXISTS (SELECT 1 FROM gl_journals WHERE id = jorph) OR EXISTS (SELECT 1 FROM gl_lines WHERE journal_id = jorph) THEN RAISE EXCEPTION 'journal left'; END IF;
  IF EXISTS (SELECT 1 FROM payments WHERE id = pay) THEN RAISE EXCEPTION 'cash-up payment left'; END IF;
  IF NOT EXISTS (SELECT 1 FROM gl_journals WHERE journal_no = real_no) OR NOT EXISTS (SELECT 1 FROM payments WHERE id = real_pay) THEN RAISE EXCEPTION 'real data touched'; END IF;
  IF NOT EXISTS (SELECT 1 FROM test_data_purges WHERE journals -> 0 ->> 'source_id' = gone) THEN RAISE EXCEPTION 'not logged'; END IF;

  -- The switch only opens the journal it names.
  PERFORM set_config('app.purging_test_journal', jorph::TEXT, true);
  BEGIN DELETE FROM gl_journals WHERE journal_no = real_no; RAISE EXCEPTION 'other journal deletable'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM set_config('app.purging_test_journal', '', true);
  BEGIN DELETE FROM gl_lines WHERE true; RAISE EXCEPTION 'ledger unlocked'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  RAISE NOTICE 'owner purge orphan journal ok';
END $$;
