-- Sales Force on Supabase -- 07: ย้ายลูกทีม (ตั้งล่วงหน้าได้) / เปลี่ยน Manager / โอนดีล / เรียงลำดับทีม
-- สเปก: reference/server.cs (DoMove, ApplyDue, EffHists, /api/admin/teams*, /api/admin/users/{id}/transfer-deals)
-- ไฟล์นี้แทนที่ _me (เพิ่มการใช้การย้ายที่ถึงเดือนแล้ว), _eff_hists, _team_refs, _team_ref_total และ api_admin_teams ของไฟล์ก่อนหน้า

create table if not exists public.team_moves (
  id         serial primary key,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  from_team  text not null references public.teams(name) on update cascade on delete cascade,
  to_team    text not null references public.teams(name) on update cascade on delete cascade,
  eff        text collate "C" not null check (eff ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  reason     text not null,
  deal_mode  text not null check (deal_mode in ('follow', 'stay', 'none')),
  deal_to    uuid references public.profiles(id) on delete set null,
  by_user    text not null,            -- username ของผู้ตั้งรายการ (เดิม: By)
  at         timestamptz not null default now(),
  status     text not null default 'pending'   -- pending | done | cancelled | failed: <เหตุผล>
);
-- 1 คนมีการย้ายที่รอมีผลได้ครั้งละ 1 รายการ (เดิมตรวจในโค้ด; ที่นี่กันซ้ำที่ฐานข้อมูลด้วย)
create unique index if not exists team_moves_one_pending on public.team_moves (user_id) where status = 'pending';
create index if not exists team_moves_pending_eff on public.team_moves (eff) where status = 'pending';

-- ================= ตัวช่วย =================
-- yyyy-MM ปี 2000–2100 (เดิม: ValidYM) — ที่นี่ตรวจเข้มกว่าเดิมเล็กน้อย: ต้องเป็นตัวเลข 4+2 หลักเท่านั้น
create or replace function public._valid_ym(s text) returns boolean language sql immutable as $$
  select coalesce(s ~ '^[0-9]{4}-[0-9]{2}$' and substr(s, 1, 4)::int between 2000 and 2100 and substr(s, 6, 2)::int between 1 and 12, false)
$$;
create or replace function public._reason_ok(s text) returns boolean language sql immutable as $$
  select char_length(public._trim(s)) between 2 and 200
$$;
-- ล็อกเดียวกับที่ Prospect และ Budget ใช้ (ลำดับ: prospects ก่อน แล้ว budget) เพราะการย้ายแก้ทั้งดีล ยอดจริง และสมาชิกทีม
create or replace function public._tm_lock() returns void language plpgsql as $$
begin perform public._p_lock(); perform public._bgt_lock(); end $$;

create or replace function public._uname(p_id uuid) returns text language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select name from public.profiles where id = p_id), p_id::text)
$$;
create or replace function public._uname_of(p_id uuid) returns text language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select username from public.profiles where id = p_id), p_id::text)
$$;

create or replace function public._move_view(m public.team_moves) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('id', m.id, 'userId', public._uname_of(m.user_id), 'userName', public._uname(m.user_id),
    'fromTeam', m.from_team, 'toTeam', m.to_team, 'eff', m.eff, 'reason', m.reason, 'dealMode', m.deal_mode,
    'dealTo', case when m.deal_to is null then null else public._uname_of(m.deal_to) end,
    'dealToName', case when m.deal_to is null then null else public._uname(m.deal_to) end,
    'by', m.by_user, 'at', public._fmt_ts(m.at), 'status', m.status)
$$;

