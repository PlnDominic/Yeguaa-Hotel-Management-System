-- Per-user page permissions: which pages a staff member may open and what they may do there
-- (view / create / edit / delete). Extends the role + department model from 20261022_authorization.sql.
--
-- Model
--   * Administrators and managers always have full access (unchanged).
--   * Every other user follows the existing role/department rules until an administrator saves a
--     page-permission row for them. A row for (user, page) replaces the default for that page.
--   * The database enforces create / edit / delete on each page's tables with RESTRICTIVE policies,
--     so they are ANDed with every older permissive policy. A user with no row for a page is
--     unaffected, so applying this migration changes nothing until an administrator customises someone.
--   * "view" is enforced in the app (navigation + route guard) and, in the database, only for tables that
--     belong to exactly one page (recipes, supplier invoices); other tables are shared by several pages.
-- Safe to run more than once. Needs the role helpers from 20261022_authorization.sql.

CREATE TABLE IF NOT EXISTS public.user_page_permissions (
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  page_key TEXT NOT NULL CHECK (page_key ~ '^[a-z][a-z_]*$'),
  can_view BOOLEAN NOT NULL DEFAULT false,
  can_create BOOLEAN NOT NULL DEFAULT false,
  can_edit BOOLEAN NOT NULL DEFAULT false,
  can_delete BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, page_key),
  -- acting on a page requires being able to open it
  CONSTRAINT page_actions_need_view CHECK (can_view OR NOT (can_create OR can_edit OR can_delete))
);

ALTER TABLE public.user_page_permissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "page_perms_select" ON public.user_page_permissions;
CREATE POLICY "page_perms_select" ON public.user_page_permissions FOR SELECT
  USING (user_id = auth.uid() OR public.app_is_admin());
DROP POLICY IF EXISTS "page_perms_insert" ON public.user_page_permissions;
CREATE POLICY "page_perms_insert" ON public.user_page_permissions FOR INSERT
  WITH CHECK (public.app_is_admin());
DROP POLICY IF EXISTS "page_perms_update" ON public.user_page_permissions;
CREATE POLICY "page_perms_update" ON public.user_page_permissions FOR UPDATE
  USING (public.app_is_admin()) WITH CHECK (public.app_is_admin());
DROP POLICY IF EXISTS "page_perms_delete" ON public.user_page_permissions;
CREATE POLICY "page_perms_delete" ON public.user_page_permissions FOR DELETE
  USING (public.app_is_admin());

GRANT SELECT, INSERT, UPDATE, DELETE ON public.user_page_permissions TO authenticated;

-- ---------------------------------------------------------------------------
-- Check used by the policies below. TRUE when:
--   * there is no signed-in user (service role / internal code),
--   * the user is a manager or administrator,
--   * the user has no override row for the page (the older role/department rules apply), or
--   * the override row allows the action.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.app_page_allows(p_page TEXT, p_action TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.user_page_permissions;
BEGIN
  IF auth.uid() IS NULL OR public.app_is_manager() THEN RETURN true; END IF;
  SELECT * INTO r FROM public.user_page_permissions WHERE user_id = auth.uid() AND page_key = p_page;
  IF NOT FOUND THEN RETURN true; END IF;
  RETURN CASE p_action
    WHEN 'view' THEN r.can_view
    WHEN 'create' THEN r.can_create
    WHEN 'edit' THEN r.can_edit
    WHEN 'delete' THEN r.can_delete
    ELSE false
  END;
END $$;

GRANT EXECUTE ON FUNCTION public.app_page_allows(TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Enforcement. page -> the tables that page writes. Missing tables are skipped.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  m RECORD;
  cmd TEXT;
  action TEXT;
BEGIN
  FOR m IN
    SELECT * FROM (VALUES
      ('reservations', 'reservations'),
      ('rooms', 'rooms'),
      ('guests', 'guests'), ('guests', 'guest_profiles'), ('guests', 'guest_notes'),
      ('tasks', 'tasks'),
      ('services', 'services'), ('services', 'service_requests'), ('services', 'maintenance_tickets'),
      ('inventory', 'inventory_items'), ('inventory', 'inventory_categories'),
      ('procurement', 'inventory_suppliers'), ('procurement', 'inventory_purchase_orders'),
      ('procurement', 'inventory_purchase_order_items'), ('procurement', 'supplier_invoices'),
      ('procurement', 'supplier_invoice_items'), ('procurement', 'goods_receipts'), ('procurement', 'goods_receipt_items'),
      ('recipes', 'recipes'), ('recipes', 'recipe_ingredients'),
      ('bar', 'restaurant_categories'), ('bar', 'restaurant_menu_items'), ('bar', 'restaurant_tables'),
      ('bar', 'restaurant_reservations'), ('bar', 'restaurant_orders'), ('bar', 'restaurant_order_items'),
      ('pool', 'pool_visits'),
      ('staff', 'staff'), ('staff', 'staff_schedules'), ('staff', 'staff_leaves'),
      ('staff', 'training_modules'), ('staff', 'staff_trainings'), ('staff', 'performance_metrics'),
      ('billing', 'invoices'), ('billing', 'invoice_items'),
      ('cash', 'expenses'), ('cash', 'petty_cash_floats'), ('cash', 'petty_cash_topups'),
      ('cash', 'petty_cash_vouchers'), ('cash', 'petty_cash_counts')
    ) AS t(page, tbl)
  LOOP
    IF to_regclass('public.' || m.tbl) IS NULL THEN
      RAISE NOTICE 'Skipping %: table does not exist', m.tbl;
      CONTINUE;
    END IF;
    FOREACH cmd IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE'] LOOP
      action := CASE cmd WHEN 'INSERT' THEN 'create' WHEN 'UPDATE' THEN 'edit' ELSE 'delete' END;
      EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'pageperm_' || lower(cmd), m.tbl);
      EXECUTE format(
        'CREATE POLICY %I ON public.%I AS RESTRICTIVE FOR %s %s (public.app_page_allows(%L, %L))',
        'pageperm_' || lower(cmd), m.tbl, cmd,
        CASE WHEN cmd = 'INSERT' THEN 'WITH CHECK' ELSE 'USING' END,
        m.page, action
      );
    END LOOP;
  END LOOP;

  -- Read access for tables that only one page uses.
  FOR m IN
    SELECT * FROM (VALUES
      ('recipes', 'recipes'), ('recipes', 'recipe_ingredients'),
      ('procurement', 'supplier_invoices'), ('procurement', 'supplier_invoice_items')
    ) AS t(page, tbl)
  LOOP
    IF to_regclass('public.' || m.tbl) IS NULL THEN CONTINUE; END IF;
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'pageperm_select', m.tbl);
    EXECUTE format(
      'CREATE POLICY %I ON public.%I AS RESTRICTIVE FOR SELECT USING (public.app_page_allows(%L, %L))',
      'pageperm_select', m.tbl, m.page, 'view'
    );
  END LOOP;
END $$;
