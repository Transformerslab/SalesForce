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
-- รหัสข้อผิดพลาด (SQLSTATE) ที่หน้าเว็บแปลงเป็นสถานะ HTTP: P0400=400, P0401=401, P0403=403, P0404=404, P0405=403(ต้องเปลี่ยนรหัสผ่าน), P0409=409, P0429=429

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
  if auth.uid() is null then perform public._fail('P0401', 'กรุณาเข้าสู่ระบบ'); end if;
  select * into r from public.profiles where id = auth.uid();
  if not found then perform public._fail('P0401', 'กรุณาเข้าสู่ระบบ'); end if;
  if r.pending then perform public._fail('P0403', 'บัญชีของคุณรอผู้ดูแลระบบอนุมัติ — เมื่ออนุมัติแล้วจึงจะเข้าใช้งานได้'); end if;
  if not r.active then perform public._fail('P0403', 'บัญชีนี้ถูกปิดการใช้งาน'); end if;
  if r.must_change and not allow_must_change then perform public._fail('P0405', 'กรุณาเปลี่ยนรหัสผ่านก่อนใช้งาน'); end if;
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
    perform public._fail('P0400', 'ชื่อผู้ใช้ยาว 2–30 ตัวอักษร ตั้งเป็นภาษาไทยหรืออังกฤษก็ได้ แต่ห้ามมีเว้นวรรคหรืออักขระ / \ ? # % & '' " < >');
  end if;
end $$;

create or replace function public._check_display_name(p_name text, p_msg text default 'กรุณากรอกชื่อ-นามสกุลที่แสดง (2–80 ตัวอักษร)') returns void language plpgsql as $$
begin
  if p_name is null or char_length(p_name) < 2 or char_length(p_name) > 80 or p_name ~ '[[:cntrl:]<>]' then
    perform public._fail('P0400', p_msg);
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
  if pp is not null then perform public._fail('P0400', pp); end if;
  if (select count(*) from public.profiles where pending) >= 50 then
    perform public._fail('P0429', 'มีคำขอรออนุมัติมากเกินไป กรุณาติดต่อผู้ดูแลระบบ');
  end if;
  if exists (select 1 from public.profiles where username = un) then perform public._fail('P0409', 'ชื่อผู้ใช้นี้ถูกใช้แล้ว'); end if;
  if exists (select 1 from public.profiles where lower(name) = lower(nm)) then
    perform public._fail('P0409', 'ชื่อที่แสดงนี้ซ้ำกับผู้ใช้อื่น กรุณาเติมให้ต่างกัน (เช่น เพิ่มชื่อเล่น)');
  end if;
  return jsonb_build_object('email', public._email_for(un), 'username', un, 'name', nm);
end $$;

