-- Supermarket, department stock, inventory/menu links, bar location (from the original client/db_scripts), pool visits, avatars bucket.
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- Add selling_price and is_for_sale columns to inventory_items table
ALTER TABLE public.inventory_items 
ADD COLUMN IF NOT EXISTS selling_price DECIMAL(10, 2) DEFAULT 0.00,
ADD COLUMN IF NOT EXISTS is_for_sale BOOLEAN DEFAULT false;

-- Update existing items to have default values (optional, but good for consistency)
UPDATE public.inventory_items SET selling_price = 0.00 WHERE selling_price IS NULL;
UPDATE public.inventory_items SET is_for_sale = false WHERE is_for_sale IS NULL;

-- Create table for department level stock tracking
CREATE TABLE IF NOT EXISTS public.department_stock (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
    item_id UUID REFERENCES public.inventory_items(id) ON DELETE CASCADE,
    department_name TEXT NOT NULL, -- e.g., 'Supermarket', 'Housekeeping', 'VIP Pub'
    current_stock DECIMAL(10, 2) DEFAULT 0,
    last_updated TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()),
    UNIQUE(item_id, department_name)
);

-- Enable RLS on the new table
ALTER TABLE public.department_stock ENABLE ROW LEVEL SECURITY;

-- Create RLS policies for department_stock
CREATE POLICY "Enable read access for all authenticated users" ON public.department_stock
    FOR SELECT USING (auth.role() = 'authenticated');

CREATE POLICY "Enable insert/update for authenticated users" ON public.department_stock
    FOR ALL USING (auth.role() = 'authenticated');

-- Add department_name to inventory_transactions to track where transactions occur
ALTER TABLE public.inventory_transactions 
ADD COLUMN IF NOT EXISTS department_name TEXT DEFAULT 'Main Store';

-- Add transfer-related columns to inventory_transactions
ALTER TABLE public.inventory_transactions 
ADD COLUMN IF NOT EXISTS transfer_to TEXT, -- Destination for transfers
ADD COLUMN IF NOT EXISTS transfer_from TEXT; -- Source for transfers

-- Drop the existing check constraint
ALTER TABLE public.inventory_transactions
DROP CONSTRAINT IF EXISTS inventory_transactions_transaction_type_check;

-- Add the new check constraint with expanded values
ALTER TABLE public.inventory_transactions
ADD CONSTRAINT inventory_transactions_transaction_type_check 
CHECK (transaction_type IN (
    'purchase', 
    'consumption', 
    'adjustment', 
    'transfer_in', 
    'transfer_out', 
    'sale', 
    'return', 
    'waste'
));

ALTER TABLE public.restaurant_orders 
ADD COLUMN IF NOT EXISTS bar_location TEXT;


-- Add inventory linking fields to restaurant_menu_items table
ALTER TABLE public.restaurant_menu_items 
ADD COLUMN IF NOT EXISTS inventory_item_id UUID REFERENCES public.inventory_items(id),
ADD COLUMN IF NOT EXISTS inventory_quantity_needed FLOAT DEFAULT 1.0;

-- Create an index for faster lookups
CREATE INDEX IF NOT EXISTS idx_restaurant_menu_items_inventory_item_id ON public.restaurant_menu_items(inventory_item_id);

-- Create table for supermarket sales (receipts)
CREATE TABLE IF NOT EXISTS public.supermarket_sales (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
    receipt_number TEXT UNIQUE NOT NULL, -- e.g., RCP-20231027-001
    total_amount DECIMAL(10, 2) NOT NULL,
    payment_method TEXT NOT NULL, -- 'cash', 'card', 'room'
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()),
    created_by UUID REFERENCES auth.users(id)
);

-- Create table for supermarket sale items
CREATE TABLE IF NOT EXISTS public.supermarket_sale_items (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY,
    sale_id UUID REFERENCES public.supermarket_sales(id) ON DELETE CASCADE,
    item_id UUID REFERENCES public.inventory_items(id),
    item_name TEXT NOT NULL, -- Snapshot of name in case it changes
    quantity INTEGER NOT NULL,
    unit_price DECIMAL(10, 2) NOT NULL, -- The price at the time of sale (potentially edited)
    total_price DECIMAL(10, 2) NOT NULL
);

-- Enable RLS
ALTER TABLE public.supermarket_sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.supermarket_sale_items ENABLE ROW LEVEL SECURITY;

-- Policies
CREATE POLICY "Enable read access for authenticated users" ON public.supermarket_sales
    FOR SELECT USING (auth.role() = 'authenticated');

