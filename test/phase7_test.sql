-- ทดสอบระยะที่ 7 (บทบาท Admin / Senior Manager, รวมยอดตามโครงสร้าง, ลบดีลแบบกู้คืนได้, audit ก่อน/หลัง)
-- รันต่อจาก phase1-6 (ใช้ตัวช่วยใน schema t) -- ทีม/ผู้ใช้ของไฟล์นี้สร้างใหม่ทั้งหมด ปี Budget ที่ใช้ = 2033
create or replace function t.p7(pid text) returns public.prospects language sql security definer as $$ select * from public.prospects where id = pid $$;
create or replace function t.trash_n(pid text) returns int language sql security definer as $$ select count(*)::int from public.prospects_trash where id = pid $$;
create or replace function t.hist_n(pid text) returns int language sql security definer as $$ select count(*)::int from public.prospect_history where prospect_id = pid $$;
create or replace function t.audit_row(act text) returns public.audit_log language sql security definer as $$
  select * from public.audit_log where action = act order by id desc limit 1
$$;
-- ผู้ดูแลทีม (VP/AVP ที่ Admin ให้สิทธิ์ และชื่อผู้ใช้ขึ้นต้น p7sm)
create or replace function t.sm_of(tm text) returns text language sql security definer as $$
  select coalesce(string_agg(p.username, ',' order by p.username), '') from public.team_access a join public.teams t on t.id = a.team_id join public.profiles p on p.id = a.user_id
   where t.name = tm and p.username like 'p7sm%'
$$;
create or replace function t.ids(arr jsonb) returns text language sql immutable as $$
  select coalesce(string_agg(e->>'id', ',' order by e->>'id'), '') from jsonb_array_elements(arr) e
$$;

