-- ทดสอบระยะที่ 4 (ย้ายลูกทีม / เปลี่ยน Manager / โอนดีล / เรียงทีม) -- รันต่อจาก phase1-3 (ใช้ helper t.* ของไฟล์เหล่านั้น) -- ข้อมูลสมมติทั้งหมด
-- "เวลาผ่านไปจนถึงเดือนที่มีผล" จำลองด้วยการแก้ eff ของรายการที่รอมีผลให้เป็นเดือนปัจจุบันโดยตรง แล้วเรียก API ใดก็ได้

create or replace function t.deal(un text, co text) returns text language plpgsql as $$
declare r jsonb;
begin
  perform t.as_user(un);
  r := public.api_prospect_create(jsonb_build_object('company', co, 'products', 'Group EB', 'status', 'New Business', 'month', '3',
         'estPremium', 1000, 'commPct', 0.1, 'probability', 0.5, 'members', 5));
  reset role;
  return r->>'id';
end $$;
create or replace function t.mv_status(un text) returns text language sql security definer as $$
  select coalesce(string_agg(m.status, ',' order by m.id), '') from public.team_moves m join public.profiles p on p.id = m.user_id where p.username = un
$$;
create or replace function t.mv_count() returns int language sql security definer as $$ select count(*)::int from public.team_moves $$;
create or replace function t.team_of(un text) returns text language sql security definer as $$ select coalesce(team, '') from public.profiles where username = un $$;
create or replace function t.role_of(un text) returns text language sql security definer as $$ select role from public.profiles where username = un $$;
create or replace function t.deal_of(pid text) returns text language sql security definer as $$
  select p.team || '|' || p.sales || '|' || x.username || '|' || coalesce(p.updated_by, '') from public.prospects p join public.profiles x on x.id = p.owner_id where p.id = pid
$$;
create or replace function t.last_ph(pid text) returns text language sql security definer as $$
  select usr || ': ' || text from public.prospect_history where prospect_id = pid order by id desc limit 1
$$;
create or replace function t.act(id text, y int, m int, tm text, un text, biz text) returns void language sql security definer as $$
  insert into public.budget_actuals(id, year, month, team, member_id, product, biz, prem, comm)
  select $1, $2, $3, $4, p.id, 'Group EB', $6, 10, 1 from public.profiles p where p.username = $5
$$;
create or replace function t.act_team(id text) returns text language sql security definer as $$ select team from public.budget_actuals where id = $1 $$;

do $$
declare r jsonb; x jsonb; n int; s text; cur text; prv text; nxt text; fy int; fut text; ids jsonb; d1 text; d2 text; d3 text; d4 text; d5 text; d6 text; ver text;
        cy int; cm int; py int; pm int; mid int; mid2 int;
