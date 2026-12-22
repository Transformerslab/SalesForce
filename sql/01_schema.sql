-- Sales Force on Supabase -- 01: ตารางหลัก (ระยะที่ 1: ผู้ใช้ / ทีม / ตั้งค่าเมนู / audit log)
-- รันใน Supabase Dashboard > SQL Editor ตามลำดับไฟล์ 01 -> 02 -> 03 -> 04 -> 90 -> 99
-- หลักการ: ทุกตารางเปิด Row Level Security และ "ไม่มี policy ให้ผู้ใช้เข้าถึงตรงๆ"
--          หน้าเว็บเรียกได้เฉพาะฟังก์ชัน api_* (security definer) ซึ่งตรวจสิทธิ์ภายในฟังก์ชันเอง

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.teams (
  id        text primary key,
  name      text not null unique,
  division  text not null default 'TS' check (division in ('TS','AC')),
  product   text not null default 'Group EB' check (product in ('Group EB','IL')),
  active    boolean not null default true,
  ord       int not null default 0
);
create unique index if not exists teams_name_norm on public.teams (upper(regexp_replace(name, '\s', '', 'g')));

create table if not exists public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  username     text not null,
  name         text not null,
  role         text not null default 'Member',
  team         text references public.teams(name) on update cascade on delete restrict,
  modules      text[] not null default '{}',
  active       boolean not null default false,
  pending      boolean not null default true,
  must_change  boolean not null default false,
  placeholder  boolean not null default false,
  created_at   timestamptz not null default now(),
  constraint profiles_modules_valid check (modules <@ array['budget','prospect','admin']::text[])
);
create unique index if not exists profiles_username_uq on public.profiles (username);
create unique index if not exists profiles_name_ci_uq on public.profiles (lower(name));

create table if not exists public.ui_config (
  key   text primary key,
  value jsonb not null
);

create table if not exists public.audit_log (
  id      bigserial primary key,
  at      timestamptz not null default now(),
  usr     text not null,
  action  text not null,
  target  text not null default '',
  result  text not null default '',
  detail  text not null default ''
);
create index if not exists audit_log_at_idx on public.audit_log (at desc);

-- ระยะที่ 7: บทบาท Admin / Senior Manager + ทีมขึ้นกับ Senior Manager + audit แสดงข้อมูลก่อน/หลังแก้ไข (รันซ้ำได้)
-- บทบาท: Admin (จัดการผู้ใช้ เห็นทุกทีม ไม่แก้ Budget) / CEO / Senior Manager (ดูแลหลายทีม) / Manager (1 ทีม) / Member (= Sales)
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check check (role in ('Admin', 'CEO', 'Senior Manager', 'Manager', 'Member'));
-- Senior Manager ผู้ดูแลทีม (1 SM ดูแลได้หลายทีม = หลาย Manager / 1 ทีมขึ้นกับ SM ได้ 1 คน จึงรวมยอดตามโครงสร้างได้โดยไม่นับซ้ำ)
alter table public.teams add column if not exists sm_id uuid references public.profiles(id) on delete set null;
alter table public.audit_log add column if not exists before jsonb;
alter table public.audit_log add column if not exists after jsonb;

alter table public.teams     enable row level security;
alter table public.profiles  enable row level security;
alter table public.ui_config enable row level security;
alter table public.audit_log enable row level security;
-- ไม่สร้าง policy ใดๆ = ผู้ใช้ที่เข้าผ่าน API (anon/authenticated) อ่าน/เขียนตารางตรงๆ ไม่ได้เลย
revoke all on public.teams, public.profiles, public.ui_config, public.audit_log from anon, authenticated;
revoke all on sequence public.audit_log_id_seq from anon, authenticated;
