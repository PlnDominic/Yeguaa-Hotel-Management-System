-- Finance reports: the revenue report (with room statistics) and the over-and-short report.
--
--   * revenue_report(from, to): net revenue per department from the ledger, the taxes and levies collected (each on its own
--     line, ready to pay over), gross takings, receipts by method and department, room statistics (nights sold, occupancy,
--     average daily rate, RevPAR) and the cash over/short for the period.
--   * over_short_report(from, to): every difference found, in one list - formal cash-ups (booked to 6090 Cash over and short),
--     the amounts waiters declared at bar End of Day (information; not booked) and stock count differences valued at cost.
-- Both are for finance staff only (accountant, manager, admin).

CREATE OR REPLACE FUNCTION public.over_short_report(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE rows_json JSONB;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can see this report' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range' USING ERRCODE = '22023'; END IF;
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.business_date DESC, r.person_name), '[]'::jsonb) INTO rows_json FROM (
    SELECT 'cash_up'::TEXT AS source, c.business_date, c.cashier AS person_id, coalesce(p.full_name, 'Unknown') AS person_name,
           c.department AS area, c.expected_cash + c.expected_momo + c.expected_card AS expected, c.counted_cash + c.counted_momo + c.counted_card AS counted,
           c.variance AS difference, true AS booked, c.shift AS detail
      FROM public.cash_ups c LEFT JOIN public.user_profiles p ON p.user_id = c.cashier
     WHERE c.business_date BETWEEN p_from AND p_to
    UNION ALL
    SELECT 'bar_close', w.business_date, w.server_id, coalesce(w.server_name, 'Unknown'), 'bar',
           coalesce((w.by_method ->> 'cash')::NUMERIC, 0), w.cash_counted, w.over_short, false, 'cash declared at End of Day'
      FROM public.waiter_day_closes w
     WHERE w.business_date BETWEEN p_from AND p_to AND w.over_short IS NOT NULL
    UNION ALL
    SELECT 'stock_count', (s.counted_at AT TIME ZONE 'Africa/Accra')::DATE, s.counted_by, coalesce(p.full_name, 'Unknown'), 'stock',
           round(s.expected * coalesce(i.unit_cost, 0), 2), round(s.counted * coalesce(i.unit_cost, 0), 2), round(s.difference * coalesce(i.unit_cost, 0), 2), false,
           i.name || ': counted ' || s.counted || ', books ' || s.expected
      FROM public.stock_counts s JOIN public.inventory_items i ON i.id = s.item_id LEFT JOIN public.user_profiles p ON p.user_id = s.counted_by
     WHERE (s.counted_at AT TIME ZONE 'Africa/Accra')::DATE BETWEEN p_from AND p_to AND s.difference <> 0
  ) r WHERE r.difference <> 0;
  RETURN jsonb_build_object('from', p_from, 'to', p_to, 'rows', rows_json,
    'cash_up_total', coalesce((SELECT sum((x ->> 'difference')::NUMERIC) FROM jsonb_array_elements(rows_json) x WHERE x ->> 'source' = 'cash_up'), 0),
    'bar_close_total', coalesce((SELECT sum((x ->> 'difference')::NUMERIC) FROM jsonb_array_elements(rows_json) x WHERE x ->> 'source' = 'bar_close'), 0),
    'stock_total', coalesce((SELECT sum((x ->> 'difference')::NUMERIC) FROM jsonb_array_elements(rows_json) x WHERE x ->> 'source' = 'stock_count'), 0));
END $$;
GRANT EXECUTE ON FUNCTION public.over_short_report(DATE, DATE) TO authenticated;

