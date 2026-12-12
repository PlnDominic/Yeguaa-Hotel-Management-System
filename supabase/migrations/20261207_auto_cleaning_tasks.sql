-- =====================================================================================
-- Housekeeping: a room that is checked out (or otherwise marked Dirty) automatically gets a cleaning task,
-- and the housekeeping team is notified. One open cleaning task per room: no duplicates.
--   * Priority is High when another guest is due to arrive in that room today or is already waiting, otherwise Medium.
--   * Rooms that are Dirty right now with no open cleaning task get one when this runs.
-- Safe to run more than once. Needs 20261127 (housekeeping workflow).
-- =====================================================================================

CREATE OR REPLACE FUNCTION public.create_cleaning_task(p_room bigint, p_reason text DEFAULT 'Guest checked out') RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.rooms; label text; prio text := 'Medium'; tid integer; users uuid[];
BEGIN
  SELECT * INTO r FROM public.rooms WHERE id = p_room;
  IF NOT FOUND THEN RETURN NULL; END IF;
  label := 'Room ' || r.room_number;
  IF EXISTS (SELECT 1 FROM public.tasks WHERE room = label AND description LIKE 'Clean %'
             AND status IN ('Pending', 'In Progress', 'Awaiting Check')) THEN RETURN NULL; END IF;
  IF EXISTS (SELECT 1 FROM public.reservations v WHERE v.room_id = p_room AND v.status IN ('Reserved', 'Confirmed')
             AND (v.check_in_date AT TIME ZONE 'Africa/Accra')::date <= (now() AT TIME ZONE 'Africa/Accra')::date) THEN prio := 'High'; END IF;
  INSERT INTO public.tasks (room, description, priority, status, due_date)
  VALUES (label, format('Clean %s (%s) - %s', label, r.type, p_reason), prio, 'Pending', now() + CASE WHEN prio = 'High' THEN interval '1 hour' ELSE interval '3 hours' END)
  RETURNING id INTO tid;
  SELECT array_agg(user_id) INTO users FROM public.user_profiles
   WHERE role IN ('housekeeping_manager', 'housekeeper', 'housekeeping') OR lower(coalesce(department, '')) LIKE '%housekeeping%';
  IF users IS NOT NULL THEN
    INSERT INTO public.notifications (user_id, title, body, type, data, url)
    SELECT u, CASE WHEN prio = 'High' THEN 'Room to clean now' ELSE 'Room to clean' END, format('%s needs cleaning - %s', label, p_reason),
           CASE WHEN prio = 'High' THEN 'warning' ELSE 'info' END, jsonb_build_object('kind', 'cleaning_task', 'task_id', tid, 'room_id', p_room), '/tasks'
    FROM unnest(users) u WHERE u IS DISTINCT FROM auth.uid();
  END IF;
  RETURN tid;
END $$;
REVOKE ALL ON FUNCTION public.create_cleaning_task(bigint, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.rooms_dirty_task() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.housekeeping_status = 'Dirty' AND OLD.housekeeping_status IS DISTINCT FROM 'Dirty' THEN
    PERFORM public.create_cleaning_task(NEW.id, CASE WHEN OLD.status = 'Occupied' OR NEW.guest IS DISTINCT FROM OLD.guest THEN 'guest checked out' ELSE 'marked dirty' END);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS rooms_dirty_task_trg ON public.rooms;
CREATE TRIGGER rooms_dirty_task_trg AFTER UPDATE OF housekeeping_status ON public.rooms FOR EACH ROW EXECUTE FUNCTION public.rooms_dirty_task();

-- Rooms already dirty with nobody assigned to clean them.
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT id FROM public.rooms WHERE housekeeping_status = 'Dirty' LOOP
    PERFORM public.create_cleaning_task(r.id, 'dirty');
  END LOOP;
END $$;
