-- ทดสอบระยะที่ 2 (Prospect) บน Postgres ในเครื่อง -- รันต่อจาก phase1_test.sql (ใช้ helper t.* ของไฟล์นั้น) -- ข้อมูลสมมติทั้งหมด
-- ผู้ใช้/ทีมของไฟล์นี้สร้างใหม่ทั้งหมด (ไม่พึ่งสถานะที่ phase1 ทิ้งไว้)

-- สมัคร + อนุมัติด้วย SQL โดยตรง (เหมือนเจ้าของโปรเจกต์ตั้งค่า)
create or replace function t.user2(un text, nm text, rl text, tm text, mods text[]) returns void language plpgsql as $$
begin
  perform t.signup(un, nm, 'Passw0rd!x');
  reset role;
  update public.profiles set role = rl, team = tm, modules = mods, active = true, pending = false where username = un;
  -- VP ในชุดทดสอบได้สิทธิ์ทุกทีมที่มีตอนนั้น (เห็นเท่ากับ CEO เดิม)
  if rl = 'VP' then insert into public.team_access(user_id, team_id) select p.id, x.id from public.profiles p, public.teams x where p.username = un; end if;
end $$;
-- id ของดีลจากชื่อบริษัท (อ่านด้วยสิทธิ์เจ้าของ)
create or replace function t.pid(co text) returns text language sql security definer as $$ select id from public.prospects where company = co order by seq limit 1 $$;
create or replace function t.audit_n(act text, res text) returns int language sql security definer as $$ select count(*)::int from public.audit_log where action = act and result = res $$;

