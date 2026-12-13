-- inventory_remove_item: unused items are deleted, items with history are archived, items with stock are refused.
\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION pg_temp.check(label TEXT, ok BOOLEAN) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RAISE NOTICE '% : %', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END, label; END $$;

INSERT INTO public.inventory_items (id, name, unit_of_measure) VALUES
  ('aaaaaaaa-0000-0000-0000-000000000001', 'Unused item', 'kg'),
  ('aaaaaaaa-0000-0000-0000-000000000002', 'Counted item', 'kg');
INSERT INTO public.stock_counts (item_id, counted, expected, difference, counted_by) VALUES ('aaaaaaaa-0000-0000-0000-000000000002', 3, 3, 0, gen_random_uuid());

DO $$ DECLARE r1 TEXT; r2 TEXT; BEGIN
  r1 := public.inventory_remove_item('aaaaaaaa-0000-0000-0000-000000000001');
  PERFORM pg_temp.check('an unused item is deleted', r1 = 'deleted' AND NOT EXISTS (SELECT 1 FROM public.inventory_items WHERE id = 'aaaaaaaa-0000-0000-0000-000000000001'));
  r2 := public.inventory_remove_item('aaaaaaaa-0000-0000-0000-000000000002');
  PERFORM pg_temp.check('an item with stock counts is archived, not deleted', r2 = 'archived' AND EXISTS (SELECT 1 FROM public.inventory_items WHERE id = 'aaaaaaaa-0000-0000-0000-000000000002' AND is_active = false AND archived_at IS NOT NULL));
END $$;
SELECT pg_temp.check('the stock count history is still there', EXISTS (SELECT 1 FROM public.stock_counts WHERE item_id = 'aaaaaaaa-0000-0000-0000-000000000002'));

INSERT INTO public.inventory_items (id, name, unit_of_measure, current_stock) VALUES ('aaaaaaaa-0000-0000-0000-000000000003', 'Stocked item', 'kg', 5);
DO $$ BEGIN PERFORM public.inventory_remove_item('aaaaaaaa-0000-0000-0000-000000000003'); RAISE NOTICE 'FAIL : an item with stock must be refused'; EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS : an item with stock is refused'; END $$;
