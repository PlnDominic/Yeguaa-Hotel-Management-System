-- Tests for 20261122_tax_components.sql. Run after all migrations on a mock-auth Postgres (see finance.test.sql).
\set ON_ERROR_STOP 1
\set VERBOSITY terse

INSERT INTO payments (department, method, amount, payer, source_table, source_id, business_date) VALUES
  ('bar', 'cash', 121, 't', 't', 'tax1', current_date),      -- 121 inclusive = 100 net + 21 tax
  ('rooms', 'cash', 100, 't', 't', 'tax2', current_date),    -- 100 inclusive = 82.63 net + 12.40/2.07/2.07/0.83
  ('pool', 'cash', 50, 't', 't', 'tax3', current_date),      -- pool is not taxed by default
  ('deposit', 'cash', 500, 't', 't', 'tax4', current_date);  -- deposits are never taxed

DO $$
DECLARE

BEGIN
  IF (SELECT sum(debit) <> sum(credit) FROM gl_lines) THEN RAISE EXCEPTION 'ledger is out of balance'; END IF;
  IF (SELECT sum(l.credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '2110') <> 27.40 THEN RAISE EXCEPTION 'VAT payable wrong'; END IF;
  IF (SELECT sum(l.credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '2120') <> 4.57 THEN RAISE EXCEPTION 'NHIL payable wrong'; END IF;
  IF (SELECT sum(l.credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '2130') <> 4.57 THEN RAISE EXCEPTION 'GETFund payable wrong'; END IF;
  IF (SELECT sum(l.credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '2140') <> 1.83 THEN RAISE EXCEPTION 'Tourism levy payable wrong'; END IF;
  IF (SELECT sum(l.credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '4200') <> 100 THEN RAISE EXCEPTION 'bar revenue should be net of tax'; END IF;
  IF (SELECT sum(l.credit) FROM gl_lines l JOIN gl_accounts a ON a.id = l.account_id WHERE a.code = '4300') <> 50 THEN RAISE EXCEPTION 'pool should be untaxed'; END IF;
  IF (public.tax_split(100, 'rooms') ->> 'net')::NUMERIC <> 82.63 THEN RAISE EXCEPTION 'tax_split net wrong'; END IF;
END $$;

-- Bad settings are refused.
DO $$ BEGIN
  BEGIN
    UPDATE hotel_settings SET value = '[{"code":"vat","name":"VAT","rate":99,"account":"2110"}]' WHERE key = 'tax_components';
    RAISE EXCEPTION 'a 99%% rate was accepted';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
  BEGIN
    UPDATE hotel_settings SET value = '[{"code":"vat","name":"VAT","rate":15,"account":"4000"}]' WHERE key = 'tax_components';
    RAISE EXCEPTION 'a revenue account was accepted as a tax payable account';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
END $$;
\echo tax_components: ok
