-- ===== 01_schema.sql =====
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
  role         text not null default 'Member' check (role in ('CEO','Manager','Member')),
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

alter table public.teams     enable row level security;
alter table public.profiles  enable row level security;
alter table public.ui_config enable row level security;
alter table public.audit_log enable row level security;
-- ไม่สร้าง policy ใดๆ = ผู้ใช้ที่เข้าผ่าน API (anon/authenticated) อ่าน/เขียนตารางตรงๆ ไม่ได้เลย
revoke all on public.teams, public.profiles, public.ui_config, public.audit_log from anon, authenticated;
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
  if exists (select 1 from public.profiles where lower(name) = lower(nm)) then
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
  values (new.id, un, nm, 'Member', null, '{}', false, true, false);
  insert into public.audit_log(usr, action, target, result, detail) values (un, 'REGISTER', un, 'OK', 'รอผู้ดูแลอนุมัติ');
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public._on_auth_user_created();

create or replace function public._me_view(u public.profiles) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('id', u.username, 'name', u.name, 'role', u.role, 'team', u.team, 'modules', to_jsonb(u.modules),
    'mustChange', u.must_change,
    'pending', case when 'admin' = any(u.modules) then (select count(*) from public.profiles where pending) else 0 end)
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
  update public.profiles set must_change = false where id = u.id;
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
  select jsonb_build_object('id', x.username, 'name', x.name, 'role', x.role, 'team', x.team, 'modules', to_jsonb(x.modules),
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
    'users', coalesce((select jsonb_agg(public._uview(p) order by p.pending desc, p.username) from public.profiles p), '[]'::jsonb),
    'allModules', jsonb_build_array('budget', 'prospect', 'admin'),
    'roles', jsonb_build_array('CEO', 'Manager', 'Member'),
    'teams', to_jsonb(public._active_teams()));
end $$;

create or replace function public.api_admin_update_user(p_id text, b jsonb)
returns jsonb language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare
  u public.profiles; t public.profiles; mods text[]; m text; v_role text; v_team text; v_active boolean; new_name text; od int;
  changes text[] := '{}'; added text[]; removed text[];
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.profiles where username = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  select coalesce(array_agg(distinct x), '{}') into mods from jsonb_array_elements_text(coalesce(b->'modules', '[]'::jsonb)) x;
  foreach m in array mods loop
    if m <> all (array['budget','prospect','admin']) then perform public._fail('PT400', 'โมดูลไม่ถูกต้อง'); end if;
  end loop;
  v_role := b->>'role';
  if v_role is null or v_role <> all (array['CEO','Manager','Member']) then perform public._fail('PT400', 'Role ไม่ถูกต้อง'); end if;
  v_active := coalesce((b->>'active')::boolean, false);
  v_team := case when v_role = 'CEO' then null else nullif(b->>'team', '') end;
  if v_role <> 'CEO' and (v_team is null or v_team <> all (public._active_teams())) then perform public._fail('PT400', 'Team ไม่ถูกต้อง'); end if;
  if t.pending and not v_active then perform public._fail('PT400', 'บัญชีที่รออนุมัติ: ใช้ปุ่ม อนุมัติ หรือ ปฏิเสธ'); end if;
  if not t.pending and t.team is not null and v_role <> 'CEO' and v_team is distinct from t.team then
    perform public._fail('PT400', 'การย้ายทีมต้องทำในแท็บ "ทีมและลูกทีม" (ระบุเดือนที่มีผลและวิธีจัดการดีลที่ยังเปิดอยู่เพื่อเก็บประวัติ) — หน้านี้เปลี่ยนทีมของบัญชีที่ใช้งานแล้วไม่ได้');
  end if;
  if v_role = 'Manager' and exists (select 1 from public.profiles x where x.id <> t.id and x.role = 'Manager' and x.team = v_team and not x.pending and x.active) then
    perform public._fail('PT409', 'ทีมนี้มี Manager อยู่แล้ว (1 ทีมต่อ 1 Manager) — ใช้ "เปลี่ยน Manager" ในแท็บ ทีมและลูกทีม');
  end if;
  od := public._open_deals(t.username);
  if t.active and not v_active and od > 0 then
    perform public._log(u.username, 'ADMIN_USER', p_id, 'DENIED(open deals)', 'ปิดบัญชีไม่ได้: ดีลเปิด ' || od);
    return public._deny(409, 'ปิดบัญชีไม่ได้: ยังมีดีลที่เปิดอยู่ ' || od || ' รายการ — โอนดีลให้คนอื่นก่อน (ปุ่ม "โอนดีลทั้งหมดให้…")', jsonb_build_object('openDeals', od));
  end if;
  new_name := t.name;
  if nullif(btrim(coalesce(b->>'name', '')), '') is not null and btrim(b->>'name') <> t.name then
    new_name := btrim(b->>'name');
    perform public._check_display_name(new_name, 'ชื่อที่แสดงไม่ถูกต้อง (2–80 ตัวอักษร)');
    if exists (select 1 from public.profiles x where x.id <> t.id and lower(x.name) = lower(new_name)) then perform public._fail('PT409', 'ชื่อที่แสดงซ้ำกับผู้ใช้อื่น'); end if;
  end if;
  if t.id = u.id and (not v_active or v_role <> t.role or not ('admin' = any(mods))) then
    perform public._log(u.username, 'ADMIN_USER', p_id, 'DENIED(self-lockout)');
    return public._deny(403, 'แก้สิทธิ์ admin/Role/สถานะของตัวเองไม่ได้ (กันล็อกตัวเองออก)');
  end if;
  if t.pending then changes := array_append(changes, 'อนุมัติบัญชี'); end if;
  if t.name <> new_name then changes := array_append(changes, ('name ' || t.name || '->' || new_name)); end if;
  if t.role <> v_role then changes := array_append(changes, ('role ' || t.role || '->' || v_role)); end if;
  if t.team is distinct from v_team then changes := array_append(changes, ('team ' || coalesce(t.team, '') || '->' || coalesce(v_team, ''))); end if;
  if t.active <> v_active then changes := array_append(changes, ('active ' || t.active || '->' || v_active)); end if;
  select coalesce(array_agg(x), '{}') into added from unnest(mods) x where x <> all (t.modules);
  select coalesce(array_agg(x), '{}') into removed from unnest(t.modules) x where x <> all (mods);
  if cardinality(added) > 0 then changes := array_append(changes, ('+' || array_to_string(added, ','))); end if;
  if cardinality(removed) > 0 then changes := array_append(changes, ('-' || array_to_string(removed, ','))); end if;
  update public.profiles set role = v_role, team = v_team, active = v_active, modules = mods, name = new_name, pending = false,
    placeholder = case when v_active then false else placeholder end where id = t.id;
  if not v_active then delete from auth.sessions where user_id = t.id; end if;
  perform public._log(u.username, 'ADMIN_USER', p_id, 'OK', array_to_string(changes, '; '));
  select * into t from public.profiles where id = t.id;
  return public._uview(t);
