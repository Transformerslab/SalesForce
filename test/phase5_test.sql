-- ทดสอบระยะที่ 5 (นำเข้า Excel) -- รันต่อจาก phase1-4 (ใช้ helper t.* ของไฟล์เหล่านั้น) -- ข้อมูลสมมติทั้งหมด
-- ไฟล์ .xlsx ถูกอ่านในเบราว์เซอร์ ชุดนี้จึงส่ง "ข้อมูล Sheet ที่เบราว์เซอร์สกัดแล้ว" (sh) ให้ฟังก์ชันโดยตรง

create or replace function t.imp(un text, fn text, r jsonb, sh jsonb) returns jsonb language plpgsql as $$
declare x jsonb;
begin
  perform t.as_user(un);
  if fn = 'analyze' then x := public.api_admin_import_analyze(r, sh);
  else x := public.api_admin_import_commit(r, sh, 'ทดสอบ.xlsx'); end if;
  reset role;
  return x;
end $$;
create or replace function t.has(arr jsonb, needle text) returns boolean language sql immutable as $$
  select exists (select 1 from jsonb_array_elements_text(coalesce(arr, '[]')) x where position(needle in x) > 0)
$$;
create or replace function t.p5(co text) returns public.prospects language sql security definer as $$ select * from public.prospects where company = co order by seq limit 1 $$;
create or replace function t.prof(un text) returns public.profiles language sql security definer as $$ select * from public.profiles where username = un $$;
create or replace function t.prof_like(pat text) returns public.profiles language sql security definer as $$ select * from public.profiles where username like pat order by created_at desc, username limit 1 $$;

