-- Sales Force on Supabase -- 01: ตารางหลัก (ระยะที่ 1: ผู้ใช้ / ทีม / ตั้งค่าเมนู / audit log)
-- รันใน Supabase Dashboard > SQL Editor ตามลำดับไฟล์ 01 -> 02 -> 03 -> 04 -> 90 -> 99
-- หลักการ: ทุกตารางเปิด Row Level Security และ "ไม่มี policy ให้ผู้ใช้เข้าถึงตรงๆ"
--          หน้าเว็บเรียกได้เฉพาะฟังก์ชัน api_* (security definer) ซึ่งตรวจสิทธิ์ภายในฟังก์ชันเอง

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.teams (
  id        text primary key,
  name      text not null unique,
  division  text not null default 'TS',         -- ค่าที่เลือกได้อยู่ใน master_items (ระยะที่ 9)
  product   text not null default 'Group EB',
  active    boolean not null default true,
  ord       int not null default 0
);
create unique index if not exists teams_name_norm on public.teams (upper(regexp_replace(name, '\s', '', 'g')));

create table if not exists public.profiles (
  id           uuid primary key,   -- = auth.users.id (ลบตามกันด้วยทริกเกอร์ใน 02 ไม่ใช้ foreign key เพราะบัญชีที่ลบแล้วแต่มีงานต้องเก็บชื่อไว้)
  username     text not null,
  name         text not null,
  role         text not null default 'Sale Rep.',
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

-- ระยะที่ 8: ตำแหน่ง Admin / VP / AVP / M / AM / Sale Rep. + Type (AE/Sale) + สิทธิ์ดูรายทีมของ VP/AVP + ลบบัญชี (รันซ้ำได้)
-- Admin = ดูแลระบบ เห็นทุกทีม ไม่แก้ Budget / VP, AVP = เฉพาะทีมที่ Admin ให้สิทธิ์ (ตาราง team_access) / M = ทีมตัวเอง / AM, Sale Rep. = งานตัวเอง
alter table public.profiles add column if not exists sales_type text;
alter table public.profiles add column if not exists deleted_at timestamptz;   -- บัญชีที่ลบแล้วแต่มีดีล/ยอดเดิมอ้างอิง (เก็บแค่ชื่อ เข้าระบบไม่ได้)
alter table public.profiles alter column role set default 'Sale Rep.';
alter table public.profiles drop constraint if exists profiles_id_fkey;
alter table public.profiles drop constraint if exists profiles_sales_type_check;
-- ค่า Type ที่เลือกได้อยู่ใน master_items (ระยะที่ 9)
-- ชื่อที่แสดงห้ามซ้ำเฉพาะบัญชีที่ยังอยู่
drop index if exists public.profiles_name_ci_uq;
create unique index if not exists profiles_name_live_uq on public.profiles (lower(name)) where deleted_at is null;

-- ทีมที่ VP / AVP แต่ละคนดูแล (Admin เป็นผู้ให้สิทธิ์; ไม่มีแถว = ไม่เห็นข้อมูลทีมใดเลย)
create table if not exists public.team_access (
  user_id  uuid not null references public.profiles(id) on delete cascade,
  team_id  text not null references public.teams(id) on delete cascade,
  primary key (user_id, team_id)
);
create index if not exists team_access_team_idx on public.team_access (team_id);

-- ย้ายตำแหน่งเดิม -> ใหม่: CEO -> VP, Senior Manager -> AVP, Manager -> M, Member -> Sale Rep.
-- (หยุดทริกเกอร์ประวัติก่อน เพราะเปลี่ยนแค่ชื่อตำแหน่ง ไม่ใช่การย้าย; 06_budget.sql สร้างทริกเกอร์กลับ)
drop trigger if exists profiles_hist on public.profiles;
alter table public.profiles drop constraint if exists profiles_role_check;
do $$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'teams' and column_name = 'sm_id') then
    execute 'insert into public.team_access(user_id, team_id) select sm_id, id from public.teams where sm_id is not null on conflict do nothing';
    alter table public.teams drop column sm_id;
  end if;
end $$;
update public.profiles set role = case role when 'CEO' then 'VP' when 'Senior Manager' then 'AVP' when 'Manager' then 'M' when 'Member' then 'Sale Rep.' end
  where role in ('CEO', 'Senior Manager', 'Manager', 'Member');
alter table public.profiles add constraint profiles_role_check check (role in ('Admin', 'VP', 'AVP', 'M', 'AM', 'Sale Rep.'));

-- ระยะที่ 9: รายการตัวเลือกที่ Admin เพิ่ม/ปิด/เรียงลำดับเองได้ (หน้า จัดการสิทธิ์ > ข้อมูลตัวเลือก)
-- kind: division = Division ของทีม / bgt_product = Product ของทีมและ Budget / p_product = Products ของ Prospect / type = Type ของผู้ใช้ / position = ตำแหน่ง
-- (บริษัทประกันอยู่ในตาราง insurers)
-- ตำแหน่ง: base = ระดับสิทธิ์ที่ใช้ตรวจจริง (VP / AVP / M / AM / Sale Rep.) -- แถวที่ name = base คือตำแหน่งหลักของระบบ ปิดหรือลบไม่ได้
create table if not exists public.master_items (
  kind    text not null check (kind in ('division', 'bgt_product', 'p_product', 'type', 'position')),
  name    text not null,
  base    text,
  active  boolean not null default true,
  ord     int not null default 0,
  primary key (kind, name),
  constraint master_items_base check ((kind = 'position') = (base is not null) and (base is null or base in ('VP', 'AVP', 'M', 'AM', 'Sale Rep.')))
);
create unique index if not exists master_items_norm on public.master_items (kind, upper(regexp_replace(name, '\s', '', 'g')));
alter table public.teams drop constraint if exists teams_division_check;
alter table public.teams drop constraint if exists teams_product_check;
-- ชื่อตำแหน่งที่ Admin ตั้งเพิ่ม (ว่าง = ใช้ชื่อเดียวกับ role) -- สิทธิ์ทั้งหมดยังตรวจจาก role เท่านั้น
alter table public.profiles add column if not exists pos_name text;
-- ระยะที่ 10: สิทธิ์ Export ข้อมูล ให้เป็นรายคนโดย Admin (เริ่มต้น = ไม่ได้ / Admin ได้เสมอ)
alter table public.profiles add column if not exists can_export boolean not null default false;
-- เวลาที่ผู้ใช้กด "ลืมรหัสผ่าน" จากหน้าเข้าสู่ระบบ (ระยะที่ 12) null = ไม่มีคำขอค้าง
alter table public.profiles add column if not exists reset_requested_at timestamptz;

-- ระยะที่ 7: audit แสดงข้อมูลก่อน/หลังแก้ไข
alter table public.audit_log add column if not exists before jsonb;
alter table public.audit_log add column if not exists after jsonb;

alter table public.teams     enable row level security;
alter table public.profiles  enable row level security;
alter table public.ui_config enable row level security;
alter table public.audit_log enable row level security;
alter table public.team_access enable row level security;
alter table public.master_items enable row level security;
-- ไม่สร้าง policy ใดๆ = ผู้ใช้ที่เข้าผ่าน API (anon/authenticated) อ่าน/เขียนตารางตรงๆ ไม่ได้เลย
revoke all on public.teams, public.profiles, public.ui_config, public.audit_log, public.team_access, public.master_items from anon, authenticated;
revoke all on sequence public.audit_log_id_seq from anon, authenticated;
