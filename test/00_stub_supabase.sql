-- ใช้เฉพาะทดสอบในเครื่อง (Postgres ธรรมดา) เพื่อจำลองส่วนของ Supabase ที่ SQL ของเราเรียกใช้ -- ห้ามรันบน Supabase จริง
do $$ begin if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if; if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if; end $$;
create schema extensions;
create schema auth;
create table auth.users (
  id uuid primary key default gen_random_uuid(),
  email text unique,
  encrypted_password text,
  instance_id uuid, aud text, role text, email_confirmed_at timestamptz, raw_app_meta_data jsonb default '{}'::jsonb,
  confirmation_token text, recovery_token text, email_change_token_new text, email_change text,
  raw_user_meta_data jsonb default '{}'::jsonb,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
create table auth.sessions (id uuid primary key default gen_random_uuid(), user_id uuid references auth.users(id) on delete cascade);
create or replace function auth.uid() returns uuid language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''), (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'))::uuid
$$;
grant usage on schema public, auth to anon, authenticated;
grant usage on schema extensions to anon, authenticated;
-- Supabase ให้ anon/authenticated เรียกฟังก์ชันใน public ได้เป็นค่าเริ่มต้น (จำลองไว้เพื่อให้ทดสอบ lockdown ตรงของจริง)
alter default privileges in schema public grant execute on functions to anon, authenticated;
