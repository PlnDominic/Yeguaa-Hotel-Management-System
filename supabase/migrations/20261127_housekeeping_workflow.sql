-- Housekeeping and maintenance workflow: staff do the work, the housekeeping manager signs it off.
--
--   * Tasks: staff move a task to 'Awaiting Check' when the work is done. Only the housekeeping manager (or a hotel manager
--     / admin) can set 'Completed' or take a task back out of it. Who submitted and who approved is recorded.
--   * Room cleaning: housekeepers can set a room to 'Dirty' or 'Awaiting Inspection' (new). 'Clean', 'Inspected' and
--     'Out of Service' are set by the housekeeping manager. A room waiting for inspection is not ready for check-in
--     (the existing check-in gates only accept Clean / Inspected).
--   * Maintenance tickets: staff open them and mark them 'In Progress'; only the housekeeping manager resolves or cancels.
--     Resolving puts the room back to Available but 'Awaiting Inspection', and only when no other ticket is still open on it.
--   * housekeeping_daily_report(date): the manager's end-of-day picture.

CREATE OR REPLACE FUNCTION public.app_is_housekeeping_authority() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator', 'manager', 'housekeeping_manager'), false);
$$;
GRANT EXECUTE ON FUNCTION public.app_is_housekeeping_authority() TO authenticated;

-- ---------------------------------------------------------------------------
-- Tasks
-- ---------------------------------------------------------------------------
DO $$
DECLARE c record;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint WHERE conrelid = 'public.tasks'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) ILIKE '%status%' LOOP
    EXECUTE format('ALTER TABLE public.tasks DROP CONSTRAINT %I', c.conname);
  END LOOP;
END $$;
ALTER TABLE public.tasks
  ADD CONSTRAINT tasks_status_check CHECK (status IN ('Pending', 'In Progress', 'Awaiting Check', 'Completed', 'Cancelled')),
  ADD COLUMN IF NOT EXISTS submitted_by UUID,
  ADD COLUMN IF NOT EXISTS submitted_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS completed_by UUID,
  ADD COLUMN IF NOT EXISTS completed_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.tasks_signoff_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE old_status text := CASE WHEN TG_OP = 'UPDATE' THEN OLD.status END;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_housekeeping_authority() THEN
    IF NEW.status = 'Completed' AND old_status IS DISTINCT FROM 'Completed' THEN
      RAISE EXCEPTION 'Only the housekeeping manager can mark a task Completed - send it for checking instead' USING ERRCODE = '42501';
    END IF;
    IF old_status = 'Completed' AND NEW.status <> 'Completed' THEN
      RAISE EXCEPTION 'Only the housekeeping manager can reopen a completed task' USING ERRCODE = '42501';
    END IF;
  END IF;
  IF NEW.status = 'Awaiting Check' AND old_status IS DISTINCT FROM 'Awaiting Check' THEN
    NEW.submitted_by := auth.uid(); NEW.submitted_at := now();
  END IF;
  IF NEW.status = 'Completed' AND old_status IS DISTINCT FROM 'Completed' THEN
    NEW.completed_by := auth.uid(); NEW.completed_at := now();
  ELSIF NEW.status <> 'Completed' THEN
    NEW.completed_by := NULL; NEW.completed_at := NULL;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS tasks_signoff_guard_trg ON public.tasks;
CREATE TRIGGER tasks_signoff_guard_trg BEFORE INSERT OR UPDATE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.tasks_signoff_guard();

-- ---------------------------------------------------------------------------
-- Room cleaning status
-- ---------------------------------------------------------------------------
ALTER TABLE public.rooms DROP CONSTRAINT IF EXISTS rooms_housekeeping_status_check;
ALTER TABLE public.rooms ADD CONSTRAINT rooms_housekeeping_status_check
  CHECK (housekeeping_status IN ('Clean', 'Dirty', 'Awaiting Inspection', 'Inspected', 'Out of Service'));

CREATE OR REPLACE FUNCTION public.rooms_housekeeping_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.housekeeping_status IS DISTINCT FROM OLD.housekeeping_status
     AND auth.uid() IS NOT NULL AND NOT public.app_is_housekeeping_authority()
     AND NEW.housekeeping_status NOT IN ('Dirty', 'Awaiting Inspection') THEN
    RAISE EXCEPTION 'Only the housekeeping manager can mark a room % - send it for inspection instead', NEW.housekeeping_status USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS rooms_housekeeping_guard_trg ON public.rooms;
CREATE TRIGGER rooms_housekeeping_guard_trg BEFORE UPDATE ON public.rooms
  FOR EACH ROW EXECUTE FUNCTION public.rooms_housekeeping_guard();

