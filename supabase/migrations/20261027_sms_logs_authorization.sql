-- 20261022_authorization.sql skips tables that do not exist yet, and sms_logs is created later
-- (20261023_bulk_sms.sql), so its audit-log protection never got applied, and the RLS + base
-- policies from the original sms_logs_migration.sql were never part of the migrations either.
-- Staff may read and insert (their own) SMS log rows; only managers/admins may change or delete them.
ALTER TABLE public.sms_logs ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS sms_logs_created_at_idx ON public.sms_logs (created_at DESC);
CREATE INDEX IF NOT EXISTS sms_logs_provider_id_idx ON public.sms_logs (provider_message_id);

DROP POLICY IF EXISTS "Authenticated can read sms logs" ON public.sms_logs;
CREATE POLICY "Authenticated can read sms logs" ON public.sms_logs
  FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Authenticated can insert sms logs" ON public.sms_logs;
CREATE POLICY "Authenticated can insert sms logs" ON public.sms_logs
  FOR INSERT TO authenticated WITH CHECK (sent_by = auth.uid());

DROP POLICY IF EXISTS "Authenticated can update sms logs" ON public.sms_logs;
CREATE POLICY "Authenticated can update sms logs" ON public.sms_logs
  FOR UPDATE TO authenticated USING (true) WITH CHECK (true);

GRANT SELECT, INSERT, UPDATE ON public.sms_logs TO authenticated;

DROP POLICY IF EXISTS "authz_update_manager" ON public.sms_logs;
CREATE POLICY "authz_update_manager" ON public.sms_logs AS RESTRICTIVE
  FOR UPDATE USING (public.app_is_manager());

DROP POLICY IF EXISTS "authz_delete_manager" ON public.sms_logs;
CREATE POLICY "authz_delete_manager" ON public.sms_logs AS RESTRICTIVE
  FOR DELETE USING (public.app_is_manager());
