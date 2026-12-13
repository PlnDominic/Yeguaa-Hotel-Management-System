
-- ============ 20261210_invoice_delete_roles.sql ============
-- Admins, managers and accountants may delete billing invoices (and their lines).
-- The earlier rule (20261022) allowed only admin and manager; accountants were refused by the database.
-- Invoices that already have payments or a check-out settlement still cannot be deleted on their own
-- (invoice_stay_guard, 20261119): they are part of the money trail.
CREATE OR REPLACE FUNCTION public.app_is_finance()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator', 'manager', 'accountant'), false);
$$;
REVOKE ALL ON FUNCTION public.app_is_finance() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.app_is_finance() TO authenticated;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['invoices', 'invoice_items'] LOOP
    IF to_regclass('public.' || t) IS NULL THEN CONTINUE; END IF;
    EXECUTE format('DROP POLICY IF EXISTS authz_delete_manager ON public.%I', t);
    EXECUTE format('DROP POLICY IF EXISTS authz_delete_finance ON public.%I', t);
    EXECUTE format('CREATE POLICY authz_delete_finance ON public.%I AS RESTRICTIVE FOR DELETE USING (public.app_is_finance())', t);
  END LOOP;
END $$;

-- ============ 20261211_accountant_billing_edit.sql ============
-- Accountants may edit billing invoices (save_stay_invoice, cancel_stay_invoice), whatever their department is set to.
-- Admins and managers already could (app_is_manager). Everything else in app_notification_scope is unchanged.
CREATE OR REPLACE FUNCTION public.app_notification_scope(permission_name text, departments text[])
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT public.app_is_active_staff() AND (
    public.app_is_manager()
    OR (public.app_role() = 'accountant' AND departments && ARRAY['finance', 'accounting'])
    OR EXISTS (
      SELECT 1 FROM public.user_profiles AS profile
      WHERE profile.user_id = auth.uid()
        AND public.app_notification_department(profile.department) = ANY (departments)
    )
    OR EXISTS (
      SELECT 1 FROM public.user_permissions AS access
      JOIN public.permissions AS permission ON permission.id = access.permission_id
      WHERE access.user_id = auth.uid() AND permission.name = permission_name
    )
  );
$$;

-- ============ 20261212_admin_settled_invoices.sql ============
-- Administrators may edit and delete invoices that were settled at check-out or already have payments.
--
-- Payments are NEVER removed. A payment is a cash-book and ledger record (payments, general ledger, End of Day,
-- the check-out settlement); the invoice is only the bill. Deleting a bill leaves the money trail intact.
--
-- 1. invoice_receipts no longer blocks deleting its invoice (the receipt keeps its stay_id and invoice number).
-- 2. invoice_stay_guard lets an administrator delete an invoice that has payments or a settlement,
--    except a bill with payments on a guest who has NOT checked out yet (checkout would then lose sight of the payment).
-- 3. admin_edit_settled_invoice edits the lines and amounts of a settled invoice. The settlement and the ledger are not changed;
--    the difference shows as a balance due, which is paid from Billing like any other invoice payment.
ALTER TABLE public.invoice_receipts DROP CONSTRAINT IF EXISTS invoice_receipts_invoice_id_fkey;

CREATE OR REPLACE FUNCTION public.invoice_stay_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE paid NUMERIC;
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.stay_id IS NOT NULL AND (public.stay_amount_paid(OLD.stay_id) > 0 OR OLD.settlement_id IS NOT NULL) THEN
      IF NOT public.app_is_admin() THEN
        RAISE EXCEPTION 'Invoices with payments or checkout settlements can only be deleted by an administrator' USING ERRCODE = '42501';
      END IF;
      IF OLD.settlement_id IS NULL AND EXISTS (SELECT 1 FROM public.invoice_receipts WHERE stay_id = OLD.stay_id) THEN
        RAISE EXCEPTION 'This guest has paid on this invoice and has not checked out yet. Check the guest out first, then delete the invoice.' USING ERRCODE = '42501';
      END IF;
    END IF;
    RETURN OLD;
  END IF;
  IF TG_OP = 'UPDATE' AND (NEW.stay_id,NEW.guest_id,NEW.room_id,NEW.legacy_paid) IS DISTINCT FROM
    (OLD.stay_id,OLD.guest_id,OLD.room_id,OLD.legacy_paid) THEN
    RAISE EXCEPTION 'Invoice stay identity and opening payment credit cannot be changed' USING ERRCODE = '42501';
  END IF;
  IF NEW.stay_id IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN NEW.legacy_paid := 0; END IF;
  paid := public.stay_amount_paid(NEW.stay_id);
  NEW.amount_paid := round(paid,2);
  NEW.balance_due := round(NEW.amount - paid,2);
  IF NEW.status = 'Cancelled' THEN
    IF paid > 0 OR NEW.settlement_id IS NOT NULL THEN RAISE EXCEPTION 'A paid or settled invoice cannot be cancelled'; END IF;
  ELSE
    NEW.status := CASE WHEN NEW.balance_due <= 0 THEN 'Paid' WHEN paid > 0 THEN 'Partially Paid' ELSE 'Pending' END;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.invoice_stay_guard() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_edit_settled_invoice(p_id BIGINT, p_invoice JSONB, p_items JSONB)
