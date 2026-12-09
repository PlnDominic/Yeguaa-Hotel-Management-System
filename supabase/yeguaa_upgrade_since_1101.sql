-- Upgrade for a database that already ran the earlier setup: migrations 20261101-20261106 only.
-- Every statement is safe to run more than once.

-- ---- migrations/20261101_controls_and_lockdown.sql
-- =====================================================================================
-- Controls & lockdown (Yeguaa Hotel proposal, sections 2, 5 and 6)
--   A. Close anonymous access (guests / services / service_requests / tasks)
--   B. Protected audit trail: every change to money, stock, price and access records is
--      logged with the person, and the log cannot be edited or deleted by anyone
--   C. Price control: only managers change room rates, menu prices and rate plans
--   D. Approvals: voids, refunds, discounts, complimentary items, adjustments etc. need a
--      manager's decision, and nobody can approve their own request
--   E. Red-flag detection for the owner's control centre
-- Safe to run more than once. Needs the role helpers from 20261022_authorization.sql.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- A. Anonymous lockdown. The anon key is public, so every table that anon can touch
--    is readable and writable by anyone on the internet.
-- ---------------------------------------------------------------------------
DO $$
DECLARE r RECORD;
BEGIN
  -- Remove every policy that applies to PUBLIC/anon on these tables, then recreate for signed-in users.
  FOR r IN
    SELECT schemaname, tablename, policyname FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename IN ('guests', 'services', 'service_requests', 'tasks')
      AND permissive = 'PERMISSIVE'
      AND (roles = '{public}' OR 'anon' = ANY (roles))
  LOOP
    EXECUTE format('DROP POLICY %I ON %I.%I', r.policyname, r.schemaname, r.tablename);
  END LOOP;

  IF to_regclass('public.guests') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "Authenticated users can view guests" ON public.guests';
    EXECUTE 'CREATE POLICY "Authenticated users can view guests" ON public.guests FOR SELECT TO authenticated USING (true)';
  END IF;
  IF to_regclass('public.services') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "authenticated_all_services" ON public.services';
    EXECUTE 'CREATE POLICY "authenticated_all_services" ON public.services FOR ALL TO authenticated USING (true) WITH CHECK (true)';
  END IF;
  IF to_regclass('public.service_requests') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "authenticated_all_service_requests" ON public.service_requests';
    EXECUTE 'CREATE POLICY "authenticated_all_service_requests" ON public.service_requests FOR ALL TO authenticated USING (true) WITH CHECK (true)';
  END IF;
  IF to_regclass('public.tasks') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "authenticated_all_tasks" ON public.tasks';
    EXECUTE 'CREATE POLICY "authenticated_all_tasks" ON public.tasks FOR ALL TO authenticated USING (true) WITH CHECK (true)';
  END IF;
END $$;

-- Table privileges: anon keeps only what the public pages need (access request + pool check-in inserts).
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['rooms', 'reservations', 'guests', 'services', 'service_requests', 'tasks'] LOOP
    IF to_regclass('public.' || t) IS NOT NULL THEN
      EXECUTE format('REVOKE ALL ON public.%I FROM anon', t);
    END IF;
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- B. Protected audit trail
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.audit_log (
  id           BIGSERIAL PRIMARY KEY,
  at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  actor        UUID,
  actor_email  TEXT,
  actor_role   TEXT,
  table_name   TEXT NOT NULL,
  action       TEXT NOT NULL,
  row_id       TEXT,
  old_data     JSONB,
  new_data     JSONB,
  changed_cols TEXT[]
);
CREATE INDEX IF NOT EXISTS idx_audit_log_at ON public.audit_log (at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_log_table ON public.audit_log (table_name, at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_log_actor ON public.audit_log (actor, at DESC);

ALTER TABLE public.audit_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "audit_log_select_manager" ON public.audit_log;
CREATE POLICY "audit_log_select_manager" ON public.audit_log FOR SELECT TO authenticated USING (public.app_is_manager());
-- No insert/update/delete policy exists for anyone: rows arrive only through the trigger below.
REVOKE ALL ON public.audit_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.audit_log TO authenticated;

-- The log can never be altered or erased: not by staff, administrators or the service key.
CREATE OR REPLACE FUNCTION public.audit_log_protect() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  RAISE EXCEPTION 'The audit trail is protected and cannot be changed or deleted' USING ERRCODE = '42501';
END $$;

DROP TRIGGER IF EXISTS audit_log_no_update_delete ON public.audit_log;
CREATE TRIGGER audit_log_no_update_delete BEFORE UPDATE OR DELETE ON public.audit_log
  FOR EACH ROW EXECUTE FUNCTION public.audit_log_protect();
DROP TRIGGER IF EXISTS audit_log_no_truncate ON public.audit_log;
CREATE TRIGGER audit_log_no_truncate BEFORE TRUNCATE ON public.audit_log
  FOR EACH STATEMENT EXECUTE FUNCTION public.audit_log_protect();

CREATE OR REPLACE FUNCTION public.audit_row() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  old_j JSONB := CASE WHEN TG_OP IN ('UPDATE', 'DELETE') THEN to_jsonb(OLD) END;
  new_j JSONB := CASE WHEN TG_OP IN ('INSERT', 'UPDATE') THEN to_jsonb(NEW) END;
  changed TEXT[];
  uid UUID := auth.uid();
  mail TEXT;
  who_role TEXT;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    SELECT array_agg(k ORDER BY k) INTO changed
    FROM jsonb_object_keys(new_j) AS k
    WHERE k <> 'updated_at' AND (old_j -> k) IS DISTINCT FROM (new_j -> k);
    IF changed IS NULL THEN RETURN NEW; END IF;  -- nothing but a timestamp changed
  END IF;

  IF uid IS NOT NULL THEN
    SELECT email INTO mail FROM auth.users WHERE id = uid;
    who_role := public.app_role();
  END IF;

  INSERT INTO public.audit_log (actor, actor_email, actor_role, table_name, action, row_id, old_data, new_data, changed_cols)
  VALUES (uid, mail, COALESCE(who_role, CASE WHEN uid IS NULL THEN 'system' END), TG_TABLE_NAME, TG_OP,
          COALESCE(new_j ->> 'id', old_j ->> 'id', new_j ->> 'user_id', old_j ->> 'user_id'),
          old_j, new_j, changed);
  RETURN COALESCE(NEW, OLD);
END $$;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'rooms', 'reservations', 'guests', 'invoices', 'invoice_items',
    'restaurant_orders', 'restaurant_order_items', 'restaurant_menu_items',
    'inventory_items', 'inventory_transactions', 'inventory_purchase_orders',
    'checkin_records', 'checkout_settlements', 'pool_visits',
    'rate_plans', 'cancellation_policies', 'maintenance_tickets',
    'user_profiles', 'user_permissions', 'access_requests', 'sms_logs',
    'approval_requests'
  ] LOOP
    IF to_regclass('public.' || t) IS NOT NULL THEN
      EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
      EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
    END IF;
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- C. Price control: only management changes prices and rates
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_price_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE old_v NUMERIC; new_v NUMERIC; col TEXT := TG_ARGV[0];
BEGIN
  old_v := (to_jsonb(OLD) ->> col)::NUMERIC;
  new_v := (to_jsonb(NEW) ->> col)::NUMERIC;
  IF old_v IS DISTINCT FROM new_v AND auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can change %.% (%, was %)', TG_TABLE_NAME, col, new_v, old_v USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

DO $$
BEGIN
  IF to_regclass('public.rooms') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS guard_price_rooms ON public.rooms;
    CREATE TRIGGER guard_price_rooms BEFORE UPDATE ON public.rooms FOR EACH ROW EXECUTE FUNCTION public.guard_price_change('price');
  END IF;
  IF to_regclass('public.restaurant_menu_items') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS guard_price_menu ON public.restaurant_menu_items;
    CREATE TRIGGER guard_price_menu BEFORE UPDATE ON public.restaurant_menu_items FOR EACH ROW EXECUTE FUNCTION public.guard_price_change('price');
  END IF;
  IF to_regclass('public.rate_plans') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS guard_price_rate_plans ON public.rate_plans;
    CREATE TRIGGER guard_price_rate_plans BEFORE UPDATE ON public.rate_plans FOR EACH ROW EXECUTE FUNCTION public.guard_price_change('base_rate');
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- D. Approvals (no self-approval, managers only, decisions are final)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.approval_requests (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  kind          TEXT NOT NULL CHECK (kind IN (
                  'void', 'refund', 'discount', 'complimentary', 'cancellation', 'stock_adjustment',
                  'wastage', 'expense', 'room_block', 'free_entry', 'price_override', 'late_checkout', 'other')),
  subject_table TEXT,
  subject_id    TEXT,
  amount        NUMERIC(12, 2),
  reason        TEXT NOT NULL CHECK (char_length(btrim(reason)) >= 5),
  status        TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by  UUID NOT NULL DEFAULT auth.uid(),
  requested_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_by    UUID,
  decided_at    TIMESTAMPTZ,
  decision_note TEXT
);
CREATE INDEX IF NOT EXISTS idx_approval_requests_status ON public.approval_requests (status, requested_at DESC);

ALTER TABLE public.approval_requests ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "approvals_select" ON public.approval_requests;
CREATE POLICY "approvals_select" ON public.approval_requests FOR SELECT TO authenticated
  USING (requested_by = auth.uid() OR public.app_is_manager());
DROP POLICY IF EXISTS "approvals_insert" ON public.approval_requests;
CREATE POLICY "approvals_insert" ON public.approval_requests FOR INSERT TO authenticated
  WITH CHECK (requested_by = auth.uid() AND status = 'pending');
DROP POLICY IF EXISTS "approvals_decide" ON public.approval_requests;
CREATE POLICY "approvals_decide" ON public.approval_requests FOR UPDATE TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.approval_requests FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.approval_requests TO authenticated;

CREATE OR REPLACE FUNCTION public.approval_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Approval records cannot be deleted' USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF auth.uid() IS NOT NULL THEN
      NEW.requested_by := auth.uid();   -- cannot file a request in someone else's name
    END IF;
    NEW.status := 'pending';
    NEW.decided_by := NULL; NEW.decided_at := NULL;
    RETURN NEW;
  END IF;

  -- UPDATE
  IF OLD.status <> 'pending' THEN
    RAISE EXCEPTION 'This request was already % and cannot be changed', OLD.status USING ERRCODE = '42501';
  END IF;
  IF NEW.kind IS DISTINCT FROM OLD.kind OR NEW.subject_table IS DISTINCT FROM OLD.subject_table
     OR NEW.subject_id IS DISTINCT FROM OLD.subject_id OR NEW.amount IS DISTINCT FROM OLD.amount
     OR NEW.reason IS DISTINCT FROM OLD.reason OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
     OR NEW.requested_at IS DISTINCT FROM OLD.requested_at THEN
    RAISE EXCEPTION 'Only the decision can be recorded on an approval request' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'pending' THEN RETURN NEW; END IF;

  IF auth.uid() IS NOT NULL THEN
    IF NOT public.app_is_manager() THEN
      RAISE EXCEPTION 'Only a manager can approve or reject' USING ERRCODE = '42501';
    END IF;
    IF auth.uid() = OLD.requested_by THEN
      RAISE EXCEPTION 'You cannot approve or reject your own request' USING ERRCODE = '42501';
    END IF;
    NEW.decided_by := auth.uid();
  END IF;
  NEW.decided_at := now();
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS approval_requests_guard ON public.approval_requests;
CREATE TRIGGER approval_requests_guard BEFORE INSERT OR UPDATE OR DELETE ON public.approval_requests
  FOR EACH ROW EXECUTE FUNCTION public.approval_guard();

-- ---------------------------------------------------------------------------
-- E. Red flags
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.red_flags (
  id          BIGSERIAL PRIMARY KEY,
  flag_key    TEXT NOT NULL UNIQUE,                 -- one flag per underlying event
  rule        TEXT NOT NULL,
  severity    TEXT NOT NULL DEFAULT 'medium' CHECK (severity IN ('low', 'medium', 'high')),
  detected_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  table_name  TEXT,
  row_id      TEXT,
  staff_id    UUID,
  amount      NUMERIC(12, 2),
  summary     TEXT NOT NULL,
  status      TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'acknowledged', 'resolved')),
  resolved_by UUID,
  resolved_at TIMESTAMPTZ,
  note        TEXT
);
CREATE INDEX IF NOT EXISTS idx_red_flags_status ON public.red_flags (status, detected_at DESC);

ALTER TABLE public.red_flags ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "red_flags_select_manager" ON public.red_flags;
CREATE POLICY "red_flags_select_manager" ON public.red_flags FOR SELECT TO authenticated USING (public.app_is_manager());
DROP POLICY IF EXISTS "red_flags_update_manager" ON public.red_flags;
CREATE POLICY "red_flags_update_manager" ON public.red_flags FOR UPDATE TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.red_flags FROM PUBLIC, anon, authenticated;
GRANT SELECT, UPDATE ON public.red_flags TO authenticated;

CREATE OR REPLACE FUNCTION public.red_flags_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Red flags cannot be deleted; resolve them with a note instead' USING ERRCODE = '42501';
  END IF;
  -- Managers may only move a flag along (status and note), never rewrite what was detected.
  IF to_jsonb(NEW) - 'status' - 'note' - 'resolved_by' - 'resolved_at'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'note' - 'resolved_by' - 'resolved_at' THEN
    RAISE EXCEPTION 'Only the status and note of a red flag can be changed' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'resolved' AND OLD.status <> 'resolved' THEN
    IF char_length(btrim(COALESCE(NEW.note, ''))) < 3 THEN
      RAISE EXCEPTION 'Add a note explaining how this red flag was resolved' USING ERRCODE = '22023';
    END IF;
    IF auth.uid() IS NOT NULL THEN NEW.resolved_by := auth.uid(); END IF;
    NEW.resolved_at := now();
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS red_flags_protect ON public.red_flags;
CREATE TRIGGER red_flags_protect BEFORE UPDATE OR DELETE ON public.red_flags
  FOR EACH ROW EXECUTE FUNCTION public.red_flags_guard();

