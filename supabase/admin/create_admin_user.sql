-- ======================================================================
-- CREATE ADMIN: yeguaainternationalhotel@gmail.com  (run AFTER all migrations)
-- ======================================================================
-- 1. Supabase Dashboard -> Authentication -> Users -> Add user -> Create new user
--      Email:             yeguaainternationalhotel@gmail.com
--      Password:          <choose a strong one, 10+ chars, upper+lower+number>
--      Auto Confirm User: YES
-- 2. Paste this whole script into the SQL Editor and run it.
-- It is safe to re-run.
-- ======================================================================

DO $$
DECLARE
  admin_email CONSTANT TEXT := 'yeguaainternationalhotel@gmail.com';
  admin_id UUID;
BEGIN
  SELECT id INTO admin_id FROM auth.users WHERE lower(email) = lower(admin_email);
  IF admin_id IS NULL THEN
    RAISE EXCEPTION 'Auth user % not found. Create it first in Authentication > Users (step 1).', admin_email;
  END IF;

  INSERT INTO public.user_profiles (user_id, full_name, position, department, role)
  VALUES (admin_id, 'Yeguaa Administrator', 'System Administrator', 'Management', 'admin')
  ON CONFLICT (user_id) DO UPDATE
    SET role = 'admin', department = 'Management', position = 'System Administrator', updated_at = NOW();

  -- Give the admin every permission defined in the system.
  INSERT INTO public.user_permissions (user_id, permission_id)
  SELECT admin_id, p.id FROM public.permissions p
  ON CONFLICT (user_id, permission_id) DO NOTHING;

  RAISE NOTICE 'Admin ready: % (%)', admin_email, admin_id;
END $$;

-- Verify
SELECT u.email, up.role, up.department,
       (SELECT count(*) FROM public.user_permissions x WHERE x.user_id = u.id) AS permissions
FROM auth.users u JOIN public.user_profiles up ON up.user_id = u.id
WHERE lower(u.email) = lower('yeguaainternationalhotel@gmail.com');
