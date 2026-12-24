-- ทดสอบระยะที่ 11 (เหตุผล "อื่นๆ" ต้องระบุ, วันที่ DD/MM/YYYY ในข้อความ, เรียงบริษัทประกันตามตัวอักษร) -- รันต่อจาก phase1-10
create or replace function t.p11_ins() returns text[] language sql security definer as $$ select array_agg(name order by ord, name) from public.insurers $$;
create or replace function t.p11_ins_on() returns text[] language sql security definer as $$ select array_agg(name order by ord, name) from public.insurers where active $$;
create or replace function t.p11_note(pid text) returns text language sql security definer as $$ select reason || '|' || reason_note from public.prospects where id = pid $$;
create or replace function t.p11_body(co text, pr numeric, rs text, nt text) returns jsonb language sql immutable as $$
  select jsonb_build_object('company', co, 'team', 'T11A', 'sales', 'P11 AM', 'products', 'Group EB', 'status', 'New Business', 'probability', pr, 'reason', rs, 'reasonNote', nt)
$$;

do $$
declare r jsonb; x jsonb; pid text; p2 text; un text; pr numeric; n int; s text; before text[]; hd text; bat int;
begin
  reset role;
  insert into public.teams(id, name, division, product, active, ord) values ('P11A', 'T11A', 'TS', 'Group EB', true, 99) on conflict (id) do nothing;
  perform t.user2('p11admin', 'P11 Admin', 'Admin', null, '{budget,prospect,admin}');
  perform t.user2('p11vp', 'P11 VP', 'VP', null, '{budget,prospect,admin}');
  perform t.user2('p11m', 'P11 M', 'M', 'T11A', '{budget,prospect,admin}');
  perform t.user2('p11am', 'P11 AM', 'AM', 'T11A', '{budget,prospect}');
  perform t.user2('p11rep', 'P11 Rep', 'Sale Rep.', 'T11A', '{budget,prospect}');
  reset role;

  -- ===== 1) เหตุผล "อื่นๆ" ต้องระบุรายละเอียด ทั้ง Lose และ Non-active ทุกตำแหน่ง =====
  foreach un in array array['p11m', 'p11am', 'p11rep'] loop
    perform t.as_user(un);
    foreach pr in array array[0, -1]::numeric[] loop
      perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p11_body('P11 ' || un || pr, pr, 'อื่นๆ', null)), 'PT400', 'ต้องระบุเหตุผล', un || ' ' || pr || ': อื่นๆ ไม่มีรายละเอียด บันทึกไม่ได้');
      perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p11_body('P11 ' || un || pr, pr, 'อื่นๆ', E'  \t ')), 'PT400', 'ต้องระบุเหตุผล', un || ' ' || pr || ': ช่องว่างล้วนไม่นับ');
    end loop;
  end loop;
  perform t.fails_msg(format('select public.api_prospect_create(%L)', t.p11_body('P11 ยาว', 0, 'อื่นๆ', repeat('ก', 201))), 'PT400', 'ยาวเกินไป', 'รายละเอียดเกิน 200 ตัวอักษร บันทึกไม่ได้');
  perform t.as_user('p11am');
  r := public.api_prospect_create(t.p11_body('P11 ลูกค้าหนึ่ง', 0, 'อื่นๆ', '  ลูกค้าควบรวมกิจการ '));
  pid := r->>'id';
  perform t.ok(r->>'reason' = 'อื่นๆ' and r->>'reasonNote' = 'ลูกค้าควบรวมกิจการ', 'Lose + อื่นๆ + รายละเอียด บันทึกได้ (ตัดช่องว่างหัวท้าย)');
  perform t.ok(r->'history'->0->>'text' = 'สร้างรายการ (0%) · เหตุผล: อื่นๆ — ลูกค้าควบรวมกิจการ', 'ประวัติตอนสร้างบอกเหตุผล');
  r := public.api_prospect_update(pid, t.p11_body('P11 ลูกค้าหนึ่ง', -1, 'อื่นๆ', 'รอบอร์ดใหม่'));
  perform t.ok(r->>'reasonNote' = 'รอบอร์ดใหม่' and r->'history'->0->>'text' = 'เหตุผล: อื่นๆ — รอบอร์ดใหม่', 'เปลี่ยนเป็น Non-active: รายละเอียดใหม่อยู่ในประวัติ');
  perform t.fails_msg(format('select public.api_prospect_update(%L, %L)', pid, t.p11_body('P11 ลูกค้าหนึ่ง', -1, 'อื่นๆ', '')), 'PT400', 'ต้องระบุเหตุผล', 'แก้ไขแล้วลบรายละเอียดออก บันทึกไม่ได้');
  perform t.ok(t.p11_note(pid) = 'อื่นๆ|รอบอร์ดใหม่', 'บันทึกไม่ผ่าน ข้อมูลเดิมไม่เปลี่ยน');
  r := public.api_prospect_update(pid, t.p11_body('P11 ลูกค้าหนึ่ง', 0, 'ราคาแพงกว่า', 'ไม่ควรเก็บ'));
  perform t.ok(r->>'reasonNote' = '', 'เหตุผลอื่นในรายการ ไม่เก็บรายละเอียด');
  r := public.api_prospect_update(pid, t.p11_body('P11 ลูกค้าหนึ่ง', 0.25, 'อื่นๆ', 'ค้าง'));
  perform t.ok(r->'reason' = 'null'::jsonb and r->>'reasonNote' = '', 'กลับมาเปิดดีล: ล้างเหตุผลและรายละเอียด');
  r := public.api_prospect_update(pid, t.p11_body('P11 ลูกค้าหนึ่ง', 0, 'อื่นๆ', 'ปิดสาขา'));
  -- audit เก็บก่อน/หลัง
  reset role;
  perform t.ok((select a.before->>'reason_note' = '' and a.after->>'reason_note' = 'ปิดสาขา' from public.audit_log a where a.target = pid and a.action = 'UPDATE_PROSPECT' order by a.id desc limit 1), 'audit: รายละเอียดก่อน/หลัง');

  -- Export: คอลัมน์ Reason Detail ถัดจาก Reason
  perform t.as_user('p11admin');
  s := public.api_prospects_export('{"team":"T11A"}')->>'csv'; hd := split_part(s, E'\r\n', 1);
  perform t.ok(hd like '%,Next Date,Reason,Reason Detail,FC Prem,FC Comm.,Insurer%', 'Export: หัวคอลัมน์ Reason Detail');
  perform t.ok(s like '%"อื่นๆ","ปิดสาขา",%', 'Export: ค่า Reason Detail');

  -- ลบแล้วกู้คืน รายละเอียดยังอยู่ / แถวในถังขยะก่อนอัปเดต (ไม่มีช่องนี้) กู้คืนได้
  perform public.api_prospect_delete(pid);
  r := public.api_admin_prospect_restore(pid);
  perform t.ok(r->>'reasonNote' = 'ปิดสาขา', 'กู้คืนดีล: รายละเอียดกลับมาครบ');
  perform t.ok(r->'history'->0->>'text' ~ '^กู้คืนรายการที่ถูกลบ \(ลบเมื่อ \d\d/\d\d/\d{4} \d\d:\d\d\)$', 'ประวัติกู้คืนแสดงวันที่ DD/MM/YYYY');
  perform public.api_prospect_delete(pid);
  reset role; update public.prospects_trash set row = row - 'reason_note' where id = pid;
  perform t.as_user('p11admin');
  r := public.api_admin_prospect_restore(pid);
  perform t.ok(r->>'reasonNote' = '' and r->>'reason' = 'อื่นๆ', 'กู้คืนดีลที่ลบไว้ก่อนอัปเดตได้');
  perform t.fails_msg(format('select public.api_prospect_update(%L, %L)', pid, t.p11_body('P11 ลูกค้าหนึ่ง', 0, 'อื่นๆ', null)), 'PT400', 'ต้องระบุเหตุผล', 'ดีลเก่าที่ไม่มีรายละเอียด: ต้องใส่เมื่อแก้ไขครั้งถัดไป (Admin ก็เช่นกัน)');
  -- สำรองข้อมูล
  r := public.api_prospect_update(pid, t.p11_body('P11 ลูกค้าหนึ่ง', 0, 'อื่นๆ', 'สำรอง'));
  r := public.api_admin_backup();
  perform t.ok((select count(*) = 1 from jsonb_array_elements(r->'data'->'tables'->'prospects') e where e->>'id' = pid and e->>'reason_note' = 'สำรอง'), 'สำรองข้อมูลมีรายละเอียดเหตุผล');

  -- ===== 2) Remark ทั้งหมดพร้อมวันที่และเวลา (History Remark) =====
  perform t.as_user('p11rep');
  p2 := public.api_prospect_create(t.p11_body('P11 ประวัติ', 0.25, null, null) || '{"remark":"ครั้งที่ 1"}')->>'id';
  for n in 2..5 loop perform public.api_prospect_update(p2, t.p11_body('P11 ประวัติ', 0.25, null, null) || jsonb_build_object('remark', 'ครั้งที่ ' || n)); end loop;
  x := public.api_prospect_remarks(p2)->'remarks';
  perform t.ok(jsonb_array_length(x) = 5 and x->0->>'text' = 'ครั้งที่ 5' and x->4->>'text' = 'ครั้งที่ 1', 'Remark ครบทุกครั้ง ล่าสุดก่อน');
  perform t.ok((select bool_and(e->>'date' ~ '^\d{4}-\d\d-\d\d$' and e->>'time' ~ '^\d\d:\d\d$' and e->>'user' = 'P11 Rep') from jsonb_array_elements(x) e), 'ทุกรายการมีวันที่ เวลา และผู้บันทึก');

  -- ===== 3) ข้อความที่ระบบเขียนใช้ DD/MM/YYYY =====
  r := public.api_prospect_update(p2, t.p11_body('P11 ประวัติ', 0.25, null, null) || '{"nextDate":"2031-02-09","nextAction":"โทร"}');
  perform t.ok(r->'history'->0->>'text' = 'ตั้งวันติดตาม 09/02/2031 · โทร' and r->>'nextDate' = '2031-02-09', 'ประวัติ DD/MM/YYYY แต่ค่าที่ส่งให้หน้าเว็บยังเป็น ISO');

  -- ===== 4) เรียงบริษัทประกันตามตัวอักษร =====
  foreach un in array array['p11vp', 'p11m', 'p11am', 'p11rep'] loop
    perform t.as_user(un);
    perform t.denied($q$select public.api_admin_insurer_sort('{"mode":"alpha"}')$q$, 403, un || ': ตั้งการเรียงไม่ได้ (เฉพาะ Admin)');
  end loop;
  reset role; set local role anon;
  perform t.fails($q$select public.api_admin_insurer_sort('{"mode":"alpha"}')$q$, '42501', 'ยังไม่ล็อกอิน: ตั้งการเรียงไม่ได้');
  reset role;
  perform t.as_user('p11admin');
  before := t.p11_ins();
  perform t.ok(public.api_admin_master()->>'insurerSort' = 'manual', 'ค่าเริ่มต้น = จัดเอง (ลำดับเดิมไม่เปลี่ยนเอง)');
  perform t.fails($q$select public.api_admin_insurer_sort('{"mode":"zzz"}')$q$, 'PT400', 'วิธีเรียงไม่รู้จัก');
  perform t.fails($q$select public.api_admin_insurer_sort('{}')$q$, 'PT400', 'ไม่ส่งวิธีเรียง');
  perform public.api_admin_master_add('{"kind":"insurer","name":"zeta p11"}');
  perform public.api_admin_master_add('{"kind":"insurer","name":"เมืองทดสอบ"}');
  perform public.api_admin_master_add('{"kind":"insurer","name":"กรุงทดสอบ"}');
  perform t.ok(t.p11_ins() = before || array['zeta p11', 'เมืองทดสอบ', 'กรุงทดสอบ'], 'โหมดจัดเอง: ชื่อใหม่ต่อท้าย');
  r := public.api_admin_insurer_sort('{"mode":"alpha"}');
  perform t.ok(r->>'mode' = 'alpha' and (select array_agg(e->>'name' order by o) from jsonb_array_elements(r->'items') with ordinality a(e, o)) = t.p11_ins(), 'เปิดเรียงอัตโนมัติ: คืนรายการตามลำดับใหม่');
  perform t.ok((t.p11_ins())[array_length(t.p11_ins(), 1) - 2:] = array['zeta p11', 'กรุงทดสอบ', 'เมืองทดสอบ'], 'A–Z ก่อน (ไม่สนตัวพิมพ์) แล้ว ก–ฮ โดยสระหน้าเรียงตามพยัญชนะ');
  perform t.ok((select bool_and(a < b) from (select upper(nm) collate "C" a, lead(upper(nm) collate "C") over (order by o) b from unnest(t.p11_ins()) with ordinality z(nm, o) where nm ~ '^[A-Z]+$') q where b is not null), 'ชื่ออังกฤษเรียง A–Z');
  perform public.api_admin_master_add('{"kind":"insurer","name":"Beta P11"}');
  s := array_to_string(t.p11_ins(), '|');
  perform t.ok(position('AIA' in s) < position('Beta P11' in s) and position('Beta P11' in s) < position('BLA' in s), 'เพิ่มบริษัทใหม่: เข้าตำแหน่งตามตัวอักษรเอง');
  perform public.api_admin_master_update('{"kind":"insurer","name":"zeta p11","active":false}');
  perform t.as_user('p11am');
  r := public.api_prospects_meta();
  perform t.ok((select array_agg(nm order by o) from jsonb_array_elements_text(r->'insurersAll') with ordinality a(nm, o)) = t.p11_ins(), 'Prospect ได้ลำดับเดียวกัน');
  perform t.ok((select array_agg(nm order by o) from jsonb_array_elements_text(r->'insurers') with ordinality a(nm, o)) = t.p11_ins_on(), 'Prospect: ตัวเลือกที่เปิดใช้เรียงตามตัวอักษร');
  -- จัดเอง = เลิกอัตโนมัติ
  perform t.as_user('p11admin');
  before := t.p11_ins();
  r := public.api_admin_master_order(jsonb_build_object('kind', 'insurer', 'names', to_jsonb(before[2:2] || before[1:1] || before[3:])));
  perform t.ok(public.api_admin_master()->>'insurerSort' = 'manual' and (t.p11_ins())[1] = before[2], 'เลื่อนลำดับเอง: กลับเป็นโหมดจัดเอง');
  r := public.api_admin_insurer_sort('{"mode":"alpha"}');
  perform t.ok(t.p11_ins() = before, 'เปิดเรียงอัตโนมัติอีกครั้งได้ลำดับเดิม');
  perform t.ok(t.audit_last('MASTER_ORDER') = 'insurer | OK | เรียงตามตัวอักษรอัตโนมัติ', 'audit การเรียง');
  r := public.api_admin_insurer_sort('{"mode":"manual"}');
  perform t.ok(t.p11_ins() = before and r->>'mode' = 'manual', 'ปิดอัตโนมัติ: ลำดับปัจจุบันคงเดิม');
  -- คืนสภาพให้ชุดทดสอบอื่น
  foreach s in array array['zeta p11', 'เมืองทดสอบ', 'กรุงทดสอบ', 'Beta P11'] loop perform public.api_admin_master_delete(jsonb_build_object('kind', 'insurer', 'name', s)); end loop;
  reset role;
end $$;
