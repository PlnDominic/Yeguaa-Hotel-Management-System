-- Deposits on cancelled and no-show bookings.
-- An advance deposit (20261209) sits in 2200 Guest deposits until check-in applies it to the stay. When the booking is
-- cancelled or the guest does not turn up, nothing used to happen to it, so 2200 kept money for bookings that were gone.
-- Now each unapplied deposit of such a booking is settled once, by a manager or the accountant, in one of two ways:
--   * refunded   Dr 2200 Guest deposits, Cr the account it was paid into (cash / mobile money / bank / card).
--                Needs an approved 'refund' request for that deposit and amount (Control Centre > Approvals), decided by
--                someone other than the requester and other than the person paying the money out. Each approval pays once.
--   * forfeited  kept as a cancellation fee: Dr 2200, Cr 4050 Cancellation fees (net) and each tax component's payable
--                account. A kept deposit is taxed like room revenue (tax_split(..., 'rooms')), the same as it would have
--                been had the guest stayed, and follows the hotel's tax_departments setting.
-- A settled deposit is final: it cannot be settled again or applied at a later check-in, and its row cannot change.
-- The postings go through gl_post; ledger rows are never edited. Needs 20261209, 20261122, 20261113.
-- Safe to run more than once.

INSERT INTO public.gl_accounts (code, name, type, is_system) VALUES ('4050', 'Cancellation fees', 'revenue', true)
ON CONFLICT (code) DO NOTHING;

ALTER TABLE public.reservation_deposits
  ADD COLUMN IF NOT EXISTS outcome TEXT,
  ADD COLUMN IF NOT EXISTS settled_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS settled_by UUID,
  ADD COLUMN IF NOT EXISTS settle_reason TEXT,
  ADD COLUMN IF NOT EXISTS refund_approval_id UUID REFERENCES public.approval_requests(id),
  ADD COLUMN IF NOT EXISTS settle_journal_id UUID REFERENCES public.gl_journals(id);
ALTER TABLE public.reservation_deposits DROP CONSTRAINT IF EXISTS reservation_deposits_outcome_check;
ALTER TABLE public.reservation_deposits ADD CONSTRAINT reservation_deposits_outcome_check CHECK (
  (outcome IS NULL AND settled_at IS NULL)
  OR (outcome IN ('refunded', 'forfeited') AND settled_at IS NOT NULL AND applied_checkin_id IS NULL
      AND (outcome = 'forfeited' OR refund_approval_id IS NOT NULL)));
CREATE UNIQUE INDEX IF NOT EXISTS reservation_deposits_refund_once ON public.reservation_deposits (refund_approval_id)
  WHERE refund_approval_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS reservation_deposits_open ON public.reservation_deposits (reservation_id)
  WHERE applied_checkin_id IS NULL AND outcome IS NULL;

-- A settled deposit is final, and a deposit already applied to a stay cannot be settled as a cancellation.
CREATE OR REPLACE FUNCTION public.reservation_deposits_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Deposit records cannot be deleted' USING ERRCODE = '42501';
  END IF;
  IF OLD.outcome IS NOT NULL THEN
    RAISE EXCEPTION 'This deposit was already % and cannot be changed', OLD.outcome USING ERRCODE = '42501';
  END IF;
  IF NEW.amount IS DISTINCT FROM OLD.amount OR NEW.method IS DISTINCT FROM OLD.method OR NEW.payment_id IS DISTINCT FROM OLD.payment_id
     OR NEW.reservation_id IS DISTINCT FROM OLD.reservation_id THEN
    RAISE EXCEPTION 'The amount, method and booking of a deposit cannot be changed' USING ERRCODE = '42501';
  END IF;
  IF OLD.applied_checkin_id IS NOT NULL AND NEW.outcome IS NOT NULL THEN
    RAISE EXCEPTION 'This deposit was already applied to a stay' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS reservation_deposits_protect ON public.reservation_deposits;