begin
  reset role;
  insert into public.teams(id, name, division, product, active, ord) values
    ('P4A', 'T4A', 'TS', 'Group EB', true, 70), ('P4B', 'T4B', 'AC', 'Group EB', true, 71), ('P4C', 'T4C', 'TS', 'IL', true, 72),
    ('P4D', 'T4D', 'TS', 'Group EB', false, 73), ('P4E', 'T4E', 'TS', 'Group EB', true, 74), ('P4F', 'T4F', 'TS', 'Group EB', true, 75)
  on conflict (id) do nothing;
  perform t.user2('p4ceo', 'P4 CEO', 'VP', null, '{budget,prospect,admin}');
  perform t.user2('p4ma', 'P4 Mgr A', 'M', 'T4A', '{budget,prospect}');
  perform t.user2('p4a1', 'P4 Sale A1', 'Sale Rep.', 'T4A', '{budget,prospect}');
  perform t.user2('p4a2', 'P4 Sale A2', 'Sale Rep.', 'T4A', '{budget,prospect}');
  perform t.user2('p4a3', 'P4 Sale A3', 'Sale Rep.', 'T4A', '{prospect}');
  perform t.user2('p4a4', 'P4 Sale A4', 'Sale Rep.', 'T4A', '{budget,prospect}');
  perform t.user2('p4mb', 'P4 Mgr B', 'M', 'T4B', '{budget,prospect}');
  perform t.user2('p4b1', 'P4 Sale B1', 'Sale Rep.', 'T4B', '{budget,prospect}');
  perform t.user2('p4c1', 'P4 Sale C1', 'Sale Rep.', 'T4C', '{budget,prospect}');
  perform t.user2('p4e1', 'P4 Sale E1', 'Sale Rep.', 'T4E', '{prospect}');
  perform t.user2('p4e2', 'P4 Sale E2', 'Sale Rep.', 'T4E', '{prospect}');
  perform t.user2('p4mgr2', 'P4 Mgr Two', 'M', 'T4F', '{budget,prospect,admin}');   -- ผู้ดูแลที่ไม่ใช่ CEO (มีสิทธิ์ admin)
  perform t.user2('p4noadm', 'P4 No Admin', 'Sale Rep.', 'T4F', '{prospect}');
  perform t.signup('p4pend', 'P4 Pending', 'Passw0rd!x');
  reset role;
  cur := public._cur_ym(); prv := public._prev_ym(cur);
  cy := split_part(cur, '-', 1)::int; cm := split_part(cur, '-', 2)::int; py := split_part(prv, '-', 1)::int; pm := split_part(prv, '-', 2)::int;
  fy := cy + 2; fut := fy || '-03';
  nxt := to_char((cur || '-01')::date + interval '1 month', 'YYYY-MM');
  d1 := t.deal('p4a1', 'บริษัท สี่เอหนึ่ง จำกัด');
  d2 := t.deal('p4a1', 'บริษัท สี่เอหนึ่งปิด จำกัด');
  d3 := t.deal('p4a3', 'บริษัท สี่เอสาม จำกัด');
  d4 := t.deal('p4b1', 'บริษัท สี่บีหนึ่ง จำกัด');
  update public.prospects set probability = 1 where id = d2;   -- ดีลที่ปิดแล้ว (Win) ไม่ย้าย/ไม่โอน

  -- ===== 1) ความปลอดภัย =====
  perform t.as_user(null);
  perform t.fails($q$select public.api_admin_team_transfer('{}', '{}')$q$, '42501', 'anon เรียก api_admin_team_transfer ไม่ได้');
  perform t.as_user('p4a1');
  perform t.fails('select * from public.team_moves', '42501', 'authenticated อ่าน team_moves ตรงๆ ไม่ได้');
  perform t.fails($q$insert into public.team_moves(user_id, from_team, to_team, eff, reason, deal_mode, by_user) values (auth.uid(), 'T4A', 'T4B', '2030-01', 'xx', 'none', 'x')$q$, '42501', 'authenticated เพิ่ม team_moves ตรงๆ ไม่ได้');
  perform t.fails('select public._do_move(1)', '42501', 'authenticated เรียก _do_move (ภายใน) ไม่ได้');
  perform t.fails('select public._apply_due()', '42501', 'authenticated เรียก _apply_due (ภายใน) ไม่ได้');
  perform t.fails('select * from public._eff_hists()', '42501', 'authenticated เรียก _eff_hists (ภายใน) ไม่ได้');
  perform t.as_user('p4pend');
  perform t.fails($q$select public.api_admin_reorder_teams('{}')$q$, 'PT403', 'ผู้ที่รออนุมัติเรียกจัดการทีมไม่ได้');
  perform t.as_user('p4noadm');
  n := t.audit_n('ACCESS', 'DENIED(module)');
  perform t.denied($q$select public.api_admin_reorder_teams('{"ids":[]}')$q$, 403, 'ไม่มีสิทธิ์ admin: เรียงทีมไม่ได้');
  perform t.denied($q$select public.api_admin_team_transfer('{}', '{}')$q$, 403, 'ไม่มีสิทธิ์ admin: ย้ายลูกทีมไม่ได้');
  perform t.denied($q$select public.api_admin_cancel_move(1)$q$, 403, 'ไม่มีสิทธิ์ admin: ยกเลิกการย้ายไม่ได้');
  perform t.denied($q$select public.api_admin_team_manager('P4A', '{}')$q$, 403, 'ไม่มีสิทธิ์ admin: เปลี่ยน Manager ไม่ได้');
  perform t.denied($q$select public.api_admin_transfer_deals('p4a1', '{}')$q$, 403, 'ไม่มีสิทธิ์ admin: โอนดีลไม่ได้');
  perform t.ok(t.audit_n('ACCESS', 'DENIED(module)') = n + 5 and t.audit_last('ACCESS') = 'admin | DENIED(module) | ', 'audit บันทึก ACCESS admin DENIED(module) ครบ');

  -- ===== 2) เรียงลำดับทีม =====
  perform t.as_user('p4ceo');
  perform t.fails($q$select public.api_admin_reorder_teams('{}')$q$, 'PT400', 'เรียงทีม: ไม่ส่ง ids ถูกปฏิเสธ');
  perform t.fails($q$select public.api_admin_reorder_teams('{"ids":["P4A"]}')$q$, 'PT400', 'เรียงทีม: ส่งไม่ครบทุกทีมถูกปฏิเสธ');
  reset role;
  select jsonb_agg(id order by ord desc, name desc) into ids from public.teams;   -- กลับลำดับทั้งหมด
  perform t.as_user('p4ceo');
  perform t.fails(format('select public.api_admin_reorder_teams(%L)', jsonb_build_object('ids', (ids - 0) || '["P4A"]'::jsonb)), 'PT400', 'เรียงทีม: id ซ้ำถูกปฏิเสธ');
  perform t.fails(format('select public.api_admin_reorder_teams(%L)', jsonb_build_object('ids', (ids - 0) || '["NOPE"]'::jsonb)), 'PT400', 'เรียงทีม: id ที่ไม่มีอยู่ถูกปฏิเสธ');
  perform t.fails(format('select public.api_admin_reorder_teams(%L)', jsonb_build_object('ids', (ids - 0) || '[5]'::jsonb)), 'PT400', 'เรียงทีม: id ที่ไม่ใช่ข้อความถูกปฏิเสธ');
  r := public.api_admin_reorder_teams(jsonb_build_object('ids', ids));
  perform t.ok(r = '{"ok":true}'::jsonb, 'เรียงทีมสำเร็จ');
  r := public.api_admin_teams();
  perform t.ok((select jsonb_agg(e->'id') from jsonb_array_elements(r->'teams') e) = ids, 'api_admin_teams เรียงตามลำดับใหม่');
  perform t.ok((select (e->>'order')::int from jsonb_array_elements(r->'teams') e where e->>'id' = (ids->>0)) = 0, 'ลำดับเริ่มที่ 0');
  perform t.ok(t.audit_last('TEAM_REORDER') like 'teams | OK | %T4A,T4B,T4C,T4D,T4E,T4F% -> %T4F,T4E,T4D,T4C,T4B,T4A%', 'audit TEAM_REORDER บอกลำดับก่อน -> หลัง');
  reset role;
  select jsonb_agg(id order by ord desc, name desc) into ids from public.teams;   -- คืนลำดับเดิม
  perform t.as_user('p4ceo');
  perform public.api_admin_reorder_teams(jsonb_build_object('ids', ids));

  -- ===== 3) ย้ายลูกทีม: ตรวจข้อมูล =====
  perform t.as_user('p4ceo');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"nobody","toTeam":"T4B","eff":"2030-01","reason":"ทดสอบ"}')$q$, 'PT404', 'ไม่พบผู้ใช้', 'ย้าย: ไม่พบผู้ใช้ = 404');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"p4ma","toTeam":"T4B","eff":"2030-01","reason":"ทดสอบ"}')$q$, 'PT400', 'เปลี่ยน M', 'ย้าย: Manager ใช้ "เปลี่ยน Manager" แทน');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"p4pend","toTeam":"T4B","eff":"2030-01","reason":"ทดสอบ"}')$q$, 'PT400', 'ย้ายได้เฉพาะ AM / Sale Rep.', 'ย้าย: ผู้รออนุมัติย้ายไม่ได้');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"p4a2","toTeam":"T4D","eff":"2030-01","reason":"ทดสอบ"}')$q$, 'PT400', 'ทีมปลายทางไม่ถูกต้อง', 'ย้าย: ทีมปลายทางที่ปิดใช้งานถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"p4a2","toTeam":"NOPE","eff":"2030-01","reason":"ทดสอบ"}')$q$, 'PT400', 'ทีมปลายทางไม่ถูกต้อง', 'ย้าย: ทีมปลายทางที่ไม่มีอยู่ถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"p4a2","toTeam":"T4A","eff":"2030-01","reason":"ทดสอบ"}')$q$, 'PT400', 'อยู่ทีมนี้อยู่แล้ว', 'ย้าย: ทีมเดียวกันถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"p4a2","toTeam":"T4B","eff":"2030-13","reason":"ทดสอบ"}')$q$, 'PT400', 'yyyy-MM', 'ย้าย: เดือน 13 ถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"p4a2","toTeam":"T4B","eff":"2030-1 ","reason":"ทดสอบ"}')$q$, 'PT400', 'yyyy-MM', 'ย้าย: เดือนรูปแบบผิดถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"p4a2","toTeam":"T4B","eff":"1999-12","reason":"ทดสอบ"}')$q$, 'PT400', 'yyyy-MM', 'ย้าย: ปีก่อน 2000 ถูกปฏิเสธ');
  perform t.fails_msg($q$select public.api_admin_team_transfer('{}', '{"userId":"p4a2","toTeam":"T4B","eff":"2030-01","reason":" x "}')$q$, 'PT400', 'ต้องระบุเหตุผล', 'ย้าย: เหตุผลสั้นเกินไปถูกปฏิเสธ');
  perform t.fails_msg(format('select public.api_admin_team_transfer(%L, %L)', '{}', jsonb_build_object('userId', 'p4a2', 'toTeam', 'T4B', 'eff', '2030-01', 'reason', repeat('ก', 201))), 'PT400', 'ต้องระบุเหตุผล', 'ย้าย: เหตุผลยาวเกิน 200 ถูกปฏิเสธ');
  perform t.fails_msg(format('select public.api_admin_team_transfer(%L, %L)', '{}', jsonb_build_object('userId', 'p4a1', 'toTeam', 'T4B', 'eff', fut, 'reason', 'ทดสอบ')), 'PT400', 'มีดีลที่ยังเปิดอยู่ 1 รายการ', 'ย้าย: มีดีลเปิดต้องเลือกวิธีจัดการดีล (นับเฉพาะดีลเปิด)');
  perform t.fails_msg(format('select public.api_admin_team_transfer(%L, %L)', '{}', jsonb_build_object('userId', 'p4a1', 'toTeam', 'T4B', 'eff', fut, 'reason', 'ทดสอบ', 'dealMode', 'stay', 'dealTo', 'p4b1')), 'PT400', 'ผู้รับโอนดีลที่อยู่ในทีมเดิม', 'ย้าย: ผู้รับโอนดีลต้องอยู่ทีมเดิม');
  perform t.fails_msg(format('select public.api_admin_team_transfer(%L, %L)', '{}', jsonb_build_object('userId', 'p4a1', 'toTeam', 'T4B', 'eff', fut, 'reason', 'ทดสอบ', 'dealMode', 'stay', 'dealTo', 'p4a1')), 'PT400', 'ผู้รับโอนดีลที่อยู่ในทีมเดิม', 'ย้าย: โอนดีลให้ตัวเองไม่ได้');
  -- ยอดจริงของทีมเดิมตั้งแต่เดือนที่มีผล + ทีมใหม่คนละ Product
  perform t.act('A9401', cy, cm, 'T4C', 'p4c1', 'NB');
  perform t.as_user('p4ceo');
  perform t.fails_msg(format('select public.api_admin_team_transfer(%L, %L)', '{}', jsonb_build_object('userId', 'p4c1', 'toTeam', 'T4A', 'eff', cur, 'reason', 'ทดสอบ')), 'PT409', 'มียอดจริงของทีมเดิมตั้งแต่เดือนที่มีผล 1 รายการ', 'ย้าย: ยอดจริงทีมเดิม + คนละ Product ถูกปฏิเสธ (409)');
  r := public.api_admin_team_transfer('{"preview":"1"}', jsonb_build_object('userId', 'p4c1', 'toTeam', 'T4A', 'eff', nxt, 'reason', 'ทดสอบ'));
  perform t.ok((r->>'preview')::boolean and (r->>'future')::boolean, 'ย้าย: เลือกเดือนหลังยอดล่าสุดได้ (ตั้งล่วงหน้า)');

  -- ===== 4) ดูสรุปก่อนยืนยัน (ไม่เขียนข้อมูล) =====
  n := t.mv_count();
  r := public.api_admin_team_transfer('{"preview":"1"}', jsonb_build_object('userId', 'p4a1', 'toTeam', 'T4B', 'eff', fut, 'reason', '  ปรับโครงสร้างทีม  ', 'dealMode', 'follow'));
  perform t.ok(r = jsonb_build_object('preview', true, 'summary', 'ย้าย P4 Sale A1 จาก T4A → T4B มีผล ' || right(fut, 2) || '/' || left(fut, 4) || ' · ดีลเปิด 1 รายการ → ย้ายตามคน (ตั้งล่วงหน้า ระบบใช้จริงเมื่อถึงเดือนนั้น)', 'openDeals', 1, 'future', true), 'preview: สรุปข้อความตามระบบเดิม');
  r := public.api_admin_team_transfer('{"preview":"1"}', jsonb_build_object('userId', 'p4a1', 'toTeam', 'T4B', 'eff', fut, 'reason', 'ปรับ', 'dealMode', 'stay', 'dealTo', 'p4ma'));
  perform t.ok(r->>'summary' like '% · ดีลเปิด 1 รายการ → โอนให้ P4 Mgr A (ตั้งล่วงหน้า%', 'preview: โอนดีลให้ Manager ทีมเดิมได้');
  r := public.api_admin_team_transfer('{"preview":"1"}', jsonb_build_object('userId', 'p4a2', 'toTeam', 'T4B', 'eff', cur, 'reason', 'ปรับ'));
  perform t.ok(r->>'summary' = 'ย้าย P4 Sale A2 จาก T4A → T4B มีผล ' || right(cur, 2) || '/' || left(cur, 4) || ' · ไม่มีดีลเปิด' and not (r->>'future')::boolean, 'preview: เดือนปัจจุบัน = ไม่ใช่ตั้งล่วงหน้า');
  perform t.ok(t.mv_count() = n and t.team_of('p4a2') = 'T4A', 'preview ไม่เขียนข้อมูล');

  -- ===== 5) ตั้งย้ายล่วงหน้า =====
  r := public.api_admin_team_transfer('{}', jsonb_build_object('userId', 'p4a1', 'toTeam', 'T4B', 'eff', fut, 'reason', '  ปรับโครงสร้างทีม  ', 'dealMode', 'follow'));
  perform t.ok(r->>'applied' = 'false' and r->'move'->>'status' = 'pending' and r->'move'->>'dealMode' = 'follow' and r->'move'->'dealTo' = 'null'::jsonb, 'ตั้งย้ายล่วงหน้า: ยังไม่มีผล (pending)');
  perform t.ok(r->'move'->>'userId' = 'p4a1' and r->'move'->>'userName' = 'P4 Sale A1' and r->'move'->>'by' = 'p4ceo' and r->'move'->>'reason' = 'ปรับโครงสร้างทีม'
               and r->'move'->>'at' ~ '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$', 'รายการย้าย: ผู้ใช้/ผู้ตั้ง/เหตุผล (ตัดช่องว่าง)/เวลา');
  mid := (r->'move'->>'id')::int;
  perform t.ok(t.team_of('p4a1') = 'T4A' and t.hist('p4a1') = 'member:T4A:2000-01..', 'ตั้งล่วงหน้า: ทีมและประวัติจริงยังไม่เปลี่ยน');
  perform t.ok(t.deal_of(d1) = 'T4A|P4 Sale A1|p4a1|P4 Sale A1', 'ตั้งล่วงหน้า: ดีลยังไม่ย้าย');
  perform t.ok(t.audit_last('TEAM_TRANSFER') = 'p4a1 | OK | ' || 'ย้าย P4 Sale A1 จาก T4A → T4B มีผล ' || right(fut, 2) || '/' || left(fut, 4) || ' · ดีลเปิด 1 รายการ → ย้ายตามคน (ตั้งล่วงหน้า ระบบใช้จริงเมื่อถึงเดือนนั้น); เหตุผล: ปรับโครงสร้างทีม', 'audit TEAM_TRANSFER');
  -- รายงาน Budget ของเดือนอนาคตเห็นสมาชิกตามที่ตั้งย้ายไว้ (EffHists)
  perform t.ok(position('p4a1' in t.mem_of('T4B', fy, 3)) > 0 and position('p4a1' in t.mem_of('T4A', fy, 3)) = 0, 'EffHists: เดือนที่มีผลนับเป็นสมาชิกทีมใหม่');
  perform t.ok(position('p4a1' in t.mem_of('T4A', fy, 2)) > 0 and position('p4a1' in t.mem_of('T4B', fy, 2)) = 0, 'EffHists: เดือนก่อนหน้ายังเป็นทีมเดิม');
  perform t.ok(position('p4a1' in t.mem_of('T4A', cy, cm)) > 0, 'EffHists: เดือนปัจจุบันยังเป็นทีมเดิม');
  perform t.as_user('p4ceo');
  perform t.fails_msg(format('select public.api_admin_team_transfer(%L, %L)', '{}', jsonb_build_object('userId', 'p4a1', 'toTeam', 'T4E', 'eff', fut, 'reason', 'ซ้ำ', 'dealMode', 'follow')), 'PT409', 'ยกเลิกก่อน', 'ตั้งย้ายซ้ำขณะมีรายการรอมีผลถูกปฏิเสธ (409)');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4A', jsonb_build_object('userId', 'p4a1', 'eff', cur, 'reason', 'ทดสอบ')), 'PT409', 'มีการย้ายทีมล่วงหน้า', 'เปลี่ยน Manager เป็นคนที่รอย้ายไม่ได้ (409)');
  -- รายการรอย้ายเข้า T4E ทำให้ลบทีมไม่ได้
  r := public.api_admin_team_transfer('{}', jsonb_build_object('userId', 'p4a2', 'toTeam', 'T4F', 'eff', fut, 'reason', 'ย้ายไป F'));
  perform t.as_user('p4ceo');
  x := (select e from jsonb_array_elements(public.api_admin_teams()->'teams') e where e->>'id' = 'P4A');
  perform t.ok((x->'refs'->>'moves')::int = 2, 'refs.moves นับรายการรอมีผลของทีม');
  r := public.api_admin_teams();
  perform t.ok(r->'moves'->0->>'userId' = 'p4a2' and r->'moves'->1->>'userId' = 'p4a1', 'api_admin_teams: moves เรียงใหม่สุดก่อน');
  perform t.ok(r->'moves'->0->>'dealMode' = 'none', 'ไม่มีดีลเปิดตอนตั้ง: dealMode = none');
  reset role;
  insert into public.teams(id, name, division, product, active, ord) values ('P4G', 'T4G', 'TS', 'Group EB', true, 76);
  perform t.as_user('p4ceo');
  r := public.api_admin_team_transfer('{}', jsonb_build_object('userId', 'p4a4', 'toTeam', 'T4G', 'eff', fut, 'reason', 'ย้ายไป G'));
  mid2 := (r->'move'->>'id')::int;
  perform t.denied($q$select public.api_admin_delete_team('P4G')$q$, 409, 'ลบทีมที่มีคนรอย้ายเข้าไม่ได้');
  -- ยกเลิก
  perform t.fails_msg('select public.api_admin_cancel_move(999999)', 'PT404', 'ไม่พบรายการ', 'ยกเลิก: ไม่พบรายการ = 404');
  r := public.api_admin_cancel_move(mid2);
  perform t.ok(r = '{"ok":true}'::jsonb and t.mv_status('p4a4') = 'cancelled', 'ยกเลิกการย้ายล่วงหน้า');
  perform t.ok(t.audit_last('TEAM_MOVE_CANCEL') = 'p4a4 | OK | T4A->T4G มีผล ' || right(fut, 2) || '/' || left(fut, 4), 'audit TEAM_MOVE_CANCEL');
  perform t.fails_msg(format('select public.api_admin_cancel_move(%s)', mid2), 'PT409', 'ยกเลิกได้เฉพาะ', 'ยกเลิกซ้ำไม่ได้ (409)');
  x := (select e from jsonb_array_elements(public.api_admin_teams()->'teams') e where e->>'id' = 'P4G');
  perform t.ok((x->>'canDelete')::boolean, 'หลังยกเลิกแล้วลบทีมได้');
  r := public.api_admin_delete_team('P4G');

  -- ===== 6) ถึงเดือนที่มีผล: ระบบใช้จริงเมื่อมีคำขอถัดไป =====
  perform t.act('A9402', py, pm, 'T4A', 'p4a1', 'NB');
  perform t.act('A9403', cy, cm, 'T4A', 'p4a1', 'NB');
  reset role;
  update public.prospects set updated_at = now() - interval '1 minute' where id = d1;   -- (ทั้งไฟล์เป็นธุรกรรมเดียว now() จึงคงที่: ถอยเวลาเพื่อจำลองว่าเปิดหน้าจอไว้ก่อน)
  perform t.as_user('p4a1');
  ver := (select e->>'updatedAt' from jsonb_array_elements(public.api_prospects('{}')->'items') e where e->>'id' = d1);
  reset role;
  update public.team_moves set eff = cur where id = mid;
  perform t.as_user('p4a3');
  r := public.api_me();          -- คำขอใดก็ได้ (คนละคนกับที่ถูกย้าย)
  perform t.ok(t.mv_status('p4a1') = 'done' and t.team_of('p4a1') = 'T4B', 'ถึงเดือนที่มีผล: ย้ายจริงแล้ว');
  perform t.ok(t.hist('p4a1') = 'member:T4A:2000-01..' || prv || ',member:T4B:' || cur || '..', 'ประวัติ: ปิดทีมเดิมที่เดือนก่อนหน้า เริ่มทีมใหม่เดือนที่มีผล');
  perform t.ok(t.act_team('A9402') = 'T4A' and t.act_team('A9403') = 'T4B', 'ยอดจริงตั้งแต่เดือนที่มีผลย้ายไปทีมใหม่ ก่อนหน้านั้นคงทีมเดิม');
  perform t.ok(t.deal_of(d1) = 'T4B|P4 Sale A1|p4a1|ระบบ', 'ดีลเปิดย้ายตามคน (follow)');
  perform t.ok(t.last_ph(d1) = 'ระบบ: ย้ายตามเซลส์ P4 Sale A1: T4A → T4B', 'ประวัติดีล: ย้ายตามเซลส์');
  perform t.ok(t.deal_of(d2) = 'T4A|P4 Sale A1|p4a1|P4 Sale A1', 'ดีลที่ปิดแล้วไม่ย้าย');
  perform t.ok(t.audit_last('TEAM_MOVE_APPLY') = 'p4a1 | OK | T4A->T4B มีผล ' || right(cur, 2) || '/' || left(cur, 4), 'audit TEAM_MOVE_APPLY (system)');
  perform t.ok(t.q($q$select usr from public.audit_log where action = 'TEAM_MOVE_APPLY' order by id desc limit 1$q$) = 'system', 'audit ผู้ทำ = system');
  n := t.audit_n('TEAM_MOVE_APPLY', 'OK');
  perform t.as_user('p4a3'); r := public.api_me();
  perform t.ok(t.audit_n('TEAM_MOVE_APPLY', 'OK') = n, 'ใช้จริงครั้งเดียว (คำขอถัดไปไม่ทำซ้ำ)');
  -- หน้าจอที่เปิดค้างไว้ก่อนย้ายบันทึกทับไม่ได้ (updatedAt เปลี่ยนแล้ว)
  perform t.as_user('p4a1');
  perform t.ok(ver is not null and exists (select 1 from jsonb_array_elements(public.api_prospects('{}')->'items') e where e->>'id' = d1 and e->>'team' = 'T4B'), 'ผู้ใช้ที่ย้ายแล้วยังเห็นดีลของตัวเองในทีมใหม่');
  perform t.denied(format('select public.api_prospect_update(%L, %L)', d1, jsonb_build_object('company', 'บริษัท สี่เอหนึ่ง จำกัด',
      'products', 'Group EB', 'status', 'New Business', 'month', '3', 'estPremium', 1000, 'commPct', 0.1, 'probability', 0.5, 'members', 5, 'updatedAt', ver)),
    409, 'หน้าจอที่เปิดค้างไว้ก่อนระบบย้ายดีล บันทึกทับไม่ได้');

  -- ===== 7) ถึงเดือนแล้วแต่ใช้ไม่ได้ -> failed =====
  perform t.as_user('p4ceo');
  r := public.api_admin_team_transfer('{}', jsonb_build_object('userId', 'p4a3', 'toTeam', 'T4B', 'eff', fut, 'reason', 'ย้าย A3', 'dealMode', 'stay', 'dealTo', 'p4a4'));
  perform t.ok(r->'move'->>'dealTo' = 'p4a4' and r->'move'->>'dealToName' = 'P4 Sale A4', 'รายการย้าย: ผู้รับโอนดีล');
  reset role;
  update public.profiles set active = false where username = 'p4a4';
  update public.team_moves set eff = cur where status = 'pending' and user_id = (select id from public.profiles where username = 'p4a3');
  perform t.as_user('p4ma'); r := public.api_me();
  perform t.ok(t.mv_status('p4a3') = 'failed: ผู้รับโอนดีลไม่อยู่ในทีมเดิมหรือถูกปิดบัญชีแล้ว' and t.team_of('p4a3') = 'T4A', 'ผู้รับโอนถูกปิดบัญชี: ไม่ย้าย สถานะ failed');
  perform t.ok(t.audit_last('TEAM_MOVE_APPLY') = 'p4a3 | FAILED | ผู้รับโอนดีลไม่อยู่ในทีมเดิมหรือถูกปิดบัญชีแล้ว', 'audit TEAM_MOVE_APPLY FAILED');
  perform t.ok(t.deal_of(d3) = 'T4A|P4 Sale A3|p4a3|P4 Sale A3' and t.hist('p4a3') = 'member:T4A:2000-01..', 'failed: ดีลและประวัติไม่เปลี่ยน');
  reset role;
  update public.profiles set active = true where username = 'p4a4';
  -- ตอนตั้งไม่มีดีลเปิด (none) แต่ตอนถึงเดือนมีดีลเปิดแล้ว
  d5 := t.deal('p4a2', 'บริษัท สี่เอสอง จำกัด');
  update public.team_moves set eff = cur where status = 'pending' and user_id = (select id from public.profiles where username = 'p4a2');
  perform t.as_user('p4ma'); r := public.api_me();
  perform t.ok(t.mv_status('p4a2') like 'failed: ตอนตั้งย้ายไม่มีดีลเปิด แต่ตอนนี้มีดีลเปิด 1 รายการ%' and t.team_of('p4a2') = 'T4A', 'none แต่มีดีลเปิดภายหลัง: ไม่ย้าย สถานะ failed');
  -- ทีม/บทบาทเปลี่ยนไปก่อนถึงเดือน
  perform t.as_user('p4ceo');
  r := public.api_admin_team_transfer('{}', jsonb_build_object('userId', 'p4e2', 'toTeam', 'T4F', 'eff', fut, 'reason', 'ย้าย E2'));
  reset role;
  update public.profiles set role = 'M' where username = 'p4e2';
  update public.team_moves set eff = cur where status = 'pending' and user_id = (select id from public.profiles where username = 'p4e2');
  perform t.as_user('p4ma'); r := public.api_me();
  perform t.ok(t.mv_status('p4e2') = 'failed: ทีม/บทบาทปัจจุบันของผู้ใช้เปลี่ยนไปแล้ว' and t.team_of('p4e2') = 'T4E', 'บทบาทเปลี่ยนก่อนถึงเดือน: failed');
  reset role;
  update public.profiles set role = 'Sale Rep.' where username = 'p4e2';

  -- ===== 8) ย้ายมีผลทันที (เดือนปัจจุบัน) + ดีลอยู่ทีมเดิม =====
  perform t.as_user('p4ceo');
  r := public.api_admin_team_transfer('{}', jsonb_build_object('userId', 'p4b1', 'toTeam', 'T4A', 'eff', cur, 'reason', 'ย้ายด่วน', 'dealMode', 'stay', 'dealTo', 'p4mb'));
  perform t.ok(r->>'applied' = 'true' and r->'move'->>'status' = 'done' and r->>'summary' = 'ย้าย P4 Sale B1 จาก T4B → T4A มีผล ' || right(cur, 2) || '/' || left(cur, 4) || ' · ดีลเปิด 1 รายการ → โอนให้ P4 Mgr B', 'ย้ายทันที: applied = true, status done');
  perform t.ok(t.team_of('p4b1') = 'T4A' and t.hist('p4b1') = 'member:T4B:2000-01..' || prv || ',member:T4A:' || cur || '..', 'ย้ายทันที: ทีมและประวัติ');
  perform t.ok(t.deal_of(d4) = 'T4B|P4 Mgr B|p4mb|ระบบ', 'stay: ดีลอยู่ทีมเดิม โอนให้ผู้ที่เลือก');
  perform t.ok(t.last_ph(d4) = 'ระบบ: โอนดีลจาก P4 Sale B1 ให้ P4 Mgr B (ย้ายทีม)', 'ประวัติดีล: โอนดีล (ย้ายทีม)');
  perform t.ok(t.audit_n('TEAM_MOVE_APPLY', 'OK') = n, 'ย้ายทันทีไม่บันทึก TEAM_MOVE_APPLY (บันทึก TEAM_TRANSFER อย่างเดียว)');
  perform t.fails_msg(format('select public.api_admin_team_transfer(%L, %L)', '{}', jsonb_build_object('userId', 'p4b1', 'toTeam', 'T4B', 'eff', cur, 'reason', 'กลับ')), 'PT400', 'เดือนที่มีผลต้องหลังเดือนที่เริ่มอยู่ทีมปัจจุบัน (' || right(cur, 2) || '/' || left(cur, 4) || ')', 'เดือนที่มีผลต้องหลังเดือนที่เริ่มอยู่ทีมปัจจุบัน');
  -- ยอดจริงชนกับทีมใหม่ -> ย้ายไม่ได้ และย้อนกลับทั้งหมด
  perform t.act('A9404', cy, cm, 'T4A', 'p4a4', 'RW');
  perform t.act('A9405', cy, cm, 'T4B', 'p4a4', 'RW');
  perform t.as_user('p4ceo');
  n := t.mv_count();
  perform t.fails_msg(format('select public.api_admin_team_transfer(%L, %L)', '{}', jsonb_build_object('userId', 'p4a4', 'toTeam', 'T4B', 'eff', cur, 'reason', 'ชน')), 'PT409', 'มียอดจริงของ P4 Sale A4 ในทีม T4B', 'ย้ายทันทีที่ยอดจริงชนกันถูกปฏิเสธ (409)');
  perform t.ok(t.mv_count() = n and t.team_of('p4a4') = 'T4A' and t.act_team('A9404') = 'T4A', 'ย้ายไม่สำเร็จ: ย้อนกลับทั้งหมด ไม่มีรายการค้าง');

  -- ===== 9) เปลี่ยน Manager =====
  perform t.fails_msg($q$select public.api_admin_team_manager('NOPE', '{}')$q$, 'PT404', 'ไม่พบทีม', 'Manager: ไม่พบทีม = 404');
  perform t.fails_msg($q$select public.api_admin_team_manager('P4D', '{}')$q$, 'PT400', 'ทีมถูกปิดใช้งาน', 'Manager: ทีมที่ปิดใช้งานถูกปฏิเสธ');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4A', jsonb_build_object('userId', 'p4ceo', 'eff', cur, 'reason', 'ทดสอบ')), 'PT400', 'ผู้ใช้ที่เลือกไม่ถูกต้อง', 'Manager: CEO ถูกปฏิเสธ');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4A', jsonb_build_object('userId', 'p4pend', 'eff', cur, 'reason', 'ทดสอบ')), 'PT400', 'ผู้ใช้ที่เลือกไม่ถูกต้อง', 'Manager: ผู้รออนุมัติถูกปฏิเสธ');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4A', jsonb_build_object('userId', 'p4a3', 'eff', nxt, 'reason', 'ทดสอบ')), 'PT400', 'ไม่เกินเดือนปัจจุบัน', 'Manager: ตั้งล่วงหน้าไม่ได้');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4A', jsonb_build_object('userId', 'p4a3', 'eff', 'x', 'reason', 'ทดสอบ')), 'PT400', 'yyyy-MM', 'Manager: เดือนรูปแบบผิด');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4A', jsonb_build_object('userId', 'p4a3', 'eff', cur, 'reason', '')), 'PT400', 'ต้องระบุเหตุผล', 'Manager: ไม่มีเหตุผล');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4A', jsonb_build_object('userId', 'p4c1', 'eff', cur, 'reason', 'ทดสอบ')), 'PT409', 'P4 Sale C1 อยู่ทีม T4C', 'Manager: คนจากทีมอื่นต้องย้ายเข้าก่อน (409)');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4A', jsonb_build_object('userId', 'p4ma', 'eff', cur, 'reason', 'ทดสอบ')), 'PT400', 'เป็น M ของทีมนี้อยู่แล้ว', 'Manager: เป็น Manager อยู่แล้ว');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4A', jsonb_build_object('userId', 'p4b1', 'eff', cur, 'reason', 'ทดสอบ')), 'PT400', 'เดือนที่มีผลต้องหลังเดือนที่ P4 Sale B1 เข้าทีม (' || right(cur, 2) || '/' || left(cur, 4) || ')', 'Manager: ต้องหลังเดือนที่เข้าทีม');
  r := public.api_admin_team_manager('P4A', jsonb_build_object('userId', 'p4a3', 'eff', cur, 'reason', '  ปรับตำแหน่ง  '));
  perform t.ok(r = '{"ok":true,"manager":"P4 Sale A3","previous":"P4 Mgr A"}'::jsonb, 'เปลี่ยน Manager สำเร็จ');
  perform t.ok(t.role_of('p4a3') = 'M' and t.role_of('p4ma') = 'AM' and t.team_of('p4ma') = 'T4A', 'Manager ใหม่ / คนเดิมเป็นสมาชิกทีม');
  perform t.ok(t.hist('p4ma') = 'manager:T4A:2000-01..' || prv || ',member:T4A:2000-01..', 'ประวัติ Manager เดิม (ตามสเปก: ช่วงสมาชิกแรกเริ่ม 2000-01)');
  perform t.ok(t.hist('p4a3') = 'member:T4A:2000-01..' || prv || ',manager:T4A:2000-01..', 'ประวัติ Manager ใหม่ (ตามสเปก: ช่วง Manager แรกเริ่ม 2000-01)');
  perform t.ok(t.q($q$select 'budget' = any(modules) from public.profiles where username = 'p4a3'$q$)::boolean, 'Manager ใหม่ได้สิทธิ์ budget อัตโนมัติ');
  perform t.ok(t.audit_last('TEAM_MANAGER') = 'T4A | OK | M P4 Mgr A -> P4 Sale A3 มีผล ' || right(cur, 2) || '/' || left(cur, 4) || ' (P4 Mgr A เป็น AM ของทีม); เหตุผล: ปรับตำแหน่ง', 'audit TEAM_MANAGER');
  x := (select e from jsonb_array_elements(public.api_admin_teams()->'teams') e where e->>'id' = 'P4A');
  perform t.ok(x->'manager' @> '{"id":"p4a3","name":"P4 Sale A3"}'::jsonb and exists (select 1 from jsonb_array_elements(x->'members') e where e->>'id' = 'p4ma'), 'api_admin_teams แสดง Manager ใหม่ และคนเดิมในรายชื่อสมาชิก');
  -- ทีมที่ยังไม่มี Manager
  r := public.api_admin_team_manager('P4E', jsonb_build_object('userId', 'p4e1', 'eff', cur, 'reason', 'ตั้งใหม่'));
  perform t.ok(r = '{"ok":true,"manager":"P4 Sale E1","previous":null}'::jsonb, 'ทีมที่ยังไม่มี Manager: previous = null');
  perform t.ok(t.audit_last('TEAM_MANAGER') = 'T4E | OK | M (ไม่มี) -> P4 Sale E1 มีผล ' || right(cur, 2) || '/' || left(cur, 4) || '; เหตุผล: ตั้งใหม่', 'audit TEAM_MANAGER (ไม่มี Manager เดิม)');
  -- ผู้ดูแลที่ไม่ใช่ CEO (มีสิทธิ์ admin) ใช้ได้เหมือนระบบเดิม
  perform t.as_user('p4mgr2');
  perform t.fails_msg(format('select public.api_admin_team_manager(%L, %L)', 'P4F', jsonb_build_object('userId', 'p4mgr2', 'eff', cur, 'reason', 'ทดสอบ')), 'PT400', 'เป็น M ของทีมนี้อยู่แล้ว', 'ผู้มีสิทธิ์ admin (ไม่ใช่ CEO) ใช้เมนูนี้ได้');

  -- ===== 10) โอนดีลทั้งหมด =====
  perform t.as_user('p4ceo');
  perform t.fails_msg($q$select public.api_admin_transfer_deals('nobody', '{"toUserId":"p4c1","reason":"ลาออก"}')$q$, 'PT404', 'ไม่พบผู้ใช้', 'โอนดีล: ไม่พบผู้ใช้ = 404');
  perform t.fails_msg($q$select public.api_admin_transfer_deals('p4a1', '{"toUserId":"p4a1","reason":"ลาออก"}')$q$, 'PT400', 'ผู้รับโอนไม่ถูกต้อง', 'โอนดีล: ให้ตัวเองไม่ได้');
  perform t.fails_msg($q$select public.api_admin_transfer_deals('p4a1', '{"toUserId":"p4ceo","reason":"ลาออก"}')$q$, 'PT400', 'ผู้รับโอนไม่ถูกต้อง', 'โอนดีล: ให้ CEO ไม่ได้');
  perform t.fails_msg($q$select public.api_admin_transfer_deals('p4a1', '{"toUserId":"p4pend","reason":"ลาออก"}')$q$, 'PT400', 'ผู้รับโอนไม่ถูกต้อง', 'โอนดีล: ให้ผู้รออนุมัติไม่ได้');
  reset role; update public.profiles set active = false where username = 'p4a4';
  perform t.as_user('p4ceo');
  perform t.fails_msg($q$select public.api_admin_transfer_deals('p4a1', '{"toUserId":"p4a4","reason":"ลาออก"}')$q$, 'PT400', 'ผู้รับโอนไม่ถูกต้อง', 'โอนดีล: ให้บัญชีที่ปิดแล้วไม่ได้');
  reset role; update public.profiles set active = true where username = 'p4a4';
  perform t.as_user('p4ceo');
  perform t.fails_msg($q$select public.api_admin_transfer_deals('p4a1', '{"toUserId":"p4c1","reason":"x"}')$q$, 'PT400', 'ต้องระบุเหตุผล', 'โอนดีล: ต้องมีเหตุผล');
  d6 := t.deal('p4a1', 'บริษัท สี่เอหนึ่งใหม่ จำกัด');
  perform t.as_user('p4ceo');
  r := public.api_admin_transfer_deals('p4a1', '{"toUserId":"p4c1","reason":"ลาออก"}');
  perform t.ok(r = '{"transferred":2}'::jsonb, 'โอนดีล: นับเฉพาะดีลที่ยังเปิดอยู่');
  perform t.ok(t.deal_of(d1) = 'T4C|P4 Sale C1|p4c1|P4 CEO' and t.deal_of(d6) = 'T4C|P4 Sale C1|p4c1|P4 CEO', 'โอนดีล: เจ้าของ/เซลส์/ทีมเป็นของผู้รับ');
  perform t.ok(t.deal_of(d2) = 'T4A|P4 Sale A1|p4a1|P4 Sale A1', 'โอนดีล: ดีลที่ปิดแล้วไม่โอน');
  perform t.ok(t.last_ph(d1) = 'P4 CEO: โอนดีลจาก P4 Sale A1 ให้ P4 Sale C1 (ลาออก)', 'ประวัติดีล: โอนดีลโดยผู้ดูแล');
  perform t.ok(t.audit_last('TRANSFER_DEALS') = 'p4a1 | OK | 2 ดีลเปิด: P4 Sale A1 (T4B) -> P4 Sale C1 (T4C); เหตุผล: ลาออก', 'audit TRANSFER_DEALS');
  r := public.api_admin_transfer_deals('p4a1', '{"toUserId":"p4c1","reason":"ลาออก"}');
  perform t.ok(r = '{"transferred":0}'::jsonb and t.audit_last('TRANSFER_DEALS') like 'p4a1 | OK | 0 ดีลเปิด:%', 'ไม่มีดีลเปิด: โอน 0 และยังบันทึก audit');
  x := (select e from jsonb_array_elements(public.api_admin_users()->'users') e where e->>'id' = 'p4a1');
  perform t.ok((x->>'openDeals')::int = 0, 'หน้าจัดการผู้ใช้: ดีลเปิดเหลือ 0');

  -- ===== 11) ประวัติ / เปลี่ยนชื่อทีม =====
  r := public.api_admin_teams();
  perform t.ok(exists (select 1 from jsonb_array_elements(r->'history') e where e = jsonb_build_object('kind', 'member', 'userId', 'p4b1', 'userName', 'P4 Sale B1', 'team', 'T4A', 'from', cur, 'to', null)), 'api_admin_teams: history มีชื่อผู้ใช้และช่วงเดือน');
  perform t.ok((select bool_and(coalesce(a.u < b.u or (a.u = b.u and a.f <= b.f), true))
                from (select e->>'userId' u, e->>'from' f, row_number() over () rn from jsonb_array_elements(r->'history') e) a
                join (select e->>'userId' u, e->>'from' f, row_number() over () rn from jsonb_array_elements(r->'history') e) b on b.rn = a.rn + 1), 'history เรียงตามผู้ใช้แล้วเดือนเริ่ม');
  perform t.ok((select count(*) from jsonb_array_elements(r->'moves') e where e->>'status' like 'failed:%') = 3, 'moves แสดงรายการที่ใช้ไม่ได้ (failed)');
  r := public.api_admin_update_team('P4B', '{"name":"T4BX"}');
  reset role;
  perform t.ok(not exists (select 1 from public.team_moves where from_team = 'T4B' or to_team = 'T4B') and exists (select 1 from public.team_moves where to_team = 'T4BX'), 'เปลี่ยนชื่อทีม: รายการย้ายเปลี่ยนชื่อตาม');
  perform t.as_user('p4ceo');
  r := public.api_admin_update_team('P4B', '{"name":"T4B"}');
  reset role;
end $$;
