-- Isolated minimal Supabase-owned surface for disposable replay tests only.
create role anon;
create role authenticated;
create role service_role;
create role supabase_auth_admin;
create schema auth;
create table auth.users(id uuid primary key,email text,raw_user_meta_data jsonb not null default '{}');
create table auth.sessions(id uuid primary key,user_id uuid references auth.users(id) on delete cascade);
