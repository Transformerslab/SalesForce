-- ทดสอบระยะที่ 1 บน Postgres ในเครื่อง (ใช้คู่กับ 00_stub_supabase.sql) -- ผลลัพธ์ดูที่ข้อความ PASS / FAIL
create schema if not exists t;
grant usage on schema t to public;
create or replace function t.as_user(un text) returns void language plpgsql as $$
declare uid uuid;
begin
  reset role;
  if un is null then perform set_config('request.jwt.claims', '', true); set local role anon; return; end if;
  select id into uid from public.profiles where username = un;
  if uid is null then raise exception 'test user % missing', un; end if;
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
  set local role authenticated;
end $$;
create or replace function t.ok(cond boolean, msg text) returns void language plpgsql as $$
begin
  if cond then raise notice 'PASS: %', msg; else raise notice 'FAIL: %', msg; end if;
end $$;
-- ต้องล้มเหลวด้วย SQLSTATE ที่คาดไว้
create or replace function t.fails(q text, code text, msg text) returns void language plpgsql as $$
begin
  execute q;
  raise notice 'FAIL: % (ไม่มี error)', msg;
exception when others then
  if sqlstate = code then raise notice 'PASS: % [%]', msg, sqlstate; else raise notice 'FAIL: % (ได้ % : %)', msg, sqlstate, sqlerrm; end if;
end $$;


-- อ่าน/เขียนตารางด้วยสิทธิ์เจ้าของ (ใช้เฉพาะตรวจผลในชุดทดสอบ ขณะที่ session อยู่ในบทบาท authenticated)
create or replace function t.q(q text) returns text language plpgsql security definer as $$
declare r text;
begin execute q into r; return r; end $$;
create or replace function t.x(q text) returns void language plpgsql security definer as $$
begin execute q; end $$;
-- ต้องคืน {"_error": {"status": N}} (การปฏิเสธที่บันทึก audit ได้)
create or replace function t.denied(q text, status int, msg text) returns void language plpgsql as $$
declare r jsonb;
begin
  execute q into r;
  if r is not null and (r->'_error'->>'status')::int = status then raise notice 'PASS: % [deny %]', msg, status;
  else raise notice 'FAIL: % (ได้ %)', msg, left(coalesce(r::text, 'null'), 120); end if;
exception when others then raise notice 'FAIL: % (เกิด exception % : %)', msg, sqlstate, sqlerrm;
end $$;
-- สมัครสมาชิกจำลอง: ตรวจก่อนแล้วสร้างผู้ใช้ใน auth.users (เหมือนที่ Supabase signUp ทำ)
create or replace function t.signup(un text, nm text, pw text) returns void language plpgsql as $$
declare chk jsonb;
begin
  reset role;
  set local role anon;
  chk := public.api_register_check(un, nm, pw);
  reset role;
  insert into auth.users(email, encrypted_password, raw_user_meta_data)
  values (chk->>'email', extensions.crypt(pw, extensions.gen_salt('bf')), jsonb_build_object('username', chk->>'username', 'name', chk->>'name'));
end $$;

