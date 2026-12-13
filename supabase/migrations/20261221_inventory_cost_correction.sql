-- Managers can correct an item's unit cost from the Edit Inventory Item form.
-- Stock quantity still changes only through receipts and approved adjustments. Every cost change is logged permanently.

CREATE TABLE IF NOT EXISTS public.inventory_cost_changes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id UUID NOT NULL,
  item_name TEXT,
  old_cost NUMERIC NOT NULL,
  new_cost NUMERIC NOT NULL,
  changed_by UUID DEFAULT auth.uid(),
  changed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.inventory_cost_changes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS inventory_cost_changes_read ON public.inventory_cost_changes;
CREATE POLICY inventory_cost_changes_read ON public.inventory_cost_changes FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE INSERT, UPDATE, DELETE ON public.inventory_cost_changes FROM anon, authenticated;
DROP TRIGGER IF EXISTS inventory_cost_changes_immutable ON public.inventory_cost_changes;
CREATE TRIGGER inventory_cost_changes_immutable BEFORE UPDATE OR DELETE ON public.inventory_cost_changes FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.inventory_set_unit_cost(p_id UUID, p_cost NUMERIC) RETURNS NUMERIC
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE it public.inventory_items%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager or admin can change an item cost' USING ERRCODE = '42501'; END IF;
  IF p_cost IS NULL OR p_cost < 0 OR p_cost >= 'Infinity'::NUMERIC THEN RAISE EXCEPTION 'Enter a cost of zero or more' USING ERRCODE = '22023'; END IF;
  SELECT * INTO it FROM public.inventory_items WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found' USING ERRCODE = '22023'; END IF;
  IF round(coalesce(it.unit_cost, 0), 4) = round(p_cost, 4) THEN RETURN p_cost; END IF;
  INSERT INTO public.inventory_cost_changes (item_id, item_name, old_cost, new_cost) VALUES (p_id, it.name, coalesce(it.unit_cost, 0), p_cost);
  UPDATE public.inventory_items SET unit_cost = p_cost, updated_at = now() WHERE id = p_id;
  RETURN p_cost;
END $$;
REVOKE ALL ON FUNCTION public.inventory_set_unit_cost(UUID, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.inventory_set_unit_cost(UUID, NUMERIC) TO authenticated;
NOTIFY pgrst, 'reload schema';