do $$
declare r jsonb; x jsonb; n int; s text; id1 text; id2 text; idb text; base jsonb; d text; td date;
begin
  reset role;
  td := public._today();
  insert into public.teams(id, name, division, product, active, ord) values
    ('P2A', 'T2A', 'TS', 'Group EB', true, 50), ('P2B', 'T2B', 'TS', 'Group EB', true, 51), ('P2C', 'T2C', 'TS', 'IL', false, 52)
  on conflict (id) do nothing;
  perform t.user2('p2ceo', 'P2 CEO', 'VP', null, '{budget,prospect,admin}');
  perform t.user2('p2ma', 'P2 Mgr A', 'M', 'T2A', '{budget,prospect}');
  perform t.user2('p2a1', 'P2 Sale A1', 'Sale Rep.', 'T2A', '{budget,prospect}');
  perform t.user2('p2a2', 'P2 Sale A2', 'Sale Rep.', 'T2A', '{budget,prospect}');
  perform t.user2('p2mb', 'P2 Mgr B', 'M', 'T2B', '{budget,prospect}');
  perform t.user2('p2b1', 'P2 Sale B1', 'Sale Rep.', 'T2B', '{budget,prospect}');
  perform t.user2('p2nomod', 'P2 No Module', 'Sale Rep.', 'T2B', '{budget}');
  perform t.signup('p2pend', 'P2 Pending', 'Passw0rd!x');   -- ยังไม่อนุมัติ
  reset role;

  -- ===== 1) NormCo / ตัวช่วย (สเปก server.cs) =====
  perform t.ok(public._norm_co('บริษัท เอบีซี จำกัด') = 'เอบีซี' and public._norm_co('บจก. เอบีซี') = 'เอบีซี' and public._norm_co('บจก.เอบีซี') = 'เอบีซี', 'NormCo: ตัด บริษัท/บจก./จำกัด และช่องว่าง');
  perform t.ok(public._norm_co('บริษัท ทดสอบ จำกัด (มหาชน)') = 'ทดสอบ' and public._norm_co('บมจ. ทดสอบ') = 'ทดสอบ', 'NormCo: ตัด (มหาชน) และ บมจ.');
  perform t.ok(public._norm_co('ABC Co., Ltd.') = 'abc' and public._norm_co('abc company limited') = 'abc' and public._norm_co('A.B.C. PUBLIC COMPANY LIMITED') = 'abc', 'NormCo: ตัด Co./Ltd./Company/Limited/Public ไม่สนตัวพิมพ์');
  perform t.ok(public._norm_co('Coca Cola Corp.') = 'cocacola' and public._norm_co('Thai-Co-op') = 'thaiop', 'NormCo: ตัดเฉพาะคำเต็ม (Coca ไม่ถูกตัด, -Co- ถูกตัด)');
  perform t.ok(public._norm_co('สยามco') = 'สยามco' and public._norm_co('ltd_x') = 'ltdx', 'NormCo: คำติดกับตัวอักษรไทย/ขีดล่างไม่ถือเป็นคำเต็ม (เหมือน \b ของ .NET)');
  perform t.ok(public._norm_co('PCL Inc Corporation') = '' and public._norm_co(null) = '', 'NormCo: เหลือว่างเมื่อมีแต่คำนำหน้า/ท้าย');
  perform t.ok(public._digits('0-1055-51234-567 ') = '0105551234567', 'DigitsOnly เก็บเฉพาะตัวเลข');
  perform t.ok(public._rnd(0.125, 2) = 0.12 and public._rnd(0.135, 2) = 0.14 and public._rnd(6.25, 1) = 6.2 and public._rnd(-2.5, 0) = -2 and public._rnd(2.675, 2) = 2.68,
               'ปัดเศษแบบ Math.Round ของ .NET (ครึ่งหนึ่งปัดหาเลขคู่)');

  -- ===== 2) ความปลอดภัย: เข้าตาราง/ฟังก์ชันภายในตรงๆ ไม่ได้ =====
  perform t.as_user(null);
  perform t.fails('select public.api_prospects()', '42501', 'anon เรียก api_prospects ไม่ได้');
  perform t.fails('select * from public.prospects', '42501', 'anon อ่านตาราง prospects ตรงๆ ไม่ได้');
  perform t.as_user('p2a1');
  perform t.fails('select * from public.prospects', '42501', 'authenticated อ่านตาราง prospects ตรงๆ ไม่ได้');
  perform t.fails('select * from public.prospect_history', '42501', 'authenticated อ่าน prospect_history ตรงๆ ไม่ได้');
  perform t.fails($q$insert into public.insurers(name) values ('HACK')$q$, '42501', 'authenticated เพิ่มบริษัทประกันตรงๆ ไม่ได้');
  perform t.fails($q$select * from public._dup_find('x', 'x', '', null)$q$, '42501', 'authenticated เรียก _dup_find (ฟังก์ชันภายใน) ไม่ได้');
  perform t.fails($q$select public._pview(null, null)$q$, '42501', 'authenticated เรียก _pview ไม่ได้');
  perform t.fails($q$select nextval('public.prospect_seq')$q$, '42501', 'authenticated ใช้ sequence ของ prospects ไม่ได้');
  perform t.as_user('p2pend');
  perform t.fails('select public.api_prospects_meta()', 'PT403', 'ผู้ที่รออนุมัติเรียก Prospect ไม่ได้');
  perform t.as_user('p2nomod');
  perform t.denied('select public.api_prospects_meta()', 403, 'ผู้ไม่มีสิทธิ์โมดูล prospect ถูกปฏิเสธ');
  perform t.denied($q$select public.api_prospect_create('{"company":"X"}')$q$, 403, 'ผู้ไม่มีสิทธิ์โมดูล prospect สร้างดีลไม่ได้');
  reset role;
  perform t.ok(exists (select 1 from public.audit_log where usr = 'p2nomod' and action = 'ACCESS' and target = 'prospect' and result = 'DENIED(module)'), 'audit บันทึกการเข้าถึงโมดูล prospect ที่ถูกปฏิเสธ');

  update public.profiles set can_export = true where username in ('p2ceo', 'p2ma');   -- ระยะที่ 10: Export ต้องให้สิทธิ์รายคน

  -- ===== 3) meta =====
  perform t.as_user('p2ceo');
  r := public.api_prospects_meta();
  perform t.ok(r->'teams' ? 'T2A' and r->'teams' ? 'T2B' and not (r->'teams' ? 'T2C') and not (r->'teams' ? 'AE'), 'CEO เห็นทีมที่เปิดใช้ (ไม่รวมทีมที่ปิด และทีม AE ที่ไม่มีดีล)');
  perform t.ok(jsonb_array_length(r->'insurers') = 25 and r->'insurers'->>0 = 'MTL', 'รายชื่อบริษัทประกัน 25 รายตามลำดับเดิม');
  perform t.ok(jsonb_array_length(r->'probabilities') = 6 and r->'probabilities'->5->>'label' = 'N/A' and r->'probabilities'->1->>'stage' = 'First Interview'
               and r->'probabilities'->1->>'label' = '25%', 'ตัวเลือก % Probability ครบ 6 ค่า');
  perform t.ok(r->'products' = '["Group EB","CO-OP","IL","Family Club"]'::jsonb and (r->>'canExport')::boolean, 'CEO: products ครบ และ Export ได้');
  perform t.ok(exists (select 1 from jsonb_array_elements(r->'sales') e where e->>'name' = 'P2 Sale B1') and not exists (select 1 from jsonb_array_elements(r->'sales') e where e->>'name' = 'P2 CEO'), 'CEO เห็นรายชื่อเซลส์ทุกทีม (ไม่รวม CEO)');
  perform t.as_user('p2ma');
  r := public.api_prospects_meta();
  perform t.ok(r->'teams' = '["T2A"]'::jsonb and (select bool_and(e->>'team' = 'T2A') from jsonb_array_elements(r->'sales') e) and jsonb_array_length(r->'sales') = 3, 'Manager เห็นเฉพาะทีมตัวเองและเซลส์ในทีม (3 คน)');
  perform t.as_user('p2a1');
  r := public.api_prospects_meta();
  perform t.ok(r->'sales' = '[{"name":"P2 Sale A1","team":"T2A"}]'::jsonb and not (r->>'canExport')::boolean, 'Member เห็นเฉพาะตัวเอง และ Export ไม่ได้');

  -- ===== 4) สร้างดีล + ตรวจข้อมูล =====
  base := '{"company":"บริษัท สยามทดสอบ จำกัด","companyEn":"Siam Test Co., Ltd.","taxId":"0105551234567","products":"Group EB","status":"New Business","month":"3",
            "estPremium":100000,"commPct":0.1,"probability":0.5,"members":20,"nextDate":"","nextAction":"  โทรติดตาม  ","insurerQuot":["AIA","MTL","AIA"],"tel":"02-123-4567 ต่อ 101"}';
  perform t.as_user('p2a1');
  r := public.api_prospect_create(base || '{"team":"T2B","sales":"P2 Sale B1"}');   -- Member ส่งทีม/เซลส์อื่นมา ระบบใช้ของตัวเอง
  id1 := r->>'id';
  perform t.ok(r->>'team' = 'T2A' and r->>'sales' = 'P2 Sale A1' and id1 ~ '^P[0-9]{4,}$', 'Member สร้างดีลได้ (ระบบบังคับทีม/เซลส์เป็นของตัวเอง) id=' || coalesce(id1, '-'));
  perform t.ok(r->>'nextAction' = 'โทรติดตาม' and r->'insurerQuot' = '["AIA","MTL"]'::jsonb and (r->>'estComm')::numeric = 10000 and (r->>'fcPrem')::numeric = 50000
               and (r->>'fcComm')::numeric = 5000 and r->>'stage' = 'Quotation / Compare' and (r->>'tracked')::boolean, 'ค่าที่คำนวณ/จัดรูปถูกต้อง (trim, ตัดซ้ำ, EST Comm., FC)');
  perform t.ok(r->'history'->0->>'text' = 'สร้างรายการ (50%)' and r->'history'->0->>'user' = 'P2 Sale A1', 'ประวัติ: สร้างรายการ (50%)');
  perform t.ok((r->>'canEdit')::boolean and not (r->>'canDelete')::boolean, 'Member แก้ดีลตัวเองได้ แต่ลบไม่ได้');
  perform t.fails($q$select public.api_prospect_create('{"company":"  ","products":"Group EB","status":"New Business","probability":0.25}')$q$, 'PT400', 'ไม่กรอกชื่อบริษัทถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"Life","status":"New Business","probability":0.25}')$q$, 'PT400', 'Products ไม่ถูกต้องถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"X","probability":0.25}')$q$, 'PT400', 'Status ไม่ถูกต้องถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"month":"13"}')$q$, 'PT400', 'Month ไม่ถูกต้องถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.3}')$q$, 'PT400', '% Probability นอกรายการถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"estPremium":-1}')$q$, 'PT400', 'EST Premium ติดลบถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"commPct":1.5}')$q$, 'PT400', 'Comm. % เกิน 100 ถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"members":1.5}')$q$, 'PT400', 'Member ไม่ใช่จำนวนเต็มถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"estPremium":"abc"}')$q$, 'PT400', 'EST Premium ไม่ใช่ตัวเลขถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"effDate":"2027-02-30"}')$q$, 'PT400', 'Eff. Date ไม่มีจริงถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"effDate":"1/3/2027"}')$q$, 'PT400', 'Eff. Date ผิดรูปแบบถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"insurerQuot":["NOPE"]}')$q$, 'PT400', 'Insurer-Quotations นอกรายการถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":1}')$q$, 'PT400', 'Won (100%) โดยไม่เลือก Insurer ถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":1,"insurer":"NOPE"}')$q$, 'PT400', 'Insurer นอกรายการถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0}')$q$, 'PT400', 'Lose (0%) โดยไม่มีเหตุผลถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0,"reason":"รออนุมัติงบ"}')$q$, 'PT400', 'Lose ด้วยเหตุผลของ Non-active ถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":-1}')$q$, 'PT400', 'Non-active โดยไม่มีเหตุผลถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"tel":"call me"}')$q$, 'PT400', 'เบอร์โทรมีตัวอักษรถูกปฏิเสธ');
  perform t.fails($q$select public.api_prospect_create('{"company":"A1","products":"IL","status":"New Business","probability":0.25,"taxId":"ABC123"}')$q$, 'PT400', 'Tax ID มีตัวอักษรถูกปฏิเสธ');
  perform t.fails(format('select public.api_prospect_create(%L)', jsonb_build_object('company', 'A1', 'products', 'IL', 'status', 'New Business', 'probability', 0.25, 'remark', repeat('x', 1001))), 'PT400', 'Remark ยาวเกิน 1000 ถูกปฏิเสธ');
  perform t.fails(format('select public.api_prospect_create(%L)', jsonb_build_object('company', repeat('ก', 201), 'products', 'IL', 'status', 'New Business', 'probability', 0.25)), 'PT400', 'ชื่อบริษัทยาวเกิน 200 ถูกปฏิเสธ');
  r := public.api_prospect_create('{"company":"ลูกค้า Won","products":"IL","status":"Renew Business","probability":1,"insurer":"AIA","bookingDate":"2027-01-05","nextDate":"2027-01-01","nextAction":"x","reason":"อื่นๆ","estPremium":200000,"commPct":0.05,"month":"3"}');
  perform t.ok(r->>'nextDate' = '' and r->>'nextAction' = '' and r->'reason' = 'null'::jsonb and not (r->>'tracked')::boolean and r->>'insurer' = 'AIA',
               'Won: ล้างวันติดตาม/งานต่อ/เหตุผล และไม่ถือเป็นดีลที่ต้องติดตาม');
  perform t.as_user('p2ma');
  perform t.denied($q$select public.api_prospect_create('{"company":"X","products":"IL","status":"New Business","probability":0.25,"sales":"P2 Sale B1"}')$q$, 403, 'Manager สร้างดีลให้เซลส์ทีมอื่นไม่ได้');
  perform t.as_user('p2ceo');
  perform t.denied($q$select public.api_prospect_create('{"company":"X","products":"IL","status":"New Business","probability":0.25,"team":"T2C","sales":"P2 Sale A1"}')$q$, 403, 'CEO สร้างดีลในทีมที่ปิดใช้งานไม่ได้');
  perform t.denied($q$select public.api_prospect_create('{"company":"X","products":"IL","status":"New Business","probability":0.25,"team":"T2A","sales":"P2 CEO"}')$q$, 403, 'CEO เป็นผู้รับผิดชอบดีลเองไม่ได้ (ต้องเป็น Member/Manager)');
  reset role;
  perform t.ok(t.audit_n('CREATE_PROSPECT', 'DENIED') >= 3, 'audit บันทึกการสร้างดีลที่ถูกปฏิเสธ (ทีม/เซลส์ไม่ถูกต้อง)');
  perform t.ok(exists (select 1 from public.audit_log where action = 'CREATE_PROSPECT' and target = id1 and result = 'OK' and detail = 'บริษัท สยามทดสอบ จำกัด'), 'audit บันทึกการสร้างดีลสำเร็จ');

  -- ===== 5) กฎบล็อกบริษัทซ้ำข้ามทีม =====
  perform t.as_user('p2b1');
  perform t.denied($q$select public.api_prospect_create('{"company":"บจก. สยามทดสอบ","products":"IL","status":"New Business","probability":0.25}')$q$, 409, 'ทีมอื่นบันทึกบริษัทเดียวกัน (ชื่อไทย รูปแบบต่างกัน) ถูกบล็อก');
  r := public.api_prospect_create('{"company":"บจก. สยามทดสอบ","products":"IL","status":"New Business","probability":0.25,"confirmDup":true}');
  perform t.ok((r->'_error'->>'status')::int = 409 and (r->'_error'->>'block')::boolean and (r->'_error'->>'dup')::boolean, 'ยืนยันซ้ำ (confirmDup) ก็ยังบันทึกข้ามทีมไม่ได้');
  x := r->'_error'->'matches'->0;
  perform t.ok(x->'id' = 'null'::jsonb and x->>'team' = 'T2A' and x->>'sales' = 'P2 Sale A1' and x->>'stage' = 'Quotation / Compare' and not (x->>'mine')::boolean
               and x->'matchBy' = '["ชื่อไทยตรงกัน"]'::jsonb and not (x ? 'estPremium') and not (x ? 'remark'), 'ทีมอื่นเห็นเฉพาะ ทีม/ผู้ดูแล/สถานะ/ชื่อ ไม่เห็นรหัสดีล เบี้ย หรือ Remark');
  perform t.denied($q$select public.api_prospect_create('{"company":"ชื่ออื่น","companyEn":"SIAM TEST COMPANY LIMITED","products":"IL","status":"New Business","probability":0.25}')$q$, 409, 'ชื่ออังกฤษตรงกัน (แม้ชื่อไทยต่างกัน) ถูกบล็อก');
  perform t.denied($q$select public.api_prospect_create('{"company":"ชื่อใหม่","companyEn":"New","taxId":"0-1055-51234-567","products":"IL","status":"New Business","probability":0.25}')$q$, 409, 'Tax ID ตรงกัน (เขียนรูปแบบต่างกัน) ถูกบล็อก');
  perform t.denied($q$select public.api_prospect_create('{"company":"ชื่อใหม่","companyEn":"บริษัท สยามทดสอบ จำกัด","products":"IL","status":"New Business","probability":0.25}')$q$, 409, 'ชื่อที่กรอกตรงกับชื่ออีกภาษาของรายการเดิมก็ถูกบล็อก');
  r := public.api_prospects_check_duplicate('{"company":"สยามทดสอบ"}');
  perform t.ok((r->>'block')::boolean and jsonb_array_length(r->'matches') = 1, 'check-duplicate แจ้งว่าบล็อก (ทีมอื่น)');
  r := public.api_prospect_create('{"company":"บริษัท ใหม่จริง จำกัด","taxId":"105551234","products":"IL","status":"New Business","probability":0.25}');
  idb := r->>'id';
  perform t.ok(idb is not null, 'Tax ID สั้นกว่า 10 หลักไม่นำมาเทียบ บันทึกได้');
  r := public.api_prospect_create('{"company":"สย","products":"IL","status":"New Business","probability":0.25}');
  perform t.ok(r ? 'id', 'ชื่อสั้นกว่า 3 ตัวอักษร (หลังตัดคำ) ไม่นำมาเทียบ บันทึกได้');
  reset role;
  perform t.ok(t.q('select count(*) from public.prospects where team = ''T2B'' and co_norm = ''สยามทดสอบ''') = '0', 'ไม่มีดีลซ้ำหลุดเข้าทีม T2B');
  perform t.ok(t.audit_n('CREATE_PROSPECT', 'DUP_BLOCKED') >= 5 and exists (select 1 from public.audit_log where result = 'DUP_BLOCKED' and detail = id1 || '@T2A'), 'audit บันทึกการบล็อกซ้ำ พร้อมรหัสดีลที่ชน');
  -- ทีมเดียวกัน = เตือนแล้วยืนยันได้
  perform t.as_user('p2a2');
  r := public.api_prospect_create('{"company":"Siam Test","products":"IL","status":"New Business","probability":0.25}');
  perform t.ok((r->'_error'->>'status')::int = 409 and not coalesce((r->'_error'->>'block')::boolean, false) and (r->'_error'->>'dup')::boolean, 'ทีมเดียวกันบันทึกบริษัทซ้ำ: เตือนก่อน (ไม่บล็อก)');
  perform t.ok(r->'_error'->'matches'->0->'id' = 'null'::jsonb, 'Member ไม่เห็นรหัสดีลของเพื่อนร่วมทีม');
  r := public.api_prospect_create('{"company":"Siam Test","products":"IL","status":"New Business","probability":0.25,"confirmDup":true}');
  id2 := r->>'id';
  perform t.ok(id2 is not null and r->'history'->0->>'text' like 'บันทึกต่อโดยรับทราบว่าบริษัทซ้ำกับรายการที่มีอยู่: T2A (P2 Sale A1)%', 'ยืนยันแล้วบันทึกได้ และจดประวัติว่ารับทราบซ้ำ');
  reset role;
  perform t.ok(exists (select 1 from public.audit_log where action = 'CREATE_PROSPECT' and target = id2 and result = 'OK_DUP_ACK' and detail = 'Siam Test | ซ้ำกับ ' || id1 || '@T2A'), 'audit บันทึก OK_DUP_ACK พร้อมรายการที่ซ้ำ');
  perform t.ok(t.audit_n('CREATE_PROSPECT', 'DUP_WARNED') >= 1, 'audit บันทึกการเตือนซ้ำ');
  -- ดีลของทีมอื่นที่ Lose แล้ว = เตือนแต่ไม่บล็อก / Non-active และ Won ยังบล็อก
  perform t.as_user('p2ma');
  r := public.api_prospect_update(id1, base || '{"probability":-1,"reason":"รออนุมัติงบ"}');
  perform t.ok(r->>'probability' = '-1' and r->>'reason' = 'รออนุมัติงบ', 'Manager ตั้งดีลเป็น Non-active ได้');
  perform t.as_user('p2b1');
  perform t.denied($q$select public.api_prospect_create('{"company":"สยามทดสอบ","products":"IL","status":"New Business","probability":0.25,"confirmDup":true}')$q$, 409, 'ดีลทีมอื่นที่ Non-active ยังบล็อก');
  perform t.as_user('p2ma');
  perform public.api_prospect_update(id1, base || '{"probability":0,"reason":"ราคาแพงกว่า"}');
  perform public.api_prospect_update(id2, '{"company":"Siam Test","products":"IL","status":"New Business","probability":0,"reason":"อื่นๆ","reasonNote":"ทดสอบ"}');
  perform t.as_user('p2b1');
  r := public.api_prospects_check_duplicate('{"company":"สยามทดสอบ","companyEn":"Siam Test"}');
  perform t.ok(not (r->>'block')::boolean and jsonb_array_length(r->'matches') = 2 and r->'matches'->0->>'stage' = 'Lose', 'ดีลทีมอื่นที่ Lose ทั้งหมด: เตือนแต่ไม่บล็อก');
  perform t.denied($q$select public.api_prospect_create('{"company":"สยามทดสอบ","products":"IL","status":"New Business","probability":0.25}')$q$, 409, 'ดีลทีมอื่นที่ Lose: ยังต้องยืนยันก่อน');
  r := public.api_prospect_create('{"company":"สยามทดสอบ","products":"IL","status":"New Business","probability":0.25,"confirmDup":true}');
  perform t.ok(r->>'team' = 'T2B', 'ดีลทีมอื่นที่ Lose แล้ว: ยืนยันแล้วบันทึกในทีมตัวเองได้');
  -- ตอนนี้ T2B ถือดีลที่เปิดอยู่ -> ทีม A บันทึกซ้ำไม่ได้ (บล็อกทั้งสองทิศทาง)
  perform t.as_user('p2a1');
  perform t.denied($q$select public.api_prospect_create('{"company":"สยามทดสอบ","products":"IL","status":"New Business","probability":0.25,"confirmDup":true}')$q$, 409, 'บล็อกทั้งสองทิศทาง (ทีม A บันทึกซ้ำดีลที่ทีม B ถืออยู่ไม่ได้)');
  -- แก้ชื่อดีลตัวเองให้ชนกับทีมอื่น -> บล็อก / แก้ฟิลด์อื่นที่ไม่ใช่ชื่อ/Tax ID -> ไม่ตรวจซ้ำ
  perform t.as_user('p2b1');
  perform t.denied(format('select public.api_prospect_update(%L, %L)', idb, '{"company":"ลูกค้า Won","products":"IL","status":"New Business","probability":0.25,"confirmDup":true}'), 409, 'แก้ชื่อดีลตัวเองให้ชนกับดีลที่ทีมอื่นถืออยู่ (Won) ถูกบล็อก');
  reset role;
  perform t.ok(t.audit_n('UPDATE_PROSPECT', 'DUP_BLOCKED') = 1, 'audit บันทึกการบล็อกซ้ำตอนแก้ไข');
  -- เหมือนระบบเดิม: แก้ฟิลด์อื่นโดยไม่เปลี่ยนชื่อ/Tax ID จะไม่ตรวจซ้ำ (รวมถึงเปิดดีลที่ Lose กลับมา)
  perform t.as_user('p2ma');
  r := public.api_prospect_update(id1, base || '{"probability":0.5}');
  perform t.ok(r->>'probability' = '0.5', 'แก้ไขโดยไม่เปลี่ยนชื่อ/Tax ID ไม่ตรวจซ้ำ (ตามสเปกเดิม)');
  reset role;

  -- ===== 6) สิทธิ์การเห็น/แก้/ลบ (CanSeeP / CanDeleteP) =====
  perform t.as_user('p2a1');
  r := public.api_prospects('{}');
  perform t.ok((select bool_and(e->>'sales' = 'P2 Sale A1') from jsonb_array_elements(r->'items') e) and (r->>'total')::int = 2, 'Member เห็นเฉพาะดีลของตัวเอง (2 รายการ)');
  perform t.denied(format('select public.api_prospect_update(%L, %L)', id2, '{"company":"Siam Test","products":"IL","status":"New Business","probability":0.25}'), 404, 'Member แก้ดีลของเพื่อนร่วมทีมไม่ได้ (404)');
  perform t.denied(format('select public.api_prospect_delete(%L)', id1), 403, 'Member ลบดีลของตัวเองไม่ได้ (403)');
  perform t.denied($q$select public.api_prospect_update('P99999', '{}')$q$, 404, 'แก้ดีลที่ไม่มีอยู่ -> 404');
  perform t.as_user('p2ma');
  r := public.api_prospects('{}');
  perform t.ok((r->>'total')::int = 3 and (select bool_and(e->>'team' = 'T2A') from jsonb_array_elements(r->'items') e), 'Manager เห็นทุกดีลในทีมตัวเอง (3 รายการ)');
  perform t.ok((select bool_and((e->>'canDelete')::boolean) from jsonb_array_elements(r->'items') e), 'Manager ลบดีลในทีมได้');
  perform t.as_user('p2mb');
  perform t.denied(format('select public.api_prospect_delete(%L)', id1), 404, 'Manager ทีมอื่นลบดีลไม่ได้ (404)');
  perform t.denied(format('select public.api_prospect_update(%L, %L)', id1, base), 404, 'Manager ทีมอื่นแก้ดีลไม่ได้ (404)');
  perform t.as_user('p2ceo');
  r := public.api_prospects('{"pageSize":200}');
  perform t.ok((r->>'total')::int = (select count(*) from jsonb_array_elements(r->'items')) and (r->>'total')::int >= 6, 'CEO เห็นทุกดีลทุกทีม');
  reset role;
  perform t.ok(t.q($q$select count(*) from public.audit_log where action in ('UPDATE_PROSPECT', 'DELETE_PROSPECT') and result = 'DENIED'$q$)::int >= 5, 'audit บันทึกการแก้/ลบที่ถูกปฏิเสธ');

  -- ===== 7) แก้ไข: กันชนกัน / ประวัติ / เปลี่ยนผู้รับผิดชอบ =====
  perform t.as_user('p2a1');
  r := public.api_prospect_create('{"company":"ลูกค้าแก้ไข","products":"Group EB","status":"New Business","probability":0.25,"estPremium":100000,"commPct":0.1}');
  id1 := r->>'id';
  perform t.denied(format('select public.api_prospect_update(%L, %L)', id1, (r - 'id') || '{"updatedAt":"2000-01-01 00:00:00.000000"}'), 409, 'ส่งเวอร์ชันเก่ามาบันทึก -> 409 (กันข้อมูลชนกัน)');
  r := public.api_prospect_update(id1, (r - 'id') || jsonb_build_object('probability', 0.5, 'estPremium', 150000, 'nextDate', to_char(td + 3, 'YYYY-MM-DD'), 'nextAction', 'นัดนำเสนอ', 'team', 'T2B', 'sales', 'P2 Sale B1'));
  perform t.ok(r->>'team' = 'T2A' and r->>'sales' = 'P2 Sale A1' and r->>'probability' = '0.5', 'Member แก้ได้ แต่เปลี่ยนทีม/ผู้รับผิดชอบไม่ได้');
  perform t.ok(r->'history'->2->>'text' = 'สถานะ 25% → 50% (Quotation / Compare)' and r->'history'->1->>'text' = 'EST Premium 100,000 → 150,000'
               and r->'history'->0->>'text' = 'ตั้งวันติดตาม ' || to_char(td + 3, 'DD/MM/YYYY') || ' · นัดนำเสนอ' and r->'history'->3->>'text' = 'สร้างรายการ (25%)',
               'ประวัติ: สถานะ, EST Premium, วันติดตาม (ล่าสุดอยู่บน)');
  reset role;
  perform t.ok(exists (select 1 from public.audit_log where action = 'UPDATE_PROSPECT' and target = id1 and result = 'OK' and detail = 'prob 25%->50%; prem 100,000->150,000'), 'audit บันทึกรายละเอียดการแก้ไข');
  perform t.ok(exists (select 1 from public.audit_log where action = 'UPDATE_PROSPECT' and target = id1 and result = 'CONFLICT'), 'audit บันทึกการบันทึกชนกัน');
  perform t.as_user('p2ma');
  perform t.fails(format('select public.api_prospect_update(%L, %L)', id1, base || '{"sales":"P2 Sale B1"}'), 'PT403', 'Manager โอนดีลให้เซลส์ทีมอื่นไม่ได้');
  r := public.api_prospects(jsonb_build_object('q', 'ลูกค้าแก้ไข'));
  x := r->'items'->0;
  r := public.api_prospect_update(id1, x || '{"sales":"P2 Sale A2"}');
  perform t.ok(r->>'sales' = 'P2 Sale A2' and r->'history'->0->>'text' = 'เปลี่ยนผู้รับผิดชอบ P2 Sale A1 → P2 Sale A2', 'Manager เปลี่ยนผู้รับผิดชอบในทีมได้ (บันทึกประวัติ)');
  perform t.as_user('p2a1');
  perform t.denied(format('select public.api_prospect_update(%L, %L)', id1, x), 404, 'หลังโอน เจ้าของเดิมไม่เห็นดีลแล้ว');
  perform t.as_user('p2a2');
  perform t.ok((public.api_prospects(jsonb_build_object('q', 'ลูกค้าแก้ไข'))->>'total')::int = 1, 'เจ้าของใหม่เห็นดีล');
  perform t.as_user('p2ceo');
  r := public.api_prospects(jsonb_build_object('q', 'ลูกค้าแก้ไข'));
  r := public.api_prospect_update(id1, (r->'items'->0) || '{"team":"T2B","sales":"P2 Sale B1"}');
  perform t.ok(r->>'team' = 'T2B' and r->>'sales' = 'P2 Sale B1', 'CEO ย้ายดีลไปทีมอื่นพร้อมผู้รับผิดชอบได้');

  -- ===== 8) รายการ: ตัวกรอง / KPI / งานติดตาม / เรียงลำดับ / แบ่งหน้า =====
  reset role;
  delete from public.prospects where team in ('T2A', 'T2B');
  perform t.as_user('p2a1');
  perform public.api_prospect_create(jsonb_build_object('company', 'K เลยกำหนด', 'products', 'Group EB', 'status', 'New Business', 'probability', 0.25, 'estPremium', 100000, 'commPct', 0.1, 'month', '1', 'nextDate', to_char(td - 2, 'YYYY-MM-DD'), 'remark', '=SUM(A1)'));
  perform public.api_prospect_create(jsonb_build_object('company', 'K วันนี้', 'products', 'IL', 'status', 'Renew Business', 'probability', 0.75, 'estPremium', 200000, 'commPct', 0.05, 'month', '1', 'nextDate', to_char(td, 'YYYY-MM-DD')));
  perform public.api_prospect_create(jsonb_build_object('company', 'K สัปดาห์นี้', 'companyEn', 'Week Corp', 'products', 'IL', 'status', 'New Business', 'probability', 0.5, 'estPremium', 300000, 'commPct', 0.1, 'month', '2', 'nextDate', to_char(td + 7, 'YYYY-MM-DD')));
  perform public.api_prospect_create(jsonb_build_object('company', 'K ไม่ตั้งวัน', 'products', 'CO-OP', 'status', 'New Business', 'probability', 0.25, 'estPremium', 400000, 'commPct', 0.1));
  perform public.api_prospect_create(jsonb_build_object('company', 'K พักไว้', 'products', 'IL', 'status', 'New Business', 'probability', -1, 'reason', 'รอข้อมูลจากลูกค้า', 'estPremium', 500000, 'commPct', 0.1, 'month', '2', 'nextDate', to_char(td + 30, 'YYYY-MM-DD')));
  perform public.api_prospect_create(jsonb_build_object('company', 'K Won', 'products', 'IL', 'status', 'New Business', 'probability', 1, 'insurer', 'AIA', 'bookingDate', '2027-02-05', 'estPremium', 600000, 'commPct', 0.1, 'month', '2'));
  perform public.api_prospect_create(jsonb_build_object('company', 'K Lose', 'products', 'IL', 'status', 'New Business', 'probability', 0, 'reason', 'อื่นๆ', 'reasonNote', 'ทดสอบ', 'estPremium', 700000, 'commPct', 0.1, 'month', '3'));
  perform t.as_user('p2a2');
  perform public.api_prospect_create(jsonb_build_object('company', 'K ของเพื่อน', 'products', 'IL', 'status', 'New Business', 'probability', 0.5, 'estPremium', 1000, 'commPct', 0.1, 'nextDate', to_char(td - 1, 'YYYY-MM-DD')));
  perform t.as_user('p2a1');
  r := public.api_prospects('{}');
  -- FC Premium = 100000*.25 + 200000*.75 + 300000*.5 + 400000*.25 + 600000*1 = 1,025,000 (Non-active/Lose = 0)
  perform t.ok((r->>'total')::int = 7 and (r->'kpi'->>'deals')::int = 7 and (r->'kpi'->>'estPremium')::numeric = 2800000 and (r->'kpi'->>'fcPremium')::numeric = 1025000
               and (r->'kpi'->>'nonActive')::int = 1, 'KPI: จำนวน/EST/FC Premium (Non-active และ Lose นับ 0)');
  perform t.ok((r->'kpi'->>'fcComm')::numeric = 2500 + 7500 + 15000 + 10000 + 60000, 'KPI: FC Comm. = EST x Comm.% x %Probability');
  perform t.ok(r->'due' = '{"overdue":1,"today":1,"week":1,"nodate":1}'::jsonb and r->>'today' = to_char(td, 'YYYY-MM-DD'), 'นับงานติดตาม: เลยกำหนด/วันนี้/ภายใน 7 วัน/ยังไม่ตั้งวัน');
  perform t.ok(jsonb_array_length(r->'monthly') = 14 and r->'monthly'->13->>'month' = '(blank)' and (r->'monthly'->0->>'deals')::int = 2 and (r->'monthly'->13->>'deals')::int = 1, 'สรุปรายเดือนครบ 13 เดือน + (blank)');
  perform t.ok((public.api_prospects('{"due":"overdue"}')->>'total')::int = 1 and (public.api_prospects('{"due":"nodate"}')->>'total')::int = 1
               and (public.api_prospects('{"due":"week"}')->'items'->0->>'company') = 'K สัปดาห์นี้', 'ตัวกรองงานติดตามถูกต้อง');
  perform t.ok((public.api_prospects('{"prob":"0.25"}')->>'total')::int = 2 and (public.api_prospects('{"prob":"-1"}')->>'total')::int = 1 and (public.api_prospects('{"prob":"abc"}')->>'total')::int = 7, 'ตัวกรอง % Probability (ค่าที่อ่านไม่ได้ = ไม่กรอง)');
  perform t.ok((public.api_prospects('{"products":"IL","status":"New Business"}')->>'total')::int = 4 and (public.api_prospects('{"month":"(blank)"}')->>'total')::int = 1
               and (public.api_prospects('{"month":"2"}')->>'total')::int = 3, 'ตัวกรอง Products/Status/Month');
  r := public.api_prospects('{"month":"2"}');
  perform t.ok((r->'monthly'->0->>'deals')::int = 2, 'สรุปรายเดือนไม่สนตัวกรอง Month');
  perform t.ok((public.api_prospects('{"q":"week corp"}')->>'total')::int = 1 and (public.api_prospects('{"q":"  sum(a1) "}')->>'total')::int = 1, 'ค้นหาไม่สนตัวพิมพ์ ครอบคลุมชื่ออังกฤษและ Remark');
  r := public.api_prospects('{"sort":"estPremium","dir":"desc","pageSize":"3","page":"1"}');
  perform t.ok((r->>'pageSize')::int = 10 and r->'items'->0->>'company' = 'K Lose' and jsonb_array_length(r->'items') = 7, 'pageSize ต่ำสุด 10 และเรียงตาม EST มากไปน้อย');
  r := public.api_prospects('{"sort":"nextDate","pageSize":"10","page":"2"}');
  perform t.ok(jsonb_array_length(r->'items') = 0 and (r->>'page')::int = 2, 'หน้าที่เกินจำนวนคืนรายการว่าง');
  r := public.api_prospects('{"sort":"nextDate"}');
  perform t.ok(r->'items'->0->>'company' = 'K เลยกำหนด' and r->'items'->6->>'nextDate' = '', 'เรียงตามวันติดตาม (ไม่ตั้งวันอยู่ท้าย)');
  perform t.as_user('p2ma');
  perform t.ok((public.api_prospects('{"sales":"P2 Sale A2"}')->>'total')::int = 1 and (public.api_prospects('{}')->'due'->>'overdue')::int = 2, 'Manager: ตัวกรอง Sales และนับงานของทั้งทีม');

  -- ===== 9) งานวันนี้ =====
  perform t.as_user('p2a1');
  r := public.api_prospects_today();
  perform t.ok((r->'counts') - 'winback' = '{"overdue":1,"today":1,"week":1,"nodate":1}'::jsonb and r->'groups'->'overdue'->0->>'company' = 'K เลยกำหนด'
               and r->'groups'->'nodate'->0->>'company' = 'K ไม่ตั้งวัน', 'งานวันนี้: จัดกลุ่มถูกต้อง (Member เห็นของตัวเอง)');
  perform t.as_user('p2ma');
  r := public.api_prospects_today();
  perform t.ok((r->'counts'->>'overdue')::int = 2 and r->'groups'->'overdue'->0->>'company' = 'K เลยกำหนด', 'งานวันนี้ของ Manager: เรียงเลยกำหนดจากเก่าสุด');

  -- ===== 10) Dashboard =====
  perform t.as_user('p2a1');
  r := public.api_prospects_dashboard('{}');
  perform t.ok(r->'by' = 'null'::jsonb and r->'breakdown' = '[]'::jsonb and (r->'kpi'->>'deals')::int = 7 and (r->'kpi'->>'openDeals')::int = 4, 'Dashboard Member: ไม่มีตารางแยก, นับดีลที่ดำเนินการอยู่');
  perform t.ok((r->'kpi'->>'winRate')::numeric = 50 and (r->'kpi'->>'wonPremium')::numeric = 600000 and (r->'kpi'->>'openFcPremium')::numeric = 425000
               and (r->'kpi'->>'nonActiveEst')::numeric = 500000 and (r->'kpi'->>'overdue')::int = 1, 'Dashboard KPI: Win rate, Won, Pipeline, Non-active');
  perform t.ok(jsonb_array_length(r->'stages') = 6 and r->'stages'->0->>'label' = '25%' and (r->'stages'->0->>'deals')::int = 2 and r->'stages'->5->>'stage' = 'Non-active', 'Dashboard: แยกตามสถานะ 6 กลุ่ม');
  perform t.ok((select string_agg(e->>'month', ',') from jsonb_array_elements(r->'months') e) = '(blank)', 'Dashboard: รายเดือนใช้ Eff. Date (ดีลที่ไม่ใส่วันรวมเป็นไม่ระบุ)');
  perform t.as_user('p2ma');
  r := public.api_prospects_dashboard('{}');
  perform t.ok(r->>'by' = 'sales' and jsonb_array_length(r->'breakdown') = 2 and r->'breakdown'->0->>'name' = 'P2 Sale A1', 'Dashboard Manager: แยกตามเซลส์');
  perform t.as_user('p2ceo');
  r := public.api_prospects_dashboard('{"team":"All"}');
  perform t.ok(r->>'by' = 'team' and exists (select 1 from jsonb_array_elements(r->'breakdown') e where e->>'name' = 'T2A' and (e->>'deals')::int = 8), 'Dashboard CEO: แยกตามทีม');
  perform t.ok(public.api_prospects_dashboard('{"team":"T2A"}')->>'by' = 'sales', 'Dashboard CEO เลือกทีม: แยกตามเซลส์');

  -- ===== 11) Export CSV =====
  perform t.as_user('p2a1');
  perform t.denied($q$select public.api_prospects_export('{}')$q$, 403, 'Member Export ไม่ได้');
  perform t.as_user('p2ma');
  r := public.api_prospects_export('{"products":"Group EB"}');
  s := r->>'csv';
  perform t.ok(left(s, 1) = chr(65279) and split_part(s, E'\r\n', 1) like chr(65279) || 'Team,Month,Company (TH),%,Insurer,Bookingdate,Lost To Broker,Win-back Date,Renewed From' and array_length(string_to_array(s, E'\r\n'), 1) = 3, 'Export: มี BOM, หัวตาราง และ 1 แถวตามตัวกรอง');
  perform t.ok(strpos(s, '"''=SUM(A1)"') > 0 and strpos(s, '"100000","0.1","10000"') > 0 and strpos(s, '"0.25","First Interview"') > 0, 'Export: กันสูตร Excel (ใส่ '' นำหน้า) และตัวเลขไม่มีทศนิยมเกิน');
  reset role;
  perform t.ok(exists (select 1 from public.audit_log where usr = 'p2ma' and action = 'EXPORT' and result = 'OK' and detail = '1 rows')
               and exists (select 1 from public.audit_log where usr = 'p2a1' and action = 'EXPORT' and result = 'DENIED'), 'audit บันทึก Export และการปฏิเสธ');

  -- ===== 12) เชื่อมกับระยะที่ 1: ดีลเปิด / ปิดบัญชี / ทีม =====
  perform t.as_user('p2ceo');
  x := (select u from jsonb_array_elements(public.api_admin_users()->'users') u where u->>'id' = 'p2a1');
  perform t.ok((x->>'openDeals')::int = 5, 'จัดการผู้ใช้: นับดีลที่ยังเปิดอยู่ (รวม Non-active) = 5');
  perform t.denied($q$select public.api_admin_update_user('p2a1', '{"role":"Sale Rep.","type":"Sale","team":"T2A","active":false,"modules":["budget","prospect"]}')$q$, 409, 'ปิดบัญชีที่ยังมีดีลเปิดอยู่ไม่ได้');
  r := (select tm from jsonb_array_elements(public.api_admin_teams()->'teams') tm where tm->>'name' = 'T2A');
  perform t.ok((r->'refs'->>'deals')::int = 8 and (r->'refs'->>'openDeals')::int = 6 and not (r->>'canDelete')::boolean, 'ทีม: นับดีล/ดีลเปิด และลบทีมที่มีดีลไม่ได้');
  perform t.denied($q$select public.api_admin_delete_team('P2A')$q$, 409, 'ลบทีมที่มีดีลไม่ได้');
  perform public.api_admin_update_team('P2A', '{"name":"T2AX"}');
  reset role;
  perform t.ok(t.q($q$select count(*) from public.prospects where team = 'T2AX'$q$) = '8', 'เปลี่ยนชื่อทีมแล้วดีลเปลี่ยนตามอัตโนมัติ');
  perform t.as_user('p2ceo');
  perform public.api_admin_update_team('P2A', '{"name":"T2A"}');
  -- ลบดีล (Manager) -> ประวัติถูกลบตาม, audit คงอยู่
  perform t.as_user('p2ma');
  id1 := t.pid('K Lose');
  r := public.api_prospect_delete(id1);
  reset role;
  perform t.ok(r->>'ok' = 'true' and t.q(format('select count(*) from public.prospect_history where prospect_id = %L', id1)) = '0'
               and exists (select 1 from public.audit_log where action = 'DELETE_PROSPECT' and target = id1 and result = 'OK'), 'Manager ลบดีลได้ ประวัติถูกลบตาม และมี audit');
  perform t.ok(not exists (select 1 from public.audit_log where detail ~ 'Passw0rd'), 'audit log ไม่มีรหัสผ่าน');
end $$;