do $$
declare r jsonb; n int;
begin
  -- ===== 1) สมัครสมาชิก =====
  perform t.fails($q$select t.signup('a', 'ชื่อ ทดสอบ', 'Passw0rd!x')$q$, 'PT400', 'ชื่อผู้ใช้สั้นเกินไปถูกปฏิเสธ');
  perform t.fails($q$select t.signup('bad name', 'ชื่อ ทดสอบ', 'Passw0rd!x')$q$, 'PT400', 'ชื่อผู้ใช้มีเว้นวรรคถูกปฏิเสธ');
  perform t.fails($q$select t.signup('ceo', 'CEO Test', 'short')$q$, 'PT400', 'รหัสผ่านสั้นเกินไปถูกปฏิเสธ');
  perform t.fails($q$select t.signup('ceo', 'CEO Test', 'Demo@2027')$q$, 'PT400', 'รหัสผ่านตัวอย่างถูกปฏิเสธ');
  perform t.signup('ceo', 'CEO Test', 'Passw0rd!x');
  perform t.signup('สมชาย', 'สมชาย ใจดี', 'Passw0rd!x');           -- ชื่อผู้ใช้ภาษาไทย
  perform t.signup('mgr1', 'Manager One', 'Passw0rd!x');
  perform t.signup('mem1', 'Member One', 'Passw0rd!x');
  perform t.signup('mem2', 'Member Two', 'Passw0rd!x');
  perform t.fails($q$select t.signup('CEO', 'Other Name', 'Passw0rd!x')$q$, 'PT409', 'ชื่อผู้ใช้ซ้ำ (ไม่สนตัวพิมพ์) ถูกปฏิเสธ');
  perform t.fails($q$select t.signup('x2', 'member one', 'Passw0rd!x')$q$, 'PT409', 'ชื่อที่แสดงซ้ำถูกปฏิเสธ');
  select count(*) into n from public.profiles where pending;
  perform t.ok(n = 5, 'ผู้สมัครทั้ง 5 คนอยู่สถานะรออนุมัติ (' || n || ')');
  -- ทริกเกอร์กันอีเมลไม่ตรงกับชื่อผู้ใช้ (เรียก API สมัครตรงโดยไม่ผ่านการตรวจ)
  perform t.fails($q$insert into auth.users(email, raw_user_meta_data) values ('hacker@x.com', '{"username":"hacker","name":"Hacker"}')$q$, 'PT400', 'สมัครตรงด้วยอีเมลที่ไม่ตรงรูปแบบถูกปฏิเสธ');
  perform t.fails($q$insert into auth.users(email, raw_user_meta_data) values ('x@x.com', '{}')$q$, 'PT400', 'สมัครตรงโดยไม่มีชื่อผู้ใช้ถูกปฏิเสธ');

  -- ===== 2) ผู้ที่ยังรออนุมัติ / ยังไม่ล็อกอิน ทำอะไรไม่ได้ =====
  perform t.as_user('mem1');
  perform t.fails('select public.api_me()', 'PT403', 'ผู้สมัครที่รออนุมัติเรียก api_me ไม่ได้');
  perform t.fails('select public.api_admin_users()', 'PT403', 'ผู้สมัครที่รออนุมัติเรียกหน้าแอดมินไม่ได้');
  perform t.as_user(null);
  perform t.fails('select public.api_me()', '42501', 'ผู้ที่ไม่ได้ล็อกอิน (anon) เรียก api_me ไม่ได้');
  perform t.fails('select public.api_admin_users()', '42501', 'anon เรียก api_admin_users ไม่ได้');
  perform t.fails('select * from public.profiles', '42501', 'anon อ่านตาราง profiles ตรงๆ ไม่ได้');
  perform t.fails('select public._me()', '42501', 'anon เรียกฟังก์ชันภายใน _me ไม่ได้');
  perform t.as_user('mem1');
  perform t.fails('select * from public.profiles', '42501', 'authenticated อ่านตาราง profiles ตรงๆ ไม่ได้');
  perform t.fails('select * from public.audit_log', '42501', 'authenticated อ่าน audit_log ตรงๆ ไม่ได้');
  perform t.fails($q$update public.profiles set role='VP', active=true, pending=false where username='mem1'$q$, '42501', 'ผู้ใช้แก้สิทธิ์ตัวเองผ่านตารางตรงๆ ไม่ได้');
  perform t.fails($q$insert into public.teams(id,name) values ('X','X')$q$, '42501', 'authenticated เพิ่มทีมผ่านตารางตรงๆ ไม่ได้');
  reset role;

  -- ===== 3) แต่งตั้ง CEO คนแรกด้วย SQL (ขั้นตอนของเจ้าของโปรเจกต์) =====
  update public.profiles set role = 'VP', modules = '{budget,prospect,admin}', active = true, pending = false where username = 'ceo';
  perform t.as_user('ceo');
  r := public.api_me();
  perform t.ok(r->>'id' = 'ceo' and r->>'role' = 'VP' and (r->>'pending')::int = 4, 'CEO ล็อกอินได้ เห็นจำนวนคำขอรออนุมัติ = 4');
  r := public.api_admin_users();
  perform t.ok(jsonb_array_length(r->'users') = 5, 'CEO เห็นผู้ใช้ทั้ง 5 คน');
  perform t.ok(r->'users'->0->>'pending' = 'true', 'รายชื่อเรียงผู้รออนุมัติขึ้นก่อน');

  -- ===== 4) อนุมัติผู้ใช้ =====
  perform t.fails($q$select public.api_admin_update_user('mgr1', '{"role":"M","type":"Sale","team":"ไม่มีทีมนี้","active":true,"modules":["budget","prospect"]}')$q$, 'PT400', 'อนุมัติด้วยทีมที่ไม่มีอยู่ถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_update_user('mgr1', '{"role":"M","type":"Sale","team":"SM1","active":false,"modules":["budget"]}')$q$, 'PT400', 'อนุมัติแต่ตั้งเป็นปิดใช้งานถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_update_user('mgr1', '{"role":"Boss","team":"SM1","active":true,"modules":[]}')$q$, 'PT400', 'Role ที่ไม่มีอยู่ถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_update_user('mgr1', '{"role":"M","type":"Sale","team":"SM1","active":true,"modules":["hack"]}')$q$, 'PT400', 'โมดูลที่ไม่มีอยู่ถูกปฏิเสธ');
  r := public.api_admin_update_user('mgr1', '{"role":"M","type":"Sale","team":"SM1","active":true,"modules":["budget","prospect"]}');
  perform t.ok(r->>'pending' = 'false' and r->>'active' = 'true' and r->>'team' = 'SM1', 'อนุมัติ mgr1 เป็น Manager ทีม SM1');
  perform t.fails($q$select public.api_admin_update_user('mem2', '{"role":"M","type":"Sale","team":"SM1","active":true,"modules":["prospect"]}')$q$, 'PT409', 'ทีมเดียวมี Manager ที่สองไม่ได้');
  perform public.api_admin_update_user('mem1', '{"role":"Sale Rep.","type":"Sale","team":"SM1","active":true,"modules":["budget","prospect"]}');
  perform public.api_admin_update_user('mem2', '{"role":"Sale Rep.","type":"Sale","team":"SM2","active":true,"modules":["budget","prospect"]}');
  perform public.api_admin_update_user('สมชาย', '{"role":"Sale Rep.","type":"Sale","team":"SM2","active":true,"modules":["prospect"],"name":"สมชาย ใจดี (ชาย)"}');
  perform t.ok((select (u->>'name') from jsonb_array_elements(public.api_admin_users()->'users') u where u->>'id' = 'สมชาย') = 'สมชาย ใจดี (ชาย)', 'แก้ชื่อที่แสดงตอนอนุมัติได้ (ชื่อผู้ใช้ภาษาไทยใช้ได้)');
  perform t.fails($q$select public.api_admin_update_user('mem2', '{"role":"Sale Rep.","type":"Sale","team":"SM3","active":true,"modules":["prospect"]}')$q$, 'PT400', 'เปลี่ยนทีมบัญชีที่ใช้งานแล้วผ่านหน้านี้ไม่ได้');
  perform t.fails($q$select public.api_admin_update_user('mem2', '{"role":"Sale Rep.","type":"Sale","team":"SM2","active":true,"modules":["prospect"],"name":"member one"}')$q$, 'PT409', 'ชื่อที่แสดงซ้ำผู้อื่นถูกปฏิเสธ');
  perform t.denied($q$select public.api_admin_update_user('ceo', '{"role":"VP","active":true,"modules":["budget","prospect"]}')$q$, 403, 'CEO ถอดสิทธิ์ admin ของตัวเองไม่ได้');
  perform t.denied($q$select public.api_admin_update_user('ceo', '{"role":"VP","active":false,"modules":["budget","prospect","admin"]}')$q$, 403, 'CEO ปิดบัญชีตัวเองไม่ได้');
  perform t.fails($q$select public.api_admin_update_user('nobody', '{"role":"VP","active":true,"modules":[]}')$q$, 'PT404', 'ผู้ใช้ที่ไม่มีอยู่ -> 404');

  -- ===== 5) สิทธิ์ตามบทบาท =====
  perform t.as_user('mem1');
  r := public.api_me();
  perform t.ok(r->>'role' = 'Sale Rep.' and r->>'team' = 'SM1' and (r->>'pending')::int = 0, 'Member เข้าระบบได้ ไม่เห็นจำนวนคำขอ');
  perform t.denied('select public.api_admin_users()', 403, 'Member เรียกหน้าแอดมินไม่ได้');
  perform t.denied($q$select public.api_admin_update_user('mem1', '{"role":"VP","active":true,"modules":["admin"]}')$q$, 403, 'Member ยกระดับสิทธิ์ตัวเองไม่ได้');
  perform t.denied('select public.api_admin_audit()', 403, 'Member อ่าน audit ไม่ได้');
  perform t.denied($q$select public.api_admin_create_team('{"name":"HACK"}')$q$, 403, 'Member สร้างทีมไม่ได้');
  perform t.as_user('mgr1');
  perform t.denied('select public.api_admin_users()', 403, 'Manager (ไม่มีสิทธิ์ admin) เรียกหน้าแอดมินไม่ได้');
  perform t.ok(jsonb_array_length(public.api_ui_config()->'groups') = 3, 'ผู้ใช้ที่ล็อกอินอ่านค่าชื่อเมนูได้');

  -- ===== 6) ทีม =====
  perform t.as_user('ceo');
  perform t.denied($q$select public.api_admin_create_team('{"name":"sm 1"}')$q$, 409, 'ชื่อทีมซ้ำ (ไม่สนช่องว่าง/ตัวพิมพ์) ถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_create_team('{"name":"A<b>"}')$q$, 'PT400', 'ชื่อทีมมีอักขระต้องห้ามถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_create_team('{"name":"NEW","division":"XX"}')$q$, 'PT400', 'Division ไม่ถูกต้องถูกปฏิเสธ');
  r := public.api_admin_create_team('{"name":"NEWTEAM","division":"AC","product":"IL"}');
  perform t.ok(r->>'name' = 'NEWTEAM', 'สร้างทีมใหม่ได้');
  perform public.api_admin_delete_team(r->>'id');
  perform t.ok(t.q($q$select count(*) from public.teams where name = 'NEWTEAM'$q$) = '0', 'ลบทีมที่ไม่มีข้อมูลอ้างอิงได้');
  perform t.denied($q$select public.api_admin_delete_team('TM01')$q$, 409, 'ลบทีมที่มีสมาชิกไม่ได้');
  perform t.denied($q$select public.api_admin_update_team('TM01', '{"active":false}')$q$, 409, 'ปิดทีมที่ยังมีสมาชิกไม่ได้');
  perform public.api_admin_update_team('TM02', '{"name":"SM2X"}');
  perform t.ok(t.q($q$select team from public.profiles where username = 'mem2'$q$) = 'SM2X', 'เปลี่ยนชื่อทีมแล้วสมาชิกเปลี่ยนตามอัตโนมัติ');
  perform public.api_admin_update_team('TM02', '{"name":"SM2"}');
  perform t.ok(jsonb_array_length(public.api_admin_teams()->'teams') = 7, 'รายการทีมครบ 7 ทีม');

  -- ===== 7) ตั้งค่าชื่อเมนู/ลำดับ =====
  perform t.fails($q$select public.api_admin_set_ui_config('{"labels":{"nav.budget":"X","nav.prospect":"x"}}')$q$, 'PT400', 'ชื่อหัวข้อซ้ำกันในกลุ่มถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_set_ui_config('{"labels":{"nav.nope":"X"}}')$q$, 'PT400', 'คีย์ที่ไม่รู้จักถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_set_ui_config('{"labels":{"nav.budget":"<b>"}}')$q$, 'PT400', 'ชื่อมี < > ถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_set_ui_config('{"order":{"nav":["budget"]}}')$q$, 'PT400', 'ลำดับไม่ครบถูกปฏิเสธ');
  r := public.api_admin_set_ui_config('{"labels":{"nav.budget":"งบประมาณ"},"order":{"nav":["prospect","budget"]}}');
  perform t.ok(r->'groups'->0->'items'->0->>'key' = 'prospect' and r->'groups'->0->'items'->1->>'label' = 'งบประมาณ', 'ตั้งชื่อและลำดับเมนูได้');
  perform t.as_user('mem1');
  perform t.ok(public.api_ui_config()->'groups'->0->'items'->1->>'label' = 'งบประมาณ', 'ผู้ใช้ทั่วไปเห็นชื่อเมนูที่แอดมินตั้ง');
  perform t.as_user('ceo');
  perform public.api_admin_set_ui_config('{"labels":{}}');
  perform t.ok(public.api_ui_config()->'groups'->0->'items'->1->>'label' = 'Budget', 'ล้างชื่อกลับค่าเริ่มต้นได้');

  -- ===== 8) รีเซ็ตรหัสผ่าน / เปลี่ยนรหัสผ่าน =====
  perform t.fails($q$select public.api_admin_reset_password('ceo')$q$, 'PT400', 'รีเซ็ตรหัสผ่านตัวเองไม่ได้');
  r := public.api_admin_reset_password('mem1');
  perform t.ok(length(r->>'tempPassword') = 14, 'ออกรหัสชั่วคราว 14 ตัวอักษร');
  perform set_config('t.temp', r->>'tempPassword', true);
  perform t.ok(t.q($q$select must_change from public.profiles where username = 'mem1'$q$) = 'true', 'ผู้ใช้ที่ถูกรีเซ็ตต้องเปลี่ยนรหัสผ่าน');
  perform t.ok(t.q(format($q$select encrypted_password = extensions.crypt(%L, encrypted_password) from auth.users where email = public._email_for('mem1')$q$, current_setting('t.temp'))) = 'true', 'รหัสชั่วคราวใช้ยืนยันตัวตนได้ (hash ถูกต้อง)');
  perform t.as_user('mem1');
  perform t.fails('select public.api_ui_config()', 'PT405', 'ผู้ใช้ที่ต้องเปลี่ยนรหัสผ่านใช้ส่วนอื่นไม่ได้');
  perform t.ok((public.api_me()->>'mustChange')::boolean, 'api_me ยังเรียกได้และบอกว่าต้องเปลี่ยนรหัสผ่าน');
  perform t.denied($q$select public.api_change_password('wrong-password', 'NewPassw0rd!')$q$, 400, 'รหัสปัจจุบันผิดถูกปฏิเสธ');
  perform t.fails(format('select public.api_change_password(%L, %L)', current_setting('t.temp'), 'short'), 'PT400', 'รหัสใหม่สั้นเกินไปถูกปฏิเสธ');
  perform t.fails(format('select public.api_change_password(%L, %L)', current_setting('t.temp'), current_setting('t.temp')), 'PT400', 'รหัสใหม่เหมือนรหัสเดิมถูกปฏิเสธ');
  perform t.fails(format('select public.api_change_password(%L, %L)', current_setting('t.temp'), 'Demo@2027'), 'PT400', 'รหัสตัวอย่างถูกปฏิเสธ');
  perform t.fails(format('select public.api_change_password(%L, %L)', current_setting('t.temp'), 'MEM1'), 'PT400', 'รหัสผ่านเหมือนชื่อผู้ใช้ถูกปฏิเสธ');
  perform public.api_change_password(current_setting('t.temp'), 'NewPassw0rd!');
  perform t.ok(not (public.api_me()->>'mustChange')::boolean, 'เปลี่ยนรหัสผ่านสำเร็จ ปลดสถานะบังคับเปลี่ยน');
  perform t.ok((select ui->'groups' is not null from (select public.api_ui_config() ui) q), 'หลังเปลี่ยนรหัสผ่านใช้งานส่วนอื่นได้');
  reset role;
  perform t.ok(t.q($q$select encrypted_password = extensions.crypt('NewPassw0rd!', encrypted_password) from auth.users where email = public._email_for('mem1')$q$) = 'true', 'รหัสผ่านใหม่ถูกเก็บเป็น hash ที่ตรวจสอบได้');
  perform t.ok(t.q($q$select encrypted_password <> 'NewPassw0rd!' from auth.users where email = public._email_for('mem1')$q$) = 'true', 'ไม่เก็บรหัสผ่านเป็นข้อความธรรมดา');
  -- ลองรหัสผิดซ้ำ -> ล็อกชั่วคราว
  perform t.as_user('mem2');
  for i in 1..5 loop
    begin perform public.api_change_password('wrong' || i, 'NewPassw0rd!2'); exception when others then null; end;
  end loop;
  perform t.fails($q$select public.api_change_password('Passw0rd!x', 'NewPassw0rd!2')$q$, 'PT429', 'ใส่รหัสปัจจุบันผิด 5 ครั้งแล้วถูกล็อกชั่วคราว');

  -- ===== 9) ปิดบัญชี / ปฏิเสธคำขอ =====
  perform t.as_user('ceo');
  perform t.x($q$insert into auth.sessions(user_id) select id from public.profiles where username = 'สมชาย'$q$);
  perform public.api_admin_update_user('สมชาย', '{"role":"Sale Rep.","type":"Sale","team":"SM2","active":false,"modules":["prospect"]}');
  perform t.ok(t.q($q$select count(*) from auth.sessions s join public.profiles p on p.id = s.user_id where p.username = 'สมชาย'$q$) = '0', 'ปิดบัญชีแล้วเซสชันถูกตัดทันที');
  perform t.as_user('สมชาย');
  perform t.fails('select public.api_me()', 'PT403', 'บัญชีที่ถูกปิดเข้าใช้งานไม่ได้');
  perform t.as_user('ceo');
  perform t.signup('newbie', 'New Bie', 'Passw0rd!x');
  r := public.api_admin_reject_user('newbie');
  perform t.ok(t.q($q$select (select count(*) from auth.users where email = public._email_for('newbie')) + (select count(*) from public.profiles where username = 'newbie')$q$) = '0', 'ปฏิเสธคำขอสมัครลบบัญชีทิ้งทั้งหมด');
  perform t.fails($q$select public.api_admin_reject_user('mem1')$q$, 'PT400', 'ปฏิเสธบัญชีที่ใช้งานอยู่ไม่ได้');

  -- ===== 10) audit log =====
  r := public.api_admin_audit();
  perform t.ok(jsonb_array_length(r) > 10, 'audit log มีรายการ (' || jsonb_array_length(r) || ')');
  perform t.ok(exists (select 1 from jsonb_array_elements(r) a where a->>'action' = 'ADMIN_USER' and a->>'result' = 'DENIED(self-lockout)'), 'audit log บันทึกการพยายามล็อกตัวเองออก');
  perform t.ok(exists (select 1 from jsonb_array_elements(r) a where a->>'action' = 'ACCESS' and a->>'result' = 'DENIED(module)'), 'audit log บันทึกการเข้าถึงที่ถูกปฏิเสธ');
  perform t.ok(exists (select 1 from jsonb_array_elements(r) a where a->>'action' = 'ADMIN_RESET_PW'), 'audit log บันทึกการรีเซ็ตรหัสผ่าน (ไม่เก็บรหัสผ่านใน log)');
  perform t.ok(not exists (select 1 from jsonb_array_elements(r) a where a::text like '%NewPassw0rd%' or a::text like '%Passw0rd!x%'), 'audit log ไม่มีรหัสผ่านใดๆ');
  reset role;
end $$;