do $$
declare r jsonb; x jsonb; sh jsonb; rp jsonb; rb jsonb; sb jsonb; ra jsonb; sa jsonb; b1 int; b2 int; b3 int; bt int; ba int; p public.prospects; u public.profiles; n int; s text;
begin
  reset role;
  insert into public.teams(id, name, division, product, active, ord) values
    ('P5A', 'T5A', 'TS', 'Group EB', true, 80), ('P5B', 'T5B', 'AC', 'Group EB', true, 81), ('P5I', 'T5I', 'TS', 'IL', true, 82), ('P5X', 'T5X', 'TS', 'Group EB', false, 83)
  on conflict (id) do nothing;
  perform t.user2('p5ceo', 'P5 CEO', 'VP', null, '{budget,prospect,admin}');
  perform t.user2('p5ma', 'P5 Mgr A', 'M', 'T5A', '{budget,prospect}');
  perform t.user2('p5a1', 'P5 Sale One', 'Sale Rep.', 'T5A', '{budget,prospect}');
  perform t.user2('p5a2', 'P5 Sale Two', 'Sale Rep.', 'T5A', '{budget,prospect}');
  perform t.user2('p5b1', 'P5 Sale B', 'Sale Rep.', 'T5B', '{budget,prospect}');
  perform t.user2('p5noadm', 'P5 No Admin', 'Sale Rep.', 'T5B', '{prospect}');
  reset role;

  -- ===== ตัวช่วยอ่านค่าเซลล์ =====
  perform t.ok(public._imp_date('"15/03/2027"')->>'iso' = '2027-03-15', 'วันที่ dd/MM/yyyy');
  perform t.ok(public._imp_date('"5/3/2027"')->>'iso' = '2027-03-05', 'วันที่ d/M/yyyy');
  perform t.ok(public._imp_date('"2027-03-15"')->>'iso' = '2027-03-15', 'วันที่ yyyy-MM-dd');
  perform t.ok(public._imp_date('"15.03.2027"')->>'iso' = '2027-03-15', 'วันที่ dd.MM.yyyy');
  perform t.ok(public._imp_date('"5/3/27"')->>'iso' = '2027-03-05', 'วันที่ d/M/yy');
  perform t.ok(public._imp_date('"15/03/2027 10:20:30"')->>'iso' = '2027-03-15', 'วันที่มีเวลา');
  perform t.ok(public._imp_date('45658')->>'iso' = '2025-01-01', 'เลขวันที่ Excel (ตัวเลข)');
  perform t.ok(public._imp_date('"45658"')->>'iso' = '2025-01-01', 'เลขวันที่ Excel (ข้อความ)');
  perform t.ok(public._imp_date('"01/03/2570"')->>'iso' = '2027-03-01' and (public._imp_date('"01/03/2570"')->>'bud')::boolean, 'ปี พ.ศ. → ค.ศ.');
  perform t.ok(public._imp_date('"TBA"')->>'iso' = '' and public._imp_date('"TBA"')->>'err' is null, 'TBA = ไม่มีวันที่ (ไม่ใช่ error)');
  perform t.ok(public._imp_date('"31/02/2027"')->>'err' like 'วันที่ "31/02/2027" อ่านไม่ได้%', 'วันที่ไม่มีจริง → error');
  perform t.ok(public._imp_date('"2027-3-5"')->>'err' is not null, 'yyyy-M-d ไม่อยู่ในรูปแบบที่รับ');
  perform t.ok(public._imp_date('"01/01/1980"')->>'err' = 'ปี 1980 ผิดปกติ', 'ปีนอกช่วง 1990–2100');
  perform t.ok(public._imp_date('0')->>'err' like 'เลขวันที่%', 'เลขวันที่ 0 ไม่ถูกต้อง');
  perform t.ok(public._imp_num('"1,234.5"') = 1234.5 and public._imp_num('"-"') is null and public._imp_num('"abc"') is null and public._imp_num('12') = 12, 'อ่านตัวเลข (ตัด , และช่องว่าง)');
  perform t.ok(public._imp_txt('12.50') = '12.5' and public._imp_txt('"  a b "') = 'a b', 'ข้อความของเซลล์');
  perform t.ok(public._imp_canon('group  eb', array['Group EB', 'IL']) = 'Group EB' and public._imp_canon('GROUPEB', array['Group EB']) = 'Group EB', 'เทียบค่าในรายการ');
  perform t.ok(public._imp_team(' t 5a ') = 'T5A', 'ชื่อทีม (ไม่สนช่องว่าง/ตัวพิมพ์)');

  -- ===== สิทธิ์ =====
  rp := '{"kind":"prospect","sheet":"S","headerRow":1,"mapping":{"team":"A","company":"B","products":"C","status":"D","sales":"E","effDate":"F","members":"G","estPremium":"H","commPct":"I","probability":"J","insurerQuot":"K","insurer":"L","remark":"M","month":"N"}}';
  perform t.as_user('p5noadm');
  perform t.denied($q$select public.api_admin_import_analyze('{}', null)$q$, 403, 'ไม่มีสิทธิ์ admin: ตรวจไฟล์ไม่ได้');
  perform t.denied($q$select public.api_admin_import_commit('{"confirm":true}', null, 'x.xlsx')$q$, 403, 'ไม่มีสิทธิ์ admin: นำเข้าไม่ได้');
  perform t.denied($q$select public.api_admin_import_batches()$q$, 403, 'ไม่มีสิทธิ์ admin: ดูประวัตินำเข้าไม่ได้');
  perform t.denied($q$select public.api_admin_import_event('{"event":"upload","fileName":"a.xlsx"}')$q$, 403, 'ไม่มีสิทธิ์ admin: บันทึกอัปโหลดไม่ได้');
  perform t.denied($q$select public.api_admin_import_rollback(1)$q$, 403, 'ไม่มีสิทธิ์ admin: ย้อนไม่ได้');
  perform t.denied($q$select public.api_admin_import_clear_sample()$q$, 403, 'ไม่มีสิทธิ์ admin: ล้างตัวอย่างไม่ได้');
  reset role;
  perform t.as_user(null);
  perform t.fails($q$select public.api_admin_import_analyze('{}', null)$q$, '42501', 'anon เรียกไม่ได้');
  perform t.fails($q$select public._imp_analyze('{}', null)$q$, '42501', 'ฟังก์ชันภายในเรียกไม่ได้');
  reset role;

  -- ===== บันทึกเหตุการณ์ (อัปโหลด/อ่านไม่ได้/ยกเลิก) =====
  perform t.as_user('p5ceo');
  x := public.api_admin_import_event('{"event":"upload","fileName":"ไฟล์\u0001ทดสอบ.xlsx","sheets":2,"kb":12}');
  reset role;
  perform t.ok(t.audit_last('IMPORT_UPLOAD') = 'ไฟล์ทดสอบ.xlsx | OK | 2 sheets, 12 KB (อ่านในเบราว์เซอร์เท่านั้น ไม่ได้อัปโหลดไฟล์)', 'บันทึกอัปโหลด (ตัดอักขระควบคุม)');
  perform t.as_user('p5ceo');
  x := public.api_admin_import_event('{"event":"reject","fileName":"bad.xlsx","reason":"ไม่ใช่ไฟล์ .xlsx"}');
  x := public.api_admin_import_event('{"event":"cancel","fileName":"bad.xlsx"}');
  reset role;
  perform t.ok(t.audit_last('IMPORT_UPLOAD') = 'bad.xlsx | REJECTED | ไฟล์อ่านไม่ได้: ไม่ใช่ไฟล์ .xlsx', 'บันทึกไฟล์อ่านไม่ได้');
  perform t.ok(t.audit_last('IMPORT_CANCEL') = 'bad.xlsx | OK | ยกเลิก/ทิ้งไฟล์', 'บันทึกยกเลิก');
  perform t.as_user('p5ceo');
  perform t.fails($q$select public.api_admin_import_event('{"event":"x"}')$q$, 'PT400', 'เหตุการณ์ไม่รู้จัก');
  reset role;

  -- ===== ตรวจโครงสร้างคำขอ =====
  x := t.imp('p5ceo', 'analyze', '{"kind":"x"}', null);
  perform t.ok(x->'blocking' = '["ชนิดข้อมูลที่นำเข้าไม่ถูกต้อง"]' and not (x->>'canCommit')::boolean, 'ชนิดข้อมูลผิด');
  x := t.imp('p5ceo', 'analyze', rp, null);
  perform t.ok(x->'blocking' = '["ไม่พบ Sheet ที่เลือก"]', 'ไม่พบ Sheet');
  x := t.imp('p5ceo', 'analyze', rp, '{"error":true}');
  perform t.ok(t.has(x->'blocking', 'อ่าน Sheet นี้ไม่ได้'), 'Sheet อ่านไม่ได้');
  x := t.imp('p5ceo', 'analyze', rp, '{"hdr":false,"rows":[]}');
  perform t.ok(t.has(x->'blocking', 'ระบุแถวหัวตารางไม่ถูกต้อง'), 'แถวหัวตารางว่าง');
  x := t.imp('p5ceo', 'analyze', rp - 'headerRow' || '{"headerRow":0}', '{"hdr":true,"rows":[]}');
  perform t.ok(t.has(x->'blocking', 'ระบุแถวหัวตารางไม่ถูกต้อง'), 'แถวหัวตาราง 0');
  x := t.imp('p5ceo', 'analyze', jsonb_set(rp, '{mapping}', '{"team":"A","company":"B"}'), '{"hdr":true,"rows":[]}');
  perform t.ok(t.has(x->'blocking', 'ยังไม่ได้แมปคอลัมน์ "Products"') and t.has(x->'blocking', 'ยังไม่ได้แมปคอลัมน์ "% Probability"') and jsonb_array_length(x->'blocking') = 4, 'คอลัมน์บังคับที่ยังไม่ได้แมป');
  x := t.imp('p5ceo', 'analyze', rp, '{"hdr":true,"rows":[]}');
  perform t.ok(t.has(x->'blocking', 'ไม่พบแถวข้อมูลใต้หัวตาราง'), 'ไม่มีแถวข้อมูล');

  -- ===== Prospect: ไฟล์ตัวอย่าง (สมมติ) =====
  sh := $j${"hdr":true,"pre":["Prospect ปี 2027"],"rows":[
    [2, {"A":"T5A","B":"บริษัท ห้าเอ  จำกัด","C":"group eb","D":"New Business","E":"P5 Sale One","F":"15/03/2027","G":10,"H":"1,000","I":15,"J":"50%","K":"MTL / gen","L":"MTL","M":"โทรนัด","N":"3"}],
    [3, {"A":" t5a ","B":"Co Two","C":"CO-OP","D":"renew business","E":"Unknown Person","F":46000,"G":"","H":2000.5,"I":0.1,"J":0.75,"K":"NewIns Co"}],
    [4, {"A":"T5A","B":"Bad Product","C":"XYZ","D":"New Business","E":"P5 Sale One","J":0}],
    [5, {"B":"No Team Co","C":"IL"}],
    [6, {"A":"T5A","B":"Bad Prob","C":"IL","D":"New Business","E":"P5 Sale One","J":0.3}],
    [7, {"A":"T5A","B":"บริษัท พุทธศักราช จำกัด","C":"IL","D":"New Business","E":"p5  sale  one","F":"01/03/2570","J":1}],
    [8, {"A":"T5X","B":"Closed Team Co","C":"IL","D":"New Business","E":"P5 Sale B","J":0}],
    [9, {"A":"T5Z","B":"Ghost Team Co","C":"IL","D":"New Business","E":"P5 Sale B","J":0}],
    [10, {"A":"T5B","B":"Special Co","C":"IL","D":"New Business","E":"Special","F":"","J":"25","N":""}],
    [11, {"A":"T5A","B":"Bad Date","C":"IL","D":"New Business","E":"P5 Sale One","F":"32/13/2027","J":0}],
    [12, {"A":"T5A","B":"Big Comm","C":"IL","D":"New Business","E":"P5 Sale One","I":250,"J":0}],
    [13, {"C":"IL"}]
  ]}$j$;
  x := t.imp('p5ceo', 'analyze', rp, sh);
  perform t.ok((x->'counts'->>'read')::int = 11 and (x->'counts'->>'valid')::int = 4 and (x->'errors'->>'total')::int = 7, 'Prospect: นับแถวที่อ่าน/ผ่าน/ผิด');
  perform t.ok(x->'errors'->'items'->0 = '{"row":4,"message":"Products \"XYZ\" ไม่อยู่ในรายการ (Group EB / CO-OP / IL / Family Club)"}', 'error: Products ไม่อยู่ในรายการ');
  perform t.ok(x->'errors'->'items' @> '[{"row":5,"message":"ไม่มีค่าในคอลัมน์ Team (ข้ามแถว)"}]', 'error: ไม่มีทีม');
  perform t.ok(x->'errors'->'items' @> '[{"row":6,"message":"% Probability 30% ต้องเป็น 0/25/50/75/100"}]', 'error: % Probability ผิดค่า');
  perform t.ok(x->'errors'->'items' @> '[{"row":8,"message":"ทีม T5X ถูกปิดใช้งาน"}]' and x->'errors'->'items' @> '[{"row":9,"message":"ไม่รู้จักทีม \"T5Z\""}]', 'error: ทีมปิด/ไม่รู้จัก');
  perform t.ok(x->'errors'->'items' @> '[{"row":11}]' and x->'errors'->'items' @> '[{"row":12,"message":"Comm. % ต้องอยู่ระหว่าง 0–100%"}]', 'error: วันที่ผิด / Comm เกิน');
  perform t.ok(t.has(x->'blocking', 'มี 7 แถวที่อ่านไม่ผ่าน') and t.has(x->'blocking', 'มีชื่อเซลส์ที่ยังจับคู่ไม่ได้ 2 แถว (2 ชื่อ)') and t.has(x->'blocking', 'มีชื่อบริษัทประกันที่ต้องยืนยัน 1 ชื่อ'), 'blocking: แถวผิด + เซลส์ + บริษัทประกัน');
  perform t.ok(x->'insurers'->'unresolved'->0->>'key' = 'NEWINS CO' and x->'insurers'->'unresolved'->0->>'useFile' = 'NewIns Co' and (x->'insurers'->>'autoMerged')::int = 1, 'บริษัทประกัน: ต้องยืนยันชื่อใหม่ / รวม "gen" อัตโนมัติ');
  perform t.ok(x->'owners'->'unresolved' @> '[{"key":"unknown person","name":"Unknown Person","count":1,"teams":["T5A"]}]'
               and x->'owners'->'unresolved' @> '[{"key":"special","teams":["T5B"]}]', 'เซลส์ที่จับคู่ไม่ได้ (พร้อมทีม)');
  perform t.ok((select bool_and(e->>'team' = 'T5A') from jsonb_array_elements(x->'owners'->'unresolved'->0->'suggestions') e)
               and jsonb_array_length(x->'owners'->'unresolved'->0->'suggestions') = 3, 'ตัวเลือกเจ้าของ = Member/Manager ของทีมที่พบ');
  perform t.ok(x->'warnings' @> '[{"code":"team_norm"}]' and x->'warnings' @> '[{"code":"buddhist","rows":[7]}]' and x->'warnings' @> '[{"code":"comm_gt1","rows":[2]}]'
               and x->'warnings' @> '[{"code":"special"}]' and x->'warnings' @> '[{"code":"won_no_insurer","rows":[7]}]' and x->'warnings' @> '[{"code":"quote_split","rows":[2]}]', 'คำเตือนแบบกลุ่ม');
  perform t.ok(x->'warnings'->0->>'code' = 'year_mismatch' and x->'warnings'->0->>'message' like 'ไฟล์ระบุปี 2027 แต่ Eff. Date ของ 1 แถวเป็นปี 2025%', 'เตือนปีของไฟล์ไม่ตรง');
  perform t.ok(x->'fileSummary' = '{"team":{"T5A":3,"T5B":1},"product":{"IL":2,"CO-OP":1,"Group EB":1},"status":{"New Business":3,"Renew Business":1},"probability":{"25%":1,"50%":1,"75%":1,"100%":1}}', 'สรุปไฟล์');
  perform t.ok(x->'counts'->>'toAdd' = '4' and not (x->>'canCommit')::boolean, 'ยังนำเข้าไม่ได้ (ดีลที่ยังไม่มีเจ้าของ)');
  -- ยืนยันการแมป: ชื่อใหม่ = สร้างบัญชีรอเปิดใช้, Special = Manager ของทีม, ชื่อบริษัทประกันใหม่
  r := rp || '{"skipErrors":true,"ownerMap":{"unknown person":"__new__","special":"__manager__"},"insurerMap":{"NEWINS CO":"NewIns"}}';
  x := t.imp('p5ceo', 'analyze', r, sh);
  perform t.ok(x->'blocking' = '["มีชื่อเซลส์ที่ยังจับคู่ไม่ได้ 1 แถว (1 ชื่อ) — ต้องเลือกเจ้าของก่อนยืนยัน (ห้ามนำเข้าดีลที่ไม่มีเจ้าของ)"]', 'ทีม T5B ไม่มี Manager → Special ยังจับคู่ไม่ได้');
  r := jsonb_set(r, '{ownerMap,special}', '"p5b1"');
  x := t.imp('p5ceo', 'analyze', r, sh);
  perform t.ok((x->>'canCommit')::boolean and x->'counts'->>'toAdd' = '4' and x->'owners'->'willCreate' = '[{"name":"Unknown Person","team":"T5A"}]'
               and x->'insurers'->'newNames' = '["NewIns"]', 'ยืนยันแล้ว: นำเข้าได้ 4 ดีล / บัญชีใหม่ 1 / บริษัทประกันใหม่ 1');
  perform t.as_user('p5ceo');
  perform t.fails_msg(format('select public.api_admin_import_commit(%L, %L, %L)', r, sh, 'f.xlsx'), 'PT400', 'ต้องกดยืนยัน', 'นำเข้าต้องกดยืนยัน');
  reset role;
  x := t.imp('p5ceo', 'commit', r || '{"confirm":true}', sh);
  b1 := (x->>'batchId')::int;
  perform t.ok(b1 is not null and x->>'added' = '4' and x->>'updated' = '0' and x->>'rejected' = '7' and x->>'newUsers' = '1' and x->'newInsurers' = '["NewIns"]', 'นำเข้า Prospect สำเร็จ');
  p := t.p5('บริษัท ห้าเอ จำกัด');
  perform t.ok(p.id is not null and p.team = 'T5A' and p.products = 'Group EB' and p.month = '3' and p.eff_date = date '2027-03-15' and p.members = 10 and p.est_premium = 1000
               and p.comm_pct = 0.15 and p.probability = 0.5 and p.insurer_quot = array['MTL','GEN'] and p.insurer = 'MTL' and p.remark = 'โทรนัด' and p.sales = 'P5 Sale One'
               and p.owner_id = (t.prof('p5a1')).id and p.updated_by = 'นำเข้า #' || b1 and p.batch = b1, 'ค่าดีลที่นำเข้า (ชื่อบริษัทตัดช่องว่างซ้ำ / แปลงค่า)');
  perform t.ok(t.last_ph(p.id) = 'P5 CEO: นำเข้าจาก Excel (batch #' || b1 || ')', 'ประวัติดีล: นำเข้าจาก Excel');
  p := t.p5('Co Two');
  u := t.prof_like('imp.unknown-person.t5a%');
  perform t.ok(u.id is not null and u.placeholder and not u.active and not u.pending and u.role = 'Sale Rep.' and u.team = 'T5A' and u.name = 'Unknown Person'
               and u.modules = array['budget','prospect'], 'สร้างบัญชีรอเปิดใช้ (placeholder) ให้ชื่อใหม่');
  perform t.ok(p.owner_id = u.id and p.sales = 'Unknown Person' and p.status = 'Renew Business' and p.products = 'CO-OP' and p.month = '12' and p.eff_date = date '2025-12-09'
               and p.insurer_quot = array['NewIns'] and p.insurer is null and p.est_premium = 2000.5, 'ดีลของบัญชีใหม่ + ชื่อบริษัทประกันที่ยืนยัน');
  perform t.ok(t.q($q$select count(*) from public.member_history h join public.profiles p on p.id = h.user_id where p.username like 'imp.unknown-person.t5a%'$q$) = '1', 'บัญชีใหม่มีประวัติสมาชิกทีม');
  perform t.ok(t.q($q$select count(*) from public.audit_log where action = 'REGISTER' and target like 'imp.%'$q$) = '0', 'บัญชีใหม่ไม่ถูกบันทึกเป็นการสมัคร');
  p := t.p5('Special Co');
  perform t.ok(p.owner_id = (t.prof('p5b1')).id and p.sales = 'P5 Sale B' and p.month = 'TBA' and p.probability = 0.25, 'Special → เจ้าของที่เลือก / ไม่มีวันที่ = TBA');
  p := t.p5('บริษัท พุทธศักราช จำกัด');
  perform t.ok(p.owner_id = (t.prof('p5a1')).id and p.eff_date = date '2027-03-01' and p.probability = 1, 'จับคู่ชื่อเซลส์ (ไม่สนตัวพิมพ์/ช่องว่าง) + ปี พ.ศ.');
  perform t.ok(t.q($q$select value from public.import_ins_alias where key = 'NEWINS CO'$q$) = 'NewIns' and t.q($q$select count(*) from public.insurers where name = 'NewIns'$q$) = '1', 'จำชื่อบริษัทประกันที่ยืนยัน');
  perform t.ok(t.q($q$select value from public.import_owner_map where key = 'unknown person|T5A'$q$) like 'imp.unknown-person.t5a%'
               and t.q($q$select value from public.import_owner_map where key = 'special'$q$) = 'p5b1', 'จำการจับคู่เซลส์');
  perform t.ok(t.audit_last('IMPORT_COMMIT') = 'ทดสอบ.xlsx | OK | batch #' || b1 || ' prospect: เพิ่ม 4 อัปเดต 0 ข้าม 0; ผู้ใช้ใหม่ 1; บริษัทประกันใหม่ 1', 'audit: IMPORT_COMMIT');

  -- นำเข้าไฟล์เดิมซ้ำ: จำการจับคู่ได้ และข้ามดีลซ้ำ
  r := rp || '{"skipErrors":true}';
  x := t.imp('p5ceo', 'analyze', r, sh);
  perform t.ok((x->>'canCommit')::boolean and x->'counts'->>'duplicates' = '4' and x->'counts'->>'skippedDuplicates' = '4' and x->'counts'->>'toAdd' = '0'
               and jsonb_array_length(x->'owners'->'unresolved') = 0 and jsonb_array_length(x->'insurers'->'unresolved') = 0, 'ไฟล์เดิมซ้ำ: จำชื่อได้ ดีลซ้ำถูกข้าม');
  x := t.imp('p5ceo', 'commit', r || '{"confirm":true}', sh);
  perform t.ok(x->'batchId' = 'null' and x->>'added' = '0' and x->>'skipped' = '4', 'ไม่มีอะไรเปลี่ยน → ไม่สร้าง batch');
  x := t.imp('p5ceo', 'analyze', r || '{"dupMode":"reject"}', sh);
  perform t.ok(t.has(x->'blocking', 'โหมด "ปฏิเสธ": พบดีลซ้ำ 4 แถว') and x->'errors'->'items' @> '[{"row":2,"message":"ซ้ำกับดีลที่มีอยู่แล้ว (โหมดปฏิเสธ)"}]', 'โหมดปฏิเสธดีลซ้ำ');
  -- โหมดอัปเดต: เปลี่ยนเบี้ยของแถวแรก
  sh := jsonb_set(sh, '{rows,0,1,H}', '5000');
  x := t.imp('p5ceo', 'analyze', r || '{"dupMode":"update"}', sh);
  perform t.ok(x->'counts'->>'toUpdate' = '1' and x->'counts'->>'skippedDuplicates' = '3' and x->'counts'->>'toAdd' = '0', 'โหมดอัปเดต: อัปเดตเฉพาะดีลที่ค่าต่าง');
  x := t.imp('p5ceo', 'commit', r || '{"dupMode":"update","confirm":true}', sh);
  b2 := (x->>'batchId')::int;
  p := t.p5('บริษัท ห้าเอ จำกัด');
  perform t.ok(b2 = b1 + 1 and x->>'updated' = '1' and p.est_premium = 5000 and p.batch = b2 and p.updated_by = 'นำเข้า #' || b2
               and t.last_ph(p.id) = 'P5 CEO: อัปเดตจากการนำเข้า Excel (batch #' || b2 || ')', 'อัปเดตดีลเดิม + ประวัติ');
  -- ย้อน batch แรกไม่ได้ เพราะดีลถูก batch ที่ 2 แก้ต่อ
  perform t.as_user('p5ceo');
  x := public.api_admin_import_rollback(b1);
  reset role;
  perform t.ok((x->'_error'->>'status')::int = 409 and x->'_error'->>'message' = 'ย้อนไม่ได้: มี 1 รายการถูกแก้ไขหรือลบหลังการนำเข้า (ย้อนได้เฉพาะเมื่อยังไม่ถูกแก้ต่อ)', 'ย้อนไม่ได้เมื่อแถวถูกแก้ต่อ');
  perform t.ok(t.audit_last('IMPORT_ROLLBACK') = '#' || b1 || ' | BLOCKED | 1 แถวถูกแก้ไข/ลบหลังนำเข้า', 'audit: ย้อนไม่ได้');
  -- ย้อน batch 2 → คืนค่าเดิม และประวัติการอัปเดตหายไป
  perform t.as_user('p5ceo');
  x := public.api_admin_import_rollback(b2);
  reset role;
  p := t.p5('บริษัท ห้าเอ จำกัด');
  perform t.ok(x = '{"removed":0,"restored":1}' and p.est_premium = 1000 and p.batch = b1 and p.updated_by = 'นำเข้า #' || b1
               and t.last_ph(p.id) = 'P5 CEO: นำเข้าจาก Excel (batch #' || b1 || ')', 'ย้อน batch อัปเดต: คืนค่าเดิม');
  perform t.as_user('p5ceo');
  perform t.fails_msg(format('select public.api_admin_import_rollback(%s)', b2), 'PT409', 'ถูกย้อนไปแล้ว', 'ย้อนซ้ำไม่ได้');
  perform t.fails_msg('select public.api_admin_import_rollback(99999)', 'PT404', 'ไม่พบ', 'ย้อน batch ที่ไม่มี');
  x := public.api_admin_import_batches();
  reset role;
  perform t.ok(x->'batches'->0->>'id' = b2::text and (x->'batches'->0->>'rolledBack')::boolean and x->'batches'->0->>'rolledBackAt' <> '' and x->'batches'->1->>'by' = 'P5 CEO'
               and x->'batches'->1->>'fileName' = 'ทดสอบ.xlsx' and x->'batches'->1->>'added' = '4' and x->'batches'->1->>'newUsers' = '1' and x->'batches'->1->'newInsurers' = '["NewIns"]', 'รายการ batch');
  -- แก้ดีลของ batch แรกหลังนำเข้า → ย้อนไม่ได้
  p := t.p5('Co Two');
  perform t.x(format($q$update public.prospects set updated_at = now() + interval '1 second' where id = %L$q$, p.id));
  perform t.as_user('p5ceo');
  x := public.api_admin_import_rollback(b1);
  reset role;
  perform t.ok((x->'_error'->>'status')::int = 409, 'ดีลถูกแก้หลังนำเข้า → ย้อนไม่ได้');
  perform t.x(format($q$update public.prospects set updated_at = (select stamp from public.import_batches where id = %s) where id = %L$q$, b1, p.id));

  -- batch ที่ 3: ชื่อเซลส์ซ้ำกับคนทีมอื่น → สร้างบัญชีใหม่ชื่อไม่ซ้ำ, แล้วย้อนได้ทั้งหมด
  sh := $j${"hdr":true,"rows":[[2, {"A":"T5B","B":"Rollback Co","C":"IL","D":"New Business","E":"P5 Sale One","J":0,"L":"Brand New Insurer"}]]}$j$;
  r := rp || '{"ownerMap":{"p5 sale one":"__new__"},"insurerMap":{"BRAND NEW INSURER":"Brand New Insurer"}}';
  x := t.imp('p5ceo', 'commit', r || '{"confirm":true}', sh);
  b3 := (x->>'batchId')::int;
  u := t.prof_like('imp.p5-sale-one.t5b%');
  perform t.ok(b3 is not null and u.name = 'P5 Sale One (T5B)' and u.team = 'T5B' and (t.p5('Rollback Co')).owner_id = u.id and (t.p5('Rollback Co')).sales = 'P5 Sale One (T5B)',
               'ชื่อบัญชีใหม่ซ้ำผู้ใช้อื่น → เติมชื่อทีม');
  perform t.as_user('p5ceo');
  x := public.api_admin_import_rollback(b3);
  reset role;
  perform t.ok(x = '{"removed":1,"restored":0}' and (t.p5('Rollback Co')).id is null and (t.prof(u.username)).id is null
               and t.q(format('select count(*) from auth.users where id = %L', u.id)) = '0'
               and t.q($q$select count(*) from public.insurers where name = 'Brand New Insurer'$q$) = '0'
               and t.q($q$select count(*) from public.import_ins_alias where value = 'Brand New Insurer'$q$) = '0'
               and t.q($q$select count(*) from public.import_owner_map where key = 'p5 sale one|T5B'$q$) = '0', 'ย้อน batch: ลบดีล + บัญชีใหม่ + บริษัทประกันใหม่');
  perform t.ok(t.audit_last('IMPORT_ROLLBACK') = '#' || b3 || ' | OK | prospect: ลบ 1 แถว, คืนค่าเดิม 0 แถว', 'audit: IMPORT_ROLLBACK');
  -- ย้อน batch แรก (ดีลยังไม่ถูกแก้แล้ว): บัญชีใหม่ถูกลบ, ชื่อบริษัทประกัน NewIns ถูกลบ
  perform t.as_user('p5ceo');
  x := public.api_admin_import_rollback(b1);
  reset role;
  perform t.ok(x = '{"removed":4,"restored":0}' and (t.p5('Co Two')).id is null and (t.prof_like('imp.unknown-person.t5a%')).id is null
               and t.q($q$select count(*) from public.insurers where name = 'NewIns'$q$) = '0', 'ย้อน batch แรกได้เมื่อไม่มีการแก้ต่อ');
  -- นำเข้าล้มเหลวกลางทาง → ไม่มีอะไรเปลี่ยน (ทั้งหมดหรือไม่เลย)
  n := t.q('select count(*) from public.prospects')::int;
  perform t.x($q$alter table public.prospects add constraint p5_test_block check (company <> 'Fail Co Two')$q$);
  sh := $j${"hdr":true,"rows":[[2, {"A":"T5A","B":"Fail Co One","C":"IL","D":"New Business","E":"P5 Sale One","J":0}],[3, {"A":"T5A","B":"Fail Co Two","C":"IL","D":"New Business","E":"P5 Sale One","J":0}]]}$j$;
  x := t.imp('p5ceo', 'commit', rp || '{"confirm":true}', sh);
  perform t.x('alter table public.prospects drop constraint p5_test_block');
  perform t.ok((x->'_error'->>'status')::int = 500 and x->'_error'->>'message' like 'นำเข้าไม่สำเร็จ — ไม่มีข้อมูลถูกเปลี่ยน%' and t.q('select count(*) from public.prospects')::int = n
               and t.audit_last('IMPORT_COMMIT') like 'ทดสอบ.xlsx | FAILED(rolled back) |%', 'นำเข้าล้มเหลว → ย้อนทั้งหมด + audit FAILED');
  x := t.imp('p5ceo', 'commit', rp || '{"confirm":true}', '{"hdr":true,"rows":[]}');
  perform t.ok((x->'_error'->>'status')::int = 409 and x->'_error'->>'message' like 'ยังนำเข้าไม่ได้: ไม่พบแถวข้อมูล%' and x->'_error'->'report'->>'kind' = 'prospect'
               and t.audit_last('IMPORT_COMMIT') like 'ทดสอบ.xlsx | BLOCKED |%', 'นำเข้าทั้งที่ยังมีปัญหา → 409 + รายงาน + audit BLOCKED');

  -- ===== เป้า (Target) =====
  rb := '{"kind":"target","sheet":"S","headerRow":1,"year":2032,"metric":"prem","mapping":{"team":"A","product":"B","biz":"C","m1":"D","m2":"E","m3":"F","m4":"G","m5":"H","m6":"I","m7":"J","m8":"K","m9":"L","m10":"M","m11":"N","m12":"O","annual":"P"}}';
  x := t.imp('p5ceo', 'analyze', rb - 'year' - 'metric' || '{"year":2050}', '{"hdr":true,"rows":[]}');
  perform t.ok(t.has(x->'blocking', 'ต้องระบุปี (2024–2040)') and t.has(x->'blocking', 'ต้องเลือกว่าไฟล์นี้เป็น Premium หรือ Commission'), 'Target: ปี/ชนิดตัวเลข');
  x := t.imp('p5ceo', 'analyze', rb #- '{mapping,m7}', '{"hdr":true,"rows":[]}');
  perform t.ok(x->'blocking' = '["ยังไม่ได้แมปคอลัมน์เดือนที่ 7 (Jan–Dec ต้องครบ 12 เดือน)"]', 'Target: ต้องแมปครบ 12 เดือน');
  sb := $j${"hdr":true,"rows":[
    [2, {"A":"T5A","B":"Group EB","C":"NB","D":100,"E":100,"F":100,"G":100,"H":100,"I":100,"J":100,"K":100,"L":100,"M":100,"N":100,"O":100,"P":1300}],
    [3, {"C":"renew","D":"50","E":"1,050"}],
    [4, {"A":"Grand Total","D":999}],
    [5, {"A":"T5I","B":"Group EB","C":"NB","D":1}],
    [6, {"A":"T5A","B":"Group EB","C":"New Business","D":7}],
    [7, {"A":"T5A","B":"Group EB","C":"XX","D":7}],
    [8, {"A":"T5B","B":"Group EB","C":"NB","D":"abc"}],
    [9, {"A":"T5B","B":"Group EB","C":"RW","D":-1}]
  ]}$j$;
  x := t.imp('p5ceo', 'analyze', rb, sb);
  perform t.ok((x->'counts'->>'read')::int = 7 and (x->'counts'->>'valid')::int = 2 and (x->'errors'->>'total')::int = 5 and t.has(x->'blocking', 'มี 5 แถวที่อ่านไม่ผ่าน'), 'Target: นับแถว');
  perform t.ok(x->'errors'->'items' = $j$[{"row":5,"message":"Product Group EB ไม่ตรงกับ Product ของทีม T5I (IL)"},{"row":6,"message":"ซ้ำกับแถวก่อนหน้าในไฟล์ (T5A / Group EB / NB)"},{"row":7,"message":"Business Type \"XX\" ต้องเป็น NB หรือ RW"},{"row":8,"message":"ค่าเดือนที่ 1 (\"abc\") ไม่ใช่ตัวเลข"},{"row":9,"message":"ค่าเดือนที่ 1 อยู่นอกช่วงที่รับได้"}]$j$, 'Target: ข้อความ error');
  perform t.ok(x->'mismatches' = '["T5A/Group EB/NB: รวมเดือน 1,200 vs Annual 1,300 (ต่าง 100)"]' and x->'warnings'->0->>'code' = 'totals' and x->'warnings' @> '[{"code":"annual_mismatch","rows":[2]}]', 'Target: Annual ไม่ตรง / ข้ามแถว Total');
  perform t.ok(x->'fileSummary'->'team' = '{"T5A":2}' and x->'fileSummary'->'status' = '{"NB":1,"RW":1}', 'Target: เติมทีม/Product จากแถวบน (fill-down)');
  x := t.imp('p5ceo', 'commit', rb || '{"skipErrors":true,"annualMode":"annual","confirm":true}', sb);
  bt := (x->>'batchId')::int;
  perform t.ok(bt is not null and x->>'added' = '2'
               and t.q($q$select prem::text || '|' || comm::text || '|' || updated_by from public.budget_targets where year = 2032 and team = 'T5A' and biz = 'NB'$q$)
                   = '{100,100,100,100,100,100,100,100,100,100,100,200}|{0,0,0,0,0,0,0,0,0,0,0,0}|นำเข้า #' || bt, 'Target: นำเข้า (ยึด Annual → ส่วนต่างไปเดือน 12)');
  perform t.ok(t.q($q$select prem::text from public.budget_targets where year = 2032 and team = 'T5A' and biz = 'RW'$q$) = '{50,1050,0,0,0,0,0,0,0,0,0,0}', 'Target: เดือนว่าง = 0');
  -- Commission ของปีเดียวกัน: อัปเดตแถวเดิม (เดิม comm เป็น 0 ทั้งหมด จึงไม่ถือว่าซ้ำ)
  x := t.imp('p5ceo', 'analyze', rb || '{"metric":"comm","skipErrors":true}', sb);
  perform t.ok(x->'counts'->>'toAdd' = '2' and x->'counts'->>'duplicates' = '0', 'Target: comm ว่าง → ไม่นับซ้ำ');
  x := t.imp('p5ceo', 'analyze', rb || '{"skipErrors":true}', sb);
  perform t.ok(x->'counts'->>'skippedDuplicates' = '2' and x->'counts'->>'toAdd' = '0', 'Target: มีเป้าแล้ว → ข้าม');
  x := t.imp('p5ceo', 'analyze', rb || '{"skipErrors":true,"dupMode":"update"}', sb);
  perform t.ok(x->'counts'->>'toUpdate' = '1' and x->'counts'->>'skippedDuplicates' = '1', 'Target: อัปเดตเฉพาะที่ค่าต่าง');
  x := t.imp('p5ceo', 'commit', rb || '{"skipErrors":true,"dupMode":"update","confirm":true}', sb);
  perform t.ok(x->>'updated' = '1' and t.q($q$select prem[12]::text from public.budget_targets where year = 2032 and team = 'T5A' and biz = 'NB'$q$) = '100', 'Target: อัปเดตค่า');
  perform t.as_user('p5ceo');
  x := public.api_admin_import_rollback((x->>'batchId')::int);
  reset role;
  perform t.ok(x = '{"removed":0,"restored":1}' and t.q($q$select prem[12]::text || updated_by from public.budget_targets where year = 2032 and team = 'T5A' and biz = 'NB'$q$) = '200นำเข้า #' || bt, 'Target: ย้อนคืนค่าเดิม');
  perform t.as_user('p5ceo');
  x := public.api_admin_import_rollback(bt);
  reset role;
  perform t.ok(x = '{"removed":2,"restored":0}' and t.q('select count(*) from public.budget_targets where year = 2032')::int = 0, 'Target: ย้อน batch แรก');

  -- ===== ยอดจริง (Actual) =====
  ra := '{"kind":"actual","sheet":"S","headerRow":3,"year":2032,"metric":"prem","mapping":{"member":"A","product":"B","biz":"C","m1":"D","m2":"E","m3":"F","m4":"G","m5":"H","m6":"I","m7":"J","m8":"K","m9":"L","m10":"M","m11":"N","m12":"O","team":"P"}}';
  sa := $j${"hdr":true,"rows":[
    [2, {"A":"above header"}],
    [4, {"A":"P5 Sale One","B":"Group EB","C":"NB","D":10,"E":-5,"P":"T5A"}],
    [5, {"A":"Nobody Here","B":"Group EB","C":"NB","D":1,"P":"T5A"}],
    [6, {"B":"Group EB","C":"RW","F":"3"}]
  ]}$j$;
  x := t.imp('p5ceo', 'analyze', ra, sa);
  perform t.ok(x->'owners'->'unresolved' @> '[{"key":"nobody here","count":2,"teams":["T5A"]}]' and t.has(x->'blocking', 'มีชื่อเซลส์ที่ยังจับคู่ไม่ได้ 1 ชื่อ'), 'Actual: เซลส์ที่จับคู่ไม่ได้');
  perform t.ok((select bool_and(e->>'role' in ('AM', 'Sale Rep.')) from jsonb_array_elements(x->'owners'->'unresolved'->0->'suggestions') e), 'Actual: ตัวเลือก = Member ทุกทีม');
  x := t.imp('p5ceo', 'analyze', jsonb_set(ra, '{ownerMap}', '{"nobody here":"p5a2"}'), sa);
  perform t.ok((x->>'canCommit')::boolean and x->'counts'->>'read' = '3' and x->'counts'->>'valid' = '3' and x->'counts'->>'toAdd' = '4', 'Actual: 3 แถว → 4 รายการ (รายเดือน)');
  x := t.imp('p5ceo', 'commit', jsonb_set(ra, '{ownerMap}', '{"nobody here":"p5a2"}') || '{"confirm":true}', sa);
  ba := (x->>'batchId')::int;
  perform t.ok(x->>'added' = '4' and t.q(format($q$select string_agg(p.username || ':' || a.month || ':' || a.biz || ':' || coalesce(a.prem::text, '-') || ':' || coalesce(a.comm::text, '-'), ',' order by p.username, a.month, a.biz)
                 from public.budget_actuals a join public.profiles p on p.id = a.member_id where a.updated_by = 'นำเข้า #%s'$q$, ba)) = 'p5a1:1:NB:10:-,p5a1:2:NB:-5:-,p5a2:1:NB:1:-,p5a2:3:RW:3:-',
               'Actual: ยอดจริง (ยอดติดลบได้ / เติมชื่อเซลส์จากแถวบน)');
  perform t.ok(t.q($q$select value from public.import_owner_map where key = 'nobody here'$q$) is null, 'Actual: ไม่จำการจับคู่ (จำเฉพาะ Prospect ตามระบบเดิม)');
  x := t.imp('p5ceo', 'analyze', jsonb_set(ra, '{ownerMap}', '{"nobody here":"p5a2"}') || '{"dupMode":"reject"}', sa);
  perform t.ok(t.has(x->'blocking', 'โหมด "ปฏิเสธ": พบข้อมูลซ้ำ 4 รายการ') and x->'errors'->'items' @> '[{"row":4,"message":"มียอดจริงเดือน 1 อยู่แล้ว (โหมดปฏิเสธ)"}]', 'Actual: โหมดปฏิเสธ');
  perform t.as_user('p5ceo');
  x := public.api_admin_import_rollback(ba);
  reset role;
  perform t.ok(x = '{"removed":4,"restored":0}', 'Actual: ย้อน batch');

  -- ===== กฎบริษัทซ้ำข้ามทีม (เหมือนหน้าจอเพิ่มดีล) =====
  perform t.x($q$insert into public.prospects(id, seq, team, month, company, products, status, sales, owner_id, probability, updated_by, updated_at)
                 select v.id, v.seq, v.team, '1', v.co, 'IL', 'New Business', p.name, p.id, v.prob, 'ทดสอบ', now() - interval '1 day'
                 from (values ('P5D1', 990101, 'T5B', 'บริษัท บล็อกทาร์เก็ต จำกัด', 0.5), ('P5D2', 990102, 'T5B', 'Lost Dup Co', 0), ('P5D3', 990103, 'T5A', 'Same Team Dup Co', 0.75)) v(id, seq, team, co, prob)
                 join public.profiles p on p.username = case when v.team = 'T5B' then 'p5b1' else 'p5a2' end$q$);
  sh := $j${"hdr":true,"rows":[
    [2, {"A":"T5A","B":"บล็อกทาร์เก็ต","C":"IL","D":"New Business","E":"P5 Sale One","J":0.5}],
    [3, {"A":"T5A","B":"Lost Dup Co., Ltd.","C":"IL","D":"New Business","E":"P5 Sale One","J":0.25}],
    [4, {"A":"T5A","B":"Same Team Dup Co","C":"CO-OP","D":"New Business","E":"P5 Sale One","J":0.25}],
    [5, {"A":"T5A","B":"InFile Dup Co","C":"IL","D":"New Business","E":"P5 Sale One","J":0.5}],
    [6, {"A":"T5B","B":"บริษัท InFile Dup Co จำกัด","C":"IL","D":"New Business","E":"P5 Sale B","J":0.25}],
    [7, {"A":"T5A","B":"InFile Lost Co","C":"IL","D":"New Business","E":"P5 Sale One","J":0}],
    [8, {"A":"T5B","B":"InFile Lost Co","C":"IL","D":"New Business","E":"P5 Sale B","J":0.75}],
    [9, {"A":"T5B","B":"บล็อกทาร์เก็ต","C":"IL","D":"Renew Business","E":"P5 Sale B","J":0.5}]
  ]}$j$;
  x := t.imp('p5ceo', 'analyze', rp, sh);
  perform t.ok(x->'errors'->'items' = $j$[{"row":2,"message":"บริษัทนี้มีดีลของทีม T5B (ผู้ดูแล P5 Sale B, สถานะ Quotation / Compare) ที่ยังไม่ Lose — นำเข้าไม่ได้ (กฎบริษัทซ้ำข้ามทีม)"},{"row":6,"message":"ซ้ำกับแถว 5 ในไฟล์นี้ (ทีม T5A) ที่ยังไม่ Lose — นำเข้าไม่ได้ (กฎบริษัทซ้ำข้ามทีม)"}]$j$,
               'บริษัทซ้ำข้ามทีม: บล็อกดีลที่มีอยู่ (ตัดคำนำหน้า/ท้าย) และแถวก่อนหน้าในไฟล์');
  perform t.ok(t.has(x->'blocking', 'มี 2 แถวที่อ่านไม่ผ่าน') and x->'warnings' @> '[{"code":"dup_blocked","count":2}]', 'บริษัทซ้ำข้ามทีม: บล็อกจนกว่าจะเลือกข้ามแถวที่ผิด');
  perform t.ok(x->'warnings' @> '[{"code":"dup_company","count":4,"rows":[3,4,8,9]}]' and x->'counts'->>'toAdd' = '6', 'ทีมเดียวกัน / ดีลที่ Lose แล้ว = เตือนแต่นำเข้าได้');
  x := t.imp('p5ceo', 'commit', rp || '{"skipErrors":true,"confirm":true}', sh);
  perform t.ok(x->>'added' = '6' and x->>'rejected' = '2' and t.q($q$select count(*) from public.prospects where company in ('บล็อกทาร์เก็ต', 'บริษัท InFile Dup Co จำกัด') and team = 'T5A' or company = 'บริษัท InFile Dup Co จำกัด'$q$) = '0',
               'บริษัทซ้ำข้ามทีม: แถวที่ถูกบล็อกไม่ถูกนำเข้า');
  perform t.ok(t.audit_last('IMPORT_COMMIT') like '%; บล็อกบริษัทซ้ำข้ามทีม 2 แถว', 'audit: จำนวนแถวที่ถูกบล็อก');
  perform t.ok(t.last_ph((t.p5('Lost Dup Co., Ltd.')).id) = 'P5 CEO: นำเข้าโดยรับทราบว่าบริษัทซ้ำกับรายการที่มีอยู่: T5B (P5 Sale B)'
               and t.last_ph((select id from public.prospects where company = 'InFile Lost Co' and team = 'T5B')) = 'P5 CEO: นำเข้าโดยรับทราบว่าบริษัทซ้ำกับรายการที่มีอยู่: T5A (P5 Sale One)', 'ประวัติดีล: รับทราบว่าบริษัทซ้ำ');
  perform t.ok(t.q($q$select count(*) from public.prospects where company = 'บล็อกทาร์เก็ต' and team = 'T5B'$q$) = '1', 'ทีมที่ถือบริษัทอยู่นำเข้าได้ (ทีมเดียวกัน = เตือน)');

  -- ===== ล้างดีลตัวอย่าง =====
  perform t.x($q$insert into public.prospects(id, seq, team, month, company, products, status, sales, owner_id, probability)
                 select 'P5S1', 990001, 'T5A', '1', 'Sample Co', 'IL', 'New Business', 'x', id, 0 from public.profiles where username = 'p5a1'$q$);
  perform t.as_user('p5ceo');
  x := public.api_admin_import_batches();
  n := (x->>'sampleProspects')::int;
  x := public.api_admin_import_clear_sample();
  reset role;
  perform t.ok(n = 1 and x = '{"removed":1}' and (t.p5('Sample Co')).id is null and t.audit_last('CLEAR_SAMPLE_PROSPECTS') = 'prospects | OK | ลบดีลตัวอย่าง 1 รายการ', 'ล้างดีลตัวอย่าง');
  reset role;
end $$;