do $$
declare r jsonb; x jsonb; a public.audit_log; d1 text; d2 text; d3 text; d4 text; d5 text; n int; s numeric; v text;
begin
  reset role;
  insert into public.teams(id, name, division, product, active, ord) values
    ('P7A', 'T7A', 'TS', 'Group EB', true, 90), ('P7B', 'T7B', 'TS', 'IL', true, 91), ('P7C', 'T7C', 'AC', 'Group EB', true, 92)
  on conflict (id) do nothing;
  perform t.user2('p7admin', 'P7 Admin', 'Admin', null, '{budget,prospect,admin}');
  perform t.user2('p7ceo', 'P7 CEO', 'VP', null, '{budget,prospect}');
  perform t.user2('p7ceoadm', 'P7 CEO Adm', 'VP', null, '{budget,prospect,admin}');
  perform t.user2('p7sm', 'P7 SM', 'AVP', null, '{budget,prospect}');
  perform t.user2('p7sm2', 'P7 SM Two', 'AVP', null, '{budget,prospect}');
  perform t.user2('p7ma', 'P7 Mgr A', 'M', 'T7A', '{budget,prospect}');
  perform t.user2('p7mb', 'P7 Mgr B', 'M', 'T7B', '{budget,prospect}');
  perform t.user2('p7mc', 'P7 Mgr C', 'M', 'T7C', '{budget,prospect,admin}');
  perform t.user2('p7a1', 'P7 Sale A1', 'Sale Rep.', 'T7A', '{budget,prospect}');
  perform t.user2('p7b1', 'P7 Sale B1', 'Sale Rep.', 'T7B', '{budget,prospect}');
  perform t.user2('p7c1', 'P7 Sale C1', 'Sale Rep.', 'T7C', '{budget,prospect}');
  perform t.user2('p7x1', 'P7 Sale X1', 'Sale Rep.', 'T7C', '{budget,prospect}');
  perform t.signup('p7pend', 'P7 Pending', 'Passw0rd!x');
  reset role;

  -- ===== บทบาทในฐานข้อมูล =====
  perform t.fails($q$update public.profiles set role = 'Boss' where username = 'p7a1'$q$, '23514', 'บทบาทนอกรายการถูกฐานข้อมูลปฏิเสธ');

  -- ===== จัดการผู้ใช้: เฉพาะ Admin แต่งตั้งบทบาทระดับสูง / ให้สิทธิ์ admin =====
  perform t.as_user('p7admin');
  r := public.api_admin_users();
  perform t.ok(r->'roles' = '["Admin","VP","AVP","M","AM","Sale Rep."]'::jsonb and (r->>'isAdmin')::boolean, 'Admin เห็นบทบาทครบ 6 แบบ');
  perform t.as_user('p7mc');
  r := public.api_admin_users();
  perform t.ok(r->'roles' = '["M","AM","Sale Rep."]'::jsonb and not (r->>'isAdmin')::boolean, 'ผู้มีสิทธิ์ admin ที่ไม่ใช่ Admin เลือกได้แค่ Manager/Member');
  perform t.denied($q$select public.api_admin_update_user('p7pend', '{"role":"VP","team":"","active":true,"modules":["budget"]}')$q$, 403, 'ไม่ใช่ Admin แต่งตั้ง CEO ไม่ได้');
  reset role;
  perform t.ok(t.audit_last('ADMIN_USER') = 'p7pend | DENIED(admin-only) | role Sale Rep.->VP', 'audit DENIED(admin-only)');
  perform t.as_user('p7mc');
  perform t.denied($q$select public.api_admin_update_user('p7pend', '{"role":"AVP","active":true,"modules":["budget"]}')$q$, 403, 'ไม่ใช่ Admin แต่งตั้ง Senior Manager ไม่ได้');
  perform t.denied($q$select public.api_admin_update_user('p7pend', '{"role":"Admin","active":true,"modules":["admin"]}')$q$, 403, 'ไม่ใช่ Admin แต่งตั้ง Admin ไม่ได้');
  perform t.denied($q$select public.api_admin_update_user('p7x1', '{"role":"Sale Rep.","type":"Sale","team":"T7C","active":true,"modules":["budget","prospect","admin"]}')$q$, 403, 'ไม่ใช่ Admin ให้สิทธิ์ admin ไม่ได้');
  perform t.denied($q$select public.api_admin_update_user('p7admin', '{"role":"Admin","active":true,"modules":["budget","admin"]}')$q$, 403, 'ไม่ใช่ Admin แก้บัญชี Admin ไม่ได้');
  perform t.denied($q$select public.api_admin_update_user('p7ceo', '{"role":"Sale Rep.","type":"Sale","team":"T7C","active":true,"modules":["budget"]}')$q$, 403, 'ไม่ใช่ Admin ลดบทบาท CEO ไม่ได้');
  perform t.denied($q$select public.api_admin_reset_password('p7admin')$q$, 403, 'ไม่ใช่ Admin รีเซ็ตรหัสผ่าน Admin ไม่ได้');
  perform t.denied($q$select public.api_admin_reset_password('p7sm')$q$, 403, 'ไม่ใช่ Admin รีเซ็ตรหัสผ่าน Senior Manager ไม่ได้');
  r := public.api_admin_update_user('p7pend', '{"role":"Sale Rep.","type":"Sale","team":"T7C","active":true,"modules":["budget","prospect"]}');
  perform t.ok(r->>'role' = 'Sale Rep.' and r->>'team' = 'T7C' and not (r->>'pending')::boolean, 'ไม่ใช่ Admin ยังอนุมัติบัญชีเป็น Member ได้');
  r := public.api_admin_reset_password('p7x1');
  perform t.ok(length(r->>'tempPassword') >= 12, 'ไม่ใช่ Admin รีเซ็ตรหัสผ่าน Member ได้');
  perform t.as_user('p7ceoadm');
  perform t.denied($q$select public.api_admin_update_user('p7x1', '{"role":"VP","active":true,"modules":["budget"]}')$q$, 403, 'CEO ที่มีสิทธิ์ admin แต่งตั้ง CEO ไม่ได้ (ต้องเป็น Admin)');

  perform t.as_user('p7admin');
  r := public.api_admin_update_user('p7x1', '{"role":"AVP","team":"T7C","active":true,"modules":["budget","prospect"]}');
  perform t.ok(r->>'role' = 'AVP' and r->>'team' is null, 'Admin แต่งตั้ง Senior Manager ได้ (ไม่สังกัดทีม)');
  perform t.fails($q$select public.api_admin_update_user('p7x1', '{"role":"Sale Rep.","type":"Sale","team":"","active":true,"modules":["budget","prospect"]}')$q$, 'PT400', 'Member ต้องมีทีม');
end $$;