end $$;

create or replace function public.api_admin_reject_user(p_id text) returns jsonb language plpgsql security definer set search_path = public, auth, pg_temp as $$
declare u public.profiles; t public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.profiles where username = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  if not t.pending then perform public._fail('PT400', 'ปฏิเสธได้เฉพาะบัญชีที่รออนุมัติ (บัญชีที่ใช้งานแล้วให้ปิดการใช้งานแทน)'); end if;
  delete from auth.users where id = t.id;   -- profiles ถูกลบตามด้วย cascade
  perform public._log(u.username, 'ADMIN_REJECT', p_id, 'OK', 'ปฏิเสธคำขอสมัคร');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_admin_reset_password(p_id text) returns jsonb language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare u public.profiles; t public.profiles; alphabet text := 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'; temp text := ''; i int; rb bytea;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.profiles where username = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  if t.id = u.id then perform public._fail('PT400', 'รีเซ็ตรหัสผ่านตัวเองไม่ได้ — ใช้ เปลี่ยนรหัสผ่าน แทน'); end if;
  if t.pending then perform public._fail('PT400', 'บัญชีนี้ยังรออนุมัติ'); end if;
  rb := extensions.gen_random_bytes(12);
  for i in 0..11 loop temp := temp || substr(alphabet, (get_byte(rb, i) % length(alphabet)) + 1, 1); end loop;
  temp := temp || '7a';
  update auth.users set encrypted_password = extensions.crypt(temp, extensions.gen_salt('bf')), updated_at = now() where id = t.id;
  update public.profiles set must_change = true where id = t.id;
  delete from auth.sessions where user_id = t.id;
  perform public._log(u.username, 'ADMIN_RESET_PW', p_id, 'OK', 'ออกรหัสชั่วคราว (ผู้ใช้ต้องเปลี่ยนเมื่อเข้าครั้งแรก)');
  return jsonb_build_object('tempPassword', temp);
end $$;

create or replace function public.api_admin_audit() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return coalesce((select jsonb_agg(jsonb_build_object('time', to_char(a.at at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS'),
    'user', a.usr, 'action', a.action, 'target', a.target, 'result', a.result, 'detail', a.detail) order by a.at desc, a.id desc)
    from (select * from public.audit_log order by at desc, id desc limit 300) a), '[]'::jsonb);
end $$;


-- ===== 04_teams_ui.sql =====
-- Sales Force on Supabase -- 04: ทีม (พื้นฐาน) + ชื่อหัวข้อ/ลำดับเมนู
-- หมายเหตุ: การย้ายทีมล่วงหน้า / Manager / โอนดีล / เรียงลำดับทีม อยู่ใน 07_team_moves.sql (แทนที่ api_admin_teams ของไฟล์นี้)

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
    'divisions', jsonb_build_array('TS', 'AC'), 'products', jsonb_build_array('Group EB', 'IL'),
    'month', to_char(now() at time zone 'Asia/Bangkok', 'YYYY-MM'),
    'teams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'division', t.division, 'product', t.product, 'active', t.active, 'order', t.ord,
        'manager', (select jsonb_build_object('id', m.username, 'name', m.name) from public.profiles m where m.role = 'Manager' and m.team = t.name and not m.pending and m.active limit 1),
        'members', coalesce((select jsonb_agg(jsonb_build_object('id', m.username, 'name', m.name, 'active', m.active, 'placeholder', m.placeholder, 'openDeals', public._open_deals(m.username)) order by m.username)
                              from public.profiles m where m.role = 'Member' and m.team = t.name and not m.pending), '[]'::jsonb),
        'refs', public._team_refs(t.name), 'canDelete', public._team_ref_total(t.name) = 0) order by t.ord, t.name) from public.teams t), '[]'::jsonb),
    'moves', '[]'::jsonb, 'history', '[]'::jsonb,
    'candidates', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'role', x.role, 'team', x.team) order by x.username)
                             from public.profiles x where x.role <> 'CEO' and not x.pending and x.active and x.team is not null), '[]'::jsonb));
end $$;

