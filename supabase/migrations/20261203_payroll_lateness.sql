-- =====================================================================================
-- Payroll: lateness, and emergency contacts kept off the staff table.
--   * Lateness: on a rostered day, a clock-in later than the shift start plus a grace period (default 15 minutes) counts the whole
--     delay as late minutes. Late minutes are deducted at the hourly rate (basic / pay days / hours per day). HR can waive a line's
--     lateness with a reason. Switch it off or change the grace in Rates & rules (late_penalty, late_grace_minutes).
--   * The emergency contact name and phone on the staff table (readable by every signed-in user) move to the private HR record and
--     are kept off the staff table, like salary. The Staff Directory form no longer asks for them; HR & Payroll > People does.
-- Safe to run more than once. Needs 20261201 (HR and payroll).
-- =====================================================================================

ALTER TABLE public.payroll_lines
  ADD COLUMN IF NOT EXISTS late_minutes NUMERIC(8,0) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS late_waived BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS late_deduction NUMERIC(12,2) NOT NULL DEFAULT 0;

UPDATE public.hotel_settings SET value = jsonb_build_object('late_penalty', true, 'late_grace_minutes', 15) || value WHERE key = 'payroll_settings';

CREATE OR REPLACE FUNCTION public.payroll_compute(l public.payroll_lines, p_ssnit boolean, p_paye boolean) RETURNS public.payroll_lines
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st jsonb := public.payroll_settings(); sd numeric := coalesce((st ->> 'standard_days')::numeric, 26);
        dh numeric := coalesce((st ->> 'daily_hours')::numeric, 8); mult numeric := coalesce((st ->> 'overtime_multiplier')::numeric, 1.5);
        daily numeric; earned numeric;
BEGIN
  daily := l.basic / sd;
  l.absence_deduction := least(l.basic, round(daily * (l.absent_days + l.unpaid_leave_days), 2));
  l.late_deduction := CASE WHEN l.late_waived OR NOT coalesce((st ->> 'late_penalty')::boolean, true) THEN 0
                           ELSE least(l.basic - l.absence_deduction, round(l.late_minutes / 60 * (daily / dh), 2)) END;
  earned := l.basic - l.absence_deduction - l.late_deduction;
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

