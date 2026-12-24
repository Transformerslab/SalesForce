-- ทดสอบระยะที่ 13 (Bookingdate เมื่อ Won, กราฟ EST + กรองเดือน/ปีตาม Eff. Date, เป้ารายบุคคลดึงจาก EST) -- รันต่อจาก phase1-12 -- ข้อมูลสมมติทั้งหมด
create or replace function t.p13_b(co text, sl text, pr numeric, est numeric, eff text, x jsonb default '{}') returns jsonb language sql immutable as $$
  select jsonb_build_object('company', co, 'team', 'T13A', 'sales', sl, 'products', 'Group EB', 'status', 'New Business', 'probability', pr, 'estPremium', est, 'commPct', 0.1, 'effDate', eff,
                            'insurer', case when pr = 1 then 'AIA' end, 'reason', case when pr = 0 then 'ราคาแพงกว่า' when pr < 0 then 'รอข้อมูลจากลูกค้า' end) || x
$$;
create or replace function t.p13_mon(r jsonb) returns text language sql immutable as $$
  select string_agg((e->>'month') || '=' || (e->>'estPremium') || '/' || (e->>'wonPremium'), ',' order by o) from jsonb_array_elements(r->'months') with ordinality a(e, o)
$$;
create or replace function t.p13_mem(un text, y int, m int, period text, who text) returns jsonb language plpgsql as $$
begin
  perform t.as_user(un);
  return t.row_of(public.api_bgt_performance(jsonb_build_object('year', y, 'month', m, 'period', period, 'team', case when un = 'p13vp' then 'T13A' else '' end))->'members', 'memberId', who);
end $$;

