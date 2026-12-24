-- Sales Force on Supabase -- 05: Prospect (ระยะที่ 2)
-- สเปก: reference/server.cs (CanSeeP, CanDeleteP, ValidateP, NormCo, DupFind, DupBlocks, FilteredP, Kpi, PView และ endpoint /api/prospects*)
-- รันซ้ำได้ (create ... if not exists / create or replace) ไม่ทับข้อมูลเดิม

-- ---------- ตัวช่วยข้อความ / ตัวเลข ----------
-- เทียบเท่า string.Trim() ของ .NET (ตัดช่องว่างทุกแบบรวมถึง tab/ขึ้นบรรทัด/NBSP)
create or replace function public._trim(s text) returns text language sql immutable parallel safe as $$
  select regexp_replace(coalesce(s, ''), '^[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+|[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+$', '', 'g')
$$;

-- เทียบเท่า DigitsOnly: เก็บเฉพาะตัวเลข 0-9
create or replace function public._digits(s text) returns text language sql immutable parallel safe as $$
  select regexp_replace(coalesce(s, ''), '[^0-9]', '', 'g')
$$;

-- เทียบเท่า NormCo: ตัวพิมพ์เล็ก -> ตัดคำนำหน้า/ท้ายชื่อบริษัท -> เหลือเฉพาะตัวอักษร ตัวเลข และสระ/วรรณยุกต์ (ตัดช่องว่างและเครื่องหมายทั้งหมด)
-- คำภาษาอังกฤษตัดเมื่อเป็นคำเต็ม (\b ของ .NET) ซึ่งเขียนด้วย lookbehind/lookahead และระบุช่วงอักขระเองเพื่อไม่ขึ้นกับ locale ของฐานข้อมูล
-- ถ้าแก้ฟังก์ชันนี้ ต้องรัน "update public.prospects set company = company;" เพื่อคำนวณคอลัมน์ co_norm / en_norm ใหม่
create or replace function public._norm_co(s text) returns text language sql immutable parallel safe as $$
  select regexp_replace(
    regexp_replace(lower(coalesce(s, '')),
      'บริษัท|บจก\.?|บมจ\.?|จำกัด|\(?มหาชน\)?|(?<![^\u0001-\u002F\u003A-\u0040\u005B-\u005E\u0060\u007B-\u00A9\u00AB-\u00B4\u00B6-\u00B9\u00BB-\u00BF\u00D7\u00F7\u0E3F\u0E4F\u0E5A\u0E5B\u2000-\u206F\u20A0-\u20CF\u2190-\u2BFF\u3000-\u303F\uFEFF\uFF00-\uFF0F\uFF1A-\uFF20\uFF3B-\uFF40\uFF5B-\uFF65])(co|ltd|company|limited|public|pcl|inc|corp|corporation)(?![^\u0001-\u002F\u003A-\u0040\u005B-\u005E\u0060\u007B-\u00A9\u00AB-\u00B4\u00B6-\u00B9\u00BB-\u00BF\u00D7\u00F7\u0E3F\u0E4F\u0E5A\u0E5B\u2000-\u206F\u20A0-\u20CF\u2190-\u2BFF\u3000-\u303F\uFEFF\uFF00-\uFF0F\uFF1A-\uFF20\uFF3B-\uFF40\uFF5B-\uFF65])\.?',
      '', 'g'),
    '[\u0001-\u002F\u003A-\u0040\u005B-\u0060\u007B-\u00A9\u00AB-\u00B4\u00B6-\u00B9\u00BB-\u00BF\u00D7\u00F7\u0E3F\u0E4F\u0E5A\u0E5B\u2000-\u206F\u20A0-\u20CF\u2190-\u2BFF\u3000-\u303F\uFEFF\uFF00-\uFF0F\uFF1A-\uFF20\uFF3B-\uFF40\uFF5B-\uFF65\U0001F000-\U0001FAFF]',
    '', 'g')
$$;

-- ปัดเศษแบบ Math.Round ของ .NET (ครึ่งหนึ่งปัดไปหาเลขคู่) แล้วตัดศูนย์ท้าย
create or replace function public._rnd(x numeric, d int default 2) returns numeric language sql immutable parallel safe as $$
  select trim_scale(case
    when x is null then 0
    when abs(x * power(10::numeric, d) - trunc(x * power(10::numeric, d))) = 0.5
      then (trunc(x * power(10::numeric, d)) + case when mod(trunc(x * power(10::numeric, d)), 2) = 0 then 0 else sign(x) end) / power(10::numeric, d)
    else round(x, d) end)
$$;

-- แปลงข้อความเป็นตัวเลข/จำนวนเต็ม (คืน null ถ้าแปลงไม่ได้ เหมือน TryParse)
create or replace function public._try_num(s text) returns numeric language plpgsql immutable as $$
begin
  if s is null or btrim(s) = '' then return null; end if;
  return btrim(s)::numeric;
exception when others then return null;
end $$;
create or replace function public._try_int(s text) returns int language plpgsql immutable as $$
begin
  if s is null or btrim(s) !~ '^[+-]?[0-9]+$' then return null; end if;
  return btrim(s)::int;
exception when others then return null;
end $$;

-- ---------- ค่าคงที่ของ Prospect (ตรงกับ server.cs) ----------
create or replace function public._p_months() returns text[] language sql immutable as $$ select array['1','2','3','4','5','6','7','8','9','10','11','12','TBA'] $$;
create or replace function public._p_products() returns text[] language sql stable security definer set search_path = public, pg_temp as $$ select public._m_names('p_product') $$;   -- รวมที่ปิดใช้ (ดีลเดิมยังใช้ได้)
create or replace function public._p_statuses() returns text[] language sql immutable as $$ select array['New Business','Renew Business'] $$;
create or replace function public._p_probs() returns numeric[] language sql immutable as $$ select array[0, 0.25, 0.5, 0.75, 1, -1]::numeric[] $$;   -- -1 = Non-active
create or replace function public._p_lose_reasons() returns text[] language sql immutable as $$ select array['ราคาแพงกว่า','เลือก Broker/เจ้าอื่น','ต่ออายุกับเจ้าเดิมโดยตรง','ลูกค้ายกเลิกโครงการ','เงื่อนไขความคุ้มครองไม่ตรง','อื่นๆ'] $$;
create or replace function public._p_pause_reasons() returns text[] language sql immutable as $$ select array['ลูกค้าเลื่อนการตัดสินใจ','รออนุมัติงบ','รอข้อมูลจากลูกค้า','รอผู้บริหารลูกค้า','อื่นๆ'] $$;
create or replace function public._stage(p numeric) returns text language sql immutable as $$
  select case p when 0 then 'Lose' when 0.25 then 'First Interview' when 0.5 then 'Quotation / Compare' when 0.75 then 'Revise / Negotiate' when 1 then 'Won' when -1 then 'Non-active' else '' end
$$;
create or replace function public._ptext(p numeric) returns text language sql immutable as $$
  select case when p < 0 then 'Non-active' else trim_scale(round(p * 100))::text || '%' end
$$;
create or replace function public._plabel(p numeric) returns text language sql immutable as $$
  select case when p < 0 then 'N/A' else trim_scale(round(p * 100))::text || '%' end
