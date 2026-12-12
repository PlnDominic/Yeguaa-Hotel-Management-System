-- =====================================================================================
-- Charges can only be posted to a room that has a checked-in guest.
-- The bar, restaurant and service screens already list only checked-in guests, but nothing stopped a stale list,
-- a typed room number or a direct API call from putting a charge on a vacant or checked-out room, where it would be
-- stranded (check-out only collects charges made during the current stay).
--   * room_has_checked_in_guest(room)  true when a guest (or reservation) in that room is currently 'Checked In'
--   * restaurant_orders: a room-service order needs a checked-in room (checked on insert, or when the room changes)
--   * service_requests: a request for a priced service needs a checked-in room. Free requests (housekeeping,
--     maintenance, a vacant room being cleaned) are not charges and stay unrestricted.
-- Existing rows are not touched, and an order or request already on a room can still be completed, paid or
-- cancelled after the guest leaves: only creating or moving a charge is checked.
-- Safe to run more than once. Needs 20261113 (checkout security).
-- =====================================================================================

-- p_room may be a room id, a room number, or text such as 'Room 201'.
CREATE OR REPLACE FUNCTION public.room_has_checked_in_guest(p_room TEXT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  WITH k AS (SELECT regexp_replace(lower(btrim(coalesce(p_room, ''))), '^room[[:space:]]*', '') AS key)
  SELECT EXISTS (
    SELECT 1 FROM public.rooms r, k
    WHERE k.key <> '' AND (r.id::TEXT = k.key OR r.room_number::TEXT = k.key)
      AND (
        EXISTS (SELECT 1 FROM public.guests g
                 WHERE g.room IN (r.id::TEXT, r.room_number::TEXT)
                   AND lower(replace(coalesce(g.status, ''), '_', ' ')) = 'checked in')
        OR EXISTS (SELECT 1 FROM public.reservations x WHERE x.room_id = r.id AND x.status = 'Checked In')
      )
  );
$$;
REVOKE ALL ON FUNCTION public.room_has_checked_in_guest(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.room_has_checked_in_guest(TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.room_service_order_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF NEW.order_type = 'room-service' AND COALESCE(NEW.status, '') <> 'cancelled'
     AND (TG_OP = 'INSERT' OR NEW.room_number IS DISTINCT FROM OLD.room_number OR NEW.order_type IS DISTINCT FROM OLD.order_type)
     AND NOT public.room_has_checked_in_guest(NEW.room_number::TEXT) THEN
    RAISE EXCEPTION 'Room % has no checked-in guest. Charges can only be posted to rooms with a checked-in guest.', COALESCE(NEW.room_number::TEXT, '(none)')
      USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS restaurant_orders_room_guard ON public.restaurant_orders;
CREATE TRIGGER restaurant_orders_room_guard BEFORE INSERT OR UPDATE OF room_number, order_type ON public.restaurant_orders
  FOR EACH ROW EXECUTE FUNCTION public.room_service_order_guard();

CREATE OR REPLACE FUNCTION public.service_request_room_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE priced BOOLEAN;
BEGIN
  IF COALESCE(NEW.status, '') = 'Cancelled' THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND NEW.room IS NOT DISTINCT FROM OLD.room AND NEW.service_id IS NOT DISTINCT FROM OLD.service_id THEN RETURN NEW; END IF;
  SELECT COALESCE(s.price, 0) > 0 INTO priced FROM public.services s WHERE s.id = NEW.service_id;
  IF COALESCE(priced, false) AND NOT public.room_has_checked_in_guest(NEW.room) THEN
    RAISE EXCEPTION '% has no checked-in guest. A charged service can only be posted to a room with a checked-in guest.', NEW.room
      USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS service_requests_room_guard ON public.service_requests;
CREATE TRIGGER service_requests_room_guard BEFORE INSERT OR UPDATE OF room, service_id ON public.service_requests
  FOR EACH ROW EXECUTE FUNCTION public.service_request_room_guard();

NOTIFY pgrst, 'reload schema';
