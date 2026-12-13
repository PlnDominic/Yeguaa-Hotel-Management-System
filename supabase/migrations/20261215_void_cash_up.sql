-- Voiding a duplicate cash-up. Cash-ups can never be deleted or edited (the ledger depends on them), so an admin voids one
-- with a reason instead. The void:
--   * reverses the cash over/short entry the cash-up posted (a reversal journal; the original stays in the books),
--   * takes the cash-up out of variance reports and alerts,
--   * stops it counting as the point from which the cashier's next cash-up starts.
-- The cash-up row itself stays, shown as voided, so there is a full trail.
CREATE TABLE IF NOT EXISTS public.cash_up_voids (
  cash_up_id UUID PRIMARY KEY REFERENCES public.cash_ups(id),
  reason     TEXT NOT NULL CHECK (length(btrim(reason)) >= 3),
  voided_by  UUID NOT NULL DEFAULT auth.uid(),
  voided_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.cash_up_voids ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS cash_up_voids_select ON public.cash_up_voids;
CREATE POLICY cash_up_voids_select ON public.cash_up_voids FOR SELECT TO authenticated USING (true);
REVOKE ALL ON public.cash_up_voids FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.cash_up_voids TO authenticated;   -- rows arrive only through void_cash_up()
DROP TRIGGER IF EXISTS cash_up_voids_immutable ON public.cash_up_voids;
CREATE TRIGGER cash_up_voids_immutable BEFORE UPDATE OR DELETE ON public.cash_up_voids FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

-- The cash-ups that still count.
CREATE OR REPLACE VIEW public.cash_ups_live WITH (security_invoker = true) AS
  SELECT c.* FROM public.cash_ups c WHERE NOT EXISTS (SELECT 1 FROM public.cash_up_voids v WHERE v.cash_up_id = c.id);
GRANT SELECT ON public.cash_ups_live TO authenticated;

-- Point every existing report, alert and the next-cash-up calculation at the live cash-ups.
DO $$
DECLARE f RECORD; def TEXT;
BEGIN
  FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'public' AND p.prokind = 'f' AND pg_get_functiondef(p.oid) ~ 'FROM public\.cash_ups\y'
  LOOP
    def := replace(pg_get_functiondef(f.oid), 'FROM public.cash_ups', 'FROM public.cash_ups_live');
    EXECUTE def;
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public.void_cash_up(p_id UUID, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c public.cash_ups; j public.gl_journals; rj UUID; ln RECORD; lines JSONB := '[]'::jsonb;
BEGIN
  IF NOT public.app_is_admin() THEN RAISE EXCEPTION 'Only an administrator can void a cash-up' USING ERRCODE = '42501'; END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 3 THEN RAISE EXCEPTION 'Give a reason' USING ERRCODE = '22023'; END IF;
  SELECT * INTO c FROM public.cash_ups WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cash-up not found' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.cash_up_voids WHERE cash_up_id = p_id) THEN RAISE EXCEPTION 'This cash-up is already voided' USING ERRCODE = '22023'; END IF;

  INSERT INTO public.cash_up_voids (cash_up_id, reason) VALUES (p_id, btrim(p_reason));

  SELECT * INTO j FROM public.gl_journals WHERE source_table = 'cash_ups' AND source_id = p_id::TEXT AND kind = 'auto' AND source_event = 'post';
  IF FOUND THEN
    FOR ln IN SELECT a.code, l.debit, l.credit FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = j.id LOOP
      lines := lines || jsonb_build_array(jsonb_build_object('code', ln.code, 'debit', ln.credit, 'credit', ln.debit));
    END LOOP;
    rj := public.gl_post(current_date, format('Void of cash-up (%s, %s): %s', c.department, c.business_date, btrim(p_reason)),
                         'cash_ups', p_id::TEXT, lines, 'void', 'reversal', btrim(p_reason), NULL, j.id);
  END IF;
  RETURN jsonb_build_object('voided', p_id, 'reversal_journal', rj);
END $$;
REVOKE ALL ON FUNCTION public.void_cash_up(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.void_cash_up(UUID, TEXT) TO authenticated;
