-- Removing a duplicate booking deposit.
-- admin_delete_duplicate_payment (20261216) refused every payment that was a deposit for a booking, so an advance deposit
-- recorded twice could not be removed at all. It can now, with the same function (Cash > Payments > Delete duplicate),
-- as long as the guest has not checked out:
--   * the deposit's receipt is reversed in the ledger (Dr 2200 guest deposits, Cr cash / mobile money / bank / card),
--   * the reservation_deposits row and the payment are removed, so the booking, the check-out folio and the cash-up
--     only count the deposits that are left, and the guest is not credited twice at check-out,
--   * a permanent copy of the payment, the deposit and the reason is kept in payment_deletions.
-- Still refused: a deposit whose stay has been checked out (the settlement already used the money; refund it instead),
-- a deposit taken at the check-in desk, a payment that belongs to a check-out settlement, and a payment matched to a bank line.
-- Safe to run more than once. Needs 20261209 (reservation deposits) and 20261216 (admin delete duplicate payment).

ALTER TABLE public.payment_deletions ADD COLUMN IF NOT EXISTS reservation_deposit JSONB;

CREATE OR REPLACE FUNCTION public.admin_delete_duplicate_payment(p_id UUID, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p public.payments; d public.reservation_deposits; c public.checkin_records; j public.gl_journals; ln RECORD;
  lines JSONB; rj UUID; revs UUID[] := '{}'; memo TEXT;
BEGIN
  IF auth.uid() IS NULL THEN
    IF session_user NOT IN ('postgres', 'supabase_admin') THEN RAISE EXCEPTION 'Only an administrator can delete a payment' USING ERRCODE = '42501'; END IF;
  ELSIF NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can delete a payment' USING ERRCODE = '42501';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 3 THEN RAISE EXCEPTION 'Give a reason' USING ERRCODE = '22023'; END IF;
  SELECT * INTO p FROM public.payments WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found' USING ERRCODE = '22023'; END IF;
  IF NOT p.post_ledger THEN RAISE EXCEPTION 'This payment belongs to a check-out settlement; cancel or correct the settlement instead' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.bank_statement_lines WHERE payment_id = p_id) THEN RAISE EXCEPTION 'This payment is matched to a bank statement line; unmatch it first' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.checkout_settlements WHERE deposit_payment_id = p_id) THEN
    RAISE EXCEPTION 'This deposit was used at check-out; it cannot be deleted. Record a refund for the guest instead' USING ERRCODE = '22023';
  END IF;
  IF p.source_table = 'checkin_records' THEN
    RAISE EXCEPTION 'This is the deposit taken at check-in; it cannot be deleted as a duplicate' USING ERRCODE = '22023';
  END IF;

  -- An advance deposit taken against a booking: allowed until the guest checks out.
  SELECT * INTO d FROM public.reservation_deposits WHERE payment_id = p_id FOR UPDATE;
  IF FOUND THEN
    IF d.applied_checkin_id IS NOT NULL THEN
      SELECT * INTO c FROM public.checkin_records WHERE id = d.applied_checkin_id;
      IF EXISTS (SELECT 1 FROM public.checkout_settlements s
                  WHERE s.deposit_payment_id = public.checkin_deposit_ref(c.id)
                     OR (s.stay_id IS NULL AND s.room_id = c.room_id AND s.deposit_paid > 0 AND s.created_at >= c.created_at))
         OR EXISTS (SELECT 1 FROM public.reservations r WHERE r.id = d.reservation_id AND lower(coalesce(r.status, '')) ~ 'checked[ _-]*out') THEN
        RAISE EXCEPTION 'The guest has already checked out and this deposit was counted in the settlement; it cannot be deleted. Record a refund for the guest instead' USING ERRCODE = '22023';
      END IF;
    END IF;
  END IF;

  memo := CASE WHEN d.id IS NOT NULL THEN 'Duplicate booking deposit removed' ELSE 'Duplicate payment removed' END;
  FOR j IN SELECT * FROM public.gl_journals WHERE source_table = 'payments' AND source_id = p_id::TEXT AND kind = 'auto'
           AND NOT EXISTS (SELECT 1 FROM public.gl_journals r WHERE r.reversal_of = gl_journals.id) LOOP
    lines := '[]'::jsonb;
    FOR ln IN SELECT a.code, l.debit, l.credit FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = j.id LOOP
      lines := lines || jsonb_build_array(jsonb_build_object('code', ln.code, 'debit', ln.credit, 'credit', ln.debit));
    END LOOP;
    rj := public.gl_post(current_date, format('%s (%s %s): %s', memo, p.department, p.method, btrim(p_reason)),
                         'payments', p_id::TEXT, lines, 'delete', 'reversal', btrim(p_reason), NULL, j.id);
    IF rj IS NOT NULL THEN revs := revs || rj; END IF;
  END LOOP;

  INSERT INTO public.payment_deletions (payment_id, payment, reason, reversal_journals, reservation_deposit)
  VALUES (p_id, to_jsonb(p), btrim(p_reason), revs, CASE WHEN d.id IS NOT NULL THEN to_jsonb(d) END);
  IF d.id IS NOT NULL THEN DELETE FROM public.reservation_deposits WHERE id = d.id; END IF;
  PERFORM set_config('app.deleting_payment', p_id::TEXT, true);
  DELETE FROM public.payments WHERE id = p_id;
  PERFORM set_config('app.deleting_payment', '', true);
  RETURN jsonb_build_object('deleted', p_id, 'reservation_deposit', d.id, 'reversal_journals', revs);
END $$;
REVOKE ALL ON FUNCTION public.admin_delete_duplicate_payment(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_delete_duplicate_payment(UUID, TEXT) TO authenticated;
