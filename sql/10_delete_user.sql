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
