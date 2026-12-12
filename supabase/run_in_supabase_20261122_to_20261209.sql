-- ===== 20261121_page_permissions =====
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

-- ===== 20261122_tax_components =====
-- =====================================================================================
-- Tax components: VAT, NHIL, GETFund levy and Tourism levy kept apart so each can be paid to its authority.
--   * Prices are tax-INCLUSIVE:  net = gross / (1 + sum of rates / 100);  component = net x rate.
--   * hotel_settings.tax_components   the components, their rates and the payable account each posts to
--   * hotel_settings.tax_departments  which departments are taxed (rooms, restaurant, bar by default)
--   * accounts 2110 VAT, 2120 NHIL, 2130 GETFund, 2140 Tourism levy payable (2100 stays for history)
--   * payments_post() credits each component to its own account instead of one lump on 2100
--   * tax_split() / tax_remittance(): the split for one amount, and what is owed per authority for a period
-- Replaces hotel_settings.tax_rates, which held one percentage per department and was never set.
-- Safe to run more than once. Needs 20261102 (accounting ledger).
-- =====================================================================================

INSERT INTO public.gl_accounts (code, name, type, is_system) VALUES
  ('2110', 'VAT payable', 'liability', true),
  ('2120', 'NHIL payable', 'liability', true),
  ('2130', 'GETFund levy payable', 'liability', true),
  ('2140', 'Tourism levy payable', 'liability', true)
ON CONFLICT (code) DO NOTHING;

INSERT INTO public.hotel_settings (key, value) VALUES
  ('tax_components', '[
    {"code": "vat",     "name": "VAT",          "rate": 15,  "account": "2110"},
    {"code": "nhil",    "name": "NHIL",         "rate": 2.5, "account": "2120"},
    {"code": "getfund", "name": "GETFund Levy", "rate": 2.5, "account": "2130"},
    {"code": "tourism", "name": "Tourism Levy", "rate": 1,   "account": "2140"}
  ]'::jsonb),
  ('tax_departments', '{"rooms": true, "restaurant": true, "bar": true, "pool": false, "services": false}'::jsonb)
ON CONFLICT (key) DO NOTHING;

-- Keep the settings well-formed: a bad rate or a missing payable account would break every receipt posting.
CREATE OR REPLACE FUNCTION public.tax_settings_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE c JSONB;
BEGIN
  IF NEW.key = 'tax_components' THEN
    IF jsonb_typeof(NEW.value) <> 'array' THEN RAISE EXCEPTION 'tax_components must be a list' USING ERRCODE = '22023'; END IF;
    FOR c IN SELECT * FROM jsonb_array_elements(NEW.value) LOOP
      IF COALESCE(c ->> 'code', '') = '' OR COALESCE(c ->> 'name', '') = '' THEN
        RAISE EXCEPTION 'Every tax component needs a code and a name' USING ERRCODE = '22023';
      END IF;
      IF (c ->> 'rate') IS NULL OR (c ->> 'rate')::NUMERIC < 0 OR (c ->> 'rate')::NUMERIC > 50 THEN
        RAISE EXCEPTION 'Tax rate for % must be between 0 and 50', c ->> 'name' USING ERRCODE = '22023';
      END IF;
      IF NOT EXISTS (SELECT 1 FROM public.gl_accounts WHERE code = c ->> 'account' AND type = 'liability') THEN
        RAISE EXCEPTION 'Tax component % needs an existing liability account', c ->> 'name' USING ERRCODE = '22023';
      END IF;
    END LOOP;
    IF (SELECT COALESCE(SUM((e ->> 'rate')::NUMERIC), 0) FROM jsonb_array_elements(NEW.value) e) > 60 THEN
      RAISE EXCEPTION 'Tax rates add up to more than 60%%' USING ERRCODE = '22023';
    END IF;
  ELSIF NEW.key = 'tax_departments' THEN
    IF jsonb_typeof(NEW.value) <> 'object' THEN RAISE EXCEPTION 'tax_departments must be an object' USING ERRCODE = '22023'; END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS hotel_settings_tax_guard ON public.hotel_settings;
CREATE TRIGGER hotel_settings_tax_guard BEFORE INSERT OR UPDATE ON public.hotel_settings
  FOR EACH ROW EXECUTE FUNCTION public.tax_settings_guard();

-- Split a tax-inclusive amount: {net, tax, components: [{code, name, rate, account, amount}]}.
-- Each component is rounded to the pesewa and the net takes the remainder, so the parts add up to the amount.
CREATE OR REPLACE FUNCTION public.tax_split(p_amount NUMERIC, p_dept TEXT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  comps JSONB; depts JSONB; c JSONB;
  total NUMERIC := ROUND(COALESCE(p_amount, 0), 2);
  s NUMERIC := 0; net_exact NUMERIC; amt NUMERIC; tax NUMERIC := 0; parts JSONB := '[]'::jsonb;
BEGIN
  SELECT value INTO comps FROM public.hotel_settings WHERE key = 'tax_components';
  SELECT value INTO depts FROM public.hotel_settings WHERE key = 'tax_departments';
  IF comps IS NULL OR total <= 0 OR COALESCE((depts ->> lower(p_dept))::BOOLEAN, false) = false THEN
    RETURN jsonb_build_object('net', total, 'tax', 0, 'components', '[]'::jsonb);
  END IF;
  FOR c IN SELECT * FROM jsonb_array_elements(comps) LOOP s := s + GREATEST(COALESCE((c ->> 'rate')::NUMERIC, 0), 0); END LOOP;
  IF s <= 0 THEN RETURN jsonb_build_object('net', total, 'tax', 0, 'components', '[]'::jsonb); END IF;
  net_exact := total / (1 + s / 100);
  FOR c IN SELECT * FROM jsonb_array_elements(comps) LOOP
    amt := ROUND(net_exact * GREATEST(COALESCE((c ->> 'rate')::NUMERIC, 0), 0) / 100, 2);
    tax := tax + amt;
    parts := parts || jsonb_build_array(jsonb_build_object(
      'code', c ->> 'code', 'name', c ->> 'name', 'rate', (c ->> 'rate')::NUMERIC, 'account', c ->> 'account', 'amount', amt));
  END LOOP;
  RETURN jsonb_build_object('net', total - tax, 'tax', tax, 'components', parts);
END $$;
REVOKE ALL ON FUNCTION public.tax_split(NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.tax_split(NUMERIC, TEXT) TO authenticated;

-- Post a receipt: Dr cash/momo/bank/card, Cr revenue (net of tax), Cr each tax component's own payable account.
CREATE OR REPLACE FUNCTION public.payments_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE split JSONB; comp JSONB; lines JSONB;
BEGIN
  IF NOT NEW.post_ledger THEN RETURN NEW; END IF;
  split := public.tax_split(NEW.amount, NEW.department);
  lines := jsonb_build_array(
    jsonb_build_object('code', public.method_account(NEW.method), 'debit', NEW.amount),
    jsonb_build_object('code', public.department_account(NEW.department), 'credit', (split ->> 'net')::NUMERIC));
  FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
    IF (comp ->> 'amount')::NUMERIC > 0 THEN
      lines := lines || jsonb_build_array(jsonb_build_object('code', comp ->> 'account', 'credit', (comp ->> 'amount')::NUMERIC));
    END IF;
  END LOOP;
  PERFORM public.gl_post(NEW.business_date, format('%s receipt (%s)', initcap(NEW.department), NEW.method),
                         'payments', NEW.id::TEXT, lines);
  RETURN NEW;
END $$;

-- What is owed to each authority for a period: credits less debits (refunds) on each tax payable account.
CREATE OR REPLACE FUNCTION public.tax_remittance(p_from DATE, p_to DATE)
RETURNS TABLE (account_code TEXT, account_name TEXT, collected NUMERIC)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only managers and accountants can see tax figures' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT a.code, a.name, COALESCE(m.net, 0)::NUMERIC
  FROM public.gl_accounts a
  LEFT JOIN (
    SELECT l.account_id, SUM(l.credit - l.debit) AS net
    FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
    WHERE j.entry_date BETWEEN p_from AND p_to
    GROUP BY l.account_id
  ) m ON m.account_id = a.id
  WHERE a.code IN ('2110', '2120', '2130', '2140', '2100')
  ORDER BY a.code;
END $$;
REVOKE ALL ON FUNCTION public.tax_remittance(DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.tax_remittance(DATE, DATE) TO authenticated;

NOTIFY pgrst, 'reload schema';

-- ===== 20261123_tax_on_stays =====
-- =====================================================================================
-- Tax on room stays: split VAT, NHIL, GETFund and Tourism levy when a stay is settled at check-out.
-- Before this, checkout_settlement_post() credited the whole room bill to 4000 and every extra to 4400, so the tax
-- on the hotel's biggest source of revenue was never set aside for the authorities. Now:
--   * room charge + late-check-out fee are split as the 'rooms' department
--   * each extra is split by what it is (restaurant / bar / pool / other service) using the rates in hotel_settings
--   * the net still posts to 4000 (rooms) and 4400 (extras); each tax component posts to its own payable account
--   * the journal still balances: net + tax = the amount credited before
-- Payments, deposits and the 2200 / 1100 handling are unchanged. Needs 20261113 and 20261122.
-- Safe to run more than once.
-- =====================================================================================

-- Which tax department a folio line belongs to.
CREATE OR REPLACE FUNCTION public.tax_department(p_source TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE lower(coalesce(p_source, '')) WHEN 'restaurant' THEN 'restaurant' WHEN 'bar' THEN 'bar'
                                            WHEN 'pool' THEN 'pool' WHEN 'rooms' THEN 'rooms' ELSE 'services' END;
$$;

CREATE OR REPLACE FUNCTION public.checkout_settlement_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  m TEXT := public.normalize_method(NEW.payment_method); lines JSONB := '[]'::jsonb; rev NUMERIC;
  ex NUMERIC := COALESCE(NEW.extras_total, 0); refund NUMERIC := 0;
  split JSONB; comp JSONB; grp RECORD; ex_net NUMERIC := 0; ex_listed NUMERIC := 0;
BEGIN
  IF m = 'room_charge' THEN m := 'cash'; END IF;
  rev := COALESCE(NEW.room_total, 0) + COALESCE(NEW.late_checkout_fee, 0);
  IF COALESCE(NEW.payment_received, 0) > 0 THEN
    -- recorded as a payment so the day's cash-up and reconciliation see it; the journal below posts it
    INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, post_ledger, business_date)
    VALUES ('rooms', m, NEW.payment_received, NEW.payment_reference, NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, COALESCE(NEW.settled_by, auth.uid()), false, current_date);
    lines := lines || jsonb_build_array(jsonb_build_object('code', public.method_account(m), 'debit', NEW.payment_received));
  END IF;
  IF COALESCE(NEW.deposit_paid, 0) > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '2200', 'debit', NEW.deposit_paid)); END IF;
  IF NEW.balance > 0.009 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '1100', 'debit', NEW.balance)); END IF;

  -- Rooms: net to 4000, each tax to its own payable account.
  IF rev > 0 THEN
    split := public.tax_split(rev, 'rooms');
    lines := lines || jsonb_build_array(jsonb_build_object('code', '4000', 'credit', (split ->> 'net')::NUMERIC));
    FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
      IF (comp ->> 'amount')::NUMERIC > 0 THEN
        lines := lines || jsonb_build_array(jsonb_build_object('code', comp ->> 'account', 'credit', (comp ->> 'amount')::NUMERIC));
      END IF;
    END LOOP;
  END IF;

  -- Extras: add up each tax department's lines, split each once; the net of all of them goes to 4400.
  IF ex > 0 THEN
    FOR grp IN
      SELECT public.tax_department(x ->> 'source') AS dept, SUM(COALESCE((x ->> 'amount')::NUMERIC, 0)) AS amount
      FROM jsonb_array_elements(COALESCE(NEW.extras, '[]'::jsonb)) x GROUP BY 1
    LOOP
      ex_listed := ex_listed + grp.amount;
      split := public.tax_split(grp.amount, grp.dept);
      ex_net := ex_net + (split ->> 'net')::NUMERIC;
      FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
        IF (comp ->> 'amount')::NUMERIC > 0 THEN
          lines := lines || jsonb_build_array(jsonb_build_object('code', comp ->> 'account', 'credit', (comp ->> 'amount')::NUMERIC));
        END IF;
      END LOOP;
    END LOOP;
    ex_net := ex_net + (ex - ex_listed);   -- anything not itemised stays untaxed so the journal still balances
    IF ex_net > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4400', 'credit', ex_net)); END IF;
  END IF;

  IF NEW.balance < -0.009 THEN
    refund := -NEW.balance;   -- deposit larger than the bill: the excess goes back to the guest
    lines := lines || jsonb_build_array(jsonb_build_object('code', '1000', 'credit', refund));
  END IF;
  IF jsonb_array_length(lines) >= 2 THEN
    PERFORM public.gl_post(COALESCE(NEW.check_out_date::DATE, current_date), 'Check-out settlement: ' || NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, lines);
  END IF;
  RETURN NEW;
END $$;

NOTIFY pgrst, 'reload schema';

-- ===== 20261124_room_posting_checked_in_only =====
-- =====================================================================================
-- Charges can only be posted to a room that has a checked-in guest.
-- The bar, restaurant and service screens already list only checked-in guests, but nothing stopped a stale list,
-- a typed room number or a direct API call from putting a charge on a vacant or checked-out room, where it would be
-- stranded (check-out only collects charges made during the current stay).
--   * room_has_checked_in_guest(room)  true when a guest (or reservation) in that room is currently 'Checked In'
--   * restaurant_orders: a room-service order needs a checked-in room (checked on insert, or when the room changes)
--   * service_requests: a request for a priced service needs a checked-in room. Free requests (housekeeping,
--     maintenance, a vacant room being cleaned) are not charges and stay unrestricted.
-- Existing rows are not touched, and an order or request already on a room can still be completed, paid or
-- cancelled after the guest leaves: only creating or moving a charge is checked.
-- Safe to run more than once. Needs 20261113 (checkout security).
-- =====================================================================================