CREATE POLICY "Enable insert for authenticated users" ON public.supermarket_sales
    FOR INSERT WITH CHECK (auth.role() = 'authenticated');

CREATE POLICY "Enable read access for authenticated users" ON public.supermarket_sale_items
    FOR SELECT USING (auth.role() = 'authenticated');

CREATE POLICY "Enable insert for authenticated users" ON public.supermarket_sale_items
    FOR INSERT WITH CHECK (auth.role() = 'authenticated');


-- Pool day-pass visits (written by /pool and the public /pool-checkin self-service form).
CREATE TABLE IF NOT EXISTS public.pool_visits (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    guest_name TEXT NOT NULL,
    pass_type TEXT NOT NULL DEFAULT 'Adult Day Pass',
    amount DECIMAL(10, 2) NOT NULL DEFAULT 0,
    payment_method TEXT DEFAULT 'Cash',
    notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_pool_visits_created_at ON public.pool_visits(created_at DESC);
ALTER TABLE public.pool_visits ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Authenticated can manage pool visits" ON public.pool_visits;
CREATE POLICY "Authenticated can manage pool visits" ON public.pool_visits
    FOR ALL TO authenticated USING (true) WITH CHECK (true);
-- Guests scanning the QR code are not logged in: allow insert only.
DROP POLICY IF EXISTS "Enable insert for public users" ON public.pool_visits;
CREATE POLICY "Enable insert for public users" ON public.pool_visits
    FOR INSERT TO anon WITH CHECK (true);

-- Public bucket for profile pictures (+ policies).
INSERT INTO storage.buckets (id, name, public) VALUES ('avatars', 'avatars', true)
ON CONFLICT (id) DO NOTHING;
-- Drop existing policies if they exist (to avoid conflicts)
DROP POLICY IF EXISTS "Allow public access to avatars" ON storage.objects;
DROP POLICY IF EXISTS "Allow authenticated users to upload avatars" ON storage.objects;
DROP POLICY IF EXISTS "Allow users to update avatars" ON storage.objects;
DROP POLICY IF EXISTS "Allow users to delete avatars" ON storage.objects;

-- ============================================================================
-- POLICY 1: Allow public access to view avatars
-- ============================================================================
-- This policy allows anyone (authenticated or not) to view avatar images.
-- This is necessary for displaying profile pictures in the UI.
CREATE POLICY "Allow public access to avatars"
ON storage.objects
FOR SELECT
USING (bucket_id = 'avatars');

-- ============================================================================
-- POLICY 2: Allow authenticated users to upload avatars
-- ============================================================================
-- This policy allows authenticated users to upload avatar images to the
-- 'public' folder within the avatars bucket.
-- The path structure should be: public/avatar-{userId}-{timestamp}
CREATE POLICY "Allow authenticated users to upload avatars"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'avatars' AND 
  (storage.foldername(name))[1] = 'public'
);

-- ============================================================================
-- POLICY 3: Allow users to update/replace their avatars
-- ============================================================================
-- This policy allows authenticated users to update (replace) avatar images
-- they have uploaded. This uses upsert functionality.
CREATE POLICY "Allow users to update avatars"
ON storage.objects
FOR UPDATE
TO authenticated
USING (
  bucket_id = 'avatars' AND 
  (storage.foldername(name))[1] = 'public'
)
WITH CHECK (
  bucket_id = 'avatars' AND 
  (storage.foldername(name))[1] = 'public'
);

-- ============================================================================
-- POLICY 4: Allow users to delete their avatars
-- ============================================================================
-- This policy allows authenticated users to delete avatar images.
-- Note: The current implementation uses upsert, so deletion may not be
-- necessary, but it's good to have for cleanup.
CREATE POLICY "Allow users to delete avatars"
ON storage.objects
FOR DELETE
TO authenticated
USING (
  bucket_id = 'avatars' AND 
  (storage.foldername(name))[1] = 'public'
);

-- ============================================================================
-- Verification Query
-- ============================================================================
-- Run this query to verify the bucket exists and policies are set:
-- 
-- SELECT 
--   name, 
--   id, 
--   public, 
--   created_at 
-- FROM storage.buckets 
-- WHERE name = 'avatars';
--
-- To check policies:
-- SELECT * FROM pg_policies 
-- WHERE tablename = 'objects' 
-- AND schemaname = 'storage'
-- AND policyname LIKE '%avatar%';
-- ============================================================================

