-- ทดสอบระยะที่ 3 (Budget) บน Postgres ในเครื่อง -- รันต่อจาก phase1/phase2 (ใช้ helper t.* ของไฟล์เหล่านั้น) -- ข้อมูลสมมติทั้งหมด
-- ทีม/ผู้ใช้ของไฟล์นี้สร้างใหม่ทั้งหมด ปีที่ใช้ทดสอบ 2029–2031 (ไม่ชนกับปีปัจจุบัน)

-- ต้องล้มเหลวด้วย SQLSTATE และข้อความที่มีคำที่คาดไว้
create or replace function t.fails_msg(q text, code text, needle text, msg text) returns void language plpgsql as $$
begin
  execute q;
  raise notice 'FAIL: % (ไม่มี error)', msg;
exception when others then
  if sqlstate = code and position(needle in sqlerrm) > 0 then raise notice 'PASS: % [%]', msg, sqlstate;
  else raise notice 'FAIL: % (ได้ % : %)', msg, sqlstate, sqlerrm; end if;
end $$;
create or replace function t.audit_last(act text) returns text language sql security definer as $$
  select coalesce(target, '') || ' | ' || coalesce(result, '') || ' | ' || coalesce(detail, '') from public.audit_log where action = act order by id desc limit 1
$$;
create or replace function t.hist(un text) returns text language sql security definer as $$
  select coalesce(string_agg(h.kind || ':' || h.team || ':' || h.from_ym || '..' || coalesce(h.to_ym, ''), ',' order by h.id), '')
  from public.member_history h join public.profiles p on p.id = h.user_id where p.username = un
$$;
create or replace function t.mem_of(tm text, y int, m int) returns text language sql security definer as $$
  select coalesce(string_agg(username, ',' order by username), '') from public._bgt_members_of(tm, y, m)
$$;
-- แถวของทีม/สมาชิกในผล performance
create or replace function t.row_of(arr jsonb, k text, v text) returns jsonb language sql immutable as $$
  select e from jsonb_array_elements(arr) e where e->>k = v limit 1
$$;
create or replace function t.m12(v numeric) returns jsonb language sql immutable as $$ select to_jsonb(array_fill(v, array[12])) $$;

