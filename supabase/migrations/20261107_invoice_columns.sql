-- Invoice screens read/write guest_id and room_name, which the original table never had.
ALTER TABLE public.invoices ADD COLUMN IF NOT EXISTS guest_id UUID REFERENCES public.guests(id) ON DELETE SET NULL;
ALTER TABLE public.invoices ADD COLUMN IF NOT EXISTS room_name TEXT;
CREATE INDEX IF NOT EXISTS idx_invoices_guest_id ON public.invoices(guest_id);
NOTIFY pgrst, 'reload schema';
