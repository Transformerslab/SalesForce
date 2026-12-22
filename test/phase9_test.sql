-- ทดสอบระยะที่ 9 (ข้อมูลตัวเลือกที่ Admin จัดการเอง: Division / Product / Type / ตำแหน่ง / บริษัทประกัน) -- รันต่อจาก phase1-8
do $$
declare r jsonb; x jsonb; a public.audit_log; pid text; tid text; n int; ls jsonb; y int := 2037;
begin
  reset role;
  perform t.user2('p9admin', 'P9 Admin', 'Admin', null, '{budget,prospect,admin}');
  perform t.user2('p9vp', 'P9 VP', 'VP', null, '{budget,prospect}');
  perform t.user2('p9vpadm', 'P9 VP Adm', 'VP', null, '{budget,prospect,admin}');
  insert into public.teams(id, name, division, product, active, ord) values ('P9A', 'T9A', 'TS', 'Group EB', true, 98) on conflict (id) do nothing;
  perform t.user2('p9m', 'P9 M', 'M', 'T9A', '{budget,prospect,admin}');
  perform t.user2('p9am', 'P9 AM', 'AM', 'T9A', '{budget,prospect}');
  perform t.user2('p9rep', 'P9 Rep', 'Sale Rep.', 'T9A', '{budget,prospect}');
  reset role;

  -- ===== ค่าเริ่มต้นเท่าเดิม =====
  perform t.as_user('p9admin');
  r := public.api_admin_master(); ls := r->'lists';
  perform t.ok((select jsonb_agg(e->>'name') from jsonb_array_elements(ls->'division') e) = '["TS","AC"]', 'Division เริ่มต้น TS, AC');
  perform t.ok((select jsonb_agg(e->>'name') from jsonb_array_elements(ls->'bgt_product') e) = '["Group EB","IL"]', 'Product ทีมเริ่มต้นเท่าเดิม');
  perform t.ok((select jsonb_agg(e->>'name') from jsonb_array_elements(ls->'p_product') e) = '["Group EB","CO-OP","IL","Family Club"]', 'Products Prospect เริ่มต้นเท่าเดิม');
  perform t.ok((select jsonb_agg(e->>'name') from jsonb_array_elements(ls->'type') e) = '["AE","Sale"]', 'Type เริ่มต้น AE, Sale');
  perform t.ok((select bool_and((e->>'fixed')::boolean) and count(*) = 5 from jsonb_array_elements(ls->'position') e), 'ตำแหน่งหลัก 5 ตำแหน่ง ปิด/ลบไม่ได้');
  perform t.ok(jsonb_array_length(ls->'insurer') >= 25, 'บริษัทประกันครบ');

  -- ===== สิทธิ์: เฉพาะ Admin =====
  foreach tid in array array['p9vp', 'p9vpadm', 'p9m', 'p9rep'] loop
    perform t.as_user(tid);
    perform t.ok((public.api_admin_master()->'_error'->>'status') = '403', tid || ': เปิดหน้าข้อมูลตัวเลือกไม่ได้');
    perform t.ok((public.api_admin_master_add('{"kind":"division","name":"HACK"}')->'_error'->>'status') = '403'
      and (public.api_admin_master_update('{"kind":"division","name":"TS","active":false}')->'_error'->>'status') = '403'
      and (public.api_admin_master_order('{"kind":"division","names":["AC","TS"]}')->'_error'->>'status') = '403'
      and (public.api_admin_master_delete('{"kind":"insurer","name":"GT"}')->'_error'->>'status') = '403', tid || ': เพิ่ม/ปิด/เรียง/ลบไม่ได้');
  end loop;
  reset role;
  perform t.ok(t.q($q$select count(*) from public.audit_log where action like 'MASTER_%' and result like 'DENIED(admin-only)%'$q$)::int >= 16, 'ความพยายามที่ถูกปฏิเสธบันทึกใน audit');
  perform t.ok(not has_function_privilege('anon', 'public.api_admin_master_add(jsonb)', 'execute') and not has_table_privilege('authenticated', 'public.master_items', 'select'), 'anon เรียกไม่ได้ และอ่านตารางตรงๆ ไม่ได้');

  -- ===== ตรวจชื่อ =====
  perform t.as_user('p9admin');
  perform t.fails($q$select public.api_admin_master_add('{"kind":"x","name":"A"}')$q$, 'PT400', 'ประเภทรายการผิดถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_master_add('{"kind":"division","name":"  "}')$q$, 'PT400', 'ชื่อว่างถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_master_add('{"kind":"division","name":"<b>"}')$q$, 'PT400', 'ชื่อมี < > ถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_master_add('{"kind":"division","name":"123456789012345678901"}')$q$, 'PT400', 'ชื่อยาวเกินถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_master_add('{"kind":"p_product","name":"all"}')$q$, 'PT400', 'ชื่อ All สงวนไว้ (ตัวกรองใช้)');
  perform t.fails($q$select public.api_admin_master_add('{"kind":"position","name":"admin","base":"VP"}')$q$, 'PT400', 'ตั้งตำแหน่งชื่อ Admin ไม่ได้');
  perform t.fails($q$select public.api_admin_master_add('{"kind":"insurer","name":"A/B"}')$q$, 'PT400', 'บริษัทประกันมี / ไม่ได้');
  perform t.fails($q$select public.api_admin_master_add('{"kind":"p_product","name":"group  eb"}')$q$, 'PT409', 'ชื่อซ้ำ (ไม่สนตัวพิมพ์/ช่องว่าง)');

  -- ===== Division + Product ของทีม =====
  r := public.api_admin_master_add('{"kind":"division","name":" New  Div "}');
  perform t.ok(r->'items' @> '[{"name":"New Div","active":true,"used":0}]', 'เพิ่ม Division ใหม่ (ตัดช่องว่างเกิน)');
  perform public.api_admin_master_add('{"kind":"bgt_product","name":"Motor"}');
  r := public.api_admin_teams();
  perform t.ok(r->'divisions' = '["TS","AC","New Div"]' and r->'products' = '["Group EB","IL","Motor"]', 'หน้าทีมเลือก Division/Product ใหม่ได้');
  r := public.api_admin_create_team('{"name":"T9N","division":"New Div","product":"Motor"}');
  tid := r->>'id';
  perform t.ok(tid is not null, 'สร้างทีมใน Division/Product ใหม่');
  perform t.fails($q$select public.api_admin_create_team('{"name":"T9Z","division":"ZZ"}')$q$, 'PT400', 'Division นอกรายการถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_create_team('{"name":"T9Z","product":"CO-OP"}')$q$, 'PT400', 'Product ของ Prospect ใช้กับทีมไม่ได้');
  perform t.ok((public.api_admin_master_delete('{"kind":"division","name":"New Div"}')->'_error'->>'status') = '409', 'ลบ Division ที่มีทีมใช้ไม่ได้');
  perform t.ok((public.api_admin_master_delete('{"kind":"bgt_product","name":"Motor"}')->'_error'->>'status') = '409', 'ลบ Product ที่มีทีมใช้ไม่ได้');

  -- เป้า Budget ใน Product ใหม่ + Executive Summary
  reset role;
  insert into public.team_access(user_id, team_id) select p.id, tm.id from public.profiles p, public.teams tm where p.username = 'p9vp' on conflict do nothing;
  perform t.as_user('p9vp');
  r := public.api_bgt_meta();
  perform t.ok(r->'productsActive' = '["Group EB","IL","Motor"]' and r->'divisions' @> '["New Div"]', 'Budget meta มี Product/Division ใหม่');
  r := public.api_bgt_targets_save(jsonb_build_object('year', y::text), jsonb_build_object('lines', jsonb_build_array(
    jsonb_build_object('team', 'T9N', 'product', 'Motor', 'biz', 'NB', 'prem', to_jsonb(array_fill(100, array[12])), 'comm', to_jsonb(array_fill(10, array[12]))),
    jsonb_build_object('team', 'T9A', 'product', 'Group EB', 'biz', 'NB', 'prem', to_jsonb(array_fill(200, array[12])), 'comm', to_jsonb(array_fill(20, array[12]))))));
  perform t.ok(r->'_error' is null, 'ตั้งเป้าใน Product ใหม่ได้');
  reset role; x := public._bgt_exec(y);
  perform t.ok(x->'divisions' = '["TS","AC","New Div"]' and (x->'nbrw'->0->'per') = '[2400,0,1200]' and (x->'nbrw'->0->>'total')::numeric = 3600, 'Executive Summary มีคอลัมน์ Division ใหม่ ยอดรวมถูกต้อง');
  perform t.ok(exists (select 1 from jsonb_array_elements(x->'products') e where e->>'label' = 'Motor — Premium' and (e->>'total')::numeric = 1200), 'Executive Summary มีแถว Product ใหม่');

  -- ปิดใช้: ใช้ใหม่ไม่ได้ ข้อมูลเดิมยังอยู่
  perform t.as_user('p9admin');
  perform public.api_admin_master_update('{"kind":"division","name":"New Div","active":false}');
  perform public.api_admin_master_update('{"kind":"bgt_product","name":"Motor","active":false}');
  perform t.fails($q$select public.api_admin_create_team('{"name":"T9Z","division":"New Div"}')$q$, 'PT400', 'Division ที่ปิดใช้ เลือกให้ทีมใหม่ไม่ได้');
  perform t.fails($q$select public.api_admin_update_team('P9A', '{"division":"New Div"}')$q$, 'PT400', 'ย้ายทีมเดิมเข้า Division ที่ปิดใช้ไม่ได้');
  r := public.api_admin_update_team(tid, '{"name":"T9N2","division":"New Div","product":"Motor"}');
  perform t.ok(r->>'name' = 'T9N2', 'ทีมที่ใช้ค่าที่ปิดแล้ว แก้ไขต่อได้');
  reset role; x := public._bgt_exec(y);
  perform t.ok(x->'divisions' @> '["New Div"]' and (x->'nbrw'->0->>'total')::numeric = 3600, 'ปิดใช้แล้วยอดเดิมยังอยู่ในรายงาน');
  x := public._bgt_exec(2039);
  perform t.ok(not (x->'divisions' @> '["New Div"]'), 'ปีที่ไม่มีเป้า: ไม่แสดง Division ที่ปิดใช้');
  perform t.as_user('p9vp');
  perform t.fails(format($q$select public.api_bgt_targets_save('{"year":"%s"}', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('team','T9A','product','Motor','biz','NB','prem',to_jsonb(array_fill(1,array[12])),'comm',to_jsonb(array_fill(1,array[12]))))))$q$, y), 'PT400', 'เพิ่มแถวเป้าใน Product ที่ปิดใช้ไม่ได้');
  r := public.api_bgt_meta();
  perform t.ok(r->'products' @> '["Motor"]' and not (r->'productsActive' @> '["Motor"]'), 'ตัวกรองยังเลือก Product ที่ปิดใช้ได้');

  -- ===== Products + บริษัทประกันของ Prospect =====
  perform t.as_user('p9admin');
  perform public.api_admin_master_add('{"kind":"p_product","name":"Travel"}');
  perform public.api_admin_master_add('{"kind":"insurer","name":"NEW INS"}');
  perform t.as_user('p9rep');
  r := public.api_prospects_meta();
  perform t.ok(r->'products' @> '["Travel"]' and r->'insurers' @> '["NEW INS"]', 'ฟอร์ม Prospect มีตัวเลือกใหม่');
  r := public.api_prospect_create(t.body('บริษัท เก้าหนึ่ง จำกัด', '') || '{"products":"Travel","insurerQuot":["NEW INS","AIA"]}');
  pid := coalesce(r->>'id', r->'item'->>'id');
  perform t.ok(pid is not null, 'สร้างดีลด้วย Product/บริษัทประกันใหม่');
  perform t.as_user('p9admin');
  perform t.ok((public.api_admin_master_delete('{"kind":"p_product","name":"Travel"}')->'_error'->>'status') = '409' and (public.api_admin_master_delete('{"kind":"insurer","name":"NEW INS"}')->'_error'->>'status') = '409', 'ลบตัวเลือกที่มีดีลใช้ไม่ได้');
  perform public.api_admin_master_update('{"kind":"p_product","name":"Travel","active":false}');
  perform public.api_admin_master_update('{"kind":"insurer","name":"NEW INS","active":false}');
  perform t.as_user('p9rep');
  r := public.api_prospects_meta();
  perform t.ok(not (r->'products' @> '["Travel"]') and r->'productsAll' @> '["Travel"]' and not (r->'insurers' @> '["NEW INS"]') and r->'insurersAll' @> '["NEW INS"]', 'ปิดใช้แล้วไม่อยู่ในตัวเลือก แต่ยังอยู่ในตัวกรอง');
  r := public.api_prospect_update(pid, t.body('บริษัท เก้าหนึ่ง จำกัด', 'แก้') || '{"products":"Travel","insurerQuot":["NEW INS","AIA"]}');
  perform t.ok(r->'_error' is null, 'ดีลเดิมที่ใช้ตัวเลือกที่ปิดแล้ว บันทึกต่อได้');
  perform t.fails_msg($q$select public.api_prospect_create(t.body('บริษัท เก้าสอง จำกัด', '') || '{"products":"Travel"}')$q$, 'PT400', 'ปิดใช้งานแล้ว', 'ดีลใหม่ใช้ Product ที่ปิดแล้วไม่ได้');
  perform t.fails_msg($q$select public.api_prospect_create(t.body('บริษัท เก้าสอง จำกัด', '') || '{"insurerQuot":["NEW INS"]}')$q$, 'PT400', 'ปิดใช้งานแล้ว', 'ดีลใหม่ใช้บริษัทประกันที่ปิดแล้วไม่ได้');
  -- ดีลในถังขยะยังนับว่าใช้อยู่
  perform t.as_user('p9m');
  perform public.api_prospect_delete(pid);
  perform t.as_user('p9admin');
  perform t.ok((public.api_admin_master_delete('{"kind":"p_product","name":"Travel"}')->'_error'->>'status') = '409' and (public.api_admin_master_delete('{"kind":"insurer","name":"NEW INS"}')->'_error'->>'status') = '409', 'ดีลที่ถูกลบ (กู้คืนได้) ยังกันไม่ให้ลบตัวเลือก');

  -- ===== Type =====
  perform public.api_admin_master_add('{"kind":"type","name":"Broker"}');
  r := public.api_admin_users();
  perform t.ok(r->'types' = '["AE","Sale","Broker"]', 'หน้าผู้ใช้มี Type ใหม่');
  r := public.api_admin_update_user('p9rep', '{"role":"Sale Rep.","type":"Broker","team":"T9A","active":true,"modules":["budget","prospect"]}');
  perform t.ok(r->>'type' = 'Broker', 'ตั้ง Type ใหม่ให้ผู้ใช้ได้');
  perform t.ok((public.api_admin_master_delete('{"kind":"type","name":"Broker"}')->'_error'->>'status') = '409', 'ลบ Type ที่มีผู้ใช้ไม่ได้');
  perform public.api_admin_master_update('{"kind":"type","name":"Broker","active":false}');
  r := public.api_admin_update_user('p9rep', '{"role":"Sale Rep.","type":"Broker","team":"T9A","active":true,"modules":["prospect"]}');
  perform t.ok(r->>'type' = 'Broker', 'Type ที่ปิดแล้ว: คนเดิมบันทึกต่อได้');
  perform t.fails_msg($q$select public.api_admin_update_user('p9am', '{"role":"AM","type":"Broker","team":"T9A","active":true,"modules":["prospect"]}')$q$, 'PT400', 'เลือก Type', 'Type ที่ปิดแล้ว: ตั้งให้คนใหม่ไม่ได้');

  -- ===== ตำแหน่ง =====
  perform t.fails($q$select public.api_admin_master_add('{"kind":"position","name":"Senior AM"}')$q$, 'PT400', 'ตำแหน่งใหม่ต้องเลือกสิทธิ์');
  perform t.fails($q$select public.api_admin_master_add('{"kind":"position","name":"Super","base":"Admin"}')$q$, 'PT400', 'ตำแหน่งใหม่ใช้สิทธิ์ Admin ไม่ได้');
  perform public.api_admin_master_add('{"kind":"position","name":"Senior AM","base":"AM"}');
  perform public.api_admin_master_add('{"kind":"position","name":"Director","base":"VP"}');
  r := public.api_admin_users();
  perform t.ok(r->'positions' @> '[{"name":"Senior AM","base":"AM"},{"name":"Director","base":"VP"},{"name":"Admin","base":"Admin"}]' and r->'roles' @> '["Admin","Senior AM","Director"]', 'Admin เห็นตำแหน่งใหม่ในรายการ');
  r := public.api_admin_update_user('p9am', '{"role":"Senior AM","type":"AE","team":"T9A","active":true,"modules":["budget","prospect"]}');
  perform t.ok(r->>'role' = 'AM' and r->>'position' = 'Senior AM', 'ตั้งตำแหน่งใหม่: สิทธิ์ AM แสดงชื่อ Senior AM');
  reset role; select * into a from public.audit_log where action = 'ADMIN_USER' and target = 'p9am' order by id desc limit 1;
  perform t.ok(a.detail like '%AM->Senior AM (สิทธิ์ AM)%', 'audit บันทึกตำแหน่งใหม่พร้อมสิทธิ์');
  perform t.as_user('p9am');
  r := public.api_me();
  perform t.ok(r->>'role' = 'AM' and r->>'position' = 'Senior AM', 'ผู้ใช้เห็นชื่อตำแหน่งของตัวเอง');
  r := public.api_prospects('{}');
  perform t.ok(not exists (select 1 from jsonb_array_elements(r->'items') e where e->>'sales' <> 'P9 AM'), 'Senior AM เห็นเฉพาะงานของตัวเองเหมือน AM');
  perform t.as_user('p9admin');
  r := public.api_admin_teams();
  perform t.ok(exists (select 1 from jsonb_array_elements(r->'teams') e, jsonb_array_elements(e->'members') m where m->>'id' = 'p9am' and m->>'position' = 'Senior AM'), 'หน้าทีมแสดงชื่อตำแหน่งใหม่');
  -- Director = สิทธิ์ VP: ไม่สังกัดทีม เห็นเฉพาะทีมที่ให้สิทธิ์
  r := public.api_admin_update_user('p9vp', '{"role":"Director","active":true,"modules":["budget","prospect"],"viewTeams":["T9A"]}');
  perform t.ok(r->>'role' = 'VP' and r->>'position' = 'Director' and r->'viewTeams' = '["T9A"]', 'Director ใช้สิทธิ์ VP กับทีมที่ให้');
  -- ผู้มีสิทธิ์ admin ที่ไม่ใช่ Admin แต่งตั้งตำแหน่งระดับสูงไม่ได้ แม้ผ่านชื่อใหม่
  perform t.as_user('p9m');
  r := public.api_admin_users();
  perform t.ok(r->'positions' @> '[{"name":"Senior AM"}]' and not (r->'positions' @> '[{"name":"Director"}]') and not (r->'roles' @> '["VP"]'), 'M ที่มีสิทธิ์ admin ไม่เห็นตำแหน่งระดับสูง');
  perform t.ok((public.api_admin_update_user('p9rep', '{"role":"Director","active":true,"modules":["prospect"]}')->'_error'->>'status') = '403', 'M ตั้ง Director ให้คนอื่นไม่ได้');
  perform t.ok((public.api_admin_update_user('p9m', '{"role":"Senior AM","type":"AE","team":"T9A","active":true,"modules":["budget","prospect","admin"]}')->'_error'->>'status') = '403', 'เปลี่ยนตำแหน่งตัวเองไม่ได้');
  -- ปิด/ลบตำแหน่ง
  perform t.as_user('p9admin');
  perform t.fails($q$select public.api_admin_master_update('{"kind":"position","name":"AM","active":false}')$q$, 'PT400', 'ปิดตำแหน่งหลักไม่ได้');
  perform t.fails($q$select public.api_admin_master_delete('{"kind":"position","name":"Sale Rep."}')$q$, 'PT400', 'ลบตำแหน่งหลักไม่ได้');
  perform t.ok((public.api_admin_master_delete('{"kind":"position","name":"Senior AM"}')->'_error'->>'status') = '409', 'ลบตำแหน่งที่มีผู้ใช้ไม่ได้');
  perform public.api_admin_master_update('{"kind":"position","name":"Senior AM","active":false}');
  r := public.api_admin_update_user('p9am', '{"role":"Senior AM","type":"AE","team":"T9A","active":true,"modules":["prospect"]}');
  perform t.ok(r->>'position' = 'Senior AM', 'ตำแหน่งที่ปิดแล้ว: คนเดิมบันทึกต่อได้');
  perform t.fails($q$select public.api_admin_update_user('p9rep', '{"role":"Senior AM","type":"AE","team":"T9A","active":true,"modules":["prospect"]}')$q$, 'PT400', 'ตำแหน่งที่ปิดแล้ว: ตั้งให้คนใหม่ไม่ได้');
  r := public.api_admin_update_user('p9am', '{"role":"AM","type":"AE","team":"T9A","active":true,"modules":["prospect"]}');
  perform t.ok(r->>'position' = 'AM', 'กลับมาใช้ตำแหน่งหลักได้');
  r := public.api_admin_master_delete('{"kind":"position","name":"Senior AM"}');
  perform t.ok(r->>'ok' = 'true' and not (r->'items' @> '[{"name":"Senior AM"}]'), 'ลบตำแหน่งที่ไม่มีคนใช้ได้');
  -- เปลี่ยน M ของทีม: ชื่อตำแหน่งพิเศษถูกล้างทั้งคู่
  perform public.api_admin_master_add('{"kind":"position","name":"Lead AM","base":"AM"}');
  perform public.api_admin_master_add('{"kind":"position","name":"Team Lead","base":"M"}');
  perform public.api_admin_update_user('p9am', '{"role":"Lead AM","type":"AE","team":"T9A","active":true,"modules":["prospect"]}');
  perform public.api_admin_update_user('p9m', '{"role":"Team Lead","type":"AE","team":"T9A","active":true,"modules":["prospect","budget"]}');
  perform t.fails($q$select public.api_admin_update_user('p9rep', '{"role":"Team Lead","type":"AE","team":"T9A","active":true,"modules":["prospect"]}')$q$, 'PT409', 'ทีมมี M ได้คนเดียว แม้ใช้ชื่อตำแหน่งใหม่');
  perform public.api_admin_team_manager('P9A', jsonb_build_object('userId','p9am','reason','ทดสอบ','eff',to_char(now() at time zone 'Asia/Bangkok','YYYY-MM')));
  reset role;
  perform t.ok((t.prof('p9am')).role = 'M' and (t.prof('p9am')).pos_name is null and (t.prof('p9m')).role = 'AM' and (t.prof('p9m')).pos_name is null, 'เปลี่ยน M แล้วตำแหน่งเป็น M / AM ปกติ');

  -- ===== เรียงลำดับ / ขั้นต่ำ 1 รายการ =====
  perform t.as_user('p9admin');
  r := public.api_admin_master_order('{"kind":"type","names":["Sale","Broker","AE"]}');
  perform t.ok((select jsonb_agg(e->>'name') from jsonb_array_elements(r->'items') e) = '["Sale","Broker","AE"]' and public.api_admin_users()->'types' = '["Sale","AE"]', 'เรียงลำดับ Type แล้วฟอร์มเรียงตาม');
  perform t.fails($q$select public.api_admin_master_order('{"kind":"type","names":["Sale","AE"]}')$q$, 'PT409', 'เรียงด้วยรายการไม่ครบถูกปฏิเสธ');
  perform public.api_admin_master_update('{"kind":"type","name":"AE","active":false}');
  perform t.fails($q$select public.api_admin_master_update('{"kind":"type","name":"Sale","active":false}')$q$, 'PT400', 'ปิดรายการสุดท้ายไม่ได้');
  perform public.api_admin_master_update('{"kind":"type","name":"AE","active":true}');
  perform t.fails($q$select public.api_admin_master_update('{"kind":"type","name":"NOPE","active":true}')$q$, 'PT404', 'รายการที่ไม่มีอยู่');

  -- ===== ลบบริษัทประกันที่ไม่ใช้ + ข้อมูลสำรอง =====
  perform public.api_admin_master_add('{"kind":"insurer","name":"TEMP INS"}');
  reset role; insert into public.import_ins_alias(key, value) values ('TMPINS', 'TEMP INS');
  perform t.as_user('p9admin');
  perform public.api_admin_master_delete('{"kind":"insurer","name":"TEMP INS"}');
  reset role;
  perform t.ok(not exists (select 1 from public.insurers where name = 'TEMP INS') and not exists (select 1 from public.import_ins_alias where value = 'TEMP INS'), 'ลบบริษัทประกันพร้อมชื่อที่จับคู่ไว้');
  perform t.as_user('p9admin');
  r := public.api_admin_backup();
  perform t.ok(jsonb_array_length(r->'data'->'tables'->'master_items') >= 14, 'ไฟล์สำรองมีข้อมูลตัวเลือก');
  reset role;
  perform t.ok(t.q($q$select count(distinct action) from public.audit_log where action in ('MASTER_ADD','MASTER_UPDATE','MASTER_ORDER','MASTER_DELETE') and result = 'OK'$q$) = '4', 'ทุกการแก้ไขบันทึกใน audit');
end $$;
