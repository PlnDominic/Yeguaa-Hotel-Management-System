ALTER TABLE public.reservations
  ADD COLUMN IF NOT EXISTS adults INTEGER NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS children INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS special_requests TEXT,
  ADD COLUMN IF NOT EXISTS payment_method TEXT,
  ADD COLUMN IF NOT EXISTS payment_status TEXT NOT NULL DEFAULT 'Pending';

-- Couple the booking and its room status in the same transaction. Preserve
-- rooms already occupied, reserved, or out of service.
CREATE OR REPLACE FUNCTION public.mark_room_reserved_on_insert()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  UPDATE public.rooms
  SET status = 'Reserved', updated_at = now()
  WHERE id = NEW.room_id AND status = 'Available';
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.mark_room_reserved_on_insert() FROM PUBLIC;

DROP TRIGGER IF EXISTS mark_room_reserved_on_insert ON public.reservations;
CREATE TRIGGER mark_room_reserved_on_insert
AFTER INSERT OR UPDATE OF room_id ON public.reservations
FOR EACH ROW WHEN (NEW.status IN ('Reserved', 'Confirmed'))
EXECUTE FUNCTION public.mark_room_reserved_on_insert();

ALTER TABLE public.staff_schedules
  ADD COLUMN IF NOT EXISTS location TEXT,
  ADD COLUMN IF NOT EXISTS is_published BOOLEAN NOT NULL DEFAULT TRUE;

ALTER TABLE public.staff_schedules
  DROP CONSTRAINT IF EXISTS staff_schedules_shift_type_check;
ALTER TABLE public.staff_schedules
  ADD CONSTRAINT staff_schedules_shift_type_check
  CHECK (shift_type IN ('regular', 'overtime', 'holiday', 'weekend', 'night', 'on_call', 'training'));

DROP POLICY IF EXISTS "Schedules viewable by authenticated users" ON public.staff_schedules;
DROP POLICY IF EXISTS "Published schedules viewable by active staff" ON public.staff_schedules;
CREATE POLICY "Published schedules viewable by active staff" ON public.staff_schedules
  FOR SELECT TO authenticated USING (is_published AND public.app_is_active_staff());

NOTIFY pgrst, 'reload schema';
