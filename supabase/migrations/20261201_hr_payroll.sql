-- =====================================================================================
-- HR and payroll
--   * staff_hr: the private HR record for each staff member: Ghana Card number and images (front and back), SSNIT and TIN numbers,
--     emergency contact with their own Ghana Card, basic salary, allowances, bank details. Readable by HR, managers and finance only.
--     (staff.salary, national_id, bank_account and hourly_rate were readable by every signed-in user, and a staff member could edit
--     their own row; they are moved here and kept empty on staff.)
--   * Card images go in the private 'staff-documents' bucket, HR only.
--   * Every salary change is logged (staff_hr_log).
--   * Time attendance feeds pay: clock-ins are stamped by the server (no back-dating by staff, no edits by staff);
--     attendance_summary() gives days present, hours, absences against the roster, approved leave and overtime.
--   * Payroll runs per month: HR prepares -> submits -> a different manager or accountant approves (posts the expense and
--     liabilities to the ledger) -> finance marks paid (posts the payment). Lines are frozen once submitted.
--   * SSNIT: employee 5.5%, employer 13% of basic earned. PAYE on the monthly bands. All settings are in
--     hotel_settings 'payroll_settings' (verify the figures with GRA and SSNIT before first use).
-- Safe to run more than once. Needs 20261125 (department managers) and 20261102 (ledger).
-- =====================================================================================

CREATE OR REPLACE FUNCTION public.app_is_hr() RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.app_is_manager()
      OR coalesce(public.app_role(), '') IN ('hr', 'hr_manager', 'human_resources')
      OR coalesce(public.app_dept_key(), '') IN ('hr', 'human_resources');
$$;
GRANT EXECUTE ON FUNCTION public.app_is_hr() TO authenticated;