create or replace function public.api_admin_create_team(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; err text; v_name text; v_div text; v_prod text; v_id text; v_ord int; dup text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  err := public._valid_team_name(b->>'name');
  if err is not null then perform public._fail('PT400', err); end if;
  v_name := btrim(b->>'name'); v_div := coalesce(b->>'division', 'TS'); v_prod := coalesce(b->>'product', 'Group EB');
  if v_div <> all (array['TS','AC']) or v_prod <> all (array['Group EB','IL']) then perform public._fail('PT400', 'Division/Product ไม่ถูกต้อง'); end if;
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
  if v_div <> all (array['TS','AC']) or v_prod <> all (array['Group EB','IL']) then perform public._fail('PT400', 'Division/Product ไม่ถูกต้อง'); end if;
  if t.active and not v_active then
    select count(*) into mem from public.profiles where team = t.name and not pending and active;
    od := public._team_open_deals(t.name);
    if mem > 0 or od > 0 then
      perform public._log(u.username, 'TEAM_DEACTIVATE', t.name, 'DENIED', 'members=' || mem || ' openDeals=' || od);
      return public._deny(409, 'ปิดทีมไม่ได้: ยังมีสมาชิก/Manager ' || mem || ' คน และดีลที่เปิดอยู่ ' || od || ' รายการ — ย้ายออกก่อน');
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
create or replace function public._p_products() returns text[] language sql immutable as $$ select array['Group EB','CO-OP','IL','Family Club'] $$;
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
  products      text not null check (products = any (array['Group EB','CO-OP','IL','Family Club'])),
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

alter table public.insurers         enable row level security;
alter table public.prospects        enable row level security;
alter table public.prospect_history enable row level security;
revoke all on public.insurers, public.prospects, public.prospect_history from anon, authenticated;
revoke all on sequence public.prospect_seq, public.prospect_history_id_seq from anon, authenticated;

-- ---------- สิทธิ์ ----------
-- CanSeeP: CEO เห็นทุกดีล / Manager เห็นดีลของทีมตัวเอง / Member เห็นเฉพาะดีลที่ตัวเองเป็นเจ้าของ
create or replace function public._can_see(u public.profiles, p_team text, p_owner uuid) returns boolean language sql stable as $$
  select case u.role when 'CEO' then true when 'Manager' then p_team is not distinct from u.team and u.team is not null
                     else p_owner is not null and p_owner = u.id end
$$;
-- CanDeleteP: ต้องไม่ใช่ Member และเห็นดีลนั้น
create or replace function public._can_delete(u public.profiles, p_team text, p_owner uuid) returns boolean language sql stable as $$
  select u.role <> 'Member' and public._can_see(u, p_team, p_owner)
$$;
-- OwnerFor: ผู้รับผิดชอบดีลต้องเป็น Member/Manager ของทีมนั้น อนุมัติแล้ว เปิดใช้งาน และชื่อที่แสดงตรงกัน
create or replace function public._owner_for(p_team text, p_sales text) returns public.profiles language sql stable security definer set search_path = public, pg_temp as $$
  select * from public.profiles x where x.team = p_team and x.role in ('Member','Manager') and not x.pending and x.active and x.name = p_sales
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
    'nextAction', p.next_action, 'nextDate', coalesce(to_char(p.next_date, 'YYYY-MM-DD'), ''), 'reason', p.reason,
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
  v_prob numeric; v_est numeric; v_comm numeric; v_mem numeric; v_quot text[]; v_ins text := public._jstr(b, 'insurer'); v_reason text := public._jstr(b, 'reason');
  v_tel text := coalesce(public._jstr(b, 'tel'), ''); v_mob text := coalesce(public._jstr(b, 'mobile'), ''); v_eff date; v_next date;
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

  r.month := coalesce(v_month, ''); r.company := public._trim(v_company); r.products := b->>'products'; r.status := b->>'status';
  r.eff_date := v_eff; r.members := v_mem::int; r.est_premium := v_est; r.comm_pct := v_comm; r.insurer_quot := v_quot;
  r.remark := public._trim(public._jstr(b, 'remark')); r.insurer := nullif(v_ins, '');
  r.next_action := case when public._tracked(r.probability) then public._trim(public._jstr(b, 'nextAction')) else '' end;
  r.next_date := case when public._tracked(r.probability) then v_next else null end;
  r.reason := case when r.probability <= 0 then v_reason else null end;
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

-- ล็อกการเขียน prospects ทั้งตาราง (กันสองทีมบันทึกบริษัทเดียวกันพร้อมกันจนหลุดกฎบล็อกซ้ำ) -- ปลดเองเมื่อจบธุรกรรม
create or replace function public._p_lock() returns void language sql as $$ select pg_advisory_xact_lock(7261002) $$;

-- ================= API =================
create or replace function public.api_prospects_meta() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object(
    'teams', case when u.role = 'CEO'
      then coalesce((select jsonb_agg(t.name order by t.ord, t.name) from public.teams t
                     where t.active and (t.name <> 'AE' or exists (select 1 from public.prospects p where p.team = t.name))), '[]'::jsonb)   -- ทีม AE ไม่ขาย Prospect (GroupOf ในระบบเดิม)
      else jsonb_build_array(u.team) end,
    'months', to_jsonb(public._p_months()), 'products', to_jsonb(public._p_products()), 'statuses', to_jsonb(public._p_statuses()),
    'insurers', coalesce((select jsonb_agg(name order by ord, name) from public.insurers), '[]'::jsonb),
    'probabilities', (select jsonb_agg(jsonb_build_object('value', v, 'label', public._plabel(v), 'stage', public._stage(v)) order by o) from unnest(public._p_probs()) with ordinality a(v, o)),
    'loseReasons', to_jsonb(public._p_lose_reasons()), 'pauseReasons', to_jsonb(public._p_pause_reasons()),
    'sales', coalesce((select jsonb_agg(jsonb_build_object('name', x.name, 'team', x.team) order by x.name)
                       from public.profiles x where x.role in ('Member','Manager') and x.team is not null and not x.pending and x.active
                         and (u.role = 'CEO' or (u.role = 'Manager' and x.team = u.team) or x.id = u.id)), '[]'::jsonb),
    'canExport', u.role <> 'Member');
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
  d := public._dup_check(u, q->>'company', q->>'companyEn', q->>'taxId', q->>'exclude', case when u.role = 'CEO' then coalesce(q->>'team', '') else coalesce(u.team, '') end);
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
  select jsonb_build_object('overdue', count(*) filter (where grp = 'overdue'), 'today', count(*) filter (where grp = 'today'),
                            'week', count(*) filter (where grp = 'week'), 'nodate', count(*) filter (where grp = 'nodate')),
         jsonb_build_object(
           'overdue', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'overdue' and r.rn <= 100), '[]'::jsonb),
           'today', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'today' and r.rn <= 100), '[]'::jsonb),
           'week', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'week' and r.rn <= 100), '[]'::jsonb),
           'nodate', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'nodate' and r.rn <= 50), '[]'::jsonb))
    into c, g
  from r join public.prospects p on p.id = r.id;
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

