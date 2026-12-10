-- Run against a throwaway database with all migrations applied.
BEGIN;

INSERT INTO auth.users (id, email, encrypted_password) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'staff@identity.test', 'staff-fixture'),
  ('00000000-0000-0000-0000-0000000000a2', 'manager@identity.test', 'manager-fixture'),
  ('00000000-0000-0000-0000-0000000000a3', 'applicant@identity.test', 'applicant-fixture'),
  ('00000000-0000-0000-0000-0000000000a4', 'temporary@identity.test', 'temporary-fixture');

INSERT INTO auth.sessions (id, user_id)
SELECT id, id FROM auth.users WHERE email LIKE '%@identity.test';

INSERT INTO public.user_profiles (user_id, role, password_change_required) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'staff', false),
  ('00000000-0000-0000-0000-0000000000a2', 'manager', false),
  ('00000000-0000-0000-0000-0000000000a4', 'staff', true);

INSERT INTO public.rooms (id, room_number, type, price, capacity) VALUES (9099, 9099, 'Standard', 100, 2);

CREATE FUNCTION pg_temp.staff_claim(p_id UUID) RETURNS VOID LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', jsonb_build_object('sub', p_id, 'role', 'authenticated', 'session_id', p_id)::TEXT, true);
$$;

SET LOCAL ROLE anon;
INSERT INTO public.access_requests (full_name, email, position, department)
VALUES ('Applicant', 'applicant@identity.test', 'Attendant', 'Front Desk');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_temp.staff_claim('00000000-0000-0000-0000-0000000000a3');
DO $$ BEGIN
  ASSERT NOT public.app_is_provisioned_staff(), 'An applicant is not provisioned staff';
  ASSERT NOT EXISTS (SELECT 1 FROM public.rooms WHERE id = 9099), 'An applicant cannot read rooms';
  BEGIN
    INSERT INTO public.user_profiles (user_id, full_name) VALUES (auth.uid(), 'Applicant');
    RAISE EXCEPTION 'An applicant cannot assign their own staff membership';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END $$;

SELECT pg_temp.staff_claim('00000000-0000-0000-0000-0000000000a1');
DO $$ BEGIN
  ASSERT public.app_is_active_staff(), 'A provisioned staff session may access hotel data';
  UPDATE public.rooms SET status = 'Occupied' WHERE id = 9099;
  ASSERT FOUND, 'Staff can change room status';
  BEGIN
    UPDATE public.rooms SET price = 125 WHERE id = 9099;
    RAISE EXCEPTION 'Staff cannot change room pricing';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END $$;

SELECT pg_temp.staff_claim('00000000-0000-0000-0000-0000000000a2');
DO $$ BEGIN
  UPDATE public.rooms SET price = 125 WHERE id = 9099;
  ASSERT FOUND, 'Managers can change room pricing';
  ASSERT EXISTS (SELECT 1 FROM public.access_requests WHERE email = 'applicant@identity.test'), 'Managers can review the request queue';
END $$;

SELECT pg_temp.staff_claim('00000000-0000-0000-0000-0000000000a4');
DO $$ BEGIN
  ASSERT public.app_is_provisioned_staff(), 'A temporary-password user has a profile';
  ASSERT NOT public.app_is_active_staff(), 'A temporary password blocks staff operations';
  ASSERT EXISTS (SELECT 1 FROM public.user_profiles WHERE user_id = auth.uid()), 'Password change page can read its own profile';
  UPDATE public.user_profiles SET password_change_required = false WHERE user_id = auth.uid();
  ASSERT NOT FOUND, 'Changing the profile cannot complete the password change';
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims', '{}', true);

-- Only a deliberate Auth credential update completes the password change.
UPDATE auth.users SET encrypted_password = 'rehash-fixture' WHERE email = 'temporary@identity.test';
DO $$ BEGIN
  ASSERT (SELECT password_change_required FROM public.user_profiles WHERE user_id = '00000000-0000-0000-0000-0000000000a4'), 'Sign-in rehash preserves the temporary password requirement';
END $$;

UPDATE auth.users SET encrypted_password = 'changed-fixture', recovery_token = '' WHERE email = 'temporary@identity.test';

SET LOCAL ROLE authenticated;
SELECT pg_temp.staff_claim('00000000-0000-0000-0000-0000000000a4');
DO $$ BEGIN
  ASSERT public.app_is_active_staff(), 'A successful Auth password change enables staff operations';
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims', '{}', true);

UPDATE auth.users SET encrypted_password = 'reset-fixture', recovery_token = '' WHERE email = 'temporary@identity.test';
UPDATE auth.users SET raw_app_meta_data = '{"hms_temporary_password_reset":"reset-fixture"}' WHERE email = 'temporary@identity.test';
SET CONSTRAINTS ALL IMMEDIATE;

DO $$ BEGIN
  ASSERT (SELECT password_change_required FROM public.user_profiles WHERE user_id = '00000000-0000-0000-0000-0000000000a4'), 'An administrator reset requires another password change';
END $$;

DELETE FROM auth.sessions WHERE user_id = '00000000-0000-0000-0000-0000000000a1';
SET LOCAL ROLE authenticated;
SELECT pg_temp.staff_claim('00000000-0000-0000-0000-0000000000a1');
DO $$ BEGIN
  ASSERT NOT public.app_is_active_staff(), 'Signing out invalidates staff data access';
  ASSERT NOT EXISTS (SELECT 1 FROM public.user_profiles WHERE user_id = auth.uid()), 'A signed-out session cannot read its staff profile';
END $$;

ROLLBACK;
