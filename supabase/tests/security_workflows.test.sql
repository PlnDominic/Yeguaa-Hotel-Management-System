
-- Run after all migrations on a disposable database with Supabase Auth tables.
BEGIN;

INSERT INTO auth.users (id, email) VALUES
  ('a3010000-0000-0000-0000-000000000001', 'frontdesk@example.invalid'),
  ('a3010000-0000-0000-0000-000000000002', 'manager@example.invalid');
INSERT INTO auth.sessions (id, user_id) VALUES
  ('a3020000-0000-0000-0000-000000000001', 'a3010000-0000-0000-0000-000000000001'),
  ('a3020000-0000-0000-0000-000000000002', 'a3010000-0000-0000-0000-000000000002');
INSERT INTO public.user_profiles (user_id, full_name, department, role) VALUES
  ('a3010000-0000-0000-0000-000000000001', 'Test Front Desk', 'Front Desk', 'staff'),
  ('a3010000-0000-0000-0000-000000000002', 'Test Manager', 'Management', 'manager');
INSERT INTO public.rooms (id, room_number, type, status, price, capacity)
  VALUES (12001, 1201, 'Standard', 'Reserved', 100, 2);

DO $$
BEGIN
  IF has_function_privilege('anon', 'public.close_period(date)', 'execute')
    OR has_function_privilege('anon', 'public.reconcile_payments(date,date)', 'execute')
    OR has_function_privilege('anon', 'public.petty_cash_balance(uuid)', 'execute')
    OR has_table_privilege('authenticated', 'public.checkout_settlements', 'insert')
    OR has_table_privilege('authenticated', 'public.payments', 'insert') THEN
    RAISE EXCEPTION 'Unexpected anonymous or direct finance grant';
  END IF;
END $$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"a3010000-0000-0000-0000-000000000001","session_id":"a3020000-0000-0000-0000-000000000001","role":"authenticated"}', true);

INSERT INTO public.reservations (id, room_id, room_number, room_type, guest_name, guest_phone, check_in_date, check_out_date, status, room_price)
  VALUES ('a3030000-0000-0000-0000-000000000001', 12001, 1201, 'Standard', 'Test Guest', '0241234567',
    now() - interval '12 hours', now() + interval '12 hours', 'Reserved', 100);
INSERT INTO public.checkin_records (reservation_id, room_id, guest_name, id_type, id_number, deposit_amount, deposit_method, checked_in_by)
  VALUES ('a3030000-0000-0000-0000-000000000001', 12001, 'Test Guest', 'Passport', 'TEST-DOCUMENT', 20, 'Cash', auth.uid());
INSERT INTO public.guests (id, name, room, status, check_in, check_out)
  VALUES ('a3040000-0000-0000-0000-000000000001', 'Test Guest', '12001', 'Checked In', now() - interval '12 hours', now() + interval '12 hours');
UPDATE public.rooms SET status = 'Occupied', guest = 'Test Guest', housekeeping_status = 'Inspected',
  housekeeping_updated_at = now(), housekeeping_updated_by = auth.uid() WHERE id = 12001;
UPDATE public.reservations SET status = 'Checked In' WHERE id = 'a3030000-0000-0000-0000-000000000001';
SELECT public.send_notification_to_department('Front Desk', 'New Reservation', 'A new reservation was saved', 'info', '{}', '/reservations');
INSERT INTO public.restaurant_orders (id, room_number, status, order_type, payment_status, total_amount)
  VALUES ('a3050000-0000-0000-0000-000000000001', 1201, 'completed', 'room-service', 'unpaid', 15);
SELECT public.record_payment('restaurant', 'cash', 25);

DO $$
DECLARE quote JSONB := public.checkout_folio(12001);
BEGIN
  IF (quote->>'room_total')::NUMERIC <> 100
      OR (quote->>'extras_total')::NUMERIC <> 15
      OR (quote->>'deposit_paid')::NUMERIC <> 20 THEN
    RAISE EXCEPTION 'Folio did not account for room, service and posted deposit';
  END IF;
