-- ทดสอบระยะที่ 8 (ตำแหน่ง VP/AVP/M/AM/Sale Rep., Type, สิทธิ์ดูรายทีม, Remark ย้อนหลัง, ลบผู้ใช้) -- รันต่อจาก phase1-7
create or replace function t.prof(un text) returns public.profiles language sql security definer as $$ select * from public.profiles where username = un $$;
create or replace function t.rem_n(pid text) returns int language sql security definer as $$ select count(*)::int from public.prospect_remarks where prospect_id = pid $$;
create or replace function t.body(co text, rm text, pr numeric default 0.5) returns jsonb language sql immutable as $$
  select jsonb_build_object('company', co, 'products', 'Group EB', 'status', 'New Business', 'probability', pr, 'remark', rm, 'reason', case when pr <= 0 then 'อื่นๆ' end, 'reasonNote', case when pr <= 0 then 'ทดสอบ' end)
$$;

do $$
declare r jsonb; x jsonb; a public.audit_log; d1 text; d2 text; n int;
begin
  reset role;
  insert into public.teams(id, name, division, product, active, ord) values
    ('P8A', 'T8A', 'TS', 'Group EB', true, 95), ('P8B', 'T8B', 'TS', 'IL', true, 96), ('P8C', 'T8C', 'AC', 'Group EB', true, 97) on conflict (id) do nothing;
  perform t.user2('p8admin', 'P8 Admin', 'Admin', null, '{budget,prospect,admin}');
  perform t.user2('p8vp', 'P8 VP', 'AVP', null, '{budget,prospect}');
  reset role; update public.profiles set role = 'VP' where username = 'p8vp';   -- VP ที่ยังไม่ได้รับสิทธิ์ทีมใด
  perform t.user2('p8vpadm', 'P8 VP Adm', 'AVP', null, '{budget,prospect,admin}');
  perform t.user2('p8m', 'P8 M', 'M', 'T8A', '{budget,prospect,admin}');
  perform t.user2('p8am', 'P8 AM', 'AM', 'T8A', '{budget,prospect}');
  perform t.user2('p8rep', 'P8 Rep', 'Sale Rep.', 'T8A', '{budget,prospect}');
  perform t.user2('p8b', 'P8 B', 'Sale Rep.', 'T8B', '{budget,prospect}');
  perform t.signup('p8new', 'P8 New', 'Passw0rd!x');
  reset role;

  -- ===== ตำแหน่งเดิมใช้ไม่ได้แล้ว =====
  perform t.fails($q$update public.profiles set role = 'CEO' where username = 'p8vp'$q$, '23514', 'ตำแหน่ง CEO ถูกฐานข้อมูลปฏิเสธ');
  perform t.fails($q$update public.profiles set role = 'Member' where username = 'p8rep'$q$, '23514', 'ตำแหน่ง Member ถูกฐานข้อมูลปฏิเสธ');
  perform t.ok((t.prof('p8new')).role = 'Sale Rep.' and (t.prof('p8new')).pending, 'ผู้สมัครใหม่เริ่มที่ Sale Rep. รออนุมัติ');
  perform t.as_user('p8admin');
  perform t.fails($q$select public.api_admin_update_user('p8new', '{"role":"Manager","type":"Sale","team":"T8A","active":true,"modules":["prospect"]}')$q$, 'PT400', 'ส่งตำแหน่งเดิม (Manager) มาไม่ได้');

  -- ===== Type =====
  perform t.fails_msg($q$select public.api_admin_update_user('p8new', '{"role":"AM","team":"T8A","active":true,"modules":["prospect"]}')$q$, 'PT400', 'เลือก Type', 'อนุมัติโดยไม่เลือก Type ไม่ได้');
  perform t.fails_msg($q$select public.api_admin_update_user('p8new', '{"role":"AM","type":"X","team":"T8A","active":true,"modules":["prospect"]}')$q$, 'PT400', 'เลือก Type', 'Type นอกรายการถูกปฏิเสธ');
  r := public.api_admin_update_user('p8new', '{"role":"AM","type":"AE","team":"T8A","active":true,"modules":["budget","prospect"]}');
  perform t.ok(r->>'type' = 'AE' and r->>'role' = 'AM' and r->>'team' = 'T8A', 'อนุมัติเป็น AM Type AE');
  r := public.api_admin_update_user('p8new', '{"role":"Sale Rep.","type":"Sale","team":"T8A","active":true,"modules":["budget","prospect"]}');
  perform t.ok(r->>'type' = 'Sale' and r->>'role' = 'Sale Rep.', 'เปลี่ยน AM -> Sale Rep. และ Type ได้');
  reset role;
  perform t.ok(t.q($q$select count(*) from public.member_history h join public.profiles p on p.id = h.user_id where p.username = 'p8new'$q$) = '1', 'AM <-> Sale Rep. ไม่เพิ่มประวัติทีม');
  a := t.audit_row('ADMIN_USER');
  perform t.ok(a.detail like '%type AE->Sale%' and a.before->>'type' = 'AE' and a.after->>'type' = 'Sale', 'audit การเปลี่ยน Type มีข้อมูลก่อน/หลัง');
  perform t.as_user('p8admin');
  r := public.api_admin_teams();
  perform t.ok((select m->>'type' from jsonb_array_elements(r->'teams') e, jsonb_array_elements(e->'members') m where e->>'name' = 'T8A' and m->>'id' = 'p8new') = 'Sale', 'หน้าทีมแสดง Type');
  r := public.api_admin_update_user('p8rep', '{"role":"Sale Rep.","team":"T8A","active":false,"modules":["prospect"]}');
  perform t.ok(not (r->>'active')::boolean and r->>'type' is null, 'บัญชีเดิมที่ยังไม่มี Type ปิดการใช้งานได้');
  r := public.api_admin_update_user('p8rep', '{"role":"Sale Rep.","type":"Sale","team":"T8A","active":true,"modules":["budget","prospect"]}');

  -- ===== สิทธิ์ดูรายทีม =====
  d1 := t.deal('p8am', 'บริษัท แปดเอ จำกัด');
  d2 := t.deal('p8b', 'บริษัท แปดบี จำกัด');
  perform t.as_user('p8vp');
  r := public.api_prospects('{"q":"แปด","pageSize":"100"}');
  perform t.ok(r->>'total' = '0' and public.api_prospects_meta()->'teams' = '[]'::jsonb, 'VP ที่ยังไม่ได้สิทธิ์ทีมใด ไม่เห็นดีลเลย');
  perform t.ok(public.api_bgt_meta()->'teams' = '[]'::jsonb and not (public.api_me()->>'seesAll')::boolean, 'VP ที่ยังไม่ได้สิทธิ์ทีมใด ไม่เห็น Budget');
  r := public.api_bgt_performance('{"year":"2033","month":"1","period":"month"}');
  perform t.ok(coalesce((r->'prem'->>'budget')::numeric, 0) = 0 and coalesce(r->'teams', '[]') = '[]'::jsonb and coalesce(r->'exec', 'null') = 'null'::jsonb, 'VP ที่ไม่มีทีม: ผลงานว่าง ไม่มียอดบริษัท');
  r := public.api_prospects_today(); r := public.api_prospects_dashboard('{}');
  perform t.ok((r->'kpi'->>'deals')::int = 0, 'VP ที่ไม่มีทีม: Dashboard ว่าง');
  perform t.as_user('p8vpadm');
  perform t.denied($q$select public.api_admin_update_user('p8vpadm', '{"role":"AVP","active":true,"modules":["budget","prospect","admin"],"viewTeams":["T8A"]}')$q$, 403, 'AVP ที่มีสิทธิ์ admin ให้สิทธิ์ทีมตัวเองไม่ได้');
  perform t.as_user('p8m');
  perform t.denied($q$select public.api_admin_update_user('p8vp', '{"role":"VP","active":true,"modules":["budget"],"viewTeams":["T8A"]}')$q$, 403, 'M ที่มีสิทธิ์ admin ให้สิทธิ์ทีมกับ VP ไม่ได้');
  perform t.as_user('p8admin');
  perform t.fails($q$select public.api_admin_update_user('p8vp', '{"role":"VP","active":true,"modules":["budget","prospect"],"viewTeams":["ไม่มีทีมนี้"]}')$q$, 'PT400', 'ให้สิทธิ์ทีมที่ไม่มีอยู่ไม่ได้');
  r := public.api_admin_update_user('p8vp', '{"role":"VP","active":true,"modules":["budget","prospect"],"viewTeams":["T8A"]}');
  perform t.as_user('p8vp');
  r := public.api_prospects('{"q":"แปด","pageSize":"100"}');
  perform t.ok(r->>'total' = '1' and t.ids(r->'items') = d1, 'VP เห็นเฉพาะทีมที่ Admin ให้สิทธิ์');
  perform t.denied(format('select public.api_prospect_update(%L, %L)', d2, t.body('x', '')), 404, 'VP แก้ดีลทีมอื่นไม่ได้');
  r := public.api_prospect_update(d1, t.body('บริษัท แปดเอ จำกัด', ''));
  perform t.ok(r->>'id' = d1, 'VP แก้ดีลในทีมที่ได้สิทธิ์ได้');
  r := public.api_bgt_targets_save('{"year":"2034"}', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('team', 'T8A', 'product', 'Group EB', 'biz', 'NB', 'prem', t.m12(10), 'comm', t.m12(1)))));
  perform t.ok(r->>'saved' = '1', 'VP ตั้ง Budget ทีมที่ได้สิทธิ์ได้');
  perform t.denied($q$select public.api_bgt_targets_save('{"year":"2034"}', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('team', 'T8B', 'product', 'IL', 'biz', 'NB', 'prem', t.m12(1), 'comm', t.m12(1)))))$q$, 403, 'VP ตั้ง Budget ทีมอื่นไม่ได้');
  perform t.fails('select public.api_bgt_clear_sample()', 'PT403', 'VP ที่ไม่ได้ดูแลทุกทีมล้างข้อมูลตัวอย่าง Budget ไม่ได้');
  -- ให้ครบทุกทีม = เห็นทั้งบริษัท; เพิ่มทีมใหม่ = ต้องให้สิทธิ์เพิ่ม
  perform t.as_user('p8admin');
  r := public.api_admin_update_user('p8vp', jsonb_build_object('role', 'VP', 'active', true, 'modules', '["budget","prospect"]'::jsonb, 'viewTeams', public.api_admin_users()->'grantTeams'));
  perform t.as_user('p8vp');
  perform t.ok((public.api_me()->>'seesAll')::boolean and public.api_bgt_performance('{"year":"2033","month":"1"}')->>'scope' = 'company', 'VP ที่ได้สิทธิ์ทุกทีม เห็นทั้งบริษัท');
  perform t.x($q$insert into public.teams(id, name, division, product, active, ord) values ('P8D', 'T8D', 'TS', 'IL', true, 98)$q$);
  perform t.as_user('p8vp');
  perform t.ok(not (public.api_me()->>'seesAll')::boolean and not (public.api_me()->'scopeTeams' ? 'T8D'), 'ทีมใหม่ไม่เปิดให้ VP เองโดยอัตโนมัติ');
  perform t.as_user('p8admin');
  r := public.api_admin_update_user('p8vp', '{"role":"VP","active":true,"modules":["budget","prospect"]}');
  perform t.ok(r->'viewTeams' ? 'T8A', 'บันทึกโดยไม่ส่ง viewTeams = สิทธิ์ทีมคงเดิม');
  r := public.api_admin_update_user('p8vp', '{"role":"VP","active":true,"modules":["budget","prospect"],"viewTeams":[]}');
  perform t.as_user('p8vp');
  perform t.ok(public.api_prospects('{"q":"แปด"}')->>'total' = '0', 'ถอนสิทธิ์ทีมแล้วมองไม่เห็นทันที');

  -- ===== AM / Sale Rep. เห็นเฉพาะของตัวเอง, M เห็นทั้งทีม =====
  perform t.as_user('p8am');
  perform t.ok(public.api_prospects('{"q":"แปด"}')->>'total' = '1', 'AM เห็นดีลของตัวเอง');
  perform t.denied(format('select public.api_prospect_delete(%L)', d1), 403, 'AM ลบดีลไม่ได้');
  perform t.denied('select public.api_bgt_targets_save(''{"year":"2034"}'', ''{"lines":[]}'')', 403, 'AM ตั้ง Budget ไม่ได้');
  perform t.as_user('p8rep');
  perform t.ok(public.api_prospects('{"q":"แปด"}')->>'total' = '0', 'Sale Rep. ไม่เห็นดีลของเพื่อนร่วมทีม');
  perform t.as_user('p8m');
  perform t.ok(public.api_prospects('{"q":"แปด"}')->>'total' = '1', 'M เห็นดีลทั้งทีมตัวเอง');
  -- audit ก่อน/หลังของดีลทีมอื่น ไม่แสดงกับผู้มีสิทธิ์ admin ที่ไม่ได้ดูแลทีมนั้น
  x := public.api_admin_audit();
  perform t.ok((select count(*) from jsonb_array_elements(x) e where e->>'target' = d1 and e->>'action' = 'CREATE_PROSPECT' and e->'after' <> 'null') = 1
               and (select count(*) from jsonb_array_elements(x) e where e->>'target' = d2 and e->'after' <> 'null') = 0, 'Audit: ผู้มีสิทธิ์ admin เห็นข้อมูลก่อน/หลังเฉพาะดีลทีมตัวเอง');