create or replace function public.api_prospects_dashboard(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; v_team text := coalesce(q->>'team', ''); t date := public._today(); v_rows public.prospects[]; v_by text; kpi jsonb; stages jsonb; months jsonb; bd jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select coalesce(array_agg(p order by p.seq), '{}') into v_rows from public.prospects p
  where public._can_see(u, p.team, p.owner_id) and (v_team in ('', 'All') or p.team = v_team);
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
  select coalesce(jsonb_agg(z.j order by z.o), '[]'::jsonb) into months from (
    select o, jsonb_build_object('month', case when m = '' then '(blank)' else m end, 'deals', k->'deals', 'estPremium', k->'estPremium', 'fcPremium', k->'fcPremium',
                                 'fcComm', k->'fcComm', 'wonPremium', (select trim_scale(coalesce(sum(p.est_premium), 0)) from unnest(v_rows) p where p.month = m and p.probability = 1)) j, k
    from (select m, o, (select public._kpi(array_agg(p)) from unnest(v_rows) p where p.month = m) k from unnest(public._p_months() || array['']) with ordinality a(m, o)) y) z
  where (z.k->>'deals')::int > 0;
  v_by := case when u.role = 'Member' then null when u.role = 'CEO' and v_team in ('', 'All') then 'team' else 'sales' end;
  if v_by = 'team' then
    select coalesce(jsonb_agg(public._p_agg(g.k, g.a, t) order by g.k), '[]'::jsonb) into bd from (select p.team k, array_agg(p order by p.seq) a from unnest(v_rows) p group by p.team) g;
  elsif v_by = 'sales' then
    select coalesce(jsonb_agg(public._p_agg(g.k, g.a, t) order by g.k), '[]'::jsonb) into bd from (select p.sales k, array_agg(p order by p.seq) a from unnest(v_rows) p group by p.sales) g;
  else bd := '[]'::jsonb; end if;
  return jsonb_build_object('scope', u.role, 'team', case when v_team = '' then 'All' else v_team end, 'by', v_by,
                            'kpi', kpi, 'stages', stages, 'months', months, 'breakdown', bd);
end $$;

create or replace function public.api_prospect_create(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; o public.profiles; r public.prospects; v_team text; v_sales text; d jsonb; v_seq bigint; v_id text; ack boolean;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  b := coalesce(b, '{}'::jsonb);
  perform public._p_lock();
  v_team := case when u.role = 'CEO' then coalesce(public._jstr(b, 'team'), '') else u.team end;
  v_sales := case when u.role = 'Member' then u.name else coalesce(public._jstr(b, 'sales'), '') end;
  o := public._owner_for(v_team, v_sales);
  if o.id is null or not exists (select 1 from public.teams t where t.name = v_team and t.active) then
    perform public._log(u.username, 'CREATE_PROSPECT', '-', 'DENIED', 'team=' || coalesce(v_team, '') || ' sales=' || coalesce(v_sales, ''));
    return public._deny(403, 'ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์');
  end if;
  r := public._p_parse(b);
  d := public._dup_check(u, public._jstr(b, 'company'), public._jstr(b, 'companyEn'), public._jstr(b, 'taxId'), null, v_team);
  if (d->>'block')::boolean then
    perform public._log(u.username, 'CREATE_PROSPECT', '-', 'DUP_BLOCKED', d->>'ids');
    return public._deny(409, 'บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว บันทึกไม่ได้', jsonb_build_object('dup', true, 'block', true, 'matches', d->'matches'));
  end if;
  ack := (d->>'count')::int > 0;
  if ack and coalesce(b->'confirmDup', 'false'::jsonb) <> 'true'::jsonb then
    perform public._log(u.username, 'CREATE_PROSPECT', '-', 'DUP_WARNED', d->>'ids');
    return public._deny(409, 'พบบริษัทนี้ในระบบแล้ว', jsonb_build_object('dup', true, 'matches', d->'matches'));
  end if;
  v_seq := nextval('public.prospect_seq');
  v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
  while exists (select 1 from public.prospects where id = v_id) loop
    v_seq := nextval('public.prospect_seq'); v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
  end loop;
  insert into public.prospects(id, seq, team, month, company, company_en, address_th, address_en, business_type, contact_th, contact_en, tel, mobile, tax_id,
      products, status, sales, owner_id, eff_date, members, est_premium, comm_pct, insurer_quot, probability, remark, insurer, updated_by, updated_at, next_action, next_date, reason)
    values (v_id, v_seq, v_team, r.month, r.company, r.company_en, r.address_th, r.address_en, r.business_type, r.contact_th, r.contact_en, r.tel, r.mobile, r.tax_id,
      r.products, r.status, v_sales, o.id, r.eff_date, r.members, r.est_premium, r.comm_pct, r.insurer_quot, r.probability, r.remark, r.insurer, u.name, now(), r.next_action, r.next_date, r.reason)
    returning * into r;
  insert into public.prospect_history(prospect_id, usr, text) values (r.id, u.name, 'สร้างรายการ (' || public._ptext(r.probability) || ')');
  if ack then insert into public.prospect_history(prospect_id, usr, text) values (r.id, u.name, d->>'hist'); end if;
  perform public._log(u.username, 'CREATE_PROSPECT', r.id, case when ack then 'OK_DUP_ACK' else 'OK' end,
                      case when ack then r.company || ' | ซ้ำกับ ' || (d->>'ids') else r.company end);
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
  v_team := case when u.role = 'CEO' and coalesce(public._jstr(b, 'team'), '') <> '' then b->>'team' else old.team end;
  v_sales := case when u.role = 'Member' or coalesce(public._jstr(b, 'sales'), '') = '' then old.sales else b->>'sales' end;
  v_owner := old.owner_id;
  if v_sales <> old.sales or v_team <> old.team then
    o := public._owner_for(v_team, v_sales);
    if o.id is null then perform public._fail('PT403', 'ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์'); end if;
    v_owner := o.id;
  end if;
  r := public._p_parse(b);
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
    hi := hi || ('ตั้งวันติดตาม ' || to_char(r.next_date, 'YYYY-MM-DD') || case when r.next_action <> '' then ' · ' || r.next_action else '' end);
  end if;
  if old.reason is distinct from r.reason and r.reason is not null then hi := hi || ('เหตุผล: ' || r.reason); end if;
  if ack then hi := hi || (d->>'hist'); ch := ch || ('dup-ack ' || (d->>'ack')); end if;
  update public.prospects set team = v_team, sales = v_sales, owner_id = v_owner, month = r.month, company = r.company, products = r.products, status = r.status,
      eff_date = r.eff_date, members = r.members, est_premium = r.est_premium, comm_pct = r.comm_pct, insurer_quot = r.insurer_quot, probability = r.probability,
      remark = r.remark, insurer = r.insurer, updated_by = u.name, updated_at = now(), next_action = r.next_action, next_date = r.next_date, reason = r.reason,
      company_en = r.company_en, address_th = r.address_th, address_en = r.address_en, business_type = r.business_type, contact_th = r.contact_th,
      contact_en = r.contact_en, tel = r.tel, mobile = r.mobile, tax_id = r.tax_id
    where id = p_id returning * into r;
  foreach h in array hi loop insert into public.prospect_history(prospect_id, usr, text) values (p_id, u.name, h); end loop;
  perform public._log(u.username, 'UPDATE_PROSPECT', p_id, 'OK', array_to_string(ch, '; '));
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
    return public._deny(403, 'สมาชิกลบรายการไม่ได้ ให้ติดต่อ Manager');
  end if;
  delete from public.prospects where id = p_id;   -- ประวัติของดีลถูกลบตาม (cascade) ส่วน audit log คงอยู่
  perform public._log(u.username, 'DELETE_PROSPECT', p_id, 'OK', p.company);
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Export CSV (เฉพาะ CEO/Manager) ----------
create or replace function public._csv_cell(v text) returns text language sql immutable as $$
  select '"' || replace(case when coalesce(v, '') <> '' and left(v, 1) = any (array['=', '+', '-', '@', E'\t', E'\r']) then '''' || v else coalesce(v, '') end, '"', '""') || '"'
$$;
create or replace function public.api_prospects_export(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; body text; n int;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if u.role = 'Member' then
    perform public._log(u.username, 'EXPORT', 'prospect', 'DENIED');
    return public._deny(403, 'สมาชิกไม่มีสิทธิ์ Export');
  end if;
  select count(*), coalesce(string_agg(
      (select string_agg(public._csv_cell(c), ',' order by o) from unnest(array[
        p.team, p.month, p.company, p.company_en, p.address_th, p.address_en, p.business_type, p.contact_th, p.contact_en, p.tel, p.mobile, p.tax_id,
        p.products, p.status, p.sales, coalesce(to_char(p.eff_date, 'YYYY-MM-DD'), ''), p.members::text, trim_scale(p.est_premium)::text, trim_scale(p.comm_pct)::text,
        trim_scale(p.est_premium * p.comm_pct)::text, array_to_string(p.insurer_quot, '/'),
        case when p.probability < 0 then 'Non-active' else trim_scale(p.probability)::text end, public._stage(p.probability), p.remark, p.next_action,
        coalesce(to_char(p.next_date, 'YYYY-MM-DD'), ''), p.reason, trim_scale(p.est_premium * public._effp(p.probability))::text,
        trim_scale(p.est_premium * p.comm_pct * public._effp(p.probability))::text, p.insurer]) with ordinality a(c, o)) || E'\r\n', '' order by p.seq), '')
    into n, body from public._p_filtered(u, coalesce(q, '{}'::jsonb)) p;
  perform public._log(u.username, 'EXPORT', 'prospect', 'OK', n || ' rows');
  return jsonb_build_object('filename', 'prospects.csv', 'csv', chr(65279)
    || 'Team,Month,Company (TH),Company (Eng),Address (TH),Address (Eng),Business Type,Contact Person (TH),Contact Person (Eng),Tel,Mobile,Tax ID,Products,Status,Sales,Eff. Date,Member,EST Premium,Comm. %,EST Comm.,Insurer - Quotations,% Probability,Stage,Remark / Action,Next Action,Next Date,Reason,FC Prem,FC Comm.,Insurer'
    || E'\r\n' || body);
end $$;


-- ===== 06_budget.sql =====
-- Sales Force on Supabase -- 06: Budget (เป้าทีม / เป้ารายบุคคล / ยอดจริง / ผลงาน) + ประวัติสมาชิกทีม
-- สเปก: reference/server.cs ส่วน "/api/bgt/*" และ MembersOf / MembersInPeriod / Reconcile
-- ทุกฟังก์ชัน api_bgt_* คืน jsonb รูปแบบเดียวกับ endpoint เดิม (camelCase)
-- การปัดเศษ: ระบบเดิมใช้ R2 = Math.Round(v, 2, MidpointRounding.AwayFromZero) ซึ่งตรงกับ round() ของ Postgres

-- ---------- ค่าคงที่ ----------
create or replace function public._bgt_products() returns text[] language sql immutable as $$ select array['Group EB', 'IL'] $$;
create or replace function public._bgt_biz() returns text[] language sql immutable as $$ select array['NB', 'RW'] $$;
create or replace function public._bgt_divisions() returns text[] language sql immutable as $$ select array['TS', 'AC'] $$;

-- ---------- ตาราง ----------
create sequence if not exists public.budget_target_seq;
create sequence if not exists public.budget_actual_seq;
create sequence if not exists public.budget_ind_seq;

-- เป้าทีม: 1 แถว = ปี × ทีม × Product × NB/RW มีเป้า Premium/Commission 12 เดือน
create table if not exists public.budget_targets (
  id          text primary key,
  year        int  not null check (year between 2024 and 2040),
  team        text not null references public.teams(name) on update cascade on delete restrict,
  product     text not null check (product in ('Group EB', 'IL')),
  biz         text not null check (biz in ('NB', 'RW')),
  prem        numeric[] not null check (cardinality(prem) = 12),
  comm        numeric[] not null check (cardinality(comm) = 12),
  updated_by  text,
  updated_at  timestamptz,
  created_at  timestamptz not null default now(),
  unique (year, team, product, biz)
);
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

-- ประวัติสมาชิก/Manager ของทีม (เดิม: hists) -- from_ym/to_ym = 'YYYY-MM' เทียบแบบตัวอักษร (collate "C")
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
    want := p_role = (case k when 'member' then 'Member' else 'Manager' end) and p_team is not null and not p_pending;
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
  select case when u.role = 'CEO' then public._bgt_teams() when u.team is null then '{}'::text[] else array[u.team] end
$$;
create or replace function public._bgt_can_manage(u public.profiles, p_team text) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select (u.role = 'CEO' or (u.role = 'Manager' and u.team = p_team)) and exists (select 1 from public.teams t where t.name = p_team and t.active)
$$;
create or replace function public._bgt_team_members(p_team text) returns setof public.profiles language sql stable security definer set search_path = public, pg_temp as $$
  select * from public.profiles where role = 'Member' and team = p_team and active order by username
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
  if p_not_member and u.role = 'Member' then
    perform public._log(u.username, 'BUDGET', p_path, 'DENIED(member)');
    return public._deny(403, 'สมาชิกไม่มีสิทธิ์ใช้งานส่วนนี้');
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
create or replace function public._bgt_sum_i(p_member uuid, p_year int, p_prem boolean, p_ms int[]) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select sum(case when p_prem then i.prem[k] else i.comm[k] end) from public.budget_ind_targets i cross join unnest(p_ms) k
                   where i.year = p_year and i.member_id = p_member), 0)
$$;

-- ---------- meta ----------
create or replace function public.api_bgt_meta() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int := public._bgt_default_year(); mgr boolean;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/meta', false); if g is not null then return g; end if;
  mgr := u.role <> 'Member';
  return jsonb_build_object(
    'role', u.role, 'team', u.team, 'year', y,
    'month', coalesce((select max(month) from public.budget_actuals where year = y), 1),
    'years', (select jsonb_agg(x order by x) from (select year x from public.budget_targets union select year from public.budget_actuals
                                                  union select unnest(array[y - 1, y, y + 1])) s where public._bgt_year_ok(x)),
    'divisions', to_jsonb(public._bgt_divisions()), 'products', to_jsonb(public._bgt_products()), 'bizTypes', to_jsonb(public._bgt_biz()),
    'teams', coalesce((select jsonb_agg(jsonb_build_object('team', v.t, 'division', tm.division, 'product', tm.product) order by v.o)
                       from unnest(public._bgt_view_teams(u)) with ordinality v(t, o) left join public.teams tm on tm.name = v.t), '[]'::jsonb),
    'manageTeams', coalesce((select jsonb_agg(v.t order by v.o) from unnest(public._bgt_teams()) with ordinality v(t, o) where public._bgt_can_manage(u, v.t)), '[]'::jsonb),
    'canTarget', mgr, 'canEntry', mgr, 'canRank', mgr,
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
declare v_team text := case when u.role = 'Manager' then u.team else coalesce(q->>'team', '') end;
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
  v_team := case when u.role = 'CEO' then coalesce(q->>'team', '') else coalesce(u.team, '') end;
  select * into tm from public.teams where name = v_team;
  if not found then perform public._fail('PT400', 'กรุณาเลือกทีม'); end if;
  return jsonb_build_object('year', y, 'month', mo, 'team', v_team, 'product', tm.product, 'canEdit', public._bgt_can_manage(u, v_team),
    'rows', coalesce((select jsonb_agg(public._bgt_act_row(m, y, mo, v_team) order by m.username)
                      from public._bgt_members_of(v_team, y, mo) m where u.role <> 'Member' or m.id = u.id), '[]'::jsonb));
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
  if u.role <> 'CEO' then perform public._fail('PT403', 'เฉพาะ CEO'); end if;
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

create or replace function public._bgt_exec_row(p_year int, p_label text, p_biz text, p_product text, p_prem boolean, p_grand numeric) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  with per as (
    select d.o, coalesce((select sum(public._arr_sum(case when p_prem then l.prem else l.comm end))
                          from public.budget_targets l join public.teams t on t.name = l.team
                          where l.year = p_year and t.division = d.dv and (p_biz = '' or l.biz = p_biz) and (p_product = '' or l.product = p_product)), 0) v
    from unnest(public._bgt_divisions()) with ordinality d(dv, o)),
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
  foreach p in array public._bgt_products() loop
    prods := prods || jsonb_build_array(public._bgt_exec_row(p_year, p || ' — Premium', '', p, true, gp), public._bgt_exec_row(p_year, p || ' — Commission', '', p, false, gc));
  end loop;
  return jsonb_build_object('divisions', to_jsonb(public._bgt_divisions()),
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
declare ms int[]; v_label text; is_member boolean := u.role = 'Member'; self uuid; vt text[]; ateams text[]; all12 int[] := array[1,2,3,4,5,6,7,8,9,10,11,12];
  monthly jsonb; split jsonb := '[]'::jsonb; teams jsonb := '[]'::jsonb; members jsonb := '[]'::jsonb; t text; bz text;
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
        'members', (select count(*) from public._bgt_members_in(t, p_year, ms) x where x.active),
        'budgetPrem', bp, 'actualPrem', ap, 'achPrem', public._ach(ap, bp), 'remainingPrem', greatest(bp - ap, 0),
        'budgetComm', bc, 'actualComm', ac, 'achComm', public._ach(ac, bc), 'status', public._bgt_status(public._ach(ap, bp), bp > 0, has),
        'hasData', has, 'lastUpdated', public._bgt_last_a(p_year, array[t], null, p_product, p_biz)));
    end loop;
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
    'scope', case when is_member then 'self' when u.role = 'CEO' then 'company' else 'team' end, 'months', to_jsonb(ms),
    'hasData', public._bgt_has_a(p_year, ateams, self, p_product, p_biz, ms),
    'prem', public._bgt_summ(self, vt, p_year, p_m, ms, p_product, p_biz, true), 'comm', public._bgt_summ(self, vt, p_year, p_m, ms, p_product, p_biz, false),
    'monthly', monthly, 'split', split, 'teams', teams, 'members', members,
    'topTeam', public._bgt_top(teams, 'team'), 'topMember', case when is_member then null else public._bgt_top(members, 'name') end,
    'lastUpdated', public._bgt_last_a(p_year, ateams, self, p_product, p_biz),
    'exec', case when u.role = 'CEO' then public._bgt_exec(p_year) end);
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
  if v_team <> '' and u.role <> 'CEO' and v_team is distinct from u.team then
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
-- Sales Force on Supabase -- 07: ย้ายลูกทีม (ตั้งล่วงหน้าได้) / เปลี่ยน Manager / โอนดีล / เรียงลำดับทีม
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
  if m.team is distinct from mv.from_team or m.role <> 'Member' then return 'ทีม/บทบาทปัจจุบันของผู้ใช้เปลี่ยนไปแล้ว'; end if;
  select count(*) into n_open from public.prospects where owner_id = m.id and public._tracked(probability);
  if n_open > 0 and mv.deal_mode = 'stay' then
    select * into dt from public.profiles x where x.id = mv.deal_to and x.active and not x.pending and x.role in ('Member', 'Manager')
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
      perform public._log('system', 'TEAM_MOVE_APPLY', public._uname_of(mv.user_id), 'OK', mv.from_team || '->' || mv.to_team || ' eff ' || mv.eff);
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
    'divisions', jsonb_build_array('TS', 'AC'), 'products', jsonb_build_array('Group EB', 'IL'),
    'month', public._cur_ym(),
    'teams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'division', t.division, 'product', t.product, 'active', t.active, 'order', t.ord,
        'manager', (select jsonb_build_object('id', m.username, 'name', m.name) from public.profiles m
                    where m.role = 'Manager' and m.team = t.name and not m.pending and m.active order by m.created_at, m.username limit 1),
        'members', coalesce((select jsonb_agg(jsonb_build_object('id', m.username, 'name', m.name, 'active', m.active, 'placeholder', m.placeholder, 'openDeals', public._open_deals(m.username)) order by m.username)
                              from public.profiles m where m.role = 'Member' and m.team = t.name and not m.pending), '[]'::jsonb),
        'refs', public._team_refs(t.name), 'canDelete', public._team_ref_total(t.name) = 0) order by t.ord, t.name) from public.teams t), '[]'::jsonb),
    'moves', coalesce((select jsonb_agg(public._move_view(x) order by x.id desc) from (select * from public.team_moves order by id desc limit 100) x), '[]'::jsonb),
    'history', coalesce((select jsonb_agg(jsonb_build_object('kind', h.kind, 'userId', p.username, 'userName', p.name, 'team', h.team, 'from', h.from_ym, 'to', h.to_ym)
                                          order by p.username, h.from_ym, h.id)
                         from public.member_history h join public.profiles p on p.id = h.user_id), '[]'::jsonb),
    'candidates', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'role', x.role, 'team', x.team) order by x.username)
                             from public.profiles x where x.role <> 'CEO' and not x.pending and x.active and x.team is not null), '[]'::jsonb));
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
  if m.role <> 'Member' or m.pending or not m.active or m.team is null then
    perform public._fail('PT400', 'ย้ายได้เฉพาะสมาชิก (Member) ที่เปิดใช้งานและมีทีมอยู่แล้ว — Manager ให้ใช้ "เปลี่ยน Manager"');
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
    perform public._fail('PT400', 'เดือนที่มีผลต้องหลังเดือนที่เริ่มอยู่ทีมปัจจุบัน (' || oh.from_ym || ')');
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
        and x.role in ('Member', 'Manager') and x.team = m.team and x.id <> m.id;
      if not found then perform public._fail('PT400', 'ต้องเลือกผู้รับโอนดีลที่อยู่ในทีมเดิมและยังใช้งานอยู่'); end if;
    end if;
  end if;
  fut := v_eff > (public._cur_ym() collate "C");
  summary := case when late > 0 then '[ยอดจริง ' || late || ' รายการตั้งแต่เดือนที่มีผลจะนับให้ทีมใหม่ · ก่อนหน้านั้นยังเป็นของ ' || m.team || '] ' else '' end
    || 'ย้าย ' || m.name || ' จาก ' || m.team || ' → ' || t.name || ' มีผล ' || v_eff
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
  perform public._log(u.username, 'TEAM_MOVE_CANCEL', public._uname_of(mv.user_id), 'OK', mv.from_team || '->' || mv.to_team || ' eff ' || mv.eff);
  return jsonb_build_object('ok', true);
end $$;

-- เปลี่ยน Manager ของทีม: มีผลได้ไม่เกินเดือนปัจจุบัน, Manager คนเดิมกลับเป็นสมาชิกของทีม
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
  if not found or nm.role = 'CEO' then perform public._fail('PT400', 'ผู้ใช้ที่เลือกไม่ถูกต้อง'); end if;
  v_eff := public._jstr(b, 'eff');
  if not public._valid_ym(v_eff) then perform public._fail('PT400', 'เดือนที่มีผลต้องอยู่ในรูปแบบ yyyy-MM'); end if;
  if v_eff > (public._cur_ym() collate "C") then perform public._fail('PT400', 'เปลี่ยน Manager มีผลได้ไม่เกินเดือนปัจจุบัน (ยังไม่รองรับตั้งล่วงหน้า)'); end if;
  v_reason := public._trim(public._jstr(b, 'reason'));
  if not public._reason_ok(v_reason) then perform public._fail('PT400', 'ต้องระบุเหตุผล (2–200 ตัวอักษร)'); end if;
  if exists (select 1 from public.team_moves where user_id = nm.id and status = 'pending') then
    perform public._fail('PT409', nm.name || ' มีการย้ายทีมล่วงหน้าที่ยังไม่มีผลอยู่ — ยกเลิกก่อน');
  end if;
  if nm.team is not null and nm.team <> t.name then
    perform public._fail('PT409', nm.name || ' อยู่ทีม ' || nm.team || ' — ย้ายเข้าทีมนี้ก่อน (ระบบรองรับ Manager ทีมเดียว)');
  end if;
  select * into om from public.profiles x where x.role = 'Manager' and x.team = t.name and not x.pending and x.id <> nm.id order by x.created_at, x.username limit 1;
  has_old := found;
  if nm.role = 'Manager' and not has_old then perform public._fail('PT400', nm.name || ' เป็น Manager ของทีมนี้อยู่แล้ว'); end if;
  select * into oh from public.member_history where kind = 'member' and user_id = nm.id and to_ym is null order by id limit 1;
  if found and v_eff <= (oh.from_ym collate "C") and oh.from_ym <> '2000-01' then
    perform public._fail('PT400', 'เดือนที่มีผลต้องหลังเดือนที่ ' || nm.name || ' เข้าทีม (' || oh.from_ym || ')');
  end if;
  select * into oh from public.member_history where kind = 'manager' and team = t.name and to_ym is null order by id limit 1;
  if found and v_eff <= (oh.from_ym collate "C") and oh.from_ym <> '2000-01' then
    perform public._fail('PT400', 'เดือนที่มีผลต้องหลังเดือนที่ Manager คนเดิมเริ่ม (' || oh.from_ym || ')');
  end if;
  -- ปรับประวัติก่อน (ด้วยเดือนที่มีผล) แล้วจึงแก้ profiles: trigger ประวัติจะไม่ทำอะไรเพิ่มเพราะประวัติตรงแล้ว
  if has_old then
    perform public._reconcile(om.id, 'Member', om.team, om.pending, v_eff);
    update public.profiles set role = 'Member' where id = om.id;
  end if;
  perform public._reconcile(nm.id, 'Manager', t.name, false, v_eff);
  update public.profiles set role = 'Manager', team = t.name,
    modules = case when 'budget' = any(modules) then modules else array_append(modules, 'budget') end
    where id = nm.id;
  perform public._log(u.username, 'TEAM_MANAGER', t.name, 'OK',
    'Manager ' || case when has_old then om.name else '(ไม่มี)' end || ' -> ' || nm.name || ' มีผล ' || v_eff
    || case when has_old then ' (' || om.name || ' เป็นสมาชิกทีม)' else '' end || '; เหตุผล: ' || v_reason);
  return jsonb_build_object('ok', true, 'manager', nm.name, 'previous', case when has_old then om.name end);
end $$;

-- โอนดีลที่ยังเปิดอยู่ทั้งหมดของผู้ใช้ให้ Member/Manager อีกคน (ดีลย้ายไปทีมของผู้รับ)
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
    and x.role in ('Member', 'Manager') and x.team is not null;
  if not found or tu.id = fr.id then perform public._fail('PT400', 'ผู้รับโอนไม่ถูกต้อง (ต้องเป็น Member/Manager ที่ใช้งานอยู่)'); end if;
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


-- ===== 90_seed_teams.sql =====
-- Sales Force on Supabase -- 90: ทีมเริ่มต้น (แก้ได้ในหน้า จัดการสิทธิ์ > ทีมและลูกทีม) -- รันซ้ำได้ ไม่ทับของเดิม
insert into public.teams(id, name, division, product, active, ord) values
  ('TM01', 'SM1',  'TS', 'Group EB', true, 0),
  ('TM02', 'SM2',  'TS', 'Group EB', true, 1),
  ('TM03', 'SM3',  'TS', 'Group EB', true, 2),
  ('TM04', 'SM5',  'TS', 'IL',       true, 3),
  ('TM05', 'PSM2', 'TS', 'Group EB', true, 4),
  ('TM06', 'PSM3', 'TS', 'IL',       true, 5),
  ('TM07', 'AE',   'AC', 'Group EB', true, 6)
on conflict (id) do nothing;


-- ===== 91_seed_insurers.sql =====
-- Sales Force on Supabase -- 91: รายชื่อบริษัทประกัน (ตรงกับ Insurers ใน server.cs) -- รันซ้ำได้ ไม่ทับของเดิม
insert into public.insurers(name, ord)
select x, o from unnest(array['MTL','GEN','TLI','AZAY','OCEAN','BLA','MSIG','SE LIFE','FALCON','TIP','STARR','PACIFIC CROSS','CHUBB',
  'TOKIO MARINE','DHIPAYA','GT','LMG','AIA','KT-AXA','RABBIT LIFE','ALLIANZ','SAHA LIFE','PHILLIP LIFE','THAI HEALTH','OTHER']) with ordinality a(x, o)
on conflict (name) do nothing;


-- ===== 99_lockdown.sql =====
-- Sales Force on Supabase -- 99: ล็อกสิทธิ์การเรียกฟังก์ชัน (รันเป็นไฟล์สุดท้าย และรันซ้ำทุกครั้งที่เพิ่ม/แก้ฟังก์ชัน)
-- กติกา: ฟังก์ชันที่ขึ้นต้น "api_" = ผู้ที่ล็อกอินแล้ว (authenticated) เรียกได้ ตรวจสิทธิ์จริงอยู่ในฟังก์ชัน
--        ฟังก์ชันที่ขึ้นต้น "_" = ตัวช่วยภายใน เรียกจากภายนอกไม่ได้
--        api_register_check = เปิดให้เรียกก่อนล็อกอินได้ (ใช้ตรวจข้อมูลก่อนสมัคร)
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and (p.proname like 'api\_%' or p.proname like '\_%')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname like 'api\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
    if f.proname = 'api_register_check' then execute format('grant execute on function %s to anon, authenticated', f.sig); end if;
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