-- ประวัติที่มีผล = ประวัติสมาชิก + ผลของการย้ายล่วงหน้าที่ยังไม่ถึงเดือนที่มีผล (เดิม: EffHists)
-- เพื่อให้หน้า Budget ของเดือนอนาคตเห็นสมาชิกตามที่ตั้งย้ายไว้
create or replace function public._eff_hists() returns table(kind text, user_id uuid, team text, from_ym text, to_ym text)
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare l public.member_history[]; res public.member_history[]; h public.member_history; mv public.team_moves;
begin
  if not exists (select 1 from public.team_moves where status = 'pending') then
    return query select x.kind, x.user_id, x.team, x.from_ym::text, x.to_ym::text from public.member_history x;
    return;
  end if;
  select coalesce(array_agg(x order by x.id), '{}') into l from public.member_history x;
  for mv in select * from public.team_moves where status = 'pending' order by eff, id loop
    res := '{}';
    foreach h in array l loop
      if h.kind = 'member' and h.user_id = mv.user_id and h.to_ym is null then
        if (h.from_ym collate "C") >= (mv.eff collate "C") then continue; end if;
        h.to_ym := public._prev_ym(mv.eff);
      end if;
      res := res || h;
    end loop;
    h := null; h.kind := 'member'; h.user_id := mv.user_id; h.team := mv.to_team; h.from_ym := mv.eff;
    l := res || h;
  end loop;
  return query select x.kind, x.user_id, x.team, x.from_ym::text, x.to_ym::text from unnest(l) x;
end $$;

-- ข้อมูลที่อ้างอิงทีม: การย้ายที่ยังรอมีผลนับเป็นข้อมูลอ้างอิงด้วย (ลบทีมที่มีคนรอย้ายเข้า/ออกไม่ได้)
create or replace function public._team_refs(p_team text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'deals', (select count(*) from public.prospects where team = p_team),
    'openDeals', public._team_open_deals(p_team),
    'targets', (select count(*) from public.budget_targets where team = p_team),
    'actuals', (select count(*) from public.budget_actuals where team = p_team),
    'history', (select count(*) from public.member_history where team = p_team),
    'users', (select count(*) from public.profiles where team = p_team and not pending),
    'moves', (select count(*) from public.team_moves where status = 'pending' and (from_team = p_team or to_team = p_team)))
