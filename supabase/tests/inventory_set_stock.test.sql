\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;
INSERT INTO public.inventory_items (id, name, unit_of_measure, current_stock, unit_cost) VALUES ('cccccccc-0000-0000-0000-000000000001', 'Test sugar', 'kg', 10, 5);
DO $$ DECLARE r JSONB; BEGIN
  r := public.inventory_set_stock('cccccccc-0000-0000-0000-000000000001', 6, 'Count found 4 kg missing');
  PERFORM pg_temp.check('stock is set and the loss valued', (SELECT current_stock FROM public.inventory_items WHERE id = 'cccccccc-0000-0000-0000-000000000001') = 6 AND (r->>'value_change')::NUMERIC = -20);
  PERFORM pg_temp.check('loss posted to Wastage', EXISTS (SELECT 1 FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id WHERE j.source_table = 'inventory_stock_corrections' AND a.code = '5200' AND l.debit = 20 AND j.memo LIKE '%4 kg%'));
  r := public.inventory_set_stock('cccccccc-0000-0000-0000-000000000001', 8, 'Recount found extra stock');
  PERFORM pg_temp.check('an increase posts Inventory debit', (r->>'value_change')::NUMERIC = 10 AND EXISTS (SELECT 1 FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id WHERE j.source_table = 'inventory_stock_corrections' AND a.code = '1200' AND l.debit = 10));
  PERFORM pg_temp.check('permanent record kept', (SELECT count(*) FROM public.inventory_stock_corrections WHERE item_name = 'Test sugar') = 2);
END $$;
DO $$ BEGIN PERFORM public.inventory_set_stock('cccccccc-0000-0000-0000-000000000001', 1, 'x'); RAISE NOTICE 'FAIL : short reason'; EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'PASS : a short reason is refused'; END $$;
DO $$ BEGIN PERFORM public.inventory_set_stock('cccccccc-0000-0000-0000-000000000001', 20, 'Restocking'); RAISE NOTICE 'FAIL : restock refused'; EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'PASS : a restocking reason is refused'; END $$;
DO $$ BEGIN PERFORM public.inventory_set_stock('cccccccc-0000-0000-0000-000000000001', 20, 'new RE-STOCK delivery'); RAISE NOTICE 'FAIL : re-stock refused'; EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'PASS : re-stock spelling is refused too'; END $$;
DO $$ BEGIN PERFORM pg_temp.check('stock unchanged by refused restocks', (SELECT current_stock FROM public.inventory_items WHERE id = 'cccccccc-0000-0000-0000-000000000001') = 8); END $$;
