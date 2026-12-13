-- Tests for 20261212_admin_settled_invoices.sql. Run after all migrations on a mock-auth Postgres.
\set ON_ERROR_STOP 1
\set VERBOSITY terse
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-0000-0000-0000000000b1', 'adm3@x'), ('00000000-0000-0000-0000-0000000000b2', 'acc3@x');
INSERT INTO user_profiles (user_id, full_name, role, department) VALUES
  ('00000000-0000-0000-0000-0000000000b1', 'Admin', 'admin', 'Management'), ('00000000-0000-0000-0000-0000000000b2', 'Accountant', 'accountant', 'Accounting');
CREATE OR REPLACE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $f$
  SELECT jsonb_build_object('session_id', nullif(current_setting('request.jwt.claim.session_id', true), ''))
$f$;
INSERT INTO auth.sessions (id, user_id) SELECT ('1' || substr(id::TEXT, 2))::uuid, id FROM auth.users WHERE email LIKE '%@x';
CREATE OR REPLACE FUNCTION pg_temp.as_user(u TEXT) RETURNS void LANGUAGE sql AS $f$
  SELECT set_config('request.jwt.claim.sub', u, false), set_config('request.jwt.claim.session_id', CASE WHEN u = '' THEN '' ELSE '1' || substr(u, 2) END, false);
$f$;
-- a settled stay with an invoice (made by the settlement trigger) and a receipt
DO $$
DECLARE adm TEXT := '00000000-0000-0000-0000-0000000000b1'; acc TEXT := '00000000-0000-0000-0000-0000000000b2'; inv BIGINT; r invoices; n INT;
BEGIN
  PERFORM pg_temp.as_user(adm);
  INSERT INTO checkout_settlements (guest_name, stay_id, check_in_date, check_out_date, nights, room_rate, room_total, total_due, payment_received, balance)
    VALUES ('Settled Guest', '99999999-9999-9999-9999-999999999999', current_date - 2, current_date, 2, 350, 700, 700, 700, 0);
  SELECT id INTO inv FROM invoices WHERE stay_id = '99999999-9999-9999-9999-999999999999';
  IF inv IS NULL THEN RAISE EXCEPTION 'settlement did not create an invoice'; END IF;
  -- accountant: cannot edit or delete a settled invoice
  SET LOCAL ROLE authenticated; PERFORM pg_temp.as_user(acc);
  BEGIN PERFORM admin_edit_settled_invoice(inv, '{"nights":2,"room_rate":400}', '[]'); RAISE EXCEPTION 'accountant edited a settled invoice'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  BEGIN DELETE FROM invoices WHERE id = inv; RAISE EXCEPTION 'accountant deleted a settled invoice'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
  -- admin edits it: room rate 350 -> 400, one extra
  PERFORM pg_temp.as_user(adm);
  r := admin_edit_settled_invoice(inv, '{"nights":2,"room_rate":400}', '[{"name":"Laundry","price":50,"date":"2026-12-01"}]');
  IF r.amount <> 850 OR r.room_total <> 800 THEN RAISE EXCEPTION 'edit did not change the amounts: %', r.amount; END IF;
  -- admin deletes it; the settlement (and so the payment record) stays
  DELETE FROM invoices WHERE id = inv; GET DIAGNOSTICS n = ROW_COUNT;
  RESET ROLE;
  IF n <> 1 THEN RAISE EXCEPTION 'admin could not delete a settled invoice'; END IF;
  IF NOT EXISTS (SELECT 1 FROM checkout_settlements WHERE guest_name = 'Settled Guest') THEN RAISE EXCEPTION 'settlement was removed'; END IF;
END $$;
SELECT 'ok';