-- Scans the last `p_days` days and records each new red flag once. Returns how many were new.
CREATE OR REPLACE FUNCTION public.detect_red_flags(p_days INT DEFAULT 7) RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  since TIMESTAMPTZ := now() - make_interval(days => GREATEST(COALESCE(p_days, 7), 1));
  before_count BIGINT;
  after_count BIGINT;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can run red-flag checks' USING ERRCODE = '42501';
  END IF;
  SELECT count(*) INTO before_count FROM public.red_flags;

  -- 1. Deleted order items / invoices / invoice lines (staff should never remove them)
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'deleted:' || a.id, 'deleted_record', 'high', a.table_name, a.row_id, a.actor,
         COALESCE((a.old_data ->> 'total_price')::NUMERIC, (a.old_data ->> 'amount')::NUMERIC, (a.old_data ->> 'item_price')::NUMERIC),
         format('%s deleted a %s record%s', COALESCE(a.actor_email, 'Unknown user'), a.table_name,
                COALESCE(' (' || (a.old_data ->> 'guest_name') || ')', ''))
  FROM public.audit_log a
  WHERE a.action = 'DELETE' AND a.at >= since
    AND a.table_name IN ('restaurant_order_items', 'restaurant_orders', 'invoices', 'invoice_items', 'pool_visits', 'inventory_transactions', 'checkout_settlements')
  ON CONFLICT (flag_key) DO NOTHING;

  -- 2. Price or rate changes (always shown to the owner)
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'price:' || a.id, 'price_change', 'medium', a.table_name, a.row_id, a.actor,
         (a.new_data ->> CASE a.table_name WHEN 'rate_plans' THEN 'base_rate' ELSE 'price' END)::NUMERIC,
         format('%s changed the %s price from %s to %s', COALESCE(a.actor_email, 'Unknown user'),
                COALESCE(a.new_data ->> 'name', a.new_data ->> 'room_number', a.table_name),
                a.old_data ->> CASE a.table_name WHEN 'rate_plans' THEN 'base_rate' ELSE 'price' END,
                a.new_data ->> CASE a.table_name WHEN 'rate_plans' THEN 'base_rate' ELSE 'price' END)
  FROM public.audit_log a
  WHERE a.action = 'UPDATE' AND a.at >= since
    AND a.table_name IN ('rooms', 'restaurant_menu_items', 'rate_plans')
    AND (('price' = ANY (a.changed_cols) AND a.table_name <> 'rate_plans') OR ('base_rate' = ANY (a.changed_cols) AND a.table_name = 'rate_plans'))
  ON CONFLICT (flag_key) DO NOTHING;

  -- 3. Check-in overrides
  IF to_regclass('public.checkin_records') IS NOT NULL THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    SELECT 'checkin_override:' || c.id, 'checkin_override', 'medium', 'checkin_records', c.id::TEXT, c.checked_in_by, c.deposit_amount,
           format('Check-in of %s overrode the policy: %s', c.guest_name, c.override_reason)
    FROM public.checkin_records c
    WHERE c.override_reason IS NOT NULL AND btrim(c.override_reason) <> '' AND c.created_at >= since
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;

  -- 4. Check-out with a balance still owing
  IF to_regclass('public.checkout_settlements') IS NOT NULL THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    SELECT 'unpaid_checkout:' || s.id, 'unpaid_checkout', 'high', 'checkout_settlements', s.id::TEXT, s.settled_by, s.balance,
           format('%s checked out with %s still owing (room %s)', s.guest_name, s.balance, s.room_id)
    FROM public.checkout_settlements s
    WHERE s.balance > 0 AND s.created_at >= since
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;

  -- 5. Occupied room with no bill covering today
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, summary)
  SELECT 'unbilled_room:' || r.room_number || ':' || current_date, 'occupied_no_bill', 'high', 'rooms', r.id::TEXT,
         format('Room %s is marked occupied but has no invoice covering today', r.room_number)
  FROM public.rooms r
  WHERE lower(r.status) = 'occupied'
    AND NOT EXISTS (
      SELECT 1 FROM public.invoices i
      WHERE i.room_number = r.room_number::TEXT
        AND COALESCE(lower(i.status), '') <> 'cancelled'
        AND COALESCE(CASE WHEN i.check_out_date ~ '^\d{4}-\d{2}-\d{2}' THEN left(i.check_out_date, 10)::DATE END,
                     current_date) >= current_date - 1)
  ON CONFLICT (flag_key) DO NOTHING;

  -- 6. Reservation priced below the room's list price (special rate)
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'low_rate:' || v.id, 'rate_below_list', 'medium', 'reservations', v.id::TEXT, v.room_price,
         format('%s booked room %s at %s, below the list price of %s', v.guest_name, v.room_number, v.room_price, r.price)
  FROM public.reservations v JOIN public.rooms r ON r.id = v.room_id
  WHERE v.room_price IS NOT NULL AND r.price IS NOT NULL AND v.room_price < r.price AND v.created_at >= since
  ON CONFLICT (flag_key) DO NOTHING;

  -- 7. Stock below zero, and adjustments with no explanation
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'negative_stock:' || i.id || ':' || current_date, 'negative_stock', 'high', 'inventory_items', i.id::TEXT, i.current_stock,
         format('%s has negative stock (%s)', i.name, i.current_stock)
  FROM public.inventory_items i WHERE i.current_stock < 0
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'adjustment:' || t.id, 'unexplained_adjustment', 'high', 'inventory_transactions', t.id::TEXT, t.quantity,
         format('Stock adjustment of %s with no reason recorded (item %s)', t.quantity, t.item_id)
  FROM public.inventory_transactions t
  WHERE t.transaction_type = 'adjustment' AND char_length(btrim(COALESCE(t.notes, ''))) < 5 AND t.created_at >= since
  ON CONFLICT (flag_key) DO NOTHING;

  -- 8. Free pool entry
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'free_pool:' || p.id, 'free_entry', 'medium', 'pool_visits', p.id::TEXT, p.amount,
         format('Free pool entry for %s (%s)', p.guest_name, COALESCE(p.pass_type, 'no pass type'))
  FROM public.pool_visits p WHERE COALESCE(p.amount, 0) = 0 AND p.created_at >= since
  ON CONFLICT (flag_key) DO NOTHING;

  -- 9. Repeated deletes by one person (3+ in a day)
  INSERT INTO public.red_flags (flag_key, rule, severity, staff_id, amount, summary)
  SELECT 'repeat_deletes:' || a.actor || ':' || a.at::DATE, 'repeated_deletes', 'high', a.actor, count(*),
         format('%s deleted %s records on %s', COALESCE(max(a.actor_email), 'Unknown user'), count(*), a.at::DATE)
  FROM public.audit_log a
  WHERE a.action = 'DELETE' AND a.actor IS NOT NULL AND a.at >= since
  GROUP BY a.actor, a.at::DATE HAVING count(*) >= 3
  ON CONFLICT (flag_key) DO NOTHING;

  -- 10. Approvals waiting more than a day
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'stale_approval:' || q.id, 'approval_waiting', 'low', 'approval_requests', q.id::TEXT, q.requested_by, q.amount,
         format('%s request waiting for a decision for over 24 hours: %s', q.kind, q.reason)
  FROM public.approval_requests q WHERE q.status = 'pending' AND q.requested_at < now() - interval '24 hours'
  ON CONFLICT (flag_key) DO NOTHING;

  SELECT count(*) INTO after_count FROM public.red_flags;
  RETURN (after_count - before_count)::INT;
END $$;

