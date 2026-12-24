-- Sales Force on Supabase -- 06: Budget (เป้าทีม / เป้ารายบุคคล / ยอดจริง / ผลงาน) + ประวัติสมาชิกทีม
-- สเปก: reference/server.cs ส่วน "/api/bgt/*" และ MembersOf / MembersInPeriod / Reconcile
-- ทุกฟังก์ชัน api_bgt_* คืน jsonb รูปแบบเดียวกับ endpoint เดิม (camelCase)
-- การปัดเศษ: ระบบเดิมใช้ R2 = Math.Round(v, 2, MidpointRounding.AwayFromZero) ซึ่งตรงกับ round() ของ Postgres

-- ---------- ค่าคงที่ ----------
-- Product / Division มาจาก master_items (ระยะที่ 9) รวมรายการที่ปิดใช้ เพื่อให้ยอดเดิมยังอยู่ในรายงาน
create or replace function public._bgt_products() returns text[] language sql stable security definer set search_path = public, pg_temp as $$ select public._m_names('bgt_product') $$;
create or replace function public._bgt_biz() returns text[] language sql immutable as $$ select array['NB', 'RW'] $$;
create or replace function public._bgt_divisions() returns text[] language sql stable security definer set search_path = public, pg_temp as $$ select public._m_names('division') $$;

-- ---------- ตาราง ----------
create sequence if not exists public.budget_target_seq;
create sequence if not exists public.budget_actual_seq;
create sequence if not exists public.budget_ind_seq;

-- เป้าทีม: 1 แถว = ปี × ทีม × Product × NB/RW มีเป้า Premium/Commission 12 เดือน
create table if not exists public.budget_targets (
  id          text primary key,
  year        int  not null check (year between 2024 and 2040),
  team        text not null references public.teams(name) on update cascade on delete restrict,
  product     text not null,
  biz         text not null check (biz in ('NB', 'RW')),
  prem        numeric[] not null check (cardinality(prem) = 12),
  comm        numeric[] not null check (cardinality(comm) = 12),
  updated_by  text,
  updated_at  timestamptz,
  created_at  timestamptz not null default now(),
  unique (year, team, product, biz)
);
alter table public.budget_targets drop constraint if exists budget_targets_product_check;
create index if not exists budget_targets_team_idx on public.budget_targets(team);

-- ยอดจริง: 1 แถว = ปี × เดือน × ทีม × สมาชิก × Product × NB/RW (ช่องว่าง = null ต่างจาก 0)
create table if not exists public.budget_actuals (
  id          text primary key,
  year        int  not null check (year between 2024 and 2040),
  month       int  not null check (month between 1 and 12),
  team        text not null references public.teams(name) on update cascade on delete restrict,
  member_id   uuid not null references public.profiles(id) on delete restrict,
  product     text not null,
  biz         text not null check (biz in ('NB', 'RW')),
  prem        numeric,
  comm        numeric,
  remark      text not null default '',
  updated_by  text not null default '',
  updated_at  timestamptz,
  sample      boolean not null default false,
  created_at  timestamptz not null default now(),
  unique (year, month, team, member_id, product, biz)
);
create index if not exists budget_actuals_team_idx on public.budget_actuals(team, year, month);
create index if not exists budget_actuals_member_idx on public.budget_actuals(member_id);

-- เป้ารายบุคคล (ไม่บังคับ): 1 แถว = ปี × สมาชิก
create table if not exists public.budget_ind_targets (
  id          text primary key,
  year        int  not null check (year between 2024 and 2040),
  member_id   uuid not null references public.profiles(id) on delete restrict,
  prem        numeric[] not null check (cardinality(prem) = 12),
  comm        numeric[] not null check (cardinality(comm) = 12),
  sample      boolean not null default false,
  updated_by  text,
  updated_at  timestamptz,
  created_at  timestamptz not null default now(),
  unique (year, member_id)
);
create index if not exists budget_ind_targets_member_idx on public.budget_ind_targets(member_id);