-- ---------------------------------------------------------------------------
-- Maintenance tickets
-- ---------------------------------------------------------------------------
ALTER TABLE public.maintenance_tickets
  ADD COLUMN IF NOT EXISTS resolved_by UUID,
  ADD COLUMN IF NOT EXISTS resolution_note TEXT;

CREATE OR REPLACE FUNCTION public.maintenance_signoff_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF auth.uid() IS NOT NULL AND NOT public.app_is_housekeeping_authority() AND NEW.status IN ('Resolved', 'Cancelled') THEN
      RAISE EXCEPTION 'A new ticket cannot start out resolved' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF auth.uid() IS NOT NULL AND NOT public.app_is_housekeeping_authority()
       AND (NEW.status IN ('Resolved', 'Cancelled') OR OLD.status IN ('Resolved', 'Cancelled')) THEN
      RAISE EXCEPTION 'Only the housekeeping manager can resolve, cancel or reopen a maintenance ticket' USING ERRCODE = '42501';
    END IF;
    IF NEW.status = 'Resolved' THEN
      NEW.resolved_at := coalesce(NEW.resolved_at, now()); NEW.resolved_by := auth.uid();
    ELSIF NEW.status NOT IN ('Resolved') THEN
      NEW.resolved_at := NULL; NEW.resolved_by := NULL;
    END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS maintenance_signoff_guard_trg ON public.maintenance_tickets;
CREATE TRIGGER maintenance_signoff_guard_trg BEFORE INSERT OR UPDATE ON public.maintenance_tickets
  FOR EACH ROW EXECUTE FUNCTION public.maintenance_signoff_guard();

-- When the last open ticket on a room is resolved or cancelled the room returns to Available, to be inspected before use.
CREATE OR REPLACE FUNCTION public.maintenance_release_room() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status IN ('Resolved', 'Cancelled') AND OLD.status NOT IN ('Resolved', 'Cancelled')
     AND NOT EXISTS (SELECT 1 FROM public.maintenance_tickets WHERE room_id = NEW.room_id AND status IN ('Open', 'In Progress') AND id <> NEW.id) THEN
    UPDATE public.rooms SET status = 'Available', housekeeping_status = 'Awaiting Inspection', updated_at = now()
     WHERE id = NEW.room_id AND status = 'Maintenance';
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS maintenance_release_room_trg ON public.maintenance_tickets;
CREATE TRIGGER maintenance_release_room_trg AFTER UPDATE OF status ON public.maintenance_tickets
  FOR EACH ROW EXECUTE FUNCTION public.maintenance_release_room();

-- ---------------------------------------------------------------------------
-- Daily report for the housekeeping manager
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.housekeeping_daily_report(p_date date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE d date := coalesce(p_date, (now() AT TIME ZONE 'Africa/Accra')::date);
BEGIN
  IF NOT public.app_is_housekeeping_authority() THEN RAISE EXCEPTION 'Only the housekeeping manager can see this report' USING ERRCODE = '42501'; END IF;
  RETURN jsonb_build_object(
    'date', d,
    'rooms_by_status', coalesce((SELECT jsonb_object_agg(s, n) FROM (SELECT coalesce(housekeeping_status, 'Clean') s, count(*) n FROM public.rooms GROUP BY 1) x), '{}'::jsonb),
    'rooms_in_maintenance', (SELECT count(*) FROM public.rooms WHERE status = 'Maintenance'),
    'tasks_completed', (SELECT count(*) FROM public.tasks WHERE (completed_at AT TIME ZONE 'Africa/Accra')::date = d),
    'tasks_awaiting_check', (SELECT count(*) FROM public.tasks WHERE status = 'Awaiting Check'),
    'tasks_open', (SELECT count(*) FROM public.tasks WHERE status IN ('Pending', 'In Progress')),
    'tickets_opened', (SELECT count(*) FROM public.maintenance_tickets WHERE (created_at AT TIME ZONE 'Africa/Accra')::date = d),
    'tickets_resolved', (SELECT count(*) FROM public.maintenance_tickets WHERE (resolved_at AT TIME ZONE 'Africa/Accra')::date = d),
    'tickets_open', (SELECT count(*) FROM public.maintenance_tickets WHERE status IN ('Open', 'In Progress')),
    'room_status_changes', (SELECT count(*) FROM public.housekeeping_log WHERE (created_at AT TIME ZONE 'Africa/Accra')::date = d)
  );
END $$;
GRANT EXECUTE ON FUNCTION public.housekeeping_daily_report(date) TO authenticated;