do $$
declare r jsonb; x jsonb; a public.audit_log; d1 text; d2 text; d3 text; d4 text; d5 text; n int; s numeric; v text; seqv bigint;
begin
  perform t.as_user('p7admin');
  r := public.api_admin_update_user('p7x1', '{"role":"Sale Rep.","type":"Sale","team":"T7C","active":true,"modules":["budget","prospect"]}');
  perform t.ok(r->>'role' = 'Sale Rep.' and r->>'team' = 'T7C', 'Admin ลด Senior Manager เป็น Member + ทีมได้');
  perform t.denied($q$select public.api_admin_update_user('p7admin', '{"role":"VP","active":true,"modules":["budget","prospect","admin"]}')$q$, 403, 'Admin เปลี่ยนบทบาทตัวเองไม่ได้ (กันล็อกตัวเองออก)');
  r := public.api_admin_update_user('p7ceoadm', '{"role":"VP","active":true,"modules":["budget","prospect","admin"]}');
  perform t.ok(r->'modules' ? 'admin', 'Admin ให้สิทธิ์ admin กับ CEO ได้');

  -- ===== AVP ดูแลหลายทีม (Admin ให้สิทธิ์ที่หน้าผู้ใช้) =====
  r := public.api_admin_update_user('p7sm', '{"role":"AVP","active":true,"modules":["budget","prospect"],"viewTeams":["T7A","T7B"]}');
  perform t.ok(r->'viewTeams' = '["T7A","T7B"]'::jsonb, 'Admin ให้สิทธิ์ดูทีม T7A, T7B กับ AVP');
  reset role;
  perform t.ok(t.sm_of('T7A') = 'p7sm' and t.sm_of('T7B') = 'p7sm' and t.sm_of('T7C') = '', '1 AVP ดูแลได้หลายทีม');
  a := t.audit_row('ADMIN_USER');
  perform t.ok(a.target = 'p7sm' and a.detail like '%ทีมที่ดูได้ -->T7A,T7B%' and a.before->'viewTeams' = '[]'::jsonb and a.after->'viewTeams' = '["T7A","T7B"]'::jsonb, 'audit การให้สิทธิ์ดูทีม มีข้อมูลก่อน/หลัง');
  perform t.as_user('p7admin');
  r := public.api_admin_teams();
  perform t.ok((select count(*) from jsonb_array_elements(r->'teams') e, jsonb_array_elements(e->'leaders') l where e->>'name' = 'T7A' and l->>'id' = 'p7sm' and l->>'role' = 'AVP') = 1, 'หน้าทีมแสดง VP/AVP ผู้ดูแลของทีม');

  -- ===== Prospect: ขอบเขตตามบทบาท =====
  d1 := t.deal('p7a1', 'บริษัท เจ็ดเอ จำกัด');
  d2 := t.deal('p7b1', 'บริษัท เจ็ดบี จำกัด');
  d3 := t.deal('p7c1', 'บริษัท เจ็ดซี จำกัด');
  reset role; update public.profiles set can_export = true where username = 'p7sm';
  perform t.as_user('p7sm');
  r := public.api_prospects_meta();
  perform t.ok(r->'teams' = '["T7A","T7B"]'::jsonb and (r->>'canExport')::boolean and not (r->>'canRestore')::boolean, 'Senior Manager: ทีมที่เลือกได้ = ทีมที่ขึ้นกับตน');
  perform t.ok((select count(*) from jsonb_array_elements(r->'sales') e where e->>'team' = 'T7C') = 0 and (select count(*) from jsonb_array_elements(r->'sales') e where e->>'name' = 'P7 Sale A1') = 1, 'Senior Manager: รายชื่อ Sales เฉพาะทีมในความรับผิดชอบ');
  r := public.api_prospects('{"q":"เจ็ด","pageSize":"100"}');
  perform t.ok(r->>'total' = '2' and t.ids(r->'items') = d1 || ',' || d2, 'Senior Manager เห็นดีลของทุกทีมที่ขึ้นกับตน ไม่เห็นทีมอื่น');
  r := public.api_prospect_create(jsonb_build_object('team', 'T7A', 'sales', 'P7 Sale A1', 'company', 'บริษัท เอสเอ็มสร้าง จำกัด', 'products', 'Group EB', 'status', 'New Business', 'probability', 0.25));
  perform t.ok(r->>'team' = 'T7A' and r->>'sales' = 'P7 Sale A1', 'Senior Manager เพิ่มดีลในทีมที่ขึ้นกับตนได้');
  perform t.denied($q$select public.api_prospect_create(jsonb_build_object('team', 'T7C', 'sales', 'P7 Sale C1', 'company', 'บริษัท นอกขอบเขต จำกัด', 'products', 'Group EB', 'status', 'New Business', 'probability', 0.25))$q$, 403, 'Senior Manager เพิ่มดีลในทีมอื่นไม่ได้');
  x := public.api_prospect_update(d2, jsonb_build_object('company', 'บริษัท เจ็ดบี จำกัด', 'products', 'Group EB', 'status', 'New Business', 'probability', 0.75, 'estPremium', 2000, 'commPct', 0.1, 'month', '3'));
  perform t.ok((x->>'probability')::numeric = 0.75 and (x->>'canDelete')::boolean, 'Senior Manager แก้ดีลทีม T7B ได้');
  perform t.fails($q$select public.api_prospect_update('$q$ || d2 || $q$', jsonb_build_object('team', 'T7C', 'sales', 'P7 Sale C1', 'company', 'บริษัท เจ็ดบี จำกัด', 'products', 'Group EB', 'status', 'New Business', 'probability', 0.75))$q$, 'PT403', 'Senior Manager ย้ายดีลไปทีมนอกความรับผิดชอบไม่ได้');
  perform t.denied($q$select public.api_prospect_update('$q$ || d3 || $q$', '{"company":"x","products":"Group EB","status":"New Business","probability":0.5}')$q$, 404, 'Senior Manager แก้ดีลทีมอื่นไม่ได้');
  r := public.api_prospects_dashboard('{}');
  perform t.ok(r->>'by' = 'team', 'Dashboard ของ Senior Manager แยกตามทีม');

  perform t.as_user('p7admin');
  r := public.api_prospects_meta();
  perform t.ok(r->'teams' @> '["T7A","T7B","T7C"]'::jsonb and (r->>'canRestore')::boolean and (r->>'canExport')::boolean, 'Admin: เลือกได้ทุกทีม + กู้คืน + Export');
  r := public.api_prospects('{"q":"เจ็ด","pageSize":"100"}');
  perform t.ok(r->>'total' = '3', 'Admin เห็นดีลทุกทีม');
  r := public.api_prospect_create(jsonb_build_object('team', 'T7C', 'sales', 'P7 Sale C1', 'company', 'บริษัท แอดมินเพิ่ม จำกัด', 'products', 'Group EB', 'status', 'New Business', 'probability', 0.5, 'estPremium', 500));
  d4 := r->>'id';
  perform t.ok(r->>'team' = 'T7C' and r->>'updatedBy' = 'P7 Admin', 'Admin เพิ่มดีลทีมใดก็ได้');
  reset role;
  a := t.audit_row('CREATE_PROSPECT');
  perform t.ok(a.target = d4 and a.usr = 'p7admin' and a.before is null and a.after->>'company' = 'บริษัท แอดมินเพิ่ม จำกัด' and not (a.after ? 'co_norm'), 'audit สร้างดีล: ก่อน = ว่าง / หลัง = ข้อมูลดีล');
  perform t.as_user('p7admin');
  x := public.api_prospect_update(d4, jsonb_build_object('company', 'บริษัท แอดมินเพิ่ม จำกัด', 'products', 'Group EB', 'status', 'New Business', 'probability', 0.75, 'estPremium', 900, 'month', '5'));
  reset role;
  a := t.audit_row('UPDATE_PROSPECT');
  perform t.ok(a.target = d4 and (a.before->>'est_premium')::numeric = 500 and (a.after->>'est_premium')::numeric = 900
               and (a.before->>'probability')::numeric = 0.5 and (a.after->>'probability')::numeric = 0.75 and a.after->>'month' = '5', 'audit แก้ดีล: มีข้อมูลก่อนและหลังแก้ไข');
  perform t.as_user('p7admin');
  r := public.api_prospects_export('{"team":"T7C"}');
  perform t.ok(r->>'csv' like '%บริษัท แอดมินเพิ่ม จำกัด%', 'Admin Export ดีลทีมใดก็ได้');
  r := public.api_admin_audit();
  perform t.ok((select count(*) from jsonb_array_elements(r) e where e->>'action' = 'UPDATE_PROSPECT' and e->>'target' = d4 and (e->'before'->>'est_premium')::numeric = 500) = 1, 'หน้า Audit log ส่งข้อมูลก่อน/หลังไปแสดง');

  perform t.as_user('p7ma');
  r := public.api_prospects('{"q":"เจ็ด","pageSize":"100"}');
  perform t.ok(r->>'total' = '1' and t.ids(r->'items') = d1, 'Manager ยังเห็นเฉพาะทีมตัวเอง');
  perform t.as_user('p7a1');
  r := public.api_prospects('{"q":"เจ็ด","pageSize":"100"}');
  perform t.ok(r->>'total' = '1', 'Sales (Member) ยังเห็นเฉพาะของตัวเอง');

  -- ===== ลบแบบกู้คืนได้ =====
  perform t.as_user('p7a1');
  perform t.denied(format('select public.api_prospect_delete(%L)', d1), 403, 'Sales ลบดีลไม่ได้ (เหมือนเดิม)');
  perform t.as_user('p7admin');
  r := public.api_prospect_delete(d4);
  reset role;
  perform t.ok((t.p7(d4)).id is null and t.trash_n(d4) = 1, 'Admin ลบดีล: ดีลหายจากรายการ ไปอยู่ในถังกู้คืน');
  a := t.audit_row('DELETE_PROSPECT');
  perform t.ok(a.target = d4 and a.usr = 'p7admin' and (a.before->>'est_premium')::numeric = 900 and a.after is null and a.detail like '%ลบแบบกู้คืนได้%', 'audit ลบดีล: บันทึกข้อมูลก่อนลบ');
  perform t.ok(t.q(format('select jsonb_array_length(history) from public.prospects_trash where id = %L', d4))::int = 3, 'ประวัติของดีลถูกเก็บไว้กับดีลที่ลบ');
  perform t.as_user('p7admin');
  r := public.api_prospects('{"q":"แอดมินเพิ่ม"}');
  perform t.ok(r->>'total' = '0', 'ดีลที่ลบไม่แสดงในรายการ');
  perform t.as_user('p7ma');
  r := public.api_prospect_delete(d1);
  reset role;
  perform t.ok(t.trash_n(d1) = 1, 'Manager ลบดีลทีมตัวเอง = ลบแบบกู้คืนได้เช่นกัน');

  perform t.as_user('p7ceo');
  perform t.denied('select public.api_admin_prospects_trash()', 403, 'CEO ดูถังกู้คืนไม่ได้ (เฉพาะ Admin)');
  perform t.denied(format('select public.api_admin_prospect_restore(%L)', d4), 403, 'CEO กู้คืนดีลไม่ได้ (เฉพาะ Admin)');
  perform t.as_user('p7sm');
  perform t.denied(format('select public.api_admin_prospect_restore(%L)', d4), 403, 'Senior Manager กู้คืนดีลไม่ได้');
  perform t.as_user('p7admin');
  r := public.api_admin_prospects_trash();
  x := t.row_of(r->'items', 'id', d4);
  perform t.ok(x->>'company' = 'บริษัท แอดมินเพิ่ม จำกัด' and x->>'deletedBy' = 'P7 Admin' and x->>'team' = 'T7C' and (x->>'estPremium')::numeric = 900, 'Admin เห็นรายการดีลที่ถูกลบ พร้อมผู้ลบ');
  x := public.api_admin_prospect_restore(d4);
  reset role;
  perform t.ok(x->>'id' = d4 and (t.p7(d4)).est_premium = 900 and (t.p7(d4)).team = 'T7C' and t.trash_n(d4) = 0, 'Admin กู้คืนดีล: กลับมาด้วยรหัสและข้อมูลเดิม');
  perform t.ok(t.hist_n(d4) = 4 and t.last_ph(d4) like 'P7 Admin: กู้คืนรายการที่ถูกลบ%', 'กู้คืนแล้วได้ประวัติเดิม + บรรทัดกู้คืน');
  a := t.audit_row('RESTORE_PROSPECT');
  perform t.ok(a.target = d4 and a.before is null and (a.after->>'est_premium')::numeric = 900, 'audit กู้คืนดีล');
  perform t.as_user('p7admin');
  perform t.fails_msg(format('select public.api_admin_prospect_restore(%L)', d4), 'PT404', 'ไม่พบรายการที่ถูกลบ', 'กู้คืนซ้ำไม่ได้');

  -- กู้คืนแล้วจะชนบริษัทที่อีกทีมดูแล -> ปฏิเสธ
  perform t.as_user('p7b1');
  r := public.api_prospect_create(jsonb_build_object('company', 'บริษัท เจ็ดเอ จำกัด', 'products', 'Group EB', 'status', 'New Business', 'probability', 0.5));
  perform t.as_user('p7admin');
  perform t.denied(format('select public.api_admin_prospect_restore(%L)', d1), 409, 'กู้คืนไม่ได้เมื่อบริษัทนี้มีทีมอื่นดูแลอยู่แล้ว');
  reset role;
  perform t.ok(t.trash_n(d1) = 1, 'ดีลที่กู้คืนไม่ได้ยังอยู่ในถังกู้คืน');

  -- เปลี่ยนชื่อทีม -> ดีลที่ลบยังผูกกับทีมเดิม
  perform t.x($q$update public.teams set name = 'T7A2' where id = 'P7A'$q$);
  perform t.ok(t.q(format('select team || ''/'' || (row->>''team'') from public.prospects_trash where id = %L', d1)) = 'T7A2/T7A2', 'เปลี่ยนชื่อทีม: ดีลที่ลบเปลี่ยนตาม');
  perform t.x($q$update public.teams set name = 'T7A' where id = 'P7A'$q$);

  -- รหัสดีลใหม่ไม่ชนรหัสที่อยู่ในถังกู้คืน
  seqv := t.q('select last_value from public.prospect_seq')::bigint + 1;
  v := 'P' || lpad(seqv::text, greatest(4, length(seqv::text)), '0');
  perform t.x(format($q$insert into public.prospects_trash(id, team, company, deleted_by, row) values (%L, 'T7C', 'จำลอง', 'p7admin', '{}')$q$, v));
  d5 := t.deal('p7c1', 'บริษัท รหัสใหม่ จำกัด');
  perform t.ok(d5 is not null and d5 <> v, 'รหัสดีลใหม่ข้ามรหัสที่อยู่ในถังกู้คืน');
  perform t.x(format('delete from public.prospects_trash where id = %L', v));

  -- เปลี่ยนเป็นบทบาทที่ไม่สังกัดทีมไม่ได้ ถ้ายังมีดีลเปิด
  perform t.as_user('p7admin');
  perform t.denied($q$select public.api_admin_update_user('p7c1', '{"role":"AVP","active":true,"modules":["budget","prospect"]}')$q$, 409, 'Sales ที่มีดีลเปิดเปลี่ยนเป็น Senior Manager ไม่ได้');
