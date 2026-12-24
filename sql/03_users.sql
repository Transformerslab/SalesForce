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
