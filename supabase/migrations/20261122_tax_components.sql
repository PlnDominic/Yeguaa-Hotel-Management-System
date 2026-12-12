-- =====================================================================================
-- Tax components: VAT, NHIL, GETFund levy and Tourism levy kept apart so each can be paid to its authority.
--   * Prices are tax-INCLUSIVE:  net = gross / (1 + sum of rates / 100);  component = net x rate.
--   * hotel_settings.tax_components   the components, their rates and the payable account each posts to
--   * hotel_settings.tax_departments  which departments are taxed (rooms, restaurant, bar by default)
--   * accounts 2110 VAT, 2120 NHIL, 2130 GETFund, 2140 Tourism levy payable (2100 stays for history)
--   * payments_post() credits each component to its own account instead of one lump on 2100
--   * tax_split() / tax_remittance(): the split for one amount, and what is owed per authority for a period
-- Replaces hotel_settings.tax_rates, which held one percentage per department and was never set.
-- Safe to run more than once. Needs 20261102 (accounting ledger).
-- =====================================================================================

INSERT INTO public.gl_accounts (code, name, type, is_system) VALUES
  ('2110', 'VAT payable', 'liability', true),
  ('2120', 'NHIL payable', 'liability', true),
  ('2130', 'GETFund levy payable', 'liability', true),
  ('2140', 'Tourism levy payable', 'liability', true)
ON CONFLICT (code) DO NOTHING;

INSERT INTO public.hotel_settings (key, value) VALUES
  ('tax_components', '[
    {"code": "vat",     "name": "VAT",          "rate": 15,  "account": "2110"},
    {"code": "nhil",    "name": "NHIL",         "rate": 2.5, "account": "2120"},
    {"code": "getfund", "name": "GETFund Levy", "rate": 2.5, "account": "2130"},
    {"code": "tourism", "name": "Tourism Levy", "rate": 1,   "account": "2140"}
  ]'::jsonb),
  ('tax_departments', '{"rooms": true, "restaurant": true, "bar": true, "pool": false, "services": false}'::jsonb)
ON CONFLICT (key) DO NOTHING;

-- Keep the settings well-formed: a bad rate or a missing payable account would break every receipt posting.
CREATE OR REPLACE FUNCTION public.tax_settings_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE c JSONB;
BEGIN
  IF NEW.key = 'tax_components' THEN
    IF jsonb_typeof(NEW.value) <> 'array' THEN RAISE EXCEPTION 'tax_components must be a list' USING ERRCODE = '22023'; END IF;
    FOR c IN SELECT * FROM jsonb_array_elements(NEW.value) LOOP
      IF COALESCE(c ->> 'code', '') = '' OR COALESCE(c ->> 'name', '') = '' THEN
        RAISE EXCEPTION 'Every tax component needs a code and a name' USING ERRCODE = '22023';
      END IF;
      IF (c ->> 'rate') IS NULL OR (c ->> 'rate')::NUMERIC < 0 OR (c ->> 'rate')::NUMERIC > 50 THEN
        RAISE EXCEPTION 'Tax rate for % must be between 0 and 50', c ->> 'name' USING ERRCODE = '22023';
      END IF;
      IF NOT EXISTS (SELECT 1 FROM public.gl_accounts WHERE code = c ->> 'account' AND type = 'liability') THEN
        RAISE EXCEPTION 'Tax component % needs an existing liability account', c ->> 'name' USING ERRCODE = '22023';
      END IF;
    END LOOP;
    IF (SELECT COALESCE(SUM((e ->> 'rate')::NUMERIC), 0) FROM jsonb_array_elements(NEW.value) e) > 60 THEN
      RAISE EXCEPTION 'Tax rates add up to more than 60%%' USING ERRCODE = '22023';
    END IF;
  ELSIF NEW.key = 'tax_departments' THEN
    IF jsonb_typeof(NEW.value) <> 'object' THEN RAISE EXCEPTION 'tax_departments must be an object' USING ERRCODE = '22023'; END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS hotel_settings_tax_guard ON public.hotel_settings;
CREATE TRIGGER hotel_settings_tax_guard BEFORE INSERT OR UPDATE ON public.hotel_settings
  FOR EACH ROW EXECUTE FUNCTION public.tax_settings_guard();

