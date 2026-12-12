BEGIN;

CREATE OR REPLACE FUNCTION public.check_in_reservation(p_reservation UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE booking public.reservations%ROWTYPE; room_row public.rooms%ROWTYPE; guest_row public.guests%ROWTYPE;
BEGIN
  IF public.app_notification_scope('manage_reservations', ARRAY['frontdesk']) IS NOT TRUE THEN
    RAISE EXCEPTION 'Reservation check-in access is required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO booking FROM public.reservations WHERE id = p_reservation FOR UPDATE;
  IF NOT FOUND OR booking.status NOT IN ('Reserved', 'Confirmed') THEN
    RAISE EXCEPTION 'This reservation can no longer be checked in.' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO room_row FROM public.rooms WHERE id = booking.room_id FOR UPDATE;
  IF NOT FOUND OR room_row.status = 'Maintenance' OR coalesce(room_row.housekeeping_status, 'Clean') NOT IN ('Clean', 'Inspected') THEN
    RAISE EXCEPTION 'This room is not ready for check-in.' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO guest_row FROM public.guests WHERE room = booking.room_id::TEXT AND status = 'Checked In'
    ORDER BY created_at DESC LIMIT 1 FOR UPDATE;
  IF FOUND THEN
    IF (nullif(btrim(booking.guest_email), '') IS NULL AND nullif(btrim(booking.guest_phone), '') IS NULL) OR
      lower(btrim(guest_row.name)) <> lower(btrim(booking.guest_name)) OR
      (nullif(btrim(booking.guest_email), '') IS NOT NULL AND lower(btrim(coalesce(guest_row.email,''))) <> lower(btrim(booking.guest_email))) OR
      (nullif(btrim(booking.guest_phone), '') IS NOT NULL AND btrim(coalesce(guest_row.phone,'')) <> btrim(booking.guest_phone)) THEN
      RAISE EXCEPTION 'Another guest is already checked into this room.' USING ERRCODE = '22023';
    END IF;
  ELSE
    INSERT INTO public.guests(name,email,phone,room,check_in,check_out,status,first_name,last_name,address)
    VALUES(booking.guest_name,booking.guest_email,booking.guest_phone,booking.room_id::TEXT,now(),
      greatest(booking.check_out_date,now()+interval '1 day'),'Checked In',
      split_part(btrim(booking.guest_name),' ',1),nullif(btrim(substr(btrim(booking.guest_name),length(split_part(btrim(booking.guest_name),' ',1))+1)),''),booking.special_requests)
    RETURNING * INTO guest_row;
  END IF;
  UPDATE public.reservations SET status = 'Checked In', updated_at = now() WHERE id = booking.id;
  UPDATE public.rooms SET status = 'Occupied', guest = booking.guest_name, updated_at = now() WHERE id = booking.room_id;
  RETURN jsonb_build_object('reservation_id', booking.id, 'guest_id', guest_row.id);
END $$;

REVOKE ALL ON FUNCTION public.check_in_reservation(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.check_in_reservation(UUID) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