do $$
declare r jsonb; x jsonb; pid text; won text; un text; s text; at0 text; n int; b int; sh jsonb; rp jsonb;
begin
  reset role;
  insert into public.teams(id, name, division, product, active, ord) values ('P13A', 'T13A', 'TS', 'Group EB', true, 130), ('P13B', 'T13B', 'TS', 'Group EB', true, 131) on conflict (id) do nothing;
  perform t.user2('p13admin', 'P13 Admin', 'Admin', null, '{budget,prospect,admin}');
  perform t.user2('p13vp', 'P13 VP', 'VP', null, '{budget,prospect}');
  perform t.user2('p13avp', 'P13 AVP', 'AVP', null, '{budget,prospect}');
  perform t.user2('p13m', 'P13 M', 'M', 'T13A', '{budget,prospect}');
  perform t.user2('p13mb', 'P13 MB', 'M', 'T13B', '{budget,prospect}');
  perform t.user2('p13am', 'P13 AM', 'AM', 'T13A', '{budget,prospect}');
  perform t.user2('p13rep', 'P13 Rep', 'Sale Rep.', 'T13A', '{budget,prospect}');
  reset role;
  insert into public.team_access(user_id, team_id) select p.id, 'P13A' from public.profiles p where p.username = 'p13avp' on conflict do nothing;

  -- ===== 1) Bookingdate =====
  foreach un in array array['p13admin', 'p13vp', 'p13m', 'p13am', 'p13rep'] loop
    perform t.as_user(un);
    perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p13_b('P13 ' || un, case un when 'p13rep' then 'P13 Rep' else 'P13 AM' end, 1, 10, '')), 'PT400', 'ต้องใส่ Bookingdate', un || ': Won ไม่มี Bookingdate บันทึกไม่ได้');
  end loop;
  perform t.as_user('p13am');
  perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p13_b('P13 วันผิด', 'P13 AM', 1, 10, '', '{"bookingDate":"2031-02-31"}')), 'PT400', 'Bookingdate ไม่ถูกต้อง', 'Bookingdate ที่ไม่มีจริง');
  won := public.api_prospect_create(t.p13_b('P13 Won', 'P13 AM', 1, 1000, '2031-01-15', '{"bookingDate":"2030-12-20"}'))->>'id';
  reset role;
  perform t.ok((select booking_date = date '2030-12-20' from public.prospects where id = won), 'Won + Bookingdate บันทึกได้');
  perform t.as_user('p13am');
  pid := public.api_prospect_create(t.p13_b('P13 เปิดอยู่', 'P13 AM', 0.5, 400, '2031-01-31', '{"bookingDate":"2031-01-01"}'))->>'id';
  r := public.api_prospect_update(pid, t.p13_b('P13 เปิดอยู่', 'P13 AM', 0.5, 400, '2031-01-31', '{"bookingDate":"2031-01-01"}'));
  perform t.ok(r->>'bookingDate' = '', 'ยังไม่ Won: ไม่เก็บ Bookingdate');
  perform t.fails_msg(format('select public.api_prospect_update(%L, %L)', pid, t.p13_b('P13 เปิดอยู่', 'P13 AM', 1, 400, '2031-01-31')), 'PT400', 'ต้องใส่ Bookingdate', 'เปลี่ยนเป็น Won โดยไม่ใส่วัน บันทึกไม่ได้');
  r := public.api_prospect_update(pid, t.p13_b('P13 เปิดอยู่', 'P13 AM', 1, 400, '2031-01-31', '{"bookingDate":"2031-01-05"}'));
  perform t.ok(r->>'bookingDate' = '2031-01-05' and exists (select 1 from jsonb_array_elements(r->'history') h where h->>'text' = 'Bookingdate 05/01/2031'), 'เปลี่ยนเป็น Won: ประวัติแสดง DD/MM/YYYY');
  reset role;
  perform t.ok((select a.before->>'booking_date' is null and a.after->>'booking_date' = '2031-01-05' from public.audit_log a where a.target = pid and a.action = 'UPDATE_PROSPECT' order by a.id desc limit 1), 'audit: Bookingdate ก่อน/หลัง');
  perform t.as_user('p13admin');
  s := public.api_prospects_export('{"team":"T13A"}')->>'csv';
  perform t.ok(split_part(s, E'\r\n', 1) like '%,Insurer,Bookingdate,%' and s like '%"AIA","2031-01-05",%', 'Export: คอลัมน์ Bookingdate');
  perform public.api_prospect_delete(pid);
  perform t.ok(public.api_admin_prospect_restore(pid)->>'bookingDate' = '2031-01-05', 'ลบแล้วกู้คืน: Bookingdate กลับมา');
  perform t.ok(exists (select 1 from jsonb_array_elements(public.api_admin_backup()->'data'->'tables'->'prospects') e where e->>'id' = pid and e->>'booking_date' = '2031-01-05'), 'ไฟล์สำรองมี Bookingdate');
  perform t.as_user('p13am');
  r := public.api_prospect_update(pid, t.p13_b('P13 เปิดอยู่', 'P13 AM', 0.5, 400, '2031-01-31', '{"bookingDate":"2031-01-05"}'));
  perform t.ok(r->>'bookingDate' = '', 'เปลี่ยนจาก Won กลับมาเปิด: ล้าง Bookingdate');

  -- ===== 2) หน้าภาพรวม: EST รายเดือนตาม Eff. Date + ตัวกรอง =====
  perform public.api_prospect_create(t.p13_b('P13 Lose', 'P13 AM', 0, 50, '2031-01-01'));
  perform public.api_prospect_create(t.p13_b('P13 พัก', 'P13 AM', -1, 25, '2031-12-31'));
  perform public.api_prospect_create(t.p13_b('P13 ปีก่อน', 'P13 AM', 0.25, 7, '2030-12-31'));
  perform public.api_prospect_create(t.p13_b('P13 ไม่มีวัน', 'P13 AM', 0.25, 3, '', '{"month":"1"}'));
  perform t.as_user('p13rep');
  perform public.api_prospect_create(t.p13_b('P13 ของ Rep', 'P13 Rep', 0.75, 600, '2031-01-10'));
  r := public.api_prospects_dashboard('{}');
  perform t.ok(t.p13_mon(r) = '2031-01=600/0' and (r->>'noEff')::int = 0, 'Sale Rep. เห็นเฉพาะยอดของตัวเอง');
  perform t.as_user('p13am');
  r := public.api_prospects_dashboard('{}');
  perform t.ok(t.p13_mon(r) = '2030-12=7/0,2031-01=1450/1000,2031-12=25/0,(blank)=3/0', 'EST รายเดือนตาม Eff. Date เรียงตามเวลา แยกส่วนที่ Won');
  perform t.ok(r->'years' = '[2030, 2031]'::jsonb and (r->>'noEff')::int = 1 and (r->'kpi'->>'estPremium')::numeric = 1485, 'ปีที่เลือกได้ และจำนวนที่ไม่มี Eff. Date');
  r := public.api_prospects_dashboard('{"effYear":"2031","effMonth":"All"}');
  perform t.ok(t.p13_mon(r) = '2031-01=1450/1000,2031-12=25/0' and (r->'kpi'->>'estPremium')::numeric = 1475 and r->'years' = '[2030, 2031]'::jsonb, 'กรองปี: ทุกตัวเลขในหน้าตามปีที่เลือก');
  r := public.api_prospects_dashboard('{"effYear":"2031","effMonth":"1"}');
  perform t.ok(t.p13_mon(r) = '2031-01=1450/1000' and (r->'kpi'->>'deals')::int = 3 and (select sum((e->>'deals')::int) from jsonb_array_elements(r->'stages') e) = 3, 'กรองเดือน + ปี');
  r := public.api_prospects_dashboard('{"effMonth":"12"}');
  perform t.ok(t.p13_mon(r) = '2030-12=7/0,2031-12=25/0', 'กรองเดือนอย่างเดียว: ทุกปี');
  r := public.api_prospects_dashboard('{"effYear":"2044","effMonth":"2"}');
  perform t.ok(r->'months' = '[]'::jsonb and (r->'kpi'->>'deals')::int = 0, 'ช่วงที่ไม่มีเคส');
  perform t.ok(public.api_prospects_dashboard('{"effYear":"abc","effMonth":""}')->'months' = public.api_prospects_dashboard('{}')->'months', 'ค่ากรองที่อ่านไม่ได้ = ไม่กรอง');
  perform t.ok((public.api_prospects('{"effYear":"2031","effMonth":"1"}')->>'total')::int = 3 and (public.api_prospects('{"effYear":"All","effMonth":"All"}')->>'total')::int = 6, 'รายการทั้งหมดกรองตาม Eff. Date ได้เท่ากับหน้าภาพรวม');
  perform t.as_user('p13m');
  perform t.ok(t.p13_mon(public.api_prospects_dashboard('{"effYear":"2031","effMonth":"1"}')) = '2031-01=2050/1000', 'M เห็นยอดทั้งทีม');
  -- กราฟในแท็บรายการทั้งหมดใช้ตัวกรองเดียวกับรายการทุกตัว
  foreach s in array array['{"prob":"0"}', '{"sales":"P13 Rep"}', '{"q":"ปีก่อน"}', '{"products":"IL"}', '{"month":"1"}', '{"due":"nodate"}', '{"status":"New Business","effYear":"2031"}', '{"team":"T13B"}', '{"month":"All","prob":"All","due":"All","sort":"company","page":"2"}'] loop
    r := public.api_prospects_dashboard(s::jsonb); x := public.api_prospects(s::jsonb);
    perform t.ok((r->'kpi'->>'deals')::int = (x->>'total')::int and (r->'kpi'->>'estPremium')::numeric = (x->'kpi'->>'estPremium')::numeric
                 and coalesce((select sum((e->>'deals')::int) from jsonb_array_elements(r->'months') e), 0) = (x->>'total')::int, 'กราฟตรงกับรายการเมื่อกรอง ' || s || ' (' || (x->>'total') || ')');
  end loop;
  perform t.ok((public.api_prospects('{"prob":"0"}')->>'total')::int = 1 and public.api_prospects_dashboard('{"sales":"P13 Rep","effYear":"2031"}')->'years' = '[2031]'::jsonb, 'ตัวกรองมีผลจริง และปีที่เลือกได้มาจากเคสที่ผ่านตัวกรองอื่น');
  perform t.as_user('p13mb');
  perform t.ok(public.api_prospects_dashboard('{}')->'months' = '[]'::jsonb and public.api_prospects_dashboard('{}')->'years' = '[]'::jsonb, 'M ทีมอื่นไม่เห็นยอดหรือปีของทีมนี้');

  -- ===== 3) เป้ารายบุคคล = EST ตาม Eff. Date =====
  x := t.p13_mem('p13am', 2031, 1, 'month', 'p13am');
  perform t.ok((x->>'indTargetPrem')::numeric = 1450 and (x->>'indTargetComm')::numeric = 145 and (x->>'hasTarget')::boolean, 'เป้าเดือน 1 = EST ทุกสถานะรวม Lose (Premium และ Commission)');
  perform t.ok((t.p13_mem('p13am', 2031, 12, 'month', 'p13am')->>'indTargetPrem')::numeric = 25, 'เดือน 12 นับถึงวันที่ 31 และรวม Non-active');
  perform t.ok((t.p13_mem('p13am', 2031, 12, 'year', 'p13am')->>'indTargetPrem')::numeric = 1475 and (t.p13_mem('p13am', 2030, 12, 'year', 'p13am')->>'indTargetPrem')::numeric = 7, 'แยกปีถูกต้อง');
  perform t.as_user('p13am');
  r := public.api_bgt_performance('{"year":2031,"month":1,"period":"month"}');
  perform t.ok((r->'prem'->>'budget')::numeric = 1450 and (r->'prem'->>'annualBudget')::numeric = 1475 and (r->'monthly'->0->>'budgetPrem')::numeric = 1450 and jsonb_array_length(r->'members') = 1, 'หน้า Budget ของ Sale: เป้าตัวเองจาก EST');
  perform t.as_user('p13m');
  r := public.api_bgt_ind_targets('{"year":"2031"}');
  x := t.row_of(r->'rows', 'memberId', 'p13am');
  perform t.ok(x->'prem' = t.m12(0) and x->'estPrem' = '[1450,0,0,0,0,0,0,0,0,0,0,25]'::jsonb and (x->'estComm'->>0)::numeric = 145 and not (x->>'has')::boolean, 'หน้าตั้งเป้า: ส่ง EST แยกจากยอดที่ตั้งเอง');
  -- หัวหน้าตั้งเองเฉพาะเดือน 1 -> เดือนอื่นยังเป็น EST
  perform public.api_bgt_ind_targets_save('{"year":"2031"}', '{"rows":[{"memberId":"p13am","prem":[5000,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0],"updatedAt":""}]}');
  perform t.ok((t.p13_mem('p13m', 2031, 1, 'month', 'p13am')->>'indTargetPrem')::numeric = 5000 and (t.p13_mem('p13m', 2031, 1, 'month', 'p13am')->>'indTargetComm')::numeric = 145, 'ตั้งเอง: ใช้ยอดที่ตั้ง (Commission ที่ไม่ได้ตั้งยังเป็น EST)');
  perform t.ok((t.p13_mem('p13m', 2031, 12, 'year', 'p13am')->>'indTargetPrem')::numeric = 5025, 'เดือนที่ไม่ได้ตั้งยังใช้ EST');
  -- EST เปลี่ยน: เป้าอัตโนมัติเปลี่ยนตาม แต่เดือนที่ตั้งเองคงเดิม
  perform t.as_user('p13am');
  perform public.api_prospect_create(t.p13_b('P13 เพิ่ม ม.ค.', 'P13 AM', 0.25, 90, '2031-01-20'));
  perform public.api_prospect_create(t.p13_b('P13 เพิ่ม ธ.ค.', 'P13 AM', 0.25, 90, '2031-12-01'));
  perform t.ok((t.p13_mem('p13am', 2031, 1, 'month', 'p13am')->>'indTargetPrem')::numeric = 5000 and (t.p13_mem('p13am', 2031, 12, 'month', 'p13am')->>'indTargetPrem')::numeric = 115, 'เพิ่มเคส: เป้าอัตโนมัติขยับทันที เดือนที่ตั้งเองไม่เปลี่ยน');
  -- ล้างยอดที่ตั้ง -> กลับไปใช้ EST (VP / AVP ก็ทำได้)
  foreach un in array array['p13vp', 'p13avp'] loop
    perform t.as_user(un);
    at0 := t.row_of(public.api_bgt_ind_targets('{"year":"2031","team":"T13A"}')->'rows', 'memberId', 'p13am')->>'updatedAt';
    n := case un when 'p13vp' then 777 else 0 end;
    perform public.api_bgt_ind_targets_save('{"year":"2031","team":"T13A"}', jsonb_build_object('rows', jsonb_build_array(jsonb_build_object('memberId', 'p13am', 'prem', to_jsonb(array[n,0,0,0,0,0,0,0,0,0,0,0]), 'comm', t.m12(0), 'updatedAt', at0))));
    perform t.ok((t.p13_mem('p13m', 2031, 1, 'month', 'p13am')->>'indTargetPrem')::numeric = case un when 'p13vp' then 777 else 1540 end, un || case n when 0 then ': ล้างยอดแล้วกลับไปใช้ EST' else ': ตั้งยอดเองได้เหมือนเดิม' end);
  end loop;
  perform t.as_user('p13admin');
  perform t.fails($q$select public.api_bgt_ind_targets_save('{"year":"2031","team":"T13A"}', '{"rows":[]}')$q$, 'PT403', 'Admin ยังตั้งเป้าไม่ได้');
  perform t.as_user('p13rep');
  perform t.denied($q$select public.api_bgt_ind_targets('{"year":"2031"}')$q$, 403, 'Sale Rep. ยังดูหน้าตั้งเป้าไม่ได้');
  -- เป้าทีมไม่ดึงจาก EST
  perform t.as_user('p13m');
  r := public.api_bgt_performance('{"year":2031,"month":1,"period":"month"}');
  perform t.ok((r->'prem'->>'budget')::numeric = 0 and (r->'teams'->0->>'budgetPrem')::numeric = 0, 'เป้าทีมยังต้องตั้งเอง ไม่ดึงจาก EST');
  perform t.ok((t.p13_mem('p13m', 2031, 1, 'month', 'p13rep')->>'indTargetPrem')::numeric = 600, 'เป้าของแต่ละคนไม่ปนกัน');
  -- เปลี่ยนผู้รับผิดชอบ / ลบ -> เป้าย้ายตาม
  perform public.api_prospect_update(pid, t.p13_b('P13 เปิดอยู่', 'P13 Rep', 0.5, 400, '2031-01-31'));
  perform t.ok((t.p13_mem('p13m', 2031, 1, 'month', 'p13rep')->>'indTargetPrem')::numeric = 1000 and (t.p13_mem('p13m', 2031, 1, 'month', 'p13am')->>'indTargetPrem')::numeric = 1140, 'โอนเคสให้ Sale อื่น: เป้าย้ายตาม');
  perform t.as_user('p13m');
  perform public.api_prospect_delete(pid);
  perform t.ok((t.p13_mem('p13m', 2031, 1, 'month', 'p13rep')->>'indTargetPrem')::numeric = 600, 'ลบเคส: ไม่นับในเป้า');

  -- ===== 4) นำเข้า Excel ไม่ทำให้ Bookingdate หายหรือค้าง =====
  rp := '{"kind":"prospect","sheet":"S","headerRow":1,"mapping":{"team":"A","company":"B","products":"C","status":"D","sales":"E","effDate":"F","estPremium":"H","commPct":"I","probability":"J","insurer":"L"},"dupMode":"update","confirm":true}';
  reset role;
  perform t.x(format('update public.prospects set probability = 1 where id = %L', won));
  foreach s in array array['100%', '50%'] loop
    sh := jsonb_build_object('hdr', true, 'rows', jsonb_build_array(jsonb_build_array(2, jsonb_build_object('A', 'T13A', 'B', 'P13 Won', 'C', 'Group EB', 'D', 'New Business',
            'E', 'P13 AM', 'F', '15/01/2031', 'H', 1200, 'I', 0.1, 'J', s, 'L', 'AIA'))));
    x := t.imp('p13admin', 'commit', rp, sh);
    b := (x->>'batchId')::int;
    perform t.ok(x->>'updated' = '1' and t.q(format('select coalesce(booking_date::text, ''-'') from public.prospects where id = %L', won)) = case s when '100%' then '2030-12-20' else '-' end, 'นำเข้าทับ ' || s || ': Bookingdate ' || case s when '100%' then 'คงเดิม' else 'ถูกล้างเพราะไม่ Won แล้ว' end);
  end loop;
  perform t.as_user('p13admin');
  perform public.api_admin_import_rollback(b);
  perform t.ok(t.q(format('select booking_date::text from public.prospects where id = %L', won)) = '2030-12-20', 'ย้อนการนำเข้า: Bookingdate กลับมา');
end $$;
