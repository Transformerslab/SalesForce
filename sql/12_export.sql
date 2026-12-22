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
