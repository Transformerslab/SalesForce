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
    -- บทบาทระดับสูง (Admin / CEO / Senior Manager) ตั้งได้เฉพาะ Admin
    'roles', case when u.role = 'Admin' then jsonb_build_array('Admin', 'CEO', 'Senior Manager', 'Manager', 'Member') else jsonb_build_array('Manager', 'Member') end,
    'isAdmin', u.role = 'Admin',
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
  if v_role is null or v_role <> all (array['Admin','CEO','Senior Manager','Manager','Member']) then perform public._fail('PT400', 'Role ไม่ถูกต้อง'); end if;
  v_active := coalesce((b->>'active')::boolean, false);
  -- เฉพาะ Admin: ตั้ง/แก้บัญชีระดับสูง (Admin, CEO, Senior Manager) และให้/ถอนสิทธิ์ admin (กันผู้มีสิทธิ์ admin คนอื่นยึดระบบ)
  if u.role <> 'Admin' and t.id <> u.id and (public._senior_role(v_role) or public._senior_role(t.role) or 'admin' = any(mods) or 'admin' = any(t.modules)) then
    perform public._log(u.username, 'ADMIN_USER', p_id, 'DENIED(admin-only)', 'role ' || t.role || '->' || v_role);
    return public._deny(403, 'เฉพาะ Admin เท่านั้นที่แต่งตั้ง Admin / CEO / Senior Manager แก้บัญชีระดับนี้ หรือให้สิทธิ์ admin ได้');
  end if;
  v_team := case when public._teamless(v_role) then null else nullif(b->>'team', '') end;
  if not public._teamless(v_role) and (v_team is null or v_team <> all (public._active_teams())) then perform public._fail('PT400', 'Team ไม่ถูกต้อง'); end if;
  if t.pending and not v_active then perform public._fail('PT400', 'บัญชีที่รออนุมัติ: ใช้ปุ่ม อนุมัติ หรือ ปฏิเสธ'); end if;
  if not t.pending and t.team is not null and not public._teamless(v_role) and v_team is distinct from t.team then
    perform public._fail('PT400', 'การย้ายทีมต้องทำในแท็บ "ทีมและลูกทีม" (ระบุเดือนที่มีผลและวิธีจัดการดีลที่ยังเปิดอยู่เพื่อเก็บประวัติ) — หน้านี้เปลี่ยนทีมของบัญชีที่ใช้งานแล้วไม่ได้');
  end if;
  if v_role = 'Manager' and exists (select 1 from public.profiles x where x.id <> t.id and x.role = 'Manager' and x.team = v_team and not x.pending and x.active) then
    perform public._fail('PT409', 'ทีมนี้มี Manager อยู่แล้ว (1 ทีมต่อ 1 Manager) — ใช้ "เปลี่ยน Manager" ในแท็บ ทีมและลูกทีม');
  end if;
  od := public._open_deals(t.username);
  -- บทบาทที่ไม่สังกัดทีมถือดีลไม่ได้ (ผู้รับผิดชอบดีลต้องเป็น Member/Manager ของทีม)
  if public._teamless(v_role) and not public._teamless(t.role) and od > 0 then
    perform public._log(u.username, 'ADMIN_USER', p_id, 'DENIED(open deals)', 'role ' || t.role || '->' || v_role || ': ดีลเปิด ' || od);
    return public._deny(409, 'เปลี่ยนเป็น ' || v_role || ' ไม่ได้: ยังมีดีลที่เปิดอยู่ ' || od || ' รายการ — โอนดีลให้คนอื่นก่อน (ปุ่ม "โอนดีลทั้งหมดให้…")');
  end if;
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
  -- ไม่ได้เป็น Senior Manager แล้ว -> ปลดออกจากทีมที่ดูแล
  if t.role = 'Senior Manager' and v_role <> 'Senior Manager' then update public.teams set sm_id = null where sm_id = t.id; end if;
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
  if u.role <> 'Admin' and (public._senior_role(t.role) or 'admin' = any(t.modules)) then
    perform public._log(u.username, 'ADMIN_RESET_PW', p_id, 'DENIED(admin-only)');
    return public._deny(403, 'รีเซ็ตรหัสผ่านบัญชี Admin / CEO / Senior Manager หรือผู้มีสิทธิ์ admin ได้เฉพาะ Admin');
  end if;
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
    'user', a.usr, 'action', a.action, 'target', a.target, 'result', a.result, 'detail', a.detail, 'before', a.before, 'after', a.after) order by a.at desc, a.id desc)
    from (select * from public.audit_log order by at desc, id desc limit 300) a), '[]'::jsonb);
end $$;
