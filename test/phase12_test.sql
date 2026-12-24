-- ทดสอบระยะที่ 12 (ลืมรหัสผ่าน -> คำขอถึงผู้ดูแล) -- รันต่อจาก phase1-11
create or replace function t.rq(un text) returns boolean language sql security definer as $$ select reset_requested_at is not null from public.profiles where username = un $$;
create or replace function t.rq_n() returns int language sql security definer as $$ select count(*)::int from public.audit_log where action = 'RESET_REQUEST' $$;
create or replace function t.rq_list() returns text[] language sql as $$ select coalesce(array_agg(e->>'id' order by e->>'id'), '{}') from jsonb_array_elements(public.api_admin_users()->'users') e where e->>'resetRequestedAt' is not null $$;
do $$
declare r jsonb; n int; h text; un text;
begin
  reset role;
  perform t.user2('p12admin', 'P12 Admin', 'Admin', null, '{budget,prospect,admin}');
  perform t.user2('p12admin2', 'P12 Admin2', 'Admin', null, '{budget,prospect,admin}');
  insert into public.teams(id, name, division, product, active, ord) values ('T12', 'T12A', 'TS', 'Group EB', true, 120) on conflict (id) do nothing;
  perform t.user2('p12vp', 'P12 VP', 'VP', null, '{budget,prospect}');
  perform t.user2('p12m', 'P12 M', 'M', 'T12A', '{budget,prospect,admin}');
  perform t.user2('p12s', 'P12 S', 'Sale Rep.', 'T12A', '{budget,prospect}');
  perform t.user2('p12s2', 'P12 S2', 'Sale Rep.', 'T12A', '{budget,prospect}');
  perform t.user2('p12off', 'P12 Off', 'Sale Rep.', 'T12A', '{prospect}');
  perform t.user2('p12pend', 'P12 Pend', 'Sale Rep.', 'T12A', '{prospect}');
  reset role;
  update public.profiles set active = false where username = 'p12off';
  update public.profiles set active = false, pending = true where username = 'p12pend';
  update public.profiles set reset_requested_at = null;
  select encrypted_password into h from auth.users where email = public._email_for('p12s');

  -- ===== ส่งคำขอก่อนล็อกอิน =====
  perform t.as_user(null);
  n := t.rq_n();
  perform t.fails($q$select public.api_forgot_password('  ')$q$, 'PT400', 'ไม่กรอกชื่อผู้ใช้');
  perform t.fails($q$select public.api_forgot_password(null)$q$, 'PT400', 'ไม่ส่งชื่อผู้ใช้');
  r := public.api_forgot_password(' P12S ');
  perform t.ok(r = '{"ok":true}' and t.rq('p12s'), 'ขอรีเซ็ตได้โดยไม่ต้องล็อกอิน (ไม่สนตัวพิมพ์/ช่องว่าง)');
  foreach un in array array['no-such-user-12', 'p12off', 'p12pend', 'p12s'] loop
    perform t.ok(public.api_forgot_password(un) = r, un || ': คำตอบเหมือนกันทุกกรณี (ไม่บอกว่ามีบัญชีหรือไม่)');
  end loop;
  perform t.ok(not t.rq('p12off') and not t.rq('p12pend'), 'บัญชีที่ปิดหรือรออนุมัติไม่เกิดคำขอ');
  perform t.ok(t.rq_n() = n + 1, 'กดซ้ำไม่เพิ่มคำขอและไม่เพิ่ม Audit log');
  perform t.ok(t.q($q$select (encrypted_password = $q$ || quote_literal(h) || $q$)::text from auth.users where email = public._email_for('p12s')$q$) = 'true' and t.q($q$select must_change::text from public.profiles where username = 'p12s'$q$) = 'false', 'การขอไม่เปลี่ยนรหัสผ่านเดิม');
  perform t.fails($q$select public.api_admin_reset_dismiss('p12s')$q$, '42501', 'ยังไม่ล็อกอิน: ปิดคำขอไม่ได้');
  perform t.fails($q$select public.api_admin_reset_password('p12s')$q$, '42501', 'ยังไม่ล็อกอิน: รีเซ็ตไม่ได้');
  perform t.fails($q$select public._can_reset(null, null)$q$, '42501', 'ยังไม่ล็อกอิน: เรียกตัวช่วยภายในไม่ได้');
  perform public.api_forgot_password('p12vp'); perform public.api_forgot_password('p12m'); perform public.api_forgot_password('p12admin2');

  -- ===== ใครเห็นคำขอ =====
  perform t.as_user('p12admin');
  perform t.ok(t.rq_list() = array['p12admin2', 'p12m', 'p12s', 'p12vp'] and (public.api_me()->>'resetReqs')::int = 4, 'Admin เห็นคำขอทุกบัญชีและตัวเลขแจ้งเตือนตรงกัน');
  perform t.as_user('p12m');
  perform t.ok(t.rq_list() = array['p12s'] and (public.api_me()->>'resetReqs')::int = 1, 'M ที่มีสิทธิ์ admin เห็นเฉพาะบัญชีที่ตัวเองรีเซ็ตได้');
  perform t.denied($q$select public.api_admin_reset_dismiss('p12vp')$q$, 403, 'M: ปิดคำขอของ VP ไม่ได้');
  perform t.denied($q$select public.api_admin_reset_password('p12vp')$q$, 403, 'M: รีเซ็ตรหัสของ VP ไม่ได้');
  perform t.as_user('p12s2');
  perform t.ok((public.api_me()->>'resetReqs')::int = 0, 'Sale Rep.: ไม่เห็นตัวเลขคำขอ');
  perform t.denied($q$select public.api_admin_reset_dismiss('p12s')$q$, 403, 'Sale Rep.: ปิดคำขอไม่ได้');

  -- ===== จัดการคำขอ =====
  perform t.as_user('p12admin');
  perform t.fails($q$select public.api_admin_reset_dismiss('no-such-user-12')$q$, 'PT404', 'ปิดคำขอ: ไม่พบผู้ใช้');
  perform public.api_admin_reset_dismiss('p12vp');
  perform t.ok(not t.rq('p12vp') and t.q($q$select must_change::text from public.profiles where username = 'p12vp'$q$) = 'false', 'ปิดคำขอ: รหัสเดิมยังใช้ได้');
  perform t.ok(t.audit_last('RESET_DISMISS') like 'p12vp | OK%', 'ปิดคำขอ: มี Audit log');
  perform t.fails($q$select public.api_admin_reset_dismiss('p12vp')$q$, 'PT409', 'ปิดคำขอซ้ำ: แจ้งว่าจัดการไปแล้ว');
  r := public.api_admin_reset_password('p12s');
  perform t.ok(not t.rq('p12s') and length(r->>'tempPassword') = 14, 'รีเซ็ตแล้วคำขอหายไปและได้รหัสชั่วคราว');
  -- รหัสชั่วคราวหาย -> ขอใหม่ได้
  perform t.as_user(null); perform public.api_forgot_password('p12s');
  perform t.ok(t.rq('p12s'), 'ยังไม่ได้ตั้งรหัสใหม่ก็ขอซ้ำได้');
  perform t.as_user('p12s');
  perform public.api_change_password(r->>'tempPassword', 'MyNewPass#12');
  perform t.ok(not t.rq('p12s') and not (public.api_me()->>'mustChange')::boolean, 'ตั้งรหัสใหม่เองแล้วคำขอที่ค้างหายไป');
  perform t.ok(t.q($q$select (encrypted_password = extensions.crypt('MyNewPass#12', encrypted_password))::text from auth.users where email = public._email_for('p12s')$q$) = 'true', 'รหัสใหม่ใช้ได้');
  perform t.as_user('p12m'); perform public.api_login_ok();
  perform t.ok(not t.rq('p12m'), 'นึกรหัสออกและเข้าระบบได้: คำขอหายไปเอง');
  reset role;
  perform t.ok((select array_agg(p.proname::text order by p.proname) from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'public' and has_function_privilege('anon', p.oid, 'execute') and p.proname ~ '^(api)?_') = array['api_forgot_password', 'api_register_check'], 'ก่อนล็อกอินเรียกได้แค่ 2 ฟังก์ชัน');
end $$;
