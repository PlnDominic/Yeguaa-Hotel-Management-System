-- For databases that already ran 20261028: add the staff columns the form writes.
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS hourly_rate NUMERIC(10, 2);
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS weekly_hours NUMERIC(5, 1) DEFAULT 40;
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS emergency_contact TEXT;
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS emergency_phone TEXT;
NOTIFY pgrst, 'reload schema';