$$;
create or replace function public._team_ref_total(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select ((select count(*) from public.prospects where team = p_team)
        + (select count(*) from public.budget_targets where team = p_team)
        + (select count(*) from public.budget_actuals where team = p_team)
        + (select count(*) from public.member_history where team = p_team)
        + (select count(*) from public.profiles where team = p_team and not pending)
        + (select count(*) from public.team_moves where status = 'pending' and (from_team = p_team or to_team = p_team)))::int
$$;

-- ================= ย้ายจริง (เดิม: DoMove) =================
-- เรียกภายใต้ _tm_lock(); คืนข้อความ error ถ้าทำไม่ได้ (ไม่ raise) / null ถ้าสำเร็จ
create or replace function public._do_move(p_move int) returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare mv public.team_moves; m public.profiles; dt public.profiles; n_open int; fp text; tp text; d record;
begin
  select * into mv from public.team_moves where id = p_move for update;
  select * into m from public.profiles where id = mv.user_id for update;
  if not found then return 'ไม่พบผู้ใช้'; end if;
  if m.team is distinct from mv.from_team or m.role <> 'Member' then return 'ทีม/บทบาทปัจจุบันของผู้ใช้เปลี่ยนไปแล้ว'; end if;
  select count(*) into n_open from public.prospects where owner_id = m.id and public._tracked(probability);
  if n_open > 0 and mv.deal_mode = 'stay' then
    select * into dt from public.profiles x where x.id = mv.deal_to and x.active and not x.pending and x.role in ('Member', 'Manager')
      and x.team = mv.from_team and x.id <> m.id;
    if not found then return 'ผู้รับโอนดีลไม่อยู่ในทีมเดิมหรือถูกปิดบัญชีแล้ว'; end if;
  end if;
  -- เดิม: ตอนตั้งไม่มีดีลเปิด (none) แต่ตอนถึงเดือนมีดีลเปิดแล้ว -> โปรแกรมเดิมล้ม; ที่นี่ไม่ย้ายและแจ้งเหตุผล
  if n_open > 0 and mv.deal_mode = 'none' then
    return 'ตอนตั้งย้ายไม่มีดีลเปิด แต่ตอนนี้มีดีลเปิด ' || n_open || ' รายการ — ยกเลิกแล้วตั้งย้ายใหม่เพื่อเลือกวิธีจัดการดีล';
  end if;
  select product into fp from public.teams where name = mv.from_team;
  select product into tp from public.teams where name = mv.to_team;
  -- ยอดจริงตั้งแต่เดือนที่มีผลย้ายไปนับกับทีมใหม่ (ถ้า Product เท่ากัน) — ถ้าทีมใหม่มีแถวเดียวกันอยู่แล้วจะย้ายไม่ได้ (เดิม: เกิดแถวซ้ำ)
  if fp is not distinct from tp then
    if exists (select 1 from public.budget_actuals a join public.budget_actuals b on b.year = a.year and b.month = a.month and b.member_id = a.member_id
                 and b.product = a.product and b.biz = a.biz and b.team = mv.to_team
               where a.member_id = m.id and a.team = mv.from_team and public._ym(a.year, a.month) >= mv.eff) then
      return 'มียอดจริงของ ' || m.name || ' ในทีม ' || mv.to_team || ' เดือนเดียวกันอยู่แล้ว — ตรวจยอดจริงก่อนย้าย';
    end if;
  end if;
  perform public._close_hist('member', m.id, public._prev_ym(mv.eff));
  insert into public.member_history(kind, user_id, team, from_ym) values ('member', m.id, mv.to_team, mv.eff);
  if fp is not distinct from tp then
    update public.budget_actuals set team = mv.to_team
      where member_id = m.id and team = mv.from_team and public._ym(year, month) >= mv.eff;
  end if;
  update public.profiles set team = mv.to_team where id = m.id;   -- trigger ประวัติไม่ทำอะไรเพิ่ม เพราะประวัติตรงกับทีมใหม่แล้ว
  update public.team_moves set status = 'done' where id = mv.id;
  for d in select id from public.prospects where owner_id = m.id and public._tracked(probability) order by id loop
    if mv.deal_mode = 'follow' then
      update public.prospects set team = mv.to_team, updated_by = 'ระบบ', updated_at = now() where id = d.id;
      insert into public.prospect_history(prospect_id, usr, text) values (d.id, 'ระบบ', 'ย้ายตามเซลส์ ' || m.name || ': ' || mv.from_team || ' → ' || mv.to_team);
    else
      update public.prospects set owner_id = dt.id, sales = dt.name, updated_by = 'ระบบ', updated_at = now() where id = d.id;
      insert into public.prospect_history(prospect_id, usr, text) values (d.id, 'ระบบ', 'โอนดีลจาก ' || m.name || ' ให้ ' || dt.name || ' (ย้ายทีม)');
    end if;
  end loop;
  return null;
end $$;

-- ใช้การย้ายล่วงหน้าที่ถึงเดือนที่มีผลแล้ว (เดิม: middleware เรียก ApplyDue ก่อนทุกคำขอ)
create or replace function public._apply_due() returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare cur text := public._cur_ym(); mv public.team_moves; err text;
begin
  if not exists (select 1 from public.team_moves where status = 'pending' and eff <= (cur collate "C")) then return; end if;
  perform public._tm_lock();
  for mv in select * from public.team_moves where status = 'pending' and eff <= (cur collate "C") order by id loop
    continue when (select status from public.team_moves where id = mv.id) <> 'pending';   -- อีกคำขอใช้ไปแล้วระหว่างรอล็อก
    begin
      err := public._do_move(mv.id);
    exception when others then
      err := 'ข้อผิดพลาดของระบบ: ' || sqlerrm;
    end;
    if err is not null then
      update public.team_moves set status = 'failed: ' || err where id = mv.id;
      perform public._log('system', 'TEAM_MOVE_APPLY', public._uname_of(mv.user_id), 'FAILED', err);
    else
      perform public._log('system', 'TEAM_MOVE_APPLY', public._uname_of(mv.user_id), 'OK', mv.from_team || '->' || mv.to_team || ' eff ' || mv.eff);
    end if;
  end loop;
end $$;

-- _me เดิม (02_core.sql) + ใช้การย้ายที่ถึงเดือนแล้วก่อนอ่านข้อมูลผู้ใช้
create or replace function public._me(allow_must_change boolean default false)
returns public.profiles language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare r public.profiles;
begin
  if auth.uid() is null then perform public._fail('PT401', 'กรุณาเข้าสู่ระบบ'); end if;
  perform public._apply_due();
  select * into r from public.profiles where id = auth.uid();
  if not found then perform public._fail('PT401', 'กรุณาเข้าสู่ระบบ'); end if;
  if r.pending then perform public._fail('PT403', 'บัญชีของคุณรอผู้ดูแลระบบอนุมัติ — เมื่ออนุมัติแล้วจึงจะเข้าใช้งานได้'); end if;
  if not r.active then perform public._fail('PT403', 'บัญชีนี้ถูกปิดการใช้งาน'); end if;
  if r.must_change and not allow_must_change then perform public._fail('PT405', 'กรุณาเปลี่ยนรหัสผ่านก่อนใช้งาน'); end if;
  return r;
end $$;

-- ================= API =================
create or replace function public.api_admin_teams() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object(
    'divisions', jsonb_build_array('TS', 'AC'), 'products', jsonb_build_array('Group EB', 'IL'),
    'month', public._cur_ym(),
    'teams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'division', t.division, 'product', t.product, 'active', t.active, 'order', t.ord,
        'manager', (select jsonb_build_object('id', m.username, 'name', m.name) from public.profiles m
                    where m.role = 'Manager' and m.team = t.name and not m.pending and m.active order by m.created_at, m.username limit 1),
        'sm', (select jsonb_build_object('id', s.username, 'name', s.name, 'active', s.active) from public.profiles s where s.id = t.sm_id),
        'members', coalesce((select jsonb_agg(jsonb_build_object('id', m.username, 'name', m.name, 'active', m.active, 'placeholder', m.placeholder, 'openDeals', public._open_deals(m.username)) order by m.username)
                              from public.profiles m where m.role = 'Member' and m.team = t.name and not m.pending), '[]'::jsonb),
        'refs', public._team_refs(t.name), 'canDelete', public._team_ref_total(t.name) = 0) order by t.ord, t.name) from public.teams t), '[]'::jsonb),
    'moves', coalesce((select jsonb_agg(public._move_view(x) order by x.id desc) from (select * from public.team_moves order by id desc limit 100) x), '[]'::jsonb),
    'history', coalesce((select jsonb_agg(jsonb_build_object('kind', h.kind, 'userId', p.username, 'userName', p.name, 'team', h.team, 'from', h.from_ym, 'to', h.to_ym)
                                          order by p.username, h.from_ym, h.id)
                         from public.member_history h join public.profiles p on p.id = h.user_id), '[]'::jsonb),
    'candidates', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'role', x.role, 'team', x.team) order by x.username)
                             from public.profiles x where not public._teamless(x.role) and not x.pending and x.active and x.team is not null), '[]'::jsonb),
    -- Senior Manager ที่เลือกเป็นผู้ดูแลทีมได้ (1 ทีมขึ้นกับ SM ได้ 1 คน / 1 SM ดูแลได้หลายทีม)
    'smCandidates', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name) order by x.name)
                              from public.profiles x where x.role = 'Senior Manager' and not x.pending and x.active), '[]'::jsonb));