end $$;

do $$
declare r jsonb; x jsonb; a public.audit_log; n int; s numeric; s2 numeric;
begin
  -- ===== Budget: Admin เห็นทุกทีมแต่แก้ไม่ได้ =====
  perform t.as_user('p7admin');
  r := public.api_bgt_meta();
  perform t.ok(not (r->>'canTarget')::boolean and not (r->>'canEntry')::boolean and (r->>'canRank')::boolean and r->'manageTeams' = '[]'::jsonb
               and (select count(*) from jsonb_array_elements(r->'teams') e where e->>'team' in ('T7A', 'T7B', 'T7C')) = 3, 'Budget: Admin เห็นทุกทีม ไม่มีสิทธิ์ตั้งเป้า/บันทึกยอด');
  perform t.denied($q$select public.api_bgt_targets_save('{"year":"2033"}', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('team', 'T7C', 'product', 'Group EB', 'biz', 'NB', 'prem', t.m12(1), 'comm', t.m12(1)))))$q$, 403, 'Admin ตั้งเป้าทีมไม่ได้');
  perform t.denied($q$select public.api_bgt_actuals_save('{"team":"T7C","year":2033,"month":1,"rows":[{"memberId":"p7c1","nbPrem":1}]}')$q$, 403, 'Admin บันทึกยอดจริงไม่ได้');
  perform t.fails($q$select public.api_bgt_ind_targets_save('{"year":"2033","team":"T7C"}', '{"rows":[]}')$q$, 'PT403', 'Admin ตั้งเป้ารายบุคคลไม่ได้');
  perform t.fails('select public.api_bgt_clear_sample()', 'PT403', 'Admin ล้างข้อมูลตัวอย่าง Budget ไม่ได้');

  -- ===== Budget: Senior Manager ตั้งได้ทุกทีมในความรับผิดชอบ =====
  perform t.as_user('p7sm');
  r := public.api_bgt_meta();
  perform t.ok(r->'manageTeams' = '["T7A","T7B"]'::jsonb and (r->>'canTarget')::boolean and (r->>'canEntry')::boolean
               and (select jsonb_agg(e->>'team') from jsonb_array_elements(r->'teams') e) = '["T7A","T7B"]'::jsonb, 'Budget: Senior Manager เห็น/ตั้งได้ T7A, T7B');
  r := public.api_bgt_targets_save('{"year":"2033"}', jsonb_build_object('lines', jsonb_build_array(
         jsonb_build_object('team', 'T7A', 'product', 'Group EB', 'biz', 'NB', 'prem', t.m12(100), 'comm', t.m12(10)),
         jsonb_build_object('team', 'T7B', 'product', 'IL', 'biz', 'NB', 'prem', t.m12(50), 'comm', t.m12(5)))));
  perform t.ok(r->>'saved' = '2', 'Senior Manager ตั้งเป้าทีม T7A + T7B ได้');
  perform t.denied($q$select public.api_bgt_targets_save('{"year":"2033"}', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('team', 'T7C', 'product', 'Group EB', 'biz', 'NB', 'prem', t.m12(1), 'comm', t.m12(1)))))$q$, 403, 'Senior Manager ตั้งเป้าทีมนอกความรับผิดชอบไม่ได้');
  r := public.api_bgt_actuals_save(jsonb_build_object('team', 'T7A', 'year', 2033, 'month', 1, 'rows', jsonb_build_array(
         jsonb_build_object('memberId', 'p7a1', 'nbPrem', 80, 'nbComm', 8, 'remark', '', 'updatedAt', ''))));
  perform t.ok(r->>'saved' = '1', 'Senior Manager บันทึกยอดจริงทีม T7A ได้');
  r := public.api_bgt_ind_targets_save('{"year":"2033","team":"T7B"}', jsonb_build_object('rows', jsonb_build_array(jsonb_build_object('memberId', 'p7b1', 'prem', t.m12(20), 'comm', t.m12(2)))));
  perform t.ok(r is not null and r::text not like '%_error%', 'Senior Manager ตั้งเป้ารายบุคคลทีม T7B ได้');
  perform t.fails($q$select public.api_bgt_actuals('{"year":"2033","month":"1","team":"T7C"}')$q$, 'PT403', 'Senior Manager ดูยอดจริงทีมนอกความรับผิดชอบไม่ได้');

  perform t.as_user('p7mb');
  r := public.api_bgt_actuals_save(jsonb_build_object('team', 'T7B', 'year', 2033, 'month', 1, 'rows', jsonb_build_array(
         jsonb_build_object('memberId', 'p7b1', 'nbPrem', 40, 'nbComm', 4, 'remark', '', 'updatedAt', ''))));
  perform t.ok(r->>'saved' = '1', 'Manager ยังบันทึกยอดทีมตัวเองได้');
  perform t.as_user('p7ceo');
  r := public.api_bgt_targets_save('{"year":"2033"}', jsonb_build_object('lines', jsonb_build_array(
         jsonb_build_object('team', 'T7C', 'product', 'Group EB', 'biz', 'NB', 'prem', t.m12(30), 'comm', t.m12(3)))));
  perform t.ok(r->>'saved' = '1', 'CEO ตั้งเป้าทุกทีมได้');
  r := public.api_bgt_actuals_save(jsonb_build_object('team', 'T7C', 'year', 2033, 'month', 1, 'rows', jsonb_build_array(
         jsonb_build_object('memberId', 'p7c1', 'nbPrem', 25, 'nbComm', 2, 'remark', '', 'updatedAt', ''))));

  perform t.as_user('p7admin');
  r := public.api_bgt_actuals('{"year":"2033","month":"1","team":"T7C"}');
  perform t.ok(r->>'team' = 'T7C' and not (r->>'canEdit')::boolean and jsonb_array_length(r->'rows') >= 1, 'Admin ดูยอดจริงทีมใดก็ได้ (แก้ไม่ได้)');
  r := public.api_bgt_targets('{"year":"2033"}');
  perform t.ok((select count(*) from jsonb_array_elements(r->'lines') e where e->>'team' in ('T7A', 'T7B', 'T7C')) = 3, 'Admin ดูเป้าทุกทีมได้');

  -- ===== รวมยอดตามโครงสร้าง (ไม่นับซ้ำ) =====
  r := public.api_bgt_performance('{"year":"2033","month":"1","period":"month"}');
  perform t.ok(r->>'scope' = 'company' and r->'exec' is not null and r->'exec' <> 'null'::jsonb, 'Admin: ขอบเขตทั้งบริษัท + สรุปผู้บริหาร');
  x := t.row_of(r->'leaders', 'name', 'P7 SM');
  perform t.ok(x->'teams' = '["T7A","T7B"]'::jsonb and (x->>'budgetPrem')::numeric = 150 and (x->>'actualPrem')::numeric = 120 and (x->>'achPrem')::numeric = 80,
               'รวมยอดระดับ Senior Manager = ผลรวมของทีมที่ดูแล (เป้า 150 / ยอด 120 / 80%)');
  select coalesce(sum((e->>'budgetPrem')::numeric), 0), coalesce(sum((e->>'actualPrem')::numeric), 0) into s, s2 from jsonb_array_elements(r->'teams') e;
  perform t.ok(s = (r->'prem'->>'budget')::numeric and s2 = (r->'prem'->>'actual')::numeric, 'ผลรวมทุกทีม = ยอดรวมบริษัท (ไม่นับซ้ำ ไม่ตกหล่น)');
  x := t.row_of(r->'leaders', 'name', 'P7 CEO');
  perform t.ok(x->'teams' @> '["T7A","T7B","T7C"]'::jsonb and x->>'role' = 'VP' and (x->>'budgetPrem')::numeric = 180, 'ทีมที่มีผู้ดูแลหลายคน: แต่ละคนได้ยอดเต็มของทีมตน ไม่กระทบยอดบริษัท');
  x := t.row_of(r->'teams', 'team', 'T7A');
  perform t.ok(x->>'manager' = 'P7 Mgr A' and x->'leaders' ? 'P7 SM' and x->'leaders' ? 'P7 CEO', 'แถวทีมแสดง M และ VP/AVP ผู้ดูแล');

  perform t.as_user('p7sm');
  r := public.api_bgt_performance('{"year":"2033","month":"1","period":"month"}');
  perform t.ok(r->>'scope' = 'group' and (select jsonb_agg(e->>'team') from jsonb_array_elements(r->'teams') e) = '["T7A","T7B"]'::jsonb
               and (r->'prem'->>'budget')::numeric = 150 and (r->'prem'->>'actual')::numeric = 120 and r->'leaders' = '[]'::jsonb and r->'exec' = 'null'::jsonb,
               'Senior Manager: ยอดรวม = ทีมในความรับผิดชอบเท่านั้น');
  perform t.denied($q$select public.api_bgt_performance('{"year":"2033","month":"1","team":"T7C"}')$q$, 403, 'Senior Manager ดูผลงานทีมอื่นไม่ได้');
  r := public.api_bgt_performance('{"year":"2033","month":"1","team":"T7B"}');
  perform t.ok((r->'prem'->>'budget')::numeric = 50 and (r->'prem'->>'actual')::numeric = 40, 'Senior Manager เลือกดูทีมเดียวได้');

  perform t.as_user('p7ma');
  r := public.api_bgt_performance('{"year":"2033","month":"1","period":"month"}');
  perform t.ok(r->>'scope' = 'team' and (r->'prem'->>'budget')::numeric = 100 and (r->'prem'->>'actual')::numeric = 80, 'Manager: เฉพาะทีมตัวเอง');
  perform t.as_user('p7b1');
  r := public.api_bgt_performance('{"year":"2033","month":"1","period":"month"}');
  perform t.ok(r->>'scope' = 'self' and (r->'prem'->>'budget')::numeric = 20 and (r->'prem'->>'actual')::numeric = 40, 'Sales: เฉพาะของตัวเอง (เป้ารายบุคคล)');
  perform t.as_user('p7ceo');
  r := public.api_bgt_performance('{"year":"2033","month":"1","period":"month"}');
  perform t.ok(r->>'scope' = 'company' and t.row_of(r->'leaders', 'name', 'P7 SM') is not null, 'CEO เห็นรวมยอดตาม Senior Manager');

  -- ===== ลด Senior Manager -> ปลดออกจากทีมที่ดูแล =====
  perform t.as_user('p7admin');
  perform public.api_admin_update_user('p7sm2', '{"role":"AVP","active":true,"modules":["budget"],"viewTeams":["T7C"]}');
  perform public.api_admin_update_user('p7sm2', '{"role":"Sale Rep.","type":"Sale","team":"T7C","active":true,"modules":["budget"]}');
  reset role;
  perform t.ok(t.sm_of('T7C') = '', 'เลิกเป็น Senior Manager -> ทีมที่เคยดูแลไม่มีผู้ดูแล');
end $$;

do $$
declare x jsonb;
begin
  -- ===== สำรองข้อมูล: Admin ทำได้ และมีดีลที่ถูกลบ =====
  perform t.as_user('p7admin');
  x := public.api_admin_backup();
  reset role;
  perform t.ok(x->'data'->'tables' ? 'prospects_trash' and jsonb_array_length(x->'data'->'tables'->'prospects_trash') >= 1, 'Admin สำรองข้อมูลได้ (รวมดีลที่ถูกลบ)');
  perform t.as_user('p7sm');
  perform t.denied('select public.api_admin_backup()', 403, 'Senior Manager สำรองข้อมูลไม่ได้');
  reset role;
end $$;
