-- inventory_writeoff_and_remove: stock is written off to the ledger, the item is removed or archived, and a permanent record is kept.
\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;

INSERT INTO public.inventory_items (id, name, unit_of_measure, current_stock, unit_cost) VALUES
  ('bbbbbbbb-0000-0000-0000-000000000001', 'Test rice', 'kg', 10, 4.50),
  ('bbbbbbbb-0000-0000-0000-000000000002', 'Test oil', 'l', 2, 10);
INSERT INTO public.department_stock (item_id, department_name, current_stock) VALUES ('bbbbbbbb-0000-0000-0000-000000000001', 'Kitchen', 4);
INSERT INTO public.stock_counts (item_id, counted, expected, difference, counted_by) VALUES ('bbbbbbbb-0000-0000-0000-000000000002', 2, 2, 0, gen_random_uuid());

DO $$ DECLARE r JSONB; r2 JSONB; BEGIN
  r := public.inventory_writeoff_and_remove('bbbbbbbb-0000-0000-0000-000000000001', 'Entered by mistake, never used');
  PERFORM pg_temp.check('an unused item with stock is written off and deleted', r->>'outcome' = 'deleted' AND (r->>'value_written_off')::NUMERIC = 63.00
    AND NOT EXISTS (SELECT 1 FROM public.inventory_items WHERE id = 'bbbbbbbb-0000-0000-0000-000000000001'));
  PERFORM pg_temp.check('the loss is posted: Wastage debit, Inventory credit', EXISTS (
    SELECT 1 FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id
    WHERE j.source_table = 'inventory_items' AND j.source_id = 'bbbbbbbb-0000-0000-0000-000000000001' AND a.code = '5200' AND l.debit = 63.00));
  PERFORM pg_temp.check('a permanent record names the quantities and value', EXISTS (
    SELECT 1 FROM public.inventory_item_removals WHERE item_name = 'Test rice' AND main_qty = 10 AND value_written_off = 63.00 AND (department_qty->>'Kitchen')::NUMERIC = 4));
  r2 := public.inventory_writeoff_and_remove('bbbbbbbb-0000-0000-0000-000000000002', 'Item discontinued');
  PERFORM pg_temp.check('an item with history is written off and archived', r2->>'outcome' = 'archived'
    AND EXISTS (SELECT 1 FROM public.inventory_items WHERE id = 'bbbbbbbb-0000-0000-0000-000000000002' AND is_active = false AND current_stock = 0));
END $$;
DO $$ BEGIN PERFORM public.inventory_writeoff_and_remove(gen_random_uuid(), 'x'); RAISE NOTICE 'FAIL : a short reason must be refused'; EXCEPTION WHEN invalid_parameter_value THEN RAISE NOTICE 'PASS : a short reason is refused'; END $$;
