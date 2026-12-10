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
