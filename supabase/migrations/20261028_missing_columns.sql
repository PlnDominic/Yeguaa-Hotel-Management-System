-- Columns the app reads/writes that the original migrations never created
-- (they only existed in loose one-off fix scripts, or were added by hand in the old database).
ALTER TABLE public.rooms ADD COLUMN IF NOT EXISTS block VARCHAR(100) DEFAULT 'Main Block';   -- building/block filter
ALTER TABLE public.rooms ADD COLUMN IF NOT EXISTS guest TEXT;                                 -- set on check-in
CREATE INDEX IF NOT EXISTS idx_rooms_block ON public.rooms(block);

ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS room_name TEXT;                            -- display name of the room

ALTER TABLE public.user_profiles ADD COLUMN IF NOT EXISTS avatar_url TEXT;                    -- profile picture (avatars bucket)

ALTER TABLE public.access_requests ADD COLUMN IF NOT EXISTS created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE public.inventory_categories ADD COLUMN IF NOT EXISTS created_by UUID REFERENCES auth.users(id);

-- Staff form fields the original table never had
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS hourly_rate NUMERIC(10, 2);
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS weekly_hours NUMERIC(5, 1) DEFAULT 40;
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS emergency_contact TEXT;
ALTER TABLE public.staff ADD COLUMN IF NOT EXISTS emergency_phone TEXT;
NOTIFY pgrst, 'reload schema';
-- Invoice screens read/write guest_id and room_name, which the original table never had.
ALTER TABLE public.invoices ADD COLUMN IF NOT EXISTS guest_id UUID REFERENCES public.guests(id) ON DELETE SET NULL;
ALTER TABLE public.invoices ADD COLUMN IF NOT EXISTS room_name TEXT;
CREATE INDEX IF NOT EXISTS idx_invoices_guest_id ON public.invoices(guest_id);
NOTIFY pgrst, 'reload schema';