$$;
create or replace function public._effp(p numeric) returns numeric language sql immutable as $$ select greatest(p, 0) $$;   -- Non-active ไม่นำมาคิด FC
-- ดีลที่ต้องมีวันติดตาม/ทบทวน: 25/50/75 และ Non-active (Lose/Won ไม่ต้อง) = "ดีลที่ยังเปิดอยู่"
create or replace function public._tracked(p numeric) returns boolean language sql immutable as $$ select p <> 0 and p <> 1 $$;
create or replace function public._today() returns date language sql stable as $$ select (now() at time zone 'Asia/Bangkok')::date $$;
create or replace function public._fmt_ts(t timestamptz) returns text language sql stable as $$
  select to_char(t at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS')
$$;
-- updatedAt ใช้กันข้อมูลชนกัน (ส่งกลับมาเทียบตอนบันทึก) จึงละเอียดถึงไมโครวินาที
-- ข้อความที่คนอ่าน (ประวัติ audit log ข้อความเตือน) ใช้ DD/MM/YYYY ส่วน API ส่ง YYYY-MM-DD แล้วให้หน้าเว็บจัดรูปแบบ (ระยะที่ 11)
create or replace function public._dmy(d date) returns text language sql immutable as $$ select to_char(d, 'DD/MM/YYYY') $$;
create or replace function public._dmy_ts(t timestamptz) returns text language sql stable as $$ select to_char(t at time zone 'Asia/Bangkok', 'DD/MM/YYYY HH24:MI') $$;
create or replace function public._my(ym text) returns text language sql immutable as $$ select right(ym, 2) || '/' || left(ym, 4) $$;   -- 'YYYY-MM' -> 'MM/YYYY'
-- เหตุผลที่แสดงให้คนอ่าน: "อื่นๆ — รายละเอียด"
create or replace function public._reason_text(p_reason text, p_note text) returns text language sql immutable as $$
  select p_reason || case when coalesce(p_note, '') <> '' then ' — ' || p_note else '' end
$$;
create or replace function public._fmt_ver(t timestamptz) returns text language sql stable as $$
  select to_char(t at time zone 'Asia/Bangkok', 'YYYY-MM-DD HH24:MI:SS.US')
$$;
create or replace function public._n0(x numeric) returns text language sql immutable as $$
  select to_char(coalesce(x, 0), 'FM999,999,999,999,990')
$$;

-- ---------- ตาราง ----------
create table if not exists public.insurers (
  name  text primary key,
  ord   int not null default 0
);

alter table public.insurers add column if not exists active boolean not null default true;   -- ระยะที่ 9: ปิดใช้ = ไม่ให้เลือกในดีลใหม่ ดีลเดิมยังอยู่
-- ระยะที่ 11: วิธีเรียงบริษัทประกัน เก็บใน ui_config.insurer_sort: "alpha" = ตามตัวอักษร (A–Z แล้ว ก–ฮ) อัตโนมัติ / "manual" = Admin จัดเอง (ค่าเริ่มต้น)
-- เรียงแล้วเขียนลง ord ทุกหน้าที่อ่าน ord (ฟอร์ม Prospect, หน้านำเข้า) จึงได้ลำดับเดียวกัน เรียกทุกครั้งหลังเพิ่มบริษัท
create or replace function public._ins_mode() returns text language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select value #>> '{}' from public.ui_config where key = 'insurer_sort'), 'manual')
$$;
create or replace function public._ins_resort() returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if public._ins_mode() <> 'alpha' then return; end if;
  update public.insurers i set ord = s.n
    from (select name, row_number() over (order by name collate "und-x-icu", name collate "C") n from public.insurers) s
    where s.name = i.name and i.ord <> s.n;
end $$;

create sequence if not exists public.prospect_seq;

create table if not exists public.prospects (
  id            text primary key,
  seq           bigint not null unique,
  team          text not null references public.teams(name) on update cascade on delete restrict,
  month         text not null default '' check (month = '' or month = any (array['1','2','3','4','5','6','7','8','9','10','11','12','TBA'])),
  company       text not null,
  company_en    text not null default '',
  address_th    text not null default '',
  address_en    text not null default '',
  business_type text not null default '',
  contact_th    text not null default '',
  contact_en    text not null default '',
  tel           text not null default '',
  mobile        text not null default '',
  tax_id        text not null default '',
  products      text not null,
  status        text not null check (status = any (array['New Business','Renew Business'])),
  sales         text not null,
  owner_id      uuid references public.profiles(id) on delete restrict,
  eff_date      date,
  members       int not null default 0 check (members between 0 and 1000000),
  est_premium   numeric not null default 0 check (est_premium between 0 and 1000000000),
  comm_pct      numeric not null default 0 check (comm_pct between 0 and 1),
  insurer_quot  text[] not null default '{}',
  probability   numeric not null check (probability = any (array[0, 0.25, 0.5, 0.75, 1, -1]::numeric[])),
  remark        text not null default '',
  insurer       text,
  updated_by    text,
  updated_at    timestamptz,
  next_action   text not null default '',
  next_date     date,
  reason        text,
  batch         int,
  created_at    timestamptz not null default now(),
  co_norm       text generated always as (public._norm_co(company)) stored,
  en_norm       text generated always as (public._norm_co(company_en)) stored,
  tax_digits    text generated always as (public._digits(tax_id)) stored
);
create index if not exists prospects_team_idx on public.prospects (team);
create index if not exists prospects_owner_idx on public.prospects (owner_id);
create index if not exists prospects_co_norm_idx on public.prospects (co_norm);
create index if not exists prospects_en_norm_idx on public.prospects (en_norm);
create index if not exists prospects_tax_idx on public.prospects (tax_digits);

-- ประวัติการเปลี่ยนแปลงของแต่ละดีล (หน้าจอแสดง 10 รายการล่าสุด)
create table if not exists public.prospect_history (
  id           bigserial primary key,
  prospect_id  text not null references public.prospects(id) on update cascade on delete cascade,
  at           timestamptz not null default now(),
  usr          text not null,
  text         text not null
);
create index if not exists prospect_history_p_idx on public.prospect_history (prospect_id, id desc);

-- ระยะที่ 7: ลบดีลแบบกู้คืนได้ (soft delete) -- ดีลที่ลบถูกย้ายมาเก็บที่นี่พร้อมประวัติ Admin กู้คืนได้
-- เก็บแยกตาราง (ไม่ใช่คอลัมน์ deleted_at) เพื่อให้ทุกหน้าจอ/รายงาน/การนำเข้าที่อ่าน prospects ไม่เห็นดีลที่ลบโดยอัตโนมัติ
alter table public.prospects drop constraint if exists prospects_products_check;   -- ระยะที่ 9: ค่าที่เลือกได้อยู่ใน master_items
create table if not exists public.prospects_trash (
  id          text primary key,
  team        text not null,
  company     text not null,
  deleted_at  timestamptz not null default now(),
  deleted_by  text not null,
  row         jsonb not null,
  history     jsonb not null default '[]'::jsonb
);
alter table public.prospects add column if not exists reason_note text not null default '';   -- ระยะที่ 11: รายละเอียดเมื่อเลือกเหตุผล "อื่นๆ"
alter table public.prospects add column if not exists booking_date date;   -- ระยะที่ 13: วันที่ Booking (บังคับใส่เมื่อ Won)
-- ระยะที่ 14: ต่ออายุ / ไม่ต่ออายุ
alter table public.prospects add column if not exists renewed_from text;                  -- รหัสเคสปีก่อนหน้า (null = ไม่ได้มาจากการต่ออายุ)
alter table public.prospects add column if not exists lost_to text not null default '';   -- Lose: Broker ที่ลูกค้าย้ายไป
alter table public.prospects add column if not exists winback_date date;                  -- Lose: วันตามกลับ (ขึ้นใน "งานวันนี้")
create index if not exists prospects_renewed_from_idx on public.prospects (renewed_from) where renewed_from is not null;
alter table public.prospects_trash add column if not exists remarks jsonb not null default '[]'::jsonb;   -- ระยะที่ 8: Remark ย้อนหลังของดีลที่ลบ
create index if not exists prospects_trash_at_idx on public.prospects_trash (deleted_at desc);
alter table public.prospects_trash enable row level security;
revoke all on public.prospects_trash from anon, authenticated;
-- เปลี่ยนชื่อทีม -> ปรับชื่อทีมของดีลที่ลบด้วย (กู้คืนแล้วยังอยู่ทีมเดิม)
create or replace function public._trash_team_rename() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  update public.prospects_trash set team = new.name, row = jsonb_set(row, '{team}', to_jsonb(new.name)) where team = old.name;
  return null;
end $$;
drop trigger if exists teams_trash_rename on public.teams;
create trigger teams_trash_rename after update of name on public.teams for each row when (old.name is distinct from new.name) execute function public._trash_team_rename();

-- ระยะที่ 8: Remark ย้อนหลังตามวันที่ -- ทุกครั้งที่ข้อความ Remark เปลี่ยน (หน้าจอหรือนำเข้า) เก็บไว้ 1 แถว; prospects.remark = ข้อความล่าสุด
create table if not exists public.prospect_remarks (
  id           bigserial primary key,
  prospect_id  text not null references public.prospects(id) on update cascade on delete cascade,
  at           timestamptz not null default now(),
  usr          text not null,
  text         text not null          -- '' = ลบข้อความ Remark ออก
);
create index if not exists prospect_remarks_p_idx on public.prospect_remarks (prospect_id, id desc);
alter table public.prospect_remarks enable row level security;
revoke all on public.prospect_remarks from anon, authenticated;
revoke all on sequence public.prospect_remarks_id_seq from anon, authenticated;
-- sf.no_remark = 1: ไม่บันทึก (ใช้ตอนกู้คืนดีลและย้อนการนำเข้า ซึ่งคืนค่าเดิม ไม่ใช่การเขียน Remark ใหม่)
create or replace function public._remark_trg() returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if coalesce(current_setting('sf.no_remark', true), '') = '1' then return null; end if;
  if (tg_op = 'INSERT' and new.remark <> '') or (tg_op = 'UPDATE' and new.remark is distinct from old.remark) then
    insert into public.prospect_remarks(prospect_id, at, usr, text) values (new.id, coalesce(new.updated_at, now()), coalesce(new.updated_by, 'ระบบ'), new.remark);
  end if;
  return null;
end $$;
drop trigger if exists prospects_remark_log on public.prospects;
create trigger prospects_remark_log after insert or update of remark on public.prospects for each row execute function public._remark_trg();
-- Remark ที่บันทึกไว้ก่อนมีตารางนี้: เริ่มประวัติด้วยข้อความปัจจุบัน (วันที่แก้ไขล่าสุด)
insert into public.prospect_remarks(prospect_id, at, usr, text)
  select p.id, coalesce(p.updated_at, p.created_at), coalesce(p.updated_by, 'ระบบ'), p.remark from public.prospects p
  where p.remark <> '' and not exists (select 1 from public.prospect_remarks r where r.prospect_id = p.id);

alter table public.insurers         enable row level security;
alter table public.prospects        enable row level security;
alter table public.prospect_history enable row level security;
revoke all on public.insurers, public.prospects, public.prospect_history from anon, authenticated;
revoke all on sequence public.prospect_seq, public.prospect_history_id_seq from anon, authenticated;

-- ---------- สิทธิ์ ----------
-- CanSeeP: Admin ทุกดีล / VP, AVP ดีลของทีมที่ Admin ให้สิทธิ์ / M ดีลของทีมตัวเอง / AM, Sale Rep. เฉพาะดีลที่ตัวเองเป็นเจ้าของ
create or replace function public._can_see(u public.profiles, p_team text, p_owner uuid) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select case when u.role = 'Admin' then true
              when u.role in ('VP', 'AVP') then exists (select 1 from public.teams t join public.team_access a on a.team_id = t.id where a.user_id = u.id and t.name = p_team)
              when u.role = 'M' then p_team is not distinct from u.team and u.team is not null
              else p_owner is not null and p_owner = u.id end
$$;
-- ทีมที่ผู้ใช้เลือกบันทึกดีลได้ (ต้องอยู่ในความรับผิดชอบ)
create or replace function public._p_team_ok(u public.profiles, p_team text) returns boolean language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(p_team, '') <> '' and p_team = any (public._scope_teams(u))
$$;
-- ภาพข้อมูลดีลสำหรับ audit log (ก่อน/หลังแก้ไข)
create or replace function public._psnap(p public.prospects) returns jsonb language sql stable as $$
  select to_jsonb(p) - 'co_norm' - 'en_norm' - 'tax_digits'
$$;
-- CanDeleteP: ต้องไม่ใช่ AM / Sale Rep. และเห็นดีลนั้น
create or replace function public._can_delete(u public.profiles, p_team text, p_owner uuid) returns boolean language sql stable as $$
  select not public._is_sales(u.role) and public._can_see(u, p_team, p_owner)
$$;
-- OwnerFor: ผู้รับผิดชอบดีลต้องเป็น M / AM / Sale Rep. ของทีมนั้น อนุมัติแล้ว เปิดใช้งาน และชื่อที่แสดงตรงกัน
create or replace function public._owner_for(p_team text, p_sales text) returns public.profiles language sql stable security definer set search_path = public, pg_temp as $$
  select * from public.profiles x where x.team = p_team and public._team_role(x.role) and not x.pending and x.active and x.name = p_sales
  order by x.username limit 1
$$;

-- ---------- ตัวช่วยที่ระยะที่ 1 เตรียมไว้ (แทนที่ด้วยการนับจริง) ----------
create or replace function public._open_deals(p_username text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select count(*)::int from public.prospects p join public.profiles x on x.id = p.owner_id
  where x.username = p_username and public._tracked(p.probability)
$$;
create or replace function public._team_open_deals(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select count(*)::int from public.prospects p where p.team = p_team and public._tracked(p.probability)
$$;
create or replace function public._team_refs(p_team text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'deals', (select count(*) from public.prospects where team = p_team),
    'openDeals', public._team_open_deals(p_team),
    'targets', 0, 'actuals', 0, 'history', 0,   -- ระยะที่ 3-4 จะแทนที่ (เป้า / ยอดจริง / ประวัติสมาชิก)
    'users', (select count(*) from public.profiles where team = p_team and not pending))
$$;
create or replace function public._team_ref_total(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select ((select count(*) from public.prospects where team = p_team) + (select count(*) from public.profiles where team = p_team and not pending))::int
$$;

-- ---------- มุมมองข้อมูล (PView) ----------
create or replace function public._pview(p public.prospects, u public.profiles) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'id', p.id, 'team', p.team, 'month', p.month, 'company', p.company, 'companyEn', p.company_en, 'addressTh', p.address_th, 'addressEn', p.address_en,
    'businessType', p.business_type, 'contactTh', p.contact_th, 'contactEn', p.contact_en, 'tel', p.tel, 'mobile', p.mobile, 'taxId', p.tax_id,
    'products', p.products, 'status', p.status, 'sales', p.sales, 'effDate', coalesce(to_char(p.eff_date, 'YYYY-MM-DD'), ''), 'members', p.members,
    'estPremium', trim_scale(p.est_premium), 'commPct', trim_scale(p.comm_pct), 'estComm', public._rnd(p.est_premium * p.comm_pct),
    'insurerQuot', to_jsonb(p.insurer_quot), 'probability', p.probability, 'stage', public._stage(p.probability), 'remark', p.remark,
    'fcPrem', public._rnd(p.est_premium * public._effp(p.probability)),
    'fcComm', public._rnd(public._rnd(p.est_premium * p.comm_pct) * public._effp(p.probability)),
    'insurer', p.insurer, 'updatedBy', p.updated_by, 'updatedAt', public._fmt_ver(p.updated_at),
    'nextAction', p.next_action, 'nextDate', coalesce(to_char(p.next_date, 'YYYY-MM-DD'), ''), 'reason', p.reason, 'reasonNote', p.reason_note,
    'bookingDate', coalesce(to_char(p.booking_date, 'YYYY-MM-DD'), ''),
    'lostTo', p.lost_to, 'winbackDate', coalesce(to_char(p.winback_date, 'YYYY-MM-DD'), ''), 'renewedFrom', coalesce(p.renewed_from, ''),
    'renewedTo', coalesce((select n.id from public.prospects n where n.renewed_from = p.id order by n.seq limit 1), ''),
    'history', coalesce((select jsonb_agg(jsonb_build_object('time', public._fmt_ts(h.at), 'user', h.usr, 'text', h.text) order by h.id desc)
                         from (select * from public.prospect_history h where h.prospect_id = p.id order by h.id desc limit 10) h), '[]'::jsonb),
    'tracked', public._tracked(p.probability),
    'canEdit', public._can_see(u, p.team, p.owner_id), 'canDelete', public._can_delete(u, p.team, p.owner_id))
$$;

-- Kpi: จำนวนดีล, EST, FC Premium = EST x %Probability (Non-active = 0), FC Comm., จำนวน Non-active
create or replace function public._kpi(p_rows public.prospects[]) returns jsonb language sql stable as $$
  select jsonb_build_object('deals', count(*), 'estPremium', trim_scale(coalesce(sum(p.est_premium), 0)),
    'fcPremium', public._rnd(sum(p.est_premium * public._effp(p.probability))),
    'fcComm', public._rnd(sum(p.est_premium * p.comm_pct * public._effp(p.probability))),
    'nonActive', count(*) filter (where p.probability < 0))
  from unnest(coalesce(p_rows, '{}')) p
$$;

-- FilteredP: ดีลที่ผู้ใช้เห็นได้ + ตัวกรองจากหน้าจอ (q = query string เป็น jsonb)
create or replace function public._p_filtered(u public.profiles, q jsonb, ignore_month boolean default false, ignore_due boolean default false)
returns setof public.prospects language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_team text := coalesce(q->>'team', ''); v_month text := coalesce(q->>'month', ''); v_prob text := coalesce(q->>'prob', '');
  v_status text := coalesce(q->>'status', ''); v_prod text := coalesce(q->>'products', ''); v_sales text := coalesce(q->>'sales', '');
  v_text text := lower(public._trim(q->>'q')); v_due text := coalesce(q->>'due', ''); pv numeric; t date := public._today();
  v_ey int := public._try_int(q->>'effYear'); v_em int := public._try_int(q->>'effMonth');   -- เดือน/ปีของ Eff. Date (ส่งต่อมาจากหน้าภาพรวม)
begin
  pv := case when v_prob in ('', 'All') then null else public._try_num(v_prob) end;
  return query
    select p.* from public.prospects p
    where public._can_see(u, p.team, p.owner_id)
      and (ignore_due or v_due in ('', 'All') or case v_due
            when 'overdue' then public._tracked(p.probability) and p.next_date is not null and p.next_date < t
            when 'today'   then public._tracked(p.probability) and p.next_date = t
            when 'week'    then public._tracked(p.probability) and p.next_date > t and p.next_date <= t + 7
            when 'nodate'  then public._tracked(p.probability) and p.probability > 0 and p.next_date is null
            else true end)
      and (v_team in ('', 'All') or p.team = v_team)
      and (v_ey is null or extract(year from p.eff_date) = v_ey) and (v_em is null or extract(month from p.eff_date) = v_em)
      and (ignore_month or v_month in ('', 'All') or (case when v_month = '(blank)' then p.month = '' else p.month = v_month end))
      and (pv is null or abs(p.probability - pv) < 1e-9)
      and (v_status in ('', 'All') or p.status = v_status)
      and (v_prod in ('', 'All') or p.products = v_prod)
      and (v_sales in ('', 'All') or p.sales = v_sales)
      and (v_text = '' or strpos(lower(p.company), v_text) > 0 or strpos(lower(p.company_en), v_text) > 0 or strpos(lower(p.contact_th), v_text) > 0
           or strpos(lower(p.contact_en), v_text) > 0 or strpos(lower(p.tax_id), v_text) > 0 or strpos(lower(p.remark), v_text) > 0)
    order by p.seq;
end $$;

-- ---------- ตรวจข้อมูลที่ส่งมา (ValidateP) ----------
create or replace function public._jstr(b jsonb, k text) returns text language sql immutable as $$
  select case when b is null or not (b ? k) or jsonb_typeof(b->k) = 'null' then null else b->>k end
$$;
-- ตัวเลขจาก JSON (รับทั้งตัวเลขและข้อความตัวเลข เหมือน JsonSerializerDefaults.Web) ไม่ส่งมา = 0
create or replace function public._jnum(b jsonb, k text) returns numeric language plpgsql immutable as $$
declare v numeric;
begin
  if b is null or not (b ? k) or jsonb_typeof(b->k) = 'null' then return 0; end if;
  if jsonb_typeof(b->k) not in ('number', 'string') then perform public._fail('PT400', 'ข้อมูลตัวเลขไม่ถูกต้อง: ' || k); end if;
  v := public._try_num(b->>k);
  if v is null or v = 'NaN'::numeric then perform public._fail('PT400', 'ข้อมูลตัวเลขไม่ถูกต้อง: ' || k); end if;
  return v;
end $$;
create or replace function public._jdate(s text, msg text) returns date language plpgsql immutable as $$
begin
  if s is null or s = '' then return null; end if;
  if s !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then perform public._fail('PT400', msg); end if;
  return s::date;
exception when sqlstate 'PT400' then raise;
when others then perform public._fail('PT400', msg); return null;
end $$;

-- คืนแถว prospects ที่ผ่านการตรวจแล้ว (ยังไม่มี id/ทีม/เจ้าของ) หรือ raise PT400 พร้อมข้อความเดียวกับระบบเดิม ตามลำดับเดียวกัน
create or replace function public._p_parse(b jsonb) returns public.prospects language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  r public.prospects; ins text[]; v_company text := public._jstr(b, 'company'); v_month text := public._jstr(b, 'month');
  v_prob numeric; v_est numeric; v_comm numeric; v_mem numeric; v_quot text[]; v_ins text := public._jstr(b, 'insurer'); v_reason text := public._jstr(b, 'reason'); v_note text := public._trim(public._jstr(b, 'reasonNote'));
  v_tel text := coalesce(public._jstr(b, 'tel'), ''); v_mob text := coalesce(public._jstr(b, 'mobile'), ''); v_eff date; v_next date; v_book date;
  tel_re text := '^[0-9+().,#xต่อ\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000-]*$';
begin
  select coalesce(array_agg(name order by ord, name), '{}') into ins from public.insurers;
  v_prob := public._jnum(b, 'probability'); v_est := public._jnum(b, 'estPremium'); v_comm := public._jnum(b, 'commPct'); v_mem := public._jnum(b, 'members');
  if jsonb_typeof(b->'insurerQuot') = 'array' then
    select coalesce(array_agg(x order by o), '{}') into v_quot from (select x, min(o) o from jsonb_array_elements_text(b->'insurerQuot') with ordinality e(x, o) group by x) d;
  elsif b ? 'insurerQuot' and jsonb_typeof(b->'insurerQuot') <> 'null' then perform public._fail('PT400', 'Insurer-Quotations ไม่ถูกต้อง');
  else v_quot := '{}'; end if;

  if public._trim(v_company) = '' or char_length(v_company) > 200 then perform public._fail('PT400', 'กรุณากรอกชื่อบริษัท (ไม่เกิน 200 ตัวอักษร)'); end if;
  if public._jstr(b, 'products') is null or public._jstr(b, 'products') <> all (public._p_products()) then perform public._fail('PT400', 'Products ไม่ถูกต้อง'); end if;
  if public._jstr(b, 'status') is null or public._jstr(b, 'status') <> all (public._p_statuses()) then perform public._fail('PT400', 'Status ไม่ถูกต้อง'); end if;
  if not (coalesce(v_month, '') = '' or v_month = any (public._p_months())) then perform public._fail('PT400', 'Month ไม่ถูกต้อง'); end if;
  select v into r.probability from unnest(public._p_probs()) v where abs(v - v_prob) < 1e-9;
  if r.probability is null then perform public._fail('PT400', '% Probability ต้องเป็น 0/25/50/75/100 หรือ Non-active'); end if;
  if v_est < 0 or v_est > 1000000000 then perform public._fail('PT400', 'EST Premium ไม่ถูกต้อง'); end if;
  if v_comm < 0 or v_comm > 1 then perform public._fail('PT400', 'Comm. % ต้องอยู่ระหว่าง 0-100'); end if;
  if v_mem < 0 or v_mem > 1000000 or v_mem <> trunc(v_mem) then perform public._fail('PT400', 'Member ไม่ถูกต้อง'); end if;
  v_eff := public._jdate(public._jstr(b, 'effDate'), 'Eff. Date ไม่ถูกต้อง');
  if exists (select 1 from unnest(v_quot) x where x <> all (ins)) then perform public._fail('PT400', 'Insurer-Quotations มีค่าที่ไม่อยู่ในรายการ'); end if;
  if coalesce(v_ins, '') <> '' and v_ins <> all (ins) then perform public._fail('PT400', 'Insurer ไม่อยู่ในรายการ'); end if;
  if r.probability = 1 and coalesce(v_ins, '') = '' then perform public._fail('PT400', 'เมื่อเลือก 100% (Won) ต้องเลือก Insurer ที่ปิดการขาย'); end if;
  if r.probability = 1 then   -- ระยะที่ 13
    v_book := public._jdate(public._jstr(b, 'bookingDate'), 'Bookingdate ไม่ถูกต้อง');
    if v_book is null then perform public._fail('PT400', 'เมื่อเลือก 100% (Won) ต้องใส่ Bookingdate'); end if;
  end if;
  if char_length(coalesce(public._jstr(b, 'remark'), '')) > 1000 then perform public._fail('PT400', 'Remark ยาวเกินไป'); end if;
  if char_length(coalesce(public._jstr(b, 'companyEn'), '')) > 200 then perform public._fail('PT400', 'Company (Eng) ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  if char_length(coalesce(public._jstr(b, 'addressTh'), '')) > 500 or char_length(coalesce(public._jstr(b, 'addressEn'), '')) > 500 then perform public._fail('PT400', 'ที่อยู่ยาวเกินไป (ไม่เกิน 500 ตัวอักษร)'); end if;
  if char_length(coalesce(public._jstr(b, 'businessType'), '')) > 200 then perform public._fail('PT400', 'Business Type ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  if char_length(coalesce(public._jstr(b, 'contactTh'), '')) > 200 or char_length(coalesce(public._jstr(b, 'contactEn'), '')) > 200 then perform public._fail('PT400', 'Contact Person ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  if char_length(v_tel) > 50 or char_length(v_mob) > 50 then perform public._fail('PT400', 'เบอร์โทรยาวเกินไป (ไม่เกิน 50 ตัวอักษร)'); end if;
  if v_tel !~ tel_re or v_mob !~ tel_re then perform public._fail('PT400', 'เบอร์โทรใช้ได้เฉพาะตัวเลขและ + - ( ) . , # เว้นวรรค'); end if;
  if public._trim(public._jstr(b, 'taxId')) !~ '^[0-9 -]{0,20}$' then perform public._fail('PT400', 'Tax ID ใช้ได้เฉพาะตัวเลข (ตัวเลขล้วน 13 หลักสำหรับนิติบุคคลไทย)'); end if;
  if char_length(coalesce(public._jstr(b, 'nextAction'), '')) > 200 then perform public._fail('PT400', 'งานที่ต้องทำต่อยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  v_next := public._jdate(public._jstr(b, 'nextDate'), 'วันติดตามครั้งถัดไปไม่ถูกต้อง');
  if r.probability = 0 and coalesce(v_reason, '') <> all (public._p_lose_reasons()) then perform public._fail('PT400', 'เมื่อเลือก 0% (Lose) กรุณาเลือกเหตุผล'); end if;
  if r.probability < 0 and coalesce(v_reason, '') <> all (public._p_pause_reasons()) then perform public._fail('PT400', 'เมื่อเลือก Non-active กรุณาเลือกเหตุผลที่พักไว้'); end if;
  if r.probability <= 0 and v_reason = 'อื่นๆ' then   -- ระยะที่ 11: "อื่นๆ" ต้องบอกว่าคืออะไร
    if v_note = '' then perform public._fail('PT400', 'เลือกเหตุผล "อื่นๆ" ต้องระบุเหตุผลด้วยว่าคืออะไร'); end if;
    if char_length(v_note) > 200 then perform public._fail('PT400', 'เหตุผลยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
  end if;

  r.month := coalesce(v_month, ''); r.company := public._trim(v_company); r.products := b->>'products'; r.status := b->>'status';
  r.booking_date := v_book;   -- ไม่ใช่ Won = ว่าง
  r.lost_to := '';            -- ไม่ใช่ Lose = ว่าง (ระยะที่ 14)
  if r.probability = 0 then
    r.lost_to := public._trim(public._jstr(b, 'lostTo'));
    if char_length(r.lost_to) > 200 then perform public._fail('PT400', 'ชื่อ Broker ยาวเกินไป (ไม่เกิน 200 ตัวอักษร)'); end if;
    r.winback_date := public._jdate(public._jstr(b, 'winbackDate'), 'วันตามกลับไม่ถูกต้อง');
  end if;
  r.eff_date := v_eff; r.members := v_mem::int; r.est_premium := v_est; r.comm_pct := v_comm; r.insurer_quot := v_quot;
  r.remark := public._trim(public._jstr(b, 'remark')); r.insurer := nullif(v_ins, '');
  r.next_action := case when public._tracked(r.probability) then public._trim(public._jstr(b, 'nextAction')) else '' end;
  r.next_date := case when public._tracked(r.probability) then v_next else null end;
  r.reason := case when r.probability <= 0 then v_reason else null end;
  r.reason_note := case when r.reason = 'อื่นๆ' then v_note else '' end;
  r.company_en := public._trim(public._jstr(b, 'companyEn')); r.address_th := public._trim(public._jstr(b, 'addressTh')); r.address_en := public._trim(public._jstr(b, 'addressEn'));
  r.business_type := public._trim(public._jstr(b, 'businessType')); r.contact_th := public._trim(public._jstr(b, 'contactTh')); r.contact_en := public._trim(public._jstr(b, 'contactEn'));
  r.tel := public._trim(v_tel); r.mobile := public._trim(v_mob); r.tax_id := public._trim(public._jstr(b, 'taxId'));
  return r;
end $$;

-- ---------- บริษัทซ้ำ (DupFind / DupBlocks / DupView) ----------
-- ซ้ำเมื่อ: ชื่อไทยหรือชื่ออังกฤษที่กรอก (หลังทำ NormCo และยาว >= 3) ตรงกับชื่อไทยหรือชื่ออังกฤษของรายการเดิม หรือ Tax ID (ตัวเลข >= 10 หลัก) ตรงกัน
create or replace function public._dup_find(p_co text, p_en text, p_tax text, p_exclude text)
returns table (id text, seq bigint, team text, sales text, probability numeric, company text, company_en text, owner_id uuid, match_by text[])
language sql stable security definer set search_path = public, pg_temp as $$
  with k as (select public._norm_co(p_co) c1, public._norm_co(p_en) c2, case when length(public._digits(p_tax)) >= 10 then public._digits(p_tax) else '' end tx)
  select p.id, p.seq, p.team, p.sales, p.probability, p.company, p.company_en, p.owner_id,
    array_remove(array[
      case when char_length(k.c1) >= 3 and (k.c1 = p.co_norm or k.c1 = p.en_norm) then 'ชื่อไทยตรงกัน' end,
      case when char_length(k.c2) >= 3 and (k.c2 = p.co_norm or k.c2 = p.en_norm) then 'ชื่ออังกฤษตรงกัน' end,
      case when k.tx <> '' and p.tax_digits = k.tx then 'Tax ID' end], null)
  from public.prospects p, k
  where p.id is distinct from p_exclude
    and ((char_length(k.c1) >= 3 and (k.c1 = p.co_norm or k.c1 = p.en_norm))
      or (char_length(k.c2) >= 3 and (k.c2 = p.co_norm or k.c2 = p.en_norm))
      or (k.tx <> '' and p.tax_digits = k.tx))
  order by p.seq
$$;

-- สรุปผลตรวจซ้ำสำหรับผู้ใช้ u ที่จะบันทึกในทีม p_team
-- กฎบล็อก: บริษัทเดียวกันอยู่กับ "ทีมอื่น" และดีลนั้นยังไม่ Lose (0%) -> บันทึกไม่ได้ / ทีมเดียวกันหรือดีลที่ Lose แล้ว = เตือนและให้ยืนยัน
-- ทีมอื่นเห็นได้เฉพาะ ทีม ผู้ดูแล สถานะ ชื่อบริษัท (ไม่เปิดเผยเบี้ย/Remark/ผู้ติดต่อ และไม่บอกรหัสดีลที่ตัวเองไม่มีสิทธิ์เห็น)
create or replace function public._dup_check(u public.profiles, p_co text, p_en text, p_tax text, p_exclude text, p_team text)
returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  with h as (select d.*, row_number() over (order by d.seq) rn, (d.team <> coalesce(p_team, '') and d.probability <> 0) blk from public._dup_find(p_co, p_en, p_tax, p_exclude) d)
  select jsonb_build_object(
    'count', (select count(*) from h),
    'block', coalesce((select bool_or(blk) from h), false),
    'matches', coalesce((select jsonb_agg(jsonb_build_object(
        'id', case when public._can_see(u, h.team, h.owner_id) then h.id end, 'team', h.team, 'sales', h.sales, 'stage', public._stage(h.probability),
        'company', h.company, 'companyEn', h.company_en, 'matchBy', to_jsonb(h.match_by), 'mine', public._can_see(u, h.team, h.owner_id), 'block', h.blk) order by h.rn)
      from h where h.rn <= 8), '[]'::jsonb),
    'ids', coalesce((select string_agg(h.id || '@' || h.team, '; ' order by h.rn) from h where h.rn <= 5), ''),
    'ack', coalesce((select string_agg(h.id || '@' || h.team, ',' order by h.rn) from h where h.rn <= 5), ''),
    'hist', 'บันทึกต่อโดยรับทราบว่าบริษัทซ้ำกับรายการที่มีอยู่: ' || coalesce((select string_agg(h.team || ' (' || h.sales || ')', '; ' order by h.rn) from h where h.rn <= 5), ''))
$$;

-- ตัวเลือกที่ปิดใช้แล้ว (Products / บริษัทประกัน): ดีลเดิมที่ใช้อยู่บันทึกต่อได้ แต่เลือกใหม่ไม่ได้ (ระยะที่ 9)
create or replace function public._p_active_check(r public.prospects, old public.prospects) returns void language plpgsql stable security definer set search_path = public, pg_temp as $$
declare x text;
begin
  if not public._m_ok('p_product', r.products, old.products) then perform public._fail('PT400', 'Products "' || r.products || '" ปิดใช้งานแล้ว — เลือกรายการอื่น'); end if;
  select i.name into x from public.insurers i
    where not i.active and (i.name = r.insurer or i.name = any (r.insurer_quot))
      and i.name is distinct from old.insurer and i.name <> all (coalesce(old.insurer_quot, '{}')) order by i.ord, i.name limit 1;
  if found then perform public._fail('PT400', 'บริษัทประกัน "' || x || '" ปิดใช้งานแล้ว — เลือกบริษัทอื่น'); end if;
end $$;

-- ล็อกการเขียน prospects ทั้งตาราง (กันสองทีมบันทึกบริษัทเดียวกันพร้อมกันจนหลุดกฎบล็อกซ้ำ) -- ปลดเองเมื่อจบธุรกรรม
create or replace function public._p_lock() returns void language sql as $$ select pg_advisory_xact_lock(7261002) $$;

-- ================= API =================
create or replace function public.api_prospects_meta() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object(
    'teams', case when public._teamless(u.role)
      then coalesce((select jsonb_agg(t.name order by t.ord, t.name) from public.teams t
                     where t.active and t.name = any (public._scope_teams(u))
                       and (t.name <> 'AE' or exists (select 1 from public.prospects p where p.team = t.name))), '[]'::jsonb)   -- ทีม AE ไม่ขาย Prospect (GroupOf ในระบบเดิม)
      else jsonb_build_array(u.team) end,
    'months', to_jsonb(public._p_months()), 'products', to_jsonb(public._m_names('p_product', true)), 'productsAll', to_jsonb(public._p_products()), 'statuses', to_jsonb(public._p_statuses()),
    'insurers', coalesce((select jsonb_agg(name order by ord, name) from public.insurers where active), '[]'::jsonb),
    'insurersAll', coalesce((select jsonb_agg(name order by ord, name) from public.insurers), '[]'::jsonb),
    'probabilities', (select jsonb_agg(jsonb_build_object('value', v, 'label', public._plabel(v), 'stage', public._stage(v)) order by o) from unnest(public._p_probs()) with ordinality a(v, o)),
    'loseReasons', to_jsonb(public._p_lose_reasons()), 'pauseReasons', to_jsonb(public._p_pause_reasons()),
    'sales', coalesce((select jsonb_agg(jsonb_build_object('name', x.name, 'team', x.team) order by x.name)
                       from public.profiles x where public._team_role(x.role) and x.team is not null and not x.pending and x.active
                         and ((public._teamless(u.role) and x.team = any (public._scope_teams(u))) or (u.role = 'M' and x.team = u.team) or x.id = u.id)), '[]'::jsonb),
    'canExport', public._can_export(u), 'canRestore', u.role = 'Admin');
end $$;

create or replace function public.api_prospects(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  u public.profiles; v_sort text := coalesce(q->>'sort', ''); v_desc boolean := coalesce(q->>'dir', '') = 'desc';
  v_page int; v_size int; t date := public._today(); total int; items jsonb; kpi jsonb; monthly jsonb; due jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  q := coalesce(q, '{}'::jsonb);
  v_page := greatest(1, coalesce(public._try_int(q->>'page'), 1));
  v_size := least(200, greatest(10, coalesce(nullif(public._try_int(q->>'pageSize'), 0), 50)));
  select count(*), public._kpi(array_agg(f)) into total, kpi from public._p_filtered(u, q) f;
  select coalesce(jsonb_agg(public._pview(s.f, u) order by s.rn), '[]'::jsonb) into items from (
    select f, row_number() over (order by
        case when not v_desc and v_sort = 'estPremium' then f.est_premium end asc, case when v_desc and v_sort = 'estPremium' then f.est_premium end desc,
        case when not v_desc and v_sort = 'company' then f.company end asc, case when v_desc and v_sort = 'company' then f.company end desc,
        case when not v_desc and v_sort = 'probability' then f.probability end asc, case when v_desc and v_sort = 'probability' then f.probability end desc,
        case when not v_desc and v_sort = 'team' then f.team end asc, case when v_desc and v_sort = 'team' then f.team end desc,
        case when not v_desc and v_sort = 'nextDate' then coalesce(to_char(f.next_date, 'YYYY-MM-DD'), '9999') end asc,
        case when v_desc and v_sort = 'nextDate' then coalesce(to_char(f.next_date, 'YYYY-MM-DD'), '9999') end desc,
        case when v_desc and v_sort not in ('estPremium', 'company', 'probability', 'team', 'nextDate') then f.seq end desc,
        f.seq asc) rn
    from public._p_filtered(u, q) f) s
  where s.rn > (v_page - 1) * v_size and s.rn <= v_page * v_size;
  select jsonb_agg(jsonb_build_object('month', case when m = '' then '(blank)' else m end, 'deals', k->'deals', 'estPremium', k->'estPremium', 'fcPremium', k->'fcPremium', 'fcComm', k->'fcComm') order by o)
    into monthly
  from (select m, o, (select public._kpi(array_agg(f)) from public._p_filtered(u, q, true) f where f.month = m) k
        from unnest(public._p_months() || array['']) with ordinality a(m, o)) z;
  select jsonb_build_object(
      'overdue', count(*) filter (where f.next_date < t),
      'today', count(*) filter (where f.next_date = t),
      'week', count(*) filter (where f.next_date > t and f.next_date <= t + 7),
      'nodate', count(*) filter (where f.probability > 0 and f.next_date is null))
    into due from public._p_filtered(u, q, false, true) f where public._tracked(f.probability);
  return jsonb_build_object('total', total, 'page', v_page, 'pageSize', v_size, 'today', to_char(t, 'YYYY-MM-DD'), 'due', due, 'kpi', kpi, 'monthly', monthly, 'items', items);
end $$;

create or replace function public.api_prospects_check_duplicate(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; d jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  d := public._dup_check(u, q->>'company', q->>'companyEn', q->>'taxId', q->>'exclude', case when public._teamless(u.role) then coalesce(q->>'team', '') else coalesce(u.team, '') end);
  return jsonb_build_object('block', d->'block', 'matches', d->'matches');
end $$;

-- "งานวันนี้": ดีลที่ต้องติดตาม (ตามสิทธิ์) แบ่งเป็น เลยกำหนด / วันนี้ / ภายใน 7 วัน / ยังไม่ตั้งวัน
create or replace function public.api_prospects_today() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t date := public._today(); c jsonb; g jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  with tr as (select p.*, case when p.next_date < t then 'overdue' when p.next_date = t then 'today' when p.next_date > t and p.next_date <= t + 7 then 'week'
                               when p.next_date is null and p.probability > 0 then 'nodate' end grp
              from public.prospects p where public._can_see(u, p.team, p.owner_id) and public._tracked(p.probability)),
       r as (select tr.*, row_number() over (partition by grp order by case when grp in ('overdue', 'week') then next_date end, est_premium desc, seq) rn from tr where grp is not null)
  select jsonb_build_object('winback', 0, 'overdue', count(*) filter (where grp = 'overdue'), 'today', count(*) filter (where grp = 'today'),
                            'week', count(*) filter (where grp = 'week'), 'nodate', count(*) filter (where grp = 'nodate')),
         jsonb_build_object(
           'overdue', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'overdue' and r.rn <= 100), '[]'::jsonb),
           'today', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'today' and r.rn <= 100), '[]'::jsonb),
           'week', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'week' and r.rn <= 100), '[]'::jsonb),
           'nodate', coalesce(jsonb_agg(public._pview(p, u) order by r.rn) filter (where grp = 'nodate' and r.rn <= 50), '[]'::jsonb))
    into c, g
  from r join public.prospects p on p.id = r.id;
  -- ระยะที่ 14: ลูกค้าที่ไม่ต่ออายุและถึงวันตามกลับ (หรือภายใน 7 วัน) จนกว่าจะสร้างเคสเสนอใหม่
  select c || jsonb_build_object('winback', count(*)), g || jsonb_build_object('winback', coalesce(jsonb_agg(public._pview(p, u) order by p.winback_date, p.seq) filter (where w.rn <= 100), '[]'::jsonb))
    into c, g
  from (select x.id, row_number() over (order by x.winback_date, x.seq) rn from public.prospects x
        where public._can_see(u, x.team, x.owner_id) and x.probability = 0 and x.winback_date <= t + 7
          and not exists (select 1 from public.prospects n where n.renewed_from = x.id)) w join public.prospects p on p.id = w.id;
  return jsonb_build_object('today', to_char(t, 'YYYY-MM-DD'), 'counts', c, 'groups', g);
end $$;

-- Dashboard: คำนวณจากสูตรเดียวกับตาราง (FC = EST x %Probability, Non-active = 0) ไม่ใช้ค่า FC จาก Excel
create or replace function public._p_agg(p_name text, p_rows public.prospects[], t date) returns jsonb language sql stable as $$
  select jsonb_build_object('name', p_name, 'deals', count(*), 'estPremium', trim_scale(coalesce(sum(p.est_premium), 0)),
    'fcPremium', public._rnd(sum(p.est_premium * public._effp(p.probability))), 'fcComm', public._rnd(sum(p.est_premium * p.comm_pct * public._effp(p.probability))),
    'won', count(*) filter (where p.probability = 1), 'wonPremium', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 1), 0)),
    'lose', count(*) filter (where p.probability = 0),
    'winRate', case when count(*) filter (where p.probability in (0, 1)) > 0
                    then public._rnd(100.0 * count(*) filter (where p.probability = 1) / count(*) filter (where p.probability in (0, 1)), 1) end,
    'overdue', count(*) filter (where public._tracked(p.probability) and p.next_date < t))
  from unnest(coalesce(p_rows, '{}')) p
