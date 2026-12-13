-- Manager shortcut: write off whatever stock an item still holds and remove it in one step.
-- The normal route (approval request, second person, stock adjustment) stays the way to adjust stock day to day. This is for items
-- that are plainly mistakes or finished, and it is deliberately loud: a reason is required, the loss is posted to the ledger
-- (Wastage 5200 against Inventory 1200), and a permanent record of what was written off and by whom is kept.
CREATE TABLE IF NOT EXISTS public.inventory_item_removals (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id       UUID NOT NULL,
  item_name     TEXT NOT NULL,
  unit          TEXT,
  unit_cost     NUMERIC(12, 2) NOT NULL DEFAULT 0,
  main_qty      NUMERIC(12, 2) NOT NULL DEFAULT 0,
  department_qty JSONB NOT NULL DEFAULT '{}'::jsonb,
  value_written_off NUMERIC(14, 2) NOT NULL DEFAULT 0,
  journal_id    UUID,
  outcome       TEXT NOT NULL CHECK (outcome IN ('deleted', 'archived')),
  reason        TEXT NOT NULL CHECK (length(btrim(reason)) >= 5),
  removed_by    UUID DEFAULT auth.uid(),
  removed_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.inventory_item_removals ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS inventory_item_removals_select ON public.inventory_item_removals;
CREATE POLICY inventory_item_removals_select ON public.inventory_item_removals FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE ALL ON public.inventory_item_removals FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.inventory_item_removals TO authenticated;
DROP TRIGGER IF EXISTS inventory_item_removals_immutable ON public.inventory_item_removals;
CREATE TRIGGER inventory_item_removals_immutable BEFORE UPDATE OR DELETE ON public.inventory_item_removals FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.inventory_writeoff_and_remove(p_id UUID, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  it public.inventory_items;
  dept JSONB;
  dept_value NUMERIC;
  v NUMERIC;
  jid UUID;
  outcome TEXT;
BEGIN
  IF auth.uid() IS NULL THEN
    IF session_user NOT IN ('postgres', 'supabase_admin') THEN RAISE EXCEPTION 'Only a manager can write off and remove an item' USING ERRCODE = '42501'; END IF;
  ELSIF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only an administrator or manager can write off and remove an item' USING ERRCODE = '42501';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 5 THEN RAISE EXCEPTION 'Give a reason of at least 5 characters' USING ERRCODE = '22023'; END IF;

  SELECT * INTO it FROM public.inventory_items WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;

  SELECT coalesce(jsonb_object_agg(department_name, current_stock), '{}'::jsonb), coalesce(sum(current_stock), 0)
    INTO dept, dept_value FROM public.department_stock WHERE item_id = p_id AND coalesce(current_stock, 0) <> 0;
  v := ROUND((coalesce(it.current_stock, 0) + dept_value) * coalesce(it.unit_cost, 0), 2);

  IF v > 0 THEN
    jid := public.gl_post(current_date, 'Stock written off and item removed: ' || it.name || ' - ' || btrim(p_reason), 'inventory_items', p_id::TEXT,
      jsonb_build_array(jsonb_build_object('code', '5200', 'debit', v), jsonb_build_object('code', '1200', 'credit', v)));
  END IF;

  UPDATE public.department_stock SET current_stock = 0, last_updated = now() WHERE item_id = p_id AND coalesce(current_stock, 0) <> 0;
  UPDATE public.inventory_items SET current_stock = 0 WHERE id = p_id;

  outcome := public.inventory_remove_item(p_id);

  INSERT INTO public.inventory_item_removals (item_id, item_name, unit, unit_cost, main_qty, department_qty, value_written_off, journal_id, outcome, reason)
  VALUES (p_id, it.name, it.unit_of_measure, coalesce(it.unit_cost, 0), coalesce(it.current_stock, 0), dept, v, jid, outcome, btrim(p_reason));

  RETURN jsonb_build_object('outcome', outcome, 'value_written_off', v);
END $$;

REVOKE ALL ON FUNCTION public.inventory_writeoff_and_remove(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.inventory_writeoff_and_remove(UUID, TEXT) TO authenticated;
NOTIFY pgrst, 'reload schema';
