-- The admin policies on user_profiles queried user_profiles from inside its own policy,
-- which Postgres rejects ("infinite recursion detected in policy"), breaking profile
-- reads/updates for every signed-in user. Use the SECURITY DEFINER helper from
-- 20261022_authorization.sql instead (it reads the table without re-entering RLS).
DROP POLICY IF EXISTS "Admins can view all profiles" ON public.user_profiles;
CREATE POLICY "Admins can view all profiles" ON public.user_profiles
  FOR SELECT USING (public.app_is_admin());

DROP POLICY IF EXISTS "Admins can insert profiles" ON public.user_profiles;
CREATE POLICY "Admins can insert profiles" ON public.user_profiles
  FOR INSERT WITH CHECK (public.app_is_admin() OR auth.uid() = user_id);

DROP POLICY IF EXISTS "Admins can update any profile" ON public.user_profiles;
CREATE POLICY "Admins can update any profile" ON public.user_profiles
  FOR UPDATE USING (public.app_is_admin());