$$;

-- ระยะที่ 14: สรุปการต่ออายุ นับเคส Status = Renew Business (ต่อแล้ว = Won, ไม่ต่อ = Lose, ที่เหลือ = กำลังติดตาม)
create or replace function public._p_renew_agg(p_name text, p_rows public.prospects[]) returns jsonb language sql stable as $$
  select jsonb_build_object('name', p_name, 'renewed', count(*) filter (where p.probability = 1), 'lost', count(*) filter (where p.probability = 0),
    'pending', count(*) filter (where public._tracked(p.probability)),
    'renewedEst', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 1), 0)), 'lostEst', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 0), 0)),
    'rate', case when count(*) filter (where p.probability in (0, 1)) > 0
                 then public._rnd(100.0 * count(*) filter (where p.probability = 1) / count(*) filter (where p.probability in (0, 1)), 1) end)
  from unnest(coalesce(p_rows, '{}')) p
$$;
create or replace function public._p_renewal(p_rows public.prospects[], p_by text) returns jsonb language sql stable as $$
  with r as (select p from unnest(coalesce(p_rows, '{}')) p where p.status = 'Renew Business'),
       l as (select (p).* from r where (p).probability = 0)
  select jsonb_build_object(
    'total', (select public._p_renew_agg('', array_agg(p)) from r),
    'by', case when p_by is null then '[]'::jsonb else coalesce((select jsonb_agg(public._p_renew_agg(g.k, g.a) order by g.k)
            from (select case when p_by = 'team' then (p).team else (p).sales end k, array_agg(p) a from r group by 1) g), '[]'::jsonb) end,
    'reasons', coalesce((select jsonb_agg(jsonb_build_object('name', g.k, 'deals', g.n, 'est', trim_scale(g.e)) order by g.n desc, g.e desc, g.k)
            from (select coalesce(reason, 'ไม่ระบุ') k, count(*) n, sum(est_premium) e from l group by 1) g), '[]'::jsonb),
    'brokers', coalesce((select jsonb_agg(jsonb_build_object('name', g.k, 'deals', g.n, 'est', trim_scale(g.e)) order by g.n desc, g.e desc, g.k)
            from (select min(lost_to) k, count(*) n, sum(est_premium) e from l where lost_to <> '' group by public._norm_co(lost_to) order by 2 desc, 3 desc limit 10) g), '[]'::jsonb))