RETURNS public.invoices LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE bill public.invoices%ROWTYPE; nights_count INTEGER; rate NUMERIC; extras NUMERIC; entry JSONB;
BEGIN
  IF NOT (public.app_is_active_staff() AND public.app_is_admin()) THEN
    RAISE EXCEPTION 'Only an administrator can edit a settled invoice' USING ERRCODE = '42501'; END IF;
  SELECT * INTO bill FROM public.invoices WHERE id = p_id FOR UPDATE;
  IF bill.id IS NULL THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF bill.settlement_id IS NULL THEN RAISE EXCEPTION 'This invoice is not settled; edit it from Billing as usual'; END IF;
  IF bill.status = 'Cancelled' THEN RAISE EXCEPTION 'A cancelled invoice cannot be edited'; END IF;
  nights_count := (p_invoice->>'nights')::INTEGER; rate := (p_invoice->>'room_rate')::NUMERIC;
  IF nights_count IS NULL OR rate IS NULL OR nights_count NOT BETWEEN 1 AND 3650 OR rate NOT BETWEEN 0 AND 99999999.99
    OR round(rate,2) <> rate OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Check the invoice room charges and items'; END IF;
  IF jsonb_array_length(p_items) > 500 OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_items) item WHERE nullif(btrim(item->>'name'),'') IS NULL
    OR char_length(item->>'name') > 250 OR item->>'price' IS NULL OR (item->>'price')::NUMERIC NOT BETWEEN 0 AND 99999999.99
    OR round((item->>'price')::NUMERIC,2) <> (item->>'price')::NUMERIC) THEN RAISE EXCEPTION 'Check the invoice item descriptions and prices'; END IF;
  SELECT coalesce(sum((item->>'price')::NUMERIC),0) INTO extras FROM jsonb_array_elements(p_items) item;
  UPDATE public.invoices SET nights = nights_count, room_rate = rate, room_total = round(nights_count*rate,2),
    service_total = extras, amount = round(nights_count*rate + extras,2),
    check_out_date = coalesce(p_invoice->>'check_out_date', check_out_date),
    has_service_items = jsonb_array_length(p_items) > 0, updated_at = now()
    WHERE id = bill.id;
  DELETE FROM public.invoice_items WHERE invoice_id = bill.id;
  FOR entry IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO public.invoice_items(invoice_id,item_name,item_price,item_date,item_type,source,source_id)
    VALUES(bill.id,entry->>'name',(entry->>'price')::NUMERIC,entry->>'date','service',coalesce(entry->>'source','invoice'),entry->>'source_id');
  END LOOP;
  SELECT * INTO bill FROM public.invoices WHERE id = p_id;
  RETURN bill;
END $$;
REVOKE ALL ON FUNCTION public.admin_edit_settled_invoice(BIGINT,JSONB,JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_edit_settled_invoice(BIGINT,JSONB,JSONB) TO authenticated;

-- ============ 20261213_order_type_delivery.sql ============
-- The Point of Sale now offers Delivery as an order type next to Dine-in, Take Away and Room Service.
DO $$
DECLARE c TEXT;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
           WHERE conrelid = 'public.restaurant_orders'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) ILIKE '%order_type%'
  LOOP
    EXECUTE format('ALTER TABLE public.restaurant_orders DROP CONSTRAINT %I', c);
  END LOOP;
  ALTER TABLE public.restaurant_orders
    ADD CONSTRAINT restaurant_orders_order_type_check CHECK (order_type IN ('dine-in','room-service','takeaway','delivery'));
END $$;

-- ============ 20261214_staff_numbers.sql ============
-- Automatic staff numbers (YIH-0001, YIH-0002, ...). Given to every staff member when they are added; existing staff are numbered
-- in the order they were added. A number never changes once given, and no two staff share one.
CREATE SEQUENCE IF NOT EXISTS public.staff_no_seq;
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS staff_no TEXT;

CREATE OR REPLACE FUNCTION public.staff_no_assign() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    NEW.staff_no := OLD.staff_no;   -- never changes once given
    RETURN NEW;
  END IF;
  NEW.staff_no := 'YIH-' || lpad(nextval('public.staff_no_seq')::text, 4, '0');
  RETURN NEW;
END $$;

-- Number the existing staff first (oldest first), then switch the trigger on.
DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN SELECT id FROM public.staff WHERE staff_no IS NULL ORDER BY created_at NULLS FIRST, id LOOP
    UPDATE public.staff SET staff_no = 'YIH-' || lpad(nextval('public.staff_no_seq')::text, 4, '0') WHERE id = r.id;
  END LOOP;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS staff_staff_no_key ON public.staff (staff_no);
ALTER TABLE public.staff ALTER COLUMN staff_no SET NOT NULL;

DROP TRIGGER IF EXISTS staff_no_assign ON public.staff;
CREATE TRIGGER staff_no_assign BEFORE INSERT OR UPDATE ON public.staff
  FOR EACH ROW EXECUTE FUNCTION public.staff_no_assign();

-- ============ 20261215_void_cash_up.sql ============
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

