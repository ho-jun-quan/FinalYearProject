-- Isolated minimal Supabase-owned surface for disposable replay tests only.
create role anon;
create role authenticated;
create role service_role;
create role supabase_auth_admin;
create schema auth;
grant usage on schema auth to anon,authenticated;
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claims',true),''),'{}')::jsonb; $$;
create function auth.uid() returns uuid language sql stable as $$ select (auth.jwt()->>'sub')::uuid; $$;
create table auth.users(id uuid primary key,email text,raw_user_meta_data jsonb not null default '{}',email_confirmed_at timestamptz default now(),updated_at timestamptz default now());
alter table auth.users add column raw_app_meta_data jsonb not null default '{}';
create table auth.sessions(id uuid primary key,user_id uuid references auth.users(id) on delete cascade);