$$;

create or replace function public.api_prospects_dashboard(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; v_team text := coalesce(q->>'team', ''); t date := public._today(); v_rows public.prospects[]; v_by text; kpi jsonb; stages jsonb; months jsonb; bd jsonb;
  v_ey int := public._try_int(q->>'effYear'); v_em int := public._try_int(q->>'effMonth'); years jsonb; no_eff int;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  -- ใช้ตัวกรองชุดเดียวกับรายการทั้งหมด (กราฟในแท็บนั้นต้องตรงกับรายการ) ส่วนหน้าภาพรวมส่งมาแค่ทีมกับเดือน/ปี
  select coalesce(array_agg(p order by p.seq), '{}') into v_rows from public._p_filtered(u, coalesce(q, '{}'::jsonb) - 'effYear' - 'effMonth') p;
  -- ระยะที่ 13: กรองเดือน/ปีตาม Eff. Date มีผลกับทุกตัวเลขในหน้า (ปีที่เลือกได้ = ปีที่มีดีลในขอบเขตที่เห็น)
  select coalesce(jsonb_agg(distinct extract(year from p.eff_date)::int) filter (where p.eff_date is not null), '[]'::jsonb), count(*) filter (where p.eff_date is null)
    into years, no_eff from unnest(v_rows) p;
  if v_ey is not null or v_em is not null then
    select coalesce(array_agg(p order by p.seq), '{}') into v_rows from unnest(v_rows) p
    where (v_ey is null or extract(year from p.eff_date) = v_ey) and (v_em is null or extract(month from p.eff_date) = v_em);
  end if;
  select jsonb_build_object(
      'deals', count(*), 'openDeals', count(*) filter (where p.probability > 0 and p.probability < 1),
      'openEst', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability > 0 and p.probability < 1), 0)),
      'openFcPremium', public._rnd(sum(p.est_premium * p.probability) filter (where p.probability > 0 and p.probability < 1)),
      'wonDeals', count(*) filter (where p.probability = 1), 'wonPremium', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 1), 0)),
      'loseDeals', count(*) filter (where p.probability = 0), 'nonActive', count(*) filter (where p.probability < 0),
      'nonActiveEst', trim_scale(coalesce(sum(p.est_premium) filter (where p.probability < 0), 0)),
      'estPremium', trim_scale(coalesce(sum(p.est_premium), 0)), 'fcPremium', public._rnd(sum(p.est_premium * public._effp(p.probability))),
      'fcComm', public._rnd(sum(p.est_premium * p.comm_pct * public._effp(p.probability))),
      'winRate', case when count(*) filter (where p.probability in (0, 1)) > 0
                      then public._rnd(100.0 * count(*) filter (where p.probability = 1) / count(*) filter (where p.probability in (0, 1)), 1) end,
      'overdue', count(*) filter (where public._tracked(p.probability) and p.next_date < t))
    into kpi from unnest(v_rows) p;
  select jsonb_agg(jsonb_build_object('value', v, 'label', public._plabel(v), 'stage', public._stage(v),
           'deals', (select count(*) from unnest(v_rows) p where abs(p.probability - v) < 1e-9),
           'estPremium', (select trim_scale(coalesce(sum(p.est_premium), 0)) from unnest(v_rows) p where abs(p.probability - v) < 1e-9),
           'fcPremium', (select public._rnd(sum(p.est_premium * public._effp(p.probability))) from unnest(v_rows) p where abs(p.probability - v) < 1e-9)) order by o)
    into stages from unnest(array[0.25, 0.5, 0.75, 1, 0, -1]::numeric[]) with ordinality a(v, o);
  -- รายเดือนตาม Eff. Date ('YYYY-MM' เรียงตามเวลา, '(blank)' = ดีลที่ยังไม่ใส่ Eff. Date อยู่ท้ายสุด)
  select coalesce(jsonb_agg(jsonb_build_object('month', coalesce(g.m, '(blank)'), 'deals', g.k->'deals', 'estPremium', g.k->'estPremium', 'fcPremium', g.k->'fcPremium',
                                               'fcComm', g.k->'fcComm', 'wonPremium', g.won) order by g.m nulls last), '[]'::jsonb) into months
  from (select to_char(p.eff_date, 'YYYY-MM') m, public._kpi(array_agg(p)) k, trim_scale(coalesce(sum(p.est_premium) filter (where p.probability = 1), 0)) won
        from unnest(v_rows) p group by 1) g;
  v_by := case when public._is_sales(u.role) then null when public._teamless(u.role) and v_team in ('', 'All') then 'team' else 'sales' end;
  if v_by = 'team' then
    select coalesce(jsonb_agg(public._p_agg(g.k, g.a, t) order by g.k), '[]'::jsonb) into bd from (select p.team k, array_agg(p order by p.seq) a from unnest(v_rows) p group by p.team) g;
  elsif v_by = 'sales' then
    select coalesce(jsonb_agg(public._p_agg(g.k, g.a, t) order by g.k), '[]'::jsonb) into bd from (select p.sales k, array_agg(p order by p.seq) a from unnest(v_rows) p group by p.sales) g;
  else bd := '[]'::jsonb; end if;
  return jsonb_build_object('scope', u.role, 'team', case when v_team = '' then 'All' else v_team end, 'by', v_by,
                            'kpi', kpi, 'stages', stages, 'months', months, 'breakdown', bd, 'years', years, 'noEff', no_eff, 'renewal', public._p_renewal(v_rows, v_by),
                            'effYear', v_ey, 'effMonth', v_em);