-- p_room may be a room id, a room number, or text such as 'Room 201'.
CREATE OR REPLACE FUNCTION public.room_has_checked_in_guest(p_room TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH k AS (SELECT regexp_replace(lower(btrim(coalesce(p_room, ''))), '^room[[:space:]]*', '') AS key)
  SELECT EXISTS (
    SELECT 1 FROM public.rooms r, k
    WHERE k.key <> '' AND (r.id::TEXT = k.key OR r.room_number::TEXT = k.key)
      AND (
        EXISTS (SELECT 1 FROM public.guests g
                 WHERE g.room IN (r.id::TEXT, r.room_number::TEXT)
                   AND lower(replace(coalesce(g.status, ''), '_', ' ')) = 'checked in')
        OR EXISTS (SELECT 1 FROM public.reservations x WHERE x.room_id = r.id AND x.status = 'Checked In')
      )
  );
$$;
REVOKE ALL ON FUNCTION public.room_has_checked_in_guest(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.room_has_checked_in_guest(TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.room_service_order_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF NEW.order_type = 'room-service' AND COALESCE(NEW.status, '') <> 'cancelled'
     AND (TG_OP = 'INSERT' OR NEW.room_number IS DISTINCT FROM OLD.room_number OR NEW.order_type IS DISTINCT FROM OLD.order_type)
     AND NOT public.room_has_checked_in_guest(NEW.room_number::TEXT) THEN
    RAISE EXCEPTION 'Room % has no checked-in guest. Charges can only be posted to rooms with a checked-in guest.', COALESCE(NEW.room_number::TEXT, '(none)')
      USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS restaurant_orders_room_guard ON public.restaurant_orders;
CREATE TRIGGER restaurant_orders_room_guard BEFORE INSERT OR UPDATE OF room_number, order_type ON public.restaurant_orders
  FOR EACH ROW EXECUTE FUNCTION public.room_service_order_guard();

CREATE OR REPLACE FUNCTION public.service_request_room_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE priced BOOLEAN;
BEGIN
  IF COALESCE(NEW.status, '') = 'Cancelled' THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND NEW.room IS NOT DISTINCT FROM OLD.room AND NEW.service_id IS NOT DISTINCT FROM OLD.service_id THEN RETURN NEW; END IF;
  SELECT COALESCE(s.price, 0) > 0 INTO priced FROM public.services s WHERE s.id = NEW.service_id;
  IF COALESCE(priced, false) AND NOT public.room_has_checked_in_guest(NEW.room) THEN
    RAISE EXCEPTION '% has no checked-in guest. A charged service can only be posted to a room with a checked-in guest.', NEW.room
      USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS service_requests_room_guard ON public.service_requests;
CREATE TRIGGER service_requests_room_guard BEFORE INSERT OR UPDATE OF room, service_id ON public.service_requests
  FOR EACH ROW EXECUTE FUNCTION public.service_request_room_guard();

NOTIFY pgrst, 'reload schema';

-- ===== 20261125_department_managers =====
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

-- ===== 20261126_end_of_day =====
-- Bar End of Day and waiter names.
--
--   * Every restaurant/bar order records WHO sold it: server_id (forced to the signed-in user for non-managers) and server_name.
--   * Business day = Ghana calendar day (Africa/Accra, UTC+0, no daylight saving). It closes at 12:00 AM.
--   * A waiter closes ONLY their own sales (close_my_day). Midnight is a hard cut: close_overdue_days() closes every earlier
--     day for everybody; it is run by pg_cron when available and also by the app whenever someone opens the bar.
--   * Orders still open at the cut (not served/paid) are flagged carried_over and stay editable; everything else on a closed
--     day is locked. Only a manager can reopen a day (reopen_day), and every close and reopen is written to day_close_log.
--   * A waiter who has closed cannot ring up new sales that day.

ALTER TABLE public.restaurant_orders
  ADD COLUMN IF NOT EXISTS server_name   TEXT,
  ADD COLUMN IF NOT EXISTS business_date DATE,
  ADD COLUMN IF NOT EXISTS carried_over  BOOLEAN NOT NULL DEFAULT false;

CREATE OR REPLACE FUNCTION public.app_business_date(ts timestamptz DEFAULT now()) RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (ts AT TIME ZONE 'Africa/Accra')::date $$;

UPDATE public.restaurant_orders SET business_date = public.app_business_date(created_at) WHERE business_date IS NULL;
UPDATE public.restaurant_orders o SET server_name = p.full_name
  FROM public.user_profiles p WHERE p.user_id = o.server_id AND o.server_name IS NULL;
CREATE INDEX IF NOT EXISTS restaurant_orders_day_server_idx ON public.restaurant_orders (business_date, server_id);

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.waiter_day_closes (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_date DATE NOT NULL,
  server_id     UUID NOT NULL,
  server_name   TEXT,
  close_type    TEXT NOT NULL CHECK (close_type IN ('manual', 'auto')),
  orders_count  INTEGER NOT NULL DEFAULT 0,
  gross_total   NUMERIC(12,2) NOT NULL DEFAULT 0,
  by_method     JSONB NOT NULL DEFAULT '{}'::jsonb,   -- {"cash": 120.00, "card": 40.00, "room_charge": 15.00}
  open_orders   INTEGER NOT NULL DEFAULT 0,           -- carried over to the next day
  open_amount   NUMERIC(12,2) NOT NULL DEFAULT 0,
  cash_counted  NUMERIC(12,2),                        -- what the waiter handed in (optional)
  over_short    NUMERIC(12,2),                        -- cash_counted - cash sales; negative = short
  closed_by     UUID,
  closed_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_date, server_id)
);

CREATE TABLE IF NOT EXISTS public.business_days (
  business_date DATE PRIMARY KEY,
  close_type    TEXT NOT NULL CHECK (close_type IN ('manual', 'auto')),
  closed_by     UUID,
  closed_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.day_close_log (
  id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  business_date DATE NOT NULL,
  server_id     UUID,                                  -- null = the whole business day
  action        TEXT NOT NULL CHECK (action IN ('close', 'auto_close', 'reopen')),
  reason        TEXT,
  actor         UUID,
  at            TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.waiter_day_closes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.business_days     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.day_close_log     ENABLE ROW LEVEL SECURITY;

-- Everything is written through the functions below; the app only reads.
DROP POLICY IF EXISTS waiter_closes_read ON public.waiter_day_closes;
CREATE POLICY waiter_closes_read ON public.waiter_day_closes FOR SELECT TO authenticated
  USING (server_id = auth.uid() OR public.app_is_manager() OR public.app_role() IN ('fb_manager', 'accountant'));
DROP POLICY IF EXISTS business_days_read ON public.business_days;
CREATE POLICY business_days_read ON public.business_days FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS close_log_read ON public.day_close_log;
CREATE POLICY close_log_read ON public.day_close_log FOR SELECT TO authenticated
  USING (public.app_is_manager() OR public.app_role() IN ('fb_manager', 'accountant'));
REVOKE INSERT, UPDATE, DELETE ON public.waiter_day_closes, public.business_days, public.day_close_log FROM anon, authenticated;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
-- An order is "open" while it still needs work: not finished, or finished but not yet paid (a room charge settles at checkout).
CREATE OR REPLACE FUNCTION public.order_is_open(status TEXT, payment_status TEXT, payment_method TEXT) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
  SELECT coalesce(status, '') NOT IN ('completed', 'cancelled')
      OR (coalesce(status, '') <> 'cancelled' AND coalesce(payment_status, 'unpaid') = 'unpaid' AND coalesce(payment_method, '') <> 'room_charge')
$$;

CREATE OR REPLACE FUNCTION public.day_is_closed(p_date date, p_server uuid DEFAULT NULL) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM public.business_days WHERE business_date = p_date)
      OR (p_server IS NOT NULL AND EXISTS (SELECT 1 FROM public.waiter_day_closes WHERE business_date = p_date AND server_id = p_server));
$$;

-- Totals for one waiter and day, as JSON. Open orders are listed apart and are not part of the sales total.
CREATE OR REPLACE FUNCTION public.waiter_day_totals(p_date date, p_server uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH o AS (
    SELECT * FROM public.restaurant_orders
    WHERE business_date = p_date AND server_id = p_server AND status <> 'cancelled'
  ), m AS (
    SELECT coalesce(nullif(payment_method, ''), 'unknown') AS method, sum(total_amount) AS amount
    FROM o WHERE NOT public.order_is_open(status, payment_status, payment_method) GROUP BY 1
  )
  SELECT jsonb_build_object(
    'orders_count', (SELECT count(*) FROM o WHERE NOT public.order_is_open(status, payment_status, payment_method)),
    'gross_total',  coalesce((SELECT sum(amount) FROM m), 0),
    'by_method',    coalesce((SELECT jsonb_object_agg(method, round(amount, 2)) FROM m), '{}'::jsonb),
    'open_orders',  (SELECT count(*) FROM o WHERE public.order_is_open(status, payment_status, payment_method)),
    'open_amount',  coalesce((SELECT sum(total_amount) FROM o WHERE public.order_is_open(status, payment_status, payment_method)), 0)
  );
$$;

CREATE OR REPLACE FUNCTION public.waiter_name_of(p_user uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(nullif(trim(p.full_name), ''), (SELECT email FROM auth.users u WHERE u.id = p_user)) FROM (SELECT p_user) x
  LEFT JOIN public.user_profiles p ON p.user_id = x.p_user;
$$;

-- ---------------------------------------------------------------------------
-- Orders: stamp the waiter and the business date; refuse sales after the waiter or the day has closed; lock closed sales
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.restaurant_orders_waiter() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- A waiter's sales are theirs: only managers may record a sale under someone else's name.
    IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN NEW.server_id := auth.uid();
    ELSE NEW.server_id := coalesce(NEW.server_id, auth.uid());
    END IF;
    NEW.business_date := public.app_business_date();
    IF NEW.server_id IS NOT NULL AND (NEW.server_name IS NULL OR trim(NEW.server_name) = '') THEN
      NEW.server_name := public.waiter_name_of(NEW.server_id);
    END IF;
    IF public.day_is_closed(NEW.business_date, NEW.server_id) THEN
      RAISE EXCEPTION 'Your day is closed - no new sales can be added for % until a manager reopens it', NEW.business_date USING ERRCODE = '22023';
    END IF;
    RETURN NEW;
  END IF;

  -- UPDATE: waiter, date and carry flag are not editable by hand
  NEW.server_id := OLD.server_id; NEW.server_name := OLD.server_name; NEW.business_date := OLD.business_date;
  IF coalesce(current_setting('app.eod_internal', true), '') <> '1' THEN NEW.carried_over := OLD.carried_over; END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.restaurant_orders_lock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  -- A room charge is settled at the guest's checkout, long after the day closed: that one change is always allowed.
  IF TG_OP = 'UPDATE' AND OLD.payment_method = 'room_charge' AND coalesce(OLD.payment_status, 'unpaid') = 'unpaid'
     AND NEW.total_amount IS NOT DISTINCT FROM OLD.total_amount AND NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;
  IF OLD.business_date IS NOT NULL AND public.day_is_closed(OLD.business_date, OLD.server_id)
     AND NOT public.order_is_open(OLD.status, OLD.payment_status, OLD.payment_method) THEN
    RAISE EXCEPTION 'This sale belongs to the closed day %. A manager must reopen the day first.', OLD.business_date USING ERRCODE = '22023';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

DROP TRIGGER IF EXISTS restaurant_orders_waiter_trg ON public.restaurant_orders;
CREATE TRIGGER restaurant_orders_waiter_trg BEFORE INSERT OR UPDATE ON public.restaurant_orders
  FOR EACH ROW EXECUTE FUNCTION public.restaurant_orders_waiter();
DROP TRIGGER IF EXISTS restaurant_orders_lock_trg ON public.restaurant_orders;
CREATE TRIGGER restaurant_orders_lock_trg BEFORE UPDATE OR DELETE ON public.restaurant_orders
  FOR EACH ROW EXECUTE FUNCTION public.restaurant_orders_lock();

CREATE OR REPLACE FUNCTION public.restaurant_order_items_lock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o public.restaurant_orders;
BEGIN
  SELECT * INTO o FROM public.restaurant_orders WHERE id = CASE WHEN TG_OP = 'DELETE' THEN OLD.order_id ELSE NEW.order_id END;
  IF FOUND AND o.business_date IS NOT NULL AND public.day_is_closed(o.business_date, o.server_id)
     AND NOT public.order_is_open(o.status, o.payment_status, o.payment_method) THEN
    RAISE EXCEPTION 'This sale belongs to the closed day %. A manager must reopen the day first.', o.business_date USING ERRCODE = '22023';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

DROP TRIGGER IF EXISTS restaurant_order_items_lock_trg ON public.restaurant_order_items;
CREATE TRIGGER restaurant_order_items_lock_trg BEFORE UPDATE OR DELETE ON public.restaurant_order_items
  FOR EACH ROW EXECUTE FUNCTION public.restaurant_order_items_lock();

-- ---------------------------------------------------------------------------
-- Closing
-- ---------------------------------------------------------------------------
-- Writes one waiter's close row, flags their open orders as carried over, logs it. Internal.
CREATE OR REPLACE FUNCTION public.waiter_close_internal(p_date date, p_server uuid, p_type text, p_actor uuid, p_cash_counted numeric)
RETURNS public.waiter_day_closes LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE t jsonb; cash numeric; r public.waiter_day_closes;
BEGIN
  t := public.waiter_day_totals(p_date, p_server);
  cash := coalesce((t -> 'by_method' ->> 'cash')::numeric, 0);
  INSERT INTO public.waiter_day_closes (business_date, server_id, server_name, close_type, orders_count, gross_total, by_method,
                                        open_orders, open_amount, cash_counted, over_short, closed_by)
  VALUES (p_date, p_server, public.waiter_name_of(p_server), p_type, (t ->> 'orders_count')::int, (t ->> 'gross_total')::numeric,
          t -> 'by_method', (t ->> 'open_orders')::int, (t ->> 'open_amount')::numeric, p_cash_counted,
          CASE WHEN p_cash_counted IS NULL THEN NULL ELSE round(p_cash_counted - cash, 2) END, p_actor)
  RETURNING * INTO r;
  -- Open orders are never locked, so they can be flagged after the close row exists.
  PERFORM set_config('app.eod_internal', '1', true);
  UPDATE public.restaurant_orders SET carried_over = true
   WHERE business_date = p_date AND server_id = p_server AND status <> 'cancelled'
     AND public.order_is_open(status, payment_status, payment_method);
  PERFORM set_config('app.eod_internal', '', true);
  INSERT INTO public.day_close_log (business_date, server_id, action, actor)
  VALUES (p_date, p_server, CASE WHEN p_type = 'auto' THEN 'auto_close' ELSE 'close' END, p_actor);
  RETURN r;
END $$;
REVOKE ALL ON FUNCTION public.waiter_close_internal(date, uuid, text, uuid, numeric) FROM PUBLIC, anon, authenticated;

-- Preview of the waiter's own day (managers may look at anyone's).
CREATE OR REPLACE FUNCTION public.my_day_summary(p_server uuid DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE sid uuid := coalesce(p_server, auth.uid()); d date := public.app_business_date();
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF sid <> auth.uid() AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'You can only see your own sales' USING ERRCODE = '42501';
  END IF;
  RETURN public.waiter_day_totals(d, sid) || jsonb_build_object(
    'business_date', d, 'server_id', sid, 'server_name', public.waiter_name_of(sid), 'closed', public.day_is_closed(d, sid));
END $$;

-- A waiter's own manual close. Cannot touch anybody else's sales.
CREATE OR REPLACE FUNCTION public.close_my_day(p_cash_counted numeric DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE d date := public.app_business_date(); r public.waiter_day_closes;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF p_cash_counted IS NOT NULL AND p_cash_counted < 0 THEN RAISE EXCEPTION 'Cash counted cannot be negative' USING ERRCODE = '22023'; END IF;
  IF public.day_is_closed(d, auth.uid()) THEN RAISE EXCEPTION 'Your day is already closed' USING ERRCODE = '22023'; END IF;
  r := public.waiter_close_internal(d, auth.uid(), 'manual', auth.uid(), p_cash_counted);
  RETURN to_jsonb(r);
END $$;

-- The midnight cut for one earlier day: closes every waiter who sold that day and had not closed, then the day itself.
CREATE OR REPLACE FUNCTION public.close_business_day(p_date date) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE s uuid; n integer := 0;
BEGIN
  IF p_date >= public.app_business_date() THEN RAISE EXCEPTION 'Only a finished day can be closed' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.business_days WHERE business_date = p_date) THEN RETURN 0; END IF;
  FOR s IN SELECT DISTINCT server_id FROM public.restaurant_orders
           WHERE business_date = p_date AND server_id IS NOT NULL
             AND NOT EXISTS (SELECT 1 FROM public.waiter_day_closes c WHERE c.business_date = p_date AND c.server_id = restaurant_orders.server_id)
  LOOP
    PERFORM public.waiter_close_internal(p_date, s, 'auto', NULL, NULL);
    n := n + 1;
  END LOOP;
  INSERT INTO public.business_days (business_date, close_type, closed_by) VALUES (p_date, 'auto', NULL) ON CONFLICT DO NOTHING;
  INSERT INTO public.day_close_log (business_date, server_id, action) VALUES (p_date, NULL, 'auto_close');
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.close_business_day(date) FROM PUBLIC, anon, authenticated;

-- Closes every finished day not closed yet, starting from the day this feature was installed. Safe for anyone to call:
-- it can only do what midnight does anyway. Run by pg_cron at 00:00 and by the app as a catch-up.
INSERT INTO public.hotel_settings (key, value) VALUES ('eod_start', to_jsonb(public.app_business_date()::text))
ON CONFLICT (key) DO NOTHING;

GRANT EXECUTE ON FUNCTION public.my_day_summary(uuid), public.close_my_day(numeric) TO authenticated;

-- Manager-only. Reopens one waiter's day (p_server given) or the whole business day (null), with a mandatory reason.
CREATE OR REPLACE FUNCTION public.reopen_day(p_date date, p_server uuid, p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can reopen a day' USING ERRCODE = '42501'; END IF;
  IF p_reason IS NULL OR length(trim(p_reason)) < 5 THEN RAISE EXCEPTION 'Give a reason for reopening' USING ERRCODE = '22023'; END IF;
  IF p_server IS NULL THEN
    DELETE FROM public.business_days WHERE business_date = p_date;
    DELETE FROM public.waiter_day_closes WHERE business_date = p_date;
  ELSE
    DELETE FROM public.waiter_day_closes WHERE business_date = p_date AND server_id = p_server;
    -- one waiter reopened: the day as a whole is open again too, or his sales would stay locked
    DELETE FROM public.business_days WHERE business_date = p_date;
  END IF;
  INSERT INTO public.day_close_log (business_date, server_id, action, reason, actor) VALUES (p_date, p_server, 'reopen', trim(p_reason), auth.uid());
END $$;
GRANT EXECUTE ON FUNCTION public.reopen_day(date, uuid, text) TO authenticated;

-- A reopened day stays open until a manager closes it again (close_day); the midnight sweep leaves it alone.
CREATE OR REPLACE FUNCTION public.close_overdue_days_guard(d date) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT NOT EXISTS (
    SELECT 1 FROM public.day_close_log r
    WHERE r.business_date = d AND r.action = 'reopen'
      AND NOT EXISTS (SELECT 1 FROM public.day_close_log c WHERE c.business_date = d AND c.server_id IS NULL AND c.action <> 'reopen' AND c.id > r.id));
$$;

CREATE OR REPLACE FUNCTION public.close_day(p_date date) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can close a past day' USING ERRCODE = '42501'; END IF;
  RETURN public.close_business_day(p_date);
END $$;
GRANT EXECUTE ON FUNCTION public.close_day(date) TO authenticated;

CREATE OR REPLACE FUNCTION public.close_overdue_days() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE start_d date; d date; n integer := 0;
BEGIN
  SELECT (value #>> '{}')::date INTO start_d FROM public.hotel_settings WHERE key = 'eod_start';
  start_d := coalesce(start_d, public.app_business_date());
  FOR d IN SELECT g::date FROM generate_series(start_d, public.app_business_date() - 1, interval '1 day') g
  LOOP
    IF NOT EXISTS (SELECT 1 FROM public.business_days WHERE business_date = d) AND public.close_overdue_days_guard(d) THEN
      PERFORM public.close_business_day(d);
      n := n + 1;
    END IF;
  END LOOP;
  RETURN n;
END $$;
GRANT EXECUTE ON FUNCTION public.close_overdue_days() TO authenticated;

-- Midnight, Ghana time (UTC+0 all year). Skipped quietly where pg_cron is not installed; the app's catch-up covers it.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('bar-end-of-day', '0 0 * * *', 'SELECT public.close_overdue_days()');
  END IF;
EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'pg_cron schedule skipped: %', SQLERRM;
END $$;

-- ===== 20261127_housekeeping_workflow =====
-- Housekeeping and maintenance workflow: staff do the work, the housekeeping manager signs it off.
--
--   * Tasks: staff move a task to 'Awaiting Check' when the work is done. Only the housekeeping manager (or a hotel manager
--     / admin) can set 'Completed' or take a task back out of it. Who submitted and who approved is recorded.
--   * Room cleaning: housekeepers can set a room to 'Dirty' or 'Awaiting Inspection' (new). 'Clean', 'Inspected' and
--     'Out of Service' are set by the housekeeping manager. A room waiting for inspection is not ready for check-in
--     (the existing check-in gates only accept Clean / Inspected).
--   * Maintenance tickets: staff open them and mark them 'In Progress'; only the housekeeping manager resolves or cancels.
--     Resolving puts the room back to Available but 'Awaiting Inspection', and only when no other ticket is still open on it.
--   * housekeeping_daily_report(date): the manager's end-of-day picture.

CREATE OR REPLACE FUNCTION public.app_is_housekeeping_authority() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator', 'manager', 'housekeeping_manager'), false);
$$;
GRANT EXECUTE ON FUNCTION public.app_is_housekeeping_authority() TO authenticated;

-- ---------------------------------------------------------------------------
-- Tasks
-- ---------------------------------------------------------------------------
DO $$
DECLARE c record;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint WHERE conrelid = 'public.tasks'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) ILIKE '%status%' LOOP
    EXECUTE format('ALTER TABLE public.tasks DROP CONSTRAINT %I', c.conname);
  END LOOP;
END $$;
ALTER TABLE public.tasks
  ADD CONSTRAINT tasks_status_check CHECK (status IN ('Pending', 'In Progress', 'Awaiting Check', 'Completed', 'Cancelled')),
  ADD COLUMN IF NOT EXISTS submitted_by UUID,
  ADD COLUMN IF NOT EXISTS submitted_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS completed_by UUID,
  ADD COLUMN IF NOT EXISTS completed_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.tasks_signoff_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE old_status text := CASE WHEN TG_OP = 'UPDATE' THEN OLD.status END;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_housekeeping_authority() THEN
    IF NEW.status = 'Completed' AND old_status IS DISTINCT FROM 'Completed' THEN
      RAISE EXCEPTION 'Only the housekeeping manager can mark a task Completed - send it for checking instead' USING ERRCODE = '42501';
    END IF;
    IF old_status = 'Completed' AND NEW.status <> 'Completed' THEN
      RAISE EXCEPTION 'Only the housekeeping manager can reopen a completed task' USING ERRCODE = '42501';
    END IF;
  END IF;
  IF NEW.status = 'Awaiting Check' AND old_status IS DISTINCT FROM 'Awaiting Check' THEN
    NEW.submitted_by := auth.uid(); NEW.submitted_at := now();
  END IF;
  IF NEW.status = 'Completed' AND old_status IS DISTINCT FROM 'Completed' THEN
    NEW.completed_by := auth.uid(); NEW.completed_at := now();
  ELSIF NEW.status <> 'Completed' THEN
    NEW.completed_by := NULL; NEW.completed_at := NULL;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS tasks_signoff_guard_trg ON public.tasks;
CREATE TRIGGER tasks_signoff_guard_trg BEFORE INSERT OR UPDATE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.tasks_signoff_guard();

-- ---------------------------------------------------------------------------
-- Room cleaning status
-- ---------------------------------------------------------------------------
ALTER TABLE public.rooms DROP CONSTRAINT IF EXISTS rooms_housekeeping_status_check;
ALTER TABLE public.rooms ADD CONSTRAINT rooms_housekeeping_status_check
  CHECK (housekeeping_status IN ('Clean', 'Dirty', 'Awaiting Inspection', 'Inspected', 'Out of Service'));

CREATE OR REPLACE FUNCTION public.rooms_housekeeping_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.housekeeping_status IS DISTINCT FROM OLD.housekeeping_status
     AND auth.uid() IS NOT NULL AND NOT public.app_is_housekeeping_authority()
     AND NEW.housekeeping_status NOT IN ('Dirty', 'Awaiting Inspection') THEN
    RAISE EXCEPTION 'Only the housekeeping manager can mark a room % - send it for inspection instead', NEW.housekeeping_status USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS rooms_housekeeping_guard_trg ON public.rooms;
CREATE TRIGGER rooms_housekeeping_guard_trg BEFORE UPDATE ON public.rooms
  FOR EACH ROW EXECUTE FUNCTION public.rooms_housekeeping_guard();

-- ---------------------------------------------------------------------------
-- Maintenance tickets
-- ---------------------------------------------------------------------------
ALTER TABLE public.maintenance_tickets
  ADD COLUMN IF NOT EXISTS resolved_by UUID,
  ADD COLUMN IF NOT EXISTS resolution_note TEXT;

CREATE OR REPLACE FUNCTION public.maintenance_signoff_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF auth.uid() IS NOT NULL AND NOT public.app_is_housekeeping_authority() AND NEW.status IN ('Resolved', 'Cancelled') THEN
      RAISE EXCEPTION 'A new ticket cannot start out resolved' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF auth.uid() IS NOT NULL AND NOT public.app_is_housekeeping_authority()
       AND (NEW.status IN ('Resolved', 'Cancelled') OR OLD.status IN ('Resolved', 'Cancelled')) THEN
      RAISE EXCEPTION 'Only the housekeeping manager can resolve, cancel or reopen a maintenance ticket' USING ERRCODE = '42501';
    END IF;
    IF NEW.status = 'Resolved' THEN
      NEW.resolved_at := coalesce(NEW.resolved_at, now()); NEW.resolved_by := auth.uid();
    ELSIF NEW.status NOT IN ('Resolved') THEN
      NEW.resolved_at := NULL; NEW.resolved_by := NULL;
    END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS maintenance_signoff_guard_trg ON public.maintenance_tickets;
CREATE TRIGGER maintenance_signoff_guard_trg BEFORE INSERT OR UPDATE ON public.maintenance_tickets
  FOR EACH ROW EXECUTE FUNCTION public.maintenance_signoff_guard();

-- When the last open ticket on a room is resolved or cancelled the room returns to Available, to be inspected before use.
CREATE OR REPLACE FUNCTION public.maintenance_release_room() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status IN ('Resolved', 'Cancelled') AND OLD.status NOT IN ('Resolved', 'Cancelled')
     AND NOT EXISTS (SELECT 1 FROM public.maintenance_tickets WHERE room_id = NEW.room_id AND status IN ('Open', 'In Progress') AND id <> NEW.id) THEN
    UPDATE public.rooms SET status = 'Available', housekeeping_status = 'Awaiting Inspection', updated_at = now()
     WHERE id = NEW.room_id AND status = 'Maintenance';
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS maintenance_release_room_trg ON public.maintenance_tickets;
CREATE TRIGGER maintenance_release_room_trg AFTER UPDATE OF status ON public.maintenance_tickets
  FOR EACH ROW EXECUTE FUNCTION public.maintenance_release_room();

-- ---------------------------------------------------------------------------
-- Daily report for the housekeeping manager
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.housekeeping_daily_report(p_date date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE d date := coalesce(p_date, (now() AT TIME ZONE 'Africa/Accra')::date);
BEGIN
  IF NOT public.app_is_housekeeping_authority() THEN RAISE EXCEPTION 'Only the housekeeping manager can see this report' USING ERRCODE = '42501'; END IF;
  RETURN jsonb_build_object(
    'date', d,
    'rooms_by_status', coalesce((SELECT jsonb_object_agg(s, n) FROM (SELECT coalesce(housekeeping_status, 'Clean') s, count(*) n FROM public.rooms GROUP BY 1) x), '{}'::jsonb),
    'rooms_in_maintenance', (SELECT count(*) FROM public.rooms WHERE status = 'Maintenance'),
    'tasks_completed', (SELECT count(*) FROM public.tasks WHERE (completed_at AT TIME ZONE 'Africa/Accra')::date = d),
    'tasks_awaiting_check', (SELECT count(*) FROM public.tasks WHERE status = 'Awaiting Check'),
    'tasks_open', (SELECT count(*) FROM public.tasks WHERE status IN ('Pending', 'In Progress')),
    'tickets_opened', (SELECT count(*) FROM public.maintenance_tickets WHERE (created_at AT TIME ZONE 'Africa/Accra')::date = d),
    'tickets_resolved', (SELECT count(*) FROM public.maintenance_tickets WHERE (resolved_at AT TIME ZONE 'Africa/Accra')::date = d),
    'tickets_open', (SELECT count(*) FROM public.maintenance_tickets WHERE status IN ('Open', 'In Progress')),
    'room_status_changes', (SELECT count(*) FROM public.housekeeping_log WHERE (created_at AT TIME ZONE 'Africa/Accra')::date = d)
  );
END $$;
GRANT EXECUTE ON FUNCTION public.housekeeping_daily_report(date) TO authenticated;

-- ===== 20261128_procurement_workflow =====
-- Procurement workflow: store requisition -> approval -> issue; goods received note with waybill; document checks before payment.
--
--   * Store requisition: any active staff member asks the store for items for their department's location. The department head
--     (F&B manager, housekeeping manager) or a hotel manager approves quantities; a different person with Inventory
--     access issues them from the Main Store, which moves the stock to the department's location. Nobody approves or issues
--     their own request.
--   * Goods received note (GRN): receiving goods now records the supplier's waybill / delivery note number, who delivered and the
--     receiver's name. (Waybill or delivery note is required.) GRNs stay immutable.
--   * Supplier invoices: before payment, finance must tick and reference the proforma invoice, the TAX invoice and the waybill.
--     pay_supplier_invoice() refuses until all three are checked.

-- ---------------------------------------------------------------------------
-- Store requisition
-- ---------------------------------------------------------------------------
ALTER TABLE public.inventory_requests
  ADD COLUMN IF NOT EXISTS req_no BIGINT GENERATED BY DEFAULT AS IDENTITY,
  ADD COLUMN IF NOT EXISTS deliver_to TEXT,
  ADD COLUMN IF NOT EXISTS decision_note TEXT,
  ADD COLUMN IF NOT EXISTS issued_by_name TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS inventory_requests_req_no_key ON public.inventory_requests (req_no);

-- Status moves only through the functions below (managers could previously edit it directly).
CREATE OR REPLACE FUNCTION public.requisition_status_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND current_setting('app.req_fn', true) IS DISTINCT FROM 'on'
     AND (NEW.status IS DISTINCT FROM OLD.status OR NEW.approved_by IS DISTINCT FROM OLD.approved_by OR NEW.fulfilled_by IS DISTINCT FROM OLD.fulfilled_by) THEN
    RAISE EXCEPTION 'Requisitions are approved and issued with the Approve and Issue buttons' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS requisition_status_guard_trg ON public.inventory_requests;
CREATE TRIGGER requisition_status_guard_trg BEFORE UPDATE ON public.inventory_requests
  FOR EACH ROW EXECUTE FUNCTION public.requisition_status_guard();

CREATE OR REPLACE FUNCTION public.submit_store_requisition(p_items JSONB, p_deliver_to TEXT, p_notes TEXT DEFAULT NULL) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rid UUID; line RECORD; who TEXT; dept TEXT;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Only active staff can raise a requisition' USING ERRCODE = '42501'; END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Add between 1 and 100 items' USING ERRCODE = '22023';
  END IF;
  IF p_deliver_to IS NULL OR char_length(btrim(p_deliver_to)) NOT BETWEEN 1 AND 100 OR lower(btrim(p_deliver_to)) = 'main store' THEN
    RAISE EXCEPTION 'Say which department location the items are for' USING ERRCODE = '22023';
  END IF;
  SELECT coalesce(nullif(btrim(full_name), ''), 'Staff'), coalesce(nullif(btrim(department), ''), btrim(p_deliver_to))
    INTO who, dept FROM public.user_profiles WHERE user_id = auth.uid();
  INSERT INTO public.inventory_requests (requested_by, requester_name, department, deliver_to, notes)
  VALUES (auth.uid(), who, dept, btrim(p_deliver_to), nullif(btrim(p_notes), '')) RETURNING id INTO rid;
  FOR line IN SELECT x.item_id, sum(x.quantity) AS quantity FROM jsonb_to_recordset(p_items) AS x(item_id UUID, quantity NUMERIC) GROUP BY x.item_id LOOP
    IF line.item_id IS NULL OR line.quantity IS NULL OR line.quantity NOT BETWEEN 0.01 AND 100000 OR line.quantity <> round(line.quantity, 2) THEN
      RAISE EXCEPTION 'Enter a valid quantity for each item' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.inventory_request_items (request_id, item_id, item_name, quantity_requested, unit_of_measure)
    SELECT rid, i.id, i.name, line.quantity, i.unit_of_measure FROM public.inventory_items i WHERE i.id = line.item_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'An inventory item was not found' USING ERRCODE = '22023'; END IF;
  END LOOP;
  RETURN rid;
END $$;
GRANT EXECUTE ON FUNCTION public.submit_store_requisition(JSONB, TEXT, TEXT) TO authenticated;

-- May this person approve requisitions for this department?
CREATE OR REPLACE FUNCTION public.can_approve_requisition(p_dept TEXT) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.app_is_manager()
      OR (public.app_role() = 'fb_manager' AND lower(coalesce(p_dept, '')) ~ '(food|beverage|f&b|bar|pub|restaurant|kitchen)')
      OR (public.app_role() = 'housekeeping_manager' AND lower(coalesce(p_dept, '')) ~ '(housekeeping|laundry|maintenance)');
$$;

-- p_lines: [{ "line_id": uuid, "quantity": n }]; omitted lines are approved as requested.
CREATE OR REPLACE FUNCTION public.decide_store_requisition(p_request UUID, p_reject BOOLEAN DEFAULT false, p_note TEXT DEFAULT NULL, p_lines JSONB DEFAULT NULL) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.inventory_requests; l RECORD; q NUMERIC;
BEGIN
  SELECT * INTO r FROM public.inventory_requests WHERE id = p_request FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Requisition not found'; END IF;
  IF NOT public.can_approve_requisition(coalesce(r.deliver_to, r.department)) AND NOT public.can_approve_requisition(r.department) THEN
    RAISE EXCEPTION 'Only the department head or a manager can approve this requisition' USING ERRCODE = '42501';
  END IF;
  IF r.requested_by = auth.uid() THEN RAISE EXCEPTION 'You cannot approve your own requisition' USING ERRCODE = '42501'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'This requisition is already %', r.status USING ERRCODE = '22023'; END IF;
  IF p_reject AND char_length(btrim(coalesce(p_note, ''))) < 3 THEN RAISE EXCEPTION 'Say why it is rejected' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.req_fn', 'on', true);
  IF NOT p_reject THEN
    FOR l IN SELECT * FROM public.inventory_request_items WHERE request_id = p_request LOOP
      q := coalesce((SELECT (x ->> 'quantity')::NUMERIC FROM jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) x WHERE (x ->> 'line_id')::UUID = l.id), l.quantity_requested);
      IF q < 0 OR q > l.quantity_requested OR q <> round(q, 2) THEN RAISE EXCEPTION 'Approved quantity must be between 0 and what was requested' USING ERRCODE = '22023'; END IF;
      UPDATE public.inventory_request_items SET quantity_approved = q WHERE id = l.id;
    END LOOP;
    IF NOT EXISTS (SELECT 1 FROM public.inventory_request_items WHERE request_id = p_request AND quantity_approved > 0) THEN
      RAISE EXCEPTION 'Approve at least one item, or reject the requisition' USING ERRCODE = '22023';
    END IF;
  END IF;
  UPDATE public.inventory_requests
     SET status = CASE WHEN p_reject THEN 'rejected' ELSE 'approved' END, approved_by = auth.uid(), approved_at = now(), decision_note = nullif(btrim(p_note), '')
   WHERE id = p_request;
  PERFORM set_config('app.req_fn', 'off', true);
END $$;
GRANT EXECUTE ON FUNCTION public.decide_store_requisition(UUID, BOOLEAN, TEXT, JSONB) TO authenticated;

-- The store releases the approved quantities to the department location. p_lines: [{ "line_id": uuid, "quantity": n }] for a partial issue.
CREATE OR REPLACE FUNCTION public.issue_store_requisition(p_request UUID, p_lines JSONB DEFAULT NULL) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.inventory_requests; l RECORD; q NUMERIC; remaining NUMERIC; open_lines INT; target TEXT;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT (public.app_is_manager() OR coalesce(public.app_page_allows('inventory', 'create'), false)) THEN
    RAISE EXCEPTION 'Only the store can issue items' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO r FROM public.inventory_requests WHERE id = p_request FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Requisition not found'; END IF;
  IF r.status <> 'approved' THEN RAISE EXCEPTION 'Only an approved requisition can be issued (this one is %)', r.status USING ERRCODE = '22023'; END IF;
  IF r.requested_by = auth.uid() THEN RAISE EXCEPTION 'You cannot issue your own requisition' USING ERRCODE = '42501'; END IF;
  target := coalesce(r.deliver_to, r.department);
  PERFORM set_config('app.req_fn', 'on', true);
  FOR l IN SELECT * FROM public.inventory_request_items WHERE request_id = p_request AND coalesce(quantity_approved, 0) > 0 ORDER BY id LOOP
    remaining := l.quantity_approved - coalesce(l.quantity_fulfilled, 0);
    q := coalesce((SELECT (x ->> 'quantity')::NUMERIC FROM jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) x WHERE (x ->> 'line_id')::UUID = l.id),
                  CASE WHEN p_lines IS NULL THEN remaining ELSE 0 END);
    IF q < 0 OR q > remaining OR q <> round(q, 2) THEN RAISE EXCEPTION 'Only % more can be issued for %', remaining, l.item_name USING ERRCODE = '22023'; END IF;
    IF q = 0 THEN CONTINUE; END IF;
    PERFORM public.transfer_inventory_stock(l.item_id, q, 'Main Store', target, 'Requisition REQ-' || r.req_no);
    UPDATE public.inventory_request_items SET quantity_fulfilled = coalesce(quantity_fulfilled, 0) + q WHERE id = l.id;
  END LOOP;
  SELECT count(*) INTO open_lines FROM public.inventory_request_items WHERE request_id = p_request AND coalesce(quantity_approved, 0) > coalesce(quantity_fulfilled, 0);
  UPDATE public.inventory_requests
     SET status = CASE WHEN open_lines = 0 THEN 'fulfilled' ELSE 'approved' END,
         fulfilled_by = auth.uid(), fulfilled_at = now(), issued_by_name = public.waiter_name_of(auth.uid())
   WHERE id = p_request;
  PERFORM set_config('app.req_fn', 'off', true);
END $$;
GRANT EXECUTE ON FUNCTION public.issue_store_requisition(UUID, JSONB) TO authenticated;

-- ---------------------------------------------------------------------------
-- Goods received note: waybill, delivery details, receiver's name
-- ---------------------------------------------------------------------------
ALTER TABLE public.goods_receipts
  ADD COLUMN IF NOT EXISTS waybill_no TEXT,
  ADD COLUMN IF NOT EXISTS delivery_note_no TEXT,
  ADD COLUMN IF NOT EXISTS delivered_by TEXT,
  ADD COLUMN IF NOT EXISTS received_by_name TEXT;

DROP FUNCTION IF EXISTS public.receive_goods(UUID, JSONB, TEXT);
CREATE OR REPLACE FUNCTION public.receive_goods(
  p_po UUID, p_items JSONB, p_note TEXT DEFAULT NULL, p_waybill_no TEXT DEFAULT NULL, p_delivery_note_no TEXT DEFAULT NULL, p_delivered_by TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  po public.inventory_purchase_orders%ROWTYPE;
  line public.inventory_purchase_order_items%ROWTYPE;
  new_receipt_id UUID;
  receipt_line_id BIGINT;
  line_input RECORD;
  received NUMERIC;
  grn BIGINT;
  complete BOOLEAN;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can receive goods' USING ERRCODE = '42501';
  END IF;
  IF char_length(btrim(coalesce(p_waybill_no, ''))) < 2 AND char_length(btrim(coalesce(p_delivery_note_no, ''))) < 2 THEN
    RAISE EXCEPTION 'Enter the supplier''s waybill or delivery note number from the delivery' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('approved', 'ordered') OR po.created_by IS NULL
     OR po.approved_by IS NULL OR po.approved_at IS NULL OR po.approved_by = po.created_by THEN
    RAISE EXCEPTION 'Goods can only be received against a separately approved order' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.goods_receipts (purchase_order_id, received_by, note, waybill_no, delivery_note_no, delivered_by, received_by_name)
  VALUES (p_po, auth.uid(), p_note, nullif(btrim(p_waybill_no), ''), nullif(btrim(p_delivery_note_no), ''), nullif(btrim(p_delivered_by), ''), public.waiter_name_of(auth.uid()))
  RETURNING id, grn_no INTO new_receipt_id, grn;
  FOR line_input IN
    SELECT parsed.* FROM jsonb_to_recordset(p_items) AS parsed(po_item_id UUID, quantity NUMERIC)
    JOIN public.inventory_purchase_order_items AS item ON item.id = parsed.po_item_id AND item.purchase_order_id = p_po
    ORDER BY item.item_id, item.id
  LOOP
    IF line_input.quantity IS NULL OR line_input.quantity <= 0 OR line_input.quantity >= 'Infinity'::NUMERIC
       OR line_input.quantity <> ROUND(line_input.quantity, 2) THEN
      RAISE EXCEPTION 'Received quantities must be positive with at most two decimal places' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO STRICT line FROM public.inventory_purchase_order_items WHERE id = line_input.po_item_id FOR UPDATE;
    received := COALESCE(line.received_quantity, 0) + line_input.quantity;
    IF received > line.quantity THEN
      RAISE EXCEPTION 'Only % more can be received on this line', line.quantity - COALESCE(line.received_quantity, 0) USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.goods_receipt_items (receipt_id, po_item_id, quantity)
    VALUES (new_receipt_id, line.id, line_input.quantity) RETURNING id INTO receipt_line_id;
    UPDATE public.inventory_purchase_order_items SET received_quantity = received, updated_at = now() WHERE id = line.id;
    INSERT INTO public.inventory_transactions
      (item_id, transaction_type, quantity, reference_number, notes, department_name, goods_receipt_item_id)
    VALUES (line.item_id, 'purchase', line_input.quantity, 'GRN-' || grn, COALESCE(p_note, 'Goods received'), 'Main Store', receipt_line_id);
  END LOOP;

  IF (SELECT count(*) FROM public.goods_receipt_items AS item WHERE item.receipt_id = new_receipt_id) <> jsonb_array_length(p_items) THEN
    RAISE EXCEPTION 'Every received line must belong to the order' USING ERRCODE = '22023';
  END IF;

  SELECT NOT EXISTS (
    SELECT 1 FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po AND COALESCE(received_quantity, 0) < quantity
  ) INTO complete;
  UPDATE public.inventory_purchase_orders
    SET status = CASE WHEN complete THEN 'received' ELSE 'ordered' END,
        actual_delivery_date = CASE WHEN complete THEN now() ELSE actual_delivery_date END, updated_at = now()
    WHERE id = p_po;
  RETURN new_receipt_id;
END $$;
REVOKE ALL ON FUNCTION public.receive_goods(UUID, JSONB, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.receive_goods(UUID, JSONB, TEXT, TEXT, TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Supplier invoice document checks before payment
-- ---------------------------------------------------------------------------
ALTER TABLE public.supplier_invoices
  ADD COLUMN IF NOT EXISTS proforma_checked BOOLEAN NOT NULL DEFAULT false, ADD COLUMN IF NOT EXISTS proforma_ref TEXT,
  ADD COLUMN IF NOT EXISTS tax_invoice_checked BOOLEAN NOT NULL DEFAULT false, ADD COLUMN IF NOT EXISTS tax_invoice_ref TEXT,
  ADD COLUMN IF NOT EXISTS waybill_checked BOOLEAN NOT NULL DEFAULT false, ADD COLUMN IF NOT EXISTS waybill_ref TEXT,
  ADD COLUMN IF NOT EXISTS docs_checked_by UUID, ADD COLUMN IF NOT EXISTS docs_checked_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.set_invoice_documents(
  p_invoice UUID, p_proforma BOOLEAN, p_proforma_ref TEXT, p_tax_invoice BOOLEAN, p_tax_invoice_ref TEXT, p_waybill BOOLEAN, p_waybill_ref TEXT
) RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE inv public.supplier_invoices; warn JSONB := '[]'::jsonb;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can check supplier documents' USING ERRCODE = '42501'; END IF;
  SELECT * INTO inv FROM public.supplier_invoices WHERE id = p_invoice FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status IN ('paid', 'rejected') THEN RAISE EXCEPTION 'This invoice is already %', inv.status USING ERRCODE = '22023'; END IF;
  IF (p_proforma AND char_length(btrim(coalesce(p_proforma_ref, ''))) < 2)
     OR (p_tax_invoice AND char_length(btrim(coalesce(p_tax_invoice_ref, ''))) < 2)
     OR (p_waybill AND char_length(btrim(coalesce(p_waybill_ref, ''))) < 2) THEN
    RAISE EXCEPTION 'Give the reference number of each document you tick' USING ERRCODE = '22023';
  END IF;
  IF p_waybill AND inv.purchase_order_id IS NOT NULL
     AND EXISTS (SELECT 1 FROM public.goods_receipts g WHERE g.purchase_order_id = inv.purchase_order_id AND g.waybill_no IS NOT NULL)
     AND NOT EXISTS (SELECT 1 FROM public.goods_receipts g WHERE g.purchase_order_id = inv.purchase_order_id AND lower(btrim(g.waybill_no)) = lower(btrim(p_waybill_ref))) THEN
    warn := warn || jsonb_build_array('This waybill number is not the one recorded when the goods were received');
  END IF;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices SET
    proforma_checked = coalesce(p_proforma, false), proforma_ref = CASE WHEN p_proforma THEN btrim(p_proforma_ref) END,
    tax_invoice_checked = coalesce(p_tax_invoice, false), tax_invoice_ref = CASE WHEN p_tax_invoice THEN btrim(p_tax_invoice_ref) END,
    waybill_checked = coalesce(p_waybill, false), waybill_ref = CASE WHEN p_waybill THEN btrim(p_waybill_ref) END,
    docs_checked_by = auth.uid(), docs_checked_at = now()
  WHERE id = p_invoice;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  RETURN jsonb_build_object('complete', coalesce(p_proforma, false) AND coalesce(p_tax_invoice, false) AND coalesce(p_waybill, false), 'warnings', warn);
END $$;
GRANT EXECUTE ON FUNCTION public.set_invoice_documents(UUID, BOOLEAN, TEXT, BOOLEAN, TEXT, BOOLEAN, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.pay_supplier_invoice(p_invoice UUID, p_method TEXT, p_reference TEXT DEFAULT NULL) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE inv RECORD;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can record supplier payments' USING ERRCODE = '42501'; END IF;
  IF p_method NOT IN ('cash', 'mobile_money', 'bank') THEN RAISE EXCEPTION 'Pay by cash, mobile money or bank' USING ERRCODE = '22023'; END IF;
  IF p_method <> 'cash' AND char_length(btrim(COALESCE(p_reference, ''))) < 3 THEN RAISE EXCEPTION 'A payment reference is required' USING ERRCODE = '22023'; END IF;
  SELECT * INTO inv FROM public.supplier_invoices WHERE id = p_invoice FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status <> 'approved' THEN RAISE EXCEPTION 'Only approved invoices can be paid (this one is %)', inv.status USING ERRCODE = '22023'; END IF;
  IF NOT (inv.proforma_checked AND inv.tax_invoice_checked AND inv.waybill_checked) THEN
    RAISE EXCEPTION 'Before paying, check the proforma invoice, the tax invoice and the waybill' USING ERRCODE = '22023';
  END IF;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices SET status = 'paid', paid_by = auth.uid(), paid_at = now(), paid_method = p_method, paid_reference = p_reference WHERE id = p_invoice;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  PERFORM public.gl_post(current_date, 'Payment of supplier invoice ' || inv.invoice_no, 'supplier_invoices', inv.id::TEXT,
    jsonb_build_array(jsonb_build_object('code', '2000', 'debit', inv.total), jsonb_build_object('code', public.method_account(p_method), 'credit', inv.total)), 'pay');
END $$;
GRANT EXECUTE ON FUNCTION public.pay_supplier_invoice(UUID, TEXT, TEXT) TO authenticated;

-- ===== 20261129_finance_reports =====
-- Finance reports: the revenue report (with room statistics) and the over-and-short report.
--
--   * revenue_report(from, to): net revenue per department from the ledger, the taxes and levies collected (each on its own
--     line, ready to pay over), gross takings, receipts by method and department, room statistics (nights sold, occupancy,
--     average daily rate, RevPAR) and the cash over/short for the period.
--   * over_short_report(from, to): every difference found, in one list - formal cash-ups (booked to 6090 Cash over and short),
--     the amounts waiters declared at bar End of Day (information; not booked) and stock count differences valued at cost.
-- Both are for finance staff only (accountant, manager, admin).

CREATE OR REPLACE FUNCTION public.over_short_report(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE rows_json JSONB;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can see this report' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range' USING ERRCODE = '22023'; END IF;
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.business_date DESC, r.person_name), '[]'::jsonb) INTO rows_json FROM (
    SELECT 'cash_up'::TEXT AS source, c.business_date, c.cashier AS person_id, coalesce(p.full_name, 'Unknown') AS person_name,
           c.department AS area, c.expected_cash + c.expected_momo + c.expected_card AS expected, c.counted_cash + c.counted_momo + c.counted_card AS counted,
           c.variance AS difference, true AS booked, c.shift AS detail
      FROM public.cash_ups c LEFT JOIN public.user_profiles p ON p.user_id = c.cashier
     WHERE c.business_date BETWEEN p_from AND p_to
    UNION ALL
    SELECT 'bar_close', w.business_date, w.server_id, coalesce(w.server_name, 'Unknown'), 'bar',
           coalesce((w.by_method ->> 'cash')::NUMERIC, 0), w.cash_counted, w.over_short, false, 'cash declared at End of Day'
      FROM public.waiter_day_closes w
     WHERE w.business_date BETWEEN p_from AND p_to AND w.over_short IS NOT NULL
    UNION ALL
    SELECT 'stock_count', (s.counted_at AT TIME ZONE 'Africa/Accra')::DATE, s.counted_by, coalesce(p.full_name, 'Unknown'), 'stock',
           round(s.expected * coalesce(i.unit_cost, 0), 2), round(s.counted * coalesce(i.unit_cost, 0), 2), round(s.difference * coalesce(i.unit_cost, 0), 2), false,
           i.name || ': counted ' || s.counted || ', books ' || s.expected
      FROM public.stock_counts s JOIN public.inventory_items i ON i.id = s.item_id LEFT JOIN public.user_profiles p ON p.user_id = s.counted_by
     WHERE (s.counted_at AT TIME ZONE 'Africa/Accra')::DATE BETWEEN p_from AND p_to AND s.difference <> 0
  ) r WHERE r.difference <> 0;
  RETURN jsonb_build_object('from', p_from, 'to', p_to, 'rows', rows_json,
    'cash_up_total', coalesce((SELECT sum((x ->> 'difference')::NUMERIC) FROM jsonb_array_elements(rows_json) x WHERE x ->> 'source' = 'cash_up'), 0),
    'bar_close_total', coalesce((SELECT sum((x ->> 'difference')::NUMERIC) FROM jsonb_array_elements(rows_json) x WHERE x ->> 'source' = 'bar_close'), 0),
    'stock_total', coalesce((SELECT sum((x ->> 'difference')::NUMERIC) FROM jsonb_array_elements(rows_json) x WHERE x ->> 'source' = 'stock_count'), 0));
END $$;
GRANT EXECUTE ON FUNCTION public.over_short_report(DATE, DATE) TO authenticated;

CREATE OR REPLACE FUNCTION public.revenue_report(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  depts JSONB; taxes JSONB; by_method JSONB; matrix JSONB; net NUMERIC; tax_total NUMERIC;
  room_count INT; day_count INT; n_sold NUMERIC; rooms_net NUMERIC; cash_over_short NUMERIC; bar_declared NUMERIC;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can see this report' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range' USING ERRCODE = '22023'; END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'net', amt) ORDER BY code), '[]'::jsonb), coalesce(sum(amt), 0) INTO depts, net
  FROM (SELECT a.code, a.name, coalesce(sum(l.credit - l.debit), 0) AS amt
          FROM public.gl_accounts a
          LEFT JOIN public.gl_lines l ON l.account_id = a.id
          LEFT JOIN public.gl_journals j ON j.id = l.journal_id AND j.entry_date BETWEEN p_from AND p_to
         WHERE a.type = 'revenue' AND (l.id IS NULL OR j.id IS NOT NULL) GROUP BY a.code, a.name) q;

  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'amount', amt) ORDER BY code), '[]'::jsonb), coalesce(sum(amt), 0) INTO taxes, tax_total
  FROM (SELECT a.code, a.name, coalesce(sum(l.credit), 0) AS amt
          FROM public.gl_accounts a
          LEFT JOIN public.gl_lines l ON l.account_id = a.id
          LEFT JOIN public.gl_journals j ON j.id = l.journal_id AND j.entry_date BETWEEN p_from AND p_to
         WHERE a.code BETWEEN '2110' AND '2149' AND (l.id IS NULL OR j.id IS NOT NULL) GROUP BY a.code, a.name) q;

  SELECT coalesce(jsonb_object_agg(method, amt), '{}'::jsonb) INTO by_method
    FROM (SELECT method, sum(amount) AS amt FROM public.payments WHERE business_date BETWEEN p_from AND p_to AND department <> 'deposit' GROUP BY method) q;
  SELECT coalesce(jsonb_agg(jsonb_build_object('department', department, 'method', method, 'amount', amt) ORDER BY department, method), '[]'::jsonb) INTO matrix
    FROM (SELECT department, method, sum(amount) AS amt FROM public.payments WHERE business_date BETWEEN p_from AND p_to GROUP BY department, method) q;

  SELECT count(*) INTO room_count FROM public.rooms;
  day_count := (p_to - p_from) + 1;
  SELECT coalesce(sum(cs.nights), 0) INTO n_sold FROM public.checkout_settlements cs
   WHERE (cs.check_out_date AT TIME ZONE 'Africa/Accra')::DATE BETWEEN p_from AND p_to;
  SELECT coalesce(sum(l.credit - l.debit), 0) INTO rooms_net
    FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id
   WHERE a.code = '4000' AND j.entry_date BETWEEN p_from AND p_to;

  SELECT coalesce(sum(cash_variance), 0) INTO cash_over_short FROM public.cash_ups WHERE business_date BETWEEN p_from AND p_to;
  SELECT coalesce(sum(over_short), 0) INTO bar_declared FROM public.waiter_day_closes WHERE business_date BETWEEN p_from AND p_to;

  RETURN jsonb_build_object(
    'from', p_from, 'to', p_to, 'days', day_count,
    'departments', depts, 'net_revenue', net, 'taxes', taxes, 'tax_total', tax_total, 'gross_revenue', net + tax_total,
    'receipts_by_method', by_method, 'receipts_matrix', matrix,
    'cash_over_short', cash_over_short, 'bar_declared_over_short', bar_declared,
    'rooms', jsonb_build_object(
      'room_count', room_count, 'room_nights_available', room_count * day_count, 'room_nights_sold', n_sold, 'rooms_net_revenue', rooms_net,
      'occupancy_pct', CASE WHEN room_count * day_count > 0 THEN round(100 * n_sold / (room_count * day_count), 1) END,
      'adr', CASE WHEN n_sold > 0 THEN round(rooms_net / n_sold, 2) END,
      'revpar', CASE WHEN room_count * day_count > 0 THEN round(rooms_net / (room_count * day_count), 2) END));
END $$;
GRANT EXECUTE ON FUNCTION public.revenue_report(DATE, DATE) TO authenticated;

-- ===== 20261130_kitchen =====
-- =====================================================================================
-- Kitchen page and End of Day split by waiter for the bar and the kitchen.
--   * Each menu item has a station: 'bar' (served at once, as before) or 'kitchen' (goes to the kitchen queue).
--   * A kitchen item moves pending -> preparing -> ready -> delivered. Kitchen staff cook it (preparing, ready); the waiter who
--     took the order (or kitchen staff or a manager) marks it delivered. Status can only change through kitchen_advance().
--   * kitchen_queue(): the open tickets, with the waiter's name.
--   * waiter_day_totals / waiter_day_closes now split each waiter's sales into bar and kitchen and count kitchen items not yet served,
--     so the close shows both departments per waiter.
--   * kitchen_day_report(date): per waiter and per cook (items, value, minutes to prepare, unserved).
-- Safe to run more than once. Needs 20261126 (End of Day).
-- =====================================================================================

ALTER TABLE public.restaurant_menu_items ADD COLUMN IF NOT EXISTS station TEXT NOT NULL DEFAULT 'bar';
DO $$ BEGIN
  ALTER TABLE public.restaurant_menu_items ADD CONSTRAINT restaurant_menu_items_station_check CHECK (station IN ('bar', 'kitchen'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

ALTER TABLE public.restaurant_order_items
  ADD COLUMN IF NOT EXISTS started_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS ready_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS served_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS prepared_by UUID,
  ADD COLUMN IF NOT EXISTS prepared_by_name TEXT,
  ADD COLUMN IF NOT EXISTS served_by UUID;

ALTER TABLE public.waiter_day_closes
  ADD COLUMN IF NOT EXISTS bar_total NUMERIC(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS kitchen_total NUMERIC(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS kitchen_unserved INTEGER NOT NULL DEFAULT 0;

-- Who counts as kitchen staff: chefs and cooks, the F&B manager, the hotel's managers, or anyone in the Kitchen department.
CREATE OR REPLACE FUNCTION public.app_is_kitchen_staff() RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.app_is_manager()
      OR coalesce(public.app_role(), '') IN ('fb_manager', 'chef', 'cook', 'kitchen', 'kitchen_staff')
      OR coalesce(public.app_dept_key(), '') = 'kitchen';
$$;
GRANT EXECUTE ON FUNCTION public.app_is_kitchen_staff() TO authenticated;

-- A new order line: kitchen items wait in the queue; everything else is served at once.
CREATE OR REPLACE FUNCTION public.order_item_station() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE st TEXT;
BEGIN
  SELECT station INTO st FROM public.restaurant_menu_items WHERE id = NEW.menu_item_id;
  IF coalesce(st, 'bar') = 'kitchen' THEN
    NEW.status := 'pending'; NEW.started_at := NULL; NEW.ready_at := NULL; NEW.served_at := NULL;
  ELSE
    NEW.status := 'delivered'; NEW.served_at := now();
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS order_item_station_trg ON public.restaurant_order_items;
CREATE TRIGGER order_item_station_trg BEFORE INSERT ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.order_item_station();

-- Kitchen progress can only be written by kitchen_advance(). (Other changes to a line, e.g. quantity, are unaffected.)
CREATE OR REPLACE FUNCTION public.order_item_status_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user IN ('anon', 'authenticated') AND coalesce(current_setting('app.kitchen_fn', true), '') <> '1'
     AND (NEW.status IS DISTINCT FROM OLD.status OR NEW.started_at IS DISTINCT FROM OLD.started_at OR NEW.ready_at IS DISTINCT FROM OLD.ready_at
          OR NEW.served_at IS DISTINCT FROM OLD.served_at OR NEW.prepared_by IS DISTINCT FROM OLD.prepared_by OR NEW.served_by IS DISTINCT FROM OLD.served_by) THEN
    RAISE EXCEPTION 'Kitchen status is changed from the Kitchen page' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS order_item_status_guard_trg ON public.restaurant_order_items;
CREATE TRIGGER order_item_status_guard_trg BEFORE UPDATE ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.order_item_status_guard();

-- Closed sales stay locked, but the kitchen can still finish and serve a ticket that was sold before the waiter closed.
CREATE OR REPLACE FUNCTION public.restaurant_order_items_lock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o public.restaurant_orders;
BEGIN
  IF TG_OP = 'UPDATE' AND coalesce(current_setting('app.kitchen_fn', true), '') = '1' THEN RETURN NEW; END IF;
  SELECT * INTO o FROM public.restaurant_orders WHERE id = CASE WHEN TG_OP = 'DELETE' THEN OLD.order_id ELSE NEW.order_id END;
  IF FOUND AND o.business_date IS NOT NULL AND public.day_is_closed(o.business_date, o.server_id)
     AND NOT public.order_is_open(o.status, o.payment_status, o.payment_method) THEN
    RAISE EXCEPTION 'This sale belongs to the closed day %. A manager must reopen the day first.', o.business_date USING ERRCODE = '22023';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

-- The open tickets (not yet served), oldest first.
CREATE OR REPLACE FUNCTION public.kitchen_queue() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_page_allows('bar', 'view') THEN RAISE EXCEPTION 'No access to the kitchen' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'item_id', i.id, 'order_id', o.id, 'order_ref', upper(left(o.id::text, 8)), 'name', mi.name, 'quantity', i.quantity,
      'note', nullif(concat_ws(' / ', i.special_instructions, o.special_instructions), ''),
      'status', i.status, 'waiter_id', o.server_id, 'waiter_name', coalesce(o.server_name, public.waiter_name_of(o.server_id)),
      'room_number', o.room_number, 'order_type', o.order_type, 'ordered_at', i.created_at, 'started_at', i.started_at, 'ready_at', i.ready_at,
      'prepared_by_name', i.prepared_by_name, 'minutes_waiting', round(extract(epoch FROM now() - i.created_at) / 60)
    ) ORDER BY i.created_at)
    FROM public.restaurant_order_items i
    JOIN public.restaurant_orders o ON o.id = i.order_id
    JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
    WHERE mi.station = 'kitchen' AND i.status IN ('pending', 'preparing', 'ready') AND o.status <> 'cancelled'
      AND i.created_at > now() - interval '2 days'), '[]'::jsonb);
END $$;

-- pending -> preparing -> ready (kitchen staff); ready -> delivered (the waiter who took the order, or kitchen staff).
CREATE OR REPLACE FUNCTION public.kitchen_advance(p_item uuid, p_status text) RETURNS public.restaurant_order_items
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE i public.restaurant_order_items; o public.restaurant_orders; st TEXT; me uuid := auth.uid();
BEGIN
  IF me IS NULL OR NOT public.app_page_allows('bar', 'view') THEN RAISE EXCEPTION 'No access to the kitchen' USING ERRCODE = '42501'; END IF;
  SELECT * INTO i FROM public.restaurant_order_items WHERE id = p_item FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO o FROM public.restaurant_orders WHERE id = i.order_id;
  SELECT station INTO st FROM public.restaurant_menu_items WHERE id = i.menu_item_id;
  IF st <> 'kitchen' THEN RAISE EXCEPTION 'This is not a kitchen item' USING ERRCODE = '22023'; END IF;
  IF NOT ((i.status = 'pending' AND p_status = 'preparing') OR (i.status = 'preparing' AND p_status = 'ready') OR (i.status = 'ready' AND p_status = 'delivered')) THEN
    RAISE EXCEPTION 'A ticket cannot go from % to %', i.status, p_status USING ERRCODE = '22023';
  END IF;
  IF p_status IN ('preparing', 'ready') AND NOT public.app_is_kitchen_staff() THEN
    RAISE EXCEPTION 'Only kitchen staff prepare food' USING ERRCODE = '42501';
  END IF;
  IF p_status = 'delivered' AND NOT (public.app_is_kitchen_staff() OR o.server_id = me) THEN
    RAISE EXCEPTION 'Only the waiter who took the order or kitchen staff can mark it delivered' USING ERRCODE = '42501';
  END IF;
  PERFORM set_config('app.kitchen_fn', '1', true);
  UPDATE public.restaurant_order_items SET
    status = p_status,
    started_at = CASE WHEN p_status = 'preparing' THEN now() ELSE started_at END,
    prepared_by = CASE WHEN p_status = 'preparing' THEN me ELSE prepared_by END,
    prepared_by_name = CASE WHEN p_status = 'preparing' THEN public.waiter_name_of(me) ELSE prepared_by_name END,
    ready_at = CASE WHEN p_status = 'ready' THEN now() ELSE ready_at END,
    served_at = CASE WHEN p_status = 'delivered' THEN now() ELSE served_at END,
    served_by = CASE WHEN p_status = 'delivered' THEN me ELSE served_by END
  WHERE id = p_item RETURNING * INTO i;
  PERFORM set_config('app.kitchen_fn', '', true);
  RETURN i;
END $$;
GRANT EXECUTE ON FUNCTION public.kitchen_queue(), public.kitchen_advance(uuid, text) TO authenticated;

-- ---------------------------------------------------------------------------
-- End of Day: bar and kitchen figures for each waiter
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.waiter_day_totals(p_date date, p_server uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH o AS (
    SELECT * FROM public.restaurant_orders
    WHERE business_date = p_date AND server_id = p_server AND status <> 'cancelled'
  ), m AS (
    SELECT coalesce(nullif(payment_method, ''), 'unknown') AS method, sum(total_amount) AS amount
    FROM o WHERE NOT public.order_is_open(status, payment_status, payment_method) GROUP BY 1
  ), li AS (
    SELECT i.total_price, i.status, mi.station, public.order_is_open(o.status, o.payment_status, o.payment_method) AS is_open
    FROM o JOIN public.restaurant_order_items i ON i.order_id = o.id JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
  )
  SELECT jsonb_build_object(
    'orders_count', (SELECT count(*) FROM o WHERE NOT public.order_is_open(status, payment_status, payment_method)),
    'gross_total',  coalesce((SELECT sum(amount) FROM m), 0),
    'by_method',    coalesce((SELECT jsonb_object_agg(method, round(amount, 2)) FROM m), '{}'::jsonb),
    'open_orders',  (SELECT count(*) FROM o WHERE public.order_is_open(status, payment_status, payment_method)),
    'open_amount',  coalesce((SELECT sum(total_amount) FROM o WHERE public.order_is_open(status, payment_status, payment_method)), 0),
    'bar_total',     coalesce((SELECT sum(total_price) FROM li WHERE NOT is_open AND station <> 'kitchen'), 0),
    'kitchen_total', coalesce((SELECT sum(total_price) FROM li WHERE NOT is_open AND station = 'kitchen'), 0),
    'kitchen_unserved', (SELECT count(*) FROM li WHERE station = 'kitchen' AND status IN ('pending', 'preparing', 'ready'))
  );
$$;

CREATE OR REPLACE FUNCTION public.waiter_close_internal(p_date date, p_server uuid, p_type text, p_actor uuid, p_cash_counted numeric)
RETURNS public.waiter_day_closes LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE t jsonb; cash numeric; r public.waiter_day_closes;
BEGIN
  t := public.waiter_day_totals(p_date, p_server);
  cash := coalesce((t -> 'by_method' ->> 'cash')::numeric, 0);
  INSERT INTO public.waiter_day_closes (business_date, server_id, server_name, close_type, orders_count, gross_total, by_method,
                                        open_orders, open_amount, cash_counted, over_short, closed_by, bar_total, kitchen_total, kitchen_unserved)
  VALUES (p_date, p_server, public.waiter_name_of(p_server), p_type, (t ->> 'orders_count')::int, (t ->> 'gross_total')::numeric,
          t -> 'by_method', (t ->> 'open_orders')::int, (t ->> 'open_amount')::numeric, p_cash_counted,
          CASE WHEN p_cash_counted IS NULL THEN NULL ELSE round(p_cash_counted - cash, 2) END, p_actor,
          (t ->> 'bar_total')::numeric, (t ->> 'kitchen_total')::numeric, (t ->> 'kitchen_unserved')::int)
  RETURNING * INTO r;
  PERFORM set_config('app.eod_internal', '1', true);
  UPDATE public.restaurant_orders SET carried_over = true
   WHERE business_date = p_date AND server_id = p_server AND status <> 'cancelled'
     AND public.order_is_open(status, payment_status, payment_method);
  PERFORM set_config('app.eod_internal', '', true);
  INSERT INTO public.day_close_log (business_date, server_id, action, actor)
  VALUES (p_date, p_server, CASE WHEN p_type = 'auto' THEN 'auto_close' ELSE 'close' END, p_actor);
  RETURN r;
END $$;
REVOKE ALL ON FUNCTION public.waiter_close_internal(date, uuid, text, uuid, numeric) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Kitchen day report: per waiter and per cook
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.kitchen_day_report(p_date date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE d date := coalesce(p_date, public.app_business_date()); w jsonb; c jsonb; tot jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT (public.app_is_kitchen_staff() OR public.app_is_finance()) THEN
    RAISE EXCEPTION 'Only kitchen managers and finance can see the kitchen report' USING ERRCODE = '42501';
  END IF;
  SELECT coalesce(jsonb_agg(x ORDER BY x ->> 'waiter_name'), '[]'::jsonb) INTO w FROM (
    SELECT jsonb_build_object('waiter_id', o.server_id, 'waiter_name', coalesce(max(o.server_name), public.waiter_name_of(o.server_id)),
             'tickets', count(DISTINCT o.id), 'items', sum(i.quantity), 'value', round(sum(i.total_price), 2),
             'unserved', count(*) FILTER (WHERE i.status IN ('pending', 'preparing', 'ready')),
             'closed', public.day_is_closed(d, o.server_id)) AS x
    FROM public.restaurant_orders o JOIN public.restaurant_order_items i ON i.order_id = o.id
    JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
    WHERE o.business_date = d AND o.status <> 'cancelled' AND mi.station = 'kitchen' GROUP BY o.server_id) q;
  SELECT coalesce(jsonb_agg(x ORDER BY x ->> 'cook_name'), '[]'::jsonb) INTO c FROM (
    SELECT jsonb_build_object('cook_id', i.prepared_by, 'cook_name', max(i.prepared_by_name), 'items', sum(i.quantity),
             'avg_minutes_to_ready', round(avg(extract(epoch FROM i.ready_at - i.started_at) / 60)::numeric, 1)) AS x
    FROM public.restaurant_orders o JOIN public.restaurant_order_items i ON i.order_id = o.id
    WHERE o.business_date = d AND i.prepared_by IS NOT NULL GROUP BY i.prepared_by) q;
  SELECT jsonb_build_object('tickets', count(DISTINCT o.id), 'items', coalesce(sum(i.quantity), 0), 'value', coalesce(round(sum(i.total_price), 2), 0),
           'unserved', count(*) FILTER (WHERE i.status IN ('pending', 'preparing', 'ready'))) INTO tot
    FROM public.restaurant_orders o JOIN public.restaurant_order_items i ON i.order_id = o.id
    JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
    WHERE o.business_date = d AND o.status <> 'cancelled' AND mi.station = 'kitchen';
  RETURN jsonb_build_object('business_date', d, 'waiters', w, 'cooks', c, 'totals', tot);
END $$;
GRANT EXECUTE ON FUNCTION public.kitchen_day_report(date) TO authenticated;

-- ===== 20261201_hr_payroll =====
-- =====================================================================================
-- HR and payroll
--   * staff_hr: the private HR record for each staff member: Ghana Card number and images (front and back), SSNIT and TIN numbers,
--     emergency contact with their own Ghana Card, basic salary, allowances, bank details. Readable by HR, managers and finance only.
--     (staff.salary, national_id, bank_account and hourly_rate were readable by every signed-in user, and a staff member could edit
--     their own row; they are moved here and kept empty on staff.)
--   * Card images go in the private 'staff-documents' bucket, HR only.
--   * Every salary change is logged (staff_hr_log).
--   * Time attendance feeds pay: clock-ins are stamped by the server (no back-dating by staff, no edits by staff);
--     attendance_summary() gives days present, hours, absences against the roster, approved leave and overtime.
--   * Payroll runs per month: HR prepares -> submits -> a different manager or accountant approves (posts the expense and
--     liabilities to the ledger) -> finance marks paid (posts the payment). Lines are frozen once submitted.
--   * SSNIT: employee 5.5%, employer 13% of basic earned. PAYE on the monthly bands. All settings are in
--     hotel_settings 'payroll_settings' (verify the figures with GRA and SSNIT before first use).
-- Safe to run more than once. Needs 20261125 (department managers) and 20261102 (ledger).
-- =====================================================================================

CREATE OR REPLACE FUNCTION public.app_is_hr() RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.app_is_manager()
      OR coalesce(public.app_role(), '') IN ('hr', 'hr_manager', 'human_resources')
      OR coalesce(public.app_dept_key(), '') IN ('hr', 'human_resources');
$$;
GRANT EXECUTE ON FUNCTION public.app_is_hr() TO authenticated;

-- ---------------------------------------------------------------------------
-- The private HR record
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.staff_hr (
  staff_id        UUID PRIMARY KEY REFERENCES public.staff(id) ON DELETE CASCADE,
  ghana_card_no   TEXT CHECK (ghana_card_no IS NULL OR ghana_card_no ~ '^GHA-[0-9]{9}-[0-9]$'),
  ghana_card_front TEXT,                 -- path in the staff-documents bucket
  ghana_card_back  TEXT,
  ssnit_no        TEXT,
  tin_no          TEXT,
  emergency_name  TEXT,
  emergency_phone TEXT,
  emergency_relationship TEXT,
  emergency_card_no TEXT CHECK (emergency_card_no IS NULL OR emergency_card_no ~ '^GHA-[0-9]{9}-[0-9]$'),
  emergency_card_front TEXT,
  emergency_card_back  TEXT,
  basic_salary    NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (basic_salary >= 0),   -- per month
  allowances      JSONB NOT NULL DEFAULT '[]'::jsonb,                            -- [{"name":"Transport","amount":200,"taxable":true}]
  ssnit_applies   BOOLEAN NOT NULL DEFAULT true,
  paye_applies    BOOLEAN NOT NULL DEFAULT true,
  bank_name       TEXT,
  bank_account    TEXT,
  updated_by      UUID,
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS staff_hr_card_once ON public.staff_hr (upper(ghana_card_no)) WHERE ghana_card_no IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS staff_hr_ssnit_once ON public.staff_hr (upper(btrim(ssnit_no))) WHERE ssnit_no IS NOT NULL AND btrim(ssnit_no) <> '';
ALTER TABLE public.staff_hr ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS staff_hr_all ON public.staff_hr;
CREATE POLICY staff_hr_all ON public.staff_hr FOR ALL TO authenticated USING (public.app_is_hr() OR public.app_is_finance()) WITH CHECK (public.app_is_hr());
REVOKE ALL ON public.staff_hr FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.staff_hr TO authenticated;

CREATE OR REPLACE FUNCTION public.staff_hr_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.basic_salary IS DISTINCT FROM OLD.basic_salary OR NEW.allowances IS DISTINCT FROM OLD.allowances THEN
    INSERT INTO public.staff_hr_log (staff_id, old_salary, new_salary, old_allowances, new_allowances, changed_by)
    VALUES (NEW.staff_id, CASE WHEN TG_OP = 'UPDATE' THEN OLD.basic_salary END, NEW.basic_salary, CASE WHEN TG_OP = 'UPDATE' THEN OLD.allowances END, NEW.allowances, auth.uid());
  END IF;
  NEW.updated_by := auth.uid(); NEW.updated_at := now();
  RETURN NEW;
END $$;
CREATE TABLE IF NOT EXISTS public.staff_hr_log (
  id BIGSERIAL PRIMARY KEY, staff_id UUID NOT NULL, old_salary NUMERIC(12,2), new_salary NUMERIC(12,2),
  old_allowances JSONB, new_allowances JSONB, changed_by UUID, changed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.staff_hr_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS staff_hr_log_read ON public.staff_hr_log;
CREATE POLICY staff_hr_log_read ON public.staff_hr_log FOR SELECT TO authenticated USING (public.app_is_hr() OR public.app_is_finance());
REVOKE ALL ON public.staff_hr_log FROM PUBLIC, anon;
GRANT SELECT ON public.staff_hr_log TO authenticated;
DROP TRIGGER IF EXISTS staff_hr_guard_trg ON public.staff_hr;
CREATE TRIGGER staff_hr_guard_trg BEFORE INSERT OR UPDATE ON public.staff_hr FOR EACH ROW EXECUTE FUNCTION public.staff_hr_guard();

-- Move the pay and identity data off the staff table (readable by everyone) and keep it off.
INSERT INTO public.staff_hr (staff_id, basic_salary, bank_account, emergency_name, emergency_phone)
SELECT id, coalesce(salary, 0), bank_account, emergency_contact_name, emergency_contact_phone FROM public.staff
ON CONFLICT (staff_id) DO NOTHING;
UPDATE public.staff_hr h SET emergency_name = coalesce(h.emergency_name, s.emergency_contact), emergency_phone = coalesce(h.emergency_phone, s.emergency_phone)
  FROM public.staff s WHERE s.id = h.staff_id AND (h.emergency_name IS NULL OR h.emergency_phone IS NULL);
UPDATE public.staff SET salary = NULL, national_id = NULL, bank_account = NULL, hourly_rate = NULL
  WHERE salary IS NOT NULL OR national_id IS NOT NULL OR bank_account IS NOT NULL OR hourly_rate IS NOT NULL;

CREATE OR REPLACE FUNCTION public.staff_strip_pay() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  NEW.salary := NULL; NEW.national_id := NULL; NEW.bank_account := NULL; NEW.hourly_rate := NULL;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS staff_strip_pay_trg ON public.staff;
CREATE TRIGGER staff_strip_pay_trg BEFORE INSERT OR UPDATE ON public.staff FOR EACH ROW EXECUTE FUNCTION public.staff_strip_pay();

-- A new staff member gets an empty HR record.
CREATE OR REPLACE FUNCTION public.staff_hr_seed() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.staff_hr (staff_id) VALUES (NEW.id) ON CONFLICT DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS staff_hr_seed_trg ON public.staff;
CREATE TRIGGER staff_hr_seed_trg AFTER INSERT ON public.staff FOR EACH ROW EXECUTE FUNCTION public.staff_hr_seed();

-- Card images: private bucket, HR only.
INSERT INTO storage.buckets (id, name, public) VALUES ('staff-documents', 'staff-documents', false) ON CONFLICT (id) DO NOTHING;
DROP POLICY IF EXISTS staff_documents_hr ON storage.objects;
CREATE POLICY staff_documents_hr ON storage.objects FOR ALL TO authenticated
  USING (bucket_id = 'staff-documents' AND public.app_is_hr()) WITH CHECK (bucket_id = 'staff-documents' AND public.app_is_hr());

-- ---------------------------------------------------------------------------
-- Time attendance feeds pay: the server stamps the clock, staff cannot change entries
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.time_entries_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NOT public.app_is_hr() THEN
      NEW.entry_timestamp := now();
      NEW.entry_date := (now() AT TIME ZONE 'Africa/Accra')::date;
      NEW.entry_time := (now() AT TIME ZONE 'Africa/Accra')::time;
    END IF;
    RETURN NEW;
  END IF;
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Clock entries can only be corrected by HR' USING ERRCODE = '42501'; END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS time_entries_guard_trg ON public.time_entries;
CREATE TRIGGER time_entries_guard_trg BEFORE INSERT OR UPDATE ON public.time_entries FOR EACH ROW EXECUTE FUNCTION public.time_entries_guard();

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------
INSERT INTO public.hotel_settings (key, value) VALUES ('payroll_settings', jsonb_build_object(
  'ssnit_employee_pct', 5.5, 'ssnit_employer_pct', 13,
  'paye_bands', jsonb_build_array(
    jsonb_build_object('width', 490, 'rate', 0), jsonb_build_object('width', 110, 'rate', 5), jsonb_build_object('width', 130, 'rate', 10),
    jsonb_build_object('width', 3166.67, 'rate', 17.5), jsonb_build_object('width', 16000, 'rate', 25),
    jsonb_build_object('width', 30520, 'rate', 30), jsonb_build_object('width', NULL, 'rate', 35)),
  'standard_days', 26, 'daily_hours', 8, 'overtime_multiplier', 1.5,
  'paid_leave_types', jsonb_build_array('annual', 'sick', 'personal', 'maternity', 'paternity')))
ON CONFLICT (key) DO NOTHING;

INSERT INTO public.gl_accounts (code, name, type, is_system) VALUES
  ('2150', 'PAYE payable', 'liability', true), ('2160', 'SSNIT contributions payable', 'liability', true),
  ('2170', 'Net salaries payable', 'liability', true), ('6001', 'Employer SSNIT contributions', 'expense', true)
ON CONFLICT (code) DO NOTHING;

CREATE OR REPLACE FUNCTION public.payroll_settings() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT value FROM public.hotel_settings WHERE key = 'payroll_settings';
$$;

-- PAYE on a month's taxable income, by the configured bands (each band's width is the slice of income taxed at its rate).
CREATE OR REPLACE FUNCTION public.paye_for(p_taxable numeric) RETURNS numeric
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE b jsonb; rest numeric := greatest(coalesce(p_taxable, 0), 0); tax numeric := 0; slice numeric;
BEGIN
  FOR b IN SELECT * FROM jsonb_array_elements(public.payroll_settings() -> 'paye_bands') LOOP
    EXIT WHEN rest <= 0;
    slice := CASE WHEN b ->> 'width' IS NULL THEN rest ELSE least(rest, (b ->> 'width')::numeric) END;
    tax := tax + slice * (b ->> 'rate')::numeric / 100;
    rest := rest - slice;
  END LOOP;
  RETURN round(tax, 2);
END $$;

-- ---------------------------------------------------------------------------
-- Attendance for a period, per active staff member
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.attendance_summary(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st jsonb := public.payroll_settings(); dh numeric := coalesce((st ->> 'daily_hours')::numeric, 8);
        sd numeric := coalesce((st ->> 'standard_days')::numeric, 26); paid jsonb := coalesce(st -> 'paid_leave_types', '[]'::jsonb);
        days_in numeric := (p_to - p_from + 1);
BEGIN
  IF NOT (public.app_is_hr() OR public.app_is_finance()) THEN RAISE EXCEPTION 'HR and finance only' USING ERRCODE = '42501'; END IF;
  IF p_to < p_from OR p_to - p_from > 62 THEN RAISE EXCEPTION 'Choose a period of up to two months' USING ERRCODE = '22023'; END IF;
  RETURN coalesce((
    WITH act AS (SELECT id, first_name || ' ' || last_name AS name, department, position FROM public.staff WHERE lower(coalesce(status, '')) = 'active'),
    roster AS (SELECT DISTINCT staff_id, shift_date AS d FROM public.staff_schedules
                WHERE shift_date BETWEEN p_from AND p_to AND status IN ('scheduled', 'completed', 'no-show') AND shift_type <> 'on_call'),
    clock AS (SELECT staff_id, entry_date AS d,
                     min(entry_timestamp) FILTER (WHERE entry_type = 'in') AS t_in, max(entry_timestamp) FILTER (WHERE entry_type = 'out') AS t_out
                FROM public.time_entries WHERE entry_date BETWEEN p_from AND p_to GROUP BY staff_id, entry_date),
    day_hours AS (SELECT staff_id, d, (t_in IS NOT NULL) AS present,
                         CASE WHEN t_in IS NOT NULL AND t_out > t_in THEN round(extract(epoch FROM t_out - t_in) / 3600, 2) ELSE 0 END AS hrs FROM clock),
    lv AS (SELECT staff_id, generate_series(greatest(start_date, p_from), least(end_date, p_to), interval '1 day')::date AS d,
                  (leave_type = ANY (ARRAY(SELECT jsonb_array_elements_text(paid)))) AS is_paid
             FROM public.staff_leaves WHERE status = 'approved' AND end_date >= p_from AND start_date <= p_to),
    per AS (
      SELECT a.id, a.name, a.department, a.position,
        (SELECT count(*) FROM roster r WHERE r.staff_id = a.id) AS expected_days,
        (SELECT count(*) FROM day_hours h WHERE h.staff_id = a.id AND h.present) AS days_present,
        (SELECT coalesce(sum(hrs), 0) FROM day_hours h WHERE h.staff_id = a.id) AS hours_worked,
        (SELECT coalesce(sum(greatest(hrs - dh, 0)), 0) FROM day_hours h WHERE h.staff_id = a.id) AS overtime_clocked,
        (SELECT count(*) FROM roster r WHERE r.staff_id = a.id
            AND NOT EXISTS (SELECT 1 FROM day_hours h WHERE h.staff_id = a.id AND h.d = r.d AND h.present)
            AND NOT EXISTS (SELECT 1 FROM lv WHERE lv.staff_id = a.id AND lv.d = r.d)) AS absent_days,
        (SELECT count(*) FROM lv WHERE lv.staff_id = a.id AND lv.is_paid) AS paid_leave_days,
        (SELECT count(*) FROM lv WHERE lv.staff_id = a.id AND NOT lv.is_paid) AS unpaid_leave_calendar_days,
        (SELECT count(*) FROM roster r JOIN lv ON lv.staff_id = a.id AND lv.d = r.d AND NOT lv.is_paid WHERE r.staff_id = a.id) AS unpaid_leave_rostered_days
      FROM act a)
    SELECT jsonb_agg(jsonb_build_object(
      'staff_id', id, 'name', name, 'department', department, 'position', position,
      'expected_days', expected_days, 'days_present', days_present, 'hours_worked', hours_worked, 'overtime_clocked', overtime_clocked,
      'absent_days', absent_days, 'paid_leave_days', paid_leave_days,
      'unpaid_leave_days', CASE WHEN expected_days > 0 THEN unpaid_leave_rostered_days ELSE round(unpaid_leave_calendar_days * sd / days_in, 2) END,
      'has_roster', expected_days > 0) ORDER BY name) FROM per), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION public.attendance_summary(date, date) TO authenticated;

-- ---------------------------------------------------------------------------
-- Payroll runs
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.payroll_runs (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  month         DATE NOT NULL UNIQUE CHECK (month = date_trunc('month', month)::date),
  status        TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'approved', 'paid')),
  prepared_by   UUID, submitted_at TIMESTAMPTZ,
  decided_by    UUID, decided_at TIMESTAMPTZ, decision_note TEXT,
  paid_by       UUID, paid_at TIMESTAMPTZ, paid_method TEXT,
  total_gross NUMERIC(14,2) NOT NULL DEFAULT 0, total_net NUMERIC(14,2) NOT NULL DEFAULT 0, total_paye NUMERIC(14,2) NOT NULL DEFAULT 0,
  total_ssnit_employee NUMERIC(14,2) NOT NULL DEFAULT 0, total_ssnit_employer NUMERIC(14,2) NOT NULL DEFAULT 0,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.payroll_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id UUID NOT NULL REFERENCES public.payroll_runs(id) ON DELETE CASCADE,
  staff_id UUID NOT NULL REFERENCES public.staff(id),
  name TEXT NOT NULL, department TEXT, position TEXT, ghana_card_no TEXT, ssnit_no TEXT, tin_no TEXT, bank_name TEXT, bank_account TEXT,
  basic NUMERIC(12,2) NOT NULL, allowances NUMERIC(12,2) NOT NULL DEFAULT 0, taxable_allowances NUMERIC(12,2) NOT NULL DEFAULT 0,
  expected_days NUMERIC(6,2) NOT NULL DEFAULT 0, days_present NUMERIC(6,2) NOT NULL DEFAULT 0, hours_worked NUMERIC(8,2) NOT NULL DEFAULT 0,
  absent_days NUMERIC(6,2) NOT NULL DEFAULT 0, unpaid_leave_days NUMERIC(6,2) NOT NULL DEFAULT 0, paid_leave_days NUMERIC(6,2) NOT NULL DEFAULT 0,
  absence_deduction NUMERIC(12,2) NOT NULL DEFAULT 0,
  overtime_clocked NUMERIC(8,2) NOT NULL DEFAULT 0, overtime_hours NUMERIC(8,2) NOT NULL DEFAULT 0, overtime_pay NUMERIC(12,2) NOT NULL DEFAULT 0,
  other_earnings NUMERIC(12,2) NOT NULL DEFAULT 0, other_deductions NUMERIC(12,2) NOT NULL DEFAULT 0, note TEXT,
  gross NUMERIC(12,2) NOT NULL DEFAULT 0, ssnit_employee NUMERIC(12,2) NOT NULL DEFAULT 0, ssnit_employer NUMERIC(12,2) NOT NULL DEFAULT 0,
  taxable NUMERIC(12,2) NOT NULL DEFAULT 0, paye NUMERIC(12,2) NOT NULL DEFAULT 0, net NUMERIC(12,2) NOT NULL DEFAULT 0,
  UNIQUE (run_id, staff_id)
);
ALTER TABLE public.payroll_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payroll_lines ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS payroll_runs_read ON public.payroll_runs;
CREATE POLICY payroll_runs_read ON public.payroll_runs FOR SELECT TO authenticated USING (public.app_is_hr() OR public.app_is_finance());
DROP POLICY IF EXISTS payroll_lines_read ON public.payroll_lines;
CREATE POLICY payroll_lines_read ON public.payroll_lines FOR SELECT TO authenticated USING (public.app_is_hr() OR public.app_is_finance());
REVOKE ALL ON public.payroll_runs, public.payroll_lines FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.payroll_runs, public.payroll_lines TO authenticated;

-- Compute one line's figures from its inputs. Internal.
CREATE OR REPLACE FUNCTION public.payroll_compute(l public.payroll_lines, p_ssnit boolean, p_paye boolean) RETURNS public.payroll_lines
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st jsonb := public.payroll_settings(); sd numeric := coalesce((st ->> 'standard_days')::numeric, 26);
        dh numeric := coalesce((st ->> 'daily_hours')::numeric, 8); mult numeric := coalesce((st ->> 'overtime_multiplier')::numeric, 1.5);
        daily numeric; earned numeric;
BEGIN
  daily := l.basic / sd;
  l.absence_deduction := least(l.basic, round(daily * (l.absent_days + l.unpaid_leave_days), 2));
  earned := l.basic - l.absence_deduction;
  l.overtime_pay := round(l.overtime_hours * (daily / dh) * mult, 2);
  l.gross := round(earned + l.allowances + l.overtime_pay + l.other_earnings, 2);
  l.ssnit_employee := CASE WHEN p_ssnit THEN round(earned * coalesce((st ->> 'ssnit_employee_pct')::numeric, 5.5) / 100, 2) ELSE 0 END;
  l.ssnit_employer := CASE WHEN p_ssnit THEN round(earned * coalesce((st ->> 'ssnit_employer_pct')::numeric, 13) / 100, 2) ELSE 0 END;
  l.taxable := greatest(round(earned + l.taxable_allowances + l.overtime_pay + l.other_earnings - l.ssnit_employee, 2), 0);
  l.paye := CASE WHEN p_paye THEN public.paye_for(l.taxable) ELSE 0 END;
  l.net := round(l.gross - l.ssnit_employee - l.paye - l.other_deductions, 2);
  RETURN l;
END $$;
REVOKE ALL ON FUNCTION public.payroll_compute(public.payroll_lines, boolean, boolean) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.payroll_totals(p_run uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  UPDATE public.payroll_runs r SET total_gross = coalesce(t.g, 0), total_net = coalesce(t.n, 0), total_paye = coalesce(t.p, 0),
         total_ssnit_employee = coalesce(t.se, 0), total_ssnit_employer = coalesce(t.sr, 0)
    FROM (SELECT sum(gross) g, sum(net) n, sum(paye) p, sum(ssnit_employee) se, sum(ssnit_employer) sr FROM public.payroll_lines WHERE run_id = p_run) t
   WHERE r.id = p_run;
$$;
REVOKE ALL ON FUNCTION public.payroll_totals(uuid) FROM PUBLIC, anon, authenticated;

-- HR: build or refresh the draft run for a month. Adjustments already made on a line are kept.
CREATE OR REPLACE FUNCTION public.payroll_prepare(p_month date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m date := date_trunc('month', p_month)::date; run public.payroll_runs; a jsonb; h public.staff_hr; l public.payroll_lines; old public.payroll_lines;
        al numeric; tal numeric;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can prepare payroll' USING ERRCODE = '42501'; END IF;
  IF m > (now() AT TIME ZONE 'Africa/Accra')::date THEN RAISE EXCEPTION 'That month has not started' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.payroll_fn', '1', true);
  SELECT * INTO run FROM public.payroll_runs WHERE month = m FOR UPDATE;
  IF FOUND AND run.status <> 'draft' THEN RAISE EXCEPTION 'The % payroll is already %', to_char(m, 'Mon YYYY'), run.status USING ERRCODE = '22023'; END IF;
  IF NOT FOUND THEN INSERT INTO public.payroll_runs (month, prepared_by) VALUES (m, auth.uid()) RETURNING * INTO run; END IF;
  FOR a IN SELECT * FROM jsonb_array_elements(public.attendance_summary(m, (m + interval '1 month - 1 day')::date)) LOOP
    SELECT * INTO h FROM public.staff_hr WHERE staff_id = (a ->> 'staff_id')::uuid;
    CONTINUE WHEN NOT FOUND OR h.basic_salary <= 0;
    SELECT coalesce(sum((x ->> 'amount')::numeric), 0), coalesce(sum((x ->> 'amount')::numeric) FILTER (WHERE coalesce((x ->> 'taxable')::boolean, true)), 0)
      INTO al, tal FROM jsonb_array_elements(h.allowances) x;
    SELECT * INTO old FROM public.payroll_lines WHERE run_id = run.id AND staff_id = h.staff_id;
    l := ROW(coalesce(old.id, gen_random_uuid()), run.id, h.staff_id, a ->> 'name', a ->> 'department', a ->> 'position', h.ghana_card_no, h.ssnit_no, h.tin_no,
             h.bank_name, h.bank_account, h.basic_salary, al, tal, (a ->> 'expected_days')::numeric, (a ->> 'days_present')::numeric, (a ->> 'hours_worked')::numeric,
             (a ->> 'absent_days')::numeric, (a ->> 'unpaid_leave_days')::numeric, (a ->> 'paid_leave_days')::numeric, 0,
             (a ->> 'overtime_clocked')::numeric, coalesce(old.overtime_hours, 0), 0, coalesce(old.other_earnings, 0), coalesce(old.other_deductions, 0), old.note,
             0, 0, 0, 0, 0, 0)::public.payroll_lines;
    l := public.payroll_compute(l, h.ssnit_applies, h.paye_applies);
    INSERT INTO public.payroll_lines SELECT l.*
      ON CONFLICT (run_id, staff_id) DO UPDATE SET name = EXCLUDED.name, department = EXCLUDED.department, position = EXCLUDED.position, ghana_card_no = EXCLUDED.ghana_card_no,
        ssnit_no = EXCLUDED.ssnit_no, tin_no = EXCLUDED.tin_no, bank_name = EXCLUDED.bank_name, bank_account = EXCLUDED.bank_account, basic = EXCLUDED.basic,
        allowances = EXCLUDED.allowances, taxable_allowances = EXCLUDED.taxable_allowances, expected_days = EXCLUDED.expected_days, days_present = EXCLUDED.days_present,
        hours_worked = EXCLUDED.hours_worked, absent_days = EXCLUDED.absent_days, unpaid_leave_days = EXCLUDED.unpaid_leave_days, paid_leave_days = EXCLUDED.paid_leave_days,
        absence_deduction = EXCLUDED.absence_deduction, overtime_clocked = EXCLUDED.overtime_clocked, overtime_pay = EXCLUDED.overtime_pay, gross = EXCLUDED.gross,
        ssnit_employee = EXCLUDED.ssnit_employee, ssnit_employer = EXCLUDED.ssnit_employer, taxable = EXCLUDED.taxable, paye = EXCLUDED.paye, net = EXCLUDED.net;
  END LOOP;
  -- staff who left the active list since the last refresh drop out of a draft
  DELETE FROM public.payroll_lines pl WHERE pl.run_id = run.id
     AND NOT EXISTS (SELECT 1 FROM public.staff s WHERE s.id = pl.staff_id AND lower(coalesce(s.status, '')) = 'active');
  PERFORM public.payroll_totals(run.id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN run.id;
END $$;

-- HR: overtime to pay (the clocked hours are shown, but only hours HR enters are paid), other earnings, other deductions.
CREATE OR REPLACE FUNCTION public.payroll_adjust_line(p_line uuid, p_overtime_hours numeric, p_other_earnings numeric, p_other_deductions numeric, p_note text)
RETURNS public.payroll_lines LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE l public.payroll_lines; r public.payroll_runs; h public.staff_hr;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can adjust payroll' USING ERRCODE = '42501'; END IF;
  SELECT * INTO l FROM public.payroll_lines WHERE id = p_line FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll line not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = l.run_id;
  IF r.status <> 'draft' THEN RAISE EXCEPTION 'The payroll is % and can no longer be changed', r.status USING ERRCODE = '22023'; END IF;
  IF coalesce(p_overtime_hours, 0) < 0 OR coalesce(p_other_earnings, 0) < 0 OR coalesce(p_other_deductions, 0) < 0 THEN
    RAISE EXCEPTION 'Amounts cannot be negative' USING ERRCODE = '22023'; END IF;
  IF (coalesce(p_other_earnings, 0) > 0 OR coalesce(p_other_deductions, 0) > 0 OR coalesce(p_overtime_hours, 0) > 0) AND length(btrim(coalesce(p_note, ''))) < 3 THEN
    RAISE EXCEPTION 'Say why (overtime, bonus or deduction needs a note)' USING ERRCODE = '22023'; END IF;
  SELECT * INTO h FROM public.staff_hr WHERE staff_id = l.staff_id;
  l.overtime_hours := coalesce(p_overtime_hours, 0); l.other_earnings := coalesce(p_other_earnings, 0);
  l.other_deductions := coalesce(p_other_deductions, 0); l.note := nullif(btrim(p_note), '');
  l := public.payroll_compute(l, h.ssnit_applies, h.paye_applies);
  PERFORM set_config('app.payroll_fn', '1', true);
  UPDATE public.payroll_lines SET overtime_hours = l.overtime_hours, overtime_pay = l.overtime_pay, other_earnings = l.other_earnings, other_deductions = l.other_deductions,
         note = l.note, absence_deduction = l.absence_deduction, gross = l.gross, ssnit_employee = l.ssnit_employee, ssnit_employer = l.ssnit_employer,
         taxable = l.taxable, paye = l.paye, net = l.net WHERE id = p_line RETURNING * INTO l;
  PERFORM public.payroll_totals(l.run_id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN l;
END $$;

CREATE OR REPLACE FUNCTION public.payroll_submit(p_run uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.payroll_runs;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can submit payroll' USING ERRCODE = '42501'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = p_run FOR UPDATE;
  IF NOT FOUND OR r.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft payroll can be submitted' USING ERRCODE = '22023'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.payroll_lines WHERE run_id = p_run) THEN RAISE EXCEPTION 'The payroll has no staff on it' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.payroll_fn', '1', true);
  UPDATE public.payroll_runs SET status = 'submitted', submitted_at = now(), prepared_by = auth.uid(), decision_note = NULL WHERE id = p_run;
  PERFORM set_config('app.payroll_fn', '', true);
END $$;

-- A manager or accountant other than the person who submitted it. Approving posts the month's cost and what is owed.
CREATE OR REPLACE FUNCTION public.payroll_decide(p_run uuid, p_approve boolean, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.payroll_runs;
BEGIN
  IF NOT (public.app_is_manager() OR public.app_is_finance()) THEN RAISE EXCEPTION 'Only a manager or accountant can approve payroll' USING ERRCODE = '42501'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = p_run FOR UPDATE;
  IF NOT FOUND OR r.status <> 'submitted' THEN RAISE EXCEPTION 'Only a submitted payroll can be decided' USING ERRCODE = '22023'; END IF;
  IF r.prepared_by = auth.uid() THEN RAISE EXCEPTION 'Someone else must approve a payroll you submitted' USING ERRCODE = '42501'; END IF;
  IF NOT p_approve AND length(btrim(coalesce(p_note, ''))) < 3 THEN RAISE EXCEPTION 'Give a reason for sending it back' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.payroll_fn', '1', true);
  IF p_approve THEN
    PERFORM public.gl_post((r.month + interval '1 month - 1 day')::date, 'Payroll ' || to_char(r.month, 'Mon YYYY'), 'payroll_runs', r.id::text,
      jsonb_build_array(
        jsonb_build_object('code', '6000', 'debit', r.total_gross), jsonb_build_object('code', '6001', 'debit', r.total_ssnit_employer),
        jsonb_build_object('code', '2150', 'credit', r.total_paye),
        jsonb_build_object('code', '2160', 'credit', r.total_ssnit_employee + r.total_ssnit_employer),
        jsonb_build_object('code', '2170', 'credit', r.total_net)), 'approved');
    UPDATE public.payroll_runs SET status = 'approved', decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(p_note), '') WHERE id = p_run;
  ELSE
    UPDATE public.payroll_runs SET status = 'draft', decided_by = auth.uid(), decided_at = now(), decision_note = btrim(p_note) WHERE id = p_run;
  END IF;
  PERFORM set_config('app.payroll_fn', '', true);
END $$;

-- Finance: the salaries were paid out. Posts the payment (net pay only; PAYE and SSNIT stay payable until remitted).
CREATE OR REPLACE FUNCTION public.payroll_pay(p_run uuid, p_method text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.payroll_runs; acct text;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance can pay salaries' USING ERRCODE = '42501'; END IF;
  acct := CASE p_method WHEN 'cash' THEN '1000' WHEN 'bank' THEN '1020' WHEN 'mobile_money' THEN '1010' END;
  IF acct IS NULL THEN RAISE EXCEPTION 'Choose cash, bank or mobile money' USING ERRCODE = '22023'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = p_run FOR UPDATE;
  IF NOT FOUND OR r.status <> 'approved' THEN RAISE EXCEPTION 'Only an approved payroll can be paid' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.payroll_fn', '1', true);
  PERFORM public.gl_post(current_date, 'Salaries paid ' || to_char(r.month, 'Mon YYYY'), 'payroll_runs', r.id::text,
    jsonb_build_array(jsonb_build_object('code', '2170', 'debit', r.total_net), jsonb_build_object('code', acct, 'credit', r.total_net)), 'paid');
  UPDATE public.payroll_runs SET status = 'paid', paid_by = auth.uid(), paid_at = now(), paid_method = p_method WHERE id = p_run;
  PERFORM set_config('app.payroll_fn', '', true);
END $$;

-- Only the functions above change a payroll.
CREATE OR REPLACE FUNCTION public.payroll_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF coalesce(current_setting('app.payroll_fn', true), '') <> '1' THEN
    RAISE EXCEPTION 'Payroll is changed from the HR page' USING ERRCODE = '42501';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS payroll_runs_guard ON public.payroll_runs;
CREATE TRIGGER payroll_runs_guard BEFORE INSERT OR UPDATE OR DELETE ON public.payroll_runs FOR EACH ROW EXECUTE FUNCTION public.payroll_guard();
DROP TRIGGER IF EXISTS payroll_lines_guard ON public.payroll_lines;
CREATE TRIGGER payroll_lines_guard BEFORE INSERT OR UPDATE OR DELETE ON public.payroll_lines FOR EACH ROW EXECUTE FUNCTION public.payroll_guard();

GRANT EXECUTE ON FUNCTION public.payroll_prepare(date), public.payroll_adjust_line(uuid, numeric, numeric, numeric, text), public.payroll_submit(uuid),
  public.payroll_decide(uuid, boolean, text), public.payroll_pay(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.paye_for(numeric), public.payroll_settings() TO authenticated;

-- ---------------------------------------------------------------------------
-- Leave: HR can record leave; approval goes through leave_decide (nobody approves their own)
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS staff_leaves_hr ON public.staff_leaves;
CREATE POLICY staff_leaves_hr ON public.staff_leaves FOR ALL TO authenticated USING (public.app_is_hr()) WITH CHECK (public.app_is_hr());

CREATE OR REPLACE FUNCTION public.leave_decide(p_leave uuid, p_approve boolean, p_reason text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE lv public.staff_leaves; mine uuid;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR or a manager can decide leave' USING ERRCODE = '42501'; END IF;
  SELECT * INTO lv FROM public.staff_leaves WHERE id = p_leave FOR UPDATE;
  IF NOT FOUND OR lv.status <> 'pending' THEN RAISE EXCEPTION 'Only a pending request can be decided' USING ERRCODE = '22023'; END IF;
  SELECT id INTO mine FROM public.staff WHERE user_id = auth.uid() LIMIT 1;
  IF mine IS NOT NULL AND mine = lv.staff_id THEN RAISE EXCEPTION 'You cannot decide your own leave' USING ERRCODE = '42501'; END IF;
  IF NOT p_approve AND length(btrim(coalesce(p_reason, ''))) < 3 THEN RAISE EXCEPTION 'Give a reason for refusing' USING ERRCODE = '22023'; END IF;
  UPDATE public.staff_leaves SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, approved_by = mine, approval_date = now(),
         rejection_reason = CASE WHEN p_approve THEN NULL ELSE btrim(p_reason) END WHERE id = p_leave;
END $$;
GRANT EXECUTE ON FUNCTION public.leave_decide(uuid, boolean, text) TO authenticated;

-- ===== 20261202_adb_account =====
-- =====================================================================================
-- ADB account (Agricultural Development Bank): the hotel's bank account in the ledger.
--   * Ledger account 1020 is renamed "ADB - Agricultural Development Bank". Everything that already posts to "Bank" (bank receipts,
--     bank-paid supplier invoices and expenses, salaries paid by bank) now lands in it, and a matching bank account is added for
--     statement reconciliation.
--   * Cash banked and cash drawn: requested by finance, decided by someone else (a manager or accountant); approving posts
--     Dr ADB / Cr Cash on hand (deposit) or the reverse (withdrawal). A deposit needs the bank slip number.
--   * adb_statement(from, to): opening balance, every movement with a running balance, closing balance.
-- Safe to run more than once. Needs 20261103 (bank accounts) and 20261201 (payroll, for the salary payment).
-- =====================================================================================

UPDATE public.gl_accounts SET name = 'ADB - Agricultural Development Bank' WHERE code = '1020';
INSERT INTO public.bank_accounts (name, kind) VALUES ('ADB - Agricultural Development Bank', 'bank') ON CONFLICT (name) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.bank_transfers (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transfer_no   BIGSERIAL UNIQUE,
  kind          TEXT NOT NULL CHECK (kind IN ('deposit', 'withdrawal')),     -- deposit: cash on hand -> ADB. withdrawal: ADB -> cash on hand
  amount        NUMERIC(14,2) NOT NULL CHECK (amount > 0),
  transfer_date DATE NOT NULL,
  reference     TEXT,                                                        -- bank deposit slip or cheque number
  note          TEXT,
  status        TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by  UUID NOT NULL, requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_by    UUID, decided_at TIMESTAMPTZ, decision_note TEXT
);
ALTER TABLE public.bank_transfers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS bank_transfers_read ON public.bank_transfers;
CREATE POLICY bank_transfers_read ON public.bank_transfers FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.bank_transfers FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.bank_transfers TO authenticated;

CREATE OR REPLACE FUNCTION public.bank_transfers_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF coalesce(current_setting('app.bank_fn', true), '') <> '1' THEN RAISE EXCEPTION 'Bank transfers are recorded from the ADB account page' USING ERRCODE = '42501'; END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS bank_transfers_guard_trg ON public.bank_transfers;
CREATE TRIGGER bank_transfers_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.bank_transfers FOR EACH ROW EXECUTE FUNCTION public.bank_transfers_guard();

CREATE OR REPLACE FUNCTION public.bank_transfer_request(p_kind text, p_amount numeric, p_date date, p_reference text, p_note text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE tid uuid;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance can record bank transfers' USING ERRCODE = '42501'; END IF;
  IF p_kind NOT IN ('deposit', 'withdrawal') THEN RAISE EXCEPTION 'Choose deposit or withdrawal' USING ERRCODE = '22023'; END IF;
  IF coalesce(p_amount, 0) <= 0 THEN RAISE EXCEPTION 'Enter the amount' USING ERRCODE = '22023'; END IF;
  IF p_date IS NULL OR p_date > (now() AT TIME ZONE 'Africa/Accra')::date THEN RAISE EXCEPTION 'The date cannot be in the future' USING ERRCODE = '22023'; END IF;
  IF length(btrim(coalesce(p_reference, ''))) < 3 THEN RAISE EXCEPTION 'Enter the bank slip or cheque number' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.bank_fn', '1', true);
  INSERT INTO public.bank_transfers (kind, amount, transfer_date, reference, note, requested_by)
  VALUES (p_kind, round(p_amount, 2), p_date, btrim(p_reference), nullif(btrim(coalesce(p_note, '')), ''), auth.uid()) RETURNING id INTO tid;
  PERFORM set_config('app.bank_fn', '', true);
  RETURN tid;
END $$;

CREATE OR REPLACE FUNCTION public.bank_transfer_decide(p_id uuid, p_approve boolean, p_note text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE t public.bank_transfers;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only a manager or accountant can decide' USING ERRCODE = '42501'; END IF;
  SELECT * INTO t FROM public.bank_transfers WHERE id = p_id FOR UPDATE;
  IF NOT FOUND OR t.status <> 'pending' THEN RAISE EXCEPTION 'Only a pending transfer can be decided' USING ERRCODE = '22023'; END IF;
  IF t.requested_by = auth.uid() THEN RAISE EXCEPTION 'Someone else must approve a transfer you recorded' USING ERRCODE = '42501'; END IF;
  IF NOT p_approve AND length(btrim(coalesce(p_note, ''))) < 3 THEN RAISE EXCEPTION 'Give a reason for rejecting' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.bank_fn', '1', true);
  IF p_approve THEN
    PERFORM public.gl_post(t.transfer_date, format('%s (ref %s)', CASE t.kind WHEN 'deposit' THEN 'Cash banked to ADB' ELSE 'Cash drawn from ADB' END, t.reference),
      'bank_transfers', t.id::text,
      CASE t.kind
        WHEN 'deposit' THEN jsonb_build_array(jsonb_build_object('code', '1020', 'debit', t.amount), jsonb_build_object('code', '1000', 'credit', t.amount))
        ELSE jsonb_build_array(jsonb_build_object('code', '1000', 'debit', t.amount), jsonb_build_object('code', '1020', 'credit', t.amount)) END, 'approved');
  END IF;
  UPDATE public.bank_transfers SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END, decided_by = auth.uid(), decided_at = now(),
         decision_note = nullif(btrim(coalesce(p_note, '')), '') WHERE id = p_id;
  PERFORM set_config('app.bank_fn', '', true);
END $$;

-- The ADB ledger account for a period: opening balance, each movement with a running balance, closing balance.
CREATE OR REPLACE FUNCTION public.adb_statement(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE acc uuid; opening numeric; rows jsonb; closing numeric; unm jsonb;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Finance only' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid period' USING ERRCODE = '22023'; END IF;
  SELECT id INTO acc FROM public.gl_accounts WHERE code = '1020';
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO opening FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
   WHERE l.account_id = acc AND j.entry_date < p_from;
  SELECT coalesce(jsonb_agg(jsonb_build_object('date', entry_date, 'memo', memo, 'source', source_table, 'in', debit, 'out', credit,
           'balance', opening + running) ORDER BY entry_date, created_at, id), '[]'::jsonb)
    INTO rows FROM (
      SELECT j.entry_date, j.memo, j.source_table, j.created_at, j.id, l.debit, l.credit,
             sum(l.debit - l.credit) OVER (ORDER BY j.entry_date, j.created_at, j.id, l.id) AS running
        FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
       WHERE l.account_id = acc AND j.entry_date BETWEEN p_from AND p_to) q;
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO closing FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
   WHERE l.account_id = acc AND j.entry_date <= p_to;
  SELECT jsonb_build_object('count', count(*), 'amount', coalesce(sum(s.amount), 0)) INTO unm
    FROM public.bank_statement_lines s JOIN public.bank_accounts b ON b.id = s.bank_account_id
   WHERE b.name = 'ADB - Agricultural Development Bank' AND s.status = 'unmatched';
  RETURN jsonb_build_object('from', p_from, 'to', p_to, 'opening', opening, 'rows', rows, 'closing', closing,
    'money_in', (SELECT coalesce(sum((x ->> 'in')::numeric), 0) FROM jsonb_array_elements(rows) x),
    'money_out', (SELECT coalesce(sum((x ->> 'out')::numeric), 0) FROM jsonb_array_elements(rows) x), 'unmatched_statement_lines', unm);
END $$;
GRANT EXECUTE ON FUNCTION public.bank_transfer_request(text, numeric, date, text, text), public.bank_transfer_decide(uuid, boolean, text), public.adb_statement(date, date) TO authenticated;

-- ===== 20261203_payroll_lateness =====
-- =====================================================================================
-- Payroll: lateness, and emergency contacts kept off the staff table.
--   * Lateness: on a rostered day, a clock-in later than the shift start plus a grace period (default 15 minutes) counts the whole
--     delay as late minutes. Late minutes are deducted at the hourly rate (basic / pay days / hours per day). HR can waive a line's
--     lateness with a reason. Switch it off or change the grace in Rates & rules (late_penalty, late_grace_minutes).
--   * The emergency contact name and phone on the staff table (readable by every signed-in user) move to the private HR record and
--     are kept off the staff table, like salary. The Staff Directory form no longer asks for them; HR & Payroll > People does.
-- Safe to run more than once. Needs 20261201 (HR and payroll).
-- =====================================================================================

ALTER TABLE public.payroll_lines
  ADD COLUMN IF NOT EXISTS late_minutes NUMERIC(8,0) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS late_waived BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS late_deduction NUMERIC(12,2) NOT NULL DEFAULT 0;

UPDATE public.hotel_settings SET value = jsonb_build_object('late_penalty', true, 'late_grace_minutes', 15) || value WHERE key = 'payroll_settings';

CREATE OR REPLACE FUNCTION public.payroll_compute(l public.payroll_lines, p_ssnit boolean, p_paye boolean) RETURNS public.payroll_lines
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st jsonb := public.payroll_settings(); sd numeric := coalesce((st ->> 'standard_days')::numeric, 26);
        dh numeric := coalesce((st ->> 'daily_hours')::numeric, 8); mult numeric := coalesce((st ->> 'overtime_multiplier')::numeric, 1.5);
        daily numeric; earned numeric;
BEGIN
  daily := l.basic / sd;
  l.absence_deduction := least(l.basic, round(daily * (l.absent_days + l.unpaid_leave_days), 2));
  l.late_deduction := CASE WHEN l.late_waived OR NOT coalesce((st ->> 'late_penalty')::boolean, true) THEN 0
                           ELSE least(l.basic - l.absence_deduction, round(l.late_minutes / 60 * (daily / dh), 2)) END;
  earned := l.basic - l.absence_deduction - l.late_deduction;
  l.overtime_pay := round(l.overtime_hours * (daily / dh) * mult, 2);
  l.gross := round(earned + l.allowances + l.overtime_pay + l.other_earnings, 2);
  l.ssnit_employee := CASE WHEN p_ssnit THEN round(earned * coalesce((st ->> 'ssnit_employee_pct')::numeric, 5.5) / 100, 2) ELSE 0 END;
  l.ssnit_employer := CASE WHEN p_ssnit THEN round(earned * coalesce((st ->> 'ssnit_employer_pct')::numeric, 13) / 100, 2) ELSE 0 END;
  l.taxable := greatest(round(earned + l.taxable_allowances + l.overtime_pay + l.other_earnings - l.ssnit_employee, 2), 0);
  l.paye := CASE WHEN p_paye THEN public.paye_for(l.taxable) ELSE 0 END;
  l.net := round(l.gross - l.ssnit_employee - l.paye - l.other_deductions, 2);
  RETURN l;
END $$;
REVOKE ALL ON FUNCTION public.payroll_compute(public.payroll_lines, boolean, boolean) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.attendance_summary(p_from date, p_to date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st jsonb := public.payroll_settings(); dh numeric := coalesce((st ->> 'daily_hours')::numeric, 8);
        sd numeric := coalesce((st ->> 'standard_days')::numeric, 26); paid jsonb := coalesce(st -> 'paid_leave_types', '[]'::jsonb);
        days_in numeric := (p_to - p_from + 1); grace numeric := coalesce((st ->> 'late_grace_minutes')::numeric, 15);
BEGIN
  IF NOT (public.app_is_hr() OR public.app_is_finance()) THEN RAISE EXCEPTION 'HR and finance only' USING ERRCODE = '42501'; END IF;
  IF p_to < p_from OR p_to - p_from > 62 THEN RAISE EXCEPTION 'Choose a period of up to two months' USING ERRCODE = '22023'; END IF;
  RETURN coalesce((
    WITH act AS (SELECT id, first_name || ' ' || last_name AS name, department, position FROM public.staff WHERE lower(coalesce(status, '')) = 'active'),
    roster AS (SELECT staff_id, shift_date AS d, min(start_time) AS st FROM public.staff_schedules
                WHERE shift_date BETWEEN p_from AND p_to AND status IN ('scheduled', 'completed', 'no-show') AND shift_type <> 'on_call' GROUP BY staff_id, shift_date),
    clock AS (SELECT staff_id, entry_date AS d,
                     min(entry_timestamp) FILTER (WHERE entry_type = 'in') AS t_in, max(entry_timestamp) FILTER (WHERE entry_type = 'out') AS t_out
                FROM public.time_entries WHERE entry_date BETWEEN p_from AND p_to GROUP BY staff_id, entry_date),
    day_hours AS (SELECT staff_id, d, t_in, (t_in IS NOT NULL) AS present,
                         CASE WHEN t_in IS NOT NULL AND t_out > t_in THEN round(extract(epoch FROM t_out - t_in) / 3600, 2) ELSE 0 END AS hrs FROM clock),
    lv AS (SELECT staff_id, generate_series(greatest(start_date, p_from), least(end_date, p_to), interval '1 day')::date AS d,
                  (leave_type = ANY (ARRAY(SELECT jsonb_array_elements_text(paid)))) AS is_paid
             FROM public.staff_leaves WHERE status = 'approved' AND end_date >= p_from AND start_date <= p_to),
    per AS (
      SELECT a.id, a.name, a.department, a.position,
        (SELECT count(*) FROM roster r WHERE r.staff_id = a.id) AS expected_days,
        (SELECT count(*) FROM day_hours h WHERE h.staff_id = a.id AND h.present) AS days_present,
        (SELECT coalesce(sum(hrs), 0) FROM day_hours h WHERE h.staff_id = a.id) AS hours_worked,
        (SELECT coalesce(sum(greatest(hrs - dh, 0)), 0) FROM day_hours h WHERE h.staff_id = a.id) AS overtime_clocked,
        (SELECT count(*) FROM roster r WHERE r.staff_id = a.id
            AND NOT EXISTS (SELECT 1 FROM day_hours h WHERE h.staff_id = a.id AND h.d = r.d AND h.present)
            AND NOT EXISTS (SELECT 1 FROM lv WHERE lv.staff_id = a.id AND lv.d = r.d)) AS absent_days,
        (SELECT coalesce(sum(floor(m)), 0) FROM (SELECT extract(epoch FROM ((h.t_in AT TIME ZONE 'Africa/Accra') - (r.d + r.st))) / 60 AS m
            FROM roster r JOIN day_hours h ON h.staff_id = r.staff_id AND h.d = r.d AND h.present WHERE r.staff_id = a.id) q WHERE m > grace) AS late_minutes,
        (SELECT count(*) FROM (SELECT extract(epoch FROM ((h.t_in AT TIME ZONE 'Africa/Accra') - (r.d + r.st))) / 60 AS m
            FROM roster r JOIN day_hours h ON h.staff_id = r.staff_id AND h.d = r.d AND h.present WHERE r.staff_id = a.id) q WHERE m > grace) AS late_days,
        (SELECT count(*) FROM lv WHERE lv.staff_id = a.id AND lv.is_paid) AS paid_leave_days,
        (SELECT count(*) FROM lv WHERE lv.staff_id = a.id AND NOT lv.is_paid) AS unpaid_leave_calendar_days,
        (SELECT count(*) FROM roster r JOIN lv ON lv.staff_id = a.id AND lv.d = r.d AND NOT lv.is_paid WHERE r.staff_id = a.id) AS unpaid_leave_rostered_days
      FROM act a)
    SELECT jsonb_agg(jsonb_build_object(
      'staff_id', id, 'name', name, 'department', department, 'position', position,
      'expected_days', expected_days, 'days_present', days_present, 'hours_worked', hours_worked, 'overtime_clocked', overtime_clocked,
      'absent_days', absent_days, 'late_minutes', late_minutes, 'late_days', late_days, 'paid_leave_days', paid_leave_days,
      'unpaid_leave_days', CASE WHEN expected_days > 0 THEN unpaid_leave_rostered_days ELSE round(unpaid_leave_calendar_days * sd / days_in, 2) END,
      'has_roster', expected_days > 0) ORDER BY name) FROM per), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION public.attendance_summary(date, date) TO authenticated;

CREATE OR REPLACE FUNCTION public.payroll_prepare(p_month date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m date := date_trunc('month', p_month)::date; run public.payroll_runs; a jsonb; h public.staff_hr; l public.payroll_lines; old public.payroll_lines;
        al numeric; tal numeric;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can prepare payroll' USING ERRCODE = '42501'; END IF;
  IF m > (now() AT TIME ZONE 'Africa/Accra')::date THEN RAISE EXCEPTION 'That month has not started' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.payroll_fn', '1', true);
  SELECT * INTO run FROM public.payroll_runs WHERE month = m FOR UPDATE;
  IF FOUND AND run.status <> 'draft' THEN RAISE EXCEPTION 'The % payroll is already %', to_char(m, 'Mon YYYY'), run.status USING ERRCODE = '22023'; END IF;
  IF NOT FOUND THEN INSERT INTO public.payroll_runs (month, prepared_by) VALUES (m, auth.uid()) RETURNING * INTO run; END IF;
  FOR a IN SELECT * FROM jsonb_array_elements(public.attendance_summary(m, (m + interval '1 month - 1 day')::date)) LOOP
    SELECT * INTO h FROM public.staff_hr WHERE staff_id = (a ->> 'staff_id')::uuid;
    CONTINUE WHEN NOT FOUND OR h.basic_salary <= 0;
    SELECT coalesce(sum((x ->> 'amount')::numeric), 0), coalesce(sum((x ->> 'amount')::numeric) FILTER (WHERE coalesce((x ->> 'taxable')::boolean, true)), 0)
      INTO al, tal FROM jsonb_array_elements(h.allowances) x;
    SELECT * INTO old FROM public.payroll_lines WHERE run_id = run.id AND staff_id = h.staff_id;
    l := ROW(coalesce(old.id, gen_random_uuid()), run.id, h.staff_id, a ->> 'name', a ->> 'department', a ->> 'position', h.ghana_card_no, h.ssnit_no, h.tin_no,
             h.bank_name, h.bank_account, h.basic_salary, al, tal, (a ->> 'expected_days')::numeric, (a ->> 'days_present')::numeric, (a ->> 'hours_worked')::numeric,
             (a ->> 'absent_days')::numeric, (a ->> 'unpaid_leave_days')::numeric, (a ->> 'paid_leave_days')::numeric, 0,
             (a ->> 'overtime_clocked')::numeric, coalesce(old.overtime_hours, 0), 0, coalesce(old.other_earnings, 0), coalesce(old.other_deductions, 0), old.note,
             0, 0, 0, 0, 0, 0, (a ->> 'late_minutes')::numeric, coalesce(old.late_waived, false), 0)::public.payroll_lines;
    l := public.payroll_compute(l, h.ssnit_applies, h.paye_applies);
    INSERT INTO public.payroll_lines SELECT l.*
      ON CONFLICT (run_id, staff_id) DO UPDATE SET name = EXCLUDED.name, department = EXCLUDED.department, position = EXCLUDED.position, ghana_card_no = EXCLUDED.ghana_card_no,
        ssnit_no = EXCLUDED.ssnit_no, tin_no = EXCLUDED.tin_no, bank_name = EXCLUDED.bank_name, bank_account = EXCLUDED.bank_account, basic = EXCLUDED.basic,
        allowances = EXCLUDED.allowances, taxable_allowances = EXCLUDED.taxable_allowances, expected_days = EXCLUDED.expected_days, days_present = EXCLUDED.days_present,
        hours_worked = EXCLUDED.hours_worked, absent_days = EXCLUDED.absent_days, unpaid_leave_days = EXCLUDED.unpaid_leave_days, paid_leave_days = EXCLUDED.paid_leave_days,
        absence_deduction = EXCLUDED.absence_deduction, late_minutes = EXCLUDED.late_minutes, late_deduction = EXCLUDED.late_deduction, overtime_clocked = EXCLUDED.overtime_clocked, overtime_pay = EXCLUDED.overtime_pay, gross = EXCLUDED.gross,
        ssnit_employee = EXCLUDED.ssnit_employee, ssnit_employer = EXCLUDED.ssnit_employer, taxable = EXCLUDED.taxable, paye = EXCLUDED.paye, net = EXCLUDED.net;
  END LOOP;
  -- staff who left the active list since the last refresh drop out of a draft
  DELETE FROM public.payroll_lines pl WHERE pl.run_id = run.id
     AND NOT EXISTS (SELECT 1 FROM public.staff s WHERE s.id = pl.staff_id AND lower(coalesce(s.status, '')) = 'active');
  PERFORM public.payroll_totals(run.id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN run.id;
END $$;


CREATE OR REPLACE FUNCTION public.payroll_adjust_line(p_line uuid, p_overtime_hours numeric, p_other_earnings numeric, p_other_deductions numeric, p_note text)
RETURNS public.payroll_lines LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE l public.payroll_lines; r public.payroll_runs; h public.staff_hr;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can adjust payroll' USING ERRCODE = '42501'; END IF;
  SELECT * INTO l FROM public.payroll_lines WHERE id = p_line FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll line not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = l.run_id;
  IF r.status <> 'draft' THEN RAISE EXCEPTION 'The payroll is % and can no longer be changed', r.status USING ERRCODE = '22023'; END IF;
  IF coalesce(p_overtime_hours, 0) < 0 OR coalesce(p_other_earnings, 0) < 0 OR coalesce(p_other_deductions, 0) < 0 THEN
    RAISE EXCEPTION 'Amounts cannot be negative' USING ERRCODE = '22023'; END IF;
  IF (coalesce(p_other_earnings, 0) > 0 OR coalesce(p_other_deductions, 0) > 0 OR coalesce(p_overtime_hours, 0) > 0) AND length(btrim(coalesce(p_note, ''))) < 3 THEN
    RAISE EXCEPTION 'Say why (overtime, bonus or deduction needs a note)' USING ERRCODE = '22023'; END IF;
  SELECT * INTO h FROM public.staff_hr WHERE staff_id = l.staff_id;
  l.overtime_hours := coalesce(p_overtime_hours, 0); l.other_earnings := coalesce(p_other_earnings, 0);
  l.other_deductions := coalesce(p_other_deductions, 0); l.note := nullif(btrim(p_note), '');
  l := public.payroll_compute(l, h.ssnit_applies, h.paye_applies);
  PERFORM set_config('app.payroll_fn', '1', true);
  UPDATE public.payroll_lines SET overtime_hours = l.overtime_hours, overtime_pay = l.overtime_pay, other_earnings = l.other_earnings, other_deductions = l.other_deductions,
         note = l.note, absence_deduction = l.absence_deduction, late_deduction = l.late_deduction, gross = l.gross, ssnit_employee = l.ssnit_employee, ssnit_employer = l.ssnit_employer,
         taxable = l.taxable, paye = l.paye, net = l.net WHERE id = p_line RETURNING * INTO l;
  PERFORM public.payroll_totals(l.run_id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN l;
END $$;


-- HR: waive (or restore) a line's lateness. Waiving needs a reason.
CREATE OR REPLACE FUNCTION public.payroll_waive_late(p_line uuid, p_waive boolean, p_note text) RETURNS public.payroll_lines
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE l public.payroll_lines; r public.payroll_runs; h public.staff_hr;
BEGIN
  IF NOT public.app_is_hr() THEN RAISE EXCEPTION 'Only HR can waive lateness' USING ERRCODE = '42501'; END IF;
  SELECT * INTO l FROM public.payroll_lines WHERE id = p_line FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll line not found' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = l.run_id;
  IF r.status <> 'draft' THEN RAISE EXCEPTION 'The payroll is % and can no longer be changed', r.status USING ERRCODE = '22023'; END IF;
  IF p_waive AND length(btrim(coalesce(p_note, ''))) < 3 THEN RAISE EXCEPTION 'Say why the lateness is waived' USING ERRCODE = '22023'; END IF;
  SELECT * INTO h FROM public.staff_hr WHERE staff_id = l.staff_id;
  l.late_waived := p_waive; l.note := CASE WHEN p_waive THEN btrim(p_note) ELSE l.note END;
  l := public.payroll_compute(l, h.ssnit_applies, h.paye_applies);
  PERFORM set_config('app.payroll_fn', '1', true);
  UPDATE public.payroll_lines SET late_waived = l.late_waived, late_deduction = l.late_deduction, note = l.note, gross = l.gross, ssnit_employee = l.ssnit_employee,
         ssnit_employer = l.ssnit_employer, taxable = l.taxable, paye = l.paye, net = l.net WHERE id = p_line RETURNING * INTO l;
  PERFORM public.payroll_totals(l.run_id);
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN l;
END $$;
GRANT EXECUTE ON FUNCTION public.payroll_waive_late(uuid, boolean, text) TO authenticated;

-- Emergency contacts: copy any that are not in the HR record yet, then keep them off the staff table.
UPDATE public.staff_hr h SET emergency_name = coalesce(h.emergency_name, nullif(btrim(coalesce(s.emergency_contact, s.emergency_contact_name, '')), '')),
       emergency_phone = coalesce(h.emergency_phone, nullif(btrim(coalesce(s.emergency_phone, s.emergency_contact_phone, '')), ''))
  FROM public.staff s WHERE s.id = h.staff_id;
UPDATE public.staff SET emergency_contact = NULL, emergency_phone = NULL, emergency_contact_name = NULL, emergency_contact_phone = NULL
 WHERE emergency_contact IS NOT NULL OR emergency_phone IS NOT NULL OR emergency_contact_name IS NOT NULL OR emergency_contact_phone IS NOT NULL;
CREATE OR REPLACE FUNCTION public.staff_strip_pay() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  NEW.salary := NULL; NEW.national_id := NULL; NEW.bank_account := NULL; NEW.hourly_rate := NULL;
  NEW.emergency_contact := NULL; NEW.emergency_phone := NULL; NEW.emergency_contact_name := NULL; NEW.emergency_contact_phone := NULL;
  RETURN NEW;
END $$;

-- ===== 20261204_own_orders_only =====
-- =====================================================================================
-- Restaurant orders: a staff member can only change or delete an order they took themselves.
--   * Managers (admin, administrator, manager) and the F&B manager can change any order.
--   * Applies to the order and to its lines (adding, changing or removing items), so an order cannot be emptied line by line either.
--   * Still allowed for anyone: settling a room-charge order at checkout, and the kitchen page moving a ticket along (both go through
--     functions that run with their own rights). Orders with no waiter recorded (old data) stay open to everyone.
-- Enforced for the API roles only, so the system's own routines (End of Day, checkout) are not affected.
-- Safe to run more than once. Needs 20261126 (End of Day) and 20261130 (kitchen).
-- =====================================================================================

CREATE OR REPLACE FUNCTION public.can_change_order_of(p_server uuid) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT auth.uid() IS NULL OR p_server IS NULL OR p_server = auth.uid()
      OR public.app_is_manager() OR coalesce(public.app_role(), '') = 'fb_manager';
$$;
GRANT EXECUTE ON FUNCTION public.can_change_order_of(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.restaurant_orders_owner_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END; END IF;
  -- settling a room charge at checkout: only the payment fields change
  IF TG_OP = 'UPDATE' AND OLD.payment_method = 'room_charge' AND coalesce(OLD.payment_status, 'unpaid') = 'unpaid'
     AND NEW.total_amount IS NOT DISTINCT FROM OLD.total_amount AND NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;
  IF NOT public.can_change_order_of(OLD.server_id) THEN
    RAISE EXCEPTION 'This order was taken by %. Only that person or a manager can % it.', coalesce(OLD.server_name, 'a colleague'),
      CASE WHEN TG_OP = 'DELETE' THEN 'delete' ELSE 'change' END USING ERRCODE = '42501';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS restaurant_orders_owner_trg ON public.restaurant_orders;
CREATE TRIGGER restaurant_orders_owner_trg BEFORE UPDATE OR DELETE ON public.restaurant_orders FOR EACH ROW EXECUTE FUNCTION public.restaurant_orders_owner_guard();

CREATE OR REPLACE FUNCTION public.restaurant_order_items_owner_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE o RECORD; oid uuid := CASE WHEN TG_OP = 'DELETE' THEN OLD.order_id ELSE NEW.order_id END;
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END; END IF;
  -- a line being added to an order that is still being created by its own waiter is that waiter's; anyone else adding to it is changing it
  SELECT server_id, server_name INTO o FROM public.restaurant_orders WHERE id = oid;
  IF FOUND AND NOT public.can_change_order_of(o.server_id) THEN
    RAISE EXCEPTION 'This order was taken by %. Only that person or a manager can change its items.', coalesce(o.server_name, 'a colleague') USING ERRCODE = '42501';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS restaurant_order_items_owner_trg ON public.restaurant_order_items;
CREATE TRIGGER restaurant_order_items_owner_trg BEFORE INSERT OR UPDATE OR DELETE ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.restaurant_order_items_owner_guard();

-- ===== 20261205_room_rates_stay_types =====
-- Room rates and stay types.
--   * stay_types: overnight, day use (one flat charge for a few hours), long stay (cheaper per night, minimum nights).
--   * room_rates: a rate card, one price per room type and stay type. Only managers change it, every change is logged.
--   * Reservations and walk-in guests carry a stay type; the price is stamped by the server from the rate card,
--     so a client can no longer type its own price. The checkout bill follows the booked rate and stay type.

CREATE TABLE IF NOT EXISTS public.stay_types (
  code       TEXT PRIMARY KEY CHECK (code ~ '^[a-z][a-z0-9_]*$'),
  name       TEXT NOT NULL,
  kind       TEXT NOT NULL CHECK (kind IN ('nightly', 'flat')),
  max_hours  NUMERIC CHECK (max_hours IS NULL OR max_hours > 0),     -- flat stays: longest time covered by the flat charge
  min_nights INTEGER NOT NULL DEFAULT 1 CHECK (min_nights >= 1),     -- nightly stays: fewer nights are billed at the overnight rate
  sort_order INTEGER NOT NULL DEFAULT 0,
  is_active  BOOLEAN NOT NULL DEFAULT true,
  CHECK (kind <> 'flat' OR max_hours IS NOT NULL)
);
INSERT INTO public.stay_types (code, name, kind, max_hours, min_nights, sort_order) VALUES
  ('overnight', 'Overnight', 'nightly', NULL, 1, 1),
  ('day_use',   'Day use',   'flat',    10,   1, 2),
  ('long_stay', 'Long stay', 'nightly', NULL, 7, 3)
ON CONFLICT (code) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.room_rates (
  room_type  TEXT NOT NULL,
  stay_type  TEXT NOT NULL REFERENCES public.stay_types(code),
  rate       NUMERIC(12,2) NOT NULL CHECK (rate > 0),
  updated_by UUID, updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (room_type, stay_type)
);
CREATE TABLE IF NOT EXISTS public.room_rates_log (
  id BIGSERIAL PRIMARY KEY, room_type TEXT NOT NULL, stay_type TEXT NOT NULL,
  old_rate NUMERIC(12,2), new_rate NUMERIC(12,2), changed_by UUID, changed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Start the rate card from what the rooms already charge.
INSERT INTO public.room_rates (room_type, stay_type, rate)
SELECT type, 'overnight', max(price) FROM public.rooms WHERE type IS NOT NULL AND price > 0 GROUP BY type
ON CONFLICT DO NOTHING;

ALTER TABLE public.stay_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.room_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.room_rates_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS stay_types_read ON public.stay_types;
CREATE POLICY stay_types_read ON public.stay_types FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS room_rates_read ON public.room_rates;
CREATE POLICY room_rates_read ON public.room_rates FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS room_rates_log_read ON public.room_rates_log;
CREATE POLICY room_rates_log_read ON public.room_rates_log FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE ALL ON public.stay_types, public.room_rates, public.room_rates_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.stay_types, public.room_rates TO authenticated;
GRANT SELECT ON public.room_rates_log TO authenticated;

-- Rate card changes only through these functions (managers).
CREATE OR REPLACE FUNCTION public.room_rate_set(p_room_type text, p_stay_type text, p_rate numeric) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE old_rate numeric;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can change room rates' USING ERRCODE = '42501'; END IF;
  IF nullif(btrim(p_room_type), '') IS NULL THEN RAISE EXCEPTION 'Room type is required' USING ERRCODE = '22023'; END IF;
  IF p_rate IS NULL OR p_rate <= 0 THEN RAISE EXCEPTION 'The rate must be more than zero' USING ERRCODE = '22023'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.stay_types WHERE code = p_stay_type) THEN RAISE EXCEPTION 'Unknown stay type' USING ERRCODE = '22023'; END IF;
  SELECT rate INTO old_rate FROM public.room_rates WHERE room_type = p_room_type AND stay_type = p_stay_type;
  INSERT INTO public.room_rates (room_type, stay_type, rate, updated_by, updated_at)
  VALUES (p_room_type, p_stay_type, round(p_rate, 2), auth.uid(), now())
  ON CONFLICT (room_type, stay_type) DO UPDATE SET rate = EXCLUDED.rate, updated_by = auth.uid(), updated_at = now();
  INSERT INTO public.room_rates_log (room_type, stay_type, old_rate, new_rate, changed_by) VALUES (p_room_type, p_stay_type, old_rate, round(p_rate, 2), auth.uid());
  -- Keep the room list price in step with the overnight rate, since older screens still show it.
  IF p_stay_type = 'overnight' THEN UPDATE public.rooms SET price = round(p_rate, 2) WHERE type = p_room_type; END IF;
END $$;

CREATE OR REPLACE FUNCTION public.room_rate_remove(p_room_type text, p_stay_type text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE old_rate numeric;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can change room rates' USING ERRCODE = '42501'; END IF;
  IF p_stay_type = 'overnight' THEN RAISE EXCEPTION 'The overnight rate cannot be removed' USING ERRCODE = '22023'; END IF;
  DELETE FROM public.room_rates WHERE room_type = p_room_type AND stay_type = p_stay_type RETURNING rate INTO old_rate;
  IF old_rate IS NOT NULL THEN INSERT INTO public.room_rates_log (room_type, stay_type, old_rate, new_rate, changed_by) VALUES (p_room_type, p_stay_type, old_rate, NULL, auth.uid()); END IF;
END $$;

CREATE OR REPLACE FUNCTION public.stay_type_save(p_code text, p_name text, p_kind text, p_max_hours numeric, p_min_nights integer, p_active boolean DEFAULT true) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can change stay types' USING ERRCODE = '42501'; END IF;
  IF p_code = 'overnight' AND (p_kind <> 'nightly' OR NOT coalesce(p_active, true)) THEN RAISE EXCEPTION 'Overnight is the standard stay and stays active' USING ERRCODE = '22023'; END IF;
  INSERT INTO public.stay_types (code, name, kind, max_hours, min_nights, is_active, sort_order)
  VALUES (p_code, btrim(p_name), p_kind, CASE WHEN p_kind = 'flat' THEN p_max_hours END, greatest(1, coalesce(p_min_nights, 1)), coalesce(p_active, true),
          (SELECT coalesce(max(sort_order), 0) + 1 FROM public.stay_types))
  ON CONFLICT (code) DO UPDATE SET name = EXCLUDED.name, kind = EXCLUDED.kind, max_hours = EXCLUDED.max_hours,
                                   min_nights = EXCLUDED.min_nights, is_active = EXCLUDED.is_active;
END $$;

-- The rate for a room (id) and stay type; NULL when the card has none.
CREATE OR REPLACE FUNCTION public.room_rate_for(p_room bigint, p_stay_type text) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT rr.rate FROM public.rooms r JOIN public.room_rates rr ON rr.room_type = r.type AND rr.stay_type = coalesce(p_stay_type, 'overnight')
   WHERE r.id = p_room;
$$;

-- What the screens show before a booking is saved; the saved price is stamped by the server again.
CREATE OR REPLACE FUNCTION public.quote_stay(p_room bigint, p_stay_type text, p_nights integer DEFAULT 1) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE st public.stay_types%ROWTYPE; rate numeric; n integer := greatest(1, coalesce(p_nights, 1));
BEGIN
  SELECT * INTO st FROM public.stay_types WHERE code = coalesce(p_stay_type, 'overnight');
  IF st.code IS NULL THEN RAISE EXCEPTION 'Unknown stay type' USING ERRCODE = '22023'; END IF;
  rate := coalesce(public.room_rate_for(p_room, st.code), CASE WHEN st.code = 'overnight' THEN (SELECT price FROM public.rooms WHERE id = p_room) END);
  IF rate IS NULL OR rate <= 0 THEN RAISE EXCEPTION 'No % rate is set for this room type', st.name USING ERRCODE = '22023'; END IF;
  IF st.kind = 'flat' THEN n := 1; END IF;
  RETURN jsonb_build_object('stay_type', st.code, 'stay_name', st.name, 'kind', st.kind, 'rate', rate, 'nights', n, 'total', round(rate * n, 2),
                            'max_hours', st.max_hours, 'min_nights', st.min_nights,
                            'note', CASE WHEN st.kind = 'nightly' AND st.min_nights > n THEN format('Minimum %s nights; fewer are charged at the overnight rate', st.min_nights) END);
END $$;

ALTER TABLE public.reservations ADD COLUMN IF NOT EXISTS stay_type TEXT NOT NULL DEFAULT 'overnight' REFERENCES public.stay_types(code);
ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS stay_type TEXT NOT NULL DEFAULT 'overnight' REFERENCES public.stay_types(code);
ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS agreed_rate NUMERIC(12,2);

-- The server sets the price of a booking from the rate card.
CREATE OR REPLACE FUNCTION public.stamp_reservation_rate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rate numeric;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.room_id IS NOT DISTINCT FROM OLD.room_id AND NEW.stay_type IS NOT DISTINCT FROM OLD.stay_type THEN
    -- Same room and stay type: the price only changes with the rate card, never from a form.
    IF NEW.room_price IS DISTINCT FROM OLD.room_price AND auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN NEW.room_price := OLD.room_price; END IF;
    RETURN NEW;
  END IF;
  IF NEW.room_id IS NULL THEN RETURN NEW; END IF;
  rate := public.room_rate_for(NEW.room_id, NEW.stay_type);
  IF rate IS NULL AND coalesce(NEW.stay_type, 'overnight') = 'overnight' THEN SELECT price INTO rate FROM public.rooms WHERE id = NEW.room_id; END IF;
  IF rate IS NULL OR rate <= 0 THEN RAISE EXCEPTION 'No % rate is set for this room type', coalesce(NEW.stay_type, 'overnight') USING ERRCODE = '22023'; END IF;
  NEW.room_price := rate;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stamp_reservation_rate_trg ON public.reservations;
CREATE TRIGGER stamp_reservation_rate_trg BEFORE INSERT OR UPDATE ON public.reservations FOR EACH ROW EXECUTE FUNCTION public.stamp_reservation_rate();

CREATE OR REPLACE FUNCTION public.stamp_guest_rate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rid bigint; rate numeric;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.room IS NOT DISTINCT FROM OLD.room AND NEW.stay_type IS NOT DISTINCT FROM OLD.stay_type THEN
    IF NEW.agreed_rate IS DISTINCT FROM OLD.agreed_rate AND auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN NEW.agreed_rate := OLD.agreed_rate; END IF;
    RETURN NEW;
  END IF;
  rid := CASE WHEN NEW.room ~ '^[0-9]+$' THEN NEW.room::bigint END;
  IF rid IS NULL THEN RETURN NEW; END IF;
  rate := public.room_rate_for(rid, NEW.stay_type);
  IF rate IS NULL AND coalesce(NEW.stay_type, 'overnight') = 'overnight' THEN SELECT price INTO rate FROM public.rooms WHERE id = rid; END IF;
  IF rate IS NULL OR rate <= 0 THEN RAISE EXCEPTION 'No % rate is set for this room type', coalesce(NEW.stay_type, 'overnight') USING ERRCODE = '22023'; END IF;
  NEW.agreed_rate := rate;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stamp_guest_rate_trg ON public.guests;
CREATE TRIGGER stamp_guest_rate_trg BEFORE INSERT OR UPDATE ON public.guests FOR EACH ROW EXECUTE FUNCTION public.stamp_guest_rate();

-- Checkout bills the rate and stay type agreed at booking.
CREATE OR REPLACE FUNCTION public.checkout_folio_before_billing(p_room BIGINT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  room_row public.rooms%ROWTYPE;
  guest_row public.guests%ROWTYPE;
  reservation_row public.reservations%ROWTYPE;
  stay UUID; arrived TIMESTAMPTZ; nights INTEGER; stype TEXT; agreed NUMERIC; rate NUMERIC; srow public.stay_types%ROWTYPE; elapsed_h NUMERIC; deposit NUMERIC; deposit_payment UUID; charges JSONB; extras NUMERIC;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO room_row FROM public.rooms WHERE id = p_room;
  SELECT * INTO guest_row FROM public.guests
   WHERE room = p_room::TEXT AND status = 'Checked In' ORDER BY created_at DESC, id LIMIT 1;
  SELECT * INTO reservation_row FROM public.reservations
   WHERE room_id = p_room AND status = 'Checked In' ORDER BY check_in_date DESC, id LIMIT 1;
  stay := coalesce(guest_row.folio_stay_id, reservation_row.id);
  arrived := coalesce(guest_row.folio_started_at, reservation_row.check_in_date);
  IF room_row.id IS NULL OR stay IS NULL OR arrived IS NULL THEN
    RAISE EXCEPTION 'There is no active stay in this room' USING ERRCODE = '22023';
  END IF;
  nights := greatest(1, ceil(extract(epoch FROM (now() - arrived)) / 86400)::INTEGER);
  -- The stay type and the rate agreed when the guest booked or checked in. A reservation wins over the walk-in record.
  elapsed_h := extract(epoch FROM (now() - arrived)) / 3600;
  IF reservation_row.id IS NOT NULL THEN stype := reservation_row.stay_type; agreed := nullif(reservation_row.room_price, 0);
  ELSE stype := guest_row.stay_type; agreed := nullif(guest_row.agreed_rate, 0); END IF;
  stype := coalesce(stype, 'overnight'); agreed := coalesce(agreed, room_row.price); rate := agreed;
  SELECT * INTO srow FROM public.stay_types WHERE code = stype;
  IF srow.kind = 'flat' THEN
    IF elapsed_h <= srow.max_hours THEN nights := 1;                                     -- one flat charge
    ELSE rate := coalesce(public.room_rate_for(p_room, 'overnight'), room_row.price); stype := 'overnight'; END IF;   -- stayed past the day-use limit: billed by the night
  ELSIF srow.min_nights > 1 AND nights < srow.min_nights THEN
    rate := coalesce(public.room_rate_for(p_room, 'overnight'), room_row.price); stype := 'overnight';                 -- left before the long-stay minimum
  END IF;

  SELECT p.amount, p.id INTO deposit, deposit_payment
    FROM public.checkin_records c
    LEFT JOIN public.payments p ON p.source_table = 'checkin_records' AND p.source_id = c.id::TEXT
   WHERE c.room_id = p_room AND p.id IS NOT NULL AND NOT EXISTS (
     SELECT 1 FROM public.checkout_settlements s WHERE s.deposit_payment_id = p.id
        OR (s.stay_id IS NULL AND s.room_id = p_room AND s.deposit_paid > 0 AND s.created_at >= c.created_at)
   )
     AND (guest_row.id IS NULL OR c.created_at <= greatest(guest_row.created_at, guest_row.folio_started_at) + interval '10 minutes') AND (
     (c.reservation_id = reservation_row.id AND c.created_at >= reservation_row.created_at)
     OR (guest_row.id IS NOT NULL AND c.guest_name = guest_row.name AND c.created_at >= greatest(guest_row.created_at, guest_row.folio_started_at) - interval '10 minutes')
   )
   ORDER BY c.created_at DESC LIMIT 1;

  SELECT coalesce(jsonb_agg(line ORDER BY source, id), '[]'::JSONB), coalesce(sum(amount), 0)
    INTO charges, extras
  FROM (
    SELECT 'restaurant' AS source, o.id::TEXT AS id, o.total_amount AS amount,
           jsonb_build_object('source','restaurant','source_id',o.id,'description','Room service','amount',o.total_amount) AS line
      FROM public.restaurant_orders o
     WHERE o.order_type = 'room-service' AND o.room_number = room_row.room_number
       AND o.payment_status IS DISTINCT FROM 'paid' AND o.status <> 'cancelled'
       AND o.created_at >= arrived AND o.total_amount > 0
    UNION ALL
    SELECT 'service', r.id::TEXT, s.price,
           jsonb_build_object('source','service','source_id',r.id,'description',r.service_name,'amount',s.price)
      FROM public.service_requests r JOIN public.services s ON s.id = r.service_id
     WHERE r.status = 'Completed' AND regexp_replace(lower(btrim(r.room)), '^room[[:space:]]*', '') IN (p_room::TEXT, room_row.room_number::TEXT)
       AND coalesce(r.created_at, r.requested_at) >= arrived AND s.price > 0
  ) billable;

  RETURN jsonb_build_object('stay_id', stay, 'guest_id', guest_row.id, 'reservation_id', reservation_row.id,
    'guest_name', coalesce(guest_row.name, reservation_row.guest_name), 'room_number', room_row.room_number,
    'check_in_date', arrived, 'check_out_date', now(), 'nights', nights, 'room_rate', rate, 'stay_type', stype,
    'room_total', round(nights * rate, 2), 'extras', charges, 'extras_total', extras,
    'deposit_paid', coalesce(deposit, 0), 'deposit_payment_id', deposit_payment, 'can_confirm_payment', public.app_is_finance());
END $$;

GRANT EXECUTE ON FUNCTION public.room_rate_set(text, text, numeric), public.room_rate_remove(text, text),
  public.stay_type_save(text, text, text, numeric, integer, boolean), public.room_rate_for(bigint, text), public.quote_stay(bigint, text, integer) TO authenticated;

-- ===== 20261206_stock_sheet_kitchen_alerts_clock_in =====
-- =====================================================================================
-- 1. Clock-in fix: a signed-in staff member with no staff record gets one made for them by the server
--    (the old screen inserted into the staff table directly, which only managers may do).
-- 2. End of Day stock sheet for a bar/store location: opening stock, received, sold, transferred out,
--    remaining (system) and the physical count with its variance.
-- 3. Kitchen alerts: a new kitchen order notifies the kitchen; a ticket marked ready notifies the waiter who took the order.
-- Safe to run more than once. Needs 20261130 (kitchen) and the notifications table.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- 1. My staff record
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.my_staff_profile() RETURNS public.staff
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE me uuid := auth.uid(); s public.staff; p public.user_profiles; em text; fn text; ln text;
BEGIN
  IF me IS NULL OR NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  SELECT * INTO s FROM public.staff WHERE user_id = me ORDER BY created_at LIMIT 1;
  IF FOUND THEN RETURN s; END IF;
  SELECT email INTO em FROM auth.users WHERE id = me;
  SELECT * INTO p FROM public.user_profiles WHERE user_id = me;
  -- a record made by HR with the same email and not yet linked to a login
  UPDATE public.staff SET user_id = me WHERE user_id IS NULL AND em IS NOT NULL AND lower(email) = lower(em) RETURNING * INTO s;
  IF FOUND THEN RETURN s; END IF;
  IF em IS NOT NULL AND EXISTS (SELECT 1 FROM public.staff WHERE lower(email) = lower(em)) THEN
    RAISE EXCEPTION 'Your email is already on another staff record. Ask HR to link it to your login.' USING ERRCODE = '23505';
  END IF;
  fn := coalesce(nullif(split_part(btrim(coalesce(p.full_name, '')), ' ', 1), ''), 'Staff');
  ln := btrim(substr(btrim(coalesce(p.full_name, '')), length(split_part(btrim(coalesce(p.full_name, '')), ' ', 1)) + 1));
  INSERT INTO public.staff (user_id, first_name, last_name, email, position, department, status, hire_date)
  VALUES (me, fn, ln, coalesce(em, me::text || '@staff.local'), coalesce(nullif(p.position, ''), 'Staff'), coalesce(nullif(p.department, ''), 'General'), 'Active', current_date)
  RETURNING * INTO s;
  RETURN s;
END $$;
REVOKE ALL ON FUNCTION public.my_staff_profile() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_staff_profile() TO authenticated;

-- ---------------------------------------------------------------------------
-- 2. End of Day stock sheet (per stock location, e.g. a bar)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.day_stock_counts (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_date    DATE NOT NULL,
  department       TEXT NOT NULL,
  item_id          UUID NOT NULL REFERENCES public.inventory_items(id),
  system_remaining NUMERIC(12,2) NOT NULL,      -- what the books said was left when it was counted
  counted          NUMERIC(12,2) NOT NULL CHECK (counted >= 0),
  variance         NUMERIC(12,2) NOT NULL,      -- counted minus system_remaining; negative is a shortage
  note             TEXT,
  counted_by       UUID NOT NULL DEFAULT auth.uid(),
  counted_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS day_stock_counts_lookup ON public.day_stock_counts (business_date, department, item_id, counted_at DESC);
ALTER TABLE public.day_stock_counts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.day_stock_counts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.day_stock_counts TO authenticated;
DROP POLICY IF EXISTS day_stock_counts_read ON public.day_stock_counts;
CREATE POLICY day_stock_counts_read ON public.day_stock_counts FOR SELECT TO authenticated USING (public.app_is_active_staff());
DROP TRIGGER IF EXISTS day_stock_counts_immutable ON public.day_stock_counts;
CREATE TRIGGER day_stock_counts_immutable BEFORE UPDATE OR DELETE ON public.day_stock_counts FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

-- The stock locations that hold stock (bars, supermarket, housekeeping...).
CREATE OR REPLACE FUNCTION public.stock_locations() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE WHEN public.app_is_active_staff() THEN coalesce(array_agg(DISTINCT department_name ORDER BY department_name), '{}') END FROM public.department_stock;
$$;

-- One row per item for a location and business day. Opening and remaining are worked back from today's stock
-- using the movements recorded (sales, transfers in and out), so past days are shown as they stood.
CREATE OR REPLACE FUNCTION public.stock_day_rows(p_date date, p_department text)
RETURNS TABLE (item_id uuid, item_name text, unit text, unit_cost numeric, opening numeric, received numeric, sold numeric, transferred_out numeric,
               remaining numeric, counted numeric, variance numeric, counted_at timestamptz, counted_by uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH mv AS (
    SELECT t.item_id,
           (t.transaction_date AT TIME ZONE 'Africa/Accra')::date AS d,
           CASE WHEN t.transaction_type = 'sale' AND t.department_name = p_department THEN -t.quantity
                WHEN t.transaction_type = 'transfer_out' AND t.transfer_from = p_department THEN -t.quantity
                WHEN t.transaction_type = 'transfer_out' AND t.transfer_to = p_department THEN t.quantity END AS delta,
           CASE WHEN t.transaction_type = 'sale' AND t.department_name = p_department THEN t.quantity ELSE 0 END AS sold,
           CASE WHEN t.transaction_type = 'transfer_out' AND t.transfer_to = p_department THEN t.quantity ELSE 0 END AS rec,
           CASE WHEN t.transaction_type = 'transfer_out' AND t.transfer_from = p_department THEN t.quantity ELSE 0 END AS outq
    FROM public.inventory_transactions t
    WHERE (t.department_name = p_department OR t.transfer_from = p_department OR t.transfer_to = p_department)
      AND t.transaction_type IN ('sale', 'transfer_out')
  ), agg AS (
    SELECT item_id,
           coalesce(sum(delta) FILTER (WHERE d > p_date), 0) AS after_delta,
           coalesce(sum(sold) FILTER (WHERE d = p_date), 0) AS sold,
           coalesce(sum(rec) FILTER (WHERE d = p_date), 0) AS rec,
           coalesce(sum(outq) FILTER (WHERE d = p_date), 0) AS outq
    FROM mv GROUP BY item_id
  ), base AS (
    SELECT i.id AS item_id, i.name, i.unit_of_measure, i.unit_cost,
           coalesce(ds.current_stock, 0) - coalesce(a.after_delta, 0) AS remaining,
           coalesce(a.sold, 0) AS sold, coalesce(a.rec, 0) AS rec, coalesce(a.outq, 0) AS outq
    FROM public.inventory_items i
    LEFT JOIN public.department_stock ds ON ds.item_id = i.id AND ds.department_name = p_department
    LEFT JOIN agg a ON a.item_id = i.id
    WHERE ds.item_id IS NOT NULL OR a.item_id IS NOT NULL
  ), latest AS (
    SELECT DISTINCT ON (c.item_id) c.item_id, c.counted, c.variance, c.counted_at, c.counted_by
    FROM public.day_stock_counts c WHERE c.business_date = p_date AND c.department = p_department
    ORDER BY c.item_id, c.counted_at DESC
  )
  SELECT b.item_id, b.name, b.unit_of_measure, b.unit_cost,
         round(b.remaining - b.rec + b.sold + b.outq, 2), round(b.rec, 2), round(b.sold, 2), round(b.outq, 2),
         round(b.remaining, 2), l.counted, l.variance, l.counted_at, l.counted_by
  FROM base b LEFT JOIN latest l ON l.item_id = b.item_id
  ORDER BY b.name;
$$;
REVOKE ALL ON FUNCTION public.stock_day_rows(date, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.stock_day_sheet(p_date date, p_department text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF p_department IS NULL OR btrim(p_department) = '' THEN RAISE EXCEPTION 'Choose a stock location' USING ERRCODE = '22023'; END IF;
  RETURN jsonb_build_object('date', p_date, 'department', p_department, 'rows', coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'item_id', r.item_id, 'name', r.item_name, 'unit', r.unit, 'unit_cost', r.unit_cost, 'opening', r.opening, 'received', r.received,
      'sold', r.sold, 'transferred_out', r.transferred_out, 'remaining', r.remaining, 'counted', r.counted, 'variance', r.variance,
      'variance_value', CASE WHEN r.variance IS NULL THEN NULL ELSE round(r.variance * coalesce(r.unit_cost, 0), 2) END,
      'counted_at', r.counted_at, 'counted_by_name', public.waiter_name_of(r.counted_by)) ORDER BY r.item_name)
    FROM public.stock_day_rows(p_date, p_department) r), '[]'::jsonb));
END $$;

-- Record the physical count at the end of the day. p_counts: [{"item_id": "...", "counted": 12, "note": "..."}].
CREATE OR REPLACE FUNCTION public.record_day_stock_count(p_date date, p_department text, p_counts jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c jsonb; r record; cid uuid; today date := (now() AT TIME ZONE 'Africa/Accra')::date; saved integer := 0; short integer := 0; cnt numeric;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF p_date IS NULL OR p_date > today THEN RAISE EXCEPTION 'Choose today or an earlier day' USING ERRCODE = '22023'; END IF;
  IF p_date < today - 1 AND NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can count for an earlier day' USING ERRCODE = '42501'; END IF;
  IF jsonb_typeof(p_counts) <> 'array' OR jsonb_array_length(p_counts) = 0 THEN RAISE EXCEPTION 'Enter at least one count' USING ERRCODE = '22023'; END IF;
  FOR c IN SELECT * FROM jsonb_array_elements(p_counts) LOOP
    cnt := (c ->> 'counted')::numeric;
    IF cnt IS NULL OR cnt < 0 OR cnt <> round(cnt, 2) THEN RAISE EXCEPTION 'Counts must be zero or more' USING ERRCODE = '22023'; END IF;
    SELECT * INTO r FROM public.stock_day_rows(p_date, p_department) x WHERE x.item_id = (c ->> 'item_id')::uuid;
    IF NOT FOUND THEN RAISE EXCEPTION 'That item is not stocked at %', p_department USING ERRCODE = '22023'; END IF;
    INSERT INTO public.day_stock_counts (business_date, department, item_id, system_remaining, counted, variance, note, counted_by)
    VALUES (p_date, p_department, r.item_id, r.remaining, cnt, round(cnt - r.remaining, 2), nullif(btrim(c ->> 'note'), ''), auth.uid()) RETURNING id INTO cid;
    saved := saved + 1;
    IF cnt < r.remaining THEN
      short := short + 1;
      INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
      VALUES ('day_stock:' || cid, 'stock_shortage', 'high', 'day_stock_counts', cid::text, auth.uid(), round(cnt - r.remaining, 2),
              format('%s at %s on %s: counted %s but the books show %s left (short %s)', r.item_name, p_department, p_date, cnt, r.remaining, round(r.remaining - cnt, 2)))
      ON CONFLICT (flag_key) DO NOTHING;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('saved', saved, 'shortages', short);
END $$;
GRANT EXECUTE ON FUNCTION public.stock_locations(), public.stock_day_sheet(date, text), public.record_day_stock_count(date, text, jsonb) TO authenticated;

-- ---------------------------------------------------------------------------
-- 3. Kitchen alerts
-- ---------------------------------------------------------------------------
-- Add (or extend, if one for this order was sent in the last half minute) a notification for each recipient.
CREATE OR REPLACE FUNCTION public.kitchen_alert(p_users uuid[], p_kind text, p_order uuid, p_title text, p_line text, p_type text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE u uuid; n public.notifications;
BEGIN
  FOREACH u IN ARRAY coalesce(p_users, '{}') LOOP
    SELECT * INTO n FROM public.notifications
     WHERE user_id = u AND data ->> 'kind' = p_kind AND data ->> 'order_id' = p_order::text AND created_at > now() - interval '30 seconds'
     ORDER BY created_at DESC LIMIT 1;
    IF FOUND THEN
      UPDATE public.notifications SET body = body || E'\n' || p_line WHERE id = n.id;
    ELSE
      INSERT INTO public.notifications (user_id, title, body, type, data, url)
      VALUES (u, p_title, p_line, p_type, jsonb_build_object('kind', p_kind, 'order_id', p_order), '/restaurant');
    END IF;
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION public.kitchen_alert(uuid[], text, uuid, text, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.order_place_text(o public.restaurant_orders) RETURNS text
LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT CASE WHEN o.room_number IS NOT NULL THEN 'Room ' || o.room_number
              WHEN o.table_number IS NOT NULL THEN 'Table ' || o.table_number
              ELSE initcap(replace(coalesce(o.order_type, 'order'), '-', ' ')) END;
$$;

-- A kitchen item is ordered: tell the kitchen straight away.
CREATE OR REPLACE FUNCTION public.kitchen_notify_new() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o public.restaurant_orders; mi public.restaurant_menu_items; users uuid[]; who text;
BEGIN
  SELECT * INTO mi FROM public.restaurant_menu_items WHERE id = NEW.menu_item_id;
  IF mi.station IS DISTINCT FROM 'kitchen' THEN RETURN NEW; END IF;
  SELECT * INTO o FROM public.restaurant_orders WHERE id = NEW.order_id;
  who := coalesce(o.server_name, public.waiter_name_of(o.server_id), 'a waiter');
  SELECT array_agg(user_id) INTO users FROM public.user_profiles
   WHERE (role IN ('chef', 'cook', 'kitchen', 'kitchen_staff', 'fb_manager') OR lower(coalesce(department, '')) LIKE '%kitchen%')
     AND user_id IS DISTINCT FROM auth.uid();
  PERFORM public.kitchen_alert(users, 'kitchen_new', NEW.order_id, 'New kitchen order',
    format('%s× %s · %s · from %s%s', NEW.quantity, mi.name, public.order_place_text(o), who,
           CASE WHEN nullif(btrim(coalesce(NEW.special_instructions, '')), '') IS NOT NULL THEN ' (' || btrim(NEW.special_instructions) || ')' ELSE '' END), 'warning');
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS kitchen_notify_new_trg ON public.restaurant_order_items;
CREATE TRIGGER kitchen_notify_new_trg AFTER INSERT ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.kitchen_notify_new();

-- A ticket is marked ready: tell the waiter who took the order (or the food and beverage team if the order has no waiter).
CREATE OR REPLACE FUNCTION public.kitchen_notify_ready() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE o public.restaurant_orders; mi public.restaurant_menu_items; users uuid[];
BEGIN
  IF NEW.status IS DISTINCT FROM 'ready' OR OLD.status IS NOT DISTINCT FROM 'ready' THEN RETURN NEW; END IF;
  SELECT * INTO mi FROM public.restaurant_menu_items WHERE id = NEW.menu_item_id;
  IF mi.station IS DISTINCT FROM 'kitchen' THEN RETURN NEW; END IF;
  SELECT * INTO o FROM public.restaurant_orders WHERE id = NEW.order_id;
  IF o.server_id IS NOT NULL THEN users := ARRAY[o.server_id];
  ELSE
    SELECT array_agg(user_id) INTO users FROM public.user_profiles
     WHERE role IN ('fb_manager', 'waiter', 'waitress') OR lower(coalesce(department, '')) ~ '(food|beverage|restaurant|bar)';
  END IF;
  PERFORM public.kitchen_alert(users, 'kitchen_ready', NEW.order_id, 'Order ready for pickup',
    format('%s× %s ready · %s', NEW.quantity, mi.name, public.order_place_text(o)), 'success');
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS kitchen_notify_ready_trg ON public.restaurant_order_items;
CREATE TRIGGER kitchen_notify_ready_trg AFTER UPDATE OF status ON public.restaurant_order_items FOR EACH ROW EXECUTE FUNCTION public.kitchen_notify_ready();

-- The kitchen board also shows the table.
CREATE OR REPLACE FUNCTION public.kitchen_queue() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_page_allows('bar', 'view') THEN RAISE EXCEPTION 'No access to the kitchen' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'item_id', i.id, 'order_id', o.id, 'order_ref', upper(left(o.id::text, 8)), 'name', mi.name, 'quantity', i.quantity,
      'note', nullif(concat_ws(' / ', i.special_instructions, o.special_instructions), ''),
      'status', i.status, 'waiter_id', o.server_id, 'waiter_name', coalesce(o.server_name, public.waiter_name_of(o.server_id)),
      'room_number', o.room_number, 'table_number', o.table_number, 'order_type', o.order_type, 'ordered_at', i.created_at, 'started_at', i.started_at, 'ready_at', i.ready_at,
      'prepared_by_name', i.prepared_by_name, 'minutes_waiting', round(extract(epoch FROM now() - i.created_at) / 60)
    ) ORDER BY i.created_at)
    FROM public.restaurant_order_items i
    JOIN public.restaurant_orders o ON o.id = i.order_id
    JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id
    WHERE mi.station = 'kitchen' AND i.status IN ('pending', 'preparing', 'ready') AND o.status <> 'cancelled'
      AND i.created_at > now() - interval '2 days'), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION public.kitchen_queue() TO authenticated;

-- Live updates for the notification bell and the kitchen board.
DO $$
DECLARE t text;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime' AND NOT puballtables) THEN
    FOREACH t IN ARRAY ARRAY['notifications', 'restaurant_order_items'] LOOP
      IF to_regclass('public.' || t) IS NOT NULL
         AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t) THEN
        EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
      END IF;
    END LOOP;
  END IF;
END $$;

-- ===== 20261207_auto_cleaning_tasks =====
-- =====================================================================================
-- Housekeeping: a room that is checked out (or otherwise marked Dirty) automatically gets a cleaning task,
-- and the housekeeping team is notified. One open cleaning task per room: no duplicates.
--   * Priority is High when another guest is due to arrive in that room today or is already waiting, otherwise Medium.
--   * Rooms that are Dirty right now with no open cleaning task get one when this runs.
-- Safe to run more than once. Needs 20261127 (housekeeping workflow).
-- =====================================================================================

CREATE OR REPLACE FUNCTION public.create_cleaning_task(p_room bigint, p_reason text DEFAULT 'Guest checked out') RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.rooms; label text; prio text := 'Medium'; tid integer; users uuid[];
BEGIN
  SELECT * INTO r FROM public.rooms WHERE id = p_room;
  IF NOT FOUND THEN RETURN NULL; END IF;
  label := 'Room ' || r.room_number;
  IF EXISTS (SELECT 1 FROM public.tasks WHERE room = label AND description LIKE 'Clean %'
             AND status IN ('Pending', 'In Progress', 'Awaiting Check')) THEN RETURN NULL; END IF;
  IF EXISTS (SELECT 1 FROM public.reservations v WHERE v.room_id = p_room AND v.status IN ('Reserved', 'Confirmed')
             AND (v.check_in_date AT TIME ZONE 'Africa/Accra')::date <= (now() AT TIME ZONE 'Africa/Accra')::date) THEN prio := 'High'; END IF;
  INSERT INTO public.tasks (room, description, priority, status, due_date)
  VALUES (label, format('Clean %s (%s) - %s', label, r.type, p_reason), prio, 'Pending', now() + CASE WHEN prio = 'High' THEN interval '1 hour' ELSE interval '3 hours' END)
  RETURNING id INTO tid;
  SELECT array_agg(user_id) INTO users FROM public.user_profiles
   WHERE role IN ('housekeeping_manager', 'housekeeper', 'housekeeping') OR lower(coalesce(department, '')) LIKE '%housekeeping%';
  IF users IS NOT NULL THEN
    INSERT INTO public.notifications (user_id, title, body, type, data, url)
    SELECT u, CASE WHEN prio = 'High' THEN 'Room to clean now' ELSE 'Room to clean' END, format('%s needs cleaning - %s', label, p_reason),
           CASE WHEN prio = 'High' THEN 'warning' ELSE 'info' END, jsonb_build_object('kind', 'cleaning_task', 'task_id', tid, 'room_id', p_room), '/tasks'
    FROM unnest(users) u WHERE u IS DISTINCT FROM auth.uid();
  END IF;
  RETURN tid;
END $$;
REVOKE ALL ON FUNCTION public.create_cleaning_task(bigint, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.rooms_dirty_task() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.housekeeping_status = 'Dirty' AND OLD.housekeeping_status IS DISTINCT FROM 'Dirty' THEN
    PERFORM public.create_cleaning_task(NEW.id, CASE WHEN OLD.status = 'Occupied' OR NEW.guest IS DISTINCT FROM OLD.guest THEN 'guest checked out' ELSE 'marked dirty' END);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS rooms_dirty_task_trg ON public.rooms;
CREATE TRIGGER rooms_dirty_task_trg AFTER UPDATE OF housekeeping_status ON public.rooms FOR EACH ROW EXECUTE FUNCTION public.rooms_dirty_task();

-- Rooms already dirty with nobody assigned to clean them.
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT id FROM public.rooms WHERE housekeeping_status = 'Dirty' LOOP
    PERFORM public.create_cleaning_task(r.id, 'dirty');
  END LOOP;
END $$;

-- ===== 20261208_end_of_day_orders_bar_stock =====
-- =====================================================================================
-- End of Day refinements:
--   * The stock sheet only covers the bar and restaurant stock locations (names containing bar, pub, restaurant, kitchen,
--     lounge or grill, plus any listed under Settings key 'restaurant_stock_locations'). Supermarket, housekeeping, pool and
--     the main store are not part of it.
--   * waiter_day_orders(date, waiter): every order a waiter took that business day, with its items, for the End of Day view.
--     A waiter sees their own; managers, the F&B manager and the accountant can see anyone's.
-- Safe to run more than once. Needs 20261206.
-- =====================================================================================

CREATE OR REPLACE FUNCTION public.is_restaurant_stock_location(p_name text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(lower(p_name) ~ '(bar|pub|restaurant|kitchen|lounge|grill)', false)
      OR coalesce(EXISTS (SELECT 1 FROM public.hotel_settings s, jsonb_array_elements_text(CASE WHEN jsonb_typeof(s.value) = 'array' THEN s.value ELSE '[]'::jsonb END) e
                          WHERE s.key = 'restaurant_stock_locations' AND lower(e) = lower(p_name)), false);
$$;
GRANT EXECUTE ON FUNCTION public.is_restaurant_stock_location(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.stock_locations() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE WHEN public.app_is_active_staff() THEN coalesce(array_agg(DISTINCT department_name ORDER BY department_name), '{}') END
  FROM public.department_stock WHERE public.is_restaurant_stock_location(department_name);
$$;

CREATE OR REPLACE FUNCTION public.stock_day_rows(p_date date, p_department text)
RETURNS TABLE (item_id uuid, item_name text, unit text, unit_cost numeric, opening numeric, received numeric, sold numeric, transferred_out numeric,
               remaining numeric, counted numeric, variance numeric, counted_at timestamptz, counted_by uuid)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH mv AS (
    SELECT t.item_id,
           (t.transaction_date AT TIME ZONE 'Africa/Accra')::date AS d,
           CASE WHEN t.transaction_type = 'sale' AND t.department_name = p_department THEN -t.quantity
                WHEN t.transaction_type = 'transfer_out' AND t.transfer_from = p_department THEN -t.quantity
                WHEN t.transaction_type = 'transfer_out' AND t.transfer_to = p_department THEN t.quantity END AS delta,
           CASE WHEN t.transaction_type = 'sale' AND t.department_name = p_department THEN t.quantity ELSE 0 END AS sold,
           CASE WHEN t.transaction_type = 'transfer_out' AND t.transfer_to = p_department THEN t.quantity ELSE 0 END AS rec,
           CASE WHEN t.transaction_type = 'transfer_out' AND t.transfer_from = p_department THEN t.quantity ELSE 0 END AS outq
    FROM public.inventory_transactions t
    WHERE (t.department_name = p_department OR t.transfer_from = p_department OR t.transfer_to = p_department)
      AND t.transaction_type IN ('sale', 'transfer_out')
  ), agg AS (
    SELECT item_id,
           coalesce(sum(delta) FILTER (WHERE d > p_date), 0) AS after_delta,
           coalesce(sum(sold) FILTER (WHERE d = p_date), 0) AS sold,
           coalesce(sum(rec) FILTER (WHERE d = p_date), 0) AS rec,
           coalesce(sum(outq) FILTER (WHERE d = p_date), 0) AS outq
    FROM mv GROUP BY item_id
  ), base AS (
    SELECT i.id AS item_id, i.name, i.unit_of_measure, i.unit_cost,
           coalesce(ds.current_stock, 0) - coalesce(a.after_delta, 0) AS remaining,
           coalesce(a.sold, 0) AS sold, coalesce(a.rec, 0) AS rec, coalesce(a.outq, 0) AS outq
    FROM public.inventory_items i
    LEFT JOIN public.department_stock ds ON ds.item_id = i.id AND ds.department_name = p_department
    LEFT JOIN agg a ON a.item_id = i.id
    WHERE ds.item_id IS NOT NULL OR a.item_id IS NOT NULL
  ), latest AS (
    SELECT DISTINCT ON (c.item_id) c.item_id, c.counted, c.variance, c.counted_at, c.counted_by
    FROM public.day_stock_counts c WHERE c.business_date = p_date AND c.department = p_department
    ORDER BY c.item_id, c.counted_at DESC
  )
  SELECT b.item_id, b.name, b.unit_of_measure, b.unit_cost,
         round(b.remaining - b.rec + b.sold + b.outq, 2), round(b.rec, 2), round(b.sold, 2), round(b.outq, 2),
         round(b.remaining, 2), l.counted, l.variance, l.counted_at, l.counted_by
  FROM base b LEFT JOIN latest l ON l.item_id = b.item_id
  WHERE public.is_restaurant_stock_location(p_department)
  ORDER BY b.name;
$$;
REVOKE ALL ON FUNCTION public.stock_day_rows(date, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.stock_day_sheet(p_date date, p_department text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF p_department IS NULL OR NOT public.is_restaurant_stock_location(p_department) THEN
    RAISE EXCEPTION 'The stock sheet covers the bar and restaurant only' USING ERRCODE = '22023';
  END IF;
  RETURN jsonb_build_object('date', p_date, 'department', p_department, 'rows', coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'item_id', r.item_id, 'name', r.item_name, 'unit', r.unit, 'unit_cost', r.unit_cost, 'opening', r.opening, 'received', r.received,
      'sold', r.sold, 'transferred_out', r.transferred_out, 'remaining', r.remaining, 'counted', r.counted, 'variance', r.variance,
      'variance_value', CASE WHEN r.variance IS NULL THEN NULL ELSE round(r.variance * coalesce(r.unit_cost, 0), 2) END,
      'counted_at', r.counted_at, 'counted_by_name', public.waiter_name_of(r.counted_by)) ORDER BY r.item_name)
    FROM public.stock_day_rows(p_date, p_department) r), '[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION public.waiter_day_orders(p_date date, p_server uuid DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE sid uuid := coalesce(p_server, auth.uid());
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF sid <> auth.uid() AND NOT (public.app_is_manager() OR coalesce(public.app_role(), '') IN ('fb_manager', 'accountant')) THEN
    RAISE EXCEPTION 'You can only see your own orders' USING ERRCODE = '42501';
  END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'id', o.id, 'ref', upper(left(o.id::text, 8)), 'at', o.created_at, 'order_type', o.order_type, 'table_number', o.table_number,
      'room_number', o.room_number, 'status', o.status, 'payment_status', o.payment_status, 'payment_method', o.payment_method,
      'total', o.total_amount, 'open', public.order_is_open(o.status, o.payment_status, o.payment_method), 'note', o.special_instructions,
      'items', coalesce((SELECT jsonb_agg(jsonb_build_object('name', mi.name, 'quantity', i.quantity, 'unit_price', i.unit_price, 'total', i.total_price,
                          'station', mi.station, 'status', i.status) ORDER BY i.created_at)
                         FROM public.restaurant_order_items i JOIN public.restaurant_menu_items mi ON mi.id = i.menu_item_id WHERE i.order_id = o.id), '[]'::jsonb)
    ) ORDER BY o.created_at)
    FROM public.restaurant_orders o WHERE o.business_date = p_date AND o.server_id = sid), '[]'::jsonb);
END $$;
GRANT EXECUTE ON FUNCTION public.waiter_day_orders(date, uuid) TO authenticated;

-- ===== 20261209_reservation_deposits =====
-- Pre-arrival deposits.
-- A receptionist can take a deposit against a reservation before the guest arrives. It is a normal receipt
-- (payments row, department 'deposit', Cr 2200 guest deposits), so cash-up and the ledger see it straight away.
-- At check-in every unapplied advance deposit of that reservation is attached to the check-in record, and the
-- checkout folio counts it as part of the deposit (advance + anything taken at the desk), so the guest is never
-- charged twice and the 2200 liability is cleared by the settlement exactly as before.
-- Needs 20261205.

CREATE TABLE IF NOT EXISTS public.reservation_deposits (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  reservation_id UUID NOT NULL,
  amount NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  method TEXT NOT NULL,
  reference TEXT,
  payment_id UUID REFERENCES public.payments(id),
  applied_checkin_id UUID REFERENCES public.checkin_records(id),
  received_by UUID DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS reservation_deposits_res ON public.reservation_deposits (reservation_id);
ALTER TABLE public.reservation_deposits ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS reservation_deposits_read ON public.reservation_deposits;
CREATE POLICY reservation_deposits_read ON public.reservation_deposits FOR SELECT TO authenticated USING (public.app_is_active_staff());
REVOKE ALL ON public.reservation_deposits FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.reservation_deposits TO authenticated;

CREATE OR REPLACE FUNCTION public.record_reservation_deposit(p_reservation UUID, p_amount NUMERIC, p_method TEXT DEFAULT 'cash', p_reference TEXT DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.reservations%ROWTYPE; dep UUID := gen_random_uuid(); pay UUID; m TEXT := public.normalize_method(p_method);
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 99999999.99 THEN RAISE EXCEPTION 'Enter a deposit amount above zero' USING ERRCODE = '22023'; END IF;
  IF m = 'room_charge' THEN RAISE EXCEPTION 'A deposit must be paid in cash, card, mobile money or bank transfer' USING ERRCODE = '22023'; END IF;
  IF m IN ('mobile_money', 'card', 'bank') AND coalesce(btrim(p_reference), '') = '' THEN
    RAISE EXCEPTION 'Enter the payment reference for this deposit' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO r FROM public.reservations WHERE id = p_reservation FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found' USING ERRCODE = '22023'; END IF;
  IF lower(coalesce(r.status, '')) ~ '(checked|cancel|no[ _-]*show)' THEN
    RAISE EXCEPTION 'Deposits can only be taken for reservations that have not arrived yet' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, business_date)
  VALUES ('deposit', m, round(p_amount, 2), nullif(btrim(p_reference), ''), r.guest_name, 'reservation_deposits', dep::TEXT, auth.uid(), current_date)
  RETURNING id INTO pay;
  INSERT INTO public.reservation_deposits (id, reservation_id, amount, method, reference, payment_id, received_by)
  VALUES (dep, p_reservation, round(p_amount, 2), m, nullif(btrim(p_reference), ''), pay, auth.uid());
  RETURN dep;
END $$;
REVOKE ALL ON FUNCTION public.record_reservation_deposit(UUID, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_reservation_deposit(UUID, NUMERIC, TEXT, TEXT) TO authenticated;

-- Check-in picks up the advance deposits.
CREATE OR REPLACE FUNCTION public.apply_advance_deposits() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.reservation_id IS NOT NULL THEN
    UPDATE public.reservation_deposits SET applied_checkin_id = NEW.id WHERE reservation_id = NEW.reservation_id AND applied_checkin_id IS NULL;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS checkin_apply_advance ON public.checkin_records;
CREATE TRIGGER checkin_apply_advance AFTER INSERT ON public.checkin_records FOR EACH ROW EXECUTE FUNCTION public.apply_advance_deposits();

-- Everything held for one check-in: the deposit taken at the desk plus the advance deposits.
CREATE OR REPLACE FUNCTION public.checkin_deposit_total(p_checkin UUID) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce((SELECT p.amount FROM public.payments p WHERE p.source_table = 'checkin_records' AND p.source_id = p_checkin::TEXT), 0)
       + coalesce((SELECT sum(d.amount) FROM public.reservation_deposits d WHERE d.applied_checkin_id = p_checkin), 0);
$$;
-- The payment that stands for that deposit (so a settlement can mark it used): the desk payment, else the first advance one.
CREATE OR REPLACE FUNCTION public.checkin_deposit_ref(p_checkin UUID) RETURNS UUID
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT coalesce(
    (SELECT p.id FROM public.payments p WHERE p.source_table = 'checkin_records' AND p.source_id = p_checkin::TEXT),
    (SELECT d.payment_id FROM public.reservation_deposits d WHERE d.applied_checkin_id = p_checkin ORDER BY d.created_at LIMIT 1));
$$;
REVOKE ALL ON FUNCTION public.checkin_deposit_total(UUID), public.checkin_deposit_ref(UUID) FROM PUBLIC, anon, authenticated;

-- The folio now counts advance deposits (otherwise identical to 20261205).
CREATE OR REPLACE FUNCTION public.checkout_folio_before_billing(p_room BIGINT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  room_row public.rooms%ROWTYPE;
  guest_row public.guests%ROWTYPE;
  reservation_row public.reservations%ROWTYPE;
  stay UUID; arrived TIMESTAMPTZ; nights INTEGER; stype TEXT; agreed NUMERIC; rate NUMERIC; srow public.stay_types%ROWTYPE; elapsed_h NUMERIC; deposit NUMERIC; deposit_payment UUID; charges JSONB; extras NUMERIC;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO room_row FROM public.rooms WHERE id = p_room;
  SELECT * INTO guest_row FROM public.guests
   WHERE room = p_room::TEXT AND status = 'Checked In' ORDER BY created_at DESC, id LIMIT 1;
  SELECT * INTO reservation_row FROM public.reservations
   WHERE room_id = p_room AND status = 'Checked In' ORDER BY check_in_date DESC, id LIMIT 1;
  stay := coalesce(guest_row.folio_stay_id, reservation_row.id);
  arrived := coalesce(guest_row.folio_started_at, reservation_row.check_in_date);
  IF room_row.id IS NULL OR stay IS NULL OR arrived IS NULL THEN
    RAISE EXCEPTION 'There is no active stay in this room' USING ERRCODE = '22023';
  END IF;
  nights := greatest(1, ceil(extract(epoch FROM (now() - arrived)) / 86400)::INTEGER);
  -- The stay type and the rate agreed when the guest booked or checked in. A reservation wins over the walk-in record.
  elapsed_h := extract(epoch FROM (now() - arrived)) / 3600;
  IF reservation_row.id IS NOT NULL THEN stype := reservation_row.stay_type; agreed := nullif(reservation_row.room_price, 0);
  ELSE stype := guest_row.stay_type; agreed := nullif(guest_row.agreed_rate, 0); END IF;
  stype := coalesce(stype, 'overnight'); agreed := coalesce(agreed, room_row.price); rate := agreed;
  SELECT * INTO srow FROM public.stay_types WHERE code = stype;
  IF srow.kind = 'flat' THEN
    IF elapsed_h <= srow.max_hours THEN nights := 1;                                     -- one flat charge
    ELSE rate := coalesce(public.room_rate_for(p_room, 'overnight'), room_row.price); stype := 'overnight'; END IF;   -- stayed past the day-use limit: billed by the night
  ELSIF srow.min_nights > 1 AND nights < srow.min_nights THEN
    rate := coalesce(public.room_rate_for(p_room, 'overnight'), room_row.price); stype := 'overnight';                 -- left before the long-stay minimum
  END IF;

  SELECT public.checkin_deposit_total(c.id), public.checkin_deposit_ref(c.id) INTO deposit, deposit_payment
    FROM public.checkin_records c
   WHERE c.room_id = p_room AND public.checkin_deposit_ref(c.id) IS NOT NULL AND NOT EXISTS (
     SELECT 1 FROM public.checkout_settlements s WHERE s.deposit_payment_id = public.checkin_deposit_ref(c.id)
        OR (s.stay_id IS NULL AND s.room_id = p_room AND s.deposit_paid > 0 AND s.created_at >= c.created_at)
   )
     AND (guest_row.id IS NULL OR c.created_at <= greatest(guest_row.created_at, guest_row.folio_started_at) + interval '10 minutes') AND (
     (c.reservation_id = reservation_row.id AND c.created_at >= reservation_row.created_at)
     OR (guest_row.id IS NOT NULL AND c.guest_name = guest_row.name AND c.created_at >= greatest(guest_row.created_at, guest_row.folio_started_at) - interval '10 minutes')
   )
   ORDER BY c.created_at DESC LIMIT 1;

  SELECT coalesce(jsonb_agg(line ORDER BY source, id), '[]'::JSONB), coalesce(sum(amount), 0)
    INTO charges, extras
  FROM (
    SELECT 'restaurant' AS source, o.id::TEXT AS id, o.total_amount AS amount,
           jsonb_build_object('source','restaurant','source_id',o.id,'description','Room service','amount',o.total_amount) AS line
      FROM public.restaurant_orders o
     WHERE o.order_type = 'room-service' AND o.room_number = room_row.room_number
       AND o.payment_status IS DISTINCT FROM 'paid' AND o.status <> 'cancelled'
       AND o.created_at >= arrived AND o.total_amount > 0
    UNION ALL
    SELECT 'service', r.id::TEXT, s.price,
           jsonb_build_object('source','service','source_id',r.id,'description',r.service_name,'amount',s.price)
      FROM public.service_requests r JOIN public.services s ON s.id = r.service_id
     WHERE r.status = 'Completed' AND regexp_replace(lower(btrim(r.room)), '^room[[:space:]]*', '') IN (p_room::TEXT, room_row.room_number::TEXT)
       AND coalesce(r.created_at, r.requested_at) >= arrived AND s.price > 0
  ) billable;

  RETURN jsonb_build_object('stay_id', stay, 'guest_id', guest_row.id, 'reservation_id', reservation_row.id,
    'guest_name', coalesce(guest_row.name, reservation_row.guest_name), 'room_number', room_row.room_number,
    'check_in_date', arrived, 'check_out_date', now(), 'nights', nights, 'room_rate', rate, 'stay_type', stype,
    'room_total', round(nights * rate, 2), 'extras', charges, 'extras_total', extras,
    'deposit_paid', coalesce(deposit, 0), 'deposit_payment_id', deposit_payment, 'can_confirm_payment', public.app_is_finance());
END $$;

-- Live stock numbers on the menu cards: stock movements are pushed to every open screen.
DO $$
DECLARE t text;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime' AND NOT puballtables) THEN
    FOREACH t IN ARRAY ARRAY['department_stock'] LOOP
      IF to_regclass('public.' || t) IS NOT NULL
         AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = t) THEN
        EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', t);
      END IF;
    END LOOP;
  END IF;
END $$;