CREATE OR REPLACE FUNCTION public.revenue_report(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  depts JSONB; taxes JSONB; by_method JSONB; matrix JSONB; net NUMERIC; tax_total NUMERIC;
  room_count INT; day_count INT; n_sold NUMERIC; rooms_net NUMERIC; cash_over_short NUMERIC; bar_declared NUMERIC;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can see this report' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range' USING ERRCODE = '22023'; END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'net', amt) ORDER BY code), '[]'::jsonb), coalesce(sum(amt), 0) INTO depts, net
  FROM (SELECT a.code, a.name, coalesce(sum(l.credit - l.debit), 0) AS amt
          FROM public.gl_accounts a
          LEFT JOIN public.gl_lines l ON l.account_id = a.id
          LEFT JOIN public.gl_journals j ON j.id = l.journal_id AND j.entry_date BETWEEN p_from AND p_to
         WHERE a.type = 'revenue' AND (l.id IS NULL OR j.id IS NOT NULL) GROUP BY a.code, a.name) q;

  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'amount', amt) ORDER BY code), '[]'::jsonb), coalesce(sum(amt), 0) INTO taxes, tax_total
  FROM (SELECT a.code, a.name, coalesce(sum(l.credit), 0) AS amt
          FROM public.gl_accounts a
          LEFT JOIN public.gl_lines l ON l.account_id = a.id
          LEFT JOIN public.gl_journals j ON j.id = l.journal_id AND j.entry_date BETWEEN p_from AND p_to
         WHERE a.code BETWEEN '2110' AND '2149' AND (l.id IS NULL OR j.id IS NOT NULL) GROUP BY a.code, a.name) q;

  SELECT coalesce(jsonb_object_agg(method, amt), '{}'::jsonb) INTO by_method
    FROM (SELECT method, sum(amount) AS amt FROM public.payments WHERE business_date BETWEEN p_from AND p_to AND department <> 'deposit' GROUP BY method) q;
  SELECT coalesce(jsonb_agg(jsonb_build_object('department', department, 'method', method, 'amount', amt) ORDER BY department, method), '[]'::jsonb) INTO matrix
    FROM (SELECT department, method, sum(amount) AS amt FROM public.payments WHERE business_date BETWEEN p_from AND p_to GROUP BY department, method) q;

  SELECT count(*) INTO room_count FROM public.rooms;
  day_count := (p_to - p_from) + 1;
  SELECT coalesce(sum(cs.nights), 0) INTO n_sold FROM public.checkout_settlements cs
   WHERE (cs.check_out_date AT TIME ZONE 'Africa/Accra')::DATE BETWEEN p_from AND p_to;
  SELECT coalesce(sum(l.credit - l.debit), 0) INTO rooms_net
    FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id
   WHERE a.code = '4000' AND j.entry_date BETWEEN p_from AND p_to;

  SELECT coalesce(sum(cash_variance), 0) INTO cash_over_short FROM public.cash_ups WHERE business_date BETWEEN p_from AND p_to;
  SELECT coalesce(sum(over_short), 0) INTO bar_declared FROM public.waiter_day_closes WHERE business_date BETWEEN p_from AND p_to;

  RETURN jsonb_build_object(
    'from', p_from, 'to', p_to, 'days', day_count,
    'departments', depts, 'net_revenue', net, 'taxes', taxes, 'tax_total', tax_total, 'gross_revenue', net + tax_total,
    'receipts_by_method', by_method, 'receipts_matrix', matrix,
    'cash_over_short', cash_over_short, 'bar_declared_over_short', bar_declared,
    'rooms', jsonb_build_object(
      'room_count', room_count, 'room_nights_available', room_count * day_count, 'room_nights_sold', n_sold, 'rooms_net_revenue', rooms_net,
      'occupancy_pct', CASE WHEN room_count * day_count > 0 THEN round(100 * n_sold / (room_count * day_count), 1) END,
      'adr', CASE WHEN n_sold > 0 THEN round(rooms_net / n_sold, 2) END,
      'revpar', CASE WHEN room_count * day_count > 0 THEN round(rooms_net / (room_count * day_count), 2) END));
END $$;
GRANT EXECUTE ON FUNCTION public.revenue_report(DATE, DATE) TO authenticated;