do $$
declare r jsonb; x jsonb; n int; s text; id_rw text; id_nb text; id_b text; at_rw text; at_a1 text; cur text; prv text; tl jsonb; ycur int;
begin
  reset role;
  insert into public.teams(id, name, division, product, active, ord) values
    ('P3A', 'T3A', 'TS', 'Group EB', true, 60), ('P3B', 'T3B', 'AC', 'IL', true, 61), ('P3C', 'T3C', 'TS', 'Group EB', false, 62)
  on conflict (id) do nothing;
  perform t.user2('p3ceo', 'P3 CEO', 'VP', null, '{budget,prospect,admin}');
  perform t.user2('p3ma', 'P3 Mgr A', 'M', 'T3A', '{budget,prospect}');
  perform t.user2('p3a1', 'P3 Sale A1', 'Sale Rep.', 'T3A', '{budget,prospect}');
  perform t.user2('p3a2', 'P3 Sale A2', 'Sale Rep.', 'T3A', '{budget,prospect}');
  perform t.user2('p3nob', 'P3 No Budget', 'Sale Rep.', 'T3A', '{prospect}');
  perform t.user2('p3mb', 'P3 Mgr B', 'M', 'T3B', '{budget,prospect}');
  perform t.user2('p3b1', 'P3 Sale B1', 'Sale Rep.', 'T3B', '{budget,prospect}');
  perform t.user2('p3b2', 'P3 Sale B2', 'Sale Rep.', 'T3B', '{budget,prospect}');
  perform t.signup('p3pend', 'P3 Pending', 'Passw0rd!x');
  reset role;
  cur := public._cur_ym(); prv := public._prev_ym(cur); ycur := extract(year from public._today())::int;

  -- ===== 1) ความปลอดภัย =====
  perform t.as_user(null);
  perform t.fails('select public.api_bgt_meta()', '42501', 'anon เรียก api_bgt_meta ไม่ได้');
  perform t.fails('select * from public.budget_targets', '42501', 'anon อ่านตาราง budget_targets ไม่ได้');
  perform t.as_user('p3a1');
  perform t.fails('select * from public.budget_targets', '42501', 'authenticated อ่าน budget_targets ตรงๆ ไม่ได้');
  perform t.fails('select * from public.budget_actuals', '42501', 'authenticated อ่าน budget_actuals ตรงๆ ไม่ได้');
  perform t.fails('select * from public.budget_ind_targets', '42501', 'authenticated อ่าน budget_ind_targets ตรงๆ ไม่ได้');
  perform t.fails('select * from public.member_history', '42501', 'authenticated อ่าน member_history ตรงๆ ไม่ได้');
  perform t.fails($q$insert into public.budget_actuals(id, year, month, team, member_id, product, biz) values ('X', 2030, 1, 'T3A', auth.uid(), 'Group EB', 'NB')$q$, '42501', 'authenticated เพิ่มยอดจริงตรงๆ ไม่ได้');
  perform t.fails($q$select public._bgt_perf(null, 2030, 1, 'month', '', '', '', '')$q$, '42501', 'authenticated เรียก _bgt_perf (ภายใน) ไม่ได้');
  perform t.fails($q$select public._reconcile(auth.uid(), 'VP', null, false, '2030-01')$q$, '42501', 'authenticated เรียก _reconcile ไม่ได้');
  perform t.fails($q$select nextval('public.budget_target_seq')$q$, '42501', 'authenticated ใช้ sequence ของเป้าไม่ได้');
  perform t.as_user('p3pend');
  perform t.fails('select public.api_bgt_meta()', 'PT403', 'ผู้ที่รออนุมัติเรียก Budget ไม่ได้');
  perform t.as_user('p3nob');
  perform t.denied('select public.api_bgt_meta()', 403, 'ผู้ไม่มีสิทธิ์โมดูล budget ถูกปฏิเสธ');
  perform t.ok(t.audit_last('ACCESS') = 'budget | DENIED(module) | ', 'audit บันทึก ACCESS budget DENIED(module)');
  -- สมาชิก (Member) ใช้ได้เฉพาะ meta / actuals (ของตัวเอง) / performance
  perform t.as_user('p3a1');
  n := t.audit_n('BUDGET', 'DENIED(member)');
  perform t.denied($q$select public.api_bgt_targets('{"year":"2030"}')$q$, 403, 'สมาชิกดูเป้าทีมไม่ได้');
  perform t.denied($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[]}')$q$, 403, 'สมาชิกบันทึกเป้าทีมไม่ได้');
  perform t.denied($q$select public.api_bgt_targets_copy_prev('{"year":"2030"}')$q$, 403, 'สมาชิกคัดลอกเป้าไม่ได้');
  perform t.denied($q$select public.api_bgt_ind_targets('{"year":"2030"}')$q$, 403, 'สมาชิกดูเป้ารายบุคคลไม่ได้');
  perform t.denied($q$select public.api_bgt_ind_targets_save('{"year":"2030"}', '{}')$q$, 403, 'สมาชิกบันทึกเป้ารายบุคคลไม่ได้');
  perform t.denied($q$select public.api_bgt_actuals_save('{"team":"T3A","year":2030,"month":1,"rows":[]}')$q$, 403, 'สมาชิกบันทึกยอดจริงไม่ได้');
  perform t.ok(t.audit_n('BUDGET', 'DENIED(member)') = n + 6, 'audit บันทึก BUDGET DENIED(member) ครบทุกครั้ง');
  perform t.ok(t.audit_last('BUDGET') = '/api/bgt/actuals | DENIED(member) | ', 'audit เก็บ path ของ endpoint ที่ถูกปฏิเสธ');

  -- ===== 2) ประวัติสมาชิก (Reconcile) =====
  perform t.ok(t.hist('p3a1') = 'member:T3A:2000-01..', 'สมาชิกใหม่มีประวัติทีมเริ่ม 2000-01');
  perform t.ok(t.hist('p3ma') = 'manager:T3A:2000-01..', 'Manager มีประวัติ manager ของทีม');
  perform t.ok(t.hist('p3ceo') = '' and t.hist('p3pend') = '', 'CEO และผู้รออนุมัติไม่มีประวัติสมาชิก');
  reset role;
  update public.profiles set role = 'VP', team = null where username = 'p3b2';
  perform t.ok(t.hist('p3b2') = 'member:T3B:2000-01..' || prv, 'ออกจากทีม: ปิดช่วงเดิมที่เดือนก่อนหน้า');
  perform t.ok(position('p3b2' in t.mem_of('T3B', split_part(prv, '-', 1)::int, split_part(prv, '-', 2)::int)) > 0
               and position('p3b2' in t.mem_of('T3B', split_part(cur, '-', 1)::int, split_part(cur, '-', 2)::int)) = 0, 'MembersOf ตามช่วงประวัติ (เดือนก่อนมี เดือนนี้ไม่มี)');
  update public.profiles set role = 'Sale Rep.', team = 'T3B' where username = 'p3b2';
  perform t.ok(t.hist('p3b2') = 'member:T3B:2000-01..' || prv || ',member:T3B:' || cur || '..', 'กลับเข้าทีม: ช่วงใหม่เริ่มเดือนปัจจุบัน');
  update public.profiles set role = 'VP', team = null where username = 'p3b2';
  perform t.ok(t.hist('p3b2') = 'member:T3B:2000-01..' || prv, 'ช่วงที่เริ่มหลังเดือนที่ปิดถูกลบทิ้ง (CloseHist)');
  update public.profiles set role = 'Sale Rep.', team = 'T3B' where username = 'p3b2';
  update public.profiles set name = 'P3 Sale B2' where username = 'p3b2';
  perform t.ok(t.hist('p3b2') = 'member:T3B:2000-01..' || prv || ',member:T3B:' || cur || '..', 'แก้ข้อมูลอื่นไม่สร้างประวัติเพิ่ม');
  n := (select count(*) from public.member_history);
  update public.teams set name = 'T3BX' where id = 'P3B';
  perform t.ok((select count(*) from public.member_history) = n and t.hist('p3b1') = 'member:T3BX:2000-01..', 'เปลี่ยนชื่อทีม: ประวัติเปลี่ยนชื่อตาม ไม่สร้างช่วงใหม่');
  update public.teams set name = 'T3B' where id = 'P3B';
  perform t.ok(t.hist('p3b1') = 'member:T3B:2000-01..' and t.hist('p3mb') = 'manager:T3B:2000-01..', 'เปลี่ยนชื่อทีมกลับ: ประวัติยังถูกต้อง');
  -- อนุมัติผ่านหน้าจัดการผู้ใช้ = เริ่มประวัติ
  perform t.signup('p3new', 'P3 New', 'Passw0rd!x');
  perform t.as_user('p3ceo');
  r := public.api_admin_update_user('p3new', '{"role":"Sale Rep.","type":"Sale","team":"T3B","active":true,"modules":["budget"]}');
  perform t.ok(t.hist('p3new') = 'member:T3B:2000-01..', 'อนุมัติบัญชีผ่าน api_admin_update_user แล้วมีประวัติทีม');

  -- ===== 3) meta =====
  perform t.as_user('p3ma');
  r := public.api_bgt_meta();
  perform t.ok(r->>'role' = 'M' and r->>'team' = 'T3A' and (r->>'year')::int = ycur and (r->>'month')::int = 1,
               'meta: role/team/ปีปัจจุบัน/เดือน 1 เมื่อยังไม่มียอด');
  perform t.ok(r->'years' @> to_jsonb(array[(r->>'year')::int - 1, (r->>'year')::int, (r->>'year')::int + 1]), 'meta: years มีปีก่อน/ปีนี้/ปีหน้า');
  perform t.ok(r->'manageTeams' = '["T3A"]'::jsonb and jsonb_array_length(r->'teams') = 1 and r->'teams'->0 = '{"team":"T3A","division":"TS","product":"Group EB"}'::jsonb,
               'meta: Manager เห็น/จัดการเฉพาะทีมตัวเอง');
  perform t.ok((r->>'canTarget')::boolean and (r->>'canEntry')::boolean and jsonb_array_length(r->'thresholds') = 5 and r->'products' = '["Group EB","IL"]'::jsonb
               and r->'bizTypes' = '["NB","RW"]'::jsonb and r->'divisions' = '["TS","AC"]'::jsonb, 'meta: สิทธิ์และค่าคงที่');
  perform t.as_user('p3a1');
  r := public.api_bgt_meta();
  perform t.ok(not (r->>'canTarget')::boolean and r->'manageTeams' = '[]'::jsonb and (r->>'sampleCount')::int = 0, 'meta: สมาชิกไม่มีสิทธิ์ตั้งเป้า/กรอกยอด');
  perform t.as_user('p3ceo');
  r := public.api_bgt_meta();
  perform t.ok(r->'teams' @> '[{"team":"T3C"}]'::jsonb and not (r->'manageTeams' @> '["T3C"]'::jsonb) and r->'manageTeams' @> '["T3A","T3B"]'::jsonb,
               'meta: CEO เห็นทุกทีม (รวมทีมที่ปิด) แต่จัดการได้เฉพาะทีมที่เปิด');

  -- ===== 4) เป้าทีม =====
  perform t.as_user('p3ma');
  r := public.api_bgt_targets_save('{"year":"2030"}', jsonb_build_object('lines', jsonb_build_array(
         jsonb_build_object('team', 'T3A', 'product', 'Group EB', 'biz', 'NB', 'prem', t.m12(200), 'comm', t.m12(20)),
         jsonb_build_object('team', 'T3A', 'product', 'Group EB', 'biz', 'RW', 'prem', t.m12(100), 'comm', t.m12(10)))));
  perform t.ok(r = '{"saved":2,"deleted":0}'::jsonb, 'บันทึกเป้าทีมใหม่ 2 แถว');
  perform t.ok(t.audit_last('SAVE_TARGET') = '2030 | OK | +T3A/Group EB/NB; +T3A/Group EB/RW', 'audit SAVE_TARGET บันทึกแถวที่เพิ่ม');
  r := public.api_bgt_targets('{"year":"2030"}');
  perform t.ok(jsonb_array_length(r->'lines') = 2 and r->'lines'->0->>'biz' = 'RW' and r->'lines'->1->>'biz' = 'NB', 'GET เป้า: RW ก่อน NB');
  x := r->'lines'->0;
  id_rw := x->>'id'; at_rw := x->>'updatedAt'; id_nb := r->'lines'->1->>'id';
  perform t.ok(id_rw ~ '^T[0-9]{3,}$' and (x->>'canEdit')::boolean and x->>'division' = 'TS' and x->>'updatedBy' = 'P3 Mgr A' and at_rw <> ''
               and x->'prem' = t.m12(100) and (x->>'year')::int = 2030, 'GET เป้า: รูปแบบแถว (id/division/canEdit/updatedBy/updatedAt/prem)');
  perform t.denied($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3B","product":"IL","biz":"NB","prem":[0,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 403, 'Manager แก้เป้าทีมอื่นไม่ได้');
  perform t.ok(t.audit_last('SAVE_TARGET') = 'T3B | DENIED | ', 'audit SAVE_TARGET DENIED ระบุทีม');
  perform t.fails_msg($q$select public.api_bgt_targets('{"year":"2050"}')$q$, 'PT400', 'ปีไม่ถูกต้อง', 'ปีนอกช่วง 2024–2040 ถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_targets('{}')$q$, 'PT400', 'ปีไม่ถูกต้อง', 'ไม่ระบุปีถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3A","product":"CO-OP","biz":"NB","prem":[],"comm":[]}]}')$q$, 'PT400', 'Product ไม่ถูกต้อง', 'Product นอกรายการถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3A","product":"IL","biz":"XX","prem":[],"comm":[]}]}')$q$, 'PT400', 'NB หรือ RW', 'Business Type นอกรายการถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3A","product":"IL","biz":"NB","prem":[1,2,3],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 'PT400', 'ครบ 12 เดือน', 'ไม่ครบ 12 เดือนถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3A","product":"IL","biz":"NB","prem":[-1,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 'PT400', 'ต้องไม่ติดลบ', 'เป้าติดลบถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3A","product":"IL","biz":"NB","prem":[100000000001,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 'PT400', '100,000 ล้าน', 'เป้าเกิน 100,000 ล้านถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3A","product":"IL","biz":"NB","prem":[0,0,0,0,0,0,0,0,0,0,0,"x"],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 'PT400', 'ตัวเลข', 'เป้าที่ไม่ใช่ตัวเลขถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3A","product":"IL","biz":"NB","prem":[0,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]},{"team":"T3A","product":"IL","biz":"NB","prem":[0,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 'PT400', 'แถวซ้ำ: T3A (IL/NB)', 'แถวซ้ำในชุดเดียวกันถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"id":"T99999","team":"T3A","product":"IL","biz":"NB","prem":[0,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 'PT404', 'ไม่พบแถวเป้า', 'id ที่ไม่มีอยู่ = 404');
  perform t.fails_msg($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3A","product":"Group EB","biz":"NB","prem":[0,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 'PT409', 'อยู่แล้ว', 'เพิ่มแถวที่มีอยู่แล้ว (ไม่ส่ง id) = 409');
  perform t.fails_msg(format($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"id":"%s","team":"T3A","product":"IL","biz":"RW","prem":[0,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0],"updatedAt":"%s"}]}')$q$, id_rw, at_rw),
                      'PT400', 'แก้ Team/Product/Type', 'เปลี่ยน Product ของแถวเดิมไม่ได้');
  perform t.fails_msg(format($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"id":"%s","team":"T3A","product":"Group EB","biz":"RW","prem":[1,1,1,1,1,1,1,1,1,1,1,1],"comm":[0,0,0,0,0,0,0,0,0,0,0,0],"updatedAt":"2000-01-01 00:00:00.000000"}]}')$q$, id_rw),
                      'PT409', 'ถูกแก้โดยผู้อื่นแล้ว', 'updatedAt ไม่ตรง (มีคนแก้ก่อน) = 409');
  perform t.fails_msg(format($q$select public.api_bgt_targets_save('{"year":"2031"}', '{"lines":[{"id":"%s","team":"T3A","product":"Group EB","biz":"RW","prem":[1,1,1,1,1,1,1,1,1,1,1,1],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, id_rw),
                      'PT404', 'ไม่พบแถวเป้า', 'id ของปีอื่นถือว่าไม่พบ');
  -- ทั้งชุดเป็นรายการเดียว: แถวแรกถูก แถวที่สองผิด = ไม่บันทึกอะไรเลย
  perform t.fails('select public.api_bgt_targets_save(''{"year":"2030"}'', ''{"lines":[{"team":"T3A","product":"IL","biz":"NB","prem":[5,5,5,5,5,5,5,5,5,5,5,5],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]},{"team":"T3A","product":"IL","biz":"RW","prem":[1],"comm":[1]}]}'')', 'PT400', 'ชุดที่มีแถวผิดถูกปฏิเสธทั้งชุด');
  perform t.ok(jsonb_array_length(public.api_bgt_targets('{"year":"2030"}')->'lines') = 2, 'ชุดที่ผิดไม่บันทึกแถวใดเลย');
  r := public.api_bgt_targets_save('{"year":"2030"}', jsonb_build_object('lines', jsonb_build_array(
         jsonb_build_object('id', id_rw, 'team', 'T3A', 'product', 'Group EB', 'biz', 'RW', 'prem', t.m12(100), 'comm', t.m12(10), 'updatedAt', at_rw))));
  perform t.ok(r = '{"saved":0,"deleted":0}'::jsonb and t.audit_last('SAVE_TARGET') = 'T3B | DENIED | ', 'บันทึกซ้ำค่าเดิม = ไม่นับ ไม่บันทึก audit');
  r := public.api_bgt_targets_save('{"year":"2030"}', jsonb_build_object('lines', jsonb_build_array(
         jsonb_build_object('id', id_rw, 'team', 'T3A', 'product', 'Group EB', 'biz', 'RW', 'prem', '["120","100","100","100","100","100","100","100","100","100","100","80"]'::jsonb, 'comm', t.m12(10), 'updatedAt', at_rw),
         jsonb_build_object('team', 'T3A', 'product', 'IL', 'biz', 'NB', 'prem', t.m12(0), 'comm', t.m12(0)))));
  perform t.ok(r = '{"saved":2,"deleted":0}'::jsonb, 'แก้แถวเดิม (ตัวเลขเป็นข้อความได้) + เพิ่มแถวใหม่');
  perform t.ok(t.audit_last('SAVE_TARGET') = '2030 | OK | T3A/Group EB/RW prem 1,200->1,200, comm 120->120; +T3A/IL/NB', 'audit SAVE_TARGET บอกยอดรวมก่อน/หลัง');
  r := public.api_bgt_targets('{"year":"2030"}');
  x := t.row_of(r->'lines', 'id', id_rw);
  perform t.ok(x->'prem'->0 = '120'::jsonb and x->'prem'->11 = '80'::jsonb, 'ค่าที่แก้ถูกบันทึก');
  s := (t.row_of(r->'lines', 'product', 'IL'))->>'id';
  perform t.as_user('p3mb');
  r := public.api_bgt_targets_save('{"year":"2030"}', jsonb_build_object('lines', jsonb_build_array(
         jsonb_build_object('team', 'T3B', 'product', 'IL', 'biz', 'NB', 'prem', t.m12(300), 'comm', t.m12(30)))));
  r := public.api_bgt_targets('{"year":"2030"}');
  perform t.ok(jsonb_array_length(r->'lines') = 1 and r->'lines'->0->>'team' = 'T3B', 'Manager เห็นเฉพาะเป้าของทีมตัวเอง');
  id_b := r->'lines'->0->>'id';
  perform t.fails_msg(format($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"deleteIds":["%s"]}')$q$, s), 'PT403', 'ไม่มีสิทธิ์ลบแถวนี้', 'Manager ลบเป้าของทีมอื่นไม่ได้');
  perform t.as_user('p3ma');
  r := public.api_bgt_targets_save('{"year":"2030"}', jsonb_build_object('deleteIds', jsonb_build_array(s, 'T99999')));
  perform t.ok(r = '{"saved":0,"deleted":1}'::jsonb and t.audit_last('SAVE_TARGET') = '2030 | OK | -T3A/IL/NB', 'ลบแถวเป้า (id ที่ไม่มีอยู่ถูกข้าม)');
  perform t.as_user('p3ceo');
  r := public.api_bgt_targets('{"year":"2030"}');
  perform t.ok(jsonb_array_length(r->'lines') = 3 and (t.row_of(r->'lines', 'team', 'T3B')->>'canEdit')::boolean, 'CEO เห็นเป้าทุกทีมและแก้ได้');
  perform t.denied($q$select public.api_bgt_targets_save('{"year":"2030"}', '{"lines":[{"team":"T3C","product":"IL","biz":"NB","prem":[0,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 403, 'ทีมที่ปิดแล้วแก้เป้าไม่ได้ (แม้เป็น CEO)');

  -- ===== 5) คัดลอกเป้าจากปีก่อน =====
  perform t.as_user('p3ma');
  r := public.api_bgt_targets_copy_prev('{"year":"2031"}');
  perform t.ok(r = '{"copied":2,"skipped":0}'::jsonb, 'คัดลอกเป้าปีก่อนเฉพาะทีมที่จัดการได้');
  perform t.ok(t.audit_last('COPY_TARGET') = '2030->2031 | OK | 2 lines', 'audit COPY_TARGET');
  r := public.api_bgt_targets_copy_prev('{"year":"2031"}');
  perform t.ok(r = '{"copied":0,"skipped":2}'::jsonb, 'คัดลอกซ้ำ: ข้ามแถวที่มีอยู่แล้ว ไม่เขียนทับ');
  perform t.fails_msg($q$select public.api_bgt_targets_copy_prev('{"year":"2033"}')$q$, 'PT400', 'ไม่มีเป้าปี 2032', 'ปีก่อนไม่มีเป้า = แจ้งข้อผิดพลาด');
  r := public.api_bgt_targets('{"year":"2031"}');
  perform t.ok(t.row_of(r->'lines', 'biz', 'RW')->'prem'->0 = '120'::jsonb and t.row_of(r->'lines', 'biz', 'RW')->>'updatedBy' = 'P3 Mgr A', 'แถวที่คัดลอกมีค่าเท่าปีก่อน');

  -- ===== 6) เป้ารายบุคคล =====
  perform t.as_user('p3ma');
  r := public.api_bgt_ind_targets('{"year":"2030","team":"T3B"}');
  perform t.ok(r->>'team' = 'T3A' and (select string_agg(e->>'memberId', ',') from jsonb_array_elements(r->'rows') e) = 'p3a1,p3a2,p3nob',
               'Manager: ใช้ทีมตัวเองเสมอ รายชื่อ = Member ที่ใช้งานอยู่ของทีม');
  perform t.ok(r->'rows'->0->'prem' = t.m12(0) and not (r->'rows'->0->>'has')::boolean and r->'rows'->0->>'updatedAt' = '', 'ยังไม่มีเป้ารายบุคคล = 0 ทุกเดือน');
  r := public.api_bgt_ind_targets_save('{"year":"2030"}', jsonb_build_object('rows', jsonb_build_array(
         jsonb_build_object('memberId', 'p3a1', 'prem', t.m12(250), 'comm', t.m12(25), 'updatedAt', ''),
         jsonb_build_object('memberId', 'p3a2', 'prem', t.m12(0), 'comm', t.m12(0), 'updatedAt', ''))));
  perform t.ok(r = '{"saved":1}'::jsonb and t.audit_last('SAVE_IND_TARGET') = 'T3A 2030 | OK | +P3 Sale A1', 'บันทึกเป้ารายบุคคล (แถวที่เป็น 0 ทั้งหมดถูกข้าม)');
  r := public.api_bgt_ind_targets('{"year":"2030"}');
  x := t.row_of(r->'rows', 'memberId', 'p3a1'); at_a1 := x->>'updatedAt';
  perform t.ok((x->>'has')::boolean and x->'prem' = t.m12(250) and at_a1 <> '' and not (t.row_of(r->'rows', 'memberId', 'p3a2')->>'has')::boolean, 'GET เป้ารายบุคคลหลังบันทึก');
  perform t.fails_msg($q$select public.api_bgt_ind_targets_save('{"year":"2030"}', '{"rows":[{"memberId":"p3b1","prem":[0,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 'PT400', 'ไม่ใช่สมาชิกของทีมนี้', 'คนนอกทีมถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_ind_targets_save('{"year":"2030"}', '{"rows":[{"memberId":"p3a2","prem":[-5,0,0,0,0,0,0,0,0,0,0,0],"comm":[0,0,0,0,0,0,0,0,0,0,0,0]}]}')$q$, 'PT400', 'ตัวเลขเป้าของ P3 Sale A2', 'เป้ารายบุคคลติดลบถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_ind_targets_save('{"year":"2030"}', '{"rows":[{"memberId":"p3a1","prem":[1,1,1,1,1,1,1,1,1,1,1,1],"comm":[0,0,0,0,0,0,0,0,0,0,0,0],"updatedAt":""}]}')$q$, 'PT409', 'ถูกแก้โดยผู้อื่นแล้ว', 'เป้ารายบุคคล: updatedAt ไม่ตรง = 409');
  r := public.api_bgt_ind_targets_save('{"year":"2030"}', jsonb_build_object('rows', jsonb_build_array(
         jsonb_build_object('memberId', 'p3a1', 'prem', t.m12(250), 'comm', t.m12(30), 'updatedAt', at_a1))));
  perform t.ok(r = '{"saved":1}'::jsonb and t.audit_last('SAVE_IND_TARGET') = 'T3A 2030 | OK | P3 Sale A1 prem 3,000->3,000', 'แก้เป้ารายบุคคล');
  perform t.as_user('p3ceo');
  perform t.fails_msg($q$select public.api_bgt_ind_targets('{"year":"2030"}')$q$, 'PT403', 'ไม่ระบุทีม', 'CEO ต้องระบุทีม');
  perform t.fails_msg($q$select public.api_bgt_ind_targets('{"year":"2030","team":"T3C"}')$q$, 'PT403', 'ไม่มีสิทธิ์', 'ทีมที่ปิดแล้วดูเป้ารายบุคคลไม่ได้');
  r := public.api_bgt_ind_targets('{"year":"2030","team":"T3B"}');
  perform t.ok(r->>'team' = 'T3B' and jsonb_array_length(r->'rows') = 3, 'CEO ดูเป้ารายบุคคลของทีมที่เลือก');

  -- ===== 7) ยอดจริง =====
  perform t.as_user('p3ma');
  r := public.api_bgt_actuals_save(jsonb_build_object('team', 'T3A', 'year', 2030, 'month', 1, 'rows', jsonb_build_array(
         jsonb_build_object('memberId', 'p3a1', 'nbPrem', 150, 'rwPrem', 60, 'nbComm', 15, 'rwComm', 6, 'remark', '', 'updatedAt', ''),
         jsonb_build_object('memberId', 'p3a2', 'nbPrem', 30, 'rwPrem', null, 'nbComm', 3, 'rwComm', null, 'remark', '  ลูกค้าใหม่  ', 'updatedAt', ''),
         jsonb_build_object('memberId', 'p3nob', 'nbPrem', null, 'rwPrem', null, 'nbComm', null, 'rwComm', null, 'remark', '', 'updatedAt', ''))));
  perform t.ok(r = '{"saved":3}'::jsonb, 'บันทึกยอดจริง: NB/RW แยกรายการ ช่องว่างทั้งคู่ = ไม่บันทึก');
  perform t.ok(t.audit_last('SAVE_ACTUAL') = 'T3A 2030-01 | OK | P3 Sale A1 NB +150/15; P3 Sale A1 RW +60/6; P3 Sale A2 NB +30/3', 'audit SAVE_ACTUAL');
  r := public.api_bgt_actuals('{"year":"2030","month":"1","team":"T3B"}');
  perform t.ok(r->>'team' = 'T3A' and r->>'product' = 'Group EB' and (r->>'canEdit')::boolean and jsonb_array_length(r->'rows') = 3, 'GET ยอดจริง: Manager ได้ทีมตัวเองเสมอ');
  x := t.row_of(r->'rows', 'memberId', 'p3a1');
  perform t.ok((x->>'nbPrem')::numeric = 150 and (x->>'rwComm')::numeric = 6 and (x->>'has')::boolean and x->>'updatedBy' = 'P3 Mgr A' and x->>'updatedAt' <> '' and not (x->>'sample')::boolean,
               'GET ยอดจริง: ค่าของแต่ละคน');
  x := t.row_of(r->'rows', 'memberId', 'p3a2');
  perform t.ok(x->'rwPrem' = 'null'::jsonb and x->>'remark' = 'ลูกค้าใหม่', 'ช่องว่าง = null (ต่างจาก 0) และตัดช่องว่างหัวท้ายของ Remark');
  perform t.ok(not (t.row_of(r->'rows', 'memberId', 'p3nob')->>'has')::boolean, 'คนที่ยังไม่บันทึก has = false');
  at_a1 := t.row_of(r->'rows', 'memberId', 'p3a1')->>'updatedAt';
  perform t.fails_msg($q$select public.api_bgt_actuals_save('{"team":"T3A","year":2030,"month":1,"rows":[{"memberId":"p3a2","nbPrem":-10,"remark":" "}]}')$q$, 'PT400', 'ต้องระบุเหตุผลในช่อง Remark', 'ยอดติดลบต้องมี Remark');
  perform t.fails_msg(format($q$select public.api_bgt_actuals_save('{"team":"T3A","year":2030,"month":1,"rows":[{"memberId":"p3a2","nbPrem":1,"remark":"%s"}]}')$q$, repeat('ก', 501)), 'PT400', 'Remark ยาวเกินไป', 'Remark เกิน 500 ตัวอักษร');
  perform t.fails_msg($q$select public.api_bgt_actuals_save('{"team":"T3A","year":2030,"month":1,"rows":[{"memberId":"p3b1","nbPrem":1}]}')$q$, 'PT400', 'ไม่ใช่สมาชิกของทีมนี้', 'คนนอกทีมถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_actuals_save('{"team":"T3A","year":2030,"month":1,"rows":[{"memberId":"p3a2","nbPrem":-100000000001,"remark":"x"}]}')$q$, 'PT400', 'ตัวเลขของ P3 Sale A2', 'ยอดติดลบเกินขอบเขตถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_actuals_save('{"team":"T3A","year":2030,"month":13,"rows":[]}')$q$, 'PT400', 'ปี/เดือนไม่ถูกต้อง', 'เดือนนอกช่วงถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_actuals_save('{"team":"T3A","year":2030,"month":1,"rows":[{"memberId":"p3a1","nbPrem":1,"updatedAt":""}]}')$q$, 'PT409', 'ถูกแก้โดยผู้อื่นแล้ว', 'ยอดที่มีอยู่แล้วแต่ไม่ส่ง updatedAt = 409');
  perform t.denied($q$select public.api_bgt_actuals_save('{"team":"T3B","year":2030,"month":1,"rows":[]}')$q$, 403, 'Manager บันทึกยอดทีมอื่นไม่ได้');
  perform t.ok(t.audit_last('SAVE_ACTUAL') = 'T3B | DENIED | ', 'audit SAVE_ACTUAL DENIED');
  r := public.api_bgt_actuals_save(jsonb_build_object('team', 'T3A', 'year', 2030, 'month', 1, 'rows', jsonb_build_array(
         jsonb_build_object('memberId', 'p3a1', 'nbPrem', 150, 'rwPrem', 60, 'nbComm', 15, 'rwComm', 6, 'remark', '', 'updatedAt', at_a1))));
  perform t.ok(r = '{"saved":0}'::jsonb, 'บันทึกค่าเดิมซ้ำ = ไม่มีการเปลี่ยนแปลง');
  r := public.api_bgt_actuals_save(jsonb_build_object('team', 'T3A', 'year', 2030, 'month', 1, 'rows', jsonb_build_array(
         jsonb_build_object('memberId', 'p3a1', 'nbPrem', 150, 'rwPrem', null, 'nbComm', 15, 'rwComm', null, 'remark', '', 'updatedAt', at_a1))));
  perform t.ok(r = '{"saved":1}'::jsonb and t.audit_last('SAVE_ACTUAL') = 'T3A 2030-01 | OK | P3 Sale A1 RW ลบ', 'ล้างช่องทั้งคู่ = ลบรายการนั้น');
  at_a1 := t.row_of(public.api_bgt_actuals('{"year":"2030","month":"1"}')->'rows', 'memberId', 'p3a1')->>'updatedAt';
  r := public.api_bgt_actuals_save(jsonb_build_object('team', 'T3A', 'year', 2030, 'month', 1, 'rows', jsonb_build_array(
         jsonb_build_object('memberId', 'p3a1', 'nbPrem', 150, 'rwPrem', 60, 'nbComm', 15, 'rwComm', '6', 'remark', '', 'updatedAt', at_a1))));
  perform t.ok(r = '{"saved":1}'::jsonb, 'เพิ่มกลับ (ตัวเลขเป็นข้อความได้)');
  -- เดือน 2 และปีก่อน (2029) สำหรับทดสอบผลงาน, ยอดติดลบพร้อมเหตุผล
  r := public.api_bgt_actuals_save('{"team":"T3A","year":2030,"month":2,"rows":[{"memberId":"p3a1","nbPrem":320,"nbComm":32,"remark":""},{"memberId":"p3a2","nbPrem":-20,"nbComm":-2,"remark":"ยกเลิกกรมธรรม์"}]}');
  perform t.ok(r = '{"saved":2}'::jsonb, 'ยอดติดลบที่มีเหตุผลบันทึกได้');
  r := public.api_bgt_actuals_save('{"team":"T3A","year":2029,"month":1,"rows":[{"memberId":"p3a1","nbPrem":200,"nbComm":20}]}');
  perform t.as_user('p3mb');
  r := public.api_bgt_actuals_save('{"team":"T3B","year":2030,"month":1,"rows":[{"memberId":"p3b1","nbPrem":100,"nbComm":10}]}');
  perform t.ok(r = '{"saved":1}'::jsonb, 'Manager ทีม B บันทึกยอดทีมตัวเอง');
  perform t.as_user('p3a1');
  r := public.api_bgt_actuals('{"year":"2030","month":"1","team":"T3B"}');
  perform t.ok(r->>'team' = 'T3A' and jsonb_array_length(r->'rows') = 1 and r->'rows'->0->>'memberId' = 'p3a1' and not (r->>'canEdit')::boolean,
               'สมาชิกเห็นยอดจริงเฉพาะแถวของตัวเอง');
  perform t.as_user('p3ceo');
  perform t.fails_msg($q$select public.api_bgt_actuals('{"year":"2030","month":"1"}')$q$, 'PT400', 'กรุณาเลือกทีม', 'CEO ต้องเลือกทีม');
  perform t.fails_msg($q$select public.api_bgt_actuals('{"year":"2030","month":"0","team":"T3A"}')$q$, 'PT400', 'ปี/เดือนไม่ถูกต้อง', 'เดือน 0 ถูกปฏิเสธ');
  r := public.api_bgt_actuals('{"year":"2030","month":"1","team":"T3C"}');
  perform t.ok(not (r->>'canEdit')::boolean and r->'rows' = '[]'::jsonb, 'ทีมที่ปิดแล้ว: ดูได้แต่แก้ไม่ได้');
  -- ผู้ใช้ที่ปิดบัญชี: ยังเป็นสมาชิกในเดือนที่มียอด แต่ไม่อยู่ในเดือนอื่น / ไม่อยู่ในเป้ารายบุคคล
  reset role;
  update public.profiles set active = false where username = 'p3nob';
  perform t.ok(t.mem_of('T3A', 2030, 1) = 'p3a1,p3a2' and t.mem_of('T3A', 2030, 3) = 'p3a1,p3a2', 'ปิดบัญชีแล้วไม่มียอด = ไม่อยู่ในรายชื่อเดือนนั้น');
  update public.profiles set active = false where username = 'p3a2';
  perform t.ok(t.mem_of('T3A', 2030, 1) = 'p3a1,p3a2' and t.mem_of('T3A', 2030, 3) = 'p3a1', 'ปิดบัญชีแล้วแต่มียอดเดือนนั้น = ยังอยู่ในรายชื่อเดือนนั้น');
  perform t.as_user('p3ma');
  perform t.ok((select string_agg(e->>'memberId', ',') from jsonb_array_elements(public.api_bgt_ind_targets('{"year":"2030"}')->'rows') e) = 'p3a1', 'เป้ารายบุคคลแสดงเฉพาะสมาชิกที่ใช้งานอยู่');
  reset role;
  update public.profiles set active = true where username in ('p3a2', 'p3nob');

  -- ===== 8) ผลงาน (performance) =====
  -- เป้า 2030: T3A RW 120,100×10,80 / NB 200 ต่อเดือน (prem) ; T3B NB IL 300 ต่อเดือน
  -- ยอดจริง 2030: ม.ค. T3A = 150+60+30 = 240, ก.พ. T3A = 320-20 = 300, ม.ค. T3B = 100 ; ปี 2029 ม.ค. T3A = 200
  perform t.as_user('p3ma');
  r := public.api_bgt_performance('{"year":"2030","month":"1","period":"month","team":"All","product":"All","biz":"All"}');
  x := r->'prem';
  perform t.ok(r->>'scope' = 'team' and r->>'label' = 'M1' and r->'months' = '[1]'::jsonb and (r->>'hasData')::boolean, 'performance: scope ทีม / เดือน 1');
  perform t.ok((x->>'budget')::numeric = 320 and (x->>'actual')::numeric = 240 and (x->>'ach')::numeric = 75.00 and (x->>'remaining')::numeric = 80 and (x->>'surplus')::numeric = 0,
               'performance: เป้า/ยอด/% (240/320 = 75.00) / คงเหลือ');
  perform t.ok((x->>'annualBudget')::numeric = 3600 and (x->>'monthBudget')::numeric = 320 and (x->>'monthActual')::numeric = 240
               and (x->>'prevActual')::numeric = 200 and (x->>'yoy')::numeric = 20.00, 'performance: เป้าทั้งปี / YoY ((240-200)/200 = 20.00)');
  perform t.ok((r->'comm'->>'budget')::numeric = 30 and (r->'comm'->>'actual')::numeric = 24 and (r->'comm'->>'ach')::numeric = 80.00, 'performance: Commission');
  x := t.row_of(r->'teams', 'team', 'T3A');
  perform t.ok(jsonb_array_length(r->'teams') = 1 and x->>'status' = 'Below Target' and (x->>'achPrem')::numeric = 75.00 and (x->>'members')::int = 3
               and x->>'division' = 'TS' and x->>'lastUpdated' <> '', 'performance: แถวทีม (สถานะ/จำนวนสมาชิก)');
  x := t.row_of(r->'members', 'memberId', 'p3a1');
  perform t.ok((x->>'actualPrem')::numeric = 210 and (x->>'indTargetPrem')::numeric = 250 and (x->>'achPrem')::numeric = 84.00
               and (x->>'teamContribution')::numeric = 65.63 and (x->>'salesContribution')::numeric = 87.50 and (x->>'remaining')::numeric = 40
               and x->>'status' = 'Near Target' and (x->>'hasTarget')::boolean, 'performance: แถวสมาชิก (เทียบเป้ารายบุคคล/สัดส่วนในทีม ปัดแบบ AwayFromZero)');
  x := t.row_of(r->'members', 'memberId', 'p3a2');
  perform t.ok(x->'achPrem' = 'null'::jsonb and x->'remaining' = 'null'::jsonb and x->>'status' = 'No Target' and not (x->>'hasTarget')::boolean, 'สมาชิกไม่มีเป้ารายบุคคล = No Target');
  perform t.ok(t.row_of(r->'members', 'memberId', 'p3nob')->>'status' = 'No Target', 'สมาชิกที่ไม่มียอด/ไม่มีเป้า = No Target');
  perform t.ok(r->'topTeam' = '{"name":"T3A","actualPrem":240}'::jsonb and r->'topMember' = '{"name":"P3 Sale A1","actualPrem":210}'::jsonb and r->'exec' = 'null'::jsonb,
               'performance: Top Team / Top Member, ไม่มี exec สำหรับ Manager');
  perform t.ok(jsonb_array_length(r->'monthly') = 12 and (r->'monthly'->1->>'actualPrem')::numeric = 300 and (r->'monthly'->1->>'hasData')::boolean
               and not (r->'monthly'->2->>'hasData')::boolean and (r->'monthly'->0->>'budgetPrem')::numeric = 320, 'performance: รายเดือน 12 เดือน');
  perform t.ok(r->'split' = '[{"biz":"NB","budgetPrem":200,"actualPrem":180,"budgetComm":20,"actualComm":18},{"biz":"RW","budgetPrem":120,"actualPrem":60,"budgetComm":10,"actualComm":6}]'::jsonb,
               'performance: แยก NB/RW');
  r := public.api_bgt_performance('{"year":"2030","month":"2","period":"ytd","team":"All","product":"All","biz":"All"}');
  perform t.ok(r->>'label' = 'YTD' and (r->'prem'->>'budget')::numeric = 620 and (r->'prem'->>'actual')::numeric = 540 and (r->'prem'->>'ach')::numeric = 87.10
               and (r->'prem'->>'ytdBudget')::numeric = 620, 'performance: YTD ม.ค.–ก.พ. (540/620 = 87.10)');
  r := public.api_bgt_performance('{"year":"2030","month":"2","period":"quarter","team":"All","product":"All","biz":"All"}');
  perform t.ok(r->>'label' = 'Q1' and r->'months' = '[1,2,3]'::jsonb and (r->'prem'->>'budget')::numeric = 920 and (r->'prem'->>'ach')::numeric = 58.70, 'performance: ไตรมาส (540/920 = 58.70)');
  r := public.api_bgt_performance('{"year":"2030","month":"5","period":"year","team":"All","product":"All","biz":"All"}');
  perform t.ok(r->>'label' = 'FY' and jsonb_array_length(r->'months') = 12 and (r->'prem'->>'budget')::numeric = 3600 and (r->'prem'->>'ytdBudget')::numeric = 1520, 'performance: ทั้งปี');
  r := public.api_bgt_performance('{"year":"2030","month":"5","period":"month","team":"All","product":"All","biz":"All"}');
  perform t.ok(not (r->>'hasData')::boolean and t.row_of(r->'teams', 'team', 'T3A')->>'status' = 'No Data' and r->'topTeam' = 'null'::jsonb
               and r->'prem'->'yoy' = 'null'::jsonb, 'performance: เดือนที่ยังไม่มียอด = No Data / ไม่คำนวณ YoY');
  r := public.api_bgt_performance('{"year":"2030","month":"1","period":"month","team":"All","product":"All","biz":"NB"}');
  perform t.ok((r->'prem'->>'budget')::numeric = 200 and (r->'prem'->>'actual')::numeric = 180 and (r->'split'->1->>'actualPrem')::numeric = 0 and (r->'split'->1->>'budgetPrem')::numeric = 120,
               'performance: กรองเฉพาะ NB (ยอด RW ในตารางแยกเป็น 0 เหมือนระบบเดิม)');
  r := public.api_bgt_performance('{"year":"2030","month":"1","period":"month","team":"All","product":"IL","biz":"All"}');
  perform t.ok((r->'prem'->>'budget')::numeric = 0 and r->'prem'->'ach' = 'null'::jsonb and t.row_of(r->'teams', 'team', 'T3A')->>'status' = 'No Target', 'performance: ไม่มีเป้า = No Target');
  r := public.api_bgt_performance('{"year":"2030","month":"1","period":"bogus","team":"All","product":"All","biz":"All"}');
  perform t.ok(r->>'period' = 'month', 'performance: period ที่ไม่รู้จัก = month');
  perform t.denied($q$select public.api_bgt_performance('{"year":"2030","month":"1","team":"T3B"}')$q$, 403, 'Manager ดูผลงานทีมอื่นไม่ได้');
  perform t.ok(t.audit_last('VIEW_PERF') = 'T3B | DENIED | ', 'audit VIEW_PERF DENIED');
  perform t.fails_msg($q$select public.api_bgt_performance('{"year":"2030","month":"1","team":"NOPE"}')$q$, 'PT400', 'ทีมไม่ถูกต้อง', 'ทีมที่ไม่มีอยู่ถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_bgt_performance('{"year":"2030","month":"x"}')$q$, 'PT400', 'ปี/เดือนไม่ถูกต้อง', 'เดือนไม่ใช่ตัวเลขถูกปฏิเสธ');
  -- สมาชิก: ใช้เป้ารายบุคคล และเห็นเฉพาะของตัวเอง
  perform t.as_user('p3a1');
  r := public.api_bgt_performance('{"year":"2030","month":"1","period":"month","team":"All","product":"All","biz":"All"}');
  perform t.ok(r->>'scope' = 'self' and (r->'prem'->>'budget')::numeric = 250 and (r->'prem'->>'actual')::numeric = 210 and (r->'prem'->>'ach')::numeric = 84.00
               and (r->'prem'->>'prevActual')::numeric = 200 and (r->'prem'->>'yoy')::numeric = 5.00, 'performance สมาชิก: เทียบเป้ารายบุคคล');
  perform t.ok(r->'teams' = '[]'::jsonb and r->'split' = '[]'::jsonb and jsonb_array_length(r->'members') = 1 and r->'members'->0->>'memberId' = 'p3a1'
               and r->'topMember' = 'null'::jsonb and r->'exec' = 'null'::jsonb, 'performance สมาชิก: ไม่เห็นข้อมูลทีม/คนอื่น');
  perform t.as_user('p3a2');
  r := public.api_bgt_performance('{"year":"2030","month":"2","period":"month","team":"All","product":"All","biz":"All"}');
  perform t.ok((r->'prem'->>'actual')::numeric = -20 and (r->'prem'->>'budget')::numeric = 0 and r->'prem'->'ach' = 'null'::jsonb, 'performance สมาชิก: ยอดติดลบ / ไม่มีเป้า');
  -- CEO: ทุกทีม + exec
  perform t.as_user('p3ceo');
  r := public.api_bgt_performance('{"year":"2030","month":"1","period":"month","team":"All","product":"All","biz":"All"}');
  perform t.ok(r->>'scope' = 'company' and r->'teams' @> '[{"team":"T3A"},{"team":"T3B"},{"team":"T3C"}]'::jsonb and (r->'prem'->>'budget')::numeric = 620
               and (r->'prem'->>'actual')::numeric = 340, 'performance CEO: รวมทุกทีม (รวมทีมที่ปิด)');
  perform t.ok(t.row_of(r->'teams', 'team', 'T3B')->>'status' = 'Critical' and (t.row_of(r->'teams', 'team', 'T3B')->>'achPrem')::numeric = 33.33, 'performance CEO: T3B 100/300 = 33.33 Critical');
  x := r->'exec';
  perform t.ok(x->'divisions' = '["TS","AC"]'::jsonb and jsonb_array_length(x->'nbrw') = 6 and jsonb_array_length(x->'products') = 4, 'exec: โครงสร้าง');
  perform t.ok(x->'nbrw'->0 = '{"label":"Premium — NB","per":[2400,3600],"total":6000,"pct":83.33,"prev":null,"vsPrev":null}'::jsonb, 'exec: Premium — NB แยก Division และ % ของทั้งหมด');
  perform t.ok((x->'nbrw'->2->>'total')::numeric = 7200 and (x->'nbrw'->2->>'pct')::numeric = 100.00 and x->'nbrw'->5->>'label' = 'Commission — Total'
               and (x->'nbrw'->5->>'total')::numeric = 720, 'exec: รวม Premium / Commission');
  perform t.ok(x->'products'->2 = '{"label":"IL — Premium","per":[0,3600],"total":3600,"pct":50.00,"prev":null,"vsPrev":null}'::jsonb, 'exec: แยก Product');
  r := public.api_bgt_performance('{"year":"2031","month":"1","period":"month","team":"All","product":"All","biz":"All"}');
  perform t.ok(r->'exec'->'nbrw'->0 = '{"label":"Premium — NB","per":[2400,0],"total":2400,"pct":66.67,"prev":6000,"vsPrev":-60.00}'::jsonb, 'exec: เทียบปีก่อน (2400 เทียบ 6000 = -60.00)');
  r := public.api_bgt_performance('{"year":"2030","month":"1","period":"month","team":"All","product":"All","biz":"All","division":"AC"}');
  perform t.ok(not (r->'teams' @> '[{"team":"T3A"}]'::jsonb) and r->'teams' @> '[{"team":"T3B"}]'::jsonb, 'performance CEO: กรอง Division');
  r := public.api_bgt_performance('{"year":"2030","month":"1","period":"month","team":"T3B","product":"All","biz":"All"}');
  perform t.ok(jsonb_array_length(r->'teams') = 1 and (r->'prem'->>'actual')::numeric = 100 and r->'topMember' = '{"name":"P3 Sale B1","actualPrem":100}'::jsonb, 'performance CEO: เลือกทีมเดียว');

  -- ===== 9) ข้อมูลตัวอย่าง (clear-sample) =====
  reset role;
  insert into public.budget_actuals(id, year, month, team, member_id, product, biz, prem, comm, sample)
    select 'A9001', 2030, 3, 'T3A', id, 'Group EB', 'NB', 1, 1, true from public.profiles where username = 'p3a1';
  perform t.as_user('p3ma');
  perform t.ok((public.api_bgt_meta()->>'sampleCount')::int = 1, 'meta: นับข้อมูลตัวอย่าง');
  perform t.fails_msg('select public.api_bgt_clear_sample()', 'PT403', 'เฉพาะ VP / AVP', 'Manager ล้างข้อมูลตัวอย่างไม่ได้');
  perform t.as_user('p3ceo');
  r := public.api_bgt_clear_sample();
  perform t.ok(r = '{"actuals":1,"individualTargets":0}'::jsonb and t.audit_last('CLEAR_SAMPLE') = 'budget | OK | actual 1, individual target 0', 'CEO ล้างข้อมูลตัวอย่าง');
  perform t.ok((public.api_bgt_meta()->>'sampleCount')::int = 0 and (public.api_bgt_performance('{"year":"2030","month":"3","period":"month"}')->'prem'->>'actual')::numeric = 0,
               'ล้างแล้วไม่เหลือข้อมูลตัวอย่าง และยอดจริงที่ผู้ใช้กรอกยังอยู่');

  -- ===== 10) ทีม: นับการอ้างอิงจริง =====
  perform t.as_user('p3ceo');
  x := (select tm from jsonb_array_elements(public.api_admin_teams()->'teams') tm where tm->>'name' = 'T3A');
  perform t.ok((x->'refs'->>'targets')::int = 4 and (x->'refs'->>'actuals')::int = 6 and (x->'refs'->>'history')::int = 4 and not (x->>'canDelete')::boolean,
               'ทีม: นับเป้า/ยอดจริง/ประวัติ และลบไม่ได้');
  x := (select tm from jsonb_array_elements(public.api_admin_teams()->'teams') tm where tm->>'name' = 'T3C');
  perform t.ok((x->'refs'->>'targets')::int = 0 and (x->>'canDelete')::boolean, 'ทีมที่ไม่มีข้อมูลอ้างอิงลบได้');
  reset role;
  perform t.fails($q$delete from public.teams where name = 'T3A'$q$, '23503', 'ลบทีมที่มีเป้า/ยอดจริงไม่ได้ (foreign key)');
end $$;