-- ============ 20261216_admin_delete_duplicate_payment.sql ============
-- Removing a duplicate payment. Payments are locked against edits and deletes, so the only door is this function, which an
-- administrator (or the project owner in the Supabase SQL editor) can use for a payment that was recorded twice. It:
--   * reverses the payment's ledger entry (a reversal journal; the original stays in the books),
--   * keeps a permanent copy of the payment and the reason in payment_deletions,
--   * refuses a payment that something else depends on (matched to a bank line, a reservation deposit, or a check-out settlement).
CREATE TABLE IF NOT EXISTS public.payment_deletions (
  payment_id  UUID PRIMARY KEY,
  payment     JSONB NOT NULL,
  reason      TEXT NOT NULL CHECK (length(btrim(reason)) >= 3),
  reversal_journals UUID[] NOT NULL DEFAULT '{}',
  deleted_by  UUID DEFAULT auth.uid(),
  deleted_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.payment_deletions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS payment_deletions_select ON public.payment_deletions;
CREATE POLICY payment_deletions_select ON public.payment_deletions FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.payment_deletions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.payment_deletions TO authenticated;
DROP TRIGGER IF EXISTS payment_deletions_immutable ON public.payment_deletions;
CREATE TRIGGER payment_deletions_immutable BEFORE UPDATE OR DELETE ON public.payment_deletions FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

-- The guard still refuses every edit and delete, except the one delete the function below is making.
CREATE OR REPLACE FUNCTION public.payments_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' AND current_setting('app.deleting_payment', true) = OLD.id::TEXT THEN RETURN OLD; END IF;
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    RAISE EXCEPTION 'Payments cannot be changed or deleted; record a refund approved by a manager instead' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL THEN NEW.received_by := auth.uid(); END IF;   -- always the signed-in person
  IF NEW.reference IS NOT NULL THEN NEW.reference := btrim(NEW.reference); END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.admin_delete_duplicate_payment(p_id UUID, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p public.payments; j public.gl_journals; ln RECORD; lines JSONB; rj UUID; revs UUID[] := '{}';
BEGIN
  IF auth.uid() IS NULL THEN
    IF session_user NOT IN ('postgres', 'supabase_admin') THEN RAISE EXCEPTION 'Only an administrator can delete a payment' USING ERRCODE = '42501'; END IF;
  ELSIF NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can delete a payment' USING ERRCODE = '42501';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 3 THEN RAISE EXCEPTION 'Give a reason' USING ERRCODE = '22023'; END IF;
  SELECT * INTO p FROM public.payments WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found' USING ERRCODE = '22023'; END IF;
  IF NOT p.post_ledger THEN RAISE EXCEPTION 'This payment belongs to a check-out settlement; cancel or correct the settlement instead' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.bank_statement_lines WHERE payment_id = p_id) THEN RAISE EXCEPTION 'This payment is matched to a bank statement line; unmatch it first' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.reservation_deposits WHERE payment_id = p_id) OR EXISTS (SELECT 1 FROM public.checkout_settlements WHERE deposit_payment_id = p_id) THEN
    RAISE EXCEPTION 'This payment is a deposit for a booking or part of a check-out settlement; it cannot be deleted as a duplicate' USING ERRCODE = '22023';
  END IF;

  FOR j IN SELECT * FROM public.gl_journals WHERE source_table = 'payments' AND source_id = p_id::TEXT AND kind = 'auto'
           AND NOT EXISTS (SELECT 1 FROM public.gl_journals r WHERE r.reversal_of = gl_journals.id) LOOP
    lines := '[]'::jsonb;
    FOR ln IN SELECT a.code, l.debit, l.credit FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = j.id LOOP
      lines := lines || jsonb_build_array(jsonb_build_object('code', ln.code, 'debit', ln.credit, 'credit', ln.debit));
    END LOOP;
    rj := public.gl_post(current_date, format('Duplicate payment removed (%s %s): %s', p.department, p.method, btrim(p_reason)),
                         'payments', p_id::TEXT, lines, 'delete', 'reversal', btrim(p_reason), NULL, j.id);
    IF rj IS NOT NULL THEN revs := revs || rj; END IF;
  END LOOP;

  INSERT INTO public.payment_deletions (payment_id, payment, reason, reversal_journals) VALUES (p_id, to_jsonb(p), btrim(p_reason), revs);
  PERFORM set_config('app.deleting_payment', p_id::TEXT, true);
  DELETE FROM public.payments WHERE id = p_id;
  PERFORM set_config('app.deleting_payment', '', true);
  RETURN jsonb_build_object('deleted', p_id, 'reversal_journals', revs);