CREATE TRIGGER reservation_deposits_protect BEFORE UPDATE OR DELETE ON public.reservation_deposits
  FOR EACH ROW EXECUTE FUNCTION public.reservation_deposits_guard();
DO $$
BEGIN
  IF to_regprocedure('public.audit_row()') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS audit_reservation_deposits ON public.reservation_deposits;
    CREATE TRIGGER audit_reservation_deposits AFTER INSERT OR UPDATE OR DELETE ON public.reservation_deposits
      FOR EACH ROW EXECUTE FUNCTION public.audit_row();
  END IF;
END $$;

-- Check-in picks up only the deposits that are still held (a refunded or kept deposit stays out of the stay).
CREATE OR REPLACE FUNCTION public.apply_advance_deposits() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.reservation_id IS NOT NULL THEN
    UPDATE public.reservation_deposits SET applied_checkin_id = NEW.id
     WHERE reservation_id = NEW.reservation_id AND applied_checkin_id IS NULL AND outcome IS NULL;
  END IF;
  RETURN NEW;
END $$;

-- A cancelled booking that still holds a deposit cannot be deleted: the money would be left in 2200 with nothing to settle it from.
CREATE OR REPLACE FUNCTION public.reservation_keep_while_deposit_held() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.reservation_deposits d WHERE d.reservation_id = OLD.id AND d.applied_checkin_id IS NULL AND d.outcome IS NULL) THEN
    RAISE EXCEPTION 'This booking still holds a deposit. Refund it or keep it as a cancellation fee before deleting the booking.'
      USING ERRCODE = '23503';
  END IF;
  RETURN OLD;
END $$;
DROP TRIGGER IF EXISTS reservation_deposit_held ON public.reservations;
CREATE TRIGGER reservation_deposit_held BEFORE DELETE ON public.reservations
  FOR EACH ROW EXECUTE FUNCTION public.reservation_keep_while_deposit_held();

CREATE OR REPLACE FUNCTION public.reservation_is_gone(p_status TEXT) RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE AS $$ SELECT lower(coalesce(p_status, '')) ~ '(cancel|no[ _-]*show)' $$;

-- The deposits of one booking and where each one stands, for the cancellation screens.
-- refund_request: none / pending / approved / rejected (the latest request for that deposit and amount).
CREATE OR REPLACE FUNCTION public.get_reservation_deposits(p_reservation UUID)
RETURNS TABLE (id UUID, amount NUMERIC, method TEXT, reference TEXT, created_at TIMESTAMPTZ, applied BOOLEAN, outcome TEXT,
               settled_at TIMESTAMPTZ, settle_reason TEXT, refund_request TEXT, refund_request_id UUID, refund_requested_by UUID,
               refund_decided_by UUID)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT d.id, d.amount, d.method, d.reference, d.created_at, d.applied_checkin_id IS NOT NULL, d.outcome, d.settled_at, d.settle_reason,
         coalesce(a.status, 'none'), a.id, a.requested_by, a.decided_by
    FROM public.reservation_deposits d
    LEFT JOIN LATERAL (
      SELECT r.id, r.status, r.requested_by, r.decided_by FROM public.approval_requests r
       WHERE r.kind = 'refund' AND r.subject_table = 'reservation_deposits' AND r.subject_id = d.id::TEXT AND r.amount = d.amount
         AND (d.refund_approval_id IS NULL OR r.id = d.refund_approval_id)
       ORDER BY (r.id = d.refund_approval_id) DESC NULLS LAST, r.requested_at DESC LIMIT 1) a ON true
   WHERE d.reservation_id = p_reservation
   ORDER BY d.created_at;
