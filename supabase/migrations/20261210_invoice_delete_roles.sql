-- Admins, managers and accountants may delete billing invoices (and their lines).
-- The earlier rule (20261022) allowed only admin and manager; accountants were refused by the database.
-- Invoices that already have payments or a check-out settlement still cannot be deleted on their own
-- (invoice_stay_guard, 20261119): they are part of the money trail.
CREATE OR REPLACE FUNCTION public.app_is_finance()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator', 'manager', 'accountant'), false);
$$;
REVOKE ALL ON FUNCTION public.app_is_finance() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.app_is_finance() TO authenticated;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['invoices', 'invoice_items'] LOOP
    IF to_regclass('public.' || t) IS NULL THEN CONTINUE; END IF;
    EXECUTE format('DROP POLICY IF EXISTS authz_delete_manager ON public.%I', t);
    EXECUTE format('DROP POLICY IF EXISTS authz_delete_finance ON public.%I', t);
    EXECUTE format('CREATE POLICY authz_delete_finance ON public.%I AS RESTRICTIVE FOR DELETE USING (public.app_is_finance())', t);
  END LOOP;
END $$;