end $$;

-- เรียงลำดับทีม: ต้องส่ง id ของทุกทีม ไม่ซ้ำ
create or replace function public.api_admin_reorder_teams(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; ids text[]; before text; after text; i int;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if b is null or jsonb_typeof(b->'ids') is distinct from 'array'
     or exists (select 1 from jsonb_array_elements(b->'ids') e where jsonb_typeof(e) <> 'string') then
    perform public._fail('PT400', 'รายการเรียงลำดับไม่ครบ/ไม่ถูกต้อง');
  end if;
  select coalesce(array_agg(e order by o), '{}') into ids from jsonb_array_elements_text(b->'ids') with ordinality as x(e, o);
  perform public._tm_lock();
  if cardinality(ids) <> (select count(*) from public.teams)
     or cardinality(ids) <> (select count(distinct e) from unnest(ids) e)
     or exists (select 1 from unnest(ids) e where not exists (select 1 from public.teams t where t.id = e)) then
    perform public._fail('PT400', 'รายการเรียงลำดับไม่ครบ/ไม่ถูกต้อง');
  end if;
  select string_agg(name, ',' order by ord, name) into before from public.teams;
  for i in 1 .. cardinality(ids) loop
    update public.teams set ord = i - 1 where id = ids[i];
  end loop;
  select string_agg(name, ',' order by ord, name) into after from public.teams;
  perform public._log(u.username, 'TEAM_REORDER', 'teams', 'OK', before || ' -> ' || after);
  return jsonb_build_object('ok', true);
end $$;

-- ย้ายลูกทีม: q.preview = '1' -> ดูสรุปอย่างเดียว (ไม่เขียนข้อมูล)
create or replace function public.api_admin_team_transfer(q jsonb, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; m public.profiles; dt public.profiles; t public.teams; preview boolean; v_eff text; v_reason text; v_mode text;
        oh public.member_history; late int; n_open int; fut boolean; summary text; mv public.team_moves; err text; cur_prod text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  preview := coalesce(q->>'preview', '') = '1';
  b := coalesce(b, '{}'::jsonb);
  perform public._tm_lock();
  select * into m from public.profiles where username = public._jstr(b, 'userId');
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  if m.role <> 'Member' or m.pending or not m.active or m.team is null then
    perform public._fail('PT400', 'ย้ายได้เฉพาะสมาชิก (Member) ที่เปิดใช้งานและมีทีมอยู่แล้ว — Manager ให้ใช้ "เปลี่ยน Manager"');
  end if;
  select * into t from public.teams x where x.id = public._jstr(b, 'toTeamId') or x.name = public._jstr(b, 'toTeam') order by x.ord, x.name limit 1;
  if not found or not t.active then perform public._fail('PT400', 'ทีมปลายทางไม่ถูกต้อง/ถูกปิดใช้งาน'); end if;
  if t.name = m.team then perform public._fail('PT400', 'อยู่ทีมนี้อยู่แล้ว'); end if;
  v_eff := public._jstr(b, 'eff');
  if not public._valid_ym(v_eff) then perform public._fail('PT400', 'เดือนที่มีผลต้องอยู่ในรูปแบบ yyyy-MM'); end if;
  v_reason := public._trim(public._jstr(b, 'reason'));
  if not public._reason_ok(v_reason) then perform public._fail('PT400', 'ต้องระบุเหตุผล (2–200 ตัวอักษร)'); end if;
  select * into oh from public.member_history where kind = 'member' and user_id = m.id and to_ym is null order by id limit 1;
  if found and v_eff <= (oh.from_ym collate "C") and oh.from_ym <> '2000-01' then
    perform public._fail('PT400', 'เดือนที่มีผลต้องหลังเดือนที่เริ่มอยู่ทีมปัจจุบัน (' || oh.from_ym || ')');
  end if;
  if exists (select 1 from public.team_moves where user_id = m.id and status = 'pending') then
    perform public._fail('PT409', 'มีการย้ายล่วงหน้าที่ยังไม่ถึงเวลาของคนนี้อยู่แล้ว — ยกเลิกก่อน');
  end if;
  select count(*) into late from public.budget_actuals a where a.member_id = m.id and a.team = m.team and public._ym(a.year, a.month) >= (v_eff collate "C");
  select product into cur_prod from public.teams where name = m.team;
  if late > 0 and cur_prod is distinct from t.product then
    perform public._fail('PT409', 'มียอดจริงของทีมเดิมตั้งแต่เดือนที่มีผล ' || late || ' รายการ และทีมใหม่เป็นคนละ Product — เลือกเดือนที่มีผลให้หลังเดือนที่บันทึกยอดล่าสุด');
  end if;
  select count(*) into n_open from public.prospects where owner_id = m.id and public._tracked(probability);
  v_mode := public._jstr(b, 'dealMode');
  if n_open > 0 then
    if v_mode is null or v_mode not in ('follow', 'stay') then
      perform public._fail('PT400', 'มีดีลที่ยังเปิดอยู่ ' || n_open || ' รายการ — ต้องเลือกว่า "ย้ายดีลตามคน" หรือ "ดีลอยู่ทีมเดิมและโอนให้คนที่เลือก"');
    end if;
    if v_mode = 'stay' then
      select * into dt from public.profiles x where x.username = public._jstr(b, 'dealTo') and x.active and not x.pending
        and x.role in ('Member', 'Manager') and x.team = m.team and x.id <> m.id;
      if not found then perform public._fail('PT400', 'ต้องเลือกผู้รับโอนดีลที่อยู่ในทีมเดิมและยังใช้งานอยู่'); end if;
    end if;
  end if;
  fut := v_eff > (public._cur_ym() collate "C");
  summary := case when late > 0 then '[ยอดจริง ' || late || ' รายการตั้งแต่เดือนที่มีผลจะนับให้ทีมใหม่ · ก่อนหน้านั้นยังเป็นของ ' || m.team || '] ' else '' end
    || 'ย้าย ' || m.name || ' จาก ' || m.team || ' → ' || t.name || ' มีผล ' || v_eff
    || case when n_open > 0 then ' · ดีลเปิด ' || n_open || ' รายการ → ' || case when v_mode = 'follow' then 'ย้ายตามคน' else 'โอนให้ ' || dt.name end
            else ' · ไม่มีดีลเปิด' end
    || case when fut then ' (ตั้งล่วงหน้า ระบบใช้จริงเมื่อถึงเดือนนั้น)' else '' end;
  if preview then return jsonb_build_object('preview', true, 'summary', summary, 'openDeals', n_open, 'future', fut); end if;
  insert into public.team_moves(user_id, from_team, to_team, eff, reason, deal_mode, deal_to, by_user)
    values (m.id, m.team, t.name, v_eff, v_reason, case when n_open > 0 then v_mode else 'none' end, case when n_open > 0 and v_mode = 'stay' then dt.id end, u.username)
    returning * into mv;
  if not fut then
    err := public._do_move(mv.id);
    if err is not null then perform public._fail('PT409', err); end if;   -- raise: ย้อนกลับทั้งหมด รวมถึงรายการที่เพิ่งเพิ่ม
    select * into mv from public.team_moves where id = mv.id;
  end if;
  perform public._log(u.username, 'TEAM_TRANSFER', m.username, 'OK', summary || '; เหตุผล: ' || v_reason);
  return jsonb_build_object('summary', summary, 'applied', not fut, 'move', public._move_view(mv));
end $$;

create or replace function public.api_admin_cancel_move(p_id int) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; mv public.team_moves;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  perform public._tm_lock();
  select * into mv from public.team_moves where id = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบรายการ'); end if;
  if mv.status <> 'pending' then perform public._fail('PT409', 'ยกเลิกได้เฉพาะรายการที่ยังไม่มีผล'); end if;
  update public.team_moves set status = 'cancelled' where id = mv.id;
  perform public._log(u.username, 'TEAM_MOVE_CANCEL', public._uname_of(mv.user_id), 'OK', mv.from_team || '->' || mv.to_team || ' eff ' || mv.eff);
  return jsonb_build_object('ok', true);
end $$;

-- เปลี่ยน Manager ของทีม: มีผลได้ไม่เกินเดือนปัจจุบัน, Manager คนเดิมกลับเป็นสมาชิกของทีม
create or replace function public.api_admin_team_manager(p_id text, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t public.teams; nm public.profiles; om public.profiles; has_old boolean; v_eff text; v_reason text; oh public.member_history;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  b := coalesce(b, '{}'::jsonb);
  perform public._tm_lock();
  select * into t from public.teams where id = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบทีม'); end if;
  if not t.active then perform public._fail('PT400', 'ทีมถูกปิดใช้งาน'); end if;
  select * into nm from public.profiles where username = public._jstr(b, 'userId') and not pending and active;
  if not found or public._teamless(nm.role) then perform public._fail('PT400', 'ผู้ใช้ที่เลือกไม่ถูกต้อง'); end if;
  v_eff := public._jstr(b, 'eff');
  if not public._valid_ym(v_eff) then perform public._fail('PT400', 'เดือนที่มีผลต้องอยู่ในรูปแบบ yyyy-MM'); end if;
  if v_eff > (public._cur_ym() collate "C") then perform public._fail('PT400', 'เปลี่ยน Manager มีผลได้ไม่เกินเดือนปัจจุบัน (ยังไม่รองรับตั้งล่วงหน้า)'); end if;
  v_reason := public._trim(public._jstr(b, 'reason'));
  if not public._reason_ok(v_reason) then perform public._fail('PT400', 'ต้องระบุเหตุผล (2–200 ตัวอักษร)'); end if;
  if exists (select 1 from public.team_moves where user_id = nm.id and status = 'pending') then
    perform public._fail('PT409', nm.name || ' มีการย้ายทีมล่วงหน้าที่ยังไม่มีผลอยู่ — ยกเลิกก่อน');
  end if;
  if nm.team is not null and nm.team <> t.name then
    perform public._fail('PT409', nm.name || ' อยู่ทีม ' || nm.team || ' — ย้ายเข้าทีมนี้ก่อน (ระบบรองรับ Manager ทีมเดียว)');
  end if;
  select * into om from public.profiles x where x.role = 'Manager' and x.team = t.name and not x.pending and x.id <> nm.id order by x.created_at, x.username limit 1;
  has_old := found;
  if nm.role = 'Manager' and not has_old then perform public._fail('PT400', nm.name || ' เป็น Manager ของทีมนี้อยู่แล้ว'); end if;
  select * into oh from public.member_history where kind = 'member' and user_id = nm.id and to_ym is null order by id limit 1;
  if found and v_eff <= (oh.from_ym collate "C") and oh.from_ym <> '2000-01' then
    perform public._fail('PT400', 'เดือนที่มีผลต้องหลังเดือนที่ ' || nm.name || ' เข้าทีม (' || oh.from_ym || ')');
  end if;
  select * into oh from public.member_history where kind = 'manager' and team = t.name and to_ym is null order by id limit 1;
  if found and v_eff <= (oh.from_ym collate "C") and oh.from_ym <> '2000-01' then
    perform public._fail('PT400', 'เดือนที่มีผลต้องหลังเดือนที่ Manager คนเดิมเริ่ม (' || oh.from_ym || ')');
  end if;
  -- ปรับประวัติก่อน (ด้วยเดือนที่มีผล) แล้วจึงแก้ profiles: trigger ประวัติจะไม่ทำอะไรเพิ่มเพราะประวัติตรงแล้ว
  if has_old then
    perform public._reconcile(om.id, 'Member', om.team, om.pending, v_eff);
    update public.profiles set role = 'Member' where id = om.id;
  end if;
  perform public._reconcile(nm.id, 'Manager', t.name, false, v_eff);
  update public.profiles set role = 'Manager', team = t.name,
    modules = case when 'budget' = any(modules) then modules else array_append(modules, 'budget') end
    where id = nm.id;
  perform public._log(u.username, 'TEAM_MANAGER', t.name, 'OK',
    'Manager ' || case when has_old then om.name else '(ไม่มี)' end || ' -> ' || nm.name || ' มีผล ' || v_eff
    || case when has_old then ' (' || om.name || ' เป็นสมาชิกทีม)' else '' end || '; เหตุผล: ' || v_reason);
  return jsonb_build_object('ok', true, 'manager', nm.name, 'previous', case when has_old then om.name end);
end $$;

-- โอนดีลที่ยังเปิดอยู่ทั้งหมดของผู้ใช้ให้ Member/Manager อีกคน (ดีลย้ายไปทีมของผู้รับ)
create or replace function public.api_admin_transfer_deals(p_id text, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; fr public.profiles; tu public.profiles; v_reason text; d record; n int := 0;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  b := coalesce(b, '{}'::jsonb);
  perform public._tm_lock();
  select * into fr from public.profiles where username = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบผู้ใช้'); end if;
  select * into tu from public.profiles x where x.username = public._jstr(b, 'toUserId') and x.active and not x.pending
    and x.role in ('Member', 'Manager') and x.team is not null;
  if not found or tu.id = fr.id then perform public._fail('PT400', 'ผู้รับโอนไม่ถูกต้อง (ต้องเป็น Member/Manager ที่ใช้งานอยู่)'); end if;
  v_reason := public._trim(public._jstr(b, 'reason'));
  if not public._reason_ok(v_reason) then perform public._fail('PT400', 'ต้องระบุเหตุผล (2–200 ตัวอักษร)'); end if;
  for d in select id from public.prospects where owner_id = fr.id and public._tracked(probability) order by id loop
    update public.prospects set owner_id = tu.id, sales = tu.name, team = tu.team, updated_by = u.name, updated_at = now() where id = d.id;
    insert into public.prospect_history(prospect_id, usr, text) values (d.id, u.name, 'โอนดีลจาก ' || fr.name || ' ให้ ' || tu.name || ' (' || v_reason || ')');
    n := n + 1;
  end loop;
  perform public._log(u.username, 'TRANSFER_DEALS', fr.username, 'OK',
    n || ' ดีลเปิด: ' || fr.name || ' (' || coalesce(fr.team, '') || ') -> ' || tu.name || ' (' || tu.team || '); เหตุผล: ' || v_reason);
  return jsonb_build_object('transferred', n);
end $$;

-- ---------- ระยะที่ 7: ตั้ง Senior Manager ผู้ดูแลทีม ----------
-- b = {"userId": "<username ของ Senior Manager>"} หรือ {"userId": ""} = ไม่มีผู้ดูแล
-- มีผลทันที: Senior Manager เห็นและตั้ง Budget ของทีมนี้ได้ / รายงานรวมยอดตามผู้ดูแลปัจจุบันของแต่ละทีม
create or replace function public.api_admin_team_sm(p_id text, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t public.teams; s public.profiles; v_uid text; old_name text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  perform public._tm_lock();
  select * into t from public.teams where id = p_id for update;
  if not found then perform public._fail('PT404', 'ไม่พบทีม'); end if;
  v_uid := coalesce(public._trim(public._jstr(coalesce(b, '{}'::jsonb), 'userId')), '');
  if v_uid <> '' then
    select * into s from public.profiles where username = v_uid and role = 'Senior Manager' and not pending and active;
    if not found then perform public._fail('PT400', 'ผู้ใช้ที่เลือกไม่ใช่ Senior Manager ที่เปิดใช้งาน'); end if;
  end if;
  select name into old_name from public.profiles where id = t.sm_id;
  if t.sm_id is not distinct from s.id then return jsonb_build_object('ok', true, 'changed', false); end if;
  update public.teams set sm_id = s.id where id = t.id;
  perform public._log_change(u.username, 'TEAM_SM', t.name, 'OK', 'Senior Manager ' || coalesce(old_name, '(ไม่มี)') || ' -> ' || coalesce(s.name, '(ไม่มี)'),
                             jsonb_build_object('sm', old_name), jsonb_build_object('sm', s.name));
  return jsonb_build_object('ok', true, 'changed', true);
end $$;