-- สร้างโปรไฟล์อัตโนมัติเมื่อมีคนสมัคร (สถานะ "รออนุมัติ" ไม่มีสิทธิ์ใดๆ) และตรวจซ้ำอีกชั้นฝั่งฐานข้อมูล
create or replace function public._on_auth_user_created() returns trigger language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare un text := lower(btrim(coalesce(new.raw_user_meta_data->>'username', ''))); nm text := btrim(coalesce(new.raw_user_meta_data->>'name', ''));
begin
  perform public._check_username(un);
  perform public._check_display_name(nm);
  if new.email is distinct from public._email_for(un) then perform public._fail('P0400', 'อีเมลภายในไม่ตรงกับชื่อผู้ใช้'); end if;
  if (select count(*) from public.profiles where pending) >= 50 then perform public._fail('P0429', 'มีคำขอรออนุมัติมากเกินไป'); end if;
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
  if fails >= 5 then perform public._fail('P0429', 'ลองผิดหลายครั้ง ถูกล็อกชั่วคราว 1 นาที'); end if;
  select encrypted_password into pw from auth.users where id = u.id;
  if pw is null or extensions.crypt(coalesce(p_current, ''), pw) <> pw then
    perform public._log(u.username, 'PASSWORD', u.username, 'FAILED');
    return public._deny(400, 'รหัสผ่านปัจจุบันไม่ถูกต้อง');
  end if;
  pp := public._pw_problem(p_new, u.username);
  if pp is not null then perform public._fail('P0400', pp); end if;
  if p_new = p_current then perform public._fail('P0400', 'รหัสผ่านใหม่ต้องต่างจากรหัสเดิม'); end if;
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
  if not found then perform public._fail('P0404', 'ไม่พบผู้ใช้'); end if;
  select coalesce(array_agg(distinct x), '{}') into mods from jsonb_array_elements_text(coalesce(b->'modules', '[]'::jsonb)) x;
  foreach m in array mods loop
    if m <> all (array['budget','prospect','admin']) then perform public._fail('P0400', 'โมดูลไม่ถูกต้อง'); end if;
  end loop;
  v_role := b->>'role';
  if v_role is null or v_role <> all (array['CEO','Manager','Member']) then perform public._fail('P0400', 'Role ไม่ถูกต้อง'); end if;
  v_active := coalesce((b->>'active')::boolean, false);
  v_team := case when v_role = 'CEO' then null else nullif(b->>'team', '') end;
  if v_role <> 'CEO' and (v_team is null or v_team <> all (public._active_teams())) then perform public._fail('P0400', 'Team ไม่ถูกต้อง'); end if;
  if t.pending and not v_active then perform public._fail('P0400', 'บัญชีที่รออนุมัติ: ใช้ปุ่ม อนุมัติ หรือ ปฏิเสธ'); end if;
  if not t.pending and t.team is not null and v_role <> 'CEO' and v_team is distinct from t.team then
    perform public._fail('P0400', 'การย้ายทีมต้องทำในแท็บ "ทีมและลูกทีม" (ระบุเดือนที่มีผลและวิธีจัดการดีลที่ยังเปิดอยู่เพื่อเก็บประวัติ) — หน้านี้เปลี่ยนทีมของบัญชีที่ใช้งานแล้วไม่ได้');
  end if;
  if v_role = 'Manager' and exists (select 1 from public.profiles x where x.id <> t.id and x.role = 'Manager' and x.team = v_team and not x.pending and x.active) then
    perform public._fail('P0409', 'ทีมนี้มี Manager อยู่แล้ว (1 ทีมต่อ 1 Manager) — ใช้ "เปลี่ยน Manager" ในแท็บ ทีมและลูกทีม');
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
    if exists (select 1 from public.profiles x where x.id <> t.id and lower(x.name) = lower(new_name)) then perform public._fail('P0409', 'ชื่อที่แสดงซ้ำกับผู้ใช้อื่น'); end if;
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
  if not found then perform public._fail('P0404', 'ไม่พบผู้ใช้'); end if;
  if not t.pending then perform public._fail('P0400', 'ปฏิเสธได้เฉพาะบัญชีที่รออนุมัติ (บัญชีที่ใช้งานแล้วให้ปิดการใช้งานแทน)'); end if;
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
  if not found then perform public._fail('P0404', 'ไม่พบผู้ใช้'); end if;
  if t.id = u.id then perform public._fail('P0400', 'รีเซ็ตรหัสผ่านตัวเองไม่ได้ — ใช้ เปลี่ยนรหัสผ่าน แทน'); end if;
  if t.pending then perform public._fail('P0400', 'บัญชีนี้ยังรออนุมัติ'); end if;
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
-- หมายเหตุ: การย้ายทีมล่วงหน้า / Manager / โอนดีล (แท็บ "ทีมและลูกทีม" ส่วนที่เหลือ) จะเพิ่มในระยะที่ 4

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
  if err is not null then perform public._fail('P0400', err); end if;
  v_name := btrim(b->>'name'); v_div := coalesce(b->>'division', 'TS'); v_prod := coalesce(b->>'product', 'Group EB');
  if v_div <> all (array['TS','AC']) or v_prod <> all (array['Group EB','IL']) then perform public._fail('P0400', 'Division/Product ไม่ถูกต้อง'); end if;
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
  if not found then perform public._fail('P0404', 'ไม่พบทีม'); end if;
  v_name := coalesce(nullif(btrim(coalesce(b->>'name', '')), ''), t.name);
  if v_name <> t.name then
    err := public._valid_team_name(v_name);
    if err is not null then perform public._fail('P0400', err); end if;
    if exists (select 1 from public.teams x where x.id <> t.id and upper(regexp_replace(x.name, '\s', '', 'g')) = upper(regexp_replace(v_name, '\s', '', 'g'))) then
      perform public._log(u.username, 'TEAM_RENAME', t.name, 'DENIED(duplicate)', v_name);
      return public._deny(409, 'ชื่อทีมซ้ำกับทีมอื่น (ไม่สนตัวพิมพ์และช่องว่าง)');
    end if;
  end if;
  v_div := coalesce(b->>'division', t.division); v_prod := coalesce(b->>'product', t.product);
  v_active := coalesce((b->>'active')::boolean, t.active);
  if v_div <> all (array['TS','AC']) or v_prod <> all (array['Group EB','IL']) then perform public._fail('P0400', 'Division/Product ไม่ถูกต้อง'); end if;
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
  if not found then perform public._fail('P0404', 'ไม่พบทีม'); end if;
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
      if cardinality(parts) <> 2 or not has_item then perform public._fail('P0400', 'ไม่รู้จักหัวข้อ: ' || kv.key); end if;
      t := btrim(coalesce(kv.value, ''));
      if t = '' then continue; end if;
      if char_length(t) > 24 or t ~ '[[:cntrl:]<>]' then perform public._fail('P0400', 'ชื่อหัวข้อต้องยาว 1–24 ตัวอักษร และห้ามมี < >'); end if;
      new_labels := new_labels || jsonb_build_object(kv.key, t);
    end loop;
  end if;
  for g in select * from jsonb_array_elements(public._ui_defs()) loop
    select array_agg(lower(coalesce(new_labels->>((g->>'group') || '.' || (i->>0)), i->>1))) into names from jsonb_array_elements(g->'items') i;
    if (select count(distinct x) from unnest(names) x) <> cardinality(names) then
      perform public._fail('P0400', 'ชื่อหัวข้อซ้ำกันในกลุ่ม "' || (g->>'title') || '"');
    end if;
  end loop;
  if jsonb_typeof(b->'order') = 'object' then
    for kv in select key, value from jsonb_each(b->'order') loop
      select d into g from jsonb_array_elements(public._ui_defs()) d where d->>'group' = kv.key;
      if g is null then perform public._fail('P0400', 'ไม่รู้จักกลุ่ม: ' || kv.key); end if;
      ord_arr := array(select jsonb_array_elements_text(kv.value));
      keys := array(select e->>0 from jsonb_array_elements(g->'items') e);
      if cardinality(ord_arr) <> cardinality(keys) or (select count(distinct x) from unnest(ord_arr) x) <> cardinality(ord_arr) or not (ord_arr <@ keys) then
        perform public._fail('P0400', 'ลำดับของ "' || (g->>'title') || '" ไม่ครบ/ไม่ถูกต้อง');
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
revoke all on public.teams, public.profiles, public.ui_config, public.audit_log from anon, authenticated;