end $$;

do $$
declare r jsonb; x jsonb; d1 text; d2 text; upd text;
begin
  -- ===== Remark ย้อนหลังตามวันที่ =====
  d1 := t.pid('บริษัท แปดเอ จำกัด'); d2 := t.pid('บริษัท แปดบี จำกัด');
  perform t.as_user('p8am');
  perform t.ok(public.api_prospect_remarks(d1)->'remarks' = '[]'::jsonb, 'ดีลที่ไม่มี Remark = รายการว่าง');
  perform public.api_prospect_update(d1, t.body('บริษัท แปดเอ จำกัด', 'โทรครั้งที่ 1'));
  perform t.x(format($q$update public.prospect_remarks set at = '2026-03-04 20:30:00+00' where prospect_id = %L$q$, d1));   -- = 5 มี.ค. 03:30 เวลาไทย
  perform t.as_user('p8am');
  perform public.api_prospect_update(d1, t.body('บริษัท แปดเอ จำกัด', 'ส่งใบเสนอราคา'));
  perform public.api_prospect_update(d1, t.body('บริษัท แปดเอ จำกัด', 'ส่งใบเสนอราคา', 0.75));
  reset role;
  perform t.ok(t.rem_n(d1) = 2, 'บันทึกโดยไม่แก้ Remark ไม่เพิ่มประวัติ Remark');
  perform t.as_user('p8am');
  r := public.api_prospect_remarks(d1);
  perform t.ok(r->'remarks'->0->>'text' = 'ส่งใบเสนอราคา' and r->'remarks'->0->>'date' = r->>'today' and r->'remarks'->0->>'user' = 'P8 AM', 'Remark ล่าสุดอยู่ลำดับแรก');
  perform t.ok(r->'remarks'->1->>'text' = 'โทรครั้งที่ 1' and r->'remarks'->1->>'date' = '2026-03-05' and r->'remarks'->1->>'time' = '03:30', 'Remark เก่าอยู่ในวันที่ตามเวลาไทย');
  perform t.ok(jsonb_array_length(r->'activity') >= 1, 'ส่งการเปลี่ยนแปลงอื่นของดีลมาด้วย');
  perform public.api_prospect_update(d1, t.body('บริษัท แปดเอ จำกัด', '', 0.75));
  perform t.ok(public.api_prospect_remarks(d1)->'remarks'->0->>'text' = '', 'ลบข้อความ Remark: ข้อความเดิมยังอยู่ในประวัติ');
  perform t.denied(format('select public.api_prospect_remarks(%L)', d2), 404, 'ดู Remark ของดีลที่ไม่มีสิทธิ์ไม่ได้');
  perform t.as_user(null);
  perform t.fails(format('select public.api_prospect_remarks(%L)', d1), '42501', 'ไม่ล็อกอินดู Remark ไม่ได้');
  -- ลบดีล -> กู้คืน: Remark ย้อนหลังกลับมาครบ ไม่เกิดรายการใหม่
  perform t.as_user('p8m');
  perform public.api_prospect_update(d1, t.body('บริษัท แปดเอ จำกัด', 'นัดประชุม', 0.75));
  perform public.api_prospect_delete(d1);
  reset role;
  perform t.ok(t.rem_n(d1) = 0, 'ลบดีล: Remark ไปอยู่กับดีลที่ลบ');
  perform t.as_user('p8admin');
  perform public.api_admin_prospect_restore(d1);
  reset role;
  perform t.ok(t.rem_n(d1) = 4, 'กู้คืนดีล: Remark ย้อนหลังครบ 4 รายการ');
  perform t.as_user('p8am');
  perform t.ok(public.api_prospect_remarks(d1)->'remarks'->3->>'date' = '2026-03-05', 'กู้คืนดีล: วันที่ของ Remark เดิมไม่เปลี่ยน');
  perform public.api_prospect_update(d1, t.body('บริษัท แปดเอ จำกัด', 'หลังกู้คืน', 0.75));
  reset role;
  perform t.ok(t.rem_n(d1) = 5, 'หลังกู้คืน บันทึก Remark ใหม่ได้ตามปกติ');