end $$;

create or replace function public.api_prospect_create(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; o public.profiles; r public.prospects; v_team text; v_sales text; d jsonb; v_seq bigint; v_id text; ack boolean;
  src public.prospects; v_from text := nullif(public._jstr(b, 'renewedFrom'), ''); v_next text;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  b := coalesce(b, '{}'::jsonb);
  perform public._p_lock();
  v_team := case when public._teamless(u.role) then coalesce(public._jstr(b, 'team'), '') else u.team end;
  v_sales := case when public._is_sales(u.role) then u.name else coalesce(public._jstr(b, 'sales'), '') end;
  o := public._owner_for(v_team, v_sales);
  if o.id is null or not public._p_team_ok(u, v_team) or not exists (select 1 from public.teams t where t.name = v_team and t.active) then
    perform public._log(u.username, 'CREATE_PROSPECT', '-', 'DENIED', 'team=' || coalesce(v_team, '') || ' sales=' || coalesce(v_sales, ''));
    return public._deny(403, 'ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์');
  end if;
  -- ระยะที่ 14: เคสต่ออายุ = เคสใหม่ของปีถัดไปที่ผูกกับเคสเดิม โดยเคสเดิมไม่ถูกแก้
  if v_from is not null then
    select * into src from public.prospects where id = v_from;
    if src.id is null or not public._can_see(u, src.team, src.owner_id) then
      perform public._log(u.username, 'CREATE_PROSPECT', v_from, 'DENIED', 'ต่ออายุ');
      return public._deny(404, 'ไม่พบเคสเดิมที่จะต่ออายุ หรือไม่มีสิทธิ์เข้าถึง');
    end if;
    select id into v_next from public.prospects where renewed_from = src.id order by seq limit 1;
    if v_next is not null then return public._deny(409, 'เคส ' || src.id || ' มีเคสปีถัดไปแล้ว: ' || v_next); end if;
  end if;
  r := public._p_parse(b);
  if v_from is not null then
    if src.eff_date is null then perform public._fail('PT400', 'เคสเดิมยังไม่มี Eff. Date — ใส่วันที่ในเคสเดิมก่อนต่ออายุ'); end if;
    if r.eff_date is null or extract(year from r.eff_date) <= extract(year from src.eff_date) then
      perform public._fail('PT400', 'Eff. Date ของเคสต่ออายุต้องอยู่หลังปี ' || extract(year from src.eff_date));
    end if;
  end if;
  perform public._p_active_check(r, null);
  d := public._dup_check(u, public._jstr(b, 'company'), public._jstr(b, 'companyEn'), public._jstr(b, 'taxId'), v_from, v_team);
  if (d->>'block')::boolean then
    perform public._log(u.username, 'CREATE_PROSPECT', '-', 'DUP_BLOCKED', d->>'ids');
    return public._deny(409, 'บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว บันทึกไม่ได้', jsonb_build_object('dup', true, 'block', true, 'matches', d->'matches'));
  end if;
  ack := (d->>'count')::int > 0 and v_from is null;   -- ต่ออายุ: ลูกค้าเดิมของทีมอยู่แล้ว ไม่ต้องถามซ้ำ
  if ack and coalesce(b->'confirmDup', 'false'::jsonb) <> 'true'::jsonb then
    perform public._log(u.username, 'CREATE_PROSPECT', '-', 'DUP_WARNED', d->>'ids');
    return public._deny(409, 'พบบริษัทนี้ในระบบแล้ว', jsonb_build_object('dup', true, 'matches', d->'matches'));
  end if;
  v_seq := nextval('public.prospect_seq');
  v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
  while exists (select 1 from public.prospects where id = v_id) or exists (select 1 from public.prospects_trash where id = v_id) loop
    v_seq := nextval('public.prospect_seq'); v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
  end loop;
  insert into public.prospects(id, seq, team, month, company, company_en, address_th, address_en, business_type, contact_th, contact_en, tel, mobile, tax_id,
      products, status, sales, owner_id, eff_date, members, est_premium, comm_pct, insurer_quot, probability, remark, insurer, updated_by, updated_at, next_action, next_date, reason, reason_note, booking_date,
      renewed_from, lost_to, winback_date)
    values (v_id, v_seq, v_team, r.month, r.company, r.company_en, r.address_th, r.address_en, r.business_type, r.contact_th, r.contact_en, r.tel, r.mobile, r.tax_id,
      r.products, r.status, v_sales, o.id, r.eff_date, r.members, r.est_premium, r.comm_pct, r.insurer_quot, r.probability, r.remark, r.insurer, u.name, now(), r.next_action, r.next_date, r.reason, r.reason_note, r.booking_date,
      v_from, r.lost_to, r.winback_date)
    returning * into r;
  insert into public.prospect_history(prospect_id, usr, text) values (r.id, u.name, 'สร้างรายการ (' || public._ptext(r.probability) || ')' || case when r.reason is not null then ' · เหตุผล: ' || public._reason_text(r.reason, r.reason_note) else '' end
    || case when r.booking_date is not null then ' · Bookingdate ' || public._dmy(r.booking_date) else '' end);
  if ack then insert into public.prospect_history(prospect_id, usr, text) values (r.id, u.name, d->>'hist'); end if;
  if v_from is not null then
    insert into public.prospect_history(prospect_id, usr, text) values
      (r.id, u.name, 'ต่อจากเคส ' || src.id || ' (Eff. Date ' || public._dmy(src.eff_date) || ')'),
      (src.id, u.name, case when r.probability = 0 then 'ไม่ต่ออายุปี ' else 'สร้างเคสปี ' end || extract(year from r.eff_date) || ': ' || r.id);
  end if;
  perform public._log_change(u.username, 'CREATE_PROSPECT', r.id, case when ack then 'OK_DUP_ACK' else 'OK' end,
                      case when ack then r.company || ' | ซ้ำกับ ' || (d->>'ids') when v_from is not null then r.company || ' | ต่อจาก ' || v_from else r.company end, null, public._psnap(r));
  return public._pview(r, u);
end $$;

create or replace function public.api_prospect_update(p_id text, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  u public.profiles; old public.prospects; r public.prospects; o public.profiles; v_team text; v_sales text; v_owner uuid; d jsonb; ack boolean := false;
  ch text[] := '{}'; hi text[] := '{}'; h text;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  b := coalesce(b, '{}'::jsonb);
  perform public._p_lock();
  select * into old from public.prospects where id = p_id for update;
  if old.id is null or not public._can_see(u, old.team, old.owner_id) then
    perform public._log(u.username, 'UPDATE_PROSPECT', coalesce(p_id, ''), 'DENIED');
    return public._deny(404, 'ไม่พบรายการ หรือไม่มีสิทธิ์เข้าถึง');
  end if;
  v_team := case when public._teamless(u.role) and coalesce(public._jstr(b, 'team'), '') <> '' then b->>'team' else old.team end;
  if v_team <> old.team and not public._p_team_ok(u, v_team) then perform public._fail('PT403', 'ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์'); end if;
  v_sales := case when public._is_sales(u.role) or coalesce(public._jstr(b, 'sales'), '') = '' then old.sales else b->>'sales' end;
  v_owner := old.owner_id;
  if v_sales <> old.sales or v_team <> old.team then
    o := public._owner_for(v_team, v_sales);
    if o.id is null then perform public._fail('PT403', 'ทีมหรือ Sales ไม่ถูกต้อง/ไม่มีสิทธิ์'); end if;
    v_owner := o.id;
  end if;
  r := public._p_parse(b);
  perform public._p_active_check(r, old);
  -- ดีลที่ปิดแล้วของคนที่ถูกลบออกจากระบบ: จะเปิดใหม่ต้องมีผู้รับผิดชอบที่ยังใช้งานอยู่
  if v_owner = old.owner_id and public._tracked(r.probability) and exists (select 1 from public.profiles z where z.id = v_owner and z.deleted_at is not null) then
    o := public._owner_for(v_team, v_sales);
    if o.id is null then perform public._fail('PT400', 'ผู้รับผิดชอบเดิม (' || old.sales || ') ถูกลบออกจากระบบแล้ว — เลือก Sales คนใหม่ก่อนเปิดดีลนี้อีกครั้ง'); end if;
    v_owner := o.id;
  end if;
  -- กันข้อมูลชนกัน: หน้าจอที่ส่งมาเป็นเวอร์ชันเก่ากว่าที่บันทึกล่าสุด -> ปฏิเสธ
  if public._jstr(b, 'updatedAt') is not null and b->>'updatedAt' <> coalesce(public._fmt_ver(old.updated_at), '') then
    perform public._log(u.username, 'UPDATE_PROSPECT', p_id, 'CONFLICT');
    return public._deny(409, 'รายการนี้ถูกแก้ไขโดย ' || coalesce(old.updated_by, '') || ' ไปก่อนหน้า กรุณารีเฟรชหน้าแล้วลองใหม่');
  end if;
  -- ตรวจซ้ำเฉพาะเมื่อแก้ชื่อไทย/ชื่ออังกฤษ/Tax ID (เหมือนระบบเดิม)
  if public._norm_co(public._jstr(b, 'company')) <> old.co_norm or public._norm_co(public._jstr(b, 'companyEn')) <> old.en_norm
     or public._digits(public._jstr(b, 'taxId')) <> old.tax_digits then
    d := public._dup_check(u, public._jstr(b, 'company'), public._jstr(b, 'companyEn'), public._jstr(b, 'taxId'), p_id, v_team);
    if (d->>'block')::boolean then
      perform public._log(u.username, 'UPDATE_PROSPECT', p_id, 'DUP_BLOCKED', d->>'ids');
      return public._deny(409, 'บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว บันทึกไม่ได้', jsonb_build_object('dup', true, 'block', true, 'matches', d->'matches'));
    end if;
    ack := (d->>'count')::int > 0;
    if ack and coalesce(b->'confirmDup', 'false'::jsonb) <> 'true'::jsonb then
      perform public._log(u.username, 'UPDATE_PROSPECT', p_id, 'DUP_WARNED', d->>'ids');
      return public._deny(409, 'พบบริษัทนี้ในระบบแล้ว', jsonb_build_object('dup', true, 'matches', d->'matches'));
    end if;
  end if;
  if old.probability <> r.probability then
    ch := ch || ('prob ' || public._ptext(old.probability) || '->' || public._ptext(r.probability));
    hi := hi || ('สถานะ ' || public._ptext(old.probability) || ' → ' || public._ptext(r.probability) || ' (' || public._stage(r.probability) || ')');
  end if;
  if old.est_premium <> r.est_premium then
    ch := ch || ('prem ' || public._n0(old.est_premium) || '->' || public._n0(r.est_premium));
    hi := hi || ('EST Premium ' || public._n0(old.est_premium) || ' → ' || public._n0(r.est_premium));
  end if;
  if old.sales <> v_sales then
    ch := ch || ('sales ' || old.sales || '->' || v_sales);
    hi := hi || ('เปลี่ยนผู้รับผิดชอบ ' || old.sales || ' → ' || v_sales);
  end if;
  if old.next_date is distinct from r.next_date and r.next_date is not null then
    hi := hi || ('ตั้งวันติดตาม ' || public._dmy(r.next_date) || case when r.next_action <> '' then ' · ' || r.next_action else '' end);
  end if;
  if (old.reason is distinct from r.reason or old.reason_note <> r.reason_note) and r.reason is not null then hi := hi || ('เหตุผล: ' || public._reason_text(r.reason, r.reason_note)); end if;
  if old.booking_date is distinct from r.booking_date and r.booking_date is not null then hi := hi || ('Bookingdate ' || public._dmy(r.booking_date)); end if;
  if old.lost_to <> r.lost_to and r.lost_to <> '' then hi := hi || ('ย้ายไป Broker: ' || r.lost_to); end if;
  if old.winback_date is distinct from r.winback_date and r.winback_date is not null then hi := hi || ('ตั้งวันตามกลับ ' || public._dmy(r.winback_date)); end if;
  if ack then hi := hi || (d->>'hist'); ch := ch || ('dup-ack ' || (d->>'ack')); end if;
  update public.prospects set team = v_team, sales = v_sales, owner_id = v_owner, month = r.month, company = r.company, products = r.products, status = r.status,
      eff_date = r.eff_date, members = r.members, est_premium = r.est_premium, comm_pct = r.comm_pct, insurer_quot = r.insurer_quot, probability = r.probability,
      remark = r.remark, insurer = r.insurer, updated_by = u.name, updated_at = now(), next_action = r.next_action, next_date = r.next_date, reason = r.reason, reason_note = r.reason_note, booking_date = r.booking_date, lost_to = r.lost_to, winback_date = r.winback_date,
      company_en = r.company_en, address_th = r.address_th, address_en = r.address_en, business_type = r.business_type, contact_th = r.contact_th,
      contact_en = r.contact_en, tel = r.tel, mobile = r.mobile, tax_id = r.tax_id
    where id = p_id returning * into r;
  foreach h in array hi loop insert into public.prospect_history(prospect_id, usr, text) values (p_id, u.name, h); end loop;
  perform public._log_change(u.username, 'UPDATE_PROSPECT', p_id, 'OK', array_to_string(ch, '; '), public._psnap(old), public._psnap(r));
  return public._pview(r, u);
end $$;

create or replace function public.api_prospect_delete(p_id text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; p public.prospects;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  perform public._p_lock();
  select * into p from public.prospects where id = p_id for update;
  if p.id is null or not public._can_see(u, p.team, p.owner_id) then
    perform public._log(u.username, 'DELETE_PROSPECT', coalesce(p_id, ''), 'DENIED');
    return public._deny(404, 'ไม่พบรายการ หรือไม่มีสิทธิ์เข้าถึง');
  end if;
  if not public._can_delete(u, p.team, p.owner_id) then
    perform public._log(u.username, 'DELETE_PROSPECT', p_id, 'DENIED');
    return public._deny(403, 'AM / Sale Rep. ลบรายการไม่ได้ ให้ติดต่อ M ของทีม');
  end if;
  -- ลบแบบกู้คืนได้: ย้ายดีลและประวัติไปเก็บที่ prospects_trash แล้วจึงลบออกจาก prospects
  insert into public.prospects_trash(id, team, company, deleted_by, row, history, remarks)
    values (p.id, p.team, p.company, u.username, public._psnap(p),
            coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'at', h.at, 'usr', h.usr, 'text', h.text) order by h.id)
                      from public.prospect_history h where h.prospect_id = p.id), '[]'::jsonb),
            coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'at', m.at, 'usr', m.usr, 'text', m.text) order by m.id)
                      from public.prospect_remarks m where m.prospect_id = p.id), '[]'::jsonb))
    on conflict (id) do update set team = excluded.team, company = excluded.company, deleted_at = now(), deleted_by = excluded.deleted_by,
                                   row = excluded.row, history = excluded.history, remarks = excluded.remarks;
  delete from public.prospects where id = p_id;
  perform public._log_change(u.username, 'DELETE_PROSPECT', p_id, 'OK', p.company || ' (ลบแบบกู้คืนได้)', public._psnap(p), null);
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Export CSV (เฉพาะคนที่ Admin ให้สิทธิ์ ระยะที่ 10 -- ได้เฉพาะดีลที่คนนั้นมองเห็น) ----------
create or replace function public._csv_cell(v text) returns text language sql immutable as $$
  select '"' || replace(case when coalesce(v, '') <> '' and left(v, 1) = any (array['=', '+', '-', '@', E'\t', E'\r']) then '''' || v else coalesce(v, '') end, '"', '""') || '"'
$$;
create or replace function public.api_prospects_export(q jsonb default '{}'::jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; body text; n int;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if not public._can_export(u) then
    perform public._log(u.username, 'EXPORT', 'prospect', 'DENIED');
    return public._deny(403, 'ไม่มีสิทธิ์ Export ข้อมูล — ให้ Admin เปิดสิทธิ์ที่ จัดการสิทธิ์ > สิทธิ์ Export');
  end if;
  select count(*), coalesce(string_agg(
      (select string_agg(public._csv_cell(c), ',' order by o) from unnest(array[
        p.team, p.month, p.company, p.company_en, p.address_th, p.address_en, p.business_type, p.contact_th, p.contact_en, p.tel, p.mobile, p.tax_id,
        p.products, p.status, p.sales, coalesce(to_char(p.eff_date, 'YYYY-MM-DD'), ''), p.members::text, trim_scale(p.est_premium)::text, trim_scale(p.comm_pct)::text,
        trim_scale(p.est_premium * p.comm_pct)::text, array_to_string(p.insurer_quot, '/'),
        case when p.probability < 0 then 'Non-active' else trim_scale(p.probability)::text end, public._stage(p.probability), p.remark, p.next_action,
        coalesce(to_char(p.next_date, 'YYYY-MM-DD'), ''), p.reason, p.reason_note, trim_scale(p.est_premium * public._effp(p.probability))::text,
        trim_scale(p.est_premium * p.comm_pct * public._effp(p.probability))::text, p.insurer, coalesce(to_char(p.booking_date, 'YYYY-MM-DD'), ''),
        p.lost_to, coalesce(to_char(p.winback_date, 'YYYY-MM-DD'), ''), p.renewed_from]) with ordinality a(c, o)) || E'\r\n', '' order by p.seq), '')
    into n, body from public._p_filtered(u, coalesce(q, '{}'::jsonb)) p;
  perform public._log(u.username, 'EXPORT', 'prospect', 'OK', n || ' rows');
  return jsonb_build_object('filename', 'prospects.csv', 'csv', chr(65279)
    || 'Team,Month,Company (TH),Company (Eng),Address (TH),Address (Eng),Business Type,Contact Person (TH),Contact Person (Eng),Tel,Mobile,Tax ID,Products,Status,Sales,Eff. Date,Member,EST Premium,Comm. %,EST Comm.,Insurer - Quotations,% Probability,Stage,Remark / Action,Next Action,Next Date,Reason,Reason Detail,FC Prem,FC Comm.,Insurer,Bookingdate,Lost To Broker,Win-back Date,Renewed From'
    || E'\r\n' || body);
end $$;

-- ---------- ระยะที่ 7: ดีลที่ถูกลบ / กู้คืน (เฉพาะ Admin) ----------
create or replace function public.api_admin_prospects_trash() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if u.role <> 'Admin' then
    perform public._log(u.username, 'PROSPECT_TRASH', '-', 'DENIED');
    return public._deny(403, 'ดูดีลที่ถูกลบได้เฉพาะ Admin');
  end if;
  return jsonb_build_object('items', coalesce((select jsonb_agg(jsonb_build_object(
      'id', x.id, 'team', x.team, 'company', x.company, 'sales', x.row->>'sales', 'products', x.row->>'products', 'status', x.row->>'status',
      'probability', (x.row->>'probability')::numeric, 'stage', public._stage((x.row->>'probability')::numeric), 'estPremium', (x.row->>'est_premium')::numeric,
      'deletedAt', public._fmt_ts(x.deleted_at), 'deletedBy', coalesce((select p.name from public.profiles p where p.username = x.deleted_by), x.deleted_by))
    order by x.deleted_at desc, x.id) from (select * from public.prospects_trash order by deleted_at desc limit 500) x), '[]'::jsonb));
end $$;

create or replace function public.api_admin_prospect_restore(p_id text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; x public.prospects_trash; r public.prospects; d jsonb;
begin
  u := public._me();
  if u.role <> 'Admin' then
    perform public._log(u.username, 'RESTORE_PROSPECT', coalesce(p_id, ''), 'DENIED');
    return public._deny(403, 'กู้คืนดีลได้เฉพาะ Admin');
  end if;
  perform public._p_lock();
  select * into x from public.prospects_trash where id = p_id for update;
  if not found then perform public._fail('PT404', 'ไม่พบรายการที่ถูกลบ'); end if;
  if exists (select 1 from public.prospects where id = x.id) then perform public._fail('PT409', 'มีดีลรหัส ' || x.id || ' อยู่ในระบบแล้ว'); end if;
  if not exists (select 1 from public.teams where name = x.team) then
    perform public._fail('PT409', 'กู้คืนไม่ได้: ทีม ' || x.team || ' ถูกลบไปแล้ว');
  end if;
  d := public._dup_check(u, x.row->>'company', x.row->>'company_en', x.row->>'tax_id', null, x.team);
  if (d->>'block')::boolean then
    perform public._log(u.username, 'RESTORE_PROSPECT', p_id, 'DUP_BLOCKED', d->>'ids');
    return public._deny(409, 'กู้คืนไม่ได้: บริษัทนี้มีทีมอื่นดูแลอยู่แล้ว', jsonb_build_object('dup', true, 'block', true, 'matches', d->'matches'));
  end if;
  perform set_config('sf.no_remark', '1', true);
  insert into public.prospects(id, seq, team, month, company, company_en, address_th, address_en, business_type, contact_th, contact_en, tel, mobile, tax_id,
      products, status, sales, owner_id, eff_date, members, est_premium, comm_pct, insurer_quot, probability, remark, insurer, updated_by, updated_at,
      next_action, next_date, reason, reason_note, booking_date, renewed_from, lost_to, winback_date, batch, created_at)
    select j.id, j.seq, j.team, j.month, j.company, j.company_en, j.address_th, j.address_en, j.business_type, j.contact_th, j.contact_en, j.tel, j.mobile, j.tax_id,
      j.products, j.status, j.sales, case when exists (select 1 from public.profiles z where z.id = j.owner_id and z.deleted_at is null) then j.owner_id end,
      j.eff_date, j.members, j.est_premium, j.comm_pct, j.insurer_quot, j.probability, j.remark, j.insurer, u.name, now(),
      j.next_action, j.next_date, j.reason, coalesce(j.reason_note, ''), j.booking_date,
      case when not exists (select 1 from public.prospects n where n.renewed_from = j.renewed_from) then j.renewed_from end, coalesce(j.lost_to, ''), j.winback_date, null, j.created_at
    from jsonb_populate_record(null::public.prospects, x.row - 'co_norm' - 'en_norm' - 'tax_digits') j
    returning * into r;
  perform set_config('sf.no_remark', '', true);
  insert into public.prospect_remarks(id, prospect_id, at, usr, text)
    select m.id, r.id, m.at, m.usr, m.text from jsonb_to_recordset(x.remarks) m(id bigint, at timestamptz, usr text, text text)
    where not exists (select 1 from public.prospect_remarks z where z.id = m.id);
  insert into public.prospect_history(id, prospect_id, at, usr, text)
    select h.id, r.id, h.at, h.usr, h.text from jsonb_to_recordset(x.history) h(id bigint, at timestamptz, usr text, text text)
    where not exists (select 1 from public.prospect_history z where z.id = h.id);
  insert into public.prospect_history(prospect_id, usr, text) values (r.id, u.name, 'กู้คืนรายการที่ถูกลบ (ลบเมื่อ ' || public._dmy_ts(x.deleted_at) || ')');
  delete from public.prospects_trash where id = x.id;
  perform public._log_change(u.username, 'RESTORE_PROSPECT', r.id, 'OK', r.company, null, public._psnap(r));
  return public._pview(r, u);
end $$;

-- ---------- ระยะที่ 8: Remark ย้อนหลังตามวันที่ ----------
-- คืน Remark ทุกครั้งที่บันทึก (ล่าสุดก่อน) + การเปลี่ยนแปลงอื่นของดีล ให้ปฏิทินในหน้าจอแสดงตามวัน (วันที่ตามเวลาไทย)
create or replace function public.api_prospect_remarks(p_id text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; p public.prospects;
begin
  u := public._me();
  if not public._module_ok(u, 'prospect') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into p from public.prospects where id = p_id;
  if p.id is null or not public._can_see(u, p.team, p.owner_id) then
    perform public._log(u.username, 'VIEW_REMARKS', coalesce(p_id, ''), 'DENIED');
    return public._deny(404, 'ไม่พบรายการ หรือไม่มีสิทธิ์เข้าถึง');
  end if;
  return jsonb_build_object('id', p.id, 'today', to_char(public._today(), 'YYYY-MM-DD'),
    'remarks', coalesce((select jsonb_agg(jsonb_build_object('date', to_char(m.at at time zone 'Asia/Bangkok', 'YYYY-MM-DD'), 'time', to_char(m.at at time zone 'Asia/Bangkok', 'HH24:MI'),
                                                             'user', m.usr, 'text', m.text) order by m.at desc, m.id desc)
                         from public.prospect_remarks m where m.prospect_id = p.id), '[]'::jsonb),
    'activity', coalesce((select jsonb_agg(jsonb_build_object('date', to_char(h.at at time zone 'Asia/Bangkok', 'YYYY-MM-DD'), 'time', to_char(h.at at time zone 'Asia/Bangkok', 'HH24:MI'),
                                                              'user', h.usr, 'text', h.text) order by h.at desc, h.id desc)
                          from public.prospect_history h where h.prospect_id = p.id), '[]'::jsonb));
end $$;
