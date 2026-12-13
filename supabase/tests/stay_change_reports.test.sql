\set ON_ERROR_STOP off
CREATE OR REPLACE FUNCTION public.app_is_active_staff() RETURNS BOOLEAN LANGUAGE sql AS $f$ SELECT true $f$;
INSERT INTO public.rooms (id, room_number, type, status, price, capacity) VALUES (9001, '9001', 'Std', 'Available', 100, 2);
DO $$
DECLARE rid UUID; uid UUID := gen_random_uuid(); mid UUID := gen_random_uuid(); n INT; ok BOOLEAN;
BEGIN
  INSERT INTO auth.users (id) VALUES (uid), (mid);
  INSERT INTO public.user_profiles (user_id, full_name, role) VALUES (uid, 'Ama Desk', 'receptionist'), (mid, 'Kofi Boss', 'manager');
  INSERT INTO public.reservations (room_id, room_number, room_type, guest_name, check_in_date, check_out_date, status) VALUES (9001, '9001', 'Std', 'Test Guest', current_date, current_date + 3, 'Reserved') RETURNING id INTO rid;
  PERFORM set_config('request.jwt.claim.sub', uid::text, true);
  PERFORM public.report_stay_change(rid, 'room_change', 'Air conditioner broke', '{"from":"101","to":"102"}');
  SELECT count(*) INTO n FROM public.notifications WHERE user_id = mid AND title = 'Room changed' AND body LIKE '%Air conditioner broke%';
  RAISE NOTICE '% : manager is notified with the reason', CASE WHEN n = 1 THEN 'PASS' ELSE 'FAIL' END;
  SELECT count(*) INTO n FROM public.notifications WHERE user_id = uid;
  RAISE NOTICE '% : the receptionist is not notified', CASE WHEN n = 0 THEN 'PASS' ELSE 'FAIL' END;
  SELECT count(*) INTO n FROM public.stay_change_reports WHERE reservation_id = rid AND reported_by_name = 'Ama Desk';
  RAISE NOTICE '% : a permanent record is kept', CASE WHEN n = 1 THEN 'PASS' ELSE 'FAIL' END;
  ok := false;
  BEGIN PERFORM public.report_stay_change(rid, 'checkout_shortened', 'no', '{}'); EXCEPTION WHEN OTHERS THEN ok := true; END;
  RAISE NOTICE '% : a short reason is refused', CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END;
END $$;
