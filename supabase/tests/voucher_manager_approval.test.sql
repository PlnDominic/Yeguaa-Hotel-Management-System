\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;
DO $$ DECLARE f UUID; a UUID; v UUID; BEGIN
  INSERT INTO public.petty_cash_floats (department, custodian, float_size) VALUES ('TestDept', gen_random_uuid(), 500) RETURNING id INTO f;
  SELECT id INTO a FROM public.gl_accounts WHERE type = 'expense' AND is_active LIMIT 1;
  INSERT INTO public.petty_cash_vouchers (float_id, account_id, amount, payee, description, receipt_path, requested_by)
    VALUES (f, a, 20, 'Shop', 'Cleaning soap', 'r/1.jpg', gen_random_uuid()) RETURNING id INTO v;
  PERFORM pg_temp.check('a small voucher (GHS 20) waits for a manager', (SELECT status FROM public.petty_cash_vouchers WHERE id = v) = 'pending');
  PERFORM pg_temp.check('a small voucher has no approver yet', (SELECT approved_by IS NULL AND decided_at IS NULL FROM public.petty_cash_vouchers WHERE id = v));
END $$;