CREATE OR REPLACE FUNCTION public.attendance_summary(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st jsonb := public.payroll_settings(); dh numeric := coalesce((st ->> 'daily_hours')::numeric, 8);
        sd numeric := coalesce((st ->> 'standard_days')::numeric, 26); paid jsonb := coalesce(st -> 'paid_leave_types', '[]'::jsonb);
        days_in numeric := (p_to - p_from + 1); grace numeric := coalesce((st ->> 'late_grace_minutes')::numeric, 15);
BEGIN
  IF NOT (public.app_is_hr() OR public.app_is_finance()) THEN RAISE EXCEPTION 'HR and finance only' USING ERRCODE = '42501'; END IF;
  IF p_to < p_from OR p_to - p_from > 62 THEN RAISE EXCEPTION 'Choose a period of up to two months' USING ERRCODE = '22023'; END IF;
  RETURN coalesce((
    WITH act AS (SELECT id, first_name || ' ' || last_name AS name, department, position FROM public.staff WHERE lower(coalesce(status, '')) = 'active'),
    roster AS (SELECT staff_id, shift_date AS d, min(start_time) AS st FROM public.staff_schedules
                WHERE shift_date BETWEEN p_from AND p_to AND status IN ('scheduled', 'completed', 'no-show') AND shift_type <> 'on_call' GROUP BY staff_id, shift_date),
    clock AS (SELECT staff_id, entry_date AS d,
                     min(entry_timestamp) FILTER (WHERE entry_type = 'in') AS t_in, max(entry_timestamp) FILTER (WHERE entry_type = 'out') AS t_out
                FROM public.time_entries WHERE entry_date BETWEEN p_from AND p_to GROUP BY staff_id, entry_date),
    day_hours AS (SELECT staff_id, d, t_in, (t_in IS NOT NULL) AS present,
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
        (SELECT coalesce(sum(floor(m)), 0) FROM (SELECT extract(epoch FROM ((h.t_in AT TIME ZONE 'Africa/Accra') - (r.d + r.st))) / 60 AS m
            FROM roster r JOIN day_hours h ON h.staff_id = r.staff_id AND h.d = r.d AND h.present WHERE r.staff_id = a.id) q WHERE m > grace) AS late_minutes,
        (SELECT count(*) FROM (SELECT extract(epoch FROM ((h.t_in AT TIME ZONE 'Africa/Accra') - (r.d + r.st))) / 60 AS m
            FROM roster r JOIN day_hours h ON h.staff_id = r.staff_id AND h.d = r.d AND h.present WHERE r.staff_id = a.id) q WHERE m > grace) AS late_days,
        (SELECT count(*) FROM lv WHERE lv.staff_id = a.id AND lv.is_paid) AS paid_leave_days,
        (SELECT count(*) FROM lv WHERE lv.staff_id = a.id AND NOT lv.is_paid) AS unpaid_leave_calendar_days,
        (SELECT count(*) FROM roster r JOIN lv ON lv.staff_id = a.id AND lv.d = r.d AND NOT lv.is_paid WHERE r.staff_id = a.id) AS unpaid_leave_rostered_days
      FROM act a)
    SELECT jsonb_agg(jsonb_build_object(
      'staff_id', id, 'name', name, 'department', department, 'position', position,
      'expected_days', expected_days, 'days_present', days_present, 'hours_worked', hours_worked, 'overtime_clocked', overtime_clocked,
      'absent_days', absent_days, 'late_minutes', late_minutes, 'late_days', late_days, 'paid_leave_days', paid_leave_days,
      'unpaid_leave_days', CASE WHEN expected_days > 0 THEN unpaid_leave_rostered_days ELSE round(unpaid_leave_calendar_days * sd / days_in, 2) END,
      'has_roster', expected_days > 0) ORDER BY name) FROM per), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION public.attendance_summary(date, date) TO authenticated;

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
             0, 0, 0, 0, 0, 0, (a ->> 'late_minutes')::numeric, coalesce(old.late_waived, false), 0)::public.payroll_lines;
    l := public.payroll_compute(l, h.ssnit_applies, h.paye_applies);
    INSERT INTO public.payroll_lines SELECT l.*
      ON CONFLICT (run_id, staff_id) DO UPDATE SET name = EXCLUDED.name, department = EXCLUDED.department, position = EXCLUDED.position, ghana_card_no = EXCLUDED.ghana_card_no,
        ssnit_no = EXCLUDED.ssnit_no, tin_no = EXCLUDED.tin_no, bank_name = EXCLUDED.bank_name, bank_account = EXCLUDED.bank_account, basic = EXCLUDED.basic,
        allowances = EXCLUDED.allowances, taxable_allowances = EXCLUDED.taxable_allowances, expected_days = EXCLUDED.expected_days, days_present = EXCLUDED.days_present,
        hours_worked = EXCLUDED.hours_worked, absent_days = EXCLUDED.absent_days, unpaid_leave_days = EXCLUDED.unpaid_leave_days, paid_leave_days = EXCLUDED.paid_leave_days,
        absence_deduction = EXCLUDED.absence_deduction, late_minutes = EXCLUDED.late_minutes, late_deduction = EXCLUDED.late_deduction, overtime_clocked = EXCLUDED.overtime_clocked, overtime_pay = EXCLUDED.overtime_pay, gross = EXCLUDED.gross,
        ssnit_employee = EXCLUDED.ssnit_employee, ssnit_employer = EXCLUDED.ssnit_employer, taxable = EXCLUDED.taxable, paye = EXCLUDED.paye, net = EXCLUDED.net;
  END LOOP;
  -- staff who left the active list since the last refresh drop out of a draft
  DELETE FROM public.payroll_lines pl WHERE pl.run_id = run.id
     AND NOT EXISTS (SELECT 1 FROM public.staff s WHERE s.id = pl.staff_id AND lower(coalesce(s.status, '')) = 'active');
  PERFORM public.payroll_totals(run.id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN run.id;
END $$;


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
         note = l.note, absence_deduction = l.absence_deduction, late_deduction = l.late_deduction, gross = l.gross, ssnit_employee = l.ssnit_employee, ssnit_employer = l.ssnit_employer,
         taxable = l.taxable, paye = l.paye, net = l.net WHERE id = p_line RETURNING * INTO l;
  PERFORM public.payroll_totals(l.run_id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN l;
END $$;


-- HR: waive (or restore) a line's lateness. Waiving needs a reason.
CREATE OR REPLACE FUNCTION public.payroll_waive_late(p_line uuid, p_waive boolean, p_note text) RETURNS public.payroll_lines
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE l public.payroll_lines; r public.payroll_runs; h public.staff_hr;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can waive lateness' USING ERRCODE = '42501'; END IF;
  SELECT * INTO l FROM public.payroll_lines WHERE id = p_line FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll line not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = l.run_id;
  IF r.status <> 'draft' THEN RAISE EXCEPTION 'The payroll is % and can no longer be changed', r.status USING ERRCODE = '22023'; END IF;
  IF p_waive AND length(btrim(coalesce(p_note, ''))) < 3 THEN RAISE EXCEPTION 'Say why the lateness is waived' USING ERRCODE = '22023'; END IF;
  SELECT * INTO h FROM public.staff_hr WHERE staff_id = l.staff_id;
  l.late_waived := p_waive; l.note := CASE WHEN p_waive THEN btrim(p_note) ELSE l.note END;
  l := public.payroll_compute(l, h.ssnit_applies, h.paye_applies);
  PERFORM set_config('app.payroll_fn', '1', true);
  UPDATE public.payroll_lines SET late_waived = l.late_waived, late_deduction = l.late_deduction, note = l.note, gross = l.gross, ssnit_employee = l.ssnit_employee,
         ssnit_employer = l.ssnit_employer, taxable = l.taxable, paye = l.paye, net = l.net WHERE id = p_line RETURNING * INTO l;
  PERFORM public.payroll_totals(l.run_id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN l;
END $$;
GRANT EXECUTE ON FUNCTION public.payroll_waive_late(uuid, boolean, text) TO authenticated;

-- Emergency contacts: copy any that are not in the HR record yet, then keep them off the staff table.
UPDATE public.staff_hr h SET emergency_name = coalesce(h.emergency_name, nullif(btrim(coalesce(s.emergency_contact, s.emergency_contact_name, '')), '')),
       emergency_phone = coalesce(h.emergency_phone, nullif(btrim(coalesce(s.emergency_phone, s.emergency_contact_phone, '')), ''))
  FROM public.staff s WHERE s.id = h.staff_id;
UPDATE public.staff SET emergency_contact = NULL, emergency_phone = NULL, emergency_contact_name = NULL, emergency_contact_phone = NULL
 WHERE emergency_contact IS NOT NULL OR emergency_phone IS NOT NULL OR emergency_contact_name IS NOT NULL OR emergency_contact_phone IS NOT NULL;
CREATE OR REPLACE FUNCTION public.staff_strip_pay() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  NEW.salary := NULL; NEW.national_id := NULL; NEW.bank_account := NULL; NEW.hourly_rate := NULL;
  NEW.emergency_contact := NULL; NEW.emergency_phone := NULL; NEW.emergency_contact_name := NULL; NEW.emergency_contact_phone := NULL;
  RETURN NEW;
END $$;