-- ---------------------------------------------------------------------------
-- The private HR record
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.staff_hr (
  staff_id        UUID PRIMARY KEY REFERENCES public.staff(id) ON DELETE CASCADE,
  ghana_card_no   TEXT CHECK (ghana_card_no IS NULL OR ghana_card_no ~ '^GHA-[0-9]{9}-[0-9]$'),
  ghana_card_front TEXT,                 -- path in the staff-documents bucket
  ghana_card_back  TEXT,
  ssnit_no        TEXT,
  tin_no          TEXT,
  emergency_name  TEXT,
  emergency_phone TEXT,
  emergency_relationship TEXT,
  emergency_card_no TEXT CHECK (emergency_card_no IS NULL OR emergency_card_no ~ '^GHA-[0-9]{9}-[0-9]$'),
  emergency_card_front TEXT,
  emergency_card_back  TEXT,
  basic_salary    NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (basic_salary >= 0),   -- per month
  allowances      JSONB NOT NULL DEFAULT '[]'::jsonb,                            -- [{"name":"Transport","amount":200,"taxable":true}]
  ssnit_applies   BOOLEAN NOT NULL DEFAULT true,
  paye_applies    BOOLEAN NOT NULL DEFAULT true,
  bank_name       TEXT,
  bank_account    TEXT,
  updated_by      UUID,
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS staff_hr_card_once ON public.staff_hr (upper(ghana_card_no)) WHERE ghana_card_no IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS staff_hr_ssnit_once ON public.staff_hr (upper(btrim(ssnit_no))) WHERE ssnit_no IS NOT NULL AND btrim(ssnit_no) <> '';
ALTER TABLE public.staff_hr ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS staff_hr_all ON public.staff_hr;
CREATE POLICY staff_hr_all ON public.staff_hr FOR ALL TO authenticated USING (public.app_is_hr() OR public.app_is_finance()) WITH CHECK (public.app_is_hr());
REVOKE ALL ON public.staff_hr FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.staff_hr TO authenticated;

CREATE OR REPLACE FUNCTION public.staff_hr_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.basic_salary IS DISTINCT FROM OLD.basic_salary OR NEW.allowances IS DISTINCT FROM OLD.allowances THEN
    INSERT INTO public.staff_hr_log (staff_id, old_salary, new_salary, old_allowances, new_allowances, changed_by)
    VALUES (NEW.staff_id, CASE WHEN TG_OP = 'UPDATE' THEN OLD.basic_salary END, NEW.basic_salary, CASE WHEN TG_OP = 'UPDATE' THEN OLD.allowances END, NEW.allowances, auth.uid());
  END IF;
  NEW.updated_by := auth.uid(); NEW.updated_at := now();
  RETURN NEW;
END $$;
CREATE TABLE IF NOT EXISTS public.staff_hr_log (
  id BIGSERIAL PRIMARY KEY, staff_id UUID NOT NULL, old_salary NUMERIC(12,2), new_salary NUMERIC(12,2),
  old_allowances JSONB, new_allowances JSONB, changed_by UUID, changed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.staff_hr_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS staff_hr_log_read ON public.staff_hr_log;
CREATE POLICY staff_hr_log_read ON public.staff_hr_log FOR SELECT TO authenticated USING (public.app_is_hr() OR public.app_is_finance());
REVOKE ALL ON public.staff_hr_log FROM PUBLIC, anon;
GRANT SELECT ON public.staff_hr_log TO authenticated;
DROP TRIGGER IF EXISTS staff_hr_guard_trg ON public.staff_hr;
CREATE TRIGGER staff_hr_guard_trg BEFORE INSERT OR UPDATE ON public.staff_hr FOR EACH ROW EXECUTE FUNCTION public.staff_hr_guard();

-- Move the pay and identity data off the staff table (readable by everyone) and keep it off.
INSERT INTO public.staff_hr (staff_id, basic_salary, bank_account, emergency_name, emergency_phone)
SELECT id, coalesce(salary, 0), bank_account, emergency_contact_name, emergency_contact_phone FROM public.staff
ON CONFLICT (staff_id) DO NOTHING;
UPDATE public.staff_hr h SET emergency_name = coalesce(h.emergency_name, s.emergency_contact), emergency_phone = coalesce(h.emergency_phone, s.emergency_phone)
  FROM public.staff s WHERE s.id = h.staff_id AND (h.emergency_name IS NULL OR h.emergency_phone IS NULL);
UPDATE public.staff SET salary = NULL, national_id = NULL, bank_account = NULL, hourly_rate = NULL
  WHERE salary IS NOT NULL OR national_id IS NOT NULL OR bank_account IS NOT NULL OR hourly_rate IS NOT NULL;

CREATE OR REPLACE FUNCTION public.staff_strip_pay() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  NEW.salary := NULL; NEW.national_id := NULL; NEW.bank_account := NULL; NEW.hourly_rate := NULL;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS staff_strip_pay_trg ON public.staff;
CREATE TRIGGER staff_strip_pay_trg BEFORE INSERT OR UPDATE ON public.staff FOR EACH ROW EXECUTE FUNCTION public.staff_strip_pay();

-- A new staff member gets an empty HR record.
CREATE OR REPLACE FUNCTION public.staff_hr_seed() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.staff_hr (staff_id) VALUES (NEW.id) ON CONFLICT DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS staff_hr_seed_trg ON public.staff;
CREATE TRIGGER staff_hr_seed_trg AFTER INSERT ON public.staff FOR EACH ROW EXECUTE FUNCTION public.staff_hr_seed();

-- Card images: private bucket, HR only.
INSERT INTO storage.buckets (id, name, public) VALUES ('staff-documents', 'staff-documents', false) ON CONFLICT (id) DO NOTHING;
DROP POLICY IF EXISTS staff_documents_hr ON storage.objects;
CREATE POLICY staff_documents_hr ON storage.objects FOR ALL TO authenticated
  USING (bucket_id = 'staff-documents' AND public.app_is_hr()) WITH CHECK (bucket_id = 'staff-documents' AND public.app_is_hr());

-- ---------------------------------------------------------------------------
-- Time attendance feeds pay: the server stamps the clock, staff cannot change entries
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.time_entries_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NOT public.app_is_hr() THEN
      NEW.entry_timestamp := now();
      NEW.entry_date := (now() AT TIME ZONE 'Africa/Accra')::date;
      NEW.entry_time := (now() AT TIME ZONE 'Africa/Accra')::time;
    END IF;
    RETURN NEW;
  END IF;
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Clock entries can only be corrected by HR' USING ERRCODE = '42501'; END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS time_entries_guard_trg ON public.time_entries;
CREATE TRIGGER time_entries_guard_trg BEFORE INSERT OR UPDATE ON public.time_entries FOR EACH ROW EXECUTE FUNCTION public.time_entries_guard();

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------
INSERT INTO public.hotel_settings (key, value) VALUES ('payroll_settings', jsonb_build_object(
  'ssnit_employee_pct', 5.5, 'ssnit_employer_pct', 13,
  'paye_bands', jsonb_build_array(
    jsonb_build_object('width', 490, 'rate', 0), jsonb_build_object('width', 110, 'rate', 5), jsonb_build_object('width', 130, 'rate', 10),
    jsonb_build_object('width', 3166.67, 'rate', 17.5), jsonb_build_object('width', 16000, 'rate', 25),
    jsonb_build_object('width', 30520, 'rate', 30), jsonb_build_object('width', NULL, 'rate', 35)),
  'standard_days', 26, 'daily_hours', 8, 'overtime_multiplier', 1.5,
  'paid_leave_types', jsonb_build_array('annual', 'sick', 'personal', 'maternity', 'paternity')))
ON CONFLICT (key) DO NOTHING;

INSERT INTO public.gl_accounts (code, name, type, is_system) VALUES
  ('2150', 'PAYE payable', 'liability', true), ('2160', 'SSNIT contributions payable', 'liability', true),
  ('2170', 'Net salaries payable', 'liability', true), ('6001', 'Employer SSNIT contributions', 'expense', true)
ON CONFLICT (code) DO NOTHING;

CREATE OR REPLACE FUNCTION public.payroll_settings() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT value FROM public.hotel_settings WHERE key = 'payroll_settings';
$$;

-- PAYE on a month's taxable income, by the configured bands (each band's width is the slice of income taxed at its rate).
CREATE OR REPLACE FUNCTION public.paye_for(p_taxable numeric) RETURNS numeric
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE b jsonb; rest numeric := greatest(coalesce(p_taxable, 0), 0); tax numeric := 0; slice numeric;
BEGIN
  FOR b IN SELECT * FROM jsonb_array_elements(public.payroll_settings() -> 'paye_bands') LOOP
    EXIT WHEN rest <= 0;
    slice := CASE WHEN b ->> 'width' IS NULL THEN rest ELSE least(rest, (b ->> 'width')::numeric) END;
    tax := tax + slice * (b ->> 'rate')::numeric / 100;
    rest := rest - slice;
  END LOOP;
  RETURN round(tax, 2);
END $$;

-- ---------------------------------------------------------------------------
-- Attendance for a period, per active staff member
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.attendance_summary(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st jsonb := public.payroll_settings(); dh numeric := coalesce((st ->> 'daily_hours')::numeric, 8);
        sd numeric := coalesce((st ->> 'standard_days')::numeric, 26); paid jsonb := coalesce(st -> 'paid_leave_types', '[]'::jsonb);
        days_in numeric := (p_to - p_from + 1);
BEGIN
  IF NOT (public.app_is_hr() OR public.app_is_finance()) THEN RAISE EXCEPTION 'HR and finance only' USING ERRCODE = '42501'; END IF;
  IF p_to < p_from OR p_to - p_from > 62 THEN RAISE EXCEPTION 'Choose a period of up to two months' USING ERRCODE = '22023'; END IF;
  RETURN coalesce((
    WITH act AS (SELECT id, first_name || ' ' || last_name AS name, department, position FROM public.staff WHERE lower(coalesce(status, '')) = 'active'),
    roster AS (SELECT DISTINCT staff_id, shift_date AS d FROM public.staff_schedules
                WHERE shift_date BETWEEN p_from AND p_to AND status IN ('scheduled', 'completed', 'no-show') AND shift_type <> 'on_call'),
    clock AS (SELECT staff_id, entry_date AS d,
                     min(entry_timestamp) FILTER (WHERE entry_type = 'in') AS t_in, max(entry_timestamp) FILTER (WHERE entry_type = 'out') AS t_out
                FROM public.time_entries WHERE entry_date BETWEEN p_from AND p_to GROUP BY staff_id, entry_date),
    day_hours AS (SELECT staff_id, d, (t_in IS NOT NULL) AS present,
                         CASE WHEN t_in IS NOT NULL AND t_out > t_in THEN round(extract(epoch FROM t_out - t_in) / 3600, 2) ELSE 0 END AS hrs FROM clock),
    lv AS (SELECT staff_id, generate_series(greatest(start_date, p_from), least(end_date, p_to), interval '1 day')::date AS d,
                  (leave_type = ANY (ARRAY(SELECT jsonb_array_elements_text(paid)))) AS is_paid
             FROM public.staff_leaves WHERE status = 'approved' AND end_date >= p_from AND start_date <= p_to),
    per AS (
      SELECT a.id, a.name, a.department, a.position,
        (SELECT count(*) FROM roster r WHERE r.staff_id = a.id) AS expected_days,
        (SELECT count(*) FROM day_hours h WHERE h.staff_id = a.id AND h.present) AS days_present,
        (SELECT coalesce(sum(hrs), 0) FROM day_hours h WHERE h.staff_id = a.id) AS hours_worked,
        (SELECT coalesce(sum(greatest(hrs - dh, 0)), 0) FROM day_hours h WHERE h.staff_id = a.id) AS overtime_clocked,
        (SELECT count(*) FROM roster r WHERE r.staff_id = a.id
            AND NOT EXISTS (SELECT 1 FROM day_hours h WHERE h.staff_id = a.id AND h.d = r.d AND h.present)
            AND NOT EXISTS (SELECT 1 FROM lv WHERE lv.staff_id = a.id AND lv.d = r.d)) AS absent_days,
        (SELECT count(*) FROM lv WHERE lv.staff_id = a.id AND lv.is_paid) AS paid_leave_days,
        (SELECT count(*) FROM lv WHERE lv.staff_id = a.id AND NOT lv.is_paid) AS unpaid_leave_calendar_days,
        (SELECT count(*) FROM roster r JOIN lv ON lv.staff_id = a.id AND lv.d = r.d AND NOT lv.is_paid WHERE r.staff_id = a.id) AS unpaid_leave_rostered_days
      FROM act a)
    SELECT jsonb_agg(jsonb_build_object(
      'staff_id', id, 'name', name, 'department', department, 'position', position,
      'expected_days', expected_days, 'days_present', days_present, 'hours_worked', hours_worked, 'overtime_clocked', overtime_clocked,
      'absent_days', absent_days, 'paid_leave_days', paid_leave_days,
      'unpaid_leave_days', CASE WHEN expected_days > 0 THEN unpaid_leave_rostered_days ELSE round(unpaid_leave_calendar_days * sd / days_in, 2) END,
      'has_roster', expected_days > 0) ORDER BY name) FROM per), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION public.attendance_summary(date, date) TO authenticated;

-- ---------------------------------------------------------------------------
-- Payroll runs
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.payroll_runs (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  month         DATE NOT NULL UNIQUE CHECK (month = date_trunc('month', month)::date),
  status        TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'approved', 'paid')),
  prepared_by   UUID, submitted_at TIMESTAMPTZ,
  decided_by    UUID, decided_at TIMESTAMPTZ, decision_note TEXT,
  paid_by       UUID, paid_at TIMESTAMPTZ, paid_method TEXT,
  total_gross NUMERIC(14,2) NOT NULL DEFAULT 0, total_net NUMERIC(14,2) NOT NULL DEFAULT 0, total_paye NUMERIC(14,2) NOT NULL DEFAULT 0,
  total_ssnit_employee NUMERIC(14,2) NOT NULL DEFAULT 0, total_ssnit_employer NUMERIC(14,2) NOT NULL DEFAULT 0,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.payroll_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id UUID NOT NULL REFERENCES public.payroll_runs(id) ON DELETE CASCADE,
  staff_id UUID NOT NULL REFERENCES public.staff(id),
  name TEXT NOT NULL, department TEXT, position TEXT, ghana_card_no TEXT, ssnit_no TEXT, tin_no TEXT, bank_name TEXT, bank_account TEXT,
  basic NUMERIC(12,2) NOT NULL, allowances NUMERIC(12,2) NOT NULL DEFAULT 0, taxable_allowances NUMERIC(12,2) NOT NULL DEFAULT 0,
  expected_days NUMERIC(6,2) NOT NULL DEFAULT 0, days_present NUMERIC(6,2) NOT NULL DEFAULT 0, hours_worked NUMERIC(8,2) NOT NULL DEFAULT 0,
  absent_days NUMERIC(6,2) NOT NULL DEFAULT 0, unpaid_leave_days NUMERIC(6,2) NOT NULL DEFAULT 0, paid_leave_days NUMERIC(6,2) NOT NULL DEFAULT 0,
  absence_deduction NUMERIC(12,2) NOT NULL DEFAULT 0,
  overtime_clocked NUMERIC(8,2) NOT NULL DEFAULT 0, overtime_hours NUMERIC(8,2) NOT NULL DEFAULT 0, overtime_pay NUMERIC(12,2) NOT NULL DEFAULT 0,
  other_earnings NUMERIC(12,2) NOT NULL DEFAULT 0, other_deductions NUMERIC(12,2) NOT NULL DEFAULT 0, note TEXT,
  gross NUMERIC(12,2) NOT NULL DEFAULT 0, ssnit_employee NUMERIC(12,2) NOT NULL DEFAULT 0, ssnit_employer NUMERIC(12,2) NOT NULL DEFAULT 0,
  taxable NUMERIC(12,2) NOT NULL DEFAULT 0, paye NUMERIC(12,2) NOT NULL DEFAULT 0, net NUMERIC(12,2) NOT NULL DEFAULT 0,
  UNIQUE (run_id, staff_id)
);
ALTER TABLE public.payroll_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payroll_lines ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS payroll_runs_read ON public.payroll_runs;
CREATE POLICY payroll_runs_read ON public.payroll_runs FOR SELECT TO authenticated USING (public.app_is_hr() OR public.app_is_finance());
DROP POLICY IF EXISTS payroll_lines_read ON public.payroll_lines;
CREATE POLICY payroll_lines_read ON public.payroll_lines FOR SELECT TO authenticated USING (public.app_is_hr() OR public.app_is_finance());
REVOKE ALL ON public.payroll_runs, public.payroll_lines FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.payroll_runs, public.payroll_lines TO authenticated;

-- Compute one line's figures from its inputs. Internal.
CREATE OR REPLACE FUNCTION public.payroll_compute(l public.payroll_lines, p_ssnit boolean, p_paye boolean) RETURNS public.payroll_lines
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st jsonb := public.payroll_settings(); sd numeric := coalesce((st ->> 'standard_days')::numeric, 26);
        dh numeric := coalesce((st ->> 'daily_hours')::numeric, 8); mult numeric := coalesce((st ->> 'overtime_multiplier')::numeric, 1.5);
        daily numeric; earned numeric;
BEGIN
  daily := l.basic / sd;
  l.absence_deduction := least(l.basic, round(daily * (l.absent_days + l.unpaid_leave_days), 2));
  earned := l.basic - l.absence_deduction;
  l.overtime_pay := round(l.overtime_hours * (daily / dh) * mult, 2);
  l.gross := round(earned + l.allowances + l.overtime_pay + l.other_earnings, 2);
  l.ssnit_employee := CASE WHEN p_ssnit THEN round(earned * coalesce((st ->> 'ssnit_employee_pct')::numeric, 5.5) / 100, 2) ELSE 0 END;
  l.ssnit_employer := CASE WHEN p_ssnit THEN round(earned * coalesce((st ->> 'ssnit_employer_pct')::numeric, 13) / 100, 2) ELSE 0 END;
  l.taxable := greatest(round(earned + l.taxable_allowances + l.overtime_pay + l.other_earnings - l.ssnit_employee, 2), 0);
  l.paye := CASE WHEN p_paye THEN public.paye_for(l.taxable) ELSE 0 END;
  l.net := round(l.gross - l.ssnit_employee - l.paye - l.other_deductions, 2);
  RETURN l;
END $$;
REVOKE ALL ON FUNCTION public.payroll_compute(public.payroll_lines, boolean, boolean) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.payroll_totals(p_run uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  UPDATE public.payroll_runs r SET total_gross = coalesce(t.g, 0), total_net = coalesce(t.n, 0), total_paye = coalesce(t.p, 0),
         total_ssnit_employee = coalesce(t.se, 0), total_ssnit_employer = coalesce(t.sr, 0)
    FROM (SELECT sum(gross) g, sum(net) n, sum(paye) p, sum(ssnit_employee) se, sum(ssnit_employer) sr FROM public.payroll_lines WHERE run_id = p_run) t
   WHERE r.id = p_run;
$$;
REVOKE ALL ON FUNCTION public.payroll_totals(uuid) FROM PUBLIC, anon, authenticated;

-- HR: build or refresh the draft run for a month. Adjustments already made on a line are kept.
CREATE OR REPLACE FUNCTION public.payroll_prepare(p_month date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m date := date_trunc('month', p_month)::date; run public.payroll_runs; a jsonb; h public.staff_hr; l public.payroll_lines; old public.payroll_lines;
        al numeric; tal numeric;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can prepare payroll' USING ERRCODE = '42501'; END IF;
  IF m > (now() AT TIME ZONE 'Africa/Accra')::date THEN RAISE EXCEPTION 'That month has not started' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.payroll_fn', '1', true);
  SELECT * INTO run FROM public.payroll_runs WHERE month = m FOR UPDATE;
  IF FOUND AND run.status <> 'draft' THEN RAISE EXCEPTION 'The % payroll is already %', to_char(m, 'Mon YYYY'), run.status USING ERRCODE = '22023'; END IF;
  IF NOT FOUND THEN INSERT INTO public.payroll_runs (month, prepared_by) VALUES (m, auth.uid()) RETURNING * INTO run; END IF;
  FOR a IN SELECT * FROM jsonb_array_elements(public.attendance_summary(m, (m + interval '1 month - 1 day')::date)) LOOP
    SELECT * INTO h FROM public.staff_hr WHERE staff_id = (a ->> 'staff_id')::uuid;
    CONTINUE WHEN NOT FOUND OR h.basic_salary <= 0;
    SELECT coalesce(sum((x ->> 'amount')::numeric), 0), coalesce(sum((x ->> 'amount')::numeric) FILTER (WHERE coalesce((x ->> 'taxable')::boolean, true)), 0)
      INTO al, tal FROM jsonb_array_elements(h.allowances) x;
    SELECT * INTO old FROM public.payroll_lines WHERE run_id = run.id AND staff_id = h.staff_id;
    l := ROW(coalesce(old.id, gen_random_uuid()), run.id, h.staff_id, a ->> 'name', a ->> 'department', a ->> 'position', h.ghana_card_no, h.ssnit_no, h.tin_no,
             h.bank_name, h.bank_account, h.basic_salary, al, tal, (a ->> 'expected_days')::numeric, (a ->> 'days_present')::numeric, (a ->> 'hours_worked')::numeric,
             (a ->> 'absent_days')::numeric, (a ->> 'unpaid_leave_days')::numeric, (a ->> 'paid_leave_days')::numeric, 0,
             (a ->> 'overtime_clocked')::numeric, coalesce(old.overtime_hours, 0), 0, coalesce(old.other_earnings, 0), coalesce(old.other_deductions, 0), old.note,
             0, 0, 0, 0, 0, 0)::public.payroll_lines;
    l := public.payroll_compute(l, h.ssnit_applies, h.paye_applies);
    INSERT INTO public.payroll_lines SELECT l.*
      ON CONFLICT (run_id, staff_id) DO UPDATE SET name = EXCLUDED.name, department = EXCLUDED.department, position = EXCLUDED.position, ghana_card_no = EXCLUDED.ghana_card_no,
        ssnit_no = EXCLUDED.ssnit_no, tin_no = EXCLUDED.tin_no, bank_name = EXCLUDED.bank_name, bank_account = EXCLUDED.bank_account, basic = EXCLUDED.basic,
        allowances = EXCLUDED.allowances, taxable_allowances = EXCLUDED.taxable_allowances, expected_days = EXCLUDED.expected_days, days_present = EXCLUDED.days_present,
        hours_worked = EXCLUDED.hours_worked, absent_days = EXCLUDED.absent_days, unpaid_leave_days = EXCLUDED.unpaid_leave_days, paid_leave_days = EXCLUDED.paid_leave_days,
        absence_deduction = EXCLUDED.absence_deduction, overtime_clocked = EXCLUDED.overtime_clocked, overtime_pay = EXCLUDED.overtime_pay, gross = EXCLUDED.gross,
        ssnit_employee = EXCLUDED.ssnit_employee, ssnit_employer = EXCLUDED.ssnit_employer, taxable = EXCLUDED.taxable, paye = EXCLUDED.paye, net = EXCLUDED.net;
  END LOOP;
  -- staff who left the active list since the last refresh drop out of a draft
  DELETE FROM public.payroll_lines pl WHERE pl.run_id = run.id
     AND NOT EXISTS (SELECT 1 FROM public.staff s WHERE s.id = pl.staff_id AND lower(coalesce(s.status, '')) = 'active');
  PERFORM public.payroll_totals(run.id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN run.id;
END $$;

-- HR: overtime to pay (the clocked hours are shown, but only hours HR enters are paid), other earnings, other deductions.
CREATE OR REPLACE FUNCTION public.payroll_adjust_line(p_line uuid, p_overtime_hours numeric, p_other_earnings numeric, p_other_deductions numeric, p_note text)
RETURNS public.payroll_lines LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE l public.payroll_lines; r public.payroll_runs; h public.staff_hr;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can adjust payroll' USING ERRCODE = '42501'; END IF;
  SELECT * INTO l FROM public.payroll_lines WHERE id = p_line FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll line not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = l.run_id;
  IF r.status <> 'draft' THEN RAISE EXCEPTION 'The payroll is % and can no longer be changed', r.status USING ERRCODE = '22023'; END IF;
  IF coalesce(p_overtime_hours, 0) < 0 OR coalesce(p_other_earnings, 0) < 0 OR coalesce(p_other_deductions, 0) < 0 THEN
    RAISE EXCEPTION 'Amounts cannot be negative' USING ERRCODE = '22023'; END IF;
  IF (coalesce(p_other_earnings, 0) > 0 OR coalesce(p_other_deductions, 0) > 0 OR coalesce(p_overtime_hours, 0) > 0) AND length(btrim(coalesce(p_note, ''))) < 3 THEN
    RAISE EXCEPTION 'Say why (overtime, bonus or deduction needs a note)' USING ERRCODE = '22023'; END IF;
  SELECT * INTO h FROM public.staff_hr WHERE staff_id = l.staff_id;
  l.overtime_hours := coalesce(p_overtime_hours, 0); l.other_earnings := coalesce(p_other_earnings, 0);
  l.other_deductions := coalesce(p_other_deductions, 0); l.note := nullif(btrim(p_note), '');
  l := public.payroll_compute(l, h.ssnit_applies, h.paye_applies);
  PERFORM set_config('app.payroll_fn', '1', true);
  UPDATE public.payroll_lines SET overtime_hours = l.overtime_hours, overtime_pay = l.overtime_pay, other_earnings = l.other_earnings, other_deductions = l.other_deductions,
         note = l.note, absence_deduction = l.absence_deduction, gross = l.gross, ssnit_employee = l.ssnit_employee, ssnit_employer = l.ssnit_employer,
         taxable = l.taxable, paye = l.paye, net = l.net WHERE id = p_line RETURNING * INTO l;
  PERFORM public.payroll_totals(l.run_id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN l;
END $$;

CREATE OR REPLACE FUNCTION public.payroll_submit(p_run uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.payroll_runs;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can submit payroll' USING ERRCODE = '42501'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = p_run FOR UPDATE;
  IF NOT FOUND OR r.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft payroll can be submitted' USING ERRCODE = '22023'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.payroll_lines WHERE run_id = p_run) THEN RAISE EXCEPTION 'The payroll has no staff on it' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.payroll_fn', '1', true);
  UPDATE public.payroll_runs SET status = 'submitted', submitted_at = now(), prepared_by = auth.uid(), decision_note = NULL WHERE id = p_run;
  PERFORM set_config('app.payroll_fn', '', true);
END $$;

-- A manager or accountant other than the person who submitted it. Approving posts the month's cost and what is owed.
CREATE OR REPLACE FUNCTION public.payroll_decide(p_run uuid, p_approve boolean, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.payroll_runs;
BEGIN
  IF NOT (public.app_is_manager() OR public.app_is_finance()) THEN RAISE EXCEPTION 'Only a manager or accountant can approve payroll' USING ERRCODE = '42501'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = p_run FOR UPDATE;
  IF NOT FOUND OR r.status <> 'submitted' THEN RAISE EXCEPTION 'Only a submitted payroll can be decided' USING ERRCODE = '22023'; END IF;
  IF r.prepared_by = auth.uid() THEN RAISE EXCEPTION 'Someone else must approve a payroll you submitted' USING ERRCODE = '42501'; END IF;
  IF NOT p_approve AND length(btrim(coalesce(p_note, ''))) < 3 THEN RAISE EXCEPTION 'Give a reason for sending it back' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.payroll_fn', '1', true);
  IF p_approve THEN
    PERFORM public.gl_post((r.month + interval '1 month - 1 day')::date, 'Payroll ' || to_char(r.month, 'Mon YYYY'), 'payroll_runs', r.id::text,
      jsonb_build_array(
        jsonb_build_object('code', '6000', 'debit', r.total_gross), jsonb_build_object('code', '6001', 'debit', r.total_ssnit_employer),
        jsonb_build_object('code', '2150', 'credit', r.total_paye),
        jsonb_build_object('code', '2160', 'credit', r.total_ssnit_employee + r.total_ssnit_employer),
        jsonb_build_object('code', '2170', 'credit', r.total_net)), 'approved');
    UPDATE public.payroll_runs SET status = 'approved', decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(p_note), '') WHERE id = p_run;
  ELSE
    UPDATE public.payroll_runs SET status = 'draft', decided_by = auth.uid(), decided_at = now(), decision_note = btrim(p_note) WHERE id = p_run;
  END IF;
  PERFORM set_config('app.payroll_fn', '', true);
END $$;

-- Finance: the salaries were paid out. Posts the payment (net pay only; PAYE and SSNIT stay payable until remitted).
CREATE OR REPLACE FUNCTION public.payroll_pay(p_run uuid, p_method text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.payroll_runs; acct text;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance can pay salaries' USING ERRCODE = '42501'; END IF;
  acct := CASE p_method WHEN 'cash' THEN '1000' WHEN 'bank' THEN '1020' WHEN 'mobile_money' THEN '1010' END;
  IF acct IS NULL THEN RAISE EXCEPTION 'Choose cash, bank or mobile money' USING ERRCODE = '22023'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = p_run FOR UPDATE;
  IF NOT FOUND OR r.status <> 'approved' THEN RAISE EXCEPTION 'Only an approved payroll can be paid' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.payroll_fn', '1', true);
  PERFORM public.gl_post(current_date, 'Salaries paid ' || to_char(r.month, 'Mon YYYY'), 'payroll_runs', r.id::text,
    jsonb_build_array(jsonb_build_object('code', '2170', 'debit', r.total_net), jsonb_build_object('code', acct, 'credit', r.total_net)), 'paid');
  UPDATE public.payroll_runs SET status = 'paid', paid_by = auth.uid(), paid_at = now(), paid_method = p_method WHERE id = p_run;
  PERFORM set_config('app.payroll_fn', '', true);
END $$;

-- Only the functions above change a payroll.
CREATE OR REPLACE FUNCTION public.payroll_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF coalesce(current_setting('app.payroll_fn', true), '') <> '1' THEN
    RAISE EXCEPTION 'Payroll is changed from the HR page' USING ERRCODE = '42501';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS payroll_runs_guard ON public.payroll_runs;
CREATE TRIGGER payroll_runs_guard BEFORE INSERT OR UPDATE OR DELETE ON public.payroll_runs FOR EACH ROW EXECUTE FUNCTION public.payroll_guard();
DROP TRIGGER IF EXISTS payroll_lines_guard ON public.payroll_lines;
CREATE TRIGGER payroll_lines_guard BEFORE INSERT OR UPDATE OR DELETE ON public.payroll_lines FOR EACH ROW EXECUTE FUNCTION public.payroll_guard();

GRANT EXECUTE ON FUNCTION public.payroll_prepare(date), public.payroll_adjust_line(uuid, numeric, numeric, numeric, text), public.payroll_submit(uuid),
  public.payroll_decide(uuid, boolean, text), public.payroll_pay(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.paye_for(numeric), public.payroll_settings() TO authenticated;

-- ---------------------------------------------------------------------------
-- Leave: HR can record leave; approval goes through leave_decide (nobody approves their own)
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS staff_leaves_hr ON public.staff_leaves;
CREATE POLICY staff_leaves_hr ON public.staff_leaves FOR ALL TO authenticated USING (public.app_is_hr()) WITH CHECK (public.app_is_hr());

CREATE OR REPLACE FUNCTION public.leave_decide(p_leave uuid, p_approve boolean, p_reason text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE lv public.staff_leaves; mine uuid;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR or a manager can decide leave' USING ERRCODE = '42501'; END IF;
  SELECT * INTO lv FROM public.staff_leaves WHERE id = p_leave FOR UPDATE;
  IF NOT FOUND OR lv.status <> 'pending' THEN RAISE EXCEPTION 'Only a pending request can be decided' USING ERRCODE = '22023'; END IF;
  SELECT id INTO mine FROM public.staff WHERE user_id = auth.uid() LIMIT 1;
  IF mine IS NOT NULL AND mine = lv.staff_id THEN RAISE EXCEPTION 'You cannot decide your own leave' USING ERRCODE = '42501'; END IF;
  IF NOT p_approve AND length(btrim(coalesce(p_reason, ''))) < 3 THEN RAISE EXCEPTION 'Give a reason for refusing' USING ERRCODE = '22023'; END IF;
  UPDATE public.staff_leaves SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, approved_by = mine, approval_date = now(),
         rejection_reason = CASE WHEN p_approve THEN NULL ELSE btrim(p_reason) END WHERE id = p_leave;
END $$;
GRANT EXECUTE ON FUNCTION public.leave_decide(uuid, boolean, text) TO authenticated;
