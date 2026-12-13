-- Removing an inventory item that has history (stock counts, purchases, recipes, sales...) is refused by the database, because
-- deleting it would orphan that history. This adds an "archived" state and one controlled function:
--   * an item nobody has ever used is deleted for real;
--   * an item with history is archived (hidden from every list, history kept).
-- Items that still hold stock cannot be removed: write the stock off first.

ALTER TABLE public.inventory_items ADD COLUMN IF NOT EXISTS is_active BOOLEAN NOT NULL DEFAULT true;
ALTER TABLE public.inventory_items ADD COLUMN IF NOT EXISTS archived_at TIMESTAMPTZ;
ALTER TABLE public.inventory_items ADD COLUMN IF NOT EXISTS archived_by UUID;

CREATE OR REPLACE FUNCTION public.inventory_remove_item(p_id UUID)
RETURNS TEXT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  it public.inventory_items;
  fk RECORD;
  used BOOLEAN := false;
  hit BOOLEAN;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only managers can remove inventory items' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO it FROM public.inventory_items WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  IF COALESCE(it.current_stock, 0) <> 0 OR EXISTS (SELECT 1 FROM public.department_stock WHERE item_id = p_id AND COALESCE(current_stock, 0) <> 0) THEN
    RAISE EXCEPTION 'This item still has stock on hand. Write the stock off first, then remove it.' USING ERRCODE = '23514';
  END IF;

  -- Does anything other than empty department stock lines point at this item?
  FOR fk IN
    SELECT c.conrelid::regclass AS tbl, a.attname AS col
    FROM pg_constraint c JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)
    WHERE c.contype = 'f' AND c.confrelid = 'public.inventory_items'::regclass AND c.conrelid <> 'public.department_stock'::regclass
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE %I = $1)', fk.tbl, fk.col) INTO hit USING p_id;
    IF hit THEN used := true; EXIT; END IF;
  END LOOP;

  IF used THEN
    UPDATE public.inventory_items SET is_active = false, archived_at = now(), archived_by = auth.uid() WHERE id = p_id;
    RETURN 'archived';
  END IF;
  DELETE FROM public.department_stock WHERE item_id = p_id;
  DELETE FROM public.inventory_items WHERE id = p_id;
  RETURN 'deleted';
END $$;

REVOKE ALL ON FUNCTION public.inventory_remove_item(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.inventory_remove_item(UUID) TO authenticated;

-- Make the API pick up the new function straight away.
NOTIFY pgrst, 'reload schema';
