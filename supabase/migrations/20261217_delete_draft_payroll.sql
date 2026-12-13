-- Deleting a payroll run that was prepared by mistake (wrong month, duplicate attempt). Only a DRAFT can go: nothing is posted to
-- the ledger until a run is approved, so removing a draft changes no accounts. Submitted, approved and paid runs are untouched.
-- A copy of the run and its lines is kept, with the reason and who did it.
CREATE TABLE IF NOT EXISTS public.payroll_run_deletions (
  run_id UUID PRIMARY KEY, month DATE NOT NULL, run JSONB NOT NULL, lines JSONB NOT NULL, reason TEXT NOT NULL CHECK (length(btrim(reason)) >= 3),
  deleted_by UUID DEFAULT auth.uid(), deleted_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.payroll_run_deletions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS payroll_run_deletions_read ON public.payroll_run_deletions;
CREATE POLICY payroll_run_deletions_read ON public.payroll_run_deletions FOR SELECT TO authenticated USING (public.app_is_hr());
REVOKE ALL ON public.payroll_run_deletions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.payroll_run_deletions TO authenticated;
DROP TRIGGER IF EXISTS payroll_run_deletions_immutable ON public.payroll_run_deletions;
CREATE TRIGGER payroll_run_deletions_immutable BEFORE UPDATE OR DELETE ON public.payroll_run_deletions FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.payroll_delete_draft(p_run UUID, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.payroll_runs; lines JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    IF session_user NOT IN ('postgres', 'supabase_admin') THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  ELSIF NOT public.app_is_hr() THEN
    RAISE EXCEPTION 'Only HR or a manager can delete a draft payroll' USING ERRCODE = '42501';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 3 THEN RAISE EXCEPTION 'Give a reason' USING ERRCODE = '22023'; END IF;
  SELECT * INTO r FROM public.payroll_runs WHERE id = p_run FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payroll run not found' USING ERRCODE = '22023'; END IF;
  IF r.status <> 'draft' THEN RAISE EXCEPTION 'Only a draft payroll can be deleted (this one is %)', r.status USING ERRCODE = '22023'; END IF;
  SELECT COALESCE(jsonb_agg(to_jsonb(l)), '[]'::jsonb) INTO lines FROM public.payroll_lines l WHERE l.run_id = p_run;
  INSERT INTO public.payroll_run_deletions (run_id, month, run, lines, reason) VALUES (p_run, r.month, to_jsonb(r), lines, btrim(p_reason));
  PERFORM set_config('app.payroll_fn', '1', true);
  DELETE FROM public.payroll_runs WHERE id = p_run;     -- its lines go with it
  PERFORM set_config('app.payroll_fn', '', true);
  RETURN jsonb_build_object('deleted', p_run, 'month', r.month);
END $$;
REVOKE ALL ON FUNCTION public.payroll_delete_draft(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.payroll_delete_draft(UUID, TEXT) TO authenticated;