END $$;
REVOKE ALL ON FUNCTION public.get_reservation_deposits(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_reservation_deposits(UUID) TO authenticated;

-- Ask a manager to approve refunding one deposit. Any active staff member can ask; a request already waiting is reused.
CREATE OR REPLACE FUNCTION public.request_deposit_refund(p_deposit UUID, p_reason TEXT) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE d public.reservation_deposits%ROWTYPE; st TEXT; aid UUID;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  IF char_length(btrim(coalesce(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Give a reason for the refund (at least 5 characters)' USING ERRCODE = '22023'; END IF;
  SELECT * INTO d FROM public.reservation_deposits WHERE id = p_deposit FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deposit not found' USING ERRCODE = '22023'; END IF;
  IF d.outcome IS NOT NULL THEN RAISE EXCEPTION 'This deposit was already %', d.outcome USING ERRCODE = '23505'; END IF;
  IF d.applied_checkin_id IS NOT NULL THEN RAISE EXCEPTION 'This deposit was already applied to a stay' USING ERRCODE = '22023'; END IF;
  SELECT status INTO st FROM public.reservations WHERE id = d.reservation_id;
  IF FOUND AND NOT public.reservation_is_gone(st) THEN
    RAISE EXCEPTION 'Cancel the booking or mark it as a no-show before refunding its deposit' USING ERRCODE = '22023';
  END IF;
  SELECT id INTO aid FROM public.approval_requests
   WHERE kind = 'refund' AND subject_table = 'reservation_deposits' AND subject_id = d.id::TEXT AND amount = d.amount AND status IN ('pending', 'approved')
   ORDER BY requested_at DESC LIMIT 1;
  IF aid IS NOT NULL THEN RETURN aid; END IF;
  INSERT INTO public.approval_requests (kind, subject_table, subject_id, amount, reason)
  VALUES ('refund', 'reservation_deposits', d.id::TEXT, d.amount, btrim(p_reason))
  RETURNING id INTO aid;
  RETURN aid;
END $$;
REVOKE ALL ON FUNCTION public.request_deposit_refund(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_deposit_refund(UUID, TEXT) TO authenticated;

-- Settle one deposit of a cancelled / no-show booking: p_outcome 'refund' or 'forfeit' (keep as a cancellation fee).
CREATE OR REPLACE FUNCTION public.settle_reservation_deposit(p_deposit UUID, p_outcome TEXT, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  d public.reservation_deposits%ROWTYPE; r public.reservations%ROWTYPE; v_outcome TEXT; approval UUID; jid UUID;
  lines JSONB; split JSONB; comp JSONB; guest TEXT;
BEGIN
  IF NOT public.app_is_finance() THEN
    RAISE EXCEPTION 'Only a manager or the accountant can refund or keep a deposit' USING ERRCODE = '42501';
  END IF;
  v_outcome := CASE lower(btrim(coalesce(p_outcome, ''))) WHEN 'refund' THEN 'refunded' WHEN 'refunded' THEN 'refunded'
                  WHEN 'forfeit' THEN 'forfeited' WHEN 'forfeited' THEN 'forfeited' WHEN 'keep' THEN 'forfeited' END;
  IF v_outcome IS NULL THEN RAISE EXCEPTION 'Choose refund or keep as a cancellation fee' USING ERRCODE = '22023'; END IF;
  IF char_length(btrim(coalesce(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Give a reason (at least 5 characters)' USING ERRCODE = '22023'; END IF;

  SELECT * INTO d FROM public.reservation_deposits WHERE id = p_deposit FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deposit not found' USING ERRCODE = '22023'; END IF;
  IF d.outcome IS NOT NULL THEN RAISE EXCEPTION 'This deposit was already %', d.outcome USING ERRCODE = '23505'; END IF;
  IF d.applied_checkin_id IS NOT NULL THEN RAISE EXCEPTION 'This deposit was already applied to a stay' USING ERRCODE = '22023'; END IF;
  SELECT * INTO r FROM public.reservations WHERE id = d.reservation_id FOR UPDATE;
  IF FOUND AND NOT public.reservation_is_gone(r.status) THEN
    RAISE EXCEPTION 'Cancel the booking or mark it as a no-show first; a live booking keeps its deposit for check-in' USING ERRCODE = '22023';
  END IF;
  guest := coalesce(r.guest_name, 'guest');

  IF v_outcome = 'refunded' THEN
    SELECT a.id INTO approval FROM public.approval_requests a
     WHERE a.kind = 'refund' AND a.subject_table = 'reservation_deposits' AND a.subject_id = d.id::TEXT AND a.amount = d.amount
       AND a.status = 'approved' AND a.decided_by IS NOT NULL AND a.decided_by IS DISTINCT FROM a.requested_by
       AND a.decided_by IS DISTINCT FROM auth.uid()
       AND NOT EXISTS (SELECT 1 FROM public.gl_journals j WHERE j.approval_id = a.id)
     ORDER BY a.decided_at DESC LIMIT 1;
    IF approval IS NULL THEN
      RAISE EXCEPTION 'A manager must approve this refund first (Control Centre > Approvals, kind "Refund"); the approver cannot be the person paying it out'
        USING ERRCODE = '42501', DETAIL = 'refund_approval';
    END IF;
    lines := jsonb_build_array(
      jsonb_build_object('code', '2200', 'debit', d.amount),
      jsonb_build_object('code', public.method_account(d.method), 'credit', d.amount));
    jid := public.gl_post(current_date, format('Deposit refunded (%s): %s', d.method, guest), 'reservation_deposits', d.id::TEXT, lines,
                          'refund', 'auto', btrim(p_reason), approval);
  ELSE
    split := public.tax_split(d.amount, 'rooms');
    lines := jsonb_build_array(
      jsonb_build_object('code', '2200', 'debit', d.amount),
      jsonb_build_object('code', '4050', 'credit', (split ->> 'net')::NUMERIC));
    FOR comp IN SELECT * FROM jsonb_array_elements(split -> 'components') LOOP
      IF (comp ->> 'amount')::NUMERIC > 0 THEN
        lines := lines || jsonb_build_array(jsonb_build_object('code', comp ->> 'account', 'credit', (comp ->> 'amount')::NUMERIC));
      END IF;
    END LOOP;
    jid := public.gl_post(current_date, format('Deposit kept as cancellation fee: %s', guest), 'reservation_deposits', d.id::TEXT, lines,
                          'forfeit', 'auto', btrim(p_reason));
  END IF;
  IF jid IS NULL THEN RAISE EXCEPTION 'This deposit was already settled' USING ERRCODE = '23505'; END IF;

  UPDATE public.reservation_deposits
     SET outcome = v_outcome, settled_at = now(), settled_by = auth.uid(), settle_reason = btrim(p_reason),
         refund_approval_id = approval, settle_journal_id = jid
   WHERE id = d.id
  RETURNING * INTO d;
  RETURN to_jsonb(d);
END $$;
REVOKE ALL ON FUNCTION public.settle_reservation_deposit(UUID, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.settle_reservation_deposit(UUID, TEXT, TEXT) TO authenticated;

-- Cancelled / no-show bookings that still hold deposits: the finance to-do list, and what 2200 should no longer hold.
CREATE OR REPLACE FUNCTION public.list_cancelled_deposits()
RETURNS TABLE (reservation_id UUID, guest_name TEXT, status TEXT, deposits INTEGER, amount NUMERIC)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT d.reservation_id, max(r.guest_name), max(coalesce(r.status, 'Deleted')), count(*)::INTEGER, sum(d.amount)
    FROM public.reservation_deposits d LEFT JOIN public.reservations r ON r.id = d.reservation_id
   WHERE d.applied_checkin_id IS NULL AND d.outcome IS NULL AND (r.id IS NULL OR public.reservation_is_gone(r.status))
   GROUP BY d.reservation_id
   ORDER BY min(d.created_at);
END $$;
REVOKE ALL ON FUNCTION public.list_cancelled_deposits() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_cancelled_deposits() TO authenticated;

NOTIFY pgrst, 'reload schema';
