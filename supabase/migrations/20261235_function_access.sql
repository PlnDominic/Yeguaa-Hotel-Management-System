-- Set EXECUTE permissions on SECURITY DEFINER functions explicitly instead of relying on the defaults.
-- Signed-out callers (anon) keep only the public pool check-in request and the role helpers that row level
-- security policies call. Signed-in staff, the service role and the auth hook keep what they could already run.
-- Safe to re-run.

DO $$
DECLARE
  fn record;
  role_name text;
  keep text[];
BEGIN
  FOR fn IN
    SELECT p.oid, p.oid::regprocedure::text AS signature
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prokind = 'f'
      AND p.prosecdef
      AND p.prorettype <> 'pg_catalog.trigger'::regtype
      AND p.proname NOT IN (
        'request_pool_checkin',
        'app_default_allows', 'app_dept_key', 'app_has_live_staff_session', 'app_is_active_staff', 'app_is_admin',
        'app_is_housekeeping_authority', 'app_is_hr', 'app_is_kitchen_staff', 'app_is_manager',
        'app_is_provisioned_staff', 'app_page_allows', 'app_role')
      AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_depend AS d WHERE d.objid = p.oid AND d.deptype = 'e')
  LOOP
    -- Remember who can run it now: some of them only through the PUBLIC grant removed below.
    keep := ARRAY[]::text[];
    FOREACH role_name IN ARRAY ARRAY['authenticated', 'service_role', 'supabase_auth_admin'] LOOP
      IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = role_name)
         AND has_function_privilege(role_name, fn.oid, 'EXECUTE') THEN
        keep := keep || role_name;
      END IF;
    END LOOP;

    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', fn.signature);
    FOREACH role_name IN ARRAY keep LOOP
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO %I', fn.signature, role_name);
    END LOOP;
  END LOOP;
END $$;
