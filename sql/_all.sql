-- ===== 01_schema.sql =====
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


-- ===== 02_core.sql =====
-- Sales Force on Supabase -- 02: ฟังก์ชันตัวช่วย + สมัครสมาชิก + me + เปลี่ยนรหัสผ่าน
-- รหัสข้อผิดพลาด (SQLSTATE) ที่หน้าเว็บแปลงเป็นสถานะ HTTP: PT400=400, PT401=401, PT403=403, PT404=404, PT405=403(ต้องเปลี่ยนรหัสผ่าน), PT409=409, PT429=429
-- ใช้รหัสขึ้นต้น PT เพราะ PostgREST (Supabase) ส่ง SQLSTATE PTxyz กลับเป็นสถานะ HTTP xyz ตรงๆ (รหัส P0xxx แบบเดิมถูกส่งเป็น HTTP 500)

create or replace function public._fail(p_code text, p_msg text, p_detail text default null)
returns void language plpgsql as $$
begin
  if p_detail is null then raise exception '%', p_msg using errcode = p_code;
  else raise exception '%', p_msg using errcode = p_code, detail = p_detail; end if;
end $$;

create or replace function public._now_th() returns text language sql stable as $$
  select to_char(now() at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS')
$$;

create or replace function public._log(p_user text, p_action text, p_target text, p_result text, p_detail text default '')
returns void language sql security definer set search_path = public, pg_temp as $$
  insert into public.audit_log(usr, action, target, result, detail) values (p_user, p_action, p_target, p_result, p_detail)
$$;
-- บันทึกการเปลี่ยนข้อมูลพร้อมข้อมูลก่อน/หลัง (ระยะที่ 7) -- before = null เมื่อสร้างใหม่, after = null เมื่อลบ
create or replace function public._log_change(p_user text, p_action text, p_target text, p_result text, p_detail text, p_before jsonb, p_after jsonb)
returns void language sql security definer set search_path = public, pg_temp as $$
  insert into public.audit_log(usr, action, target, result, detail, before, after) values (p_user, p_action, p_target, p_result, coalesce(p_detail, ''), p_before, p_after)
$$;

-- ผู้ใช้ปัจจุบัน (ต้อง login, อนุมัติแล้ว, เปิดใช้งาน; ถ้าถูกรีเซ็ตรหัสผ่านต้องเปลี่ยนก่อน ยกเว้น allow_must_change)
create or replace function public._me(allow_must_change boolean default false)
returns public.profiles language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare r public.profiles;
begin
  if auth.uid() is null then perform public._fail('PT401', 'กรุณาเข้าสู่ระบบ'); end if;
  select * into r from public.profiles where id = auth.uid();
  if not found then perform public._fail('PT401', 'กรุณาเข้าสู่ระบบ'); end if;
  if r.pending then perform public._fail('PT403', 'บัญชีของคุณรอผู้ดูแลระบบอนุมัติ — เมื่ออนุมัติแล้วจึงจะเข้าใช้งานได้'); end if;
  if not r.active then perform public._fail('PT403', 'บัญชีนี้ถูกปิดการใช้งาน'); end if;
  if r.must_change and not allow_must_change then perform public._fail('PT405', 'กรุณาเปลี่ยนรหัสผ่านก่อนใช้งาน'); end if;
  return r;
end $$;

create or replace function public._has(u public.profiles, m text) returns boolean language sql immutable as $$
  select m = any(u.modules)
$$;

-- Export ข้อมูลได้ไหม (ระยะที่ 10): Admin ได้เสมอ คนอื่นต้องให้ Admin ติ๊กให้
create or replace function public._can_export(u public.profiles) returns boolean language sql immutable as $$
  select u.role = 'Admin' or u.can_export
$$;

-- ---------- รายการตัวเลือก (ระยะที่ 9) ----------
-- ชื่อทั้งหมดของรายการหนึ่งตามลำดับ (p_active = เฉพาะที่เปิดใช้)
create or replace function public._m_names(p_kind text, p_active boolean default false) returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(name order by ord, name), '{}') from public.master_items where kind = p_kind and (active or not p_active)
$$;
-- เลือกค่านี้ได้ไหม: ต้องเปิดใช้อยู่ หรือเป็นค่าเดิมของรายการที่กำลังแก้
create or replace function public._m_ok(p_kind text, p_name text, p_old text default null) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select p_name is not null and (p_name is not distinct from p_old or exists (select 1 from public.master_items where kind = p_kind and name = p_name and active))
$$;

-- ---------- ขอบเขตตามตำแหน่ง (ระยะที่ 8) ----------
-- ตำแหน่งที่ไม่สังกัดทีม
create or replace function public._teamless(p_role text) returns boolean language sql immutable as $$
  select p_role in ('Admin', 'VP', 'AVP')
$$;
-- ตำแหน่งที่ตั้ง/แต่งตั้งได้เฉพาะ Admin (รวมถึงการให้สิทธิ์ admin)
create or replace function public._senior_role(p_role text) returns boolean language sql immutable as $$
  select p_role in ('Admin', 'VP', 'AVP')
$$;
-- ตำแหน่งที่เห็นเฉพาะงานของตัวเอง
create or replace function public._is_sales(p_role text) returns boolean language sql immutable as $$
  select p_role in ('AM', 'Sale Rep.')
$$;
-- ตำแหน่งที่สังกัดทีมและถือดีลได้
create or replace function public._team_role(p_role text) returns boolean language sql immutable as $$
  select p_role in ('M', 'AM', 'Sale Rep.')
$$;
-- ทีมที่อยู่ในความรับผิดชอบ: Admin = ทุกทีม / VP, AVP = ทีมที่ Admin ให้สิทธิ์ / M, AM, Sale Rep. = ทีมของตัวเอง
create or replace function public._scope_teams(u public.profiles) returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  select case when u.role = 'Admin' then coalesce((select array_agg(t.name order by t.ord, t.name) from public.teams t), '{}'::text[])
              when u.role in ('VP', 'AVP') then coalesce((select array_agg(t.name order by t.ord, t.name) from public.teams t join public.team_access a on a.team_id = t.id and a.user_id = u.id), '{}'::text[])
              when u.team is null then '{}'::text[] else array[u.team] end
$$;
-- เห็นข้อมูลทั้งบริษัท: Admin หรือ VP/AVP ที่ได้สิทธิ์ครบทุกทีม (มีทีมใหม่ที่ยังไม่ให้สิทธิ์ = ไม่ครบ)
create or replace function public._sees_all(u public.profiles) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select u.role = 'Admin' or (u.role in ('VP', 'AVP')
    and not exists (select 1 from public.teams t where not exists (select 1 from public.team_access a where a.team_id = t.id and a.user_id = u.id)))
$$;

-- ข้อควรระวัง: ถ้าฟังก์ชัน "raise exception" ธุรกรรมทั้งหมดถูกย้อนกลับ รวมถึงบรรทัด audit log ที่เพิ่งเขียน
-- จึงใช้ 2 แบบ: ข้อผิดพลาดทั่วไป -> _fail (raise) / การปฏิเสธที่ต้องบันทึก audit -> บันทึกก่อนแล้ว return _deny(...)
-- _deny คืน {"_error": {"status": 403, "message": "...", ...}} ซึ่งหน้าเว็บ (adapter) แปลงเป็น HTTP error
create or replace function public._deny(p_status int, p_msg text, p_extra jsonb default '{}'::jsonb) returns jsonb language sql immutable as $$
  select jsonb_build_object('_error', jsonb_build_object('status', p_status, 'message', p_msg) || coalesce(p_extra, '{}'::jsonb))
$$;

-- ตรวจว่ามีสิทธิ์ module นี้ไหม ถ้าไม่มีให้บันทึก audit แล้วคืน false (ผู้เรียกต้อง return _deny(403, ...))
create or replace function public._module_ok(u public.profiles, m text) returns boolean language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if m = any(u.modules) then return true; end if;
  perform public._log(u.username, 'ACCESS', m, 'DENIED(module)');
  return false;
end $$;

-- จำนวนดีลที่ยังเปิดอยู่ของผู้ใช้ (ระยะที่ 2 จะแทนที่ด้วยการนับจากตาราง prospects จริง)
create or replace function public._open_deals(p_username text) returns int language sql stable as $$ select 0 $$;

-- ชื่อผู้ใช้ -> อีเมลภายใน (รองรับภาษาไทย เพราะใช้ hex ของ UTF-8)
create or replace function public._email_for(p_username text) returns text language sql immutable as $$
  select 'u' || encode(convert_to(p_username, 'UTF8'), 'hex') || '@sf.internal'
$$;

create or replace function public._check_username(p_username text) returns void language plpgsql as $$
begin
  if p_username is null or char_length(p_username) < 2 or char_length(p_username) > 30
     or p_username ~ '[[:space:][:cntrl:]/\\?#%&"''<>]' then
    perform public._fail('PT400', 'ชื่อผู้ใช้ยาว 2–30 ตัวอักษร ตั้งเป็นภาษาไทยหรืออังกฤษก็ได้ แต่ห้ามมีเว้นวรรคหรืออักขระ / \ ? # % & '' " < >');
  end if;
end $$;

create or replace function public._check_display_name(p_name text, p_msg text default 'กรุณากรอกชื่อ-นามสกุลที่แสดง (2–80 ตัวอักษร)') returns void language plpgsql as $$
begin
  if p_name is null or char_length(p_name) < 2 or char_length(p_name) > 80 or p_name ~ '[[:cntrl:]<>]' then
    perform public._fail('PT400', p_msg);
  end if;
end $$;

create or replace function public._pw_problem(p_pw text, p_username text) returns text language plpgsql immutable as $$
begin
  p_pw := coalesce(p_pw, '');
  if char_length(p_pw) < 8 then return 'รหัสผ่านต้องยาวอย่างน้อย 8 ตัวอักษร'; end if;
  if char_length(p_pw) > 100 then return 'รหัสผ่านยาวเกินไป'; end if;
  if lower(p_pw) = lower(p_username) then return 'รหัสผ่านต้องไม่เหมือนชื่อผู้ใช้'; end if;
  if p_pw = 'Demo@2027' then return 'ห้ามใช้รหัสผ่านตัวอย่าง'; end if;
  return null;
end $$;

-- ตรวจก่อนสมัคร (เรียกได้ก่อนล็อกอิน) เพื่อให้ได้ข้อความผิดพลาดภาษาไทยเหมือนระบบเดิม
create or replace function public.api_register_check(p_username text, p_name text, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare un text := lower(btrim(coalesce(p_username, ''))); nm text := btrim(coalesce(p_name, '')); pp text;
begin
  perform public._check_username(un);
  perform public._check_display_name(nm);
  pp := public._pw_problem(p_password, un);
  if pp is not null then perform public._fail('PT400', pp); end if;
  if (select count(*) from public.profiles where pending) >= 50 then
    perform public._fail('PT429', 'มีคำขอรออนุมัติมากเกินไป กรุณาติดต่อผู้ดูแลระบบ');
  end if;
  if exists (select 1 from public.profiles where username = un) then perform public._fail('PT409', 'ชื่อผู้ใช้นี้ถูกใช้แล้ว'); end if;
  if exists (select 1 from public.profiles where lower(name) = lower(nm) and deleted_at is null) then
    perform public._fail('PT409', 'ชื่อที่แสดงนี้ซ้ำกับผู้ใช้อื่น กรุณาเติมให้ต่างกัน (เช่น เพิ่มชื่อเล่น)');
  end if;
  return jsonb_build_object('email', public._email_for(un), 'username', un, 'name', nm);
end $$;

-- สร้างโปรไฟล์อัตโนมัติเมื่อมีคนสมัคร (สถานะ "รออนุมัติ" ไม่มีสิทธิ์ใดๆ) และตรวจซ้ำอีกชั้นฝั่งฐานข้อมูล
create or replace function public._on_auth_user_created() returns trigger language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare un text := lower(btrim(coalesce(new.raw_user_meta_data->>'username', ''))); nm text := btrim(coalesce(new.raw_user_meta_data->>'name', ''));
begin
  perform public._check_username(un);
  perform public._check_display_name(nm);
  if new.email is distinct from public._email_for(un) then perform public._fail('PT400', 'อีเมลภายในไม่ตรงกับชื่อผู้ใช้'); end if;
  if (select count(*) from public.profiles where pending) >= 50 then perform public._fail('PT429', 'มีคำขอรออนุมัติมากเกินไป'); end if;
  insert into public.profiles(id, username, name, role, team, modules, active, pending, must_change)
  values (new.id, un, nm, 'Sale Rep.', null, '{}', false, true, false);
  insert into public.audit_log(usr, action, target, result, detail) values (un, 'REGISTER', un, 'OK', 'รอผู้ดูแลอนุมัติ');
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public._on_auth_user_created();

-- ลบบัญชีล็อกอิน -> ลบโปรไฟล์ตาม (แทน foreign key cascade) ยกเว้นบัญชีที่ตั้ง deleted_at ไว้ (เก็บชื่อให้ดีล/ยอดเดิม)
create or replace function public._on_auth_user_deleted() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  delete from public.profiles where id = old.id and deleted_at is null;
  return old;
end $$;
drop trigger if exists on_auth_user_deleted on auth.users;
create trigger on_auth_user_deleted after delete on auth.users for each row execute function public._on_auth_user_deleted();

-- รีเซ็ตรหัสผ่านให้ใครได้บ้าง (ระยะที่ 12): ไม่ใช่ตัวเอง และบัญชี Admin / VP / AVP / ผู้มีสิทธิ์ admin ทำได้เฉพาะ Admin
create or replace function public._can_reset(u public.profiles, t public.profiles) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select 'admin' = any(u.modules) and t.id <> u.id and not t.pending and t.deleted_at is null
     and (u.role = 'Admin' or not (public._senior_role(t.role) or 'admin' = any(t.modules)))
$$;

-- "ลืมรหัสผ่าน" จากหน้าเข้าสู่ระบบ (เรียกได้ก่อนล็อกอิน) แค่ฝากคำขอให้ผู้ดูแล ไม่เปลี่ยนรหัสผ่านและไม่รับรหัสใหม่ เพราะผู้ขอยังพิสูจน์ตัวตนไม่ได้
-- ตอบเหมือนกันทุกกรณี (ไม่บอกว่ามีบัญชีนี้หรือไม่) และบัญชีหนึ่งมีคำขอค้างได้ครั้งละ 1 รายการ
create or replace function public.api_forgot_password(p_username text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare un text := lower(btrim(coalesce(p_username, '')));
begin
  if un = '' then perform public._fail('PT400', 'กรุณากรอกชื่อผู้ใช้'); end if;
  update public.profiles set reset_requested_at = now()
    where username = un and active and not pending and deleted_at is null and reset_requested_at is null;
  if found then perform public._log(un, 'RESET_REQUEST', un, 'OK', 'ขอรีเซ็ตรหัสผ่านจากหน้าเข้าสู่ระบบ (ยังไม่ได้ยืนยันตัวตน)'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public._me_view(u public.profiles) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('id', u.username, 'name', u.name, 'role', u.role, 'position', coalesce(u.pos_name, u.role), 'team', u.team, 'type', u.sales_type, 'modules', to_jsonb(u.modules),
    'scopeTeams', to_jsonb(public._scope_teams(u)), 'seesAll', public._sees_all(u), 'canExport', public._can_export(u),
    'mustChange', u.must_change,
    'pending', case when 'admin' = any(u.modules) then (select count(*) from public.profiles where pending) else 0 end,
    'resetReqs', case when 'admin' = any(u.modules) then (select count(*) from public.profiles p where p.reset_requested_at is not null and p.active and public._can_reset(u, p)) else 0 end)
$$;

create or replace function public.api_me() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me(true);
  return public._me_view(u);
end $$;

-- บันทึกผลล็อกอิน (หน้าเว็บเรียกหลัง signIn สำเร็จ) -- ล็อกอินล้มเหลวไม่ผ่านฟังก์ชันนี้ (ผ่าน Supabase Auth โดยตรง)
create or replace function public.api_login_ok() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me(true);
  -- เข้าระบบได้แล้ว = คำขอรีเซ็ตที่ค้างไม่จำเป็นอีก
  update public.profiles set reset_requested_at = null where id = u.id and reset_requested_at is not null;
  perform public._log(u.username, 'LOGIN', '-', 'OK');
  return public._me_view(u);
end $$;

create or replace function public.api_change_password(p_current text, p_new text)
returns jsonb language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare u public.profiles; pw text; pp text; fails int; sid uuid;
begin
  u := public._me(true);
  select count(*) into fails from public.audit_log where usr = u.username and action = 'PASSWORD' and result = 'FAILED' and at > now() - interval '1 minute';
  if fails >= 5 then perform public._fail('PT429', 'ลองผิดหลายครั้ง ถูกล็อกชั่วคราว 1 นาที'); end if;
  select encrypted_password into pw from auth.users where id = u.id;
  if pw is null or extensions.crypt(coalesce(p_current, ''), pw) <> pw then
    perform public._log(u.username, 'PASSWORD', u.username, 'FAILED');
    return public._deny(400, 'รหัสผ่านปัจจุบันไม่ถูกต้อง');
  end if;
  pp := public._pw_problem(p_new, u.username);
  if pp is not null then perform public._fail('PT400', pp); end if;
  if p_new = p_current then perform public._fail('PT400', 'รหัสผ่านใหม่ต้องต่างจากรหัสเดิม'); end if;
  update auth.users set encrypted_password = extensions.crypt(p_new, extensions.gen_salt('bf')), updated_at = now() where id = u.id;
  update public.profiles set must_change = false, reset_requested_at = null where id = u.id;
  -- ออกจากระบบอุปกรณ์อื่นทั้งหมด (คงเซสชันปัจจุบันไว้)
  begin sid := nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'session_id'; exception when others then sid := null; end;
  if sid is not null then delete from auth.sessions where user_id = u.id and id <> sid; end if;
  perform public._log(u.username, 'PASSWORD', u.username, 'OK', 'เปลี่ยนรหัสผ่านเอง');
  return jsonb_build_object('ok', true);
end $$;


-- ===== 03_users.sql =====
-- Sales Force on Supabase -- 03: จัดการผู้ใช้ (เฉพาะผู้มีสิทธิ์ admin)

create or replace function public._active_teams() returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(name order by ord, name), '{}') from public.teams where active
$$;

create or replace function public._uview(x public.profiles) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('id', x.username, 'name', x.name, 'role', x.role, 'position', coalesce(x.pos_name, x.role), 'team', x.team, 'type', x.sales_type, 'modules', to_jsonb(x.modules),
    'viewTeams', case when x.role in ('VP', 'AVP') then to_jsonb(public._scope_teams(x)) else '[]'::jsonb end,
    'active', x.active, 'pending', x.pending, 'registered', true, 'mustChange', x.must_change,
    'createdAt', to_char(x.created_at at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS'), 'placeholder', x.placeholder,
    'openDeals', public._open_deals(x.username))
$$;

create or replace function public.api_admin_users() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object(
    'users', coalesce((select jsonb_agg(public._uview(p) || jsonb_build_object('resetRequestedAt', case when p.active and public._can_reset(u, p)
      then to_char(p.reset_requested_at at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS') end) order by p.pending desc, p.username) from public.profiles p where p.deleted_at is null), '[]'::jsonb),
    'allModules', jsonb_build_array('budget', 'prospect', 'admin'),
    -- ตำแหน่งระดับสูง (Admin / VP / AVP) ตั้งได้เฉพาะ Admin
    -- base = ระดับสิทธิ์ของตำแหน่งนั้น (ตำแหน่งที่ Admin ตั้งเพิ่มใช้สิทธิ์เดียวกับ base)
    'positions', case when u.role = 'Admin' then '[{"name":"Admin","base":"Admin"}]'::jsonb else '[]'::jsonb end
      || coalesce((select jsonb_agg(jsonb_build_object('name', m.name, 'base', m.base) order by m.ord, m.name) from public.master_items m
                   where m.kind = 'position' and m.active and (u.role = 'Admin' or not public._senior_role(m.base))), '[]'::jsonb),
    'roles', to_jsonb(case when u.role = 'Admin' then array['Admin'] else '{}'::text[] end || array(select m.name from public.master_items m
                   where m.kind = 'position' and m.active and (u.role = 'Admin' or not public._senior_role(m.base)) order by m.ord, m.name)),
    'types', to_jsonb(public._m_names('type', true)), 'grantTeams', to_jsonb(coalesce((select array_agg(name order by ord, name) from public.teams), '{}')),
    'isAdmin', u.role = 'Admin',
    'teams', to_jsonb(public._active_teams()));
end $$;

create or replace function public.api_admin_update_user(p_id text, b jsonb)
returns jsonb language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare
  u public.profiles; t public.profiles; mods text[]; m text; v_role text; v_team text; v_active boolean; new_name text; od int;
  changes text[] := '{}'; added text[]; removed text[]; v_type text; v_pos text; cur_teams text[]; new_teams text[]; snap jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.profiles where username = p_id and deleted_at is null;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  snap := public._uview(t);
  select coalesce(array_agg(distinct x), '{}') into mods from jsonb_array_elements_text(coalesce(b->'modules', '[]'::jsonb)) x;
  foreach m in array mods loop
    if m <> all (array['budget','prospect','admin']) then perform public._fail('PT400', 'โมดูลไม่ถูกต้อง'); end if;
  end loop;
  -- ส่งชื่อตำแหน่งมา: ตำแหน่งหลักใช้ชื่อเดียวกับระดับสิทธิ์ / ตำแหน่งที่ Admin ตั้งเพิ่มแปลงเป็นระดับสิทธิ์ (base)
  v_pos := b->>'role';
  select m.base into v_role from public.master_items m where m.kind = 'position' and m.name = v_pos and (m.active or m.name = coalesce(t.pos_name, t.role));
  if not found then v_role := v_pos; end if;
  if v_role is null or v_role <> all (array['Admin','VP','AVP','M','AM','Sale Rep.']) then perform public._fail('PT400', 'Role ไม่ถูกต้อง'); end if;
  v_active := coalesce((b->>'active')::boolean, false);
  -- เฉพาะ Admin: ตั้ง/แก้บัญชีระดับสูง (Admin, VP, AVP) และให้/ถอนสิทธิ์ admin (กันผู้มีสิทธิ์ admin คนอื่นยึดระบบ)
  if u.role <> 'Admin' and t.id <> u.id and (public._senior_role(v_role) or public._senior_role(t.role) or 'admin' = any(mods) or 'admin' = any(t.modules)) then
    perform public._log(u.username, 'ADMIN_USER', p_id, 'DENIED(admin-only)', 'role ' || t.role || '->' || v_role);
    return public._deny(403, 'เฉพาะ Admin เท่านั้นที่แต่งตั้ง Admin / VP / AVP แก้บัญชีระดับนี้ หรือให้สิทธิ์ admin ได้');
  end if;
  v_team := case when public._teamless(v_role) then null else nullif(b->>'team', '') end;
  if not public._teamless(v_role) and (v_team is null or v_team <> all (public._active_teams())) then perform public._fail('PT400', 'Team ไม่ถูกต้อง'); end if;
  -- Type เป็นป้ายบอกประเภท ไม่มีผลต่อสิทธิ์ -- บังคับเฉพาะตำแหน่งที่สังกัดทีม
  v_type := case when public._teamless(v_role) then null else coalesce(nullif(b->>'type', ''), t.sales_type) end;
  if not public._teamless(v_role) and ((v_type is null and v_active) or (v_type is not null and not public._m_ok('type', v_type, t.sales_type))) then
    perform public._fail('PT400', 'กรุณาเลือก Type (' || array_to_string(public._m_names('type', true), ' หรือ ') || ')');
  end if;
  -- ทีมที่ VP/AVP ดูได้ (เฉพาะ Admin เปลี่ยนได้) -- ไม่ส่ง viewTeams มา = คงเดิม
  cur_teams := case when t.role in ('VP', 'AVP') then public._scope_teams(t) else '{}'::text[] end;
  new_teams := case when v_role not in ('VP', 'AVP') then '{}'::text[]
                    when jsonb_typeof(b->'viewTeams') = 'array' then coalesce((select array_agg(x.name order by x.ord, x.name) from public.teams x where b->'viewTeams' ? x.name), '{}'::text[])
                    else cur_teams end;
  if v_role in ('VP', 'AVP') and jsonb_typeof(b->'viewTeams') = 'array'
     and exists (select 1 from jsonb_array_elements_text(b->'viewTeams') e where not exists (select 1 from public.teams x where x.name = e)) then
    perform public._fail('PT400', 'ทีมที่ให้สิทธิ์ดูไม่ถูกต้อง — กรุณารีเฟรชหน้า');
  end if;
  if u.role <> 'Admin' and new_teams <> cur_teams then
    perform public._log(u.username, 'ADMIN_USER', p_id, 'DENIED(admin-only)', 'viewTeams');
    return public._deny(403, 'เฉพาะ Admin เท่านั้นที่กำหนดทีมที่ VP / AVP ดูได้');
  end if;
  if t.pending and not v_active then perform public._fail('PT400', 'บัญชีที่รออนุมัติ: ใช้ปุ่ม อนุมัติ หรือ ปฏิเสธ'); end if;
  if not t.pending and t.team is not null and not public._teamless(v_role) and v_team is distinct from t.team then
    perform public._fail('PT400', 'การย้ายทีมต้องทำในแท็บ "ทีมและลูกทีม" (ระบุเดือนที่มีผลและวิธีจัดการดีลที่ยังเปิดอยู่เพื่อเก็บประวัติ) — หน้านี้เปลี่ยนทีมของบัญชีที่ใช้งานแล้วไม่ได้');
  end if;
  if v_role = 'M' and exists (select 1 from public.profiles x where x.id <> t.id and x.role = 'M' and x.team = v_team and not x.pending and x.active) then
    perform public._fail('PT409', 'ทีมนี้มี M อยู่แล้ว (1 ทีมต่อ 1 M) — ใช้ "เปลี่ยน M" ในแท็บ ทีมและลูกทีม');
  end if;
  od := public._open_deals(t.username);
  -- ตำแหน่งที่ไม่สังกัดทีมถือดีลไม่ได้ (ผู้รับผิดชอบดีลต้องเป็น M / AM / Sale Rep. ของทีม)
  if public._teamless(v_role) and not public._teamless(t.role) and od > 0 then
    perform public._log(u.username, 'ADMIN_USER', p_id, 'DENIED(open deals)', 'role ' || t.role || '->' || v_role || ': ดีลเปิด ' || od);
    return public._deny(409, 'เปลี่ยนเป็น ' || v_pos || ' ไม่ได้: ยังมีดีลที่เปิดอยู่ ' || od || ' รายการ — โอนดีลให้คนอื่นก่อน (ปุ่ม "โอนดีลทั้งหมดให้…")');
  end if;
  if t.active and not v_active and od > 0 then
    perform public._log(u.username, 'ADMIN_USER', p_id, 'DENIED(open deals)', 'ปิดบัญชีไม่ได้: ดีลเปิด ' || od);
    return public._deny(409, 'ปิดบัญชีไม่ได้: ยังมีดีลที่เปิดอยู่ ' || od || ' รายการ — โอนดีลให้คนอื่นก่อน (ปุ่ม "โอนดีลทั้งหมดให้…")', jsonb_build_object('openDeals', od));
  end if;
  new_name := t.name;
  if nullif(btrim(coalesce(b->>'name', '')), '') is not null and btrim(b->>'name') <> t.name then
    new_name := btrim(b->>'name');
    perform public._check_display_name(new_name, 'ชื่อที่แสดงไม่ถูกต้อง (2–80 ตัวอักษร)');
    if exists (select 1 from public.profiles x where x.id <> t.id and lower(x.name) = lower(new_name) and x.deleted_at is null) then perform public._fail('PT409', 'ชื่อที่แสดงซ้ำกับผู้ใช้อื่น'); end if;
  end if;
  if t.id = u.id and (not v_active or v_pos <> coalesce(t.pos_name, t.role) or not ('admin' = any(mods))) then
    perform public._log(u.username, 'ADMIN_USER', p_id, 'DENIED(self-lockout)');
    return public._deny(403, 'แก้สิทธิ์ admin/Role/สถานะของตัวเองไม่ได้ (กันล็อกตัวเองออก)');
  end if;
  if t.pending then changes := array_append(changes, 'อนุมัติบัญชี'); end if;
  if t.name <> new_name then changes := array_append(changes, ('name ' || t.name || '->' || new_name)); end if;
  if coalesce(t.pos_name, t.role) <> v_pos then changes := array_append(changes, ('role ' || coalesce(t.pos_name, t.role) || '->' || v_pos || case when v_pos <> v_role then ' (สิทธิ์ ' || v_role || ')' else '' end)); end if;
  if t.team is distinct from v_team then changes := array_append(changes, ('team ' || coalesce(t.team, '') || '->' || coalesce(v_team, ''))); end if;
  if t.sales_type is distinct from v_type then changes := array_append(changes, ('type ' || coalesce(t.sales_type, '-') || '->' || coalesce(v_type, '-'))); end if;
  if new_teams <> cur_teams then changes := array_append(changes, ('ทีมที่ดูได้ ' || coalesce(nullif(array_to_string(cur_teams, ','), ''), '-') || '->' || coalesce(nullif(array_to_string(new_teams, ','), ''), '-'))); end if;
  if t.active <> v_active then changes := array_append(changes, ('active ' || t.active || '->' || v_active)); end if;
  select coalesce(array_agg(x), '{}') into added from unnest(mods) x where x <> all (t.modules);
  select coalesce(array_agg(x), '{}') into removed from unnest(t.modules) x where x <> all (mods);
  if cardinality(added) > 0 then changes := array_append(changes, ('+' || array_to_string(added, ','))); end if;
  if cardinality(removed) > 0 then changes := array_append(changes, ('-' || array_to_string(removed, ','))); end if;
  update public.profiles set role = v_role, pos_name = nullif(v_pos, v_role), team = v_team, sales_type = v_type, active = v_active, modules = mods, name = new_name, pending = false,
    placeholder = case when v_active then false else placeholder end where id = t.id;
  if new_teams <> cur_teams or v_role not in ('VP', 'AVP') then
    delete from public.team_access where user_id = t.id;
    insert into public.team_access(user_id, team_id) select t.id, x.id from public.teams x where x.name = any (new_teams);
  end if;
  if not v_active then delete from auth.sessions where user_id = t.id; end if;
  select * into t from public.profiles where id = t.id;
  perform public._log_change(u.username, 'ADMIN_USER', p_id, 'OK', array_to_string(changes, '; '), snap, public._uview(t));
  return public._uview(t);
end $$;

create or replace function public.api_admin_reject_user(p_id text) returns jsonb language plpgsql security definer set search_path = public, auth, pg_temp as $$
declare u public.profiles; t public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.profiles where username = p_id and deleted_at is null;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  if not t.pending then perform public._fail('PT400', 'ปฏิเสธได้เฉพาะบัญชีที่รออนุมัติ (บัญชีที่ใช้งานแล้วให้ปิดการใช้งาน หรือให้ Admin ลบผู้ใช้)'); end if;
  delete from auth.users where id = t.id;   -- profiles ถูกลบตามด้วยทริกเกอร์ on_auth_user_deleted
  perform public._log(u.username, 'ADMIN_REJECT', p_id, 'OK', 'ปฏิเสธคำขอสมัคร');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_admin_reset_password(p_id text) returns jsonb language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare u public.profiles; t public.profiles; alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'; temp text := ''; i int; rb bytea;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.profiles where username = p_id and deleted_at is null;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  if t.id = u.id then perform public._fail('PT400', 'รีเซ็ตรหัสผ่านตัวเองไม่ได้ — ใช้ เปลี่ยนรหัสผ่าน แทน'); end if;
  if u.role <> 'Admin' and (public._senior_role(t.role) or 'admin' = any(t.modules)) then
    perform public._log(u.username, 'ADMIN_RESET_PW', p_id, 'DENIED(admin-only)');
    return public._deny(403, 'รีเซ็ตรหัสผ่านบัญชี Admin / VP / AVP หรือผู้มีสิทธิ์ admin ได้เฉพาะ Admin');
  end if;
  if t.pending then perform public._fail('PT400', 'บัญชีนี้ยังรออนุมัติ'); end if;
  rb := extensions.gen_random_bytes(12);
  for i in 0..11 loop temp := temp || substr(alphabet, (get_byte(rb, i) % length(alphabet)) + 1, 1); end loop;
  temp := temp || '7a';
  update auth.users set encrypted_password = extensions.crypt(temp, extensions.gen_salt('bf')), updated_at = now() where id = t.id;
  update public.profiles set must_change = true, reset_requested_at = null where id = t.id;
  delete from auth.sessions where user_id = t.id;
  perform public._log(u.username, 'ADMIN_RESET_PW', p_id, 'OK', 'ออกรหัสชั่วคราว (ผู้ใช้ต้องเปลี่ยนเมื่อเข้าครั้งแรก)');
  return jsonb_build_object('tempPassword', temp);
end $$;

-- ปิดคำขอรีเซ็ตโดยไม่เปลี่ยนรหัสผ่าน (เช่น ติดต่อแล้วเจ้าของบัญชีไม่ได้เป็นคนขอ)
create or replace function public.api_admin_reset_dismiss(p_id text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.profiles where username = p_id and deleted_at is null;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  if not public._can_reset(u, t) then
    perform public._log(u.username, 'RESET_DISMISS', p_id, 'DENIED');
    return public._deny(403, 'จัดการคำขอของบัญชีนี้ไม่ได้ (บัญชี Admin / VP / AVP หรือผู้มีสิทธิ์ admin ทำได้เฉพาะ Admin คนอื่น)');
  end if;
  if t.reset_requested_at is null then perform public._fail('PT409', 'คำขอนี้ถูกจัดการไปแล้ว'); end if;
  update public.profiles set reset_requested_at = null where id = t.id;
  perform public._log(u.username, 'RESET_DISMISS', p_id, 'OK', 'ปิดคำขอรีเซ็ตรหัสผ่าน ไม่ได้เปลี่ยนรหัส');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_admin_audit() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; seesall boolean; sc text[];
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  -- ข้อมูลก่อน/หลังของดีล: ผู้มีสิทธิ์ admin ที่ไม่ได้ดูแลทุกทีม เห็นเฉพาะดีลของทีมในความรับผิดชอบ
  seesall := public._sees_all(u); sc := public._scope_teams(u);
  return coalesce((select jsonb_agg(jsonb_build_object('time', to_char(a.at at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS'),
    'user', a.usr, 'action', a.action, 'target', a.target, 'result', a.result, 'detail', a.detail, 
    'before', case when seesall or a.action not like '%PROSPECT' or a.before->>'team' = any (sc) then a.before end,
    'after', case when seesall or a.action not like '%PROSPECT' or a.after->>'team' = any (sc) then a.after end) order by a.at desc, a.id desc)
    from (select * from public.audit_log order by at desc, id desc limit 300) a), '[]'::jsonb);
end $$;


-- ===== 04_teams_ui.sql =====
-- Sales Force on Supabase -- 04: ทีม (พื้นฐาน) + ชื่อหัวข้อ/ลำดับเมนู
-- หมายเหตุ: การย้ายทีมล่วงหน้า / เปลี่ยน M / โอนดีล / เรียงลำดับทีม อยู่ใน 07_team_moves.sql (แทนที่ api_admin_teams ของไฟล์นี้)

-- จำนวนข้อมูลที่อ้างอิงทีม (ระยะถัดไปจะแทนที่ด้วยการนับ prospects / เป้า / ยอดจริง / ประวัติ)
create or replace function public._team_refs(p_team text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('deals', 0, 'openDeals', 0, 'targets', 0, 'actuals', 0, 'history', 0,
    'users', (select count(*) from public.profiles where team = p_team and not pending))
$$;
create or replace function public._team_ref_total(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select (select count(*) from public.profiles where team = p_team and not pending)::int
$$;
create or replace function public._team_open_deals(p_team text) returns int language sql stable as $$ select 0 $$;

create or replace function public._valid_team_name(n text) returns text language plpgsql immutable as $$
begin
  n := btrim(coalesce(n, ''));
  if char_length(n) < 1 or char_length(n) > 20 or n ~ '[[:cntrl:]<>"''&/\\%?#]' then
    return 'ชื่อทีมไม่ถูกต้อง (1–20 ตัวอักษร ห้ามอักขระพิเศษ)';
  end if;
  return null;
end $$;

create or replace function public.api_admin_teams() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object(
    'divisions', to_jsonb(public._m_names('division', true)), 'products', to_jsonb(public._m_names('bgt_product', true)),
    'month', to_char(now() at time zone 'Asia/Bangkok', 'YYYY-MM'),
    'teams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'division', t.division, 'product', t.product, 'active', t.active, 'order', t.ord,
        'manager', (select jsonb_build_object('id', m.username, 'name', m.name) from public.profiles m where m.role = 'M' and m.team = t.name and not m.pending and m.active limit 1),
        'members', coalesce((select jsonb_agg(jsonb_build_object('id', m.username, 'name', m.name, 'active', m.active, 'placeholder', m.placeholder, 'openDeals', public._open_deals(m.username)) order by m.username)
                              from public.profiles m where public._is_sales(m.role) and m.team = t.name and not m.pending), '[]'::jsonb),
        'refs', public._team_refs(t.name), 'canDelete', public._team_ref_total(t.name) = 0) order by t.ord, t.name) from public.teams t), '[]'::jsonb),
    'moves', '[]'::jsonb, 'history', '[]'::jsonb,
    'candidates', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'role', x.role, 'team', x.team) order by x.username)
                             from public.profiles x where not public._teamless(x.role) and not x.pending and x.active and x.team is not null), '[]'::jsonb));
end $$;

create or replace function public.api_admin_create_team(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; err text; v_name text; v_div text; v_prod text; v_id text; v_ord int; dup text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  err := public._valid_team_name(b->>'name');
  if err is not null then perform public._fail('PT400', err); end if;
  v_name := btrim(b->>'name'); v_div := coalesce(b->>'division', (public._m_names('division', true))[1]); v_prod := coalesce(b->>'product', (public._m_names('bgt_product', true))[1]);
  if not public._m_ok('division', v_div) or not public._m_ok('bgt_product', v_prod) then perform public._fail('PT400', 'Division/Product ไม่ถูกต้อง'); end if;
  select name into dup from public.teams where upper(regexp_replace(name, '\s', '', 'g')) = upper(regexp_replace(v_name, '\s', '', 'g'));
  if dup is not null then
    perform public._log(u.username, 'TEAM_CREATE', v_name, 'DENIED(duplicate)');
    return public._deny(409, 'ชื่อทีมซ้ำกับ "' || dup || '" (ไม่สนตัวพิมพ์และช่องว่าง)');
  end if;
  select 'TM' || lpad((count(*) + 1)::text, 2, '0') into v_id from public.teams;
  while exists (select 1 from public.teams where id = v_id) loop v_id := v_id || 'x'; end loop;
  select coalesce(max(ord) + 1, 0) into v_ord from public.teams;
  insert into public.teams(id, name, division, product, active, ord) values (v_id, v_name, v_div, v_prod, true, v_ord);
  perform public._log(u.username, 'TEAM_CREATE', v_name, 'OK', 'division=' || v_div || ' product=' || v_prod);
  return jsonb_build_object('id', v_id, 'name', v_name);
end $$;

create or replace function public.api_admin_update_team(p_id text, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t public.teams; err text; v_name text; v_div text; v_prod text; v_active boolean; mem int; od int; ch text[] := '{}'; old text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.teams where id = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบทีม'); end if;
  v_name := coalesce(nullif(btrim(coalesce(b->>'name', '')), ''), t.name);
  if v_name <> t.name then
    err := public._valid_team_name(v_name);
    if err is not null then perform public._fail('PT400', err); end if;
    if exists (select 1 from public.teams x where x.id <> t.id and upper(regexp_replace(x.name, '\s', '', 'g')) = upper(regexp_replace(v_name, '\s', '', 'g'))) then
      perform public._log(u.username, 'TEAM_RENAME', t.name, 'DENIED(duplicate)', v_name);
      return public._deny(409, 'ชื่อทีมซ้ำกับทีมอื่น (ไม่สนตัวพิมพ์และช่องว่าง)');
    end if;
  end if;
  v_div := coalesce(b->>'division', t.division); v_prod := coalesce(b->>'product', t.product);
  v_active := coalesce((b->>'active')::boolean, t.active);
  if not public._m_ok('division', v_div, t.division) or not public._m_ok('bgt_product', v_prod, t.product) then perform public._fail('PT400', 'Division/Product ไม่ถูกต้อง'); end if;
  if t.active and not v_active then
    select count(*) into mem from public.profiles where team = t.name and not pending and active;
    od := public._team_open_deals(t.name);
    if mem > 0 or od > 0 then
      perform public._log(u.username, 'TEAM_DEACTIVATE', t.name, 'DENIED', 'members=' || mem || ' openDeals=' || od);
      return public._deny(409, 'ปิดทีมไม่ได้: ยังมีสมาชิก/M ' || mem || ' คน และดีลที่เปิดอยู่ ' || od || ' รายการ — ย้ายออกก่อน');
    end if;
  end if;
  old := t.name;
  if v_name <> old then ch := array_append(ch, ('name ' || old || '->' || v_name)); end if;
  if t.division <> v_div then ch := array_append(ch, ('division ' || t.division || '->' || v_div)); end if;
  if t.product <> v_prod then ch := array_append(ch, ('product ' || t.product || '->' || v_prod)); end if;
  if t.active <> v_active then ch := array_append(ch, ('active ' || t.active || '->' || v_active)); end if;
  update public.teams set name = v_name, division = v_div, product = v_prod, active = v_active where id = t.id;   -- ชื่อทีมใน profiles เปลี่ยนตามอัตโนมัติ (on update cascade)
  if cardinality(ch) > 0 then
    perform public._log(u.username, case when t.active <> v_active then (case when v_active then 'TEAM_ACTIVATE' else 'TEAM_DEACTIVATE' end) else 'TEAM_UPDATE' end, v_name, 'OK', array_to_string(ch, '; '));
  end if;
  return jsonb_build_object('id', t.id, 'name', v_name, 'active', v_active);
end $$;

create or replace function public.api_admin_delete_team(p_id text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t public.teams;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.teams where id = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบทีม'); end if;
  if public._team_ref_total(t.name) > 0 then
    perform public._log(u.username, 'TEAM_DELETE', t.name, 'DENIED(has data)', public._team_refs(t.name)::text);
    return public._deny(409, 'ลบทีมที่มีข้อมูลอ้างอิง (ดีล/เป้า/ยอดจริง/ประวัติสมาชิก/ผู้ใช้) ไม่ได้ — ใช้ "ปิดใช้งาน" แทน');
  end if;
  delete from public.teams where id = t.id;
  perform public._log(u.username, 'TEAM_DELETE', t.name, 'OK');
  return jsonb_build_object('ok', true);
end $$;

-- ---------- ชื่อหัวข้อ/ลำดับเมนูและแท็บ ----------
create or replace function public._ui_defs() returns jsonb language sql immutable as $$
  select '[
    {"group":"nav","title":"เมนูหลัก (แถบด้านซ้าย)","items":[["budget","Budget"],["prospect","Prospect"]]},
    {"group":"budget","title":"แท็บในเมนู Budget","items":[["dash","ภาพรวม"],["perf","ผลงาน"],["rank","อันดับ"],["entry","กรอกยอดจริง"],["target","ตั้งเป้า"]]},
    {"group":"prospect","title":"แท็บในเมนู Prospect","items":[["today","งานวันนี้"],["dash","ภาพรวม"],["list","รายการทั้งหมด"]]}
  ]'::jsonb
$$;

-- ลำดับคีย์ของกลุ่ม (ใช้ค่าที่แอดมินตั้งถ้าครบและถูกต้อง ไม่เช่นนั้นใช้ค่าเริ่มต้น)
create or replace function public._ui_keys(g jsonb, ord jsonb) returns text[] language plpgsql immutable as $$
declare keys text[]; o text[];
begin
  keys := array(select e->>0 from jsonb_array_elements(g->'items') e);
  if ord ? (g->>'group') then
    o := array(select jsonb_array_elements_text(ord->(g->>'group')));
    if cardinality(o) = cardinality(keys) and (select count(distinct x) from unnest(o) x) = cardinality(o) and o <@ keys then keys := o; end if;
  end if;
  return keys;
end $$;

create or replace function public._ui_view() returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare labels jsonb; ord jsonb; res jsonb := '[]'::jsonb; g jsonb; items jsonb; k text; def text; lbl text;
begin
  select value into labels from public.ui_config where key = 'labels'; labels := coalesce(labels, '{}'::jsonb);
  select value into ord from public.ui_config where key = 'order'; ord := coalesce(ord, '{}'::jsonb);
  for g in select * from jsonb_array_elements(public._ui_defs()) loop
    items := '[]'::jsonb;
    foreach k in array public._ui_keys(g, ord) loop
      select e->>1 into def from jsonb_array_elements(g->'items') e where e->>0 = k;
      lbl := coalesce(nullif(labels->>((g->>'group') || '.' || k), ''), def);
      items := items || jsonb_build_object('key', k, 'label', lbl, 'defaultLabel', def);
    end loop;
    res := res || jsonb_build_object('group', g->>'group', 'title', g->>'title', 'items', items);
  end loop;
  return jsonb_build_object('groups', res);
end $$;

create or replace function public._ui_summary() returns text language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v jsonb := public._ui_view(); g jsonb; parts text[] := '{}';
begin
  for g in select * from jsonb_array_elements(v->'groups') loop
    parts := parts || ((g->>'title') || ': ' || (select string_agg(i->>'label', ' > ') from jsonb_array_elements(g->'items') i));
  end loop;
  return array_to_string(parts, ' · ');
end $$;

create or replace function public.api_ui_config() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  return public._ui_view();
end $$;

create or replace function public.api_admin_set_ui_config(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  u public.profiles; new_labels jsonb := '{}'::jsonb; new_order jsonb; kv record; parts text[]; t text; g jsonb; names text[]; ord_arr text[]; keys text[]; before_v jsonb; after_v jsonb; has_item boolean; ok_group boolean; ord_key text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  new_order := coalesce((select value from public.ui_config where key = 'order'), '{}'::jsonb);
  if jsonb_typeof(b->'labels') = 'object' then
    for kv in select key, value from jsonb_each_text(b->'labels') loop
      parts := string_to_array(kv.key, '.');
      select exists(select 1 from jsonb_array_elements(public._ui_defs()) d, jsonb_array_elements(d->'items') i
                    where d->>'group' = parts[1] and i->>0 = parts[2]) into has_item;
      if cardinality(parts) <> 2 or not has_item then perform public._fail('PT400', 'ไม่รู้จักหัวข้อ: ' || kv.key); end if;
      t := btrim(coalesce(kv.value, ''));
      if t = '' then continue; end if;
      if char_length(t) > 24 or t ~ '[[:cntrl:]<>]' then perform public._fail('PT400', 'ชื่อหัวข้อต้องยาว 1–24 ตัวอักษร และห้ามมี < >'); end if;
      new_labels := new_labels || jsonb_build_object(kv.key, t);
    end loop;
  end if;
  for g in select * from jsonb_array_elements(public._ui_defs()) loop
    select array_agg(lower(coalesce(new_labels->>((g->>'group') || '.' || (i->>0)), i->>1))) into names from jsonb_array_elements(g->'items') i;
    if (select count(distinct x) from unnest(names) x) <> cardinality(names) then
      perform public._fail('PT400', 'ชื่อหัวข้อซ้ำกันในกลุ่ม "' || (g->>'title') || '"');
    end if;
  end loop;
  if jsonb_typeof(b->'order') = 'object' then
    for kv in select key, value from jsonb_each(b->'order') loop
      select d into g from jsonb_array_elements(public._ui_defs()) d where d->>'group' = kv.key;
      if g is null then perform public._fail('PT400', 'ไม่รู้จักกลุ่ม: ' || kv.key); end if;
      ord_arr := array(select jsonb_array_elements_text(kv.value));
      keys := array(select e->>0 from jsonb_array_elements(g->'items') e);
      if cardinality(ord_arr) <> cardinality(keys) or (select count(distinct x) from unnest(ord_arr) x) <> cardinality(ord_arr) or not (ord_arr <@ keys) then
        perform public._fail('PT400', 'ลำดับของ "' || (g->>'title') || '" ไม่ครบ/ไม่ถูกต้อง');
      end if;
      new_order := new_order || jsonb_build_object(kv.key, kv.value);
    end loop;
  end if;
  before_v := public._ui_view();
  if jsonb_typeof(b->'labels') = 'object' then
    insert into public.ui_config(key, value) values ('labels', new_labels) on conflict (key) do update set value = excluded.value;
  end if;
  insert into public.ui_config(key, value) values ('order', new_order) on conflict (key) do update set value = excluded.value;
  after_v := public._ui_view();
  perform public._log(u.username, 'UI_CONFIG', 'ui', 'OK', case when before_v = after_v then 'ไม่มีการเปลี่ยนแปลง' else 'แก้ชื่อ/ลำดับหัวข้อ: ' || public._ui_summary() end);
  return after_v;
end $$;


-- ===== 05_prospects.sql =====
-- Sales Force on Supabase -- 05: Prospect (ระยะที่ 2)
-- สเปก: reference/server.cs (CanSeeP, CanDeleteP, ValidateP, NormCo, DupFind, DupBlocks, FilteredP, Kpi, PView และ endpoint /api/prospects*)
-- รันซ้ำได้ (create ... if not exists / create or replace) ไม่ทับข้อมูลเดิม

-- ---------- ตัวช่วยข้อความ / ตัวเลข ----------
-- เทียบเท่า string.Trim() ของ .NET (ตัดช่องว่างทุกแบบรวมถึง tab/ขึ้นบรรทัด/NBSP)
create or replace function public._trim(s text) returns text language sql immutable parallel safe as $$
  select regexp_replace(coalesce(s, ''), '^[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+|[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+$', '', 'g')
$$;

-- เทียบเท่า DigitsOnly: เก็บเฉพาะตัวเลข 0-9
create or replace function public._digits(s text) returns text language sql immutable parallel safe as $$
  select regexp_replace(coalesce(s, ''), '[^0-9]', '', 'g')
$$;

-- เทียบเท่า NormCo: ตัวพิมพ์เล็ก -> ตัดคำนำหน้า/ท้ายชื่อบริษัท -> เหลือเฉพาะตัวอักษร ตัวเลข และสระ/วรรณยุกต์ (ตัดช่องว่างและเครื่องหมายทั้งหมด)
-- คำภาษาอังกฤษตัดเมื่อเป็นคำเต็ม (\b ของ .NET) ซึ่งเขียนด้วย lookbehind/lookahead และระบุช่วงอักขระเองเพื่อไม่ขึ้นกับ locale ของฐานข้อมูล
-- ถ้าแก้ฟังก์ชันนี้ ต้องรัน "update public.prospects set company = company;" เพื่อคำนวณคอลัมน์ co_norm / en_norm ใหม่
create or replace function public._norm_co(s text) returns text language sql immutable parallel safe as $$
  select regexp_replace(
    regexp_replace(lower(coalesce(s, '')),
      'บริษัท|บจก\.?|บมจ\.?|จำกัด|\(?มหาชน\)?|(?<![^\u0001-\u002F\u003A-\u0040\u005B-\u005E\u0060\u007B-\u00A9\u00AB-\u00B4\u00B6-\u00B9\u00BB-\u00BF\u00D7\u00F7\u0E3F\u0E4F\u0E5A\u0E5B\u2000-\u206F\u20A0-\u20CF\u2190-\u2BFF\u3000-\u303F\uFEFF\uFF00-\uFF0F\uFF1A-\uFF20\uFF3B-\uFF40\uFF5B-\uFF65])(co|ltd|company|limited|public|pcl|inc|corp|corporation)(?![^\u0001-\u002F\u003A-\u0040\u005B-\u005E\u0060\u007B-\u00A9\u00AB-\u00B4\u00B6-\u00B9\u00BB-\u00BF\u00D7\u00F7\u0E3F\u0E4F\u0E5A\u0E5B\u2000-\u206F\u20A0-\u20CF\u2190-\u2BFF\u3000-\u303F\uFEFF\uFF00-\uFF0F\uFF1A-\uFF20\uFF3B-\uFF40\uFF5B-\uFF65])\.?',
      '', 'g'),
    '[\u0001-\u002F\u003A-\u0040\u005B-\u0060\u007B-\u00A9\u00AB-\u00B4\u00B6-\u00B9\u00BB-\u00BF\u00D7\u00F7\u0E3F\u0E4F\u0E5A\u0E5B\u2000-\u206F\u20A0-\u20CF\u2190-\u2BFF\u3000-\u303F\uFEFF\uFF00-\uFF0F\uFF1A-\uFF20\uFF3B-\uFF40\uFF5B-\uFF65\U0001F000-\U0001FAFF]',
    '', 'g')
$$;

-- ปัดเศษแบบ Math.Round ของ .NET (ครึ่งหนึ่งปัดไปหาเลขคู่) แล้วตัดศูนย์ท้าย
create or replace function public._rnd(x numeric, d int default 2) returns numeric language sql immutable parallel safe as $$
  select trim_scale(case
    when x is null then 0
    when abs(x * power(10::numeric, d) - trunc(x * power(10::numeric, d))) = 0.5
      then (trunc(x * power(10::numeric, d)) + case when mod(trunc(x * power(10::numeric, d)), 2) = 0 then 0 else sign(x) end) / power(10::numeric, d)
    else round(x, d) end)
$$;

-- แปลงข้อความเป็นตัวเลข/จำนวนเต็ม (คืน null ถ้าแปลงไม่ได้ เหมือน TryParse)
create or replace function public._try_num(s text) returns numeric language plpgsql immutable as $$
begin
  if s is null or btrim(s) = '' then return null; end if;
  return btrim(s)::numeric;
exception when others then return null;
end $$;
create or replace function public._try_int(s text) returns int language plpgsql immutable as $$
begin
  if s is null or btrim(s) !~ '^[+-]?[0-9]+$' then return null; end if;
  return btrim(s)::int;
exception when others then return null;
end $$;

-- ---------- ค่าคงที่ของ Prospect (ตรงกับ server.cs) ----------
create or replace function public._p_months() returns text[] language sql immutable as $$ select array['1','2','3','4','5','6','7','8','9','10','11','12','TBA'] $$;
create or replace function public._p_products() returns text[] language sql stable security definer set search_path = public, pg_temp as $$ select public._m_names('p_product') $$;   -- รวมที่ปิดใช้ (ดีลเดิมยังใช้ได้)
create or replace function public._p_statuses() returns text[] language sql immutable as $$ select array['New Business','Renew Business'] $$;
create or replace function public._p_probs() returns numeric[] language sql immutable as $$ select array[0, 0.25, 0.5, 0.75, 1, -1]::numeric[] $$;   -- -1 = Non-active
create or replace function public._p_lose_reasons() returns text[] language sql immutable as $$ select array['ราคาแพงกว่า','เลือก Broker/เจ้าอื่น','ต่ออายุกับเจ้าเดิมโดยตรง','ลูกค้ายกเลิกโครงการ','เงื่อนไขความคุ้มครองไม่ตรง','อื่นๆ'] $$;
create or replace function public._p_pause_reasons() returns text[] language sql immutable as $$ select array['ลูกค้าเลื่อนการตัดสินใจ','รออนุมัติงบ','รอข้อมูลจากลูกค้า','รอผู้บริหารลูกค้า','อื่นๆ'] $$;
create or replace function public._stage(p numeric) returns text language sql immutable as $$
  select case p when 0 then 'Lose' when 0.25 then 'First Interview' when 0.5 then 'Quotation / Compare' when 0.75 then 'Revise / Negotiate' when 1 then 'Won' when -1 then 'Non-active' else '' end
$$;
create or replace function public._ptext(p numeric) returns text language sql immutable as $$
  select case when p < 0 then 'Non-active' else trim_scale(round(p * 100))::text || '%' end
$$;
create or replace function public._plabel(p numeric) returns text language sql immutable as $$
  select case when p < 0 then 'N/A' else trim_scale(round(p * 100))::text || '%' end
$$;
create or replace function public._effp(p numeric) returns numeric language sql immutable as $$ select greatest(p, 0) $$;   -- Non-active ไม่นำมาคิด FC
-- ดีลที่ต้องมีวันติดตาม/ทบทวน: 25/50/75 และ Non-active (Lose/Won ไม่ต้อง) = "ดีลที่ยังเปิดอยู่"
create or replace function public._tracked(p numeric) returns boolean language sql immutable as $$ select p <> 0 and p <> 1 $$;
create or replace function public._today() returns date language sql stable as $$ select (now() at time zone 'Asia/Bangkok')::date $$;
create or replace function public._fmt_ts(t timestamptz) returns text language sql stable as $$
  select to_char(t at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS')
$$;
-- updatedAt ใช้กันข้อมูลชนกัน (ส่งกลับมาเทียบตอนบันทึก) จึงละเอียดถึงไมโครวินาที
-- ข้อความที่คนอ่าน (ประวัติ audit log ข้อความเตือน) ใช้ DD/MM/YYYY ส่วน API ส่ง YYYY-MM-DD แล้วให้หน้าเว็บจัดรูปแบบ (ระยะที่ 11)
create or replace function public._dmy(d date) returns text language sql immutable as $$ select to_char(d, 'DD/MM/YYYY') $$;
create or replace function public._dmy_ts(t timestamptz) returns text language sql stable as $$ select to_char(t at time zone 'Asia/Bangkok', 'DD/MM/YYYY HH24:MI') $$;
create or replace function public._my(ym text) returns text language sql immutable as $$ select right(ym, 2) || '/' || left(ym, 4) $$;   -- 'YYYY-MM' -> 'MM/YYYY'
-- เหตุผลที่แสดงให้คนอ่าน: "อื่นๆ — รายละเอียด"
create or replace function public._reason_text(p_reason text, p_note text) returns text language sql immutable as $$
  select p_reason || case when coalesce(p_note, '') <> '' then ' — ' || p_note else '' end
$$;
create or replace function public._fmt_ver(t timestamptz) returns text language sql stable as $$
  select to_char(t at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS.US')
$$;
create or replace function public._n0(x numeric) returns text language sql immutable as $$
  select to_char(coalesce(x, 0), 'FM999,999,999,999,990')
$$;

-- ---------- ตาราง ----------
create table if not exists public.insurers (
  name  text primary key,
  ord   int not null default 0
);

alter table public.insurers add column if not exists active boolean not null default true;   -- ระยะที่ 9: ปิดใช้ = ไม่ให้เลือกในดีลใหม่ ดีลเดิมยังอยู่
-- ระยะที่ 11: วิธีเรียงบริษัทประกัน เก็บใน ui_config.insurer_sort: "alpha" = ตามตัวอักษร (A–Z แล้ว ก–ฮ) อัตโนมัติ / "manual" = Admin จัดเอง (ค่าเริ่มต้น)
-- เรียงแล้วเขียนลง ord ทุกหน้าที่อ่าน ord (ฟอร์ม Prospect, หน้านำเข้า) จึงได้ลำดับเดียวกัน เรียกทุกครั้งหลังเพิ่มบริษัท
create or replace function public._ins_mode() returns text language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select value #>> '{}' from public.ui_config where key = 'insurer_sort'), 'manual')
$$;
create or replace function public._ins_resort() returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if public._ins_mode() <> 'alpha' then return; end if;
  update public.insurers i set ord = s.n
    from (select name, row_number() over (order by name collate "und-x-icu", name collate "C") n from public.insurers) s
    where s.name = i.name and i.ord <> s.n;
end $$;

create sequence if not exists public.prospect_seq;

create table if not exists public.prospects (
  id            text primary key,
  seq           bigint not null unique,
  team          text not null references public.teams(name) on update cascade on delete restrict,
  month         text not null default '' check (month = '' or month = any (array['1','2','3','4','5','6','7','8','9','10','11','12','TBA'])),
  company       text not null,
  company_en    text not null default '',
  address_th    text not null default '',
  address_en    text not null default '',
  business_type text not null default '',
  contact_th    text not null default '',
  contact_en    text not null default '',
  tel           text not null default '',
  mobile        text not null default '',
  tax_id        text not null default '',
  products      text not null,
  status        text not null check (status = any (array['New Business','Renew Business'])),
  sales         text not null,
  owner_id      uuid references public.profiles(id) on delete restrict,
  eff_date      date,
  members       int not null default 0 check (members between 0 and 1000000),
  est_premium   numeric not null default 0 check (est_premium between 0 and 1000000000),
  comm_pct      numeric not null default 0 check (comm_pct between 0 and 1),
  insurer_quot  text[] not null default '{}',
  probability   numeric not null check (probability = any (array[0, 0.25, 0.5, 0.75, 1, -1]::numeric[])),
  remark        text not null default '',
  insurer       text,
  updated_by    text,
  updated_at    timestamptz,
  next_action   text not null default '',
  next_date     date,
  reason        text,
  batch         int,
  created_at    timestamptz not null default now(),
  co_norm       text generated always as (public._norm_co(company)) stored,
  en_norm       text generated always as (public._norm_co(company_en)) stored,
  tax_digits    text generated always as (public._digits(tax_id)) stored
);
create index if not exists prospects_team_idx on public.prospects (team);
create index if not exists prospects_owner_idx on public.prospects (owner_id);
create index if not exists prospects_co_norm_idx on public.prospects (co_norm);
create index if not exists prospects_en_norm_idx on public.prospects (en_norm);
create index if not exists prospects_tax_idx on public.prospects (tax_digits);

-- ประวัติการเปลี่ยนแปลงของแต่ละดีล (หน้าจอแสดง 10 รายการล่าสุด)
create table if not exists public.prospect_history (
  id           bigserial primary key,
  prospect_id  text not null references public.prospects(id) on update cascade on delete cascade,
  at           timestamptz not null default now(),
  usr          text not null,
  text         text not null
);
create index if not exists prospect_history_p_idx on public.prospect_history (prospect_id, id desc);

-- ระยะที่ 7: ลบดีลแบบกู้คืนได้ (soft delete) -- ดีลที่ลบถูกย้ายมาเก็บที่นี่พร้อมประวัติ Admin กู้คืนได้
-- เก็บแยกตาราง (ไม่ใช่คอลัมน์ deleted_at) เพื่อให้ทุกหน้าจอ/รายงาน/การนำเข้าที่อ่าน prospects ไม่เห็นดีลที่ลบโดยอัตโนมัติ
alter table public.prospects drop constraint if exists prospects_products_check;   -- ระยะที่ 9: ค่าที่เลือกได้อยู่ใน master_items
create table if not exists public.prospects_trash (
  id          text primary key,
  team        text not null,
  company     text not null,
  deleted_at  timestamptz not null default now(),
  deleted_by  text not null,
  row         jsonb not null,
  history     jsonb not null default '[]'::jsonb
);
alter table public.prospects add column if not exists reason_note text not null default '';   -- ระยะที่ 11: รายละเอียดเมื่อเลือกเหตุผล "อื่นๆ"
alter table public.prospects add column if not exists booking_date date;   -- ระยะที่ 13: วันที่ Booking (บังคับใส่เมื่อ Won)
-- ระยะที่ 14: ต่ออายุ / ไม่ต่ออายุ
alter table public.prospects add column if not exists renewed_from text;                  -- รหัสเคสปีก่อนหน้า (null = ไม่ได้มาจากการต่ออายุ)
alter table public.prospects add column if not exists lost_to text not null default '';   -- Lose: Broker ที่ลูกค้าย้ายไป
alter table public.prospects add column if not exists winback_date date;                  -- Lose: วันตามกลับ (ขึ้นใน "งานวันนี้")
create index if not exists prospects_renewed_from_idx on public.prospects (renewed_from) where renewed_from is not null;
alter table public.prospects_trash add column if not exists remarks jsonb not null default '[]'::jsonb;   -- ระยะที่ 8: Remark ย้อนหลังของดีลที่ลบ
create index if not exists prospects_trash_at_idx on public.prospects_trash (deleted_at desc);
alter table public.prospects_trash enable row level security;
revoke all on public.prospects_trash from anon, authenticated;
-- เปลี่ยนชื่อทีม -> ปรับชื่อทีมของดีลที่ลบด้วย (กู้คืนแล้วยังอยู่ทีมเดิม)
create or replace function public._trash_team_rename() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  update public.prospects_trash set team = new.name, row = jsonb_set(row, '{team}', to_jsonb(new.name)) where team = old.name;
  return null;
end $$;
drop trigger if exists teams_trash_rename on public.teams;
create trigger teams_trash_rename after update of name on public.teams for each row when (old.name is distinct from new.name) execute function public._trash_team_rename();

-- ระยะที่ 8: Remark ย้อนหลังตามวันที่ -- ทุกครั้งที่ข้อความ Remark เปลี่ยน (หน้าจอหรือนำเข้า) เก็บไว้ 1 แถว; prospects.remark = ข้อความล่าสุด
create table if not exists public.prospect_remarks (
  id           bigserial primary key,
  prospect_id  text not null references public.prospects(id) on update cascade on delete cascade,
  at           timestamptz not null default now(),
  usr          text not null,
  text         text not null          -- '' = ลบข้อความ Remark ออก
);
create index if not exists prospect_remarks_p_idx on public.prospect_remarks (prospect_id, id desc);
alter table public.prospect_remarks enable row level security;
revoke all on public.prospect_remarks from anon, authenticated;
revoke all on sequence public.prospect_remarks_id_seq from anon, authenticated;
-- sf.no_remark = 1: ไม่บันทึก (ใช้ตอนกู้คืนดีลและย้อนการนำเข้า ซึ่งคืนค่าเดิม ไม่ใช่การเขียน Remark ใหม่)
create or replace function public._remark_trg() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if coalesce(current_setting('sf.no_remark', true), '') = '1' then return null; end if;
  if (tg_op = 'INSERT' and new.remark <> '') or (tg_op = 'UPDATE' and new.remark is distinct from old.remark) then
    insert into public.prospect_remarks(prospect_id, at, usr, text) values (new.id, coalesce(new.updated_at, now()), coalesce(new.updated_by, 'ระบบ'), new.remark);
  end if;
  return null;
end $$;
drop trigger if exists prospects_remark_log on public.prospects;
create trigger prospects_remark_log after insert or update of remark on public.prospects for each row execute function public._remark_trg();
-- Remark ที่บันทึกไว้ก่อนมีตารางนี้: เริ่มประวัติด้วยข้อความปัจจุบัน (วันที่แก้ไขล่าสุด)
insert into public.prospect_remarks(prospect_id, at, usr, text)
  select p.id, coalesce(p.updated_at, p.created_at), coalesce(p.updated_by, 'ระบบ'), p.remark from public.prospects p
  where p.remark <> '' and not exists (select 1 from public.prospect_remarks r where r.prospect_id = p.id);

alter table public.insurers         enable row level security;
alter table public.prospects        enable row level security;
alter table public.prospect_history enable row level security;
revoke all on public.insurers, public.prospects, public.prospect_history from anon, authenticated;
revoke all on sequence public.prospect_seq, public.prospect_history_id_seq from anon, authenticated;

-- ---------- สิทธิ์ ----------
-- CanSeeP: Admin ทุกดีล / VP, AVP ดีลของทีมที่ Admin ให้สิทธิ์ / M ดีลของทีมตัวเอง / AM, Sale Rep. เฉพาะดีลที่ตัวเองเป็นเจ้าของ
create or replace function public._can_see(u public.profiles, p_team text, p_owner uuid) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select case when u.role = 'Admin' then true
              when u.role in ('VP', 'AVP') then exists (select 1 from public.teams t join public.team_access a on a.team_id = t.id where a.user_id = u.id and t.name = p_team)
              when u.role = 'M' then p_team is not distinct from u.team and u.team is not null
              else p_owner is not null and p_owner = u.id end
$$;
-- ทีมที่ผู้ใช้เลือกบันทึกดีลได้ (ต้องอยู่ในความรับผิดชอบ)
create or replace function public._p_team_ok(u public.profiles, p_team text) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(p_team, '') <> '' and p_team = any (public._scope_teams(u))
$$;
-- ภาพข้อมูลดีลสำหรับ audit log (ก่อน/หลังแก้ไข)
create or replace function public._psnap(p public.prospects) returns jsonb language sql stable as $$
  select to_jsonb(p) - 'co_norm' - 'en_norm' - 'tax_digits'
$$;
-- CanDeleteP: ต้องไม่ใช่ AM / Sale Rep. และเห็นดีลนั้น
create or replace function public._can_delete(u public.profiles, p_team text, p_owner uuid) returns boolean language sql stable as $$
  select not public._is_sales(u.role) and public._can_see(u, p_team, p_owner)
$$;
-- OwnerFor: ผู้รับผิดชอบดีลต้องเป็น M / AM / Sale Rep. ของทีมนั้น อนุมัติแล้ว เปิดใช้งาน และชื่อที่แสดงตรงกัน
create or replace function public._owner_for(p_team text, p_sales text) returns public.profiles language sql stable security definer set search_path = public, pg_temp as $$
  select * from public.profiles x where x.team = p_team and public._team_role(x.role) and not x.pending and x.active and x.name = p_sales
  order by x.username limit 1
$$;

-- ---------- ตัวช่วยที่ระยะที่ 1 เตรียมไว้ (แทนที่ด้วยการนับจริง) ----------
create or replace function public._open_deals(p_username text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select count(*)::int from public.prospects p join public.profiles x on x.id = p.owner_id
  where x.username = p_username and public._tracked(p.probability)
$$;
create or replace function public._team_open_deals(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select count(*)::int from public.prospects p where p.team = p_team and public._tracked(p.probability)
$$;
create or replace function public._team_refs(p_team text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'deals', (select count(*) from public.prospects where team = p_team),
    'openDeals', public._team_open_deals(p_team),
    'targets', 0, 'actuals', 0, 'history', 0,   -- ระยะที่ 3-4 จะแทนที่ (เป้า / ยอดจริง / ประวัติสมาชิก)
    'users', (select count(*) from public.profiles where team = p_team and not pending))
$$;
create or replace function public._team_ref_total(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select ((select count(*) from public.prospects where team = p_team) + (select count(*) from public.profiles where team = p_team and not pending))::int
$$;

-- ---------- มุมมองข้อมูล (PView) ----------
create or replace function public._pview(p public.prospects, u public.profiles) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'id', p.id, 'team', p.team, 'month', p.month, 'company', p.company, 'companyEn', p.company_en, 'addressTh', p.address_th, 'addressEn', p.address_en,
    'businessType', p.business_type, 'contactTh', p.contact_th, 'contactEn', p.contact_en, 'tel', p.tel, 'mobile', p.mobile, 'taxId', p.tax_id,
    'products', p.products, 'status', p.status, 'sales', p.sales, 'effDate', coalesce(to_char(p.eff_date, 'YYYY-MM-DD'), ''), 'members', p.members,
    'estPremium', trim_scale(p.est_premium), 'commPct', trim_scale(p.comm_pct), 'estComm', public._rnd(p.est_premium * p.comm_pct),
    'insurerQuot', to_jsonb(p.insurer_quot), 'probability', p.probability, 'stage', public._stage(p.probability), 'remark', p.remark,
    'fcPrem', public._rnd(p.est_premium * public._effp(p.probability)),
    'fcComm', public._rnd(public._rnd(p.est_premium * p.comm_pct) * public._effp(p.probability)),
    'insurer', p.insurer, 'updatedBy', p.updated_by, 'updatedAt', public._fmt_ver(p.updated_at),
    'nextAction', p.next_action, 'nextDate', coalesce(to_char(p.next_date, 'YYYY-MM-DD'), ''), 'reason', p.reason, 'reasonNote', p.reason_note,
    'bookingDate', coalesce(to_char(p.booking_date, 'YYYY-MM-DD'), ''),
    'lostTo', p.lost_to, 'winbackDate', coalesce(to_char(p.winback_date, 'YYYY-MM-DD'), ''), 'renewedFrom', coalesce(p.renewed_from, ''),
    'renewedTo', coalesce((select n.id from public.prospects n where n.renewed_from = p.id order by n.seq limit 1), ''),
    'history', coalesce((select jsonb_agg(jsonb_build_object('time', public._fmt_ts(h.at), 'user', h.usr, 'text', h.text) order by h.id desc)
                         from (select * from public.prospect_history h where h.prospect_id = p.id order by h.id desc limit 10) h), '[]'::jsonb),
    'tracked', public._tracked(p.probability),
    'canEdit', public._can_see(u, p.team, p.owner_id), 'canDelete', public._can_delete(u, p.team, p.owner_id))
$$;

-- Kpi: จำนวนดีล, EST, FC Premium = EST x %Probability (Non-active = 0), FC Comm., จำนวน Non-active
create or replace function public._kpi(p_rows public.prospects[]) returns jsonb language sql stable as $$
  select jsonb_build_object('deals', count(*), 'estPremium', trim_scale(coalesce(sum(p.est_premium), 0)),
    'fcPremium', public._rnd(sum(p.est_premium * public._effp(p.probability))),
    'fcComm', public._rnd(sum(p.est_premium * p.comm_pct * public._effp(p.probability))),
    'nonActive', count(*) filter (where p.probability < 0))
  from unnest(coalesce(p_rows, '{}')) p
$$;

-- FilteredP: ดีลที่ผู้ใช้เห็นได้ + ตัวกรองจากหน้าจอ (q = query string เป็น jsonb)
create or replace function public._p_filtered(u public.profiles, q jsonb, ignore_month boolean default false, ignore_due boolean default false)
returns setof public.prospects language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_team text := coalesce(q->>'team', ''); v_month text := coalesce(q->>'month', ''); v_prob text := coalesce(q->>'prob', '');
  v_status text := coalesce(q->>'status', ''); v_prod text := coalesce(q->>'products', ''); v_sales text := coalesce(q->>'sales', '');
  v_text text := lower(public._trim(q->>'q')); v_due text := coalesce(q->>'due', ''); pv numeric; t date := public._today();
  v_ey int := public._try_int(q->>'effYear'); v_em int := public._try_int(q->>'effMonth');   -- เดือน/ปีของ Eff. Date (ส่งต่อมาจากหน้าภาพรวม)
begin
  pv := case when v_prob in ('', 'All') then null else public._try_num(v_prob) end;
  return query
    select p.* from public.prospects p
    where public._can_see(u, p.team, p.owner_id)
      and (ignore_due or v_due in ('', 'All') or case v_due
            when 'overdue' then public._tracked(p.probability) and p.next_date is not null and p.next_date < t
            when 'today'   then public._tracked(p.probability) and p.next_date = t
            when 'week'    then public._tracked(p.probability) and p.next_date > t and p.next_date <= t + 7
            when 'nodate'  then public._tracked(p.probability) and p.probability > 0 and p.next_date is null
            else true end)
      and (v_team in ('', 'All') or p.team = v_team)
      and (v_ey is null or extract(year from p.eff_date) = v_ey) and (v_em is null or extract(month from p.eff_date) = v_em)
      and (ignore_month or v_month in ('', 'All') or (case when v_month = '(blank)' then p.month = '' else p.month = v_month end))
      and (pv is null or abs(p.probability - pv) < 1e-9)
      and (v_status in ('', 'All') or p.status = v_status)
      and (v_prod in ('', 'All') or p.products = v_prod)
      and (v_sales in ('', 'All') or p.sales = v_sales)
      and (v_text = '' or strpos(lower(p.company), v_text) > 0 or strpos(lower(p.company_en), v_text) > 0 or strpos(lower(p.contact_th), v_text) > 0
           or strpos(lower(p.contact_en), v_text) > 0 or strpos(lower(p.tax_id), v_text) > 0 or strpos(lower(p.remark), v_text) > 0)
    order by p.seq;
end $$;

-- ---------- ตรวจข้อมูลที่ส่งมา (ValidateP) ----------
create or replace function public._jstr(b jsonb, k text) returns text language sql immutable as $$
  select case when b is null or not (b ? k) or jsonb_typeof(b->k) = 'null' then null else b->>k end
$$;
-- ตัวเลขจาก JSON (รับทั้งตัวเลขและข้อความตัวเลข เหมือน JsonSerializerDefaults.Web) ไม่ส่งมา = 0
create or replace function public._jnum(b jsonb, k text) returns numeric language plpgsql immutable as $$
declare v numeric;
begin
  if b is null or not (b ? k) or jsonb_typeof(b->k) = 'null' then return 0; end if;
  if jsonb_typeof(b->k) not in ('number', 'string') then perform public._fail('PT400', 'ข้อมูลตัวเลขไม่ถูกต้อง: ' || k); end if;
  v := public._try_num(b->>k);
  if v is null or v = 'NaN'::numeric then perform public._fail('PT400', 'ข้อมูลตัวเลขไม่ถูกต้อง: ' || k); end if;
  return v;
end $$;
create or replace function public._jdate(s text, msg text) returns date language plpgsql immutable as $$
begin
  if s is null or s = '' then return null; end if;
  if s !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then perform public._fail('PT400', msg); end if;
  return s::date;
exception when sqlstate 'PT400' then raise;
when others then perform public._fail('PT400', msg); return null;
end $$;

-- คืนแถว prospects ที่ผ่านการตรวจแล้ว (ยังไม่มี id/ทีม/เจ้าของ) หรือ raise PT400 พร้อมข้อความเดียวกับระบบเดิม ตามลำดับเดียวกัน
create or replace function public._p_parse(b jsonb) returns public.prospects language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  r public.prospects; ins text[]; v_company text := public._jstr(b, 'company'); v_month text := public._jstr(b, 'month');
  v_prob numeric; v_est numeric; v_comm numeric; v_mem numeric; v_quot text[]; v_ins text := public._jstr(b, 'insurer'); v_reason text := public._jstr(b, 'reason'); v_note text := public._trim(public._jstr(b, 'reasonNote'));
  v_tel text := coalesce(public._jstr(b, 'tel'), ''); v_mob text := coalesce(public._jstr(b, 'mobile'), ''); v_eff date; v_next date; v_book date;
  tel_re text := '^[0-9+().,#xต่อ\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000-]*$';
begin
  select coalesce(array_agg(name order by ord, name), '{}') into ins from public.insurers;
  v_prob := public._jnum(b, 'probability'); v_est := public._jnum(b, 'estPremium'); v_comm := public._jnum(b, 'commPct'); v_mem := public._jnum(b, 'members');
  if jsonb_typeof(b->'insurerQuot') = 'array' then
    select coalesce(array_agg(x order by o), '{}') into v_quot from (select x, min(o) o from jsonb_array_elements_text(b->'insurerQuot') with ordinality e(x, o) group by x) d;
  elsif b ? 'insurerQuot' and jsonb_typeof(b->'insurerQuot') <> 'null' then perform public._fail('PT400', 'Insurer-Quotations ไม่ถูกต้อง');
  else v_quot := '{}'; end if;

  if public._trim(v_company) = '' or char_length(v_company) > 200 then perform public._fail('PT400', 'กรุณากรอกชื่อบริษัท (ไม่เกิน 200 ตัวอักษร)'); end if;
  if public._jstr(b, 'products') is null or public._jstr(b, 'products') <> all (public._p_products()) then perform public._fail('PT400', 'Products ไม่ถูกต้อง'); end if;
  if public._jstr(b, 'status') is null or public._jstr(b, 'status') <> all (public._p_statuses()) then perform public._fail('PT400', 'Status ไม่ถูกต้อง'); end if;
  if not (coalesce(v_month, '') = '' or v_month = any (public._p_months())) then perform public._fail('PT400', 'Month ไม่ถูกต้อง'); end if;
  select v into r.probability from unnest(public._p_probs()) v where abs(v - v_prob) < 1e-9;
  if r.probability is null then perform public._fail('PT400', '% Probability ต้องเป็น 0/25/50/75/100 หรือ Non-active'); end if;
  if v_est < 0 or v_est > 1000000000 then perform public._fail('PT400', 'EST Premium ไม่ถูกต้อง'); end if;
  if v_comm < 0 or v_comm > 1 then perform public._fail('PT400', 'Comm. % ต้องอยู่ระหว่าง 0-100'); end if;
  if v_mem < 0 or v_mem > 1000000 or v_mem <> trunc(v_mem) then perform public._fail('PT400', 'Member ไม่ถูกต้อง'); end if;
  v_eff := public._jdate(public._jstr(b, 'effDate'), 'Eff. Date ไม่ถูกต้อง');
  if exists (select 1 from unnest(v_quot) x where x <> all (ins)) then perform public._fail('PT400', 'Insurer-Quotations มีค่าที่ไม่อยู่ในรายการ'); end if;
  if coalesce(v_ins, '') <> '' and v_ins <> all (ins) then perform public._fail('PT400', 'Insurer ไม่อยู่ในรายการ'); end if;
  if r.probability = 1 and coalesce(v_ins, '') = '' then perform public._fail('PT400', 'เมื่อเลือก 100% (Won) ต้องเลือก Insurer ที่ปิดการขาย'); end if;
  if r.probability = 1 then   -- ระยะที่ 13
    v_book := public._jdate(public._jstr(b, 'bookingDate'), 'Bookingdate ไม่ถูกต้อง');
    if v_book is null then perform public._fail('PT400', 'เมื่อเลือก 100% (Won) ต้องใส่ Bookingdate'); end if;
  end if;
  if char_length(coalesce(public._jstr(b, 'remark'), '')) > 1000 then perform public._fail('PT400', 'Remark ยาวเกินไป'); end if;
  if char_length(coalesce(public._jstr(b, 'companyEn'), '')) > 200 then perform public._fail('PT400', 'Company (Eng) ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  if char_length(coalesce(public._jstr(b, 'addressTh'), '')) > 500 or char_length(coalesce(public._jstr(b, 'addressEn'), '')) > 500 then perform public._fail('PT400', 'ที่อยู่ยาวเกินไป (ไม่เกิน 500 ตัวอักษร)'); end if;
  if char_length(coalesce(public._jstr(b, 'businessType'), '')) > 200 then perform public._fail('PT400', 'Business Type ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  if char_length(coalesce(public._jstr(b, 'contactTh'), '')) > 200 or char_length(coalesce(public._jstr(b, 'contactEn'), '')) > 200 then perform public._fail('PT400', 'Contact Person ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  if char_length(v_tel) > 50 or char_length(v_mob) > 50 then perform public._fail('PT400', 'เบอร์โทรยาวเกินไป (ไม่เกิน 50 ตัวอักษร)'); end if;
  if v_tel !~ tel_re or v_mob !~ tel_re then perform public._fail('PT400', 'เบอร์โทรใช้ได้เฉพาะตัวเลขและ + - ( ) . , # เว้นวรรค'); end if;
  if public._trim(public._jstr(b, 'taxId')) !~ '^[0-9 -]{0,20}$' then perform public._fail('PT400', 'Tax ID ใช้ได้เฉพาะตัวเลข (ตัวเลขล้วน 13 หลักสำหรับนิติบุคคลไทย)'); end if;
  if char_length(coalesce(public._jstr(b, 'nextAction'), '')) > 200 then perform public._fail('PT400', 'งานที่ต้องทำต่อยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  v_next := public._jdate(public._jstr(b, 'nextDate'), 'วันติดตามครั้งถัดไปไม่ถูกต้อง');
  if r.probability = 0 and coalesce(v_reason, '') <> all (public._p_lose_reasons()) then perform public._fail('PT400', 'เมื่อเลือก 0% (Lose) กรุณาเลือกเหตุผล'); end if;
  if r.probability < 0 and coalesce(v_reason, '') <> all (public._p_pause_reasons()) then perform public._fail('PT400', 'เมื่อเลือก Non-active กรุณาเลือกเหตุผลที่พักไว้'); end if;
  if r.probability <= 0 and v_reason = 'อื่นๆ' then   -- ระยะที่ 11: "อื่นๆ" ต้องบอกว่าคืออะไร
    if v_note = '' then perform public._fail('PT400', 'เลือกเหตุผล "อื่นๆ" ต้องระบุเหตุผลด้วยว่าคืออะไร'); end if;
    if char_length(v_note) > 200 then perform public._fail('PT400', 'เหตุผลยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  end if;

  r.month := coalesce(v_month, ''); r.company := public._trim(v_company); r.products := b->>'products'; r.status := b->>'status';
  r.booking_date := v_book;   -- ไม่ใช่ Won = ว่าง
  r.lost_to := '';            -- ไม่ใช่ Lose = ว่าง (ระยะที่ 14)
  if r.probability = 0 then
    r.lost_to := public._trim(public._jstr(b, 'lostTo'));
    if char_length(r.lost_to) > 200 then perform public._fail('PT400', 'ชื่อ Broker ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
    r.winback_date := public._jdate(public._jstr(b, 'winbackDate'), 'วันตามกลับไม่ถูกต้อง');
  end if;
  r.eff_date := v_eff; r.members := v_mem::int; r.est_premium := v_est; r.comm_pct := v_comm; r.insurer_quot := v_quot;
  r.remark := public._trim(public._jstr(b, 'remark')); r.insurer := nullif(v_ins, '');
  r.next_action := case when public._tracked(r.probability) then public._trim(public._jstr(b, 'nextAction')) else '' end;
  r.next_date := case when public._tracked(r.probability) then v_next else null end;
  r.reason := case when r.probability <= 0 then v_reason else null end;
  r.reason_note := case when r.reason = 'อื่นๆ' then v_note else '' end;
  r.company_en := public._trim(public._jstr(b, 'companyEn')); r.address_th := public._trim(public._jstr(b, 'addressTh')); r.address_en := public._trim(public._jstr(b, 'addressEn'));
  r.business_type := public._trim(public._jstr(b, 'businessType')); r.contact_th := public._trim(public._jstr(b, 'contactTh')); r.contact_en := public._trim(public._jstr(b, 'contactEn'));
  r.tel := public._trim(v_tel); r.mobile := public._trim(v_mob); r.tax_id := public._trim(public._jstr(b, 'taxId'));
  return r;
end $$;

-- ---------- บริษัทซ้ำ (DupFind / DupBlocks / DupView) ----------
-- ซ้ำเมื่อ: ชื่อไทยหรือชื่ออังกฤษที่กรอก (หลังทำ NormCo และยาว >= 3) ตรงกับชื่อไทยหรือชื่ออังกฤษของรายการเดิม หรือ Tax ID (ตัวเลข >= 10 หลัก) ตรงกัน
create or replace function public._dup_find(p_co text, p_en text, p_tax text, p_exclude text)
returns table (id text, seq bigint, team text, sales text, probability numeric, company text, company_en text, owner_id uuid, match_by text[])
language sql stable security definer set search_path = public, pg_temp as $$
  with k as (select public._norm_co(p_co) c1, public._norm_co(p_en) c2, case when length(public._digits(p_tax)) >= 10 then public._digits(p_tax) else '' end tx)
  select p.id, p.seq, p.team, p.sales, p.probability, p.company, p.company_en, p.owner_id,
    array_remove(array[
      case when char_length(k.c1) >= 3 and (k.c1 = p.co_norm or k.c1 = p.en_norm) then 'ชื่อไทยตรงกัน' end,
      case when char_length(k.c2) >= 3 and (k.c2 = p.co_norm or k.c2 = p.en_norm) then 'ชื่ออังกฤษตรงกัน' end,
      case when k.tx <> '' and p.tax_digits = k.tx then 'Tax ID' end], null)
  from public.prospects p, k
  where p.id is distinct from p_exclude
    and ((char_length(k.c1) >= 3 and (k.c1 = p.co_norm or k.c1 = p.en_norm))
      or (char_length(k.c2) >= 3 and (k.c2 = p.co_norm or k.c2 = p.en_norm))
      or (k.tx <> '' and p.tax_digits = k.tx))
  order by p.seq
$$;

-- สรุปผลตรวจซ้ำสำหรับผู้ใช้ u ที่จะบันทึกในทีม p_team
-- กฎบล็อก: บริษัทเดียวกันอยู่กับ "ทีมอื่น" และดีลนั้นยังไม่ Lose (0%) -> บันทึกไม่ได้ / ทีมเดียวกันหรือดีลที่ Lose แล้ว = เตือนและให้ยืนยัน
-- ทีมอื่นเห็นได้เฉพาะ ทีม ผู้ดูแล สถานะ ชื่อบริษัท (ไม่เปิดเผยเบี้ย/Remark/ผู้ติดต่อ และไม่บอกรหัสดีลที่ตัวเองไม่มีสิทธิ์เห็น)
create or replace function public._dup_check(u public.profiles, p_co text, p_en text, p_tax text, p_exclude text, p_team text)
returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with h as (select d.*, row_number() over (order by d.seq) rn, (d.team <> coalesce(p_team, '') and d.probability <> 0) blk from public._dup_find(p_co, p_en, p_tax, p_exclude) d)
  select jsonb_build_object(
    'count', (select count(*) from h),
    'block', coalesce((select bool_or(blk) from h), false),
    'matches', coalesce((select jsonb_agg(jsonb_build_object(
        'id', case when public._can_see(u, h.team, h.owner_id) then h.id end, 'team', h.team, 'sales', h.sales, 'stage', public._stage(h.probability),
        'company', h.company, 'companyEn', h.company_en, 'matchBy', to_jsonb(h.match_by), 'mine', public._can_see(u, h.team, h.owner_id), 'block', h.blk) order by h.rn)
      from h where h.rn <= 8), '[]'::jsonb),
    'ids', coalesce((select string_agg(h.id || '@' || h.team, '; ' order by h.rn) from h where h.rn <= 5), ''),
    'ack', coalesce((select string_agg(h.id || '@' || h.team, ',' order by h.rn) from h where h.rn <= 5), ''),
    'hist', 'บันทึกต่อโดยรับทราบว่าบริษัทซ้ำกับรายการที่มีอยู่: ' || coalesce((select string_agg(h.team || ' (' || h.sales || ')', '; ' order by h.rn) from h where h.rn <= 5), ''))
$$;

-- ตัวเลือกที่ปิดใช้แล้ว (Products / บริษัทประกัน): ดีลเดิมที่ใช้อยู่บันทึกต่อได้ แต่เลือกใหม่ไม่ได้ (ระยะที่ 9)
create or replace function public._p_active_check(r public.prospects, old public.prospects) returns void language plpgsql stable security definer set search_path = public, pg_temp as $$
declare x text;
begin
  if not public._m_ok('p_product', r.products, old.products) then perform public._fail('PT400', 'Products "' || r.products || '" ปิดใช้งานแล้ว — เลือกรายการอื่น'); end if;
  select i.name into x from public.insurers i
    where not i.active and (i.name = r.insurer or i.name = any (r.insurer_quot))
      and i.name is distinct from old.insurer and i.name <> all (coalesce(old.insurer_quot, '{}')) order by i.ord, i.name limit 1;
  if found then perform public._fail('PT400', 'บริษัทประกัน "' || x || '" ปิดใช้งานแล้ว — เลือกบริษัทอื่น'); end if;
end $$;

-- ล็อกการเขียน prospects ทั้งตาราง (กันสองทีมบันทึกบริษัทเดียวกันพร้อมกันจนหลุดกฎบล็อกซ้ำ) -- ปลดเองเมื่อจบธุรกรรม
create or replace function public._p_lock() returns void language sql as $$ select pg_advisory_xact_lock(7261002) $$;

-- ================= API =================
create or replace function public.api_prospects_meta() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object(
    'teams', case when public._teamless(u.role)
      then coalesce((select jsonb_agg(t.name order by t.ord, t.name) from public.teams t
                     where t.active and t.name = any (public._scope_teams(u))
                       and (t.name <> 'AE' or exists (select 1 from public.prospects p where p.team = t.name))), '[]'::jsonb)   -- ทีม AE ไม่ขาย Prospect (GroupOf ในระบบเดิม)
      else jsonb_build_array(u.team) end,
    'months', to_jsonb(public._p_months()), 'products', to_jsonb(public._m_names('p_product', true)), 'productsAll', to_jsonb(public._p_products()), 'statuses', to_jsonb(public._p_statuses()),
    'insurers', coalesce((select jsonb_agg(name order by ord, name) from public.insurers where active), '[]'::jsonb),
    'insurersAll', coalesce((select jsonb_agg(name order by ord, name) from public.insurers), '[]'::jsonb),
    'probabilities', (select jsonb_agg(jsonb_build_object('value', v, 'label', public._plabel(v), 'stage', public._stage(v)) order by o) from unnest(public._p_probs()) with ordinality a(v, o)),
    'loseReasons', to_jsonb(public._p_lose_reasons()), 'pauseReasons', to_jsonb(public._p_pause_reasons()),
    'sales', coalesce((select jsonb_agg(jsonb_build_object('name', x.name, 'team', x.team) order by x.name)
                       from public.profiles x where public._team_role(x.role) and x.team is not null and not x.pending and x.active
                         and ((public._teamless(u.role) and x.team = any (public._scope_teams(u))) or (u.role = 'M' and x.team = u.team) or x.id = u.id)), '[]'::jsonb),
    'canExport', public._can_export(u), 'canRestore', u.role = 'Admin');
end $$;

create or replace function public.api_prospects(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  u public.profiles; v_sort text := coalesce(q->>'sort', ''); v_desc boolean := coalesce(q->>'dir', '') = 'desc';
  v_page int; v_size int; t date := public._today(); total int; items jsonb; kpi jsonb; monthly jsonb; due jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  q := coalesce(q, '{}'::jsonb);
  v_page := greatest(1, coalesce(public._try_int(q->>'page'), 1));
  v_size := least(200, greatest(10, coalesce(nullif(public._try_int(q->>'pageSize'), 0), 50)));
  select count(*), public._kpi(array_agg(f)) into total, kpi from public._p_filtered(u, q) f;
  select coalesce(jsonb_agg(public._pview(s.f, u) order by s.rn), '[]'::jsonb) into items from (
    select f, row_number() over (order by
        case when not v_desc and v_sort = 'estPremium' then f.est_premium end asc, case when v_desc and v_sort = 'estPremium' then f.est_premium end desc,
        case when not v_desc and v_sort = 'company' then f.company end asc, case when v_desc and v_sort = 'company' then f.company end desc,
        case when not v_desc and v_sort = 'probability' then f.probability end asc, case when v_desc and v_sort = 'probability' then f.probability end desc,
        case when not v_desc and v_sort = 'team' then f.team end asc, case when v_desc and v_sort = 'team' then f.team end desc,
        case when not v_desc and v_sort = 'nextDate' then coalesce(to_char(f.next_date, 'YYYY-MM-DD'), '9999') end asc,
        case when v_desc and v_sort = 'nextDate' then coalesce(to_char(f.next_date, 'YYYY-MM-DD'), '9999') end desc,
        case when v_desc and v_sort not in ('estPremium', 'company', 'probability', 'team', 'nextDate') then f.seq end desc,
        f.seq asc) rn
    from public._p_filtered(u, q) f) s
  where s.rn > (v_page - 1) * v_size and s.rn <= v_page * v_size;
  select jsonb_agg(jsonb_build_object('month', case when m = '' then '(blank)' else m end, 'deals', k->'deals', 'estPremium', k->'estPremium', 'fcPremium', k->'fcPremium', 'fcComm', k->'fcComm') order by o)
    into monthly
  from (select m, o, (select public._kpi(array_agg(f)) from public._p_filtered(u, q, true) f where f.month = m) k
        from unnest(public._p_months() || array['']) with ordinality a(m, o)) z;
  select jsonb_build_object(
      'overdue', count(*) filter (where f.next_date < t),
      'today', count(*) filter (where f.next_date = t),
      'week', count(*) filter (where f.next_date > t and f.next_date <= t + 7),
      'nodate', count(*) filter (where f.probability > 0 and f.next_date is null))
    into due from public._p_filtered(u, q, false, true) f where public._tracked(f.probability);
  return jsonb_build_object('total', total, 'page', v_page, 'pageSize', v_size, 'today', to_char(t, 'YYYY-MM-DD'), 'due', due, 'kpi', kpi, 'monthly', monthly, 'items', items);
end $$;

create or replace function public.api_prospects_check_duplicate(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; d jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  d := public._dup_check(u, q->>'company', q->>'companyEn', q->>'taxId', q->>'exclude', case when public._teamless(u.role) then coalesce(q->>'team', '') else coalesce(u.team, '') end);
  return jsonb_build_object('block', d->'block', 'matches', d->'matches');
end $$;

-- "งานวันนี้": ดีลที่ต้องติดตาม (ตามสิทธิ์) แบ่งเป็น เลยกำหนด / วันนี้ / ภายใน 7 วัน / ยังไม่ตั้งวัน
create or replace function public.api_prospects_today() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t date := public._today(); c jsonb; g jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  with tr as (select p.*, case when p.next_date < t then 'overdue' when p.next_date = t then 'today' when p.next_date > t and p.next_date <= t + 7 then 'week'
                               when p.next_date is null and p.probability > 0 then 'nodate' end grp
              from public.prospects p where public._can_see(u, p.team, p.owner_id) and public._tracked(p.probability)),
       r as (select tr.*, row_number() over (partition by grp order by case when grp in ('overdue', 'week') then next_date end, est_premium desc, seq) rn from tr where grp is not null)
  select jsonb_build_object('winback', 0, 'overdue', count(*) filter (where grp = 'overdue'), 'today', count(*) filter (where grp = 'today'),
                            'week', count(*) filter (where grp = 'week'), 'nodate', count(*) filter (where grp = 'nodate')),
         jsonb_build_object(
           'overdue', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'overdue' and r.rn <= 100), '[]'::jsonb),
           'today', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'today' and r.rn <= 100), '[]'::jsonb),
           'week', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'week' and r.rn <= 100), '[]'::jsonb),
           'nodate', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'nodate' and r.rn <= 50), '[]'::jsonb))
    into c, g
  from r join public.prospects p on p.id = r.id;
  -- ระยะที่ 14: ลูกค้าที่ไม่ต่ออายุและถึงวันตามกลับ (หรือภายใน 7 วัน) จนกว่าจะสร้างเคสเสนอใหม่
  select c || jsonb_build_object('winback', count(*)), g || jsonb_build_object('winback', coalesce(jsonb_agg(public._pview(p, u) order by p.winback_date, p.seq) filter (where w.rn <= 100), '[]'::jsonb))
    into c, g
  from (select x.id, row_number() over (order by x.winback_date, x.seq) rn from public.prospects x
        where public._can_see(u, x.team, x.owner_id) and x.probability = 0 and x.winback_date <= t + 7
          and not exists (select 1 from public.prospects n where n.renewed_from = x.id)) w join public.prospects p on p.id = w.id;
  return jsonb_build_object('today', to_char(t, 'YYYY-MM-DD'), 'counts', c, 'groups', g);
end $$;

-- Dashboard: คำนวณจากสูตรเดียวกับตาราง (FC = EST x %Probability, Non-active = 0) ไม่ใช้ค่า FC จาก Excel
create or replace function public._p_agg(p_name text, p_rows public.prospects[], t date) returns jsonb language sql stable as $$
  select jsonb_build_object('name', p_name, 'deals', count(*), 'estPremium', trim_scale(coalesce(sum(p.est_premium), 0)),
    'fcPremium', public._rnd(sum(p.est_premium * public._effp(p.probability))), 'fcComm', public._rnd(sum(p.est_premium * p.comm_pct * public._effp(p.probability))),
    'won', count(*) filter (where p.probability = 1), 'wonPremium', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 1), 0)),
    'lose', count(*) filter (where p.probability = 0),
    'winRate', case when count(*) filter (where p.probability in (0, 1)) > 0
                    then public._rnd(100.0 * count(*) filter (where p.probability = 1) / count(*) filter (where p.probability in (0, 1)), 1) end,
    'overdue', count(*) filter (where public._tracked(p.probability) and p.next_date < t))
  from unnest(coalesce(p_rows, '{}')) p
$$;

-- ระยะที่ 14: สรุปการต่ออายุ นับเคส Status = Renew Business (ต่อแล้ว = Won, ไม่ต่อ = Lose, ที่เหลือ = กำลังติดตาม)
create or replace function public._p_renew_agg(p_name text, p_rows public.prospects[]) returns jsonb language sql stable as $$
  select jsonb_build_object('name', p_name, 'renewed', count(*) filter (where p.probability = 1), 'lost', count(*) filter (where p.probability = 0),
    'pending', count(*) filter (where public._tracked(p.probability)),
    'renewedEst', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 1), 0)), 'lostEst', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 0), 0)),
    'rate', case when count(*) filter (where p.probability in (0, 1)) > 0
                 then public._rnd(100.0 * count(*) filter (where p.probability = 1) / count(*) filter (where p.probability in (0, 1)), 1) end)
  from unnest(coalesce(p_rows, '{}')) p
$$;
create or replace function public._p_renewal(p_rows public.prospects[], p_by text) returns jsonb language sql stable as $$
  with r as (select p from unnest(coalesce(p_rows, '{}')) p where p.status = 'Renew Business'),
       l as (select (p).* from r where (p).probability = 0)
  select jsonb_build_object(
    'total', (select public._p_renew_agg('', array_agg(p)) from r),
    'by', case when p_by is null then '[]'::jsonb else coalesce((select jsonb_agg(public._p_renew_agg(g.k, g.a) order by g.k)
            from (select case when p_by = 'team' then (p).team else (p).sales end k, array_agg(p) a from r group by 1) g), '[]'::jsonb) end,
    'reasons', coalesce((select jsonb_agg(jsonb_build_object('name', g.k, 'deals', g.n, 'est', trim_scale(g.e)) order by g.n desc, g.e desc, g.k)
            from (select coalesce(reason, 'ไม่ระบุ') k, count(*) n, sum(est_premium) e from l group by 1) g), '[]'::jsonb),
    'brokers', coalesce((select jsonb_agg(jsonb_build_object('name', g.k, 'deals', g.n, 'est', trim_scale(g.e)) order by g.n desc, g.e desc, g.k)
            from (select min(lost_to) k, count(*) n, sum(est_premium) e from l where lost_to <> '' group by public._norm_co(lost_to) order by 2 desc, 3 desc limit 10) g), '[]'::jsonb))
$$;

create or replace function public.api_prospects_dashboard(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; v_team text := coalesce(q->>'team', ''); t date := public._today(); v_rows public.prospects[]; v_by text; kpi jsonb; stages jsonb; months jsonb; bd jsonb;
  v_ey int := public._try_int(q->>'effYear'); v_em int := public._try_int(q->>'effMonth'); years jsonb; no_eff int;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  -- ใช้ตัวกรองชุดเดียวกับรายการทั้งหมด (กราฟในแท็บนั้นต้องตรงกับรายการ) ส่วนหน้าภาพรวมส่งมาแค่ทีมกับเดือน/ปี
  select coalesce(array_agg(p order by p.seq), '{}') into v_rows from public._p_filtered(u, coalesce(q, '{}'::jsonb) - 'effYear' - 'effMonth') p;
  -- ระยะที่ 13: กรองเดือน/ปีตาม Eff. Date มีผลกับทุกตัวเลขในหน้า (ปีที่เลือกได้ = ปีที่มีดีลในขอบเขตที่เห็น)
  select coalesce(jsonb_agg(distinct extract(year from p.eff_date)::int) filter (where p.eff_date is not null), '[]'::jsonb), count(*) filter (where p.eff_date is null)
    into years, no_eff from unnest(v_rows) p;
  if v_ey is not null or v_em is not null then
    select coalesce(array_agg(p order by p.seq), '{}') into v_rows from unnest(v_rows) p
    where (v_ey is null or extract(year from p.eff_date) = v_ey) and (v_em is null or extract(month from p.eff_date) = v_em);
  end if;
  select jsonb_build_object(
      'deals', count(*), 'openDeals', count(*) filter (where p.probability > 0 and p.probability < 1),
      'openEst', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability > 0 and p.probability < 1), 0)),
      'openFcPremium', public._rnd(sum(p.est_premium * p.probability) filter (where p.probability > 0 and p.probability < 1)),
      'wonDeals', count(*) filter (where p.probability = 1), 'wonPremium', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 1), 0)),
      'loseDeals', count(*) filter (where p.probability = 0), 'nonActive', count(*) filter (where p.probability < 0),
      'nonActiveEst', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability < 0), 0)),
      'estPremium', trim_scale(coalesce(sum(p.est_premium), 0)), 'fcPremium', public._rnd(sum(p.est_premium * public._effp(p.probability))),
      'fcComm', public._rnd(sum(p.est_premium * p.comm_pct * public._effp(p.probability))),
      'winRate', case when count(*) filter (where p.probability in (0, 1)) > 0
                      then public._rnd(100.0 * count(*) filter (where p.probability = 1) / count(*) filter (where p.probability in (0, 1)), 1) end,
      'overdue', count(*) filter (where public._tracked(p.probability) and p.next_date < t))
    into kpi from unnest(v_rows) p;
  select jsonb_agg(jsonb_build_object('value', v, 'label', public._plabel(v), 'stage', public._stage(v),
           'deals', (select count(*) from unnest(v_rows) p where abs(p.probability - v) < 1e-9),
           'estPremium', (select trim_scale(coalesce(sum(p.est_premium), 0)) from unnest(v_rows) p where abs(p.probability - v) < 1e-9),
           'fcPremium', (select public._rnd(sum(p.est_premium * public._effp(p.probability))) from unnest(v_rows) p where abs(p.probability - v) < 1e-9)) order by o)
    into stages from unnest(array[0.25, 0.5, 0.75, 1, 0, -1]::numeric[]) with ordinality a(v, o);
  -- รายเดือนตาม Eff. Date ('YYYY-MM' เรียงตามเวลา, '(blank)' = ดีลที่ยังไม่ใส่ Eff. Date อยู่ท้ายสุด)
  select coalesce(jsonb_agg(jsonb_build_object('month', coalesce(g.m, '(blank)'), 'deals', g.k->'deals', 'estPremium', g.k->'estPremium', 'fcPremium', g.k->'fcPremium',
                                               'fcComm', g.k->'fcComm', 'wonPremium', g.won) order by g.m nulls last), '[]'::jsonb) into months
  from (select to_char(p.eff_date, 'YYYY-MM') m, public._kpi(array_agg(p)) k, trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 1), 0)) won
        from unnest(v_rows) p group by 1) g;
  v_by := case when public._is_sales(u.role) then null when public._teamless(u.role) and v_team in ('', 'All') then 'team' else 'sales' end;
  if v_by = 'team' then
    select coalesce(jsonb_agg(public._p_agg(g.k, g.a, t) order by g.k), '[]'::jsonb) into bd from (select p.team k, array_agg(p order by p.seq) a from unnest(v_rows) p group by p.team) g;
  elsif v_by = 'sales' then
    select coalesce(jsonb_agg(public._p_agg(g.k, g.a, t) order by g.k), '[]'::jsonb) into bd from (select p.sales k, array_agg(p order by p.seq) a from unnest(v_rows) p group by p.sales) g;
  else bd := '[]'::jsonb; end if;
  return jsonb_build_object('scope', u.role, 'team', case when v_team = '' then 'All' else v_team end, 'by', v_by,
                            'kpi', kpi, 'stages', stages, 'months', months, 'breakdown', bd, 'years', years, 'noEff', no_eff, 'renewal', public._p_renewal(v_rows, v_by),
                            'effYear', v_ey, 'effMonth', v_em);
end $$;

create or replace function public.api_prospect_create(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; o public.profiles; r public.prospects; v_team text; v_sales text; d jsonb; v_seq bigint; v_id text; ack boolean;
  src public.prospects; v_from text := nullif(public._jstr(b, 'renewedFrom'), ''); v_next text;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  b := coalesce(b, '{}'::jsonb);
  perform public._p_lock();
  v_team := case when public._teamless(u.role) then coalesce(public._jstr(b, 'team'), '') else u.team end;
  v_sales := case when public._is_sales(u.role) then u.name else coalesce(public._jstr(b, 'sales'), '') end;
  o := public._owner_for(v_team, v_sales);
  if o.id is null or not public._p_team_ok(u, v_team) or not exists (select 1 from public.teams t where t.name = v_team and t.active) then
    perform public._log(u.username, 'CREATE_PROSPECT', '-', 'DENIED', 'team=' || coalesce(v_team, '') || ' sales=' || coalesce(v_sales, ''));
    return public._deny(403, 'ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์');
  end if;
  -- ระยะที่ 14: เคสต่ออายุ = เคสใหม่ของปีถัดไปที่ผูกกับเคสเดิม โดยเคสเดิมไม่ถูกแก้
  if v_from is not null then
    select * into src from public.prospects where id = v_from;
    if src.id is null or not public._can_see(u, src.team, src.owner_id) then
      perform public._log(u.username, 'CREATE_PROSPECT', v_from, 'DENIED', 'ต่ออายุ');
      return public._deny(404, 'ไม่พบเคสเดิมที่จะต่ออายุ หรือไม่มีสิทธิ์เข้าถึง');
    end if;
    select id into v_next from public.prospects where renewed_from = src.id order by seq limit 1;
    if v_next is not null then return public._deny(409, 'เคส ' || src.id || ' มีเคสปีถัดไปแล้ว: ' || v_next); end if;
  end if;
  r := public._p_parse(b);
  if v_from is not null then
    if src.eff_date is null then perform public._fail('PT400', 'เคสเดิมยังไม่มี Eff. Date — ใส่วันที่ในเคสเดิมก่อนต่ออายุ'); end if;
    if r.eff_date is null or extract(year from r.eff_date) <= extract(year from src.eff_date) then
      perform public._fail('PT400', 'Eff. Date ของเคสต่ออายุต้องอยู่หลังปี ' || extract(year from src.eff_date));
    end if;
  end if;
  perform public._p_active_check(r, null);
  d := public._dup_check(u, public._jstr(b, 'company'), public._jstr(b, 'companyEn'), public._jstr(b, 'taxId'), v_from, v_team);
  if (d->>'block')::boolean then
    perform public._log(u.username, 'CREATE_PROSPECT', '-', 'DUP_BLOCKED', d->>'ids');
    return public._deny(409, 'บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว บันทึกไม่ได้', jsonb_build_object('dup', true, 'block', true, 'matches', d->'matches'));
  end if;
  ack := (d->>'count')::int > 0 and v_from is null;   -- ต่ออายุ: ลูกค้าเดิมของทีมอยู่แล้ว ไม่ต้องถามซ้ำ
  if ack and coalesce(b->'confirmDup', 'false'::jsonb) <> 'true'::jsonb then
    perform public._log(u.username, 'CREATE_PROSPECT', '-', 'DUP_WARNED', d->>'ids');
    return public._deny(409, 'พบบริษัทนี้ในระบบแล้ว', jsonb_build_object('dup', true, 'matches', d->'matches'));
  end if;
  v_seq := nextval('public.prospect_seq');
  v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
  while exists (select 1 from public.prospects where id = v_id) or exists (select 1 from public.prospects_trash where id = v_id) loop
    v_seq := nextval('public.prospect_seq'); v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
  end loop;
  insert into public.prospects(id, seq, team, month, company, company_en, address_th, address_en, business_type, contact_th, contact_en, tel, mobile, tax_id,
      products, status, sales, owner_id, eff_date, members, est_premium, comm_pct, insurer_quot, probability, remark, insurer, updated_by, updated_at, next_action, next_date, reason, reason_note, booking_date,
      renewed_from, lost_to, winback_date)
    values (v_id, v_seq, v_team, r.month, r.company, r.company_en, r.address_th, r.address_en, r.business_type, r.contact_th, r.contact_en, r.tel, r.mobile, r.tax_id,
      r.products, r.status, v_sales, o.id, r.eff_date, r.members, r.est_premium, r.comm_pct, r.insurer_quot, r.probability, r.remark, r.insurer, u.name, now(), r.next_action, r.next_date, r.reason, r.reason_note, r.booking_date,
      v_from, r.lost_to, r.winback_date)
    returning * into r;
  insert into public.prospect_history(prospect_id, usr, text) values (r.id, u.name, 'สร้างรายการ (' || public._ptext(r.probability) || ')' || case when r.reason is not null then ' · เหตุผล: ' || public._reason_text(r.reason, r.reason_note) else '' end
    || case when r.booking_date is not null then ' · Bookingdate ' || public._dmy(r.booking_date) else '' end);
  if ack then insert into public.prospect_history(prospect_id, usr, text) values (r.id, u.name, d->>'hist'); end if;
  if v_from is not null then
    insert into public.prospect_history(prospect_id, usr, text) values
      (r.id, u.name, 'ต่อจากเคส ' || src.id || ' (Eff. Date ' || public._dmy(src.eff_date) || ')'),
      (src.id, u.name, case when r.probability = 0 then 'ไม่ต่ออายุปี ' else 'สร้างเคสปี ' end || extract(year from r.eff_date) || ': ' || r.id);
  end if;
  perform public._log_change(u.username, 'CREATE_PROSPECT', r.id, case when ack then 'OK_DUP_ACK' else 'OK' end,
                      case when ack then r.company || ' | ซ้ำกับ ' || (d->>'ids') when v_from is not null then r.company || ' | ต่อจาก ' || v_from else r.company end, null, public._psnap(r));
  return public._pview(r, u);
end $$;

create or replace function public.api_prospect_update(p_id text, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  u public.profiles; old public.prospects; r public.prospects; o public.profiles; v_team text; v_sales text; v_owner uuid; d jsonb; ack boolean := false;
  ch text[] := '{}'; hi text[] := '{}'; h text;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  b := coalesce(b, '{}'::jsonb);
  perform public._p_lock();
  select * into old from public.prospects where id = p_id for update;
  if old.id is null or not public._can_see(u, old.team, old.owner_id) then
    perform public._log(u.username, 'UPDATE_PROSPECT', coalesce(p_id, ''), 'DENIED');
    return public._deny(404, 'ไม่พบรายการ หรือไม่มีสิทธิ์เข้าถึง');
  end if;
  v_team := case when public._teamless(u.role) and coalesce(public._jstr(b, 'team'), '') <> '' then b->>'team' else old.team end;
  if v_team <> old.team and not public._p_team_ok(u, v_team) then perform public._fail('PT403', 'ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์'); end if;
  v_sales := case when public._is_sales(u.role) or coalesce(public._jstr(b, 'sales'), '') = '' then old.sales else b->>'sales' end;
  v_owner := old.owner_id;
  if v_sales <> old.sales or v_team <> old.team then
    o := public._owner_for(v_team, v_sales);
    if o.id is null then perform public._fail('PT403', 'ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์'); end if;
    v_owner := o.id;
  end if;
  r := public._p_parse(b);
  perform public._p_active_check(r, old);
  -- ดีลที่ปิดแล้วของคนที่ถูกลบออกจากระบบ: จะเปิดใหม่ต้องมีผู้รับผิดชอบที่ยังใช้งานอยู่
  if v_owner = old.owner_id and public._tracked(r.probability) and exists (select 1 from public.profiles z where z.id = v_owner and z.deleted_at is not null) then
    o := public._owner_for(v_team, v_sales);
    if o.id is null then perform public._fail('PT400', 'ผู้รับผิดชอบเดิม (' || old.sales || ') ถูกลบออกจากระบบแล้ว — เลือก Sales คนใหม่ก่อนเปิดดีลนี้อีกครั้ง'); end if;
    v_owner := o.id;
  end if;
  -- กันข้อมูลชนกัน: หน้าจอที่ส่งมาเป็นเวอร์ชันเก่ากว่าที่บันทึกล่าสุด -> ปฏิเสธ
  if public._jstr(b, 'updatedAt') is not null and b->>'updatedAt' <> coalesce(public._fmt_ver(old.updated_at), '') then
    perform public._log(u.username, 'UPDATE_PROSPECT', p_id, 'CONFLICT');
    return public._deny(409, 'รายการนี้ถูกแก้ไขโดย ' || coalesce(old.updated_by, '') || ' ไปก่อนหน้า กรุณารีเฟรชหน้าแล้วลองใหม่');
  end if;
  -- ตรวจซ้ำเฉพาะเมื่อแก้ชื่อไทย/ชื่ออังกฤษ/Tax ID (เหมือนระบบเดิม)
  if public._norm_co(public._jstr(b, 'company')) <> old.co_norm or public._norm_co(public._jstr(b, 'companyEn')) <> old.en_norm
     or public._digits(public._jstr(b, 'taxId')) <> old.tax_digits then
    d := public._dup_check(u, public._jstr(b, 'company'), public._jstr(b, 'companyEn'), public._jstr(b, 'taxId'), p_id, v_team);
    if (d->>'block')::boolean then
      perform public._log(u.username, 'UPDATE_PROSPECT', p_id, 'DUP_BLOCKED', d->>'ids');
      return public._deny(409, 'บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว บันทึกไม่ได้', jsonb_build_object('dup', true, 'block', true, 'matches', d->'matches'));
    end if;
    ack := (d->>'count')::int > 0;
    if ack and coalesce(b->'confirmDup', 'false'::jsonb) <> 'true'::jsonb then
      perform public._log(u.username, 'UPDATE_PROSPECT', p_id, 'DUP_WARNED', d->>'ids');
      return public._deny(409, 'พบบริษัทนี้ในระบบแล้ว', jsonb_build_object('dup', true, 'matches', d->'matches'));
    end if;
  end if;
  if old.probability <> r.probability then
    ch := ch || ('prob ' || public._ptext(old.probability) || '->' || public._ptext(r.probability));
    hi := hi || ('สถานะ ' || public._ptext(old.probability) || ' → ' || public._ptext(r.probability) || ' (' || public._stage(r.probability) || ')');
  end if;
  if old.est_premium <> r.est_premium then
    ch := ch || ('prem ' || public._n0(old.est_premium) || '->' || public._n0(r.est_premium));
    hi := hi || ('EST Premium ' || public._n0(old.est_premium) || ' → ' || public._n0(r.est_premium));
  end if;
  if old.sales <> v_sales then
    ch := ch || ('sales ' || old.sales || '->' || v_sales);
    hi := hi || ('เปลี่ยนผู้รับผิดชอบ ' || old.sales || ' → ' || v_sales);
  end if;
  if old.next_date is distinct from r.next_date and r.next_date is not null then
    hi := hi || ('ตั้งวันติดตาม ' || public._dmy(r.next_date) || case when r.next_action <> '' then ' · ' || r.next_action else '' end);
  end if;
  if (old.reason is distinct from r.reason or old.reason_note <> r.reason_note) and r.reason is not null then hi := hi || ('เหตุผล: ' || public._reason_text(r.reason, r.reason_note)); end if;
  if old.booking_date is distinct from r.booking_date and r.booking_date is not null then hi := hi || ('Bookingdate ' || public._dmy(r.booking_date)); end if;
  if old.lost_to <> r.lost_to and r.lost_to <> '' then hi := hi || ('ย้ายไป Broker: ' || r.lost_to); end if;
  if old.winback_date is distinct from r.winback_date and r.winback_date is not null then hi := hi || ('ตั้งวันตามกลับ ' || public._dmy(r.winback_date)); end if;
  if ack then hi := hi || (d->>'hist'); ch := ch || ('dup-ack ' || (d->>'ack')); end if;
  update public.prospects set team = v_team, sales = v_sales, owner_id = v_owner, month = r.month, company = r.company, products = r.products, status = r.status,
      eff_date = r.eff_date, members = r.members, est_premium = r.est_premium, comm_pct = r.comm_pct, insurer_quot = r.insurer_quot, probability = r.probability,
      remark = r.remark, insurer = r.insurer, updated_by = u.name, updated_at = now(), next_action = r.next_action, next_date = r.next_date, reason = r.reason, reason_note = r.reason_note, booking_date = r.booking_date, lost_to = r.lost_to, winback_date = r.winback_date,
      company_en = r.company_en, address_th = r.address_th, address_en = r.address_en, business_type = r.business_type, contact_th = r.contact_th,
      contact_en = r.contact_en, tel = r.tel, mobile = r.mobile, tax_id = r.tax_id
    where id = p_id returning * into r;
  foreach h in array hi loop insert into public.prospect_history(prospect_id, usr, text) values (p_id, u.name, h); end loop;
  perform public._log_change(u.username, 'UPDATE_PROSPECT', p_id, 'OK', array_to_string(ch, '; '), public._psnap(old), public._psnap(r));
  return public._pview(r, u);
end $$;

create or replace function public.api_prospect_delete(p_id text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; p public.prospects;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  perform public._p_lock();
  select * into p from public.prospects where id = p_id for update;
  if p.id is null or not public._can_see(u, p.team, p.owner_id) then
    perform public._log(u.username, 'DELETE_PROSPECT', coalesce(p_id, ''), 'DENIED');
    return public._deny(404, 'ไม่พบรายการ หรือไม่มีสิทธิ์เข้าถึง');
  end if;
  if not public._can_delete(u, p.team, p.owner_id) then
    perform public._log(u.username, 'DELETE_PROSPECT', p_id, 'DENIED');
    return public._deny(403, 'AM / Sale Rep. ลบรายการไม่ได้ ให้ติดต่อ M ของทีม');
  end if;
  -- ลบแบบกู้คืนได้: ย้ายดีลและประวัติไปเก็บที่ prospects_trash แล้วจึงลบออกจาก prospects
  insert into public.prospects_trash(id, team, company, deleted_by, row, history, remarks)
    values (p.id, p.team, p.company, u.username, public._psnap(p),
            coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'at', h.at, 'usr', h.usr, 'text', h.text) order by h.id)
                      from public.prospect_history h where h.prospect_id = p.id), '[]'::jsonb),
            coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'at', m.at, 'usr', m.usr, 'text', m.text) order by m.id)
                      from public.prospect_remarks m where m.prospect_id = p.id), '[]'::jsonb))
    on conflict (id) do update set team = excluded.team, company = excluded.company, deleted_at = now(), deleted_by = excluded.deleted_by,
                                   row = excluded.row, history = excluded.history, remarks = excluded.remarks;
  delete from public.prospects where id = p_id;
  perform public._log_change(u.username, 'DELETE_PROSPECT', p_id, 'OK', p.company || ' (ลบแบบกู้คืนได้)', public._psnap(p), null);
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Export CSV (เฉพาะคนที่ Admin ให้สิทธิ์ ระยะที่ 10 -- ได้เฉพาะดีลที่คนนั้นมองเห็น) ----------
create or replace function public._csv_cell(v text) returns text language sql immutable as $$
  select '"' || replace(case when coalesce(v, '') <> '' and left(v, 1) = any (array['=', '+', '-', '@', E'\t', E'\r']) then '''' || v else coalesce(v, '') end, '"', '""') || '"'
$$;
create or replace function public.api_prospects_export(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; body text; n int;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if not public._can_export(u) then
    perform public._log(u.username, 'EXPORT', 'prospect', 'DENIED');
    return public._deny(403, 'ไม่มีสิทธิ์ Export ข้อมูล — ให้ Admin เปิดสิทธิ์ที่ จัดการสิทธิ์ > สิทธิ์ Export');
  end if;
  select count(*), coalesce(string_agg(
      (select string_agg(public._csv_cell(c), ',' order by o) from unnest(array[
        p.team, p.month, p.company, p.company_en, p.address_th, p.address_en, p.business_type, p.contact_th, p.contact_en, p.tel, p.mobile, p.tax_id,
        p.products, p.status, p.sales, coalesce(to_char(p.eff_date, 'YYYY-MM-DD'), ''), p.members::text, trim_scale(p.est_premium)::text, trim_scale(p.comm_pct)::text,
        trim_scale(p.est_premium * p.comm_pct)::text, array_to_string(p.insurer_quot, '/'),
        case when p.probability < 0 then 'Non-active' else trim_scale(p.probability)::text end, public._stage(p.probability), p.remark, p.next_action,
        coalesce(to_char(p.next_date, 'YYYY-MM-DD'), ''), p.reason, p.reason_note, trim_scale(p.est_premium * public._effp(p.probability))::text,
        trim_scale(p.est_premium * p.comm_pct * public._effp(p.probability))::text, p.insurer, coalesce(to_char(p.booking_date, 'YYYY-MM-DD'), ''),
        p.lost_to, coalesce(to_char(p.winback_date, 'YYYY-MM-DD'), ''), p.renewed_from]) with ordinality a(c, o)) || E'\r\n', '' order by p.seq), '')
    into n, body from public._p_filtered(u, coalesce(q, '{}'::jsonb)) p;
  perform public._log(u.username, 'EXPORT', 'prospect', 'OK', n || ' rows');
  return jsonb_build_object('filename', 'prospects.csv', 'csv', chr(65279)
    || 'Team,Month,Company (TH),Company (Eng),Address (TH),Address (Eng),Business Type,Contact Person (TH),Contact Person (Eng),Tel,Mobile,Tax ID,Products,Status,Sales,Eff. Date,Member,EST Premium,Comm. %,EST Comm.,Insurer - Quotations,% Probability,Stage,Remark / Action,Next Action,Next Date,Reason,Reason Detail,FC Prem,FC Comm.,Insurer,Bookingdate,Lost To Broker,Win-back Date,Renewed From'
    || E'\r\n' || body);
end $$;

-- ---------- ระยะที่ 7: ดีลที่ถูกลบ / กู้คืน (เฉพาะ Admin) ----------
create or replace function public.api_admin_prospects_trash() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if u.role <> 'Admin' then
    perform public._log(u.username, 'PROSPECT_TRASH', '-', 'DENIED');
    return public._deny(403, 'ดูดีลที่ถูกลบได้เฉพาะ Admin');
  end if;
  return jsonb_build_object('items', coalesce((select jsonb_agg(jsonb_build_object(
      'id', x.id, 'team', x.team, 'company', x.company, 'sales', x.row->>'sales', 'products', x.row->>'products', 'status', x.row->>'status',
      'probability', (x.row->>'probability')::numeric, 'stage', public._stage((x.row->>'probability')::numeric), 'estPremium', (x.row->>'est_premium')::numeric,
      'deletedAt', public._fmt_ts(x.deleted_at), 'deletedBy', coalesce((select p.name from public.profiles p where p.username = x.deleted_by), x.deleted_by))
    order by x.deleted_at desc, x.id) from (select * from public.prospects_trash order by deleted_at desc limit 500) x), '[]'::jsonb));
end $$;

create or replace function public.api_admin_prospect_restore(p_id text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; x public.prospects_trash; r public.prospects; d jsonb;
begin
  u := public._me();
  if u.role <> 'Admin' then
    perform public._log(u.username, 'RESTORE_PROSPECT', coalesce(p_id, ''), 'DENIED');
    return public._deny(403, 'กู้คืนดีลได้เฉพาะ Admin');
  end if;
  perform public._p_lock();
  select * into x from public.prospects_trash where id = p_id for update;
  if not found then perform public._fail('PT404', 'ไม่พบรายการที่ถูกลบ'); end if;
  if exists (select 1 from public.prospects where id = x.id) then perform public._fail('PT409', 'มีดีลรหัส ' || x.id || ' อยู่ในระบบแล้ว'); end if;
  if not exists (select 1 from public.teams where name = x.team) then
    perform public._fail('PT409', 'กู้คืนไม่ได้: ทีม ' || x.team || ' ถูกลบไปแล้ว');
  end if;
  d := public._dup_check(u, x.row->>'company', x.row->>'company_en', x.row->>'tax_id', null, x.team);
  if (d->>'block')::boolean then
    perform public._log(u.username, 'RESTORE_PROSPECT', p_id, 'DUP_BLOCKED', d->>'ids');
    return public._deny(409, 'กู้คืนไม่ได้: บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว', jsonb_build_object('dup', true, 'block', true, 'matches', d->'matches'));
  end if;
  perform set_config('sf.no_remark', '1', true);
  insert into public.prospects(id, seq, team, month, company, company_en, address_th, address_en, business_type, contact_th, contact_en, tel, mobile, tax_id,
      products, status, sales, owner_id, eff_date, members, est_premium, comm_pct, insurer_quot, probability, remark, insurer, updated_by, updated_at,
      next_action, next_date, reason, reason_note, booking_date, renewed_from, lost_to, winback_date, batch, created_at)
    select j.id, j.seq, j.team, j.month, j.company, j.company_en, j.address_th, j.address_en, j.business_type, j.contact_th, j.contact_en, j.tel, j.mobile, j.tax_id,
      j.products, j.status, j.sales, case when exists (select 1 from public.profiles z where z.id = j.owner_id and z.deleted_at is null) then j.owner_id end,
      j.eff_date, j.members, j.est_premium, j.comm_pct, j.insurer_quot, j.probability, j.remark, j.insurer, u.name, now(),
      j.next_action, j.next_date, j.reason, coalesce(j.reason_note, ''), j.booking_date,
      case when not exists (select 1 from public.prospects n where n.renewed_from = j.renewed_from) then j.renewed_from end, coalesce(j.lost_to, ''), j.winback_date, null, j.created_at
    from jsonb_populate_record(null::public.prospects, x.row - 'co_norm' - 'en_norm' - 'tax_digits') j
    returning * into r;
  perform set_config('sf.no_remark', '', true);
  insert into public.prospect_remarks(id, prospect_id, at, usr, text)
    select m.id, r.id, m.at, m.usr, m.text from jsonb_to_recordset(x.remarks) m(id bigint, at timestamptz, usr text, text text)
    where not exists (select 1 from public.prospect_remarks z where z.id = m.id);
  insert into public.prospect_history(id, prospect_id, at, usr, text)
    select h.id, r.id, h.at, h.usr, h.text from jsonb_to_recordset(x.history) h(id bigint, at timestamptz, usr text, text text)
    where not exists (select 1 from public.prospect_history z where z.id = h.id);
  insert into public.prospect_history(prospect_id, usr, text) values (r.id, u.name, 'กู้คืนรายการที่ถูกลบ (ลบเมื่อ ' || public._dmy_ts(x.deleted_at) || ')');
  delete from public.prospects_trash where id = x.id;
  perform public._log_change(u.username, 'RESTORE_PROSPECT', r.id, 'OK', r.company, null, public._psnap(r));
  return public._pview(r, u);
end $$;

-- ---------- ระยะที่ 8: Remark ย้อนหลังตามวันที่ ----------
-- คืน Remark ทุกครั้งที่บันทึก (ล่าสุดก่อน) + การเปลี่ยนแปลงอื่นของดีล ให้ปฏิทินในหน้าจอแสดงตามวัน (วันที่ตามเวลาไทย)
create or replace function public.api_prospect_remarks(p_id text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; p public.prospects;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into p from public.prospects where id = p_id;
  if p.id is null or not public._can_see(u, p.team, p.owner_id) then
    perform public._log(u.username, 'VIEW_REMARKS', coalesce(p_id, ''), 'DENIED');
    return public._deny(404, 'ไม่พบรายการ หรือไม่มีสิทธิ์เข้าถึง');
  end if;
  return jsonb_build_object('id', p.id, 'today', to_char(public._today(), 'YYYY-MM-DD'),
    'remarks', coalesce((select jsonb_agg(jsonb_build_object('date', to_char(m.at at time zone 'Asia/Bangkok', 'YYYY-MM-DD'), 'time', to_char(m.at at time zone 'Asia/Bangkok', 'HH24:MI'),
                                                             'user', m.usr, 'text', m.text) order by m.at desc, m.id desc)
                         from public.prospect_remarks m where m.prospect_id = p.id), '[]'::jsonb),
    'activity', coalesce((select jsonb_agg(jsonb_build_object('date', to_char(h.at at time zone 'Asia/Bangkok', 'YYYY-MM-DD'), 'time', to_char(h.at at time zone 'Asia/Bangkok', 'HH24:MI'),
                                                              'user', h.usr, 'text', h.text) order by h.at desc, h.id desc)
                          from public.prospect_history h where h.prospect_id = p.id), '[]'::jsonb));
end $$;


-- ===== 06_budget.sql =====
-- Sales Force on Supabase -- 06: Budget (เป้าทีม / เป้ารายบุคคล / ยอดจริง / ผลงาน) + ประวัติสมาชิกทีม
-- สเปก: reference/server.cs ส่วน "/api/bgt/*" และ MembersOf / MembersInPeriod / Reconcile
-- ทุกฟังก์ชัน api_bgt_* คืน jsonb รูปแบบเดียวกับ endpoint เดิม (camelCase)
-- การปัดเศษ: ระบบเดิมใช้ R2 = Math.Round(v, 2, MidpointRounding.AwayFromZero) ซึ่งตรงกับ round() ของ Postgres

-- ---------- ค่าคงที่ ----------
-- Product / Division มาจาก master_items (ระยะที่ 9) รวมรายการที่ปิดใช้ เพื่อให้ยอดเดิมยังอยู่ในรายงาน
create or replace function public._bgt_products() returns text[] language sql stable security definer set search_path = public, pg_temp as $$ select public._m_names('bgt_product') $$;
create or replace function public._bgt_biz() returns text[] language sql immutable as $$ select array['NB', 'RW'] $$;
create or replace function public._bgt_divisions() returns text[] language sql stable security definer set search_path = public, pg_temp as $$ select public._m_names('division') $$;

-- ---------- ตาราง ----------
create sequence if not exists public.budget_target_seq;
create sequence if not exists public.budget_actual_seq;
create sequence if not exists public.budget_ind_seq;

-- เป้าทีม: 1 แถว = ปี × ทีม × Product × NB/RW มีเป้า Premium/Commission 12 เดือน
create table if not exists public.budget_targets (
  id          text primary key,
  year        int  not null check (year between 2024 and 2040),
  team        text not null references public.teams(name) on update cascade on delete restrict,
  product     text not null,
  biz         text not null check (biz in ('NB', 'RW')),
  prem        numeric[] not null check (cardinality(prem) = 12),
  comm        numeric[] not null check (cardinality(comm) = 12),
  updated_by  text,
  updated_at  timestamptz,
  created_at  timestamptz not null default now(),
  unique (year, team, product, biz)
);
alter table public.budget_targets drop constraint if exists budget_targets_product_check;
create index if not exists budget_targets_team_idx on public.budget_targets(team);

-- ยอดจริง: 1 แถว = ปี × เดือน × ทีม × สมาชิก × Product × NB/RW (ช่องว่าง = null ต่างจาก 0)
create table if not exists public.budget_actuals (
  id          text primary key,
  year        int  not null check (year between 2024 and 2040),
  month       int  not null check (month between 1 and 12),
  team        text not null references public.teams(name) on update cascade on delete restrict,
  member_id   uuid not null references public.profiles(id) on delete restrict,
  product     text not null,
  biz         text not null check (biz in ('NB', 'RW')),
  prem        numeric,
  comm        numeric,
  remark      text not null default '',
  updated_by  text not null default '',
  updated_at  timestamptz,
  sample      boolean not null default false,
  created_at  timestamptz not null default now(),
  unique (year, month, team, member_id, product, biz)
);
create index if not exists budget_actuals_team_idx on public.budget_actuals(team, year, month);
create index if not exists budget_actuals_member_idx on public.budget_actuals(member_id);

-- เป้ารายบุคคล (ไม่บังคับ): 1 แถว = ปี × สมาชิก
create table if not exists public.budget_ind_targets (
  id          text primary key,
  year        int  not null check (year between 2024 and 2040),
  member_id   uuid not null references public.profiles(id) on delete restrict,
  prem        numeric[] not null check (cardinality(prem) = 12),
  comm        numeric[] not null check (cardinality(comm) = 12),
  sample      boolean not null default false,
  updated_by  text,
  updated_at  timestamptz,
  created_at  timestamptz not null default now(),
  unique (year, member_id)
);
create index if not exists budget_ind_targets_member_idx on public.budget_ind_targets(member_id);

-- ประวัติสมาชิก (AM / Sale Rep.) และ M ของทีม (เดิม: hists) -- from_ym/to_ym = 'YYYY-MM' เทียบแบบตัวอักษร (collate "C")
create table if not exists public.member_history (
  id       bigserial primary key,
  kind     text not null check (kind in ('member', 'manager')),
  user_id  uuid not null references public.profiles(id) on delete cascade,
  team     text not null references public.teams(name) on update cascade on delete restrict,
  from_ym  text collate "C" not null check (from_ym ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  to_ym    text collate "C" check (to_ym ~ '^[0-9]{4}-(0[1-9]|1[0-2])$')
);
create index if not exists member_history_user_idx on public.member_history(user_id, kind);
create index if not exists member_history_team_idx on public.member_history(team);

-- ---------- ประวัติสมาชิก (CloseHist / Reconcile / EffHists) ----------
create or replace function public._ym(y int, m int) returns text language sql immutable as $$
  select lpad(y::text, 4, '0') || '-' || lpad(m::text, 2, '0')
$$;
create or replace function public._prev_ym(ym text) returns text language sql immutable as $$
  select to_char((ym || '-01')::date - interval '1 month', 'YYYY-MM')
$$;
create or replace function public._cur_ym() returns text language sql stable as $$ select to_char(public._today(), 'YYYY-MM') $$;

create or replace function public._close_hist(p_kind text, p_user uuid, p_last text) returns void language sql security definer set search_path = public, pg_temp as $$
  delete from public.member_history where kind = p_kind and user_id = p_user and to_ym is null and from_ym > (p_last collate "C");
  update public.member_history set to_ym = p_last where kind = p_kind and user_id = p_user and to_ym is null;
$$;

-- ให้ประวัติตรงกับ Role+Team ปัจจุบัน (บัญชีที่เคยมีประวัติแล้วจะเริ่มช่วงใหม่ที่เดือน p_ym, บัญชีใหม่เริ่ม 2000-01)
create or replace function public._reconcile(p_user uuid, p_role text, p_team text, p_pending boolean, p_ym text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare k text; want boolean; o public.member_history; has_open boolean;
begin
  foreach k in array array['member', 'manager'] loop
    want := (case k when 'member' then public._is_sales(p_role) else p_role = 'M' end) and p_team is not null and not p_pending;
    select * into o from public.member_history where kind = k and user_id = p_user and to_ym is null order by id limit 1;
    has_open := found;
    if has_open and (not want or o.team <> p_team) then
      perform public._close_hist(k, p_user, public._prev_ym(p_ym));
      has_open := false;
    end if;
    if want and not has_open then
      insert into public.member_history(kind, user_id, team, from_ym)
      values (k, p_user, p_team, case when exists (select 1 from public.member_history where kind = k and user_id = p_user) then p_ym else '2000-01' end);
    end if;
  end loop;
end $$;

-- ทุกครั้งที่ Role / Team / สถานะรออนุมัติ ของผู้ใช้เปลี่ยน ให้ Reconcile (เดิมเรียกในทุกจุดที่แก้ผู้ใช้)
-- ยกเว้นการเปลี่ยนชื่อทีม (cascade จาก teams) เพราะประวัติเปลี่ยนชื่อทีมตามไปเองผ่าน foreign key
create or replace function public._profiles_hist_trg() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if tg_op = 'UPDATE' and old.role = new.role and old.pending = new.pending and old.team is not null and new.team is not null
     and old.team <> new.team and not exists (select 1 from public.teams where name = old.team) then
    return null;
  end if;
  perform public._reconcile(new.id, new.role, new.team, new.pending, public._cur_ym());
  return null;
end $$;
drop trigger if exists profiles_hist on public.profiles;
create trigger profiles_hist after insert or update of role, team, pending on public.profiles
  for each row execute function public._profiles_hist_trg();

-- ครั้งแรก (ยังไม่มีประวัติเลย): สร้างประวัติให้ผู้ใช้ที่มีทีมอยู่แล้ว (เดิม: if (hists.Count == 0) ... Reconcile)
do $$
begin
  if not exists (select 1 from public.member_history) then
    perform public._reconcile(p.id, p.role, p.team, p.pending, public._cur_ym()) from public.profiles p where p.team is not null and not p.pending;
  end if;
end $$;

-- ประวัติที่มีผล (07_team_moves.sql แทนที่ให้รวมการย้ายทีมล่วงหน้าที่ยังไม่ถึงเดือนที่มีผล)
create or replace function public._eff_hists() returns table(kind text, user_id uuid, team text, from_ym text, to_ym text)
language sql stable security definer set search_path = public, pg_temp as $$
  select h.kind, h.user_id, h.team, h.from_ym, h.to_ym from public.member_history h
$$;

-- สมาชิกของทีมในเดือนนั้น: มีประวัติครอบคลุมเดือน + ไม่รออนุมัติ + (ยังใช้งาน หรือมียอดของทีมนั้นในเดือนนั้น)
create or replace function public._bgt_members_of(p_team text, p_year int, p_month int) returns setof public.profiles
language sql stable security definer set search_path = public, pg_temp as $$
  select p.* from public.profiles p
  where not p.pending
    and exists (select 1 from public._eff_hists() h where h.kind = 'member' and h.user_id = p.id and h.team = p_team
                and h.from_ym <= (public._ym(p_year, p_month) collate "C") and (h.to_ym is null or (public._ym(p_year, p_month) collate "C") <= h.to_ym))
    and (p.active or exists (select 1 from public.budget_actuals a where a.member_id = p.id and a.team = p_team and a.year = p_year and a.month = p_month))
  order by p.username
$$;
-- สมาชิกของทีมในช่วงเดือน (รวมผู้ที่มียอดของทีมในช่วงนั้น)
create or replace function public._bgt_members_in(p_team text, p_year int, p_ms int[]) returns setof public.profiles
language sql stable security definer set search_path = public, pg_temp as $$
  with ids as (
    select h.user_id from public._eff_hists() h
    where h.kind = 'member' and h.team = p_team
      and exists (select 1 from unnest(p_ms) m where h.from_ym <= (public._ym(p_year, m) collate "C") and (h.to_ym is null or (public._ym(p_year, m) collate "C") <= h.to_ym))
    union
    select a.member_id from public.budget_actuals a where a.year = p_year and a.team = p_team and a.month = any(p_ms))
  select p.* from public.profiles p
  where p.id in (select user_id from ids) and not p.pending
    and (p.active or exists (select 1 from public.budget_actuals a where a.member_id = p.id and a.team = p_team and a.year = p_year and a.month = any(p_ms)))
  order by p.username
$$;

-- ---------- ตัวช่วย Budget ----------
create or replace function public._bgt_year_ok(y int) returns boolean language sql immutable as $$ select coalesce(y between 2024 and 2040, false) $$;
create or replace function public._bgt_teams() returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(name order by ord, name), '{}') from public.teams
$$;
create or replace function public._bgt_view_teams(u public.profiles) returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  -- Admin = ทุกทีม / VP, AVP = ทีมที่ Admin ให้สิทธิ์ / M, AM, Sale Rep. = ทีมของตัวเอง
  select case when u.role = 'Admin' then public._bgt_teams()
              when u.role in ('VP', 'AVP') then array(select v.t from unnest(public._bgt_teams()) with ordinality v(t, o) where v.t = any (public._scope_teams(u)) order by v.o)
              when u.team is null then '{}'::text[] else array[u.team] end
$$;
create or replace function public._bgt_can_manage(u public.profiles, p_team text) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  -- ตั้ง/แก้ Budget: VP, AVP ทีมที่ได้สิทธิ์ / M ทีมตัวเอง -- Admin, AM, Sale Rep. แก้ไม่ได้
  select u.role in ('VP', 'AVP', 'M') and p_team = any (public._scope_teams(u)) and exists (select 1 from public.teams t where t.name = p_team and t.active)
$$;
create or replace function public._bgt_team_members(p_team text) returns setof public.profiles language sql stable security definer set search_path = public, pg_temp as $$
  select * from public.profiles where public._is_sales(role) and team = p_team and active order by username
$$;
create or replace function public._ach(a numeric, t numeric) returns numeric language sql immutable as $$
  select case when t > 0 then round(a / t * 100, 2) end
$$;
create or replace function public._bgt_status(ach numeric, has_t boolean, has_d boolean) returns text language sql immutable as $$
  select case when not has_t then 'No Target' when not has_d then 'No Data' when ach < 50 then 'Critical' when ach < 80 then 'Below Target'
              when ach < 100 then 'Near Target' when ach < 120 then 'Achieved' else 'Outstanding' end
$$;
create or replace function public._bgt_bad(v numeric, allow_neg boolean) returns boolean language sql immutable as $$
  select v is not null and (v > 100000000000 or v < case when allow_neg then -100000000000 else 0 end)
$$;
create or replace function public._n0n(x numeric) returns text language sql immutable as $$   -- {x:N0} ของค่า null = ข้อความว่าง
  select case when x is null then '' else public._n0(round(x, 0)) end
$$;
create or replace function public._arr_sum(a numeric[]) returns numeric language sql immutable as $$ select coalesce(sum(x), 0) from unnest(a) x $$;
create or replace function public._bgt_lock() returns void language sql as $$ select pg_advisory_xact_lock(7261003) $$;
create or replace function public._bgt_new_id(p_prefix text, p_seq regclass, p_width int) returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare n bigint := nextval(p_seq); begin return p_prefix || lpad(n::text, greatest(p_width, length(n::text)), '0'); end $$;
create or replace function public._fmt_ver0(t timestamptz) returns text language sql stable as $$ select coalesce(public._fmt_ver(t), '') $$;

-- ตัวเลขจาก JSON (รับตัวเลข หรือข้อความตัวเลข เหมือน JsonSerializerDefaults.Web) null = ไม่มีค่า
create or replace function public._jdec(v jsonb) returns numeric language plpgsql immutable as $$
declare x numeric;
begin
  if v is null or jsonb_typeof(v) = 'null' then return null; end if;
  if jsonb_typeof(v) not in ('number', 'string') then perform public._fail('PT400', 'ข้อมูลตัวเลขไม่ถูกต้อง'); end if;
  x := public._try_num(v #>> '{}');
  if x is null or x = 'NaN'::numeric or x in ('Infinity'::numeric, '-Infinity'::numeric) then perform public._fail('PT400', 'ข้อมูลตัวเลขไม่ถูกต้อง'); end if;
  return x;
end $$;
-- อาร์เรย์ 12 เดือน: ไม่ใช่อาร์เรย์ 12 ช่อง = null (ผู้เรียกแจ้ง "ต้องมีข้อมูลครบ 12 เดือน"), ช่องที่เป็น null = false ใน ok
create or replace function public._jdec12(v jsonb) returns numeric[] language plpgsql immutable as $$
declare r numeric[];
begin
  if v is null or jsonb_typeof(v) <> 'array' or jsonb_array_length(v) <> 12 then return null; end if;
  select array_agg(public._jdec(e) order by o) into r from jsonb_array_elements(v) with ordinality x(e, o);
  return r;
end $$;
create or replace function public._bgt_nums_ok(a numeric[], allow_neg boolean) returns boolean language sql immutable as $$
  select not exists (select 1 from unnest(a) x where x is null or public._bgt_bad(x, allow_neg))
$$;

-- ด่านตรวจของ Budget (BudgetGate): โมดูล budget + (ถ้า not_member) สมาชิกใช้ไม่ได้ -- คืน null = ผ่าน
create or replace function public._bgt_gate(u public.profiles, p_path text, p_not_member boolean) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not public._module_ok(u, 'budget') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if p_not_member and public._is_sales(u.role) then
    perform public._log(u.username, 'BUDGET', p_path, 'DENIED(member)');
    return public._deny(403, 'AM / Sale Rep. ไม่มีสิทธิ์ใช้งานส่วนนี้');
  end if;
  return null;
end $$;
create or replace function public._bgt_qyear(q jsonb) returns int language plpgsql immutable as $$
declare y int := public._try_int(q->>'year');
begin
  if not public._bgt_year_ok(y) then perform public._fail('PT400', 'ปีไม่ถูกต้อง'); end if;
  return y;
end $$;

-- ปีงบที่เปิดเป็นค่าเริ่มต้น: ระบบเดิมใช้ปีของไฟล์เป้า Excel (2027) ระบบนี้ใช้ปีปัจจุบัน (เวลาไทย) ภายในช่วง 2024–2040
create or replace function public._bgt_default_year() returns int language sql stable as $$
  select least(2040, greatest(2024, extract(year from public._today())::int))
$$;

-- ---------- ผลรวม (ใช้ใน performance) ----------
-- เป้าทีม: ผลรวมของเดือน p_ms ของแถวเป้าในทีม p_teams (product/biz '' = ทั้งหมด)
create or replace function public._bgt_sum_l(p_teams text[], p_year int, p_product text, p_biz text, p_prem boolean, p_ms int[]) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(sum(case when p_prem then l.prem[k] else l.comm[k] end), 0)
  from public.budget_targets l cross join unnest(p_ms) k
  where l.year = p_year and l.team = any(p_teams) and (p_product = '' or l.product = p_product) and (p_biz = '' or l.biz = p_biz)
$$;
-- ยอดจริง: p_teams null = ทุกทีม, p_member null = ทุกคน
create or replace function public._bgt_sum_a(p_year int, p_teams text[], p_member uuid, p_product text, p_biz text, p_prem boolean, p_ms int[]) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(sum(coalesce(case when p_prem then a.prem else a.comm end, 0)), 0) from public.budget_actuals a
  where a.year = p_year and (p_teams is null or a.team = any(p_teams)) and (p_member is null or a.member_id = p_member)
    and (p_product = '' or a.product = p_product) and (p_biz = '' or a.biz = p_biz) and a.month = any(p_ms)
$$;
-- มีบันทึกยอด (p_ms null = ทุกเดือน)
create or replace function public._bgt_has_a(p_year int, p_teams text[], p_member uuid, p_product text, p_biz text, p_ms int[]) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.budget_actuals a
    where a.year = p_year and (p_teams is null or a.team = any(p_teams)) and (p_member is null or a.member_id = p_member)
      and (p_product = '' or a.product = p_product) and (p_biz = '' or a.biz = p_biz) and (p_ms is null or a.month = any(p_ms)))
$$;
create or replace function public._bgt_last_a(p_year int, p_teams text[], p_member uuid, p_product text, p_biz text) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select public._fmt_ver0(max(a.updated_at)) from public.budget_actuals a
  where a.year = p_year and (p_teams is null or a.team = any(p_teams)) and (p_member is null or a.member_id = p_member)
    and (p_product = '' or a.product = p_product) and (p_biz = '' or a.biz = p_biz)
$$;
-- ระยะที่ 13: EST ของคนนั้นรายเดือนตาม Eff. Date (12 ช่อง) นับทุกสถานะรวม Lose / Non-active เพื่อให้เป้าไม่ลดลงเมื่อเสียงาน
create or replace function public._bgt_est(p_member uuid, p_year int, p_prem boolean) returns numeric[]
language sql stable security definer set search_path = public, pg_temp as $$
  with e as (select extract(month from p.eff_date)::int m, sum(case when p_prem then p.est_premium else p.est_premium * p.comm_pct end) v
             from public.prospects p
             where p.owner_id = p_member and p.eff_date >= make_date(p_year, 1, 1) and p.eff_date < make_date(p_year + 1, 1, 1) group by 1)
  select array_agg(trim_scale(round(coalesce(e.v, 0), 2)) order by k) from generate_series(1, 12) k left join e on e.m = k
$$;
-- เป้ารายบุคคล: เดือนที่หัวหน้าตั้งยอดไว้ใช้ยอดนั้น เดือนที่ว่าง (0) ใช้ EST อัตโนมัติ
create or replace function public._bgt_sum_i(p_member uuid, p_year int, p_prem boolean, p_ms int[]) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  with s as materialized (select public._bgt_est(p_member, p_year, p_prem) est,
                                 (select case when p_prem then i.prem else i.comm end from public.budget_ind_targets i where i.year = p_year and i.member_id = p_member) man)
  select coalesce(sum(coalesce(nullif(s.man[k], 0), s.est[k])), 0) from s cross join unnest(p_ms) k
$$;

-- ---------- meta ----------
create or replace function public.api_bgt_meta() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int := public._bgt_default_year(); mgr boolean;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/meta', false); if g is not null then return g; end if;
  mgr := not public._is_sales(u.role);
  return jsonb_build_object(
    'role', u.role, 'team', u.team, 'year', y,
    'month', coalesce((select max(month) from public.budget_actuals where year = y), 1),
    'years', (select jsonb_agg(x order by x) from (select year x from public.budget_targets union select year from public.budget_actuals
                                                  union select unnest(array[y - 1, y, y + 1])) s where public._bgt_year_ok(x)),
    'divisions', to_jsonb(public._bgt_divisions()), 'products', to_jsonb(public._bgt_products()), 'productsActive', to_jsonb(public._m_names('bgt_product', true)), 'bizTypes', to_jsonb(public._bgt_biz()),
    'teams', coalesce((select jsonb_agg(jsonb_build_object('team', v.t, 'division', tm.division, 'product', tm.product) order by v.o)
                       from unnest(public._bgt_view_teams(u)) with ordinality v(t, o) left join public.teams tm on tm.name = v.t), '[]'::jsonb),
    'manageTeams', coalesce((select jsonb_agg(v.t order by v.o) from unnest(public._bgt_teams()) with ordinality v(t, o) where public._bgt_can_manage(u, v.t)), '[]'::jsonb),
    'canTarget', mgr and u.role <> 'Admin', 'canEntry', mgr and u.role <> 'Admin', 'canRank', mgr, 'canClearSample', u.role in ('VP', 'AVP') and public._sees_all(u),
    'thresholds', jsonb_build_array(jsonb_build_object('min', 0, 'label', 'Critical'), jsonb_build_object('min', 50, 'label', 'Below Target'),
                                    jsonb_build_object('min', 80, 'label', 'Near Target'), jsonb_build_object('min', 100, 'label', 'Achieved'),
                                    jsonb_build_object('min', 120, 'label', 'Outstanding')),
    'sampleCount', (select count(*) from public.budget_actuals where sample) + (select count(*) from public.budget_ind_targets where sample));
end $$;

-- ---------- เป้าทีม ----------
create or replace function public._bgt_tview(l public.budget_targets, u public.profiles) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('id', l.id, 'year', l.year, 'team', l.team, 'division', (select division from public.teams where name = l.team),
    'product', l.product, 'biz', l.biz, 'prem', to_jsonb(l.prem), 'comm', to_jsonb(l.comm), 'updatedBy', l.updated_by,
    'updatedAt', public._fmt_ver0(l.updated_at), 'canEdit', public._bgt_can_manage(u, l.team))
$$;

create or replace function public.api_bgt_targets(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; vt text[];
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/targets', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  vt := public._bgt_view_teams(u);
  return jsonb_build_object('year', y, 'lines', coalesce((
    select jsonb_agg(public._bgt_tview(l, u) order by (l.biz = 'RW') desc, coalesce(t.ord, 999), l.product, l.created_at, l.id)
    from public.budget_targets l left join public.teams t on t.name = l.team
    where l.year = y and l.team = any(vt)), '[]'::jsonb));
end $$;

create or replace function public.api_bgt_targets_save(q jsonb default '{}'::jsonb, b jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; inn jsonb; v_team text; v_prod text; v_biz text; v_id text; v_at text; pr numeric[]; cm numeric[];
  old public.budget_targets; seen text[] := '{}'; k text; plan jsonb := '[]'::jsonb; dels text[] := '{}'; del_notes text[] := '{}'; did text; d public.budget_targets;
  notes text[] := '{}'; changed int := 0; p jsonb;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/targets', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  perform public._bgt_lock();
  if jsonb_typeof(b->'lines') = 'array' then
    for inn in select e from jsonb_array_elements(b->'lines') e loop
      v_team := public._jstr(inn, 'team'); v_prod := public._jstr(inn, 'product'); v_biz := public._jstr(inn, 'biz');
      if v_team is null or not exists (select 1 from public.teams where name = v_team) or not public._bgt_can_manage(u, v_team) then
        perform public._log(u.username, 'SAVE_TARGET', coalesce(v_team, '-'), 'DENIED');
        return public._deny(403, 'ไม่มีสิทธิ์แก้เป้าของทีม ' || coalesce(v_team, ''));
      end if;
      if v_prod is null or v_prod <> all (public._bgt_products()) then perform public._fail('PT400', 'Product ไม่ถูกต้อง'); end if;
      if v_biz is null or v_biz <> all (public._bgt_biz()) then perform public._fail('PT400', 'Business Type ต้องเป็น NB หรือ RW'); end if;
      pr := public._jdec12(inn->'prem'); cm := public._jdec12(inn->'comm');
      if pr is null or cm is null then perform public._fail('PT400', 'ต้องมีข้อมูลครบ 12 เดือน'); end if;
      if not public._bgt_nums_ok(pr || cm, false) then
        perform public._fail('PT400', 'ตัวเลขเป้าของ ' || v_team || ' (' || v_prod || '/' || v_biz || ') ไม่ถูกต้อง (ต้องไม่ติดลบ และไม่เกิน 100,000 ล้าน)');
      end if;
      k := v_team || '|' || v_prod || '|' || v_biz;
      if k = any(seen) then perform public._fail('PT400', 'แถวซ้ำ: ' || v_team || ' (' || v_prod || '/' || v_biz || ')'); end if;
      seen := seen || k;
      v_id := coalesce(public._jstr(inn, 'id'), '');
      old := null;
      if v_id <> '' then
        select * into old from public.budget_targets where id = v_id and year = y;
        if not found then perform public._fail('PT404', 'ไม่พบแถวเป้าที่ต้องการแก้ (อาจถูกลบแล้ว) กรุณารีเฟรช'); end if;
      end if;
      if old.id is null and not public._m_ok('bgt_product', v_prod) then perform public._fail('PT400', 'Product "' || v_prod || '" ปิดใช้งานแล้ว เพิ่มแถวเป้าใหม่ไม่ได้'); end if;
      if old.id is null and exists (select 1 from public.budget_targets x where x.year = y and x.team = v_team and x.product = v_prod and x.biz = v_biz) then
        perform public._fail('PT409', 'มีแถว ' || v_team || ' (' || v_prod || '/' || v_biz || ') อยู่แล้ว กรุณารีเฟรช');
      end if;
      if old.id is not null then
        if not public._bgt_can_manage(u, old.team) then perform public._fail('PT403', 'ไม่มีสิทธิ์แก้แถวนี้'); end if;
        if old.team <> v_team or old.product <> v_prod or old.biz <> v_biz then perform public._fail('PT400', 'แก้ Team/Product/Type ของแถวเดิมไม่ได้ ให้ลบแล้วเพิ่มใหม่'); end if;
        v_at := coalesce(public._jstr(inn, 'updatedAt'), '');
        if v_at <> public._fmt_ver0(old.updated_at) then
          perform public._fail('PT409', 'แถว ' || old.team || ' (' || old.product || '/' || old.biz || ') ถูกแก้โดยผู้อื่นแล้ว กรุณารีเฟรชก่อนบันทึก');
        end if;
      end if;
      plan := plan || jsonb_build_array(jsonb_build_object('id', old.id, 'team', v_team, 'product', v_prod, 'biz', v_biz, 'prem', to_jsonb(pr), 'comm', to_jsonb(cm)));
    end loop;
  end if;
  if jsonb_typeof(b->'deleteIds') = 'array' then
    for did in select e from jsonb_array_elements_text(b->'deleteIds') e loop
      select * into d from public.budget_targets where id = did and year = y;
      if not found then continue; end if;
      if not public._bgt_can_manage(u, d.team) then perform public._fail('PT403', 'ไม่มีสิทธิ์ลบแถวนี้'); end if;
      dels := dels || d.id; del_notes := del_notes || ('-' || d.team || '/' || d.product || '/' || d.biz);
    end loop;
  end if;
  for p in select e from jsonb_array_elements(plan) e loop
    pr := array(select x::numeric from jsonb_array_elements_text(p->'prem') x); cm := array(select x::numeric from jsonb_array_elements_text(p->'comm') x);
    if p->>'id' is null then
      insert into public.budget_targets(id, year, team, product, biz, prem, comm, updated_by, updated_at)
      values (public._bgt_new_id('T', 'public.budget_target_seq', 3), y, p->>'team', p->>'product', p->>'biz', pr, cm, u.name, now());
      changed := changed + 1; notes := notes || ('+' || (p->>'team') || '/' || (p->>'product') || '/' || (p->>'biz'));
    else
      select * into old from public.budget_targets where id = p->>'id';
      if old.prem <> pr or old.comm <> cm then
        notes := notes || (old.team || '/' || old.product || '/' || old.biz || ' prem ' || public._n0n(public._arr_sum(old.prem)) || '->' || public._n0n(public._arr_sum(pr))
                           || ', comm ' || public._n0n(public._arr_sum(old.comm)) || '->' || public._n0n(public._arr_sum(cm)));
        update public.budget_targets set prem = pr, comm = cm, updated_by = u.name, updated_at = now() where id = old.id;
        changed := changed + 1;
      end if;
    end if;
  end loop;
  delete from public.budget_targets where id = any(dels);
  notes := notes || del_notes;
  if changed > 0 or cardinality(dels) > 0 then perform public._log(u.username, 'SAVE_TARGET', y::text, 'OK', array_to_string(notes, '; ')); end if;
  return jsonb_build_object('saved', changed, 'deleted', cardinality(dels));
end $$;

create or replace function public.api_bgt_targets_copy_prev(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; l public.budget_targets; total int := 0; n int := 0;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/targets/copy-prev', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  perform public._bgt_lock();
  for l in select * from public.budget_targets s where s.year = y - 1 and public._bgt_can_manage(u, s.team) order by s.created_at, s.id loop
    total := total + 1;
    if not exists (select 1 from public.budget_targets x where x.year = y and x.team = l.team and x.product = l.product and x.biz = l.biz) then
      insert into public.budget_targets(id, year, team, product, biz, prem, comm, updated_by, updated_at)
      values (public._bgt_new_id('T', 'public.budget_target_seq', 3), y, l.team, l.product, l.biz, l.prem, l.comm, u.name, now());
      n := n + 1;
    end if;
  end loop;
  if total = 0 then perform public._fail('PT400', 'ไม่มีเป้าปี ' || (y - 1) || ' ที่คัดลอกได้ในขอบเขตของคุณ'); end if;
  if n > 0 then perform public._log(u.username, 'COPY_TARGET', (y - 1) || '->' || y, 'OK', n || ' lines'); end if;
  return jsonb_build_object('copied', n, 'skipped', total - n);
end $$;

-- ---------- เป้ารายบุคคล ----------
create or replace function public._bgt_ind_team(u public.profiles, q jsonb) returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare v_team text := case when u.role = 'M' then u.team else coalesce(q->>'team', '') end;
begin
  if v_team is null or not exists (select 1 from public.teams where name = v_team) or not public._bgt_can_manage(u, v_team) then
    perform public._fail('PT403', 'ไม่มีสิทธิ์ หรือไม่ระบุทีม');
  end if;
  return v_team;
end $$;

create or replace function public.api_bgt_ind_targets(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; v_team text; zero jsonb := to_jsonb(array_fill(0, array[12]));
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/ind-targets', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  v_team := public._bgt_ind_team(u, q);
  return jsonb_build_object('year', y, 'team', v_team, 'rows', coalesce((
    select jsonb_agg(jsonb_build_object('memberId', m.username, 'name', m.name, 'prem', coalesce(to_jsonb(i.prem), zero), 'comm', coalesce(to_jsonb(i.comm), zero),
                                        'estPrem', to_jsonb(public._bgt_est(m.id, y, true)), 'estComm', to_jsonb(public._bgt_est(m.id, y, false)),
                                        'has', i.id is not null, 'updatedAt', public._fmt_ver0(i.updated_at)) order by m.username)
    from public._bgt_team_members(v_team) m left join public.budget_ind_targets i on i.year = y and i.member_id = m.id), '[]'::jsonb));
end $$;

create or replace function public.api_bgt_ind_targets_save(q jsonb default '{}'::jsonb, b jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; v_team text; r jsonb; m public.profiles; pr numeric[]; cm numeric[]; old public.budget_ind_targets;
  plan jsonb := '[]'::jsonb; p jsonb; n int := 0; notes text[] := '{}';
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/ind-targets', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  v_team := public._bgt_ind_team(u, q);
  perform public._bgt_lock();
  if jsonb_typeof(b->'rows') = 'array' then
    for r in select e from jsonb_array_elements(b->'rows') e loop
      select * into m from public._bgt_team_members(v_team) x where x.username = public._jstr(r, 'memberId');
      if not found then perform public._fail('PT400', 'มีรายชื่อที่ไม่ใช่สมาชิกของทีมนี้'); end if;
      pr := public._jdec12(r->'prem'); cm := public._jdec12(r->'comm');
      if pr is null or cm is null or not public._bgt_nums_ok(pr || cm, false) then perform public._fail('PT400', 'ตัวเลขเป้าของ ' || m.name || ' ไม่ถูกต้อง'); end if;
      select * into old from public.budget_ind_targets where year = y and member_id = m.id;
      if found and coalesce(public._jstr(r, 'updatedAt'), '') <> public._fmt_ver0(old.updated_at) then
        perform public._fail('PT409', 'เป้าของ ' || m.name || ' ถูกแก้โดยผู้อื่นแล้ว กรุณารีเฟรช');
      end if;
      plan := plan || jsonb_build_array(jsonb_build_object('mid', m.id, 'name', m.name, 'prem', to_jsonb(pr), 'comm', to_jsonb(cm)));
    end loop;
  end if;
  for p in select e from jsonb_array_elements(plan) e loop
    pr := array(select x::numeric from jsonb_array_elements_text(p->'prem') x); cm := array(select x::numeric from jsonb_array_elements_text(p->'comm') x);
    select * into old from public.budget_ind_targets where year = y and member_id = (p->>'mid')::uuid;
    if not found then
      if not exists (select 1 from unnest(pr || cm) x where x <> 0) then continue; end if;
      insert into public.budget_ind_targets(id, year, member_id, prem, comm, updated_by, updated_at)
      values (public._bgt_new_id('I', 'public.budget_ind_seq', 3), y, (p->>'mid')::uuid, pr, cm, u.name, now());
      n := n + 1; notes := notes || ('+' || (p->>'name'));
    elsif old.prem <> pr or old.comm <> cm then
      notes := notes || ((p->>'name') || ' prem ' || public._n0n(public._arr_sum(old.prem)) || '->' || public._n0n(public._arr_sum(pr)));
      update public.budget_ind_targets set prem = pr, comm = cm, updated_by = u.name, updated_at = now(), sample = false where id = old.id;
      n := n + 1;
    end if;
  end loop;
  if n > 0 then perform public._log(u.username, 'SAVE_IND_TARGET', v_team || ' ' || y, 'OK', array_to_string(notes, '; ')); end if;
  return jsonb_build_object('saved', n);
end $$;

-- ---------- ยอดจริง ----------
create or replace function public._bgt_act_row(m public.profiles, p_year int, p_month int, p_team text) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  with rs as (select * from public.budget_actuals a where a.year = p_year and a.month = p_month and a.team = p_team and a.member_id = m.id),
       nb as (select * from rs where biz = 'NB' order by created_at, id limit 1),
       rw as (select * from rs where biz = 'RW' order by created_at, id limit 1)
  select jsonb_build_object('memberId', m.username, 'name', m.name,
    'nbPrem', (select prem from nb), 'rwPrem', (select prem from rw), 'nbComm', (select comm from nb), 'rwComm', (select comm from rw),
    'remark', coalesce((select remark from rs where remark <> '' order by created_at, id limit 1), ''),
    'updatedBy', (select updated_by from rs order by updated_at desc nulls last, created_at, id limit 1),
    'updatedAt', public._fmt_ver0((select max(updated_at) from rs)),
    'has', exists (select 1 from rs), 'sample', exists (select 1 from rs where sample))
$$;

create or replace function public.api_bgt_actuals(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int := public._try_int(q->>'year'); mo int := public._try_int(q->>'month'); v_team text; tm public.teams;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/actuals', false); if g is not null then return g; end if;
  if not public._bgt_year_ok(y) or mo is null or mo < 1 or mo > 12 then perform public._fail('PT400', 'ปี/เดือนไม่ถูกต้อง'); end if;
  v_team := case when public._teamless(u.role) then coalesce(q->>'team', '') else coalesce(u.team, '') end;
  select * into tm from public.teams where name = v_team;
  if not found then perform public._fail('PT400', 'กรุณาเลือกทีม'); end if;
  if not (v_team = any (public._bgt_view_teams(u))) then perform public._fail('PT403', 'ไม่มีสิทธิ์ดูข้อมูลทีมนี้'); end if;
  return jsonb_build_object('year', y, 'month', mo, 'team', v_team, 'product', tm.product, 'canEdit', public._bgt_can_manage(u, v_team),
    'rows', coalesce((select jsonb_agg(public._bgt_act_row(m, y, mo, v_team) order by m.username)
                      from public._bgt_members_of(v_team, y, mo) m where not public._is_sales(u.role) or m.id = u.id), '[]'::jsonb));
end $$;

create or replace function public.api_bgt_actuals_save(b jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; mo int; tm public.teams; r jsonb; m public.profiles; vals numeric[]; v_remark text; cur_at text;
  work jsonb := '[]'::jsonb; w jsonb; bz text; p numeric; c numeric; old public.budget_actuals; n int := 0; notes text[] := '{}';
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/actuals', true); if g is not null then return g; end if;
  y := coalesce(public._try_int(b->>'year'), 0); mo := coalesce(public._try_int(b->>'month'), 0);
  if not public._bgt_year_ok(y) or mo < 1 or mo > 12 then perform public._fail('PT400', 'ปี/เดือนไม่ถูกต้อง'); end if;
  select * into tm from public.teams where name = coalesce(public._jstr(b, 'team'), '');
  if not found or not public._bgt_can_manage(u, tm.name) then
    perform public._log(u.username, 'SAVE_ACTUAL', coalesce(public._jstr(b, 'team'), '-'), 'DENIED');
    return public._deny(403, 'ไม่มีสิทธิ์บันทึกยอดของทีมนี้');
  end if;
  perform public._bgt_lock();
  if jsonb_typeof(b->'rows') = 'array' then
    for r in select e from jsonb_array_elements(b->'rows') e loop
      select * into m from public._bgt_members_of(tm.name, y, mo) x where x.username = public._jstr(r, 'memberId');
      if not found then perform public._fail('PT400', 'มีรายชื่อที่ไม่ใช่สมาชิกของทีมนี้'); end if;
      vals := array[public._jdec(r->'nbPrem'), public._jdec(r->'rwPrem'), public._jdec(r->'nbComm'), public._jdec(r->'rwComm')];
      if exists (select 1 from unnest(vals) x where public._bgt_bad(x, true)) then perform public._fail('PT400', 'ตัวเลขของ ' || m.name || ' ไม่ถูกต้อง'); end if;
      v_remark := coalesce(public._jstr(r, 'remark'), '');
      if exists (select 1 from unnest(vals) x where x < 0) and public._trim(v_remark) = '' then
        perform public._fail('PT400', 'ยอดติดลบของ ' || m.name || ' ต้องระบุเหตุผลในช่อง Remark');
      end if;
      if length(v_remark) > 500 then perform public._fail('PT400', 'Remark ยาวเกินไป (ไม่เกิน 500 ตัวอักษร)'); end if;
      select public._fmt_ver0(max(a.updated_at)) into cur_at from public.budget_actuals a
        where a.year = y and a.month = mo and a.team = tm.name and a.member_id = m.id having count(*) > 0;
      if found and coalesce(public._jstr(r, 'updatedAt'), '') <> cur_at then
        perform public._fail('PT409', 'ยอดของ ' || m.name || ' ถูกแก้โดยผู้อื่นแล้ว กรุณารีเฟรชก่อนบันทึก');
      end if;
      work := work || jsonb_build_array(jsonb_build_object('mid', m.id, 'name', m.name, 'v', to_jsonb(vals), 'remark', public._trim(v_remark)));
    end loop;
  end if;
  for w in select e from jsonb_array_elements(work) e loop
    foreach bz in array array['NB', 'RW'] loop
      p := (w->'v'->>(case bz when 'NB' then 0 else 1 end))::numeric;
      c := (w->'v'->>(case bz when 'NB' then 2 else 3 end))::numeric;
      select * into old from public.budget_actuals a
        where a.year = y and a.month = mo and a.team = tm.name and a.member_id = (w->>'mid')::uuid and a.product = tm.product and a.biz = bz;
      if p is null and c is null then
        if found then
          delete from public.budget_actuals where id = old.id;
          n := n + 1; notes := notes || ((w->>'name') || ' ' || bz || ' ลบ');
        end if;
        continue;
      end if;
      if not found then
        insert into public.budget_actuals(id, year, month, team, member_id, product, biz, prem, comm, remark, updated_by, updated_at)
        values (public._bgt_new_id('A', 'public.budget_actual_seq', 4), y, mo, tm.name, (w->>'mid')::uuid, tm.product, bz, p, c, w->>'remark', u.name, now());
        n := n + 1; notes := notes || ((w->>'name') || ' ' || bz || ' +' || public._n0n(p) || '/' || public._n0n(c));
      elsif old.prem is distinct from p or old.comm is distinct from c or old.remark <> (w->>'remark') then
        notes := notes || ((w->>'name') || ' ' || bz || ' ' || public._n0n(old.prem) || '/' || public._n0n(old.comm) || '->' || public._n0n(p) || '/' || public._n0n(c));
        update public.budget_actuals set prem = p, comm = c, remark = w->>'remark', updated_by = u.name, updated_at = now(), sample = false where id = old.id;
        n := n + 1;
      end if;
    end loop;
  end loop;
  if n > 0 then perform public._log(u.username, 'SAVE_ACTUAL', tm.name || ' ' || y || '-' || lpad(mo::text, 2, '0'), 'OK', array_to_string(notes, '; ')); end if;
  return jsonb_build_object('saved', n);
end $$;

create or replace function public.api_bgt_clear_sample() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; a int; i int;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/clear-sample', false); if g is not null then return g; end if;
  if u.role not in ('VP', 'AVP') or not public._sees_all(u) then perform public._fail('PT403', 'เฉพาะ VP / AVP ที่ได้สิทธิ์ครบทุกทีม'); end if;
  perform public._bgt_lock();
  delete from public.budget_actuals where sample; get diagnostics a = row_count;
  delete from public.budget_ind_targets where sample; get diagnostics i = row_count;
  perform public._log(u.username, 'CLEAR_SAMPLE', 'budget', 'OK', 'actual ' || a || ', individual target ' || i);
  return jsonb_build_object('actuals', a, 'individualTargets', i);
end $$;

-- ---------- ผลงาน (BuildPerf) ----------
-- เป้าตามขอบเขต: สมาชิก = เป้ารายบุคคล, อื่นๆ = ผลรวมเป้าทีมที่มองเห็น
create or replace function public._bgt_tgt(p_member uuid, p_vt text[], p_year int, p_product text, p_biz text, p_prem boolean, p_ms int[]) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  select case when p_member is not null then public._bgt_sum_i(p_member, p_year, p_prem, p_ms) else public._bgt_sum_l(p_vt, p_year, p_product, p_biz, p_prem, p_ms) end
$$;

create or replace function public._bgt_summ(p_self uuid, p_vt text[], p_year int, p_m int, p_ms int[], p_product text, p_biz text, p_prem boolean) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare ateams text[] := case when p_self is null then p_vt end; ytd int[] := array(select generate_series(1, p_m));
  tb numeric; ac numeric; ty numeric; ay numeric; prev numeric; yoy numeric;
begin
  tb := public._bgt_tgt(p_self, p_vt, p_year, p_product, p_biz, p_prem, p_ms);
  ac := public._bgt_sum_a(p_year, ateams, p_self, p_product, p_biz, p_prem, p_ms);
  ty := public._bgt_tgt(p_self, p_vt, p_year, p_product, p_biz, p_prem, ytd);
  ay := public._bgt_sum_a(p_year, ateams, p_self, p_product, p_biz, p_prem, ytd);
  prev := case when public._bgt_has_a(p_year - 1, ateams, p_self, p_product, p_biz, null)
               then public._bgt_sum_a(p_year - 1, ateams, p_self, p_product, p_biz, p_prem, p_ms) end;
  -- ไม่มียอดปีนี้ในช่วงนั้น = ยังไม่มีข้อมูล ไม่คำนวณ YoY
  yoy := case when prev > 0 and public._bgt_has_a(p_year, ateams, p_self, p_product, p_biz, p_ms) then round((ac - prev) / prev * 100, 2) end;
  return jsonb_build_object('budget', tb, 'actual', ac, 'ach', public._ach(ac, tb), 'remaining', greatest(tb - ac, 0), 'surplus', greatest(ac - tb, 0),
    'ytdBudget', ty, 'ytdActual', ay, 'ytdAch', public._ach(ay, ty),
    'annualBudget', public._bgt_tgt(p_self, p_vt, p_year, p_product, p_biz, p_prem, array[1,2,3,4,5,6,7,8,9,10,11,12]),
    'monthBudget', public._bgt_tgt(p_self, p_vt, p_year, p_product, p_biz, p_prem, array[p_m]),
    'monthActual', public._bgt_sum_a(p_year, ateams, p_self, p_product, p_biz, p_prem, array[p_m]),
    'prevActual', prev, 'yoy', yoy);
end $$;

-- คอลัมน์/แถวของ Executive Summary: รายการที่ปิดใช้แสดงเฉพาะเมื่อยังมีเป้าอยู่ (ยอดรวมจึงตรงกับผลบวกเสมอ)
create or replace function public._bgt_exec_divs(p_year int) returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(m.name order by m.ord, m.name), '{}') from public.master_items m where m.kind = 'division'
    and (m.active or exists (select 1 from public.budget_targets l join public.teams t on t.name = l.team where l.year = p_year and t.division = m.name))
$$;
create or replace function public._bgt_exec_prods(p_year int) returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(m.name order by m.ord, m.name), '{}') from public.master_items m where m.kind = 'bgt_product'
    and (m.active or exists (select 1 from public.budget_targets l where l.year in (p_year, p_year - 1) and l.product = m.name))
$$;

create or replace function public._bgt_exec_row(p_year int, p_label text, p_biz text, p_product text, p_prem boolean, p_grand numeric) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  with per as (
    select d.o, coalesce((select sum(public._arr_sum(case when p_prem then l.prem else l.comm end))
                          from public.budget_targets l join public.teams t on t.name = l.team
                          where l.year = p_year and t.division = d.dv and (p_biz = '' or l.biz = p_biz) and (p_product = '' or l.product = p_product)), 0) v
    from unnest(public._bgt_exec_divs(p_year)) with ordinality d(dv, o)),
  tot as (select coalesce(sum(v), 0) s from per),
  pv as (select case when exists (select 1 from public.budget_targets where year = p_year - 1)
                     then coalesce((select sum(public._arr_sum(case when p_prem then l.prem else l.comm end)) from public.budget_targets l
                                    where l.year = p_year - 1 and (p_biz = '' or l.biz = p_biz) and (p_product = '' or l.product = p_product)), 0) end s)
  select jsonb_build_object('label', p_label, 'per', (select jsonb_agg(v order by o) from per), 'total', tot.s,
    'pct', case when p_grand > 0 then round(tot.s / p_grand * 100, 2) end, 'prev', pv.s,
    'vsPrev', case when pv.s > 0 then round((tot.s - pv.s) / pv.s * 100, 2) end)
  from tot, pv
$$;

create or replace function public._bgt_exec(p_year int) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare gp numeric; gc numeric; prods jsonb := '[]'::jsonb; p text;
begin
  select coalesce(sum(public._arr_sum(prem)), 0), coalesce(sum(public._arr_sum(comm)), 0) into gp, gc from public.budget_targets where year = p_year;
  foreach p in array public._bgt_exec_prods(p_year) loop
    prods := prods || jsonb_build_array(public._bgt_exec_row(p_year, p || ' — Premium', '', p, true, gp), public._bgt_exec_row(p_year, p || ' — Commission', '', p, false, gc));
  end loop;
  return jsonb_build_object('divisions', to_jsonb(public._bgt_exec_divs(p_year)),
    'nbrw', jsonb_build_array(
      public._bgt_exec_row(p_year, 'Premium — NB', 'NB', '', true, gp), public._bgt_exec_row(p_year, 'Premium — RW', 'RW', '', true, gp),
      public._bgt_exec_row(p_year, 'Premium — Total', '', '', true, gp),
      public._bgt_exec_row(p_year, 'Commission — NB', 'NB', '', false, gc), public._bgt_exec_row(p_year, 'Commission — RW', 'RW', '', false, gc),
      public._bgt_exec_row(p_year, 'Commission — Total', '', '', false, gc)),
    'products', prods);
end $$;

create or replace function public._bgt_top(p_rows jsonb, p_name text) returns jsonb language sql immutable as $$
  select jsonb_build_object('name', e->p_name, 'actualPrem', e->'actualPrem')
  from jsonb_array_elements(p_rows) with ordinality x(e, o) where (e->>'hasData')::boolean
  order by (e->>'actualPrem')::numeric desc, o limit 1
$$;

create or replace function public._bgt_perf(u public.profiles, p_year int, p_m int, p_period text, p_team text, p_product text, p_biz text, p_division text) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare ms int[]; v_label text; is_member boolean := public._is_sales(u.role); self uuid; vt text[]; ateams text[]; all12 int[] := array[1,2,3,4,5,6,7,8,9,10,11,12];
  monthly jsonb; split jsonb := '[]'::jsonb; teams jsonb := '[]'::jsonb; members jsonb := '[]'::jsonb; t text; bz text; leaders jsonb := '[]'::jsonb;
  bp numeric; ap numeric; bc numeric; ac numeric; has boolean; ip numeric; ic numeric; tb numeric; ta numeric; tbc numeric; tac numeric; tdiv text; tprod text; rec record;
begin
  case p_period
    when 'quarter' then ms := array(select generate_series((p_m - 1) / 3 * 3 + 1, (p_m - 1) / 3 * 3 + 3)); v_label := 'Q' || ((p_m - 1) / 3 + 1);
    when 'ytd' then ms := array(select generate_series(1, p_m)); v_label := 'YTD';
    when 'year' then ms := all12; v_label := 'FY';
    else ms := array[p_m]; v_label := 'M' || p_m;
  end case;
  self := case when is_member then u.id end;
  vt := array(select v.t from unnest(public._bgt_view_teams(u)) with ordinality v(t, o) left join public.teams tm on tm.name = v.t
              where (p_team = '' or v.t = p_team) and (p_division = '' or tm.division = p_division) order by v.o);
  ateams := case when self is null then vt end;

  monthly := (select jsonb_agg(jsonb_build_object('m', k,
      'budgetPrem', public._bgt_tgt(self, vt, p_year, p_product, p_biz, true, array[k]), 'actualPrem', public._bgt_sum_a(p_year, ateams, self, p_product, p_biz, true, array[k]),
      'budgetComm', public._bgt_tgt(self, vt, p_year, p_product, p_biz, false, array[k]), 'actualComm', public._bgt_sum_a(p_year, ateams, self, p_product, p_biz, false, array[k]),
      'hasData', public._bgt_has_a(p_year, ateams, self, p_product, p_biz, array[k])) order by k) from unnest(all12) k);

  if not is_member then
    -- NB/RW: เป้าไม่ใช้ตัวกรองประเภท (แยกตามประเภทอยู่แล้ว) ยอดจริงใช้ข้อมูลที่ผ่านตัวกรองแล้ว (เหมือนระบบเดิม)
    foreach bz in array public._bgt_biz() loop
      split := split || jsonb_build_array(jsonb_build_object('biz', bz,
        'budgetPrem', public._bgt_sum_l(vt, p_year, p_product, bz, true, ms),
        'actualPrem', case when p_biz = '' or p_biz = bz then public._bgt_sum_a(p_year, vt, null, p_product, bz, true, ms) else 0 end,
        'budgetComm', public._bgt_sum_l(vt, p_year, p_product, bz, false, ms),
        'actualComm', case when p_biz = '' or p_biz = bz then public._bgt_sum_a(p_year, vt, null, p_product, bz, false, ms) else 0 end));
    end loop;
    foreach t in array vt loop
      select division, product into tdiv, tprod from public.teams where name = t;
      bp := public._bgt_sum_l(array[t], p_year, p_product, p_biz, true, ms); ap := public._bgt_sum_a(p_year, array[t], null, p_product, p_biz, true, ms);
      bc := public._bgt_sum_l(array[t], p_year, p_product, p_biz, false, ms); ac := public._bgt_sum_a(p_year, array[t], null, p_product, p_biz, false, ms);
      has := public._bgt_has_a(p_year, array[t], null, p_product, p_biz, ms);
      teams := teams || jsonb_build_array(jsonb_build_object('team', t, 'division', tdiv, 'product', tprod,
        'manager', (select m.name from public.profiles m where m.role = 'M' and m.team = t and not m.pending and m.active order by m.created_at, m.username limit 1),
        'leaders', coalesce((select jsonb_agg(s.name order by s.role desc, s.name) from public.teams x join public.team_access a on a.team_id = x.id
                             join public.profiles s on s.id = a.user_id and s.role in ('VP', 'AVP') and s.active and not s.pending where x.name = t), '[]'::jsonb),
        'members', (select count(*) from public._bgt_members_in(t, p_year, ms) x where x.active),
        'budgetPrem', bp, 'actualPrem', ap, 'achPrem', public._ach(ap, bp), 'remainingPrem', greatest(bp - ap, 0),
        'budgetComm', bc, 'actualComm', ac, 'achComm', public._ach(ac, bc), 'status', public._bgt_status(public._ach(ap, bp), bp > 0, has),
        'hasData', has, 'lastUpdated', public._bgt_last_a(p_year, array[t], null, p_product, p_biz)));
    end loop;
  end if;

  -- รวมยอดตามผู้ดูแล (VP / AVP): แต่ละแถว = ผลรวมของทีมที่คนนั้นดูแล นับทีมละครั้ง
  -- ทีมหนึ่งมีผู้ดูแลได้หลายคน จึงไม่บวกแถวเข้าด้วยกัน ยอดรวมบริษัทใช้สรุปด้านบนซึ่งนับแต่ละทีมครั้งเดียว
  if public._sees_all(u) then
    select coalesce(jsonb_agg(jsonb_build_object('name', g.nm, 'role', g.rl, 'position', g.ps, 'teams', g.tl, 'budgetPrem', g.bp, 'actualPrem', g.ap, 'achPrem', public._ach(g.ap, g.bp),
             'budgetComm', g.bc, 'actualComm', g.ac, 'achComm', public._ach(g.ac, g.bc), 'hasData', g.has) order by g.nm is null, g.rl desc, g.nm), '[]'::jsonb)
      into leaders
    from (select k.nm, k.rl, k.ps, jsonb_agg(k.e->>'team' order by k.o) tl,
                 sum((k.e->>'budgetPrem')::numeric) bp, sum((k.e->>'actualPrem')::numeric) ap, sum((k.e->>'budgetComm')::numeric) bc, sum((k.e->>'actualComm')::numeric) ac,
                 bool_or((k.e->>'hasData')::boolean) has
          from (select l.uid, l.nm, l.rl, l.ps, x.e, x.o from jsonb_array_elements(teams) with ordinality x(e, o)
                  left join (select s.id uid, s.name nm, s.role rl, coalesce(s.pos_name, s.role) ps, tm.name tn from public.team_access a join public.teams tm on tm.id = a.team_id
                               join public.profiles s on s.id = a.user_id and s.role in ('VP', 'AVP') and s.active and not s.pending) l on l.tn = x.e->>'team') k
          group by k.uid, k.nm, k.rl, k.ps) g;
  end if;

  for rec in
    select u.id, u.username, u.name, u.team as t, 0::bigint as o where is_member
    union all
    select x.id, x.username, x.name, v.t, v.o from unnest(case when is_member then '{}'::text[] else vt end) with ordinality v(t, o)
      cross join lateral public._bgt_members_in(v.t, p_year, ms) x
    order by 5, 2
  loop
    ip := public._bgt_sum_i(rec.id, p_year, true, ms); ic := public._bgt_sum_i(rec.id, p_year, false, ms);
    ap := public._bgt_sum_a(p_year, array[rec.t], rec.id, p_product, p_biz, true, ms); ac := public._bgt_sum_a(p_year, array[rec.t], rec.id, p_product, p_biz, false, ms);
    has := public._bgt_has_a(p_year, array[rec.t], rec.id, p_product, p_biz, ms);
    -- ยอดของทีมนั้นทั้งทีม (ใช้คำนวณสัดส่วนที่สมาชิกทำได้เทียบกับเป้าทีม/ยอดทีม)
    tb := public._bgt_sum_l(array[rec.t], p_year, p_product, p_biz, true, ms); tbc := public._bgt_sum_l(array[rec.t], p_year, p_product, p_biz, false, ms);
    ta := public._bgt_sum_a(p_year, array[rec.t], null, p_product, p_biz, true, ms); tac := public._bgt_sum_a(p_year, array[rec.t], null, p_product, p_biz, false, ms);
    members := members || jsonb_build_array(jsonb_build_object('memberId', rec.username, 'name', rec.name, 'team', rec.t,
      'indTargetPrem', ip, 'indTargetComm', ic, 'actualPrem', ap, 'actualComm', ac, 'achPrem', public._ach(ap, ip), 'achComm', public._ach(ac, ic),
      'teamContribution', public._ach(ap, tb), 'salesContribution', public._ach(ap, ta),
      'teamContributionComm', public._ach(ac, tbc), 'salesContributionComm', public._ach(ac, tac),
      'remaining', case when ip > 0 then greatest(ip - ap, 0) end, 'status', public._bgt_status(public._ach(ap, ip), ip > 0, has),
      'hasData', has, 'hasTarget', ip > 0, 'lastUpdated', public._bgt_last_a(p_year, array[rec.t], rec.id, p_product, p_biz)));
  end loop;

  return jsonb_build_object('year', p_year, 'month', p_m, 'period', p_period, 'label', v_label,
    'scope', case when is_member then 'self' when public._sees_all(u) then 'company' when u.role in ('VP', 'AVP') then 'group' else 'team' end, 'months', to_jsonb(ms),
    'hasData', public._bgt_has_a(p_year, ateams, self, p_product, p_biz, ms),
    'prem', public._bgt_summ(self, vt, p_year, p_m, ms, p_product, p_biz, true), 'comm', public._bgt_summ(self, vt, p_year, p_m, ms, p_product, p_biz, false),
    'monthly', monthly, 'split', split, 'teams', teams, 'members', members,
    'topTeam', public._bgt_top(teams, 'team'), 'topMember', case when is_member then null else public._bgt_top(members, 'name') end,
    'lastUpdated', public._bgt_last_a(p_year, ateams, self, p_product, p_biz),
    'leaders', leaders,
    'exec', case when public._sees_all(u) then public._bgt_exec(p_year) end);
end $$;

create or replace function public.api_bgt_performance(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int := public._try_int(q->>'year'); m int := public._try_int(q->>'month'); v_period text := coalesce(q->>'period', '');
  v_team text; v_prod text; v_biz text; v_div text;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/performance', false); if g is not null then return g; end if;
  if not public._bgt_year_ok(y) or m is null or m < 1 or m > 12 then perform public._fail('PT400', 'ปี/เดือนไม่ถูกต้อง'); end if;
  if v_period <> all (array['month', 'quarter', 'ytd', 'year']) then v_period := 'month'; end if;
  v_team := nullif(coalesce(q->>'team', ''), 'All'); v_prod := nullif(coalesce(q->>'product', ''), 'All');
  v_biz := nullif(coalesce(q->>'biz', ''), 'All'); v_div := nullif(coalesce(q->>'division', ''), 'All');
  v_team := coalesce(v_team, ''); v_prod := coalesce(v_prod, ''); v_biz := coalesce(v_biz, ''); v_div := coalesce(v_div, '');
  if v_team <> '' and not exists (select 1 from public.teams where name = v_team) then perform public._fail('PT400', 'ทีมไม่ถูกต้อง'); end if;
  if v_team <> '' and not (v_team = any (public._bgt_view_teams(u))) then
    perform public._log(u.username, 'VIEW_PERF', v_team, 'DENIED');
    return public._deny(403, 'ไม่มีสิทธิ์ดูข้อมูลทีมนี้');
  end if;
  return public._bgt_perf(u, y, m, v_period, v_team, v_prod, v_biz, v_div);
end $$;

-- ---------- ตัวช่วยที่ระยะก่อนเตรียมไว้ (แทนที่ด้วยการนับจริง: เป้า / ยอดจริง / ประวัติสมาชิก) ----------
create or replace function public._team_refs(p_team text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'deals', (select count(*) from public.prospects where team = p_team),
    'openDeals', public._team_open_deals(p_team),
    'targets', (select count(*) from public.budget_targets where team = p_team),
    'actuals', (select count(*) from public.budget_actuals where team = p_team),
    'history', (select count(*) from public.member_history where team = p_team),
    'users', (select count(*) from public.profiles where team = p_team and not pending))
$$;
create or replace function public._team_ref_total(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select ((select count(*) from public.prospects where team = p_team) + (select count(*) from public.budget_targets where team = p_team)
        + (select count(*) from public.budget_actuals where team = p_team) + (select count(*) from public.member_history where team = p_team)
        + (select count(*) from public.profiles where team = p_team and not pending))::int
$$;


-- ===== 07_team_moves.sql =====
-- Sales Force on Supabase -- 07: ย้ายลูกทีม (ตั้งล่วงหน้าได้) / เปลี่ยน M / โอนดีล / เรียงลำดับทีม
-- สเปก: reference/server.cs (DoMove, ApplyDue, EffHists, /api/admin/teams*, /api/admin/users/{id}/transfer-deals)
-- ไฟล์นี้แทนที่ _me (เพิ่มการใช้การย้ายที่ถึงเดือนแล้ว), _eff_hists, _team_refs, _team_ref_total และ api_admin_teams ของไฟล์ก่อนหน้า

create table if not exists public.team_moves (
  id         serial primary key,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  from_team  text not null references public.teams(name) on update cascade on delete cascade,
  to_team    text not null references public.teams(name) on update cascade on delete cascade,
  eff        text collate "C" not null check (eff ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  reason     text not null,
  deal_mode  text not null check (deal_mode in ('follow', 'stay', 'none')),
  deal_to    uuid references public.profiles(id) on delete set null,
  by_user    text not null,            -- username ของผู้ตั้งรายการ (เดิม: By)
  at         timestamptz not null default now(),
  status     text not null default 'pending'   -- pending | done | cancelled | failed: <เหตุผล>
);
-- 1 คนมีการย้ายที่รอมีผลได้ครั้งละ 1 รายการ (เดิมตรวจในโค้ด; ที่นี่กันซ้ำที่ฐานข้อมูลด้วย)
create unique index if not exists team_moves_one_pending on public.team_moves (user_id) where status = 'pending';
create index if not exists team_moves_pending_eff on public.team_moves (eff) where status = 'pending';

-- ================= ตัวช่วย =================
-- yyyy-MM ปี 2000–2100 (เดิม: ValidYM) — ที่นี่ตรวจเข้มกว่าเดิมเล็กน้อย: ต้องเป็นตัวเลข 4+2 หลักเท่านั้น
create or replace function public._valid_ym(s text) returns boolean language sql immutable as $$
  select coalesce(s ~ '^[0-9]{4}-[0-9]{2}$' and substr(s, 1, 4)::int between 2000 and 2100 and substr(s, 6, 2)::int between 1 and 12, false)
$$;
create or replace function public._reason_ok(s text) returns boolean language sql immutable as $$
  select char_length(public._trim(s)) between 2 and 200
$$;
-- ล็อกเดียวกับที่ Prospect และ Budget ใช้ (ลำดับ: prospects ก่อน แล้ว budget) เพราะการย้ายแก้ทั้งดีล ยอดจริง และสมาชิกทีม
create or replace function public._tm_lock() returns void language plpgsql as $$
begin perform public._p_lock(); perform public._bgt_lock(); end $$;

create or replace function public._uname(p_id uuid) returns text language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select name from public.profiles where id = p_id), p_id::text)
$$;
create or replace function public._uname_of(p_id uuid) returns text language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select username from public.profiles where id = p_id), p_id::text)
$$;

create or replace function public._move_view(m public.team_moves) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('id', m.id, 'userId', public._uname_of(m.user_id), 'userName', public._uname(m.user_id),
    'fromTeam', m.from_team, 'toTeam', m.to_team, 'eff', m.eff, 'reason', m.reason, 'dealMode', m.deal_mode,
    'dealTo', case when m.deal_to is null then null else public._uname_of(m.deal_to) end,
    'dealToName', case when m.deal_to is null then null else public._uname(m.deal_to) end,
    'by', m.by_user, 'at', public._fmt_ts(m.at), 'status', m.status)
$$;

-- ประวัติที่มีผล = ประวัติสมาชิก + ผลของการย้ายล่วงหน้าที่ยังไม่ถึงเดือนที่มีผล (เดิม: EffHists)
-- เพื่อให้หน้า Budget ของเดือนอนาคตเห็นสมาชิกตามที่ตั้งย้ายไว้
create or replace function public._eff_hists() returns table(kind text, user_id uuid, team text, from_ym text, to_ym text)
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare l public.member_history[]; res public.member_history[]; h public.member_history; mv public.team_moves;
begin
  if not exists (select 1 from public.team_moves where status = 'pending') then
    return query select x.kind, x.user_id, x.team, x.from_ym::text, x.to_ym::text from public.member_history x;
    return;
  end if;
  select coalesce(array_agg(x order by x.id), '{}') into l from public.member_history x;
  for mv in select * from public.team_moves where status = 'pending' order by eff, id loop
    res := '{}';
    foreach h in array l loop
      if h.kind = 'member' and h.user_id = mv.user_id and h.to_ym is null then
        if (h.from_ym collate "C") >= (mv.eff collate "C") then continue; end if;
        h.to_ym := public._prev_ym(mv.eff);
      end if;
      res := res || h;
    end loop;
    h := null; h.kind := 'member'; h.user_id := mv.user_id; h.team := mv.to_team; h.from_ym := mv.eff;
    l := res || h;
  end loop;
  return query select x.kind, x.user_id, x.team, x.from_ym::text, x.to_ym::text from unnest(l) x;
end $$;

-- ข้อมูลที่อ้างอิงทีม: การย้ายที่ยังรอมีผลนับเป็นข้อมูลอ้างอิงด้วย (ลบทีมที่มีคนรอย้ายเข้า/ออกไม่ได้)
create or replace function public._team_refs(p_team text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'deals', (select count(*) from public.prospects where team = p_team),
    'openDeals', public._team_open_deals(p_team),
    'targets', (select count(*) from public.budget_targets where team = p_team),
    'actuals', (select count(*) from public.budget_actuals where team = p_team),
    'history', (select count(*) from public.member_history where team = p_team),
    'users', (select count(*) from public.profiles where team = p_team and not pending),
    'moves', (select count(*) from public.team_moves where status = 'pending' and (from_team = p_team or to_team = p_team)))
$$;
create or replace function public._team_ref_total(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select ((select count(*) from public.prospects where team = p_team)
        + (select count(*) from public.budget_targets where team = p_team)
        + (select count(*) from public.budget_actuals where team = p_team)
        + (select count(*) from public.member_history where team = p_team)
        + (select count(*) from public.profiles where team = p_team and not pending)
        + (select count(*) from public.team_moves where status = 'pending' and (from_team = p_team or to_team = p_team)))::int
$$;

-- ================= ย้ายจริง (เดิม: DoMove) =================
-- เรียกภายใต้ _tm_lock(); คืนข้อความ error ถ้าทำไม่ได้ (ไม่ raise) / null ถ้าสำเร็จ
create or replace function public._do_move(p_move int) returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare mv public.team_moves; m public.profiles; dt public.profiles; n_open int; fp text; tp text; d record;
begin
  select * into mv from public.team_moves where id = p_move for update;
  select * into m from public.profiles where id = mv.user_id for update;
  if not found then return 'ไม่พบผู้ใช้'; end if;
  if m.team is distinct from mv.from_team or not public._is_sales(m.role) then return 'ทีม/บทบาทปัจจุบันของผู้ใช้เปลี่ยนไปแล้ว'; end if;
  select count(*) into n_open from public.prospects where owner_id = m.id and public._tracked(probability);
  if n_open > 0 and mv.deal_mode = 'stay' then
    select * into dt from public.profiles x where x.id = mv.deal_to and x.active and not x.pending and public._team_role(x.role)
      and x.team = mv.from_team and x.id <> m.id;
    if not found then return 'ผู้รับโอนดีลไม่อยู่ในทีมเดิมหรือถูกปิดบัญชีแล้ว'; end if;
  end if;
  -- เดิม: ตอนตั้งไม่มีดีลเปิด (none) แต่ตอนถึงเดือนมีดีลเปิดแล้ว -> โปรแกรมเดิมล้ม; ที่นี่ไม่ย้ายและแจ้งเหตุผล
  if n_open > 0 and mv.deal_mode = 'none' then
    return 'ตอนตั้งย้ายไม่มีดีลเปิด แต่ตอนนี้มีดีลเปิด ' || n_open || ' รายการ — ยกเลิกแล้วตั้งย้ายใหม่เพื่อเลือกวิธีจัดการดีล';
  end if;
  select product into fp from public.teams where name = mv.from_team;
  select product into tp from public.teams where name = mv.to_team;
  -- ยอดจริงตั้งแต่เดือนที่มีผลย้ายไปนับกับทีมใหม่ (ถ้า Product เท่ากัน) — ถ้าทีมใหม่มีแถวเดียวกันอยู่แล้วจะย้ายไม่ได้ (เดิม: เกิดแถวซ้ำ)
  if fp is not distinct from tp then
    if exists (select 1 from public.budget_actuals a join public.budget_actuals b on b.year = a.year and b.month = a.month and b.member_id = a.member_id
                 and b.product = a.product and b.biz = a.biz and b.team = mv.to_team
               where a.member_id = m.id and a.team = mv.from_team and public._ym(a.year, a.month) >= mv.eff) then
      return 'มียอดจริงของ ' || m.name || ' ในทีม ' || mv.to_team || ' เดือนเดียวกันอยู่แล้ว — ตรวจยอดจริงก่อนย้าย';
    end if;
  end if;
  perform public._close_hist('member', m.id, public._prev_ym(mv.eff));
  insert into public.member_history(kind, user_id, team, from_ym) values ('member', m.id, mv.to_team, mv.eff);
  if fp is not distinct from tp then
    update public.budget_actuals set team = mv.to_team
      where member_id = m.id and team = mv.from_team and public._ym(year, month) >= mv.eff;
  end if;
  update public.profiles set team = mv.to_team where id = m.id;   -- trigger ประวัติไม่ทำอะไรเพิ่ม เพราะประวัติตรงกับทีมใหม่แล้ว
  update public.team_moves set status = 'done' where id = mv.id;
  for d in select id from public.prospects where owner_id = m.id and public._tracked(probability) order by id loop
    if mv.deal_mode = 'follow' then
      update public.prospects set team = mv.to_team, updated_by = 'ระบบ', updated_at = now() where id = d.id;
      insert into public.prospect_history(prospect_id, usr, text) values (d.id, 'ระบบ', 'ย้ายตามเซลส์ ' || m.name || ': ' || mv.from_team || ' → ' || mv.to_team);
    else
      update public.prospects set owner_id = dt.id, sales = dt.name, updated_by = 'ระบบ', updated_at = now() where id = d.id;
      insert into public.prospect_history(prospect_id, usr, text) values (d.id, 'ระบบ', 'โอนดีลจาก ' || m.name || ' ให้ ' || dt.name || ' (ย้ายทีม)');
    end if;
  end loop;
  return null;
end $$;

-- ใช้การย้ายล่วงหน้าที่ถึงเดือนที่มีผลแล้ว (เดิม: middleware เรียก ApplyDue ก่อนทุกคำขอ)
create or replace function public._apply_due() returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare cur text := public._cur_ym(); mv public.team_moves; err text;
begin
  if not exists (select 1 from public.team_moves where status = 'pending' and eff <= (cur collate "C")) then return; end if;
  perform public._tm_lock();
  for mv in select * from public.team_moves where status = 'pending' and eff <= (cur collate "C") order by id loop
    continue when (select status from public.team_moves where id = mv.id) <> 'pending';   -- อีกคำขอใช้ไปแล้วระหว่างรอล็อก
    begin
      err := public._do_move(mv.id);
    exception when others then
      err := 'ข้อผิดพลาดของระบบ: ' || sqlerrm;
    end;
    if err is not null then
      update public.team_moves set status = 'failed: ' || err where id = mv.id;
      perform public._log('system', 'TEAM_MOVE_APPLY', public._uname_of(mv.user_id), 'FAILED', err);
    else
      perform public._log('system', 'TEAM_MOVE_APPLY', public._uname_of(mv.user_id), 'OK', mv.from_team || '->' || mv.to_team || ' มีผล ' || public._my(mv.eff));
    end if;
  end loop;
end $$;

-- _me เดิม (02_core.sql) + ใช้การย้ายที่ถึงเดือนแล้วก่อนอ่านข้อมูลผู้ใช้
create or replace function public._me(allow_must_change boolean default false)
returns public.profiles language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare r public.profiles;
begin
  if auth.uid() is null then perform public._fail('PT401', 'กรุณาเข้าสู่ระบบ'); end if;
  perform public._apply_due();
  select * into r from public.profiles where id = auth.uid();
  if not found then perform public._fail('PT401', 'กรุณาเข้าสู่ระบบ'); end if;
  if r.pending then perform public._fail('PT403', 'บัญชีของคุณรอผู้ดูแลระบบอนุมัติ — เมื่ออนุมัติแล้วจึงจะเข้าใช้งานได้'); end if;
  if not r.active then perform public._fail('PT403', 'บัญชีนี้ถูกปิดการใช้งาน'); end if;
  if r.must_change and not allow_must_change then perform public._fail('PT405', 'กรุณาเปลี่ยนรหัสผ่านก่อนใช้งาน'); end if;
  return r;
end $$;

-- ================= API =================
create or replace function public.api_admin_teams() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object(
    'divisions', to_jsonb(public._m_names('division', true)), 'products', to_jsonb(public._m_names('bgt_product', true)),
    'month', public._cur_ym(),
    'teams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'division', t.division, 'product', t.product, 'active', t.active, 'order', t.ord,
        'manager', (select jsonb_build_object('id', m.username, 'name', m.name, 'type', m.sales_type) from public.profiles m
                    where m.role = 'M' and m.team = t.name and not m.pending and m.active order by m.created_at, m.username limit 1),
        'leaders', coalesce((select jsonb_agg(jsonb_build_object('id', s.username, 'name', s.name, 'role', s.role, 'position', coalesce(s.pos_name, s.role)) order by s.role desc, s.name)
                             from public.team_access a join public.profiles s on s.id = a.user_id where a.team_id = t.id and s.role in ('VP', 'AVP') and s.active), '[]'::jsonb),
        'members', coalesce((select jsonb_agg(jsonb_build_object('id', m.username, 'name', m.name, 'role', m.role, 'position', coalesce(m.pos_name, m.role), 'type', m.sales_type, 'active', m.active, 'placeholder', m.placeholder, 'openDeals', public._open_deals(m.username)) order by m.username)
                              from public.profiles m where public._is_sales(m.role) and m.team = t.name and not m.pending), '[]'::jsonb),
        'refs', public._team_refs(t.name), 'canDelete', public._team_ref_total(t.name) = 0) order by t.ord, t.name) from public.teams t), '[]'::jsonb),
    'moves', coalesce((select jsonb_agg(public._move_view(x) order by x.id desc) from (select * from public.team_moves order by id desc limit 100) x), '[]'::jsonb),
    'history', coalesce((select jsonb_agg(jsonb_build_object('kind', h.kind, 'userId', p.username, 'userName', p.name || case when p.deleted_at is not null then ' (ลบแล้ว)' else '' end, 'team', h.team, 'from', h.from_ym, 'to', h.to_ym)
                                          order by p.username, h.from_ym, h.id)
                         from public.member_history h join public.profiles p on p.id = h.user_id), '[]'::jsonb),
    'candidates', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'role', x.role, 'team', x.team) order by x.username)
                             from public.profiles x where not public._teamless(x.role) and not x.pending and x.active and x.team is not null), '[]'::jsonb));
end $$;

-- เรียงลำดับทีม: ต้องส่ง id ของทุกทีม ไม่ซ้ำ
create or replace function public.api_admin_reorder_teams(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; ids text[]; before text; after text; i int;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if b is null or jsonb_typeof(b->'ids') is distinct from 'array'
     or exists (select 1 from jsonb_array_elements(b->'ids') e where jsonb_typeof(e) <> 'string') then
    perform public._fail('PT400', 'รายการเรียงลำดับไม่ครบ/ไม่ถูกต้อง');
  end if;
  select coalesce(array_agg(e order by o), '{}') into ids from jsonb_array_elements_text(b->'ids') with ordinality as x(e, o);
  perform public._tm_lock();
  if cardinality(ids) <> (select count(*) from public.teams)
     or cardinality(ids) <> (select count(distinct e) from unnest(ids) e)
     or exists (select 1 from unnest(ids) e where not exists (select 1 from public.teams t where t.id = e)) then
    perform public._fail('PT400', 'รายการเรียงลำดับไม่ครบ/ไม่ถูกต้อง');
  end if;
  select string_agg(name, ',' order by ord, name) into before from public.teams;
  for i in 1 .. cardinality(ids) loop
    update public.teams set ord = i - 1 where id = ids[i];
  end loop;
  select string_agg(name, ',' order by ord, name) into after from public.teams;
  perform public._log(u.username, 'TEAM_REORDER', 'teams', 'OK', before || ' -> ' || after);
  return jsonb_build_object('ok', true);
end $$;

-- ย้ายลูกทีม: q.preview = '1' -> ดูสรุปอย่างเดียว (ไม่เขียนข้อมูล)
create or replace function public.api_admin_team_transfer(q jsonb, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; m public.profiles; dt public.profiles; t public.teams; preview boolean; v_eff text; v_reason text; v_mode text;
        oh public.member_history; late int; n_open int; fut boolean; summary text; mv public.team_moves; err text; cur_prod text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  preview := coalesce(q->>'preview', '') = '1';
  b := coalesce(b, '{}'::jsonb);
  perform public._tm_lock();
  select * into m from public.profiles where username = public._jstr(b, 'userId');
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  if not public._is_sales(m.role) or m.pending or not m.active or m.team is null then
    perform public._fail('PT400', 'ย้ายได้เฉพาะ AM / Sale Rep. ที่เปิดใช้งานและมีทีมอยู่แล้ว — ตำแหน่ง M ให้ใช้ "เปลี่ยน M"');
  end if;
  select * into t from public.teams x where x.id = public._jstr(b, 'toTeamId') or x.name = public._jstr(b, 'toTeam') order by x.ord, x.name limit 1;
  if not found or not t.active then perform public._fail('PT400', 'ทีมปลายทางไม่ถูกต้อง/ถูกปิดใช้งาน'); end if;
  if t.name = m.team then perform public._fail('PT400', 'อยู่ทีมนี้อยู่แล้ว'); end if;
  v_eff := public._jstr(b, 'eff');
  if not public._valid_ym(v_eff) then perform public._fail('PT400', 'เดือนที่มีผลต้องอยู่ในรูปแบบ yyyy-MM'); end if;
  v_reason := public._trim(public._jstr(b, 'reason'));
  if not public._reason_ok(v_reason) then perform public._fail('PT400', 'ต้องระบุเหตุผล (2–200 ตัวอักษร)'); end if;
  select * into oh from public.member_history where kind = 'member' and user_id = m.id and to_ym is null order by id limit 1;
  if found and v_eff <= (oh.from_ym collate "C") and oh.from_ym <> '2000-01' then
    perform public._fail('PT400', 'เดือนที่มีผลต้องหลังเดือนที่เริ่มอยู่ทีมปัจจุบัน (' || public._my(oh.from_ym) || ')');
  end if;
  if exists (select 1 from public.team_moves where user_id = m.id and status = 'pending') then
    perform public._fail('PT409', 'มีการย้ายล่วงหน้าที่ยังไม่ถึงเวลาของคนนี้อยู่แล้ว — ยกเลิกก่อน');
  end if;
  select count(*) into late from public.budget_actuals a where a.member_id = m.id and a.team = m.team and public._ym(a.year, a.month) >= (v_eff collate "C");
  select product into cur_prod from public.teams where name = m.team;
  if late > 0 and cur_prod is distinct from t.product then
    perform public._fail('PT409', 'มียอดจริงของทีมเดิมตั้งแต่เดือนที่มีผล ' || late || ' รายการ และทีมใหม่เป็นคนละ Product — เลือกเดือนที่มีผลให้หลังเดือนที่บันทึกยอดล่าสุด');
  end if;
  select count(*) into n_open from public.prospects where owner_id = m.id and public._tracked(probability);
  v_mode := public._jstr(b, 'dealMode');
  if n_open > 0 then
    if v_mode is null or v_mode not in ('follow', 'stay') then
      perform public._fail('PT400', 'มีดีลที่ยังเปิดอยู่ ' || n_open || ' รายการ — ต้องเลือกว่า "ย้ายดีลตามคน" หรือ "ดีลอยู่ทีมเดิมและโอนให้คนที่เลือก"');
    end if;
    if v_mode = 'stay' then
      select * into dt from public.profiles x where x.username = public._jstr(b, 'dealTo') and x.active and not x.pending
        and public._team_role(x.role) and x.team = m.team and x.id <> m.id;
      if not found then perform public._fail('PT400', 'ต้องเลือกผู้รับโอนดีลที่อยู่ในทีมเดิมและยังใช้งานอยู่'); end if;
    end if;
  end if;
  fut := v_eff > (public._cur_ym() collate "C");
  summary := case when late > 0 then '[ยอดจริง ' || late || ' รายการตั้งแต่เดือนที่มีผลจะนับให้ทีมใหม่ · ก่อนหน้านั้นยังเป็นของ ' || m.team || '] ' else '' end
    || 'ย้าย ' || m.name || ' จาก ' || m.team || ' → ' || t.name || ' มีผล ' || public._my(v_eff)
    || case when n_open > 0 then ' · ดีลเปิด ' || n_open || ' รายการ → ' || case when v_mode = 'follow' then 'ย้ายตามคน' else 'โอนให้ ' || dt.name end
            else ' · ไม่มีดีลเปิด' end
    || case when fut then ' (ตั้งล่วงหน้า ระบบใช้จริงเมื่อถึงเดือนนั้น)' else '' end;
  if preview then return jsonb_build_object('preview', true, 'summary', summary, 'openDeals', n_open, 'future', fut); end if;
  insert into public.team_moves(user_id, from_team, to_team, eff, reason, deal_mode, deal_to, by_user)
    values (m.id, m.team, t.name, v_eff, v_reason, case when n_open > 0 then v_mode else 'none' end, case when n_open > 0 and v_mode = 'stay' then dt.id end, u.username)
    returning * into mv;
  if not fut then
    err := public._do_move(mv.id);
    if err is not null then perform public._fail('PT409', err); end if;   -- raise: ย้อนกลับทั้งหมด รวมถึงรายการที่เพิ่งเพิ่ม
    select * into mv from public.team_moves where id = mv.id;
  end if;
  perform public._log(u.username, 'TEAM_TRANSFER', m.username, 'OK', summary || '; เหตุผล: ' || v_reason);
  return jsonb_build_object('summary', summary, 'applied', not fut, 'move', public._move_view(mv));
end $$;

create or replace function public.api_admin_cancel_move(p_id int) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; mv public.team_moves;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  perform public._tm_lock();
  select * into mv from public.team_moves where id = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบรายการ'); end if;
  if mv.status <> 'pending' then perform public._fail('PT409', 'ยกเลิกได้เฉพาะรายการที่ยังไม่มีผล'); end if;
  update public.team_moves set status = 'cancelled' where id = mv.id;
  perform public._log(u.username, 'TEAM_MOVE_CANCEL', public._uname_of(mv.user_id), 'OK', mv.from_team || '->' || mv.to_team || ' มีผล ' || public._my(mv.eff));
  return jsonb_build_object('ok', true);
end $$;

-- เปลี่ยน M (หัวหน้าทีม): มีผลได้ไม่เกินเดือนปัจจุบัน, M คนเดิมกลับเป็น AM ของทีม
create or replace function public.api_admin_team_manager(p_id text, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t public.teams; nm public.profiles; om public.profiles; has_old boolean; v_eff text; v_reason text; oh public.member_history;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  b := coalesce(b, '{}'::jsonb);
  perform public._tm_lock();
  select * into t from public.teams where id = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบทีม'); end if;
  if not t.active then perform public._fail('PT400', 'ทีมถูกปิดใช้งาน'); end if;
  select * into nm from public.profiles where username = public._jstr(b, 'userId') and not pending and active;
  if not found or public._teamless(nm.role) then perform public._fail('PT400', 'ผู้ใช้ที่เลือกไม่ถูกต้อง'); end if;
  v_eff := public._jstr(b, 'eff');
  if not public._valid_ym(v_eff) then perform public._fail('PT400', 'เดือนที่มีผลต้องอยู่ในรูปแบบ yyyy-MM'); end if;
  if v_eff > (public._cur_ym() collate "C") then perform public._fail('PT400', 'เปลี่ยน M มีผลได้ไม่เกินเดือนปัจจุบัน (ยังไม่รองรับตั้งล่วงหน้า)'); end if;
  v_reason := public._trim(public._jstr(b, 'reason'));
  if not public._reason_ok(v_reason) then perform public._fail('PT400', 'ต้องระบุเหตุผล (2–200 ตัวอักษร)'); end if;
  if exists (select 1 from public.team_moves where user_id = nm.id and status = 'pending') then
    perform public._fail('PT409', nm.name || ' มีการย้ายทีมล่วงหน้าที่ยังไม่มีผลอยู่ — ยกเลิกก่อน');
  end if;
  if nm.team is not null and nm.team <> t.name then
    perform public._fail('PT409', nm.name || ' อยู่ทีม ' || nm.team || ' — ย้ายเข้าทีมนี้ก่อน (ระบบรองรับ M ทีมเดียว)');
  end if;
  select * into om from public.profiles x where x.role = 'M' and x.team = t.name and not x.pending and x.id <> nm.id order by x.created_at, x.username limit 1;
  has_old := found;
  if nm.role = 'M' and not has_old then perform public._fail('PT400', nm.name || ' เป็น M ของทีมนี้อยู่แล้ว'); end if;
  select * into oh from public.member_history where kind = 'member' and user_id = nm.id and to_ym is null order by id limit 1;
  if found and v_eff <= (oh.from_ym collate "C") and oh.from_ym <> '2000-01' then
    perform public._fail('PT400', 'เดือนที่มีผลต้องหลังเดือนที่ ' || nm.name || ' เข้าทีม (' || public._my(oh.from_ym) || ')');
  end if;
  select * into oh from public.member_history where kind = 'manager' and team = t.name and to_ym is null order by id limit 1;
  if found and v_eff <= (oh.from_ym collate "C") and oh.from_ym <> '2000-01' then
    perform public._fail('PT400', 'เดือนที่มีผลต้องหลังเดือนที่ M คนเดิมเริ่ม (' || public._my(oh.from_ym) || ')');
  end if;
  -- ปรับประวัติก่อน (ด้วยเดือนที่มีผล) แล้วจึงแก้ profiles: trigger ประวัติจะไม่ทำอะไรเพิ่มเพราะประวัติตรงแล้ว
  if has_old then
    perform public._reconcile(om.id, 'AM', om.team, om.pending, v_eff);
    update public.profiles set role = 'AM', pos_name = null where id = om.id;
  end if;
  perform public._reconcile(nm.id, 'M', t.name, false, v_eff);
  update public.profiles set role = 'M', pos_name = null, team = t.name,
    modules = case when 'budget' = any(modules) then modules else array_append(modules, 'budget') end
    where id = nm.id;
  perform public._log(u.username, 'TEAM_MANAGER', t.name, 'OK',
    'M ' || case when has_old then om.name else '(ไม่มี)' end || ' -> ' || nm.name || ' มีผล ' || public._my(v_eff)
    || case when has_old then ' (' || om.name || ' เป็น AM ของทีม)' else '' end || '; เหตุผล: ' || v_reason);
  return jsonb_build_object('ok', true, 'manager', nm.name, 'previous', case when has_old then om.name end);
end $$;

-- โอนดีลที่ยังเปิดอยู่ทั้งหมดของผู้ใช้ให้ M / AM / Sale Rep. อีกคน (ดีลย้ายไปทีมของผู้รับ)
create or replace function public.api_admin_transfer_deals(p_id text, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; fr public.profiles; tu public.profiles; v_reason text; d record; n int := 0;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  b := coalesce(b, '{}'::jsonb);
  perform public._tm_lock();
  select * into fr from public.profiles where username = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  select * into tu from public.profiles x where x.username = public._jstr(b, 'toUserId') and x.active and not x.pending
    and public._team_role(x.role) and x.team is not null;
  if not found or tu.id = fr.id then perform public._fail('PT400', 'ผู้รับโอนไม่ถูกต้อง (ต้องเป็น M / AM / Sale Rep. ที่ใช้งานอยู่)'); end if;
  v_reason := public._trim(public._jstr(b, 'reason'));
  if not public._reason_ok(v_reason) then perform public._fail('PT400', 'ต้องระบุเหตุผล (2–200 ตัวอักษร)'); end if;
  for d in select id from public.prospects where owner_id = fr.id and public._tracked(probability) order by id loop
    update public.prospects set owner_id = tu.id, sales = tu.name, team = tu.team, updated_by = u.name, updated_at = now() where id = d.id;
    insert into public.prospect_history(prospect_id, usr, text) values (d.id, u.name, 'โอนดีลจาก ' || fr.name || ' ให้ ' || tu.name || ' (' || v_reason || ')');
    n := n + 1;
  end loop;
  perform public._log(u.username, 'TRANSFER_DEALS', fr.username, 'OK',
    n || ' ดีลเปิด: ' || fr.name || ' (' || coalesce(fr.team, '') || ') -> ' || tu.name || ' (' || tu.team || '); เหตุผล: ' || v_reason);
  return jsonb_build_object('transferred', n);
end $$;

-- ระยะที่ 8: ผู้ดูแลหลายทีม (VP / AVP) กำหนดที่หน้าผู้ใช้ (viewTeams ใน api_admin_update_user) แทนการตั้ง Senior Manager ต่อทีม
drop function if exists public.api_admin_team_sm(text, jsonb);


-- ===== 08_import.sql =====
-- Sales Force on Supabase -- 08: นำเข้าข้อมูลจาก Excel (Import Wizard)
-- สเปก: reference/server.cs ส่วน "ข. นำเข้าข้อมูลจาก Excel" (AnalyzeImport, ImpReport, /api/admin/import/*)
-- ไฟล์ .xlsx ถูกอ่าน "ในเบราว์เซอร์ของผู้ใช้" (web/xlsx-local.js) ไม่ถูกอัปโหลดไปที่ใด
-- เบราว์เซอร์ส่งเฉพาะค่าของเซลล์ที่ใช้ (ตาม Sheet / แถวหัวตาราง / คอลัมน์ที่แมป) เป็น JSON มาให้ฟังก์ชันตรวจ/นำเข้าที่นี่
-- รูปแบบ sh (ข้อมูล Sheet ที่ส่งมา):
--   null = ไม่พบ Sheet ที่เลือก, {"error":true} = อ่าน Sheet ไม่ได้
--   {"hdr": true/false (มีแถวหัวตารางนั้นใน Sheet), "pre": [ค่าเซลล์ของแถวก่อนหัวตาราง ตามลำดับ], "rows": [[เลขแถว, {"A": ค่า, ...}], ...]}
--   ค่าเซลล์ = ข้อความ (string) หรือ ตัวเลข (number) ตามชนิดเซลล์ใน Excel

create table if not exists public.import_batches (
  id            int primary key,
  kind          text not null check (kind in ('prospect', 'target', 'actual')),
  at            timestamptz not null default now(),
  stamp         timestamptz not null,           -- updated_at ที่แถวของ batch นี้ได้รับ (ใช้ตรวจว่าถูกแก้ต่อหรือยังก่อนย้อน)
  by_user       text not null,                  -- username ของผู้นำเข้า
  file_name     text not null default '',
  added         int not null default 0,
  updated       int not null default 0,
  skipped       int not null default 0,
  rolled_back   boolean not null default false,
  rolled_back_at timestamptz,
  year          int not null default 0,
  new_users     uuid[] not null default '{}',
  new_insurers  text[] not null default '{}',
  added_ids     text[] not null default '{}',
  old_rows      jsonb not null default '[]',    -- สำเนาแถวเดิมก่อนอัปเดต (ใช้ย้อน)
  hist_ids      bigint[] not null default '{}', -- ประวัติดีลที่ batch นี้เพิ่มให้ดีลเดิม (ลบเมื่อย้อน)
  info          jsonb
);
-- ชื่อบริษัทประกันในไฟล์ -> ชื่อที่ยืนยันแล้ว (จำไว้ใช้ครั้งถัดไป; เดิม: insAlias)
create table if not exists public.import_ins_alias (key text primary key, value text not null);
-- ชื่อเซลส์ในไฟล์ (หรือ ชื่อ|ทีม) -> username / __manager__ (จำไว้ใช้ครั้งถัดไป; เดิม: ownerMap)
create table if not exists public.import_owner_map (key text primary key, value text not null);

-- ================= ตัวช่วยอ่านค่าเซลล์ (เทียบเท่า NormWs / NormKey / NormName / NormTeam / CellTxt / CellNum) =================
create or replace function public._imp_ws(s text) returns text language sql immutable as $$
  select regexp_replace(public._trim(s), '[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+', ' ', 'g')
$$;
create or replace function public._imp_key(s text) returns text language sql immutable as $$ select upper(public._imp_ws(s)) $$;
create or replace function public._imp_name(s text) returns text language sql immutable as $$ select lower(public._imp_ws(s)) $$;
create or replace function public._imp_team(s text) returns text language sql immutable as $$
  select upper(regexp_replace(coalesce(s, ''), '[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]', '', 'g'))
$$;
create or replace function public._imp_txt(c jsonb) returns text language sql immutable as $$
  select case jsonb_typeof(c) when 'string' then public._trim(c #>> '{}')
                              when 'number' then trim_scale(round((c #>> '{}')::numeric, 10))::text else '' end
$$;
create or replace function public._imp_numtxt(s text) returns numeric language plpgsql immutable as $$
begin
  s := public._trim(s);
  if s !~ '^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]{1,4})?$' then return null; end if;
  return s::numeric;
exception when others then return null;
end $$;
create or replace function public._imp_num(c jsonb) returns numeric language plpgsql immutable as $$
declare s text;
begin
  if jsonb_typeof(c) = 'number' then return (c #>> '{}')::numeric; end if;
  if jsonb_typeof(c) is distinct from 'string' then return null; end if;
  s := public._trim(replace(replace(c #>> '{}', ',', ''), ' ', ''));
  if s = '' or s = '-' then return null; end if;
  return public._imp_numtxt(s);
end $$;
-- คอลัมน์ที่แมป (ตัวอักษร A–XFD) หรือ null
create or replace function public._imp_col(map jsonb, f text) returns text language sql immutable as $$
  select case when upper(public._trim(map ->> f)) ~ '^[A-Z]{1,3}$' then upper(public._trim(map ->> f)) end
$$;
-- เลือกค่าจากรายการ (ไม่สนตัวพิมพ์/ช่องว่างซ้ำ แล้วลองแบบไม่สนช่องว่างเลย) เดิม: CanonList
create or replace function public._imp_canon(raw text, list text[]) returns text language sql immutable as $$
  select coalesce((select x from unnest(list) with ordinality a(x, o) where public._imp_key(x) = public._imp_key(raw) order by o limit 1),
                  (select x from unnest(list) with ordinality a(x, o) where replace(public._imp_key(x), ' ', '') = replace(public._imp_key(raw), ' ', '') order by o limit 1))
$$;
-- วันที่ (เดิม: ParseXDate) คืน {"iso": "yyyy-MM-dd" หรือ "", "err": ข้อความ หรือ null, "bud": ปี พ.ศ.}
create or replace function public._imp_date(c jsonb) returns jsonb language plpgsql immutable as $$
declare s text; n numeric; d date; m text[]; y int; bud boolean := false;
begin
  if c is null or jsonb_typeof(c) not in ('string', 'number') then return jsonb_build_object('iso', ''); end if;
  if jsonb_typeof(c) = 'number' then
    n := (c #>> '{}')::numeric;
    if n >= 1 and n < 2958466 then d := date '1899-12-30' + floor(n)::int;
    else return jsonb_build_object('iso', '', 'err', 'เลขวันที่ "' || public._imp_txt(c) || '" ไม่ถูกต้อง'); end if;
  else
    s := public._trim(c #>> '{}');
    if s = '' or upper(s) = 'TBA' or s = '-' then return jsonb_build_object('iso', ''); end if;
    begin
      m := regexp_match(s, '^([0-9]{1,2})/([0-9]{1,2})/([0-9]{4})$');                                     -- dd/MM/yyyy, d/M/yyyy
      if m is not null then d := make_date(m[3]::int, m[2]::int, m[1]::int); end if;
      if d is null then m := regexp_match(s, '^([0-9]{1,2})-([0-9]{1,2})-([0-9]{4})$');                    -- dd-MM-yyyy, d-M-yyyy
        if m is not null then d := make_date(m[3]::int, m[2]::int, m[1]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{4})[-/]([0-9]{2})[-/]([0-9]{2})$');                  -- yyyy-MM-dd, yyyy/MM/dd
        if m is not null and substr(s, 5, 1) = substr(s, 8, 1) then d := make_date(m[1]::int, m[2]::int, m[3]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{2})\.([0-9]{2})\.([0-9]{4})$');                      -- dd.MM.yyyy
        if m is not null then d := make_date(m[3]::int, m[2]::int, m[1]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{1,2})/([0-9]{1,2})/([0-9]{2})$');                    -- d/M/yy (00–49 = 20xx)
        if m is not null then d := make_date(case when m[3]::int <= 49 then 2000 else 1900 end + m[3]::int, m[2]::int, m[1]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{4})-([0-9]{2})-([0-9]{2}) ([0-9]{2}):([0-9]{2}):([0-9]{2})$');   -- yyyy-MM-dd HH:mm:ss
        if m is not null and m[4]::int <= 23 and m[5]::int <= 59 and m[6]::int <= 59 then d := make_date(m[1]::int, m[2]::int, m[3]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{2})/([0-9]{2})/([0-9]{4}) ([0-9]{2}):([0-9]{2}):([0-9]{2})$');   -- dd/MM/yyyy HH:mm:ss
        if m is not null and m[4]::int <= 23 and m[5]::int <= 59 and m[6]::int <= 59 then d := make_date(m[3]::int, m[2]::int, m[1]::int); end if; end if;
    exception when others then d := null;
    end;
    if d is null then
      n := public._imp_numtxt(s);
      if n is not null and n >= 1 and n < 2958466 then d := date '1899-12-30' + floor(n)::int;
      else return jsonb_build_object('iso', '', 'err', 'วันที่ "' || s || '" อ่านไม่ได้ (ใช้ dd/mm/yyyy หรือเลขวันที่ Excel)'); end if;
    end if;
  end if;
  y := extract(year from d)::int;
  if y > 2400 and y < 2700 then d := (d - interval '543 years')::date; bud := true; y := extract(year from d)::int; end if;
  if y < 1990 or y > 2100 then return jsonb_build_object('iso', '', 'err', 'ปี ' || y || ' ผิดปกติ'); end if;
  return jsonb_build_object('iso', to_char(d, 'YYYY-MM-DD'), 'bud', bud);
end $$;

-- คำเตือนแบบรวมกลุ่ม (เดิม: ImpCtx.W) / แถวที่อ่านไม่ผ่าน (เก็บ 300 รายการแรก) / นับตามกลุ่ม
create or replace function public._imp_w(wl jsonb, code text, msg text, rn int) returns jsonb language plpgsql immutable as $$
declare i int;
begin
  select o - 1 into i from jsonb_array_elements(wl) with ordinality a(e, o) where e->>'key' = code;
  if i is null then return wl || jsonb_build_array(jsonb_build_object('key', code, 'message', msg, 'count', 1, 'rows', jsonb_build_array(rn))); end if;
  return jsonb_set(jsonb_set(wl, array[i::text, 'count'], to_jsonb((wl->i->>'count')::int + 1)), array[i::text, 'rows'],
                   case when jsonb_array_length(wl->i->'rows') < 10 then (wl->i->'rows') || to_jsonb(rn) else wl->i->'rows' end);
end $$;
create or replace function public._imp_err(errs jsonb, rn int, msg text) returns jsonb language sql immutable as $$
  select case when jsonb_array_length(errs) < 300 then errs || jsonb_build_array(jsonb_build_object('row', rn, 'message', msg)) else errs end
$$;
create or replace function public._imp_inc(o jsonb, k text) returns jsonb language sql immutable as $$
  select jsonb_set(o, array[k], to_jsonb(coalesce((o->>k)::int, 0) + 1))
$$;
-- ชื่อบริษัทประกันที่พบ (จัดกลุ่มตาม NormKey เก็บรูปแบบที่พบ+จำนวน ตามลำดับที่พบ)
create or replace function public._imp_see(g jsonb, raw text) returns jsonb language plpgsql immutable as $$
declare k text := public._imp_key(raw); t text := public._imp_ws(raw); i int; j int;
begin
  if k = '' then return g; end if;
  select o - 1 into i from jsonb_array_elements(g) with ordinality a(e, o) where e->>'key' = k;
  if i is null then return g || jsonb_build_array(jsonb_build_object('key', k, 'variants', jsonb_build_array(jsonb_build_object('raw', t, 'count', 1)))); end if;
  select o - 1 into j from jsonb_array_elements(g->i->'variants') with ordinality a(e, o) where e->>'raw' = t;
  if j is null then return jsonb_set(g, array[i::text, 'variants'], (g->i->'variants') || jsonb_build_array(jsonb_build_object('raw', t, 'count', 1))); end if;
  return jsonb_set(g, array[i::text, 'variants', j::text, 'count'], to_jsonb((g->i->'variants'->j->>'count')::int + 1));
end $$;
-- ชื่อเซลส์ที่จับคู่ไม่ได้ (นับแถว + ทีมที่พบ)
create or replace function public._imp_miss(om jsonb, k text, raw text, p_team text) returns jsonb language plpgsql immutable as $$
declare i int;
begin
  select o - 1 into i from jsonb_array_elements(om) with ordinality a(e, o) where e->>'key' = k;
  if i is null then
    return om || jsonb_build_array(jsonb_build_object('key', k, 'name', raw, 'count', 1, 'teams', case when p_team is null then '[]'::jsonb else jsonb_build_array(p_team) end));
  end if;
  om := jsonb_set(om, array[i::text, 'count'], to_jsonb((om->i->>'count')::int + 1));
  if p_team is not null and not (om->i->'teams') @> to_jsonb(p_team) then om := jsonb_set(om, array[i::text, 'teams'], (om->i->'teams') || to_jsonb(p_team)); end if;
  return om;
end $$;

-- บัญชีใหม่ที่จะสร้าง (เดิม: newOwners[key] = (ชื่อ, ทีม) — ค่าล่าสุดทับ แต่คงลำดับเดิม)
create or replace function public._imp_newown(nw jsonb, own jsonb) returns jsonb language sql immutable as $$
  select case when exists (select 1 from jsonb_array_elements(nw) e where e->>'key' = own->>'new')
    then (select jsonb_agg(case when e->>'key' = own->>'new' then jsonb_build_object('key', own->>'new', 'name', own->>'name', 'team', own->>'team') else e end order by o)
          from jsonb_array_elements(nw) with ordinality a(e, o))
    else nw || jsonb_build_array(jsonb_build_object('key', own->>'new', 'name', own->>'name', 'team', own->>'team')) end
$$;
create or replace function public._imp_uj(x public.profiles) returns jsonb language sql immutable as $$
  select jsonb_build_object('uid', x.id, 'username', x.username, 'name', x.name, 'team', x.team)
$$;
create or replace function public._imp_team_mgr(p_team text) returns public.profiles language sql stable security definer set search_path = public, pg_temp as $$
  select * from public.profiles where role = 'M' and team = p_team and not pending and active order by created_at, username limit 1
$$;
-- หาเจ้าของจากชื่อเซลส์ (เดิม: ResolveOwner) คืน ผู้ใช้ / {"new": key} (สร้างบัญชีรอเปิดใช้) / null (จับคู่ไม่ได้)
create or replace function public._imp_find_owner(omap jsonb, raw text, p_team text) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare k text := public._imp_name(raw); dec text := omap ->> public._imp_name(raw); sv text; x public.profiles; n int;
begin
  if dec = '__manager__' then
    x := public._imp_team_mgr(p_team); if x.id is not null then return public._imp_uj(x); end if;
  elsif dec = '__new__' and p_team is not null and raw <> '' then
    return jsonb_build_object('new', k || '|' || public._imp_team(p_team), 'name', raw, 'team', p_team);
  elsif coalesce(dec, '') <> '' then
    select * into x from public.profiles z where z.username = dec and not z.pending and public._team_role(z.role) and (p_team is null or z.team = p_team);
    if found then return public._imp_uj(x); end if;
  end if;
  if coalesce(dec, '') = '' then
    if p_team is not null then select value into sv from public.import_owner_map where key = k || '|' || public._imp_team(p_team); end if;
    if sv is null then select value into sv from public.import_owner_map where key = k; end if;
    if sv = '__manager__' then
      x := public._imp_team_mgr(p_team); if x.id is not null then return public._imp_uj(x); end if;
    elsif sv is not null then
      if p_team is not null then select * into x from public.profiles z where z.username = sv and not z.pending and public._team_role(z.role) and z.team = p_team;
      else select * into x from public.profiles z where z.username = sv and not z.pending; end if;
      if found then return public._imp_uj(x); end if;
    end if;
    select count(*) into n from public.profiles z where not z.pending and public._team_role(z.role) and z.team is not null and public._imp_name(z.name) = k and (p_team is null or z.team = p_team);
    if n = 1 then
      select * into x from public.profiles z where not z.pending and public._team_role(z.role) and z.team is not null and public._imp_name(z.name) = k and (p_team is null or z.team = p_team);
      return public._imp_uj(x);
    end if;
  end if;
  return null;
end $$;
-- ชื่อบริษัทประกัน (เดิม: ResolveIns) คืน {"un": ต้องให้ผู้ใช้ยืนยัน, "v": ชื่อ ("" = ไม่ระบุ)}
create or replace function public._imp_ins(imap jsonb, k text) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v text; hit text;
begin
  if imap ? k and jsonb_typeof(imap->k) <> 'null' then v := imap ->> k;
  else
    select value into v from public.import_ins_alias where key = k;
    if not found then
      select name into hit from public.insurers where public._imp_key(name) = k order by ord, name limit 1;
      if found then return jsonb_build_object('un', false, 'v', hit); end if;
    end if;
  end if;
  if v is null then return jsonb_build_object('un', true); end if;
  if v = '__none__' then return jsonb_build_object('un', false, 'v', ''); end if;
  v := public._imp_ws(v);
  if char_length(v) < 1 or char_length(v) > 40 or v ~ '[[:cntrl:]<>"]' then return jsonb_build_object('un', true); end if;
  return jsonb_build_object('un', false, 'v', coalesce((select name from public.insurers where public._imp_key(name) = public._imp_key(v) order by ord, name limit 1), v));
end $$;

-- ================= ตรวจข้อมูล (dry run; ไม่เขียนข้อมูลใดๆ) เดิม: AnalyzeImport =================
create or replace function public._imp_analyze(r jsonb, sh jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
#variable_conflict use_column
declare
  v_kind text := coalesce(r->>'kind', ''); dup_mode text; map jsonb; omap jsonb; imap jsonb; hr int; yr int; metric text; actual boolean;
  blocking text[] := '{}'; fixw jsonb := '[]'; wl jsonb := '[]'; errs jsonb := '[]'; err_total int := 0;
  n_read int := 0; n_valid int := 0; dup_existing int := 0; dup_skipped int := 0; dup_rejected int := 0; in_file_dup int := 0; ins_auto int := 0; totals_skipped int := 0;
  by_team jsonb := '{}'; by_prod jsonb := '{}'; by_status jsonb := '{}'; by_prob jsonb := '{}'; year_mis jsonb := '{}';
  om jsonb := '[]'; newown jsonb := '[]'; insg jsonb := '[]'; insfinal jsonb := '{}'; unres_ins jsonb := '[]'; unres_own jsonb := '[]';
  new_ins text[] := '{}'; mismatch text[] := '{}'; tmp jsonb := '[]'; newp jsonb := '[]'; updp jsonb := '[]'; ops jsonb := '[]';
  rw jsonb; ro jsonb; rn int; tr public.teams; f text; lbl text; c_team text; c_company text; c_products text; c_status text; c_sales text; c_eff text;
  c_month text; c_members text; c_est text; c_comm text; c_prob text; c_quot text; c_ins text; c_remark text; c_member text; c_product text; c_biz text; c_annual text;
  cms text[]; file_year int := 0; team_raw text; company_raw text; prod text; stt text; sales_raw text; dt jsonb; iso text; month_txt text; v_month text;
  members int; mv numeric; est numeric; ev numeric; cp numeric; cv numeric; prob numeric; ptxt text; pc jsonb; qs jsonb; qt text; q text; ins_raw text;
  remark text; own jsonb; t jsonb; g jsonb; res jsonb; top text; sug text; ex_map jsonb; dkey text; seen jsonb := '{}'; quotes jsonb; ins text; np jsonb;
  old public.prospects; m_sales text; m_owner uuid; v_quot text[]; i int; mi int;
  last_team text := ''; last_prod text := ''; last_member text := ''; labels text[]; vals jsonb; tm text; prod_t text; mem_t text; biz_raw text; biz text;
  nums numeric[]; bad boolean; dv numeric; seen_keys text[] := '{}'; arr numeric[]; av numeric; diff numeric; u0 jsonb; tmr public.teams; o jsonb;
  dh record; fh jsonb; cn text; dhist text; co_seen jsonb := '{}'; dup_blocked int := 0;
  cur_arr numeric[]; cur_val numeric; has_data boolean; ex_found boolean; is_upd boolean; ok_member boolean; prod_list text[] := case when v_kind = 'prospect' then public._p_products() else public._bgt_products() end;
begin
  dup_mode := case when r->>'dupMode' in ('update', 'reject') then r->>'dupMode' else 'skip' end;
  if v_kind not in ('prospect', 'target', 'actual') then
    return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', jsonb_build_array('ชนิดข้อมูลที่นำเข้าไม่ถูกต้อง'));
  end if;
  if sh is null or jsonb_typeof(sh) <> 'object' then return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', jsonb_build_array('ไม่พบ Sheet ที่เลือก')); end if;
  if coalesce((sh->>'error')::boolean, false) then return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', jsonb_build_array('อ่าน Sheet นี้ไม่ได้ (โครงสร้างไฟล์ผิดปกติ)')); end if;
  hr := public._try_int(r->>'headerRow');
  if hr is null or hr < 1 or hr > 1000 or not coalesce((sh->>'hdr')::boolean, false) then
    return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', jsonb_build_array('ระบุแถวหัวตารางไม่ถูกต้อง (แถวนั้นว่าง/ไม่มี)'));
  end if;
  map := case when jsonb_typeof(r->'mapping') = 'object' then r->'mapping' else '{}' end;
  omap := case when jsonb_typeof(r->'ownerMap') = 'object' then r->'ownerMap' else '{}' end;
  imap := case when jsonb_typeof(r->'insurerMap') = 'object' then r->'insurerMap' else '{}' end;
  yr := coalesce(public._try_int(r->>'year'), 0);

  if v_kind = 'prospect' then
    foreach f in array array['team:Team', 'company:Company', 'products:Products', 'status:Status', 'sales:Sales', 'probability:% Probability'] loop
      if public._imp_col(map, split_part(f, ':', 1)) is null then blocking := blocking || ('ยังไม่ได้แมปคอลัมน์ "' || split_part(f, ':', 2) || '"'); end if;
    end loop;
    if cardinality(blocking) > 0 then return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', to_jsonb(blocking)); end if;
    c_team := public._imp_col(map, 'team'); c_company := public._imp_col(map, 'company'); c_products := public._imp_col(map, 'products');
    c_status := public._imp_col(map, 'status'); c_sales := public._imp_col(map, 'sales'); c_eff := public._imp_col(map, 'effDate'); c_month := public._imp_col(map, 'month');
    c_members := public._imp_col(map, 'members'); c_est := public._imp_col(map, 'estPremium'); c_comm := public._imp_col(map, 'commPct');
    c_prob := public._imp_col(map, 'probability'); c_quot := public._imp_col(map, 'insurerQuot'); c_ins := public._imp_col(map, 'insurer'); c_remark := public._imp_col(map, 'remark');
    -- ปีของไฟล์ (เลข 202x/203x ตัวแรกที่พบในแถวก่อนหัวตาราง)
    select (regexp_match(public._imp_txt(e), '(?:^|[^0-9])(20[2-3][0-9])(?:[^0-9]|$)'))[1]::int into file_year
      from jsonb_array_elements(coalesce(sh->'pre', '[]')) with ordinality a(e, o) where public._imp_txt(e) ~ '(?:^|[^0-9])20[2-3][0-9](?:[^0-9]|$)' order by o limit 1;
    file_year := coalesce(file_year, 0);
    for rw in select e from jsonb_array_elements(coalesce(sh->'rows', '[]')) e loop
      rn := (rw->>0)::int; ro := rw->1;
      if rn <= hr then continue; end if;
      team_raw := public._imp_txt(ro->c_team); company_raw := public._imp_ws(public._imp_txt(ro->c_company));
      if team_raw = '' then
        if company_raw <> '' then n_read := n_read + 1; err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่มีค่าในคอลัมน์ Team (ข้ามแถว)'); end if;
        continue;
      end if;
      n_read := n_read + 1;
      select * into tr from public.teams x where public._imp_team(x.name) = public._imp_team(team_raw) order by x.ord, x.name limit 1;
      if not found then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่รู้จักทีม "' || team_raw || '"'); continue; end if;
      if not tr.active then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ทีม ' || tr.name || ' ถูกปิดใช้งาน'); continue; end if;
      if team_raw <> tr.name then wl := public._imp_w(wl, 'team_norm|' || team_raw, 'ทีม "' || team_raw || '" ถูกรวมเข้าเป็น ' || tr.name, rn); end if;
      if company_raw = '' or char_length(company_raw) > 200 then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ชื่อบริษัทว่าง/ยาวเกิน 200 ตัวอักษร'); continue; end if;
      prod := public._imp_canon(public._imp_txt(ro->c_products), prod_list);
      if prod is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Products "' || public._imp_txt(ro->c_products) || '" ไม่อยู่ในรายการ (Group EB / CO-OP / IL / Family Club)'); continue; end if;
      stt := public._imp_canon(public._imp_txt(ro->c_status), array['New Business', 'Renew Business']);
      if stt is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Status "' || public._imp_txt(ro->c_status) || '" ต้องเป็น New Business หรือ Renew Business'); continue; end if;
      sales_raw := public._imp_ws(public._imp_txt(ro->c_sales));
      dt := public._imp_date(case when c_eff is null then null else ro->c_eff end);
      if dt->>'err' is not null then err_total := err_total + 1; errs := public._imp_err(errs, rn, dt->>'err'); continue; end if;
      if coalesce((dt->>'bud')::boolean, false) then wl := public._imp_w(wl, 'buddhist', 'พบปี พ.ศ. ในวันที่ → แปลงเป็น ค.ศ. (ลบ 543)', rn); end if;
      iso := dt->>'iso';
      if iso <> '' and file_year > 0 and substr(iso, 1, 4)::int <> file_year then year_mis := public._imp_inc(year_mis, substr(iso, 1, 4)); end if;
      month_txt := case when c_month is null then '' else public._imp_txt(ro->c_month) end;
      if c_month is not null and month_txt = '' then wl := public._imp_w(wl, 'month_blank', 'คอลัมน์ Month ว่าง (ระบบคำนวณจาก Eff. Date แทน — ไม่ใช้ค่าในคอลัมน์นี้)', rn);
      elsif upper(month_txt) = 'TBA' then wl := public._imp_w(wl, 'month_tba', 'Month = TBA', rn); end if;
      v_month := case when iso <> '' then substr(iso, 6, 2)::int::text else 'TBA' end;
      if iso = '' then wl := public._imp_w(wl, 'no_date', 'ไม่มี Eff. Date → Month = TBA', rn); end if;
      members := 0;
      if c_members is not null then
        mv := public._imp_num(ro->c_members);
        if mv is not null then
          if mv < 0 or mv > 1000000 or mv <> floor(mv) then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Member ต้องเป็นจำนวนเต็ม ≥ 0'); continue; end if;
          members := mv::int;
        elsif public._imp_txt(ro->c_members) <> '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Member ไม่ใช่ตัวเลข'); continue; end if;
      end if;
      est := 0;
      if c_est is not null then
        ev := public._imp_num(ro->c_est);
        if ev is null then
          if public._imp_txt(ro->c_est) <> '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'EST Premium ไม่ใช่ตัวเลข'); continue; end if;
          wl := public._imp_w(wl, 'prem_blank', 'EST Premium ว่าง → 0', rn);
        elsif ev < 0 or ev > 1000000000 then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'EST Premium ต้องอยู่ระหว่าง 0 – 1,000,000,000'); continue;
        else est := ev; end if;
      end if;
      cp := 0;
      if c_comm is not null then
        cv := public._imp_num(ro->c_comm);
        if cv is null then
          if public._imp_txt(ro->c_comm) <> '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Comm. % ไม่ใช่ตัวเลข'); continue; end if;
        else
          cp := cv;
          if cp > 1 then cp := cp / 100; wl := public._imp_w(wl, 'comm_gt1', 'Comm. % มีค่า > 1 → หาร 100 (ตีความว่าเป็นเปอร์เซ็นต์)', rn); end if;
          if cp < 0 or cp > 1 then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Comm. % ต้องอยู่ระหว่าง 0–100%'); continue; end if;
        end if;
      end if;
      pc := ro->c_prob; ptxt := public._imp_txt(pc);
      if ptxt = '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, '% Probability ว่าง'); continue; end if;
      if jsonb_typeof(pc) = 'number' then prob := (pc #>> '{}')::numeric; if prob > 1 then prob := prob / 100; end if;
      else
        prob := public._imp_numtxt(regexp_replace(ptxt, '%+$', ''));
        if prob is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, '% Probability "' || ptxt || '" อ่านไม่ได้'); continue; end if;
        if position('%' in ptxt) > 0 or prob > 1 then prob := prob / 100; end if;
      end if;
      prob := public._rnd(prob, 4);
      if not prob = any (array[0, 0.25, 0.5, 0.75, 1]::numeric[]) then
        err_total := err_total + 1; errs := public._imp_err(errs, rn, '% Probability ' || trim_scale(round(prob * 100, 2))::text || '% ต้องเป็น 0/25/50/75/100'); continue;
      end if;
      qs := '[]';
      if c_quot is not null then
        qt := public._imp_txt(ro->c_quot);
        if position('/' in qt) > 0 then wl := public._imp_w(wl, 'quote_split', 'Insurer-Quotations มีหลายบริษัทคั่นด้วย "/" → แยกเป็นหลายบริษัท', rn); end if;
        for q in select x from regexp_split_to_table(qt, '[,;\n\r/]') x loop
          if public._imp_ws(q) <> '' then qs := qs || to_jsonb(public._imp_ws(q)); insg := public._imp_see(insg, q); end if;
        end loop;
      end if;
      ins_raw := '';
      if c_ins is not null then ins_raw := public._imp_ws(public._imp_txt(ro->c_ins)); if ins_raw <> '' then insg := public._imp_see(insg, ins_raw); end if; end if;
      remark := case when c_remark is null then '' else public._imp_txt(ro->c_remark) end;
      if char_length(remark) > 1000 then remark := left(remark, 1000); wl := public._imp_w(wl, 'remark_cut', 'Remark ยาวเกิน 1,000 ตัวอักษร → ตัดเหลือ 1,000', rn); end if;
      own := public._imp_find_owner(omap, sales_raw, tr.name);
      if own is null then
        om := public._imp_miss(om, public._imp_name(sales_raw), sales_raw, tr.name);
        if lower(sales_raw) = 'special' then wl := public._imp_w(wl, 'special', 'Sales = "Special" ไม่ใช่ชื่อคน — ต้องเลือกเจ้าของดีล', rn); end if;
      elsif own ? 'new' then newown := public._imp_newown(newown, own);
      end if;
      tmp := tmp || jsonb_build_array(jsonb_build_object('row', rn, 'team', tr.name, 'company', company_raw, 'product', prod, 'status', stt, 'salesRaw', sales_raw,
        'eff', iso, 'month', v_month, 'members', members, 'est', est, 'comm', cp, 'prob', prob, 'remark', remark, 'qraw', qs, 'insRaw', ins_raw,
        'owner', case when own is null or own ? 'new' then null else own end, 'newKey', case when own ? 'new' then own->>'new' end));
    end loop;
    n_valid := jsonb_array_length(tmp);
    for t in select e from jsonb_array_elements(tmp) e loop
      by_team := public._imp_inc(by_team, t->>'team'); by_prod := public._imp_inc(by_prod, t->>'product'); by_status := public._imp_inc(by_status, t->>'status');
      by_prob := public._imp_inc(by_prob, trim_scale(round((t->>'prob')::numeric * 100))::text || '%');
    end loop;
    if year_mis <> '{}' then
      fixw := fixw || jsonb_build_array(jsonb_build_object('code', 'year_mismatch',
        'message', 'ไฟล์ระบุปี ' || file_year || ' แต่ Eff. Date ของ ' || (select sum(value::int) from jsonb_each_text(year_mis)) || ' แถวเป็นปี '
                   || (select string_agg(key, ', ' order by key::int) from jsonb_each_text(year_mis)) || ' — ตรวจดูว่าตั้งใจหรือไม่ (เตือนครั้งเดียว ไม่บล็อก)',
        'count', (select sum(value::int) from jsonb_each_text(year_mis)), 'rows', '[]'::jsonb));
    end if;
    -- ชื่อบริษัทประกัน: จัดกลุ่มที่พบมากก่อน
    for g in select e from jsonb_array_elements(insg) with ordinality a(e, o)
             order by (select sum((v->>'count')::int) from jsonb_array_elements(e->'variants') v) desc, o loop
      res := public._imp_ins(imap, g->>'key');
      if not (res->>'un')::boolean then
        insfinal := insfinal || jsonb_build_object(g->>'key', res->>'v');
        if res->>'v' <> '' and not exists (select 1 from public.insurers where name = res->>'v') then new_ins := new_ins || (res->>'v'); end if;
        if res->>'v' <> '' and exists (select 1 from jsonb_array_elements(g->'variants') v where v->>'raw' <> res->>'v') then ins_auto := ins_auto + 1; end if;
        continue;
      end if;
      select v->>'raw' into top from jsonb_array_elements(g->'variants') with ordinality a(v, o) order by (v->>'count')::int desc, o limit 1;
      select name into sug from public.insurers x where x.name <> 'OTHER' and char_length(g->>'key') >= 3
        and (position(g->>'key' in public._imp_key(x.name)) > 0 or position(public._imp_key(x.name) in g->>'key') > 0) order by x.ord, x.name limit 1;
      if not found then sug := null; end if;
      unres_ins := unres_ins || jsonb_build_array(jsonb_build_object('key', g->>'key',
        'count', (select sum((v->>'count')::int) from jsonb_array_elements(g->'variants') v),
        'variants', (select jsonb_agg(v order by (v->>'count')::int desc, o) from jsonb_array_elements(g->'variants') with ordinality a(v, o)),
        'suggest', sug, 'useFile', top));
    end loop;
    if jsonb_array_length(unres_ins) > 0 then blocking := blocking || ('มีชื่อบริษัทประกันที่ต้องยืนยัน ' || jsonb_array_length(unres_ins) || ' ชื่อ (ขั้นตรวจข้อมูล)'); end if;
    for o in select e from jsonb_array_elements(om) with ordinality a(e, i2) order by (e->>'count')::int desc, i2 loop
      unres_own := unres_own || jsonb_build_array(jsonb_build_object('key', o->>'key', 'name', o->>'name', 'count', (o->>'count')::int,
        'teams', (select coalesce(jsonb_agg(x order by x), '[]') from jsonb_array_elements_text(o->'teams') x),
        'suggestions', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'team', x.team, 'role', x.role, 'active', x.active) order by x.team, x.username)
                        from public.profiles x where not x.pending and public._team_role(x.role) and x.team is not null and (o->'teams') @> to_jsonb(x.team)), '[]')));
    end loop;
    if jsonb_array_length(unres_own) > 0 then
      blocking := blocking || ('มีชื่อเซลส์ที่ยังจับคู่ไม่ได้ ' || (select sum((e->>'count')::int) from jsonb_array_elements(om) e) || ' แถว (' || jsonb_array_length(unres_own)
                               || ' ชื่อ) — ต้องเลือกเจ้าของก่อนยืนยัน (ห้ามนำเข้าดีลที่ไม่มีเจ้าของ)');
    end if;
    -- ดีลซ้ำ: บริษัท (ไม่สนช่องว่าง/ตัวพิมพ์) + ทีม + Product + Status + Eff. Date
    select coalesce(jsonb_object_agg(k, id), '{}') into ex_map from (
      select distinct on (k) k, id from (select public._imp_name(company) || '|' || team || '|' || products || '|' || status || '|' || coalesce(to_char(eff_date, 'YYYY-MM-DD'), '') k, id, seq
                                         from public.prospects) z order by k, seq) z2;
    for t in select e from jsonb_array_elements(tmp) e loop
      select coalesce(jsonb_agg(x order by o), '[]') into quotes from (
        select distinct on (x) x, o from (select insfinal ->> public._imp_key(q2) x, o from jsonb_array_elements_text(t->'qraw') with ordinality a(q2, o)) z
        where x is not null and x <> '' order by x, o) z3;
      ins := case when t->>'insRaw' = '' then null else nullif(coalesce(insfinal ->> public._imp_key(t->>'insRaw'), ''), '') end;
      if (t->>'prob')::numeric = 1 and ins is null then wl := public._imp_w(wl, 'won_no_insurer', 'ดีล Won (100%) ที่ไม่มี Insurer ที่ปิดการขาย — นำเข้าได้ แต่ควรเติมภายหลัง', (t->>'row')::int); end if;
      dkey := public._imp_name(t->>'company') || '|' || (t->>'team') || '|' || (t->>'product') || '|' || (t->>'status') || '|' || (t->>'eff');
      seen := public._imp_inc(seen, dkey); if (seen->>dkey)::int = 2 then in_file_dup := in_file_dup + 1; end if;
      np := jsonb_build_object('row', t->'row', 'team', t->'team', 'month', t->'month', 'company', t->'company', 'products', t->'product', 'status', t->'status',
        'sales', coalesce(t->'owner'->>'name', t->>'salesRaw'), 'eff', t->'eff', 'members', t->'members', 'est', t->'est', 'comm', t->'comm', 'quot', quotes,
        'prob', t->'prob', 'remark', t->'remark', 'insurer', ins, 'ownerId', t->'owner'->'uid', 'newKey', t->'newKey');
      if ex_map ? dkey then
        dup_existing := dup_existing + 1;
        if dup_mode = 'skip' then dup_skipped := dup_skipped + 1; continue; end if;
        if dup_mode = 'reject' then dup_rejected := dup_rejected + 1; err_total := err_total + 1; errs := public._imp_err(errs, (t->>'row')::int, 'ซ้ำกับดีลที่มีอยู่แล้ว (โหมดปฏิเสธ)'); continue; end if;
        select * into old from public.prospects where id = ex_map->>dkey;
        m_sales := coalesce(t->'owner'->>'name', old.sales); m_owner := coalesce((t->'owner'->>'uid')::uuid, old.owner_id);
        select coalesce(array_agg(x order by o), '{}') into v_quot from jsonb_array_elements_text(quotes) with ordinality a(x, o);
        if np->>'month' = old.month and (np->>'members')::int = old.members and (np->>'est')::numeric = old.est_premium and (np->>'comm')::numeric = old.comm_pct
           and v_quot = old.insurer_quot and (np->>'prob')::numeric = old.probability and np->>'remark' = old.remark and ins is not distinct from old.insurer
           and m_owner is not distinct from old.owner_id then
          dup_skipped := dup_skipped + 1; continue;
        end if;
        updp := updp || jsonb_build_array(np || jsonb_build_object('id', old.id, 'sales', m_sales, 'ownerId', m_owner));
        continue;
      end if;
      -- กฎบล็อกบริษัทซ้ำข้ามทีม (เหมือนหน้าจอเพิ่มดีล): บริษัทเดียวกันอยู่กับทีมอื่นและดีลนั้นยังไม่ Lose (0%) -> นำเข้าไม่ได้
      -- ตรวจทั้งดีลที่มีอยู่แล้ว และแถวก่อนหน้าในไฟล์เดียวกัน / ทีมเดียวกันหรือดีลที่ Lose แล้ว = เตือน และบันทึกในประวัติดีลว่ารับทราบ
      -- ทีมอื่นเห็นเฉพาะ ทีม ผู้ดูแล สถานะ (เท่ากับที่หน้าจอเพิ่มดีลแสดง)
      select d.team, d.sales, d.probability into dh from public._dup_find(t->>'company', '', '', null) d
        where d.team <> t->>'team' and d.probability <> 0 order by d.seq limit 1;
      if found then
        dup_blocked := dup_blocked + 1; err_total := err_total + 1;
        errs := public._imp_err(errs, (t->>'row')::int, 'บริษัทนี้มีดีลของทีม ' || dh.team || ' (ผู้ดูแล ' || dh.sales || ', สถานะ ' || public._stage(dh.probability)
                                || ') ที่ยังไม่ Lose — นำเข้าไม่ได้ (กฎบริษัทซ้ำข้ามทีม)');
        continue;
      end if;
      cn := public._norm_co(t->>'company');
      if char_length(cn) >= 3 then
        select e into fh from jsonb_array_elements(coalesce(co_seen->cn, '[]')) e where e->>'team' <> t->>'team' and (e->>'prob')::numeric <> 0 limit 1;
        if found then
          dup_blocked := dup_blocked + 1; err_total := err_total + 1;
          errs := public._imp_err(errs, (t->>'row')::int, 'ซ้ำกับแถว ' || (fh->>'row') || ' ในไฟล์นี้ (ทีม ' || (fh->>'team') || ') ที่ยังไม่ Lose — นำเข้าไม่ได้ (กฎบริษัทซ้ำข้ามทีม)');
          continue;
        end if;
        select string_agg(x, '; ' order by n) into dhist from (
          select x, row_number() over (order by g, sq) n from (
            select 1 g, d.seq sq, d.team || ' (' || d.sales || ')' x from public._dup_find(t->>'company', '', '', null) d
            union all select 2, o2, (e->>'team') || ' (' || (e->>'sales') || ')' from jsonb_array_elements(coalesce(co_seen->cn, '[]')) with ordinality a(e, o2)) z) z2
          where n <= 5;
        if dhist is not null then
          wl := public._imp_w(wl, 'dup_company', 'บริษัทซ้ำกับดีลของทีมเดียวกันหรือดีลที่ Lose แล้ว — นำเข้าได้ (บันทึกในประวัติดีลว่ารับทราบ)', (t->>'row')::int);
          np := np || jsonb_build_object('dupHist', 'นำเข้าโดยรับทราบว่าบริษัทซ้ำกับรายการที่มีอยู่: ' || dhist);
        end if;
        co_seen := co_seen || jsonb_build_object(cn, coalesce(co_seen->cn, '[]') || jsonb_build_array(jsonb_build_object('row', t->'row', 'team', t->'team', 'prob', t->'prob', 'sales', np->'sales')));
      end if;
      newp := newp || jsonb_build_array(np);
    end loop;
    if dup_blocked > 0 then
      fixw := fixw || jsonb_build_array(jsonb_build_object('code', 'dup_blocked', 'message', 'บริษัทซ้ำกับดีลของทีมอื่นที่ยังไม่ Lose ' || dup_blocked || ' แถว — นำเข้าไม่ได้ (กฎบริษัทซ้ำข้ามทีม เหมือนหน้าจอเพิ่มดีล) ดูรายการในแถวที่อ่านไม่ผ่าน',
                                                         'count', dup_blocked, 'rows', '[]'::jsonb));
    end if;
    if dup_rejected > 0 then blocking := blocking || ('โหมด "ปฏิเสธ": พบดีลซ้ำ ' || dup_rejected || ' แถว — เปลี่ยนเป็น ข้าม/อัปเดต หรือแก้ไฟล์ก่อน'); end if;
    if in_file_dup > 0 then
      fixw := fixw || jsonb_build_array(jsonb_build_object('code', 'dup_in_file', 'message', 'พบ ' || in_file_dup || ' กลุ่มดีลที่ซ้ำกันภายในไฟล์เอง (บริษัท+ทีม+Product+Status+Eff. Date เหมือนกัน) — นำเข้าตามที่มีในไฟล์',
                                                         'count', in_file_dup, 'rows', '[]'::jsonb));
    end if;
  else
    -- ===== Budget: Target / Actual =====
    actual := v_kind = 'actual'; metric := case when r->>'metric' = 'comm' then 'comm' else 'prem' end;
    if yr < 2024 or yr > 2040 then blocking := blocking || 'ต้องระบุปี (2024–2040)'::text; end if;
    if coalesce(r->>'metric', '') not in ('prem', 'comm') then blocking := blocking || 'ต้องเลือกว่าไฟล์นี้เป็น Premium หรือ Commission'::text; end if;
    if actual and public._imp_col(map, 'member') is null then blocking := blocking || 'ยังไม่ได้แมปคอลัมน์ ชื่อเซลส์/สมาชิก'::text;
    elsif not actual and public._imp_col(map, 'team') is null then blocking := blocking || 'ยังไม่ได้แมปคอลัมน์ Team'::text; end if;
    if public._imp_col(map, 'product') is null then blocking := blocking || 'ยังไม่ได้แมปคอลัมน์ Product'::text; end if;
    if public._imp_col(map, 'biz') is null then blocking := blocking || 'ยังไม่ได้แมปคอลัมน์ Business Type (NB/RW)'::text; end if;
    for mi in 1 .. 12 loop
      if public._imp_col(map, 'm' || mi) is null then blocking := blocking || ('ยังไม่ได้แมปคอลัมน์เดือนที่ ' || mi || ' (Jan–Dec ต้องครบ 12 เดือน)'); exit; end if;
    end loop;
    if cardinality(blocking) > 0 then return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'metric', metric, 'year', yr, 'blocking', to_jsonb(blocking)); end if;
    c_team := public._imp_col(map, 'team'); c_member := public._imp_col(map, 'member'); c_product := public._imp_col(map, 'product'); c_biz := public._imp_col(map, 'biz');
    c_annual := public._imp_col(map, 'annual');
    select array_agg(public._imp_col(map, 'm' || x) order by x) into cms from generate_series(1, 12) x;
    for rw in select e from jsonb_array_elements(coalesce(sh->'rows', '[]')) e loop
      rn := (rw->>0)::int; ro := rw->1;
      if rn <= hr then continue; end if;
      labels := array[public._imp_txt(ro->c_team), public._imp_txt(ro->c_member), public._imp_txt(ro->c_product), public._imp_txt(ro->c_biz)];
      if (select bool_and(x = '') from unnest(labels) x) and (select bool_and(public._imp_txt(ro->x) = '') from unnest(cms) x) then continue; end if;
      if exists (select 1 from unnest(labels) x where lower(x) like '%total%' or x like '%รวม%' or lower(x) like '%grand%') then totals_skipped := totals_skipped + 1; continue; end if;
      tm := labels[1]; if tm = '' then tm := last_team; else last_team := tm; end if;
      prod_t := labels[3]; if prod_t = '' then prod_t := last_prod; else last_prod := prod_t; end if;
      mem_t := labels[2]; if mem_t = '' then mem_t := last_member; else last_member := mem_t; end if;
      n_read := n_read + 1;
      biz_raw := public._imp_key(labels[4]);
      biz := case when biz_raw in ('NB', 'NEW', 'NEW BUSINESS') then 'NB' when biz_raw in ('RW', 'RENEW', 'RENEWAL', 'RENEW BUSINESS') then 'RW' end;
      if biz is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Business Type "' || labels[4] || '" ต้องเป็น NB หรือ RW'); continue; end if;
      prod := public._imp_canon(prod_t, prod_list);
      if prod is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Product "' || prod_t || '" ไม่อยู่ในรายการ (' || array_to_string(prod_list, ' / ') || ')'); continue; end if;
      tr := null;
      if tm <> '' then select * into tr from public.teams x where public._imp_team(x.name) = public._imp_team(tm) order by x.ord, x.name limit 1; end if;
      if tm <> '' and tr.name is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่รู้จักทีม "' || tm || '"'); continue; end if;
      if not actual and tr.name is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่มีชื่อทีม'); continue; end if;
      if tr.name is not null and tm <> tr.name then wl := public._imp_w(wl, 'team_norm|' || tm, 'ทีม "' || tm || '" ถูกรวมเข้าเป็น ' || tr.name, rn); end if;
      if tr.name is not null and tr.product <> prod then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Product ' || prod || ' ไม่ตรงกับ Product ของทีม ' || tr.name || ' (' || tr.product || ')'); continue; end if;
      nums := array_fill(null::numeric, array[12]); bad := false;
      for i in 1 .. 12 loop
        if public._imp_txt(ro->cms[i]) = '' then continue; end if;
        dv := public._imp_num(ro->cms[i]);
        if dv is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ค่าเดือนที่ ' || i || ' ("' || public._imp_txt(ro->cms[i]) || '") ไม่ใช่ตัวเลข'); bad := true; exit; end if;
        if dv > 100000000000 or dv < (case when actual then -100000000000 else 0 end) then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ค่าเดือนที่ ' || i || ' อยู่นอกช่วงที่รับได้'); bad := true; exit; end if;
        nums[i] := dv;
      end loop;
      if bad then continue; end if;
      if not actual then
        if (tr.name || '|' || prod || '|' || biz) = any (seen_keys) then
          err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ซ้ำกับแถวก่อนหน้าในไฟล์ (' || tr.name || ' / ' || prod || ' / ' || biz || ')'); continue;
        end if;
        seen_keys := seen_keys || (tr.name || '|' || prod || '|' || biz);
        select array_agg(coalesce(x, 0) order by o) into arr from unnest(nums) with ordinality a(x, o);
        if c_annual is not null then
          av := public._imp_num(ro->c_annual);
          if av is not null then
            diff := av - public._arr_sum(arr);
            if abs(diff) > 0.5 then
              wl := public._imp_w(wl, 'annual_mismatch', 'Annual ≠ ผลรวม 12 เดือน (ค่าเริ่มต้น: ยึดตัวเลขรายเดือน — เลือกยึด Annual ได้ที่ตัวเลือก)', rn);
              mismatch := mismatch || (tr.name || '/' || prod || '/' || biz || ': รวมเดือน ' || public._n0(public._arr_sum(arr)) || ' vs Annual ' || public._n0(av) || ' (ต่าง ' || public._n0(diff) || ')');
              if r->>'annualMode' = 'annual' then arr[12] := arr[12] + diff; end if;
            end if;
          end if;
        end if;
        ops := ops || jsonb_build_array(jsonb_build_object('row', rn, 'team', tr.name, 'product', prod, 'biz', biz, 'vals', to_jsonb(arr)));
      else
        if mem_t = '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่มีชื่อเซลส์'); continue; end if;
        u0 := public._imp_find_owner(omap, mem_t, tr.name);
        if u0 is null then om := public._imp_miss(om, public._imp_name(mem_t), mem_t, tr.name); continue; end if;
        if u0 ? 'new' then newown := public._imp_newown(newown, u0); continue; end if;   -- (เดิม: บัญชีใหม่สร้างเฉพาะตอนนำเข้า Prospect — แถวนี้ไม่ถูกนำเข้า)
        tmr := tr;
        if tmr.name is null then select * into tmr from public.teams where name = u0->>'team'; end if;
        if tmr.name is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่พบทีมของเซลส์'); continue; end if;
        if tmr.product <> prod then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Product ' || prod || ' ไม่ตรงกับทีม ' || tmr.name || ' (' || tmr.product || ')'); continue; end if;
        for i in 1 .. 12 loop
          if nums[i] is null then continue; end if;
          if not exists (select 1 from public._bgt_members_of(tmr.name, yr, i) x where x.id = (u0->>'uid')::uuid) then
            wl := public._imp_w(wl, 'not_member', 'มีเซลส์ที่ไม่ได้เป็นสมาชิกทีมนั้นในเดือนที่นำเข้า (ยังนำเข้าให้)', rn);
          end if;
          ops := ops || jsonb_build_array(jsonb_build_object('row', rn, 'team', tmr.name, 'product', prod, 'biz', biz, 'uid', u0->'uid', 'month', i, 'val', nums[i]));
        end loop;
      end if;
    end loop;
    for o in select e from jsonb_array_elements(om) with ordinality a(e, i2) order by (e->>'count')::int desc, i2 loop
      unres_own := unres_own || jsonb_build_array(jsonb_build_object('key', o->>'key', 'name', o->>'name', 'count', (o->>'count')::int,
        'teams', (select coalesce(jsonb_agg(x order by x), '[]') from jsonb_array_elements_text(o->'teams') x),
        'suggestions', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'team', x.team, 'role', x.role, 'active', x.active) order by x.team, x.username)
                        from public.profiles x where not x.pending and public._is_sales(x.role) and x.team is not null), '[]')));
    end loop;
    if jsonb_array_length(unres_own) > 0 then blocking := blocking || ('มีชื่อเซลส์ที่ยังจับคู่ไม่ได้ ' || jsonb_array_length(unres_own) || ' ชื่อ — เลือกบัญชีก่อนยืนยัน'); end if;
    n_valid := case when actual then (select count(distinct e->>'row') from jsonb_array_elements(ops) e) else jsonb_array_length(ops) end;
    for o in select e from jsonb_array_elements(ops) e loop
      by_team := public._imp_inc(by_team, o->>'team'); by_prod := public._imp_inc(by_prod, o->>'product'); by_status := public._imp_inc(by_status, o->>'biz');
    end loop;
    select coalesce(jsonb_agg(e order by x), '[]') into ops from (select e, x from jsonb_array_elements(ops) with ordinality a(e, x)) z;
    res := '[]';
    for o in select e from jsonb_array_elements(ops) e loop
      if not actual then
        select case when metric = 'prem' then x.prem else x.comm end into cur_arr from public.budget_targets x
          where x.year = yr and x.team = o->>'team' and x.product = o->>'product' and x.biz = o->>'biz';
        ex_found := found; has_data := ex_found and exists (select 1 from unnest(cur_arr) v where v <> 0);
      else
        select case when metric = 'prem' then x.prem else x.comm end into cur_val from public.budget_actuals x
          where x.year = yr and x.month = (o->>'month')::int and x.team = o->>'team' and x.member_id = (o->>'uid')::uuid and x.product = o->>'product' and x.biz = o->>'biz';
        ex_found := found; has_data := ex_found and cur_val is not null;
      end if;
      is_upd := false;
      if has_data then
        dup_existing := dup_existing + 1;
        if dup_mode = 'skip' then dup_skipped := dup_skipped + 1; continue; end if;
        if dup_mode = 'reject' then
          dup_rejected := dup_rejected + 1; err_total := err_total + 1;
          errs := public._imp_err(errs, (o->>'row')::int, case when actual then 'มียอดจริงเดือน ' || (o->>'month') || ' อยู่แล้ว (โหมดปฏิเสธ)'
                                                          else 'มีเป้าปี ' || yr || ' ของ ' || (o->>'team') || '/' || (o->>'product') || '/' || (o->>'biz') || ' อยู่แล้ว (โหมดปฏิเสธ)' end);
          continue;
        end if;
        if (not actual and cur_arr = (select array_agg(x::numeric order by n) from jsonb_array_elements_text(o->'vals') with ordinality a(x, n)))
           or (actual and cur_val = (o->>'val')::numeric) then dup_skipped := dup_skipped + 1; continue; end if;
        is_upd := true;
      end if;
      res := res || jsonb_build_array(o || jsonb_build_object('isUpdate', is_upd));
    end loop;
    ops := res;
    if dup_rejected > 0 then blocking := blocking || ('โหมด "ปฏิเสธ": พบข้อมูลซ้ำ ' || dup_rejected || ' รายการ'); end if;
    if totals_skipped > 0 then
      fixw := fixw || jsonb_build_array(jsonb_build_object('code', 'totals', 'message', 'ข้ามแถว Total/Subtotal/Grand Total ' || totals_skipped || ' แถว', 'count', totals_skipped, 'rows', '[]'::jsonb));
    end if;
  end if;
  if n_read = 0 or n_valid = 0 then
    blocking := blocking || case when n_read = 0 then 'ไม่พบแถวข้อมูลใต้หัวตาราง — ตรวจ Sheet / แถวหัวตาราง / การแมปคอลัมน์'
                                 else 'ไม่มีแถวใดอ่านผ่านเลย — น่าจะเลือก Sheet หรือแมปคอลัมน์ผิด (ไม่มีข้อมูลถูกเปลี่ยน)' end;
  elsif err_total > 0 and coalesce(r->'skipErrors', 'false'::jsonb) <> 'true'::jsonb then
    blocking := blocking || ('มี ' || err_total || ' แถวที่อ่านไม่ผ่าน — แก้ไฟล์แล้วอัปโหลดใหม่ หรือเลือก "ข้ามแถวที่ผิดและนำเข้าที่เหลือ"');
  end if;
  return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'metric', metric, 'year', yr, 'blocking', to_jsonb(blocking),
    'read', n_read, 'valid', n_valid, 'errTotal', err_total, 'errors', errs, 'fixw', fixw, 'wl', wl, 'mismatch', to_jsonb(mismatch),
    'dupExisting', dup_existing, 'dupBlocked', dup_blocked, 'dupSkipped', dup_skipped, 'inFileDup', in_file_dup, 'insAuto', ins_auto,
    'byTeam', by_team, 'byProduct', by_prod, 'byStatus', by_status, 'byProb', by_prob,
    'unresIns', unres_ins, 'unresOwn', unres_own, 'newIns', to_jsonb(new_ins), 'newOwners', newown, 'newP', newp, 'updP', updp, 'ops', ops);
end $$;

-- รายงานผลตรวจ (เดิม: ImpReport)
create or replace function public._imp_report(cx jsonb) returns jsonb language sql immutable as $$
  select jsonb_build_object('kind', cx->>'kind', 'canCommit', coalesce(jsonb_array_length(cx->'blocking'), 0) = 0, 'blocking', coalesce(cx->'blocking', '[]'),
    'dupMode', cx->>'dupMode',
    'counts', jsonb_build_object('read', coalesce((cx->>'read')::int, 0), 'valid', coalesce((cx->>'valid')::int, 0), 'rejected', coalesce((cx->>'errTotal')::int, 0),
      'toAdd', case when cx->>'kind' = 'prospect' then coalesce(jsonb_array_length(cx->'newP'), 0)
                    else (select count(*) from jsonb_array_elements(coalesce(cx->'ops', '[]')) e where not coalesce((e->>'isUpdate')::boolean, false)) end,
      'toUpdate', case when cx->>'kind' = 'prospect' then coalesce(jsonb_array_length(cx->'updP'), 0)
                       else (select count(*) from jsonb_array_elements(coalesce(cx->'ops', '[]')) e where coalesce((e->>'isUpdate')::boolean, false)) end,
      'duplicates', coalesce((cx->>'dupExisting')::int, 0), 'skippedDuplicates', coalesce((cx->>'dupSkipped')::int, 0), 'inFileDuplicates', coalesce((cx->>'inFileDup')::int, 0)),
    'fileSummary', jsonb_build_object('team', coalesce(cx->'byTeam', '{}'), 'product', coalesce(cx->'byProduct', '{}'), 'status', coalesce(cx->'byStatus', '{}'), 'probability', coalesce(cx->'byProb', '{}')),
    'warnings', coalesce(cx->'fixw', '[]') || coalesce((select jsonb_agg(jsonb_build_object('code', split_part(e->>'key', '|', 1), 'message', e->'message', 'count', e->'count', 'rows', e->'rows') order by o)
                                                       from jsonb_array_elements(cx->'wl') with ordinality a(e, o)), '[]'),
    'mismatches', coalesce((select jsonb_agg(e order by o) from jsonb_array_elements(cx->'mismatch') with ordinality a(e, o) where o <= 50), '[]'),
    'errors', jsonb_build_object('total', coalesce((cx->>'errTotal')::int, 0), 'items', coalesce(cx->'errors', '[]')),
    'insurers', jsonb_build_object('unresolved', coalesce(cx->'unresIns', '[]'), 'autoMerged', coalesce((cx->>'insAuto')::int, 0),
      'newNames', coalesce((select jsonb_agg(x order by o) from (select distinct on (x) x, o from jsonb_array_elements_text(cx->'newIns') with ordinality a(x, o) order by x, o) z), '[]')),
    'owners', jsonb_build_object('unresolved', coalesce(cx->'unresOwn', '[]'),
      'willCreate', coalesce((select jsonb_agg(jsonb_build_object('name', e->'name', 'team', e->'team') order by o) from jsonb_array_elements(cx->'newOwners') with ordinality a(e, o)), '[]')))
$$;

-- ชื่อไฟล์ที่บันทึก: ตัดอักขระควบคุม เก็บ 120 ตัวท้าย
create or replace function public._imp_fname(s text) returns text language sql immutable as $$
  select right(regexp_replace(coalesce(s, ''), '[[:cntrl:]]', '', 'g'), 120)
$$;

-- ================= บัญชีรอเปิดใช้ (placeholder) ที่ตัวนำเข้าสร้างให้ =================
-- ทริกเกอร์สมัครสมาชิกเดิม + กรณีตัวนำเข้าสร้างบัญชี (sf.placeholder = 1): สร้างโปรไฟล์เป็นสมาชิกทีมที่ปิดอยู่ ไม่ผ่านขั้นรออนุมัติ
create or replace function public._on_auth_user_created() returns trigger language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare un text := lower(btrim(coalesce(new.raw_user_meta_data->>'username', ''))); nm text := btrim(coalesce(new.raw_user_meta_data->>'name', ''));
begin
  perform public._check_username(un);
  perform public._check_display_name(nm);
  if new.email is distinct from public._email_for(un) then perform public._fail('PT400', 'อีเมลภายในไม่ตรงกับชื่อผู้ใช้'); end if;
  if coalesce(current_setting('sf.placeholder', true), '') = '1' then
    insert into public.profiles(id, username, name, role, team, modules, active, pending, must_change, placeholder)
    values (new.id, un, nm, 'Sale Rep.', nullif(new.raw_user_meta_data->>'team', ''), coalesce(array(select jsonb_array_elements_text(new.raw_user_meta_data->'modules')), '{}'),
            false, false, false, true);
    return new;
  end if;
  if (select count(*) from public.profiles where pending) >= 50 then perform public._fail('PT429', 'มีคำขอรออนุมัติมากเกินไป'); end if;
  insert into public.profiles(id, username, name, role, team, modules, active, pending, must_change)
  values (new.id, un, nm, 'Sale Rep.', null, '{}', false, true, false);
  insert into public.audit_log(usr, action, target, result, detail) values (un, 'REGISTER', un, 'OK', 'รอผู้ดูแลอนุมัติ');
  return new;
end $$;

create or replace function public._imp_slug(s text) returns text language sql immutable as $$
  select coalesce(nullif(btrim(regexp_replace(lower(coalesce(s, '')), '[^a-z0-9\u0080-\uFFFF]', '-', 'g'), '-'), ''), 'x')
$$;
create or replace function public._imp_placeholder(p_name text, p_team text) returns public.profiles
language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare ts text := public._imp_slug(p_team); base text; un text; k int := 2; nm text := left(p_name, 80); uid uuid := gen_random_uuid(); x public.profiles;
begin
  base := 'imp.' || left(public._imp_slug(p_name), greatest(1, 30 - 6 - char_length(ts) - 2)) || '.' || ts;
  base := left(base, 28);
  un := base;
  while exists (select 1 from public.profiles where username = un) loop un := base || k; k := k + 1; end loop;
  -- ชื่อที่แสดงต้องไม่ซ้ำ (unique index) — ถ้าซ้ำกับผู้ใช้อื่น เติมชื่อทีมต่อท้าย (ระบบเดิมไม่บังคับชื่อไม่ซ้ำ)
  k := 2;
  if exists (select 1 from public.profiles where lower(name) = lower(nm) and deleted_at is null) then nm := left(p_name, 80 - char_length(p_team) - 3) || ' (' || p_team || ')'; end if;
  base := nm;
  while exists (select 1 from public.profiles where lower(name) = lower(nm) and deleted_at is null) loop nm := left(base, 80 - char_length(k::text) - 1) || ' ' || k; k := k + 1; end loop;
  perform set_config('sf.placeholder', '1', true);
  insert into auth.users(id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                         confirmation_token, recovery_token, email_change_token_new, email_change)
  values (uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', public._email_for(un),
          extensions.crypt(gen_random_uuid()::text || gen_random_uuid()::text, extensions.gen_salt('bf')), now(),
          '{"provider":"email","providers":["email"]}', jsonb_build_object('username', un, 'name', nm, 'team', p_team,
          'modules', case when p_team = 'AE' then '["budget"]'::jsonb else '["budget","prospect"]'::jsonb end), now(), now(), '', '', '', '');
  perform set_config('sf.placeholder', '', true);
  select * into x from public.profiles where id = uid;
  return x;
end $$;

-- ================= นำเข้าจริง (เรียกภายใต้ _tm_lock หลังตรวจผ่าน) =================
create or replace function public._imp_apply(u public.profiles, r jsonb, cx jsonb, p_file text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare bid int; stamp timestamptz := now(); kv record; nw jsonb; ph public.profiles; owners jsonb := '{}'; e jsonb; v_seq bigint; v_id text; o public.prospects;
        added int := 0; updated int := 0; new_users uuid[] := '{}'; new_ins text[] := '{}'; added_ids text[] := '{}'; old_rows jsonb := '[]'; hist_ids bigint[] := '{}';
        hid bigint; yr int := coalesce((cx->>'year')::int, 0); metric text := cx->>'metric'; tl public.budget_targets; ac public.budget_actuals; info jsonb; changed boolean;
        v_owner uuid; v_sales text; v_quot text[];
begin
  bid := coalesce((select max(id) from public.import_batches), 0) + 1;
  if jsonb_typeof(r->'insurerMap') = 'object' then
    for kv in select key, value from jsonb_each_text(r->'insurerMap') loop
      if kv.value is not null and kv.value <> '' then
        insert into public.import_ins_alias(key, value) values (kv.key, kv.value) on conflict (key) do update set value = excluded.value;
      end if;
    end loop;
  end if;
  if cx->>'kind' = 'prospect' then
    for kv in select x as key, min(o2) o2 from jsonb_array_elements_text(cx->'newIns') with ordinality a(x, o2) group by x order by min(o2) loop
      if not exists (select 1 from public.insurers where name = kv.key) then
        insert into public.insurers(name, ord) values (kv.key, coalesce((select max(ord) from public.insurers), 0) + 1);
        new_ins := new_ins || kv.key;
      end if;
    end loop;
    if cardinality(new_ins) > 0 then perform public._ins_resort(); end if;
    for e in select x from jsonb_array_elements(cx->'newOwners') x loop
      ph := public._imp_placeholder(e->>'name', e->>'team');
      new_users := new_users || ph.id;
      insert into public.import_owner_map(key, value) values (e->>'key', ph.username) on conflict (key) do update set value = excluded.value;
      owners := owners || jsonb_build_object(e->>'key', jsonb_build_object('uid', ph.id, 'name', ph.name));
    end loop;
    if jsonb_typeof(r->'ownerMap') = 'object' then
      for kv in select key, value from jsonb_each_text(r->'ownerMap') loop
        if kv.value is not null and kv.value <> '' and kv.value <> '__new__' then
          insert into public.import_owner_map(key, value) values (kv.key, kv.value) on conflict (key) do update set value = excluded.value;
        end if;
      end loop;
    end if;
    for e in select x from jsonb_array_elements(cx->'newP') x loop
      v_owner := coalesce((e->>'ownerId')::uuid, (owners->(e->>'newKey')->>'uid')::uuid);
      v_sales := case when e->>'ownerId' is null and e->>'newKey' is not null then owners->(e->>'newKey')->>'name' else e->>'sales' end;
      if v_owner is null then raise exception 'พบดีลที่ไม่มีเจ้าของ'; end if;
      v_seq := nextval('public.prospect_seq');
      v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
      while exists (select 1 from public.prospects where id = v_id) or exists (select 1 from public.prospects_trash where id = v_id) loop
        v_seq := nextval('public.prospect_seq'); v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
      end loop;
      select coalesce(array_agg(x order by n), '{}') into v_quot from jsonb_array_elements_text(e->'quot') with ordinality a(x, n);
      insert into public.prospects(id, seq, team, month, company, products, status, sales, owner_id, eff_date, members, est_premium, comm_pct, insurer_quot,
                                   probability, remark, insurer, updated_by, updated_at, batch)
      values (v_id, v_seq, e->>'team', e->>'month', e->>'company', e->>'products', e->>'status', v_sales, v_owner, nullif(e->>'eff', '')::date,
              (e->>'members')::int, (e->>'est')::numeric, (e->>'comm')::numeric, v_quot, (e->>'prob')::numeric, e->>'remark', e->>'insurer',
              'นำเข้า #' || bid, stamp, bid);
      insert into public.prospect_history(prospect_id, at, usr, text) values (v_id, stamp, u.name, 'นำเข้าจาก Excel (batch #' || bid || ')');
      if e->>'dupHist' is not null then insert into public.prospect_history(prospect_id, at, usr, text) values (v_id, stamp, u.name, e->>'dupHist'); end if;
      added_ids := added_ids || v_id; added := added + 1;
    end loop;
    for e in select x from jsonb_array_elements(cx->'updP') x loop
      select * into o from public.prospects where id = e->>'id' for update;
      old_rows := old_rows || jsonb_build_array(to_jsonb(o));
      select coalesce(array_agg(x order by n), '{}') into v_quot from jsonb_array_elements_text(e->'quot') with ordinality a(x, n);
      update public.prospects set month = e->>'month', members = (e->>'members')::int, est_premium = (e->>'est')::numeric, comm_pct = (e->>'comm')::numeric,
        insurer_quot = v_quot, probability = (e->>'prob')::numeric, booking_date = case when (e->>'prob')::numeric = 1 then booking_date end,
        lost_to = case when (e->>'prob')::numeric = 0 then lost_to else '' end, winback_date = case when (e->>'prob')::numeric = 0 then winback_date end, remark = e->>'remark', insurer = e->>'insurer', sales = e->>'sales', owner_id = (e->>'ownerId')::uuid,
        updated_by = 'นำเข้า #' || bid, updated_at = stamp, batch = bid
        where id = o.id;
      insert into public.prospect_history(prospect_id, at, usr, text) values (o.id, stamp, u.name, 'อัปเดตจากการนำเข้า Excel (batch #' || bid || ')') returning id into hid;
      hist_ids := hist_ids || hid; updated := updated + 1;
    end loop;
  elsif cx->>'kind' = 'target' then
    for e in select x from jsonb_array_elements(cx->'ops') x loop
      select * into tl from public.budget_targets where year = yr and team = e->>'team' and product = e->>'product' and biz = e->>'biz' for update;
      if not found then
        v_id := public._bgt_new_id('T', 'public.budget_target_seq', 3);
        insert into public.budget_targets(id, year, team, product, biz, prem, comm, updated_by, updated_at)
        values (v_id, yr, e->>'team', e->>'product', e->>'biz',
                case when metric = 'prem' then (select array_agg(x::numeric order by n) from jsonb_array_elements_text(e->'vals') with ordinality a(x, n)) else array_fill(0::numeric, array[12]) end,
                case when metric = 'comm' then (select array_agg(x::numeric order by n) from jsonb_array_elements_text(e->'vals') with ordinality a(x, n)) else array_fill(0::numeric, array[12]) end,
                'นำเข้า #' || bid, stamp);
        added_ids := added_ids || v_id; added := added + 1;
      else
        old_rows := old_rows || jsonb_build_array(to_jsonb(tl)); updated := updated + 1;
        update public.budget_targets set
          prem = case when metric = 'prem' then (select array_agg(x::numeric order by n) from jsonb_array_elements_text(e->'vals') with ordinality a(x, n)) else prem end,
          comm = case when metric = 'comm' then (select array_agg(x::numeric order by n) from jsonb_array_elements_text(e->'vals') with ordinality a(x, n)) else comm end,
          updated_by = 'นำเข้า #' || bid, updated_at = stamp where id = tl.id;
      end if;
    end loop;
  else
    for e in select x from jsonb_array_elements(cx->'ops') x loop
      select * into ac from public.budget_actuals where year = yr and month = (e->>'month')::int and team = e->>'team' and member_id = (e->>'uid')::uuid
        and product = e->>'product' and biz = e->>'biz' for update;
      if not found then
        v_id := public._bgt_new_id('A', 'public.budget_actual_seq', 4);
        insert into public.budget_actuals(id, year, month, team, member_id, product, biz, prem, comm, updated_by, updated_at, sample)
        values (v_id, yr, (e->>'month')::int, e->>'team', (e->>'uid')::uuid, e->>'product', e->>'biz',
                case when metric = 'prem' then (e->>'val')::numeric end, case when metric = 'comm' then (e->>'val')::numeric end, 'นำเข้า #' || bid, stamp, false);
        added_ids := added_ids || v_id; added := added + 1;
      else
        old_rows := old_rows || jsonb_build_array(to_jsonb(ac)); updated := updated + 1;
        update public.budget_actuals set prem = case when metric = 'prem' then (e->>'val')::numeric else prem end,
          comm = case when metric = 'comm' then (e->>'val')::numeric else comm end, updated_by = 'นำเข้า #' || bid, updated_at = stamp, sample = false where id = ac.id;
      end if;
    end loop;
  end if;
  info := jsonb_build_object('team', cx->'byTeam', 'product', cx->'byProduct', 'status', cx->'byStatus', 'prob', cx->'byProb');
  changed := added + updated > 0;
  if changed then
    insert into public.import_batches(id, kind, stamp, by_user, file_name, added, updated, skipped, year, new_users, new_insurers, added_ids, old_rows, hist_ids, info)
    values (bid, cx->>'kind', stamp, u.username, p_file, added, updated, (cx->>'dupSkipped')::int, case when cx->>'kind' = 'prospect' then 0 else yr end,
            new_users, new_ins, added_ids, old_rows, hist_ids, info);
  end if;
  perform public._log(u.username, 'IMPORT_COMMIT', p_file, 'OK', 'batch #' || bid || ' ' || (cx->>'kind') || ': เพิ่ม ' || added || ' อัปเดต ' || updated || ' ข้าม ' || (cx->>'dupSkipped')
                      || '; ผู้ใช้ใหม่ ' || cardinality(new_users) || '; บริษัทประกันใหม่ ' || cardinality(new_ins)
                      || case when coalesce((cx->>'dupBlocked')::int, 0) > 0 then '; บล็อกบริษัทซ้ำข้ามทีม ' || (cx->>'dupBlocked') || ' แถว' else '' end);
  return jsonb_build_object('batchId', case when changed then bid end, 'added', added, 'updated', updated, 'skipped', (cx->>'dupSkipped')::int,
    'rejected', (cx->>'errTotal')::int, 'newUsers', cardinality(new_users), 'newInsurers', to_jsonb(new_ins),
    'fileSummary', jsonb_build_object('team', cx->'byTeam', 'product', cx->'byProduct', 'status', cx->'byStatus', 'probability', cx->'byProb'));
end $$;

-- ================= API =================
-- บันทึกเหตุการณ์ฝั่งเบราว์เซอร์ (อัปโหลด/อ่านไฟล์ไม่ได้/ยกเลิก) — ไฟล์ไม่ถูกส่งมา มีแค่ชื่อไฟล์และขนาด
create or replace function public.api_admin_import_event(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; f text := public._imp_fname(b->>'fileName'); ev text := coalesce(b->>'event', '');
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if ev = 'upload' then
    perform public._log(u.username, 'IMPORT_UPLOAD', f, 'OK', coalesce(public._try_int(b->>'sheets'), 0) || ' sheets, ' || coalesce(public._try_int(b->>'kb'), 0) || ' KB (อ่านในเบราว์เซอร์เท่านั้น ไม่ได้อัปโหลดไฟล์)');
  elsif ev = 'reject' then
    perform public._log(u.username, 'IMPORT_UPLOAD', f, 'REJECTED', 'ไฟล์อ่านไม่ได้: ' || left(coalesce(b->>'reason', ''), 200));
  elsif ev = 'cancel' then
    perform public._log(u.username, 'IMPORT_CANCEL', f, 'OK', 'ยกเลิก/ทิ้งไฟล์');
  else perform public._fail('PT400', 'เหตุการณ์ไม่ถูกต้อง'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_admin_import_analyze(r jsonb, sh jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return public._imp_report(public._imp_analyze(coalesce(r, '{}'), sh));
end $$;

create or replace function public.api_admin_import_commit(r jsonb, sh jsonb, p_file text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; cx jsonb; f text := public._imp_fname(p_file); res jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  r := coalesce(r, '{}');
  if coalesce(r->'confirm', 'false'::jsonb) <> 'true'::jsonb then perform public._fail('PT400', 'ต้องกดยืนยันก่อนนำเข้า'); end if;
  perform public._tm_lock();
  cx := public._imp_analyze(r, sh);
  if jsonb_array_length(cx->'blocking') > 0 then
    perform public._log(u.username, 'IMPORT_COMMIT', f, 'BLOCKED', (select string_agg(x, '; ' order by o) from jsonb_array_elements_text(cx->'blocking') with ordinality a(x, o)));
    return public._deny(409, 'ยังนำเข้าไม่ได้: ' || (select string_agg(x, ' / ' order by o) from jsonb_array_elements_text(cx->'blocking') with ordinality a(x, o)),
                        jsonb_build_object('report', public._imp_report(cx)));
  end if;
  begin
    res := public._imp_apply(u, r, cx, f);
  exception when others then
    perform public._log(u.username, 'IMPORT_COMMIT', f, 'FAILED(rolled back)', sqlerrm);
    return public._deny(500, 'นำเข้าไม่สำเร็จ — ไม่มีข้อมูลถูกเปลี่ยน: ' || sqlerrm);
  end;
  return res;
end $$;

create or replace function public.api_admin_import_batches() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object('sampleProspects', (select count(*) from public.prospects where updated_by is null and batch is null),
    'batches', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'kind', b.kind, 'at', public._fmt_ts(b.at),
        'by', coalesce((select name from public.profiles where username = b.by_user), b.by_user), 'fileName', b.file_name, 'added', b.added, 'updated', b.updated,
        'skipped', b.skipped, 'rolledBack', b.rolled_back, 'rolledBackAt', public._fmt_ts(b.rolled_back_at), 'year', b.year,
        'newUsers', cardinality(b.new_users), 'newInsurers', to_jsonb(b.new_insurers)) order by b.id desc) from public.import_batches b), '[]'));
end $$;

-- ล้างดีลตัวอย่าง (ไม่เคยถูกแก้ไขและไม่ได้มาจากการนำเข้า) — ไม่แตะดีลที่นำเข้า/สร้าง/แก้ไขโดยผู้ใช้
create or replace function public.api_admin_import_clear_sample() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; n int;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  perform public._p_lock();
  delete from public.prospects where updated_by is null and batch is null;
  get diagnostics n = row_count;
  perform public._log(u.username, 'CLEAR_SAMPLE_PROSPECTS', 'prospects', 'OK', 'ลบดีลตัวอย่าง ' || n || ' รายการ');
  return jsonb_build_object('removed', n);
end $$;

-- ย้อนการนำเข้า: ได้เฉพาะเมื่อแถวของ batch ยังไม่ถูกแก้ต่อ
create or replace function public.api_admin_import_rollback(p_id int) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; b public.import_batches; edited int := 0; removed int := 0; restored int := 0; o jsonb; uid uuid; nm text; n int;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  perform public._tm_lock();
  select * into b from public.import_batches where id = p_id for update;
  if not found then perform public._fail('PT404', 'ไม่พบการนำเข้านี้'); end if;
  if b.rolled_back then perform public._fail('PT409', 'การนำเข้านี้ถูกย้อนไปแล้ว'); end if;
  if b.kind = 'prospect' then
    select count(*) into edited from (select x from unnest(b.added_ids) x union all select e->>'id' from jsonb_array_elements(b.old_rows) e) z
      where not exists (select 1 from public.prospects p where p.id = z.x and p.updated_at = b.stamp and p.batch = b.id);
  elsif b.kind = 'target' then
    select count(*) into edited from public.budget_targets l
      where (l.id = any (b.added_ids) or l.id in (select e->>'id' from jsonb_array_elements(b.old_rows) e)) and l.updated_at is distinct from b.stamp;
  else
    select count(*) into edited from public.budget_actuals a
      where (a.id = any (b.added_ids) or a.id in (select e->>'id' from jsonb_array_elements(b.old_rows) e)) and a.updated_at is distinct from b.stamp;
  end if;
  if edited > 0 then
    perform public._log(u.username, 'IMPORT_ROLLBACK', '#' || p_id, 'BLOCKED', edited || ' แถวถูกแก้ไข/ลบหลังนำเข้า');
    return public._deny(409, 'ย้อนไม่ได้: มี ' || edited || ' รายการถูกแก้ไขหรือลบหลังการนำเข้า (ย้อนได้เฉพาะเมื่อยังไม่ถูกแก้ต่อ)');
  end if;
  if b.kind = 'prospect' then
    perform set_config('sf.no_remark', '1', true);   -- คืนค่าเดิม ไม่ใช่การเขียน Remark ใหม่
    delete from public.prospect_remarks where at = b.stamp and prospect_id in (select e->>'id' from jsonb_array_elements(b.old_rows) e);
    delete from public.prospects where id = any (b.added_ids);
    get diagnostics removed = row_count;
    for o in select e from jsonb_array_elements(b.old_rows) e loop
      update public.prospects p set (team, month, company, company_en, address_th, address_en, business_type, contact_th, contact_en, tel, mobile, tax_id,
          products, status, sales, owner_id, eff_date, members, est_premium, comm_pct, insurer_quot, probability, remark, insurer, updated_by, updated_at,
          next_action, next_date, reason, reason_note, booking_date, lost_to, winback_date, batch) =
        (select x.team, x.month, x.company, x.company_en, x.address_th, x.address_en, x.business_type, x.contact_th, x.contact_en, x.tel, x.mobile, x.tax_id,
          x.products, x.status, x.sales, x.owner_id, x.eff_date, x.members, x.est_premium, x.comm_pct, x.insurer_quot, x.probability, x.remark, x.insurer, x.updated_by, x.updated_at,
          x.next_action, x.next_date, x.reason, coalesce(x.reason_note, ''), x.booking_date, coalesce(x.lost_to, ''), x.winback_date, x.batch from jsonb_populate_record(null::public.prospects, o - 'co_norm' - 'en_norm' - 'tax_digits') x)
        where p.id = o->>'id';
      get diagnostics n = row_count; restored := restored + n;
    end loop;
    perform set_config('sf.no_remark', '', true);
    delete from public.prospect_history where id = any (b.hist_ids);
    -- บัญชีรอเปิดใช้ที่ batch นี้สร้าง: ลบเมื่อไม่มีดีล/ยอด/เป้าอ้างอิงแล้ว
    foreach uid in array b.new_users loop
      if exists (select 1 from public.profiles where id = uid and placeholder)
         and not exists (select 1 from public.prospects where owner_id = uid)
         and not exists (select 1 from public.budget_actuals where member_id = uid)
         and not exists (select 1 from public.budget_ind_targets where member_id = uid) then
        delete from public.import_owner_map where value = (select username from public.profiles where id = uid);
        delete from auth.users where id = uid;   -- โปรไฟล์/ประวัติสมาชิกถูกลบตาม (cascade)
      end if;
    end loop;
    foreach nm in array b.new_insurers loop
      if not exists (select 1 from public.prospects where insurer = nm or nm = any (insurer_quot)) then
        delete from public.insurers where name = nm;
        delete from public.import_ins_alias where value = nm;
      end if;
    end loop;
  elsif b.kind = 'target' then
    delete from public.budget_targets where id = any (b.added_ids);
    get diagnostics removed = row_count;
    for o in select e from jsonb_array_elements(b.old_rows) e loop
      update public.budget_targets set prem = array(select x::numeric from jsonb_array_elements_text(o->'prem') with ordinality a(x, n2) order by n2),
        comm = array(select x::numeric from jsonb_array_elements_text(o->'comm') with ordinality a(x, n2) order by n2),
        updated_by = o->>'updated_by', updated_at = (o->>'updated_at')::timestamptz where id = o->>'id';
      get diagnostics n = row_count; restored := restored + n;
    end loop;
  else
    delete from public.budget_actuals where id = any (b.added_ids);
    get diagnostics removed = row_count;
    for o in select e from jsonb_array_elements(b.old_rows) e loop
      update public.budget_actuals set prem = (o->>'prem')::numeric, comm = (o->>'comm')::numeric, updated_by = o->>'updated_by',
        updated_at = (o->>'updated_at')::timestamptz, sample = (o->>'sample')::boolean where id = o->>'id';
      get diagnostics n = row_count; restored := restored + n;
    end loop;
  end if;
  update public.import_batches set rolled_back = true, rolled_back_at = now() where id = b.id;
  perform public._log(u.username, 'IMPORT_ROLLBACK', '#' || p_id, 'OK', b.kind || ': ลบ ' || removed || ' แถว, คืนค่าเดิม ' || restored || ' แถว');
  return jsonb_build_object('removed', removed, 'restored', restored);
end $$;

-- ข้อมูลที่อ้างอิงทีม: เพิ่มไม่ได้ (batch เก็บแค่ id) — _team_refs / _team_ref_total ไม่เปลี่ยน


-- ===== 09_backup.sql =====
-- Sales Force on Supabase -- 09: สำรองข้อมูล (ดาวน์โหลดเป็นไฟล์ JSON จากหน้าเว็บ)
-- ใช้ได้เฉพาะ Admin ที่มีสิทธิ์จัดการ (admin) และบันทึก audit ทุกครั้ง
-- ไม่รวมข้อมูลของ Supabase Auth (รหัสผ่าน/เซสชัน) — ไฟล์นี้ใช้เก็บสำเนาข้อมูลงาน ไม่ใช่ตัวกู้ระบบทั้งระบบ (ดู README หัวข้อ "สำรองข้อมูล")

create or replace function public._bk_rows(p_table text, p_order text) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare r jsonb;
begin
  execute format('select coalesce(jsonb_agg(to_jsonb(x) order by %s), ''[]''::jsonb) from public.%I x', p_order, p_table) into r;
  return r;
end $$;

create or replace function public.api_admin_backup() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; d jsonb; n int;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if u.role <> 'Admin' then   -- ไฟล์มีข้อมูลทุกทีม จึงให้เฉพาะ Admin
    perform public._log(u.username, 'BACKUP', '-', 'DENIED', 'เฉพาะ Admin');
    return public._deny(403, 'สำรองข้อมูลได้เฉพาะ Admin');
  end if;
  -- อ่านทุกตารางใน snapshot เดียวกัน (ฟังก์ชันทำงานในธุรกรรมเดียว) จึงได้ข้อมูลที่สอดคล้องกัน
  d := jsonb_build_object(
    'teams', public._bk_rows('teams', 'x.ord, x.name'),
    'profiles', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'username', p.username, 'name', p.name, 'role', p.role, 'position', p.pos_name, 'team', p.team, 'type', p.sales_type, 'deletedAt', p.deleted_at,
        'modules', to_jsonb(p.modules), 'canExport', p.can_export, 'active', p.active, 'pending', p.pending, 'mustChange', p.must_change, 'resetRequestedAt', p.reset_requested_at, 'placeholder', p.placeholder, 'createdAt', p.created_at)
        order by p.username), '[]'::jsonb) from public.profiles p),
    'team_access', public._bk_rows('team_access', 'x.user_id, x.team_id'),
    'ui_config', public._bk_rows('ui_config', 'x.key'),
    'master_items', public._bk_rows('master_items', 'x.kind, x.ord, x.name'),
    'insurers', public._bk_rows('insurers', 'x.ord, x.name'),
    'prospects', (select coalesce(jsonb_agg(to_jsonb(p) - 'co_norm' - 'en_norm' - 'tax_digits' order by p.seq), '[]'::jsonb) from public.prospects p),
    'prospect_history', public._bk_rows('prospect_history', 'x.id'),
    'prospect_remarks', public._bk_rows('prospect_remarks', 'x.id'),
    'prospects_trash', public._bk_rows('prospects_trash', 'x.deleted_at, x.id'),
    'budget_targets', public._bk_rows('budget_targets', 'x.id'),
    'budget_actuals', public._bk_rows('budget_actuals', 'x.id'),
    'budget_ind_targets', public._bk_rows('budget_ind_targets', 'x.id'),
    'member_history', public._bk_rows('member_history', 'x.id'),
    'team_moves', public._bk_rows('team_moves', 'x.id'),
    'import_batches', public._bk_rows('import_batches', 'x.id'),
    'import_ins_alias', public._bk_rows('import_ins_alias', 'x.key'),
    'import_owner_map', public._bk_rows('import_owner_map', 'x.key'),
    'audit_log', public._bk_rows('audit_log', 'x.id'));
  select sum(jsonb_array_length(value))::int into n from jsonb_each(d);
  perform public._log(u.username, 'BACKUP', '-', 'OK', n || ' แถว');
  return jsonb_build_object(
    'filename', 'salesforce-backup-' || to_char(now() at time zone 'Asia/Bangkok', 'DD-MM-YYYY-HH24MI') || '.json',
    'data', jsonb_build_object('format', 'salesforce-backup', 'version', 1, 'createdAt', to_char(now() at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS'),
                               'createdBy', u.username, 'rows', (select jsonb_object_agg(key, jsonb_array_length(value)) from jsonb_each(d)), 'tables', d));
end $$;


-- ===== 10_delete_user.sql =====
-- Sales Force on Supabase -- 10: ลบผู้ใช้ออกจากระบบ (ระยะที่ 8, เฉพาะ Admin)
-- บัญชีล็อกอิน (auth.users) ถูกลบถาวรทุกกรณี
--   ไม่มีดีล/ยอด/เป้าอ้างอิง -> ลบโปรไฟล์ทั้งหมด
--   มีดีลที่ปิดแล้ว/ยอด/เป้าเดิม -> เก็บเฉพาะชื่อไว้ (deleted_at) ให้รายงานย้อนหลังยังถูกต้อง ไม่แสดงในหน้าผู้ใช้ ชื่อผู้ใช้และชื่อที่แสดงนำไปสมัครใหม่ได้
create or replace function public.api_admin_delete_user(p_id text) returns jsonb language plpgsql security definer set search_path = public, auth, pg_temp as $$
declare u public.profiles; t public.profiles; od int; keep boolean; snap jsonb;
begin
  u := public._me();
  if u.role <> 'Admin' or not public._has(u, 'admin') then
    perform public._log(u.username, 'ADMIN_DELETE_USER', coalesce(p_id, ''), 'DENIED(admin-only)');
    return public._deny(403, 'ลบผู้ใช้ได้เฉพาะ Admin');
  end if;
  perform public._tm_lock();
  select * into t from public.profiles where username = p_id and deleted_at is null for update;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  if t.id = u.id then perform public._fail('PT400', 'ลบบัญชีของตัวเองไม่ได้'); end if;
  if t.pending then perform public._fail('PT400', 'บัญชีที่รออนุมัติ: ใช้ปุ่ม ปฏิเสธ'); end if;
  od := public._open_deals(t.username);
  if od > 0 then
    perform public._log(u.username, 'ADMIN_DELETE_USER', p_id, 'DENIED(open deals)', 'ดีลเปิด ' || od);
    return public._deny(409, 'ลบไม่ได้: ยังมีดีลที่เปิดอยู่ ' || od || ' รายการ — โอนดีลให้คนอื่นก่อน (ปุ่ม "โอนดีลทั้งหมดให้…")', jsonb_build_object('openDeals', od));
  end if;
  if exists (select 1 from public.team_moves where status = 'pending' and deal_to = t.id) then
    perform public._fail('PT409', 'ลบไม่ได้: ' || t.name || ' ถูกเลือกเป็นผู้รับโอนดีลในการย้ายทีมที่รอมีผล — ยกเลิกการย้ายนั้นก่อน');
  end if;
  snap := public._uview(t);
  keep := exists (select 1 from public.prospects where owner_id = t.id)
       or exists (select 1 from public.budget_actuals where member_id = t.id)
       or exists (select 1 from public.budget_ind_targets where member_id = t.id);
  update public.team_moves set status = 'cancelled' where user_id = t.id and status = 'pending';
  delete from public.team_access where user_id = t.id;
  delete from public.import_owner_map where value = t.username;   -- กันชื่อผู้ใช้เดิมที่สมัครใหม่ได้รับดีลจากการนำเข้าของคนเก่า
  if keep then
    update public.profiles set deleted_at = now(), active = false, must_change = false, placeholder = false, team = null, modules = '{}',
      username = 'ลบแล้ว:' || t.id::text where id = t.id;
  end if;
  delete from auth.users where id = t.id;   -- เซสชันถูกลบตาม; โปรไฟล์ถูกลบตามด้วยทริกเกอร์ on_auth_user_deleted ถ้าไม่ได้เก็บชื่อไว้
  perform public._log_change(u.username, 'ADMIN_DELETE_USER', p_id, 'OK',
    'ลบผู้ใช้ ' || t.name || case when keep then ' (เก็บชื่อไว้กับดีล/ยอดเดิม)' else '' end, snap, null);
  return jsonb_build_object('ok', true, 'kept', keep);
end $$;


-- ===== 11_master.sql =====
-- Sales Force on Supabase -- 11: หน้า "ข้อมูลตัวเลือก" (ระยะที่ 9, เฉพาะ Admin)
-- Admin เพิ่ม / เปิด-ปิด / เรียงลำดับ / ลบ (เฉพาะที่ไม่มีข้อมูลใช้อยู่) ได้เอง: Division, Product, Type, ตำแหน่ง, บริษัทประกัน
-- เปลี่ยนชื่อไม่ได้ เพราะข้อมูลเดิมอ้างด้วยชื่อ (เพิ่มชื่อใหม่แล้วปิดชื่อเดิมแทน)

create or replace function public._m_items(p_kind text) returns table(name text, base text, active boolean, ord int) language sql stable security definer set search_path = public, pg_temp as $$
  select m.name, m.base, m.active, m.ord from public.master_items m where m.kind = p_kind and p_kind <> 'insurer'
  union all
  select i.name, null, i.active, i.ord from public.insurers i where p_kind = 'insurer'
$$;

-- จำนวนข้อมูลที่ใช้ค่านี้อยู่ (รวมดีลในถังขยะ เพราะกู้คืนได้)
create or replace function public._m_used(p_kind text, p_name text) returns bigint language sql stable security definer set search_path = public, pg_temp as $$
  select case p_kind
    when 'division' then (select count(*) from public.teams where division = p_name)
    when 'bgt_product' then (select count(*) from public.teams where product = p_name) + (select count(*) from public.budget_targets where product = p_name)
                          + (select count(*) from public.budget_actuals where product = p_name)
    when 'p_product' then (select count(*) from public.prospects where products = p_name) + (select count(*) from public.prospects_trash where row->>'products' = p_name)
    when 'type' then (select count(*) from public.profiles where sales_type = p_name and deleted_at is null)
    when 'position' then (select count(*) from public.profiles where coalesce(pos_name, role) = p_name and deleted_at is null)
    when 'insurer' then (select count(*) from public.prospects where insurer = p_name or p_name = any (insurer_quot))
                      + (select count(*) from public.prospects_trash where row->>'insurer' = p_name or coalesce(row->'insurer_quot', '[]'::jsonb) ? p_name)
    else 0 end
$$;

-- ผ่านเฉพาะ Admin: คืน null ถ้าผ่าน
create or replace function public._m_gate(u public.profiles, p_action text, p_target text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if u.role = 'Admin' and public._has(u, 'admin') then return null; end if;
  if p_action <> '' then perform public._log(u.username, p_action, coalesce(p_target, ''), 'DENIED(admin-only)'); end if;
  return public._deny(403, 'จัดการข้อมูลตัวเลือกได้เฉพาะ Admin');
end $$;

create or replace function public._m_kind(b jsonb) returns text language plpgsql stable security definer set search_path = public, pg_temp as $$
declare k text := b->>'kind';
begin
  if k is null or k <> all (array['division', 'bgt_product', 'p_product', 'type', 'position', 'insurer']) then perform public._fail('PT400', 'ประเภทรายการไม่ถูกต้อง'); end if;
  return k;
end $$;

create or replace function public._m_view(p_kind text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('name', x.name, 'base', x.base, 'active', x.active, 'fixed', x.base is not null and x.base = x.name,
           'used', public._m_used(p_kind, x.name)) order by x.ord, x.name), '[]'::jsonb) from public._m_items(p_kind) x
$$;

create or replace function public.api_admin_master() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb;
begin
  u := public._me();
  g := public._m_gate(u, '', ''); if g is not null then return g; end if;
  return jsonb_build_object('lists', (select jsonb_object_agg(k, public._m_view(k)) from unnest(array['division', 'bgt_product', 'p_product', 'type', 'position', 'insurer']) k),
    'bases', jsonb_build_array('VP', 'AVP', 'M', 'AM', 'Sale Rep.'), 'insurerSort', public._ins_mode());
end $$;

-- b: {kind, name, base?}
create or replace function public.api_admin_master_add(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; k text; nm text; bs text; dup text; mx int; o int;
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_ADD', b->>'name'); if g is not null then return g; end if;
  k := public._m_kind(b);
  perform pg_advisory_xact_lock(7261009);
  nm := regexp_replace(btrim(coalesce(b->>'name', '')), '\s+', ' ', 'g');
  mx := case when k = 'insurer' then 40 when k in ('division', 'type', 'position') then 20 else 30 end;
  if nm = '' or char_length(nm) > mx then perform public._fail('PT400', 'กรุณากรอกชื่อ (ไม่เกิน ' || mx || ' ตัวอักษร)'); end if;
  if nm ~ '[[:cntrl:]<>"|]' then perform public._fail('PT400', 'ชื่อห้ามมีเครื่องหมาย < > " |'); end if;
  if k = 'insurer' and nm like '%/%' then perform public._fail('PT400', 'ชื่อบริษัทประกันห้ามมี / (ใช้คั่นหลายบริษัทในไฟล์นำเข้า)'); end if;
  if upper(nm) = 'ALL' or (k = 'position' and upper(nm) = 'ADMIN') then perform public._fail('PT400', 'ชื่อ "' || nm || '" สงวนไว้ให้ระบบใช้'); end if;
  select x.name into dup from public._m_items(k) x where upper(regexp_replace(x.name, '\s', '', 'g')) = upper(regexp_replace(nm, '\s', '', 'g')) limit 1;
  if found then perform public._fail('PT409', 'มี "' || dup || '" อยู่แล้ว (ไม่สนตัวพิมพ์และช่องว่าง) ถ้าปิดใช้อยู่ให้เปิดใช้แทน'); end if;
  if k = 'position' then
    bs := b->>'base';
    if bs is null or bs <> all (array['VP', 'AVP', 'M', 'AM', 'Sale Rep.']) then perform public._fail('PT400', 'กรุณาเลือกว่าตำแหน่งใหม่ใช้สิทธิ์เหมือนตำแหน่งใด'); end if;
  end if;
  select coalesce(max(x.ord), 0) + 1 into o from public._m_items(k) x;
  if k = 'insurer' then insert into public.insurers(name, ord) values (nm, o); perform public._ins_resort();
  else insert into public.master_items(kind, name, base, ord) values (k, nm, bs, o); end if;
  perform public._log(u.username, 'MASTER_ADD', k || ':' || nm, 'OK', case when bs is not null then 'ใช้สิทธิ์เหมือน ' || bs else '' end);
  return jsonb_build_object('ok', true, 'items', public._m_view(k));
end $$;

-- เปิด/ปิดใช้ b: {kind, name, active}
create or replace function public.api_admin_master_update(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; k text; x record; act boolean;
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_UPDATE', b->>'name'); if g is not null then return g; end if;
  k := public._m_kind(b);
  if jsonb_typeof(b->'active') is distinct from 'boolean' then perform public._fail('PT400', 'ข้อมูลไม่ถูกต้อง'); end if;
  act := (b->>'active')::boolean;
  perform pg_advisory_xact_lock(7261009);
  select * into x from public._m_items(k) i where i.name = b->>'name';
  if not found then perform public._fail('PT404', 'ไม่พบรายการนี้ กรุณารีเฟรช'); end if;
  if x.base = x.name and not act then perform public._fail('PT400', 'ตำแหน่งหลักของระบบปิดไม่ได้'); end if;
  if x.active and not act and (select count(*) from public._m_items(k) i where i.active) <= 1 then perform public._fail('PT400', 'ต้องมีรายการที่เปิดใช้อย่างน้อย 1 รายการ'); end if;
  if x.active <> act then
    if k = 'insurer' then update public.insurers i set active = act where i.name = x.name;
    else update public.master_items m set active = act where m.kind = k and m.name = x.name; end if;
    perform public._log(u.username, 'MASTER_UPDATE', k || ':' || x.name, 'OK', case when act then 'เปิดใช้' else 'ปิดใช้' end);
  end if;
  return jsonb_build_object('ok', true, 'items', public._m_view(k));
end $$;

-- เรียงลำดับ b: {kind, names: [ทุกชื่อตามลำดับใหม่]} -- จัดลำดับบริษัทประกันเอง = เลิกเรียงอัตโนมัติ
create or replace function public.api_admin_master_order(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; k text; ns text[]; cur text[];
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_ORDER', b->>'kind'); if g is not null then return g; end if;
  k := public._m_kind(b);
  if jsonb_typeof(b->'names') is distinct from 'array' then perform public._fail('PT400', 'ข้อมูลไม่ถูกต้อง'); end if;
  perform pg_advisory_xact_lock(7261009);
  select array_agg(x order by o) into ns from jsonb_array_elements_text(b->'names') with ordinality a(x, o);
  select array_agg(i.name order by i.ord, i.name) into cur from public._m_items(k) i;
  if (select array_agg(x order by x collate "C") from unnest(ns) x) is distinct from (select array_agg(x order by x collate "C") from unnest(cur) x) then
    perform public._fail('PT409', 'รายการเปลี่ยนไปแล้ว กรุณารีเฟรชแล้วเรียงใหม่');
  end if;
  if ns <> cur then
    if k = 'insurer' then
      insert into public.ui_config(key, value) values ('insurer_sort', '"manual"') on conflict (key) do update set value = excluded.value;
      update public.insurers i set ord = a.o from unnest(ns) with ordinality a(x, o) where i.name = a.x;
    else update public.master_items m set ord = a.o from unnest(ns) with ordinality a(x, o) where m.kind = k and m.name = a.x; end if;
    perform public._log(u.username, 'MASTER_ORDER', k, 'OK', array_to_string(ns, ', '));
  end if;
  return jsonb_build_object('ok', true, 'items', public._m_view(k));
end $$;

-- ระยะที่ 11: วิธีเรียงบริษัทประกัน b: {mode: "alpha" | "manual"}
create or replace function public.api_admin_insurer_sort(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; md text := b->>'mode';
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_ORDER', 'insurer'); if g is not null then return g; end if;
  if md is null or md not in ('alpha', 'manual') then perform public._fail('PT400', 'วิธีเรียงไม่ถูกต้อง'); end if;
  perform pg_advisory_xact_lock(7261009);
  if public._ins_mode() <> md then
    insert into public.ui_config(key, value) values ('insurer_sort', to_jsonb(md)) on conflict (key) do update set value = excluded.value;
    perform public._ins_resort();
    perform public._log(u.username, 'MASTER_ORDER', 'insurer', 'OK', case when md = 'alpha' then 'เรียงตามตัวอักษรอัตโนมัติ' else 'จัดลำดับเอง' end);
  end if;
  return jsonb_build_object('ok', true, 'mode', md, 'items', public._m_view('insurer'));
end $$;

-- ลบ (เฉพาะที่ไม่มีข้อมูลใช้อยู่) b: {kind, name}
create or replace function public.api_admin_master_delete(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; k text; x record; n bigint;
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_DELETE', b->>'name'); if g is not null then return g; end if;
  k := public._m_kind(b);
  perform pg_advisory_xact_lock(7261009);
  perform public._tm_lock();   -- กันดีล/เป้าใหม่ที่ใช้ค่านี้ถูกบันทึกระหว่างลบ
  select * into x from public._m_items(k) i where i.name = b->>'name';
  if not found then perform public._fail('PT404', 'ไม่พบรายการนี้ กรุณารีเฟรช'); end if;
  if x.base = x.name then perform public._fail('PT400', 'ตำแหน่งหลักของระบบลบไม่ได้'); end if;
  n := public._m_used(k, x.name);
  if n > 0 then
    perform public._log(u.username, 'MASTER_DELETE', k || ':' || x.name, 'DENIED(in use)', n || ' รายการ');
    return public._deny(409, 'ลบไม่ได้: มีข้อมูลใช้ "' || x.name || '" อยู่ ' || n || ' รายการ — ปิดใช้งานแทน');
  end if;
  if x.active and (select count(*) from public._m_items(k) i where i.active) <= 1 then perform public._fail('PT400', 'ต้องมีรายการที่เปิดใช้อย่างน้อย 1 รายการ'); end if;
  if k = 'insurer' then
    delete from public.import_ins_alias where value = x.name;   -- ไม่ให้การนำเข้าครั้งหน้าจับคู่กลับมาที่ชื่อที่ลบแล้ว
    delete from public.insurers i where i.name = x.name;
  else delete from public.master_items m where m.kind = k and m.name = x.name; end if;
  perform public._log(u.username, 'MASTER_DELETE', k || ':' || x.name, 'OK', case when x.base is not null then 'สิทธิ์ ' || x.base else '' end);
  return jsonb_build_object('ok', true, 'items', public._m_view(k));
end $$;


-- ===== 12_export.sql =====
-- Sales Force on Supabase -- 12: สิทธิ์ Export ข้อมูลรายคน (ระยะที่ 10) -- Admin ติ๊กเองที่หน้า จัดการสิทธิ์ > สิทธิ์ Export
-- Export ของ Prospect ตรวจใน api_prospects_export / Export ของ Budget สร้างไฟล์ในเบราว์เซอร์ จึงต้องผ่าน api_export_check ก่อนทุกครั้ง

create or replace function public.api_admin_exports() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if u.role <> 'Admin' or not public._has(u, 'admin') then return public._deny(403, 'จัดการสิทธิ์ Export ได้เฉพาะ Admin'); end if;
  return jsonb_build_object('users', coalesce((select jsonb_agg(jsonb_build_object('id', p.username, 'name', p.name, 'role', p.role, 'position', coalesce(p.pos_name, p.role),
      'team', p.team, 'active', p.active, 'canExport', public._can_export(p), 'always', p.role = 'Admin',
      'last', (select public._fmt_ts(a.at) from public.audit_log a where a.usr = p.username and a.action = 'EXPORT' and a.result = 'OK' order by a.id desc limit 1))
    order by p.role = 'Admin' desc, p.active desc, p.username) from public.profiles p where not p.pending and p.deleted_at is null), '[]'::jsonb));
end $$;

-- b: {id, allow}
create or replace function public.api_admin_export_set(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t public.profiles; al boolean;
begin
  u := public._me();
  if u.role <> 'Admin' or not public._has(u, 'admin') then
    perform public._log(u.username, 'EXPORT_ACCESS', coalesce(b->>'id', ''), 'DENIED(admin-only)');
    return public._deny(403, 'จัดการสิทธิ์ Export ได้เฉพาะ Admin');
  end if;
  if jsonb_typeof(b->'allow') is distinct from 'boolean' then perform public._fail('PT400', 'ข้อมูลไม่ถูกต้อง'); end if;
  al := (b->>'allow')::boolean;
  select * into t from public.profiles where username = b->>'id' and deleted_at is null and not pending for update;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  if t.role = 'Admin' then perform public._fail('PT400', 'Admin Export ได้เสมอ'); end if;
  if t.can_export <> al then
    update public.profiles set can_export = al where id = t.id;
    perform public._log(u.username, 'EXPORT_ACCESS', t.username, 'OK', case when al then 'ให้สิทธิ์ Export' else 'ถอนสิทธิ์ Export' end);
  end if;
  return jsonb_build_object('id', t.username, 'canExport', al);
end $$;

-- เรียกก่อนสร้างไฟล์ Export ของ Budget ทุกครั้ง: ตรวจสิทธิ์ล่าสุดและบันทึก audit b: {kind: performance | target | actual}
create or replace function public.api_export_check(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; k text := b->>'kind';
begin
  u := public._me();
  if not public._module_ok(u, 'budget') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if k is null or k <> all (array['performance', 'target', 'actual']) then perform public._fail('PT400', 'ประเภทไฟล์ไม่ถูกต้อง'); end if;
  if not public._can_export(u) then
    perform public._log(u.username, 'EXPORT', 'budget-' || k, 'DENIED');
    return public._deny(403, 'ไม่มีสิทธิ์ Export ข้อมูล — ให้ Admin เปิดสิทธิ์ที่ จัดการสิทธิ์ > สิทธิ์ Export');
  end if;
  perform public._log(u.username, 'EXPORT', 'budget-' || k, 'OK');
  return jsonb_build_object('ok', true);
end $$;


-- ===== 90_seed_teams.sql =====
-- Sales Force on Supabase -- 90: ทีมเริ่มต้น (แก้ได้ในหน้า จัดการสิทธิ์ > ทีมและลูกทีม) -- ใส่เฉพาะตอนที่ยังไม่มีทีมเลย (รันซ้ำแล้วทีมที่ Admin ลบไปไม่กลับมา)
insert into public.teams(id, name, division, product, active, ord)
select * from (values
  ('TM01', 'SM1',  'TS', 'Group EB', true, 0),
  ('TM02', 'SM2',  'TS', 'Group EB', true, 1),
  ('TM03', 'SM3',  'TS', 'Group EB', true, 2),
  ('TM04', 'SM5',  'TS', 'IL',       true, 3),
  ('TM05', 'PSM2', 'TS', 'Group EB', true, 4),
  ('TM06', 'PSM3', 'TS', 'IL',       true, 5),
  ('TM07', 'AE',   'AC', 'Group EB', true, 6)) v(id, name, division, product, active, ord)
where not exists (select 1 from public.teams);


-- ===== 91_seed_insurers.sql =====
-- Sales Force on Supabase -- 91: รายชื่อบริษัทประกัน (ตรงกับ Insurers ใน server.cs) -- ใส่เฉพาะตอนที่ยังไม่มีรายชื่อเลย (รันซ้ำแล้วชื่อที่ Admin ลบไปไม่กลับมา)
insert into public.insurers(name, ord)
select x, o from unnest(array['MTL','GEN','TLI','AZAY','OCEAN','BLA','MSIG','SE LIFE','FALCON','TIP','STARR','PACIFIC CROSS','CHUBB',
  'TOKIO MARINE','DHIPAYA','GT','LMG','AIA','KT-AXA','RABBIT LIFE','ALLIANZ','SAHA LIFE','PHILLIP LIFE','THAI HEALTH','OTHER']) with ordinality a(x, o)
where not exists (select 1 from public.insurers);


-- ===== 92_seed_master.sql =====
-- Sales Force on Supabase -- 92: รายการตัวเลือกเริ่มต้น (แก้ได้ในหน้า จัดการสิทธิ์ > ข้อมูลตัวเลือก)
-- แต่ละรายการใส่เฉพาะตอนที่ยังว่างอยู่ รันซ้ำแล้วไม่ทับของที่ Admin แก้หรือลบไว้
insert into public.master_items(kind, name, ord)
select v.kind, v.name, v.ord from (values
  ('division', 'TS', 1), ('division', 'AC', 2),
  ('bgt_product', 'Group EB', 1), ('bgt_product', 'IL', 2),
  ('p_product', 'Group EB', 1), ('p_product', 'CO-OP', 2), ('p_product', 'IL', 3), ('p_product', 'Family Club', 4),
  ('type', 'AE', 1), ('type', 'Sale', 2)) v(kind, name, ord)
where not exists (select 1 from public.master_items m where m.kind = v.kind);
-- ตำแหน่งหลักของระบบต้องมีครบเสมอ
insert into public.master_items(kind, name, base, ord)
select 'position', x, x, o from unnest(array['VP', 'AVP', 'M', 'AM', 'Sale Rep.']) with ordinality a(x, o)
on conflict (kind, name) do nothing;


-- ===== 99_lockdown.sql =====
-- Sales Force on Supabase -- 99: ล็อกสิทธิ์การเรียกฟังก์ชัน (รันเป็นไฟล์สุดท้าย และรันซ้ำทุกครั้งที่เพิ่ม/แก้ฟังก์ชัน)
-- กติกา: ฟังก์ชันที่ขึ้นต้น "api_" = ผู้ที่ล็อกอินแล้ว (authenticated) เรียกได้ ตรวจสิทธิ์จริงอยู่ในฟังก์ชัน
--        ฟังก์ชันที่ขึ้นต้น "_" = ตัวช่วยภายใน เรียกจากภายนอกไม่ได้
--        api_register_check = เปิดให้เรียกก่อนล็อกอินได้ (ใช้ตรวจข้อมูลก่อนสมัคร) เช่นเดียวกับ api_forgot_password (ฝากคำขอรีเซ็ตรหัสผ่าน)
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and (p.proname like 'api\_%' or p.proname like '\_%')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname like 'api\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
    if f.proname in ('api_register_check', 'api_forgot_password') then execute format('grant execute on function %s to anon, authenticated', f.sig); end if;
  end loop;
end $$;
-- ทุกตารางและ sequence ใน public: เปิด RLS (ไม่มี policy) และถอนสิทธิ์ anon/authenticated ทั้งหมด (รวมตารางที่เพิ่มในระยะถัดไปอัตโนมัติ)
do $$
declare t record;
begin
  for t in select c.oid::regclass as rel, c.relkind from pg_class c join pg_namespace n on n.oid = c.relnamespace
           where n.nspname = 'public' and c.relkind in ('r', 'p', 'S', 'v', 'm')
  loop
    execute format('revoke all on %s from public, anon, authenticated', t.rel);
    if t.relkind in ('r', 'p') then execute format('alter table %s enable row level security', t.rel); end if;
  end loop;
end $$;
