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
