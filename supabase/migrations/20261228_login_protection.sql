-- Brute-force and dictionary-attack protection for sign-in.
--  * login_attempts records every sign-in try per email address (never the password).
--  * Repeated failures lock that email out for longer and longer: 5 failures = 5 minutes,
--    8 = 30 minutes, 12 = 24 hours. A successful sign-in clears the count.
--  * The lock applies to any email, real or not, so it cannot be used to find out who has an account.
--  * Only the server (service role) and Supabase Auth can use these functions; browsers cannot.
CREATE TABLE IF NOT EXISTS public.login_attempts (
  id         BIGSERIAL PRIMARY KEY,
  identity   TEXT NOT NULL,
  ip         TEXT,
  succeeded  BOOLEAN NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS login_attempts_identity_idx ON public.login_attempts (identity, created_at DESC);
ALTER TABLE public.login_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.login_attempts FROM PUBLIC;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN REVOKE ALL ON public.login_attempts FROM anon; END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN REVOKE ALL ON public.login_attempts FROM authenticated; END IF;
END $$;

-- Seconds this email must still wait (0 = free to try).
CREATE OR REPLACE FUNCTION public.login_lock_remaining(p_identity TEXT) RETURNS INTEGER
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE ident TEXT := lower(btrim(COALESCE(p_identity, ''))); since TIMESTAMPTZ; n INTEGER; last_fail TIMESTAMPTZ; wait_s INTEGER;
BEGIN
  SELECT COALESCE(max(created_at), now() - interval '1 day') INTO since
    FROM public.login_attempts WHERE identity = ident AND succeeded AND created_at > now() - interval '1 day';
  SELECT count(*), max(created_at) INTO n, last_fail
    FROM public.login_attempts WHERE identity = ident AND NOT succeeded AND created_at > since;
  wait_s := CASE WHEN n >= 12 THEN 86400 WHEN n >= 8 THEN 1800 WHEN n >= 5 THEN 300 ELSE 0 END;
  IF wait_s = 0 THEN RETURN 0; END IF;
  RETURN GREATEST(0, CEIL(wait_s - EXTRACT(EPOCH FROM (now() - last_fail)))::INTEGER);
END $$;

CREATE OR REPLACE FUNCTION public.login_record(p_identity TEXT, p_ip TEXT, p_ok BOOLEAN) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE ident TEXT := lower(btrim(COALESCE(p_identity, '')));
BEGIN
  IF ident = '' THEN RETURN; END IF;
  INSERT INTO public.login_attempts (identity, ip, succeeded) VALUES (left(ident, 254), left(p_ip, 64), COALESCE(p_ok, false));
  IF random() < 0.02 THEN DELETE FROM public.login_attempts WHERE created_at < now() - interval '30 days'; END IF;
END $$;

-- Supabase Auth "Password verification attempt" hook: protects sign-ins that skip our own login route.
CREATE OR REPLACE FUNCTION public.hook_password_verification_attempt(event JSONB) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth AS $$
DECLARE em TEXT; wait_s INTEGER;
BEGIN
  SELECT lower(email) INTO em FROM auth.users WHERE id = NULLIF(event->>'user_id', '')::UUID;
  IF em IS NULL THEN RETURN jsonb_build_object('decision', 'continue'); END IF;
  wait_s := public.login_lock_remaining(em);
  IF wait_s > 0 THEN
    RETURN jsonb_build_object('decision', 'reject', 'message', 'Too many failed attempts. Try again in ' || CEIL(wait_s / 60.0)::INT || ' minute(s).');
  END IF;
  PERFORM public.login_record(em, NULL, COALESCE((event->>'valid')::BOOLEAN, false));
  RETURN jsonb_build_object('decision', 'continue');
END $$;

REVOKE ALL ON FUNCTION public.login_lock_remaining(TEXT), public.login_record(TEXT, TEXT, BOOLEAN), public.hook_password_verification_attempt(JSONB) FROM PUBLIC;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN REVOKE ALL ON FUNCTION public.login_lock_remaining(TEXT), public.login_record(TEXT, TEXT, BOOLEAN), public.hook_password_verification_attempt(JSONB) FROM anon; END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN REVOKE ALL ON FUNCTION public.login_lock_remaining(TEXT), public.login_record(TEXT, TEXT, BOOLEAN), public.hook_password_verification_attempt(JSONB) FROM authenticated; END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    GRANT EXECUTE ON FUNCTION public.login_lock_remaining(TEXT), public.login_record(TEXT, TEXT, BOOLEAN) TO service_role;
    GRANT ALL ON public.login_attempts TO service_role; GRANT USAGE ON SEQUENCE public.login_attempts_id_seq TO service_role;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'supabase_auth_admin') THEN
    GRANT EXECUTE ON FUNCTION public.hook_password_verification_attempt(JSONB), public.login_lock_remaining(TEXT), public.login_record(TEXT, TEXT, BOOLEAN) TO supabase_auth_admin;
    GRANT ALL ON public.login_attempts TO supabase_auth_admin; GRANT USAGE ON SEQUENCE public.login_attempts_id_seq TO supabase_auth_admin;
  END IF;
END $$;
