-- ทดสอบระยะที่ 14 (ต่ออายุ / ไม่ต่ออายุ, Broker ที่ย้ายไป, วันตามกลับ, สรุปการต่ออายุ) -- รันต่อจาก phase1-13 -- ข้อมูลสมมติทั้งหมด
create or replace function t.p14_b(co text, sl text, pr numeric, est numeric, eff text, x jsonb default '{}') returns jsonb language sql immutable as $$
  select jsonb_build_object('company', co, 'team', 'T14A', 'sales', sl, 'products', 'Group EB', 'status', 'Renew Business', 'probability', pr, 'estPremium', est, 'commPct', 0.1, 'effDate', eff,
                            'insurer', case when pr = 1 then 'AIA' end, 'bookingDate', case when pr = 1 then '2032-01-02' end, 'reason', case when pr = 0 then 'เลือก Broker/เจ้าอื่น' when pr < 0 then 'รอข้อมูลจากลูกค้า' end) || x
$$;
create or replace function t.p14_row(p text) returns text language sql security definer as $$ select md5(row(x.*)::text) from public.prospects x where id = p $$;

do $$
declare r jsonb; x jsonb; a text; b text; c text; d text; un text; h0 text; s text; td date := public._today(); sh jsonb; rp jsonb;
begin
  reset role;
  insert into public.teams(id, name, division, product, active, ord) values ('P14A', 'T14A', 'TS', 'Group EB', true, 140), ('P14B', 'T14B', 'TS', 'Group EB', true, 141) on conflict (id) do nothing;
  perform t.user2('p14admin', 'P14 Admin', 'Admin', null, '{budget,prospect,admin}');
  perform t.user2('p14vp', 'P14 VP', 'VP', null, '{budget,prospect}');
  perform t.user2('p14m', 'P14 M', 'M', 'T14A', '{budget,prospect}');
  perform t.user2('p14mb', 'P14 MB', 'M', 'T14B', '{budget,prospect}');
  perform t.user2('p14am', 'P14 AM', 'AM', 'T14A', '{budget,prospect}');
  perform t.user2('p14rep', 'P14 Rep', 'Sale Rep.', 'T14A', '{budget,prospect}');
  perform t.user2('p14no', 'P14 No', 'Sale Rep.', 'T14A', '{budget}');
  reset role;

  -- ===== 1) ต่ออายุ: เคสใหม่ผูกกับเคสเดิม เคสเดิมไม่ถูกแก้ =====
  perform t.as_user('p14am');
  a := public.api_prospect_create(t.p14_b('P14 ลูกค้าหนึ่ง', 'P14 AM', 1, 1000, '2032-05-10'))->>'id';
  h0 := t.p14_row(a);
  perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p14_b('P14 ลูกค้าหนึ่ง', 'P14 AM', 0.25, 1100, '2032-12-31', jsonb_build_object('renewedFrom', a))), 'PT400', 'ต้องอยู่หลังปี 2032', 'ต่ออายุในปีเดิมไม่ได้');
  perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p14_b('P14 ลูกค้าหนึ่ง', 'P14 AM', 0.25, 1100, '', jsonb_build_object('renewedFrom', a))), 'PT400', 'ต้องอยู่หลังปี 2032', 'ต่ออายุต้องมี Eff. Date');
  r := public.api_prospect_create(t.p14_b('P14 ลูกค้าหนึ่ง', 'P14 AM', 0.25, 1100, '2033-05-10', jsonb_build_object('renewedFrom', a)));
  b := r->>'id';
  perform t.ok(b is not null and r->>'renewedFrom' = a and r->>'effDate' = '2033-05-10', 'ต่ออายุ: ได้เคสใหม่โดยไม่ถามเรื่องบริษัทซ้ำ');
  perform t.ok(t.p14_row(a) = h0, 'เคสเดิมไม่ถูกแก้แม้แต่ช่องเดียว');
  x := t.row_of(public.api_prospects('{"effYear":"2032"}')->'items', 'id', a);
  perform t.ok(x->>'renewedTo' = b and x->'history'->0->>'text' = 'สร้างเคสปี 2033: ' || b and r->'history' @> jsonb_build_array(jsonb_build_object('text', 'ต่อจากเคส ' || a || ' (Eff. Date 10/05/2032)')), 'ทั้งสองเคสเชื่อมถึงกันและมีประวัติ');
  perform t.ok(t.audit_last('CREATE_PROSPECT') like b || ' | OK | %ต่อจาก ' || a, 'audit: ต่อจากเคสไหน');
  perform t.denied(format('select public.api_prospect_create(%L)', t.p14_b('P14 ลูกค้าหนึ่ง', 'P14 AM', 0.25, 1100, '2033-05-10', jsonb_build_object('renewedFrom', a))), 409, 'ต่ออายุซ้ำไม่ได้');
  -- Budget และ EST แต่ละปีแยกกัน
  r := public.api_bgt_performance('{"year":2032,"month":5,"period":"month"}'); x := public.api_bgt_performance('{"year":2033,"month":5,"period":"month"}');
  perform t.ok((r->'prem'->>'budget')::numeric = 1000 and (x->'prem'->>'budget')::numeric = 1100, 'Budget ปีเก่าไม่เปลี่ยน ปีใหม่นับเคสต่ออายุ');
  -- สิทธิ์
  perform t.as_user('p14rep');
  perform t.denied(format('select public.api_prospect_create(%L)', t.p14_b('P14 ลูกค้าหนึ่ง', 'P14 Rep', 0.25, 1, '2034-01-01', jsonb_build_object('renewedFrom', b))), 404, 'Sale Rep. ต่ออายุเคสของคนอื่นไม่ได้');
  perform t.ok(t.audit_last('CREATE_PROSPECT') like b || ' | DENIED%', 'audit: ต่ออายุเคสคนอื่นถูกปฏิเสธ');
  perform t.as_user('p14mb');
  perform t.denied(format('select public.api_prospect_create(%L)', t.p14_b('P14 ลูกค้าหนึ่ง', 'P14 MB', 0.25, 1, '2034-01-01', jsonb_build_object('renewedFrom', b))), 404, 'M ทีมอื่นต่ออายุไม่ได้');
  perform t.as_user('p14no');
  perform t.denied(format('select public.api_prospect_create(%L)', t.p14_b('P14 ลูกค้าหนึ่ง', 'P14 No', 0.25, 1, '2034-01-01', jsonb_build_object('renewedFrom', b))), 403, 'ไม่มีเมนู Prospect: ต่ออายุไม่ได้');
  perform t.as_user('p14am');
  perform t.denied($q$select public.api_prospect_create('{"renewedFrom":"P-none"}')$q$, 404, 'ไม่มีเคสเดิม');
  c := public.api_prospect_create(t.p14_b('P14 ไม่มีวัน', 'P14 AM', 0.25, 1, ''))->>'id';
  perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p14_b('P14 ไม่มีวัน', 'P14 AM', 0.25, 1, '2033-01-01', jsonb_build_object('renewedFrom', c))), 'PT400', 'ยังไม่มี Eff. Date', 'เคสเดิมไม่มี Eff. Date');
  foreach un in array array['p14admin', 'p14vp', 'p14m'] loop
    perform t.as_user(un);
    c := public.api_prospect_create(t.p14_b('P14 โดย ' || un, 'P14 Rep', 1, 200, '2032-02-01'))->>'id';
    perform t.ok(public.api_prospect_create(t.p14_b('P14 โดย ' || un, 'P14 Rep', 1, 200, '2033-02-01', jsonb_build_object('renewedFrom', c)))->>'renewedFrom' = c, un || ': ต่ออายุแทนลูกทีมได้');
  end loop;
  -- กฎบล็อกบริษัทซ้ำข้ามทีมยังมีผล
  reset role;
  insert into public.prospects(id, seq, team, company, products, status, sales, probability, eff_date) values ('P14X', 990014, 'T14B', 'P14 ชนทีม', 'Group EB', 'Renew Business', 'P14 MB', 0.5, '2032-01-01');
  insert into public.prospects(id, seq, team, company, products, status, sales, owner_id, probability, eff_date) select 'P14Y', 990015, 'T14A', 'P14 ชนทีม', 'Group EB', 'Renew Business', 'P14 AM', id, 0.5, '2032-01-01' from public.profiles where username = 'p14am';
  perform t.as_user('p14am');
  perform t.denied(format('select public.api_prospect_create(%L)', t.p14_b('P14 ชนทีม', 'P14 AM', 0.25, 1, '2033-01-01', '{"renewedFrom":"P14Y"}')), 409, 'บริษัทที่ทีมอื่นดูแลอยู่: ต่ออายุถูกบล็อกตามกฎเดิม');
  reset role; delete from public.prospects where id in ('P14X', 'P14Y');

  -- ===== 2) ไม่ต่ออายุ =====
  perform t.as_user('p14am');
  a := public.api_prospect_create(t.p14_b('P14 ลูกค้าหลุด', 'P14 AM', 1, 3000, '2032-06-01'))->>'id'; h0 := t.p14_row(a);
  perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p14_b('P14 ลูกค้าหลุด', 'P14 AM', 0, 3000, '2033-06-01', jsonb_build_object('renewedFrom', a, 'reason', ''))), 'PT400', 'กรุณาเลือกเหตุผล', 'ไม่ต่ออายุ: ต้องมีเหตุผล');
  perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p14_b('P14 ลูกค้าหลุด', 'P14 AM', 0, 3000, '2033-06-01', jsonb_build_object('renewedFrom', a, 'winbackDate', '2033-02-30'))), 'PT400', 'วันตามกลับไม่ถูกต้อง', 'วันตามกลับที่ไม่มีจริง');
  perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p14_b('P14 ลูกค้าหลุด', 'P14 AM', 0, 3000, '2033-06-01', jsonb_build_object('renewedFrom', a, 'lostTo', repeat('x', 201)))), 'PT400', 'ชื่อ Broker ยาวเกินไป', 'ชื่อ Broker ยาวเกิน');
  r := public.api_prospect_create(t.p14_b('P14 ลูกค้าหลุด', 'P14 AM', 0, 3000, '2033-06-01', jsonb_build_object('renewedFrom', a, 'lostTo', ' Broker สมมติ ', 'winbackDate', to_char(td + 5, 'YYYY-MM-DD'))));
  b := r->>'id';
  perform t.ok(r->>'lostTo' = 'Broker สมมติ' and r->>'winbackDate' = to_char(td + 5, 'YYYY-MM-DD') and r->>'stage' = 'Lose' and t.p14_row(a) = h0, 'ไม่ต่ออายุ: เคสปีใหม่เป็น Lose เคสเดิมยัง Won');
  perform t.ok(t.row_of(public.api_prospects('{"effYear":"2032"}')->'items', 'id', a)->'history'->0->>'text' = 'ไม่ต่ออายุปี 2033: ' || b, 'เคสเดิมมีประวัติว่าไม่ต่ออายุ');
  perform t.ok((public.api_bgt_performance('{"year":2033,"month":6,"period":"month"}')->'prem'->>'budget')::numeric = 3000, 'Budget ปีใหม่ยังนับ EST ของเคสที่ไม่ต่อ');

  -- ===== 3) วันตามกลับในงานวันนี้ =====
  r := public.api_prospects_today();
  perform t.ok((r->'counts'->>'winback')::int = 1 and r->'groups'->'winback'->0->>'id' = b, 'ภายใน 7 วัน: ขึ้นในงานวันนี้');
  perform t.as_user('p14rep'); perform t.ok((public.api_prospects_today()->'counts'->>'winback')::int = 0 and public.api_prospects_today()->'groups'->'winback' = '[]'::jsonb, 'คนอื่นไม่เห็น');
  perform t.as_user('p14m'); perform t.ok((public.api_prospects_today()->'counts'->>'winback')::int = 1, 'M เห็นของทีม');
  perform t.as_user('p14am');
  x := t.row_of(public.api_prospects('{"effYear":"2033"}')->'items', 'id', b);
  r := public.api_prospect_update(b, x || jsonb_build_object('winbackDate', to_char(td + 8, 'YYYY-MM-DD')));
  perform t.ok(r->>'winbackDate' = to_char(td + 8, 'YYYY-MM-DD') and r->'history'->0->>'text' = 'ตั้งวันตามกลับ ' || to_char(td + 8, 'DD/MM/YYYY') and (public.api_prospects_today()->'counts'->>'winback')::int = 0, 'เลื่อนวันตามกลับเกิน 7 วัน: หายจากงานวันนี้');
  r := public.api_prospect_update(b, r || jsonb_build_object('winbackDate', to_char(td - 400, 'YYYY-MM-DD')));
  perform t.ok((public.api_prospects_today()->'counts'->>'winback')::int = 1, 'เลยวันตามกลับแล้ว: ยังแสดงอยู่');
  perform t.as_user('p14admin');
  s := public.api_prospects_export('{"team":"T14A","prob":"0"}')->>'csv';
  perform t.ok(split_part(s, E'\r\n', 1) like '%,Lost To Broker,Win-back Date,Renewed From' and s like '%"Broker สมมติ","' || to_char(td - 400, 'YYYY-MM-DD') || '","' || a || '"%', 'Export มี Broker วันตามกลับ และเคสเดิม');
  -- ลบ / กู้คืน / สำรอง
  perform public.api_prospect_delete(b);
  perform t.ok(t.row_of(public.api_prospects(jsonb_build_object('q', 'P14 ลูกค้าหลุด'))->'items', 'id', a)->>'renewedTo' = '', 'ลบเคสปีใหม่: ต่ออายุใหม่ได้');
  r := public.api_admin_prospect_restore(b);
  perform t.ok(r->>'renewedFrom' = a and r->>'lostTo' = 'Broker สมมติ' and r->>'winbackDate' <> '', 'กู้คืน: ข้อมูลต่ออายุกลับมาครบ');
  perform t.ok(exists (select 1 from jsonb_array_elements(public.api_admin_backup()->'data'->'tables'->'prospects') e where e->>'id' = b and e->>'renewed_from' = a and e->>'lost_to' = 'Broker สมมติ'), 'ไฟล์สำรองมีข้อมูลต่ออายุ');
  perform public.api_prospect_delete(b);
  d := public.api_prospect_create(t.p14_b('P14 ลูกค้าหลุด', 'P14 AM', 0.5, 10, '2033-06-01', jsonb_build_object('renewedFrom', a)))->>'id';
  r := public.api_admin_prospect_restore(b);
  perform t.ok(r->>'renewedFrom' = '' and (select count(*) from jsonb_array_elements(public.api_prospects('{"q":"P14 ลูกค้าหลุด"}')->'items') e where e->>'renewedFrom' = a) = 1, 'กู้คืนเมื่อมีเคสปีถัดไปใหม่แล้ว: ไม่ผูกซ้ำ');
  perform public.api_prospect_delete(d);
  -- ดีลที่ลบก่อนมีช่องใหม่ กู้คืนได้
  reset role; update public.prospects_trash set row = row - 'lost_to' - 'winback_date' - 'renewed_from' where id = d;
  perform t.as_user('p14admin'); perform t.ok(public.api_admin_prospect_restore(d)->>'lostTo' = '', 'กู้คืนดีลที่ลบก่อนอัปเดตได้'); perform public.api_prospect_delete(d);
  -- เสนอใหม่จากเคสที่เสียไป -> หายจากงานตามกลับ
  perform t.as_user('p14am');
  c := public.api_prospect_create(t.p14_b('P14 ลูกค้าหลุด', 'P14 AM', 0.25, 3100, '2034-06-01', jsonb_build_object('renewedFrom', b, 'status', 'New Business')))->>'id';
  perform t.ok(c is not null and (public.api_prospects_today()->'counts'->>'winback')::int = 0, 'เสนอใหม่ปีถัดไป: ไม่ค้างในงานตามกลับ');
  -- เปลี่ยนจาก Lose เป็นอย่างอื่น: ล้าง Broker และวันตามกลับ
  x := t.row_of(public.api_prospects('{"effYear":"2033"}')->'items', 'id', b);
  r := public.api_prospect_update(b, x || '{"probability":0.5,"nextDate":""}');
  perform t.ok(r->>'lostTo' = '' and r->>'winbackDate' = '', 'เปิดเคสใหม่: ล้าง Broker และวันตามกลับ');
  r := public.api_prospect_update(b, x || jsonb_build_object('updatedAt', r->>'updatedAt'));
  perform t.ok(r->>'lostTo' = 'Broker สมมติ', 'กลับเป็น Lose: บันทึก Broker ได้อีกครั้ง');

  -- ===== 4) สรุปการต่ออายุ =====
  perform public.api_prospect_create(t.p14_b('P14 หลุดสอง', 'P14 AM', 0, 500, '2033-07-01', '{"lostTo":"broker  สมมติ","reason":"ราคาแพงกว่า"}'));
  perform public.api_prospect_create(t.p14_b('P14 ธุรกิจใหม่', 'P14 AM', 0, 999, '2033-07-01', '{"status":"New Business"}'));
  r := public.api_prospects_dashboard('{"effYear":"2033"}')->'renewal';
  perform t.ok(r->'total' @> '{"renewed":0,"lost":2,"pending":1,"lostEst":3500,"rate":0}' and r->'by' = '[]'::jsonb, 'AM: เห็นเฉพาะของตัวเอง ไม่นับ New Business');
  perform t.ok(jsonb_array_length(r->'reasons') = 2 and r->'reasons'->0->>'name' = 'เลือก Broker/เจ้าอื่น' and jsonb_array_length(r->'brokers') = 1 and (r->'brokers'->0->>'deals')::int = 2, 'เหตุผลเรียงมากไปน้อย และรวมชื่อ Broker ที่พิมพ์ต่างกันเล็กน้อย');
  perform t.as_user('p14m');
  r := public.api_prospects_dashboard('{"effYear":"2033"}')->'renewal';
  perform t.ok(r->'total' @> '{"renewed":3,"lost":2,"pending":1,"rate":60}' and t.row_of(r->'by', 'name', 'P14 Rep') @> '{"renewed":3,"lost":0,"rate":100}' and t.row_of(r->'by', 'name', 'P14 AM') @> '{"renewed":0,"lost":2}', 'M: แยกตามเซลส์');
  perform t.as_user('p14vp');
  perform t.ok(t.row_of(public.api_prospects_dashboard('{"effYear":"2033"}')->'renewal'->'by', 'name', 'T14A') @> '{"renewed":3,"lost":2,"rate":60}', 'VP: แยกตามทีม');
  perform t.as_user('p14mb');
  r := public.api_prospects_dashboard('{}')->'renewal';
  perform t.ok(r->'total' @> '{"renewed":0,"lost":0,"pending":0,"rate":null}' and r->'reasons' = '[]'::jsonb and r->'brokers' = '[]'::jsonb, 'M ทีมอื่นไม่เห็นข้อมูลนี้');

  -- ===== 5) นำเข้า Excel ทับ =====
  rp := '{"kind":"prospect","sheet":"S","headerRow":1,"mapping":{"team":"A","company":"B","products":"C","status":"D","sales":"E","effDate":"F","estPremium":"H","commPct":"I","probability":"J"},"dupMode":"update","confirm":true}';
  sh := jsonb_build_object('hdr', true, 'rows', jsonb_build_array(jsonb_build_array(2, jsonb_build_object('A', 'T14A', 'B', 'P14 หลุดสอง', 'C', 'Group EB', 'D', 'Renew Business', 'E', 'P14 AM', 'F', '01/07/2033', 'H', 500, 'I', 0.1, 'J', '50%'))));
  x := t.imp('p14admin', 'commit', rp, sh);
  perform t.ok(x->>'updated' = '1' and t.q('select lost_to from public.prospects where company = ''P14 หลุดสอง''') = '', 'นำเข้าทับให้ไม่ Lose: ล้าง Broker');
  perform t.as_user('p14admin'); perform public.api_admin_import_rollback((x->>'batchId')::int);
  perform t.ok(t.q('select lost_to from public.prospects where company = ''P14 หลุดสอง''') = 'broker  สมมติ', 'ย้อนการนำเข้า: Broker กลับมา');
end $$;