end $$;

do $$
declare r jsonb; a public.audit_log; d1 text; d3 text; uid uuid; uid2 uuid; bg numeric; mo text;
begin
  -- ===== ลบผู้ใช้ =====
  d1 := t.pid('บริษัท แปดเอ จำกัด');
  perform t.as_user('p8vpadm');
  perform t.denied($q$select public.api_admin_delete_user('p8rep')$q$, 403, 'ไม่ใช่ Admin ลบผู้ใช้ไม่ได้ แม้มีสิทธิ์ admin');
  perform t.as_user('p8m');
  perform t.denied($q$select public.api_admin_delete_user('p8rep')$q$, 403, 'M ลบผู้ใช้ไม่ได้');
  perform t.as_user('p8admin');
  perform t.fails($q$select public.api_admin_delete_user('p8admin')$q$, 'PT400', 'Admin ลบตัวเองไม่ได้');
  perform t.fails($q$select public.api_admin_delete_user('nobody')$q$, 'PT404', 'ลบผู้ใช้ที่ไม่มีอยู่ = 404');
  perform t.denied($q$select public.api_admin_delete_user('p8am')$q$, 409, 'ลบผู้ใช้ที่ยังมีดีลเปิดไม่ได้');
  -- ไม่มีงานอ้างอิง: หายทั้งบัญชี
  uid := (t.prof('p8new')).id;
  r := public.api_admin_delete_user('p8new');
  perform t.ok(not (r->>'kept')::boolean, 'ลบผู้ใช้ที่ไม่มีงาน');
  perform t.ok(t.q(format('select (select count(*) from auth.users where id = %L) + (select count(*) from public.profiles where id = %L) + (select count(*) from public.member_history where user_id = %L)', uid, uid, uid)) = '0', 'ลบแล้วไม่เหลือบัญชี โปรไฟล์ และประวัติทีม');
  a := t.audit_row('ADMIN_DELETE_USER');
  perform t.ok(a.target = 'p8new' and a.result = 'OK' and a.before->>'name' = 'P8 New' and a.after is null, 'audit ลบผู้ใช้ มีข้อมูลก่อนลบ');
  -- มีดีลที่ปิดแล้ว + ยอด Budget: เก็บชื่อไว้
  perform t.as_user('p8am');
  perform public.api_prospect_update(d1, t.body('บริษัท แปดเอ จำกัด', 'หลังกู้คืน', 0));
  perform t.as_user('p8m');
  perform public.api_bgt_actuals_save(jsonb_build_object('team', 'T8A', 'year', 2034, 'month', 1, 'rows', jsonb_build_array(jsonb_build_object('memberId', 'p8am', 'nbPrem', 70, 'nbComm', 7, 'remark', '', 'updatedAt', ''))));
  bg := (public.api_bgt_performance('{"year":"2034","month":"1","period":"month"}')->'prem'->>'actual')::numeric;
  uid := (t.prof('p8am')).id;
  perform t.x(format('insert into auth.sessions(user_id) values (%L)', uid));
  perform t.as_user('p8admin');
  r := public.api_admin_delete_user('p8am');
  perform t.ok((r->>'kept')::boolean, 'ลบผู้ใช้ที่มีดีลปิดแล้วและยอดเดิม');
  perform t.ok(t.q(format('select (select count(*) from auth.users where id = %L) + (select count(*) from auth.sessions where user_id = %L)', uid, uid)) = '0', 'บัญชีล็อกอินและเซสชันถูกลบถาวร');
  perform t.ok((select count(*) from jsonb_array_elements(public.api_admin_users()->'users') e where e->>'name' = 'P8 AM') = 0, 'ไม่แสดงในหน้าผู้ใช้');
  perform t.ok((t.p7(d1)).sales = 'P8 AM' and (t.p7(d1)).owner_id = uid, 'ดีลที่ปิดแล้วยังอยู่ในชื่อเดิม');
  perform t.as_user('p8m');
  perform t.ok(bg = 70 and (public.api_bgt_performance('{"year":"2034","month":"1","period":"month"}')->'prem'->>'actual')::numeric = 70, 'ยอดรวมทีมไม่เปลี่ยนหลังลบผู้ใช้');
  perform t.ok((select count(*) from jsonb_array_elements(public.api_prospects_meta()->'sales') e where e->>'name' = 'P8 AM') = 0, 'ไม่มีให้เลือกเป็น Sales');
  -- โทเคนเดิมของคนที่ถูกลบใช้ไม่ได้
  perform t.as_user('p8m');
  perform set_config('request.jwt.claim.sub', uid::text, true);
  perform t.fails('select public.api_prospects(''{}'')', 'PT403', 'โทเคนเดิมของผู้ใช้ที่ถูกลบใช้ไม่ได้');
  perform set_config('request.jwt.claim.sub', '', true);
  -- สมัครใหม่ด้วยชื่อผู้ใช้และชื่อเดิมได้ เป็นคนละบัญชี ไม่ได้ดีลเก่า
  perform t.signup('p8am', 'P8 AM', 'Passw0rd!x');
  reset role;
  uid2 := (t.prof('p8am')).id;
  perform t.ok(uid2 <> uid and (t.prof('p8am')).pending, 'ชื่อผู้ใช้/ชื่อที่แสดงเดิมสมัครใหม่ได้ เป็นบัญชีใหม่');
  -- เปิดดีลเดิมใหม่ ต้องมีผู้รับผิดชอบที่ยังอยู่
  perform t.as_user('p8m');
  perform t.fails_msg(format('select public.api_prospect_update(%L, %L)', d1, t.body('บริษัท แปดเอ จำกัด', '', 0.5)), 'PT400', 'ถูกลบออกจากระบบแล้ว', 'เปิดดีลของคนที่ถูกลบ ต้องเลือก Sales ใหม่');
  r := public.api_prospect_update(d1, t.body('บริษัท แปดเอ จำกัด', '', 0.5) || '{"sales":"P8 Rep"}');
  perform t.ok(r->>'sales' = 'P8 Rep', 'เปิดดีลเดิมโดยเลือก Sales ใหม่ได้');
  -- บัญชีรออนุมัติใช้ ปฏิเสธ
  perform t.as_user('p8admin');
  perform t.fails($q$select public.api_admin_delete_user('p8am')$q$, 'PT400', 'บัญชีรออนุมัติให้ใช้ ปฏิเสธ');
  perform public.api_admin_reject_user('p8am');
  perform t.ok(t.q(format('select count(*) from public.profiles where id = %L', uid2)) = '0' and t.q(format('select count(*) from public.profiles where id = %L', uid)) = '1', 'ปฏิเสธคำขอยังลบโปรไฟล์ตามปกติ');
  -- ผู้รับโอนดีลของการย้ายที่รอมีผล
  reset role; mo := to_char(public._today() + interval '2 month', 'YYYY-MM');
  perform t.as_user('p8admin');
  perform public.api_admin_team_transfer('{}', jsonb_build_object('userId', 'p8rep', 'toTeam', 'T8B', 'eff', mo, 'reason', 'ทดสอบลบ', 'dealMode', 'stay', 'dealTo', 'p8m'));
  perform t.fails($q$select public.api_admin_delete_user('p8m')$q$, 'PT409', 'ลบผู้รับโอนดีลของการย้ายที่รอมีผลไม่ได้');
  -- ลบ VP ที่มีสิทธิ์ทีม
  perform public.api_admin_update_user('p8vp', '{"role":"VP","active":true,"modules":["budget"],"viewTeams":["T8A","T8B"]}');
  uid := (t.prof('p8vp')).id;
  perform public.api_admin_delete_user('p8vp');
  perform t.ok(t.q(format('select count(*) from public.team_access where user_id = %L', uid)) = '0', 'ลบ VP แล้วสิทธิ์ดูทีมหายไปด้วย');
end $$;
