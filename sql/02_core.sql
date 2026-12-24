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
