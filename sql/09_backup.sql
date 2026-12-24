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
