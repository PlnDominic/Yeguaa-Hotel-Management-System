-- Minimal mock Supabase schema for page_permissions.test.sql. Apply this, the role helpers from 20261022_authorization.sql
-- (app_role/app_is_admin/app_is_manager) and 20261121_page_permissions.sql, then run the test.
\set ON_ERROR_STOP 1
DO $$ BEGIN CREATE ROLE authenticated NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE SCHEMA auth;
CREATE TABLE auth.users (id uuid primary key, email text);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
GRANT USAGE ON SCHEMA auth TO authenticated;
CREATE TABLE public.user_profiles (user_id uuid primary key references auth.users(id), full_name text, role text default 'staff', department text, permissions text[]);
ALTER TABLE public.user_profiles ENABLE ROW LEVEL SECURITY;
CREATE TABLE public.rooms (id int primary key, status text);
CREATE TABLE public.tasks (id int primary key, title text);
CREATE TABLE public.recipes (id int primary key, name text);
ALTER TABLE public.rooms ENABLE ROW LEVEL SECURITY; ALTER TABLE public.tasks ENABLE ROW LEVEL SECURITY; ALTER TABLE public.recipes ENABLE ROW LEVEL SECURITY;
CREATE POLICY open_rooms ON public.rooms USING (true) WITH CHECK (true);
CREATE POLICY open_tasks ON public.tasks USING (true) WITH CHECK (true);
CREATE POLICY open_recipes ON public.recipes USING (true) WITH CHECK (true);
CREATE POLICY open_profiles ON public.user_profiles USING (true) WITH CHECK (true);
GRANT USAGE ON SCHEMA public TO authenticated;