END $$;

INSERT INTO public.approval_requests (id, kind, subject_table, subject_id, amount, reason)
  VALUES ('a3060000-0000-0000-0000-000000000001', 'checkout_payment', 'checkout_payment:cash:',
    public.checkout_folio(12001)->>'stay_id', 95, 'Cash received at front desk');

SELECT set_config('request.jwt.claims', '{"sub":"a3010000-0000-0000-0000-000000000002","session_id":"a3020000-0000-0000-0000-000000000002","role":"authenticated"}', true);
UPDATE public.approval_requests SET status = 'approved' WHERE id = 'a3060000-0000-0000-0000-000000000001';
SELECT public.close_period((current_date - interval '2 months')::date);
SELECT public.reconcile_payments(current_date - 1, current_date);

SELECT set_config('request.jwt.claims', '{"sub":"a3010000-0000-0000-0000-000000000001","session_id":"a3020000-0000-0000-0000-000000000001","role":"authenticated"}', true);
DO $$
DECLARE
  stay UUID := (public.checkout_folio(12001)->>'stay_id')::UUID;
  settlement JSONB := public.settle_checkout(12001, stay, 0, '[]', 95, 'Cash');
  retry JSONB := public.settle_checkout(12001, stay, 0, '[]', 95, 'Cash');
BEGIN
  IF settlement->>'id' IS NULL OR settlement->>'id' IS DISTINCT FROM retry->>'id'
     OR (settlement->>'balance')::NUMERIC <> 0 THEN
    RAISE EXCEPTION 'Settlement did not clear the balance or was not idempotent';
  END IF;
END $$;

RESET ROLE;
DO $$
BEGIN
  IF (SELECT status FROM public.rooms WHERE id = 12001) <> 'Available'
     OR (SELECT housekeeping_status FROM public.rooms WHERE id = 12001) <> 'Dirty'
     OR (SELECT status FROM public.guests WHERE id = 'a3040000-0000-0000-0000-000000000001') <> 'Checked Out'
     OR (SELECT status FROM public.reservations WHERE id = 'a3030000-0000-0000-0000-000000000001') <> 'Checked Out'
     OR (SELECT payment_status FROM public.restaurant_orders WHERE id = 'a3050000-0000-0000-0000-000000000001') <> 'paid'
     OR (SELECT count(*) FROM public.housekeeping_log WHERE room_id = 12001 AND to_status = 'Dirty') <> 1
     OR (SELECT count(*) FROM public.payments WHERE source_table = 'checkout_settlements' AND amount = 95) <> 1
     OR (SELECT count(*) FROM public.gl_journals WHERE source_table = 'checkout_settlements') <> 1
     OR (SELECT count(*) FROM public.lifecycle_sms_events WHERE source_id = 'a3030000-0000-0000-0000-000000000001'
          AND event IN ('reservation_created', 'checked_in', 'checked_out') AND phone = '0241234567') <> 3
     OR (SELECT count(*) FROM public.notifications WHERE user_id = 'a3010000-0000-0000-0000-000000000001'
          AND title = 'New Reservation' AND url = '/reservations') <> 1 THEN
    RAISE EXCEPTION 'Checkout did not atomically post payment, journal and occupancy';
  END IF;
END $$;

SET LOCAL ROLE authenticated;
UPDATE public.guests SET status = 'Checked In' WHERE id = 'a3040000-0000-0000-0000-000000000001';
UPDATE public.rooms SET status = 'Occupied' WHERE id = 12001;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.checkout_settlements WHERE stay_id = (public.checkout_folio(12001)->>'stay_id')::UUID)
     OR (public.checkout_folio(12001)->>'deposit_paid')::NUMERIC <> 0 THEN
    RAISE EXCEPTION 'A returning guest reused a settled stay';
  END IF;
END $$;

ROLLBACK;
