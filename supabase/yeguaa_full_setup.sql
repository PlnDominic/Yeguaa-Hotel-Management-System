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