-- ประวัติสมาชิก (AM / Sale Rep.) และ M ของทีม (เดิม: hists) -- from_ym/to_ym = 'YYYY-MM' เทียบแบบตัวอักษร (collate "C")
create table if not exists public.member_history (
  id       bigserial primary key,
  kind     text not null check (kind in ('member', 'manager')),
  user_id  uuid not null references public.profiles(id) on delete cascade,
  team     text not null references public.teams(name) on update cascade on delete restrict,
  from_ym  text collate "C" not null check (from_ym ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  to_ym    text collate "C" check (to_ym ~ '^[0-9]{4}-(0[1-9]|1[0-2])$')
);
create index if not exists member_history_user_idx on public.member_history(user_id, kind);
create index if not exists member_history_team_idx on public.member_history(team);

-- ---------- ประวัติสมาชิก (CloseHist / Reconcile / EffHists) ----------
create or replace function public._ym(y int, m int) returns text language sql immutable as $$
  select lpad(y::text, 4, '0') || '-' || lpad(m::text, 2, '0')
$$;
create or replace function public._prev_ym(ym text) returns text language sql immutable as $$
  select to_char((ym || '-01')::date - interval '1 month', 'YYYY-MM')
$$;
create or replace function public._cur_ym() returns text language sql stable as $$ select to_char(public._today(), 'YYYY-MM') $$;

create or replace function public._close_hist(p_kind text, p_user uuid, p_last text) returns void language sql security definer set search_path = public, pg_temp as $$
  delete from public.member_history where kind = p_kind and user_id = p_user and to_ym is null and from_ym > (p_last collate "C");
  update public.member_history set to_ym = p_last where kind = p_kind and user_id = p_user and to_ym is null;
$$;

-- ให้ประวัติตรงกับ Role+Team ปัจจุบัน (บัญชีที่เคยมีประวัติแล้วจะเริ่มช่วงใหม่ที่เดือน p_ym, บัญชีใหม่เริ่ม 2000-01)
create or replace function public._reconcile(p_user uuid, p_role text, p_team text, p_pending boolean, p_ym text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare k text; want boolean; o public.member_history; has_open boolean;
begin
  foreach k in array array['member', 'manager'] loop
    want := (case k when 'member' then public._is_sales(p_role) else p_role = 'M' end) and p_team is not null and not p_pending;
    select * into o from public.member_history where kind = k and user_id = p_user and to_ym is null order by id limit 1;
    has_open := found;
    if has_open and (not want or o.team <> p_team) then
      perform public._close_hist(k, p_user, public._prev_ym(p_ym));
      has_open := false;
    end if;
    if want and not has_open then
      insert into public.member_history(kind, user_id, team, from_ym)
      values (k, p_user, p_team, case when exists (select 1 from public.member_history where kind = k and user_id = p_user) then p_ym else '2000-01' end);
    end if;
  end loop;
end $$;

-- ทุกครั้งที่ Role / Team / สถานะรออนุมัติ ของผู้ใช้เปลี่ยน ให้ Reconcile (เดิมเรียกในทุกจุดที่แก้ผู้ใช้)
-- ยกเว้นการเปลี่ยนชื่อทีม (cascade จาก teams) เพราะประวัติเปลี่ยนชื่อทีมตามไปเองผ่าน foreign key
create or replace function public._profiles_hist_trg() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if tg_op = 'UPDATE' and old.role = new.role and old.pending = new.pending and old.team is not null and new.team is not null
     and old.team <> new.team and not exists (select 1 from public.teams where name = old.team) then
    return null;
  end if;
  perform public._reconcile(new.id, new.role, new.team, new.pending, public._cur_ym());
  return null;
end $$;
drop trigger if exists profiles_hist on public.profiles;
create trigger profiles_hist after insert or update of role, team, pending on public.profiles
  for each row execute function public._profiles_hist_trg();

-- ครั้งแรก (ยังไม่มีประวัติเลย): สร้างประวัติให้ผู้ใช้ที่มีทีมอยู่แล้ว (เดิม: if (hists.Count == 0) ... Reconcile)
do $$
begin
  if not exists (select 1 from public.member_history) then
    perform public._reconcile(p.id, p.role, p.team, p.pending, public._cur_ym()) from public.profiles p where p.team is not null and not p.pending;
  end if;
end $$;

-- ประวัติที่มีผล (07_team_moves.sql แทนที่ให้รวมการย้ายทีมล่วงหน้าที่ยังไม่ถึงเดือนที่มีผล)
create or replace function public._eff_hists() returns table(kind text, user_id uuid, team text, from_ym text, to_ym text)
language sql stable security definer set search_path = public, pg_temp as $$
  select h.kind, h.user_id, h.team, h.from_ym, h.to_ym from public.member_history h
$$;

-- สมาชิกของทีมในเดือนนั้น: มีประวัติครอบคลุมเดือน + ไม่รออนุมัติ + (ยังใช้งาน หรือมียอดของทีมนั้นในเดือนนั้น)
create or replace function public._bgt_members_of(p_team text, p_year int, p_month int) returns setof public.profiles
language sql stable security definer set search_path = public, pg_temp as $$
  select p.* from public.profiles p
  where not p.pending
    and exists (select 1 from public._eff_hists() h where h.kind = 'member' and h.user_id = p.id and h.team = p_team
                and h.from_ym <= (public._ym(p_year, p_month) collate "C") and (h.to_ym is null or (public._ym(p_year, p_month) collate "C") <= h.to_ym))
    and (p.active or exists (select 1 from public.budget_actuals a where a.member_id = p.id and a.team = p_team and a.year = p_year and a.month = p_month))
  order by p.username
$$;
-- สมาชิกของทีมในช่วงเดือน (รวมผู้ที่มียอดของทีมในช่วงนั้น)
create or replace function public._bgt_members_in(p_team text, p_year int, p_ms int[]) returns setof public.profiles
language sql stable security definer set search_path = public, pg_temp as $$
  with ids as (
    select h.user_id from public._eff_hists() h
    where h.kind = 'member' and h.team = p_team
      and exists (select 1 from unnest(p_ms) m where h.from_ym <= (public._ym(p_year, m) collate "C") and (h.to_ym is null or (public._ym(p_year, m) collate "C") <= h.to_ym))
    union
    select a.member_id from public.budget_actuals a where a.year = p_year and a.team = p_team and a.month = any(p_ms))
  select p.* from public.profiles p
  where p.id in (select user_id from ids) and not p.pending
    and (p.active or exists (select 1 from public.budget_actuals a where a.member_id = p.id and a.team = p_team and a.year = p_year and a.month = any(p_ms)))
  order by p.username
$$;

-- ---------- ตัวช่วย Budget ----------
create or replace function public._bgt_year_ok(y int) returns boolean language sql immutable as $$ select coalesce(y between 2024 and 2040, false) $$;
create or replace function public._bgt_teams() returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(name order by ord, name), '{}') from public.teams
$$;
create or replace function public._bgt_view_teams(u public.profiles) returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  -- Admin = ทุกทีม / VP, AVP = ทีมที่ Admin ให้สิทธิ์ / M, AM, Sale Rep. = ทีมของตัวเอง
  select case when u.role = 'Admin' then public._bgt_teams()
              when u.role in ('VP', 'AVP') then array(select v.t from unnest(public._bgt_teams()) with ordinality v(t, o) where v.t = any (public._scope_teams(u)) order by v.o)
              when u.team is null then '{}'::text[] else array[u.team] end
$$;
create or replace function public._bgt_can_manage(u public.profiles, p_team text) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  -- ตั้ง/แก้ Budget: VP, AVP ทีมที่ได้สิทธิ์ / M ทีมตัวเอง -- Admin, AM, Sale Rep. แก้ไม่ได้
  select u.role in ('VP', 'AVP', 'M') and p_team = any (public._scope_teams(u)) and exists (select 1 from public.teams t where t.name = p_team and t.active)
$$;
create or replace function public._bgt_team_members(p_team text) returns setof public.profiles language sql stable security definer set search_path = public, pg_temp as $$
  select * from public.profiles where public._is_sales(role) and team = p_team and active order by username
$$;
create or replace function public._ach(a numeric, t numeric) returns numeric language sql immutable as $$
  select case when t > 0 then round(a / t * 100, 2) end
$$;
create or replace function public._bgt_status(ach numeric, has_t boolean, has_d boolean) returns text language sql immutable as $$
  select case when not has_t then 'No Target' when not has_d then 'No Data' when ach < 50 then 'Critical' when ach < 80 then 'Below Target'
              when ach < 100 then 'Near Target' when ach < 120 then 'Achieved' else 'Outstanding' end
$$;
create or replace function public._bgt_bad(v numeric, allow_neg boolean) returns boolean language sql immutable as $$
  select v is not null and (v > 100000000000 or v < case when allow_neg then -100000000000 else 0 end)
$$;
create or replace function public._n0n(x numeric) returns text language sql immutable as $$   -- {x:N0} ของค่า null = ข้อความว่าง
  select case when x is null then '' else public._n0(round(x, 0)) end
$$;
create or replace function public._arr_sum(a numeric[]) returns numeric language sql immutable as $$ select coalesce(sum(x), 0) from unnest(a) x $$;
create or replace function public._bgt_lock() returns void language sql as $$ select pg_advisory_xact_lock(7261003) $$;
create or replace function public._bgt_new_id(p_prefix text, p_seq regclass, p_width int) returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare n bigint := nextval(p_seq); begin return p_prefix || lpad(n::text, greatest(p_width, length(n::text)), '0'); end $$;
create or replace function public._fmt_ver0(t timestamptz) returns text language sql stable as $$ select coalesce(public._fmt_ver(t), '') $$;

-- ตัวเลขจาก JSON (รับตัวเลข หรือข้อความตัวเลข เหมือน JsonSerializerDefaults.Web) null = ไม่มีค่า
create or replace function public._jdec(v jsonb) returns numeric language plpgsql immutable as $$
declare x numeric;
begin
  if v is null or jsonb_typeof(v) = 'null' then return null; end if;
  if jsonb_typeof(v) not in ('number', 'string') then perform public._fail('PT400', 'ข้อมูลตัวเลขไม่ถูกต้อง'); end if;
  x := public._try_num(v #>> '{}');
  if x is null or x = 'NaN'::numeric or x in ('Infinity'::numeric, '-Infinity'::numeric) then perform public._fail('PT400', 'ข้อมูลตัวเลขไม่ถูกต้อง'); end if;
  return x;
end $$;
-- อาร์เรย์ 12 เดือน: ไม่ใช่อาร์เรย์ 12 ช่อง = null (ผู้เรียกแจ้ง "ต้องมีข้อมูลครบ 12 เดือน"), ช่องที่เป็น null = false ใน ok
create or replace function public._jdec12(v jsonb) returns numeric[] language plpgsql immutable as $$
declare r numeric[];
begin
  if v is null or jsonb_typeof(v) <> 'array' or jsonb_array_length(v) <> 12 then return null; end if;
  select array_agg(public._jdec(e) order by o) into r from jsonb_array_elements(v) with ordinality x(e, o);
  return r;
end $$;
create or replace function public._bgt_nums_ok(a numeric[], allow_neg boolean) returns boolean language sql immutable as $$
  select not exists (select 1 from unnest(a) x where x is null or public._bgt_bad(x, allow_neg))
$$;

-- ด่านตรวจของ Budget (BudgetGate): โมดูล budget + (ถ้า not_member) สมาชิกใช้ไม่ได้ -- คืน null = ผ่าน
create or replace function public._bgt_gate(u public.profiles, p_path text, p_not_member boolean) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not public._module_ok(u, 'budget') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if p_not_member and public._is_sales(u.role) then
    perform public._log(u.username, 'BUDGET', p_path, 'DENIED(member)');
    return public._deny(403, 'AM / Sale Rep. ไม่มีสิทธิ์ใช้งานส่วนนี้');
  end if;
  return null;
end $$;
create or replace function public._bgt_qyear(q jsonb) returns int language plpgsql immutable as $$
declare y int := public._try_int(q->>'year');
begin
  if not public._bgt_year_ok(y) then perform public._fail('PT400', 'ปีไม่ถูกต้อง'); end if;
  return y;
end $$;

-- ปีงบที่เปิดเป็นค่าเริ่มต้น: ระบบเดิมใช้ปีของไฟล์เป้า Excel (2027) ระบบนี้ใช้ปีปัจจุบัน (เวลาไทย) ภายในช่วง 2024–2040
create or replace function public._bgt_default_year() returns int language sql stable as $$
  select least(2040, greatest(2024, extract(year from public._today())::int))
$$;

-- ---------- ผลรวม (ใช้ใน performance) ----------
-- เป้าทีม: ผลรวมของเดือน p_ms ของแถวเป้าในทีม p_teams (product/biz '' = ทั้งหมด)
create or replace function public._bgt_sum_l(p_teams text[], p_year int, p_product text, p_biz text, p_prem boolean, p_ms int[]) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(sum(case when p_prem then l.prem[k] else l.comm[k] end), 0)
  from public.budget_targets l cross join unnest(p_ms) k
  where l.year = p_year and l.team = any(p_teams) and (p_product = '' or l.product = p_product) and (p_biz = '' or l.biz = p_biz)
$$;
-- ยอดจริง: p_teams null = ทุกทีม, p_member null = ทุกคน
create or replace function public._bgt_sum_a(p_year int, p_teams text[], p_member uuid, p_product text, p_biz text, p_prem boolean, p_ms int[]) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(sum(coalesce(case when p_prem then a.prem else a.comm end, 0)), 0) from public.budget_actuals a
  where a.year = p_year and (p_teams is null or a.team = any(p_teams)) and (p_member is null or a.member_id = p_member)
    and (p_product = '' or a.product = p_product) and (p_biz = '' or a.biz = p_biz) and a.month = any(p_ms)
$$;
-- มีบันทึกยอด (p_ms null = ทุกเดือน)
create or replace function public._bgt_has_a(p_year int, p_teams text[], p_member uuid, p_product text, p_biz text, p_ms int[]) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from public.budget_actuals a
    where a.year = p_year and (p_teams is null or a.team = any(p_teams)) and (p_member is null or a.member_id = p_member)
      and (p_product = '' or a.product = p_product) and (p_biz = '' or a.biz = p_biz) and (p_ms is null or a.month = any(p_ms)))
$$;
create or replace function public._bgt_last_a(p_year int, p_teams text[], p_member uuid, p_product text, p_biz text) returns text
language sql stable security definer set search_path = public, pg_temp as $$
  select public._fmt_ver0(max(a.updated_at)) from public.budget_actuals a
  where a.year = p_year and (p_teams is null or a.team = any(p_teams)) and (p_member is null or a.member_id = p_member)
    and (p_product = '' or a.product = p_product) and (p_biz = '' or a.biz = p_biz)
$$;
-- ระยะที่ 13: EST ของคนนั้นรายเดือนตาม Eff. Date (12 ช่อง) นับทุกสถานะรวม Lose / Non-active เพื่อให้เป้าไม่ลดลงเมื่อเสียงาน
create or replace function public._bgt_est(p_member uuid, p_year int, p_prem boolean) returns numeric[]
language sql stable security definer set search_path = public, pg_temp as $$
  with e as (select extract(month from p.eff_date)::int m, sum(case when p_prem then p.est_premium else p.est_premium * p.comm_pct end) v
             from public.prospects p
             where p.owner_id = p_member and p.eff_date >= make_date(p_year, 1, 1) and p.eff_date < make_date(p_year + 1, 1, 1) group by 1)
  select array_agg(trim_scale(round(coalesce(e.v, 0), 2)) order by k) from generate_series(1, 12) k left join e on e.m = k
$$;
-- เป้ารายบุคคล: เดือนที่หัวหน้าตั้งยอดไว้ใช้ยอดนั้น เดือนที่ว่าง (0) ใช้ EST อัตโนมัติ
create or replace function public._bgt_sum_i(p_member uuid, p_year int, p_prem boolean, p_ms int[]) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  with s as materialized (select public._bgt_est(p_member, p_year, p_prem) est,
                                 (select case when p_prem then i.prem else i.comm end from public.budget_ind_targets i where i.year = p_year and i.member_id = p_member) man)
  select coalesce(sum(coalesce(nullif(s.man[k], 0), s.est[k])), 0) from s cross join unnest(p_ms) k
$$;

-- ---------- meta ----------
create or replace function public.api_bgt_meta() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int := public._bgt_default_year(); mgr boolean;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/meta', false); if g is not null then return g; end if;
  mgr := not public._is_sales(u.role);
  return jsonb_build_object(
    'role', u.role, 'team', u.team, 'year', y,
    'month', coalesce((select max(month) from public.budget_actuals where year = y), 1),
    'years', (select jsonb_agg(x order by x) from (select year x from public.budget_targets union select year from public.budget_actuals
                                                  union select unnest(array[y - 1, y, y + 1])) s where public._bgt_year_ok(x)),
    'divisions', to_jsonb(public._bgt_divisions()), 'products', to_jsonb(public._bgt_products()), 'productsActive', to_jsonb(public._m_names('bgt_product', true)), 'bizTypes', to_jsonb(public._bgt_biz()),
    'teams', coalesce((select jsonb_agg(jsonb_build_object('team', v.t, 'division', tm.division, 'product', tm.product) order by v.o)
                       from unnest(public._bgt_view_teams(u)) with ordinality v(t, o) left join public.teams tm on tm.name = v.t), '[]'::jsonb),
    'manageTeams', coalesce((select jsonb_agg(v.t order by v.o) from unnest(public._bgt_teams()) with ordinality v(t, o) where public._bgt_can_manage(u, v.t)), '[]'::jsonb),
    'canTarget', mgr and u.role <> 'Admin', 'canEntry', mgr and u.role <> 'Admin', 'canRank', mgr, 'canClearSample', u.role in ('VP', 'AVP') and public._sees_all(u),
    'thresholds', jsonb_build_array(jsonb_build_object('min', 0, 'label', 'Critical'), jsonb_build_object('min', 50, 'label', 'Below Target'),
                                    jsonb_build_object('min', 80, 'label', 'Near Target'), jsonb_build_object('min', 100, 'label', 'Achieved'),
                                    jsonb_build_object('min', 120, 'label', 'Outstanding')),
    'sampleCount', (select count(*) from public.budget_actuals where sample) + (select count(*) from public.budget_ind_targets where sample));
end $$;

-- ---------- เป้าทีม ----------
create or replace function public._bgt_tview(l public.budget_targets, u public.profiles) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('id', l.id, 'year', l.year, 'team', l.team, 'division', (select division from public.teams where name = l.team),
    'product', l.product, 'biz', l.biz, 'prem', to_jsonb(l.prem), 'comm', to_jsonb(l.comm), 'updatedBy', l.updated_by,
    'updatedAt', public._fmt_ver0(l.updated_at), 'canEdit', public._bgt_can_manage(u, l.team))
$$;

create or replace function public.api_bgt_targets(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; vt text[];
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/targets', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  vt := public._bgt_view_teams(u);
  return jsonb_build_object('year', y, 'lines', coalesce((
    select jsonb_agg(public._bgt_tview(l, u) order by (l.biz = 'RW') desc, coalesce(t.ord, 999), l.product, l.created_at, l.id)
    from public.budget_targets l left join public.teams t on t.name = l.team
    where l.year = y and l.team = any(vt)), '[]'::jsonb));
end $$;

create or replace function public.api_bgt_targets_save(q jsonb default '{}'::jsonb, b jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; inn jsonb; v_team text; v_prod text; v_biz text; v_id text; v_at text; pr numeric[]; cm numeric[];
  old public.budget_targets; seen text[] := '{}'; k text; plan jsonb := '[]'::jsonb; dels text[] := '{}'; del_notes text[] := '{}'; did text; d public.budget_targets;
  notes text[] := '{}'; changed int := 0; p jsonb;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/targets', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  perform public._bgt_lock();
  if jsonb_typeof(b->'lines') = 'array' then
    for inn in select e from jsonb_array_elements(b->'lines') e loop
      v_team := public._jstr(inn, 'team'); v_prod := public._jstr(inn, 'product'); v_biz := public._jstr(inn, 'biz');
      if v_team is null or not exists (select 1 from public.teams where name = v_team) or not public._bgt_can_manage(u, v_team) then
        perform public._log(u.username, 'SAVE_TARGET', coalesce(v_team, '-'), 'DENIED');
        return public._deny(403, 'ไม่มีสิทธิ์แก้เป้าของทีม ' || coalesce(v_team, ''));
      end if;
      if v_prod is null or v_prod <> all (public._bgt_products()) then perform public._fail('PT400', 'Product ไม่ถูกต้อง'); end if;
      if v_biz is null or v_biz <> all (public._bgt_biz()) then perform public._fail('PT400', 'Business Type ต้องเป็น NB หรือ RW'); end if;
      pr := public._jdec12(inn->'prem'); cm := public._jdec12(inn->'comm');
      if pr is null or cm is null then perform public._fail('PT400', 'ต้องมีข้อมูลครบ 12 เดือน'); end if;
      if not public._bgt_nums_ok(pr || cm, false) then
        perform public._fail('PT400', 'ตัวเลขเป้าของ ' || v_team || ' (' || v_prod || '/' || v_biz || ') ไม่ถูกต้อง (ต้องไม่ติดลบ และไม่เกิน 100,000 ล้าน)');
      end if;
      k := v_team || '|' || v_prod || '|' || v_biz;
      if k = any(seen) then perform public._fail('PT400', 'แถวซ้ำ: ' || v_team || ' (' || v_prod || '/' || v_biz || ')'); end if;
      seen := seen || k;
      v_id := coalesce(public._jstr(inn, 'id'), '');
      old := null;
      if v_id <> '' then
        select * into old from public.budget_targets where id = v_id and year = y;
        if not found then perform public._fail('PT404', 'ไม่พบแถวเป้าที่ต้องการแก้ (อาจถูกลบแล้ว) กรุณารีเฟรช'); end if;
      end if;
      if old.id is null and not public._m_ok('bgt_product', v_prod) then perform public._fail('PT400', 'Product "' || v_prod || '" ปิดใช้งานแล้ว เพิ่มแถวเป้าใหม่ไม่ได้'); end if;
      if old.id is null and exists (select 1 from public.budget_targets x where x.year = y and x.team = v_team and x.product = v_prod and x.biz = v_biz) then
        perform public._fail('PT409', 'มีแถว ' || v_team || ' (' || v_prod || '/' || v_biz || ') อยู่แล้ว กรุณารีเฟรช');
      end if;
      if old.id is not null then
        if not public._bgt_can_manage(u, old.team) then perform public._fail('PT403', 'ไม่มีสิทธิ์แก้แถวนี้'); end if;
        if old.team <> v_team or old.product <> v_prod or old.biz <> v_biz then perform public._fail('PT400', 'แก้ Team/Product/Type ของแถวเดิมไม่ได้ ให้ลบแล้วเพิ่มใหม่'); end if;
        v_at := coalesce(public._jstr(inn, 'updatedAt'), '');
        if v_at <> public._fmt_ver0(old.updated_at) then
          perform public._fail('PT409', 'แถว ' || old.team || ' (' || old.product || '/' || old.biz || ') ถูกแก้โดยผู้อื่นแล้ว กรุณารีเฟรชก่อนบันทึก');
        end if;
      end if;
      plan := plan || jsonb_build_array(jsonb_build_object('id', old.id, 'team', v_team, 'product', v_prod, 'biz', v_biz, 'prem', to_jsonb(pr), 'comm', to_jsonb(cm)));
    end loop;
  end if;
  if jsonb_typeof(b->'deleteIds') = 'array' then
    for did in select e from jsonb_array_elements_text(b->'deleteIds') e loop
      select * into d from public.budget_targets where id = did and year = y;
      if not found then continue; end if;
      if not public._bgt_can_manage(u, d.team) then perform public._fail('PT403', 'ไม่มีสิทธิ์ลบแถวนี้'); end if;
      dels := dels || d.id; del_notes := del_notes || ('-' || d.team || '/' || d.product || '/' || d.biz);
    end loop;
  end if;
  for p in select e from jsonb_array_elements(plan) e loop
    pr := array(select x::numeric from jsonb_array_elements_text(p->'prem') x); cm := array(select x::numeric from jsonb_array_elements_text(p->'comm') x);
    if p->>'id' is null then
      insert into public.budget_targets(id, year, team, product, biz, prem, comm, updated_by, updated_at)
      values (public._bgt_new_id('T', 'public.budget_target_seq', 3), y, p->>'team', p->>'product', p->>'biz', pr, cm, u.name, now());
      changed := changed + 1; notes := notes || ('+' || (p->>'team') || '/' || (p->>'product') || '/' || (p->>'biz'));
    else
      select * into old from public.budget_targets where id = p->>'id';
      if old.prem <> pr or old.comm <> cm then
        notes := notes || (old.team || '/' || old.product || '/' || old.biz || ' prem ' || public._n0n(public._arr_sum(old.prem)) || '->' || public._n0n(public._arr_sum(pr))
                           || ', comm ' || public._n0n(public._arr_sum(old.comm)) || '->' || public._n0n(public._arr_sum(cm)));
        update public.budget_targets set prem = pr, comm = cm, updated_by = u.name, updated_at = now() where id = old.id;
        changed := changed + 1;
      end if;
    end if;
  end loop;
  delete from public.budget_targets where id = any(dels);
  notes := notes || del_notes;
  if changed > 0 or cardinality(dels) > 0 then perform public._log(u.username, 'SAVE_TARGET', y::text, 'OK', array_to_string(notes, '; ')); end if;
  return jsonb_build_object('saved', changed, 'deleted', cardinality(dels));
end $$;

create or replace function public.api_bgt_targets_copy_prev(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; l public.budget_targets; total int := 0; n int := 0;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/targets/copy-prev', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  perform public._bgt_lock();
  for l in select * from public.budget_targets s where s.year = y - 1 and public._bgt_can_manage(u, s.team) order by s.created_at, s.id loop
    total := total + 1;
    if not exists (select 1 from public.budget_targets x where x.year = y and x.team = l.team and x.product = l.product and x.biz = l.biz) then
      insert into public.budget_targets(id, year, team, product, biz, prem, comm, updated_by, updated_at)
      values (public._bgt_new_id('T', 'public.budget_target_seq', 3), y, l.team, l.product, l.biz, l.prem, l.comm, u.name, now());
      n := n + 1;
    end if;
  end loop;
  if total = 0 then perform public._fail('PT400', 'ไม่มีเป้าปี ' || (y - 1) || ' ที่คัดลอกได้ในขอบเขตของคุณ'); end if;
  if n > 0 then perform public._log(u.username, 'COPY_TARGET', (y - 1) || '->' || y, 'OK', n || ' lines'); end if;
  return jsonb_build_object('copied', n, 'skipped', total - n);
end $$;

-- ---------- เป้ารายบุคคล ----------
create or replace function public._bgt_ind_team(u public.profiles, q jsonb) returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare v_team text := case when u.role = 'M' then u.team else coalesce(q->>'team', '') end;
begin
  if v_team is null or not exists (select 1 from public.teams where name = v_team) or not public._bgt_can_manage(u, v_team) then
    perform public._fail('PT403', 'ไม่มีสิทธิ์ หรือไม่ระบุทีม');
  end if;
  return v_team;
end $$;

create or replace function public.api_bgt_ind_targets(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; v_team text; zero jsonb := to_jsonb(array_fill(0, array[12]));
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/ind-targets', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  v_team := public._bgt_ind_team(u, q);
  return jsonb_build_object('year', y, 'team', v_team, 'rows', coalesce((
    select jsonb_agg(jsonb_build_object('memberId', m.username, 'name', m.name, 'prem', coalesce(to_jsonb(i.prem), zero), 'comm', coalesce(to_jsonb(i.comm), zero),
                                        'estPrem', to_jsonb(public._bgt_est(m.id, y, true)), 'estComm', to_jsonb(public._bgt_est(m.id, y, false)),
                                        'has', i.id is not null, 'updatedAt', public._fmt_ver0(i.updated_at)) order by m.username)
    from public._bgt_team_members(v_team) m left join public.budget_ind_targets i on i.year = y and i.member_id = m.id), '[]'::jsonb));
end $$;

create or replace function public.api_bgt_ind_targets_save(q jsonb default '{}'::jsonb, b jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; v_team text; r jsonb; m public.profiles; pr numeric[]; cm numeric[]; old public.budget_ind_targets;
  plan jsonb := '[]'::jsonb; p jsonb; n int := 0; notes text[] := '{}';
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/ind-targets', true); if g is not null then return g; end if;
  y := public._bgt_qyear(q);
  v_team := public._bgt_ind_team(u, q);
  perform public._bgt_lock();
  if jsonb_typeof(b->'rows') = 'array' then
    for r in select e from jsonb_array_elements(b->'rows') e loop
      select * into m from public._bgt_team_members(v_team) x where x.username = public._jstr(r, 'memberId');
      if not found then perform public._fail('PT400', 'มีรายชื่อที่ไม่ใช่สมาชิกของทีมนี้'); end if;
      pr := public._jdec12(r->'prem'); cm := public._jdec12(r->'comm');
      if pr is null or cm is null or not public._bgt_nums_ok(pr || cm, false) then perform public._fail('PT400', 'ตัวเลขเป้าของ ' || m.name || ' ไม่ถูกต้อง'); end if;
      select * into old from public.budget_ind_targets where year = y and member_id = m.id;
      if found and coalesce(public._jstr(r, 'updatedAt'), '') <> public._fmt_ver0(old.updated_at) then
        perform public._fail('PT409', 'เป้าของ ' || m.name || ' ถูกแก้โดยผู้อื่นแล้ว กรุณารีเฟรช');
      end if;
      plan := plan || jsonb_build_array(jsonb_build_object('mid', m.id, 'name', m.name, 'prem', to_jsonb(pr), 'comm', to_jsonb(cm)));
    end loop;
  end if;
  for p in select e from jsonb_array_elements(plan) e loop
    pr := array(select x::numeric from jsonb_array_elements_text(p->'prem') x); cm := array(select x::numeric from jsonb_array_elements_text(p->'comm') x);
    select * into old from public.budget_ind_targets where year = y and member_id = (p->>'mid')::uuid;
    if not found then
      if not exists (select 1 from unnest(pr || cm) x where x <> 0) then continue; end if;
      insert into public.budget_ind_targets(id, year, member_id, prem, comm, updated_by, updated_at)
      values (public._bgt_new_id('I', 'public.budget_ind_seq', 3), y, (p->>'mid')::uuid, pr, cm, u.name, now());
      n := n + 1; notes := notes || ('+' || (p->>'name'));
    elsif old.prem <> pr or old.comm <> cm then
      notes := notes || ((p->>'name') || ' prem ' || public._n0n(public._arr_sum(old.prem)) || '->' || public._n0n(public._arr_sum(pr)));
      update public.budget_ind_targets set prem = pr, comm = cm, updated_by = u.name, updated_at = now(), sample = false where id = old.id;
      n := n + 1;
    end if;
  end loop;
  if n > 0 then perform public._log(u.username, 'SAVE_IND_TARGET', v_team || ' ' || y, 'OK', array_to_string(notes, '; ')); end if;
  return jsonb_build_object('saved', n);
end $$;

-- ---------- ยอดจริง ----------
create or replace function public._bgt_act_row(m public.profiles, p_year int, p_month int, p_team text) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  with rs as (select * from public.budget_actuals a where a.year = p_year and a.month = p_month and a.team = p_team and a.member_id = m.id),
       nb as (select * from rs where biz = 'NB' order by created_at, id limit 1),
       rw as (select * from rs where biz = 'RW' order by created_at, id limit 1)
  select jsonb_build_object('memberId', m.username, 'name', m.name,
    'nbPrem', (select prem from nb), 'rwPrem', (select prem from rw), 'nbComm', (select comm from nb), 'rwComm', (select comm from rw),
    'remark', coalesce((select remark from rs where remark <> '' order by created_at, id limit 1), ''),
    'updatedBy', (select updated_by from rs order by updated_at desc nulls last, created_at, id limit 1),
    'updatedAt', public._fmt_ver0((select max(updated_at) from rs)),
    'has', exists (select 1 from rs), 'sample', exists (select 1 from rs where sample))
$$;

create or replace function public.api_bgt_actuals(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int := public._try_int(q->>'year'); mo int := public._try_int(q->>'month'); v_team text; tm public.teams;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/actuals', false); if g is not null then return g; end if;
  if not public._bgt_year_ok(y) or mo is null or mo < 1 or mo > 12 then perform public._fail('PT400', 'ปี/เดือนไม่ถูกต้อง'); end if;
  v_team := case when public._teamless(u.role) then coalesce(q->>'team', '') else coalesce(u.team, '') end;
  select * into tm from public.teams where name = v_team;
  if not found then perform public._fail('PT400', 'กรุณาเลือกทีม'); end if;
  if not (v_team = any (public._bgt_view_teams(u))) then perform public._fail('PT403', 'ไม่มีสิทธิ์ดูข้อมูลทีมนี้'); end if;
  return jsonb_build_object('year', y, 'month', mo, 'team', v_team, 'product', tm.product, 'canEdit', public._bgt_can_manage(u, v_team),
    'rows', coalesce((select jsonb_agg(public._bgt_act_row(m, y, mo, v_team) order by m.username)
                      from public._bgt_members_of(v_team, y, mo) m where not public._is_sales(u.role) or m.id = u.id), '[]'::jsonb));
end $$;

create or replace function public.api_bgt_actuals_save(b jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int; mo int; tm public.teams; r jsonb; m public.profiles; vals numeric[]; v_remark text; cur_at text;
  work jsonb := '[]'::jsonb; w jsonb; bz text; p numeric; c numeric; old public.budget_actuals; n int := 0; notes text[] := '{}';
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/actuals', true); if g is not null then return g; end if;
  y := coalesce(public._try_int(b->>'year'), 0); mo := coalesce(public._try_int(b->>'month'), 0);
  if not public._bgt_year_ok(y) or mo < 1 or mo > 12 then perform public._fail('PT400', 'ปี/เดือนไม่ถูกต้อง'); end if;
  select * into tm from public.teams where name = coalesce(public._jstr(b, 'team'), '');
  if not found or not public._bgt_can_manage(u, tm.name) then
    perform public._log(u.username, 'SAVE_ACTUAL', coalesce(public._jstr(b, 'team'), '-'), 'DENIED');
    return public._deny(403, 'ไม่มีสิทธิ์บันทึกยอดของทีมนี้');
  end if;
  perform public._bgt_lock();
  if jsonb_typeof(b->'rows') = 'array' then
    for r in select e from jsonb_array_elements(b->'rows') e loop
      select * into m from public._bgt_members_of(tm.name, y, mo) x where x.username = public._jstr(r, 'memberId');
      if not found then perform public._fail('PT400', 'มีรายชื่อที่ไม่ใช่สมาชิกของทีมนี้'); end if;
      vals := array[public._jdec(r->'nbPrem'), public._jdec(r->'rwPrem'), public._jdec(r->'nbComm'), public._jdec(r->'rwComm')];
      if exists (select 1 from unnest(vals) x where public._bgt_bad(x, true)) then perform public._fail('PT400', 'ตัวเลขของ ' || m.name || ' ไม่ถูกต้อง'); end if;
      v_remark := coalesce(public._jstr(r, 'remark'), '');
      if exists (select 1 from unnest(vals) x where x < 0) and public._trim(v_remark) = '' then
        perform public._fail('PT400', 'ยอดติดลบของ ' || m.name || ' ต้องระบุเหตุผลในช่อง Remark');
      end if;
      if length(v_remark) > 500 then perform public._fail('PT400', 'Remark ยาวเกินไป (ไม่เกิน 500 ตัวอักษร)'); end if;
      select public._fmt_ver0(max(a.updated_at)) into cur_at from public.budget_actuals a
        where a.year = y and a.month = mo and a.team = tm.name and a.member_id = m.id having count(*) > 0;
      if found and coalesce(public._jstr(r, 'updatedAt'), '') <> cur_at then
        perform public._fail('PT409', 'ยอดของ ' || m.name || ' ถูกแก้โดยผู้อื่นแล้ว กรุณารีเฟรชก่อนบันทึก');
      end if;
      work := work || jsonb_build_array(jsonb_build_object('mid', m.id, 'name', m.name, 'v', to_jsonb(vals), 'remark', public._trim(v_remark)));
    end loop;
  end if;
  for w in select e from jsonb_array_elements(work) e loop
    foreach bz in array array['NB', 'RW'] loop
      p := (w->'v'->>(case bz when 'NB' then 0 else 1 end))::numeric;
      c := (w->'v'->>(case bz when 'NB' then 2 else 3 end))::numeric;
      select * into old from public.budget_actuals a
        where a.year = y and a.month = mo and a.team = tm.name and a.member_id = (w->>'mid')::uuid and a.product = tm.product and a.biz = bz;
      if p is null and c is null then
        if found then
          delete from public.budget_actuals where id = old.id;
          n := n + 1; notes := notes || ((w->>'name') || ' ' || bz || ' ลบ');
        end if;
        continue;
      end if;
      if not found then
        insert into public.budget_actuals(id, year, month, team, member_id, product, biz, prem, comm, remark, updated_by, updated_at)
        values (public._bgt_new_id('A', 'public.budget_actual_seq', 4), y, mo, tm.name, (w->>'mid')::uuid, tm.product, bz, p, c, w->>'remark', u.name, now());
        n := n + 1; notes := notes || ((w->>'name') || ' ' || bz || ' +' || public._n0n(p) || '/' || public._n0n(c));
      elsif old.prem is distinct from p or old.comm is distinct from c or old.remark <> (w->>'remark') then
        notes := notes || ((w->>'name') || ' ' || bz || ' ' || public._n0n(old.prem) || '/' || public._n0n(old.comm) || '->' || public._n0n(p) || '/' || public._n0n(c));
        update public.budget_actuals set prem = p, comm = c, remark = w->>'remark', updated_by = u.name, updated_at = now(), sample = false where id = old.id;
        n := n + 1;
      end if;
    end loop;
  end loop;
  if n > 0 then perform public._log(u.username, 'SAVE_ACTUAL', tm.name || ' ' || y || '-' || lpad(mo::text, 2, '0'), 'OK', array_to_string(notes, '; ')); end if;
  return jsonb_build_object('saved', n);
end $$;

create or replace function public.api_bgt_clear_sample() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; a int; i int;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/clear-sample', false); if g is not null then return g; end if;
  if u.role not in ('VP', 'AVP') or not public._sees_all(u) then perform public._fail('PT403', 'เฉพาะ VP / AVP ที่ได้สิทธิ์ครบทุกทีม'); end if;
  perform public._bgt_lock();
  delete from public.budget_actuals where sample; get diagnostics a = row_count;
  delete from public.budget_ind_targets where sample; get diagnostics i = row_count;
  perform public._log(u.username, 'CLEAR_SAMPLE', 'budget', 'OK', 'actual ' || a || ', individual target ' || i);
  return jsonb_build_object('actuals', a, 'individualTargets', i);
end $$;

-- ---------- ผลงาน (BuildPerf) ----------
-- เป้าตามขอบเขต: สมาชิก = เป้ารายบุคคล, อื่นๆ = ผลรวมเป้าทีมที่มองเห็น
create or replace function public._bgt_tgt(p_member uuid, p_vt text[], p_year int, p_product text, p_biz text, p_prem boolean, p_ms int[]) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  select case when p_member is not null then public._bgt_sum_i(p_member, p_year, p_prem, p_ms) else public._bgt_sum_l(p_vt, p_year, p_product, p_biz, p_prem, p_ms) end
$$;

create or replace function public._bgt_summ(p_self uuid, p_vt text[], p_year int, p_m int, p_ms int[], p_product text, p_biz text, p_prem boolean) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare ateams text[] := case when p_self is null then p_vt end; ytd int[] := array(select generate_series(1, p_m));
  tb numeric; ac numeric; ty numeric; ay numeric; prev numeric; yoy numeric;
begin
  tb := public._bgt_tgt(p_self, p_vt, p_year, p_product, p_biz, p_prem, p_ms);
  ac := public._bgt_sum_a(p_year, ateams, p_self, p_product, p_biz, p_prem, p_ms);
  ty := public._bgt_tgt(p_self, p_vt, p_year, p_product, p_biz, p_prem, ytd);
  ay := public._bgt_sum_a(p_year, ateams, p_self, p_product, p_biz, p_prem, ytd);
  prev := case when public._bgt_has_a(p_year - 1, ateams, p_self, p_product, p_biz, null)
               then public._bgt_sum_a(p_year - 1, ateams, p_self, p_product, p_biz, p_prem, p_ms) end;
  -- ไม่มียอดปีนี้ในช่วงนั้น = ยังไม่มีข้อมูล ไม่คำนวณ YoY
  yoy := case when prev > 0 and public._bgt_has_a(p_year, ateams, p_self, p_product, p_biz, p_ms) then round((ac - prev) / prev * 100, 2) end;
  return jsonb_build_object('budget', tb, 'actual', ac, 'ach', public._ach(ac, tb), 'remaining', greatest(tb - ac, 0), 'surplus', greatest(ac - tb, 0),
    'ytdBudget', ty, 'ytdActual', ay, 'ytdAch', public._ach(ay, ty),
    'annualBudget', public._bgt_tgt(p_self, p_vt, p_year, p_product, p_biz, p_prem, array[1,2,3,4,5,6,7,8,9,10,11,12]),
    'monthBudget', public._bgt_tgt(p_self, p_vt, p_year, p_product, p_biz, p_prem, array[p_m]),
    'monthActual', public._bgt_sum_a(p_year, ateams, p_self, p_product, p_biz, p_prem, array[p_m]),
    'prevActual', prev, 'yoy', yoy);
end $$;

-- คอลัมน์/แถวของ Executive Summary: รายการที่ปิดใช้แสดงเฉพาะเมื่อยังมีเป้าอยู่ (ยอดรวมจึงตรงกับผลบวกเสมอ)
create or replace function public._bgt_exec_divs(p_year int) returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(m.name order by m.ord, m.name), '{}') from public.master_items m where m.kind = 'division'
    and (m.active or exists (select 1 from public.budget_targets l join public.teams t on t.name = l.team where l.year = p_year and t.division = m.name))
$$;
create or replace function public._bgt_exec_prods(p_year int) returns text[] language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(array_agg(m.name order by m.ord, m.name), '{}') from public.master_items m where m.kind = 'bgt_product'
    and (m.active or exists (select 1 from public.budget_targets l where l.year in (p_year, p_year - 1) and l.product = m.name))
$$;

create or replace function public._bgt_exec_row(p_year int, p_label text, p_biz text, p_product text, p_prem boolean, p_grand numeric) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  with per as (
    select d.o, coalesce((select sum(public._arr_sum(case when p_prem then l.prem else l.comm end))
                          from public.budget_targets l join public.teams t on t.name = l.team
                          where l.year = p_year and t.division = d.dv and (p_biz = '' or l.biz = p_biz) and (p_product = '' or l.product = p_product)), 0) v
    from unnest(public._bgt_exec_divs(p_year)) with ordinality d(dv, o)),
  tot as (select coalesce(sum(v), 0) s from per),
  pv as (select case when exists (select 1 from public.budget_targets where year = p_year - 1)
                     then coalesce((select sum(public._arr_sum(case when p_prem then l.prem else l.comm end)) from public.budget_targets l
                                    where l.year = p_year - 1 and (p_biz = '' or l.biz = p_biz) and (p_product = '' or l.product = p_product)), 0) end s)
  select jsonb_build_object('label', p_label, 'per', (select jsonb_agg(v order by o) from per), 'total', tot.s,
    'pct', case when p_grand > 0 then round(tot.s / p_grand * 100, 2) end, 'prev', pv.s,
    'vsPrev', case when pv.s > 0 then round((tot.s - pv.s) / pv.s * 100, 2) end)
  from tot, pv
$$;

create or replace function public._bgt_exec(p_year int) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare gp numeric; gc numeric; prods jsonb := '[]'::jsonb; p text;
begin
  select coalesce(sum(public._arr_sum(prem)), 0), coalesce(sum(public._arr_sum(comm)), 0) into gp, gc from public.budget_targets where year = p_year;
  foreach p in array public._bgt_exec_prods(p_year) loop
    prods := prods || jsonb_build_array(public._bgt_exec_row(p_year, p || ' — Premium', '', p, true, gp), public._bgt_exec_row(p_year, p || ' — Commission', '', p, false, gc));
  end loop;
  return jsonb_build_object('divisions', to_jsonb(public._bgt_exec_divs(p_year)),
    'nbrw', jsonb_build_array(
      public._bgt_exec_row(p_year, 'Premium — NB', 'NB', '', true, gp), public._bgt_exec_row(p_year, 'Premium — RW', 'RW', '', true, gp),
      public._bgt_exec_row(p_year, 'Premium — Total', '', '', true, gp),
      public._bgt_exec_row(p_year, 'Commission — NB', 'NB', '', false, gc), public._bgt_exec_row(p_year, 'Commission — RW', 'RW', '', false, gc),
      public._bgt_exec_row(p_year, 'Commission — Total', '', '', false, gc)),
    'products', prods);
end $$;

create or replace function public._bgt_top(p_rows jsonb, p_name text) returns jsonb language sql immutable as $$
  select jsonb_build_object('name', e->p_name, 'actualPrem', e->'actualPrem')
  from jsonb_array_elements(p_rows) with ordinality x(e, o) where (e->>'hasData')::boolean
  order by (e->>'actualPrem')::numeric desc, o limit 1
$$;

create or replace function public._bgt_perf(u public.profiles, p_year int, p_m int, p_period text, p_team text, p_product text, p_biz text, p_division text) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare ms int[]; v_label text; is_member boolean := public._is_sales(u.role); self uuid; vt text[]; ateams text[]; all12 int[] := array[1,2,3,4,5,6,7,8,9,10,11,12];
  monthly jsonb; split jsonb := '[]'::jsonb; teams jsonb := '[]'::jsonb; members jsonb := '[]'::jsonb; t text; bz text; leaders jsonb := '[]'::jsonb;
  bp numeric; ap numeric; bc numeric; ac numeric; has boolean; ip numeric; ic numeric; tb numeric; ta numeric; tbc numeric; tac numeric; tdiv text; tprod text; rec record;
begin
  case p_period
    when 'quarter' then ms := array(select generate_series((p_m - 1) / 3 * 3 + 1, (p_m - 1) / 3 * 3 + 3)); v_label := 'Q' || ((p_m - 1) / 3 + 1);
    when 'ytd' then ms := array(select generate_series(1, p_m)); v_label := 'YTD';
    when 'year' then ms := all12; v_label := 'FY';
    else ms := array[p_m]; v_label := 'M' || p_m;
  end case;
  self := case when is_member then u.id end;
  vt := array(select v.t from unnest(public._bgt_view_teams(u)) with ordinality v(t, o) left join public.teams tm on tm.name = v.t
              where (p_team = '' or v.t = p_team) and (p_division = '' or tm.division = p_division) order by v.o);
  ateams := case when self is null then vt end;

  monthly := (select jsonb_agg(jsonb_build_object('m', k,
      'budgetPrem', public._bgt_tgt(self, vt, p_year, p_product, p_biz, true, array[k]), 'actualPrem', public._bgt_sum_a(p_year, ateams, self, p_product, p_biz, true, array[k]),
      'budgetComm', public._bgt_tgt(self, vt, p_year, p_product, p_biz, false, array[k]), 'actualComm', public._bgt_sum_a(p_year, ateams, self, p_product, p_biz, false, array[k]),
      'hasData', public._bgt_has_a(p_year, ateams, self, p_product, p_biz, array[k])) order by k) from unnest(all12) k);

  if not is_member then
    -- NB/RW: เป้าไม่ใช้ตัวกรองประเภท (แยกตามประเภทอยู่แล้ว) ยอดจริงใช้ข้อมูลที่ผ่านตัวกรองแล้ว (เหมือนระบบเดิม)
    foreach bz in array public._bgt_biz() loop
      split := split || jsonb_build_array(jsonb_build_object('biz', bz,
        'budgetPrem', public._bgt_sum_l(vt, p_year, p_product, bz, true, ms),
        'actualPrem', case when p_biz = '' or p_biz = bz then public._bgt_sum_a(p_year, vt, null, p_product, bz, true, ms) else 0 end,
        'budgetComm', public._bgt_sum_l(vt, p_year, p_product, bz, false, ms),
        'actualComm', case when p_biz = '' or p_biz = bz then public._bgt_sum_a(p_year, vt, null, p_product, bz, false, ms) else 0 end));
    end loop;
    foreach t in array vt loop
      select division, product into tdiv, tprod from public.teams where name = t;
      bp := public._bgt_sum_l(array[t], p_year, p_product, p_biz, true, ms); ap := public._bgt_sum_a(p_year, array[t], null, p_product, p_biz, true, ms);
      bc := public._bgt_sum_l(array[t], p_year, p_product, p_biz, false, ms); ac := public._bgt_sum_a(p_year, array[t], null, p_product, p_biz, false, ms);
      has := public._bgt_has_a(p_year, array[t], null, p_product, p_biz, ms);
      teams := teams || jsonb_build_array(jsonb_build_object('team', t, 'division', tdiv, 'product', tprod,
        'manager', (select m.name from public.profiles m where m.role = 'M' and m.team = t and not m.pending and m.active order by m.created_at, m.username limit 1),
        'leaders', coalesce((select jsonb_agg(s.name order by s.role desc, s.name) from public.teams x join public.team_access a on a.team_id = x.id
                             join public.profiles s on s.id = a.user_id and s.role in ('VP', 'AVP') and s.active and not s.pending where x.name = t), '[]'::jsonb),
        'members', (select count(*) from public._bgt_members_in(t, p_year, ms) x where x.active),
        'budgetPrem', bp, 'actualPrem', ap, 'achPrem', public._ach(ap, bp), 'remainingPrem', greatest(bp - ap, 0),
        'budgetComm', bc, 'actualComm', ac, 'achComm', public._ach(ac, bc), 'status', public._bgt_status(public._ach(ap, bp), bp > 0, has),
        'hasData', has, 'lastUpdated', public._bgt_last_a(p_year, array[t], null, p_product, p_biz)));
    end loop;
  end if;

  -- รวมยอดตามผู้ดูแล (VP / AVP): แต่ละแถว = ผลรวมของทีมที่คนนั้นดูแล นับทีมละครั้ง
  -- ทีมหนึ่งมีผู้ดูแลได้หลายคน จึงไม่บวกแถวเข้าด้วยกัน ยอดรวมบริษัทใช้สรุปด้านบนซึ่งนับแต่ละทีมครั้งเดียว
  if public._sees_all(u) then
    select coalesce(jsonb_agg(jsonb_build_object('name', g.nm, 'role', g.rl, 'position', g.ps, 'teams', g.tl, 'budgetPrem', g.bp, 'actualPrem', g.ap, 'achPrem', public._ach(g.ap, g.bp),
             'budgetComm', g.bc, 'actualComm', g.ac, 'achComm', public._ach(g.ac, g.bc), 'hasData', g.has) order by g.nm is null, g.rl desc, g.nm), '[]'::jsonb)
      into leaders
    from (select k.nm, k.rl, k.ps, jsonb_agg(k.e->>'team' order by k.o) tl,
                 sum((k.e->>'budgetPrem')::numeric) bp, sum((k.e->>'actualPrem')::numeric) ap, sum((k.e->>'budgetComm')::numeric) bc, sum((k.e->>'actualComm')::numeric) ac,
                 bool_or((k.e->>'hasData')::boolean) has
          from (select l.uid, l.nm, l.rl, l.ps, x.e, x.o from jsonb_array_elements(teams) with ordinality x(e, o)
                  left join (select s.id uid, s.name nm, s.role rl, coalesce(s.pos_name, s.role) ps, tm.name tn from public.team_access a join public.teams tm on tm.id = a.team_id
                               join public.profiles s on s.id = a.user_id and s.role in ('VP', 'AVP') and s.active and not s.pending) l on l.tn = x.e->>'team') k
          group by k.uid, k.nm, k.rl, k.ps) g;
  end if;

  for rec in
    select u.id, u.username, u.name, u.team as t, 0::bigint as o where is_member
    union all
    select x.id, x.username, x.name, v.t, v.o from unnest(case when is_member then '{}'::text[] else vt end) with ordinality v(t, o)
      cross join lateral public._bgt_members_in(v.t, p_year, ms) x
    order by 5, 2
  loop
    ip := public._bgt_sum_i(rec.id, p_year, true, ms); ic := public._bgt_sum_i(rec.id, p_year, false, ms);
    ap := public._bgt_sum_a(p_year, array[rec.t], rec.id, p_product, p_biz, true, ms); ac := public._bgt_sum_a(p_year, array[rec.t], rec.id, p_product, p_biz, false, ms);
    has := public._bgt_has_a(p_year, array[rec.t], rec.id, p_product, p_biz, ms);
    -- ยอดของทีมนั้นทั้งทีม (ใช้คำนวณสัดส่วนที่สมาชิกทำได้เทียบกับเป้าทีม/ยอดทีม)
    tb := public._bgt_sum_l(array[rec.t], p_year, p_product, p_biz, true, ms); tbc := public._bgt_sum_l(array[rec.t], p_year, p_product, p_biz, false, ms);
    ta := public._bgt_sum_a(p_year, array[rec.t], null, p_product, p_biz, true, ms); tac := public._bgt_sum_a(p_year, array[rec.t], null, p_product, p_biz, false, ms);
    members := members || jsonb_build_array(jsonb_build_object('memberId', rec.username, 'name', rec.name, 'team', rec.t,
      'indTargetPrem', ip, 'indTargetComm', ic, 'actualPrem', ap, 'actualComm', ac, 'achPrem', public._ach(ap, ip), 'achComm', public._ach(ac, ic),
      'teamContribution', public._ach(ap, tb), 'salesContribution', public._ach(ap, ta),
      'teamContributionComm', public._ach(ac, tbc), 'salesContributionComm', public._ach(ac, tac),
      'remaining', case when ip > 0 then greatest(ip - ap, 0) end, 'status', public._bgt_status(public._ach(ap, ip), ip > 0, has),
      'hasData', has, 'hasTarget', ip > 0, 'lastUpdated', public._bgt_last_a(p_year, array[rec.t], rec.id, p_product, p_biz)));
  end loop;

  return jsonb_build_object('year', p_year, 'month', p_m, 'period', p_period, 'label', v_label,
    'scope', case when is_member then 'self' when public._sees_all(u) then 'company' when u.role in ('VP', 'AVP') then 'group' else 'team' end, 'months', to_jsonb(ms),
    'hasData', public._bgt_has_a(p_year, ateams, self, p_product, p_biz, ms),
    'prem', public._bgt_summ(self, vt, p_year, p_m, ms, p_product, p_biz, true), 'comm', public._bgt_summ(self, vt, p_year, p_m, ms, p_product, p_biz, false),
    'monthly', monthly, 'split', split, 'teams', teams, 'members', members,
    'topTeam', public._bgt_top(teams, 'team'), 'topMember', case when is_member then null else public._bgt_top(members, 'name') end,
    'lastUpdated', public._bgt_last_a(p_year, ateams, self, p_product, p_biz),
    'leaders', leaders,
    'exec', case when public._sees_all(u) then public._bgt_exec(p_year) end);
end $$;

create or replace function public.api_bgt_performance(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; y int := public._try_int(q->>'year'); m int := public._try_int(q->>'month'); v_period text := coalesce(q->>'period', '');
  v_team text; v_prod text; v_biz text; v_div text;
begin
  u := public._me();
  g := public._bgt_gate(u, '/api/bgt/performance', false); if g is not null then return g; end if;
  if not public._bgt_year_ok(y) or m is null or m < 1 or m > 12 then perform public._fail('PT400', 'ปี/เดือนไม่ถูกต้อง'); end if;
  if v_period <> all (array['month', 'quarter', 'ytd', 'year']) then v_period := 'month'; end if;
  v_team := nullif(coalesce(q->>'team', ''), 'All'); v_prod := nullif(coalesce(q->>'product', ''), 'All');
  v_biz := nullif(coalesce(q->>'biz', ''), 'All'); v_div := nullif(coalesce(q->>'division', ''), 'All');
  v_team := coalesce(v_team, ''); v_prod := coalesce(v_prod, ''); v_biz := coalesce(v_biz, ''); v_div := coalesce(v_div, '');
  if v_team <> '' and not exists (select 1 from public.teams where name = v_team) then perform public._fail('PT400', 'ทีมไม่ถูกต้อง'); end if;
  if v_team <> '' and not (v_team = any (public._bgt_view_teams(u))) then
    perform public._log(u.username, 'VIEW_PERF', v_team, 'DENIED');
    return public._deny(403, 'ไม่มีสิทธิ์ดูข้อมูลทีมนี้');
  end if;
  return public._bgt_perf(u, y, m, v_period, v_team, v_prod, v_biz, v_div);
end $$;

-- ---------- ตัวช่วยที่ระยะก่อนเตรียมไว้ (แทนที่ด้วยการนับจริง: เป้า / ยอดจริง / ประวัติสมาชิก) ----------
create or replace function public._team_refs(p_team text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'deals', (select count(*) from public.prospects where team = p_team),
    'openDeals', public._team_open_deals(p_team),
    'targets', (select count(*) from public.budget_targets where team = p_team),
    'actuals', (select count(*) from public.budget_actuals where team = p_team),
    'history', (select count(*) from public.member_history where team = p_team),
    'users', (select count(*) from public.profiles where team = p_team and not pending))
$$;
create or replace function public._team_ref_total(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select ((select count(*) from public.prospects where team = p_team) + (select count(*) from public.budget_targets where team = p_team)
        + (select count(*) from public.budget_actuals where team = p_team) + (select count(*) from public.member_history where team = p_team)
        + (select count(*) from public.profiles where team = p_team and not pending))::int
$$;
