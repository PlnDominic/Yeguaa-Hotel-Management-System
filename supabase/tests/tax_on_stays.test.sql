-- Tests for 20261123_tax_on_stays.sql. Run after all migrations on a mock-auth Postgres (see finance.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

-- The guard trigger needs a real stay; the journal posting is what is under test here.
ALTER TABLE checkout_settlements DISABLE TRIGGER checkout_settlement_before;

-- Room 200 + late fee 42 (rooms: 242), restaurant room service 121, other service 30 (untaxed by default).
-- Deposit 100 held, 293 paid now: 393 in total.
INSERT INTO checkout_settlements (guest_name, check_in_date, check_out_date, room_total, late_checkout_fee, extras, extras_total,
                                  deposit_paid, payment_received, payment_method, total_due, balance)
VALUES ('Test Guest', now() - interval '2 days', now(), 200, 42,
        '[{"source":"restaurant","description":"Room service","amount":121},{"source":"service","description":"Laundry","amount":30}]'::jsonb,
        151, 100, 293, 'cash', 393, 0);

DO $$
DECLARE
  cr TEXT := 'select coalesce(sum(l.credit),0) from gl_lines l join gl_accounts a on a.id=l.account_id where a.code = ';
  v NUMERIC;
BEGIN
  IF (SELECT sum(debit) <> sum(credit) FROM gl_lines) THEN RAISE EXCEPTION 'settlement journal is out of balance'; END IF;
  EXECUTE cr || '''4000''' INTO v; IF v <> 200 THEN RAISE EXCEPTION 'rooms revenue should be the net 200, got %', v; END IF;
  EXECUTE cr || '''4400''' INTO v; IF v <> 130 THEN RAISE EXCEPTION 'extras revenue should be 100 + 30, got %', v; END IF;
  EXECUTE cr || '''2110''' INTO v; IF v <> 45 THEN RAISE EXCEPTION 'VAT should be 45, got %', v; END IF;
  EXECUTE cr || '''2120''' INTO v; IF v <> 7.5 THEN RAISE EXCEPTION 'NHIL should be 7.50, got %', v; END IF;
  EXECUTE cr || '''2130''' INTO v; IF v <> 7.5 THEN RAISE EXCEPTION 'GETFund should be 7.50, got %', v; END IF;
  EXECUTE cr || '''2140''' INTO v; IF v <> 3 THEN RAISE EXCEPTION 'Tourism levy should be 3.00, got %', v; END IF;
  IF public.tax_department('restaurant') <> 'restaurant' OR public.tax_department('service') <> 'services'
     OR public.tax_department(NULL) <> 'services' THEN RAISE EXCEPTION 'tax_department mapping wrong'; END IF;
END $$;
\echo tax_on_stays: ok