-- Split a tax-inclusive amount: {net, tax, components: [{code, name, rate, account, amount}]}.
-- Each component is rounded to the pesewa and the net takes the remainder, so the parts add up to the amount.
CREATE OR REPLACE FUNCTION public.tax_split(p_amount NUMERIC, p_dept TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  comps JSONB; depts JSONB; c JSONB;
  total NUMERIC := ROUND(COALESCE(p_amount, 0), 2);
  s NUMERIC := 0; net_exact NUMERIC; amt NUMERIC; tax NUMERIC := 0; parts JSONB := '[]'::jsonb;
BEGIN
  SELECT value INTO comps FROM public.hotel_settings WHERE key = 'tax_components';
  SELECT value INTO depts FROM public.hotel_settings WHERE key = 'tax_departments';
  IF comps IS NULL OR total <= 0 OR COALESCE((depts ->> lower(p_dept))::BOOLEAN, false) = false THEN
    RETURN jsonb_build_object('net', total, 'tax', 0, 'components', '[]'::jsonb);
  END IF;
  FOR c IN SELECT * FROM jsonb_array_elements(comps) LOOP s := s + GREATEST(COALESCE((c ->> 'rate')::NUMERIC, 0), 0); END LOOP;
  IF s <= 0 THEN RETURN jsonb_build_object('net', total, 'tax', 0, 'components', '[]'::jsonb); END IF;
  net_exact := total / (1 + s / 100);
  FOR c IN SELECT * FROM jsonb_array_elements(comps) LOOP
    amt := ROUND(net_exact * GREATEST(COALESCE((c ->> 'rate')::NUMERIC, 0), 0) / 100, 2);
    tax := tax + amt;
    parts := parts || jsonb_build_array(jsonb_build_object(
      'code', c ->> 'code', 'name', c ->> 'name', 'rate', (c ->> 'rate')::NUMERIC, 'account', c ->> 'account', 'amount', amt));
  END LOOP;
  RETURN jsonb_build_object('net', total - tax, 'tax', tax, 'components', parts);
END $$;
REVOKE ALL ON FUNCTION public.tax_split(NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.tax_split(NUMERIC, TEXT) TO authenticated;

-- Post a receipt: Dr cash/momo/bank/card, Cr revenue (net of tax), Cr each tax component's own payable account.
CREATE OR REPLACE FUNCTION public.payments_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE split JSONB; comp JSONB; lines JSONB;
BEGIN
  IF NOT NEW.post_ledger THEN RETURN NEW; END IF;
  split := public.tax_split(NEW.amount, NEW.department);
  lines := jsonb_build_array(
    jsonb_build_object('code', public.method_account(NEW.method), 'debit', NEW.amount),
    jsonb_build_object('code', public.department_account(NEW.department), 'credit', (split ->> 'net')::NUMERIC));
  FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
    IF (comp ->> 'amount')::NUMERIC > 0 THEN
      lines := lines || jsonb_build_array(jsonb_build_object('code', comp ->> 'account', 'credit', (comp ->> 'amount')::NUMERIC));
    END IF;
  END LOOP;
  PERFORM public.gl_post(NEW.business_date, format('%s receipt (%s)', initcap(NEW.department), NEW.method),
                         'payments', NEW.id::TEXT, lines);
  RETURN NEW;
END $$;

-- What is owed to each authority for a period: credits less debits (refunds) on each tax payable account.
CREATE OR REPLACE FUNCTION public.tax_remittance(p_from DATE, p_to DATE)
RETURNS TABLE (account_code TEXT, account_name TEXT, collected NUMERIC)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only managers and accountants can see tax figures' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT a.code, a.name, COALESCE(m.net, 0)::NUMERIC
  FROM public.gl_accounts a
  LEFT JOIN (
    SELECT l.account_id, SUM(l.credit - l.debit) AS net
    FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
    WHERE j.entry_date BETWEEN p_from AND p_to
    GROUP BY l.account_id
  ) m ON m.account_id = a.id
  WHERE a.code IN ('2110', '2120', '2130', '2140', '2100')
  ORDER BY a.code;
END $$;
REVOKE ALL ON FUNCTION public.tax_remittance(DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.tax_remittance(DATE, DATE) TO authenticated;

NOTIFY pgrst, 'reload schema';
