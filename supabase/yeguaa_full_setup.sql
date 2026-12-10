-- ======================================================================
-- YEGUAA HMS: full database setup (all migrations in order). Paste into Supabase > SQL Editor and Run.
-- Run once on a fresh project. Afterwards run admin/create_admin_user.sql.
-- Generated from supabase/migrations/*.sql
-- ======================================================================

-- ---------------------------------------------------------------------- migrations/20250318_create_tables.sql
-- Create rooms table
CREATE TABLE IF NOT EXISTS public.rooms (
    id BIGINT PRIMARY KEY,
    room_number BIGINT NOT NULL,
    type VARCHAR(50) NOT NULL,
    status VARCHAR(50) NOT NULL DEFAULT 'Available',
    price DECIMAL(10, 2) NOT NULL,
    capacity INTEGER NOT NULL,
    amenities TEXT[] DEFAULT '{}',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

-- Add index on room_number for faster lookups
CREATE INDEX IF NOT EXISTS idx_rooms_room_number ON public.rooms(room_number);

-- Create reservations table
CREATE TABLE IF NOT EXISTS public.reservations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    room_id BIGINT NOT NULL REFERENCES public.rooms(id),
    room_number BIGINT NOT NULL,
    guest_name VARCHAR(255) NOT NULL,
    guest_email VARCHAR(255),
    guest_phone VARCHAR(50),
    check_in_date TIMESTAMP WITH TIME ZONE NOT NULL,
    check_out_date TIMESTAMP WITH TIME ZONE NOT NULL,
    status VARCHAR(50) NOT NULL DEFAULT 'Reserved',
    room_type VARCHAR(50) NOT NULL,
    room_price DECIMAL(10, 2) NOT NULL,
    notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

-- Add indexes for common queries
CREATE INDEX IF NOT EXISTS idx_reservations_room_id ON public.reservations(room_id);
CREATE INDEX IF NOT EXISTS idx_reservations_room_number ON public.reservations(room_number);
CREATE INDEX IF NOT EXISTS idx_reservations_guest_name ON public.reservations(guest_name);
CREATE INDEX IF NOT EXISTS idx_reservations_status ON public.reservations(status);
CREATE INDEX IF NOT EXISTS idx_reservations_dates ON public.reservations(check_in_date, check_out_date);

-- Create RLS policies for security
ALTER TABLE public.rooms ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.reservations ENABLE ROW LEVEL SECURITY;

-- Create policies for authenticated users
CREATE POLICY "Allow full access to authenticated users" ON public.rooms
    USING (auth.role() = 'authenticated')
    WITH CHECK (auth.role() = 'authenticated');

CREATE POLICY "Allow full access to authenticated users" ON public.reservations
    USING (auth.role() = 'authenticated')
    WITH CHECK (auth.role() = 'authenticated');

-- Grant access to anon and authenticated roles
GRANT ALL ON public.rooms TO anon, authenticated;
GRANT ALL ON public.reservations TO anon, authenticated;

-- ---------------------------------------------------------------------- migrations/20251103_a_guests.sql
-- Guests table + guest preferences (carried over from the original supabase/guests_table.sql, without the destructive DROP TABLE).
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- Create the guests table
CREATE TABLE IF NOT EXISTS public.guests (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    name TEXT NOT NULL,
    email TEXT,
    phone TEXT,
    room TEXT NOT NULL,
    check_in TIMESTAMP WITH TIME ZONE,
    check_out TIMESTAMP WITH TIME ZONE,
    status TEXT DEFAULT 'Checked In',
    first_name TEXT,
    last_name TEXT,
    date_of_birth TEXT,
    gender TEXT,
    nationality TEXT,
    region TEXT,
    address TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

-- Setup RLS (Row Level Security)
ALTER TABLE public.guests ENABLE ROW LEVEL SECURITY;

-- Create policy for users who can see all guests
CREATE POLICY "Users can view all guests" ON public.guests
    FOR SELECT
    USING (true);

-- Create policy for authenticated users to insert guests
CREATE POLICY "Authenticated users can insert guests" ON public.guests
    FOR INSERT
    WITH CHECK (auth.role() = 'authenticated');

-- Create policy for authenticated users to update guests
CREATE POLICY "Authenticated users can update guests" ON public.guests
    FOR UPDATE
    USING (auth.role() = 'authenticated');

-- Create policy for authenticated users to delete guests
CREATE POLICY "Authenticated users can delete guests" ON public.guests
    FOR DELETE
    USING (auth.role() = 'authenticated');

-- Create index for faster queries
CREATE INDEX IF NOT EXISTS guests_room_idx ON public.guests (room);
CREATE INDEX IF NOT EXISTS guests_status_idx ON public.guests (status);
CREATE INDEX IF NOT EXISTS guests_created_at_idx ON public.guests (created_at);

-- Create function to update updated_at timestamp
CREATE OR REPLACE FUNCTION public.update_guests_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Create trigger to automatically update updated_at
CREATE TRIGGER guests_updated_at_trigger
BEFORE UPDATE ON public.guests
FOR EACH ROW
EXECUTE FUNCTION public.update_guests_updated_at();

-- Add comment to the table
COMMENT ON TABLE public.guests IS 'Stores information about hotel guests'; 
CREATE INDEX IF NOT EXISTS idx_guests_room ON public.guests(room);
CREATE INDEX IF NOT EXISTS idx_guests_status ON public.guests(status);
CREATE INDEX IF NOT EXISTS idx_guests_name ON public.guests(name);
CREATE INDEX IF NOT EXISTS idx_guests_email ON public.guests(email);

-- Optional per-guest preferences (read by the Guests screen; it falls back to defaults when empty).
CREATE TABLE IF NOT EXISTS public.guest_preferences (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    guest_id UUID NOT NULL REFERENCES public.guests(id) ON DELETE CASCADE,
    preference_type TEXT,
    preference_value TEXT,
    notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_guest_preferences_guest_id ON public.guest_preferences(guest_id);
ALTER TABLE public.guest_preferences ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Authenticated can manage guest preferences" ON public.guest_preferences;
CREATE POLICY "Authenticated can manage guest preferences" ON public.guest_preferences
    FOR ALL TO authenticated USING (true) WITH CHECK (true);

-- ---------------------------------------------------------------------- migrations/20251103_core_auth_and_billing.sql
-- Core access control, user profiles, permissions, invoices and items with RLS

-- BEGIN create_tables.sql content (curated)
-- Create access_requests table
CREATE TABLE IF NOT EXISTS access_requests (
    id BIGSERIAL PRIMARY KEY,
    full_name TEXT NOT NULL,
    email TEXT NOT NULL,
    position TEXT NOT NULL,
    department TEXT NOT NULL,
    reason TEXT,
    contact_number TEXT,
    request_date TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    status TEXT DEFAULT 'pending',
    processed_by UUID REFERENCES auth.users(id),
    processed_at TIMESTAMP WITH TIME ZONE
);

-- Create permissions table
CREATE TABLE IF NOT EXISTS permissions (
    id SERIAL PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    description TEXT
);

-- Create user_profiles table
CREATE TABLE IF NOT EXISTS user_profiles (
    user_id UUID PRIMARY KEY REFERENCES auth.users(id),
    full_name TEXT,
    position TEXT,
    department TEXT,
    contact_number TEXT,
    role TEXT DEFAULT 'staff',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Create user_permissions junction table
CREATE TABLE IF NOT EXISTS user_permissions (
    id BIGSERIAL PRIMARY KEY,
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
    permission_id INTEGER REFERENCES permissions(id) ON DELETE CASCADE,
    UNIQUE(user_id, permission_id)
);

-- Default permissions
INSERT INTO permissions (name, description) VALUES
    ('manage_reservations', 'Create, update, and delete reservations'),
    ('manage_rooms', 'Manage room status and details'),
    ('manage_guests', 'Access and modify guest information'),
    ('manage_billing', 'Process payments and manage billing'),
    ('view_reports', 'Access reporting and analytics'),
    ('manage_staff', 'Manage staff accounts and permissions'),
    ('system_settings', 'Configure system settings')
ON CONFLICT (name) DO NOTHING;

-- Enable RLS
ALTER TABLE access_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_permissions ENABLE ROW LEVEL SECURITY;

-- Policies
CREATE POLICY "Anyone can insert access requests" ON access_requests FOR INSERT WITH CHECK (true);
CREATE POLICY "Admins can view access requests" ON access_requests FOR SELECT USING (
  auth.uid() IN (SELECT user_id FROM user_profiles WHERE role IN ('admin','administrator'))
);
CREATE POLICY "Admins can update access requests" ON access_requests FOR UPDATE USING (
  auth.uid() IN (SELECT user_id FROM user_profiles WHERE role IN ('admin','administrator'))
);

CREATE POLICY "Anyone can view permissions" ON permissions FOR SELECT USING (true);

CREATE POLICY "Users can view their own profiles" ON user_profiles FOR SELECT USING (auth.uid() = user_id);
CREATE POLICY "Admins can view all profiles" ON user_profiles FOR SELECT USING (
  auth.uid() IN (SELECT user_id FROM user_profiles WHERE role IN ('admin','administrator'))
);
CREATE POLICY "Admins can insert profiles" ON user_profiles FOR INSERT WITH CHECK (
  auth.uid() IN (SELECT user_id FROM user_profiles WHERE role IN ('admin','administrator')) OR auth.uid() = user_id
);
CREATE POLICY "Users can update their own profiles" ON user_profiles FOR UPDATE USING (auth.uid() = user_id);
CREATE POLICY "Admins can update any profile" ON user_profiles FOR UPDATE USING (
  auth.uid() IN (SELECT user_id FROM user_profiles WHERE role IN ('admin','administrator'))
);

CREATE POLICY "Users can view their own permissions" ON user_permissions FOR SELECT USING (auth.uid() = user_id);
CREATE POLICY "Admins can view all permissions" ON user_permissions FOR SELECT USING (
  auth.uid() IN (SELECT user_id FROM user_profiles WHERE role IN ('admin','administrator'))
);
CREATE POLICY "Admins can insert permissions" ON user_permissions FOR INSERT WITH CHECK (
  auth.uid() IN (SELECT user_id FROM user_profiles WHERE role IN ('admin','administrator'))
);
CREATE POLICY "Admins can update permissions" ON user_permissions FOR UPDATE USING (
  auth.uid() IN (SELECT user_id FROM user_profiles WHERE role IN ('admin','administrator'))
);

-- Invoices & invoice_items with RLS
CREATE TABLE IF NOT EXISTS public.invoices (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  guest_name TEXT NOT NULL,
  room_number TEXT NOT NULL,
  check_in_date TEXT NOT NULL,
  check_out_date TEXT NOT NULL,
  room_type TEXT NOT NULL DEFAULT 'Standard',
  nights INTEGER NOT NULL DEFAULT 1,
  room_rate DECIMAL(10, 2) NOT NULL DEFAULT 0,
  room_total DECIMAL(10, 2) NOT NULL DEFAULT 0,
  service_total DECIMAL(10, 2) NOT NULL DEFAULT 0,
  amount DECIMAL(10, 2) NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'Pending',
  has_service_items BOOLEAN DEFAULT FALSE,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.invoice_items (
  id BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  invoice_id BIGINT NOT NULL REFERENCES public.invoices(id) ON DELETE CASCADE,
  service_id BIGINT,
  item_name TEXT NOT NULL,
  item_price DECIMAL(10, 2) NOT NULL DEFAULT 0,
  item_date TEXT,
  item_type TEXT DEFAULT 'service',
  created_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE public.invoices ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Invoices are viewable by authenticated users" ON public.invoices FOR SELECT USING (auth.role() = 'authenticated');
CREATE POLICY "Invoices are insertable by authenticated users" ON public.invoices FOR INSERT WITH CHECK (auth.role() = 'authenticated');
CREATE POLICY "Invoices are updatable by authenticated users" ON public.invoices FOR UPDATE USING (auth.role() = 'authenticated') WITH CHECK (auth.role() = 'authenticated');
CREATE POLICY "Invoices are deletable by authenticated users" ON public.invoices FOR DELETE USING (auth.role() = 'authenticated');

ALTER TABLE public.invoice_items ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Invoice items are viewable by authenticated users" ON public.invoice_items FOR SELECT USING (auth.role() = 'authenticated');
CREATE POLICY "Invoice items are insertable by authenticated users" ON public.invoice_items FOR INSERT WITH CHECK (auth.role() = 'authenticated');
CREATE POLICY "Invoice items are updatable by authenticated users" ON public.invoice_items FOR UPDATE USING (auth.role() = 'authenticated') WITH CHECK (auth.role() = 'authenticated');
CREATE POLICY "Invoice items are deletable by authenticated users" ON public.invoice_items FOR DELETE USING (auth.role() = 'authenticated');

-- Update trigger
CREATE OR REPLACE FUNCTION update_modified_column()
RETURNS TRIGGER AS $$
BEGIN
   NEW.updated_at = NOW();
   RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER update_invoices_timestamp
BEFORE UPDATE ON public.invoices
FOR EACH ROW
EXECUTE FUNCTION update_modified_column();


-- ---------------------------------------------------------------------- migrations/20251103_enable_extensions.sql
-- Enable required extensions
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";


-- ---------------------------------------------------------------------- migrations/20251103_inventory.sql
-- Inventory module tables and policies

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

CREATE TABLE IF NOT EXISTS inventory_categories (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    name TEXT NOT NULL,
    description TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS inventory_items (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    name TEXT NOT NULL,
    description TEXT,
    category_id UUID REFERENCES inventory_categories(id),
    sku TEXT,
    unit_of_measure TEXT NOT NULL,
    minimum_stock NUMERIC(10, 2) DEFAULT 0,
    reorder_point NUMERIC(10, 2) DEFAULT 0,
    current_stock NUMERIC(10, 2) DEFAULT 0,
    unit_cost NUMERIC(10, 2) DEFAULT 0,
    supplier TEXT,
    supplier_contact TEXT,
    location TEXT,
    last_ordered_date TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS inventory_transactions (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    item_id UUID REFERENCES inventory_items(id) NOT NULL,
    transaction_type TEXT NOT NULL CHECK (transaction_type IN ('purchase','consumption','adjustment','transfer')),
    quantity NUMERIC(10, 2) NOT NULL,
    unit_price NUMERIC(10, 2),
    total_price NUMERIC(10, 2),
    reference_number TEXT,
    notes TEXT,
    department TEXT,
    performed_by UUID REFERENCES auth.users(id),
    transaction_date TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS inventory_suppliers (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    name TEXT NOT NULL,
    contact_person TEXT,
    email TEXT,
    phone TEXT,
    address TEXT,
    website TEXT,
    notes TEXT,
    is_active BOOLEAN DEFAULT TRUE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS inventory_purchase_orders (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    supplier_id UUID REFERENCES inventory_suppliers(id),
    order_date TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    expected_delivery_date TIMESTAMP WITH TIME ZONE,
    actual_delivery_date TIMESTAMP WITH TIME ZONE,
    status TEXT NOT NULL CHECK (status IN ('draft','pending','approved','ordered','received','cancelled')),
    total_amount NUMERIC(10, 2) DEFAULT 0,
    notes TEXT,
    created_by UUID REFERENCES auth.users(id),
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS inventory_purchase_order_items (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    purchase_order_id UUID REFERENCES inventory_purchase_orders(id) NOT NULL,
    item_id UUID REFERENCES inventory_items(id) NOT NULL,
    quantity NUMERIC(10, 2) NOT NULL,
    unit_price NUMERIC(10, 2) NOT NULL,
    total_price NUMERIC(10, 2) NOT NULL,
    received_quantity NUMERIC(10, 2) DEFAULT 0,
    notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

ALTER TABLE inventory_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory_suppliers ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory_purchase_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory_purchase_order_items ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Allow all authenticated users to view inventory categories" ON inventory_categories FOR SELECT TO authenticated USING (true);
CREATE POLICY "Allow staff to create inventory categories" ON inventory_categories FOR INSERT TO authenticated WITH CHECK (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);
CREATE POLICY "Allow staff to update inventory categories" ON inventory_categories FOR UPDATE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);
CREATE POLICY "Allow staff to delete inventory categories" ON inventory_categories FOR DELETE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);

CREATE POLICY "Allow all authenticated users to view inventory items" ON inventory_items FOR SELECT TO authenticated USING (true);
CREATE POLICY "Allow staff to create inventory items" ON inventory_items FOR INSERT TO authenticated WITH CHECK (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager' OR role = 'staff'))
);
CREATE POLICY "Allow staff to update inventory items" ON inventory_items FOR UPDATE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager' OR role = 'staff'))
);
CREATE POLICY "Allow staff to delete inventory items" ON inventory_items FOR DELETE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);

CREATE POLICY "Allow all authenticated users to view inventory transactions" ON inventory_transactions FOR SELECT TO authenticated USING (true);
CREATE POLICY "Allow staff to create inventory transactions" ON inventory_transactions FOR INSERT TO authenticated WITH CHECK (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager' OR role = 'staff'))
);
CREATE POLICY "Allow staff to update inventory transactions" ON inventory_transactions FOR UPDATE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);
CREATE POLICY "Allow staff to delete inventory transactions" ON inventory_transactions FOR DELETE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);

CREATE POLICY "Allow all authenticated users to view inventory suppliers" ON inventory_suppliers FOR SELECT TO authenticated USING (true);
CREATE POLICY "Allow staff to create inventory suppliers" ON inventory_suppliers FOR INSERT TO authenticated WITH CHECK (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);
CREATE POLICY "Allow staff to update inventory suppliers" ON inventory_suppliers FOR UPDATE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);
CREATE POLICY "Allow staff to delete inventory suppliers" ON inventory_suppliers FOR DELETE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);

CREATE POLICY "Allow all authenticated users to view purchase orders" ON inventory_purchase_orders FOR SELECT TO authenticated USING (true);
CREATE POLICY "Allow staff to create purchase orders" ON inventory_purchase_orders FOR INSERT TO authenticated WITH CHECK (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);
CREATE POLICY "Allow staff to update purchase orders" ON inventory_purchase_orders FOR UPDATE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);
CREATE POLICY "Allow staff to delete purchase orders" ON inventory_purchase_orders FOR DELETE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);

CREATE POLICY "Allow all authenticated users to view purchase order items" ON inventory_purchase_order_items FOR SELECT TO authenticated USING (true);
CREATE POLICY "Allow staff to create purchase order items" ON inventory_purchase_order_items FOR INSERT TO authenticated WITH CHECK (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);
CREATE POLICY "Allow staff to update purchase order items" ON inventory_purchase_order_items FOR UPDATE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);
CREATE POLICY "Allow staff to delete purchase order items" ON inventory_purchase_order_items FOR DELETE TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager'))
);

-- Stock update function & trigger
CREATE OR REPLACE FUNCTION update_inventory_stock()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.transaction_type = 'purchase' THEN
        UPDATE inventory_items SET current_stock = current_stock + NEW.quantity, updated_at = NOW() WHERE id = NEW.item_id;
    ELSIF NEW.transaction_type = 'consumption' THEN
        UPDATE inventory_items SET current_stock = current_stock - NEW.quantity, updated_at = NOW() WHERE id = NEW.item_id;
    ELSIF NEW.transaction_type = 'adjustment' THEN
        UPDATE inventory_items SET current_stock = current_stock + NEW.quantity, updated_at = NOW() WHERE id = NEW.item_id;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER inventory_transaction_trigger AFTER INSERT ON inventory_transactions FOR EACH ROW EXECUTE FUNCTION update_inventory_stock();

-- Low stock function
CREATE OR REPLACE FUNCTION get_low_stock_items()
RETURNS TABLE (
    id UUID,
    name TEXT,
    current_stock NUMERIC,
    minimum_stock NUMERIC,
    reorder_point NUMERIC,
    unit_of_measure TEXT,
    category_name TEXT
) AS $$
BEGIN
    RETURN QUERY
    SELECT i.id, i.name, i.current_stock, i.minimum_stock, i.reorder_point, i.unit_of_measure, c.name as category_name
    FROM inventory_items i LEFT JOIN inventory_categories c ON i.category_id = c.id
    WHERE i.current_stock <= i.reorder_point
    ORDER BY (i.current_stock / NULLIF(i.reorder_point, 0)) ASC;
END;
$$ LANGUAGE plpgsql;


-- ---------------------------------------------------------------------- migrations/20251103_reports.sql
-- Reports table with RLS

CREATE TABLE IF NOT EXISTS public.reports (
  id UUID PRIMARY KEY,
  name TEXT NOT NULL,
  date TIMESTAMP WITH TIME ZONE,
  type TEXT NOT NULL,
  format TEXT,
  generated_by TEXT,
  filename TEXT,
  file_content TEXT,
  preview_data TEXT,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_reports_created_at ON public.reports(created_at);
CREATE INDEX IF NOT EXISTS idx_reports_type ON public.reports(type);

ALTER TABLE public.reports ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Authenticated users can CRUD their own reports" ON public.reports
  FOR ALL
  TO authenticated
  USING (true)
  WITH CHECK (true);

CREATE POLICY "Anyone can read reports" ON public.reports
  FOR SELECT
  TO anon, authenticated
  USING (true);

COMMENT ON TABLE public.reports IS 'Stores generated reports from the hotel management system';


-- ---------------------------------------------------------------------- migrations/20251103_restaurant.sql
-- Restaurant module tables and policies

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

CREATE TABLE IF NOT EXISTS restaurant_categories (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    name TEXT NOT NULL,
    description TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS restaurant_menu_items (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    name TEXT NOT NULL,
    description TEXT,
    price NUMERIC(10, 2) NOT NULL,
    category_id UUID REFERENCES restaurant_categories(id),
    image_url TEXT,
    is_available BOOLEAN DEFAULT TRUE,
    preparation_time INTEGER,
    allergens TEXT,
    ingredients TEXT,
    is_vegetarian BOOLEAN DEFAULT FALSE,
    is_vegan BOOLEAN DEFAULT FALSE,
    is_gluten_free BOOLEAN DEFAULT FALSE,
    calories INTEGER,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS restaurant_orders (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    table_number INTEGER,
    room_number INTEGER,
    guest_id UUID REFERENCES auth.users(id),
    server_id UUID REFERENCES auth.users(id),
    status TEXT NOT NULL CHECK (status IN ('pending','preparing','ready','delivered','completed','cancelled')),
    order_type TEXT NOT NULL CHECK (order_type IN ('dine-in','room-service','takeaway')),
    special_instructions TEXT,
    total_amount NUMERIC(10, 2) DEFAULT 0,
    payment_status TEXT DEFAULT 'unpaid' CHECK (payment_status IN ('unpaid','paid')),
    payment_method TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    completed_at TIMESTAMP WITH TIME ZONE
);

CREATE TABLE IF NOT EXISTS restaurant_order_items (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    order_id UUID REFERENCES restaurant_orders(id) NOT NULL,
    menu_item_id UUID REFERENCES restaurant_menu_items(id) NOT NULL,
    quantity INTEGER NOT NULL,
    unit_price NUMERIC(10, 2) NOT NULL,
    total_price NUMERIC(10, 2) NOT NULL,
    special_instructions TEXT,
    status TEXT DEFAULT 'pending' CHECK (status IN ('pending','preparing','ready','delivered','cancelled')),
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS restaurant_tables (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    table_number INTEGER NOT NULL UNIQUE,
    capacity INTEGER NOT NULL,
    status TEXT DEFAULT 'available' CHECK (status IN ('available','occupied','reserved','maintenance')),
    location TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS restaurant_reservations (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    guest_name TEXT NOT NULL,
    guest_id UUID REFERENCES auth.users(id),
    contact_number TEXT,
    email TEXT,
    table_id UUID REFERENCES restaurant_tables(id),
    party_size INTEGER NOT NULL,
    reservation_date DATE NOT NULL,
    reservation_time TIME NOT NULL,
    special_requests TEXT,
    status TEXT DEFAULT 'confirmed' CHECK (status IN ('confirmed','seated','completed','cancelled','no-show')),
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Policies
ALTER TABLE restaurant_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE restaurant_menu_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE restaurant_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE restaurant_order_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE restaurant_tables ENABLE ROW LEVEL SECURITY;
ALTER TABLE restaurant_reservations ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Authenticated users can read restaurant categories" ON restaurant_categories FOR SELECT TO authenticated USING (true);
CREATE POLICY "Authenticated users can read menu items" ON restaurant_menu_items FOR SELECT TO authenticated USING (true);
CREATE POLICY "Authenticated users can read orders" ON restaurant_orders FOR SELECT TO authenticated USING (true);
CREATE POLICY "Authenticated users can read order items" ON restaurant_order_items FOR SELECT TO authenticated USING (true);
CREATE POLICY "Authenticated users can read tables" ON restaurant_tables FOR SELECT TO authenticated USING (true);
CREATE POLICY "Authenticated users can read reservations" ON restaurant_reservations FOR SELECT TO authenticated USING (true);

CREATE POLICY "Staff can manage restaurant categories" ON restaurant_categories FOR ALL TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager' OR role = 'staff'))
);
CREATE POLICY "Staff can manage menu items" ON restaurant_menu_items FOR ALL TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager' OR role = 'staff'))
);
CREATE POLICY "Staff can manage orders" ON restaurant_orders FOR ALL TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager' OR role = 'staff'))
);
CREATE POLICY "Staff can manage order items" ON restaurant_order_items FOR ALL TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager' OR role = 'staff'))
);
CREATE POLICY "Staff can manage tables" ON restaurant_tables FOR ALL TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager' OR role = 'staff'))
);
CREATE POLICY "Staff can manage reservations" ON restaurant_reservations FOR ALL TO authenticated USING (
    EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND (role = 'admin' OR role = 'manager' OR role = 'staff'))
);


-- ---------------------------------------------------------------------- migrations/20251103_rooms_reservations.sql
-- Rooms and Reservations with RLS

CREATE TABLE IF NOT EXISTS public.rooms (
    id BIGINT PRIMARY KEY,
    room_number BIGINT NOT NULL,
    type VARCHAR(50) NOT NULL,
    status VARCHAR(50) NOT NULL DEFAULT 'Available',
    price DECIMAL(10, 2) NOT NULL,
    capacity INTEGER NOT NULL,
    amenities TEXT[] DEFAULT '{}',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_rooms_room_number ON public.rooms(room_number);

CREATE TABLE IF NOT EXISTS public.reservations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    room_id BIGINT NOT NULL REFERENCES public.rooms(id),
    room_number BIGINT NOT NULL,
    guest_name VARCHAR(255) NOT NULL,
    guest_email VARCHAR(255),
    guest_phone VARCHAR(50),
    check_in_date TIMESTAMP WITH TIME ZONE NOT NULL,
    check_out_date TIMESTAMP WITH TIME ZONE NOT NULL,
    status VARCHAR(50) NOT NULL DEFAULT 'Reserved',
    room_type VARCHAR(50) NOT NULL,
    room_price DECIMAL(10, 2) NOT NULL,
    notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_reservations_room_id ON public.reservations(room_id);
CREATE INDEX IF NOT EXISTS idx_reservations_room_number ON public.reservations(room_number);
CREATE INDEX IF NOT EXISTS idx_reservations_guest_name ON public.reservations(guest_name);
CREATE INDEX IF NOT EXISTS idx_reservations_status ON public.reservations(status);
CREATE INDEX IF NOT EXISTS idx_reservations_dates ON public.reservations(check_in_date, check_out_date);

ALTER TABLE public.rooms ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.reservations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Allow full access to authenticated users" ON public.rooms;
CREATE POLICY "Allow full access to authenticated users" ON public.rooms
    USING (auth.role() = 'authenticated')
    WITH CHECK (auth.role() = 'authenticated');

DROP POLICY IF EXISTS "Allow full access to authenticated users" ON public.reservations;
CREATE POLICY "Allow full access to authenticated users" ON public.reservations
    USING (auth.role() = 'authenticated')
    WITH CHECK (auth.role() = 'authenticated');

GRANT ALL ON public.rooms TO anon, authenticated;
GRANT ALL ON public.reservations TO anon, authenticated;


-- ---------------------------------------------------------------------- migrations/20251103_services_tasks.sql
-- Services and Service Requests with RLS

CREATE TABLE IF NOT EXISTS services (
  id SERIAL PRIMARY KEY,
  name VARCHAR(255) NOT NULL,
  price DECIMAL(10,2) NOT NULL,
  description TEXT,
  available BOOLEAN DEFAULT TRUE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

CREATE TABLE IF NOT EXISTS service_requests (
  id SERIAL PRIMARY KEY,
  room VARCHAR(255) NOT NULL,
  service_id INTEGER REFERENCES services(id),
  service_name VARCHAR(255) NOT NULL,
  requested_by VARCHAR(255) NOT NULL,
  guest_id UUID,
  requested_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
  status VARCHAR(50) NOT NULL CHECK (status IN ('Pending', 'In Progress', 'Completed', 'Cancelled')),
  notes TEXT,
  completed_at TIMESTAMP WITH TIME ZONE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_services_name ON services(name);
CREATE INDEX IF NOT EXISTS idx_services_available ON services(available);
CREATE INDEX IF NOT EXISTS idx_service_requests_room ON service_requests(room);
CREATE INDEX IF NOT EXISTS idx_service_requests_service_id ON service_requests(service_id);
CREATE INDEX IF NOT EXISTS idx_service_requests_status ON service_requests(status);

ALTER TABLE services ENABLE ROW LEVEL SECURITY;
ALTER TABLE service_requests ENABLE ROW LEVEL SECURITY;

CREATE POLICY anon_access_services ON services FOR ALL USING (true);
CREATE POLICY anon_access_service_requests ON service_requests FOR ALL USING (true);
CREATE POLICY auth_access_services ON services FOR ALL USING (true);
CREATE POLICY auth_access_service_requests ON service_requests FOR ALL USING (true);

-- Tasks with RLS
CREATE TABLE IF NOT EXISTS tasks (
  id SERIAL PRIMARY KEY,
  room VARCHAR(255) NOT NULL,
  description TEXT NOT NULL,
  priority VARCHAR(50) NOT NULL CHECK (priority IN ('High', 'Medium', 'Low')),
  assignee VARCHAR(255),
  status VARCHAR(50) NOT NULL CHECK (status IN ('Pending', 'In Progress', 'Completed', 'Cancelled')),
  due_date TIMESTAMP WITH TIME ZONE,
  duration INTEGER,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_tasks_room ON tasks(room);
CREATE INDEX IF NOT EXISTS idx_tasks_status ON tasks(status);
CREATE INDEX IF NOT EXISTS idx_tasks_priority ON tasks(priority);

ALTER TABLE tasks ENABLE ROW LEVEL SECURITY;
CREATE POLICY anon_access ON tasks FOR ALL USING (true);
CREATE POLICY auth_access ON tasks FOR ALL USING (true);

CREATE OR REPLACE FUNCTION update_modified_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS set_services_timestamp ON services;
CREATE TRIGGER set_services_timestamp BEFORE UPDATE ON services FOR EACH ROW EXECUTE FUNCTION update_modified_column();

DROP TRIGGER IF EXISTS set_service_requests_timestamp ON service_requests;
CREATE TRIGGER set_service_requests_timestamp BEFORE UPDATE ON service_requests FOR EACH ROW EXECUTE FUNCTION update_modified_column();

DROP TRIGGER IF EXISTS set_tasks_timestamp ON tasks;
CREATE TRIGGER set_tasks_timestamp BEFORE UPDATE ON tasks FOR EACH ROW EXECUTE FUNCTION update_modified_column();


-- ---------------------------------------------------------------------- migrations/20251109_add_missing_permissions.sql
-- Migration: Add missing permissions for Restaurant, Services, Inventory, and Tasks
-- Date: 2025-11-09
-- Description: Adds permissions that were missing from the initial setup

-- Add new permissions
INSERT INTO permissions (name, description) VALUES
    -- Restaurant/Bar permissions
    ('manage_restaurant', 'Create, update, and manage restaurant/bar operations, orders, and menu'),
    ('view_restaurant', 'View restaurant orders, menu items, and tables (read-only)'),
    
    -- Services permissions
    ('manage_services', 'Create, update, and manage hotel service requests'),
    ('view_services', 'View service requests and their status (read-only)'),
    
    -- Inventory permissions
    ('manage_inventory', 'Add, update, and manage inventory items and stock levels'),
    ('view_inventory', 'View inventory items and stock levels (read-only)'),
    
    -- Tasks permissions
    ('manage_tasks', 'Create, assign, and manage staff tasks'),
    ('view_tasks', 'View assigned tasks and task status (read-only)')
ON CONFLICT (name) DO NOTHING;

-- Verify all permissions exist
DO $$
DECLARE
    permission_count INTEGER;
BEGIN
    SELECT COUNT(*) INTO permission_count FROM permissions;
    RAISE NOTICE 'Total permissions in database: %', permission_count;
    
    -- List all permissions
    RAISE NOTICE 'Current permissions:';
    FOR permission_count IN 
        SELECT id FROM permissions ORDER BY name
    LOOP
        RAISE NOTICE '  - %: %', 
            (SELECT name FROM permissions WHERE id = permission_count),
            (SELECT description FROM permissions WHERE id = permission_count);
    END LOOP;
END $$;

-- ---------------------------------------------------------------------- migrations/20251109_fix_access_requests_rls.sql
-- Migration: Fix access_requests RLS policies
-- Date: 2025-11-09
-- Description: Fixes "new row violates row-level security policy" error when submitting access requests

-- Drop existing potentially conflicting INSERT policies
DROP POLICY IF EXISTS "Anyone can insert access requests" ON access_requests;
DROP POLICY IF EXISTS "anon_insert_access_requests" ON access_requests;
DROP POLICY IF EXISTS "allow_insert_access_requests" ON access_requests;
DROP POLICY IF EXISTS "public_insert" ON access_requests;

-- Create INSERT policy that allows both anonymous and authenticated users to submit requests
CREATE POLICY "allow_access_request_submission" 
ON access_requests 
FOR INSERT 
TO public
WITH CHECK (true);

-- Ensure admins can view access requests
DROP POLICY IF EXISTS "Admins can view access requests" ON access_requests;
DROP POLICY IF EXISTS "admins_view_access_requests" ON access_requests;

CREATE POLICY "admins_view_access_requests" 
ON access_requests 
FOR SELECT 
TO authenticated
USING (
  auth.uid() IN (
    SELECT user_id 
    FROM user_profiles 
    WHERE role IN ('admin', 'administrator')
  )
);

-- Ensure admins can update access requests (approve/reject)
DROP POLICY IF EXISTS "Admins can update access requests" ON access_requests;
DROP POLICY IF EXISTS "admins_update_access_requests" ON access_requests;

CREATE POLICY "admins_update_access_requests" 
ON access_requests 
FOR UPDATE 
TO authenticated
USING (
  auth.uid() IN (
    SELECT user_id 
    FROM user_profiles 
    WHERE role IN ('admin', 'administrator')
  )
);

-- Log the result
DO $$
BEGIN
    RAISE NOTICE 'Access requests RLS policies updated successfully';
    RAISE NOTICE 'Anonymous users can now submit access requests';
    RAISE NOTICE 'Admins can view and update access requests';
END $$;

-- ---------------------------------------------------------------------- migrations/20251110_notifications.sql
-- Create notifications table
CREATE TABLE IF NOT EXISTS notifications (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    body TEXT NOT NULL,
    type TEXT DEFAULT 'info' CHECK (type IN ('info', 'success', 'warning', 'error')),
    data JSONB DEFAULT '{}',
    url TEXT DEFAULT '/',
    read BOOLEAN DEFAULT FALSE,
    read_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Create push_subscriptions table
CREATE TABLE IF NOT EXISTS push_subscriptions (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE UNIQUE,
    endpoint TEXT NOT NULL,
    keys JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Create indexes for better performance
CREATE INDEX IF NOT EXISTS idx_notifications_user_id ON notifications(user_id);
CREATE INDEX IF NOT EXISTS idx_notifications_read ON notifications(read);
CREATE INDEX IF NOT EXISTS idx_notifications_created_at ON notifications(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_push_subscriptions_user_id ON push_subscriptions(user_id);

-- Enable Row Level Security
ALTER TABLE notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE push_subscriptions ENABLE ROW LEVEL SECURITY;

-- Create RLS policies for notifications
CREATE POLICY "Users can view their own notifications"
    ON notifications FOR SELECT
    USING (auth.uid() = user_id);

CREATE POLICY "Users can update their own notifications"
    ON notifications FOR UPDATE
    USING (auth.uid() = user_id);

CREATE POLICY "Users can delete their own notifications"
    ON notifications FOR DELETE
    USING (auth.uid() = user_id);

CREATE POLICY "Authenticated users can insert notifications"
    ON notifications FOR INSERT
    WITH CHECK (auth.uid() IS NOT NULL);

-- Create RLS policies for push_subscriptions
CREATE POLICY "Users can view their own push subscriptions"
    ON push_subscriptions FOR SELECT
    USING (auth.uid() = user_id);

CREATE POLICY "Users can insert their own push subscriptions"
    ON push_subscriptions FOR INSERT
    WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update their own push subscriptions"
    ON push_subscriptions FOR UPDATE
    USING (auth.uid() = user_id);

CREATE POLICY "Users can delete their own push subscriptions"
    ON push_subscriptions FOR DELETE
    USING (auth.uid() = user_id);

-- Create function to update updated_at timestamp
CREATE OR REPLACE FUNCTION update_push_subscription_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Create trigger for updated_at
CREATE TRIGGER update_push_subscriptions_updated_at
    BEFORE UPDATE ON push_subscriptions
    FOR EACH ROW
    EXECUTE FUNCTION update_push_subscription_updated_at();

-- Grant permissions
GRANT ALL ON notifications TO authenticated;
GRANT ALL ON push_subscriptions TO authenticated;

-- Create function to send notification to multiple users
CREATE OR REPLACE FUNCTION send_notification_to_users(
    user_ids UUID[],
    notification_title TEXT,
    notification_body TEXT,
    notification_type TEXT DEFAULT 'info',
    notification_data JSONB DEFAULT '{}',
    notification_url TEXT DEFAULT '/'
)
RETURNS SETOF notifications AS $$
BEGIN
    RETURN QUERY
    INSERT INTO notifications (user_id, title, body, type, data, url)
    SELECT 
        unnest(user_ids),
        notification_title,
        notification_body,
        notification_type,
        notification_data,
        notification_url
    RETURNING *;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Create function to send notification to department
CREATE OR REPLACE FUNCTION send_notification_to_department(
    department_name TEXT,
    notification_title TEXT,
    notification_body TEXT,
    notification_type TEXT DEFAULT 'info',
    notification_data JSONB DEFAULT '{}',
    notification_url TEXT DEFAULT '/'
)
RETURNS SETOF notifications AS $$
BEGIN
    RETURN QUERY
    INSERT INTO notifications (user_id, title, body, type, data, url)
    SELECT 
        id,
        notification_title,
        notification_body,
        notification_type,
        notification_data,
        notification_url
    FROM auth.users
    WHERE raw_user_meta_data->>'department' = department_name
    RETURNING *;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Create function to send notification to role
CREATE OR REPLACE FUNCTION send_notification_to_role(
    user_role TEXT,
    notification_title TEXT,
    notification_body TEXT,
    notification_type TEXT DEFAULT 'info',
    notification_data JSONB DEFAULT '{}',
    notification_url TEXT DEFAULT '/'
)
RETURNS SETOF notifications AS $$
BEGIN
    RETURN QUERY
    INSERT INTO notifications (user_id, title, body, type, data, url)
    SELECT 
        id,
        notification_title,
        notification_body,
        notification_type,
        notification_data,
        notification_url
    FROM auth.users
    WHERE raw_user_meta_data->>'role' = user_role
    RETURNING *;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Create function to clean old notifications (older than 30 days)
CREATE OR REPLACE FUNCTION clean_old_notifications()
RETURNS INTEGER AS $$
DECLARE
    deleted_count INTEGER;
BEGIN
    DELETE FROM notifications
    WHERE created_at < NOW() - INTERVAL '30 days'
    AND read = TRUE;
    
    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    RETURN deleted_count;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Create a scheduled job to clean old notifications (if pg_cron is available)
-- SELECT cron.schedule('clean-old-notifications', '0 2 * * *', 'SELECT clean_old_notifications()');

-- ---------------------------------------------------------------------- migrations/20251110_staff_time_attendance.sql
-- ======================================================================
-- STAFF MANAGEMENT TABLES FOR YEGUAA HOTEL MANAGEMENT SYSTEM
-- ======================================================================
-- This script creates all staff-related tables
-- Run this in your Supabase SQL Editor
-- ======================================================================

-- Enable required extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- ======================================================================
-- 1. STAFF TABLE
-- ======================================================================

CREATE TABLE IF NOT EXISTS public.staff (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    first_name TEXT NOT NULL,
    last_name TEXT NOT NULL,
    name TEXT GENERATED ALWAYS AS (first_name || ' ' || last_name) STORED,
    email TEXT UNIQUE NOT NULL,
    phone TEXT,
    address TEXT,
    position TEXT NOT NULL,
    department TEXT NOT NULL,
    hire_date DATE NOT NULL DEFAULT CURRENT_DATE,
    employment_type TEXT DEFAULT 'full-time' CHECK (employment_type IN ('full-time', 'part-time', 'contract', 'intern')),
    status TEXT DEFAULT 'Active' CHECK (status IN ('Active', 'Inactive', 'On Leave', 'Terminated')),
    salary NUMERIC(10, 2),
    photo_url TEXT,
    emergency_contact_name TEXT,
    emergency_contact_phone TEXT,
    date_of_birth DATE,
    national_id TEXT,
    bank_account TEXT,
    notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Indexes for staff table
CREATE INDEX IF NOT EXISTS idx_staff_email ON public.staff(email);
CREATE INDEX IF NOT EXISTS idx_staff_user_id ON public.staff(user_id);
CREATE INDEX IF NOT EXISTS idx_staff_department ON public.staff(department);
CREATE INDEX IF NOT EXISTS idx_staff_status ON public.staff(status);
CREATE INDEX IF NOT EXISTS idx_staff_position ON public.staff(position);
CREATE INDEX IF NOT EXISTS idx_staff_name ON public.staff USING gin(to_tsvector('english', first_name || ' ' || last_name));

-- ======================================================================
-- 2. STAFF SCHEDULES TABLE
-- ======================================================================

CREATE TABLE IF NOT EXISTS public.staff_schedules (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    staff_id UUID NOT NULL REFERENCES public.staff(id) ON DELETE CASCADE,
    shift_date DATE NOT NULL,
    start_time TIME NOT NULL,
    end_time TIME NOT NULL,
    shift_type TEXT DEFAULT 'regular' CHECK (shift_type IN ('regular', 'overtime', 'night', 'weekend')),
    department TEXT NOT NULL,
    position TEXT,
    status TEXT DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'completed', 'cancelled', 'no-show')),
    notes TEXT,
    created_by UUID REFERENCES auth.users(id),
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Indexes for staff_schedules
CREATE INDEX IF NOT EXISTS idx_staff_schedules_staff_id ON public.staff_schedules(staff_id);
CREATE INDEX IF NOT EXISTS idx_staff_schedules_shift_date ON public.staff_schedules(shift_date);
CREATE INDEX IF NOT EXISTS idx_staff_schedules_department ON public.staff_schedules(department);
CREATE INDEX IF NOT EXISTS idx_staff_schedules_status ON public.staff_schedules(status);

-- ======================================================================
-- 3. TIME ENTRIES TABLE (Clock In/Out)
-- ======================================================================

CREATE TABLE IF NOT EXISTS public.time_entries (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    staff_id UUID NOT NULL REFERENCES public.staff(id) ON DELETE CASCADE,
    entry_type TEXT NOT NULL CHECK (entry_type IN ('in', 'out')),
    entry_date DATE NOT NULL DEFAULT CURRENT_DATE,
    entry_time TIME NOT NULL DEFAULT CURRENT_TIME,
    entry_timestamp TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    location TEXT,
    notes TEXT,
    ip_address TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Indexes for time_entries
CREATE INDEX IF NOT EXISTS idx_time_entries_staff_id ON public.time_entries(staff_id);
CREATE INDEX IF NOT EXISTS idx_time_entries_entry_date ON public.time_entries(entry_date);
CREATE INDEX IF NOT EXISTS idx_time_entries_entry_type ON public.time_entries(entry_type);
CREATE INDEX IF NOT EXISTS idx_time_entries_timestamp ON public.time_entries(entry_timestamp);

-- (4. staff_credentials was removed: the app never stores passwords)

-- ======================================================================
-- 5. TRAINING MODULES TABLE
-- ======================================================================

CREATE TABLE IF NOT EXISTS public.training_modules (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    title TEXT NOT NULL,
    description TEXT,
    category TEXT NOT NULL,
    duration_hours NUMERIC(5, 2),
    content TEXT,
    video_url TEXT,
    documents JSONB DEFAULT '[]'::jsonb,
    quiz_questions JSONB DEFAULT '[]'::jsonb,
    passing_score INTEGER DEFAULT 70,
    is_mandatory BOOLEAN DEFAULT FALSE,
    status TEXT DEFAULT 'active' CHECK (status IN ('active', 'draft', 'archived')),
    created_by UUID REFERENCES auth.users(id),
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Indexes for training_modules
CREATE INDEX IF NOT EXISTS idx_training_modules_category ON public.training_modules(category);
CREATE INDEX IF NOT EXISTS idx_training_modules_status ON public.training_modules(status);

-- ======================================================================
-- 6. STAFF TRAININGS TABLE (Junction Table)
-- ======================================================================

CREATE TABLE IF NOT EXISTS public.staff_trainings (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    staff_id UUID NOT NULL REFERENCES public.staff(id) ON DELETE CASCADE,
    training_module_id UUID NOT NULL REFERENCES public.training_modules(id) ON DELETE CASCADE,
    enrollment_date TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    completion_date TIMESTAMP WITH TIME ZONE,
    status TEXT DEFAULT 'not-started' CHECK (status IN ('not-started', 'in-progress', 'completed', 'failed')),
    score INTEGER,
    attempts INTEGER DEFAULT 0,
    certificate_url TEXT,
    notes TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    UNIQUE(staff_id, training_module_id)
);

-- Indexes for staff_trainings
CREATE INDEX IF NOT EXISTS idx_staff_trainings_staff_id ON public.staff_trainings(staff_id);
CREATE INDEX IF NOT EXISTS idx_staff_trainings_module_id ON public.staff_trainings(training_module_id);
CREATE INDEX IF NOT EXISTS idx_staff_trainings_status ON public.staff_trainings(status);

-- ======================================================================
-- 7. PERFORMANCE METRICS TABLE
-- ======================================================================

CREATE TABLE IF NOT EXISTS public.performance_metrics (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    staff_id UUID NOT NULL REFERENCES public.staff(id) ON DELETE CASCADE,
    review_period_start DATE NOT NULL,
    review_period_end DATE NOT NULL,
    reviewer_id UUID REFERENCES public.staff(id),
    overall_rating NUMERIC(3, 2) CHECK (overall_rating >= 0 AND overall_rating <= 5),
    punctuality_rating NUMERIC(3, 2) CHECK (punctuality_rating >= 0 AND punctuality_rating <= 5),
    quality_of_work_rating NUMERIC(3, 2) CHECK (quality_of_work_rating >= 0 AND quality_of_work_rating <= 5),
    teamwork_rating NUMERIC(3, 2) CHECK (teamwork_rating >= 0 AND teamwork_rating <= 5),
    customer_service_rating NUMERIC(3, 2) CHECK (customer_service_rating >= 0 AND customer_service_rating <= 5),
    strengths TEXT,
    areas_for_improvement TEXT,
    goals TEXT,
    comments TEXT,
    status TEXT DEFAULT 'draft' CHECK (status IN ('draft', 'submitted', 'reviewed', 'acknowledged')),
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Indexes for performance_metrics
CREATE INDEX IF NOT EXISTS idx_performance_metrics_staff_id ON public.performance_metrics(staff_id);
CREATE INDEX IF NOT EXISTS idx_performance_metrics_reviewer_id ON public.performance_metrics(reviewer_id);
CREATE INDEX IF NOT EXISTS idx_performance_metrics_period ON public.performance_metrics(review_period_start, review_period_end);

-- ======================================================================
-- 8. STAFF LEAVES TABLE
-- ======================================================================

CREATE TABLE IF NOT EXISTS public.staff_leaves (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    staff_id UUID NOT NULL REFERENCES public.staff(id) ON DELETE CASCADE,
    leave_type TEXT NOT NULL CHECK (leave_type IN ('annual', 'sick', 'personal', 'maternity', 'paternity', 'unpaid')),
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    days_count INTEGER NOT NULL,
    reason TEXT,
    status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'cancelled')),
    approved_by UUID REFERENCES public.staff(id),
    approval_date TIMESTAMP WITH TIME ZONE,
    rejection_reason TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Indexes for staff_leaves
CREATE INDEX IF NOT EXISTS idx_staff_leaves_staff_id ON public.staff_leaves(staff_id);
CREATE INDEX IF NOT EXISTS idx_staff_leaves_status ON public.staff_leaves(status);
CREATE INDEX IF NOT EXISTS idx_staff_leaves_dates ON public.staff_leaves(start_date, end_date);

-- ======================================================================
-- 9. TRIGGERS AND FUNCTIONS
-- ======================================================================

-- Update timestamp trigger function (if not exists)
CREATE OR REPLACE FUNCTION update_modified_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Apply triggers to staff tables
DROP TRIGGER IF EXISTS update_staff_timestamp ON public.staff;
CREATE TRIGGER update_staff_timestamp 
BEFORE UPDATE ON public.staff 
FOR EACH ROW 
EXECUTE FUNCTION update_modified_column();

DROP TRIGGER IF EXISTS update_staff_schedules_timestamp ON public.staff_schedules;
CREATE TRIGGER update_staff_schedules_timestamp 
BEFORE UPDATE ON public.staff_schedules 
FOR EACH ROW 
EXECUTE FUNCTION update_modified_column();

DROP TRIGGER IF EXISTS update_time_entries_timestamp ON public.time_entries;
CREATE TRIGGER update_time_entries_timestamp 
BEFORE UPDATE ON public.time_entries 
FOR EACH ROW 
EXECUTE FUNCTION update_modified_column();

DROP TRIGGER IF EXISTS update_training_modules_timestamp ON public.training_modules;
CREATE TRIGGER update_training_modules_timestamp 
BEFORE UPDATE ON public.training_modules 
FOR EACH ROW 
EXECUTE FUNCTION update_modified_column();

DROP TRIGGER IF EXISTS update_staff_trainings_timestamp ON public.staff_trainings;
CREATE TRIGGER update_staff_trainings_timestamp 
BEFORE UPDATE ON public.staff_trainings 
FOR EACH ROW 
EXECUTE FUNCTION update_modified_column();

DROP TRIGGER IF EXISTS update_performance_metrics_timestamp ON public.performance_metrics;
CREATE TRIGGER update_performance_metrics_timestamp 
BEFORE UPDATE ON public.performance_metrics 
FOR EACH ROW 
EXECUTE FUNCTION update_modified_column();

DROP TRIGGER IF EXISTS update_staff_leaves_timestamp ON public.staff_leaves;
CREATE TRIGGER update_staff_leaves_timestamp 
BEFORE UPDATE ON public.staff_leaves 
FOR EACH ROW 
EXECUTE FUNCTION update_modified_column();

-- Function to calculate work hours
CREATE OR REPLACE FUNCTION calculate_work_hours(
    p_staff_id UUID,
    p_date DATE
) RETURNS INTERVAL AS $$
DECLARE
    v_clock_in TIME;
    v_clock_out TIME;
BEGIN
    -- Get first clock in
    SELECT entry_time INTO v_clock_in
    FROM public.time_entries
    WHERE staff_id = p_staff_id 
        AND entry_date = p_date 
        AND entry_type = 'in'
    ORDER BY entry_time ASC
    LIMIT 1;
    
    -- Get last clock out
    SELECT entry_time INTO v_clock_out
    FROM public.time_entries
    WHERE staff_id = p_staff_id 
        AND entry_date = p_date 
        AND entry_type = 'out'
    ORDER BY entry_time DESC
    LIMIT 1;
    
    -- Return difference
    IF v_clock_in IS NOT NULL AND v_clock_out IS NOT NULL THEN
        RETURN v_clock_out - v_clock_in;
    ELSE
        RETURN NULL;
    END IF;
END;
$$ LANGUAGE plpgsql;

-- Function to get staff attendance summary
CREATE OR REPLACE FUNCTION get_staff_attendance_summary(
    p_staff_id UUID,
    p_start_date DATE,
    p_end_date DATE
) RETURNS TABLE (
    total_days INTEGER,
    present_days INTEGER,
    absent_days INTEGER,
    late_days INTEGER,
    total_hours INTERVAL
) AS $$
BEGIN
    RETURN QUERY
    WITH date_series AS (
        SELECT generate_series(p_start_date, p_end_date, '1 day'::interval)::date AS date
    ),
    attendance AS (
        SELECT 
            ds.date,
            CASE WHEN te.entry_date IS NOT NULL THEN 1 ELSE 0 END AS present,
            calculate_work_hours(p_staff_id, ds.date) AS hours
        FROM date_series ds
        LEFT JOIN (
            SELECT DISTINCT entry_date 
            FROM public.time_entries 
            WHERE staff_id = p_staff_id
        ) te ON ds.date = te.entry_date
    )
    SELECT 
        COUNT(*)::INTEGER AS total_days,
        SUM(present)::INTEGER AS present_days,
        (COUNT(*) - SUM(present))::INTEGER AS absent_days,
        0::INTEGER AS late_days,
        SUM(hours) AS total_hours
    FROM attendance;
END;
$$ LANGUAGE plpgsql;

-- ======================================================================
-- 10. ROW LEVEL SECURITY POLICIES
-- ======================================================================

-- Enable RLS on all staff tables
ALTER TABLE public.staff ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_schedules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.time_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.training_modules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_trainings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.performance_metrics ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.staff_leaves ENABLE ROW LEVEL SECURITY;

-- Staff table policies
CREATE POLICY "Staff viewable by authenticated users" ON public.staff
    FOR SELECT TO authenticated USING (true);

CREATE POLICY "Staff manageable by admins" ON public.staff
    FOR ALL TO authenticated
    USING (
        EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    )
    WITH CHECK (
        EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

CREATE POLICY "Staff can update own record" ON public.staff
    FOR UPDATE TO authenticated
    USING (user_id = auth.uid())
    WITH CHECK (user_id = auth.uid());

-- Staff schedules policies
CREATE POLICY "Schedules viewable by authenticated users" ON public.staff_schedules
    FOR SELECT TO authenticated USING (true);

CREATE POLICY "Schedules manageable by managers" ON public.staff_schedules
    FOR ALL TO authenticated
    USING (
        EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

-- Time entries policies
CREATE POLICY "Time entries viewable by authenticated users" ON public.time_entries
    FOR SELECT TO authenticated USING (true);

CREATE POLICY "Users can insert their own time entries" ON public.time_entries
    FOR INSERT TO authenticated
    WITH CHECK (
        staff_id IN (SELECT id FROM public.staff WHERE user_id = auth.uid())
        OR EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

CREATE POLICY "Users can update their own time entries" ON public.time_entries
    FOR UPDATE TO authenticated
    USING (
        staff_id IN (SELECT id FROM public.staff WHERE user_id = auth.uid())
        OR EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

-- Training modules policies
CREATE POLICY "Training modules viewable by authenticated users" ON public.training_modules
    FOR SELECT TO authenticated USING (true);

CREATE POLICY "Training modules manageable by admins" ON public.training_modules
    FOR ALL TO authenticated
    USING (
        EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

-- Staff trainings policies
CREATE POLICY "Staff trainings viewable by authenticated users" ON public.staff_trainings
    FOR SELECT TO authenticated USING (true);

CREATE POLICY "Staff trainings manageable by admins and self" ON public.staff_trainings
    FOR ALL TO authenticated
    USING (
        staff_id IN (SELECT id FROM public.staff WHERE user_id = auth.uid())
        OR EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

-- Performance metrics policies
CREATE POLICY "Performance metrics viewable by staff and managers" ON public.performance_metrics
    FOR SELECT TO authenticated
    USING (
        staff_id IN (SELECT id FROM public.staff WHERE user_id = auth.uid())
        OR reviewer_id IN (SELECT id FROM public.staff WHERE user_id = auth.uid())
        OR EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

CREATE POLICY "Performance metrics manageable by managers" ON public.performance_metrics
    FOR ALL TO authenticated
    USING (
        EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

-- Staff leaves policies
CREATE POLICY "Staff leaves viewable by staff and managers" ON public.staff_leaves
    FOR SELECT TO authenticated
    USING (
        staff_id IN (SELECT id FROM public.staff WHERE user_id = auth.uid())
        OR EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

CREATE POLICY "Staff can request leaves" ON public.staff_leaves
    FOR INSERT TO authenticated
    WITH CHECK (
        staff_id IN (SELECT id FROM public.staff WHERE user_id = auth.uid())
    );

CREATE POLICY "Managers can manage all leaves" ON public.staff_leaves
    FOR ALL TO authenticated
    USING (
        EXISTS (SELECT 1 FROM user_profiles WHERE user_id = auth.uid() AND role IN ('admin', 'administrator', 'manager'))
    );

-- ======================================================================

-- ---------------------------------------------------------------------- migrations/20251110_user_settings.sql
-- Create user_settings table to store user preferences, notifications, and security settings
-- This table stores user-specific settings that persist across sessions

CREATE TABLE IF NOT EXISTS user_settings (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE UNIQUE NOT NULL,
  
  -- Preferences
  language TEXT DEFAULT 'English',
  timezone TEXT DEFAULT 'GMT+0',
  date_format TEXT DEFAULT 'MM/DD/YYYY', -- stored as date_format in DB, mapped to dateFormat in code
  time_format TEXT DEFAULT '12-hour', -- stored as time_format in DB, mapped to timeFormat in code
  currency TEXT DEFAULT 'GHS',
  theme TEXT DEFAULT 'light', -- light or dark
  
  -- Notifications (stored as JSONB for flexibility)
  notifications JSONB DEFAULT '{
    "email": true,
    "sms": false,
    "browser": true,
    "app": true
  }'::jsonb,
  
  -- Security settings
  two_factor_enabled BOOLEAN DEFAULT false,
  session_timeout TEXT DEFAULT '30 minutes',
  
  -- Metadata
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Create index for faster lookups
CREATE INDEX IF NOT EXISTS idx_user_settings_user_id ON user_settings(user_id);

-- Enable Row Level Security
ALTER TABLE user_settings ENABLE ROW LEVEL SECURITY;

-- RLS Policies
-- Users can view their own settings
CREATE POLICY "Users can view their own settings"
ON user_settings
FOR SELECT
USING (auth.uid() = user_id);

-- Users can insert their own settings
CREATE POLICY "Users can insert their own settings"
ON user_settings
FOR INSERT
WITH CHECK (auth.uid() = user_id);

-- Users can update their own settings
CREATE POLICY "Users can update their own settings"
ON user_settings
FOR UPDATE
USING (auth.uid() = user_id)
WITH CHECK (auth.uid() = user_id);

-- Function to update updated_at timestamp
CREATE OR REPLACE FUNCTION update_user_settings_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Trigger to automatically update updated_at
CREATE TRIGGER update_user_settings_updated_at
BEFORE UPDATE ON user_settings
FOR EACH ROW
EXECUTE FUNCTION update_user_settings_updated_at();

-- Create a function to get or create user settings
CREATE OR REPLACE FUNCTION get_or_create_user_settings(p_user_id UUID)
RETURNS user_settings AS $$
DECLARE
  v_settings user_settings;
BEGIN
  -- Try to get existing settings
  SELECT * INTO v_settings
  FROM user_settings
  WHERE user_id = p_user_id;
  
  -- If no settings exist, create default ones
  IF NOT FOUND THEN
    INSERT INTO user_settings (user_id)
    VALUES (p_user_id)
    RETURNING * INTO v_settings;
  END IF;
  
  RETURN v_settings;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- ---------------------------------------------------------------------- migrations/20251111_inventory_requests.sql
-- Create inventory_requests table
CREATE TABLE IF NOT EXISTS inventory_requests (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    requested_by UUID REFERENCES auth.users(id),
    requester_name TEXT NOT NULL,
    department TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'fulfilled', 'rejected')),
    notes TEXT,
    approved_by UUID REFERENCES auth.users(id),
    approved_at TIMESTAMP WITH TIME ZONE,
    fulfilled_by UUID REFERENCES auth.users(id),
    fulfilled_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Create inventory_request_items table
CREATE TABLE IF NOT EXISTS inventory_request_items (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    request_id UUID REFERENCES inventory_requests(id) ON DELETE CASCADE,
    item_id UUID REFERENCES inventory_items(id),
    item_name TEXT NOT NULL,
    quantity_requested NUMERIC NOT NULL,
    quantity_approved NUMERIC,
    quantity_fulfilled NUMERIC,
    unit_of_measure TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Create indexes for better performance
CREATE INDEX IF NOT EXISTS idx_inventory_requests_department ON inventory_requests(department);
CREATE INDEX IF NOT EXISTS idx_inventory_requests_status ON inventory_requests(status);
CREATE INDEX IF NOT EXISTS idx_inventory_requests_created_at ON inventory_requests(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_inventory_request_items_request_id ON inventory_request_items(request_id);

-- Enable Row Level Security
ALTER TABLE inventory_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE inventory_request_items ENABLE ROW LEVEL SECURITY;

-- Create RLS policies for inventory_requests
CREATE POLICY "Users can view their own department requests"
    ON inventory_requests FOR SELECT
    USING (
        auth.uid() = requested_by OR
        EXISTS (
            SELECT 1 FROM auth.users
            WHERE auth.users.id = auth.uid()
            AND (
                auth.users.raw_user_meta_data->>'role' = 'admin' OR
                auth.users.raw_user_meta_data->>'role' = 'manager' OR
                auth.users.raw_user_meta_data->>'department' = inventory_requests.department
            )
        )
    );

CREATE POLICY "Users can create requests for their department"
    ON inventory_requests FOR INSERT
    WITH CHECK (
        auth.uid() = requested_by AND
        EXISTS (
            SELECT 1 FROM auth.users
            WHERE auth.users.id = auth.uid()
            AND auth.users.raw_user_meta_data->>'department' = department
        )
    );

CREATE POLICY "Admins and managers can update requests"
    ON inventory_requests FOR UPDATE
    USING (
        EXISTS (
            SELECT 1 FROM auth.users
            WHERE auth.users.id = auth.uid()
            AND (
                auth.users.raw_user_meta_data->>'role' = 'admin' OR
                auth.users.raw_user_meta_data->>'role' = 'manager'
            )
        )
    );

-- Create RLS policies for inventory_request_items
CREATE POLICY "Users can view request items they have access to"
    ON inventory_request_items FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM inventory_requests
            WHERE inventory_requests.id = inventory_request_items.request_id
            AND (
                inventory_requests.requested_by = auth.uid() OR
                EXISTS (
                    SELECT 1 FROM auth.users
                    WHERE auth.users.id = auth.uid()
                    AND (
                        auth.users.raw_user_meta_data->>'role' = 'admin' OR
                        auth.users.raw_user_meta_data->>'role' = 'manager'
                    )
                )
            )
        )
    );

CREATE POLICY "Users can insert request items for their requests"
    ON inventory_request_items FOR INSERT
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM inventory_requests
            WHERE inventory_requests.id = inventory_request_items.request_id
            AND inventory_requests.requested_by = auth.uid()
        )
    );

CREATE POLICY "Admins and managers can update request items"
    ON inventory_request_items FOR UPDATE
    USING (
        EXISTS (
            SELECT 1 FROM auth.users
            WHERE auth.users.id = auth.uid()
            AND (
                auth.users.raw_user_meta_data->>'role' = 'admin' OR
                auth.users.raw_user_meta_data->>'role' = 'manager'
            )
        )
    );

-- Create function to update updated_at timestamp
CREATE OR REPLACE FUNCTION update_inventory_request_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Create trigger for updated_at
CREATE TRIGGER update_inventory_requests_updated_at
    BEFORE UPDATE ON inventory_requests
    FOR EACH ROW
    EXECUTE FUNCTION update_inventory_request_updated_at();

-- Grant permissions
GRANT ALL ON inventory_requests TO authenticated;
GRANT ALL ON inventory_request_items TO authenticated;

-- ---------------------------------------------------------------------- migrations/20251112_supermarket_pool_storage.sql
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


-- ---------------------------------------------------------------------- migrations/20261018_reservation_operations.sql
-- Reservation and room operations: availability, cancellation, maintenance, and rate plans.

ALTER TABLE public.reservations
  ADD COLUMN IF NOT EXISTS cancellation_reason TEXT,
  ADD COLUMN IF NOT EXISTS cancellation_fee DECIMAL(10, 2) DEFAULT 0,
  ADD COLUMN IF NOT EXISTS cancelled_at TIMESTAMP WITH TIME ZONE,
  ADD COLUMN IF NOT EXISTS no_show_at TIMESTAMP WITH TIME ZONE;

CREATE TABLE IF NOT EXISTS public.maintenance_tickets (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  room_id BIGINT NOT NULL REFERENCES public.rooms(id),
  title VARCHAR(200) NOT NULL,
  description TEXT,
  priority VARCHAR(20) NOT NULL DEFAULT 'Medium' CHECK (priority IN ('Low', 'Medium', 'High', 'Urgent')),
  status VARCHAR(20) NOT NULL DEFAULT 'Open' CHECK (status IN ('Open', 'In Progress', 'Resolved', 'Cancelled')),
  assigned_to UUID REFERENCES auth.users(id),
  created_by UUID REFERENCES auth.users(id),
  resolved_at TIMESTAMP WITH TIME ZONE,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_maintenance_tickets_room ON public.maintenance_tickets(room_id);
CREATE INDEX IF NOT EXISTS idx_maintenance_tickets_status ON public.maintenance_tickets(status);

CREATE TABLE IF NOT EXISTS public.rate_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name VARCHAR(100) UNIQUE NOT NULL,
  description TEXT,
  base_rate DECIMAL(10, 2) NOT NULL DEFAULT 0,
  meal_plan VARCHAR(50) NOT NULL DEFAULT 'Room Only',
  min_nights INTEGER NOT NULL DEFAULT 1,
  max_nights INTEGER,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.cancellation_policies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name VARCHAR(100) UNIQUE NOT NULL,
  days_before_checkin INTEGER NOT NULL DEFAULT 0,
  fee_percent DECIMAL(5, 2) NOT NULL DEFAULT 0,
  description TEXT,
  is_active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

ALTER TABLE public.maintenance_tickets ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rate_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cancellation_policies ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Authenticated users can manage maintenance tickets" ON public.maintenance_tickets;
CREATE POLICY "Authenticated users can manage maintenance tickets" ON public.maintenance_tickets
  FOR ALL TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Authenticated users can manage rate plans" ON public.rate_plans;
CREATE POLICY "Authenticated users can manage rate plans" ON public.rate_plans
  FOR ALL TO authenticated USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Authenticated users can manage cancellation policies" ON public.cancellation_policies;
CREATE POLICY "Authenticated users can manage cancellation policies" ON public.cancellation_policies
  FOR ALL TO authenticated USING (true) WITH CHECK (true);

GRANT ALL ON public.maintenance_tickets TO authenticated;
GRANT ALL ON public.rate_plans TO authenticated;
GRANT ALL ON public.cancellation_policies TO authenticated;

INSERT INTO public.rate_plans (name, description, base_rate, meal_plan)
VALUES
  ('Standard Flexible', 'Flexible booking with standard cancellation terms', 0, 'Room Only'),
  ('Advance Purchase', 'Discounted non-refundable rate', 0, 'Room Only')
ON CONFLICT (name) DO NOTHING;

INSERT INTO public.cancellation_policies (name, days_before_checkin, fee_percent, description)
VALUES
  ('Standard', 2, 0, 'Free cancellation at least two days before check-in'),
  ('Late Cancellation', 1, 50, 'Fifty percent of one night for late cancellation'),
  ('No Refund', 0, 100, 'Full first-night charge for same-day cancellation or no-show')
ON CONFLICT (name) DO NOTHING;

-- ---------------------------------------------------------------------- migrations/20261019_operations_phase2.sql
-- Operations phase 2: race-safe availability (#1), waitlist (#4), housekeeping (#6),
-- check-in validation records (#7) and check-out settlement (#8).

-- ---------------------------------------------------------------------------
-- #1 Database-level overlap protection
-- ---------------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS btree_gist;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'reservations_no_overlap') THEN
    RETURN;
  END IF;

  -- Existing double-bookings would make the constraint fail; report instead of aborting.
  IF EXISTS (
    SELECT 1
    FROM public.reservations a
    JOIN public.reservations b
      ON a.id < b.id
     AND a.room_id = b.room_id
     AND a.status IN ('Reserved', 'Confirmed', 'Checked In')
     AND b.status IN ('Reserved', 'Confirmed', 'Checked In')
     AND tstzrange(a.check_in_date, a.check_out_date, '[)') && tstzrange(b.check_in_date, b.check_out_date, '[)')
  ) THEN
    RAISE NOTICE 'reservations_no_overlap NOT created: overlapping active reservations exist. Resolve them (see query in this migration) and re-run.';
  ELSE
    ALTER TABLE public.reservations
      ADD CONSTRAINT reservations_no_overlap
      EXCLUDE USING gist (
        room_id WITH =,
        tstzrange(check_in_date, check_out_date, '[)') WITH &&
      ) WHERE (status IN ('Reserved', 'Confirmed', 'Checked In'));
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- #6 Housekeeping lifecycle
-- ---------------------------------------------------------------------------
ALTER TABLE public.rooms
  ADD COLUMN IF NOT EXISTS housekeeping_status VARCHAR(30) NOT NULL DEFAULT 'Clean',
  ADD COLUMN IF NOT EXISTS housekeeping_updated_at TIMESTAMP WITH TIME ZONE,
  ADD COLUMN IF NOT EXISTS housekeeping_updated_by UUID REFERENCES auth.users(id);

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'rooms_housekeeping_status_check') THEN
    ALTER TABLE public.rooms
      ADD CONSTRAINT rooms_housekeeping_status_check
      CHECK (housekeeping_status IN ('Clean', 'Dirty', 'Inspected', 'Out of Service'));
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.housekeeping_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  room_id BIGINT NOT NULL REFERENCES public.rooms(id),
  from_status VARCHAR(30),
  to_status VARCHAR(30) NOT NULL,
  note TEXT,
  changed_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_housekeeping_log_room ON public.housekeeping_log(room_id, created_at DESC);

-- ---------------------------------------------------------------------------
-- #4 Waitlist
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.waitlist_entries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  guest_name VARCHAR(255) NOT NULL,
  guest_phone VARCHAR(50),
  guest_email VARCHAR(255),
  room_type VARCHAR(50),
  check_in_date DATE NOT NULL,
  check_out_date DATE NOT NULL,
  adults INTEGER NOT NULL DEFAULT 1,
  children INTEGER NOT NULL DEFAULT 0,
  priority SMALLINT NOT NULL DEFAULT 3 CHECK (priority BETWEEN 1 AND 5),
  status VARCHAR(20) NOT NULL DEFAULT 'Waiting' CHECK (status IN ('Waiting', 'Converted', 'Cancelled', 'Expired')),
  notes TEXT,
  converted_reservation_id UUID,
  created_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT now(),
  CHECK (check_out_date > check_in_date)
);
CREATE INDEX IF NOT EXISTS idx_waitlist_status_priority ON public.waitlist_entries(status, priority, created_at);

-- ---------------------------------------------------------------------------
-- #7 Check-in validation records (reservation rows are removed at check-in,
-- so the validation evidence is kept here)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.checkin_records (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  reservation_id UUID,
  room_id BIGINT REFERENCES public.rooms(id),
  guest_name VARCHAR(255) NOT NULL,
  guest_phone VARCHAR(50),
  guest_email VARCHAR(255),
  id_type VARCHAR(50) NOT NULL,
  id_number VARCHAR(100) NOT NULL,
  deposit_amount DECIMAL(10, 2) NOT NULL DEFAULT 0,
  payment_confirmed BOOLEAN NOT NULL DEFAULT false,
  policy_acknowledged BOOLEAN NOT NULL DEFAULT false,
  override_reason TEXT,
  checked_in_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_checkin_records_room ON public.checkin_records(room_id, created_at DESC);

-- ---------------------------------------------------------------------------
-- #8 Check-out settlement
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.checkout_settlements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  room_id BIGINT REFERENCES public.rooms(id),
  guest_name VARCHAR(255) NOT NULL,
  check_in_date TIMESTAMP WITH TIME ZONE,
  check_out_date TIMESTAMP WITH TIME ZONE,
  nights INTEGER NOT NULL DEFAULT 1,
  room_rate DECIMAL(10, 2) NOT NULL DEFAULT 0,
  room_total DECIMAL(10, 2) NOT NULL DEFAULT 0,
  late_checkout_fee DECIMAL(10, 2) NOT NULL DEFAULT 0,
  extras JSONB NOT NULL DEFAULT '[]'::jsonb,
  extras_total DECIMAL(10, 2) NOT NULL DEFAULT 0,
  deposit_paid DECIMAL(10, 2) NOT NULL DEFAULT 0,
  payment_received DECIMAL(10, 2) NOT NULL DEFAULT 0,
  payment_method VARCHAR(50),
  total_due DECIMAL(10, 2) NOT NULL DEFAULT 0,
  balance DECIMAL(10, 2) NOT NULL DEFAULT 0,
  settled_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_checkout_settlements_room ON public.checkout_settlements(room_id, created_at DESC);

-- ---------------------------------------------------------------------------
-- RLS (matches the existing operations tables: authenticated staff)
-- ---------------------------------------------------------------------------
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['housekeeping_log', 'waitlist_entries', 'checkin_records', 'checkout_settlements']
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS "Authenticated users can manage %1$s" ON public.%1$I', t);
    EXECUTE format('CREATE POLICY "Authenticated users can manage %1$s" ON public.%1$I FOR ALL TO authenticated USING (true) WITH CHECK (true)', t);
    EXECUTE format('GRANT ALL ON public.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------- migrations/20261020_guest_profiles.sql
-- Guest profiles (#16), notes/preferences, and SMS retry tracking (#19/#20).
-- Profiles themselves are derived from the guests/reservations tables;
-- this adds the staff-entered data that has no other home.

CREATE TABLE IF NOT EXISTS public.guest_profiles (
  guest_key TEXT PRIMARY KEY,
  display_name TEXT,
  preferences TEXT,
  vip BOOLEAN NOT NULL DEFAULT false,
  updated_by UUID REFERENCES auth.users(id),
  updated_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.guest_notes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  guest_key TEXT NOT NULL,
  note TEXT NOT NULL,
  created_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMP WITH TIME ZONE DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_guest_notes_key ON public.guest_notes(guest_key, created_at DESC);

-- Retried SMS point back at the failed original (table is created by sms_logs_migration.sql)
ALTER TABLE IF EXISTS public.sms_logs ADD COLUMN IF NOT EXISTS retry_of UUID;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['guest_profiles', 'guest_notes']
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS "Authenticated users can manage %1$s" ON public.%1$I', t);
    EXECUTE format('CREATE POLICY "Authenticated users can manage %1$s" ON public.%1$I FOR ALL TO authenticated USING (true) WITH CHECK (true)', t);
    EXECUTE format('GRANT ALL ON public.%I TO authenticated', t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------- migrations/20261022_authorization.sql
-- #44 Server-side authorization at the database layer.
-- The browser talks to Supabase directly, so role rules must live in Postgres.
--  1. Staff can no longer promote themselves (role/department/permissions are admin-only).
--  2. RESTRICTIVE policies on privileged writes: they are ANDed with every other policy,
--     so older permissive policies elsewhere in the project cannot bypass them.
-- Service-role requests (server code with SUPABASE_SERVICE_KEY) bypass RLS as usual.

-- ---------------------------------------------------------------------------
-- Role helpers (SECURITY DEFINER so they can read user_profiles under RLS)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.app_role()
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT role FROM public.user_profiles WHERE user_id = auth.uid() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.app_is_admin()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator'), false);
$$;

CREATE OR REPLACE FUNCTION public.app_is_manager()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator', 'manager'), false);
$$;

GRANT EXECUTE ON FUNCTION public.app_role(), public.app_is_admin(), public.app_is_manager() TO authenticated;

-- ---------------------------------------------------------------------------
-- 1. Privilege-escalation guard on user_profiles
--    Existing policies let users update their own row (any column) and insert
--    their own profile with any role. This trigger closes that hole.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_user_profile_privileges()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  -- Service role / internal triggers have no auth.uid(); admins may change anything.
  IF auth.uid() IS NULL OR public.app_is_admin() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.user_id IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'Only administrators can create profiles for other users' USING ERRCODE = '42501';
    END IF;
    NEW.role := 'staff';  -- a self-created profile always starts as plain staff
    RETURN NEW;
  END IF;

  -- UPDATE by a non-admin: privileged columns must not change.
  -- to_jsonb() keeps this working even if an optional column (e.g. permissions) is absent.
  IF NEW.user_id IS DISTINCT FROM OLD.user_id
     OR to_jsonb(NEW) -> 'role' IS DISTINCT FROM to_jsonb(OLD) -> 'role'
     OR to_jsonb(NEW) -> 'department' IS DISTINCT FROM to_jsonb(OLD) -> 'department'
     OR to_jsonb(NEW) -> 'permissions' IS DISTINCT FROM to_jsonb(OLD) -> 'permissions' THEN
    RAISE EXCEPTION 'Only administrators can change role, department or permissions' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS guard_user_profile_privileges ON public.user_profiles;
CREATE TRIGGER guard_user_profile_privileges
  BEFORE INSERT OR UPDATE ON public.user_profiles
  FOR EACH ROW EXECUTE FUNCTION public.guard_user_profile_privileges();

-- Only admins may delete profiles or edit explicit permissions.
DROP POLICY IF EXISTS "authz_profiles_delete_admin" ON public.user_profiles;
CREATE POLICY "authz_profiles_delete_admin" ON public.user_profiles AS RESTRICTIVE
  FOR DELETE USING (public.app_is_admin());

DO $$
BEGIN
  IF to_regclass('public.user_permissions') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "authz_user_permissions_write_admin_ins" ON public.user_permissions';
    EXECUTE 'CREATE POLICY "authz_user_permissions_write_admin_ins" ON public.user_permissions AS RESTRICTIVE FOR INSERT WITH CHECK (public.app_is_admin())';
    EXECUTE 'DROP POLICY IF EXISTS "authz_user_permissions_write_admin_upd" ON public.user_permissions';
    EXECUTE 'CREATE POLICY "authz_user_permissions_write_admin_upd" ON public.user_permissions AS RESTRICTIVE FOR UPDATE USING (public.app_is_admin())';
    EXECUTE 'DROP POLICY IF EXISTS "authz_user_permissions_write_admin_del" ON public.user_permissions';
    EXECUTE 'CREATE POLICY "authz_user_permissions_write_admin_del" ON public.user_permissions AS RESTRICTIVE FOR DELETE USING (public.app_is_admin())';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 2. Restrictive rules for privileged writes (skipped if a table does not exist)
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  rule RECORD;
BEGIN
  FOR rule IN
    SELECT * FROM (VALUES
      -- table,                    command,  who
      ('invoices',              'DELETE', 'manager'),  -- financial records
      ('invoice_items',         'DELETE', 'manager'),
      ('rate_plans',            'INSERT', 'manager'),  -- pricing configuration
      ('rate_plans',            'UPDATE', 'manager'),
      ('rate_plans',            'DELETE', 'manager'),
      ('cancellation_policies', 'INSERT', 'manager'),
      ('cancellation_policies', 'UPDATE', 'manager'),
      ('cancellation_policies', 'DELETE', 'manager'),
      ('checkin_records',       'UPDATE', 'manager'),  -- audit evidence: append-only for staff
      ('checkin_records',       'DELETE', 'manager'),
      ('checkout_settlements',  'UPDATE', 'manager'),
      ('checkout_settlements',  'DELETE', 'manager'),
      ('housekeeping_log',      'UPDATE', 'manager'),
      ('housekeeping_log',      'DELETE', 'manager'),
      ('maintenance_tickets',   'DELETE', 'manager'),
      ('guest_notes',           'UPDATE', 'manager'),
      ('guest_notes',           'DELETE', 'manager'),
      ('sms_logs',              'UPDATE', 'manager'),
      ('sms_logs',              'DELETE', 'manager'),
      ('access_requests',       'DELETE', 'admin')
    ) AS t(tbl, cmd, who)
  LOOP
    IF to_regclass('public.' || rule.tbl) IS NULL THEN
      RAISE NOTICE 'Skipping %: table does not exist', rule.tbl;
      CONTINUE;
    END IF;
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'authz_' || lower(rule.cmd) || '_' || rule.who, rule.tbl);
    EXECUTE format(
      'CREATE POLICY %I ON public.%I AS RESTRICTIVE FOR %s %s (public.%I())',
      'authz_' || lower(rule.cmd) || '_' || rule.who,
      rule.tbl,
      rule.cmd,
      CASE WHEN rule.cmd = 'INSERT' THEN 'WITH CHECK' ELSE 'USING' END,
      CASE WHEN rule.who = 'admin' THEN 'app_is_admin' ELSE 'app_is_manager' END
    );
  END LOOP;
END $$;

-- ---------------------------------------------------------------------- migrations/20261023_bulk_sms.sql
-- Bulk SMS (promotions, programmes, announcements).
-- One campaign row per send; each recipient's message is still logged in sms_logs.
-- Safe to run more than once. Run in the Supabase SQL editor.

-- Role helpers (same definitions as 20261022_authorization.sql, so this file runs on its own)
CREATE OR REPLACE FUNCTION public.app_role()
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT role FROM public.user_profiles WHERE user_id = auth.uid() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.app_is_manager()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator', 'manager'), false);
$$;

GRANT EXECUTE ON FUNCTION public.app_role(), public.app_is_manager() TO authenticated;

-- The message log table (also created by sms_logs_migration.sql)
CREATE TABLE IF NOT EXISTS public.sms_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  event TEXT,
  phone TEXT,
  message TEXT,
  provider_message_id TEXT,
  status TEXT NOT NULL DEFAULT 'SUBMITTING',
  error TEXT,
  sent_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(),
  status_checked_at TIMESTAMP WITH TIME ZONE
);

-- Campaigns
CREATE TABLE IF NOT EXISTS public.sms_campaigns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT,
  type TEXT NOT NULL CHECK (type IN ('promotion', 'programme', 'announcement', 'other')),
  message TEXT NOT NULL,
  total INTEGER NOT NULL DEFAULT 0,
  submitted INTEGER NOT NULL DEFAULT 0,
  failed INTEGER NOT NULL DEFAULT 0,
  created_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_sms_campaigns_created ON public.sms_campaigns (created_at DESC);

-- Link each logged message to its campaign
ALTER TABLE public.sms_logs ADD COLUMN IF NOT EXISTS campaign_id UUID;
CREATE INDEX IF NOT EXISTS idx_sms_logs_campaign ON public.sms_logs (campaign_id);

-- Only managers and admins can see or create campaigns
ALTER TABLE public.sms_campaigns ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Managers can read sms campaigns" ON public.sms_campaigns;
CREATE POLICY "Managers can read sms campaigns" ON public.sms_campaigns
  FOR SELECT TO authenticated USING (public.app_is_manager());

DROP POLICY IF EXISTS "Managers can write sms campaigns" ON public.sms_campaigns;
CREATE POLICY "Managers can write sms campaigns" ON public.sms_campaigns
  FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

GRANT ALL ON public.sms_campaigns TO authenticated;

-- ---------------------------------------------------------------------- migrations/20261023_remove_plaintext_passwords.sql
-- SECURITY: remove plain-text password storage and the helpers around it.
--
-- Before this migration:
--  * public.staff_credentials held every staff member's password in plain text and, with the
--    policy added by fix_infinite_recursion_rls.sql, any signed-in user could read all of them.
--  * staff_credentials_debug / staff_credentials_safe views exposed the same data.
--  * admin_update_user_password() (SECURITY DEFINER) rewrote auth.users hashes directly and,
--    like every Postgres function, was executable by default through the public API.
-- After: none of these exist; accounts created from now on start with
-- password_change_required = true and the app never stores a password.

-- 1. Everyone whose password was stored must choose a new one at next sign-in
ALTER TABLE public.user_profiles
  ADD COLUMN IF NOT EXISTS password_change_required BOOLEAN NOT NULL DEFAULT false;

DO $$
BEGIN
  IF to_regclass('public.staff_credentials') IS NOT NULL THEN
    UPDATE public.user_profiles
       SET password_change_required = true
     WHERE user_id IN (SELECT user_id FROM public.staff_credentials);
  END IF;
END $$;

-- 2. Remove the views, functions (any overload) and the table itself
DROP VIEW IF EXISTS public.staff_credentials_debug;
DROP VIEW IF EXISTS public.staff_credentials_safe;

DO $$
DECLARE f RECORD;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure AS signature
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('admin_update_user_password', 'sync_staff_credentials_to_auth', 'store_staff_credentials')
  LOOP
    EXECUTE 'DROP FUNCTION ' || f.signature || ' CASCADE';
  END LOOP;
END $$;

DROP TABLE IF EXISTS public.staff_credentials CASCADE;

-- 3. Report anything still holding credentials-like data (read the Notices tab)
DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN
    SELECT table_name, column_name
      FROM information_schema.columns
     WHERE table_schema = 'public' AND column_name ILIKE '%password%' AND column_name <> 'password_change_required'
  LOOP
    RAISE NOTICE 'Review: public.%.% still exists', r.table_name, r.column_name;
  END LOOP;
END $$;

-- ---------------------------------------------------------------------- migrations/20261024_fix_invoices_rls.sql
-- Fix: "new row violates row-level security policy for table invoices".
-- The invoice form saves with insert(...).select(), so Postgres needs BOTH an
-- INSERT and a SELECT policy to pass for the signed-in user. Older fix scripts
-- left a conflicting mix on some databases. This resets the invoice policies
-- to one clean set. Safe to run more than once. Run in the Supabase SQL editor.
--
-- Signed-in staff can read, create and edit invoices. Deleting stays limited to
-- managers by the restrictive authz_* policy from 20261022_authorization.sql
-- (those authz_* policies are left untouched).

DO $$
DECLARE
  tbl TEXT;
  pol RECORD;
BEGIN
  FOREACH tbl IN ARRAY ARRAY['invoices', 'invoice_items']
  LOOP
    IF to_regclass('public.' || tbl) IS NULL THEN
      RAISE NOTICE 'Skipping %: table does not exist', tbl;
      CONTINUE;
    END IF;

    -- Remove every old policy except the authorization rules
    FOR pol IN
      SELECT policyname FROM pg_policies
      WHERE schemaname = 'public' AND tablename = tbl AND policyname NOT LIKE 'authz\_%'
    LOOP
      EXECUTE format('DROP POLICY %I ON public.%I', pol.policyname, tbl);
    END LOOP;

    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', tbl);

    EXECUTE format('CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (true)', tbl || '_select_authenticated', tbl);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR INSERT TO authenticated WITH CHECK (true)', tbl || '_insert_authenticated', tbl);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR UPDATE TO authenticated USING (true) WITH CHECK (true)', tbl || '_update_authenticated', tbl);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR DELETE TO authenticated USING (true)', tbl || '_delete_authenticated', tbl);

    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON public.%I TO authenticated', tbl);
  END LOOP;
END $$;

-- Needed if the id columns use a sequence (SERIAL) instead of an identity column
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated;

-- ---------------------------------------------------------------------- migrations/20261026_fix_user_profiles_rls_recursion.sql
-- The admin policies on user_profiles queried user_profiles from inside its own policy,
-- which Postgres rejects ("infinite recursion detected in policy"), breaking profile
-- reads/updates for every signed-in user. Use the SECURITY DEFINER helper from
-- 20261022_authorization.sql instead (it reads the table without re-entering RLS).
DROP POLICY IF EXISTS "Admins can view all profiles" ON public.user_profiles;
CREATE POLICY "Admins can view all profiles" ON public.user_profiles
  FOR SELECT USING (public.app_is_admin());

DROP POLICY IF EXISTS "Admins can insert profiles" ON public.user_profiles;
CREATE POLICY "Admins can insert profiles" ON public.user_profiles
  FOR INSERT WITH CHECK (public.app_is_admin() OR auth.uid() = user_id);

DROP POLICY IF EXISTS "Admins can update any profile" ON public.user_profiles;
CREATE POLICY "Admins can update any profile" ON public.user_profiles
  FOR UPDATE USING (public.app_is_admin());

-- ---------------------------------------------------------------------- migrations/20261027_sms_logs_authorization.sql
-- 20261022_authorization.sql skips tables that do not exist yet, and sms_logs is created later
-- (20261023_bulk_sms.sql), so its audit-log protection never got applied, and the RLS + base
-- policies from the original sms_logs_migration.sql were never part of the migrations either.
-- Staff may read and insert (their own) SMS log rows; only managers/admins may change or delete them.
ALTER TABLE public.sms_logs ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS sms_logs_created_at_idx ON public.sms_logs (created_at DESC);
CREATE INDEX IF NOT EXISTS sms_logs_provider_id_idx ON public.sms_logs (provider_message_id);

DROP POLICY IF EXISTS "Authenticated can read sms logs" ON public.sms_logs;
CREATE POLICY "Authenticated can read sms logs" ON public.sms_logs
  FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "Authenticated can insert sms logs" ON public.sms_logs;
CREATE POLICY "Authenticated can insert sms logs" ON public.sms_logs
  FOR INSERT TO authenticated WITH CHECK (sent_by = auth.uid());

DROP POLICY IF EXISTS "Authenticated can update sms logs" ON public.sms_logs;
CREATE POLICY "Authenticated can update sms logs" ON public.sms_logs
  FOR UPDATE TO authenticated USING (true) WITH CHECK (true);

GRANT SELECT, INSERT, UPDATE ON public.sms_logs TO authenticated;

DROP POLICY IF EXISTS "authz_update_manager" ON public.sms_logs;
CREATE POLICY "authz_update_manager" ON public.sms_logs AS RESTRICTIVE
  FOR UPDATE USING (public.app_is_manager());

DROP POLICY IF EXISTS "authz_delete_manager" ON public.sms_logs;
CREATE POLICY "authz_delete_manager" ON public.sms_logs AS RESTRICTIVE
  FOR DELETE USING (public.app_is_manager());

-- ---------------------------------------------------------------------- migrations/20261028_missing_columns.sql
-- Columns the app reads/writes that the original migrations never created
-- (they only existed in loose one-off fix scripts, or were added by hand in the old database).
ALTER TABLE public.rooms ADD COLUMN IF NOT EXISTS block VARCHAR(100) DEFAULT 'Main Block';   -- building/block filter
ALTER TABLE public.rooms ADD COLUMN IF NOT EXISTS guest TEXT;                                 -- set on check-in
CREATE INDEX IF NOT EXISTS idx_rooms_block ON public.rooms(block);

ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS room_name TEXT;                            -- display name of the room

ALTER TABLE public.user_profiles ADD COLUMN IF NOT EXISTS avatar_url TEXT;                    -- profile picture (avatars bucket)

ALTER TABLE public.access_requests ADD COLUMN IF NOT EXISTS created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW();
ALTER TABLE public.inventory_categories ADD COLUMN IF NOT EXISTS created_by UUID REFERENCES auth.users(id);

-- ---------------------------------------------------------------------- migrations/20261101_controls_and_lockdown.sql
-- =====================================================================================
-- Controls & lockdown (Yeguaa Hotel proposal, sections 2, 5 and 6)
--   A. Close anonymous access (guests / services / service_requests / tasks)
--   B. Protected audit trail: every change to money, stock, price and access records is
--      logged with the person, and the log cannot be edited or deleted by anyone
--   C. Price control: only managers change room rates, menu prices and rate plans
--   D. Approvals: voids, refunds, discounts, complimentary items, adjustments etc. need a
--      manager's decision, and nobody can approve their own request
--   E. Red-flag detection for the owner's control centre
-- Safe to run more than once. Needs the role helpers from 20261022_authorization.sql.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- A. Anonymous lockdown. The anon key is public, so every table that anon can touch
--    is readable and writable by anyone on the internet.
-- ---------------------------------------------------------------------------
DO $$
DECLARE r RECORD;
BEGIN
  -- Remove every policy that applies to PUBLIC/anon on these tables, then recreate for signed-in users.
  FOR r IN
    SELECT schemaname, tablename, policyname FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename IN ('guests', 'services', 'service_requests', 'tasks')
      AND permissive = 'PERMISSIVE'
      AND (roles = '{public}' OR 'anon' = ANY (roles))
  LOOP
    EXECUTE format('DROP POLICY %I ON %I.%I', r.policyname, r.schemaname, r.tablename);
  END LOOP;

  IF to_regclass('public.guests') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "Authenticated users can view guests" ON public.guests';
    EXECUTE 'CREATE POLICY "Authenticated users can view guests" ON public.guests FOR SELECT TO authenticated USING (true)';
  END IF;
  IF to_regclass('public.services') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "authenticated_all_services" ON public.services';
    EXECUTE 'CREATE POLICY "authenticated_all_services" ON public.services FOR ALL TO authenticated USING (true) WITH CHECK (true)';
  END IF;
  IF to_regclass('public.service_requests') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "authenticated_all_service_requests" ON public.service_requests';
    EXECUTE 'CREATE POLICY "authenticated_all_service_requests" ON public.service_requests FOR ALL TO authenticated USING (true) WITH CHECK (true)';
  END IF;
  IF to_regclass('public.tasks') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS "authenticated_all_tasks" ON public.tasks';
    EXECUTE 'CREATE POLICY "authenticated_all_tasks" ON public.tasks FOR ALL TO authenticated USING (true) WITH CHECK (true)';
  END IF;
END $$;

-- Table privileges: anon keeps only what the public pages need (access request + pool check-in inserts).
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['rooms', 'reservations', 'guests', 'services', 'service_requests', 'tasks'] LOOP
    IF to_regclass('public.' || t) IS NOT NULL THEN
      EXECUTE format('REVOKE ALL ON public.%I FROM anon', t);
    END IF;
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- B. Protected audit trail
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.audit_log (
  id           BIGSERIAL PRIMARY KEY,
  at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  actor        UUID,
  actor_email  TEXT,
  actor_role   TEXT,
  table_name   TEXT NOT NULL,
  action       TEXT NOT NULL,
  row_id       TEXT,
  old_data     JSONB,
  new_data     JSONB,
  changed_cols TEXT[]
);
CREATE INDEX IF NOT EXISTS idx_audit_log_at ON public.audit_log (at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_log_table ON public.audit_log (table_name, at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_log_actor ON public.audit_log (actor, at DESC);

ALTER TABLE public.audit_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "audit_log_select_manager" ON public.audit_log;
CREATE POLICY "audit_log_select_manager" ON public.audit_log FOR SELECT TO authenticated USING (public.app_is_manager());
-- No insert/update/delete policy exists for anyone: rows arrive only through the trigger below.
REVOKE ALL ON public.audit_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.audit_log TO authenticated;

-- The log can never be altered or erased: not by staff, administrators or the service key.
CREATE OR REPLACE FUNCTION public.audit_log_protect() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  RAISE EXCEPTION 'The audit trail is protected and cannot be changed or deleted' USING ERRCODE = '42501';
END $$;

DROP TRIGGER IF EXISTS audit_log_no_update_delete ON public.audit_log;
CREATE TRIGGER audit_log_no_update_delete BEFORE UPDATE OR DELETE ON public.audit_log
  FOR EACH ROW EXECUTE FUNCTION public.audit_log_protect();
DROP TRIGGER IF EXISTS audit_log_no_truncate ON public.audit_log;
CREATE TRIGGER audit_log_no_truncate BEFORE TRUNCATE ON public.audit_log
  FOR EACH STATEMENT EXECUTE FUNCTION public.audit_log_protect();

CREATE OR REPLACE FUNCTION public.audit_row() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  old_j JSONB := CASE WHEN TG_OP IN ('UPDATE', 'DELETE') THEN to_jsonb(OLD) END;
  new_j JSONB := CASE WHEN TG_OP IN ('INSERT', 'UPDATE') THEN to_jsonb(NEW) END;
  changed TEXT[];
  uid UUID := auth.uid();
  mail TEXT;
  who_role TEXT;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    SELECT array_agg(k ORDER BY k) INTO changed
    FROM jsonb_object_keys(new_j) AS k
    WHERE k <> 'updated_at' AND (old_j -> k) IS DISTINCT FROM (new_j -> k);
    IF changed IS NULL THEN RETURN NEW; END IF;  -- nothing but a timestamp changed
  END IF;

  IF uid IS NOT NULL THEN
    SELECT email INTO mail FROM auth.users WHERE id = uid;
    who_role := public.app_role();
  END IF;

  INSERT INTO public.audit_log (actor, actor_email, actor_role, table_name, action, row_id, old_data, new_data, changed_cols)
  VALUES (uid, mail, COALESCE(who_role, CASE WHEN uid IS NULL THEN 'system' END), TG_TABLE_NAME, TG_OP,
          COALESCE(new_j ->> 'id', old_j ->> 'id', new_j ->> 'user_id', old_j ->> 'user_id'),
          old_j, new_j, changed);
  RETURN COALESCE(NEW, OLD);
END $$;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'rooms', 'reservations', 'guests', 'invoices', 'invoice_items',
    'restaurant_orders', 'restaurant_order_items', 'restaurant_menu_items',
    'inventory_items', 'inventory_transactions', 'inventory_purchase_orders',
    'checkin_records', 'checkout_settlements', 'pool_visits',
    'rate_plans', 'cancellation_policies', 'maintenance_tickets',
    'user_profiles', 'user_permissions', 'access_requests', 'sms_logs',
    'approval_requests'
  ] LOOP
    IF to_regclass('public.' || t) IS NOT NULL THEN
      EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
      EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
    END IF;
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- C. Price control: only management changes prices and rates
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_price_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE old_v NUMERIC; new_v NUMERIC; col TEXT := TG_ARGV[0];
BEGIN
  old_v := (to_jsonb(OLD) ->> col)::NUMERIC;
  new_v := (to_jsonb(NEW) ->> col)::NUMERIC;
  IF old_v IS DISTINCT FROM new_v AND auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can change %.% (%, was %)', TG_TABLE_NAME, col, new_v, old_v USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

DO $$
BEGIN
  IF to_regclass('public.rooms') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS guard_price_rooms ON public.rooms;
    CREATE TRIGGER guard_price_rooms BEFORE UPDATE ON public.rooms FOR EACH ROW EXECUTE FUNCTION public.guard_price_change('price');
  END IF;
  IF to_regclass('public.restaurant_menu_items') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS guard_price_menu ON public.restaurant_menu_items;
    CREATE TRIGGER guard_price_menu BEFORE UPDATE ON public.restaurant_menu_items FOR EACH ROW EXECUTE FUNCTION public.guard_price_change('price');
  END IF;
  IF to_regclass('public.rate_plans') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS guard_price_rate_plans ON public.rate_plans;
    CREATE TRIGGER guard_price_rate_plans BEFORE UPDATE ON public.rate_plans FOR EACH ROW EXECUTE FUNCTION public.guard_price_change('base_rate');
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- D. Approvals (no self-approval, managers only, decisions are final)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.approval_requests (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  kind          TEXT NOT NULL CHECK (kind IN (
                  'void', 'refund', 'discount', 'complimentary', 'cancellation', 'stock_adjustment',
                  'wastage', 'expense', 'room_block', 'free_entry', 'price_override', 'late_checkout', 'other')),
  subject_table TEXT,
  subject_id    TEXT,
  amount        NUMERIC(12, 2),
  reason        TEXT NOT NULL CHECK (char_length(btrim(reason)) >= 5),
  status        TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by  UUID NOT NULL DEFAULT auth.uid(),
  requested_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_by    UUID,
  decided_at    TIMESTAMPTZ,
  decision_note TEXT
);
CREATE INDEX IF NOT EXISTS idx_approval_requests_status ON public.approval_requests (status, requested_at DESC);

ALTER TABLE public.approval_requests ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "approvals_select" ON public.approval_requests;
CREATE POLICY "approvals_select" ON public.approval_requests FOR SELECT TO authenticated
  USING (requested_by = auth.uid() OR public.app_is_manager());
DROP POLICY IF EXISTS "approvals_insert" ON public.approval_requests;
CREATE POLICY "approvals_insert" ON public.approval_requests FOR INSERT TO authenticated
  WITH CHECK (requested_by = auth.uid() AND status = 'pending');
DROP POLICY IF EXISTS "approvals_decide" ON public.approval_requests;
CREATE POLICY "approvals_decide" ON public.approval_requests FOR UPDATE TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.approval_requests FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.approval_requests TO authenticated;

CREATE OR REPLACE FUNCTION public.approval_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Approval records cannot be deleted' USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF auth.uid() IS NOT NULL THEN
      NEW.requested_by := auth.uid();   -- cannot file a request in someone else's name
    END IF;
    NEW.status := 'pending';
    NEW.decided_by := NULL; NEW.decided_at := NULL;
    RETURN NEW;
  END IF;

  -- UPDATE
  IF OLD.status <> 'pending' THEN
    RAISE EXCEPTION 'This request was already % and cannot be changed', OLD.status USING ERRCODE = '42501';
  END IF;
  IF NEW.kind IS DISTINCT FROM OLD.kind OR NEW.subject_table IS DISTINCT FROM OLD.subject_table
     OR NEW.subject_id IS DISTINCT FROM OLD.subject_id OR NEW.amount IS DISTINCT FROM OLD.amount
     OR NEW.reason IS DISTINCT FROM OLD.reason OR NEW.requested_by IS DISTINCT FROM OLD.requested_by
     OR NEW.requested_at IS DISTINCT FROM OLD.requested_at THEN
    RAISE EXCEPTION 'Only the decision can be recorded on an approval request' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'pending' THEN RETURN NEW; END IF;

  IF auth.uid() IS NOT NULL THEN
    IF NOT public.app_is_manager() THEN
      RAISE EXCEPTION 'Only a manager can approve or reject' USING ERRCODE = '42501';
    END IF;
    IF auth.uid() = OLD.requested_by THEN
      RAISE EXCEPTION 'You cannot approve or reject your own request' USING ERRCODE = '42501';
    END IF;
    NEW.decided_by := auth.uid();
  END IF;
  NEW.decided_at := now();
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS approval_requests_guard ON public.approval_requests;
CREATE TRIGGER approval_requests_guard BEFORE INSERT OR UPDATE OR DELETE ON public.approval_requests
  FOR EACH ROW EXECUTE FUNCTION public.approval_guard();

-- ---------------------------------------------------------------------------
-- E. Red flags
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.red_flags (
  id          BIGSERIAL PRIMARY KEY,
  flag_key    TEXT NOT NULL UNIQUE,                 -- one flag per underlying event
  rule        TEXT NOT NULL,
  severity    TEXT NOT NULL DEFAULT 'medium' CHECK (severity IN ('low', 'medium', 'high')),
  detected_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  table_name  TEXT,
  row_id      TEXT,
  staff_id    UUID,
  amount      NUMERIC(12, 2),
  summary     TEXT NOT NULL,
  status      TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'acknowledged', 'resolved')),
  resolved_by UUID,
  resolved_at TIMESTAMPTZ,
  note        TEXT
);
CREATE INDEX IF NOT EXISTS idx_red_flags_status ON public.red_flags (status, detected_at DESC);

ALTER TABLE public.red_flags ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "red_flags_select_manager" ON public.red_flags;
CREATE POLICY "red_flags_select_manager" ON public.red_flags FOR SELECT TO authenticated USING (public.app_is_manager());
DROP POLICY IF EXISTS "red_flags_update_manager" ON public.red_flags;
CREATE POLICY "red_flags_update_manager" ON public.red_flags FOR UPDATE TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.red_flags FROM PUBLIC, anon, authenticated;
GRANT SELECT, UPDATE ON public.red_flags TO authenticated;

CREATE OR REPLACE FUNCTION public.red_flags_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Red flags cannot be deleted; resolve them with a note instead' USING ERRCODE = '42501';
  END IF;
  -- Managers may only move a flag along (status and note), never rewrite what was detected.
  IF to_jsonb(NEW) - 'status' - 'note' - 'resolved_by' - 'resolved_at'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'note' - 'resolved_by' - 'resolved_at' THEN
    RAISE EXCEPTION 'Only the status and note of a red flag can be changed' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'resolved' AND OLD.status <> 'resolved' THEN
    IF char_length(btrim(COALESCE(NEW.note, ''))) < 3 THEN
      RAISE EXCEPTION 'Add a note explaining how this red flag was resolved' USING ERRCODE = '22023';
    END IF;
    IF auth.uid() IS NOT NULL THEN NEW.resolved_by := auth.uid(); END IF;
    NEW.resolved_at := now();
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS red_flags_protect ON public.red_flags;
CREATE TRIGGER red_flags_protect BEFORE UPDATE OR DELETE ON public.red_flags
  FOR EACH ROW EXECUTE FUNCTION public.red_flags_guard();

-- Scans the last `p_days` days and records each new red flag once. Returns how many were new.
CREATE OR REPLACE FUNCTION public.detect_red_flags(p_days INT DEFAULT 7) RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  since TIMESTAMPTZ := now() - make_interval(days => GREATEST(COALESCE(p_days, 7), 1));
  before_count BIGINT;
  after_count BIGINT;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can run red-flag checks' USING ERRCODE = '42501';
  END IF;
  SELECT count(*) INTO before_count FROM public.red_flags;

  -- 1. Deleted order items / invoices / invoice lines (staff should never remove them)
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'deleted:' || a.id, 'deleted_record', 'high', a.table_name, a.row_id, a.actor,
         COALESCE((a.old_data ->> 'total_price')::NUMERIC, (a.old_data ->> 'amount')::NUMERIC, (a.old_data ->> 'item_price')::NUMERIC),
         format('%s deleted a %s record%s', COALESCE(a.actor_email, 'Unknown user'), a.table_name,
                COALESCE(' (' || (a.old_data ->> 'guest_name') || ')', ''))
  FROM public.audit_log a
  WHERE a.action = 'DELETE' AND a.at >= since
    AND a.table_name IN ('restaurant_order_items', 'restaurant_orders', 'invoices', 'invoice_items', 'pool_visits', 'inventory_transactions', 'checkout_settlements')
  ON CONFLICT (flag_key) DO NOTHING;

  -- 2. Price or rate changes (always shown to the owner)
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'price:' || a.id, 'price_change', 'medium', a.table_name, a.row_id, a.actor,
         (a.new_data ->> CASE a.table_name WHEN 'rate_plans' THEN 'base_rate' ELSE 'price' END)::NUMERIC,
         format('%s changed the %s price from %s to %s', COALESCE(a.actor_email, 'Unknown user'),
                COALESCE(a.new_data ->> 'name', a.new_data ->> 'room_number', a.table_name),
                a.old_data ->> CASE a.table_name WHEN 'rate_plans' THEN 'base_rate' ELSE 'price' END,
                a.new_data ->> CASE a.table_name WHEN 'rate_plans' THEN 'base_rate' ELSE 'price' END)
  FROM public.audit_log a
  WHERE a.action = 'UPDATE' AND a.at >= since
    AND a.table_name IN ('rooms', 'restaurant_menu_items', 'rate_plans')
    AND (('price' = ANY (a.changed_cols) AND a.table_name <> 'rate_plans') OR ('base_rate' = ANY (a.changed_cols) AND a.table_name = 'rate_plans'))
  ON CONFLICT (flag_key) DO NOTHING;

  -- 3. Check-in overrides
  IF to_regclass('public.checkin_records') IS NOT NULL THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    SELECT 'checkin_override:' || c.id, 'checkin_override', 'medium', 'checkin_records', c.id::TEXT, c.checked_in_by, c.deposit_amount,
           format('Check-in of %s overrode the policy: %s', c.guest_name, c.override_reason)
    FROM public.checkin_records c
    WHERE c.override_reason IS NOT NULL AND btrim(c.override_reason) <> '' AND c.created_at >= since
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;

  -- 4. Check-out with a balance still owing
  IF to_regclass('public.checkout_settlements') IS NOT NULL THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    SELECT 'unpaid_checkout:' || s.id, 'unpaid_checkout', 'high', 'checkout_settlements', s.id::TEXT, s.settled_by, s.balance,
           format('%s checked out with %s still owing (room %s)', s.guest_name, s.balance, s.room_id)
    FROM public.checkout_settlements s
    WHERE s.balance > 0 AND s.created_at >= since
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;

  -- 5. Occupied room with no bill covering today
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, summary)
  SELECT 'unbilled_room:' || r.room_number || ':' || current_date, 'occupied_no_bill', 'high', 'rooms', r.id::TEXT,
         format('Room %s is marked occupied but has no invoice covering today', r.room_number)
  FROM public.rooms r
  WHERE lower(r.status) = 'occupied'
    AND NOT EXISTS (
      SELECT 1 FROM public.invoices i
      WHERE i.room_number = r.room_number::TEXT
        AND COALESCE(lower(i.status), '') <> 'cancelled'
        AND COALESCE(CASE WHEN i.check_out_date ~ '^\d{4}-\d{2}-\d{2}' THEN left(i.check_out_date, 10)::DATE END,
                     current_date) >= current_date - 1)
  ON CONFLICT (flag_key) DO NOTHING;

  -- 6. Reservation priced below the room's list price (special rate)
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'low_rate:' || v.id, 'rate_below_list', 'medium', 'reservations', v.id::TEXT, v.room_price,
         format('%s booked room %s at %s, below the list price of %s', v.guest_name, v.room_number, v.room_price, r.price)
  FROM public.reservations v JOIN public.rooms r ON r.id = v.room_id
  WHERE v.room_price IS NOT NULL AND r.price IS NOT NULL AND v.room_price < r.price AND v.created_at >= since
  ON CONFLICT (flag_key) DO NOTHING;

  -- 7. Stock below zero, and adjustments with no explanation
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'negative_stock:' || i.id || ':' || current_date, 'negative_stock', 'high', 'inventory_items', i.id::TEXT, i.current_stock,
         format('%s has negative stock (%s)', i.name, i.current_stock)
  FROM public.inventory_items i WHERE i.current_stock < 0
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'adjustment:' || t.id, 'unexplained_adjustment', 'high', 'inventory_transactions', t.id::TEXT, t.quantity,
         format('Stock adjustment of %s with no reason recorded (item %s)', t.quantity, t.item_id)
  FROM public.inventory_transactions t
  WHERE t.transaction_type = 'adjustment' AND char_length(btrim(COALESCE(t.notes, ''))) < 5 AND t.created_at >= since
  ON CONFLICT (flag_key) DO NOTHING;

  -- 8. Free pool entry
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'free_pool:' || p.id, 'free_entry', 'medium', 'pool_visits', p.id::TEXT, p.amount,
         format('Free pool entry for %s (%s)', p.guest_name, COALESCE(p.pass_type, 'no pass type'))
  FROM public.pool_visits p WHERE COALESCE(p.amount, 0) = 0 AND p.created_at >= since
  ON CONFLICT (flag_key) DO NOTHING;

  -- 9. Repeated deletes by one person (3+ in a day)
  INSERT INTO public.red_flags (flag_key, rule, severity, staff_id, amount, summary)
  SELECT 'repeat_deletes:' || a.actor || ':' || a.at::DATE, 'repeated_deletes', 'high', a.actor, count(*),
         format('%s deleted %s records on %s', COALESCE(max(a.actor_email), 'Unknown user'), count(*), a.at::DATE)
  FROM public.audit_log a
  WHERE a.action = 'DELETE' AND a.actor IS NOT NULL AND a.at >= since
  GROUP BY a.actor, a.at::DATE HAVING count(*) >= 3
  ON CONFLICT (flag_key) DO NOTHING;

  -- 10. Approvals waiting more than a day
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'stale_approval:' || q.id, 'approval_waiting', 'low', 'approval_requests', q.id::TEXT, q.requested_by, q.amount,
         format('%s request waiting for a decision for over 24 hours: %s', q.kind, q.reason)
  FROM public.approval_requests q WHERE q.status = 'pending' AND q.requested_at < now() - interval '24 hours'
  ON CONFLICT (flag_key) DO NOTHING;

  SELECT count(*) INTO after_count FROM public.red_flags;
  RETURN (after_count - before_count)::INT;
END $$;

REVOKE ALL ON FUNCTION public.detect_red_flags(INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.detect_red_flags(INT) TO authenticated;

-- ---------------------------------------------------------------------- migrations/20261102_accounting_ledger.sql
-- =====================================================================================
-- Accounting ledger (proposal section 5)
--   * hotel_settings            tax rates, petty-cash limit, ...
--   * gl_accounts               chart of accounts (seeded for Yeguaa; the accountant confirms it)
--   * gl_journals / gl_lines    double-entry books; append-only, balanced, period-locked
--   * payments                  every receipt by method with a unique reference
--   * automatic posting         payments, check-in deposits, check-out settlements, stock consumption
--   * manual journals           need a reason and a second person's approval
--   * period close / reopen     reopening needs the owner's approval
--   * statements                trial balance, balances as of a date, account ledger
-- Safe to run more than once. Needs 20261022 (roles) and 20261101 (approvals, audit).
-- =====================================================================================

-- Finance readers: managers and the accountant role.
CREATE OR REPLACE FUNCTION public.app_is_finance() RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce(public.app_role() IN ('admin', 'administrator', 'manager', 'accountant'), false);
$$;
GRANT EXECUTE ON FUNCTION public.app_is_finance() TO authenticated;

-- More approval kinds used by the finance controls.
ALTER TABLE public.approval_requests DROP CONSTRAINT IF EXISTS approval_requests_kind_check;
ALTER TABLE public.approval_requests ADD CONSTRAINT approval_requests_kind_check CHECK (kind IN (
  'void', 'refund', 'discount', 'complimentary', 'cancellation', 'stock_adjustment', 'wastage', 'expense',
  'room_block', 'free_entry', 'price_override', 'late_checkout', 'other',
  'manual_journal', 'period_reopen', 'checkout_with_balance', 'supplier_invoice', 'petty_cash'));

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.hotel_settings (
  key        TEXT PRIMARY KEY,
  value      JSONB NOT NULL,
  updated_by UUID,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.hotel_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "settings_select" ON public.hotel_settings;
CREATE POLICY "settings_select" ON public.hotel_settings FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "settings_write" ON public.hotel_settings;
CREATE POLICY "settings_write" ON public.hotel_settings FOR ALL TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.hotel_settings FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.hotel_settings TO authenticated;

INSERT INTO public.hotel_settings (key, value) VALUES
  ('tax_rates', '{"rooms": 0, "restaurant": 0, "bar": 0, "pool": 0, "services": 0}'::jsonb),   -- % included in prices; accountant sets
  ('petty_cash_limit', '100'::jsonb),            -- vouchers above this need a manager
  ('expense_approval_limit', '200'::jsonb),      -- expenses above this need a manager
  ('cash_variance_tolerance', '0'::jsonb)        -- GH₵ difference tolerated at cash-up before a red flag
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.setting_num(p_key TEXT, p_default NUMERIC DEFAULT 0) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((SELECT (value #>> '{}')::NUMERIC FROM public.hotel_settings WHERE key = p_key), p_default);
$$;

CREATE OR REPLACE FUNCTION public.settings_touch() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  NEW.updated_at := now();
  IF auth.uid() IS NOT NULL THEN NEW.updated_by := auth.uid(); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS hotel_settings_touch ON public.hotel_settings;
CREATE TRIGGER hotel_settings_touch BEFORE INSERT OR UPDATE ON public.hotel_settings
  FOR EACH ROW EXECUTE FUNCTION public.settings_touch();

-- ---------------------------------------------------------------------------
-- Chart of accounts
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.gl_accounts (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code       TEXT NOT NULL UNIQUE,
  name       TEXT NOT NULL,
  type       TEXT NOT NULL CHECK (type IN ('asset', 'liability', 'equity', 'revenue', 'cogs', 'expense')),
  is_active  BOOLEAN NOT NULL DEFAULT true,
  is_system  BOOLEAN NOT NULL DEFAULT false,   -- used by automatic posting; cannot be deleted or re-typed
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
INSERT INTO public.gl_accounts (code, name, type, is_system) VALUES
  ('1000', 'Cash on hand', 'asset', true), ('1010', 'Mobile money', 'asset', true), ('1020', 'Bank', 'asset', true),
  ('1030', 'Card settlements', 'asset', true), ('1100', 'Accounts receivable', 'asset', true),
  ('1200', 'Inventory', 'asset', true), ('1300', 'Petty cash', 'asset', true),
  ('2000', 'Accounts payable', 'liability', true), ('2100', 'Taxes and levies payable', 'liability', true),
  ('2200', 'Guest deposits', 'liability', true),
  ('3000', 'Owner''s equity', 'equity', true), ('3100', 'Retained earnings', 'equity', true),
  ('4000', 'Rooms revenue', 'revenue', true), ('4100', 'Restaurant revenue', 'revenue', true),
  ('4200', 'Bar revenue', 'revenue', true), ('4300', 'Pool revenue', 'revenue', true),
  ('4400', 'Other services revenue', 'revenue', true),
  ('5000', 'Cost of sales: food', 'cogs', true), ('5100', 'Cost of sales: bar', 'cogs', true),
  ('5200', 'Wastage and staff meals', 'cogs', true),
  ('6000', 'Salaries and wages', 'expense', false), ('6010', 'Electricity', 'expense', false),
  ('6020', 'Water', 'expense', false), ('6030', 'Internet and phone', 'expense', false),
  ('6040', 'Repairs and maintenance', 'expense', false), ('6050', 'Fuel', 'expense', false),
  ('6060', 'Supplies', 'expense', false), ('6080', 'General expenses', 'expense', true),
  ('6090', 'Cash over and short', 'expense', true)
ON CONFLICT (code) DO NOTHING;

ALTER TABLE public.gl_accounts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "gl_accounts_select" ON public.gl_accounts;
CREATE POLICY "gl_accounts_select" ON public.gl_accounts FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "gl_accounts_manage" ON public.gl_accounts;
CREATE POLICY "gl_accounts_manage" ON public.gl_accounts FOR ALL TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.gl_accounts FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.gl_accounts TO authenticated;

CREATE OR REPLACE FUNCTION public.gl_accounts_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Accounts cannot be deleted; deactivate them instead' USING ERRCODE = '42501';
  END IF;
  IF OLD.is_system AND (NEW.code <> OLD.code OR NEW.type <> OLD.type OR NEW.is_active = false) THEN
    RAISE EXCEPTION 'Account % is used by automatic posting and cannot be changed or deactivated', OLD.code USING ERRCODE = '42501';
  END IF;
  IF NEW.code <> OLD.code AND EXISTS (SELECT 1 FROM public.gl_lines WHERE account_id = OLD.id) THEN
    RAISE EXCEPTION 'An account with postings cannot be renumbered' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

-- ---------------------------------------------------------------------------
-- Journals (append-only, balanced, period-locked)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.gl_journals (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  journal_no    BIGSERIAL UNIQUE,
  entry_date    DATE NOT NULL DEFAULT current_date,
  memo          TEXT NOT NULL,
  kind          TEXT NOT NULL DEFAULT 'auto' CHECK (kind IN ('auto', 'manual', 'reversal')),
  source_table  TEXT,
  source_id     TEXT,
  source_event  TEXT NOT NULL DEFAULT 'post',
  reason        TEXT,
  approval_id   UUID UNIQUE REFERENCES public.approval_requests(id),
  reversal_of   UUID UNIQUE REFERENCES public.gl_journals(id),
  created_by    UUID,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS gl_journals_source_once ON public.gl_journals (source_table, source_id, source_event)
  WHERE kind = 'auto' AND source_table IS NOT NULL;
CREATE INDEX IF NOT EXISTS gl_journals_date ON public.gl_journals (entry_date);

CREATE TABLE IF NOT EXISTS public.gl_lines (
  id         BIGSERIAL PRIMARY KEY,
  journal_id UUID NOT NULL REFERENCES public.gl_journals(id),
  account_id UUID NOT NULL REFERENCES public.gl_accounts(id),
  debit      NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (debit >= 0),
  credit     NUMERIC(14, 2) NOT NULL DEFAULT 0 CHECK (credit >= 0),
  CHECK (debit = 0 OR credit = 0),
  CHECK (debit > 0 OR credit > 0)
);
CREATE INDEX IF NOT EXISTS gl_lines_journal ON public.gl_lines (journal_id);
CREATE INDEX IF NOT EXISTS gl_lines_account ON public.gl_lines (account_id);

DROP TRIGGER IF EXISTS gl_accounts_protect ON public.gl_accounts;
CREATE TRIGGER gl_accounts_protect BEFORE UPDATE OR DELETE ON public.gl_accounts
  FOR EACH ROW EXECUTE FUNCTION public.gl_accounts_guard();

ALTER TABLE public.gl_journals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.gl_lines ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "gl_journals_select" ON public.gl_journals;
CREATE POLICY "gl_journals_select" ON public.gl_journals FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS "gl_lines_select" ON public.gl_lines;
CREATE POLICY "gl_lines_select" ON public.gl_lines FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.gl_journals, public.gl_lines FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.gl_journals, public.gl_lines TO authenticated;

CREATE OR REPLACE FUNCTION public.gl_immutable() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  RAISE EXCEPTION 'Ledger entries cannot be changed or deleted; post a reversal instead' USING ERRCODE = '42501';
END $$;
DROP TRIGGER IF EXISTS gl_journals_immutable ON public.gl_journals;
CREATE TRIGGER gl_journals_immutable BEFORE UPDATE OR DELETE ON public.gl_journals FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS gl_lines_immutable ON public.gl_lines;
CREATE TRIGGER gl_lines_immutable BEFORE UPDATE OR DELETE ON public.gl_lines FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS gl_journals_truncate ON public.gl_journals;
CREATE TRIGGER gl_journals_truncate BEFORE TRUNCATE ON public.gl_journals FOR EACH STATEMENT EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS gl_lines_truncate ON public.gl_lines;
CREATE TRIGGER gl_lines_truncate BEFORE TRUNCATE ON public.gl_lines FOR EACH STATEMENT EXECUTE FUNCTION public.gl_immutable();

-- Every journal must balance (checked at commit, after all its lines are in).
CREATE OR REPLACE FUNCTION public.gl_check_balanced() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE d NUMERIC; c NUMERIC;
BEGIN
  SELECT COALESCE(sum(debit), 0), COALESCE(sum(credit), 0) INTO d, c FROM public.gl_lines WHERE journal_id = NEW.journal_id;
  IF d <> c THEN
    RAISE EXCEPTION 'Journal does not balance: debits % vs credits %', d, c USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS gl_lines_balanced ON public.gl_lines;
CREATE CONSTRAINT TRIGGER gl_lines_balanced AFTER INSERT ON public.gl_lines
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.gl_check_balanced();

-- ---------------------------------------------------------------------------
-- Periods
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.gl_periods (
  month       DATE PRIMARY KEY CHECK (month = date_trunc('month', month)::DATE),
  status      TEXT NOT NULL DEFAULT 'closed' CHECK (status IN ('open', 'closed')),
  closed_by   UUID,
  closed_at   TIMESTAMPTZ,
  reopened_by UUID,
  reopened_at TIMESTAMPTZ,
  reopen_reason TEXT
);
ALTER TABLE public.gl_periods ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "gl_periods_select" ON public.gl_periods;
CREATE POLICY "gl_periods_select" ON public.gl_periods FOR SELECT TO authenticated USING (public.app_is_finance());
REVOKE ALL ON public.gl_periods FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.gl_periods TO authenticated;

CREATE OR REPLACE FUNCTION public.gl_period_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.gl_periods WHERE month = date_trunc('month', NEW.entry_date)::DATE AND status = 'closed') THEN
    RAISE EXCEPTION 'The books for % are closed', to_char(NEW.entry_date, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS gl_journals_period ON public.gl_journals;
CREATE TRIGGER gl_journals_period BEFORE INSERT ON public.gl_journals FOR EACH ROW EXECUTE FUNCTION public.gl_period_guard();

CREATE OR REPLACE FUNCTION public.close_period(p_month DATE) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can close a period' USING ERRCODE = '42501';
  END IF;
  IF m >= date_trunc('month', current_date)::DATE THEN
    RAISE EXCEPTION 'A month can only be closed after it has ended' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.gl_periods (month, status, closed_by, closed_at) VALUES (m, 'closed', auth.uid(), now())
  ON CONFLICT (month) DO UPDATE SET status = 'closed', closed_by = auth.uid(), closed_at = now();
END $$;

-- Reopening needs an approved period_reopen request (subject_id = the month) decided by someone else.
CREATE OR REPLACE FUNCTION public.reopen_period(p_month DATE, p_approval_id UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE; a RECORD;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can reopen a closed month' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO a FROM public.approval_requests WHERE id = p_approval_id;
  IF NOT FOUND OR a.kind <> 'period_reopen' OR a.status <> 'approved' OR a.subject_id IS DISTINCT FROM m::TEXT
     OR a.decided_by IS NULL OR a.decided_by = a.requested_by THEN
    RAISE EXCEPTION 'An approved request from the owner for % is needed to reopen it', to_char(m, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  UPDATE public.gl_periods SET status = 'open', reopened_by = auth.uid(), reopened_at = now(), reopen_reason = a.reason WHERE month = m;
END $$;

-- ---------------------------------------------------------------------------
-- Internal posting helper (not callable by clients)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.gl_post(
  p_date DATE, p_memo TEXT, p_source_table TEXT, p_source_id TEXT, p_lines JSONB,
  p_event TEXT DEFAULT 'post', p_kind TEXT DEFAULT 'auto', p_reason TEXT DEFAULT NULL,
  p_approval UUID DEFAULT NULL, p_reversal_of UUID DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE jid UUID; l JSONB; acc UUID;
BEGIN
  INSERT INTO public.gl_journals (entry_date, memo, kind, source_table, source_id, source_event, reason, approval_id, reversal_of, created_by)
  VALUES (COALESCE(p_date, current_date), p_memo, p_kind, p_source_table, p_source_id, p_event, p_reason, p_approval, p_reversal_of, auth.uid())
  ON CONFLICT DO NOTHING
  RETURNING id INTO jid;
  IF jid IS NULL THEN RETURN NULL; END IF;   -- already posted for this event
  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    SELECT id INTO acc FROM public.gl_accounts WHERE code = l ->> 'code';
    IF acc IS NULL THEN RAISE EXCEPTION 'Unknown account %', l ->> 'code'; END IF;
    IF COALESCE((l ->> 'debit')::NUMERIC, 0) > 0 OR COALESCE((l ->> 'credit')::NUMERIC, 0) > 0 THEN
      INSERT INTO public.gl_lines (journal_id, account_id, debit, credit)
      VALUES (jid, acc, ROUND(COALESCE((l ->> 'debit')::NUMERIC, 0), 2), ROUND(COALESCE((l ->> 'credit')::NUMERIC, 0), 2));
    END IF;
  END LOOP;
  RETURN jid;
END $$;
REVOKE ALL ON FUNCTION public.gl_post(DATE, TEXT, TEXT, TEXT, JSONB, TEXT, TEXT, TEXT, UUID, UUID) FROM PUBLIC, anon, authenticated;

-- Map free-text payment methods used across the app to the ledger's methods.
CREATE OR REPLACE FUNCTION public.normalize_method(p TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN lower(coalesce(p, '')) ~ '(momo|mobile|mtn|vodafone|telecel|airtel|wallet)' THEN 'mobile_money'
    WHEN lower(coalesce(p, '')) ~ '(card|credit|debit|visa|master|pos)' THEN 'card'
    WHEN lower(coalesce(p, '')) ~ '(bank|transfer|cheque|check|wire)' THEN 'bank'
    WHEN lower(coalesce(p, '')) ~ '(room|folio|charge|account|credit account)' THEN 'room_charge'
    ELSE 'cash' END;
$$;

CREATE OR REPLACE FUNCTION public.method_account(p_method TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_method WHEN 'cash' THEN '1000' WHEN 'mobile_money' THEN '1010' WHEN 'bank' THEN '1020'
                       WHEN 'card' THEN '1030' ELSE '1100' END;
$$;

CREATE OR REPLACE FUNCTION public.department_account(p_dept TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_dept WHEN 'rooms' THEN '4000' WHEN 'restaurant' THEN '4100' WHEN 'bar' THEN '4200'
                     WHEN 'pool' THEN '4300' WHEN 'deposit' THEN '2200' ELSE '4400' END;
$$;

-- ---------------------------------------------------------------------------
-- Payments: every receipt by method, with a reference that can be checked against the bank / mobile-money record
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.payments (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  paid_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  business_date DATE NOT NULL DEFAULT current_date,
  department   TEXT NOT NULL CHECK (department IN ('rooms', 'restaurant', 'bar', 'pool', 'services', 'deposit')),
  method       TEXT NOT NULL CHECK (method IN ('cash', 'mobile_money', 'card', 'bank', 'room_charge')),
  amount       NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  reference    TEXT,
  payer        TEXT,
  received_by  UUID DEFAULT auth.uid(),
  source_table TEXT,
  source_id    TEXT,
  post_ledger  BOOLEAN NOT NULL DEFAULT true,   -- false when the source posts its own journal (check-out settlement)
  method_assumed BOOLEAN NOT NULL DEFAULT false,
  notes        TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (method NOT IN ('mobile_money', 'bank', 'card') OR reference IS NOT NULL OR source_table IS NOT NULL)
);
CREATE UNIQUE INDEX IF NOT EXISTS payments_reference_unique ON public.payments (method, lower(btrim(reference)))
  WHERE reference IS NOT NULL AND btrim(reference) <> '';
CREATE UNIQUE INDEX IF NOT EXISTS payments_source_once ON public.payments (source_table, source_id) WHERE source_table IS NOT NULL;
CREATE INDEX IF NOT EXISTS payments_day ON public.payments (business_date, department, method);
CREATE INDEX IF NOT EXISTS payments_cashier ON public.payments (received_by, business_date);

ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "payments_select" ON public.payments;
CREATE POLICY "payments_select" ON public.payments FOR SELECT TO authenticated
  USING (public.app_is_finance() OR received_by = auth.uid());
DROP POLICY IF EXISTS "payments_insert" ON public.payments;
CREATE POLICY "payments_insert" ON public.payments FOR INSERT TO authenticated WITH CHECK (received_by = auth.uid());
REVOKE ALL ON public.payments FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON public.payments TO authenticated;

CREATE OR REPLACE FUNCTION public.payments_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    RAISE EXCEPTION 'Payments cannot be changed or deleted; record a refund approved by a manager instead' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL THEN NEW.received_by := auth.uid(); END IF;   -- always the signed-in person
  IF NEW.reference IS NOT NULL THEN NEW.reference := btrim(NEW.reference); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS payments_protect ON public.payments;
CREATE TRIGGER payments_protect BEFORE INSERT OR UPDATE OR DELETE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.payments_guard();
DROP TRIGGER IF EXISTS payments_no_truncate ON public.payments;
CREATE TRIGGER payments_no_truncate BEFORE TRUNCATE ON public.payments FOR EACH STATEMENT EXECUTE FUNCTION public.gl_immutable();

-- Post a receipt: Dr cash/momo/bank/card (or receivable), Cr revenue (net of tax) and tax payable.
CREATE OR REPLACE FUNCTION public.payments_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rate NUMERIC; tax NUMERIC := 0; lines JSONB;
BEGIN
  IF NOT NEW.post_ledger THEN RETURN NEW; END IF;
  IF NEW.department <> 'deposit' THEN
    SELECT COALESCE((value ->> NEW.department)::NUMERIC, 0) INTO rate FROM public.hotel_settings WHERE key = 'tax_rates';
    tax := ROUND(NEW.amount * COALESCE(rate, 0) / (100 + COALESCE(rate, 0)), 2);
  END IF;
  lines := jsonb_build_array(
    jsonb_build_object('code', public.method_account(NEW.method), 'debit', NEW.amount),
    jsonb_build_object('code', public.department_account(NEW.department), 'credit', NEW.amount - tax));
  IF tax > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '2100', 'credit', tax)); END IF;
  PERFORM public.gl_post(NEW.business_date, format('%s receipt (%s)', initcap(NEW.department), NEW.method),
                         'payments', NEW.id::TEXT, lines);
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS payments_to_ledger ON public.payments;
CREATE TRIGGER payments_to_ledger AFTER INSERT ON public.payments FOR EACH ROW EXECUTE FUNCTION public.payments_post();

-- Receipts created by the screens that already exist -------------------------------------------------
ALTER TABLE public.checkin_records ADD COLUMN IF NOT EXISTS deposit_method TEXT DEFAULT 'cash';
ALTER TABLE public.checkin_records ADD COLUMN IF NOT EXISTS deposit_reference TEXT;

CREATE OR REPLACE FUNCTION public.src_pool_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m TEXT := public.normalize_method(NEW.payment_method);
BEGIN
  IF COALESCE(NEW.amount, 0) > 0 AND m <> 'room_charge' THEN
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, method_assumed, business_date)
    VALUES ('pool', m, NEW.amount, NEW.guest_name, 'pool_visits', NEW.id::TEXT, auth.uid(), NEW.payment_method IS NULL, current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.src_deposit_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF COALESCE(NEW.deposit_amount, 0) > 0 THEN
    INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, business_date)
    VALUES ('deposit', public.normalize_method(NEW.deposit_method), NEW.deposit_amount, NEW.deposit_reference, NEW.guest_name,
            'checkin_records', NEW.id::TEXT, COALESCE(NEW.checked_in_by, auth.uid()), current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.src_order_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m TEXT := public.normalize_method(NEW.payment_method);
BEGIN
  IF NEW.payment_status = 'paid' AND COALESCE(OLD.payment_status, '') <> 'paid' AND COALESCE(NEW.total_amount, 0) > 0
     AND m <> 'room_charge' THEN
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, method_assumed, business_date)
    VALUES ('restaurant', m, NEW.total_amount, NULL, 'restaurant_orders', NEW.id::TEXT, auth.uid(), NEW.payment_method IS NULL, current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

DO $$
BEGIN
  IF to_regclass('public.pool_visits') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS pool_visit_payment ON public.pool_visits;
    CREATE TRIGGER pool_visit_payment AFTER INSERT ON public.pool_visits FOR EACH ROW EXECUTE FUNCTION public.src_pool_payment();
  END IF;
  IF to_regclass('public.checkin_records') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS checkin_deposit_payment ON public.checkin_records;
    CREATE TRIGGER checkin_deposit_payment AFTER INSERT ON public.checkin_records FOR EACH ROW EXECUTE FUNCTION public.src_deposit_payment();
  END IF;
  IF to_regclass('public.restaurant_orders') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS restaurant_order_payment ON public.restaurant_orders;
    CREATE TRIGGER restaurant_order_payment AFTER UPDATE OF payment_status ON public.restaurant_orders FOR EACH ROW EXECUTE FUNCTION public.src_order_payment();
  END IF;
END $$;

-- Cash/momo/card taken by a cashier outside those screens (bar sales, services, invoices): record it here.
CREATE OR REPLACE FUNCTION public.record_payment(
  p_department TEXT, p_method TEXT, p_amount NUMERIC, p_reference TEXT DEFAULT NULL,
  p_payer TEXT DEFAULT NULL, p_notes TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE pid UUID;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  INSERT INTO public.payments (department, method, amount, reference, payer, notes, received_by)
  VALUES (p_department, p_method, p_amount, p_reference, p_payer, p_notes, auth.uid()) RETURNING id INTO pid;
  RETURN pid;
END $$;
GRANT EXECUTE ON FUNCTION public.record_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Manual journals (reason + approval by a different manager) and reversals
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.post_manual_journal(
  p_date DATE, p_memo TEXT, p_reason TEXT, p_lines JSONB, p_approval_id UUID
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a RECORD; jid UUID;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can post journals' USING ERRCODE = '42501'; END IF;
  IF char_length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'A reason is required for a manual journal' USING ERRCODE = '22023'; END IF;
  SELECT * INTO a FROM public.approval_requests WHERE id = p_approval_id;
  IF NOT FOUND OR a.kind <> 'manual_journal' OR a.status <> 'approved' OR a.requested_by <> auth.uid()
     OR a.decided_by IS NULL OR a.decided_by = auth.uid() THEN
    RAISE EXCEPTION 'An approved manual_journal request from you, decided by someone else, is required' USING ERRCODE = '42501';
  END IF;
  jid := public.gl_post(p_date, p_memo, 'manual', p_approval_id::TEXT, p_lines, 'post', 'manual', p_reason, p_approval_id);
  IF jid IS NULL THEN RAISE EXCEPTION 'This approval was already used' USING ERRCODE = '23505'; END IF;
  RETURN jid;
END $$;
GRANT EXECUTE ON FUNCTION public.post_manual_journal(DATE, TEXT, TEXT, JSONB, UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.reverse_journal(p_journal_id UUID, p_reason TEXT) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j RECORD; lines JSONB; rid UUID;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only management can reverse a journal' USING ERRCODE = '42501'; END IF;
  IF char_length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'A reason is required' USING ERRCODE = '22023'; END IF;
  SELECT * INTO j FROM public.gl_journals WHERE id = p_journal_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Journal not found'; END IF;
  IF j.kind = 'reversal' THEN RAISE EXCEPTION 'A reversal cannot be reversed'; END IF;
  SELECT jsonb_agg(jsonb_build_object('code', a.code, 'debit', l.credit, 'credit', l.debit)) INTO lines
  FROM public.gl_lines l JOIN public.gl_accounts a ON a.id = l.account_id WHERE l.journal_id = j.id;
  rid := public.gl_post(current_date, 'Reversal of journal #' || j.journal_no, 'reversal', j.id::TEXT, lines, 'post', 'reversal', p_reason, NULL, j.id);
  IF rid IS NULL THEN RAISE EXCEPTION 'Journal #% was already reversed', j.journal_no USING ERRCODE = '23505'; END IF;
  RETURN rid;
END $$;
GRANT EXECUTE ON FUNCTION public.reverse_journal(UUID, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Statements
-- ---------------------------------------------------------------------------
-- Activity between two dates, per account.
CREATE OR REPLACE FUNCTION public.gl_trial_balance(p_from DATE, p_to DATE)
RETURNS TABLE (code TEXT, name TEXT, type TEXT, debit NUMERIC, credit NUMERIC)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT a.code, a.name, a.type, COALESCE(s.d, 0), COALESCE(s.c, 0)
  FROM public.gl_accounts a
  LEFT JOIN (
    SELECT l.account_id, sum(l.debit) AS d, sum(l.credit) AS c
    FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id
    WHERE j.entry_date BETWEEN p_from AND p_to GROUP BY l.account_id
  ) s ON s.account_id = a.id
  ORDER BY a.code;
END $$;
GRANT EXECUTE ON FUNCTION public.gl_trial_balance(DATE, DATE) TO authenticated;

-- Cumulative balances up to a date (balance sheet).
CREATE OR REPLACE FUNCTION public.gl_balances_as_of(p_to DATE)
RETURNS TABLE (code TEXT, name TEXT, type TEXT, debit NUMERIC, credit NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT * FROM public.gl_trial_balance('1900-01-01'::DATE, p_to);
$$;
GRANT EXECUTE ON FUNCTION public.gl_balances_as_of(DATE) TO authenticated;

-- Account statement: every line with its journal, source and who posted it.
CREATE OR REPLACE FUNCTION public.gl_account_ledger(p_code TEXT, p_from DATE, p_to DATE)
RETURNS TABLE (entry_date DATE, journal_no BIGINT, memo TEXT, kind TEXT, source_table TEXT, source_id TEXT,
               debit NUMERIC, credit NUMERIC, created_by UUID)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  SELECT j.entry_date, j.journal_no, j.memo, j.kind, j.source_table, j.source_id, l.debit, l.credit, j.created_by
  FROM public.gl_lines l JOIN public.gl_journals j ON j.id = l.journal_id JOIN public.gl_accounts a ON a.id = l.account_id
  WHERE a.code = p_code AND j.entry_date BETWEEN p_from AND p_to
  ORDER BY j.entry_date, j.journal_no;
END $$;
GRANT EXECUTE ON FUNCTION public.gl_account_ledger(TEXT, DATE, DATE) TO authenticated;

-- Audit new tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['gl_accounts', 'gl_periods', 'hotel_settings', 'payments'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------- migrations/20261103_cash_controls.sql
-- =====================================================================================
-- Cash controls (proposal sections 5 and 6)
--   * expenses                receipt + category + approver; budgets per category
--   * petty cash              floats per department, numbered vouchers, shift counts
--   * daily cash-up           blind count per cashier; expected figures come from recorded receipts
--   * bank / mobile-money reconciliation: revenue earned vs money actually received
-- Needs 20261102_accounting_ledger.sql. Safe to run more than once.
-- =====================================================================================

-- Receipts bucket (private). Staff upload; finance reads.
INSERT INTO storage.buckets (id, name, public) VALUES ('receipts', 'receipts', false) ON CONFLICT (id) DO NOTHING;
DROP POLICY IF EXISTS "receipts_upload" ON storage.objects;
CREATE POLICY "receipts_upload" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'receipts');
DROP POLICY IF EXISTS "receipts_read" ON storage.objects;
CREATE POLICY "receipts_read" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'receipts' AND (public.app_is_finance() OR owner = auth.uid()));

-- Shared guard: rows here are never deleted.
CREATE OR REPLACE FUNCTION public.no_delete() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  RAISE EXCEPTION 'Records in % cannot be deleted', TG_TABLE_NAME USING ERRCODE = '42501';
END $$;

-- ---------------------------------------------------------------------------
-- Expenses and budgets
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.expense_budgets (
  account_id UUID NOT NULL REFERENCES public.gl_accounts(id),
  month      DATE NOT NULL CHECK (month = date_trunc('month', month)::DATE),
  amount     NUMERIC(14, 2) NOT NULL CHECK (amount >= 0),
  PRIMARY KEY (account_id, month)
);
ALTER TABLE public.expense_budgets ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "budgets_select" ON public.expense_budgets;
CREATE POLICY "budgets_select" ON public.expense_budgets FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS "budgets_write" ON public.expense_budgets;
CREATE POLICY "budgets_write" ON public.expense_budgets FOR ALL TO authenticated
  USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.expense_budgets FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.expense_budgets TO authenticated;

CREATE TABLE IF NOT EXISTS public.expenses (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  expense_no    BIGSERIAL UNIQUE,
  expense_date  DATE NOT NULL DEFAULT current_date,
  account_id    UUID NOT NULL REFERENCES public.gl_accounts(id),
  amount        NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  payee         TEXT NOT NULL CHECK (char_length(btrim(payee)) >= 2),
  description   TEXT NOT NULL CHECK (char_length(btrim(description)) >= 3),
  receipt_path  TEXT NOT NULL CHECK (char_length(btrim(receipt_path)) >= 3),
  paid_from     TEXT NOT NULL CHECK (paid_from IN ('cash', 'mobile_money', 'bank')),
  payment_ref   TEXT,
  status        TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by  UUID NOT NULL DEFAULT auth.uid(),
  approved_by   UUID,
  decided_at    TIMESTAMPTZ,
  decision_note TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS expenses_status ON public.expenses (status, expense_date DESC);
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "expenses_select" ON public.expenses;
CREATE POLICY "expenses_select" ON public.expenses FOR SELECT TO authenticated USING (public.app_is_finance() OR requested_by = auth.uid());
DROP POLICY IF EXISTS "expenses_insert" ON public.expenses;
CREATE POLICY "expenses_insert" ON public.expenses FOR INSERT TO authenticated WITH CHECK (requested_by = auth.uid());
DROP POLICY IF EXISTS "expenses_decide" ON public.expenses;
CREATE POLICY "expenses_decide" ON public.expenses FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
REVOKE ALL ON public.expenses FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE ON public.expenses TO authenticated;

CREATE OR REPLACE FUNCTION public.expenses_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE acc RECORD; spent NUMERIC; budget NUMERIC; paid_account TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT * INTO acc FROM public.gl_accounts WHERE id = NEW.account_id;
    IF acc.type NOT IN ('expense', 'cogs') OR NOT acc.is_active THEN
      RAISE EXCEPTION 'Choose an active expense category' USING ERRCODE = '22023';
    END IF;
    IF auth.uid() IS NOT NULL THEN NEW.requested_by := auth.uid(); END IF;
    NEW.status := 'pending'; NEW.approved_by := NULL; NEW.decided_at := NULL;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'pending' THEN
    RAISE EXCEPTION 'This expense was already % and cannot be changed', OLD.status USING ERRCODE = '42501';
  END IF;
  IF to_jsonb(NEW) - 'status' - 'approved_by' - 'decided_at' - 'decision_note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'approved_by' - 'decided_at' - 'decision_note' THEN
    RAISE EXCEPTION 'Only the decision can be recorded on an expense' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'pending' THEN RETURN NEW; END IF;

  IF auth.uid() IS NOT NULL THEN
    IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve expenses' USING ERRCODE = '42501'; END IF;
    IF auth.uid() = OLD.requested_by THEN RAISE EXCEPTION 'You cannot approve your own expense' USING ERRCODE = '42501'; END IF;
    NEW.approved_by := auth.uid();
  END IF;
  NEW.decided_at := now();

  IF NEW.status = 'approved' THEN
    -- Budget: spending beyond the month's budget needs an administrator (the owner).
    SELECT amount INTO budget FROM public.expense_budgets WHERE account_id = NEW.account_id AND month = date_trunc('month', NEW.expense_date)::DATE;
    IF budget IS NOT NULL THEN
      SELECT COALESCE(sum(amount), 0) INTO spent FROM public.expenses
      WHERE account_id = NEW.account_id AND status = 'approved' AND id <> NEW.id
        AND date_trunc('month', expense_date) = date_trunc('month', NEW.expense_date);
      IF spent + NEW.amount > budget AND auth.uid() IS NOT NULL AND NOT public.app_is_admin() THEN
        RAISE EXCEPTION 'This would take the category over its monthly budget (% of %); the owner must approve it', spent + NEW.amount, budget USING ERRCODE = '42501';
      END IF;
    END IF;
    paid_account := public.method_account(NEW.paid_from);
    PERFORM public.gl_post(NEW.expense_date, format('Expense #%s: %s', NEW.expense_no, NEW.description), 'expenses', NEW.id::TEXT,
      jsonb_build_array(
        jsonb_build_object('code', (SELECT code FROM public.gl_accounts WHERE id = NEW.account_id), 'debit', NEW.amount),
        jsonb_build_object('code', paid_account, 'credit', NEW.amount)));
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS expenses_protect ON public.expenses;
CREATE TRIGGER expenses_protect BEFORE INSERT OR UPDATE ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.expenses_guard();
DROP TRIGGER IF EXISTS expenses_no_delete ON public.expenses;
CREATE TRIGGER expenses_no_delete BEFORE DELETE ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.no_delete();

-- ---------------------------------------------------------------------------
-- Petty cash
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.petty_cash_floats (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  department  TEXT NOT NULL UNIQUE,
  custodian   UUID NOT NULL,
  float_size  NUMERIC(12, 2) NOT NULL CHECK (float_size >= 0),   -- the agreed imprest amount
  is_active   BOOLEAN NOT NULL DEFAULT true,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.petty_cash_topups (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  float_id   UUID NOT NULL REFERENCES public.petty_cash_floats(id),
  amount     NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  note       TEXT,
  topped_up_by UUID NOT NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE SEQUENCE IF NOT EXISTS public.petty_cash_voucher_seq;
CREATE TABLE IF NOT EXISTS public.petty_cash_vouchers (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  voucher_no   TEXT NOT NULL UNIQUE DEFAULT ('PV-' || lpad(nextval('public.petty_cash_voucher_seq')::TEXT, 6, '0')),
  float_id     UUID NOT NULL REFERENCES public.petty_cash_floats(id),
  account_id   UUID NOT NULL REFERENCES public.gl_accounts(id),
  amount       NUMERIC(12, 2) NOT NULL CHECK (amount > 0),
  payee        TEXT NOT NULL CHECK (char_length(btrim(payee)) >= 2),
  description  TEXT NOT NULL CHECK (char_length(btrim(description)) >= 3),
  receipt_path TEXT NOT NULL CHECK (char_length(btrim(receipt_path)) >= 3),
  status       TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  requested_by UUID NOT NULL DEFAULT auth.uid(),
  approved_by  UUID,
  decided_at   TIMESTAMPTZ,
  decision_note TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.petty_cash_counts (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  float_id      UUID NOT NULL REFERENCES public.petty_cash_floats(id),
  shift         TEXT NOT NULL DEFAULT 'day',
  counted       NUMERIC(12, 2) NOT NULL CHECK (counted >= 0),
  expected      NUMERIC(12, 2) NOT NULL,
  difference    NUMERIC(12, 2) NOT NULL,
  counted_by    UUID NOT NULL DEFAULT auth.uid(),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['petty_cash_floats', 'petty_cash_topups', 'petty_cash_vouchers', 'petty_cash_counts'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON public.petty_cash_floats TO authenticated;
GRANT SELECT, INSERT ON public.petty_cash_topups, public.petty_cash_counts TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.petty_cash_vouchers TO authenticated;

CREATE OR REPLACE FUNCTION public.petty_cash_balance(p_float UUID) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((SELECT sum(amount) FROM public.petty_cash_topups WHERE float_id = p_float), 0)
       + COALESCE((SELECT sum(difference) FROM public.petty_cash_counts WHERE float_id = p_float), 0)
       - COALESCE((SELECT sum(amount) FROM public.petty_cash_vouchers WHERE float_id = p_float AND status = 'approved'), 0);
$$;

DROP POLICY IF EXISTS "floats_select" ON public.petty_cash_floats;
CREATE POLICY "floats_select" ON public.petty_cash_floats FOR SELECT TO authenticated USING (public.app_is_finance() OR custodian = auth.uid());
DROP POLICY IF EXISTS "floats_manage" ON public.petty_cash_floats;
CREATE POLICY "floats_manage" ON public.petty_cash_floats FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "topups_select" ON public.petty_cash_topups;
CREATE POLICY "topups_select" ON public.petty_cash_topups FOR SELECT TO authenticated USING (public.app_is_finance());
DROP POLICY IF EXISTS "topups_insert" ON public.petty_cash_topups;
CREATE POLICY "topups_insert" ON public.petty_cash_topups FOR INSERT TO authenticated WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "vouchers_select" ON public.petty_cash_vouchers;
CREATE POLICY "vouchers_select" ON public.petty_cash_vouchers FOR SELECT TO authenticated
  USING (public.app_is_finance() OR requested_by = auth.uid()
         OR EXISTS (SELECT 1 FROM public.petty_cash_floats f WHERE f.id = float_id AND f.custodian = auth.uid()));
DROP POLICY IF EXISTS "vouchers_insert" ON public.petty_cash_vouchers;
CREATE POLICY "vouchers_insert" ON public.petty_cash_vouchers FOR INSERT TO authenticated
  WITH CHECK (requested_by = auth.uid()
              AND EXISTS (SELECT 1 FROM public.petty_cash_floats f WHERE f.id = float_id AND f.is_active AND (f.custodian = auth.uid() OR public.app_is_manager())));
DROP POLICY IF EXISTS "vouchers_decide" ON public.petty_cash_vouchers;
CREATE POLICY "vouchers_decide" ON public.petty_cash_vouchers FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "counts_select" ON public.petty_cash_counts;
CREATE POLICY "counts_select" ON public.petty_cash_counts FOR SELECT TO authenticated
  USING (public.app_is_finance() OR counted_by = auth.uid());

-- Top-ups come from cash on hand into petty cash.
CREATE OR REPLACE FUNCTION public.petty_topup_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL THEN NEW.topped_up_by := auth.uid(); END IF;
  RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.petty_topup_ledger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.gl_post(current_date, 'Petty cash top-up', 'petty_cash_topups', NEW.id::TEXT,
    jsonb_build_array(jsonb_build_object('code', '1300', 'debit', NEW.amount), jsonb_build_object('code', '1000', 'credit', NEW.amount)));
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS petty_topup_before ON public.petty_cash_topups;
CREATE TRIGGER petty_topup_before BEFORE INSERT ON public.petty_cash_topups FOR EACH ROW EXECUTE FUNCTION public.petty_topup_post();
DROP TRIGGER IF EXISTS petty_topup_after ON public.petty_cash_topups;
CREATE TRIGGER petty_topup_after AFTER INSERT ON public.petty_cash_topups FOR EACH ROW EXECUTE FUNCTION public.petty_topup_ledger();

-- Vouchers: within the limit and the float balance they post at once; above the limit a manager must approve.
CREATE OR REPLACE FUNCTION public.voucher_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE lim NUMERIC := public.setting_num('petty_cash_limit', 100); bal NUMERIC; acc RECORD; code TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT * INTO acc FROM public.gl_accounts WHERE id = NEW.account_id;
    IF acc.type NOT IN ('expense', 'cogs') OR NOT acc.is_active THEN RAISE EXCEPTION 'Choose an active expense category' USING ERRCODE = '22023'; END IF;
    IF auth.uid() IS NOT NULL THEN NEW.requested_by := auth.uid(); END IF;
    NEW.approved_by := NULL; NEW.decided_at := NULL; NEW.status := 'pending';
    IF NEW.amount <= lim THEN
      bal := public.petty_cash_balance(NEW.float_id);
      IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
      NEW.status := 'approved'; NEW.decided_at := now(); NEW.decision_note := 'Within the petty cash limit';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'pending' THEN RAISE EXCEPTION 'This voucher was already % and cannot be changed', OLD.status USING ERRCODE = '42501'; END IF;
  IF to_jsonb(NEW) - 'status' - 'approved_by' - 'decided_at' - 'decision_note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'approved_by' - 'decided_at' - 'decision_note' THEN
    RAISE EXCEPTION 'Only the decision can be recorded on a voucher' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'pending' THEN RETURN NEW; END IF;
  IF auth.uid() IS NOT NULL THEN
    IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve vouchers' USING ERRCODE = '42501'; END IF;
    IF auth.uid() = OLD.requested_by THEN RAISE EXCEPTION 'You cannot approve your own voucher' USING ERRCODE = '42501'; END IF;
    NEW.approved_by := auth.uid();
  END IF;
  NEW.decided_at := now();
  IF NEW.status = 'approved' THEN
    bal := public.petty_cash_balance(NEW.float_id);
    IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
  END IF;
  RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION public.voucher_ledger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status = 'approved' AND (TG_OP = 'INSERT' OR OLD.status <> 'approved') THEN
    PERFORM public.gl_post(current_date, format('Petty cash %s: %s', NEW.voucher_no, NEW.description), 'petty_cash_vouchers', NEW.id::TEXT,
      jsonb_build_array(
        jsonb_build_object('code', (SELECT code FROM public.gl_accounts WHERE id = NEW.account_id), 'debit', NEW.amount),
        jsonb_build_object('code', '1300', 'credit', NEW.amount)));
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS voucher_before ON public.petty_cash_vouchers;
CREATE TRIGGER voucher_before BEFORE INSERT OR UPDATE ON public.petty_cash_vouchers FOR EACH ROW EXECUTE FUNCTION public.voucher_guard();
DROP TRIGGER IF EXISTS voucher_after ON public.petty_cash_vouchers;
CREATE TRIGGER voucher_after AFTER INSERT OR UPDATE ON public.petty_cash_vouchers FOR EACH ROW EXECUTE FUNCTION public.voucher_ledger();

-- Shift count: the custodian counts the drawer; the expected balance is worked out here, not typed in.
CREATE OR REPLACE FUNCTION public.count_petty_cash(p_float UUID, p_counted NUMERIC, p_shift TEXT DEFAULT 'day') RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE f RECORD; exp NUMERIC; diff NUMERIC; cid UUID;
BEGIN
  SELECT * INTO f FROM public.petty_cash_floats WHERE id = p_float;
  IF NOT FOUND THEN RAISE EXCEPTION 'Float not found'; END IF;
  IF auth.uid() IS NULL OR (f.custodian <> auth.uid() AND NOT public.app_is_manager()) THEN
    RAISE EXCEPTION 'Only the custodian or a manager can count this float' USING ERRCODE = '42501';
  END IF;
  exp := public.petty_cash_balance(p_float);
  diff := ROUND(p_counted - exp, 2);
  INSERT INTO public.petty_cash_counts (float_id, shift, counted, expected, difference, counted_by)
  VALUES (p_float, COALESCE(NULLIF(btrim(p_shift), ''), 'day'), p_counted, exp, diff, auth.uid()) RETURNING id INTO cid;
  IF diff <> 0 THEN
    PERFORM public.gl_post(current_date, format('Petty cash count difference (%s)', f.department), 'petty_cash_counts', cid::TEXT,
      CASE WHEN diff < 0
        THEN jsonb_build_array(jsonb_build_object('code', '6090', 'debit', -diff), jsonb_build_object('code', '1300', 'credit', -diff))
        ELSE jsonb_build_array(jsonb_build_object('code', '1300', 'debit', diff), jsonb_build_object('code', '6090', 'credit', diff)) END);
  END IF;
  RETURN jsonb_build_object('counted', p_counted, 'expected', exp, 'difference', diff);
END $$;
GRANT EXECUTE ON FUNCTION public.count_petty_cash(UUID, NUMERIC, TEXT) TO authenticated;

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['petty_cash_topups', 'petty_cash_counts'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS %I_immutable ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER %I_immutable BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.gl_immutable()', t, t);
  END LOOP;
  DROP TRIGGER IF EXISTS vouchers_no_delete ON public.petty_cash_vouchers;
  CREATE TRIGGER vouchers_no_delete BEFORE DELETE ON public.petty_cash_vouchers FOR EACH ROW EXECUTE FUNCTION public.no_delete();
  DROP TRIGGER IF EXISTS floats_no_delete ON public.petty_cash_floats;
  CREATE TRIGGER floats_no_delete BEFORE DELETE ON public.petty_cash_floats FOR EACH ROW EXECUTE FUNCTION public.no_delete();
END $$;

-- ---------------------------------------------------------------------------
-- Daily cash-up (blind count)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.cash_ups (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  cashier       UUID NOT NULL,
  department    TEXT NOT NULL CHECK (department IN ('rooms', 'restaurant', 'bar', 'pool', 'services', 'deposit')),
  business_date DATE NOT NULL,
  shift         TEXT NOT NULL DEFAULT 'day',
  from_at       TIMESTAMPTZ NOT NULL,          -- receipts counted: after the previous cash-up
  through_at    TIMESTAMPTZ NOT NULL,
  expected_cash NUMERIC(14, 2) NOT NULL, counted_cash NUMERIC(14, 2) NOT NULL,
  expected_momo NUMERIC(14, 2) NOT NULL, counted_momo NUMERIC(14, 2) NOT NULL,
  expected_card NUMERIC(14, 2) NOT NULL, counted_card NUMERIC(14, 2) NOT NULL,
  variance      NUMERIC(14, 2) NOT NULL,       -- counted minus expected, all methods
  cash_variance NUMERIC(14, 2) NOT NULL,
  notes         TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS cash_ups_lookup ON public.cash_ups (cashier, department, through_at DESC);
ALTER TABLE public.cash_ups ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "cash_ups_select" ON public.cash_ups;
CREATE POLICY "cash_ups_select" ON public.cash_ups FOR SELECT TO authenticated USING (public.app_is_finance() OR cashier = auth.uid());
REVOKE ALL ON public.cash_ups FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.cash_ups TO authenticated;   -- rows arrive only through submit_cash_up()
DROP TRIGGER IF EXISTS cash_ups_immutable ON public.cash_ups;
CREATE TRIGGER cash_ups_immutable BEFORE UPDATE OR DELETE ON public.cash_ups FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.submit_cash_up(
  p_department TEXT, p_business_date DATE, p_shift TEXT, p_counted_cash NUMERIC, p_counted_momo NUMERIC, p_counted_card NUMERIC,
  p_notes TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  uid UUID := auth.uid(); since TIMESTAMPTZ; upto TIMESTAMPTZ := now();
  ec NUMERIC; em NUMERIC; ek NUMERIC; var NUMERIC; cvar NUMERIC; cid UUID;
BEGIN
  IF uid IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  IF LEAST(p_counted_cash, p_counted_momo, p_counted_card) < 0 THEN RAISE EXCEPTION 'Counts cannot be negative' USING ERRCODE = '22023'; END IF;
  SELECT COALESCE(max(through_at), '-infinity') INTO since FROM public.cash_ups WHERE cashier = uid AND department = p_department;
  SELECT COALESCE(sum(amount) FILTER (WHERE method = 'cash'), 0),
         COALESCE(sum(amount) FILTER (WHERE method = 'mobile_money'), 0),
         COALESCE(sum(amount) FILTER (WHERE method = 'card'), 0)
    INTO ec, em, ek
  FROM public.payments WHERE received_by = uid AND department = p_department AND paid_at > since AND paid_at <= upto;
  cvar := ROUND(p_counted_cash - ec, 2);
  var := ROUND(p_counted_cash - ec + p_counted_momo - em + p_counted_card - ek, 2);
  INSERT INTO public.cash_ups (cashier, department, business_date, shift, from_at, through_at, expected_cash, counted_cash,
                               expected_momo, counted_momo, expected_card, counted_card, variance, cash_variance, notes)
  VALUES (uid, p_department, COALESCE(p_business_date, current_date), COALESCE(NULLIF(btrim(p_shift), ''), 'day'),
          since, upto, ec, p_counted_cash, em, p_counted_momo, ek, p_counted_card, var, cvar, p_notes)
  RETURNING id INTO cid;
  -- Cash shortage or overage is booked so the cash account shows what is really in the drawer.
  IF cvar <> 0 THEN
    PERFORM public.gl_post(COALESCE(p_business_date, current_date), format('Cash-up difference (%s)', p_department), 'cash_ups', cid::TEXT,
      CASE WHEN cvar < 0
        THEN jsonb_build_array(jsonb_build_object('code', '6090', 'debit', -cvar), jsonb_build_object('code', '1000', 'credit', -cvar))
        ELSE jsonb_build_array(jsonb_build_object('code', '1000', 'debit', cvar), jsonb_build_object('code', '6090', 'credit', cvar)) END);
  END IF;
  RETURN jsonb_build_object('id', cid, 'expected_cash', ec, 'expected_momo', em, 'expected_card', ek, 'variance', var, 'cash_variance', cvar);
END $$;
GRANT EXECUTE ON FUNCTION public.submit_cash_up(TEXT, DATE, TEXT, NUMERIC, NUMERIC, NUMERIC, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Bank / mobile-money reconciliation
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.bank_accounts (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name       TEXT NOT NULL UNIQUE,
  kind       TEXT NOT NULL CHECK (kind IN ('bank', 'mobile_money', 'card')),
  is_active  BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.bank_statement_lines (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  bank_account_id UUID NOT NULL REFERENCES public.bank_accounts(id),
  txn_date        DATE NOT NULL,
  description     TEXT,
  reference       TEXT,
  amount          NUMERIC(14, 2) NOT NULL,          -- money in is positive
  status          TEXT NOT NULL DEFAULT 'unmatched' CHECK (status IN ('unmatched', 'matched', 'ignored')),
  payment_id      UUID UNIQUE REFERENCES public.payments(id),
  match_method    TEXT,
  note            TEXT,
  imported_by     UUID DEFAULT auth.uid(),
  imported_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS statement_ref_once ON public.bank_statement_lines (bank_account_id, lower(btrim(reference)), amount)
  WHERE reference IS NOT NULL AND btrim(reference) <> '';
CREATE INDEX IF NOT EXISTS statement_lookup ON public.bank_statement_lines (bank_account_id, txn_date, status);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['bank_accounts', 'bank_statement_lines'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (public.app_is_finance())', t, t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE ON public.bank_accounts TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.bank_statement_lines TO authenticated;
DROP POLICY IF EXISTS "bank_accounts_write" ON public.bank_accounts;
CREATE POLICY "bank_accounts_write" ON public.bank_accounts FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS "statement_import" ON public.bank_statement_lines;
CREATE POLICY "statement_import" ON public.bank_statement_lines FOR INSERT TO authenticated WITH CHECK (public.app_is_finance());
DROP POLICY IF EXISTS "statement_update" ON public.bank_statement_lines;
CREATE POLICY "statement_update" ON public.bank_statement_lines FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

-- Statement lines are evidence: they can be matched or ignored (with a note), never edited or deleted.
CREATE OR REPLACE FUNCTION public.statement_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'Statement lines cannot be deleted' USING ERRCODE = '42501'; END IF;
  IF to_jsonb(NEW) - 'status' - 'payment_id' - 'match_method' - 'note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'payment_id' - 'match_method' - 'note' THEN
    RAISE EXCEPTION 'Statement lines cannot be edited' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'ignored' AND OLD.status <> 'ignored' AND char_length(btrim(COALESCE(NEW.note, ''))) < 5 THEN
    RAISE EXCEPTION 'Say why this line is ignored' USING ERRCODE = '22023';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS statement_protect ON public.bank_statement_lines;
CREATE TRIGGER statement_protect BEFORE UPDATE OR DELETE ON public.bank_statement_lines FOR EACH ROW EXECUTE FUNCTION public.statement_guard();

-- Matches statement lines to recorded receipts and raises red flags for what does not agree.
CREATE OR REPLACE FUNCTION public.reconcile_payments(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE matched INT := 0; n INT; flags_before BIGINT; flags_after BIGINT;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can reconcile' USING ERRCODE = '42501';
  END IF;
  SELECT count(*) INTO flags_before FROM public.red_flags;

  -- 1. Same reference, same amount, same kind of account.
  UPDATE public.bank_statement_lines s SET status = 'matched', payment_id = p.id, match_method = 'reference'
  FROM public.payments p, public.bank_accounts b
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to
    AND b.id = s.bank_account_id AND p.method = b.kind
    AND p.reference IS NOT NULL AND s.reference IS NOT NULL
    AND lower(btrim(p.reference)) = lower(btrim(s.reference)) AND p.amount = s.amount
    AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = p.id);
  GET DIAGNOSTICS n = ROW_COUNT; matched := matched + n;

  -- 2. Receipts that carry no reference (e.g. the pool form): same day, same amount, one to one.
  WITH cand AS (
    SELECT DISTINCT ON (s.id) s.id AS sid, p.id AS pid
    FROM public.bank_statement_lines s
    JOIN public.bank_accounts b ON b.id = s.bank_account_id
    JOIN public.payments p ON p.method = b.kind AND p.reference IS NULL AND p.amount = s.amount AND p.business_date = s.txn_date
    WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to
      AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = p.id)
    ORDER BY s.id, p.created_at)
  UPDATE public.bank_statement_lines s SET status = 'matched', payment_id = c.pid, match_method = 'amount_and_date'
  FROM cand c WHERE s.id = c.sid AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = c.pid);
  GET DIAGNOSTICS n = ROW_COUNT; matched := matched + n;

  -- 3. Same reference but a different amount.
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'amount_mismatch:' || s.id, 'amount_mismatch', 'high', 'bank_statement_lines', s.id::TEXT, p.received_by, s.amount - p.amount,
         format('Reference %s: recorded %s but %s received (%s)', s.reference, p.amount, s.amount, b.name)
  FROM public.bank_statement_lines s
  JOIN public.bank_accounts b ON b.id = s.bank_account_id
  JOIN public.payments p ON p.method = b.kind AND lower(btrim(p.reference)) = lower(btrim(s.reference))
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to AND p.amount <> s.amount
  ON CONFLICT (flag_key) DO NOTHING;

  -- 4. Recorded as received but nothing arrived (older than a day, so settlement delays do not raise alarms).
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'not_received:' || p.id, 'payment_not_received', 'high', 'payments', p.id::TEXT, p.received_by, p.amount,
         format('%s of %s recorded (ref %s) was not found on the statement', replace(p.method, '_', ' '), p.amount, COALESCE(p.reference, 'none'))
  FROM public.payments p
  WHERE p.method IN ('mobile_money', 'bank', 'card') AND p.business_date BETWEEN p_from AND p_to
    AND p.business_date < current_date - 1
    AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines s WHERE s.payment_id = p.id)
  ON CONFLICT (flag_key) DO NOTHING;

  -- 5. Money received that nobody recorded.
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'not_recorded:' || s.id, 'received_not_recorded', 'high', 'bank_statement_lines', s.id::TEXT, s.amount,
         format('%s received on %s (ref %s) with no matching receipt in the system (%s)', s.amount, s.txn_date, COALESCE(s.reference, 'none'), b.name)
  FROM public.bank_statement_lines s JOIN public.bank_accounts b ON b.id = s.bank_account_id
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to AND s.txn_date < current_date - 1
  ON CONFLICT (flag_key) DO NOTHING;

  SELECT count(*) INTO flags_after FROM public.red_flags;
  RETURN jsonb_build_object('matched', matched, 'new_flags', flags_after - flags_before);
END $$;
GRANT EXECUTE ON FUNCTION public.reconcile_payments(DATE, DATE) TO authenticated;

-- Earned vs received, per day and method.
CREATE OR REPLACE FUNCTION public.recon_daily(p_from DATE, p_to DATE)
RETURNS TABLE (day DATE, method TEXT, recorded NUMERIC, recorded_count BIGINT, received NUMERIC, unmatched_payments BIGINT, unmatched_lines BIGINT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = '42501'; END IF;
  RETURN QUERY
  WITH pay AS (
    SELECT p.business_date AS d, p.method AS m, sum(p.amount) AS amt, count(*) AS n,
           count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM public.bank_statement_lines s WHERE s.payment_id = p.id)) AS unm
    FROM public.payments p WHERE p.business_date BETWEEN p_from AND p_to AND p.method IN ('cash', 'mobile_money', 'card', 'bank')
    GROUP BY 1, 2),
  stm AS (
    SELECT s.txn_date AS d, b.kind AS m, sum(s.amount) FILTER (WHERE s.amount > 0) AS amt,
           count(*) FILTER (WHERE s.status = 'unmatched' AND s.amount > 0) AS unm
    FROM public.bank_statement_lines s JOIN public.bank_accounts b ON b.id = s.bank_account_id
    WHERE s.txn_date BETWEEN p_from AND p_to GROUP BY 1, 2)
  SELECT COALESCE(pay.d, stm.d), COALESCE(pay.m, stm.m), COALESCE(pay.amt, 0), COALESCE(pay.n, 0),
         COALESCE(stm.amt, 0), COALESCE(pay.unm, 0), COALESCE(stm.unm, 0)
  FROM pay FULL JOIN stm ON stm.d = pay.d AND stm.m = pay.m
  ORDER BY 1 DESC, 2;
END $$;
GRANT EXECUTE ON FUNCTION public.recon_daily(DATE, DATE) TO authenticated;

-- Audit trail on the new tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['expenses', 'expense_budgets', 'petty_cash_floats', 'petty_cash_topups', 'petty_cash_vouchers',
                           'petty_cash_counts', 'cash_ups', 'bank_accounts', 'bank_statement_lines'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------- migrations/20261104_procurement_recipes.sql
-- =====================================================================================
-- Procurement and recipe costing (proposal sections 2, 4.5 and 5)
--   * purchase orders: approved by a second person before goods can be received
--   * goods receipts: quantities received against the order; stock goes up from the receipt
--   * supplier invoices: matched to order and receipt, flagged when higher; approval posts Dr Inventory / Cr Payables
--   * recipes and costing: every menu item's ingredients, cost per portion and food-cost %
--   * automatic ingredient deduction when an order line is entered; consumption posts cost of sales
--   * stock counts with difference reports; adjustments and wastage need an approved request
-- Needs 20261102 and 20261103. Safe to run more than once.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- Purchase orders: second-person approval
-- ---------------------------------------------------------------------------
ALTER TABLE public.inventory_purchase_orders ADD COLUMN IF NOT EXISTS approved_by UUID;
ALTER TABLE public.inventory_purchase_orders ADD COLUMN IF NOT EXISTS approved_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.approve_purchase_order(p_po UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE po RECORD; total NUMERIC;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve purchases' USING ERRCODE = '42501'; END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('draft', 'pending') THEN RAISE EXCEPTION 'This order is already %', po.status USING ERRCODE = '22023'; END IF;
  IF po.created_by IS NOT NULL AND po.created_by = auth.uid() THEN
    RAISE EXCEPTION 'You cannot approve a purchase order you created' USING ERRCODE = '42501';
  END IF;
  SELECT COALESCE(sum(quantity * unit_price), 0) INTO total FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po;
  IF total <= 0 THEN RAISE EXCEPTION 'The order has no priced lines' USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.po_fn', 'on', true);
  UPDATE public.inventory_purchase_orders
     SET status = 'approved', approved_by = auth.uid(), approved_at = now(), total_amount = total, updated_at = now()
   WHERE id = p_po;
  PERFORM set_config('app.po_fn', 'off', true);
END $$;
GRANT EXECUTE ON FUNCTION public.approve_purchase_order(UUID) TO authenticated;


-- Orders move through approval and receipt only via approve_purchase_order() and receive_goods().
-- (Managers can still create and edit draft orders; after approval the order is frozen.)
CREATE OR REPLACE FUNCTION public.po_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL OR current_setting('app.po_fn', true) = 'on' THEN RETURN COALESCE(NEW, OLD); END IF;
  IF TG_OP = 'DELETE' THEN
    IF OLD.status NOT IN ('draft', 'pending', 'cancelled') THEN RAISE EXCEPTION 'An approved purchase order cannot be deleted' USING ERRCODE = '42501'; END IF;
    RETURN OLD;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('approved', 'ordered', 'received') THEN
    RAISE EXCEPTION 'Purchase orders are approved with the Approve button and marked received by receiving goods' USING ERRCODE = '42501';
  END IF;
  IF NEW.approved_by IS DISTINCT FROM OLD.approved_by OR NEW.approved_at IS DISTINCT FROM OLD.approved_at THEN
    RAISE EXCEPTION 'Approval details cannot be edited' USING ERRCODE = '42501';
  END IF;
  IF OLD.status IN ('approved', 'ordered', 'received') AND (NEW.supplier_id IS DISTINCT FROM OLD.supplier_id OR NEW.total_amount IS DISTINCT FROM OLD.total_amount) THEN
    RAISE EXCEPTION 'An approved purchase order cannot be changed' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS po_guard_trg ON public.inventory_purchase_orders;
CREATE TRIGGER po_guard_trg BEFORE UPDATE OR DELETE ON public.inventory_purchase_orders FOR EACH ROW EXECUTE FUNCTION public.po_guard();

CREATE OR REPLACE FUNCTION public.po_item_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE st TEXT; pid UUID;
BEGIN
  IF auth.uid() IS NULL OR current_setting('app.po_fn', true) = 'on' THEN RETURN COALESCE(NEW, OLD); END IF;
  pid := COALESCE(NEW.purchase_order_id, OLD.purchase_order_id);
  SELECT status INTO st FROM public.inventory_purchase_orders WHERE id = pid;
  IF st IN ('approved', 'ordered', 'received') THEN
    RAISE EXCEPTION 'The lines of an approved purchase order cannot be changed' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'INSERT' AND COALESCE(NEW.received_quantity, 0) <> 0 THEN
    RAISE EXCEPTION 'Received quantities are set by receiving goods' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.received_quantity IS DISTINCT FROM OLD.received_quantity THEN
    RAISE EXCEPTION 'Received quantities are set by receiving goods' USING ERRCODE = '42501';
  END IF;
  RETURN COALESCE(NEW, OLD);
END $$;
DROP TRIGGER IF EXISTS po_item_guard_trg ON public.inventory_purchase_order_items;
CREATE TRIGGER po_item_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_purchase_order_items FOR EACH ROW EXECUTE FUNCTION public.po_item_guard();

-- ---------------------------------------------------------------------------
-- Goods receipts
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.goods_receipts (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  grn_no      BIGSERIAL UNIQUE,
  purchase_order_id UUID NOT NULL REFERENCES public.inventory_purchase_orders(id),
  received_by UUID NOT NULL DEFAULT auth.uid(),
  received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  note        TEXT
);
CREATE TABLE IF NOT EXISTS public.goods_receipt_items (
  id         BIGSERIAL PRIMARY KEY,
  receipt_id UUID NOT NULL REFERENCES public.goods_receipts(id),
  po_item_id UUID NOT NULL REFERENCES public.inventory_purchase_order_items(id),
  quantity   NUMERIC(12, 2) NOT NULL CHECK (quantity > 0)
);
CREATE INDEX IF NOT EXISTS goods_receipt_items_po_item ON public.goods_receipt_items (po_item_id);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['goods_receipts', 'goods_receipt_items'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (true)', t, t);
    EXECUTE format('DROP TRIGGER IF EXISTS %I_immutable ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER %I_immutable BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.gl_immutable()', t, t);
  END LOOP;
END $$;

-- Stock transaction columns used by the controls below
ALTER TABLE public.inventory_transactions ADD COLUMN IF NOT EXISTS approval_id UUID UNIQUE REFERENCES public.approval_requests(id);

CREATE OR REPLACE FUNCTION public.receive_goods(p_po UUID, p_items JSONB, p_note TEXT DEFAULT NULL) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  po RECORD; rid UUID; it JSONB; pi RECORD; qty NUMERIC; already NUMERIC; open_lines INT; grn BIGINT;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('approved', 'ordered') THEN
    RAISE EXCEPTION 'Goods can only be received against an approved purchase order (this one is %)', po.status USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023'; END IF;

  PERFORM set_config('app.po_fn', 'on', true);
  INSERT INTO public.goods_receipts (purchase_order_id, received_by, note) VALUES (p_po, auth.uid(), p_note) RETURNING id, grn_no INTO rid, grn;
  FOR it IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    qty := (it ->> 'quantity')::NUMERIC;
    IF qty IS NULL OR qty <= 0 THEN RAISE EXCEPTION 'Quantities must be positive' USING ERRCODE = '22023'; END IF;
    SELECT * INTO pi FROM public.inventory_purchase_order_items WHERE id = (it ->> 'po_item_id')::UUID AND purchase_order_id = p_po FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'A line does not belong to this order' USING ERRCODE = '22023'; END IF;
    already := COALESCE(pi.received_quantity, 0);
    IF already + qty > pi.quantity THEN
      RAISE EXCEPTION 'Only % more can be received on this line (ordered %, already received %)', pi.quantity - already, pi.quantity, already USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.goods_receipt_items (receipt_id, po_item_id, quantity) VALUES (rid, pi.id, qty);
    UPDATE public.inventory_purchase_order_items SET received_quantity = already + qty, updated_at = now() WHERE id = pi.id;
    -- Stock goes up here (the existing stock trigger adds it).
    INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, unit_price, total_price, reference_number, notes, department, performed_by)
    VALUES (pi.item_id, 'purchase', qty, pi.unit_price, ROUND(qty * pi.unit_price, 2), 'GRN-' || grn, COALESCE(p_note, 'Goods received'), 'Store', auth.uid());
  END LOOP;

  SELECT count(*) INTO open_lines FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po AND COALESCE(received_quantity, 0) < quantity;
  UPDATE public.inventory_purchase_orders
     SET status = CASE WHEN open_lines = 0 THEN 'received' ELSE 'ordered' END,
         actual_delivery_date = CASE WHEN open_lines = 0 THEN now() ELSE actual_delivery_date END, updated_at = now()
   WHERE id = p_po;
  PERFORM set_config('app.po_fn', 'off', true);
  RETURN rid;
END $$;
GRANT EXECUTE ON FUNCTION public.receive_goods(UUID, JSONB, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Supplier invoices: matched to the order and the goods actually received
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.supplier_invoices (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  supplier_id  UUID NOT NULL REFERENCES public.inventory_suppliers(id),
  purchase_order_id UUID REFERENCES public.inventory_purchase_orders(id),
  invoice_no   TEXT NOT NULL CHECK (char_length(btrim(invoice_no)) >= 1),
  invoice_date DATE NOT NULL DEFAULT current_date,
  total        NUMERIC(14, 2) NOT NULL CHECK (total > 0),
  status       TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'matched', 'flagged', 'approved', 'rejected', 'paid')),
  issues       JSONB NOT NULL DEFAULT '[]'::jsonb,
  entered_by   UUID NOT NULL DEFAULT auth.uid(),
  approved_by  UUID, approved_at TIMESTAMPTZ, approval_note TEXT,
  paid_by      UUID, paid_at TIMESTAMPTZ, paid_method TEXT, paid_reference TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS supplier_invoice_once ON public.supplier_invoices (supplier_id, lower(btrim(invoice_no)));
CREATE TABLE IF NOT EXISTS public.supplier_invoice_items (
  id          BIGSERIAL PRIMARY KEY,
  invoice_id  UUID NOT NULL REFERENCES public.supplier_invoices(id),
  po_item_id  UUID REFERENCES public.inventory_purchase_order_items(id),
  description TEXT NOT NULL,
  quantity    NUMERIC(12, 2) NOT NULL CHECK (quantity > 0),
  unit_price  NUMERIC(12, 2) NOT NULL CHECK (unit_price >= 0)
);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['supplier_invoices', 'supplier_invoice_items'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (public.app_is_finance())', t, t);
  END LOOP;
END $$;
DROP TRIGGER IF EXISTS supplier_invoice_items_immutable ON public.supplier_invoice_items;
CREATE TRIGGER supplier_invoice_items_immutable BEFORE UPDATE OR DELETE ON public.supplier_invoice_items FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS supplier_invoices_no_delete ON public.supplier_invoices;
CREATE TRIGGER supplier_invoices_no_delete BEFORE DELETE ON public.supplier_invoices FOR EACH ROW EXECUTE FUNCTION public.no_delete();

-- Status moves only through the functions below.
CREATE OR REPLACE FUNCTION public.supplier_invoice_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_setting('app.supplier_invoice_fn', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Supplier invoices are changed through the matching, approval and payment steps only' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS supplier_invoices_guard ON public.supplier_invoices;
CREATE TRIGGER supplier_invoices_guard BEFORE UPDATE ON public.supplier_invoices FOR EACH ROW EXECUTE FUNCTION public.supplier_invoice_guard();

-- Enter an invoice with its lines; it is matched on the way in.
CREATE OR REPLACE FUNCTION public.submit_supplier_invoice(
  p_supplier UUID, p_po UUID, p_invoice_no TEXT, p_invoice_date DATE, p_items JSONB
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv UUID; it JSONB; pi RECORD; po RECORD; total NUMERIC := 0; iss JSONB := '[]'::jsonb; received NUMERIC; st TEXT;
  tol NUMERIC := public.setting_num('invoice_price_tolerance_pct', 0); line_total NUMERIC; ordered_total NUMERIC;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can enter supplier invoices' USING ERRCODE = '42501'; END IF;
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN RAISE EXCEPTION 'Add at least one invoice line' USING ERRCODE = '22023'; END IF;
  IF p_po IS NOT NULL THEN
    SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po;
    IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
    IF po.supplier_id IS DISTINCT FROM p_supplier THEN
      iss := iss || jsonb_build_array('The order belongs to a different supplier');
    END IF;
  ELSE
    iss := iss || jsonb_build_array('No purchase order: this purchase was not approved in advance');
  END IF;

  SELECT COALESCE(sum((x ->> 'quantity')::NUMERIC * (x ->> 'unit_price')::NUMERIC), 0) INTO total FROM jsonb_array_elements(p_items) x;
  INSERT INTO public.supplier_invoices (supplier_id, purchase_order_id, invoice_no, invoice_date, total, entered_by)
  VALUES (p_supplier, p_po, btrim(p_invoice_no), COALESCE(p_invoice_date, current_date), ROUND(total, 2), auth.uid()) RETURNING id INTO inv;

  FOR it IN SELECT * FROM jsonb_array_elements(p_items) LOOP
    INSERT INTO public.supplier_invoice_items (invoice_id, po_item_id, description, quantity, unit_price)
    VALUES (inv, NULLIF(it ->> 'po_item_id', '')::UUID, COALESCE(NULLIF(it ->> 'description', ''), 'Item'), (it ->> 'quantity')::NUMERIC, (it ->> 'unit_price')::NUMERIC);
    IF NULLIF(it ->> 'po_item_id', '') IS NULL THEN
      iss := iss || jsonb_build_array(format('"%s" is not on the purchase order', COALESCE(it ->> 'description', 'Item')));
      CONTINUE;
    END IF;
    SELECT * INTO pi FROM public.inventory_purchase_order_items WHERE id = (it ->> 'po_item_id')::UUID;
    IF NOT FOUND OR (p_po IS NOT NULL AND pi.purchase_order_id <> p_po) THEN
      iss := iss || jsonb_build_array(format('"%s" is not a line of this order', COALESCE(it ->> 'description', 'Item')));
      CONTINUE;
    END IF;
    IF (it ->> 'unit_price')::NUMERIC > pi.unit_price * (1 + tol / 100) THEN
      iss := iss || jsonb_build_array(format('Price %s is above the ordered price %s for "%s"', it ->> 'unit_price', pi.unit_price, COALESCE(it ->> 'description', 'Item')));
    END IF;
    SELECT COALESCE(sum(quantity), 0) INTO received FROM public.goods_receipt_items WHERE po_item_id = pi.id;
    IF (it ->> 'quantity')::NUMERIC > received THEN
      iss := iss || jsonb_build_array(format('Invoiced %s of "%s" but only %s were received', it ->> 'quantity', COALESCE(it ->> 'description', 'Item'), received));
    END IF;
  END LOOP;

  IF p_po IS NOT NULL THEN
    SELECT COALESCE(sum(quantity * unit_price), 0) INTO ordered_total FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po;
    IF total > ordered_total * (1 + tol / 100) THEN
      iss := iss || jsonb_build_array(format('Invoice total %s is above the order total %s', ROUND(total, 2), ordered_total));
    END IF;
  END IF;

  st := CASE WHEN jsonb_array_length(iss) = 0 THEN 'matched' ELSE 'flagged' END;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices SET status = st, issues = iss WHERE id = inv;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  IF st = 'flagged' THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    VALUES ('supplier_invoice:' || inv, 'supplier_invoice_flagged', 'high', 'supplier_invoices', inv::TEXT, auth.uid(), ROUND(total, 2),
            format('Supplier invoice %s does not match the order: %s', btrim(p_invoice_no), iss ->> 0))
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('id', inv, 'status', st, 'issues', iss, 'total', ROUND(total, 2));
END $$;
GRANT EXECUTE ON FUNCTION public.submit_supplier_invoice(UUID, UUID, TEXT, DATE, JSONB) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_supplier_invoice(p_invoice UUID, p_note TEXT DEFAULT NULL, p_reject BOOLEAN DEFAULT false) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE inv RECORD;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve supplier invoices' USING ERRCODE = '42501'; END IF;
  SELECT * INTO inv FROM public.supplier_invoices WHERE id = p_invoice FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status NOT IN ('matched', 'flagged') THEN RAISE EXCEPTION 'This invoice is already %', inv.status USING ERRCODE = '22023'; END IF;
  IF inv.entered_by = auth.uid() THEN RAISE EXCEPTION 'You cannot approve an invoice you entered' USING ERRCODE = '42501'; END IF;
  IF inv.status = 'flagged' AND NOT p_reject THEN
    IF NOT public.app_is_admin() THEN RAISE EXCEPTION 'Only the owner can approve an invoice that does not match its order' USING ERRCODE = '42501'; END IF;
    IF char_length(btrim(COALESCE(p_note, ''))) < 5 THEN RAISE EXCEPTION 'Explain why this mismatched invoice is accepted' USING ERRCODE = '22023'; END IF;
  END IF;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices
     SET status = CASE WHEN p_reject THEN 'rejected' ELSE 'approved' END, approved_by = auth.uid(), approved_at = now(), approval_note = p_note
   WHERE id = p_invoice;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  IF NOT p_reject THEN
    PERFORM public.gl_post(inv.invoice_date, 'Supplier invoice ' || inv.invoice_no, 'supplier_invoices', inv.id::TEXT,
      jsonb_build_array(jsonb_build_object('code', '1200', 'debit', inv.total), jsonb_build_object('code', '2000', 'credit', inv.total)), 'approve');
  END IF;
END $$;
GRANT EXECUTE ON FUNCTION public.approve_supplier_invoice(UUID, TEXT, BOOLEAN) TO authenticated;

CREATE OR REPLACE FUNCTION public.pay_supplier_invoice(p_invoice UUID, p_method TEXT, p_reference TEXT DEFAULT NULL) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE inv RECORD;
BEGIN
  IF NOT public.app_is_finance() THEN RAISE EXCEPTION 'Only finance staff can record supplier payments' USING ERRCODE = '42501'; END IF;
  IF p_method NOT IN ('cash', 'mobile_money', 'bank') THEN RAISE EXCEPTION 'Pay by cash, mobile money or bank' USING ERRCODE = '22023'; END IF;
  IF p_method <> 'cash' AND char_length(btrim(COALESCE(p_reference, ''))) < 3 THEN RAISE EXCEPTION 'A payment reference is required' USING ERRCODE = '22023'; END IF;
  SELECT * INTO inv FROM public.supplier_invoices WHERE id = p_invoice FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status <> 'approved' THEN RAISE EXCEPTION 'Only approved invoices can be paid (this one is %)', inv.status USING ERRCODE = '22023'; END IF;
  PERFORM set_config('app.supplier_invoice_fn', 'on', true);
  UPDATE public.supplier_invoices SET status = 'paid', paid_by = auth.uid(), paid_at = now(), paid_method = p_method, paid_reference = p_reference WHERE id = p_invoice;
  PERFORM set_config('app.supplier_invoice_fn', 'off', true);
  PERFORM public.gl_post(current_date, 'Payment of supplier invoice ' || inv.invoice_no, 'supplier_invoices', inv.id::TEXT,
    jsonb_build_array(jsonb_build_object('code', '2000', 'debit', inv.total), jsonb_build_object('code', public.method_account(p_method), 'credit', inv.total)), 'pay');
END $$;
GRANT EXECUTE ON FUNCTION public.pay_supplier_invoice(UUID, TEXT, TEXT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Recipes and costing
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.recipes (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  menu_item_id   UUID NOT NULL UNIQUE REFERENCES public.restaurant_menu_items(id),
  yield_portions NUMERIC(10, 2) NOT NULL DEFAULT 1 CHECK (yield_portions > 0),
  notes          TEXT,
  updated_by     UUID,
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.recipe_ingredients (
  id        BIGSERIAL PRIMARY KEY,
  recipe_id UUID NOT NULL REFERENCES public.recipes(id) ON DELETE CASCADE,
  item_id   UUID NOT NULL REFERENCES public.inventory_items(id),
  quantity  NUMERIC(12, 4) NOT NULL CHECK (quantity > 0),   -- for the whole recipe (yield_portions portions)
  UNIQUE (recipe_id, item_id)
);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['recipes', 'recipe_ingredients'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated', t);
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_select" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_select" ON public.%I FOR SELECT TO authenticated USING (true)', t, t);
    EXECUTE format('DROP POLICY IF EXISTS "%s_manage" ON public.%I', t, t);
    EXECUTE format('CREATE POLICY "%s_manage" ON public.%I FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager())', t, t);
  END LOOP;
END $$;
CREATE OR REPLACE FUNCTION public.recipes_touch() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  NEW.updated_at := now(); IF auth.uid() IS NOT NULL THEN NEW.updated_by := auth.uid(); END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS recipes_touch_trg ON public.recipes;
CREATE TRIGGER recipes_touch_trg BEFORE INSERT OR UPDATE ON public.recipes FOR EACH ROW EXECUTE FUNCTION public.recipes_touch();

-- Cost per portion and food-cost % for every costed menu item.
CREATE OR REPLACE FUNCTION public.recipe_costing()
RETURNS TABLE (menu_item_id UUID, name TEXT, price NUMERIC, cost_per_portion NUMERIC, food_cost_pct NUMERIC, margin NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT m.id, m.name, m.price,
         ROUND(COALESCE(sum(ri.quantity * i.unit_cost), 0) / r.yield_portions, 2),
         CASE WHEN m.price > 0 THEN ROUND(100 * COALESCE(sum(ri.quantity * i.unit_cost), 0) / r.yield_portions / m.price, 1) END,
         ROUND(m.price - COALESCE(sum(ri.quantity * i.unit_cost), 0) / r.yield_portions, 2)
  FROM public.recipes r
  JOIN public.restaurant_menu_items m ON m.id = r.menu_item_id
  LEFT JOIN public.recipe_ingredients ri ON ri.recipe_id = r.id
  LEFT JOIN public.inventory_items i ON i.id = ri.item_id
  WHERE public.app_is_finance()
  GROUP BY m.id, m.name, m.price, r.yield_portions
  ORDER BY 5 DESC NULLS LAST;
$$;
GRANT EXECUTE ON FUNCTION public.recipe_costing() TO authenticated;

-- ---------------------------------------------------------------------------
-- Stock controls: adjustments need an approved request; consumption posts cost of sales
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stock_txn_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a RECORD; it RECORD; stock NUMERIC;
BEGIN
  SELECT * INTO it FROM public.inventory_items WHERE id = NEW.item_id;
  IF NEW.unit_price IS NULL THEN NEW.unit_price := it.unit_cost; END IF;
  IF NEW.total_price IS NULL AND NEW.unit_price IS NOT NULL THEN NEW.total_price := ROUND(abs(NEW.quantity) * NEW.unit_price, 2); END IF;

  IF auth.uid() IS NOT NULL AND NEW.transaction_type = 'adjustment' THEN
    IF char_length(btrim(COALESCE(NEW.notes, ''))) < 5 THEN
      RAISE EXCEPTION 'A reason is required for a stock adjustment' USING ERRCODE = '22023';
    END IF;
    -- find an approved, unused request raised by this person for this item
    SELECT * INTO a FROM public.approval_requests q
     WHERE q.kind IN ('stock_adjustment', 'wastage') AND q.status = 'approved' AND q.requested_by = auth.uid()
       AND q.subject_id = NEW.item_id::TEXT AND q.decided_by IS NOT NULL AND q.decided_by <> q.requested_by
       AND NOT EXISTS (SELECT 1 FROM public.inventory_transactions t WHERE t.approval_id = q.id)
     ORDER BY q.decided_at LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stock adjustments and wastage need an approved request for this item (Control Centre > Approvals, kind "Stock adjustment" or "Wastage", item id %)', NEW.item_id USING ERRCODE = '42501';
    END IF;
    NEW.approval_id := a.id;
  END IF;

  -- No negative stock without approval (recipe deductions are allowed through and flagged instead).
  IF auth.uid() IS NOT NULL AND current_setting('app.recipe_deduction', true) IS DISTINCT FROM 'on'
     AND NEW.transaction_type IN ('consumption', 'adjustment', 'transfer') THEN
    stock := COALESCE(it.current_stock, 0) + CASE WHEN NEW.transaction_type = 'consumption' THEN -NEW.quantity ELSE NEW.quantity END;
    IF stock < 0 AND NEW.approval_id IS NULL THEN
      RAISE EXCEPTION 'This would take % below zero (in stock: %). Raise an approved stock adjustment first.', it.name, it.current_stock USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stock_txn_before ON public.inventory_transactions;
CREATE TRIGGER stock_txn_before BEFORE INSERT ON public.inventory_transactions FOR EACH ROW EXECUTE FUNCTION public.stock_txn_guard();

CREATE OR REPLACE FUNCTION public.stock_txn_ledger() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v NUMERIC := ROUND(abs(COALESCE(NEW.total_price, 0)), 2); cogs TEXT;
BEGIN
  IF v <= 0 THEN RETURN NEW; END IF;
  IF NEW.transaction_type = 'consumption' THEN
    cogs := CASE WHEN lower(COALESCE(NEW.department, '')) LIKE '%bar%' THEN '5100' ELSE '5000' END;
    PERFORM public.gl_post(current_date, 'Stock used: ' || COALESCE(NEW.notes, NEW.reference_number, 'consumption'), 'inventory_transactions', NEW.id::TEXT,
      jsonb_build_array(jsonb_build_object('code', cogs, 'debit', v), jsonb_build_object('code', '1200', 'credit', v)));
  ELSIF NEW.transaction_type = 'adjustment' THEN
    PERFORM public.gl_post(current_date, 'Stock adjustment: ' || COALESCE(NEW.notes, ''), 'inventory_transactions', NEW.id::TEXT,
      CASE WHEN NEW.quantity < 0
        THEN jsonb_build_array(jsonb_build_object('code', '5200', 'debit', v), jsonb_build_object('code', '1200', 'credit', v))
        ELSE jsonb_build_array(jsonb_build_object('code', '1200', 'debit', v), jsonb_build_object('code', '5200', 'credit', v)) END);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS stock_txn_after ON public.inventory_transactions;
CREATE TRIGGER stock_txn_after AFTER INSERT ON public.inventory_transactions FOR EACH ROW EXECUTE FUNCTION public.stock_txn_ledger();

-- Automatic ingredient deduction when an order line is entered (or its quantity raised).
CREATE OR REPLACE FUNCTION public.deduct_recipe_stock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r RECORD; ing RECORD; qty NUMERIC; dept TEXT; cat TEXT; delta NUMERIC;
BEGIN
  IF TG_OP = 'UPDATE' THEN delta := NEW.quantity - OLD.quantity; ELSE delta := NEW.quantity; END IF;
  IF delta IS NULL OR delta <= 0 THEN RETURN NEW; END IF;
  SELECT * INTO r FROM public.recipes WHERE menu_item_id = NEW.menu_item_id;
  IF NOT FOUND THEN RETURN NEW; END IF;
  -- items linked straight to one stock item are already deducted by the bar order screen
  IF EXISTS (SELECT 1 FROM public.restaurant_menu_items WHERE id = NEW.menu_item_id AND inventory_item_id IS NOT NULL) THEN RETURN NEW; END IF;
  SELECT c.name INTO cat FROM public.restaurant_menu_items m LEFT JOIN public.restaurant_categories c ON c.id = m.category_id WHERE m.id = NEW.menu_item_id;
  dept := CASE WHEN lower(COALESCE(cat, '')) ~ '(bar|drink|beverage|beer|wine|spirit|cocktail)' THEN 'Bar' ELSE 'Kitchen' END;
  PERFORM set_config('app.recipe_deduction', 'on', true);
  FOR ing IN SELECT ri.item_id, ri.quantity, i.unit_cost, i.name FROM public.recipe_ingredients ri JOIN public.inventory_items i ON i.id = ri.item_id WHERE ri.recipe_id = r.id LOOP
    qty := ROUND(ing.quantity * delta / r.yield_portions, 2);
    IF qty > 0 THEN
      INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, unit_price, total_price, reference_number, notes, department, performed_by)
      VALUES (ing.item_id, 'consumption', qty, ing.unit_cost, ROUND(qty * COALESCE(ing.unit_cost, 0), 2), 'ORD-' || NEW.order_id, 'Recipe deduction', dept, auth.uid());
    END IF;
  END LOOP;
  PERFORM set_config('app.recipe_deduction', 'off', true);
  RETURN NEW;
END $$;
DO $$
BEGIN
  IF to_regclass('public.restaurant_order_items') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS order_item_recipe_deduction ON public.restaurant_order_items;
    CREATE TRIGGER order_item_recipe_deduction AFTER INSERT OR UPDATE OF quantity ON public.restaurant_order_items
      FOR EACH ROW EXECUTE FUNCTION public.deduct_recipe_stock();
  END IF;
END $$;

-- Stock counts: what was counted against what the books expect. Differences go to the owner.
CREATE TABLE IF NOT EXISTS public.stock_counts (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id    UUID NOT NULL REFERENCES public.inventory_items(id),
  counted    NUMERIC(12, 2) NOT NULL CHECK (counted >= 0),
  expected   NUMERIC(12, 2) NOT NULL,
  difference NUMERIC(12, 2) NOT NULL,
  note       TEXT,
  counted_by UUID NOT NULL DEFAULT auth.uid(),
  counted_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.stock_counts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.stock_counts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.stock_counts TO authenticated;
DROP POLICY IF EXISTS "stock_counts_select" ON public.stock_counts;
CREATE POLICY "stock_counts_select" ON public.stock_counts FOR SELECT TO authenticated USING (public.app_is_finance() OR counted_by = auth.uid());
DROP TRIGGER IF EXISTS stock_counts_immutable ON public.stock_counts;
CREATE TRIGGER stock_counts_immutable BEFORE UPDATE OR DELETE ON public.stock_counts FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();

CREATE OR REPLACE FUNCTION public.record_stock_count(p_item UUID, p_counted NUMERIC, p_note TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE it RECORD; diff NUMERIC; cid UUID;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  SELECT * INTO it FROM public.inventory_items WHERE id = p_item;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  diff := ROUND(p_counted - COALESCE(it.current_stock, 0), 2);
  INSERT INTO public.stock_counts (item_id, counted, expected, difference, note, counted_by)
  VALUES (p_item, p_counted, COALESCE(it.current_stock, 0), diff, p_note, auth.uid()) RETURNING id INTO cid;
  IF diff <> 0 THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    VALUES ('stock_count:' || cid, CASE WHEN diff < 0 THEN 'stock_shortage' ELSE 'stock_surplus' END, CASE WHEN diff < 0 THEN 'high' ELSE 'medium' END,
            'stock_counts', cid::TEXT, auth.uid(), diff,
            format('%s counted %s but the books expect %s (difference %s)', it.name, p_counted, COALESCE(it.current_stock, 0), diff))
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('id', cid, 'expected', COALESCE(it.current_stock, 0), 'difference', diff);
END $$;
GRANT EXECUTE ON FUNCTION public.record_stock_count(UUID, NUMERIC, TEXT) TO authenticated;

-- Audit the new tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['goods_receipts', 'goods_receipt_items', 'supplier_invoices', 'supplier_invoice_items',
                           'recipes', 'recipe_ingredients', 'stock_counts', 'inventory_purchase_orders', 'inventory_purchase_order_items'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS audit_%I ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER audit_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()', t, t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------- migrations/20261105_checkout_alerts_dashboard.sql
-- =====================================================================================
-- Check-out block, alert delivery, finance red-flag rules and the owner dashboard
--   * a guest cannot be checked out (room freed, reservation closed) until a settlement is recorded
--   * the settlement is recomputed on the server; an outstanding balance needs an approved request
--   * the settlement posts its own journal (deposit applied, receivable for an approved balance, refund of excess deposit)
--   * alert recipients and a delivery log, so red flags can be sent by SMS / email exactly once
--   * extra detection rules for cash, petty cash, purchases and check-outs
--   * owner_dashboard(): one call that answers "how is the hotel doing"
-- Needs 20261102 .. 20261104. Safe to run more than once.
-- =====================================================================================

-- ---------------------------------------------------------------------------
-- Check-out settlement: server-side maths, balance approval, ledger posting
-- ---------------------------------------------------------------------------
ALTER TABLE public.checkout_settlements ADD COLUMN IF NOT EXISTS approval_id UUID UNIQUE REFERENCES public.approval_requests(id);

CREATE OR REPLACE FUNCTION public.checkout_settlement_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  line_sum NUMERIC; expected_total NUMERIC; expected_balance NUMERIC; dep NUMERIC; a RECORD;
BEGIN
  IF auth.uid() IS NOT NULL THEN NEW.settled_by := auth.uid(); END IF;
  IF NEW.room_id IS NULL THEN RAISE EXCEPTION 'A settlement must name the room' USING ERRCODE = '22023'; END IF;

  expected_total := ROUND(COALESCE(NEW.room_total, 0) + COALESCE(NEW.late_checkout_fee, 0) + COALESCE(NEW.extras_total, 0), 2);
  IF abs(expected_total - COALESCE(NEW.total_due, 0)) > 0.01 THEN
    RAISE EXCEPTION 'The total due does not add up (room + late fee + extras = %, entered %)', expected_total, NEW.total_due USING ERRCODE = '22023';
  END IF;
  SELECT COALESCE(sum((e ->> 'amount')::NUMERIC), 0) INTO line_sum FROM jsonb_array_elements(COALESCE(NEW.extras, '[]'::jsonb)) e;
  IF abs(line_sum - COALESCE(NEW.extras_total, 0)) > 0.01 THEN
    RAISE EXCEPTION 'The extras total does not match the extra charge lines' USING ERRCODE = '22023';
  END IF;
  expected_balance := ROUND(expected_total - COALESCE(NEW.deposit_paid, 0) - COALESCE(NEW.payment_received, 0), 2);
  IF abs(expected_balance - COALESCE(NEW.balance, 0)) > 0.01 THEN
    RAISE EXCEPTION 'The balance does not add up (expected %, entered %)', expected_balance, NEW.balance USING ERRCODE = '22023';
  END IF;

  -- the deposit used cannot exceed what was recorded at check-in for this stay
  SELECT COALESCE(deposit_amount, 0) INTO dep FROM public.checkin_records WHERE room_id = NEW.room_id ORDER BY created_at DESC LIMIT 1;
  IF COALESCE(NEW.deposit_paid, 0) > COALESCE(dep, 0) + 0.009 THEN
    RAISE EXCEPTION 'The deposit applied (%) is more than the deposit recorded at check-in (%)', NEW.deposit_paid, COALESCE(dep, 0) USING ERRCODE = '42501';
  END IF;

  -- an unpaid balance needs an approved request from a manager other than the requester
  IF expected_balance > 0.009 THEN
    SELECT * INTO a FROM public.approval_requests q
     WHERE q.kind = 'checkout_with_balance' AND q.status = 'approved' AND q.subject_id = NEW.room_id::TEXT
       AND q.decided_by IS NOT NULL AND q.decided_by <> q.requested_by
       AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements s WHERE s.approval_id = q.id)
     ORDER BY q.decided_at DESC LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'GH₵% is still owed. A manager must approve check-out with a balance (Control Centre > Approvals, kind "Check-out with balance", room %)', expected_balance, NEW.room_id USING ERRCODE = '42501';
    END IF;
    NEW.approval_id := a.id;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS checkout_settlement_before ON public.checkout_settlements;
CREATE TRIGGER checkout_settlement_before BEFORE INSERT ON public.checkout_settlements FOR EACH ROW EXECUTE FUNCTION public.checkout_settlement_guard();

CREATE OR REPLACE FUNCTION public.checkout_settlement_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  m TEXT := public.normalize_method(NEW.payment_method); lines JSONB := '[]'::jsonb; rev NUMERIC;
  ex NUMERIC := COALESCE(NEW.extras_total, 0); refund NUMERIC := 0;
BEGIN
  IF m = 'room_charge' THEN m := 'cash'; END IF;
  rev := COALESCE(NEW.room_total, 0) + COALESCE(NEW.late_checkout_fee, 0);
  IF COALESCE(NEW.payment_received, 0) > 0 THEN
    -- recorded as a payment so the day's cash-up and reconciliation see it; the journal below posts it
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, post_ledger, business_date)
    VALUES ('rooms', m, NEW.payment_received, NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, COALESCE(NEW.settled_by, auth.uid()), false, current_date)
    ON CONFLICT DO NOTHING;
    lines := lines || jsonb_build_array(jsonb_build_object('code', public.method_account(m), 'debit', NEW.payment_received));
  END IF;
  IF COALESCE(NEW.deposit_paid, 0) > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '2200', 'debit', NEW.deposit_paid)); END IF;
  IF NEW.balance > 0.009 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '1100', 'debit', NEW.balance)); END IF;
  IF rev > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4000', 'credit', rev)); END IF;
  IF ex > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4400', 'credit', ex)); END IF;
  IF NEW.balance < -0.009 THEN
    refund := -NEW.balance;   -- deposit larger than the bill: the excess goes back to the guest
    lines := lines || jsonb_build_array(jsonb_build_object('code', '1000', 'credit', refund));
  END IF;
  IF jsonb_array_length(lines) >= 2 THEN
    PERFORM public.gl_post(COALESCE(NEW.check_out_date::DATE, current_date), 'Check-out settlement: ' || NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, lines);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS checkout_settlement_after ON public.checkout_settlements;
CREATE TRIGGER checkout_settlement_after AFTER INSERT ON public.checkout_settlements FOR EACH ROW EXECUTE FUNCTION public.checkout_settlement_post();

-- Has this room been settled since its latest check-in?
CREATE OR REPLACE FUNCTION public.room_is_settled(p_room BIGINT) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.checkout_settlements s
    WHERE s.room_id = p_room
      AND s.created_at >= COALESCE((SELECT max(c.created_at) FROM public.checkin_records c WHERE c.room_id = p_room), '-infinity'::timestamptz)
  );
$$;

CREATE OR REPLACE FUNCTION public.checkout_gate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE rid BIGINT; leaving BOOLEAN := false; occupied BOOLEAN;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;   -- migrations and server jobs
  IF TG_TABLE_NAME = 'reservations' THEN
    leaving := NEW.status = 'Checked Out' AND OLD.status IS DISTINCT FROM 'Checked Out' AND OLD.status = 'Checked In';
    rid := NEW.room_id;
  ELSE
    leaving := OLD.status = 'Occupied' AND NEW.status IN ('Available', 'Dirty', 'Cleaning');
    rid := NEW.id;
    IF leaving THEN   -- a room with nobody in it (stale status) may be corrected freely
      SELECT EXISTS (SELECT 1 FROM public.reservations WHERE room_id = rid AND status = 'Checked In')
          OR EXISTS (SELECT 1 FROM public.guests WHERE room = rid::TEXT AND status = 'Checked In') INTO occupied;
      leaving := occupied;
    END IF;
  END IF;
  IF NOT leaving OR rid IS NULL THEN RETURN NEW; END IF;
  IF public.room_is_settled(rid) THEN RETURN NEW; END IF;
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Room % cannot be checked out until the bill is settled. Open the check-out settlement first.', rid USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, summary)
  VALUES ('checkout_override:' || rid || ':' || to_char(now(), 'YYYYMMDDHH24MISS'), 'checkout_without_settlement', 'high', TG_TABLE_NAME, rid::TEXT, auth.uid(),
          format('Room %s was checked out by a manager without a settlement', rid))
  ON CONFLICT (flag_key) DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS reservations_checkout_gate ON public.reservations;
CREATE TRIGGER reservations_checkout_gate BEFORE UPDATE OF status ON public.reservations FOR EACH ROW EXECUTE FUNCTION public.checkout_gate();
DROP TRIGGER IF EXISTS rooms_checkout_gate ON public.rooms;
CREATE TRIGGER rooms_checkout_gate BEFORE UPDATE OF status ON public.rooms FOR EACH ROW EXECUTE FUNCTION public.checkout_gate();

-- ---------------------------------------------------------------------------
-- Alerts: who is told, and a log so nothing is sent twice
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.alert_recipients (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name         TEXT NOT NULL CHECK (char_length(btrim(name)) >= 1),
  channel      TEXT NOT NULL CHECK (channel IN ('sms', 'email')),
  destination  TEXT NOT NULL CHECK (char_length(btrim(destination)) >= 5),
  min_severity TEXT NOT NULL DEFAULT 'high' CHECK (min_severity IN ('low', 'medium', 'high')),
  active       BOOLEAN NOT NULL DEFAULT true,
  created_by   UUID DEFAULT auth.uid(),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (channel, destination)
);
CREATE TABLE IF NOT EXISTS public.red_flag_alerts (
  id           BIGSERIAL PRIMARY KEY,
  flag_id      BIGINT NOT NULL REFERENCES public.red_flags(id),
  recipient_id UUID NOT NULL REFERENCES public.alert_recipients(id),
  channel      TEXT NOT NULL,
  status       TEXT NOT NULL CHECK (status IN ('sent', 'failed')),
  error        TEXT,
  sent_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS red_flag_alert_once ON public.red_flag_alerts (flag_id, recipient_id) WHERE status = 'sent';

ALTER TABLE public.alert_recipients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.red_flag_alerts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.alert_recipients, public.red_flag_alerts FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.alert_recipients TO authenticated;
GRANT SELECT ON public.red_flag_alerts TO authenticated;
GRANT USAGE ON SEQUENCE public.red_flag_alerts_id_seq TO authenticated;
DROP POLICY IF EXISTS "alert_recipients_read" ON public.alert_recipients;
CREATE POLICY "alert_recipients_read" ON public.alert_recipients FOR SELECT TO authenticated USING (public.app_is_manager());
DROP POLICY IF EXISTS "alert_recipients_write" ON public.alert_recipients;
CREATE POLICY "alert_recipients_write" ON public.alert_recipients FOR ALL TO authenticated USING (public.app_is_admin()) WITH CHECK (public.app_is_admin());
DROP POLICY IF EXISTS "red_flag_alerts_read" ON public.red_flag_alerts;
CREATE POLICY "red_flag_alerts_read" ON public.red_flag_alerts FOR SELECT TO authenticated USING (public.app_is_manager());
DROP TRIGGER IF EXISTS red_flag_alerts_immutable ON public.red_flag_alerts;
CREATE TRIGGER red_flag_alerts_immutable BEFORE UPDATE OR DELETE ON public.red_flag_alerts FOR EACH ROW EXECUTE FUNCTION public.gl_immutable();
DROP TRIGGER IF EXISTS audit_alert_recipients ON public.alert_recipients;
CREATE TRIGGER audit_alert_recipients AFTER INSERT OR UPDATE OR DELETE ON public.alert_recipients FOR EACH ROW EXECUTE FUNCTION public.audit_row();

-- Open flags a recipient has not yet been told about, at or above their severity. Server (service role) use only.
CREATE OR REPLACE FUNCTION public.alert_digest(p_recipient UUID)
RETURNS TABLE (flag_id BIGINT, rule TEXT, severity TEXT, summary TEXT, amount NUMERIC, detected_at TIMESTAMPTZ)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT f.id, f.rule, f.severity, f.summary, f.amount, f.detected_at
  FROM public.red_flags f
  JOIN public.alert_recipients r ON r.id = p_recipient AND r.active
  WHERE f.status = 'open'
    AND (CASE f.severity WHEN 'high' THEN 3 WHEN 'medium' THEN 2 ELSE 1 END) >= (CASE r.min_severity WHEN 'high' THEN 3 WHEN 'medium' THEN 2 ELSE 1 END)
    AND NOT EXISTS (SELECT 1 FROM public.red_flag_alerts a WHERE a.flag_id = f.id AND a.recipient_id = r.id AND a.status = 'sent')
  ORDER BY f.detected_at;
$$;
REVOKE ALL ON FUNCTION public.alert_digest(UUID) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Finance red-flag rules; detect_red_flags() now runs the original rules and these
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regprocedure('public.detect_core_flags(integer)') IS NULL THEN
    ALTER FUNCTION public.detect_red_flags(INT) RENAME TO detect_core_flags;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.detect_core_flags(INT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.detect_finance_flags(p_days INT DEFAULT 7) RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  since TIMESTAMPTZ := now() - make_interval(days => GREATEST(COALESCE(p_days, 7), 1));
  tol NUMERIC := public.setting_num('cash_variance_tolerance', 0);
  b BIGINT; a BIGINT;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only management can run red-flag checks' USING ERRCODE = '42501'; END IF;
  SELECT count(*) INTO b FROM public.red_flags;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'cashup:' || c.id, 'cash_up_variance', CASE WHEN abs(c.cash_variance) >= 50 THEN 'high' ELSE 'medium' END, 'cash_ups', c.id::TEXT, c.cashier, c.cash_variance,
         format('%s cash-up on %s: counted %s against %s expected (%s)', initcap(c.department), c.business_date, c.counted_cash, c.expected_cash,
                CASE WHEN c.cash_variance < 0 THEN 'short ' || abs(c.cash_variance) ELSE 'over ' || c.cash_variance END)
  FROM public.cash_ups c WHERE c.created_at >= since AND abs(c.cash_variance) > tol
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'pettycount:' || p.id, 'petty_cash_difference', 'high', 'petty_cash_counts', p.id::TEXT, p.counted_by, p.difference,
         format('Petty cash count was %s against %s expected', p.counted, p.expected)
  FROM public.petty_cash_counts p WHERE p.created_at >= since AND p.difference <> 0
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'stale_voucher:' || v.id, 'voucher_waiting', 'low', 'petty_cash_vouchers', v.id::TEXT, v.requested_by, v.amount,
         format('Petty cash voucher %s for GH₵%s has waited over 24 hours for approval', v.voucher_no, v.amount)
  FROM public.petty_cash_vouchers v WHERE v.status = 'pending' AND v.created_at < now() - interval '24 hours'
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'stale_expense:' || e.id, 'expense_waiting', 'low', 'expenses', e.id::TEXT, e.requested_by, e.amount,
         format('Expense %s (%s) has waited over 24 hours for approval', e.expense_no, e.payee)
  FROM public.expenses e WHERE e.status = 'pending' AND e.created_at < now() - interval '24 hours'
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'nopo:' || t.id, 'purchase_without_po', 'medium', 'inventory_transactions', t.id::TEXT, t.performed_by, t.total_price,
         format('%s x %s purchased without a purchase order', t.quantity, COALESCE(i.name, 'item'))
  FROM public.inventory_transactions t LEFT JOIN public.inventory_items i ON i.id = t.item_id
  WHERE t.transaction_type = 'purchase' AND COALESCE(t.reference_number, '') NOT LIKE 'GRN-%' AND t.transaction_date >= since
  ON CONFLICT (flag_key) DO NOTHING;

  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, summary)
  SELECT 'nosettle:' || r.id, 'checkout_without_settlement', 'high', 'reservations', r.id::TEXT, NULL,
         format('%s (room %s) is checked out but has no settlement on record', r.guest_name, COALESCE(r.room_number::TEXT, r.room_id::TEXT))
  FROM public.reservations r
  WHERE r.status = 'Checked Out' AND r.room_id IS NOT NULL AND r.updated_at >= since
    AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements s WHERE s.room_id = r.room_id AND s.created_at >= r.check_in_date - interval '1 day')
  ON CONFLICT (flag_key) DO NOTHING;

  SELECT count(*) INTO a FROM public.red_flags;
  RETURN (a - b)::INT;
END $$;
REVOKE ALL ON FUNCTION public.detect_finance_flags(INT) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.detect_red_flags(p_days INT DEFAULT 7) RETURNS INT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can run red-flag checks' USING ERRCODE = '42501';
  END IF;
  RETURN public.detect_core_flags(p_days) + public.detect_finance_flags(p_days);
END $$;
REVOKE ALL ON FUNCTION public.detect_red_flags(INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.detect_red_flags(INT) TO authenticated;

-- ---------------------------------------------------------------------------
-- Owner dashboard: one call, everything the owner checks from a phone
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.owner_dashboard(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  rev JSONB; coll JSONB; occ JSONB; flags JSONB; res JSONB;
  revenue NUMERIC; cogs NUMERIC; opex NUMERIC; food_rev NUMERIC; ar NUMERIC;
BEGIN
  IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only management can open the owner dashboard' USING ERRCODE = '42501'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Choose a valid date range' USING ERRCODE = '22023'; END IF;

  SELECT COALESCE(jsonb_object_agg(code, jsonb_build_object('name', name, 'amount', credit - debit)), '{}'::jsonb) INTO rev
    FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'revenue' AND (credit - debit) <> 0;
  SELECT COALESCE(sum(credit - debit), 0) INTO revenue FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'revenue';
  SELECT COALESCE(sum(debit - credit), 0) INTO cogs    FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'cogs';
  SELECT COALESCE(sum(debit - credit), 0) INTO opex    FROM public.gl_trial_balance(p_from, p_to) WHERE type = 'expense';
  SELECT COALESCE(sum(credit - debit), 0) INTO food_rev FROM public.gl_trial_balance(p_from, p_to) WHERE code IN ('4100', '4200');
  SELECT COALESCE(sum(debit - credit), 0) INTO ar FROM public.gl_balances_as_of(p_to) WHERE code = '1100';

  SELECT COALESCE(jsonb_object_agg(method, total), '{}'::jsonb) INTO coll
    FROM (SELECT method, sum(amount) AS total FROM public.payments WHERE business_date BETWEEN p_from AND p_to GROUP BY method) x;

  SELECT jsonb_build_object(
           'rooms', count(*),
           'occupied', count(*) FILTER (WHERE status = 'Occupied'),
           'available', count(*) FILTER (WHERE status = 'Available'),
           'rate', CASE WHEN count(*) > 0 THEN ROUND(100.0 * count(*) FILTER (WHERE status = 'Occupied') / count(*), 1) ELSE 0 END)
    INTO occ FROM public.rooms;

  SELECT jsonb_build_object('open', count(*) FILTER (WHERE status = 'open'),
                            'high', count(*) FILTER (WHERE status = 'open' AND severity = 'high'),
                            'medium', count(*) FILTER (WHERE status = 'open' AND severity = 'medium'),
                            'low', count(*) FILTER (WHERE status = 'open' AND severity = 'low'))
    INTO flags FROM public.red_flags;

  res := jsonb_build_object(
    'from', p_from, 'to', p_to,
    'revenue', ROUND(revenue, 2), 'revenue_by_account', rev,
    'cost_of_sales', ROUND(cogs, 2), 'expenses', ROUND(opex, 2),
    'net_profit', ROUND(revenue - cogs - opex, 2),
    'food_cost_pct', CASE WHEN food_rev > 0 THEN ROUND(100 * cogs / food_rev, 1) END,
    'collections_by_method', coll,
    'cash_up_variance', COALESCE((SELECT sum(cash_variance) FROM public.cash_ups WHERE business_date BETWEEN p_from AND p_to), 0),
    'receivables', ROUND(ar, 2),
    'payables', ROUND(COALESCE((SELECT credit - debit FROM public.gl_balances_as_of(p_to) WHERE code = '2000'), 0), 2),
    'occupancy', occ,
    'stock', jsonb_build_object(
      'low', (SELECT count(*) FROM public.inventory_items WHERE current_stock <= COALESCE(minimum_stock, 0) AND current_stock >= 0),
      'negative', (SELECT count(*) FROM public.inventory_items WHERE current_stock < 0)),
    'pending_approvals', (SELECT count(*) FROM public.approval_requests WHERE status = 'pending'),
    'red_flags', flags,
    'pool_visitors', (SELECT count(*) FROM public.pool_visits WHERE created_at::DATE BETWEEN p_from AND p_to),
    'unreconciled_statement_lines', (SELECT count(*) FROM public.bank_statement_lines WHERE status = 'unmatched'));
  RETURN res;
END $$;
GRANT EXECUTE ON FUNCTION public.owner_dashboard(DATE, DATE) TO authenticated;

-- The server (service role) runs detection and builds alert digests
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    GRANT EXECUTE ON FUNCTION public.alert_digest(UUID) TO service_role;
    GRANT EXECUTE ON FUNCTION public.detect_red_flags(INT) TO service_role;
    GRANT SELECT ON public.alert_recipients TO service_role;
    GRANT SELECT, INSERT ON public.red_flag_alerts TO service_role;
    GRANT USAGE ON SEQUENCE public.red_flag_alerts_id_seq TO service_role;
  END IF;
END $$;

-- ---------------------------------------------------------------------- migrations/20261106_staff_columns.sql
-- For databases that already ran 20261028: add the staff columns the form writes.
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

-- ---------------------------------------------------------------------- migrations/20261107_invoice_columns.sql
-- Invoice screens read/write guest_id and room_name, which the original table never had.
ALTER TABLE public.invoices ADD COLUMN IF NOT EXISTS guest_id UUID REFERENCES public.guests(id) ON DELETE SET NULL;
ALTER TABLE public.invoices ADD COLUMN IF NOT EXISTS room_name TEXT;
CREATE INDEX IF NOT EXISTS idx_invoices_guest_id ON public.invoices(guest_id);
NOTIFY pgrst, 'reload schema';

-- ---------------------------------------------------------------------- migrations/20261108_alert_dispatch_lock.sql
-- One alert run at a time: the daily cron and a manager's "Send alerts now" must not both send the same flags.
CREATE TABLE IF NOT EXISTS public.alert_dispatch_lock (
  id           INT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  locked_until TIMESTAMPTZ NOT NULL DEFAULT '-infinity'
);
INSERT INTO public.alert_dispatch_lock (id) VALUES (1) ON CONFLICT DO NOTHING;
ALTER TABLE public.alert_dispatch_lock ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.alert_dispatch_lock FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.claim_alert_dispatch(p_seconds INT DEFAULT 300)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.alert_dispatch_lock SET locked_until = now() + make_interval(secs => p_seconds)
   WHERE id = 1 AND locked_until < now();
  RETURN FOUND;
END $$;

CREATE OR REPLACE FUNCTION public.release_alert_dispatch()
RETURNS VOID LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  UPDATE public.alert_dispatch_lock SET locked_until = '-infinity' WHERE id = 1;
$$;

REVOKE ALL ON FUNCTION public.claim_alert_dispatch(INT), public.release_alert_dispatch() FROM PUBLIC, anon, authenticated;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    GRANT EXECUTE ON FUNCTION public.claim_alert_dispatch(INT), public.release_alert_dispatch() TO service_role;
  END IF;
END $$;

-- ---------------------------------------------------------------------- migrations/20261109_staff_identity_security.sql
-- Staff membership is assigned through trusted provisioning. A live Auth session
-- is required even while the access token still has time before its expiration.
CREATE OR REPLACE FUNCTION public.app_has_live_staff_session()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM auth.sessions AS s
    WHERE s.id = (auth.jwt() ->> 'session_id')::uuid
      AND s.user_id = auth.uid()
      AND (s.not_after IS NULL OR s.not_after > now())
  );
$$;

CREATE OR REPLACE FUNCTION public.app_is_provisioned_staff()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT public.app_has_live_staff_session() AND EXISTS (
    SELECT 1 FROM public.user_profiles WHERE user_id = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.app_is_active_staff()
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT public.app_has_live_staff_session() AND EXISTS (
    SELECT 1 FROM public.user_profiles
    WHERE user_id = auth.uid() AND NOT password_change_required
  );
$$;

REVOKE EXECUTE ON FUNCTION public.app_has_live_staff_session(), public.app_is_provisioned_staff(), public.app_is_active_staff() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.app_has_live_staff_session(), public.app_is_provisioned_staff(), public.app_is_active_staff() TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.app_role()
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT role FROM public.user_profiles
  WHERE user_id = auth.uid() AND NOT password_change_required
    AND public.app_has_live_staff_session();
$$;

DROP POLICY IF EXISTS "Users can view their own profiles" ON public.user_profiles;
CREATE POLICY "Users can view their own profiles" ON public.user_profiles
  FOR SELECT TO authenticated USING (auth.uid() = user_id AND public.app_has_live_staff_session());

DROP POLICY IF EXISTS authz_staff_profile_read ON public.user_profiles;
CREATE POLICY authz_staff_profile_read ON public.user_profiles AS RESTRICTIVE
  FOR SELECT TO anon, authenticated USING (
    (auth.uid() = user_id AND public.app_has_live_staff_session()) OR public.app_is_admin()
  );

DROP POLICY IF EXISTS "Admins can insert profiles" ON public.user_profiles;
CREATE POLICY "Admins can insert profiles" ON public.user_profiles
  FOR INSERT TO authenticated WITH CHECK (public.app_is_admin());

DROP POLICY IF EXISTS "Users can update their own profiles" ON public.user_profiles;
CREATE POLICY "Users can update their own profiles" ON public.user_profiles
  FOR UPDATE TO authenticated USING (auth.uid() = user_id AND public.app_is_active_staff());

CREATE OR REPLACE FUNCTION public.guard_user_profile_privileges()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' AND NEW.password_change_required IS DISTINCT FROM OLD.password_change_required THEN
    RAISE EXCEPTION 'Password status is managed by Supabase Auth' USING ERRCODE = '42501';
  END IF;

  IF public.app_is_admin() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    RAISE EXCEPTION 'Only administrators can provision staff profiles' USING ERRCODE = '42501';
  END IF;

  IF NEW.user_id IS DISTINCT FROM OLD.user_id
     OR NEW.role IS DISTINCT FROM OLD.role
     OR NEW.department IS DISTINCT FROM OLD.department
     OR to_jsonb(NEW) -> 'permissions' IS DISTINCT FROM to_jsonb(OLD) -> 'permissions' THEN
    RAISE EXCEPTION 'Only administrators can change role, department or permissions' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

-- A real GoTrue password change writes recovery_token alongside encrypted_password.
-- A transparent password rehash on sign-in writes the hash alone.
CREATE OR REPLACE FUNCTION public.complete_staff_password_change()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE public.user_profiles SET password_change_required = false
  WHERE user_id = NEW.id AND password_change_required;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.complete_staff_password_change() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS hms_complete_staff_password_change ON auth.users;
CREATE TRIGGER hms_complete_staff_password_change
  AFTER UPDATE OF recovery_token ON auth.users
  FOR EACH ROW WHEN (NEW.encrypted_password IS NOT NULL AND NEW.encrypted_password IS DISTINCT FROM OLD.encrypted_password)
  EXECUTE FUNCTION public.complete_staff_password_change();

-- The admin API writes both the new password and a new app metadata marker in
-- the same transaction. Set the flag at commit, after any password completion.
CREATE OR REPLACE FUNCTION public.require_staff_password_change()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  UPDATE public.user_profiles SET password_change_required = true
  WHERE user_id = NEW.id AND NOT password_change_required;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.require_staff_password_change() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS hms_require_staff_password_change ON auth.users;
CREATE CONSTRAINT TRIGGER hms_require_staff_password_change
  AFTER UPDATE ON auth.users DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW WHEN (
    NEW.raw_app_meta_data ->> 'hms_temporary_password_reset' IS NOT NULL
    AND NEW.raw_app_meta_data ->> 'hms_temporary_password_reset' IS DISTINCT FROM OLD.raw_app_meta_data ->> 'hms_temporary_password_reset'
  ) EXECUTE FUNCTION public.require_staff_password_change();

-- Existing permissions narrow which staff can perform each operation. Add the
-- staff-session requirement alongside all of those permissive policies.
-- Preserve public access request and pool check-in inserts, and the profile
-- self-read needed to display the password change form.
DO $$
DECLARE
  staff_table RECORD;
BEGIN
  FOR staff_table IN
    SELECT c.relname FROM pg_catalog.pg_class AS c
    JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND c.relrowsecurity
      AND c.relname NOT IN ('access_requests', 'user_profiles', 'pool_visits')
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS authz_active_staff ON public.%I', staff_table.relname);
    EXECUTE format(
      'CREATE POLICY authz_active_staff ON public.%I AS RESTRICTIVE TO anon, authenticated
       USING ((SELECT public.app_is_active_staff())) WITH CHECK ((SELECT public.app_is_active_staff()))',
      staff_table.relname
    );
  END LOOP;
END $$;

DROP POLICY IF EXISTS authz_active_staff ON public.pool_visits;
CREATE POLICY authz_active_staff ON public.pool_visits AS RESTRICTIVE TO authenticated
  USING ((SELECT public.app_is_active_staff())) WITH CHECK ((SELECT public.app_is_active_staff()));

DROP POLICY IF EXISTS authz_active_staff_access_request ON public.access_requests;
CREATE POLICY authz_active_staff_access_request ON public.access_requests AS RESTRICTIVE
  FOR INSERT TO authenticated WITH CHECK ((SELECT public.app_is_active_staff()));

DROP POLICY IF EXISTS authz_pending_access_request ON public.access_requests;
CREATE POLICY authz_pending_access_request ON public.access_requests AS RESTRICTIVE
  FOR INSERT TO anon, authenticated WITH CHECK (status = 'pending' AND processed_by IS NULL AND processed_at IS NULL);

-- The manager access-control screen provisions staff through the server and
-- manages the corresponding queue entries. Account creation still requires the server.
DROP POLICY IF EXISTS "admins_view_access_requests" ON public.access_requests;
DROP POLICY IF EXISTS "admins_update_access_requests" ON public.access_requests;
DROP POLICY IF EXISTS "Managers can view access requests" ON public.access_requests;
CREATE POLICY "Managers can view access requests" ON public.access_requests
  FOR SELECT TO authenticated USING (public.app_is_manager());
DROP POLICY IF EXISTS "Managers can update access requests" ON public.access_requests;
CREATE POLICY "Managers can update access requests" ON public.access_requests
  FOR UPDATE TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

DROP POLICY IF EXISTS authz_room_create_manager ON public.rooms;
CREATE POLICY authz_room_create_manager ON public.rooms AS RESTRICTIVE
  FOR INSERT TO authenticated WITH CHECK (public.app_is_manager());
DROP POLICY IF EXISTS authz_room_delete_manager ON public.rooms;
CREATE POLICY authz_room_delete_manager ON public.rooms AS RESTRICTIVE
  FOR DELETE TO authenticated USING (public.app_is_manager());

-- Status, assigned guest and housekeeping updates are staff operations.
-- Changes to room inventory or pricing require a manager, including via REST.
CREATE OR REPLACE FUNCTION public.guard_room_staff_fields()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.app_is_manager()
     AND (to_jsonb(NEW) - ARRAY['status', 'guest', 'housekeeping_status', 'housekeeping_updated_at', 'housekeeping_updated_by', 'updated_at'])
      IS DISTINCT FROM (to_jsonb(OLD) - ARRAY['status', 'guest', 'housekeeping_status', 'housekeeping_updated_at', 'housekeeping_updated_by', 'updated_at']) THEN
    RAISE EXCEPTION 'Only managers can change room details and pricing' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL THEN
    IF NEW.housekeeping_status IS DISTINCT FROM OLD.housekeeping_status THEN
      NEW.housekeeping_updated_at := now();
      NEW.housekeeping_updated_by := auth.uid();
    ELSE
      NEW.housekeeping_updated_at := OLD.housekeeping_updated_at;
      NEW.housekeeping_updated_by := OLD.housekeeping_updated_by;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.guard_room_staff_fields() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS guard_room_staff_fields ON public.rooms;
CREATE TRIGGER guard_room_staff_fields
  BEFORE UPDATE ON public.rooms FOR EACH ROW EXECUTE FUNCTION public.guard_room_staff_fields();

-- ---------------------------------------------------------------------- migrations/20261110_finance_security.sql
-- Enforce finance authorization at the database entry points.
BEGIN;

CREATE OR REPLACE FUNCTION public.petty_cash_balance_internal(p_float UUID) RETURNS NUMERIC
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT COALESCE((SELECT sum(amount) FROM public.petty_cash_topups WHERE float_id = p_float), 0)
       + COALESCE((SELECT sum(difference) FROM public.petty_cash_counts WHERE float_id = p_float), 0)
       - COALESCE((SELECT sum(amount) FROM public.petty_cash_vouchers WHERE float_id = p_float AND status = 'approved'), 0);
$$;

CREATE OR REPLACE FUNCTION public.petty_cash_balance(p_float UUID) RETURNS NUMERIC
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.app_is_active_staff() OR NOT EXISTS (
    SELECT 1 FROM public.petty_cash_floats f
    WHERE f.id = p_float AND (public.app_is_finance() OR f.custodian = auth.uid())
  ) THEN
    RAISE EXCEPTION 'Only finance or the cash custodian can view this balance' USING ERRCODE = '42501';
  END IF;
  RETURN public.petty_cash_balance_internal(p_float);
END $$;

CREATE OR REPLACE FUNCTION public.close_period(p_month DATE) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can close a period' USING ERRCODE = '42501';
  END IF;
  IF m >= date_trunc('month', current_date)::DATE THEN
    RAISE EXCEPTION 'A month can only be closed after it has ended' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.gl_periods (month, status, closed_by, closed_at) VALUES (m, 'closed', auth.uid(), now())
  ON CONFLICT (month) DO UPDATE SET status = 'closed', closed_by = auth.uid(), closed_at = now();
END $$;

CREATE OR REPLACE FUNCTION public.reopen_period(p_month DATE, p_approval_id UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE m DATE := date_trunc('month', p_month)::DATE; a RECORD;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can reopen a closed month' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO a FROM public.approval_requests WHERE id = p_approval_id;
  IF NOT FOUND OR a.kind <> 'period_reopen' OR a.status <> 'approved' OR a.subject_id IS DISTINCT FROM m::TEXT
     OR a.decided_by IS NULL OR a.decided_by = a.requested_by THEN
    RAISE EXCEPTION 'An approved request from the owner for % is needed to reopen it', to_char(m, 'Mon YYYY') USING ERRCODE = '42501';
  END IF;
  UPDATE public.gl_periods SET status = 'open', reopened_by = auth.uid(), reopened_at = now(), reopen_reason = a.reason WHERE month = m;
END $$;

CREATE OR REPLACE FUNCTION public.reconcile_payments(p_from DATE, p_to DATE) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE matched INT := 0; n INT; flags_before BIGINT; flags_after BIGINT;
BEGIN
  IF NOT public.app_is_active_staff() OR NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only management can reconcile' USING ERRCODE = '42501';
  END IF;
  SELECT count(*) INTO flags_before FROM public.red_flags;

  -- 1. Same reference, same amount, same kind of account.
  UPDATE public.bank_statement_lines s SET status = 'matched', payment_id = p.id, match_method = 'reference'
  FROM public.payments p, public.bank_accounts b
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to
    AND b.id = s.bank_account_id AND p.method = b.kind
    AND p.reference IS NOT NULL AND s.reference IS NOT NULL
    AND lower(btrim(p.reference)) = lower(btrim(s.reference)) AND p.amount = s.amount
    AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = p.id);
  GET DIAGNOSTICS n = ROW_COUNT; matched := matched + n;

  -- 2. Receipts that carry no reference (e.g. the pool form): same day, same amount, one to one.
  WITH cand AS (
    SELECT DISTINCT ON (s.id) s.id AS sid, p.id AS pid
    FROM public.bank_statement_lines s
    JOIN public.bank_accounts b ON b.id = s.bank_account_id
    JOIN public.payments p ON p.method = b.kind AND p.reference IS NULL AND p.amount = s.amount AND p.business_date = s.txn_date
    WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to
      AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = p.id)
    ORDER BY s.id, p.created_at)
  UPDATE public.bank_statement_lines s SET status = 'matched', payment_id = c.pid, match_method = 'amount_and_date'
  FROM cand c WHERE s.id = c.sid AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines x WHERE x.payment_id = c.pid);
  GET DIAGNOSTICS n = ROW_COUNT; matched := matched + n;

  -- 3. Same reference but a different amount.
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'amount_mismatch:' || s.id, 'amount_mismatch', 'high', 'bank_statement_lines', s.id::TEXT, p.received_by, s.amount - p.amount,
         format('Reference %s: recorded %s but %s received (%s)', s.reference, p.amount, s.amount, b.name)
  FROM public.bank_statement_lines s
  JOIN public.bank_accounts b ON b.id = s.bank_account_id
  JOIN public.payments p ON p.method = b.kind AND lower(btrim(p.reference)) = lower(btrim(s.reference))
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to AND p.amount <> s.amount
  ON CONFLICT (flag_key) DO NOTHING;

  -- 4. Recorded as received but nothing arrived (older than a day, so settlement delays do not raise alarms).
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
  SELECT 'not_received:' || p.id, 'payment_not_received', 'high', 'payments', p.id::TEXT, p.received_by, p.amount,
         format('%s of %s recorded (ref %s) was not found on the statement', replace(p.method, '_', ' '), p.amount, COALESCE(p.reference, 'none'))
  FROM public.payments p
  WHERE p.method IN ('mobile_money', 'bank', 'card') AND p.business_date BETWEEN p_from AND p_to
    AND p.business_date < current_date - 1
    AND NOT EXISTS (SELECT 1 FROM public.bank_statement_lines s WHERE s.payment_id = p.id)
  ON CONFLICT (flag_key) DO NOTHING;

  -- 5. Money received that nobody recorded.
  INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, amount, summary)
  SELECT 'not_recorded:' || s.id, 'received_not_recorded', 'high', 'bank_statement_lines', s.id::TEXT, s.amount,
         format('%s received on %s (ref %s) with no matching receipt in the system (%s)', s.amount, s.txn_date, COALESCE(s.reference, 'none'), b.name)
  FROM public.bank_statement_lines s JOIN public.bank_accounts b ON b.id = s.bank_account_id
  WHERE s.status = 'unmatched' AND s.amount > 0 AND s.txn_date BETWEEN p_from AND p_to AND s.txn_date < current_date - 1
  ON CONFLICT (flag_key) DO NOTHING;

  SELECT count(*) INTO flags_after FROM public.red_flags;
  RETURN jsonb_build_object('matched', matched, 'new_flags', flags_after - flags_before);
END $$;

CREATE OR REPLACE FUNCTION public.record_payment(
  p_department TEXT, p_method TEXT, p_amount NUMERIC, p_reference TEXT DEFAULT NULL,
  p_payer TEXT DEFAULT NULL, p_notes TEXT DEFAULT NULL
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE pid UUID;
BEGIN
  IF NOT public.app_is_active_staff() THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '42501'; END IF;
  INSERT INTO public.payments (department, method, amount, reference, payer, notes, received_by)
  VALUES (p_department, p_method, p_amount, p_reference, p_payer, p_notes, auth.uid()) RETURNING id INTO pid;
  RETURN pid;
END $$;

CREATE OR REPLACE FUNCTION public.voucher_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE lim NUMERIC := public.setting_num('petty_cash_limit', 100); bal NUMERIC; acc RECORD; code TEXT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT * INTO acc FROM public.gl_accounts WHERE id = NEW.account_id;
    IF acc.type NOT IN ('expense', 'cogs') OR NOT acc.is_active THEN RAISE EXCEPTION 'Choose an active expense category' USING ERRCODE = '22023'; END IF;
    IF auth.uid() IS NOT NULL THEN NEW.requested_by := auth.uid(); END IF;
    NEW.approved_by := NULL; NEW.decided_at := NULL; NEW.status := 'pending';
    IF NEW.amount <= lim THEN
      bal := public.petty_cash_balance_internal(NEW.float_id);
      IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
      NEW.status := 'approved'; NEW.decided_at := now(); NEW.decision_note := 'Within the petty cash limit';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'pending' THEN RAISE EXCEPTION 'This voucher was already % and cannot be changed', OLD.status USING ERRCODE = '42501'; END IF;
  IF to_jsonb(NEW) - 'status' - 'approved_by' - 'decided_at' - 'decision_note'
     IS DISTINCT FROM to_jsonb(OLD) - 'status' - 'approved_by' - 'decided_at' - 'decision_note' THEN
    RAISE EXCEPTION 'Only the decision can be recorded on a voucher' USING ERRCODE = '42501';
  END IF;
  IF NEW.status = 'pending' THEN RETURN NEW; END IF;
  IF auth.uid() IS NOT NULL THEN
    IF NOT public.app_is_manager() THEN RAISE EXCEPTION 'Only a manager can approve vouchers' USING ERRCODE = '42501'; END IF;
    IF auth.uid() = OLD.requested_by THEN RAISE EXCEPTION 'You cannot approve your own voucher' USING ERRCODE = '42501'; END IF;
    NEW.approved_by := auth.uid();
  END IF;
  NEW.decided_at := now();
  IF NEW.status = 'approved' THEN
    bal := public.petty_cash_balance_internal(NEW.float_id);
    IF NEW.amount > bal THEN RAISE EXCEPTION 'The float only holds % (voucher is %)', bal, NEW.amount USING ERRCODE = '22023'; END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.count_petty_cash(p_float UUID, p_counted NUMERIC, p_shift TEXT DEFAULT 'day') RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE f RECORD; exp NUMERIC; diff NUMERIC; cid UUID;
BEGIN
  SELECT * INTO f FROM public.petty_cash_floats WHERE id = p_float;
  IF NOT FOUND THEN RAISE EXCEPTION 'Float not found'; END IF;
  IF NOT public.app_is_active_staff() OR (f.custodian IS DISTINCT FROM auth.uid() AND NOT public.app_is_manager()) THEN
    RAISE EXCEPTION 'Only the custodian or a manager can count this float' USING ERRCODE = '42501';
  END IF;
  exp := public.petty_cash_balance_internal(p_float);
  diff := ROUND(p_counted - exp, 2);
  INSERT INTO public.petty_cash_counts (float_id, shift, counted, expected, difference, counted_by)
  VALUES (p_float, COALESCE(NULLIF(btrim(p_shift), ''), 'day'), p_counted, exp, diff, auth.uid()) RETURNING id INTO cid;
  IF diff <> 0 THEN
    PERFORM public.gl_post(current_date, format('Petty cash count difference (%s)', f.department), 'petty_cash_counts', cid::TEXT,
      CASE WHEN diff < 0
        THEN jsonb_build_array(jsonb_build_object('code', '6090', 'debit', -diff), jsonb_build_object('code', '1300', 'credit', -diff))
        ELSE jsonb_build_array(jsonb_build_object('code', '1300', 'debit', diff), jsonb_build_object('code', '6090', 'credit', diff)) END);
  END IF;
  RETURN jsonb_build_object('counted', p_counted, 'expected', exp, 'difference', diff);
END $$;

REVOKE INSERT ON public.payments FROM PUBLIC, anon, authenticated;
DROP POLICY IF EXISTS payments_insert ON public.payments;
REVOKE ALL ON FUNCTION public.petty_cash_balance_internal(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.close_period(DATE), public.reopen_period(DATE, UUID),
  public.reconcile_payments(DATE, DATE), public.petty_cash_balance(UUID),
  public.count_petty_cash(UUID, NUMERIC, TEXT), public.record_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.close_period(DATE), public.reopen_period(DATE, UUID),
  public.reconcile_payments(DATE, DATE), public.petty_cash_balance(UUID),
  public.count_petty_cash(UUID, NUMERIC, TEXT), public.record_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, TEXT)
  TO authenticated;

COMMIT;

-- ---------------------------------------------------------------------- migrations/20261111_notification_security.sql
BEGIN;

-- Existing ownership policies still govern reads, read-state updates and deletes.
DROP POLICY IF EXISTS "Authenticated users can insert notifications" ON public.notifications;
REVOKE INSERT, UPDATE, TRUNCATE, REFERENCES, TRIGGER ON public.notifications FROM PUBLIC, anon, authenticated;
GRANT UPDATE ("read", read_at) ON public.notifications TO authenticated;

CREATE OR REPLACE FUNCTION public.app_notification_department(department text)
RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE normalized
    WHEN 'reception' THEN 'frontdesk'
    WHEN 'foodandbeverage' THEN 'foodbeverage'
    ELSE normalized
  END
  FROM (SELECT regexp_replace(lower(trim(department)), '[^a-z]', '', 'g') AS normalized) AS department_name;
$$;

CREATE OR REPLACE FUNCTION public.app_notification_scope(permission_name text, departments text[])
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT public.app_is_active_staff() AND (
    public.app_is_manager()
    OR EXISTS (
      SELECT 1 FROM public.user_profiles AS profile
      WHERE profile.user_id = auth.uid()
        AND public.app_notification_department(profile.department) = ANY (departments)
    )
    OR EXISTS (
      SELECT 1 FROM public.user_permissions AS access
      JOIN public.permissions AS permission ON permission.id = access.permission_id
      WHERE access.user_id = auth.uid() AND permission.name = permission_name
    )
  );
$$;

CREATE OR REPLACE FUNCTION public.app_insert_notifications(
  user_ids uuid[], notification_title text, notification_body text,
  notification_type text, notification_data jsonb, notification_url text
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF notification_url IS NULL OR notification_url NOT IN (
    '/', '/billing', '/dashboard', '/inventory', '/reservations', '/restaurant', '/rooms',
    '/services', '/tasks', '/time-attendance'
  ) THEN
    RAISE EXCEPTION 'Unknown notification destination' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  INSERT INTO public.notifications (user_id, title, body, type, data, url)
  SELECT DISTINCT recipient.id, notification_title, notification_body,
    notification_type, notification_data, notification_url
  FROM unnest(user_ids) AS recipient(id)
  RETURNING *;
END;
$$;

CREATE OR REPLACE FUNCTION public.send_notification_to_users(
  user_ids uuid[], notification_title text, notification_body text,
  notification_type text DEFAULT 'info', notification_data jsonb DEFAULT '{}',
  notification_url text DEFAULT '/'
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Staff access required' USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1 FROM unnest(user_ids) AS recipient(id)
    LEFT JOIN public.user_profiles AS profile ON profile.user_id = recipient.id
    WHERE recipient.id IS NULL OR NOT (
      coalesce((profile.password_change_required = false AND (
        profile.user_id = auth.uid()
        OR public.app_is_manager()
        OR CASE
          WHEN notification_title = 'New Task Assigned' AND notification_url = '/tasks' THEN
            public.app_notification_scope('manage_tasks', ARRAY['housekeeping', 'frontdesk'])
            AND EXISTS (
              SELECT 1 FROM public.tasks AS task
              WHERE task.id::text = notification_data->>'taskId'
                AND lower(task.assignee) IN (profile.user_id::text, lower(profile.full_name))
            )
          WHEN notification_title = 'Task Completed' AND notification_url = '/tasks' THEN
            profile.role IN ('admin', 'administrator', 'manager')
            AND public.app_notification_scope('manage_tasks', ARRAY['housekeeping', 'frontdesk'])
            AND EXISTS (
              SELECT 1 FROM public.tasks AS task
              WHERE task.id::text = notification_data->>'taskId' AND task.status = 'Completed'
            )
          WHEN notification_title = 'Request Approved' AND notification_url = '/tasks' THEN
            public.app_notification_scope('manage_inventory', ARRAY['inventory'])
            AND EXISTS (
              SELECT 1 FROM public.inventory_requests AS request
              WHERE request.id::text = notification_data->>'requestId'
                AND request.requested_by = profile.user_id
                AND request.approved_by = auth.uid()
                AND request.status IN ('approved', 'fulfilled')
            )
          WHEN notification_title = 'Payment Received' AND notification_url = '/billing' THEN
            profile.role IN ('admin', 'administrator', 'manager')
            AND public.app_notification_scope('manage_billing', ARRAY['frontdesk', 'finance', 'accounting'])
          ELSE false
        END
      )), false)
      OR (
        notification_title = 'Order Ready' AND notification_url = '/restaurant'
        AND public.app_notification_scope('manage_restaurant', ARRAY['foodbeverage'])
        AND EXISTS (
          SELECT 1 FROM public.restaurant_orders AS restaurant_order
          WHERE restaurant_order.id::text = notification_data->>'orderId'
            AND restaurant_order.guest_id = recipient.id
            AND restaurant_order.status = 'ready'
        )
      )
    )
  ) THEN
    RAISE EXCEPTION 'Notification recipient outside permitted scope' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT * FROM public.app_insert_notifications(
    user_ids, notification_title, notification_body, notification_type, notification_data, notification_url
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.send_notification_to_department(
  department_name text, notification_title text, notification_body text,
  notification_type text DEFAULT 'info', notification_data jsonb DEFAULT '{}',
  notification_url text DEFAULT '/'
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  target_department text := public.app_notification_department(department_name);
  recipients uuid[];
BEGIN
  IF NOT public.app_is_active_staff() OR NOT coalesce(
    public.app_is_manager() OR CASE
      WHEN target_department = 'frontdesk' AND notification_title = 'New Reservation' AND notification_url = '/reservations' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN target_department = 'housekeeping' AND notification_title = 'Guest Checked In' AND notification_url = '/rooms' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN target_department = 'housekeeping' AND notification_title = 'Guest Checked Out' AND notification_url = '/tasks' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN target_department = 'maintenance' AND notification_title = 'Maintenance Request' AND notification_url = '/services' THEN
        public.app_notification_scope('manage_services', ARRAY['frontdesk', 'housekeeping', 'maintenance'])
      WHEN target_department = 'foodbeverage' AND notification_title = 'New Order' AND notification_url = '/restaurant' THEN
        public.app_notification_scope('manage_restaurant', ARRAY['foodbeverage'])
      ELSE false
    END, false
  ) THEN
    RAISE EXCEPTION 'Notification department outside permitted scope' USING ERRCODE = '42501';
  END IF;

  SELECT array_agg(profile.user_id) INTO recipients
  FROM public.user_profiles AS profile
  WHERE profile.password_change_required = false
    AND public.app_notification_department(profile.department) = target_department;

  RETURN QUERY
  SELECT * FROM public.app_insert_notifications(
    recipients, notification_title, notification_body, notification_type, notification_data, notification_url
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.send_notification_to_role(
  user_role text, notification_title text, notification_body text,
  notification_type text DEFAULT 'info', notification_data jsonb DEFAULT '{}',
  notification_url text DEFAULT '/'
)
RETURNS SETOF public.notifications
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  recipients uuid[];
BEGIN
  IF NOT public.app_is_active_staff() OR NOT coalesce(
    public.app_is_manager() OR (user_role = 'manager' AND CASE
      WHEN notification_title = 'New Reservation' AND notification_url = '/reservations' THEN
        public.app_notification_scope('manage_reservations', ARRAY['frontdesk'])
      WHEN notification_title = 'Low Stock Alert' AND notification_url = '/inventory' THEN
        public.app_notification_scope('manage_inventory', ARRAY['inventory', 'supermarket'])
      WHEN notification_title = 'New Inventory Request' AND notification_url = '/inventory' THEN EXISTS (
        SELECT 1 FROM public.inventory_requests AS request
        WHERE request.id::text = notification_data->>'requestId'
          AND request.requested_by = auth.uid()
      )
      WHEN notification_title = 'Overdue Payment' AND notification_url = '/billing' THEN
        public.app_notification_scope('manage_billing', ARRAY['frontdesk', 'finance', 'accounting'])
      ELSE false
    END), false
  ) THEN
    RAISE EXCEPTION 'Notification role outside permitted scope' USING ERRCODE = '42501';
  END IF;

  SELECT array_agg(profile.user_id) INTO recipients
  FROM public.user_profiles AS profile
  WHERE profile.password_change_required = false
    AND (profile.role = user_role OR user_role = 'all_staff');

  RETURN QUERY
  SELECT * FROM public.app_insert_notifications(
    recipients, notification_title, notification_body, notification_type, notification_data, notification_url
  );
END;
$$;

REVOKE ALL ON FUNCTION
  public.app_notification_department(text),
  public.app_notification_scope(text, text[]),
  public.app_insert_notifications(uuid[], text, text, text, jsonb, text),
  public.clean_old_notifications()
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.clean_old_notifications() TO service_role;

REVOKE ALL ON FUNCTION
  public.send_notification_to_users(uuid[], text, text, text, jsonb, text),
  public.send_notification_to_department(text, text, text, text, jsonb, text),
  public.send_notification_to_role(text, text, text, text, jsonb, text)
FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION
  public.send_notification_to_users(uuid[], text, text, text, jsonb, text),
  public.send_notification_to_department(text, text, text, text, jsonb, text),
  public.send_notification_to_role(text, text, text, text, jsonb, text)
TO authenticated;

COMMIT;

-- ---------------------------------------------------------------------- migrations/20261112_stock_pool_security.sql
BEGIN;

-- Only approval and goods receipt functions can move an order into an approved state.
CREATE OR REPLACE FUNCTION public.po_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN
    RETURN COALESCE(NEW, OLD);
  END IF;

  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can write purchase orders' USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.status NOT IN ('draft', 'pending') OR NEW.approved_by IS NOT NULL
       OR NEW.approved_at IS NOT NULL OR NEW.actual_delivery_date IS NOT NULL
       OR COALESCE(NEW.total_amount, 0) <> 0 THEN
      RAISE EXCEPTION 'New purchase orders must be unapproved' USING ERRCODE = '42501';
    END IF;
    NEW.created_by := auth.uid();
    RETURN NEW;
  END IF;

  IF OLD.status NOT IN ('draft', 'pending') OR OLD.approved_by IS NOT NULL OR OLD.approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only unapproved, open orders can be edited or deleted' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;

  IF NEW.status NOT IN ('draft', 'pending', 'cancelled')
     OR NEW.created_by IS DISTINCT FROM OLD.created_by
     OR NEW.approved_by IS DISTINCT FROM OLD.approved_by
     OR NEW.approved_at IS DISTINCT FROM OLD.approved_at
     OR NEW.actual_delivery_date IS DISTINCT FROM OLD.actual_delivery_date
     OR NEW.total_amount IS DISTINCT FROM OLD.total_amount THEN
    RAISE EXCEPTION 'Creator, approval, and receipt details are set by procurement' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS po_guard_trg ON public.inventory_purchase_orders;
CREATE TRIGGER po_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_purchase_orders
FOR EACH ROW EXECUTE FUNCTION public.po_guard();

CREATE OR REPLACE FUNCTION public.po_item_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE po public.inventory_purchase_orders%ROWTYPE;
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN COALESCE(NEW, OLD); END IF;
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can write purchase orders' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.purchase_order_id IS DISTINCT FROM OLD.purchase_order_id THEN
    RAISE EXCEPTION 'Purchase order lines cannot be moved to another order' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders
    WHERE id = COALESCE(NEW.purchase_order_id, OLD.purchase_order_id) FOR UPDATE;
  IF NOT FOUND OR po.status NOT IN ('draft', 'pending') OR po.approved_by IS NOT NULL OR po.approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only unapproved, open orders can have their lines changed' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  IF COALESCE(NEW.received_quantity, 0) <> 0 THEN
    RAISE EXCEPTION 'Received quantities are set when receiving goods' USING ERRCODE = '42501';
  END IF;
  IF NOT (NEW.quantity > 0 AND NEW.quantity < 'Infinity'::NUMERIC
          AND NEW.unit_price >= 0 AND NEW.unit_price < 'Infinity'::NUMERIC) THEN
    RAISE EXCEPTION 'Order lines require a positive quantity and nonnegative price' USING ERRCODE = '22023';
  END IF;
  NEW.total_price := ROUND(NEW.quantity * NEW.unit_price, 2);
  RETURN NEW;
END $$;

DROP POLICY IF EXISTS "Allow staff to create purchase orders" ON public.inventory_purchase_orders;
DROP POLICY IF EXISTS "Allow staff to update purchase orders" ON public.inventory_purchase_orders;
DROP POLICY IF EXISTS "Allow staff to delete purchase orders" ON public.inventory_purchase_orders;
DROP POLICY IF EXISTS "Managers can write purchase orders" ON public.inventory_purchase_orders;
CREATE POLICY "Managers can write purchase orders" ON public.inventory_purchase_orders
  FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

DROP POLICY IF EXISTS "Allow staff to create purchase order items" ON public.inventory_purchase_order_items;
DROP POLICY IF EXISTS "Allow staff to update purchase order items" ON public.inventory_purchase_order_items;
DROP POLICY IF EXISTS "Allow staff to delete purchase order items" ON public.inventory_purchase_order_items;
DROP POLICY IF EXISTS "Managers can write purchase order items" ON public.inventory_purchase_order_items;
CREATE POLICY "Managers can write purchase order items" ON public.inventory_purchase_order_items
  FOR ALL TO authenticated USING (public.app_is_manager()) WITH CHECK (public.app_is_manager());

REVOKE TRUNCATE ON public.inventory_purchase_orders, public.inventory_purchase_order_items, public.inventory_items
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_purchase_order(p_supplier UUID, p_items JSONB) RETURNS UUID
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE order_id UUID;
BEGIN
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can create purchase orders' USING ERRCODE = '42501';
  END IF;
  IF p_supplier IS NULL OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Choose a supplier and enter at least one item' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Enter at least one item' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.inventory_purchase_orders (supplier_id, status)
  VALUES (p_supplier, 'pending') RETURNING id INTO order_id;

  INSERT INTO public.inventory_purchase_order_items (purchase_order_id, item_id, quantity, unit_price, total_price)
  SELECT order_id, item.item_id, item.quantity, item.unit_price, 0
  FROM jsonb_to_recordset(p_items) AS item(item_id UUID, quantity NUMERIC, unit_price NUMERIC);
  RETURN order_id;
END $$;

CREATE OR REPLACE FUNCTION public.approve_purchase_order(p_po UUID) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE po public.inventory_purchase_orders%ROWTYPE; total NUMERIC;
BEGIN
  IF NOT public.app_is_manager() THEN
    RAISE EXCEPTION 'Only a manager can approve purchases' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('draft', 'pending') OR po.approved_by IS NOT NULL OR po.approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'Only unapproved, open orders can be approved' USING ERRCODE = '22023';
  END IF;
  IF po.created_by IS NULL OR po.created_by = auth.uid() THEN
    RAISE EXCEPTION 'A purchase order needs approval by a manager other than its recorded creator' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po
      AND (quantity <= 0 OR quantity >= 'Infinity'::NUMERIC OR unit_price < 0
           OR unit_price >= 'Infinity'::NUMERIC OR COALESCE(received_quantity, 0) <> 0)
  ) THEN
    RAISE EXCEPTION 'The order has invalid lines' USING ERRCODE = '22023';
  END IF;
  SELECT COALESCE(sum(ROUND(quantity * unit_price, 2)), 0) INTO total
  FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po;
  IF total <= 0 THEN RAISE EXCEPTION 'The order has no priced lines' USING ERRCODE = '22023'; END IF;

  UPDATE public.inventory_purchase_orders
    SET status = 'approved', approved_by = auth.uid(), approved_at = now(),
        total_amount = total, updated_at = now()
    WHERE id = p_po;
END $$;

ALTER TABLE public.inventory_transactions
  ADD COLUMN IF NOT EXISTS goods_receipt_item_id BIGINT UNIQUE REFERENCES public.goods_receipt_items(id);

CREATE OR REPLACE FUNCTION public.receive_goods(p_po UUID, p_items JSONB, p_note TEXT DEFAULT NULL) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  po public.inventory_purchase_orders%ROWTYPE;
  line public.inventory_purchase_order_items%ROWTYPE;
  new_receipt_id UUID;
  receipt_line_id BIGINT;
  line_input RECORD;
  received NUMERIC;
  grn BIGINT;
  complete BOOLEAN;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can receive goods' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO po FROM public.inventory_purchase_orders WHERE id = p_po FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status NOT IN ('approved', 'ordered') OR po.created_by IS NULL
     OR po.approved_by IS NULL OR po.approved_at IS NULL OR po.approved_by = po.created_by THEN
    RAISE EXCEPTION 'Goods can only be received against a separately approved order' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Nothing to receive' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.goods_receipts (purchase_order_id, received_by, note)
  VALUES (p_po, auth.uid(), p_note) RETURNING id, grn_no INTO new_receipt_id, grn;
  FOR line_input IN
    SELECT parsed.* FROM jsonb_to_recordset(p_items) AS parsed(po_item_id UUID, quantity NUMERIC)
    JOIN public.inventory_purchase_order_items AS item ON item.id = parsed.po_item_id AND item.purchase_order_id = p_po
    ORDER BY item.item_id, item.id
  LOOP
    IF line_input.quantity IS NULL OR line_input.quantity <= 0 OR line_input.quantity >= 'Infinity'::NUMERIC
       OR line_input.quantity <> ROUND(line_input.quantity, 2) THEN
      RAISE EXCEPTION 'Received quantities must be positive with at most two decimal places' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO STRICT line FROM public.inventory_purchase_order_items WHERE id = line_input.po_item_id FOR UPDATE;
    received := COALESCE(line.received_quantity, 0) + line_input.quantity;
    IF received > line.quantity THEN
      RAISE EXCEPTION 'Only % more can be received on this line', line.quantity - COALESCE(line.received_quantity, 0)
        USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.goods_receipt_items (receipt_id, po_item_id, quantity)
    VALUES (new_receipt_id, line.id, line_input.quantity) RETURNING id INTO receipt_line_id;

    UPDATE public.inventory_purchase_order_items SET received_quantity = received, updated_at = now() WHERE id = line.id;
    INSERT INTO public.inventory_transactions
      (item_id, transaction_type, quantity, reference_number, notes, department_name, goods_receipt_item_id)
    VALUES (line.item_id, 'purchase', line_input.quantity, 'GRN-' || grn,
            COALESCE(p_note, 'Goods received'), 'Main Store', receipt_line_id);
  END LOOP;

  IF (SELECT count(*) FROM public.goods_receipt_items AS item WHERE item.receipt_id = new_receipt_id)
     <> jsonb_array_length(p_items) THEN
    RAISE EXCEPTION 'Every received line must belong to the order' USING ERRCODE = '22023';
  END IF;

  SELECT NOT EXISTS (
    SELECT 1 FROM public.inventory_purchase_order_items WHERE purchase_order_id = p_po AND COALESCE(received_quantity, 0) < quantity
  ) INTO complete;
  UPDATE public.inventory_purchase_orders
    SET status = CASE WHEN complete THEN 'received' ELSE 'ordered' END,
        actual_delivery_date = CASE WHEN complete THEN now() ELSE actual_delivery_date END, updated_at = now()
    WHERE id = p_po;
  RETURN new_receipt_id;
END $$;

REVOKE ALL ON FUNCTION public.create_purchase_order(UUID, JSONB),
  public.approve_purchase_order(UUID), public.receive_goods(UUID, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_purchase_order(UUID, JSONB),
  public.approve_purchase_order(UUID), public.receive_goods(UUID, JSONB, TEXT) TO authenticated;

-- Stock and valuation fields are set by the movement trigger, with a manager opening-balance allowance.
CREATE OR REPLACE FUNCTION public.inventory_item_write_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN RETURN COALESCE(NEW, OLD); END IF;
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can write inventory items' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN
    IF COALESCE(OLD.current_stock, 0) <> 0 OR EXISTS (
      SELECT 1 FROM public.department_stock WHERE item_id = OLD.id AND COALESCE(current_stock, 0) <> 0
    ) THEN
      RAISE EXCEPTION 'Items with stock on hand cannot be deleted' USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.current_stock := COALESCE(NEW.current_stock, 0);
    NEW.unit_cost := COALESCE(NEW.unit_cost, 0);
    IF NEW.current_stock < 0 OR NEW.current_stock >= 'Infinity'::NUMERIC
       OR NEW.unit_cost < 0 OR NEW.unit_cost >= 'Infinity'::NUMERIC THEN
      RAISE EXCEPTION 'Opening stock and cost must be nonnegative' USING ERRCODE = '22023';
    END IF;
    IF (NEW.current_stock <> 0 OR NEW.unit_cost <> 0) AND NOT public.app_is_manager() THEN
      RAISE EXCEPTION 'Only managers can enter opening stock or cost' USING ERRCODE = '42501';
    END IF;
    IF NEW.last_ordered_date IS NOT NULL THEN
      RAISE EXCEPTION 'Last order date is set when receiving goods' USING ERRCODE = '42501';
    END IF;
  ELSIF NEW.current_stock IS DISTINCT FROM OLD.current_stock OR NEW.unit_cost IS DISTINCT FROM OLD.unit_cost
        OR NEW.last_ordered_date IS DISTINCT FROM OLD.last_ordered_date THEN
    RAISE EXCEPTION 'Stock and cost are set by approved receipts and stock movements' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS inventory_item_write_guard_trg ON public.inventory_items;
CREATE TRIGGER inventory_item_write_guard_trg BEFORE INSERT OR UPDATE OR DELETE ON public.inventory_items
FOR EACH ROW EXECUTE FUNCTION public.inventory_item_write_guard();

DROP POLICY IF EXISTS "Allow staff to create inventory transactions" ON public.inventory_transactions;
DROP POLICY IF EXISTS "Allow staff to update inventory transactions" ON public.inventory_transactions;
DROP POLICY IF EXISTS "Allow staff to delete inventory transactions" ON public.inventory_transactions;
DROP POLICY IF EXISTS "Allow active staff to record stock usage and approved adjustments" ON public.inventory_transactions;
CREATE POLICY "Allow active staff to record stock usage and approved adjustments"
  ON public.inventory_transactions FOR INSERT TO authenticated
  WITH CHECK (public.app_is_active_staff() AND transaction_type IN ('consumption', 'adjustment', 'sale'));

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.inventory_transactions FROM PUBLIC, anon, authenticated;
GRANT INSERT (item_id, transaction_type, quantity, reference_number, notes, department, department_name)
  ON public.inventory_transactions TO authenticated;
DROP POLICY IF EXISTS "Enable insert/update for authenticated users" ON public.department_stock;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.department_stock FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.stock_txn_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  item public.inventory_items%ROWTYPE;
  approval UUID;
  receipt RECORD;
BEGIN
  IF NEW.quantity = 0 OR abs(NEW.quantity) >= 'Infinity'::NUMERIC
     OR (NEW.transaction_type <> 'adjustment' AND NEW.quantity < 0) THEN
    RAISE EXCEPTION 'Enter a valid stock quantity' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO item FROM public.inventory_items WHERE id = NEW.item_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item not found' USING ERRCODE = '22023'; END IF;

  NEW.performed_by := auth.uid();
  NEW.transaction_date := now();
  NEW.approval_id := NULL;
  NEW.unit_price := COALESCE(item.unit_cost, 0);
  NEW.department_name := COALESCE(NULLIF(btrim(NEW.department_name), ''), 'Main Store');

  IF NEW.transaction_type = 'purchase' THEN
    SELECT line.quantity, po_line.unit_price, goods.received_by
    INTO receipt
    FROM public.goods_receipt_items AS line
    JOIN public.goods_receipts AS goods ON goods.id = line.receipt_id
    JOIN public.inventory_purchase_order_items AS po_line ON po_line.id = line.po_item_id
      AND po_line.purchase_order_id = goods.purchase_order_id
    WHERE line.id = NEW.goods_receipt_item_id AND po_line.item_id = NEW.item_id;

    IF NOT FOUND OR receipt.quantity <> NEW.quantity OR receipt.received_by IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'A purchase movement requires a matching goods receipt line' USING ERRCODE = '42501';
    END IF;
    NEW.unit_price := receipt.unit_price;

  ELSIF NEW.goods_receipt_item_id IS NOT NULL THEN
    RAISE EXCEPTION 'Goods receipt lines belong to purchase movements' USING ERRCODE = '42501';

  ELSIF NEW.transaction_type = 'adjustment' THEN
    IF char_length(btrim(COALESCE(NEW.notes, ''))) < 5 THEN
      RAISE EXCEPTION 'A reason is required for a stock adjustment' USING ERRCODE = '22023';
    END IF;
    SELECT q.id INTO approval FROM public.approval_requests AS q
    WHERE (q.kind = 'stock_adjustment' OR (q.kind = 'wastage' AND NEW.quantity < 0)) AND q.status = 'approved'
      AND q.subject_table = 'inventory_items' AND q.subject_id = NEW.item_id::TEXT
      AND q.requested_by = auth.uid() AND q.decided_by <> q.requested_by
      AND NOT EXISTS (SELECT 1 FROM public.inventory_transactions t WHERE t.approval_id = q.id)
    ORDER BY q.decided_at, q.id LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stock adjustments require an unused approval for this item' USING ERRCODE = '42501';
    END IF;
    NEW.approval_id := approval;

  ELSIF NEW.transaction_type = 'consumption' THEN
    NEW.department := COALESCE(NULLIF(btrim(NEW.department), ''), NEW.department_name);
  ELSIF NEW.transaction_type = 'sale' THEN
    IF NEW.department_name = 'Supermarket' THEN
      NEW.unit_price := COALESCE(item.selling_price, 0);
    END IF;
  ELSIF NEW.transaction_type <> 'transfer_out' THEN
    RAISE EXCEPTION 'Unsupported stock movement' USING ERRCODE = '22023';
  END IF;

  NEW.total_price := ROUND(abs(NEW.quantity) * NEW.unit_price, 2);
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.update_inventory_stock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  stock_delta NUMERIC;
  source_location TEXT := 'Main Store';
  can_overdraw BOOLEAN := NEW.transaction_type = 'adjustment'
    OR (NEW.transaction_type = 'consumption' AND pg_trigger_depth() > 1
        AND current_setting('app.recipe_deduction', true) IS NOT DISTINCT FROM 'on');
BEGIN
  CASE NEW.transaction_type
    WHEN 'purchase', 'adjustment' THEN stock_delta := NEW.quantity;
    WHEN 'consumption' THEN stock_delta := -NEW.quantity;
    WHEN 'sale' THEN stock_delta := -NEW.quantity; source_location := NEW.department_name;
    WHEN 'transfer_out' THEN stock_delta := -NEW.quantity; source_location := NEW.transfer_from;
  END CASE;

  IF source_location = 'Main Store' THEN
    UPDATE public.inventory_items
    SET current_stock = COALESCE(current_stock, 0) + stock_delta,
        unit_cost = CASE WHEN NEW.transaction_type = 'purchase' THEN
          ROUND((GREATEST(COALESCE(current_stock, 0), 0) * COALESCE(unit_cost, 0) + NEW.total_price)
            / (GREATEST(COALESCE(current_stock, 0), 0) + NEW.quantity), 2)
          ELSE unit_cost END,
        last_ordered_date = CASE WHEN NEW.transaction_type = 'purchase' THEN now() ELSE last_ordered_date END,
        updated_at = now()
    WHERE id = NEW.item_id
      AND (stock_delta > 0 OR can_overdraw OR COALESCE(current_stock, 0) + stock_delta >= 0);
  ELSE
    UPDATE public.department_stock SET current_stock = current_stock + stock_delta, last_updated = now()
    WHERE item_id = NEW.item_id AND department_name = source_location AND current_stock + stock_delta >= 0;
  END IF;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Insufficient stock at % for this movement', source_location USING ERRCODE = '22023';
  END IF;

  IF NEW.transaction_type = 'transfer_out' THEN
    IF NEW.transfer_to = 'Main Store' THEN
      UPDATE public.inventory_items SET current_stock = COALESCE(current_stock, 0) + NEW.quantity, updated_at = now()
      WHERE id = NEW.item_id;
    ELSE
      INSERT INTO public.department_stock AS stock (item_id, department_name, current_stock, last_updated)
      VALUES (NEW.item_id, NEW.transfer_to, NEW.quantity, now())
      ON CONFLICT (item_id, department_name) DO UPDATE
        SET current_stock = COALESCE(stock.current_stock, 0) + EXCLUDED.current_stock, last_updated = now();
    END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.transfer_inventory_stock(
  p_item UUID, p_quantity NUMERIC, p_from TEXT, p_to TEXT, p_note TEXT DEFAULT NULL
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can transfer stock' USING ERRCODE = '42501';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity >= 'Infinity'::NUMERIC
     OR p_quantity <> ROUND(p_quantity, 2) OR p_from IS NULL OR p_to IS NULL
     OR char_length(btrim(p_from)) NOT BETWEEN 1 AND 100 OR char_length(btrim(p_to)) NOT BETWEEN 1 AND 100
     OR lower(btrim(p_from)) = lower(btrim(p_to)) THEN
    RAISE EXCEPTION 'Enter a quantity and choose two different stock locations' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.inventory_transactions
    (item_id, transaction_type, quantity, department_name, transfer_from, transfer_to, notes)
  VALUES (p_item, 'transfer_out', p_quantity, btrim(p_from), btrim(p_from), btrim(p_to), p_note);
END $$;

REVOKE ALL ON FUNCTION public.transfer_inventory_stock(UUID, NUMERIC, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_inventory_stock(UUID, NUMERIC, TEXT, TEXT, TEXT) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.stock_txn_guard(), public.update_inventory_stock() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.record_stock_count(p_item UUID, p_counted NUMERIC, p_note TEXT DEFAULT NULL) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE item public.inventory_items%ROWTYPE; diff NUMERIC; count_id UUID;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can record stock counts' USING ERRCODE = '42501';
  END IF;
  IF p_counted IS NULL OR p_counted < 0 OR p_counted >= 'Infinity'::NUMERIC OR p_counted <> ROUND(p_counted, 2) THEN
    RAISE EXCEPTION 'Enter a nonnegative count with at most two decimal places' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO item FROM public.inventory_items WHERE id = p_item FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item not found'; END IF;
  diff := p_counted - COALESCE(item.current_stock, 0);
  INSERT INTO public.stock_counts (item_id, counted, expected, difference, note, counted_by)
  VALUES (p_item, p_counted, COALESCE(item.current_stock, 0), diff, p_note, auth.uid()) RETURNING id INTO count_id;
  IF diff <> 0 THEN
    INSERT INTO public.red_flags (flag_key, rule, severity, table_name, row_id, staff_id, amount, summary)
    VALUES ('stock_count:' || count_id, CASE WHEN diff < 0 THEN 'stock_shortage' ELSE 'stock_surplus' END,
            CASE WHEN diff < 0 THEN 'high' ELSE 'medium' END, 'stock_counts', count_id::TEXT, auth.uid(), diff,
            format('%s counted %s but the books expect %s (difference %s)', item.name, p_counted, item.current_stock, diff))
    ON CONFLICT (flag_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('id', count_id, 'expected', COALESCE(item.current_stock, 0), 'difference', diff);
END $$;

REVOKE EXECUTE ON FUNCTION public.record_stock_count(UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_stock_count(UUID, NUMERIC, TEXT) TO authenticated;

-- Public pool check-ins are requests. Only a cashier-facing staff operation creates a paid visit.
CREATE TABLE IF NOT EXISTS public.pool_checkin_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  guest_name TEXT NOT NULL CHECK (char_length(btrim(guest_name)) BETWEEN 1 AND 120),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at TIMESTAMPTZ
);
ALTER TABLE public.pool_checkin_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.pool_checkin_requests FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.pool_checkin_requests TO authenticated;
DROP POLICY IF EXISTS "Active staff can read pool check-ins" ON public.pool_checkin_requests;
CREATE POLICY "Active staff can read pool check-ins" ON public.pool_checkin_requests
  FOR SELECT TO authenticated USING (public.app_is_active_staff());
CREATE INDEX IF NOT EXISTS pool_checkin_requests_pending ON public.pool_checkin_requests (created_at)
  WHERE completed_at IS NULL;

ALTER TABLE public.pool_visits
  ADD COLUMN IF NOT EXISTS checkin_request_id UUID UNIQUE REFERENCES public.pool_checkin_requests(id);
DROP POLICY IF EXISTS "Authenticated can manage pool visits" ON public.pool_visits;
DROP POLICY IF EXISTS "Enable insert for public users" ON public.pool_visits;
DROP POLICY IF EXISTS "Active staff can read pool visits" ON public.pool_visits;
CREATE POLICY "Active staff can read pool visits" ON public.pool_visits
  FOR SELECT TO authenticated USING (public.app_is_active_staff());
REVOKE ALL ON public.pool_visits FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.pool_visits TO authenticated;

CREATE OR REPLACE FUNCTION public.request_pool_checkin(p_guest_name TEXT) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.pool_checkin_requests (guest_name) VALUES (btrim(p_guest_name));
END $$;

CREATE OR REPLACE FUNCTION public.record_pool_payment(
  p_guest_name TEXT, p_pass_type TEXT, p_amount NUMERIC, p_payment_method TEXT,
  p_notes TEXT DEFAULT NULL, p_checkin_request UUID DEFAULT NULL
) RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  visit_id UUID;
  guest TEXT := btrim(p_guest_name);
  request public.pool_checkin_requests%ROWTYPE;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can record pool payments' USING ERRCODE = '42501';
  END IF;
  IF p_amount IS NULL OR p_amount <= 0 OR p_amount >= 'Infinity'::NUMERIC OR p_amount <> ROUND(p_amount, 2)
     OR p_payment_method IS NULL OR p_payment_method NOT IN ('Cash', 'Mobile Money', 'Card')
     OR p_pass_type IS NULL OR p_pass_type NOT IN ('Adult Day Pass', 'Child Day Pass', 'Family Pass (4)', 'Weekend Special') THEN
    RAISE EXCEPTION 'A valid pass, payment method and positive amount are required' USING ERRCODE = '22023';
  END IF;

  IF p_checkin_request IS NOT NULL THEN
    SELECT * INTO request FROM public.pool_checkin_requests WHERE id = p_checkin_request FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pool check-in request not found'; END IF;
    IF request.completed_at IS NOT NULL THEN
      RAISE EXCEPTION 'Payment has already been recorded for this check-in' USING ERRCODE = '22023';
    END IF;
    guest := request.guest_name;
  END IF;
  IF guest IS NULL OR char_length(guest) NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'Enter the guest name' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.pool_visits (guest_name, pass_type, amount, payment_method, notes, checkin_request_id)
  VALUES (guest, p_pass_type, p_amount, p_payment_method, p_notes, p_checkin_request)
  RETURNING id INTO visit_id;

  IF p_checkin_request IS NOT NULL THEN
    UPDATE public.pool_checkin_requests SET completed_at = now() WHERE id = p_checkin_request;
  END IF;
  RETURN visit_id;
END $$;

CREATE OR REPLACE FUNCTION public.src_pool_payment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'Only active staff can confirm pool payments' USING ERRCODE = '42501';
  END IF;
  IF NEW.amount > 0 AND NEW.payment_method IN ('Cash', 'Mobile Money', 'Card') THEN
    INSERT INTO public.payments (department, method, amount, payer, source_table, source_id, received_by, business_date)
    VALUES ('pool', public.normalize_method(NEW.payment_method), NEW.amount, NEW.guest_name,
            'pool_visits', NEW.id::TEXT, auth.uid(), current_date)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

REVOKE ALL ON FUNCTION public.request_pool_checkin(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.request_pool_checkin(TEXT) TO anon, authenticated;
REVOKE ALL ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_pool_payment(TEXT, TEXT, NUMERIC, TEXT, TEXT, UUID) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.src_pool_payment() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime' AND NOT puballtables)
     AND NOT EXISTS (SELECT 1 FROM pg_publication_tables WHERE pubname = 'supabase_realtime'
                     AND schemaname = 'public' AND tablename = 'pool_checkin_requests') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.pool_checkin_requests;
  END IF;
END $$;

COMMIT;

-- ---------------------------------------------------------------------- migrations/20261113_checkout_security.sql

-- Post settlement and close the stay as one database transaction.
BEGIN;

ALTER TABLE public.checkout_settlements
  ADD COLUMN IF NOT EXISTS stay_id UUID,
  ADD COLUMN IF NOT EXISTS reservation_id UUID,
  ADD COLUMN IF NOT EXISTS guest_id UUID,
  ADD COLUMN IF NOT EXISTS deposit_payment_id UUID REFERENCES public.payments(id),
  ADD COLUMN IF NOT EXISTS payment_reference TEXT,
  ADD COLUMN IF NOT EXISTS payment_approval_id UUID REFERENCES public.approval_requests(id);
CREATE UNIQUE INDEX IF NOT EXISTS checkout_deposit_once ON public.checkout_settlements (deposit_payment_id);
CREATE UNIQUE INDEX IF NOT EXISTS checkout_stay_once ON public.checkout_settlements (stay_id);
CREATE UNIQUE INDEX IF NOT EXISTS checkout_payment_approval_once ON public.checkout_settlements (payment_approval_id);
ALTER TABLE public.approval_requests DROP CONSTRAINT IF EXISTS approval_requests_kind_check;
ALTER TABLE public.approval_requests ADD CONSTRAINT approval_requests_kind_check CHECK (kind IN (
  'void', 'refund', 'discount', 'complimentary', 'cancellation', 'stock_adjustment', 'wastage', 'expense',
  'room_block', 'free_entry', 'price_override', 'late_checkout', 'other',
  'manual_journal', 'period_reopen', 'checkout_with_balance', 'checkout_payment', 'supplier_invoice', 'petty_cash'));

ALTER TABLE public.guests ADD COLUMN IF NOT EXISTS folio_started_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS folio_stay_id UUID;
UPDATE public.guests SET folio_started_at = least(coalesce(check_in, created_at, now()), now()),
  folio_stay_id = coalesce(folio_stay_id, gen_random_uuid())
  WHERE status = 'Checked In' AND folio_stay_id IS NULL;

CREATE OR REPLACE FUNCTION public.guard_guest_folio_start() RETURNS trigger
LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    NEW.folio_started_at := OLD.folio_started_at;
    NEW.folio_stay_id := OLD.folio_stay_id;
    IF NEW.status = 'Checked In' AND OLD.status IS DISTINCT FROM 'Checked In' THEN
      NEW.folio_started_at := now();
      NEW.folio_stay_id := gen_random_uuid();
    END IF;
  ELSIF NEW.status = 'Checked In' THEN
    NEW.folio_started_at := least(coalesce(NEW.check_in, now()), now());
    NEW.folio_stay_id := gen_random_uuid();
  ELSE
    NEW.folio_started_at := NULL;
    NEW.folio_stay_id := NULL;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.guard_guest_folio_start() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS guard_guest_folio_start ON public.guests;
CREATE TRIGGER guard_guest_folio_start BEFORE INSERT OR UPDATE ON public.guests
  FOR EACH ROW EXECUTE FUNCTION public.guard_guest_folio_start();

CREATE OR REPLACE FUNCTION public.checkout_folio(p_room BIGINT) RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  room_row public.rooms%ROWTYPE;
  guest_row public.guests%ROWTYPE;
  reservation_row public.reservations%ROWTYPE;
  stay UUID; arrived TIMESTAMPTZ; nights INTEGER; deposit NUMERIC; deposit_payment UUID; charges JSONB; extras NUMERIC;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO room_row FROM public.rooms WHERE id = p_room;
  SELECT * INTO guest_row FROM public.guests
   WHERE room = p_room::TEXT AND status = 'Checked In' ORDER BY created_at DESC, id LIMIT 1;
  SELECT * INTO reservation_row FROM public.reservations
   WHERE room_id = p_room AND status = 'Checked In' ORDER BY check_in_date DESC, id LIMIT 1;
  stay := coalesce(guest_row.folio_stay_id, reservation_row.id);
  arrived := coalesce(guest_row.folio_started_at, reservation_row.check_in_date);
  IF room_row.id IS NULL OR stay IS NULL OR arrived IS NULL THEN
    RAISE EXCEPTION 'There is no active stay in this room' USING ERRCODE = '22023';
  END IF;
  nights := greatest(1, ceil(extract(epoch FROM (now() - arrived)) / 86400)::INTEGER);

  SELECT p.amount, p.id INTO deposit, deposit_payment
    FROM public.checkin_records c
    LEFT JOIN public.payments p ON p.source_table = 'checkin_records' AND p.source_id = c.id::TEXT
   WHERE c.room_id = p_room AND p.id IS NOT NULL AND NOT EXISTS (
     SELECT 1 FROM public.checkout_settlements s WHERE s.deposit_payment_id = p.id
        OR (s.stay_id IS NULL AND s.room_id = p_room AND s.deposit_paid > 0 AND s.created_at >= c.created_at)
   )
     AND (guest_row.id IS NULL OR c.created_at <= greatest(guest_row.created_at, guest_row.folio_started_at) + interval '10 minutes') AND (
     (c.reservation_id = reservation_row.id AND c.created_at >= reservation_row.created_at)
     OR (guest_row.id IS NOT NULL AND c.guest_name = guest_row.name AND c.created_at >= greatest(guest_row.created_at, guest_row.folio_started_at) - interval '10 minutes')
   )
   ORDER BY c.created_at DESC LIMIT 1;

  SELECT coalesce(jsonb_agg(line ORDER BY source, id), '[]'::JSONB), coalesce(sum(amount), 0)
    INTO charges, extras
  FROM (
    SELECT 'restaurant' AS source, o.id::TEXT AS id, o.total_amount AS amount,
           jsonb_build_object('source','restaurant','source_id',o.id,'description','Room service','amount',o.total_amount) AS line
      FROM public.restaurant_orders o
     WHERE o.order_type = 'room-service' AND o.room_number = room_row.room_number
       AND o.payment_status IS DISTINCT FROM 'paid' AND o.status <> 'cancelled'
       AND o.created_at >= arrived AND o.total_amount > 0
    UNION ALL
    SELECT 'service', r.id::TEXT, s.price,
           jsonb_build_object('source','service','source_id',r.id,'description',r.service_name,'amount',s.price)
      FROM public.service_requests r JOIN public.services s ON s.id = r.service_id
     WHERE r.status = 'Completed' AND regexp_replace(lower(btrim(r.room)), '^room[[:space:]]*', '') IN (p_room::TEXT, room_row.room_number::TEXT)
       AND coalesce(r.created_at, r.requested_at) >= arrived AND s.price > 0
  ) billable;

  RETURN jsonb_build_object('stay_id', stay, 'guest_id', guest_row.id, 'reservation_id', reservation_row.id,
    'guest_name', coalesce(guest_row.name, reservation_row.guest_name), 'room_number', room_row.room_number,
    'check_in_date', arrived, 'check_out_date', now(), 'nights', nights, 'room_rate', room_row.price,
    'room_total', round(nights * room_row.price, 2), 'extras', charges, 'extras_total', extras,
    'deposit_paid', coalesce(deposit, 0), 'deposit_payment_id', deposit_payment, 'can_confirm_payment', public.app_is_finance());
END $$;

CREATE OR REPLACE FUNCTION public.checkout_settlement_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.app_is_active_staff() OR NEW.stay_id IS NULL THEN
    RAISE EXCEPTION 'Use the authorized checkout operation' USING ERRCODE = '42501';
  END IF;
  NEW.settled_by := auth.uid();
  NEW.created_at := now();
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.settle_checkout(
  p_room BIGINT, p_stay UUID, p_late_fee NUMERIC DEFAULT 0, p_extras JSONB DEFAULT '[]'::JSONB,
  p_payment NUMERIC DEFAULT 0, p_method TEXT DEFAULT NULL, p_reference TEXT DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  folio JSONB; settlement public.checkout_settlements%ROWTYPE; stay_guest UUID; stay_reservation UUID;
  line_total NUMERIC; total NUMERIC; balance_due NUMERIC; method TEXT; payment_subject TEXT;
  payment_approval UUID; balance_approval UUID; prior_housekeeping TEXT;
BEGIN
  IF NOT public.app_is_active_staff() THEN
    RAISE EXCEPTION 'An active staff account is required' USING ERRCODE = '42501';
  END IF;
  SELECT housekeeping_status INTO prior_housekeeping FROM public.rooms WHERE id = p_room FOR UPDATE;
  SELECT * INTO settlement FROM public.checkout_settlements WHERE stay_id = p_stay AND room_id = p_room;
  IF FOUND THEN RETURN to_jsonb(settlement); END IF;
  folio := public.checkout_folio(p_room);
  IF (folio->>'stay_id')::UUID IS DISTINCT FROM p_stay THEN
    RAISE EXCEPTION 'The stay changed. Reopen the checkout folio.' USING ERRCODE = '22023';
  END IF;
  stay_guest := (folio->>'guest_id')::UUID;
  stay_reservation := (folio->>'reservation_id')::UUID;
  IF p_late_fee IS NULL OR p_late_fee NOT BETWEEN 0 AND 99999999.99
    OR p_payment IS NULL OR p_payment NOT BETWEEN 0 AND 99999999.99
    OR p_extras IS NULL OR jsonb_typeof(p_extras) <> 'array' THEN
    RAISE EXCEPTION 'Check the payment and additional charges' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_extras) e
    WHERE coalesce(e->>'description', '') = '' OR char_length(e->>'description') > 250
       OR jsonb_typeof(e->'amount') IS DISTINCT FROM 'number' OR (e->>'amount')::NUMERIC NOT BETWEEN 0.01 AND 99999999.99
       OR round((e->>'amount')::NUMERIC, 2) <> (e->>'amount')::NUMERIC) THEN
    RAISE EXCEPTION 'Each additional charge needs a description and a positive amount' USING ERRCODE = '22023';
  END IF;
  p_late_fee := round(p_late_fee, 2);
  p_payment := round(p_payment, 2);
  SELECT (folio->>'extras_total')::NUMERIC + coalesce(sum((e->>'amount')::NUMERIC), 0)
    INTO line_total FROM jsonb_array_elements(p_extras) e;
  total := (folio->>'room_total')::NUMERIC + line_total + p_late_fee;
  balance_due := total - (folio->>'deposit_paid')::NUMERIC - p_payment;
  IF p_payment > greatest(total - (folio->>'deposit_paid')::NUMERIC, 0) THEN
    RAISE EXCEPTION 'Payment exceeds the outstanding balance' USING ERRCODE = '22023';
  END IF;

  IF p_payment > 0 THEN
    method := CASE lower(btrim(p_method)) WHEN 'cash' THEN 'cash' WHEN 'mobile money' THEN 'mobile_money'
      WHEN 'card' THEN 'card' WHEN 'bank transfer' THEN 'bank' END;
    p_reference := nullif(btrim(p_reference), '');
    IF method IS NULL OR (method <> 'cash' AND p_reference IS NULL) OR char_length(p_reference) > 100 THEN
      RAISE EXCEPTION 'Select a payment method and enter the provider reference for noncash payments' USING ERRCODE = '22023';
    END IF;
    payment_subject := 'checkout_payment:' || method || ':' || coalesce(p_reference, '');
    IF NOT public.app_is_finance() THEN
      SELECT id INTO payment_approval FROM public.approval_requests
       WHERE kind = 'checkout_payment' AND subject_table = payment_subject AND subject_id = p_stay::TEXT
         AND amount = p_payment AND status = 'approved' AND decided_by IS DISTINCT FROM requested_by AND decided_by IS NOT NULL
       ORDER BY decided_at DESC LIMIT 1;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Checkout payment requires manager confirmation' USING ERRCODE = '42501', DETAIL = 'checkout_payment';
      END IF;
    END IF;
  END IF;
  IF balance_due > 0 THEN
    SELECT id INTO balance_approval FROM public.approval_requests
     WHERE kind = 'checkout_with_balance' AND subject_table = 'checkout_stays' AND subject_id = p_stay::TEXT
       AND amount = balance_due AND status = 'approved' AND decided_by IS DISTINCT FROM requested_by AND decided_by IS NOT NULL
     ORDER BY decided_at DESC LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'The outstanding balance requires manager approval' USING ERRCODE = '42501', DETAIL = 'checkout_with_balance';
    END IF;
  END IF;

  INSERT INTO public.checkout_settlements (room_id, stay_id, reservation_id, guest_id, guest_name, check_in_date, check_out_date, nights, room_rate,
    room_total, late_checkout_fee, extras, extras_total, deposit_paid, payment_received, payment_method,
    total_due, balance, approval_id, payment_approval_id, payment_reference, deposit_payment_id)
  VALUES (p_room, p_stay, stay_reservation, stay_guest, folio->>'guest_name', (folio->>'check_in_date')::TIMESTAMPTZ, now(),
    (folio->>'nights')::INTEGER, (folio->>'room_rate')::NUMERIC, (folio->>'room_total')::NUMERIC, p_late_fee,
    (folio->'extras') || (SELECT coalesce(jsonb_agg(jsonb_build_object('description', e->>'description',
      'amount', (e->>'amount')::NUMERIC, 'source', 'manual')), '[]'::JSONB) FROM jsonb_array_elements(p_extras) e),
    line_total, (folio->>'deposit_paid')::NUMERIC, p_payment, method, total, balance_due, balance_approval, payment_approval, p_reference, (folio->>'deposit_payment_id')::UUID)
  RETURNING * INTO settlement;

  UPDATE public.restaurant_orders SET payment_status = 'paid', payment_method = 'Room folio', updated_at = now()
    WHERE id IN (SELECT (e->>'source_id')::UUID FROM jsonb_array_elements(folio->'extras') e WHERE e->>'source' = 'restaurant');
  UPDATE public.rooms SET status = 'Available', guest = NULL, housekeeping_status = 'Dirty', updated_at = now() WHERE id = p_room;
  INSERT INTO public.housekeeping_log (room_id, from_status, to_status, note, changed_by)
    VALUES (p_room, prior_housekeeping, 'Dirty', 'Guest checked out', auth.uid());
  UPDATE public.reservations SET status = 'Checked Out', updated_at = now() WHERE id = stay_reservation;
  UPDATE public.guests SET status = 'Checked Out', check_out = now(), updated_at = now() WHERE id = stay_guest;

  RETURN to_jsonb(settlement);
END $$;

CREATE OR REPLACE FUNCTION public.checkout_gate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE stay UUID; room_key BIGINT;
BEGIN
  IF TG_TABLE_NAME = 'rooms' THEN
    IF OLD.status IS DISTINCT FROM 'Occupied' OR NEW.status = 'Occupied' THEN RETURN NEW; END IF;
    room_key := OLD.id;
    SELECT g.folio_stay_id INTO stay FROM public.guests g WHERE g.room = room_key::TEXT AND g.status = 'Checked In'
      ORDER BY created_at DESC, id LIMIT 1;
    IF stay IS NULL THEN
      SELECT r.id INTO stay FROM public.reservations r WHERE r.room_id = room_key AND r.status = 'Checked In'
        ORDER BY check_in_date DESC, id LIMIT 1;
    END IF;
  ELSIF TG_TABLE_NAME = 'reservations' THEN
    IF OLD.status IS DISTINCT FROM 'Checked In' OR NEW.status = 'Checked In' THEN RETURN NEW; END IF;
    room_key := OLD.room_id;
    SELECT g.folio_stay_id INTO stay FROM public.guests g WHERE g.room = room_key::TEXT AND g.status = 'Checked In'
      ORDER BY created_at DESC, id LIMIT 1;
    stay := coalesce(stay, OLD.id);
  ELSE
    IF OLD.status IS DISTINCT FROM 'Checked In' OR NEW.status = 'Checked In' OR OLD.room !~ '^[0-9]+$' THEN RETURN NEW; END IF;
    room_key := OLD.room::BIGINT;
    stay := OLD.folio_stay_id;
  END IF;
  IF stay IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.checkout_settlements s WHERE s.stay_id = stay AND s.room_id = room_key) THEN
    RAISE EXCEPTION 'Use the checkout folio to settle the current stay first' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
-- Keep established front-desk guest writes available only to active staff.
-- The earlier anonymous cleanup removed PUBLIC-scoped guest write policies.
GRANT SELECT, INSERT, UPDATE, DELETE ON public.guests TO authenticated;
DROP POLICY IF EXISTS hms_guest_insert ON public.guests;
CREATE POLICY hms_guest_insert ON public.guests FOR INSERT TO authenticated
  WITH CHECK (public.app_is_active_staff());
DROP POLICY IF EXISTS hms_guest_update ON public.guests;
CREATE POLICY hms_guest_update ON public.guests FOR UPDATE TO authenticated
  USING (public.app_is_active_staff()) WITH CHECK (public.app_is_active_staff());
DROP POLICY IF EXISTS hms_guest_delete ON public.guests;
CREATE POLICY hms_guest_delete ON public.guests FOR DELETE TO authenticated
  USING (public.app_is_manager() AND status IS DISTINCT FROM 'Checked In');

DROP TRIGGER IF EXISTS guests_checkout_gate ON public.guests;
CREATE TRIGGER guests_checkout_gate BEFORE UPDATE OF status ON public.guests FOR EACH ROW EXECUTE FUNCTION public.checkout_gate();

REVOKE INSERT, UPDATE, DELETE ON public.checkout_settlements FROM PUBLIC, anon, authenticated;
DROP FUNCTION IF EXISTS public.room_is_settled(BIGINT);
REVOKE ALL ON FUNCTION public.checkout_folio(BIGINT), public.settle_checkout(BIGINT, UUID, NUMERIC, JSONB, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.checkout_folio(BIGINT), public.settle_checkout(BIGINT, UUID, NUMERIC, JSONB, NUMERIC, TEXT, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.checkout_settlement_post() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  m TEXT := public.normalize_method(NEW.payment_method); lines JSONB := '[]'::jsonb; rev NUMERIC;
  ex NUMERIC := COALESCE(NEW.extras_total, 0); refund NUMERIC := 0;
BEGIN
  IF m = 'room_charge' THEN m := 'cash'; END IF;
  rev := COALESCE(NEW.room_total, 0) + COALESCE(NEW.late_checkout_fee, 0);
  IF COALESCE(NEW.payment_received, 0) > 0 THEN
    -- recorded as a payment so the day's cash-up and reconciliation see it; the journal below posts it
    INSERT INTO public.payments (department, method, amount, reference, payer, source_table, source_id, received_by, post_ledger, business_date)
    VALUES ('rooms', m, NEW.payment_received, NEW.payment_reference, NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, COALESCE(NEW.settled_by, auth.uid()), false, current_date);
    lines := lines || jsonb_build_array(jsonb_build_object('code', public.method_account(m), 'debit', NEW.payment_received));
  END IF;
  IF COALESCE(NEW.deposit_paid, 0) > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '2200', 'debit', NEW.deposit_paid)); END IF;
  IF NEW.balance > 0.009 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '1100', 'debit', NEW.balance)); END IF;
  IF rev > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4000', 'credit', rev)); END IF;
  IF ex > 0 THEN lines := lines || jsonb_build_array(jsonb_build_object('code', '4400', 'credit', ex)); END IF;
  IF NEW.balance < -0.009 THEN
    refund := -NEW.balance;   -- deposit larger than the bill: the excess goes back to the guest
    lines := lines || jsonb_build_array(jsonb_build_object('code', '1000', 'credit', refund));
  END IF;
  IF jsonb_array_length(lines) >= 2 THEN
    PERFORM public.gl_post(COALESCE(NEW.check_out_date::DATE, current_date), 'Check-out settlement: ' || NEW.guest_name, 'checkout_settlements', NEW.id::TEXT, lines);
  END IF;
  RETURN NEW;
END $$;

COMMIT;

-- ---------------------------------------------------------------------- migrations/20261114_sms_security.sql
BEGIN;

CREATE TABLE IF NOT EXISTS public.lifecycle_sms_events (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source TEXT NOT NULL CHECK (source IN ('reservation', 'guest')),
  source_id UUID NOT NULL,
  event TEXT NOT NULL,
  actor_id UUID NOT NULL,
  phone TEXT NOT NULL,
  template_data JSONB NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
  claimed_at TIMESTAMPTZ
);

ALTER TABLE public.lifecycle_sms_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.lifecycle_sms_events FROM PUBLIC, anon, authenticated;
CREATE INDEX IF NOT EXISTS lifecycle_sms_events_lookup
  ON public.lifecycle_sms_events (source, source_id, event, id DESC);

CREATE OR REPLACE FUNCTION public.record_lifecycle_sms()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  event_name TEXT;
  actor UUID := auth.uid();
  recipient TEXT;
  message_data JSONB;
  source_name TEXT;
  room_number TEXT;
BEGIN
  IF actor IS NULL OR NOT public.app_notification_scope(
    'manage_reservations', ARRAY['frontdesk']
  ) THEN
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'reservations' THEN
    source_name := 'reservation';
    IF TG_OP = 'INSERT' THEN
      event_name := CASE NEW.status
        WHEN 'Reserved' THEN 'reservation_created'
        WHEN 'Confirmed' THEN 'reservation_created'
        WHEN 'Checked In' THEN 'checked_in'
      END;
    ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
      event_name := CASE
        WHEN OLD.status IN ('Reserved', 'Confirmed') AND NEW.status = 'Checked In' THEN 'checked_in'
        WHEN OLD.status = 'Checked In' AND NEW.status = 'Checked Out' THEN 'checked_out'
        WHEN OLD.status IN ('Reserved', 'Confirmed') AND NEW.status = 'Cancelled' THEN 'reservation_cancelled'
        WHEN OLD.status IN ('Reserved', 'Confirmed') AND NEW.status = 'No-Show' THEN 'no_show'
      END;
    ELSIF NEW.status IN ('Reserved', 'Confirmed', 'Checked In')
      AND (NEW.room_number, NEW.check_in_date, NEW.check_out_date, NEW.room_price)
        IS DISTINCT FROM (OLD.room_number, OLD.check_in_date, OLD.check_out_date, OLD.room_price)
    THEN
      event_name := 'reservation_updated';
    END IF;

    recipient := NEW.guest_phone;
    message_data := jsonb_build_object(
      'guestName', NEW.guest_name, 'roomNumber', NEW.room_number,
      'checkInDate', NEW.check_in_date, 'checkOutDate', NEW.check_out_date,
      'roomRate', NEW.room_price, 'fee', NEW.cancellation_fee
    );
  ELSE
    source_name := 'guest';
    IF TG_OP = 'INSERT' THEN
      IF NEW.status = 'Checked In' THEN
        event_name := 'checked_in';
      END IF;
    ELSIF OLD.status = 'Checked In' AND NEW.status = 'Checked Out' THEN
      event_name := 'checked_out';
    END IF;

    recipient := NEW.phone;
    SELECT room.room_number::text INTO room_number
      FROM public.rooms AS room WHERE room.id::text = NEW.room LIMIT 1;
    message_data := jsonb_build_object(
      'guestName', NEW.name, 'roomNumber', coalesce(room_number, NEW.room),
      'checkInDate', NEW.check_in, 'checkOutDate', NEW.check_out
    );
  END IF;

  IF event_name IS NOT NULL AND nullif(btrim(recipient), '') IS NOT NULL THEN
    INSERT INTO public.lifecycle_sms_events (source, source_id, event, actor_id, phone, template_data)
    VALUES (source_name, NEW.id, event_name, actor, recipient, message_data);
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS record_reservation_lifecycle_sms ON public.reservations;
CREATE TRIGGER record_reservation_lifecycle_sms
  AFTER INSERT OR UPDATE ON public.reservations
  FOR EACH ROW EXECUTE FUNCTION public.record_lifecycle_sms();

DROP TRIGGER IF EXISTS record_guest_lifecycle_sms ON public.guests;
CREATE TRIGGER record_guest_lifecycle_sms
  AFTER INSERT OR UPDATE ON public.guests
  FOR EACH ROW EXECUTE FUNCTION public.record_lifecycle_sms();

CREATE OR REPLACE FUNCTION public.claim_lifecycle_sms(
  requested_source TEXT, requested_id UUID, requested_event TEXT, requesting_user UUID
)
RETURNS TABLE (phone TEXT, template_data JSONB)
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  UPDATE public.lifecycle_sms_events AS pending
  SET claimed_at = clock_timestamp()
  WHERE pending.id = (
    SELECT latest.id
    FROM public.lifecycle_sms_events AS latest
    WHERE latest.source = requested_source AND latest.source_id = requested_id
      AND latest.event = requested_event
    ORDER BY latest.id DESC
    LIMIT 1
  )
    AND pending.actor_id = requesting_user
    AND pending.claimed_at IS NULL
    AND pending.created_at >= now() - interval '12 hours'
  RETURNING pending.phone, pending.template_data;
$$;

REVOKE ALL ON FUNCTION public.record_lifecycle_sms(), public.claim_lifecycle_sms(TEXT, UUID, TEXT, UUID)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_lifecycle_sms(TEXT, UUID, TEXT, UUID) TO service_role;

COMMIT;

-- ---------------------------------------------------------------------- migrations/20261116_booking_and_schedule_forms.sql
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

-- ---------------------------------------------------------------------- migrations/20261117_supermarket_and_inventory_requests.sql
-- POS sales, stock movements and payment posting commit together.
ALTER TABLE public.payments DROP CONSTRAINT IF EXISTS payments_department_check;
ALTER TABLE public.payments ADD CONSTRAINT payments_department_check
  CHECK (department IN ('rooms', 'restaurant', 'bar', 'pool', 'services', 'deposit', 'supermarket'));

CREATE OR REPLACE FUNCTION public.app_staff_department()
RETURNS TEXT LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT lower(btrim(department)) FROM public.user_profiles
  WHERE user_id = auth.uid() AND public.app_is_active_staff();
$$;
REVOKE ALL ON FUNCTION public.app_staff_department() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.app_staff_department() TO authenticated;

CREATE OR REPLACE FUNCTION public.checkout_supermarket(
  p_sale_id UUID, p_method TEXT, p_items JSONB
) RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  sale public.supermarket_sales%ROWTYPE;
  item public.inventory_items%ROWTYPE;
  line RECORD;
  total NUMERIC := 0;
  receipt TEXT;
BEGIN
  IF NOT public.app_is_active_staff()
     OR NOT coalesce(public.app_is_manager() OR public.app_staff_department() = 'supermarket', false) THEN
    RAISE EXCEPTION 'Supermarket checkout requires authorized staff' USING ERRCODE = '42501';
  END IF;
  IF p_sale_id IS NULL OR p_method IS NULL OR p_method NOT IN ('cash', 'card')
     OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Select a cash or card payment and enter the items sold' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Add between 1 and 100 items' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_sale_id::TEXT, 0));
  SELECT * INTO sale FROM public.supermarket_sales WHERE id = p_sale_id;
  IF FOUND THEN
    IF sale.created_by IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'This checkout reference belongs to another cashier' USING ERRCODE = '42501';
    END IF;
    RETURN to_jsonb(sale) || jsonb_build_object('items', (
      SELECT jsonb_agg(to_jsonb(i) ORDER BY i.item_name, i.id)
      FROM public.supermarket_sale_items i WHERE i.sale_id = sale.id
    ));
  END IF;

  receipt := 'RCP-' || upper(replace(p_sale_id::TEXT, '-', ''));
  INSERT INTO public.supermarket_sales (id, receipt_number, total_amount, payment_method, created_by)
  VALUES (p_sale_id, receipt, 0, p_method, auth.uid());

  FOR line IN SELECT x.item_id, sum(x.quantity) AS quantity, min(x.unit_price) AS unit_price,
      count(*) AS matches
    FROM jsonb_to_recordset(p_items) AS x(item_id UUID, quantity INTEGER, unit_price NUMERIC)
    GROUP BY x.item_id ORDER BY x.item_id
  LOOP
    IF line.item_id IS NULL OR line.quantity IS NULL OR line.quantity NOT BETWEEN 1 AND 100000
       OR line.matches <> 1 THEN
      RAISE EXCEPTION 'Enter a positive quantity for each distinct item' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO item FROM public.inventory_items WHERE id = line.item_id AND is_for_sale FOR UPDATE;
    IF NOT FOUND OR item.selling_price IS NULL OR item.selling_price < 0
       OR item.selling_price IS DISTINCT FROM line.unit_price THEN
      RAISE EXCEPTION 'An item or price changed. Refresh stock and rebuild the cart.' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.supermarket_sale_items (sale_id, item_id, item_name, quantity, unit_price, total_price)
    VALUES (p_sale_id, item.id, item.name, line.quantity, item.selling_price, line.quantity * item.selling_price);
    INSERT INTO public.inventory_transactions (item_id, transaction_type, quantity, reference_number, notes, department_name)
    VALUES (item.id, 'sale', line.quantity, receipt, 'POS sale', 'Supermarket');
    total := total + line.quantity * item.selling_price;
  END LOOP;

  UPDATE public.supermarket_sales SET total_amount = total WHERE id = p_sale_id RETURNING * INTO sale;
  IF total > 0 THEN
    INSERT INTO public.payments (department, method, amount, source_table, source_id, notes)
    VALUES ('supermarket', p_method, total, 'supermarket_sales', sale.id::TEXT, receipt);
  END IF;
  RETURN to_jsonb(sale) || jsonb_build_object('items', (
    SELECT jsonb_agg(to_jsonb(i) ORDER BY i.item_name, i.id)
    FROM public.supermarket_sale_items i WHERE i.sale_id = sale.id
  ));
END $$;

REVOKE ALL ON FUNCTION public.checkout_supermarket(UUID, TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.checkout_supermarket(UUID, TEXT, JSONB) TO authenticated;
REVOKE INSERT ON public.supermarket_sales, public.supermarket_sale_items FROM PUBLIC, anon, authenticated;

-- Resolve request identity from the staff profile and save the header and lines together.
CREATE OR REPLACE FUNCTION public.submit_housekeeping_inventory_request(p_items JSONB, p_notes TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  request_id UUID;
  requester TEXT;
  line RECORD;
BEGIN
  IF NOT public.app_is_active_staff()
     OR NOT coalesce(public.app_is_manager() OR public.app_staff_department() = 'housekeeping', false) THEN
    RAISE EXCEPTION 'This inventory request is for Housekeeping staff' USING ERRCODE = '42501';
  END IF;
  IF jsonb_typeof(p_items) IS DISTINCT FROM 'array' OR char_length(p_notes) > 2000 THEN
    RAISE EXCEPTION 'Check the requested items and notes' USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Add between 1 and 100 items' USING ERRCODE = '22023';
  END IF;
  SELECT coalesce(nullif(btrim(full_name), ''), 'Housekeeping staff') INTO requester
  FROM public.user_profiles WHERE user_id = auth.uid();
  INSERT INTO public.inventory_requests (requested_by, requester_name, department, notes)
  VALUES (auth.uid(), requester, 'Housekeeping', nullif(btrim(p_notes), ''))
  RETURNING id INTO request_id;
  FOR line IN SELECT x.item_id, sum(x.quantity) AS quantity, count(*) AS matches
    FROM jsonb_to_recordset(p_items) AS x(item_id UUID, quantity NUMERIC)
    GROUP BY x.item_id
  LOOP
    IF line.item_id IS NULL OR line.quantity IS NULL OR line.quantity NOT BETWEEN 0.01 AND 100000
       OR line.quantity <> round(line.quantity, 2) OR line.matches <> 1 THEN
      RAISE EXCEPTION 'Enter a valid quantity for each distinct item' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.inventory_request_items (request_id, item_id, item_name, quantity_requested, unit_of_measure)
    SELECT request_id, i.id, i.name, line.quantity, i.unit_of_measure
    FROM public.inventory_items i WHERE i.id = line.item_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'An inventory item was not found' USING ERRCODE = '22023'; END IF;
  END LOOP;
  RETURN request_id;
END $$;

REVOKE ALL ON FUNCTION public.submit_housekeeping_inventory_request(JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_housekeeping_inventory_request(JSONB, TEXT) TO authenticated;
REVOKE INSERT ON public.inventory_requests, public.inventory_request_items FROM PUBLIC, anon, authenticated;

DROP POLICY IF EXISTS "Users can view their own department requests" ON public.inventory_requests;
DROP POLICY IF EXISTS "Users can create requests for their department" ON public.inventory_requests;
DROP POLICY IF EXISTS "Admins and managers can update requests" ON public.inventory_requests;
CREATE POLICY "Users can view their own department requests" ON public.inventory_requests FOR SELECT TO authenticated
  USING (public.app_is_active_staff() AND (
    requested_by = auth.uid() OR public.app_is_manager() OR lower(btrim(department)) = public.app_staff_department()
  ));
CREATE POLICY "Admins and managers can update requests" ON public.inventory_requests FOR UPDATE TO authenticated
  USING (public.app_is_active_staff() AND public.app_is_manager())
  WITH CHECK (public.app_is_active_staff() AND public.app_is_manager());

DROP POLICY IF EXISTS "Users can view request items they have access to" ON public.inventory_request_items;
DROP POLICY IF EXISTS "Users can insert request items for their requests" ON public.inventory_request_items;
DROP POLICY IF EXISTS "Admins and managers can update request items" ON public.inventory_request_items;
CREATE POLICY "Users can view request items they have access to" ON public.inventory_request_items FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.inventory_requests r WHERE r.id = request_id));
CREATE POLICY "Admins and managers can update request items" ON public.inventory_request_items FOR UPDATE TO authenticated
  USING (public.app_is_active_staff() AND public.app_is_manager())
  WITH CHECK (public.app_is_active_staff() AND public.app_is_manager());

NOTIFY pgrst, 'reload schema';
