-- Accountants may edit billing invoices (save_stay_invoice, cancel_stay_invoice), whatever their department is set to.
-- Admins and managers already could (app_is_manager). Everything else in app_notification_scope is unchanged.
CREATE OR REPLACE FUNCTION public.app_notification_scope(permission_name text, departments text[])
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT public.app_is_active_staff() AND (
    public.app_is_manager()
    OR (public.app_role() = 'accountant' AND departments && ARRAY['finance', 'accounting'])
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
