-- Admin/manager correction of an item's Main Store stock from the Edit Inventory Item form.
-- The quantity is set to the new figure and the difference is posted to the ledger at the item's unit cost
-- (a reduction is a loss: Wastage 5200 debit / Inventory 1200 credit; an increase is the reverse).
-- A reason is required and a permanent record of old and new quantity is kept. Receipts and requisitions remain the normal way stock moves.
CREATE TABLE IF NOT EXISTS public.inventory_stock_corrections (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id UUID NOT NULL,
  item_name TEXT NOT NULL,
  old_qty NUMERIC(14, 2) NOT NULL,
  new_qty NUMERIC(14, 2) NOT NULL,
  unit_cost NUMERIC(12, 2) NOT NULL DEFAULT 0,
  value_change NUMERIC(14, 2) NOT NULL DEFAULT 0,
  journal_id UUID,
  reason TEXT NOT NULL CHECK (length(btrim(reason)) >= 5),
  corrected_by UUID DEFAULT auth.uid(),
  corrected_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.inventory_stock_corrections ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS inventory_stock_corrections_select ON public.inventory_stock_corrections;
CREATE POLICY inventory_stock_corrections_select ON public.inventory_stock_corrections FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE ALL ON public.inventory_stock_corrections FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.inventory_stock_corrections TO authenticated;
DROP TRIGGER IF EXISTS inventory_stock_corrections_immutable ON public.inventory_stock_corrections;
CREATE TRIGGER inventory_stock_corrections_immutable BEFORE UPDATE OR DELETE ON public.inventory_stock_corrections FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.inventory_set_stock(p_id UUID, p_new_qty NUMERIC, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE it public.inventory_items; diff NUMERIC; v NUMERIC; jid UUID; cid UUID := gen_random_uuid();
BEGIN
  IF auth.uid() IS NULL THEN
    IF session_user NOT IN ('postgres', 'supabase_admin') THEN RAISE EXCEPTION 'Only a manager can correct stock' USING ERRCODE = '42501'; END IF;
  ELSIF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only an administrator or manager can correct stock' USING ERRCODE = '42501';
  END IF;
  IF p_new_qty IS NULL OR p_new_qty < 0 OR p_new_qty >= 99999999 THEN RAISE EXCEPTION 'Enter a stock quantity of zero or more' USING ERRCODE = '22023'; END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 5 THEN RAISE EXCEPTION 'Give a reason of at least 5 characters' USING ERRCODE = '22023'; END IF;
  SELECT * INTO it FROM public.inventory_items WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found' USING ERRCODE = '22023'; END IF;
  diff := round(p_new_qty - coalesce(it.current_stock, 0), 2);
  IF diff = 0 THEN RETURN jsonb_build_object('changed', false, 'value_change', 0); END IF;
  v := round(diff * coalesce(it.unit_cost, 0), 2);
  IF v <> 0 THEN
    jid := public.gl_post(current_date, 'Stock correction: ' || it.name || ' - ' || btrim(p_reason), 'inventory_stock_corrections', cid::TEXT,
      CASE WHEN v < 0
        THEN jsonb_build_array(jsonb_build_object('code', '5200', 'debit', -v), jsonb_build_object('code', '1200', 'credit', -v))
        ELSE jsonb_build_array(jsonb_build_object('code', '1200', 'debit', v), jsonb_build_object('code', '5200', 'credit', v)) END);
  END IF;
  UPDATE public.inventory_items SET current_stock = round(p_new_qty, 2) WHERE id = p_id;
  INSERT INTO public.inventory_stock_corrections (id, item_id, item_name, old_qty, new_qty, unit_cost, value_change, journal_id, reason)
  VALUES (cid, p_id, it.name, coalesce(it.current_stock, 0), round(p_new_qty, 2), coalesce(it.unit_cost, 0), v, jid, btrim(p_reason));
  RETURN jsonb_build_object('changed', true, 'value_change', v);
END $$;
REVOKE ALL ON FUNCTION public.inventory_set_stock(UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.inventory_set_stock(UUID, NUMERIC, TEXT) TO authenticated;
NOTIFY pgrst, 'reload schema';
