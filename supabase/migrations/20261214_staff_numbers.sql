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
