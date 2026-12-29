-- Admins may approve purchase orders they created themselves (a hotel with one administrator could not
-- approve its own orders). Managers still cannot: they need a different manager or admin.
--
-- Two checks enforced "approver <> creator": approve_purchase_order() and receive_goods(). Both are
-- rewritten from their live definitions so nothing else about them changes. Safe to run more than once.

DO $$
DECLARE def TEXT;
BEGIN
  SELECT pg_get_functiondef('public.approve_purchase_order(uuid)'::regprocedure) INTO def;
  IF position('NOT public.app_is_admin()' IN def) = 0 THEN
    def := replace(def,
      'IF po.created_by IS NULL OR po.created_by = auth.uid() THEN',
      'IF po.created_by IS NULL OR (po.created_by = auth.uid() AND NOT public.app_is_admin()) THEN');
    IF position('NOT public.app_is_admin()' IN def) = 0 THEN
      RAISE EXCEPTION 'approve_purchase_order() changed: update this migration';
    END IF;
    EXECUTE def;
  END IF;

  SELECT pg_get_functiondef('public.receive_goods(uuid, jsonb, text, text, text, text)'::regprocedure) INTO def;
  IF position('role IN (''admin'', ''administrator'')' IN def) = 0 THEN
    def := replace(def,
      'OR po.approved_by IS NULL OR po.approved_at IS NULL OR po.approved_by = po.created_by THEN',
      'OR po.approved_by IS NULL OR po.approved_at IS NULL
     OR (po.approved_by = po.created_by AND NOT EXISTS (
           SELECT 1 FROM public.user_profiles up WHERE up.user_id = po.approved_by AND up.role IN (''admin'', ''administrator''))) THEN');
    IF position('role IN (''admin'', ''administrator'')' IN def) = 0 THEN
      RAISE EXCEPTION 'receive_goods() changed: update this migration';
    END IF;
    EXECUTE def;
  END IF;
END $$;
