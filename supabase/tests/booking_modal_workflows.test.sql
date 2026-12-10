BEGIN;

INSERT INTO auth.users (id, email)
VALUES ('98001700-0000-0000-0000-000000000001', 'qa-booking-staff@example.invalid'),
  ('98001700-0000-0000-0000-000000000003', 'qa-booking-admin@example.invalid');
INSERT INTO auth.sessions (id, user_id)
VALUES ('98001700-0000-0000-0000-000000000002', '98001700-0000-0000-0000-000000000001'),
  ('98001700-0000-0000-0000-000000000004', '98001700-0000-0000-0000-000000000003');
INSERT INTO public.user_profiles (user_id, full_name, department, role)
VALUES ('98001700-0000-0000-0000-000000000001', 'QA Booking Clerk', 'Front Desk', 'staff'),
  ('98001700-0000-0000-0000-000000000003', 'QA Schedule Admin', 'Management', 'admin');
INSERT INTO public.staff (id, first_name, last_name, email, department, position)
VALUES ('98001700-0000-0000-0000-000000000005', 'QA', 'Booking Clerk', 'qa-clerk@example.invalid', 'Front Desk', 'Clerk');
INSERT INTO public.rooms (id, room_number, type, status, price, capacity)
VALUES (980017, 980017, 'Standard', 'Available', 20, 4);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"98001700-0000-0000-0000-000000000001","session_id":"98001700-0000-0000-0000-000000000002","role":"authenticated"}', true);

INSERT INTO public.reservations (
  room_id, room_number, room_type, guest_name, check_in_date, check_out_date,
  status, room_price, adults, children, special_requests, payment_method, payment_status
) VALUES (980017, 980017, 'Standard', 'QA Booth', now(), now() + interval '1 day',
  'Reserved', 20, 2, 1, 'Synthetic request', 'Cash', 'Pending');

DO $$ BEGIN
  IF (SELECT status FROM public.rooms WHERE id = 980017) <> 'Reserved' THEN
    RAISE EXCEPTION 'A saved booking did not reserve the available room';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.reservations WHERE room_id = 980017
      AND adults = 2 AND children = 1 AND special_requests = 'Synthetic request'
      AND payment_method = 'Cash' AND payment_status = 'Pending') THEN
    RAISE EXCEPTION 'Booking details did not persist';
  END IF;
END $$;

SELECT set_config('request.jwt.claims', '{"sub":"98001700-0000-0000-0000-000000000003","session_id":"98001700-0000-0000-0000-000000000004","role":"authenticated"}', true);
INSERT INTO public.staff_schedules (
  id, staff_id, shift_date, start_time, end_time, shift_type, department, position, location, notes, is_published
) VALUES (
  '98001700-0000-0000-0000-000000000006', '98001700-0000-0000-0000-000000000005', current_date,
  '09:00', '17:00', 'training', 'Front Desk', 'Clerk', 'QA Training Desk', 'Synthetic schedule', FALSE
);

SELECT set_config('request.jwt.claims', '{"sub":"98001700-0000-0000-0000-000000000001","session_id":"98001700-0000-0000-0000-000000000002","role":"authenticated"}', true);
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM public.staff_schedules WHERE id = '98001700-0000-0000-0000-000000000006') THEN
    RAISE EXCEPTION 'An unpublished draft is visible to staff';
  END IF;
END $$;

ROLLBACK;
