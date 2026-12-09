-- Columns the app reads/writes that the original migrations never created
-- (they only existed in loose one-off fix scripts, or were added by hand in the old database).
ALTER TABLE public.rooms ADD COLUMN IF NOT EXISTS block VARCHAR(100) DEFAULT 'Main Block';   -- building/block filter
ALTER TABLE public.rooms ADD COLUMN IF NOT EXISTS guest TEXT;                                 -- set on check-in
CREATE INDEX IF NOT EXISTS idx_rooms_block ON public.rooms(block);

ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS room_name TEXT;                            -- display name of the room

ALTER TABLE public.user_profiles ADD COLUMN IF NOT EXISTS avatar_url TEXT;                    -- profile picture (avatars bucket)

ALTER TABLE public.access_requests ADD COLUMN IF NOT EXISTS created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE public.inventory_categories ADD COLUMN IF NOT EXISTS created_by UUID REFERENCES auth.users(id);