REVOKE ALL ON FUNCTION public.detect_red_flags(INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.detect_red_flags(INT) TO authenticated;

-- ---- migrations/20261102_accounting_ledger.sql
-- =====================================================================================
-- Accounting ledger (proposal section 5)
--   * hotel_settings            tax rates, petty-cash limit, ...
--   * gl_accounts               chart of accounts (seeded for Yeguaa; the accountant confirms it)
--   * gl_journals / gl_lines    double-entry books; append-only, balanced, period-locked
--   * payments                  every receipt by method with a unique reference
--   * automatic posting         payments, check-in deposits, check-out settlements, stock consumption
--   * manual journals           need a reason and a second person's approval
--   * period close / reopen     reopening needs the owner's approval
--   * statements                trial balance, balances as of a date, account ledger
-- Safe to run more than once. Needs 20261022 (roles) and 20261101 (approvals, audit).
-- =====================================================================================

-- Finance readers: managers and the accountant role.
CREATE OR REPLACE FUNCTION public.app_is_finance() RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator', 'manager', 'accountant'), false);
$$;
GRANT EXECUTE ON FUNCTION public.app_is_finance() TO authenticated;

-- More approval kinds used by the finance controls.
ALTER TABLE public.approval_requests DROP CONSTRAINT IF EXISTS approval_requests_kind_check;
ALTER TABLE public.approval_requests ADD CONSTRAINT approval_requests_kind_check CHECK (kind IN (
  'void', 'refund', 'discount', 'complimentary', 'cancellation', 'stock_adjustment', 'wastage', 'expense',
  'room_block', 'free_entry', 'price_override', 'late_checkout', 'other',
  'manual_journal', 'period_reopen', 'checkout_with_balance', 'supplier_invoice', 'petty_cash'));

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.hotel_settings (
  key        TEXT PRIMARY KEY,
  value      JSONB NOT NULL,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.hotel_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "settings_select" ON public.hotel_settings;
CREATE POLICY "settings_select" ON public.hotel_settings FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "settings_write" ON public.hotel_settings;
CREATE POLICY "settings_write" ON public.hotel_settings FOR ALL TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.hotel_settings FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.hotel_settings TO authenticated;

INSERT INTO public.hotel_settings (key, value) VALUES
  ('tax_rates', '{"rooms": 0, "restaurant": 0, "bar": 0, "pool": 0, "services": 0}'::jsonb),   -- % included in prices; accountant sets
  ('petty_cash_limit', '100'::jsonb),            -- vouchers above this need a manager
  ('expense_approval_limit', '200'::jsonb),      -- expenses above this need a manager
  ('cash_variance_tolerance', '0'::jsonb)        -- GH₵ difference tolerated at cash-up before a red flag
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.setting_num(p_key TEXT, p_default NUMERIC DEFAULT 0) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((SELECT (value #>> '{}')::NUMERIC FROM public.hotel_settings WHERE key = p_key), p_default);
$$;

CREATE OR REPLACE FUNCTION public.settings_touch() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  NEW.updated_at := now();
  IF auth.uid() IS NOT NULL THEN NEW.updated_by := auth.uid(); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS hotel_settings_touch ON public.hotel_settings;
CREATE TRIGGER hotel_settings_touch BEFORE INSERT OR UPDATE ON public.hotel_settings
  FOR EACH ROW EXECUTE FUNCTION public.settings_touch();

-- ---------------------------------------------------------------------------
-- Chart of accounts
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.gl_accounts (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code       TEXT NOT NULL UNIQUE,
  name       TEXT NOT NULL,
  type       TEXT NOT NULL CHECK (type IN ('asset', 'liability', 'equity', 'revenue', 'cogs', 'expense')),
  is_active  BOOLEAN NOT NULL DEFAULT true,
  is_system  BOOLEAN NOT NULL DEFAULT false,   -- used by automatic posting; cannot be deleted or re-typed
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
INSERT INTO public.gl_accounts (code, name, type, is_system) VALUES
  ('1000', 'Cash on hand', 'asset', true), ('1010', 'Mobile money', 'asset', true), ('1020', 'Bank', 'asset', true),
  ('1030', 'Card settlements', 'asset', true), ('1100', 'Accounts receivable', 'asset', true),
  ('1200', 'Inventory', 'asset', true), ('1300', 'Petty cash', 'asset', true),
  ('2000', 'Accounts payable', 'liability', true), ('2100', 'Taxes and levies payable', 'liability', true),
  ('2200', 'Guest deposits', 'liability', true),
  ('3000', 'Owner''s equity', 'equity', true), ('3100', 'Retained earnings', 'equity', true),
  ('4000', 'Rooms revenue', 'revenue', true), ('4100', 'Restaurant revenue', 'revenue', true),
  ('4200', 'Bar revenue', 'revenue', true), ('4300', 'Pool revenue', 'revenue', true),
  ('4400', 'Other services revenue', 'revenue', true),
  ('5000', 'Cost of sales: food', 'cogs', true), ('5100', 'Cost of sales: bar', 'cogs', true),
  ('5200', 'Wastage and staff meals', 'cogs', true),
  ('6000', 'Salaries and wages', 'expense', false), ('6010', 'Electricity', 'expense', false),
  ('6020', 'Water', 'expense', false), ('6030', 'Internet and phone', 'expense', false),
  ('6040', 'Repairs and maintenance', 'expense', false), ('6050', 'Fuel', 'expense', false),
  ('6060', 'Supplies', 'expense', false), ('6080', 'General expenses', 'expense', true),
  ('6090', 'Cash over and short', 'expense', true)
ON CONFLICT (code) DO NOTHING;

ALTER TABLE public.gl_accounts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "gl_accounts_select" ON public.gl_accounts;
CREATE POLICY "gl_accounts_select" ON public.gl_accounts FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "gl_accounts_manage" ON public.gl_accounts;
CREATE POLICY "gl_accounts_manage" ON public.gl_accounts FOR ALL TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.gl_accounts FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.gl_accounts TO authenticated;

CREATE OR REPLACE FUNCTION public.gl_accounts_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Accounts cannot be deleted; deactivate them instead' USING ERRCODE = '42501';
  END IF;
  IF OLD.is_system AND (NEW.code <> OLD.code OR NEW.type <> OLD.type OR NEW.is_active = false) THEN
    RAISE EXCEPTION 'Account % is used by automatic posting and cannot be changed or deactivated', OLD.code USING ERRCODE = '42501';
  END IF;
  IF NEW.code <> OLD.code AND EXISTS (SELECT 1 FROM public.gl_lines WHERE account_id = OLD.id) THEN
    RAISE EXCEPTION 'An account with postings cannot be renumbered' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

-- ---------------------------------------------------------------------------
-- Journals (append-only, balanced, period-locked)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.gl_journals (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  journal_no    BIGSERIAL UNIQUE,
  entry_date    DATE NOT NULL DEFAULT current_date,
  memo          TEXT NOT NULL,
  kind          TEXT NOT NULL DEFAULT 'auto' CHECK (kind IN ('auto', 'manual', 'reversal')),
  source_table  TEXT,
  source_id     TEXT,
  source_event  TEXT NOT NULL DEFAULT 'post',
  reason        TEXT,
  approval_id   UUID UNIQUE REFERENCES public.approval_requests(id),
  reversal_of   UUID UNIQUE REFERENCES public.gl_journals(id),
  created_by    UUID,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS gl_journals_source_once ON public.gl_journals (source_table, source_id, source_event)
  WHERE kind = 'auto' AND source_table IS NOT NULL;
CREATE INDEX IF NOT EXISTS gl_journals_date ON public.gl_journals (entry_date);

CREATE TABLE IF NOT EXISTS public.gl_lines (
  id         BIGSERIAL PRIMARY KEY,
  journal_id UUID NOT NULL REFERENCES public.gl_journals(id),
  account_id UUID NOT NULL REFERENCES public.gl_accounts(id),
  debit      NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (debit >= 0),
  credit     NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (credit >= 0),
  CHECK (debit = 0 OR credit = 0),
  CHECK (debit > 0 OR credit > 0)
);
CREATE INDEX IF NOT EXISTS gl_lines_journal ON public.gl_lines (journal_id);
CREATE INDEX IF NOT EXISTS gl_lines_account ON public.gl_lines (account_id);

DROP TRIGGER IF EXISTS gl_accounts_protect ON public.gl_accounts;
CREATE TRIGGER gl_accounts_protect BEFORE UPDATE OR DELETE ON public.gl_accounts
  FOR EACH ROW EXECUTE FUNCTION public.gl_accounts_guard();

ALTER TABLE public.gl_journals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gl_lines ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "gl_journals_select" ON public.gl_journals;
CREATE POLICY "gl_journals_select" ON public.gl_journals FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS "gl_lines_select" ON public.gl_lines;
CREATE POLICY "gl_lines_select" ON public.gl_lines FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.gl_journals, public.gl_lines FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.gl_journals, public.gl_lines TO authenticated;

CREATE OR REPLACE FUNCTION public.gl_immutable() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  RAISE EXCEPTION 'Ledger entries cannot be changed or deleted; post a reversal instead' USING ERRCODE = '42501';
END $$;
DROP TRIGGER IF EXISTS gl_journals_immutable ON public.gl_journals;
CREATE TRIGGER gl_journals_immutable BEFORE UPDATE OR DELETE ON public.gl_journals FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS gl_lines_immutable ON public.gl_lines;
CREATE TRIGGER gl_lines_immutable BEFORE UPDATE OR DELETE ON public.gl_lines FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS gl_journals_truncate ON public.gl_journals;
CREATE TRIGGER gl_journals_truncate BEFORE TRUNCATE ON public.gl_journals FOR EACH STATEMENT EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS gl_lines_truncate ON public.gl_lines;
CREATE TRIGGER gl_lines_truncate BEFORE TRUNCATE ON public.gl_lines FOR EACH STATEMENT EXECUTE FUNCTION public.gl_immutable();

-- Every journal must balance (checked at commit, after all its lines are in).
CREATE OR REPLACE FUNCTION public.gl_check_balanced() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE d NUMERIC; c NUMERIC;
BEGIN
  SELECT COALESCE(sum(debit), 0), COALESCE(sum(credit), 0) INTO d, c FROM public.gl_lines WHERE journal_id = NEW.journal_id;
  IF d <> c THEN
    RAISE EXCEPTION 'Journal does not balance: debits % vs credits %', d, c USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS gl_lines_balanced ON public.gl_lines;
CREATE CONSTRAINT TRIGGER gl_lines_balanced AFTER INSERT ON public.gl_lines
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.gl_check_balanced();

-- ---------------------------------------------------------------------------
-- Periods
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.gl_periods (
  month       DATE PRIMARY KEY CHECK (month = date_trunc('month', month)::DATE),
  status      TEXT NOT NULL DEFAULT 'closed' CHECK (status IN ('open', 'closed')),
  closed_by   UUID,
  closed_at   TIMESTAMPTZ,
  reopened_by UUID,
  reopened_at TIMESTAMPTZ,
  reopen_reason TEXT
);
ALTER TABLE public.gl_periods ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "gl_periods_select" ON public.gl_periods;
CREATE POLICY "gl_periods_select" ON public.gl_periods FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.gl_periods FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.gl_periods TO authenticated;

CREATE OR REPLACE FUNCTION public.gl_period_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.gl_periods WHERE month = date_trunc('month', NEW.entry_date)::DATE AND status = 'closed') THEN
    RAISE EXCEPTION 'The books for % are closed', to_char(NEW.entry_date, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS gl_journals_period ON public.gl_journals;
CREATE TRIGGER gl_journals_period BEFORE INSERT ON public.gl_journals FOR EACH ROW EXECUTE FUNCTION public.gl_period_guard();

CREATE OR REPLACE FUNCTION public.close_period(p_month DATE) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can close a period' USING ERRCODE = '42501';
  END IF;
  IF m >= date_trunc('month', current_date)::DATE THEN
    RAISE EXCEPTION 'A month can only be closed after it has ended' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.gl_periods (month, status, closed_by, closed_at) VALUES (m, 'closed', auth.uid(), now())
  ON CONFLICT (month) DO UPDATE SET status = 'closed', closed_by = auth.uid(), closed_at = now();
END $$;

-- Reopening needs an approved period_reopen request (subject_id = the month) decided by someone else.
CREATE OR REPLACE FUNCTION public.reopen_period(p_month DATE, p_approval_id UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE; a RECORD;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can reopen a closed month' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO a FROM public.approval_requests WHERE id = p_approval_id;
  IF NOT FOUND OR a.kind <> 'period_reopen' OR a.status <> 'approved' OR a.subject_id IS DISTINCT FROM m::TEXT
     OR a.decided_by IS NULL OR a.decided_by = a.requested_by THEN
    RAISE EXCEPTION 'An approved request from the owner for % is needed to reopen it', to_char(m, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  UPDATE public.gl_periods SET status = 'open', reopened_by = auth.uid(), reopened_at = now(), reopen_reason = a.reason WHERE month = m;
END $$;

-- ---------------------------------------------------------------------------
-- Internal posting helper (not callable by clients)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.gl_post(
  p_date DATE, p_memo TEXT, p_source_table TEXT, p_source_id TEXT, p_lines JSONB,
  p_event TEXT DEFAULT 'post', p_kind TEXT DEFAULT 'auto', p_reason TEXT DEFAULT NULL,
  p_approval UUID DEFAULT NULL, p_reversal_of UUID DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE jid UUID; l JSONB; acc UUID;
BEGIN
  INSERT INTO public.gl_journals (entry_date, memo, kind, source_table, source_id, source_event, reason, approval_id, reversal_of, created_by)
  VALUES (COALESCE(p_date, current_date), p_memo, p_kind, p_source_table, p_source_id, p_event, p_reason, p_approval, p_reversal_of, auth.uid())
  ON CONFLICT DO NOTHING
  RETURNING id INTO jid;
  IF jid IS NULL THEN RETURN NULL; END IF;   -- already posted for this event
  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    SELECT id INTO acc FROM public.gl_accounts WHERE code = l ->> 'code';
    IF acc IS NULL THEN RAISE EXCEPTION 'Unknown account %', l ->> 'code'; END IF;
    IF COALESCE((l ->> 'debit')::NUMERIC, 0) > 0 OR COALESCE((l ->> 'credit')::NUMERIC, 0) > 0 THEN
      INSERT INTO public.gl_lines (journal_id, account_id, debit, credit)
      VALUES (jid, acc, ROUND(COALESCE((l ->> 'debit')::NUMERIC, 0), 2), ROUND(COALESCE((l ->> 'credit')::NUMERIC, 0), 2));
    END IF;
  END LOOP;
  RETURN jid;
END $$;
REVOKE ALL ON FUNCTION public.gl_post(DATE, TEXT, TEXT, TEXT, JSONB, TEXT, TEXT, TEXT, UUID, UUID) FROM PUBLIC, anon, authenticated;

-- Map free-text payment methods used across the app to the ledger's methods.
CREATE OR REPLACE FUNCTION public.normalize_method(p TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN lower(coalesce(p, '')) ~ '(momo|mobile|mtn|vodafone|telecel|airtel|wallet)' THEN 'mobile_money'
    WHEN lower(coalesce(p, '')) ~ '(card|credit|debit|visa|master|pos)' THEN 'card'
    WHEN lower(coalesce(p, '')) ~ '(bank|transfer|cheque|check|wire)' THEN 'bank'
    WHEN lower(coalesce(p, '')) ~ '(room|folio|charge|account|credit account)' THEN 'room_charge'
    ELSE 'cash' END;
$$;

CREATE OR REPLACE FUNCTION public.method_account(p_method TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_method WHEN 'cash' THEN '1000' WHEN 'mobile_money' THEN '1010' WHEN 'bank' THEN '1020'
                       WHEN 'card' THEN '1030' ELSE '1100' END;
$$;

CREATE OR REPLACE FUNCTION public.department_account(p_dept TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_dept WHEN 'rooms' THEN '4000' WHEN 'restaurant' THEN '4100' WHEN 'bar' THEN '4200'
                     WHEN 'pool' THEN '4300' WHEN 'deposit' THEN '2200' ELSE '4400' END;
$$;

-- ---------------------------------------------------------------------------
-- Payments: every receipt by method, with a reference that can be checked against the bank / mobile-money record
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.payments (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  paid_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  business_date DATE NOT NULL DEFAULT current_date,
  department   TEXT NOT NULL CHECK (department IN ('rooms', 'restaurant', 'bar', 'pool', 'services', 'deposit')),
  method       TEXT NOT NULL CHECK (method IN ('cash', 'mobile_money', 'card', 'bank', 'room_charge')),
  amount       NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  reference    TEXT,
  payer        TEXT,
  received_by  UUID DEFAULT auth.uid(),
  source_table TEXT,
  source_id    TEXT,
  post_ledger  BOOLEAN NOT NULL DEFAULT true,   -- false when the source posts its own journal (check-out settlement)
  method_assumed BOOLEAN NOT NULL DEFAULT false,
  notes        TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (method NOT IN ('mobile_money', 'bank', 'card') OR reference IS NOT NULL OR source_table IS NOT NULL)
);
CREATE UNIQUE INDEX IF NOT EXISTS payments_reference_unique ON public.payments (method, lower(btrim(reference)))
  WHERE reference IS NOT NULL AND btrim(reference) <> '';
CREATE UNIQUE INDEX IF NOT EXISTS payments_source_once ON public.payments (source_table, source_id) WHERE source_table IS NOT NULL;
CREATE INDEX IF NOT EXISTS payments_day ON public.payments (business_date, department, method);
CREATE INDEX IF NOT EXISTS payments_cashier ON public.payments (received_by, business_date);

ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "payments_select" ON public.payments;
CREATE POLICY "payments_select" ON public.payments FOR SELECT TO authenticated
  USING (public.app_is_finance() OR received_by = auth.uid());
DROP POLICY IF EXISTS "payments_insert" ON public.payments;
CREATE POLICY "payments_insert" ON public.payments FOR INSERT TO authenticated WITH CHECK (received_by = auth.uid());
REVOKE ALL ON public.payments FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON public.payments TO authenticated;

CREATE OR REPLACE FUNCTION public.payments_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    RAISE EXCEPTION 'Payments cannot be changed or deleted; record a refund approved by a manager instead' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL THEN NEW.received_by := auth.uid(); END IF;   -- always the signed-in person
  IF NEW.reference IS NOT NULL THEN NEW.reference := btrim(NEW.reference); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS payments_protect ON public.payments;
CREATE TRIGGER payments_protect BEFORE INSERT OR UPDATE OR DELETE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.payments_guard();
DROP TRIGGER IF EXISTS payments_no_truncate ON public.payments;
CREATE TRIGGER payments_no_truncate BEFORE TRUNCATE ON public.payments FOR EACH STATEMENT EXECUTE FUNCTION public.gl_immutable();

-- Post a receipt: Dr cash/momo/bank/card (or receivable), Cr revenue (net of tax) and tax payable.
CREATE OR REPLACE FUNCTION public.payments_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rate NUMERIC; tax NUMERIC := 0; lines JSONB;
BEGIN
  IF NOT NEW.post_ledger THEN RETURN NEW; END IF;
  IF NEW.department <> 'deposit' THEN
    SELECT COALESCE((value ->> NEW.department)::NUMERIC, 0) INTO rate FROM public.hotel_settings WHERE key = 'tax_rates';
    tax := ROUND(NEW.amount * COALESCE(rate, 0) / (100 + COALESCE(rate, 0)), 2);
  END IF;
  lines := jsonb_build_array(
    jsonb_build_object('code', public.method_account(NEW.method), 'debit', NEW.amount),
    jsonb_build_object('code', public.department_account(NEW.department), 'credit', NEW.amount - tax));
  IF tax > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '2100', 'credit', tax)); END IF;
  PERFORM public.gl_post(NEW.business_date, format('%s receipt (%s)', initcap(NEW.department), NEW.method),
                         'payments', NEW.id::TEXT, lines);
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS payments_to_ledger ON public.payments;
CREATE TRIGGER payments_to_ledger AFTER INSERT ON public.payments FOR EACH ROW EXECUTE FUNCTION public.payments_post();

-- Receipts created by the screens that already exist -------------------------------------------------
ALTER TABLE public.checkin_records ADD COLUMN IF NOT EXISTS deposit_method TEXT DEFAULT 'cash';
ALTER TABLE public.checkin_records ADD COLUMN IF NOT EXISTS deposit_reference TEXT;

CREATE OR REPLACE FUNCTION public.src_pool_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m TEXT := public.normalize_method(NEW.payment_method);
BEGIN
  IF COALESCE(NEW.amount, 0) > 0 AND m <> 'room_charge' THEN
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, method_assumed, business_date)
    VALUES ('pool', m, NEW.amount, NEW.guest_name, 'pool_visits', NEW.id::TEXT, auth.uid(), NEW.payment_method IS NULL, current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.src_deposit_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF COALESCE(NEW.deposit_amount, 0) > 0 THEN
    INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, business_date)
    VALUES ('deposit', public.normalize_method(NEW.deposit_method), NEW.deposit_amount, NEW.deposit_reference, NEW.guest_name,
            'checkin_records', NEW.id::TEXT, COALESCE(NEW.checked_in_by, auth.uid()), current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.src_order_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m TEXT := public.normalize_method(NEW.payment_method);
BEGIN
  IF NEW.payment_status = 'paid' AND COALESCE(OLD.payment_status, '') <> 'paid' AND COALESCE(NEW.total_amount, 0) > 0
     AND m <> 'room_charge' THEN
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, method_assumed, business_date)
    VALUES ('restaurant', m, NEW.total_amount, NULL, 'restaurant_orders', NEW.id::TEXT, auth.uid(), NEW.payment_method IS NULL, current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

DO $$
BEGIN
  IF to_regclass('public.pool_visits') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS pool_visit_payment ON public.pool_visits;
    CREATE TRIGGER pool_visit_payment AFTER INSERT ON public.pool_visits FOR EACH ROW EXECUTE FUNCTION public.src_pool_payment();
  END IF;
  IF to_regclass('public.checkin_records') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS checkin_deposit_payment ON public.checkin_records;
    CREATE TRIGGER checkin_deposit_payment AFTER INSERT ON public.checkin_records FOR EACH ROW EXECUTE FUNCTION public.src_deposit_payment();
  END IF;
  IF to_regclass('public.restaurant_orders') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS restaurant_order_payment ON public.restaurant_orders;
    CREATE TRIGGER restaurant_order_payment AFTER UPDATE OF payment_status ON public.restaurant_orders FOR EACH ROW EXECUTE FUNCTION public.src_order_payment();
  END IF;
END $$;

-- Cash/momo/card taken by a cashier outside those screens (bar sales, services, invoices): record it here.
CREATE OR REPLACE FUNCTION public.record_payment(
  p_department TEXT, p_method TEXT, p_amount NUMERIC, p_reference TEXT DEFAULT NULL,
  p_payer TEXT DEFAULT NULL, p_notes TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE pid UUID;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  INSERT INTO public.payments (department, method, amount, reference, payer, notes, received_by)
  VALUES (p_department, p_method, p_amount, p_reference, p_payer, p_notes, auth.uid()) RETURNING id INTO pid;
  RETURN pid;
END $$;
GRANT EXECUTE ON FUNCTION public.record_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Manual journals (reason + approval by a different manager) and reversals
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.post_manual_journal(
  p_date DATE, p_memo TEXT, p_reason TEXT, p_lines JSONB, p_approval_id UUID
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a RECORD; jid UUID;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can post journals' USING ERRCODE = '42501'; END IF;
  IF char_length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'A reason is required for a manual journal' USING ERRCODE = '22023'; END IF;
  SELECT * INTO a FROM public.approval_requests WHERE id = p_approval_id;
  IF NOT FOUND OR a.kind <> 'manual_journal' OR a.status <> 'approved' OR a.requested_by <> auth.uid()
     OR a.decided_by IS NULL OR a.decided_by = auth.uid() THEN
    RAISE EXCEPTION 'An approved manual_journal request from you, decided by someone else, is required' USING ERRCODE = '42501';
  END IF;
  jid := public.gl_post(p_date, p_memo, 'manual', p_approval_id::TEXT, p_lines, 'post', 'manual', p_reason, p_approval_id);
  IF jid IS NULL THEN RAISE EXCEPTION 'This approval was already used' USING ERRCODE = '23505'; END IF;
  RETURN jid;
END $$;
GRANT EXECUTE ON FUNCTION public.post_manual_journal(DATE, TEXT, TEXT, JSONB, UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.reverse_journal(p_journal_id UUID, p_reason TEXT) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j RECORD; lines JSONB; rid UUID;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only management can reverse a journal' USING ERRCODE = '42501'; END IF;
  IF char_length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'A reason is required' USING ERRCODE = '22023'; END IF;
  SELECT * INTO j FROM public.gl_journals WHERE id = p_journal_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Journal not found'; END IF;
  IF j.kind = 'reversal' THEN RAISE EXCEPTION 'A reversal cannot be reversed'; END IF;
  SELECT jsonb_agg(jsonb_build_object('code', a.code, 'debit', l.credit, 'credit', l.debit)) INTO lines
  FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = j.id;
  rid := public.gl_post(current_date, 'Reversal of journal #' || j.journal_no, 'reversal', j.id::TEXT, lines, 'post', 'reversal', p_reason, NULL, j.id);
  IF rid IS NULL THEN RAISE EXCEPTION 'Journal #% was already reversed', j.journal_no USING ERRCODE = '23505'; END IF;
  RETURN rid;
END $$;
GRANT EXECUTE ON FUNCTION public.reverse_journal(UUID, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Statements
-- ---------------------------------------------------------------------------
-- Activity between two dates, per account.
CREATE OR REPLACE FUNCTION public.gl_trial_balance(p_from DATE, p_to DATE)
RETURNS TABLE (code TEXT, name TEXT, type TEXT, debit NUMERIC, credit NUMERIC)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT a.code, a.name, a.type, COALESCE(s.d, 0), COALESCE(s.c, 0)
  FROM public.gl_accounts a
  LEFT JOIN (
    SELECT l.account_id, sum(l.debit) AS d, sum(l.credit) AS c
    FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
    WHERE j.entry_date BETWEEN p_from AND p_to GROUP BY l.account_id
  ) s ON s.account_id = a.id
  ORDER BY a.code;
END $$;
GRANT EXECUTE ON FUNCTION public.gl_trial_balance(DATE, DATE) TO authenticated;

-- Cumulative balances up to a date (balance sheet).
CREATE OR REPLACE FUNCTION public.gl_balances_as_of(p_to DATE)
RETURNS TABLE (code TEXT, name TEXT, type TEXT, debit NUMERIC, credit NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT * FROM public.gl_trial_balance('1900-01-01'::DATE, p_to);
$$;
GRANT EXECUTE ON FUNCTION public.gl_balances_as_of(DATE) TO authenticated;

-- Account statement: every line with its journal, source and who posted it.
CREATE OR REPLACE FUNCTION public.gl_account_ledger(p_code TEXT, p_from DATE, p_to DATE)
RETURNS TABLE (entry_date DATE, journal_no BIGINT, memo TEXT, kind TEXT, source_table TEXT, source_id TEXT,
               debit NUMERIC, credit NUMERIC, created_by UUID)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT j.entry_date, j.journal_no, j.memo, j.kind, j.source_table, j.source_id, l.debit, l.credit, j.created_by
  FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id
  WHERE a.code = p_code AND j.entry_date BETWEEN p_from AND p_to
  ORDER BY j.entry_date, j.journal_no;
END $$;
GRANT EXECUTE ON FUNCTION public.gl_account_ledger(TEXT, DATE, DATE) TO authenticated;

-- Audit new tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['gl_accounts', 'gl_periods', 'hotel_settings', 'payments'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
  END LOOP;
END $$;

-- ---- migrations/20261103_cash_controls.sql
-- =====================================================================================
-- Cash controls (proposal sections 5 and 6)
--   * expenses                receipt + category + approver; budgets per category
--   * petty cash              floats per department, numbered vouchers, shift counts
--   * daily cash-up           blind count per cashier; expected figures come from recorded receipts
--   * bank / mobile-money reconciliation: revenue earned vs money actually received
-- Needs 20261102_accounting_ledger.sql. Safe to run more than once.
-- =====================================================================================

-- Receipts bucket (private). Staff upload; finance reads.
INSERT INTO storage.buckets (id, name, public) VALUES ('receipts', 'receipts', false) ON CONFLICT (id) DO NOTHING;
DROP POLICY IF EXISTS "receipts_upload" ON storage.objects;
CREATE POLICY "receipts_upload" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'receipts');
DROP POLICY IF EXISTS "receipts_read" ON storage.objects;
CREATE POLICY "receipts_read" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'receipts' AND (public.app_is_finance() OR owner = auth.uid()));

-- Shared guard: rows here are never deleted.
CREATE OR REPLACE FUNCTION public.no_delete() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  RAISE EXCEPTION 'Records in % cannot be deleted', TG_TABLE_NAME USING ERRCODE = '42501';
END $$;

-- ---------------------------------------------------------------------------
-- Expenses and budgets
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.expense_budgets (
  account_id UUID NOT NULL REFERENCES public.gl_accounts(id),
  month      DATE NOT NULL CHECK (month = date_trunc('month', month)::DATE),
  amount     NUMERIC(14, 2) NOT NULL CHECK (amount >= 0),
  PRIMARY KEY (account_id, month)
);
ALTER TABLE public.expense_budgets ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "budgets_select" ON public.expense_budgets;
CREATE POLICY "budgets_select" ON public.expense_budgets FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS "budgets_write" ON public.expense_budgets;
CREATE POLICY "budgets_write" ON public.expense_budgets FOR ALL TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.expense_budgets FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.expense_budgets TO authenticated;

CREATE TABLE IF NOT EXISTS public.expenses (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expense_no    BIGSERIAL UNIQUE,
  expense_date  DATE NOT NULL DEFAULT current_date,
  account_id    UUID NOT NULL REFERENCES public.gl_accounts(id),
  amount        NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  payee         TEXT NOT NULL CHECK (char_length(btrim(payee)) >= 2),
  description   TEXT NOT NULL CHECK (char_length(btrim(description)) >= 3),
  receipt_path  TEXT NOT NULL CHECK (char_length(btrim(receipt_path)) >= 3),
  paid_from     TEXT NOT NULL CHECK (paid_from IN ('cash', 'mobile_money', 'bank')),
  payment_ref   TEXT,
  status        TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by  UUID NOT NULL DEFAULT auth.uid(),
  approved_by   UUID,
  decided_at    TIMESTAMPTZ,
  decision_note TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS expenses_status ON public.expenses (status, expense_date DESC);
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "expenses_select" ON public.expenses;
CREATE POLICY "expenses_select" ON public.expenses FOR SELECT TO authenticated USING (public.app_is_finance() OR requested_by = auth.uid());
DROP POLICY IF EXISTS "expenses_insert" ON public.expenses;
CREATE POLICY "expenses_insert" ON public.expenses FOR INSERT TO authenticated WITH CHECK (requested_by = auth.uid());
DROP POLICY IF EXISTS "expenses_decide" ON public.expenses;
CREATE POLICY "expenses_decide" ON public.expenses FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.expenses FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.expenses TO authenticated;

CREATE OR REPLACE FUNCTION public.expenses_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE acc RECORD; spent NUMERIC; budget NUMERIC; paid_account TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT * INTO acc FROM public.gl_accounts WHERE id = NEW.account_id;
    IF acc.type NOT IN ('expense', 'cogs') OR NOT acc.is_active THEN
      RAISE EXCEPTION 'Choose an active expense category' USING ERRCODE = '22023';
    END IF;
    IF auth.uid() IS NOT NULL THEN NEW.requested_by := auth.uid(); END IF;
    NEW.status := 'pending'; NEW.approved_by := NULL; NEW.decided_at := NULL;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'pending' THEN
    RAISE EXCEPTION 'This expense was already % and cannot be changed', OLD.status USING ERRCODE = '42501';
  END IF;
  IF to_jsonb(NEW) - 'status' - 'approved_by' - 'decided_at' - 'decision_note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'approved_by' - 'decided_at' - 'decision_note' THEN
    RAISE EXCEPTION 'Only the decision can be recorded on an expense' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'pending' THEN RETURN NEW; END IF;

  IF auth.uid() IS NOT NULL THEN
    IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve expenses' USING ERRCODE = '42501'; END IF;
    IF auth.uid() = OLD.requested_by THEN RAISE EXCEPTION 'You cannot approve your own expense' USING ERRCODE = '42501'; END IF;
    NEW.approved_by := auth.uid();
  END IF;
  NEW.decided_at := now();

  IF NEW.status = 'approved' THEN
    -- Budget: spending beyond the month's budget needs an administrator (the owner).
    SELECT amount INTO budget FROM public.expense_budgets WHERE account_id = NEW.account_id AND month = date_trunc('month', NEW.expense_date)::DATE;
    IF budget IS NOT NULL THEN
      SELECT COALESCE(sum(amount), 0) INTO spent FROM public.expenses
      WHERE account_id = NEW.account_id AND status = 'approved' AND id <> NEW.id
        AND date_trunc('month', expense_date) = date_trunc('month', NEW.expense_date);
      IF spent + NEW.amount > budget AND auth.uid() IS NOT NULL AND NOT public.app_is_admin() THEN
        RAISE EXCEPTION 'This would take the category over its monthly budget (% of %); the owner must approve it', spent + NEW.amount, budget USING ERRCODE = '42501';
      END IF;
    END IF;
    paid_account := public.method_account(NEW.paid_from);
    PERFORM public.gl_post(NEW.expense_date, format('Expense #%s: %s', NEW.expense_no, NEW.description), 'expenses', NEW.id::TEXT,
      jsonb_build_array(
        jsonb_build_object('code', (SELECT code FROM public.gl_accounts WHERE id = NEW.account_id), 'debit', NEW.amount),
        jsonb_build_object('code', paid_account, 'credit', NEW.amount)));
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS expenses_protect ON public.expenses;
CREATE TRIGGER expenses_protect BEFORE INSERT OR UPDATE ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.expenses_guard();
DROP TRIGGER IF EXISTS expenses_no_delete ON public.expenses;
CREATE TRIGGER expenses_no_delete BEFORE DELETE ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.no_delete();

-- ---------------------------------------------------------------------------
-- Petty cash
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.petty_cash_floats (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  department  TEXT NOT NULL UNIQUE,
  custodian   UUID NOT NULL,
  float_size  NUMERIC(12, 2) NOT NULL CHECK (float_size >= 0),   -- the agreed imprest amount
  is_active   BOOLEAN NOT NULL DEFAULT true,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.petty_cash_topups (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  float_id   UUID NOT NULL REFERENCES public.petty_cash_floats(id),
  amount     NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  note       TEXT,
  topped_up_by UUID NOT NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE SEQUENCE IF NOT EXISTS public.petty_cash_voucher_seq;
CREATE TABLE IF NOT EXISTS public.petty_cash_vouchers (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  voucher_no   TEXT NOT NULL UNIQUE DEFAULT ('PV-' || lpad(nextval('public.petty_cash_voucher_seq')::TEXT, 6, '0')),
  float_id     UUID NOT NULL REFERENCES public.petty_cash_floats(id),
  account_id   UUID NOT NULL REFERENCES public.gl_accounts(id),
  amount       NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  payee        TEXT NOT NULL CHECK (char_length(btrim(payee)) >= 2),
  description  TEXT NOT NULL CHECK (char_length(btrim(description)) >= 3),
  receipt_path TEXT NOT NULL CHECK (char_length(btrim(receipt_path)) >= 3),
  status       TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by UUID NOT NULL DEFAULT auth.uid(),
  approved_by  UUID,
  decided_at   TIMESTAMPTZ,
  decision_note TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.petty_cash_counts (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  float_id      UUID NOT NULL REFERENCES public.petty_cash_floats(id),
  shift         TEXT NOT NULL DEFAULT 'day',
  counted       NUMERIC(12, 2) NOT NULL CHECK (counted >= 0),
  expected      NUMERIC(12, 2) NOT NULL,
  difference    NUMERIC(12, 2) NOT NULL,
  counted_by    UUID NOT NULL DEFAULT auth.uid(),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['petty_cash_floats', 'petty_cash_topups', 'petty_cash_vouchers', 'petty_cash_counts'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON public.petty_cash_floats TO authenticated;
GRANT SELECT, INSERT ON public.petty_cash_topups, public.petty_cash_counts TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.petty_cash_vouchers TO authenticated;

CREATE OR REPLACE FUNCTION public.petty_cash_balance(p_float UUID) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((SELECT sum(amount) FROM public.petty_cash_topups WHERE float_id = p_float), 0)
       + COALESCE((SELECT sum(difference) FROM public.petty_cash_counts WHERE float_id = p_float), 0)
       - COALESCE((SELECT sum(amount) FROM public.petty_cash_vouchers WHERE float_id = p_float AND status = 'approved'), 0);
$$;

DROP POLICY IF EXISTS "floats_select" ON public.petty_cash_floats;
CREATE POLICY "floats_select" ON public.petty_cash_floats FOR SELECT TO authenticated USING (public.app_is_finance() OR custodian = auth.uid());
DROP POLICY IF EXISTS "floats_manage" ON public.petty_cash_floats;
CREATE POLICY "floats_manage" ON public.petty_cash_floats FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "topups_select" ON public.petty_cash_topups;
CREATE POLICY "topups_select" ON public.petty_cash_topups FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS "topups_insert" ON public.petty_cash_topups;
CREATE POLICY "topups_insert" ON public.petty_cash_topups FOR INSERT TO authenticated WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "vouchers_select" ON public.petty_cash_vouchers;
CREATE POLICY "vouchers_select" ON public.petty_cash_vouchers FOR SELECT TO authenticated
  USING (public.app_is_finance() OR requested_by = auth.uid()
         OR EXISTS (SELECT 1 FROM public.petty_cash_floats f WHERE f.id = float_id AND f.custodian = auth.uid()));
DROP POLICY IF EXISTS "vouchers_insert" ON public.petty_cash_vouchers;
CREATE POLICY "vouchers_insert" ON public.petty_cash_vouchers FOR INSERT TO authenticated
  WITH CHECK (requested_by = auth.uid()
              AND EXISTS (SELECT 1 FROM public.petty_cash_floats f WHERE f.id = float_id AND f.is_active AND (f.custodian = auth.uid() OR public.app_is_manager())));
DROP POLICY IF EXISTS "vouchers_decide" ON public.petty_cash_vouchers;
CREATE POLICY "vouchers_decide" ON public.petty_cash_vouchers FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "counts_select" ON public.petty_cash_counts;
CREATE POLICY "counts_select" ON public.petty_cash_counts FOR SELECT TO authenticated
  USING (public.app_is_finance() OR counted_by = auth.uid());

-- Top-ups come from cash on hand into petty cash.
CREATE OR REPLACE FUNCTION public.petty_topup_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL THEN NEW.topped_up_by := auth.uid(); END IF;
  RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.petty_topup_ledger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.gl_post(current_date, 'Petty cash top-up', 'petty_cash_topups', NEW.id::TEXT,
    jsonb_build_array(jsonb_build_object('code', '1300', 'debit', NEW.amount), jsonb_build_object('code', '1000', 'credit', NEW.amount)));
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS petty_topup_before ON public.petty_cash_topups;
CREATE TRIGGER petty_topup_before BEFORE INSERT ON public.petty_cash_topups FOR EACH ROW EXECUTE FUNCTION public.petty_topup_post();
DROP TRIGGER IF EXISTS petty_topup_after ON public.petty_cash_topups;
CREATE TRIGGER petty_topup_after AFTER INSERT ON public.petty_cash_topups FOR EACH ROW EXECUTE FUNCTION public.petty_topup_ledger();

-- Vouchers: within the limit and the float balance they post at once; above the limit a manager must approve.
CREATE OR REPLACE FUNCTION public.voucher_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE lim NUMERIC := public.setting_num('petty_cash_limit', 100); bal NUMERIC; acc RECORD; code TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT * INTO acc FROM public.gl_accounts WHERE id = NEW.account_id;
    IF acc.type NOT IN ('expense', 'cogs') OR NOT acc.is_active THEN RAISE EXCEPTION 'Choose an active expense category' USING ERRCODE = '22023'; END IF;
    IF auth.uid() IS NOT NULL THEN NEW.requested_by := auth.uid(); END IF;
    NEW.approved_by := NULL; NEW.decided_at := NULL; NEW.status := 'pending';
    IF NEW.amount <= lim THEN
      bal := public.petty_cash_balance(NEW.float_id);
      IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
      NEW.status := 'approved'; NEW.decided_at := now(); NEW.decision_note := 'Within the petty cash limit';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'pending' THEN RAISE EXCEPTION 'This voucher was already % and cannot be changed', OLD.status USING ERRCODE = '42501'; END IF;
  IF to_jsonb(NEW) - 'status' - 'approved_by' - 'decided_at' - 'decision_note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'approved_by' - 'decided_at' - 'decision_note' THEN
    RAISE EXCEPTION 'Only the decision can be recorded on a voucher' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'pending' THEN RETURN NEW; END IF;
  IF auth.uid() IS NOT NULL THEN
    IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve vouchers' USING ERRCODE = '42501'; END IF;
    IF auth.uid() = OLD.requested_by THEN RAISE EXCEPTION 'You cannot approve your own voucher' USING ERRCODE = '42501'; END IF;
    NEW.approved_by := auth.uid();
  END IF;
  NEW.decided_at := now();
  IF NEW.status = 'approved' THEN
    bal := public.petty_cash_balance(NEW.float_id);
    IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
  END IF;
  RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.voucher_ledger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status = 'approved' AND (TG_OP = 'INSERT' OR OLD.status <> 'approved') THEN
    PERFORM public.gl_post(current_date, format('Petty cash %s: %s', NEW.voucher_no, NEW.description), 'petty_cash_vouchers', NEW.id::TEXT,
      jsonb_build_array(
        jsonb_build_object('code', (SELECT code FROM public.gl_accounts WHERE id = NEW.account_id), 'debit', NEW.amount),
        jsonb_build_object('code', '1300', 'credit', NEW.amount)));
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS voucher_before ON public.petty_cash_vouchers;
CREATE TRIGGER voucher_before BEFORE INSERT OR UPDATE ON public.petty_cash_vouchers FOR EACH ROW EXECUTE FUNCTION public.voucher_guard();
DROP TRIGGER IF EXISTS voucher_after ON public.petty_cash_vouchers;
CREATE TRIGGER voucher_after AFTER INSERT OR UPDATE ON public.petty_cash_vouchers FOR EACH ROW EXECUTE FUNCTION public.voucher_ledger();

-- Shift count: the custodian counts the drawer; the expected balance is worked out here, not typed in.
CREATE OR REPLACE FUNCTION public.count_petty_cash(p_float UUID, p_counted NUMERIC, p_shift TEXT DEFAULT 'day') RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE f RECORD; exp NUMERIC; diff NUMERIC; cid UUID;
BEGIN
  SELECT * INTO f FROM public.petty_cash_floats WHERE id = p_float;
  IF NOT FOUND THEN RAISE EXCEPTION 'Float not found'; END IF;
  IF auth.uid() IS NULL OR (f.custodian <> auth.uid() AND NOT public.app_is_manager()) THEN
    RAISE EXCEPTION 'Only the custodian or a manager can count this float' USING ERRCODE = '42501';
  END IF;
  exp := public.petty_cash_balance(p_float);
  diff := ROUND(p_counted - exp, 2);
  INSERT INTO public.petty_cash_counts (float_id, shift, counted, expected, difference, counted_by)
  VALUES (p_float, COALESCE(NULLIF(btrim(p_shift), ''), 'day'), p_counted, exp, diff, auth.uid()) RETURNING id INTO cid;
  IF diff <> 0 THEN
    PERFORM public.gl_post(current_date, format('Petty cash count difference (%s)', f.department), 'petty_cash_counts', cid::TEXT,
      CASE WHEN diff < 0
        THEN jsonb_build_array(jsonb_build_object('code', '6090', 'debit', -diff), jsonb_build_object('code', '1300', 'credit', -diff))
        ELSE jsonb_build_array(jsonb_build_object('code', '1300', 'debit', diff), jsonb_build_object('code', '6090', 'credit', diff)) END);
  END IF;
  RETURN jsonb_build_object('counted', p_counted, 'expected', exp, 'difference', diff);
END $$;
GRANT EXECUTE ON FUNCTION public.count_petty_cash(UUID, NUMERIC, TEXT) TO authenticated;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['petty_cash_topups', 'petty_cash_counts'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS %I_immutable ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER %I_immutable BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.gl_immutable()', t, t);
  END LOOP;
  DROP TRIGGER IF EXISTS vouchers_no_delete ON public.petty_cash_vouchers;
  CREATE TRIGGER vouchers_no_delete BEFORE DELETE ON public.petty_cash_vouchers FOR EACH ROW EXECUTE FUNCTION public.no_delete();
  DROP TRIGGER IF EXISTS floats_no_delete ON public.petty_cash_floats;
  CREATE TRIGGER floats_no_delete BEFORE DELETE ON public.petty_cash_floats FOR EACH ROW EXECUTE FUNCTION public.no_delete();
END $$;

-- ---------------------------------------------------------------------------
-- Daily cash-up (blind count)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.cash_ups (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  cashier       UUID NOT NULL,
  department    TEXT NOT NULL CHECK (department IN ('rooms', 'restaurant', 'bar', 'pool', 'services', 'deposit')),
  business_date DATE NOT NULL,
  shift         TEXT NOT NULL DEFAULT 'day',
  from_at       TIMESTAMPTZ NOT NULL,          -- receipts counted: after the previous cash-up
  through_at    TIMESTAMPTZ NOT NULL,
  expected_cash NUMERIC(14, 2) NOT NULL, counted_cash NUMERIC(14, 2) NOT NULL,
  expected_momo NUMERIC(14, 2) NOT NULL, counted_momo NUMERIC(14, 2) NOT NULL,
  expected_card NUMERIC(14, 2) NOT NULL, counted_card NUMERIC(14, 2) NOT NULL,
  variance      NUMERIC(14, 2) NOT NULL,       -- counted minus expected, all methods
  cash_variance NUMERIC(14, 2) NOT NULL,
  notes         TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS cash_ups_lookup ON public.cash_ups (cashier, department, through_at DESC);
ALTER TABLE public.cash_ups ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "cash_ups_select" ON public.cash_ups;
CREATE POLICY "cash_ups_select" ON public.cash_ups FOR SELECT TO authenticated USING (public.app_is_finance() OR cashier = auth.uid());
REVOKE ALL ON public.cash_ups FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.cash_ups TO authenticated;   -- rows arrive only through submit_cash_up()
DROP TRIGGER IF EXISTS cash_ups_immutable ON public.cash_ups;
CREATE TRIGGER cash_ups_immutable BEFORE UPDATE OR DELETE ON public.cash_ups FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.submit_cash_up(
  p_department TEXT, p_business_date DATE, p_shift TEXT, p_counted_cash NUMERIC, p_counted_momo NUMERIC, p_counted_card NUMERIC,
  p_notes TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  uid UUID := auth.uid(); since TIMESTAMPTZ; upto TIMESTAMPTZ := now();
  ec NUMERIC; em NUMERIC; ek NUMERIC; var NUMERIC; cvar NUMERIC; cid UUID;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF LEAST(p_counted_cash, p_counted_momo, p_counted_card) < 0 THEN RAISE EXCEPTION 'Counts cannot be negative' USING ERRCODE = '22023'; END IF;
  SELECT COALESCE(max(through_at), '-infinity') INTO since FROM public.cash_ups WHERE cashier = uid AND department = p_department;
  SELECT COALESCE(sum(amount) FILTER (WHERE method = 'cash'), 0),
         COALESCE(sum(amount) FILTER (WHERE method = 'mobile_money'), 0),
         COALESCE(sum(amount) FILTER (WHERE method = 'card'), 0)
    INTO ec, em, ek
  FROM public.payments WHERE received_by = uid AND department = p_department AND paid_at > since AND paid_at <= upto;
  cvar := ROUND(p_counted_cash - ec, 2);
  var := ROUND(p_counted_cash - ec + p_counted_momo - em + p_counted_card - ek, 2);
  INSERT INTO public.cash_ups (cashier, department, business_date, shift, from_at, through_at, expected_cash, counted_cash,
                               expected_momo, counted_momo, expected_card, counted_card, variance, cash_variance, notes)
  VALUES (uid, p_department, COALESCE(p_business_date, current_date), COALESCE(NULLIF(btrim(p_shift), ''), 'day'),
          since, upto, ec, p_counted_cash, em, p_counted_momo, ek, p_counted_card, var, cvar, p_notes)
  RETURNING id INTO cid;
  -- Cash shortage or overage is booked so the cash account shows what is really in the drawer.
  IF cvar <> 0 THEN
    PERFORM public.gl_post(COALESCE(p_business_date, current_date), format('Cash-up difference (%s)', p_department), 'cash_ups', cid::TEXT,
      CASE WHEN cvar < 0
        THEN jsonb_build_array(jsonb_build_object('code', '6090', 'debit', -cvar), jsonb_build_object('code', '1000', 'credit', -cvar))
        ELSE jsonb_build_array(jsonb_build_object('code', '1000', 'debit', cvar), jsonb_build_object('code', '6090', 'credit', cvar)) END);
  END IF;
  RETURN jsonb_build_object('id', cid, 'expected_cash', ec, 'expected_momo', em, 'expected_card', ek, 'variance', var, 'cash_variance', cvar);
END $$;
GRANT EXECUTE ON FUNCTION public.submit_cash_up(TEXT, DATE, TEXT, NUMERIC, NUMERIC, NUMERIC, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Bank / mobile-money reconciliation
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.bank_accounts (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name       TEXT NOT NULL UNIQUE,
  kind       TEXT NOT NULL CHECK (kind IN ('bank', 'mobile_money', 'card')),
  is_active  BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.bank_statement_lines (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  bank_account_id UUID NOT NULL REFERENCES public.bank_accounts(id),
  txn_date        DATE NOT NULL,
  description     TEXT,
  reference       TEXT,
  amount          NUMERIC(14, 2) NOT NULL,          -- money in is positive
  status          TEXT NOT NULL DEFAULT 'unmatched' CHECK (status IN ('unmatched', 'matched', 'ignored')),
  payment_id      UUID UNIQUE REFERENCES public.payments(id),
  match_method    TEXT,
  note            TEXT,
  imported_by     UUID DEFAULT auth.uid(),
  imported_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS statement_ref_once ON public.bank_statement_lines (bank_account_id, lower(btrim(reference)), amount)
  WHERE reference IS NOT NULL AND btrim(reference) <> '';
CREATE INDEX IF NOT EXISTS statement_lookup ON public.bank_statement_lines (bank_account_id, txn_date, status);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['bank_accounts', 'bank_statement_lines'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (public.app_is_finance())', t, t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON public.bank_accounts TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.bank_statement_lines TO authenticated;
DROP POLICY IF EXISTS "bank_accounts_write" ON public.bank_accounts;
CREATE POLICY "bank_accounts_write" ON public.bank_accounts FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "statement_import" ON public.bank_statement_lines;
CREATE POLICY "statement_import" ON public.bank_statement_lines FOR INSERT TO authenticated WITH CHECK (public.app_is_finance());
DROP POLICY IF EXISTS "statement_update" ON public.bank_statement_lines;
CREATE POLICY "statement_update" ON public.bank_statement_lines FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

-- Statement lines are evidence: they can be matched or ignored (with a note), never edited or deleted.
CREATE OR REPLACE FUNCTION public.statement_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'Statement lines cannot be deleted' USING ERRCODE = '42501'; END IF;
  IF to_jsonb(NEW) - 'status' - 'payment_id' - 'match_method' - 'note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'payment_id' - 'match_method' - 'note' THEN
    RAISE EXCEPTION 'Statement lines cannot be edited' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'ignored' AND OLD.status <> 'ignored' AND char_length(btrim(COALESCE(NEW.note, ''))) < 5 THEN
    RAISE EXCEPTION 'Say why this line is ignored' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS statement_protect ON public.bank_statement_lines;
CREATE TRIGGER statement_protect BEFORE UPDATE OR DELETE ON public.bank_statement_lines FOR EACH ROW EXECUTE FUNCTION public.statement_guard();

-- Matches statement lines to recorded receipts and raises red flags for what does not agree.
CREATE OR REPLACE FUNCTION public.reconcile_payments(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE matched INT := 0; n INT; flags_before BIGINT; flags_after BIGINT;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can reconcile' USING ERRCODE = '42501';
  END IF;
  SELECT count(*) INTO flags_before FROM public.red_flags;

  -- 1. Same reference, same amount, same kind of account.
  UPDATE public.bank_statement_lines s SET status = 'matched', payment_id = p.id, match_method = 'reference'
  FROM public.payments p, public.bank_accounts b
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to
    AND b.id = s.bank_account_id AND p.method = b.kind
    AND p.reference IS NOT NULL AND s.reference IS NOT NULL
    AND lower(btrim(p.reference)) = lower(btrim(s.reference)) AND p.amount = s.amount
    AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = p.id);
  GET DIAGNOSTICS n = ROW_COUNT; matched := matched + n;

  -- 2. Receipts that carry no reference (e.g. the pool form): same day, same amount, one to one.
  WITH cand AS (
    SELECT DISTINCT ON (s.id) s.id AS sid, p.id AS pid
    FROM public.bank_statement_lines s
    JOIN public.bank_accounts b ON b.id = s.bank_account_id
    JOIN public.payments p ON p.method = b.kind AND p.reference IS NULL AND p.amount = s.amount AND p.business_date = s.txn_date
    WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to
      AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = p.id)
    ORDER BY s.id, p.created_at)
  UPDATE public.bank_statement_lines s SET status = 'matched', payment_id = c.pid, match_method = 'amount_and_date'
  FROM cand c WHERE s.id = c.sid AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = c.pid);
  GET DIAGNOSTICS n = ROW_COUNT; matched := matched + n;

  -- 3. Same reference but a different amount.
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'amount_mismatch:' || s.id, 'amount_mismatch', 'high', 'bank_statement_lines', s.id::TEXT, p.received_by, s.amount - p.amount,
         format('Reference %s: recorded %s but %s received (%s)', s.reference, p.amount, s.amount, b.name)
  FROM public.bank_statement_lines s
  JOIN public.bank_accounts b ON b.id = s.bank_account_id
  JOIN public.payments p ON p.method = b.kind AND lower(btrim(p.reference)) = lower(btrim(s.reference))
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to AND p.amount <> s.amount
  ON CONFLICT (flag_key) DO NOTHING;

  -- 4. Recorded as received but nothing arrived (older than a day, so settlement delays do not raise alarms).
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'not_received:' || p.id, 'payment_not_received', 'high', 'payments', p.id::TEXT, p.received_by, p.amount,
         format('%s of %s recorded (ref %s) was not found on the statement', replace(p.method, '_', ' '), p.amount, COALESCE(p.reference, 'none'))
  FROM public.payments p
  WHERE p.method IN ('mobile_money', 'bank', 'card') AND p.business_date BETWEEN p_from AND p_to
    AND p.business_date < current_date - 1
    AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines s WHERE s.payment_id = p.id)
  ON CONFLICT (flag_key) DO NOTHING;

  -- 5. Money received that nobody recorded.
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'not_recorded:' || s.id, 'received_not_recorded', 'high', 'bank_statement_lines', s.id::TEXT, s.amount,
         format('%s received on %s (ref %s) with no matching receipt in the system (%s)', s.amount, s.txn_date, COALESCE(s.reference, 'none'), b.name)
  FROM public.bank_statement_lines s JOIN public.bank_accounts b ON b.id = s.bank_account_id
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to AND s.txn_date < current_date - 1
  ON CONFLICT (flag_key) DO NOTHING;

  SELECT count(*) INTO flags_after FROM public.red_flags;
  RETURN jsonb_build_object('matched', matched, 'new_flags', flags_after - flags_before);
END $$;
GRANT EXECUTE ON FUNCTION public.reconcile_payments(DATE, DATE) TO authenticated;

-- Earned vs received, per day and method.
CREATE OR REPLACE FUNCTION public.recon_daily(p_from DATE, p_to DATE)
RETURNS TABLE (day DATE, method TEXT, recorded NUMERIC, recorded_count BIGINT, received NUMERIC, unmatched_payments BIGINT, unmatched_lines BIGINT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  WITH pay AS (
    SELECT p.business_date AS d, p.method AS m, sum(p.amount) AS amt, count(*) AS n,
           count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM public.bank_statement_lines s WHERE s.payment_id = p.id)) AS unm
    FROM public.payments p WHERE p.business_date BETWEEN p_from AND p_to AND p.method IN ('cash', 'mobile_money', 'card', 'bank')
    GROUP BY 1, 2),
  stm AS (
    SELECT s.txn_date AS d, b.kind AS m, sum(s.amount) FILTER (WHERE s.amount > 0) AS amt,
           count(*) FILTER (WHERE s.status = 'unmatched' AND s.amount > 0) AS unm
    FROM public.bank_statement_lines s JOIN public.bank_accounts b ON b.id = s.bank_account_id
    WHERE s.txn_date BETWEEN p_from AND p_to GROUP BY 1, 2)
  SELECT COALESCE(pay.d, stm.d), COALESCE(pay.m, stm.m), COALESCE(pay.amt, 0), COALESCE(pay.n, 0),
         COALESCE(stm.amt, 0), COALESCE(pay.unm, 0), COALESCE(stm.unm, 0)
  FROM pay FULL JOIN stm ON stm.d = pay.d AND stm.m = pay.m
  ORDER BY 1 DESC, 2;
END $$;
GRANT EXECUTE ON FUNCTION public.recon_daily(DATE, DATE) TO authenticated;

-- Audit trail on the new tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['expenses', 'expense_budgets', 'petty_cash_floats', 'petty_cash_topups', 'petty_cash_vouchers',
                           'petty_cash_counts', 'cash_ups', 'bank_accounts', 'bank_statement_lines'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
  END LOOP;
END $$;

-- ---- migrations/20261104_procurement_recipes.sql
-- =====================================================================================
-- Procurement and recipe costing (proposal sections 2, 4.5 and 5)
--   * purchase orders: approved by a second person before goods can be received
--   * goods receipts: quantities received against the order; stock goes up from the receipt
--   * supplier invoices: matched to order and receipt, flagged when higher; approval posts Dr Inventory / Cr Payables
--   * recipes and costing: every menu item's ingredients, cost per portion and food-cost %
--   * automatic ingredient deduction when an order line is entered; consumption posts cost of sales
--   * stock counts with difference reports; adjustments and wastage need an approved request
-- Needs 20261102 and 20261103. Safe to run more than once.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- Purchase orders: second-person approval
-- ---------------------------------------------------------------------------
ALTER TABLE public.inventory_purchase_orders ADD COLUMN IF NOT EXISTS approved_by UUID;
ALTER TABLE public.inventory_purchase_orders ADD COLUMN IF NOT EXISTS approved_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.approve_purchase_order(p_po UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE po RECORD; total NUMERIC;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve purchases' USING ERRCODE = '42501'; END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('draft', 'pending') THEN RAISE EXCEPTION 'This order is already %', po.status USING ERRCODE = '22023'; END IF;
  IF po.created_by IS NOT NULL AND po.created_by = auth.uid() THEN
    RAISE EXCEPTION 'You cannot approve a purchase order you created' USING ERRCODE = '42501';
  END IF;
  SELECT COALESCE(sum(quantity * unit_price), 0) INTO total FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po;
  IF total <= 0 THEN RAISE EXCEPTION 'The order has no priced lines' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.po_fn', 'on', true);
  UPDATE public.inventory_purchase_orders
     SET status = 'approved', approved_by = auth.uid(), approved_at = now(), total_amount = total, updated_at = now()
   WHERE id = p_po;
  PERFORM set_config('app.po_fn', 'off', true);
END $$;
GRANT EXECUTE ON FUNCTION public.approve_purchase_order(UUID) TO authenticated;


-- Orders move through approval and receipt only via approve_purchase_order() and receive_goods().
-- (Managers can still create and edit draft orders; after approval the order is frozen.)
CREATE OR REPLACE FUNCTION public.po_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL OR current_setting('app.po_fn', true) = 'on' THEN RETURN COALESCE(NEW, OLD); END IF;
  IF TG_OP = 'DELETE' THEN
    IF OLD.status NOT IN ('draft', 'pending', 'cancelled') THEN RAISE EXCEPTION 'An approved purchase order cannot be deleted' USING ERRCODE = '42501'; END IF;
    RETURN OLD;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('approved', 'ordered', 'received') THEN
    RAISE EXCEPTION 'Purchase orders are approved with the Approve button and marked received by receiving goods' USING ERRCODE = '42501';
  END IF;
  IF NEW.approved_by IS DISTINCT FROM OLD.approved_by OR NEW.approved_at IS DISTINCT FROM OLD.approved_at THEN
    RAISE EXCEPTION 'Approval details cannot be edited' USING ERRCODE = '42501';
  END IF;
  IF OLD.status IN ('approved', 'ordered', 'received') AND (NEW.supplier_id IS DISTINCT FROM OLD.supplier_id OR NEW.total_amount IS DISTINCT FROM OLD.total_amount) THEN
    RAISE EXCEPTION 'An approved purchase order cannot be changed' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS po_guard_trg ON public.inventory_purchase_orders;
CREATE TRIGGER po_guard_trg BEFORE UPDATE OR DELETE ON public.inventory_purchase_orders FOR EACH ROW EXECUTE FUNCTION public.po_guard();

CREATE OR REPLACE FUNCTION public.po_item_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE st TEXT; pid UUID;
BEGIN
  IF auth.uid() IS NULL OR current_setting('app.po_fn', true) = 'on' THEN RETURN COALESCE(NEW, OLD); END IF;
  pid := COALESCE(NEW.purchase_order_id, OLD.purchase_order_id);
  SELECT status INTO st FROM public.inventory_purchase_orders WHERE id = pid;
  IF st IN ('approved', 'ordered', 'received') THEN
    RAISE EXCEPTION 'The lines of an approved purchase order cannot be changed' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'INSERT' AND COALESCE(NEW.received_quantity, 0) <> 0 THEN
    RAISE EXCEPTION 'Received quantities are set by receiving goods' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.received_quantity IS DISTINCT FROM OLD.received_quantity THEN
    RAISE EXCEPTION 'Received quantities are set by receiving goods' USING ERRCODE = '42501';
  END IF;
  RETURN COALESCE(NEW, OLD);
END $$;
DROP TRIGGER IF EXISTS po_item_guard_trg ON public.inventory_purchase_order_items;
CREATE TRIGGER po_item_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_purchase_order_items FOR EACH ROW EXECUTE FUNCTION public.po_item_guard();

-- ---------------------------------------------------------------------------
-- Goods receipts
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.goods_receipts (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  grn_no      BIGSERIAL UNIQUE,
  purchase_order_id UUID NOT NULL REFERENCES public.inventory_purchase_orders(id),
  received_by UUID NOT NULL DEFAULT auth.uid(),
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  note        TEXT
);
CREATE TABLE IF NOT EXISTS public.goods_receipt_items (
  id         BIGSERIAL PRIMARY KEY,
  receipt_id UUID NOT NULL REFERENCES public.goods_receipts(id),
  po_item_id UUID NOT NULL REFERENCES public.inventory_purchase_order_items(id),
  quantity   NUMERIC(12, 2) NOT NULL CHECK (quantity > 0)
);
CREATE INDEX IF NOT EXISTS goods_receipt_items_po_item ON public.goods_receipt_items (po_item_id);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['goods_receipts', 'goods_receipt_items'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (true)', t, t);
    EXECUTE format('DROP TRIGGER IF EXISTS %I_immutable ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER %I_immutable BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.gl_immutable()', t, t);
  END LOOP;
END $$;

-- Stock transaction columns used by the controls below
ALTER TABLE public.inventory_transactions ADD COLUMN IF NOT EXISTS approval_id UUID UNIQUE REFERENCES public.approval_requests(id);

CREATE OR REPLACE FUNCTION public.receive_goods(p_po UUID, p_items JSONB, p_note TEXT DEFAULT NULL) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  po RECORD; rid UUID; it JSONB; pi RECORD; qty NUMERIC; already NUMERIC; open_lines INT; grn BIGINT;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('approved', 'ordered') THEN
    RAISE EXCEPTION 'Goods can only be received against an approved purchase order (this one is %)', po.status USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023'; END IF;

  PERFORM set_config('app.po_fn', 'on', true);
  INSERT INTO public.goods_receipts (purchase_order_id, received_by, note) VALUES (p_po, auth.uid(), p_note) RETURNING id, grn_no INTO rid, grn;
  FOR it IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    qty := (it ->> 'quantity')::NUMERIC;
    IF qty IS NULL OR qty <= 0 THEN RAISE EXCEPTION 'Quantities must be positive' USING ERRCODE = '22023'; END IF;
    SELECT * INTO pi FROM public.inventory_purchase_order_items WHERE id = (it ->> 'po_item_id')::UUID AND purchase_order_id = p_po FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'A line does not belong to this order' USING ERRCODE = '22023'; END IF;
    already := COALESCE(pi.received_quantity, 0);
    IF already + qty > pi.quantity THEN
      RAISE EXCEPTION 'Only % more can be received on this line (ordered %, already received %)', pi.quantity - already, pi.quantity, already USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.goods_receipt_items (receipt_id, po_item_id, quantity) VALUES (rid, pi.id, qty);
    UPDATE public.inventory_purchase_order_items SET received_quantity = already + qty, updated_at = now() WHERE id = pi.id;
    -- Stock goes up here (the existing stock trigger adds it).
    INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, unit_price, total_price, reference_number, notes, department, performed_by)
    VALUES (pi.item_id, 'purchase', qty, pi.unit_price, ROUND(qty * pi.unit_price, 2), 'GRN-' || grn, COALESCE(p_note, 'Goods received'), 'Store', auth.uid());
  END LOOP;

  SELECT count(*) INTO open_lines FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po AND COALESCE(received_quantity, 0) < quantity;
  UPDATE public.inventory_purchase_orders
     SET status = CASE WHEN open_lines = 0 THEN 'received' ELSE 'ordered' END,
         actual_delivery_date = CASE WHEN open_lines = 0 THEN now() ELSE actual_delivery_date END, updated_at = now()
   WHERE id = p_po;
  PERFORM set_config('app.po_fn', 'off', true);
  RETURN rid;
END $$;
GRANT EXECUTE ON FUNCTION public.receive_goods(UUID, JSONB, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Supplier invoices: matched to the order and the goods actually received
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.supplier_invoices (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id  UUID NOT NULL REFERENCES public.inventory_suppliers(id),
  purchase_order_id UUID REFERENCES public.inventory_purchase_orders(id),
  invoice_no   TEXT NOT NULL CHECK (char_length(btrim(invoice_no)) >= 1),
  invoice_date DATE NOT NULL DEFAULT current_date,
  total        NUMERIC(14, 2) NOT NULL CHECK (total > 0),
  status       TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'matched', 'flagged', 'approved', 'rejected', 'paid')),
  issues       JSONB NOT NULL DEFAULT '[]'::jsonb,
  entered_by   UUID NOT NULL DEFAULT auth.uid(),
  approved_by  UUID, approved_at TIMESTAMPTZ, approval_note TEXT,
  paid_by      UUID, paid_at TIMESTAMPTZ, paid_method TEXT, paid_reference TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS supplier_invoice_once ON public.supplier_invoices (supplier_id, lower(btrim(invoice_no)));
CREATE TABLE IF NOT EXISTS public.supplier_invoice_items (
  id          BIGSERIAL PRIMARY KEY,
  invoice_id  UUID NOT NULL REFERENCES public.supplier_invoices(id),
  po_item_id  UUID REFERENCES public.inventory_purchase_order_items(id),
  description TEXT NOT NULL,
  quantity    NUMERIC(12, 2) NOT NULL CHECK (quantity > 0),
  unit_price  NUMERIC(12, 2) NOT NULL CHECK (unit_price >= 0)
);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['supplier_invoices', 'supplier_invoice_items'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (public.app_is_finance())', t, t);
  END LOOP;
END $$;
DROP TRIGGER IF EXISTS supplier_invoice_items_immutable ON public.supplier_invoice_items;
CREATE TRIGGER supplier_invoice_items_immutable BEFORE UPDATE OR DELETE ON public.supplier_invoice_items FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS supplier_invoices_no_delete ON public.supplier_invoices;
CREATE TRIGGER supplier_invoices_no_delete BEFORE DELETE ON public.supplier_invoices FOR EACH ROW EXECUTE FUNCTION public.no_delete();

-- Status moves only through the functions below.
CREATE OR REPLACE FUNCTION public.supplier_invoice_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_setting('app.supplier_invoice_fn', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Supplier invoices are changed through the matching, approval and payment steps only' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS supplier_invoices_guard ON public.supplier_invoices;
CREATE TRIGGER supplier_invoices_guard BEFORE UPDATE ON public.supplier_invoices FOR EACH ROW EXECUTE FUNCTION public.supplier_invoice_guard();

-- Enter an invoice with its lines; it is matched on the way in.
CREATE OR REPLACE FUNCTION public.submit_supplier_invoice(
  p_supplier UUID, p_po UUID, p_invoice_no TEXT, p_invoice_date DATE, p_items JSONB
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv UUID; it JSONB; pi RECORD; po RECORD; total NUMERIC := 0; iss JSONB := '[]'::jsonb; received NUMERIC; st TEXT;
  tol NUMERIC := public.setting_num('invoice_price_tolerance_pct', 0); line_total NUMERIC; ordered_total NUMERIC;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can enter supplier invoices' USING ERRCODE = '42501'; END IF;
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Add at least one invoice line' USING ERRCODE = '22023'; END IF;
  IF p_po IS NOT NULL THEN
    SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po;
    IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
    IF po.supplier_id IS DISTINCT FROM p_supplier THEN
      iss := iss || jsonb_build_array('The order belongs to a different supplier');
    END IF;
  ELSE
    iss := iss || jsonb_build_array('No purchase order: this purchase was not approved in advance');
  END IF;

  SELECT COALESCE(sum((x ->> 'quantity')::NUMERIC * (x ->> 'unit_price')::NUMERIC), 0) INTO total FROM jsonb_array_elements(p_items) x;
  INSERT INTO public.supplier_invoices (supplier_id, purchase_order_id, invoice_no, invoice_date, total, entered_by)
  VALUES (p_supplier, p_po, btrim(p_invoice_no), COALESCE(p_invoice_date, current_date), ROUND(total, 2), auth.uid()) RETURNING id INTO inv;

  FOR it IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO public.supplier_invoice_items (invoice_id, po_item_id, description, quantity, unit_price)
    VALUES (inv, NULLIF(it ->> 'po_item_id', '')::UUID, COALESCE(NULLIF(it ->> 'description', ''), 'Item'), (it ->> 'quantity')::NUMERIC, (it ->> 'unit_price')::NUMERIC);
    IF NULLIF(it ->> 'po_item_id', '') IS NULL THEN
      iss := iss || jsonb_build_array(format('"%s" is not on the purchase order', COALESCE(it ->> 'description', 'Item')));
      CONTINUE;
    END IF;
    SELECT * INTO pi FROM public.inventory_purchase_order_items WHERE id = (it ->> 'po_item_id')::UUID;
    IF NOT FOUND OR (p_po IS NOT NULL AND pi.purchase_order_id <> p_po) THEN
      iss := iss || jsonb_build_array(format('"%s" is not a line of this order', COALESCE(it ->> 'description', 'Item')));
      CONTINUE;
    END IF;
    IF (it ->> 'unit_price')::NUMERIC > pi.unit_price * (1 + tol / 100) THEN
      iss := iss || jsonb_build_array(format('Price %s is above the ordered price %s for "%s"', it ->> 'unit_price', pi.unit_price, COALESCE(it ->> 'description', 'Item')));
    END IF;
    SELECT COALESCE(sum(quantity), 0) INTO received FROM public.goods_receipt_items WHERE po_item_id = pi.id;
    IF (it ->> 'quantity')::NUMERIC > received THEN
      iss := iss || jsonb_build_array(format('Invoiced %s of "%s" but only %s were received', it ->> 'quantity', COALESCE(it ->> 'description', 'Item'), received));
    END IF;
  END LOOP;

  IF p_po IS NOT NULL THEN
    SELECT COALESCE(sum(quantity * unit_price), 0) INTO ordered_total FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po;
    IF total > ordered_total * (1 + tol / 100) THEN
      iss := iss || jsonb_build_array(format('Invoice total %s is above the order total %s', ROUND(total, 2), ordered_total));
    END IF;
  END IF;

  st := CASE WHEN jsonb_array_length(iss) = 0 THEN 'matched' ELSE 'flagged' END;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices SET status = st, issues = iss WHERE id = inv;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  IF st = 'flagged' THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    VALUES ('supplier_invoice:' || inv, 'supplier_invoice_flagged', 'high', 'supplier_invoices', inv::TEXT, auth.uid(), ROUND(total, 2),
            format('Supplier invoice %s does not match the order: %s', btrim(p_invoice_no), iss ->> 0))
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('id', inv, 'status', st, 'issues', iss, 'total', ROUND(total, 2));
END $$;
GRANT EXECUTE ON FUNCTION public.submit_supplier_invoice(UUID, UUID, TEXT, DATE, JSONB) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_supplier_invoice(p_invoice UUID, p_note TEXT DEFAULT NULL, p_reject BOOLEAN DEFAULT false) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE inv RECORD;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve supplier invoices' USING ERRCODE = '42501'; END IF;
  SELECT * INTO inv FROM public.supplier_invoices WHERE id = p_invoice FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status NOT IN ('matched', 'flagged') THEN RAISE EXCEPTION 'This invoice is already %', inv.status USING ERRCODE = '22023'; END IF;
  IF inv.entered_by = auth.uid() THEN RAISE EXCEPTION 'You cannot approve an invoice you entered' USING ERRCODE = '42501'; END IF;
  IF inv.status = 'flagged' AND NOT p_reject THEN
    IF NOT public.app_is_admin() THEN RAISE EXCEPTION 'Only the owner can approve an invoice that does not match its order' USING ERRCODE = '42501'; END IF;
    IF char_length(btrim(COALESCE(p_note, ''))) < 5 THEN RAISE EXCEPTION 'Explain why this mismatched invoice is accepted' USING ERRCODE = '22023'; END IF;
  END IF;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices
     SET status = CASE WHEN p_reject THEN 'rejected' ELSE 'approved' END, approved_by = auth.uid(), approved_at = now(), approval_note = p_note
   WHERE id = p_invoice;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  IF NOT p_reject THEN
    PERFORM public.gl_post(inv.invoice_date, 'Supplier invoice ' || inv.invoice_no, 'supplier_invoices', inv.id::TEXT,
      jsonb_build_array(jsonb_build_object('code', '1200', 'debit', inv.total), jsonb_build_object('code', '2000', 'credit', inv.total)), 'approve');
  END IF;
END $$;
GRANT EXECUTE ON FUNCTION public.approve_supplier_invoice(UUID, TEXT, BOOLEAN) TO authenticated;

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
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices SET status = 'paid', paid_by = auth.uid(), paid_at = now(), paid_method = p_method, paid_reference = p_reference WHERE id = p_invoice;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  PERFORM public.gl_post(current_date, 'Payment of supplier invoice ' || inv.invoice_no, 'supplier_invoices', inv.id::TEXT,
    jsonb_build_array(jsonb_build_object('code', '2000', 'debit', inv.total), jsonb_build_object('code', public.method_account(p_method), 'credit', inv.total)), 'pay');
END $$;
GRANT EXECUTE ON FUNCTION public.pay_supplier_invoice(UUID, TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Recipes and costing
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.recipes (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  menu_item_id   UUID NOT NULL UNIQUE REFERENCES public.restaurant_menu_items(id),
  yield_portions NUMERIC(10, 2) NOT NULL DEFAULT 1 CHECK (yield_portions > 0),
  notes          TEXT,
  updated_by     UUID,
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.recipe_ingredients (
  id        BIGSERIAL PRIMARY KEY,
  recipe_id UUID NOT NULL REFERENCES public.recipes(id) ON DELETE CASCADE,
  item_id   UUID NOT NULL REFERENCES public.inventory_items(id),
  quantity  NUMERIC(12, 4) NOT NULL CHECK (quantity > 0),   -- for the whole recipe (yield_portions portions)
  UNIQUE (recipe_id, item_id)
);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['recipes', 'recipe_ingredients'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (true)', t, t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_manage" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_manage" ON public.%I FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager())', t, t);
  END LOOP;
END $$;
CREATE OR REPLACE FUNCTION public.recipes_touch() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  NEW.updated_at := now(); IF auth.uid() IS NOT NULL THEN NEW.updated_by := auth.uid(); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS recipes_touch_trg ON public.recipes;
CREATE TRIGGER recipes_touch_trg BEFORE INSERT OR UPDATE ON public.recipes FOR EACH ROW EXECUTE FUNCTION public.recipes_touch();

-- Cost per portion and food-cost % for every costed menu item.
CREATE OR REPLACE FUNCTION public.recipe_costing()
RETURNS TABLE (menu_item_id UUID, name TEXT, price NUMERIC, cost_per_portion NUMERIC, food_cost_pct NUMERIC, margin NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT m.id, m.name, m.price,
         ROUND(COALESCE(sum(ri.quantity * i.unit_cost), 0) / r.yield_portions, 2),
         CASE WHEN m.price > 0 THEN ROUND(100 * COALESCE(sum(ri.quantity * i.unit_cost), 0) / r.yield_portions / m.price, 1) END,
         ROUND(m.price - COALESCE(sum(ri.quantity * i.unit_cost), 0) / r.yield_portions, 2)
  FROM public.recipes r
  JOIN public.restaurant_menu_items m ON m.id = r.menu_item_id
  LEFT JOIN public.recipe_ingredients ri ON ri.recipe_id = r.id
  LEFT JOIN public.inventory_items i ON i.id = ri.item_id
  WHERE public.app_is_finance()
  GROUP BY m.id, m.name, m.price, r.yield_portions
  ORDER BY 5 DESC NULLS LAST;
$$;
GRANT EXECUTE ON FUNCTION public.recipe_costing() TO authenticated;

-- ---------------------------------------------------------------------------
-- Stock controls: adjustments need an approved request; consumption posts cost of sales
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_txn_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a RECORD; it RECORD; stock NUMERIC;
BEGIN
  SELECT * INTO it FROM public.inventory_items WHERE id = NEW.item_id;
  IF NEW.unit_price IS NULL THEN NEW.unit_price := it.unit_cost; END IF;
  IF NEW.total_price IS NULL AND NEW.unit_price IS NOT NULL THEN NEW.total_price := ROUND(abs(NEW.quantity) * NEW.unit_price, 2); END IF;

  IF auth.uid() IS NOT NULL AND NEW.transaction_type = 'adjustment' THEN
    IF char_length(btrim(COALESCE(NEW.notes, ''))) < 5 THEN
      RAISE EXCEPTION 'A reason is required for a stock adjustment' USING ERRCODE = '22023';
    END IF;
    -- find an approved, unused request raised by this person for this item
    SELECT * INTO a FROM public.approval_requests q
     WHERE q.kind IN ('stock_adjustment', 'wastage') AND q.status = 'approved' AND q.requested_by = auth.uid()
       AND q.subject_id = NEW.item_id::TEXT AND q.decided_by IS NOT NULL AND q.decided_by <> q.requested_by
       AND NOT EXISTS (SELECT 1 FROM public.inventory_transactions t WHERE t.approval_id = q.id)
     ORDER BY q.decided_at LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stock adjustments and wastage need an approved request for this item (Control Centre > Approvals, kind "Stock adjustment" or "Wastage", item id %)', NEW.item_id USING ERRCODE = '42501';
    END IF;
    NEW.approval_id := a.id;
  END IF;

  -- No negative stock without approval (recipe deductions are allowed through and flagged instead).
  IF auth.uid() IS NOT NULL AND current_setting('app.recipe_deduction', true) IS DISTINCT FROM 'on'
     AND NEW.transaction_type IN ('consumption', 'adjustment', 'transfer') THEN
    stock := COALESCE(it.current_stock, 0) + CASE WHEN NEW.transaction_type = 'consumption' THEN -NEW.quantity ELSE NEW.quantity END;
    IF stock < 0 AND NEW.approval_id IS NULL THEN
      RAISE EXCEPTION 'This would take % below zero (in stock: %). Raise an approved stock adjustment first.', it.name, it.current_stock USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stock_txn_before ON public.inventory_transactions;
CREATE TRIGGER stock_txn_before BEFORE INSERT ON public.inventory_transactions FOR EACH ROW EXECUTE FUNCTION public.stock_txn_guard();

CREATE OR REPLACE FUNCTION public.stock_txn_ledger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v NUMERIC := ROUND(abs(COALESCE(NEW.total_price, 0)), 2); cogs TEXT;
BEGIN
  IF v <= 0 THEN RETURN NEW; END IF;
  IF NEW.transaction_type = 'consumption' THEN
    cogs := CASE WHEN lower(COALESCE(NEW.department, '')) LIKE '%bar%' THEN '5100' ELSE '5000' END;
    PERFORM public.gl_post(current_date, 'Stock used: ' || COALESCE(NEW.notes, NEW.reference_number, 'consumption'), 'inventory_transactions', NEW.id::TEXT,
      jsonb_build_array(jsonb_build_object('code', cogs, 'debit', v), jsonb_build_object('code', '1200', 'credit', v)));
  ELSIF NEW.transaction_type = 'adjustment' THEN
    PERFORM public.gl_post(current_date, 'Stock adjustment: ' || COALESCE(NEW.notes, ''), 'inventory_transactions', NEW.id::TEXT,
      CASE WHEN NEW.quantity < 0
        THEN jsonb_build_array(jsonb_build_object('code', '5200', 'debit', v), jsonb_build_object('code', '1200', 'credit', v))
        ELSE jsonb_build_array(jsonb_build_object('code', '1200', 'debit', v), jsonb_build_object('code', '5200', 'credit', v)) END);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stock_txn_after ON public.inventory_transactions;
CREATE TRIGGER stock_txn_after AFTER INSERT ON public.inventory_transactions FOR EACH ROW EXECUTE FUNCTION public.stock_txn_ledger();

-- Automatic ingredient deduction when an order line is entered (or its quantity raised).
CREATE OR REPLACE FUNCTION public.deduct_recipe_stock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r RECORD; ing RECORD; qty NUMERIC; dept TEXT; cat TEXT; delta NUMERIC;
BEGIN
  IF TG_OP = 'UPDATE' THEN delta := NEW.quantity - OLD.quantity; ELSE delta := NEW.quantity; END IF;
  IF delta IS NULL OR delta <= 0 THEN RETURN NEW; END IF;
  SELECT * INTO r FROM public.recipes WHERE menu_item_id = NEW.menu_item_id;
  IF NOT FOUND THEN RETURN NEW; END IF;
  -- items linked straight to one stock item are already deducted by the bar order screen
  IF EXISTS (SELECT 1 FROM public.restaurant_menu_items WHERE id = NEW.menu_item_id AND inventory_item_id IS NOT NULL) THEN RETURN NEW; END IF;
  SELECT c.name INTO cat FROM public.restaurant_menu_items m LEFT JOIN public.restaurant_categories c ON c.id = m.category_id WHERE m.id = NEW.menu_item_id;
  dept := CASE WHEN lower(COALESCE(cat, '')) ~ '(bar|drink|beverage|beer|wine|spirit|cocktail)' THEN 'Bar' ELSE 'Kitchen' END;
  PERFORM set_config('app.recipe_deduction', 'on', true);
  FOR ing IN SELECT ri.item_id, ri.quantity, i.unit_cost, i.name FROM public.recipe_ingredients ri JOIN public.inventory_items i ON i.id = ri.item_id WHERE ri.recipe_id = r.id LOOP
    qty := ROUND(ing.quantity * delta / r.yield_portions, 2);
    IF qty > 0 THEN
      INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, unit_price, total_price, reference_number, notes, department, performed_by)
      VALUES (ing.item_id, 'consumption', qty, ing.unit_cost, ROUND(qty * COALESCE(ing.unit_cost, 0), 2), 'ORD-' || NEW.order_id, 'Recipe deduction', dept, auth.uid());
    END IF;
  END LOOP;
  PERFORM set_config('app.recipe_deduction', 'off', true);
  RETURN NEW;
END $$;
DO $$
BEGIN
  IF to_regclass('public.restaurant_order_items') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS order_item_recipe_deduction ON public.restaurant_order_items;
    CREATE TRIGGER order_item_recipe_deduction AFTER INSERT OR UPDATE OF quantity ON public.restaurant_order_items
      FOR EACH ROW EXECUTE FUNCTION public.deduct_recipe_stock();
  END IF;
END $$;

-- Stock counts: what was counted against what the books expect. Differences go to the owner.
CREATE TABLE IF NOT EXISTS public.stock_counts (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id    UUID NOT NULL REFERENCES public.inventory_items(id),
  counted    NUMERIC(12, 2) NOT NULL CHECK (counted >= 0),
  expected   NUMERIC(12, 2) NOT NULL,
  difference NUMERIC(12, 2) NOT NULL,
  note       TEXT,
  counted_by UUID NOT NULL DEFAULT auth.uid(),
  counted_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.stock_counts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.stock_counts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.stock_counts TO authenticated;
DROP POLICY IF EXISTS "stock_counts_select" ON public.stock_counts;
CREATE POLICY "stock_counts_select" ON public.stock_counts FOR SELECT TO authenticated USING (public.app_is_finance() OR counted_by = auth.uid());
DROP TRIGGER IF EXISTS stock_counts_immutable ON public.stock_counts;
CREATE TRIGGER stock_counts_immutable BEFORE UPDATE OR DELETE ON public.stock_counts FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.record_stock_count(p_item UUID, p_counted NUMERIC, p_note TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE it RECORD; diff NUMERIC; cid UUID;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  SELECT * INTO it FROM public.inventory_items WHERE id = p_item;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  diff := ROUND(p_counted - COALESCE(it.current_stock, 0), 2);
  INSERT INTO public.stock_counts (item_id, counted, expected, difference, note, counted_by)
  VALUES (p_item, p_counted, COALESCE(it.current_stock, 0), diff, p_note, auth.uid()) RETURNING id INTO cid;
  IF diff <> 0 THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    VALUES ('stock_count:' || cid, CASE WHEN diff < 0 THEN 'stock_shortage' ELSE 'stock_surplus' END, CASE WHEN diff < 0 THEN 'high' ELSE 'medium' END,
            'stock_counts', cid::TEXT, auth.uid(), diff,
            format('%s counted %s but the books expect %s (difference %s)', it.name, p_counted, COALESCE(it.current_stock, 0), diff))
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('id', cid, 'expected', COALESCE(it.current_stock, 0), 'difference', diff);
END $$;
GRANT EXECUTE ON FUNCTION public.record_stock_count(UUID, NUMERIC, TEXT) TO authenticated;

-- Audit the new tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['goods_receipts', 'goods_receipt_items', 'supplier_invoices', 'supplier_invoice_items',
                           'recipes', 'recipe_ingredients', 'stock_counts', 'inventory_purchase_orders', 'inventory_purchase_order_items'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
  END LOOP;
END $$;

-- ---- migrations/20261105_checkout_alerts_dashboard.sql
-- =====================================================================================
-- Check-out block, alert delivery, finance red-flag rules and the owner dashboard
--   * a guest cannot be checked out (room freed, reservation closed) until a settlement is recorded
--   * the settlement is recomputed on the server; an outstanding balance needs an approved request
--   * the settlement posts its own journal (deposit applied, receivable for an approved balance, refund of excess deposit)
--   * alert recipients and a delivery log, so red flags can be sent by SMS / email exactly once
--   * extra detection rules for cash, petty cash, purchases and check-outs
--   * owner_dashboard(): one call that answers "how is the hotel doing"
-- Needs 20261102 .. 20261104. Safe to run more than once.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- Check-out settlement: server-side maths, balance approval, ledger posting
-- ---------------------------------------------------------------------------
ALTER TABLE public.checkout_settlements ADD COLUMN IF NOT EXISTS approval_id UUID UNIQUE REFERENCES public.approval_requests(id);

CREATE OR REPLACE FUNCTION public.checkout_settlement_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  line_sum NUMERIC; expected_total NUMERIC; expected_balance NUMERIC; dep NUMERIC; a RECORD;
BEGIN
  IF auth.uid() IS NOT NULL THEN NEW.settled_by := auth.uid(); END IF;
  IF NEW.room_id IS NULL THEN RAISE EXCEPTION 'A settlement must name the room' USING ERRCODE = '22023'; END IF;

  expected_total := ROUND(COALESCE(NEW.room_total, 0) + COALESCE(NEW.late_checkout_fee, 0) + COALESCE(NEW.extras_total, 0), 2);
  IF abs(expected_total - COALESCE(NEW.total_due, 0)) > 0.01 THEN
    RAISE EXCEPTION 'The total due does not add up (room + late fee + extras = %, entered %)', expected_total, NEW.total_due USING ERRCODE = '22023';
  END IF;
  SELECT COALESCE(sum((e ->> 'amount')::NUMERIC), 0) INTO line_sum FROM jsonb_array_elements(COALESCE(NEW.extras, '[]'::jsonb)) e;
  IF abs(line_sum - COALESCE(NEW.extras_total, 0)) > 0.01 THEN
    RAISE EXCEPTION 'The extras total does not match the extra charge lines' USING ERRCODE = '22023';
  END IF;
  expected_balance := ROUND(expected_total - COALESCE(NEW.deposit_paid, 0) - COALESCE(NEW.payment_received, 0), 2);
  IF abs(expected_balance - COALESCE(NEW.balance, 0)) > 0.01 THEN
    RAISE EXCEPTION 'The balance does not add up (expected %, entered %)', expected_balance, NEW.balance USING ERRCODE = '22023';
  END IF;

  -- the deposit used cannot exceed what was recorded at check-in for this stay
  SELECT COALESCE(deposit_amount, 0) INTO dep FROM public.checkin_records WHERE room_id = NEW.room_id ORDER BY created_at DESC LIMIT 1;
  IF COALESCE(NEW.deposit_paid, 0) > COALESCE(dep, 0) + 0.009 THEN
    RAISE EXCEPTION 'The deposit applied (%) is more than the deposit recorded at check-in (%)', NEW.deposit_paid, COALESCE(dep, 0) USING ERRCODE = '42501';
  END IF;

  -- an unpaid balance needs an approved request from a manager other than the requester
  IF expected_balance > 0.009 THEN
    SELECT * INTO a FROM public.approval_requests q
     WHERE q.kind = 'checkout_with_balance' AND q.status = 'approved' AND q.subject_id = NEW.room_id::TEXT
       AND q.decided_by IS NOT NULL AND q.decided_by <> q.requested_by
       AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements s WHERE s.approval_id = q.id)
     ORDER BY q.decided_at DESC LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'GH₵% is still owed. A manager must approve check-out with a balance (Control Centre > Approvals, kind "Check-out with balance", room %)', expected_balance, NEW.room_id USING ERRCODE = '42501';
    END IF;
    NEW.approval_id := a.id;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS checkout_settlement_before ON public.checkout_settlements;
CREATE TRIGGER checkout_settlement_before BEFORE INSERT ON public.checkout_settlements FOR EACH ROW EXECUTE FUNCTION public.checkout_settlement_guard();

CREATE OR REPLACE FUNCTION public.checkout_settlement_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  m TEXT := public.normalize_method(NEW.payment_method); lines JSONB := '[]'::jsonb; rev NUMERIC;
  ex NUMERIC := COALESCE(NEW.extras_total, 0); refund NUMERIC := 0;
BEGIN
  IF m = 'room_charge' THEN m := 'cash'; END IF;
  rev := COALESCE(NEW.room_total, 0) + COALESCE(NEW.late_checkout_fee, 0);
  IF COALESCE(NEW.payment_received, 0) > 0 THEN
    -- recorded as a payment so the day's cash-up and reconciliation see it; the journal below posts it
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, post_ledger, business_date)
    VALUES ('rooms', m, NEW.payment_received, NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, COALESCE(NEW.settled_by, auth.uid()), false, current_date)
    ON CONFLICT DO NOTHING;
    lines := lines || jsonb_build_array(jsonb_build_object('code', public.method_account(m), 'debit', NEW.payment_received));
  END IF;
  IF COALESCE(NEW.deposit_paid, 0) > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '2200', 'debit', NEW.deposit_paid)); END IF;
  IF NEW.balance > 0.009 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '1100', 'debit', NEW.balance)); END IF;
  IF rev > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4000', 'credit', rev)); END IF;
  IF ex > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4400', 'credit', ex)); END IF;
  IF NEW.balance < -0.009 THEN
    refund := -NEW.balance;   -- deposit larger than the bill: the excess goes back to the guest
    lines := lines || jsonb_build_array(jsonb_build_object('code', '1000', 'credit', refund));
  END IF;
  IF jsonb_array_length(lines) >= 2 THEN
    PERFORM public.gl_post(COALESCE(NEW.check_out_date::DATE, current_date), 'Check-out settlement: ' || NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, lines);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS checkout_settlement_after ON public.checkout_settlements;
CREATE TRIGGER checkout_settlement_after AFTER INSERT ON public.checkout_settlements FOR EACH ROW EXECUTE FUNCTION public.checkout_settlement_post();

-- Has this room been settled since its latest check-in?
CREATE OR REPLACE FUNCTION public.room_is_settled(p_room BIGINT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.checkout_settlements s
    WHERE s.room_id = p_room
      AND s.created_at >= COALESCE((SELECT max(c.created_at) FROM public.checkin_records c WHERE c.room_id = p_room), '-infinity'::timestamptz)
  );
$$;

CREATE OR REPLACE FUNCTION public.checkout_gate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rid BIGINT; leaving BOOLEAN := false; occupied BOOLEAN;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;   -- migrations and server jobs
  IF TG_TABLE_NAME = 'reservations' THEN
    leaving := NEW.status = 'Checked Out' AND OLD.status IS DISTINCT FROM 'Checked Out' AND OLD.status = 'Checked In';
    rid := NEW.room_id;
  ELSE
    leaving := OLD.status = 'Occupied' AND NEW.status IN ('Available', 'Dirty', 'Cleaning');
    rid := NEW.id;
    IF leaving THEN   -- a room with nobody in it (stale status) may be corrected freely
      SELECT EXISTS (SELECT 1 FROM public.reservations WHERE room_id = rid AND status = 'Checked In')
          OR EXISTS (SELECT 1 FROM public.guests WHERE room = rid::TEXT AND status = 'Checked In') INTO occupied;
      leaving := occupied;
    END IF;
  END IF;
  IF NOT leaving OR rid IS NULL THEN RETURN NEW; END IF;
  IF public.room_is_settled(rid) THEN RETURN NEW; END IF;
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Room % cannot be checked out until the bill is settled. Open the check-out settlement first.', rid USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, summary)
  VALUES ('checkout_override:' || rid || ':' || to_char(now(), 'YYYYMMDDHH24MISS'), 'checkout_without_settlement', 'high', TG_TABLE_NAME, rid::TEXT, auth.uid(),
          format('Room %s was checked out by a manager without a settlement', rid))
  ON CONFLICT (flag_key) DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS reservations_checkout_gate ON public.reservations;
CREATE TRIGGER reservations_checkout_gate BEFORE UPDATE OF status ON public.reservations FOR EACH ROW EXECUTE FUNCTION public.checkout_gate();
DROP TRIGGER IF EXISTS rooms_checkout_gate ON public.rooms;
CREATE TRIGGER rooms_checkout_gate BEFORE UPDATE OF status ON public.rooms FOR EACH ROW EXECUTE FUNCTION public.checkout_gate();

-- ---------------------------------------------------------------------------
-- Alerts: who is told, and a log so nothing is sent twice
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.alert_recipients (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name         TEXT NOT NULL CHECK (char_length(btrim(name)) >= 1),
  channel      TEXT NOT NULL CHECK (channel IN ('sms', 'email')),
  destination  TEXT NOT NULL CHECK (char_length(btrim(destination)) >= 5),
  min_severity TEXT NOT NULL DEFAULT 'high' CHECK (min_severity IN ('low', 'medium', 'high')),
  active       BOOLEAN NOT NULL DEFAULT true,
  created_by   UUID DEFAULT auth.uid(),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (channel, destination)
);
CREATE TABLE IF NOT EXISTS public.red_flag_alerts (
  id           BIGSERIAL PRIMARY KEY,
  flag_id      BIGINT NOT NULL REFERENCES public.red_flags(id),
  recipient_id UUID NOT NULL REFERENCES public.alert_recipients(id),
  channel      TEXT NOT NULL,
  status       TEXT NOT NULL CHECK (status IN ('sent', 'failed')),
  error        TEXT,
  sent_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS red_flag_alert_once ON public.red_flag_alerts (flag_id, recipient_id) WHERE status = 'sent';

ALTER TABLE public.alert_recipients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.red_flag_alerts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.alert_recipients, public.red_flag_alerts FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.alert_recipients TO authenticated;
GRANT SELECT ON public.red_flag_alerts TO authenticated;
GRANT USAGE ON SEQUENCE public.red_flag_alerts_id_seq TO authenticated;
DROP POLICY IF EXISTS "alert_recipients_read" ON public.alert_recipients;
CREATE POLICY "alert_recipients_read" ON public.alert_recipients FOR SELECT TO authenticated USING (public.app_is_manager());
DROP POLICY IF EXISTS "alert_recipients_write" ON public.alert_recipients;
CREATE POLICY "alert_recipients_write" ON public.alert_recipients FOR ALL TO authenticated USING (public.app_is_admin()) WITH CHECK (public.app_is_admin());
DROP POLICY IF EXISTS "red_flag_alerts_read" ON public.red_flag_alerts;
CREATE POLICY "red_flag_alerts_read" ON public.red_flag_alerts FOR SELECT TO authenticated USING (public.app_is_manager());
DROP TRIGGER IF EXISTS red_flag_alerts_immutable ON public.red_flag_alerts;
CREATE TRIGGER red_flag_alerts_immutable BEFORE UPDATE OR DELETE ON public.red_flag_alerts FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS audit_alert_recipients ON public.alert_recipients;
CREATE TRIGGER audit_alert_recipients AFTER INSERT OR UPDATE OR DELETE ON public.alert_recipients FOR EACH ROW EXECUTE FUNCTION public.audit_row();

-- Open flags a recipient has not yet been told about, at or above their severity. Server (service role) use only.
CREATE OR REPLACE FUNCTION public.alert_digest(p_recipient UUID)
RETURNS TABLE (flag_id BIGINT, rule TEXT, severity TEXT, summary TEXT, amount NUMERIC, detected_at TIMESTAMPTZ)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT f.id, f.rule, f.severity, f.summary, f.amount, f.detected_at
  FROM public.red_flags f
  JOIN public.alert_recipients r ON r.id = p_recipient AND r.active
  WHERE f.status = 'open'
    AND (CASE f.severity WHEN 'high' THEN 3 WHEN 'medium' THEN 2 ELSE 1 END) >= (CASE r.min_severity WHEN 'high' THEN 3 WHEN 'medium' THEN 2 ELSE 1 END)
    AND NOT EXISTS (SELECT 1 FROM public.red_flag_alerts a WHERE a.flag_id = f.id AND a.recipient_id = r.id AND a.status = 'sent')
  ORDER BY f.detected_at;
$$;
REVOKE ALL ON FUNCTION public.alert_digest(UUID) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Finance red-flag rules; detect_red_flags() now runs the original rules and these
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regprocedure('public.detect_core_flags(integer)') IS NULL THEN
    ALTER FUNCTION public.detect_red_flags(INT) RENAME TO detect_core_flags;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.detect_core_flags(INT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.detect_finance_flags(p_days INT DEFAULT 7) RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  since TIMESTAMPTZ := now() - make_interval(days => GREATEST(COALESCE(p_days, 7), 1));
  tol NUMERIC := public.setting_num('cash_variance_tolerance', 0);
  b BIGINT; a BIGINT;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only management can run red-flag checks' USING ERRCODE = '42501'; END IF;
  SELECT count(*) INTO b FROM public.red_flags;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'cashup:' || c.id, 'cash_up_variance', CASE WHEN abs(c.cash_variance) >= 50 THEN 'high' ELSE 'medium' END, 'cash_ups', c.id::TEXT, c.cashier, c.cash_variance,
         format('%s cash-up on %s: counted %s against %s expected (%s)', initcap(c.department), c.business_date, c.counted_cash, c.expected_cash,
                CASE WHEN c.cash_variance < 0 THEN 'short ' || abs(c.cash_variance) ELSE 'over ' || c.cash_variance END)
  FROM public.cash_ups c WHERE c.created_at >= since AND abs(c.cash_variance) > tol
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'pettycount:' || p.id, 'petty_cash_difference', 'high', 'petty_cash_counts', p.id::TEXT, p.counted_by, p.difference,
         format('Petty cash count was %s against %s expected', p.counted, p.expected)
  FROM public.petty_cash_counts p WHERE p.created_at >= since AND p.difference <> 0
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'stale_voucher:' || v.id, 'voucher_waiting', 'low', 'petty_cash_vouchers', v.id::TEXT, v.requested_by, v.amount,
         format('Petty cash voucher %s for GH₵%s has waited over 24 hours for approval', v.voucher_no, v.amount)
  FROM public.petty_cash_vouchers v WHERE v.status = 'pending' AND v.created_at < now() - interval '24 hours'
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'stale_expense:' || e.id, 'expense_waiting', 'low', 'expenses', e.id::TEXT, e.requested_by, e.amount,
         format('Expense %s (%s) has waited over 24 hours for approval', e.expense_no, e.payee)
  FROM public.expenses e WHERE e.status = 'pending' AND e.created_at < now() - interval '24 hours'
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'nopo:' || t.id, 'purchase_without_po', 'medium', 'inventory_transactions', t.id::TEXT, t.performed_by, t.total_price,
         format('%s x %s purchased without a purchase order', t.quantity, COALESCE(i.name, 'item'))
  FROM public.inventory_transactions t LEFT JOIN public.inventory_items i ON i.id = t.item_id
  WHERE t.transaction_type = 'purchase' AND COALESCE(t.reference_number, '') NOT LIKE 'GRN-%' AND t.transaction_date >= since
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, summary)
  SELECT 'nosettle:' || r.id, 'checkout_without_settlement', 'high', 'reservations', r.id::TEXT, NULL,
         format('%s (room %s) is checked out but has no settlement on record', r.guest_name, COALESCE(r.room_number::TEXT, r.room_id::TEXT))
  FROM public.reservations r
  WHERE r.status = 'Checked Out' AND r.room_id IS NOT NULL AND r.updated_at >= since
    AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements s WHERE s.room_id = r.room_id AND s.created_at >= r.check_in_date - interval '1 day')
  ON CONFLICT (flag_key) DO NOTHING;

  SELECT count(*) INTO a FROM public.red_flags;
  RETURN (a - b)::INT;
END $$;
REVOKE ALL ON FUNCTION public.detect_finance_flags(INT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.detect_red_flags(p_days INT DEFAULT 7) RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can run red-flag checks' USING ERRCODE = '42501';
  END IF;
  RETURN public.detect_core_flags(p_days) + public.detect_finance_flags(p_days);
END $$;
REVOKE ALL ON FUNCTION public.detect_red_flags(INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.detect_red_flags(INT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Owner dashboard: one call, everything the owner checks from a phone
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.owner_dashboard(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  rev JSONB; coll JSONB; occ JSONB; flags JSONB; res JSONB;
  revenue NUMERIC; cogs NUMERIC; opex NUMERIC; food_rev NUMERIC; ar NUMERIC;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only management can open the owner dashboard' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range' USING ERRCODE = '22023'; END IF;

  SELECT COALESCE(jsonb_object_agg(code, jsonb_build_object('name', name, 'amount', credit - debit)), '{}'::jsonb) INTO rev
    FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'revenue' AND (credit - debit) <> 0;
  SELECT COALESCE(sum(credit - debit), 0) INTO revenue FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'revenue';
  SELECT COALESCE(sum(debit - credit), 0) INTO cogs    FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'cogs';
  SELECT COALESCE(sum(debit - credit), 0) INTO opex    FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'expense';
  SELECT COALESCE(sum(credit - debit), 0) INTO food_rev FROM public.gl_trial_balance(p_from, p_to) WHERE code IN ('4100', '4200');
  SELECT COALESCE(sum(debit - credit), 0) INTO ar FROM public.gl_balances_as_of(p_to) WHERE code = '1100';

  SELECT COALESCE(jsonb_object_agg(method, total), '{}'::jsonb) INTO coll
    FROM (SELECT method, sum(amount) AS total FROM public.payments WHERE business_date BETWEEN p_from AND p_to GROUP BY method) x;

  SELECT jsonb_build_object(
           'rooms', count(*),
           'occupied', count(*) FILTER (WHERE status = 'Occupied'),
           'available', count(*) FILTER (WHERE status = 'Available'),
           'rate', CASE WHEN count(*) > 0 THEN ROUND(100.0 * count(*) FILTER (WHERE status = 'Occupied') / count(*), 1) ELSE 0 END)
    INTO occ FROM public.rooms;

  SELECT jsonb_build_object('open', count(*) FILTER (WHERE status = 'open'),
                            'high', count(*) FILTER (WHERE status = 'open' AND severity = 'high'),
                            'medium', count(*) FILTER (WHERE status = 'open' AND severity = 'medium'),
                            'low', count(*) FILTER (WHERE status = 'open' AND severity = 'low'))
    INTO flags FROM public.red_flags;

  res := jsonb_build_object(
    'from', p_from, 'to', p_to,
    'revenue', ROUND(revenue, 2), 'revenue_by_account', rev,
    'cost_of_sales', ROUND(cogs, 2), 'expenses', ROUND(opex, 2),
    'net_profit', ROUND(revenue - cogs - opex, 2),
    'food_cost_pct', CASE WHEN food_rev > 0 THEN ROUND(100 * cogs / food_rev, 1) END,
    'collections_by_method', coll,
    'cash_up_variance', COALESCE((SELECT sum(cash_variance) FROM public.cash_ups WHERE business_date BETWEEN p_from AND p_to), 0),
    'receivables', ROUND(ar, 2),
    'payables', ROUND(COALESCE((SELECT credit - debit FROM public.gl_balances_as_of(p_to) WHERE code = '2000'), 0), 2),
    'occupancy', occ,
    'stock', jsonb_build_object(
      'low', (SELECT count(*) FROM public.inventory_items WHERE current_stock <= COALESCE(minimum_stock, 0) AND current_stock >= 0),
      'negative', (SELECT count(*) FROM public.inventory_items WHERE current_stock < 0)),
    'pending_approvals', (SELECT count(*) FROM public.approval_requests WHERE status = 'pending'),
    'red_flags', flags,
    'pool_visitors', (SELECT count(*) FROM public.pool_visits WHERE created_at::DATE BETWEEN p_from AND p_to),
    'unreconciled_statement_lines', (SELECT count(*) FROM public.bank_statement_lines WHERE status = 'unmatched'));
  RETURN res;
END $$;
GRANT EXECUTE ON FUNCTION public.owner_dashboard(DATE, DATE) TO authenticated;

-- The server (service role) runs detection and builds alert digests
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    GRANT EXECUTE ON FUNCTION public.alert_digest(UUID) TO service_role;
    GRANT EXECUTE ON FUNCTION public.detect_red_flags(INT) TO service_role;
    GRANT SELECT ON public.alert_recipients TO service_role;
    GRANT SELECT, INSERT ON public.red_flag_alerts TO service_role;
    GRANT USAGE ON SEQUENCE public.red_flag_alerts_id_seq TO service_role;
  END IF;
END $$;

-- ---- migrations/20261106_staff_columns.sql
-- For databases that already ran 20261028: add the staff columns the form writes.
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS hourly_rate NUMERIC(10, 2);
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS weekly_hours NUMERIC(5, 1) DEFAULT 40;
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS emergency_contact TEXT;
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS emergency_phone TEXT;
NOTIFY pgrst, 'reload schema';
-- Invoice screens read/write guest_id and room_name, which the original table never had.
ALTER TABLE public.invoices ADD COLUMN IF NOT EXISTS guest_id UUID REFERENCES public.guests(id) ON DELETE SET NULL;
ALTER TABLE public.invoices ADD COLUMN IF NOT EXISTS room_name TEXT;
CREATE INDEX IF NOT EXISTS idx_invoices_guest_id ON public.invoices(guest_id);
NOTIFY pgrst, 'reload schema';

-- ---------------------------------------------------------------------- migrations/20261108_alert_dispatch_lock.sql
-- One alert run at a time: the daily cron and a manager's "Send alerts now" must not both send the same flags.
CREATE TABLE IF NOT EXISTS public.alert_dispatch_lock (
  id           INT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  locked_until TIMESTAMPTZ NOT NULL DEFAULT '-infinity'
);
INSERT INTO public.alert_dispatch_lock (id) VALUES (1) ON CONFLICT DO NOTHING;
ALTER TABLE public.alert_dispatch_lock ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.alert_dispatch_lock FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.claim_alert_dispatch(p_seconds INT DEFAULT 300)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.alert_dispatch_lock SET locked_until = now() + make_interval(secs => p_seconds)
   WHERE id = 1 AND locked_until < now();
  RETURN FOUND;
END $$;

CREATE OR REPLACE FUNCTION public.release_alert_dispatch()
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  UPDATE public.alert_dispatch_lock SET locked_until = '-infinity' WHERE id = 1;
$$;

REVOKE ALL ON FUNCTION public.claim_alert_dispatch(INT), public.release_alert_dispatch() FROM PUBLIC, anon, authenticated;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    GRANT EXECUTE ON FUNCTION public.claim_alert_dispatch(INT), public.release_alert_dispatch() TO service_role;
  END IF;
END $$;
