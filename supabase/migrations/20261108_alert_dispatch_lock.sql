-- One alert run at a time: the daily cron and a manager's "Send alerts now" must not both send the same flags.
CREATE TABLE IF NOT EXISTS public.alert_dispatch_lock (
  id           INT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  locked_until TIMESTAMPTZ NOT NULL DEFAULT '-infinity'
);
INSERT INTO public.alert_dispatch_lock (id) VALUES (1) ON CONFLICT DO NOTHING;
ALTER TABLE public.alert_dispatch_lock ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.alert_dispatch_lock FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.claim_alert_dispatch(p_seconds INT DEFAULT 300)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.alert_dispatch_lock SET locked_until = now() + make_interval(secs => p_seconds)
   WHERE id = 1 AND locked_until < now();
  RETURN FOUND;
END $$;

CREATE OR REPLACE FUNCTION public.release_alert_dispatch()
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  UPDATE public.alert_dispatch_lock SET locked_until = '-infinity' WHERE id = 1;
$$;

REVOKE ALL ON FUNCTION public.claim_alert_dispatch(INT), public.release_alert_dispatch() FROM PUBLIC, anon, authenticated;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    GRANT EXECUTE ON FUNCTION public.claim_alert_dispatch(INT), public.release_alert_dispatch() TO service_role;
  END IF;
END $$;