END $$;
REVOKE ALL ON FUNCTION public.admin_delete_duplicate_payment(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_delete_duplicate_payment(UUID, TEXT) TO authenticated;

-- ============ 20261217_delete_draft_payroll.sql ============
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

-- ============ 20261219_inventory_writeoff_and_remove.sql ============
-- Manager shortcut: write off whatever stock an item still holds and remove it in one step.
-- The normal route (approval request, second person, stock adjustment) stays the way to adjust stock day to day. This is for items
-- that are plainly mistakes or finished, and it is deliberately loud: a reason is required, the loss is posted to the ledger
-- (Wastage 5200 against Inventory 1200), and a permanent record of what was written off and by whom is kept.
CREATE TABLE IF NOT EXISTS public.inventory_item_removals (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id       UUID NOT NULL,
  item_name     TEXT NOT NULL,
  unit          TEXT,
  unit_cost     NUMERIC(12, 2) NOT NULL DEFAULT 0,
  main_qty      NUMERIC(12, 2) NOT NULL DEFAULT 0,
  department_qty JSONB NOT NULL DEFAULT '{}'::jsonb,
  value_written_off NUMERIC(14, 2) NOT NULL DEFAULT 0,
  journal_id    UUID,
  outcome       TEXT NOT NULL CHECK (outcome IN ('deleted', 'archived')),
  reason        TEXT NOT NULL CHECK (length(btrim(reason)) >= 5),
  removed_by    UUID DEFAULT auth.uid(),
  removed_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.inventory_item_removals ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS inventory_item_removals_select ON public.inventory_item_removals;
CREATE POLICY inventory_item_removals_select ON public.inventory_item_removals FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE ALL ON public.inventory_item_removals FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.inventory_item_removals TO authenticated;
DROP TRIGGER IF EXISTS inventory_item_removals_immutable ON public.inventory_item_removals;
CREATE TRIGGER inventory_item_removals_immutable BEFORE UPDATE OR DELETE ON public.inventory_item_removals FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.inventory_writeoff_and_remove(p_id UUID, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  it public.inventory_items;
  dept JSONB;
  dept_value NUMERIC;
  v NUMERIC;
  jid UUID;
  outcome TEXT;
BEGIN
  IF auth.uid() IS NULL THEN
    IF session_user NOT IN ('postgres', 'supabase_admin') THEN RAISE EXCEPTION 'Only a manager can write off and remove an item' USING ERRCODE = '42501'; END IF;
  ELSIF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only an administrator or manager can write off and remove an item' USING ERRCODE = '42501';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 5 THEN RAISE EXCEPTION 'Give a reason of at least 5 characters' USING ERRCODE = '22023'; END IF;

  SELECT * INTO it FROM public.inventory_items WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;

  SELECT coalesce(jsonb_object_agg(department_name, current_stock), '{}'::jsonb), coalesce(sum(current_stock), 0)
    INTO dept, dept_value FROM public.department_stock WHERE item_id = p_id AND coalesce(current_stock, 0) <> 0;
  v := ROUND((coalesce(it.current_stock, 0) + dept_value) * coalesce(it.unit_cost, 0), 2);

  IF v > 0 THEN
    jid := public.gl_post(current_date, 'Stock written off and item removed: ' || it.name || ' - ' || btrim(p_reason), 'inventory_items', p_id::TEXT,
      jsonb_build_array(jsonb_build_object('code', '5200', 'debit', v), jsonb_build_object('code', '1200', 'credit', v)));
  END IF;

  UPDATE public.department_stock SET current_stock = 0, last_updated = now() WHERE item_id = p_id AND coalesce(current_stock, 0) <> 0;
  UPDATE public.inventory_items SET current_stock = 0 WHERE id = p_id;

  outcome := public.inventory_remove_item(p_id);

  INSERT INTO public.inventory_item_removals (item_id, item_name, unit, unit_cost, main_qty, department_qty, value_written_off, journal_id, outcome, reason)
  VALUES (p_id, it.name, it.unit_of_measure, coalesce(it.unit_cost, 0), coalesce(it.current_stock, 0), dept, v, jid, outcome, btrim(p_reason));

  RETURN jsonb_build_object('outcome', outcome, 'value_written_off', v);
END $$;

REVOKE ALL ON FUNCTION public.inventory_writeoff_and_remove(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.inventory_writeoff_and_remove(UUID, TEXT) TO authenticated;
NOTIFY pgrst, 'reload schema';

-- ============ 20261220_stay_change_reports.sql ============
-- Reception must give a reason when a reservation's check-out date is shortened or its room is changed.
-- The reason is kept permanently and sent as a notification to every admin and manager.

CREATE TABLE IF NOT EXISTS public.stay_change_reports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  reservation_id UUID,
  guest_name TEXT,
  kind TEXT NOT NULL CHECK (kind IN ('room_change', 'checkout_shortened')),
  detail JSONB NOT NULL DEFAULT '{}',
  reason TEXT NOT NULL CHECK (length(btrim(reason)) >= 5),
  reported_by UUID DEFAULT auth.uid(),
  reported_by_name TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.stay_change_reports ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS stay_change_reports_read ON public.stay_change_reports;
CREATE POLICY stay_change_reports_read ON public.stay_change_reports FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE INSERT, UPDATE, DELETE ON public.stay_change_reports FROM anon, authenticated;
DROP TRIGGER IF EXISTS stay_change_reports_immutable ON public.stay_change_reports;
CREATE TRIGGER stay_change_reports_immutable BEFORE UPDATE OR DELETE ON public.stay_change_reports FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.report_stay_change(p_reservation UUID, p_kind TEXT, p_reason TEXT, p_detail JSONB DEFAULT '{}')
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.reservations%ROWTYPE; id UUID := gen_random_uuid(); who TEXT; title TEXT; body TEXT;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  IF p_kind NOT IN ('room_change', 'checkout_shortened') THEN RAISE EXCEPTION 'Unknown change type' USING ERRCODE = '22023'; END IF;
  IF length(btrim(coalesce(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Give a reason of at least 5 characters' USING ERRCODE = '22023'; END IF;
  SELECT * INTO r FROM public.reservations WHERE reservations.id = p_reservation;
  IF NOT FOUND THEN RAISE EXCEPTION 'Reservation not found' USING ERRCODE = '22023'; END IF;
  SELECT coalesce(full_name, 'Staff') INTO who FROM public.user_profiles WHERE user_id = auth.uid();

  INSERT INTO public.stay_change_reports (id, reservation_id, guest_name, kind, detail, reason, reported_by, reported_by_name)
  VALUES (id, p_reservation, r.guest_name, p_kind, coalesce(p_detail, '{}'), btrim(p_reason), auth.uid(), who);

  title := CASE p_kind WHEN 'room_change' THEN 'Room changed' ELSE 'Check-out date shortened' END;
  body := coalesce(who, 'Reception') || ' - ' || coalesce(r.guest_name, 'Guest') || ': '
       || CASE p_kind
            WHEN 'room_change' THEN 'room ' || coalesce(p_detail->>'from', '?') || ' to ' || coalesce(p_detail->>'to', '?')
            ELSE 'check-out ' || coalesce(p_detail->>'from', '?') || ' to ' || coalesce(p_detail->>'to', '?')
          END
       || '. Reason: ' || btrim(p_reason);
  INSERT INTO public.notifications (user_id, title, body, type, data, url)
  SELECT up.user_id, title, body, 'warning', jsonb_build_object('reservationId', p_reservation, 'reportId', id), '/reservations'
  FROM public.user_profiles up WHERE up.role IN ('admin', 'administrator', 'manager');
  RETURN id;
END $$;
REVOKE ALL ON FUNCTION public.report_stay_change(UUID, TEXT, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_stay_change(UUID, TEXT, TEXT, JSONB) TO authenticated;
NOTIFY pgrst, 'reload schema';

-- ============ 20261221_inventory_cost_correction.sql ============
-- Managers can correct an item's unit cost from the Edit Inventory Item form.
-- Stock quantity still changes only through receipts and approved adjustments. Every cost change is logged permanently.

CREATE TABLE IF NOT EXISTS public.inventory_cost_changes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id UUID NOT NULL,
  item_name TEXT,
  old_cost NUMERIC NOT NULL,
  new_cost NUMERIC NOT NULL,
  changed_by UUID DEFAULT auth.uid(),
  changed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.inventory_cost_changes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS inventory_cost_changes_read ON public.inventory_cost_changes;
CREATE POLICY inventory_cost_changes_read ON public.inventory_cost_changes FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE INSERT, UPDATE, DELETE ON public.inventory_cost_changes FROM anon, authenticated;
DROP TRIGGER IF EXISTS inventory_cost_changes_immutable ON public.inventory_cost_changes;
CREATE TRIGGER inventory_cost_changes_immutable BEFORE UPDATE OR DELETE ON public.inventory_cost_changes FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.inventory_set_unit_cost(p_id UUID, p_cost NUMERIC) RETURNS NUMERIC
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE it public.inventory_items%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager or admin can change an item cost' USING ERRCODE = '42501'; END IF;
  IF p_cost IS NULL OR p_cost < 0 OR p_cost >= 'Infinity'::NUMERIC THEN RAISE EXCEPTION 'Enter a cost of zero or more' USING ERRCODE = '22023'; END IF;
  SELECT * INTO it FROM public.inventory_items WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found' USING ERRCODE = '22023'; END IF;
  IF round(coalesce(it.unit_cost, 0), 4) = round(p_cost, 4) THEN RETURN p_cost; END IF;
  INSERT INTO public.inventory_cost_changes (item_id, item_name, old_cost, new_cost) VALUES (p_id, it.name, coalesce(it.unit_cost, 0), p_cost);
  UPDATE public.inventory_items SET unit_cost = p_cost, updated_at = now() WHERE id = p_id;
  RETURN p_cost;
END $$;
REVOKE ALL ON FUNCTION public.inventory_set_unit_cost(UUID, NUMERIC) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.inventory_set_unit_cost(UUID, NUMERIC) TO authenticated;
NOTIFY pgrst, 'reload schema';

-- ============ 20261222_inventory_set_stock.sql ============
-- Admin/manager correction of an item's Main Store stock from the Edit Inventory Item form.
-- The quantity is set to the new figure and the difference is posted to the ledger at the item's unit cost
-- (a reduction is a loss: Wastage 5200 debit / Inventory 1200 credit; an increase is the reverse).
-- A reason is required and a permanent record of old and new quantity is kept. Receipts and requisitions remain the normal way stock moves.
CREATE TABLE IF NOT EXISTS public.inventory_stock_corrections (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id UUID NOT NULL,
  item_name TEXT NOT NULL,
  old_qty NUMERIC(14, 2) NOT NULL,
  new_qty NUMERIC(14, 2) NOT NULL,
  unit_cost NUMERIC(12, 2) NOT NULL DEFAULT 0,
  value_change NUMERIC(14, 2) NOT NULL DEFAULT 0,
  journal_id UUID,
  reason TEXT NOT NULL CHECK (length(btrim(reason)) >= 5),
  corrected_by UUID DEFAULT auth.uid(),
  corrected_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.inventory_stock_corrections ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS inventory_stock_corrections_select ON public.inventory_stock_corrections;
CREATE POLICY inventory_stock_corrections_select ON public.inventory_stock_corrections FOR SELECT TO authenticated USING (public.app_is_manager());
REVOKE ALL ON public.inventory_stock_corrections FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.inventory_stock_corrections TO authenticated;
DROP TRIGGER IF EXISTS inventory_stock_corrections_immutable ON public.inventory_stock_corrections;
CREATE TRIGGER inventory_stock_corrections_immutable BEFORE UPDATE OR DELETE ON public.inventory_stock_corrections FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.inventory_set_stock(p_id UUID, p_new_qty NUMERIC, p_reason TEXT) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE it public.inventory_items; diff NUMERIC; v NUMERIC; jid UUID; cid UUID := gen_random_uuid();
BEGIN
  IF auth.uid() IS NULL THEN
    IF session_user NOT IN ('postgres', 'supabase_admin') THEN RAISE EXCEPTION 'Only a manager can correct stock' USING ERRCODE = '42501'; END IF;
  ELSIF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only an administrator or manager can correct stock' USING ERRCODE = '42501';
  END IF;
  IF p_new_qty IS NULL OR p_new_qty < 0 OR p_new_qty >= 99999999 THEN RAISE EXCEPTION 'Enter a stock quantity of zero or more' USING ERRCODE = '22023'; END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 5 THEN RAISE EXCEPTION 'Give a reason of at least 5 characters' USING ERRCODE = '22023'; END IF;
  SELECT * INTO it FROM public.inventory_items WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found' USING ERRCODE = '22023'; END IF;
  diff := round(p_new_qty - coalesce(it.current_stock, 0), 2);
  IF diff = 0 THEN RETURN jsonb_build_object('changed', false, 'value_change', 0); END IF;
  v := round(diff * coalesce(it.unit_cost, 0), 2);
  IF v <> 0 THEN
    jid := public.gl_post(current_date, 'Stock correction: ' || it.name || ' - ' || btrim(p_reason), 'inventory_stock_corrections', cid::TEXT,
      CASE WHEN v < 0
        THEN jsonb_build_array(jsonb_build_object('code', '5200', 'debit', -v), jsonb_build_object('code', '1200', 'credit', -v))
        ELSE jsonb_build_array(jsonb_build_object('code', '1200', 'debit', v), jsonb_build_object('code', '5200', 'credit', v)) END);
  END IF;
  UPDATE public.inventory_items SET current_stock = round(p_new_qty, 2) WHERE id = p_id;
  INSERT INTO public.inventory_stock_corrections (id, item_id, item_name, old_qty, new_qty, unit_cost, value_change, journal_id, reason)
  VALUES (cid, p_id, it.name, coalesce(it.current_stock, 0), round(p_new_qty, 2), coalesce(it.unit_cost, 0), v, jid, btrim(p_reason));
  RETURN jsonb_build_object('changed', true, 'value_change', v);
END $$;
REVOKE ALL ON FUNCTION public.inventory_set_stock(UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.inventory_set_stock(UUID, NUMERIC, TEXT) TO authenticated;
NOTIFY pgrst, 'reload schema';

-- ============ 20261224_frontdesk_day_close.sql ============
-- Front desk End of Day, built the same way as the bar's (20261126_end_of_day.sql).
--   * Each receptionist closes ONLY their own day: what they collected (rooms, deposits, services), their check-ins and check-outs.
--   * Business day = Ghana calendar day (Africa/Accra). It closes at 12:00 AM: close_overdue_frontdesk_days() closes every earlier
--     day for everybody; pg_cron runs it when available and the app runs it whenever someone opens the End of Day tab.
--   * Cash in hand is optional; over / short is recorded (the accountant's Cash-up page remains the route to the ledger).
--   * Once a receptionist has closed, no more payments can be recorded under their name that day. Only a manager can reopen it,
--     with a reason, and every close and reopen is logged.
-- Replaces the first version of this feature (frontdesk_day_closes / frontdesk_end_of_day), which is removed here.
DROP FUNCTION IF EXISTS public.frontdesk_end_of_day(NUMERIC, NUMERIC, NUMERIC, TEXT);
DROP FUNCTION IF EXISTS public.frontdesk_day_snapshot();
DROP TABLE IF EXISTS public.frontdesk_day_closes;

CREATE TABLE IF NOT EXISTS public.frontdesk_closes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_date DATE NOT NULL,
  user_id UUID NOT NULL,
  user_name TEXT,
  close_type TEXT NOT NULL CHECK (close_type IN ('manual', 'auto')),
  payments_count INTEGER NOT NULL DEFAULT 0,
  gross_total NUMERIC(14, 2) NOT NULL DEFAULT 0,
  by_method JSONB NOT NULL DEFAULT '{}'::jsonb,
  by_dept JSONB NOT NULL DEFAULT '{}'::jsonb,
  check_ins INTEGER NOT NULL DEFAULT 0,
  check_outs INTEGER NOT NULL DEFAULT 0,
  departures_due INTEGER NOT NULL DEFAULT 0,   -- guests still in house past their check-out date: carried to tomorrow
  cash_counted NUMERIC(14, 2),
  over_short NUMERIC(14, 2),
  notes TEXT,
  closed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (business_date, user_id)
);
CREATE TABLE IF NOT EXISTS public.frontdesk_close_log (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  business_date DATE NOT NULL,
  user_id UUID,
  action TEXT NOT NULL CHECK (action IN ('close', 'auto_close', 'reopen')),
  reason TEXT,
  actor UUID,
  at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.frontdesk_closes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.frontdesk_close_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS frontdesk_closes_read ON public.frontdesk_closes;
CREATE POLICY frontdesk_closes_read ON public.frontdesk_closes FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.app_is_manager() OR public.app_role() = 'accountant');
DROP POLICY IF EXISTS frontdesk_close_log_read ON public.frontdesk_close_log;
CREATE POLICY frontdesk_close_log_read ON public.frontdesk_close_log FOR SELECT TO authenticated
  USING (public.app_is_manager() OR public.app_role() = 'accountant');
REVOKE ALL ON public.frontdesk_closes, public.frontdesk_close_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.frontdesk_closes, public.frontdesk_close_log TO authenticated;

-- One receptionist's figures for one day.
CREATE OR REPLACE FUNCTION public.frontdesk_totals(p_date DATE, p_user UUID) RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH p AS (
    SELECT * FROM public.payments WHERE received_by = p_user AND business_date = p_date AND department IN ('rooms', 'deposit', 'services')
  ), m AS (SELECT method, sum(amount) AS amount FROM p GROUP BY method), d AS (SELECT department, sum(amount) AS amount FROM p GROUP BY department)
  SELECT jsonb_build_object(
    'payments_count', (SELECT count(*) FROM p),
    'gross_total', coalesce((SELECT sum(amount) FROM p), 0),
    'by_method', coalesce((SELECT jsonb_object_agg(method, round(amount, 2)) FROM m), '{}'::jsonb),
    'by_dept', coalesce((SELECT jsonb_object_agg(department, round(amount, 2)) FROM d), '{}'::jsonb),
    'check_ins', (SELECT count(*) FROM public.checkin_records WHERE checked_in_by = p_user AND public.app_business_date(created_at) = p_date),
    'check_outs', (SELECT count(*) FROM public.checkout_settlements WHERE settled_by = p_user AND public.app_business_date(created_at) = p_date),
    'departures_due', (SELECT count(*) FROM public.reservations WHERE check_out_date::DATE <= p_date AND status = 'Checked In')
  );
$$;
REVOKE ALL ON FUNCTION public.frontdesk_totals(DATE, UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.frontdesk_name_of(p_user UUID) RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(nullif(btrim(full_name), ''), (SELECT email FROM auth.users u WHERE u.id = p_user)) FROM public.user_profiles WHERE user_id = p_user
$$;
REVOKE ALL ON FUNCTION public.frontdesk_name_of(UUID) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.frontdesk_my_day() RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE uid UUID := auth.uid(); d DATE := public.app_business_date();
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  RETURN public.frontdesk_totals(d, uid) || jsonb_build_object(
    'business_date', d, 'user_id', uid, 'user_name', public.frontdesk_name_of(uid),
    'closed', EXISTS (SELECT 1 FROM public.frontdesk_closes WHERE business_date = d AND user_id = uid),
    'in_house', (SELECT count(*) FROM public.rooms WHERE status = 'Occupied'),
    'arrivals_pending', (SELECT count(*) FROM public.reservations WHERE check_in_date::DATE = d AND status IN ('Reserved', 'Confirmed')));
END $$;
REVOKE ALL ON FUNCTION public.frontdesk_my_day() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.frontdesk_my_day() TO authenticated;

CREATE OR REPLACE FUNCTION public.close_my_frontdesk_day(p_cash_counted NUMERIC DEFAULT NULL, p_notes TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE uid UUID := auth.uid(); d DATE := public.app_business_date(); t JSONB; cash NUMERIC; os NUMERIC; who TEXT; note TEXT := nullif(btrim(p_notes), '');
BEGIN
  IF uid IS NULL OR NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501'; END IF;
  IF p_cash_counted IS NOT NULL AND p_cash_counted < 0 THEN RAISE EXCEPTION 'Cash in hand cannot be negative' USING ERRCODE = '22023'; END IF;
  IF EXISTS (SELECT 1 FROM public.frontdesk_closes WHERE business_date = d AND user_id = uid) THEN RAISE EXCEPTION 'Your day is already closed' USING ERRCODE = '22023'; END IF;
  t := public.frontdesk_totals(d, uid);
  cash := coalesce((t->'by_method'->>'cash')::NUMERIC, 0);
  os := CASE WHEN p_cash_counted IS NULL THEN NULL ELSE round(p_cash_counted - cash, 2) END;
  who := public.frontdesk_name_of(uid);
  INSERT INTO public.frontdesk_closes (business_date, user_id, user_name, close_type, payments_count, gross_total, by_method, by_dept, check_ins, check_outs, departures_due, cash_counted, over_short, notes)
  VALUES (d, uid, who, 'manual', (t->>'payments_count')::INT, (t->>'gross_total')::NUMERIC, t->'by_method', t->'by_dept', (t->>'check_ins')::INT, (t->>'check_outs')::INT,
          (t->>'departures_due')::INT, p_cash_counted, os, note);
  INSERT INTO public.frontdesk_close_log (business_date, user_id, action, actor) VALUES (d, uid, 'close', uid);
  IF coalesce(os, 0) <> 0 OR note IS NOT NULL THEN
    INSERT INTO public.notifications (user_id, title, body, type, data, url)
    SELECT up.user_id, 'Front desk end of day',
      who || ' closed ' || d || '. Collected GHS ' || (t->>'gross_total')
        || CASE WHEN os IS NULL OR os = 0 THEN '' WHEN os < 0 THEN ' - cash SHORT GHS ' || (-os) ELSE ' - cash OVER GHS ' || os END
        || coalesce('. Handover: ' || note, ''),
      CASE WHEN coalesce(os, 0) = 0 THEN 'info' ELSE 'warning' END, '{}'::jsonb, '/reservations'
    FROM public.user_profiles up WHERE up.role IN ('admin', 'administrator', 'manager');
  END IF;
  RETURN jsonb_build_object('business_date', d, 'over_short', os, 'gross_total', t->'gross_total');
END $$;
REVOKE ALL ON FUNCTION public.close_my_frontdesk_day(NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_my_frontdesk_day(NUMERIC, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.reopen_frontdesk_day(p_date DATE, p_user UUID, p_reason TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can reopen a day' USING ERRCODE = '42501'; END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) < 3 THEN RAISE EXCEPTION 'Give a reason' USING ERRCODE = '22023'; END IF;
  DELETE FROM public.frontdesk_closes WHERE business_date = p_date AND user_id = p_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'That day is not closed' USING ERRCODE = '22023'; END IF;
  INSERT INTO public.frontdesk_close_log (business_date, user_id, action, reason, actor) VALUES (p_date, p_user, 'reopen', btrim(p_reason), auth.uid());
END $$;
REVOKE ALL ON FUNCTION public.reopen_frontdesk_day(DATE, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reopen_frontdesk_day(DATE, UUID, TEXT) TO authenticated;

-- Midnight is a hard cut: every earlier day (last 14) is closed for each receptionist who worked it. A day a manager reopened is left alone.
CREATE OR REPLACE FUNCTION public.close_overdue_frontdesk_days() RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r RECORD; t JSONB; n INTEGER := 0;
BEGIN
  FOR r IN
    SELECT d.business_date, d.user_id FROM (
      SELECT business_date, received_by AS user_id FROM public.payments
        WHERE received_by IS NOT NULL AND department IN ('rooms', 'deposit', 'services') AND business_date < public.app_business_date() AND business_date >= public.app_business_date() - 14
      UNION
      SELECT public.app_business_date(created_at), checked_in_by FROM public.checkin_records
        WHERE checked_in_by IS NOT NULL AND public.app_business_date(created_at) < public.app_business_date() AND created_at > now() - interval '15 days'
    ) d
    WHERE NOT EXISTS (SELECT 1 FROM public.frontdesk_closes c WHERE c.business_date = d.business_date AND c.user_id = d.user_id)
      AND NOT EXISTS (SELECT 1 FROM public.frontdesk_close_log l WHERE l.business_date = d.business_date AND l.user_id = d.user_id AND l.action = 'reopen')
  LOOP
    t := public.frontdesk_totals(r.business_date, r.user_id);
    INSERT INTO public.frontdesk_closes (business_date, user_id, user_name, close_type, payments_count, gross_total, by_method, by_dept, check_ins, check_outs, departures_due)
    VALUES (r.business_date, r.user_id, public.frontdesk_name_of(r.user_id), 'auto', (t->>'payments_count')::INT, (t->>'gross_total')::NUMERIC, t->'by_method', t->'by_dept',
            (t->>'check_ins')::INT, (t->>'check_outs')::INT, (t->>'departures_due')::INT)
    ON CONFLICT DO NOTHING;
    INSERT INTO public.frontdesk_close_log (business_date, user_id, action) VALUES (r.business_date, r.user_id, 'auto_close');
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.close_overdue_frontdesk_days() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_overdue_frontdesk_days() TO authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('frontdesk-end-of-day', '1 0 * * *', 'SELECT public.close_overdue_frontdesk_days()');
  END IF;
EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'pg_cron schedule skipped: %', SQLERRM;
END $$;

-- What was collected on a day: your own, or anyone's for a manager / accountant.
CREATE OR REPLACE FUNCTION public.frontdesk_day_payments(p_date DATE, p_user UUID DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE who UUID := coalesce(p_user, auth.uid());
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF who <> auth.uid() AND NOT (public.app_is_manager() OR public.app_role() = 'accountant') THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('at', paid_at, 'department', department, 'method', method, 'amount', amount, 'payer', payer, 'reference', reference) ORDER BY paid_at)
    FROM public.payments WHERE received_by = who AND business_date = p_date AND department IN ('rooms', 'deposit', 'services')), '[]'::jsonb);
END $$;
REVOKE ALL ON FUNCTION public.frontdesk_day_payments(DATE, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.frontdesk_day_payments(DATE, UUID) TO authenticated;

-- A receptionist who has closed cannot record more payments that day.
CREATE OR REPLACE FUNCTION public.payments_frontdesk_closed_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.received_by IS NOT NULL AND NEW.department IN ('rooms', 'deposit', 'services')
     AND EXISTS (SELECT 1 FROM public.frontdesk_closes WHERE business_date = NEW.business_date AND user_id = NEW.received_by) THEN
    RAISE EXCEPTION 'Your front desk day is closed - no more payments can be recorded for % until a manager reopens it', NEW.business_date USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS payments_frontdesk_closed ON public.payments;
CREATE TRIGGER payments_frontdesk_closed BEFORE INSERT ON public.payments FOR EACH ROW EXECUTE FUNCTION public.payments_frontdesk_closed_guard();

NOTIFY pgrst, 'reload schema';
