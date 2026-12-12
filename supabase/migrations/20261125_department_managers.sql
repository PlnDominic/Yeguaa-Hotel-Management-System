-- =====================================================================================
-- Department managers and Food & Beverage permissions.
--   * New roles 'fb_manager' and 'housekeeping_manager'. They are NOT hotel managers: app_is_manager() (reports, approvals,
--     deleting financial records, ...) still means admin / administrator / manager only.
--   * Menu management is its own page ('menu'): the menu categories and items moved off the 'bar' page, so a waiter can
--     sell and take orders without being able to add, re-price or remove menu items.
--   * Food & Beverage staff (anyone in that department who is not the F&B manager or a hotel manager) can no longer
--     change stock, the menu, purchasing or recipes. This applies by default, with no per-user override needed, and is
--     enforced here, not just hidden in the screens.
--   * The two roles are also added to the database policies for the tables they manage (see the end of this file).
--   * Selling still deducts stock: a bar or restaurant sale writes an inventory_transactions row of type 'sale', which stays
--     open to every staff member. Receiving, adjusting, consuming or transferring stock needs Inventory access.
-- A saved per-user override (Access Control > Page access) still wins over these defaults, in either direction.
-- Safe to run more than once. Needs 20261121 (page permissions) and 20261022 (authorization).
-- =====================================================================================

-- The signed-in user's department as a plain key: 'Food & Beverage' and 'food_beverage' both give 'food_beverage'.
CREATE OR REPLACE FUNCTION public.app_dept_key() RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT regexp_replace(lower(btrim(coalesce(department, ''))), '[^a-z]+', '_', 'g')
  FROM public.user_profiles WHERE user_id = auth.uid() LIMIT 1;
$$;
GRANT EXECUTE ON FUNCTION public.app_dept_key() TO authenticated;

-- What a user may do on a page when nobody has saved an override for them.
CREATE OR REPLACE FUNCTION public.app_default_allows(p_page TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT NOT (
    p_page IN ('menu', 'inventory', 'procurement', 'recipes')
    AND coalesce(public.app_dept_key(), '') = 'food_beverage'
    AND coalesce(public.app_role(), '') NOT IN ('fb_manager', 'admin', 'administrator', 'manager', 'accountant')
  );
$$;
GRANT EXECUTE ON FUNCTION public.app_default_allows(TEXT) TO authenticated;

-- Same check as before; the only change is what happens when the user has no row for the page.
CREATE OR REPLACE FUNCTION public.app_page_allows(p_page TEXT, p_action TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.user_page_permissions;
BEGIN
  IF auth.uid() IS NULL OR public.app_is_manager() THEN RETURN true; END IF;
  SELECT * INTO r FROM public.user_page_permissions WHERE user_id = auth.uid() AND page_key = p_page;
  IF NOT FOUND THEN RETURN public.app_default_allows(p_page); END IF;
  RETURN CASE p_action
    WHEN 'view' THEN r.can_view
    WHEN 'create' THEN r.can_create
    WHEN 'edit' THEN r.can_edit
    WHEN 'delete' THEN r.can_delete
    ELSE false
  END;
END $$;
GRANT EXECUTE ON FUNCTION public.app_page_allows(TEXT, TEXT) TO authenticated;

-- Menu categories and items belong to the 'menu' page, not 'bar'.
DO $$
DECLARE tbl TEXT; cmd TEXT; act TEXT;
BEGIN
  FOREACH tbl IN ARRAY ARRAY['restaurant_categories', 'restaurant_menu_items'] LOOP
    IF to_regclass('public.' || tbl) IS NULL THEN CONTINUE; END IF;
    FOREACH cmd IN ARRAY ARRAY['INSERT', 'UPDATE', 'DELETE'] LOOP
      act := CASE cmd WHEN 'INSERT' THEN 'create' WHEN 'UPDATE' THEN 'edit' ELSE 'delete' END;
      EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'pageperm_' || lower(cmd), tbl);
      EXECUTE format('CREATE POLICY %I ON public.%I AS RESTRICTIVE FOR %s %s (public.app_page_allows(%L, %L))',
        'pageperm_' || lower(cmd), tbl, cmd, CASE WHEN cmd = 'INSERT' THEN 'WITH CHECK' ELSE 'USING' END, 'menu', act);
    END LOOP;
  END LOOP;

  -- Stock movements: a sale (what the bar and restaurant record) is open to all staff; everything else is Inventory.
  IF to_regclass('public.inventory_transactions') IS NOT NULL THEN
    DROP POLICY IF EXISTS pageperm_insert ON public.inventory_transactions;
    CREATE POLICY pageperm_insert ON public.inventory_transactions AS RESTRICTIVE FOR INSERT
      WITH CHECK (transaction_type = 'sale' OR public.app_page_allows('inventory', 'create'));
    DROP POLICY IF EXISTS pageperm_update ON public.inventory_transactions;
    CREATE POLICY pageperm_update ON public.inventory_transactions AS RESTRICTIVE FOR UPDATE
      USING (public.app_page_allows('inventory', 'edit'));
    DROP POLICY IF EXISTS pageperm_delete ON public.inventory_transactions;
    CREATE POLICY pageperm_delete ON public.inventory_transactions AS RESTRICTIVE FOR DELETE
      USING (public.app_page_allows('inventory', 'delete'));
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Database access for the two new roles.
-- Older policies name roles one by one ('admin', 'manager', 'staff'), so a new role would be refused the very tables it
-- manages. These add the department managers to exactly those tables. The page-permission policies above still apply to them.
--   F&B manager:          menu, orders and tables, stock items and categories, recipes
--   Housekeeping manager: stock items and categories (linen and cleaning supplies)
-- Purchase orders, suppliers and supplier invoices stay with the hotel's managers and finance for now.
-- ---------------------------------------------------------------------------
DO $$
DECLARE tbl TEXT;
BEGIN
  FOREACH tbl IN ARRAY ARRAY['restaurant_categories', 'restaurant_menu_items', 'restaurant_orders', 'restaurant_order_items',
                             'restaurant_reservations', 'restaurant_tables', 'recipes', 'recipe_ingredients'] LOOP
    IF to_regclass('public.' || tbl) IS NULL THEN CONTINUE; END IF;
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'fb_manager_manage', tbl);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (public.app_role() = %L) WITH CHECK (public.app_role() = %L)',
      'fb_manager_manage', tbl, 'fb_manager', 'fb_manager');
  END LOOP;
  FOREACH tbl IN ARRAY ARRAY['inventory_items', 'inventory_categories'] LOOP
    IF to_regclass('public.' || tbl) IS NULL THEN CONTINUE; END IF;
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'dept_managers_manage', tbl);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (public.app_role() IN (%L, %L)) WITH CHECK (public.app_role() IN (%L, %L))',
      'dept_managers_manage', tbl, 'fb_manager', 'housekeeping_manager', 'fb_manager', 'housekeeping_manager');
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
