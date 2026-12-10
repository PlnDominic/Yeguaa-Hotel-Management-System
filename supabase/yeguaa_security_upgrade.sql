-- Security upgrade for databases with migrations through 20261108 already applied.
-- Generated from migrations 20261109 through 20261114. Apply to the database before deploying the app.

-- ---------------------------------------------------------------------- migrations/20261109_staff_identity_security.sql
-- Staff membership is assigned through trusted provisioning. A live Auth session
-- is required even while the access token still has time before its expiration.
CREATE OR REPLACE FUNCTION public.app_has_live_staff_session()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM auth.sessions AS s
    WHERE s.id = (auth.jwt() ->> 'session_id')::uuid
      AND s.user_id = auth.uid()
      AND (s.not_after IS NULL OR s.not_after > now())
  );
$$;

CREATE OR REPLACE FUNCTION public.app_is_provisioned_staff()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT public.app_has_live_staff_session() AND EXISTS (
    SELECT 1 FROM public.user_profiles WHERE user_id = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.app_is_active_staff()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT public.app_has_live_staff_session() AND EXISTS (
    SELECT 1 FROM public.user_profiles
    WHERE user_id = auth.uid() AND NOT password_change_required
  );
$$;

REVOKE EXECUTE ON FUNCTION public.app_has_live_staff_session(), public.app_is_provisioned_staff(), public.app_is_active_staff() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.app_has_live_staff_session(), public.app_is_provisioned_staff(), public.app_is_active_staff() TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.app_role()
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT role FROM public.user_profiles
  WHERE user_id = auth.uid() AND NOT password_change_required
    AND public.app_has_live_staff_session();
$$;

DROP POLICY IF EXISTS "Users can view their own profiles" ON public.user_profiles;
CREATE POLICY "Users can view their own profiles" ON public.user_profiles
  FOR SELECT TO authenticated USING (auth.uid() = user_id AND public.app_has_live_staff_session());

DROP POLICY IF EXISTS authz_staff_profile_read ON public.user_profiles;
CREATE POLICY authz_staff_profile_read ON public.user_profiles AS RESTRICTIVE
  FOR SELECT TO anon, authenticated USING (
    (auth.uid() = user_id AND public.app_has_live_staff_session()) OR public.app_is_admin()
  );

DROP POLICY IF EXISTS "Admins can insert profiles" ON public.user_profiles;
CREATE POLICY "Admins can insert profiles" ON public.user_profiles
  FOR INSERT TO authenticated WITH CHECK (public.app_is_admin());

DROP POLICY IF EXISTS "Users can update their own profiles" ON public.user_profiles;
CREATE POLICY "Users can update their own profiles" ON public.user_profiles
  FOR UPDATE TO authenticated USING (auth.uid() = user_id AND public.app_is_active_staff());

CREATE OR REPLACE FUNCTION public.guard_user_profile_privileges()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' AND NEW.password_change_required IS DISTINCT FROM OLD.password_change_required THEN
    RAISE EXCEPTION 'Password status is managed by Supabase Auth' USING ERRCODE = '42501';
  END IF;

  IF public.app_is_admin() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    RAISE EXCEPTION 'Only administrators can provision staff profiles' USING ERRCODE = '42501';
  END IF;

  IF NEW.user_id IS DISTINCT FROM OLD.user_id
     OR NEW.role IS DISTINCT FROM OLD.role
     OR NEW.department IS DISTINCT FROM OLD.department
     OR to_jsonb(NEW) -> 'permissions' IS DISTINCT FROM to_jsonb(OLD) -> 'permissions' THEN
    RAISE EXCEPTION 'Only administrators can change role, department or permissions' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

-- A real GoTrue password change writes recovery_token alongside encrypted_password.
-- A transparent password rehash on sign-in writes the hash alone.
CREATE OR REPLACE FUNCTION public.complete_staff_password_change()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE public.user_profiles SET password_change_required = false
  WHERE user_id = NEW.id AND password_change_required;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.complete_staff_password_change() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS hms_complete_staff_password_change ON auth.users;
CREATE TRIGGER hms_complete_staff_password_change
  AFTER UPDATE OF recovery_token ON auth.users
  FOR EACH ROW WHEN (NEW.encrypted_password IS NOT NULL AND NEW.encrypted_password IS DISTINCT FROM OLD.encrypted_password)
  EXECUTE FUNCTION public.complete_staff_password_change();

-- The admin API writes both the new password and a new app metadata marker in
-- the same transaction. Set the flag at commit, after any password completion.
CREATE OR REPLACE FUNCTION public.require_staff_password_change()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE public.user_profiles SET password_change_required = true
  WHERE user_id = NEW.id AND NOT password_change_required;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.require_staff_password_change() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS hms_require_staff_password_change ON auth.users;
CREATE CONSTRAINT TRIGGER hms_require_staff_password_change
  AFTER UPDATE ON auth.users DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW WHEN (
    NEW.raw_app_meta_data ->> 'hms_temporary_password_reset' IS NOT NULL
    AND NEW.raw_app_meta_data ->> 'hms_temporary_password_reset' IS DISTINCT FROM OLD.raw_app_meta_data ->> 'hms_temporary_password_reset'
  ) EXECUTE FUNCTION public.require_staff_password_change();

-- Existing permissions narrow which staff can perform each operation. Add the
-- staff-session requirement alongside all of those permissive policies.
-- Preserve public access request and pool check-in inserts, and the profile
-- self-read needed to display the password change form.
DO $$
DECLARE
  staff_table RECORD;
BEGIN
  FOR staff_table IN
    SELECT c.relname FROM pg_catalog.pg_class AS c
    JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND c.relrowsecurity
      AND c.relname NOT IN ('access_requests', 'user_profiles', 'pool_visits')
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS authz_active_staff ON public.%I', staff_table.relname);
    EXECUTE format(
      'CREATE POLICY authz_active_staff ON public.%I AS RESTRICTIVE TO anon, authenticated
       USING ((SELECT public.app_is_active_staff())) WITH CHECK ((SELECT public.app_is_active_staff()))',
      staff_table.relname
    );
  END LOOP;
END $$;

DROP POLICY IF EXISTS authz_active_staff ON public.pool_visits;
CREATE POLICY authz_active_staff ON public.pool_visits AS RESTRICTIVE TO authenticated
  USING ((SELECT public.app_is_active_staff())) WITH CHECK ((SELECT public.app_is_active_staff()));

DROP POLICY IF EXISTS authz_active_staff_access_request ON public.access_requests;
CREATE POLICY authz_active_staff_access_request ON public.access_requests AS RESTRICTIVE
  FOR INSERT TO authenticated WITH CHECK ((SELECT public.app_is_active_staff()));

DROP POLICY IF EXISTS authz_pending_access_request ON public.access_requests;
CREATE POLICY authz_pending_access_request ON public.access_requests AS RESTRICTIVE
  FOR INSERT TO anon, authenticated WITH CHECK (status = 'pending' AND processed_by IS NULL AND processed_at IS NULL);

-- The manager access-control screen provisions staff through the server and
-- manages the corresponding queue entries. Account creation still requires the server.
DROP POLICY IF EXISTS "admins_view_access_requests" ON public.access_requests;
DROP POLICY IF EXISTS "admins_update_access_requests" ON public.access_requests;
DROP POLICY IF EXISTS "Managers can view access requests" ON public.access_requests;
CREATE POLICY "Managers can view access requests" ON public.access_requests
  FOR SELECT TO authenticated USING (public.app_is_manager());
DROP POLICY IF EXISTS "Managers can update access requests" ON public.access_requests;
CREATE POLICY "Managers can update access requests" ON public.access_requests
  FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

DROP POLICY IF EXISTS authz_room_create_manager ON public.rooms;
CREATE POLICY authz_room_create_manager ON public.rooms AS RESTRICTIVE
  FOR INSERT TO authenticated WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS authz_room_delete_manager ON public.rooms;
CREATE POLICY authz_room_delete_manager ON public.rooms AS RESTRICTIVE
  FOR DELETE TO authenticated USING (public.app_is_manager());

-- Status, assigned guest and housekeeping updates are staff operations.
-- Changes to room inventory or pricing require a manager, including via REST.
CREATE OR REPLACE FUNCTION public.guard_room_staff_fields()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager()
     AND (to_jsonb(NEW) - ARRAY['status', 'guest', 'housekeeping_status', 'housekeeping_updated_at', 'housekeeping_updated_by', 'updated_at'])
      IS DISTINCT FROM (to_jsonb(OLD) - ARRAY['status', 'guest', 'housekeeping_status', 'housekeeping_updated_at', 'housekeeping_updated_by', 'updated_at']) THEN
    RAISE EXCEPTION 'Only managers can change room details and pricing' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL THEN
    IF NEW.housekeeping_status IS DISTINCT FROM OLD.housekeeping_status THEN
      NEW.housekeeping_updated_at := now();
      NEW.housekeeping_updated_by := auth.uid();
    ELSE
      NEW.housekeeping_updated_at := OLD.housekeeping_updated_at;
      NEW.housekeeping_updated_by := OLD.housekeeping_updated_by;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.guard_room_staff_fields() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS guard_room_staff_fields ON public.rooms;
CREATE TRIGGER guard_room_staff_fields
  BEFORE UPDATE ON public.rooms FOR EACH ROW EXECUTE FUNCTION public.guard_room_staff_fields();

-- ---------------------------------------------------------------------- migrations/20261110_finance_security.sql
-- Enforce finance authorization at the database entry points.
BEGIN;

CREATE OR REPLACE FUNCTION public.petty_cash_balance_internal(p_float UUID) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT COALESCE((SELECT sum(amount) FROM public.petty_cash_topups WHERE float_id = p_float), 0)
       + COALESCE((SELECT sum(difference) FROM public.petty_cash_counts WHERE float_id = p_float), 0)
       - COALESCE((SELECT sum(amount) FROM public.petty_cash_vouchers WHERE float_id = p_float AND status = 'approved'), 0);
$$;

CREATE OR REPLACE FUNCTION public.petty_cash_balance(p_float UUID) RETURNS NUMERIC
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.app_is_active_staff() OR NOT EXISTS (
    SELECT 1 FROM public.petty_cash_floats f
    WHERE f.id = p_float AND (public.app_is_finance() OR f.custodian = auth.uid())
  ) THEN
    RAISE EXCEPTION 'Only finance or the cash custodian can view this balance' USING ERRCODE = '42501';
  END IF;
  RETURN public.petty_cash_balance_internal(p_float);
END $$;

CREATE OR REPLACE FUNCTION public.close_period(p_month DATE) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can close a period' USING ERRCODE = '42501';
  END IF;
  IF m >= date_trunc('month', current_date)::DATE THEN
    RAISE EXCEPTION 'A month can only be closed after it has ended' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.gl_periods (month, status, closed_by, closed_at) VALUES (m, 'closed', auth.uid(), now())
  ON CONFLICT (month) DO UPDATE SET status = 'closed', closed_by = auth.uid(), closed_at = now();
END $$;

CREATE OR REPLACE FUNCTION public.reopen_period(p_month DATE, p_approval_id UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE; a RECORD;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can reopen a closed month' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO a FROM public.approval_requests WHERE id = p_approval_id;
  IF NOT FOUND OR a.kind <> 'period_reopen' OR a.status <> 'approved' OR a.subject_id IS DISTINCT FROM m::TEXT
     OR a.decided_by IS NULL OR a.decided_by = a.requested_by THEN
    RAISE EXCEPTION 'An approved request from the owner for % is needed to reopen it', to_char(m, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  UPDATE public.gl_periods SET status = 'open', reopened_by = auth.uid(), reopened_at = now(), reopen_reason = a.reason WHERE month = m;
END $$;

CREATE OR REPLACE FUNCTION public.reconcile_payments(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE matched INT := 0; n INT; flags_before BIGINT; flags_after BIGINT;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_manager() THEN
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

CREATE OR REPLACE FUNCTION public.record_payment(
  p_department TEXT, p_method TEXT, p_amount NUMERIC, p_reference TEXT DEFAULT NULL,
  p_payer TEXT DEFAULT NULL, p_notes TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE pid UUID;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  INSERT INTO public.payments (department, method, amount, reference, payer, notes, received_by)
  VALUES (p_department, p_method, p_amount, p_reference, p_payer, p_notes, auth.uid()) RETURNING id INTO pid;
  RETURN pid;
END $$;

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
      bal := public.petty_cash_balance_internal(NEW.float_id);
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
    bal := public.petty_cash_balance_internal(NEW.float_id);
    IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.count_petty_cash(p_float UUID, p_counted NUMERIC, p_shift TEXT DEFAULT 'day') RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE f RECORD; exp NUMERIC; diff NUMERIC; cid UUID;
BEGIN
  SELECT * INTO f FROM public.petty_cash_floats WHERE id = p_float;
  IF NOT FOUND THEN RAISE EXCEPTION 'Float not found'; END IF;
  IF NOT public.app_is_active_staff() OR (f.custodian IS DISTINCT FROM auth.uid() AND NOT public.app_is_manager()) THEN
    RAISE EXCEPTION 'Only the custodian or a manager can count this float' USING ERRCODE = '42501';
  END IF;
  exp := public.petty_cash_balance_internal(p_float);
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

REVOKE INSERT ON public.payments FROM PUBLIC, anon, authenticated;
DROP POLICY IF EXISTS payments_insert ON public.payments;
REVOKE ALL ON FUNCTION public.petty_cash_balance_internal(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.close_period(DATE), public.reopen_period(DATE, UUID),
  public.reconcile_payments(DATE, DATE), public.petty_cash_balance(UUID),
  public.count_petty_cash(UUID, NUMERIC, TEXT), public.record_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_period(DATE), public.reopen_period(DATE, UUID),
  public.reconcile_payments(DATE, DATE), public.petty_cash_balance(UUID),
  public.count_petty_cash(UUID, NUMERIC, TEXT), public.record_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT)
  TO authenticated;

COMMIT;

-- ---------------------------------------------------------------------- migrations/20261111_notification_security.sql
BEGIN;

-- Existing ownership policies still govern reads, read-state updates and deletes.
DROP POLICY IF EXISTS "Authenticated users can insert notifications" ON public.notifications;
REVOKE INSERT, UPDATE, TRUNCATE, REFERENCES, TRIGGER ON public.notifications FROM PUBLIC, anon, authenticated;
GRANT UPDATE ("read", read_at) ON public.notifications TO authenticated;

CREATE OR REPLACE FUNCTION public.app_notification_department(department text)
RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE normalized
    WHEN 'reception' THEN 'frontdesk'
    WHEN 'foodandbeverage' THEN 'foodbeverage'
    ELSE normalized
  END
  FROM (SELECT regexp_replace(lower(trim(department)), '[^a-z]', '', 'g') AS normalized) AS department_name;
$$;

CREATE OR REPLACE FUNCTION public.app_notification_scope(permission_name text, departments text[])
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT public.app_is_active_staff() AND (
    public.app_is_manager()
    OR EXISTS (
      SELECT 1 FROM public.user_profiles AS profile
      WHERE profile.user_id = auth.uid()
        AND public.app_notification_department(profile.department) = ANY (departments)
    )
    OR EXISTS (
      SELECT 1 FROM public.user_permissions AS access
      JOIN public.permissions AS permission ON permission.id = access.permission_id
      WHERE access.user_id = auth.uid() AND permission.name = permission_name
    )
  );
$$;

CREATE OR REPLACE FUNCTION public.app_insert_notifications(
  user_ids uuid[], notification_title text, notification_body text,
  notification_type text, notification_data jsonb, notification_url text
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF notification_url IS NULL OR notification_url NOT IN (
    '/', '/billing', '/dashboard', '/inventory', '/reservations', '/restaurant', '/rooms',
    '/services', '/tasks', '/time-attendance'
  ) THEN
    RAISE EXCEPTION 'Unknown notification destination' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  INSERT INTO public.notifications (user_id, title, body, type, data, url)
  SELECT DISTINCT recipient.id, notification_title, notification_body,
    notification_type, notification_data, notification_url
  FROM unnest(user_ids) AS recipient(id)
  RETURNING *;
END;
$$;

CREATE OR REPLACE FUNCTION public.send_notification_to_users(
  user_ids uuid[], notification_title text, notification_body text,
  notification_type text DEFAULT 'info', notification_data jsonb DEFAULT '{}',
  notification_url text DEFAULT '/'
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Staff access required' USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1 FROM unnest(user_ids) AS recipient(id)
    LEFT JOIN public.user_profiles AS profile ON profile.user_id = recipient.id
    WHERE recipient.id IS NULL OR NOT (
      coalesce((profile.password_change_required = false AND (
        profile.user_id = auth.uid()
        OR public.app_is_manager()
        OR CASE
          WHEN notification_title = 'New Task Assigned' AND notification_url = '/tasks' THEN
            public.app_notification_scope('manage_tasks', ARRAY['housekeeping', 'frontdesk'])
            AND EXISTS (
              SELECT 1 FROM public.tasks AS task
              WHERE task.id::text = notification_data->>'taskId'
                AND lower(task.assignee) IN (profile.user_id::text, lower(profile.full_name))
            )
          WHEN notification_title = 'Task Completed' AND notification_url = '/tasks' THEN
            profile.role IN ('admin', 'administrator', 'manager')
            AND public.app_notification_scope('manage_tasks', ARRAY['housekeeping', 'frontdesk'])
            AND EXISTS (
              SELECT 1 FROM public.tasks AS task
              WHERE task.id::text = notification_data->>'taskId' AND task.status = 'Completed'
            )
          WHEN notification_title = 'Request Approved' AND notification_url = '/tasks' THEN
            public.app_notification_scope('manage_inventory', ARRAY['inventory'])
            AND EXISTS (
              SELECT 1 FROM public.inventory_requests AS request
              WHERE request.id::text = notification_data->>'requestId'
                AND request.requested_by = profile.user_id
                AND request.approved_by = auth.uid()
                AND request.status IN ('approved', 'fulfilled')
            )
          WHEN notification_title = 'Payment Received' AND notification_url = '/billing' THEN
            profile.role IN ('admin', 'administrator', 'manager')
            AND public.app_notification_scope('manage_billing', ARRAY['frontdesk', 'finance', 'accounting'])
          ELSE false
        END
      )), false)
      OR (
        notification_title = 'Order Ready' AND notification_url = '/restaurant'
        AND public.app_notification_scope('manage_restaurant', ARRAY['foodbeverage'])
        AND EXISTS (
          SELECT 1 FROM public.restaurant_orders AS restaurant_order
          WHERE restaurant_order.id::text = notification_data->>'orderId'
            AND restaurant_order.guest_id = recipient.id
            AND restaurant_order.status = 'ready'
        )
      )
    )
  ) THEN
    RAISE EXCEPTION 'Notification recipient outside permitted scope' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT * FROM public.app_insert_notifications(
    user_ids, notification_title, notification_body, notification_type, notification_data, notification_url
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.send_notification_to_department(
  department_name text, notification_title text, notification_body text,
  notification_type text DEFAULT 'info', notification_data jsonb DEFAULT '{}',
  notification_url text DEFAULT '/'
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  target_department text := public.app_notification_department(department_name);
  recipients uuid[];
BEGIN
  IF NOT public.app_is_active_staff() OR NOT coalesce(
    public.app_is_manager() OR CASE
      WHEN target_department = 'frontdesk' AND notification_title = 'New Reservation' AND notification_url = '/reservations' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN target_department = 'housekeeping' AND notification_title = 'Guest Checked In' AND notification_url = '/rooms' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN target_department = 'housekeeping' AND notification_title = 'Guest Checked Out' AND notification_url = '/tasks' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN target_department = 'maintenance' AND notification_title = 'Maintenance Request' AND notification_url = '/services' THEN
        public.app_notification_scope('manage_services', ARRAY['frontdesk', 'housekeeping', 'maintenance'])
      WHEN target_department = 'foodbeverage' AND notification_title = 'New Order' AND notification_url = '/restaurant' THEN
        public.app_notification_scope('manage_restaurant', ARRAY['foodbeverage'])
      ELSE false
    END, false
  ) THEN
    RAISE EXCEPTION 'Notification department outside permitted scope' USING ERRCODE = '42501';
  END IF;

  SELECT array_agg(profile.user_id) INTO recipients
  FROM public.user_profiles AS profile
  WHERE profile.password_change_required = false
    AND public.app_notification_department(profile.department) = target_department;

  RETURN QUERY
  SELECT * FROM public.app_insert_notifications(
    recipients, notification_title, notification_body, notification_type, notification_data, notification_url
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.send_notification_to_role(
  user_role text, notification_title text, notification_body text,
  notification_type text DEFAULT 'info', notification_data jsonb DEFAULT '{}',
  notification_url text DEFAULT '/'
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  recipients uuid[];
BEGIN
  IF NOT public.app_is_active_staff() OR NOT coalesce(
    public.app_is_manager() OR (user_role = 'manager' AND CASE
      WHEN notification_title = 'New Reservation' AND notification_url = '/reservations' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN notification_title = 'Low Stock Alert' AND notification_url = '/inventory' THEN
        public.app_notification_scope('manage_inventory', ARRAY['inventory', 'supermarket'])
      WHEN notification_title = 'New Inventory Request' AND notification_url = '/inventory' THEN EXISTS (
        SELECT 1 FROM public.inventory_requests AS request
        WHERE request.id::text = notification_data->>'requestId'
          AND request.requested_by = auth.uid()
      )
      WHEN notification_title = 'Overdue Payment' AND notification_url = '/billing' THEN
        public.app_notification_scope('manage_billing', ARRAY['frontdesk', 'finance', 'accounting'])
      ELSE false
    END), false
  ) THEN
    RAISE EXCEPTION 'Notification role outside permitted scope' USING ERRCODE = '42501';
  END IF;

  SELECT array_agg(profile.user_id) INTO recipients
  FROM public.user_profiles AS profile
  WHERE profile.password_change_required = false
    AND (profile.role = user_role OR user_role = 'all_staff');

  RETURN QUERY
  SELECT * FROM public.app_insert_notifications(
    recipients, notification_title, notification_body, notification_type, notification_data, notification_url
  );
END;
$$;

REVOKE ALL ON FUNCTION
  public.app_notification_department(text),
  public.app_notification_scope(text, text[]),
  public.app_insert_notifications(uuid[], text, text, text, jsonb, text),
  public.clean_old_notifications()
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.clean_old_notifications() TO service_role;

REVOKE ALL ON FUNCTION
  public.send_notification_to_users(uuid[], text, text, text, jsonb, text),
  public.send_notification_to_department(text, text, text, text, jsonb, text),
  public.send_notification_to_role(text, text, text, text, jsonb, text)
FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION
  public.send_notification_to_users(uuid[], text, text, text, jsonb, text),
  public.send_notification_to_department(text, text, text, text, jsonb, text),
  public.send_notification_to_role(text, text, text, text, jsonb, text)
TO authenticated;

COMMIT;

-- ---------------------------------------------------------------------- migrations/20261112_stock_pool_security.sql
BEGIN;

-- Only approval and goods receipt functions can move an order into an approved state.
CREATE OR REPLACE FUNCTION public.po_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN
    RETURN COALESCE(NEW, OLD);
  END IF;

  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can write purchase orders' USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.status NOT IN ('draft', 'pending') OR NEW.approved_by IS NOT NULL
       OR NEW.approved_at IS NOT NULL OR NEW.actual_delivery_date IS NOT NULL
       OR COALESCE(NEW.total_amount, 0) <> 0 THEN
      RAISE EXCEPTION 'New purchase orders must be unapproved' USING ERRCODE = '42501';
    END IF;
    NEW.created_by := auth.uid();
    RETURN NEW;
  END IF;

  IF OLD.status NOT IN ('draft', 'pending') OR OLD.approved_by IS NOT NULL OR OLD.approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only unapproved, open orders can be edited or deleted' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;

  IF NEW.status NOT IN ('draft', 'pending', 'cancelled')
     OR NEW.created_by IS DISTINCT FROM OLD.created_by
     OR NEW.approved_by IS DISTINCT FROM OLD.approved_by
     OR NEW.approved_at IS DISTINCT FROM OLD.approved_at
     OR NEW.actual_delivery_date IS DISTINCT FROM OLD.actual_delivery_date
     OR NEW.total_amount IS DISTINCT FROM OLD.total_amount THEN
    RAISE EXCEPTION 'Creator, approval, and receipt details are set by procurement' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS po_guard_trg ON public.inventory_purchase_orders;
CREATE TRIGGER po_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_purchase_orders
FOR EACH ROW EXECUTE FUNCTION public.po_guard();

CREATE OR REPLACE FUNCTION public.po_item_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE po public.inventory_purchase_orders%ROWTYPE;
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN COALESCE(NEW, OLD); END IF;
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can write purchase orders' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.purchase_order_id IS DISTINCT FROM OLD.purchase_order_id THEN
    RAISE EXCEPTION 'Purchase order lines cannot be moved to another order' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders
    WHERE id = COALESCE(NEW.purchase_order_id, OLD.purchase_order_id) FOR UPDATE;
  IF NOT FOUND OR po.status NOT IN ('draft', 'pending') OR po.approved_by IS NOT NULL OR po.approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only unapproved, open orders can have their lines changed' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  IF COALESCE(NEW.received_quantity, 0) <> 0 THEN
    RAISE EXCEPTION 'Received quantities are set when receiving goods' USING ERRCODE = '42501';
  END IF;
  IF NOT (NEW.quantity > 0 AND NEW.quantity < 'Infinity'::NUMERIC
          AND NEW.unit_price >= 0 AND NEW.unit_price < 'Infinity'::NUMERIC) THEN
    RAISE EXCEPTION 'Order lines require a positive quantity and nonnegative price' USING ERRCODE = '22023';
  END IF;
  NEW.total_price := ROUND(NEW.quantity * NEW.unit_price, 2);
  RETURN NEW;
END $$;

DROP POLICY IF EXISTS "Allow staff to create purchase orders" ON public.inventory_purchase_orders;
DROP POLICY IF EXISTS "Allow staff to update purchase orders" ON public.inventory_purchase_orders;
DROP POLICY IF EXISTS "Allow staff to delete purchase orders" ON public.inventory_purchase_orders;
DROP POLICY IF EXISTS "Managers can write purchase orders" ON public.inventory_purchase_orders;
CREATE POLICY "Managers can write purchase orders" ON public.inventory_purchase_orders
  FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

DROP POLICY IF EXISTS "Allow staff to create purchase order items" ON public.inventory_purchase_order_items;
DROP POLICY IF EXISTS "Allow staff to update purchase order items" ON public.inventory_purchase_order_items;
DROP POLICY IF EXISTS "Allow staff to delete purchase order items" ON public.inventory_purchase_order_items;
DROP POLICY IF EXISTS "Managers can write purchase order items" ON public.inventory_purchase_order_items;
CREATE POLICY "Managers can write purchase order items" ON public.inventory_purchase_order_items
  FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

REVOKE TRUNCATE ON public.inventory_purchase_orders, public.inventory_purchase_order_items, public.inventory_items
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_purchase_order(p_supplier UUID, p_items JSONB) RETURNS UUID
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE order_id UUID;
BEGIN
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can create purchase orders' USING ERRCODE = '42501';
  END IF;
  IF p_supplier IS NULL OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Choose a supplier and enter at least one item' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Enter at least one item' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.inventory_purchase_orders (supplier_id, status)
  VALUES (p_supplier, 'pending') RETURNING id INTO order_id;

  INSERT INTO public.inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price, total_price)
  SELECT order_id, item.item_id, item.quantity, item.unit_price, 0
  FROM jsonb_to_recordset(p_items) AS item(item_id UUID, quantity NUMERIC, unit_price NUMERIC);
  RETURN order_id;
END $$;

CREATE OR REPLACE FUNCTION public.approve_purchase_order(p_po UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE po public.inventory_purchase_orders%ROWTYPE; total NUMERIC;
BEGIN
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can approve purchases' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('draft', 'pending') OR po.approved_by IS NOT NULL OR po.approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only unapproved, open orders can be approved' USING ERRCODE = '22023';
  END IF;
  IF po.created_by IS NULL OR po.created_by = auth.uid() THEN
    RAISE EXCEPTION 'A purchase order needs approval by a manager other than its recorded creator' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po
      AND (quantity <= 0 OR quantity >= 'Infinity'::NUMERIC OR unit_price < 0
           OR unit_price >= 'Infinity'::NUMERIC OR COALESCE(received_quantity, 0) <> 0)
  ) THEN
    RAISE EXCEPTION 'The order has invalid lines' USING ERRCODE = '22023';
  END IF;
  SELECT COALESCE(sum(ROUND(quantity * unit_price, 2)), 0) INTO total
  FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po;
  IF total <= 0 THEN RAISE EXCEPTION 'The order has no priced lines' USING ERRCODE = '22023'; END IF;

  UPDATE public.inventory_purchase_orders
    SET status = 'approved', approved_by = auth.uid(), approved_at = now(),
        total_amount = total, updated_at = now()
    WHERE id = p_po;
END $$;

ALTER TABLE public.inventory_transactions
  ADD COLUMN IF NOT EXISTS goods_receipt_item_id BIGINT UNIQUE REFERENCES public.goods_receipt_items(id);

CREATE OR REPLACE FUNCTION public.receive_goods(p_po UUID, p_items JSONB, p_note TEXT DEFAULT NULL) RETURNS UUID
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
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('approved', 'ordered') OR po.created_by IS NULL
     OR po.approved_by IS NULL OR po.approved_at IS NULL OR po.approved_by = po.created_by THEN
    RAISE EXCEPTION 'Goods can only be received against a separately approved order' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.goods_receipts (purchase_order_id, received_by, note)
  VALUES (p_po, auth.uid(), p_note) RETURNING id, grn_no INTO new_receipt_id, grn;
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
      RAISE EXCEPTION 'Only % more can be received on this line', line.quantity - COALESCE(line.received_quantity, 0)
        USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.goods_receipt_items (receipt_id, po_item_id, quantity)
    VALUES (new_receipt_id, line.id, line_input.quantity) RETURNING id INTO receipt_line_id;

    UPDATE public.inventory_purchase_order_items SET received_quantity = received, updated_at = now() WHERE id = line.id;
    INSERT INTO public.inventory_transactions
      (item_id, transaction_type, quantity, reference_number, notes, department_name, goods_receipt_item_id)
    VALUES (line.item_id, 'purchase', line_input.quantity, 'GRN-' || grn,
            COALESCE(p_note, 'Goods received'), 'Main Store', receipt_line_id);
  END LOOP;

  IF (SELECT count(*) FROM public.goods_receipt_items AS item WHERE item.receipt_id = new_receipt_id)
     <> jsonb_array_length(p_items) THEN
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

REVOKE ALL ON FUNCTION public.create_purchase_order(UUID, JSONB),
  public.approve_purchase_order(UUID), public.receive_goods(UUID, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_purchase_order(UUID, JSONB),
  public.approve_purchase_order(UUID), public.receive_goods(UUID, JSONB, TEXT) TO authenticated;

-- Stock and valuation fields are set by the movement trigger, with a manager opening-balance allowance.
CREATE OR REPLACE FUNCTION public.inventory_item_write_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN COALESCE(NEW, OLD); END IF;
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can write inventory items' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN
    IF COALESCE(OLD.current_stock, 0) <> 0 OR EXISTS (
      SELECT 1 FROM public.department_stock WHERE item_id = OLD.id AND COALESCE(current_stock, 0) <> 0
    ) THEN
      RAISE EXCEPTION 'Items with stock on hand cannot be deleted' USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.current_stock := COALESCE(NEW.current_stock, 0);
    NEW.unit_cost := COALESCE(NEW.unit_cost, 0);
    IF NEW.current_stock < 0 OR NEW.current_stock >= 'Infinity'::NUMERIC
       OR NEW.unit_cost < 0 OR NEW.unit_cost >= 'Infinity'::NUMERIC THEN
      RAISE EXCEPTION 'Opening stock and cost must be nonnegative' USING ERRCODE = '22023';
    END IF;
    IF (NEW.current_stock <> 0 OR NEW.unit_cost <> 0) AND NOT public.app_is_manager() THEN
      RAISE EXCEPTION 'Only managers can enter opening stock or cost' USING ERRCODE = '42501';
    END IF;
    IF NEW.last_ordered_date IS NOT NULL THEN
      RAISE EXCEPTION 'Last order date is set when receiving goods' USING ERRCODE = '42501';
    END IF;
  ELSIF NEW.current_stock IS DISTINCT FROM OLD.current_stock OR NEW.unit_cost IS DISTINCT FROM OLD.unit_cost
        OR NEW.last_ordered_date IS DISTINCT FROM OLD.last_ordered_date THEN
    RAISE EXCEPTION 'Stock and cost are set by approved receipts and stock movements' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS inventory_item_write_guard_trg ON public.inventory_items;
CREATE TRIGGER inventory_item_write_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_items
FOR EACH ROW EXECUTE FUNCTION public.inventory_item_write_guard();

DROP POLICY IF EXISTS "Allow staff to create inventory transactions" ON public.inventory_transactions;
DROP POLICY IF EXISTS "Allow staff to update inventory transactions" ON public.inventory_transactions;
DROP POLICY IF EXISTS "Allow staff to delete inventory transactions" ON public.inventory_transactions;
DROP POLICY IF EXISTS "Allow active staff to record stock usage and approved adjustments" ON public.inventory_transactions;
CREATE POLICY "Allow active staff to record stock usage and approved adjustments"
  ON public.inventory_transactions FOR INSERT TO authenticated
  WITH CHECK (public.app_is_active_staff() AND transaction_type IN ('consumption', 'adjustment', 'sale'));

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.inventory_transactions FROM PUBLIC, anon, authenticated;
GRANT INSERT (item_id, transaction_type, quantity, reference_number, notes, department, department_name)
  ON public.inventory_transactions TO authenticated;
DROP POLICY IF EXISTS "Enable insert/update for authenticated users" ON public.department_stock;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.department_stock FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.stock_txn_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  item public.inventory_items%ROWTYPE;
  approval UUID;
  receipt RECORD;
BEGIN
  IF NEW.quantity = 0 OR abs(NEW.quantity) >= 'Infinity'::NUMERIC
     OR (NEW.transaction_type <> 'adjustment' AND NEW.quantity < 0) THEN
    RAISE EXCEPTION 'Enter a valid stock quantity' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO item FROM public.inventory_items WHERE id = NEW.item_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item not found' USING ERRCODE = '22023'; END IF;

  NEW.performed_by := auth.uid();
  NEW.transaction_date := now();
  NEW.approval_id := NULL;
  NEW.unit_price := COALESCE(item.unit_cost, 0);
  NEW.department_name := COALESCE(NULLIF(btrim(NEW.department_name), ''), 'Main Store');

  IF NEW.transaction_type = 'purchase' THEN
    SELECT line.quantity, po_line.unit_price, goods.received_by
    INTO receipt
    FROM public.goods_receipt_items AS line
    JOIN public.goods_receipts AS goods ON goods.id = line.receipt_id
    JOIN public.inventory_purchase_order_items AS po_line ON po_line.id = line.po_item_id
      AND po_line.purchase_order_id = goods.purchase_order_id
    WHERE line.id = NEW.goods_receipt_item_id AND po_line.item_id = NEW.item_id;

    IF NOT FOUND OR receipt.quantity <> NEW.quantity OR receipt.received_by IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'A purchase movement requires a matching goods receipt line' USING ERRCODE = '42501';
    END IF;
    NEW.unit_price := receipt.unit_price;

  ELSIF NEW.goods_receipt_item_id IS NOT NULL THEN
    RAISE EXCEPTION 'Goods receipt lines belong to purchase movements' USING ERRCODE = '42501';

  ELSIF NEW.transaction_type = 'adjustment' THEN
    IF char_length(btrim(COALESCE(NEW.notes, ''))) < 5 THEN
      RAISE EXCEPTION 'A reason is required for a stock adjustment' USING ERRCODE = '22023';
    END IF;
    SELECT q.id INTO approval FROM public.approval_requests AS q
    WHERE (q.kind = 'stock_adjustment' OR (q.kind = 'wastage' AND NEW.quantity < 0)) AND q.status = 'approved'
      AND q.subject_table = 'inventory_items' AND q.subject_id = NEW.item_id::TEXT
      AND q.requested_by = auth.uid() AND q.decided_by <> q.requested_by
      AND NOT EXISTS (SELECT 1 FROM public.inventory_transactions t WHERE t.approval_id = q.id)
    ORDER BY q.decided_at, q.id LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stock adjustments require an unused approval for this item' USING ERRCODE = '42501';
    END IF;
    NEW.approval_id := approval;

  ELSIF NEW.transaction_type = 'consumption' THEN
    NEW.department := COALESCE(NULLIF(btrim(NEW.department), ''), NEW.department_name);
  ELSIF NEW.transaction_type = 'sale' THEN
    IF NEW.department_name = 'Supermarket' THEN
      NEW.unit_price := COALESCE(item.selling_price, 0);
    END IF;
  ELSIF NEW.transaction_type <> 'transfer_out' THEN
    RAISE EXCEPTION 'Unsupported stock movement' USING ERRCODE = '22023';
  END IF;

  NEW.total_price := ROUND(abs(NEW.quantity) * NEW.unit_price, 2);
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.update_inventory_stock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  stock_delta NUMERIC;
  source_location TEXT := 'Main Store';
  can_overdraw BOOLEAN := NEW.transaction_type = 'adjustment'
    OR (NEW.transaction_type = 'consumption' AND pg_trigger_depth() > 1
        AND current_setting('app.recipe_deduction', true) IS NOT DISTINCT FROM 'on');
BEGIN
  CASE NEW.transaction_type
    WHEN 'purchase', 'adjustment' THEN stock_delta := NEW.quantity;
    WHEN 'consumption' THEN stock_delta := -NEW.quantity;
    WHEN 'sale' THEN stock_delta := -NEW.quantity; source_location := NEW.department_name;
    WHEN 'transfer_out' THEN stock_delta := -NEW.quantity; source_location := NEW.transfer_from;
  END CASE;

  IF source_location = 'Main Store' THEN
    UPDATE public.inventory_items
    SET current_stock = COALESCE(current_stock, 0) + stock_delta,
        unit_cost = CASE WHEN NEW.transaction_type = 'purchase' THEN
          ROUND((GREATEST(COALESCE(current_stock, 0), 0) * COALESCE(unit_cost, 0) + NEW.total_price)
            / (GREATEST(COALESCE(current_stock, 0), 0) + NEW.quantity), 2)
          ELSE unit_cost END,
        last_ordered_date = CASE WHEN NEW.transaction_type = 'purchase' THEN now() ELSE last_ordered_date END,
        updated_at = now()
    WHERE id = NEW.item_id
      AND (stock_delta > 0 OR can_overdraw OR COALESCE(current_stock, 0) + stock_delta >= 0);
  ELSE
    UPDATE public.department_stock SET current_stock = current_stock + stock_delta, last_updated = now()
    WHERE item_id = NEW.item_id AND department_name = source_location AND current_stock + stock_delta >= 0;
  END IF;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Insufficient stock at % for this movement', source_location USING ERRCODE = '22023';
  END IF;

  IF NEW.transaction_type = 'transfer_out' THEN
    IF NEW.transfer_to = 'Main Store' THEN
      UPDATE public.inventory_items SET current_stock = COALESCE(current_stock, 0) + NEW.quantity, updated_at = now()
      WHERE id = NEW.item_id;
    ELSE
      INSERT INTO public.department_stock AS stock (item_id, department_name, current_stock, last_updated)
      VALUES (NEW.item_id, NEW.transfer_to, NEW.quantity, now())
      ON CONFLICT (item_id, department_name) DO UPDATE
        SET current_stock = COALESCE(stock.current_stock, 0) + EXCLUDED.current_stock, last_updated = now();
    END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.transfer_inventory_stock(
  p_item UUID, p_quantity NUMERIC, p_from TEXT, p_to TEXT, p_note TEXT DEFAULT NULL
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can transfer stock' USING ERRCODE = '42501';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity >= 'Infinity'::NUMERIC
     OR p_quantity <> ROUND(p_quantity, 2) OR p_from IS NULL OR p_to IS NULL
     OR char_length(btrim(p_from)) NOT BETWEEN 1 AND 100 OR char_length(btrim(p_to)) NOT BETWEEN 1 AND 100
     OR lower(btrim(p_from)) = lower(btrim(p_to)) THEN
    RAISE EXCEPTION 'Enter a quantity and choose two different stock locations' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.inventory_transactions
    (item_id, transaction_type, quantity, department_name, transfer_from, transfer_to, notes)
  VALUES (p_item, 'transfer_out', p_quantity, btrim(p_from), btrim(p_from), btrim(p_to), p_note);
END $$;

REVOKE ALL ON FUNCTION public.transfer_inventory_stock(UUID, NUMERIC, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_inventory_stock(UUID, NUMERIC, TEXT, TEXT, TEXT) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.stock_txn_guard(), public.update_inventory_stock() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.record_stock_count(p_item UUID, p_counted NUMERIC, p_note TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE item public.inventory_items%ROWTYPE; diff NUMERIC; count_id UUID;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can record stock counts' USING ERRCODE = '42501';
  END IF;
  IF p_counted IS NULL OR p_counted < 0 OR p_counted >= 'Infinity'::NUMERIC OR p_counted <> ROUND(p_counted, 2) THEN
    RAISE EXCEPTION 'Enter a nonnegative count with at most two decimal places' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO item FROM public.inventory_items WHERE id = p_item FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  diff := p_counted - COALESCE(item.current_stock, 0);
  INSERT INTO public.stock_counts (item_id, counted, expected, difference, note, counted_by)
  VALUES (p_item, p_counted, COALESCE(item.current_stock, 0), diff, p_note, auth.uid()) RETURNING id INTO count_id;
  IF diff <> 0 THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    VALUES ('stock_count:' || count_id, CASE WHEN diff < 0 THEN 'stock_shortage' ELSE 'stock_surplus' END,
            CASE WHEN diff < 0 THEN 'high' ELSE 'medium' END, 'stock_counts', count_id::TEXT, auth.uid(), diff,
            format('%s counted %s but the books expect %s (difference %s)', item.name, p_counted, item.current_stock, diff))
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('id', count_id, 'expected', COALESCE(item.current_stock, 0), 'difference', diff);
END $$;

REVOKE EXECUTE ON FUNCTION public.record_stock_count(UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_stock_count(UUID, NUMERIC, TEXT) TO authenticated;

-- Public pool check-ins are requests. Only a cashier-facing staff operation creates a paid visit.
CREATE TABLE IF NOT EXISTS public.pool_checkin_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  guest_name TEXT NOT NULL CHECK (char_length(btrim(guest_name)) BETWEEN 1 AND 120),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at TIMESTAMPTZ
);
ALTER TABLE public.pool_checkin_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.pool_checkin_requests FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.pool_checkin_requests TO authenticated;
DROP POLICY IF EXISTS "Active staff can read pool check-ins" ON public.pool_checkin_requests;
CREATE POLICY "Active staff can read pool check-ins" ON public.pool_checkin_requests
  FOR SELECT TO authenticated USING (public.app_is_active_staff());
CREATE INDEX IF NOT EXISTS pool_checkin_requests_pending ON public.pool_checkin_requests (created_at)
  WHERE completed_at IS NULL;

ALTER TABLE public.pool_visits
  ADD COLUMN IF NOT EXISTS checkin_request_id UUID UNIQUE REFERENCES public.pool_checkin_requests(id);
DROP POLICY IF EXISTS "Authenticated can manage pool visits" ON public.pool_visits;
DROP POLICY IF EXISTS "Enable insert for public users" ON public.pool_visits;
DROP POLICY IF EXISTS "Active staff can read pool visits" ON public.pool_visits;
CREATE POLICY "Active staff can read pool visits" ON public.pool_visits
  FOR SELECT TO authenticated USING (public.app_is_active_staff());
REVOKE ALL ON public.pool_visits FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.pool_visits TO authenticated;

CREATE OR REPLACE FUNCTION public.request_pool_checkin(p_guest_name TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.pool_checkin_requests (guest_name) VALUES (btrim(p_guest_name));
END $$;

CREATE OR REPLACE FUNCTION public.record_pool_payment(
  p_guest_name TEXT, p_pass_type TEXT, p_amount NUMERIC, p_payment_method TEXT,
  p_notes TEXT DEFAULT NULL, p_checkin_request UUID DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  visit_id UUID;
  guest TEXT := btrim(p_guest_name);
  request public.pool_checkin_requests%ROWTYPE;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can record pool payments' USING ERRCODE = '42501';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount >= 'Infinity'::NUMERIC OR p_amount <> ROUND(p_amount, 2)
     OR p_payment_method IS NULL OR p_payment_method NOT IN ('Cash', 'Mobile Money', 'Card')
     OR p_pass_type IS NULL OR p_pass_type NOT IN ('Adult Day Pass', 'Child Day Pass', 'Family Pass (4)', 'Weekend Special') THEN
    RAISE EXCEPTION 'A valid pass, payment method and positive amount are required' USING ERRCODE = '22023';
  END IF;

  IF p_checkin_request IS NOT NULL THEN
    SELECT * INTO request FROM public.pool_checkin_requests WHERE id = p_checkin_request FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pool check-in request not found'; END IF;
    IF request.completed_at IS NOT NULL THEN
      RAISE EXCEPTION 'Payment has already been recorded for this check-in' USING ERRCODE = '22023';
    END IF;
    guest := request.guest_name;
  END IF;
  IF guest IS NULL OR char_length(guest) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Enter the guest name' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.pool_visits (guest_name, pass_type, amount, payment_method, notes, checkin_request_id)
  VALUES (guest, p_pass_type, p_amount, p_payment_method, p_notes, p_checkin_request)
  RETURNING id INTO visit_id;

  IF p_checkin_request IS NOT NULL THEN
    UPDATE public.pool_checkin_requests SET completed_at = now() WHERE id = p_checkin_request;
  END IF;
  RETURN visit_id;
END $$;

CREATE OR REPLACE FUNCTION public.src_pool_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can confirm pool payments' USING ERRCODE = '42501';
  END IF;
  IF NEW.amount > 0 AND NEW.payment_method IN ('Cash', 'Mobile Money', 'Card') THEN
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, business_date)
    VALUES ('pool', public.normalize_method(NEW.payment_method), NEW.amount, NEW.guest_name,
            'pool_visits', NEW.id::TEXT, auth.uid(), current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

REVOKE ALL ON FUNCTION public.request_pool_checkin(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.request_pool_checkin(TEXT) TO anon, authenticated;
REVOKE ALL ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.src_pool_payment() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime' AND NOT puballtables)
     AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime'
                     AND schemaname = 'public' AND tablename = 'pool_checkin_requests') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.pool_checkin_requests;
  END IF;
END $$;

COMMIT;

-- ---------------------------------------------------------------------- migrations/20261113_checkout_security.sql

-- Post settlement and close the stay as one database transaction.
BEGIN;

ALTER TABLE public.checkout_settlements
  ADD COLUMN IF NOT EXISTS stay_id UUID,
  ADD COLUMN IF NOT EXISTS reservation_id UUID,
  ADD COLUMN IF NOT EXISTS guest_id UUID,
  ADD COLUMN IF NOT EXISTS deposit_payment_id UUID REFERENCES public.payments(id),
  ADD COLUMN IF NOT EXISTS payment_reference TEXT,
  ADD COLUMN IF NOT EXISTS payment_approval_id UUID REFERENCES public.approval_requests(id);
CREATE UNIQUE INDEX IF NOT EXISTS checkout_deposit_once ON public.checkout_settlements (deposit_payment_id);
CREATE UNIQUE INDEX IF NOT EXISTS checkout_stay_once ON public.checkout_settlements (stay_id);
CREATE UNIQUE INDEX IF NOT EXISTS checkout_payment_approval_once ON public.checkout_settlements (payment_approval_id);
ALTER TABLE public.approval_requests DROP CONSTRAINT IF EXISTS approval_requests_kind_check;
ALTER TABLE public.approval_requests ADD CONSTRAINT approval_requests_kind_check CHECK (kind IN (
  'void', 'refund', 'discount', 'complimentary', 'cancellation', 'stock_adjustment', 'wastage', 'expense',
  'room_block', 'free_entry', 'price_override', 'late_checkout', 'other',
  'manual_journal', 'period_reopen', 'checkout_with_balance', 'checkout_payment', 'supplier_invoice', 'petty_cash'));

ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS folio_started_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS folio_stay_id UUID;
UPDATE public.guests SET folio_started_at = least(coalesce(check_in, created_at, now()), now()),
  folio_stay_id = coalesce(folio_stay_id, gen_random_uuid())
  WHERE status = 'Checked In' AND folio_stay_id IS NULL;

CREATE OR REPLACE FUNCTION public.guard_guest_folio_start() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    NEW.folio_started_at := OLD.folio_started_at;
    NEW.folio_stay_id := OLD.folio_stay_id;
    IF NEW.status = 'Checked In' AND OLD.status IS DISTINCT FROM 'Checked In' THEN
      NEW.folio_started_at := now();
      NEW.folio_stay_id := gen_random_uuid();
    END IF;
  ELSIF NEW.status = 'Checked In' THEN
    NEW.folio_started_at := least(coalesce(NEW.check_in, now()), now());
    NEW.folio_stay_id := gen_random_uuid();
  ELSE
    NEW.folio_started_at := NULL;
    NEW.folio_stay_id := NULL;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.guard_guest_folio_start() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS guard_guest_folio_start ON public.guests;
CREATE TRIGGER guard_guest_folio_start BEFORE INSERT OR UPDATE ON public.guests
  FOR EACH ROW EXECUTE FUNCTION public.guard_guest_folio_start();

CREATE OR REPLACE FUNCTION public.checkout_folio(p_room BIGINT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  room_row public.rooms%ROWTYPE;
  guest_row public.guests%ROWTYPE;
  reservation_row public.reservations%ROWTYPE;
  stay UUID; arrived TIMESTAMPTZ; nights INTEGER; deposit NUMERIC; deposit_payment UUID; charges JSONB; extras NUMERIC;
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
    'check_in_date', arrived, 'check_out_date', now(), 'nights', nights, 'room_rate', room_row.price,
    'room_total', round(nights * room_row.price, 2), 'extras', charges, 'extras_total', extras,
    'deposit_paid', coalesce(deposit, 0), 'deposit_payment_id', deposit_payment, 'can_confirm_payment', public.app_is_finance());
END $$;

CREATE OR REPLACE FUNCTION public.checkout_settlement_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.app_is_active_staff() OR NEW.stay_id IS NULL THEN
    RAISE EXCEPTION 'Use the authorized checkout operation' USING ERRCODE = '42501';
  END IF;
  NEW.settled_by := auth.uid();
  NEW.created_at := now();
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.settle_checkout(
  p_room BIGINT, p_stay UUID, p_late_fee NUMERIC DEFAULT 0, p_extras JSONB DEFAULT '[]'::JSONB,
  p_payment NUMERIC DEFAULT 0, p_method TEXT DEFAULT NULL, p_reference TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  folio JSONB; settlement public.checkout_settlements%ROWTYPE; stay_guest UUID; stay_reservation UUID;
  line_total NUMERIC; total NUMERIC; balance_due NUMERIC; method TEXT; payment_subject TEXT;
  payment_approval UUID; balance_approval UUID; prior_housekeeping TEXT;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501';
  END IF;
  SELECT housekeeping_status INTO prior_housekeeping FROM public.rooms WHERE id = p_room FOR UPDATE;
  SELECT * INTO settlement FROM public.checkout_settlements WHERE stay_id = p_stay AND room_id = p_room;
  IF FOUND THEN RETURN to_jsonb(settlement); END IF;
  folio := public.checkout_folio(p_room);
  IF (folio->>'stay_id')::UUID IS DISTINCT FROM p_stay THEN
    RAISE EXCEPTION 'The stay changed. Reopen the checkout folio.' USING ERRCODE = '22023';
  END IF;
  stay_guest := (folio->>'guest_id')::UUID;
  stay_reservation := (folio->>'reservation_id')::UUID;
  IF p_late_fee IS NULL OR p_late_fee NOT BETWEEN 0 AND 99999999.99
    OR p_payment IS NULL OR p_payment NOT BETWEEN 0 AND 99999999.99
    OR p_extras IS NULL OR jsonb_typeof(p_extras) <> 'array' THEN
    RAISE EXCEPTION 'Check the payment and additional charges' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_extras) e
    WHERE coalesce(e->>'description', '') = '' OR char_length(e->>'description') > 250
       OR jsonb_typeof(e->'amount') IS DISTINCT FROM 'number' OR (e->>'amount')::NUMERIC NOT BETWEEN 0.01 AND 99999999.99
       OR round((e->>'amount')::NUMERIC, 2) <> (e->>'amount')::NUMERIC) THEN
    RAISE EXCEPTION 'Each additional charge needs a description and a positive amount' USING ERRCODE = '22023';
  END IF;
  p_late_fee := round(p_late_fee, 2);
  p_payment := round(p_payment, 2);
  SELECT (folio->>'extras_total')::NUMERIC + coalesce(sum((e->>'amount')::NUMERIC), 0)
    INTO line_total FROM jsonb_array_elements(p_extras) e;
  total := (folio->>'room_total')::NUMERIC + line_total + p_late_fee;
  balance_due := total - (folio->>'deposit_paid')::NUMERIC - p_payment;
  IF p_payment > greatest(total - (folio->>'deposit_paid')::NUMERIC, 0) THEN
    RAISE EXCEPTION 'Payment exceeds the outstanding balance' USING ERRCODE = '22023';
  END IF;

  IF p_payment > 0 THEN
    method := CASE lower(btrim(p_method)) WHEN 'cash' THEN 'cash' WHEN 'mobile money' THEN 'mobile_money'
      WHEN 'card' THEN 'card' WHEN 'bank transfer' THEN 'bank' END;
    p_reference := nullif(btrim(p_reference), '');
    IF method IS NULL OR (method <> 'cash' AND p_reference IS NULL) OR char_length(p_reference) > 100 THEN
      RAISE EXCEPTION 'Select a payment method and enter the provider reference for noncash payments' USING ERRCODE = '22023';
    END IF;
    payment_subject := 'checkout_payment:' || method || ':' || coalesce(p_reference, '');
    IF NOT public.app_is_finance() THEN
      SELECT id INTO payment_approval FROM public.approval_requests
       WHERE kind = 'checkout_payment' AND subject_table = payment_subject AND subject_id = p_stay::TEXT
         AND amount = p_payment AND status = 'approved' AND decided_by IS DISTINCT FROM requested_by AND decided_by IS NOT NULL
       ORDER BY decided_at DESC LIMIT 1;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Checkout payment requires manager confirmation' USING ERRCODE = '42501', DETAIL = 'checkout_payment';
      END IF;
    END IF;
  END IF;
  IF balance_due > 0 THEN
    SELECT id INTO balance_approval FROM public.approval_requests
     WHERE kind = 'checkout_with_balance' AND subject_table = 'checkout_stays' AND subject_id = p_stay::TEXT
       AND amount = balance_due AND status = 'approved' AND decided_by IS DISTINCT FROM requested_by AND decided_by IS NOT NULL
     ORDER BY decided_at DESC LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'The outstanding balance requires manager approval' USING ERRCODE = '42501', DETAIL = 'checkout_with_balance';
    END IF;
  END IF;

  INSERT INTO public.checkout_settlements (room_id, stay_id, reservation_id, guest_id, guest_name, check_in_date, check_out_date, nights, room_rate,
    room_total, late_checkout_fee, extras, extras_total, deposit_paid, payment_received, payment_method,
    total_due, balance, approval_id, payment_approval_id, payment_reference, deposit_payment_id)
  VALUES (p_room, p_stay, stay_reservation, stay_guest, folio->>'guest_name', (folio->>'check_in_date')::TIMESTAMPTZ, now(),
    (folio->>'nights')::INTEGER, (folio->>'room_rate')::NUMERIC, (folio->>'room_total')::NUMERIC, p_late_fee,
    (folio->'extras') || (SELECT coalesce(jsonb_agg(jsonb_build_object('description', e->>'description',
      'amount', (e->>'amount')::NUMERIC, 'source', 'manual')), '[]'::JSONB) FROM jsonb_array_elements(p_extras) e),
    line_total, (folio->>'deposit_paid')::NUMERIC, p_payment, method, total, balance_due, balance_approval, payment_approval, p_reference, (folio->>'deposit_payment_id')::UUID)
  RETURNING * INTO settlement;

  UPDATE public.restaurant_orders SET payment_status = 'paid', payment_method = 'Room folio', updated_at = now()
    WHERE id IN (SELECT (e->>'source_id')::UUID FROM jsonb_array_elements(folio->'extras') e WHERE e->>'source' = 'restaurant');
  UPDATE public.rooms SET status = 'Available', guest = NULL, housekeeping_status = 'Dirty', updated_at = now() WHERE id = p_room;
  INSERT INTO public.housekeeping_log (room_id, from_status, to_status, note, changed_by)
    VALUES (p_room, prior_housekeeping, 'Dirty', 'Guest checked out', auth.uid());
  UPDATE public.reservations SET status = 'Checked Out', updated_at = now() WHERE id = stay_reservation;
  UPDATE public.guests SET status = 'Checked Out', check_out = now(), updated_at = now() WHERE id = stay_guest;

  RETURN to_jsonb(settlement);
END $$;

CREATE OR REPLACE FUNCTION public.checkout_gate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE stay UUID; room_key BIGINT;
BEGIN
  IF TG_TABLE_NAME = 'rooms' THEN
    IF OLD.status IS DISTINCT FROM 'Occupied' OR NEW.status = 'Occupied' THEN RETURN NEW; END IF;
    room_key := OLD.id;
    SELECT g.folio_stay_id INTO stay FROM public.guests g WHERE g.room = room_key::TEXT AND g.status = 'Checked In'
      ORDER BY created_at DESC, id LIMIT 1;
    IF stay IS NULL THEN
      SELECT r.id INTO stay FROM public.reservations r WHERE r.room_id = room_key AND r.status = 'Checked In'
        ORDER BY check_in_date DESC, id LIMIT 1;
    END IF;
  ELSIF TG_TABLE_NAME = 'reservations' THEN
    IF OLD.status IS DISTINCT FROM 'Checked In' OR NEW.status = 'Checked In' THEN RETURN NEW; END IF;
    room_key := OLD.room_id;
    SELECT g.folio_stay_id INTO stay FROM public.guests g WHERE g.room = room_key::TEXT AND g.status = 'Checked In'
      ORDER BY created_at DESC, id LIMIT 1;
    stay := coalesce(stay, OLD.id);
  ELSE
    IF OLD.status IS DISTINCT FROM 'Checked In' OR NEW.status = 'Checked In' OR OLD.room !~ '^[0-9]+$' THEN RETURN NEW; END IF;
    room_key := OLD.room::BIGINT;
    stay := OLD.folio_stay_id;
  END IF;
  IF stay IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements s WHERE s.stay_id = stay AND s.room_id = room_key) THEN
    RAISE EXCEPTION 'Use the checkout folio to settle the current stay first' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
-- Keep established front-desk guest writes available only to active staff.
-- The earlier anonymous cleanup removed PUBLIC-scoped guest write policies.
GRANT SELECT, INSERT, UPDATE, DELETE ON public.guests TO authenticated;
DROP POLICY IF EXISTS hms_guest_insert ON public.guests;
CREATE POLICY hms_guest_insert ON public.guests FOR INSERT TO authenticated
  WITH CHECK (public.app_is_active_staff());
DROP POLICY IF EXISTS hms_guest_update ON public.guests;
CREATE POLICY hms_guest_update ON public.guests FOR UPDATE TO authenticated
  USING (public.app_is_active_staff()) WITH CHECK (public.app_is_active_staff());
DROP POLICY IF EXISTS hms_guest_delete ON public.guests;
CREATE POLICY hms_guest_delete ON public.guests FOR DELETE TO authenticated
  USING (public.app_is_manager() AND status IS DISTINCT FROM 'Checked In');

DROP TRIGGER IF EXISTS guests_checkout_gate ON public.guests;
CREATE TRIGGER guests_checkout_gate BEFORE UPDATE OF status ON public.guests FOR EACH ROW EXECUTE FUNCTION public.checkout_gate();

REVOKE INSERT, UPDATE, DELETE ON public.checkout_settlements FROM PUBLIC, anon, authenticated;
DROP FUNCTION IF EXISTS public.room_is_settled(BIGINT);
REVOKE ALL ON FUNCTION public.checkout_folio(BIGINT), public.settle_checkout(BIGINT, UUID, NUMERIC, JSONB, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.checkout_folio(BIGINT), public.settle_checkout(BIGINT, UUID, NUMERIC, JSONB, NUMERIC, TEXT, TEXT) TO authenticated;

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
    INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, post_ledger, business_date)
    VALUES ('rooms', m, NEW.payment_received, NEW.payment_reference, NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, COALESCE(NEW.settled_by, auth.uid()), false, current_date);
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

COMMIT;

-- ---------------------------------------------------------------------- migrations/20261114_sms_security.sql
BEGIN;

CREATE TABLE IF NOT EXISTS public.lifecycle_sms_events (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source TEXT NOT NULL CHECK (source IN ('reservation', 'guest')),
  source_id UUID NOT NULL,
  event TEXT NOT NULL,
  actor_id UUID NOT NULL,
  phone TEXT NOT NULL,
  template_data JSONB NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  claimed_at TIMESTAMPTZ
);

ALTER TABLE public.lifecycle_sms_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.lifecycle_sms_events FROM PUBLIC, anon, authenticated;
CREATE INDEX IF NOT EXISTS lifecycle_sms_events_lookup
  ON public.lifecycle_sms_events (source, source_id, event, id DESC);

CREATE OR REPLACE FUNCTION public.record_lifecycle_sms()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  event_name TEXT;
  actor UUID := auth.uid();
  recipient TEXT;
  message_data JSONB;
  source_name TEXT;
  room_number TEXT;
BEGIN
  IF actor IS NULL OR NOT public.app_notification_scope(
    'manage_reservations', ARRAY['frontdesk']
  ) THEN
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'reservations' THEN
    source_name := 'reservation';
    IF TG_OP = 'INSERT' THEN
      event_name := CASE NEW.status
        WHEN 'Reserved' THEN 'reservation_created'
        WHEN 'Confirmed' THEN 'reservation_created'
        WHEN 'Checked In' THEN 'checked_in'
      END;
    ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
      event_name := CASE
        WHEN OLD.status IN ('Reserved', 'Confirmed') AND NEW.status = 'Checked In' THEN 'checked_in'
        WHEN OLD.status = 'Checked In' AND NEW.status = 'Checked Out' THEN 'checked_out'
        WHEN OLD.status IN ('Reserved', 'Confirmed') AND NEW.status = 'Cancelled' THEN 'reservation_cancelled'
        WHEN OLD.status IN ('Reserved', 'Confirmed') AND NEW.status = 'No-Show' THEN 'no_show'
      END;
    ELSIF NEW.status IN ('Reserved', 'Confirmed', 'Checked In')
      AND (NEW.room_number, NEW.check_in_date, NEW.check_out_date, NEW.room_price)
        IS DISTINCT FROM (OLD.room_number, OLD.check_in_date, OLD.check_out_date, OLD.room_price)
    THEN
      event_name := 'reservation_updated';
    END IF;

    recipient := NEW.guest_phone;
    message_data := jsonb_build_object(
      'guestName', NEW.guest_name, 'roomNumber', NEW.room_number,
      'checkInDate', NEW.check_in_date, 'checkOutDate', NEW.check_out_date,
      'roomRate', NEW.room_price, 'fee', NEW.cancellation_fee
    );
  ELSE
    source_name := 'guest';
    IF TG_OP = 'INSERT' THEN
      IF NEW.status = 'Checked In' THEN
        event_name := 'checked_in';
      END IF;
    ELSIF OLD.status = 'Checked In' AND NEW.status = 'Checked Out' THEN
      event_name := 'checked_out';
    END IF;

    recipient := NEW.phone;
    SELECT room.room_number::text INTO room_number
      FROM public.rooms AS room WHERE room.id::text = NEW.room LIMIT 1;
    message_data := jsonb_build_object(
      'guestName', NEW.name, 'roomNumber', coalesce(room_number, NEW.room),
      'checkInDate', NEW.check_in, 'checkOutDate', NEW.check_out
    );
  END IF;

  IF event_name IS NOT NULL AND nullif(btrim(recipient), '') IS NOT NULL THEN
    INSERT INTO public.lifecycle_sms_events (source, source_id, event, actor_id, phone, template_data)
    VALUES (source_name, NEW.id, event_name, actor, recipient, message_data);
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS record_reservation_lifecycle_sms ON public.reservations;
CREATE TRIGGER record_reservation_lifecycle_sms
  AFTER INSERT OR UPDATE ON public.reservations
  FOR EACH ROW EXECUTE FUNCTION public.record_lifecycle_sms();

DROP TRIGGER IF EXISTS record_guest_lifecycle_sms ON public.guests;
CREATE TRIGGER record_guest_lifecycle_sms
  AFTER INSERT OR UPDATE ON public.guests
  FOR EACH ROW EXECUTE FUNCTION public.record_lifecycle_sms();

CREATE OR REPLACE FUNCTION public.claim_lifecycle_sms(
  requested_source TEXT, requested_id UUID, requested_event TEXT, requesting_user UUID
)
RETURNS TABLE (phone TEXT, template_data JSONB)
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  UPDATE public.lifecycle_sms_events AS pending
  SET claimed_at = clock_timestamp()
  WHERE pending.id = (
    SELECT latest.id
    FROM public.lifecycle_sms_events AS latest
    WHERE latest.source = requested_source AND latest.source_id = requested_id
      AND latest.event = requested_event
    ORDER BY latest.id DESC
    LIMIT 1
  )
    AND pending.actor_id = requesting_user
    AND pending.claimed_at IS NULL
    AND pending.created_at >= now() - interval '12 hours'
  RETURNING pending.phone, pending.template_data;
$$;

REVOKE ALL ON FUNCTION public.record_lifecycle_sms(), public.claim_lifecycle_sms(TEXT, UUID, TEXT, UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_lifecycle_sms(TEXT, UUID, TEXT, UUID) TO service_role;

COMMIT;
