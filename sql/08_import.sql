-- Sales Force on Supabase -- 08: นำเข้าข้อมูลจาก Excel (Import Wizard)
-- สเปก: reference/server.cs ส่วน "ข. นำเข้าข้อมูลจาก Excel" (AnalyzeImport, ImpReport, /api/admin/import/*)
-- ไฟล์ .xlsx ถูกอ่าน "ในเบราว์เซอร์ของผู้ใช้" (web/xlsx-local.js) ไม่ถูกอัปโหลดไปที่ใด
-- เบราว์เซอร์ส่งเฉพาะค่าของเซลล์ที่ใช้ (ตาม Sheet / แถวหัวตาราง / คอลัมน์ที่แมป) เป็น JSON มาให้ฟังก์ชันตรวจ/นำเข้าที่นี่
-- รูปแบบ sh (ข้อมูล Sheet ที่ส่งมา):
--   null = ไม่พบ Sheet ที่เลือก, {"error":true} = อ่าน Sheet ไม่ได้
--   {"hdr": true/false (มีแถวหัวตารางนั้นใน Sheet), "pre": [ค่าเซลล์ของแถวก่อนหัวตาราง ตามลำดับ], "rows": [[เลขแถว, {"A": ค่า, ...}], ...]}
--   ค่าเซลล์ = ข้อความ (string) หรือ ตัวเลข (number) ตามชนิดเซลล์ใน Excel

create table if not exists public.import_batches (
  id            int primary key,
  kind          text not null check (kind in ('prospect', 'target', 'actual')),
  at            timestamptz not null default now(),
  stamp         timestamptz not null,           -- updated_at ที่แถวของ batch นี้ได้รับ (ใช้ตรวจว่าถูกแก้ต่อหรือยังก่อนย้อน)
  by_user       text not null,                  -- username ของผู้นำเข้า
  file_name     text not null default '',
  added         int not null default 0,
  updated       int not null default 0,
  skipped       int not null default 0,
  rolled_back   boolean not null default false,
  rolled_back_at timestamptz,
  year          int not null default 0,
  new_users     uuid[] not null default '{}',
  new_insurers  text[] not null default '{}',
  added_ids     text[] not null default '{}',
  old_rows      jsonb not null default '[]',    -- สำเนาแถวเดิมก่อนอัปเดต (ใช้ย้อน)
  hist_ids      bigint[] not null default '{}', -- ประวัติดีลที่ batch นี้เพิ่มให้ดีลเดิม (ลบเมื่อย้อน)
  info          jsonb
);
-- ชื่อบริษัทประกันในไฟล์ -> ชื่อที่ยืนยันแล้ว (จำไว้ใช้ครั้งถัดไป; เดิม: insAlias)
create table if not exists public.import_ins_alias (key text primary key, value text not null);
-- ชื่อเซลส์ในไฟล์ (หรือ ชื่อ|ทีม) -> username / __manager__ (จำไว้ใช้ครั้งถัดไป; เดิม: ownerMap)
create table if not exists public.import_owner_map (key text primary key, value text not null);

-- ================= ตัวช่วยอ่านค่าเซลล์ (เทียบเท่า NormWs / NormKey / NormName / NormTeam / CellTxt / CellNum) =================
create or replace function public._imp_ws(s text) returns text language sql immutable as $$
  select regexp_replace(public._trim(s), '[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+', ' ', 'g')
$$;
create or replace function public._imp_key(s text) returns text language sql immutable as $$ select upper(public._imp_ws(s)) $$;
create or replace function public._imp_name(s text) returns text language sql immutable as $$ select lower(public._imp_ws(s)) $$;
create or replace function public._imp_team(s text) returns text language sql immutable as $$
  select upper(regexp_replace(coalesce(s, ''), '[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]', '', 'g'))
$$;
create or replace function public._imp_txt(c jsonb) returns text language sql immutable as $$
  select case jsonb_typeof(c) when 'string' then public._trim(c #>> '{}')
                              when 'number' then trim_scale(round((c #>> '{}')::numeric, 10))::text else '' end
$$;
create or replace function public._imp_numtxt(s text) returns numeric language plpgsql immutable as $$
begin
  s := public._trim(s);
  if s !~ '^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]{1,4})?$' then return null; end if;
  return s::numeric;
exception when others then return null;
end $$;
create or replace function public._imp_num(c jsonb) returns numeric language plpgsql immutable as $$
declare s text;
begin
  if jsonb_typeof(c) = 'number' then return (c #>> '{}')::numeric; end if;
  if jsonb_typeof(c) is distinct from 'string' then return null; end if;
  s := public._trim(replace(replace(c #>> '{}', ',', ''), ' ', ''));
  if s = '' or s = '-' then return null; end if;
  return public._imp_numtxt(s);
end $$;
-- คอลัมน์ที่แมป (ตัวอักษร A–XFD) หรือ null
create or replace function public._imp_col(map jsonb, f text) returns text language sql immutable as $$
  select case when upper(public._trim(map ->> f)) ~ '^[A-Z]{1,3}$' then upper(public._trim(map ->> f)) end
$$;
-- เลือกค่าจากรายการ (ไม่สนตัวพิมพ์/ช่องว่างซ้ำ แล้วลองแบบไม่สนช่องว่างเลย) เดิม: CanonList
create or replace function public._imp_canon(raw text, list text[]) returns text language sql immutable as $$
  select coalesce((select x from unnest(list) with ordinality a(x, o) where public._imp_key(x) = public._imp_key(raw) order by o limit 1),
                  (select x from unnest(list) with ordinality a(x, o) where replace(public._imp_key(x), ' ', '') = replace(public._imp_key(raw), ' ', '') order by o limit 1))
$$;
-- วันที่ (เดิม: ParseXDate) คืน {"iso": "yyyy-MM-dd" หรือ "", "err": ข้อความ หรือ null, "bud": ปี พ.ศ.}
create or replace function public._imp_date(c jsonb) returns jsonb language plpgsql immutable as $$
declare s text; n numeric; d date; m text[]; y int; bud boolean := false;
begin
  if c is null or jsonb_typeof(c) not in ('string', 'number') then return jsonb_build_object('iso', ''); end if;
  if jsonb_typeof(c) = 'number' then
    n := (c #>> '{}')::numeric;
    if n >= 1 and n < 2958466 then d := date '1899-12-30' + floor(n)::int;
    else return jsonb_build_object('iso', '', 'err', 'เลขวันที่ "' || public._imp_txt(c) || '" ไม่ถูกต้อง'); end if;
  else
    s := public._trim(c #>> '{}');
    if s = '' or upper(s) = 'TBA' or s = '-' then return jsonb_build_object('iso', ''); end if;
    begin
      m := regexp_match(s, '^([0-9]{1,2})/([0-9]{1,2})/([0-9]{4})$');                                     -- dd/MM/yyyy, d/M/yyyy
      if m is not null then d := make_date(m[3]::int, m[2]::int, m[1]::int); end if;
      if d is null then m := regexp_match(s, '^([0-9]{1,2})-([0-9]{1,2})-([0-9]{4})$');                    -- dd-MM-yyyy, d-M-yyyy
        if m is not null then d := make_date(m[3]::int, m[2]::int, m[1]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{4})[-/]([0-9]{2})[-/]([0-9]{2})$');                  -- yyyy-MM-dd, yyyy/MM/dd
        if m is not null and substr(s, 5, 1) = substr(s, 8, 1) then d := make_date(m[1]::int, m[2]::int, m[3]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{2})\.([0-9]{2})\.([0-9]{4})$');                      -- dd.MM.yyyy
        if m is not null then d := make_date(m[3]::int, m[2]::int, m[1]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{1,2})/([0-9]{1,2})/([0-9]{2})$');                    -- d/M/yy (00–49 = 20xx)
        if m is not null then d := make_date(case when m[3]::int <= 49 then 2000 else 1900 end + m[3]::int, m[2]::int, m[1]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{4})-([0-9]{2})-([0-9]{2}) ([0-9]{2}):([0-9]{2}):([0-9]{2})$');   -- yyyy-MM-dd HH:mm:ss
        if m is not null and m[4]::int <= 23 and m[5]::int <= 59 and m[6]::int <= 59 then d := make_date(m[1]::int, m[2]::int, m[3]::int); end if; end if;
      if d is null then m := regexp_match(s, '^([0-9]{2})/([0-9]{2})/([0-9]{4}) ([0-9]{2}):([0-9]{2}):([0-9]{2})$');   -- dd/MM/yyyy HH:mm:ss
        if m is not null and m[4]::int <= 23 and m[5]::int <= 59 and m[6]::int <= 59 then d := make_date(m[3]::int, m[2]::int, m[1]::int); end if; end if;
    exception when others then d := null;
    end;
    if d is null then
      n := public._imp_numtxt(s);
      if n is not null and n >= 1 and n < 2958466 then d := date '1899-12-30' + floor(n)::int;
      else return jsonb_build_object('iso', '', 'err', 'วันที่ "' || s || '" อ่านไม่ได้ (ใช้ dd/mm/yyyy หรือเลขวันที่ Excel)'); end if;
    end if;
  end if;
  y := extract(year from d)::int;
  if y > 2400 and y < 2700 then d := (d - interval '543 years')::date; bud := true; y := extract(year from d)::int; end if;
  if y < 1990 or y > 2100 then return jsonb_build_object('iso', '', 'err', 'ปี ' || y || ' ผิดปกติ'); end if;
  return jsonb_build_object('iso', to_char(d, 'YYYY-MM-DD'), 'bud', bud);
end $$;

-- คำเตือนแบบรวมกลุ่ม (เดิม: ImpCtx.W) / แถวที่อ่านไม่ผ่าน (เก็บ 300 รายการแรก) / นับตามกลุ่ม
create or replace function public._imp_w(wl jsonb, code text, msg text, rn int) returns jsonb language plpgsql immutable as $$
declare i int;
begin
  select o - 1 into i from jsonb_array_elements(wl) with ordinality a(e, o) where e->>'key' = code;
  if i is null then return wl || jsonb_build_array(jsonb_build_object('key', code, 'message', msg, 'count', 1, 'rows', jsonb_build_array(rn))); end if;
  return jsonb_set(jsonb_set(wl, array[i::text, 'count'], to_jsonb((wl->i->>'count')::int + 1)), array[i::text, 'rows'],
                   case when jsonb_array_length(wl->i->'rows') < 10 then (wl->i->'rows') || to_jsonb(rn) else wl->i->'rows' end);
end $$;
create or replace function public._imp_err(errs jsonb, rn int, msg text) returns jsonb language sql immutable as $$
  select case when jsonb_array_length(errs) < 300 then errs || jsonb_build_array(jsonb_build_object('row', rn, 'message', msg)) else errs end
$$;
create or replace function public._imp_inc(o jsonb, k text) returns jsonb language sql immutable as $$
  select jsonb_set(o, array[k], to_jsonb(coalesce((o->>k)::int, 0) + 1))
$$;
-- ชื่อบริษัทประกันที่พบ (จัดกลุ่มตาม NormKey เก็บรูปแบบที่พบ+จำนวน ตามลำดับที่พบ)
create or replace function public._imp_see(g jsonb, raw text) returns jsonb language plpgsql immutable as $$
declare k text := public._imp_key(raw); t text := public._imp_ws(raw); i int; j int;
begin
  if k = '' then return g; end if;
  select o - 1 into i from jsonb_array_elements(g) with ordinality a(e, o) where e->>'key' = k;
  if i is null then return g || jsonb_build_array(jsonb_build_object('key', k, 'variants', jsonb_build_array(jsonb_build_object('raw', t, 'count', 1)))); end if;
  select o - 1 into j from jsonb_array_elements(g->i->'variants') with ordinality a(e, o) where e->>'raw' = t;
  if j is null then return jsonb_set(g, array[i::text, 'variants'], (g->i->'variants') || jsonb_build_array(jsonb_build_object('raw', t, 'count', 1))); end if;
  return jsonb_set(g, array[i::text, 'variants', j::text, 'count'], to_jsonb((g->i->'variants'->j->>'count')::int + 1));
end $$;
-- ชื่อเซลส์ที่จับคู่ไม่ได้ (นับแถว + ทีมที่พบ)
create or replace function public._imp_miss(om jsonb, k text, raw text, p_team text) returns jsonb language plpgsql immutable as $$
declare i int;
begin
  select o - 1 into i from jsonb_array_elements(om) with ordinality a(e, o) where e->>'key' = k;
  if i is null then
    return om || jsonb_build_array(jsonb_build_object('key', k, 'name', raw, 'count', 1, 'teams', case when p_team is null then '[]'::jsonb else jsonb_build_array(p_team) end));
  end if;
  om := jsonb_set(om, array[i::text, 'count'], to_jsonb((om->i->>'count')::int + 1));
  if p_team is not null and not (om->i->'teams') @> to_jsonb(p_team) then om := jsonb_set(om, array[i::text, 'teams'], (om->i->'teams') || to_jsonb(p_team)); end if;
  return om;
end $$;

-- บัญชีใหม่ที่จะสร้าง (เดิม: newOwners[key] = (ชื่อ, ทีม) — ค่าล่าสุดทับ แต่คงลำดับเดิม)
create or replace function public._imp_newown(nw jsonb, own jsonb) returns jsonb language sql immutable as $$
  select case when exists (select 1 from jsonb_array_elements(nw) e where e->>'key' = own->>'new')
    then (select jsonb_agg(case when e->>'key' = own->>'new' then jsonb_build_object('key', own->>'new', 'name', own->>'name', 'team', own->>'team') else e end order by o)
          from jsonb_array_elements(nw) with ordinality a(e, o))
    else nw || jsonb_build_array(jsonb_build_object('key', own->>'new', 'name', own->>'name', 'team', own->>'team')) end
$$;
create or replace function public._imp_uj(x public.profiles) returns jsonb language sql immutable as $$
  select jsonb_build_object('uid', x.id, 'username', x.username, 'name', x.name, 'team', x.team)
$$;
create or replace function public._imp_team_mgr(p_team text) returns public.profiles language sql stable security definer set search_path = public, pg_temp as $$
  select * from public.profiles where role = 'M' and team = p_team and not pending and active order by created_at, username limit 1
$$;
-- หาเจ้าของจากชื่อเซลส์ (เดิม: ResolveOwner) คืน ผู้ใช้ / {"new": key} (สร้างบัญชีรอเปิดใช้) / null (จับคู่ไม่ได้)
create or replace function public._imp_find_owner(omap jsonb, raw text, p_team text) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare k text := public._imp_name(raw); dec text := omap ->> public._imp_name(raw); sv text; x public.profiles; n int;
begin
  if dec = '__manager__' then
    x := public._imp_team_mgr(p_team); if x.id is not null then return public._imp_uj(x); end if;
  elsif dec = '__new__' and p_team is not null and raw <> '' then
    return jsonb_build_object('new', k || '|' || public._imp_team(p_team), 'name', raw, 'team', p_team);
  elsif coalesce(dec, '') <> '' then
    select * into x from public.profiles z where z.username = dec and not z.pending and public._team_role(z.role) and (p_team is null or z.team = p_team);
    if found then return public._imp_uj(x); end if;
  end if;
  if coalesce(dec, '') = '' then
    if p_team is not null then select value into sv from public.import_owner_map where key = k || '|' || public._imp_team(p_team); end if;
    if sv is null then select value into sv from public.import_owner_map where key = k; end if;
    if sv = '__manager__' then
      x := public._imp_team_mgr(p_team); if x.id is not null then return public._imp_uj(x); end if;
    elsif sv is not null then
      if p_team is not null then select * into x from public.profiles z where z.username = sv and not z.pending and public._team_role(z.role) and z.team = p_team;
      else select * into x from public.profiles z where z.username = sv and not z.pending; end if;
      if found then return public._imp_uj(x); end if;
    end if;
    select count(*) into n from public.profiles z where not z.pending and public._team_role(z.role) and z.team is not null and public._imp_name(z.name) = k and (p_team is null or z.team = p_team);
    if n = 1 then
      select * into x from public.profiles z where not z.pending and public._team_role(z.role) and z.team is not null and public._imp_name(z.name) = k and (p_team is null or z.team = p_team);
      return public._imp_uj(x);
    end if;
  end if;
  return null;
end $$;
-- ชื่อบริษัทประกัน (เดิม: ResolveIns) คืน {"un": ต้องให้ผู้ใช้ยืนยัน, "v": ชื่อ ("" = ไม่ระบุ)}
create or replace function public._imp_ins(imap jsonb, k text) returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v text; hit text;
begin
  if imap ? k and jsonb_typeof(imap->k) <> 'null' then v := imap ->> k;
  else
    select value into v from public.import_ins_alias where key = k;
    if not found then
      select name into hit from public.insurers where public._imp_key(name) = k order by ord, name limit 1;
      if found then return jsonb_build_object('un', false, 'v', hit); end if;
    end if;
  end if;
  if v is null then return jsonb_build_object('un', true); end if;
  if v = '__none__' then return jsonb_build_object('un', false, 'v', ''); end if;
  v := public._imp_ws(v);
  if char_length(v) < 1 or char_length(v) > 40 or v ~ '[[:cntrl:]<>"]' then return jsonb_build_object('un', true); end if;
  return jsonb_build_object('un', false, 'v', coalesce((select name from public.insurers where public._imp_key(name) = public._imp_key(v) order by ord, name limit 1), v));
end $$;

-- ================= ตรวจข้อมูล (dry run; ไม่เขียนข้อมูลใดๆ) เดิม: AnalyzeImport =================
create or replace function public._imp_analyze(r jsonb, sh jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
#variable_conflict use_column
declare
  v_kind text := coalesce(r->>'kind', ''); dup_mode text; map jsonb; omap jsonb; imap jsonb; hr int; yr int; metric text; actual boolean;
  blocking text[] := '{}'; fixw jsonb := '[]'; wl jsonb := '[]'; errs jsonb := '[]'; err_total int := 0;
  n_read int := 0; n_valid int := 0; dup_existing int := 0; dup_skipped int := 0; dup_rejected int := 0; in_file_dup int := 0; ins_auto int := 0; totals_skipped int := 0;
  by_team jsonb := '{}'; by_prod jsonb := '{}'; by_status jsonb := '{}'; by_prob jsonb := '{}'; year_mis jsonb := '{}';
  om jsonb := '[]'; newown jsonb := '[]'; insg jsonb := '[]'; insfinal jsonb := '{}'; unres_ins jsonb := '[]'; unres_own jsonb := '[]';
  new_ins text[] := '{}'; mismatch text[] := '{}'; tmp jsonb := '[]'; newp jsonb := '[]'; updp jsonb := '[]'; ops jsonb := '[]';
  rw jsonb; ro jsonb; rn int; tr public.teams; f text; lbl text; c_team text; c_company text; c_products text; c_status text; c_sales text; c_eff text;
  c_month text; c_members text; c_est text; c_comm text; c_prob text; c_quot text; c_ins text; c_remark text; c_member text; c_product text; c_biz text; c_annual text;
  cms text[]; file_year int := 0; team_raw text; company_raw text; prod text; stt text; sales_raw text; dt jsonb; iso text; month_txt text; v_month text;
  members int; mv numeric; est numeric; ev numeric; cp numeric; cv numeric; prob numeric; ptxt text; pc jsonb; qs jsonb; qt text; q text; ins_raw text;
  remark text; own jsonb; t jsonb; g jsonb; res jsonb; top text; sug text; ex_map jsonb; dkey text; seen jsonb := '{}'; quotes jsonb; ins text; np jsonb;
  old public.prospects; m_sales text; m_owner uuid; v_quot text[]; i int; mi int;
  last_team text := ''; last_prod text := ''; last_member text := ''; labels text[]; vals jsonb; tm text; prod_t text; mem_t text; biz_raw text; biz text;
  nums numeric[]; bad boolean; dv numeric; seen_keys text[] := '{}'; arr numeric[]; av numeric; diff numeric; u0 jsonb; tmr public.teams; o jsonb;
  dh record; fh jsonb; cn text; dhist text; co_seen jsonb := '{}'; dup_blocked int := 0;
  cur_arr numeric[]; cur_val numeric; has_data boolean; ex_found boolean; is_upd boolean; ok_member boolean; prod_list text[] := case when v_kind = 'prospect' then public._p_products() else public._bgt_products() end;
begin
  dup_mode := case when r->>'dupMode' in ('update', 'reject') then r->>'dupMode' else 'skip' end;
  if v_kind not in ('prospect', 'target', 'actual') then
    return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', jsonb_build_array('ชนิดข้อมูลที่นำเข้าไม่ถูกต้อง'));
  end if;
  if sh is null or jsonb_typeof(sh) <> 'object' then return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', jsonb_build_array('ไม่พบ Sheet ที่เลือก')); end if;
  if coalesce((sh->>'error')::boolean, false) then return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', jsonb_build_array('อ่าน Sheet นี้ไม่ได้ (โครงสร้างไฟล์ผิดปกติ)')); end if;
  hr := public._try_int(r->>'headerRow');
  if hr is null or hr < 1 or hr > 1000 or not coalesce((sh->>'hdr')::boolean, false) then
    return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', jsonb_build_array('ระบุแถวหัวตารางไม่ถูกต้อง (แถวนั้นว่าง/ไม่มี)'));
  end if;
  map := case when jsonb_typeof(r->'mapping') = 'object' then r->'mapping' else '{}' end;
  omap := case when jsonb_typeof(r->'ownerMap') = 'object' then r->'ownerMap' else '{}' end;
  imap := case when jsonb_typeof(r->'insurerMap') = 'object' then r->'insurerMap' else '{}' end;
  yr := coalesce(public._try_int(r->>'year'), 0);

  if v_kind = 'prospect' then
    foreach f in array array['team:Team', 'company:Company', 'products:Products', 'status:Status', 'sales:Sales', 'probability:% Probability'] loop
      if public._imp_col(map, split_part(f, ':', 1)) is null then blocking := blocking || ('ยังไม่ได้แมปคอลัมน์ "' || split_part(f, ':', 2) || '"'); end if;
    end loop;
    if cardinality(blocking) > 0 then return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'blocking', to_jsonb(blocking)); end if;
    c_team := public._imp_col(map, 'team'); c_company := public._imp_col(map, 'company'); c_products := public._imp_col(map, 'products');
    c_status := public._imp_col(map, 'status'); c_sales := public._imp_col(map, 'sales'); c_eff := public._imp_col(map, 'effDate'); c_month := public._imp_col(map, 'month');
    c_members := public._imp_col(map, 'members'); c_est := public._imp_col(map, 'estPremium'); c_comm := public._imp_col(map, 'commPct');
    c_prob := public._imp_col(map, 'probability'); c_quot := public._imp_col(map, 'insurerQuot'); c_ins := public._imp_col(map, 'insurer'); c_remark := public._imp_col(map, 'remark');
    -- ปีของไฟล์ (เลข 202x/203x ตัวแรกที่พบในแถวก่อนหัวตาราง)
    select (regexp_match(public._imp_txt(e), '(?:^|[^0-9])(20[2-3][0-9])(?:[^0-9]|$)'))[1]::int into file_year
      from jsonb_array_elements(coalesce(sh->'pre', '[]')) with ordinality a(e, o) where public._imp_txt(e) ~ '(?:^|[^0-9])20[2-3][0-9](?:[^0-9]|$)' order by o limit 1;
    file_year := coalesce(file_year, 0);
    for rw in select e from jsonb_array_elements(coalesce(sh->'rows', '[]')) e loop
      rn := (rw->>0)::int; ro := rw->1;
      if rn <= hr then continue; end if;
      team_raw := public._imp_txt(ro->c_team); company_raw := public._imp_ws(public._imp_txt(ro->c_company));
      if team_raw = '' then
        if company_raw <> '' then n_read := n_read + 1; err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่มีค่าในคอลัมน์ Team (ข้ามแถว)'); end if;
        continue;
      end if;
      n_read := n_read + 1;
      select * into tr from public.teams x where public._imp_team(x.name) = public._imp_team(team_raw) order by x.ord, x.name limit 1;
      if not found then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่รู้จักทีม "' || team_raw || '"'); continue; end if;
      if not tr.active then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ทีม ' || tr.name || ' ถูกปิดใช้งาน'); continue; end if;
      if team_raw <> tr.name then wl := public._imp_w(wl, 'team_norm|' || team_raw, 'ทีม "' || team_raw || '" ถูกรวมเข้าเป็น ' || tr.name, rn); end if;
      if company_raw = '' or char_length(company_raw) > 200 then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ชื่อบริษัทว่าง/ยาวเกิน 200 ตัวอักษร'); continue; end if;
      prod := public._imp_canon(public._imp_txt(ro->c_products), prod_list);
      if prod is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Products "' || public._imp_txt(ro->c_products) || '" ไม่อยู่ในรายการ (Group EB / CO-OP / IL / Family Club)'); continue; end if;
      stt := public._imp_canon(public._imp_txt(ro->c_status), array['New Business', 'Renew Business']);
      if stt is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Status "' || public._imp_txt(ro->c_status) || '" ต้องเป็น New Business หรือ Renew Business'); continue; end if;
      sales_raw := public._imp_ws(public._imp_txt(ro->c_sales));
      dt := public._imp_date(case when c_eff is null then null else ro->c_eff end);
      if dt->>'err' is not null then err_total := err_total + 1; errs := public._imp_err(errs, rn, dt->>'err'); continue; end if;
      if coalesce((dt->>'bud')::boolean, false) then wl := public._imp_w(wl, 'buddhist', 'พบปี พ.ศ. ในวันที่ → แปลงเป็น ค.ศ. (ลบ 543)', rn); end if;
      iso := dt->>'iso';
      if iso <> '' and file_year > 0 and substr(iso, 1, 4)::int <> file_year then year_mis := public._imp_inc(year_mis, substr(iso, 1, 4)); end if;
      month_txt := case when c_month is null then '' else public._imp_txt(ro->c_month) end;
      if c_month is not null and month_txt = '' then wl := public._imp_w(wl, 'month_blank', 'คอลัมน์ Month ว่าง (ระบบคำนวณจาก Eff. Date แทน — ไม่ใช้ค่าในคอลัมน์นี้)', rn);
      elsif upper(month_txt) = 'TBA' then wl := public._imp_w(wl, 'month_tba', 'Month = TBA', rn); end if;
      v_month := case when iso <> '' then substr(iso, 6, 2)::int::text else 'TBA' end;
      if iso = '' then wl := public._imp_w(wl, 'no_date', 'ไม่มี Eff. Date → Month = TBA', rn); end if;
      members := 0;
      if c_members is not null then
        mv := public._imp_num(ro->c_members);
        if mv is not null then
          if mv < 0 or mv > 1000000 or mv <> floor(mv) then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Member ต้องเป็นจำนวนเต็ม ≥ 0'); continue; end if;
          members := mv::int;
        elsif public._imp_txt(ro->c_members) <> '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Member ไม่ใช่ตัวเลข'); continue; end if;
      end if;
      est := 0;
      if c_est is not null then
        ev := public._imp_num(ro->c_est);
        if ev is null then
          if public._imp_txt(ro->c_est) <> '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'EST Premium ไม่ใช่ตัวเลข'); continue; end if;
          wl := public._imp_w(wl, 'prem_blank', 'EST Premium ว่าง → 0', rn);
        elsif ev < 0 or ev > 1000000000 then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'EST Premium ต้องอยู่ระหว่าง 0 – 1,000,000,000'); continue;
        else est := ev; end if;
      end if;
      cp := 0;
      if c_comm is not null then
        cv := public._imp_num(ro->c_comm);
        if cv is null then
          if public._imp_txt(ro->c_comm) <> '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Comm. % ไม่ใช่ตัวเลข'); continue; end if;
        else
          cp := cv;
          if cp > 1 then cp := cp / 100; wl := public._imp_w(wl, 'comm_gt1', 'Comm. % มีค่า > 1 → หาร 100 (ตีความว่าเป็นเปอร์เซ็นต์)', rn); end if;
          if cp < 0 or cp > 1 then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Comm. % ต้องอยู่ระหว่าง 0–100%'); continue; end if;
        end if;
      end if;
      pc := ro->c_prob; ptxt := public._imp_txt(pc);
      if ptxt = '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, '% Probability ว่าง'); continue; end if;
      if jsonb_typeof(pc) = 'number' then prob := (pc #>> '{}')::numeric; if prob > 1 then prob := prob / 100; end if;
      else
        prob := public._imp_numtxt(regexp_replace(ptxt, '%+$', ''));
        if prob is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, '% Probability "' || ptxt || '" อ่านไม่ได้'); continue; end if;
        if position('%' in ptxt) > 0 or prob > 1 then prob := prob / 100; end if;
      end if;
      prob := public._rnd(prob, 4);
      if not prob = any (array[0, 0.25, 0.5, 0.75, 1]::numeric[]) then
        err_total := err_total + 1; errs := public._imp_err(errs, rn, '% Probability ' || trim_scale(round(prob * 100, 2))::text || '% ต้องเป็น 0/25/50/75/100'); continue;
      end if;
      qs := '[]';
      if c_quot is not null then
        qt := public._imp_txt(ro->c_quot);
        if position('/' in qt) > 0 then wl := public._imp_w(wl, 'quote_split', 'Insurer-Quotations มีหลายบริษัทคั่นด้วย "/" → แยกเป็นหลายบริษัท', rn); end if;
        for q in select x from regexp_split_to_table(qt, '[,;\n\r/]') x loop
          if public._imp_ws(q) <> '' then qs := qs || to_jsonb(public._imp_ws(q)); insg := public._imp_see(insg, q); end if;
        end loop;
      end if;
      ins_raw := '';
      if c_ins is not null then ins_raw := public._imp_ws(public._imp_txt(ro->c_ins)); if ins_raw <> '' then insg := public._imp_see(insg, ins_raw); end if; end if;
      remark := case when c_remark is null then '' else public._imp_txt(ro->c_remark) end;
      if char_length(remark) > 1000 then remark := left(remark, 1000); wl := public._imp_w(wl, 'remark_cut', 'Remark ยาวเกิน 1,000 ตัวอักษร → ตัดเหลือ 1,000', rn); end if;
      own := public._imp_find_owner(omap, sales_raw, tr.name);
      if own is null then
        om := public._imp_miss(om, public._imp_name(sales_raw), sales_raw, tr.name);
        if lower(sales_raw) = 'special' then wl := public._imp_w(wl, 'special', 'Sales = "Special" ไม่ใช่ชื่อคน — ต้องเลือกเจ้าของดีล', rn); end if;
      elsif own ? 'new' then newown := public._imp_newown(newown, own);
      end if;
      tmp := tmp || jsonb_build_array(jsonb_build_object('row', rn, 'team', tr.name, 'company', company_raw, 'product', prod, 'status', stt, 'salesRaw', sales_raw,
        'eff', iso, 'month', v_month, 'members', members, 'est', est, 'comm', cp, 'prob', prob, 'remark', remark, 'qraw', qs, 'insRaw', ins_raw,
        'owner', case when own is null or own ? 'new' then null else own end, 'newKey', case when own ? 'new' then own->>'new' end));
    end loop;
    n_valid := jsonb_array_length(tmp);
    for t in select e from jsonb_array_elements(tmp) e loop
      by_team := public._imp_inc(by_team, t->>'team'); by_prod := public._imp_inc(by_prod, t->>'product'); by_status := public._imp_inc(by_status, t->>'status');
      by_prob := public._imp_inc(by_prob, trim_scale(round((t->>'prob')::numeric * 100))::text || '%');
    end loop;
    if year_mis <> '{}' then
      fixw := fixw || jsonb_build_array(jsonb_build_object('code', 'year_mismatch',
        'message', 'ไฟล์ระบุปี ' || file_year || ' แต่ Eff. Date ของ ' || (select sum(value::int) from jsonb_each_text(year_mis)) || ' แถวเป็นปี '
                   || (select string_agg(key, ', ' order by key::int) from jsonb_each_text(year_mis)) || ' — ตรวจดูว่าตั้งใจหรือไม่ (เตือนครั้งเดียว ไม่บล็อก)',
        'count', (select sum(value::int) from jsonb_each_text(year_mis)), 'rows', '[]'::jsonb));
    end if;
    -- ชื่อบริษัทประกัน: จัดกลุ่มที่พบมากก่อน
    for g in select e from jsonb_array_elements(insg) with ordinality a(e, o)
             order by (select sum((v->>'count')::int) from jsonb_array_elements(e->'variants') v) desc, o loop
      res := public._imp_ins(imap, g->>'key');
      if not (res->>'un')::boolean then
        insfinal := insfinal || jsonb_build_object(g->>'key', res->>'v');
        if res->>'v' <> '' and not exists (select 1 from public.insurers where name = res->>'v') then new_ins := new_ins || (res->>'v'); end if;
        if res->>'v' <> '' and exists (select 1 from jsonb_array_elements(g->'variants') v where v->>'raw' <> res->>'v') then ins_auto := ins_auto + 1; end if;
        continue;
      end if;
      select v->>'raw' into top from jsonb_array_elements(g->'variants') with ordinality a(v, o) order by (v->>'count')::int desc, o limit 1;
      select name into sug from public.insurers x where x.name <> 'OTHER' and char_length(g->>'key') >= 3
        and (position(g->>'key' in public._imp_key(x.name)) > 0 or position(public._imp_key(x.name) in g->>'key') > 0) order by x.ord, x.name limit 1;
      if not found then sug := null; end if;
      unres_ins := unres_ins || jsonb_build_array(jsonb_build_object('key', g->>'key',
        'count', (select sum((v->>'count')::int) from jsonb_array_elements(g->'variants') v),
        'variants', (select jsonb_agg(v order by (v->>'count')::int desc, o) from jsonb_array_elements(g->'variants') with ordinality a(v, o)),
        'suggest', sug, 'useFile', top));
    end loop;
    if jsonb_array_length(unres_ins) > 0 then blocking := blocking || ('มีชื่อบริษัทประกันที่ต้องยืนยัน ' || jsonb_array_length(unres_ins) || ' ชื่อ (ขั้นตรวจข้อมูล)'); end if;
    for o in select e from jsonb_array_elements(om) with ordinality a(e, i2) order by (e->>'count')::int desc, i2 loop
      unres_own := unres_own || jsonb_build_array(jsonb_build_object('key', o->>'key', 'name', o->>'name', 'count', (o->>'count')::int,
        'teams', (select coalesce(jsonb_agg(x order by x), '[]') from jsonb_array_elements_text(o->'teams') x),
        'suggestions', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'team', x.team, 'role', x.role, 'active', x.active) order by x.team, x.username)
                        from public.profiles x where not x.pending and public._team_role(x.role) and x.team is not null and (o->'teams') @> to_jsonb(x.team)), '[]')));
    end loop;
    if jsonb_array_length(unres_own) > 0 then
      blocking := blocking || ('มีชื่อเซลส์ที่ยังจับคู่ไม่ได้ ' || (select sum((e->>'count')::int) from jsonb_array_elements(om) e) || ' แถว (' || jsonb_array_length(unres_own)
                               || ' ชื่อ) — ต้องเลือกเจ้าของก่อนยืนยัน (ห้ามนำเข้าดีลที่ไม่มีเจ้าของ)');
    end if;
    -- ดีลซ้ำ: บริษัท (ไม่สนช่องว่าง/ตัวพิมพ์) + ทีม + Product + Status + Eff. Date
    select coalesce(jsonb_object_agg(k, id), '{}') into ex_map from (
      select distinct on (k) k, id from (select public._imp_name(company) || '|' || team || '|' || products || '|' || status || '|' || coalesce(to_char(eff_date, 'YYYY-MM-DD'), '') k, id, seq
                                         from public.prospects) z order by k, seq) z2;
    for t in select e from jsonb_array_elements(tmp) e loop
      select coalesce(jsonb_agg(x order by o), '[]') into quotes from (
        select distinct on (x) x, o from (select insfinal ->> public._imp_key(q2) x, o from jsonb_array_elements_text(t->'qraw') with ordinality a(q2, o)) z
        where x is not null and x <> '' order by x, o) z3;
      ins := case when t->>'insRaw' = '' then null else nullif(coalesce(insfinal ->> public._imp_key(t->>'insRaw'), ''), '') end;
      if (t->>'prob')::numeric = 1 and ins is null then wl := public._imp_w(wl, 'won_no_insurer', 'ดีล Won (100%) ที่ไม่มี Insurer ที่ปิดการขาย — นำเข้าได้ แต่ควรเติมภายหลัง', (t->>'row')::int); end if;
      dkey := public._imp_name(t->>'company') || '|' || (t->>'team') || '|' || (t->>'product') || '|' || (t->>'status') || '|' || (t->>'eff');
      seen := public._imp_inc(seen, dkey); if (seen->>dkey)::int = 2 then in_file_dup := in_file_dup + 1; end if;
      np := jsonb_build_object('row', t->'row', 'team', t->'team', 'month', t->'month', 'company', t->'company', 'products', t->'product', 'status', t->'status',
        'sales', coalesce(t->'owner'->>'name', t->>'salesRaw'), 'eff', t->'eff', 'members', t->'members', 'est', t->'est', 'comm', t->'comm', 'quot', quotes,
        'prob', t->'prob', 'remark', t->'remark', 'insurer', ins, 'ownerId', t->'owner'->'uid', 'newKey', t->'newKey');
      if ex_map ? dkey then
        dup_existing := dup_existing + 1;
        if dup_mode = 'skip' then dup_skipped := dup_skipped + 1; continue; end if;
        if dup_mode = 'reject' then dup_rejected := dup_rejected + 1; err_total := err_total + 1; errs := public._imp_err(errs, (t->>'row')::int, 'ซ้ำกับดีลที่มีอยู่แล้ว (โหมดปฏิเสธ)'); continue; end if;
        select * into old from public.prospects where id = ex_map->>dkey;
        m_sales := coalesce(t->'owner'->>'name', old.sales); m_owner := coalesce((t->'owner'->>'uid')::uuid, old.owner_id);
        select coalesce(array_agg(x order by o), '{}') into v_quot from jsonb_array_elements_text(quotes) with ordinality a(x, o);
        if np->>'month' = old.month and (np->>'members')::int = old.members and (np->>'est')::numeric = old.est_premium and (np->>'comm')::numeric = old.comm_pct
           and v_quot = old.insurer_quot and (np->>'prob')::numeric = old.probability and np->>'remark' = old.remark and ins is not distinct from old.insurer
           and m_owner is not distinct from old.owner_id then
          dup_skipped := dup_skipped + 1; continue;
        end if;
        updp := updp || jsonb_build_array(np || jsonb_build_object('id', old.id, 'sales', m_sales, 'ownerId', m_owner));
        continue;
      end if;
      -- กฎบล็อกบริษัทซ้ำข้ามทีม (เหมือนหน้าจอเพิ่มดีล): บริษัทเดียวกันอยู่กับทีมอื่นและดีลนั้นยังไม่ Lose (0%) -> นำเข้าไม่ได้
      -- ตรวจทั้งดีลที่มีอยู่แล้ว และแถวก่อนหน้าในไฟล์เดียวกัน / ทีมเดียวกันหรือดีลที่ Lose แล้ว = เตือน และบันทึกในประวัติดีลว่ารับทราบ
      -- ทีมอื่นเห็นเฉพาะ ทีม ผู้ดูแล สถานะ (เท่ากับที่หน้าจอเพิ่มดีลแสดง)
      select d.team, d.sales, d.probability into dh from public._dup_find(t->>'company', '', '', null) d
        where d.team <> t->>'team' and d.probability <> 0 order by d.seq limit 1;
      if found then
        dup_blocked := dup_blocked + 1; err_total := err_total + 1;
        errs := public._imp_err(errs, (t->>'row')::int, 'บริษัทนี้มีดีลของทีม ' || dh.team || ' (ผู้ดูแล ' || dh.sales || ', สถานะ ' || public._stage(dh.probability)
                                || ') ที่ยังไม่ Lose — นำเข้าไม่ได้ (กฎบริษัทซ้ำข้ามทีม)');
        continue;
      end if;
      cn := public._norm_co(t->>'company');
      if char_length(cn) >= 3 then
        select e into fh from jsonb_array_elements(coalesce(co_seen->cn, '[]')) e where e->>'team' <> t->>'team' and (e->>'prob')::numeric <> 0 limit 1;
        if found then
          dup_blocked := dup_blocked + 1; err_total := err_total + 1;
          errs := public._imp_err(errs, (t->>'row')::int, 'ซ้ำกับแถว ' || (fh->>'row') || ' ในไฟล์นี้ (ทีม ' || (fh->>'team') || ') ที่ยังไม่ Lose — นำเข้าไม่ได้ (กฎบริษัทซ้ำข้ามทีม)');
          continue;
        end if;
        select string_agg(x, '; ' order by n) into dhist from (
          select x, row_number() over (order by g, sq) n from (
            select 1 g, d.seq sq, d.team || ' (' || d.sales || ')' x from public._dup_find(t->>'company', '', '', null) d
            union all select 2, o2, (e->>'team') || ' (' || (e->>'sales') || ')' from jsonb_array_elements(coalesce(co_seen->cn, '[]')) with ordinality a(e, o2)) z) z2
          where n <= 5;
        if dhist is not null then
          wl := public._imp_w(wl, 'dup_company', 'บริษัทซ้ำกับดีลของทีมเดียวกันหรือดีลที่ Lose แล้ว — นำเข้าได้ (บันทึกในประวัติดีลว่ารับทราบ)', (t->>'row')::int);
          np := np || jsonb_build_object('dupHist', 'นำเข้าโดยรับทราบว่าบริษัทซ้ำกับรายการที่มีอยู่: ' || dhist);
        end if;
        co_seen := co_seen || jsonb_build_object(cn, coalesce(co_seen->cn, '[]') || jsonb_build_array(jsonb_build_object('row', t->'row', 'team', t->'team', 'prob', t->'prob', 'sales', np->'sales')));
      end if;
      newp := newp || jsonb_build_array(np);
    end loop;
    if dup_blocked > 0 then
      fixw := fixw || jsonb_build_array(jsonb_build_object('code', 'dup_blocked', 'message', 'บริษัทซ้ำกับดีลของทีมอื่นที่ยังไม่ Lose ' || dup_blocked || ' แถว — นำเข้าไม่ได้ (กฎบริษัทซ้ำข้ามทีม เหมือนหน้าจอเพิ่มดีล) ดูรายการในแถวที่อ่านไม่ผ่าน',
                                                         'count', dup_blocked, 'rows', '[]'::jsonb));
    end if;
    if dup_rejected > 0 then blocking := blocking || ('โหมด "ปฏิเสธ": พบดีลซ้ำ ' || dup_rejected || ' แถว — เปลี่ยนเป็น ข้าม/อัปเดต หรือแก้ไฟล์ก่อน'); end if;
    if in_file_dup > 0 then
      fixw := fixw || jsonb_build_array(jsonb_build_object('code', 'dup_in_file', 'message', 'พบ ' || in_file_dup || ' กลุ่มดีลที่ซ้ำกันภายในไฟล์เอง (บริษัท+ทีม+Product+Status+Eff. Date เหมือนกัน) — นำเข้าตามที่มีในไฟล์',
                                                         'count', in_file_dup, 'rows', '[]'::jsonb));
    end if;
  else
    -- ===== Budget: Target / Actual =====
    actual := v_kind = 'actual'; metric := case when r->>'metric' = 'comm' then 'comm' else 'prem' end;
    if yr < 2024 or yr > 2040 then blocking := blocking || 'ต้องระบุปี (2024–2040)'::text; end if;
    if coalesce(r->>'metric', '') not in ('prem', 'comm') then blocking := blocking || 'ต้องเลือกว่าไฟล์นี้เป็น Premium หรือ Commission'::text; end if;
    if actual and public._imp_col(map, 'member') is null then blocking := blocking || 'ยังไม่ได้แมปคอลัมน์ ชื่อเซลส์/สมาชิก'::text;
    elsif not actual and public._imp_col(map, 'team') is null then blocking := blocking || 'ยังไม่ได้แมปคอลัมน์ Team'::text; end if;
    if public._imp_col(map, 'product') is null then blocking := blocking || 'ยังไม่ได้แมปคอลัมน์ Product'::text; end if;
    if public._imp_col(map, 'biz') is null then blocking := blocking || 'ยังไม่ได้แมปคอลัมน์ Business Type (NB/RW)'::text; end if;
    for mi in 1 .. 12 loop
      if public._imp_col(map, 'm' || mi) is null then blocking := blocking || ('ยังไม่ได้แมปคอลัมน์เดือนที่ ' || mi || ' (Jan–Dec ต้องครบ 12 เดือน)'); exit; end if;
    end loop;
    if cardinality(blocking) > 0 then return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'metric', metric, 'year', yr, 'blocking', to_jsonb(blocking)); end if;
    c_team := public._imp_col(map, 'team'); c_member := public._imp_col(map, 'member'); c_product := public._imp_col(map, 'product'); c_biz := public._imp_col(map, 'biz');
    c_annual := public._imp_col(map, 'annual');
    select array_agg(public._imp_col(map, 'm' || x) order by x) into cms from generate_series(1, 12) x;
    for rw in select e from jsonb_array_elements(coalesce(sh->'rows', '[]')) e loop
      rn := (rw->>0)::int; ro := rw->1;
      if rn <= hr then continue; end if;
      labels := array[public._imp_txt(ro->c_team), public._imp_txt(ro->c_member), public._imp_txt(ro->c_product), public._imp_txt(ro->c_biz)];
      if (select bool_and(x = '') from unnest(labels) x) and (select bool_and(public._imp_txt(ro->x) = '') from unnest(cms) x) then continue; end if;
      if exists (select 1 from unnest(labels) x where lower(x) like '%total%' or x like '%รวม%' or lower(x) like '%grand%') then totals_skipped := totals_skipped + 1; continue; end if;
      tm := labels[1]; if tm = '' then tm := last_team; else last_team := tm; end if;
      prod_t := labels[3]; if prod_t = '' then prod_t := last_prod; else last_prod := prod_t; end if;
      mem_t := labels[2]; if mem_t = '' then mem_t := last_member; else last_member := mem_t; end if;
      n_read := n_read + 1;
      biz_raw := public._imp_key(labels[4]);
      biz := case when biz_raw in ('NB', 'NEW', 'NEW BUSINESS') then 'NB' when biz_raw in ('RW', 'RENEW', 'RENEWAL', 'RENEW BUSINESS') then 'RW' end;
      if biz is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Business Type "' || labels[4] || '" ต้องเป็น NB หรือ RW'); continue; end if;
      prod := public._imp_canon(prod_t, prod_list);
      if prod is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Product "' || prod_t || '" ไม่อยู่ในรายการ (' || array_to_string(prod_list, ' / ') || ')'); continue; end if;
      tr := null;
      if tm <> '' then select * into tr from public.teams x where public._imp_team(x.name) = public._imp_team(tm) order by x.ord, x.name limit 1; end if;
      if tm <> '' and tr.name is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่รู้จักทีม "' || tm || '"'); continue; end if;
      if not actual and tr.name is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่มีชื่อทีม'); continue; end if;
      if tr.name is not null and tm <> tr.name then wl := public._imp_w(wl, 'team_norm|' || tm, 'ทีม "' || tm || '" ถูกรวมเข้าเป็น ' || tr.name, rn); end if;
      if tr.name is not null and tr.product <> prod then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Product ' || prod || ' ไม่ตรงกับ Product ของทีม ' || tr.name || ' (' || tr.product || ')'); continue; end if;
      nums := array_fill(null::numeric, array[12]); bad := false;
      for i in 1 .. 12 loop
        if public._imp_txt(ro->cms[i]) = '' then continue; end if;
        dv := public._imp_num(ro->cms[i]);
        if dv is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ค่าเดือนที่ ' || i || ' ("' || public._imp_txt(ro->cms[i]) || '") ไม่ใช่ตัวเลข'); bad := true; exit; end if;
        if dv > 100000000000 or dv < (case when actual then -100000000000 else 0 end) then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ค่าเดือนที่ ' || i || ' อยู่นอกช่วงที่รับได้'); bad := true; exit; end if;
        nums[i] := dv;
      end loop;
      if bad then continue; end if;
      if not actual then
        if (tr.name || '|' || prod || '|' || biz) = any (seen_keys) then
          err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ซ้ำกับแถวก่อนหน้าในไฟล์ (' || tr.name || ' / ' || prod || ' / ' || biz || ')'); continue;
        end if;
        seen_keys := seen_keys || (tr.name || '|' || prod || '|' || biz);
        select array_agg(coalesce(x, 0) order by o) into arr from unnest(nums) with ordinality a(x, o);
        if c_annual is not null then
          av := public._imp_num(ro->c_annual);
          if av is not null then
            diff := av - public._arr_sum(arr);
            if abs(diff) > 0.5 then
              wl := public._imp_w(wl, 'annual_mismatch', 'Annual ≠ ผลรวม 12 เดือน (ค่าเริ่มต้น: ยึดตัวเลขรายเดือน — เลือกยึด Annual ได้ที่ตัวเลือก)', rn);
              mismatch := mismatch || (tr.name || '/' || prod || '/' || biz || ': รวมเดือน ' || public._n0(public._arr_sum(arr)) || ' vs Annual ' || public._n0(av) || ' (ต่าง ' || public._n0(diff) || ')');
              if r->>'annualMode' = 'annual' then arr[12] := arr[12] + diff; end if;
            end if;
          end if;
        end if;
        ops := ops || jsonb_build_array(jsonb_build_object('row', rn, 'team', tr.name, 'product', prod, 'biz', biz, 'vals', to_jsonb(arr)));
      else
        if mem_t = '' then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่มีชื่อเซลส์'); continue; end if;
        u0 := public._imp_find_owner(omap, mem_t, tr.name);
        if u0 is null then om := public._imp_miss(om, public._imp_name(mem_t), mem_t, tr.name); continue; end if;
        if u0 ? 'new' then newown := public._imp_newown(newown, u0); continue; end if;   -- (เดิม: บัญชีใหม่สร้างเฉพาะตอนนำเข้า Prospect — แถวนี้ไม่ถูกนำเข้า)
        tmr := tr;
        if tmr.name is null then select * into tmr from public.teams where name = u0->>'team'; end if;
        if tmr.name is null then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'ไม่พบทีมของเซลส์'); continue; end if;
        if tmr.product <> prod then err_total := err_total + 1; errs := public._imp_err(errs, rn, 'Product ' || prod || ' ไม่ตรงกับทีม ' || tmr.name || ' (' || tmr.product || ')'); continue; end if;
        for i in 1 .. 12 loop
          if nums[i] is null then continue; end if;
          if not exists (select 1 from public._bgt_members_of(tmr.name, yr, i) x where x.id = (u0->>'uid')::uuid) then
            wl := public._imp_w(wl, 'not_member', 'มีเซลส์ที่ไม่ได้เป็นสมาชิกทีมนั้นในเดือนที่นำเข้า (ยังนำเข้าให้)', rn);
          end if;
          ops := ops || jsonb_build_array(jsonb_build_object('row', rn, 'team', tmr.name, 'product', prod, 'biz', biz, 'uid', u0->'uid', 'month', i, 'val', nums[i]));
        end loop;
      end if;
    end loop;
    for o in select e from jsonb_array_elements(om) with ordinality a(e, i2) order by (e->>'count')::int desc, i2 loop
      unres_own := unres_own || jsonb_build_array(jsonb_build_object('key', o->>'key', 'name', o->>'name', 'count', (o->>'count')::int,
        'teams', (select coalesce(jsonb_agg(x order by x), '[]') from jsonb_array_elements_text(o->'teams') x),
        'suggestions', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'team', x.team, 'role', x.role, 'active', x.active) order by x.team, x.username)
                        from public.profiles x where not x.pending and public._is_sales(x.role) and x.team is not null), '[]')));
    end loop;
    if jsonb_array_length(unres_own) > 0 then blocking := blocking || ('มีชื่อเซลส์ที่ยังจับคู่ไม่ได้ ' || jsonb_array_length(unres_own) || ' ชื่อ — เลือกบัญชีก่อนยืนยัน'); end if;
    n_valid := case when actual then (select count(distinct e->>'row') from jsonb_array_elements(ops) e) else jsonb_array_length(ops) end;
    for o in select e from jsonb_array_elements(ops) e loop
      by_team := public._imp_inc(by_team, o->>'team'); by_prod := public._imp_inc(by_prod, o->>'product'); by_status := public._imp_inc(by_status, o->>'biz');
    end loop;
    select coalesce(jsonb_agg(e order by x), '[]') into ops from (select e, x from jsonb_array_elements(ops) with ordinality a(e, x)) z;
    res := '[]';
    for o in select e from jsonb_array_elements(ops) e loop
      if not actual then
        select case when metric = 'prem' then x.prem else x.comm end into cur_arr from public.budget_targets x
          where x.year = yr and x.team = o->>'team' and x.product = o->>'product' and x.biz = o->>'biz';
        ex_found := found; has_data := ex_found and exists (select 1 from unnest(cur_arr) v where v <> 0);
      else
        select case when metric = 'prem' then x.prem else x.comm end into cur_val from public.budget_actuals x
          where x.year = yr and x.month = (o->>'month')::int and x.team = o->>'team' and x.member_id = (o->>'uid')::uuid and x.product = o->>'product' and x.biz = o->>'biz';
        ex_found := found; has_data := ex_found and cur_val is not null;
      end if;
      is_upd := false;
      if has_data then
        dup_existing := dup_existing + 1;
        if dup_mode = 'skip' then dup_skipped := dup_skipped + 1; continue; end if;
        if dup_mode = 'reject' then
          dup_rejected := dup_rejected + 1; err_total := err_total + 1;
          errs := public._imp_err(errs, (o->>'row')::int, case when actual then 'มียอดจริงเดือน ' || (o->>'month') || ' อยู่แล้ว (โหมดปฏิเสธ)'
                                                          else 'มีเป้าปี ' || yr || ' ของ ' || (o->>'team') || '/' || (o->>'product') || '/' || (o->>'biz') || ' อยู่แล้ว (โหมดปฏิเสธ)' end);
          continue;
        end if;
        if (not actual and cur_arr = (select array_agg(x::numeric order by n) from jsonb_array_elements_text(o->'vals') with ordinality a(x, n)))
           or (actual and cur_val = (o->>'val')::numeric) then dup_skipped := dup_skipped + 1; continue; end if;
        is_upd := true;
      end if;
      res := res || jsonb_build_array(o || jsonb_build_object('isUpdate', is_upd));
    end loop;
    ops := res;
    if dup_rejected > 0 then blocking := blocking || ('โหมด "ปฏิเสธ": พบข้อมูลซ้ำ ' || dup_rejected || ' รายการ'); end if;
    if totals_skipped > 0 then
      fixw := fixw || jsonb_build_array(jsonb_build_object('code', 'totals', 'message', 'ข้ามแถว Total/Subtotal/Grand Total ' || totals_skipped || ' แถว', 'count', totals_skipped, 'rows', '[]'::jsonb));
    end if;
  end if;
  if n_read = 0 or n_valid = 0 then
    blocking := blocking || case when n_read = 0 then 'ไม่พบแถวข้อมูลใต้หัวตาราง — ตรวจ Sheet / แถวหัวตาราง / การแมปคอลัมน์'
                                 else 'ไม่มีแถวใดอ่านผ่านเลย — น่าจะเลือก Sheet หรือแมปคอลัมน์ผิด (ไม่มีข้อมูลถูกเปลี่ยน)' end;
  elsif err_total > 0 and coalesce(r->'skipErrors', 'false'::jsonb) <> 'true'::jsonb then
    blocking := blocking || ('มี ' || err_total || ' แถวที่อ่านไม่ผ่าน — แก้ไฟล์แล้วอัปโหลดใหม่ หรือเลือก "ข้ามแถวที่ผิดและนำเข้าที่เหลือ"');
  end if;
  return jsonb_build_object('kind', v_kind, 'dupMode', dup_mode, 'metric', metric, 'year', yr, 'blocking', to_jsonb(blocking),
    'read', n_read, 'valid', n_valid, 'errTotal', err_total, 'errors', errs, 'fixw', fixw, 'wl', wl, 'mismatch', to_jsonb(mismatch),
    'dupExisting', dup_existing, 'dupBlocked', dup_blocked, 'dupSkipped', dup_skipped, 'inFileDup', in_file_dup, 'insAuto', ins_auto,
    'byTeam', by_team, 'byProduct', by_prod, 'byStatus', by_status, 'byProb', by_prob,
    'unresIns', unres_ins, 'unresOwn', unres_own, 'newIns', to_jsonb(new_ins), 'newOwners', newown, 'newP', newp, 'updP', updp, 'ops', ops);
end $$;

-- รายงานผลตรวจ (เดิม: ImpReport)
create or replace function public._imp_report(cx jsonb) returns jsonb language sql immutable as $$
  select jsonb_build_object('kind', cx->>'kind', 'canCommit', coalesce(jsonb_array_length(cx->'blocking'), 0) = 0, 'blocking', coalesce(cx->'blocking', '[]'),
    'dupMode', cx->>'dupMode',
    'counts', jsonb_build_object('read', coalesce((cx->>'read')::int, 0), 'valid', coalesce((cx->>'valid')::int, 0), 'rejected', coalesce((cx->>'errTotal')::int, 0),
      'toAdd', case when cx->>'kind' = 'prospect' then coalesce(jsonb_array_length(cx->'newP'), 0)
                    else (select count(*) from jsonb_array_elements(coalesce(cx->'ops', '[]')) e where not coalesce((e->>'isUpdate')::boolean, false)) end,
      'toUpdate', case when cx->>'kind' = 'prospect' then coalesce(jsonb_array_length(cx->'updP'), 0)
                       else (select count(*) from jsonb_array_elements(coalesce(cx->'ops', '[]')) e where coalesce((e->>'isUpdate')::boolean, false)) end,
      'duplicates', coalesce((cx->>'dupExisting')::int, 0), 'skippedDuplicates', coalesce((cx->>'dupSkipped')::int, 0), 'inFileDuplicates', coalesce((cx->>'inFileDup')::int, 0)),
    'fileSummary', jsonb_build_object('team', coalesce(cx->'byTeam', '{}'), 'product', coalesce(cx->'byProduct', '{}'), 'status', coalesce(cx->'byStatus', '{}'), 'probability', coalesce(cx->'byProb', '{}')),
    'warnings', coalesce(cx->'fixw', '[]') || coalesce((select jsonb_agg(jsonb_build_object('code', split_part(e->>'key', '|', 1), 'message', e->'message', 'count', e->'count', 'rows', e->'rows') order by o)
                                                       from jsonb_array_elements(cx->'wl') with ordinality a(e, o)), '[]'),
    'mismatches', coalesce((select jsonb_agg(e order by o) from jsonb_array_elements(cx->'mismatch') with ordinality a(e, o) where o <= 50), '[]'),
    'errors', jsonb_build_object('total', coalesce((cx->>'errTotal')::int, 0), 'items', coalesce(cx->'errors', '[]')),
    'insurers', jsonb_build_object('unresolved', coalesce(cx->'unresIns', '[]'), 'autoMerged', coalesce((cx->>'insAuto')::int, 0),
      'newNames', coalesce((select jsonb_agg(x order by o) from (select distinct on (x) x, o from jsonb_array_elements_text(cx->'newIns') with ordinality a(x, o) order by x, o) z), '[]')),
    'owners', jsonb_build_object('unresolved', coalesce(cx->'unresOwn', '[]'),
      'willCreate', coalesce((select jsonb_agg(jsonb_build_object('name', e->'name', 'team', e->'team') order by o) from jsonb_array_elements(cx->'newOwners') with ordinality a(e, o)), '[]')))
$$;

-- ชื่อไฟล์ที่บันทึก: ตัดอักขระควบคุม เก็บ 120 ตัวท้าย
create or replace function public._imp_fname(s text) returns text language sql immutable as $$
  select right(regexp_replace(coalesce(s, ''), '[[:cntrl:]]', '', 'g'), 120)
$$;

-- ================= บัญชีรอเปิดใช้ (placeholder) ที่ตัวนำเข้าสร้างให้ =================
-- ทริกเกอร์สมัครสมาชิกเดิม + กรณีตัวนำเข้าสร้างบัญชี (sf.placeholder = 1): สร้างโปรไฟล์เป็นสมาชิกทีมที่ปิดอยู่ ไม่ผ่านขั้นรออนุมัติ
create or replace function public._on_auth_user_created() returns trigger language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare un text := lower(btrim(coalesce(new.raw_user_meta_data->>'username', ''))); nm text := btrim(coalesce(new.raw_user_meta_data->>'name', ''));
begin
  perform public._check_username(un);
  perform public._check_display_name(nm);
  if new.email is distinct from public._email_for(un) then perform public._fail('PT400', 'อีเมลภายในไม่ตรงกับชื่อผู้ใช้'); end if;
  if coalesce(current_setting('sf.placeholder', true), '') = '1' then
    insert into public.profiles(id, username, name, role, team, modules, active, pending, must_change, placeholder)
    values (new.id, un, nm, 'Sale Rep.', nullif(new.raw_user_meta_data->>'team', ''), coalesce(array(select jsonb_array_elements_text(new.raw_user_meta_data->'modules')), '{}'),
            false, false, false, true);
    return new;
  end if;
  if (select count(*) from public.profiles where pending) >= 50 then perform public._fail('PT429', 'มีคำขอรออนุมัติมากเกินไป'); end if;
  insert into public.profiles(id, username, name, role, team, modules, active, pending, must_change)
  values (new.id, un, nm, 'Sale Rep.', null, '{}', false, true, false);
  insert into public.audit_log(usr, action, target, result, detail) values (un, 'REGISTER', un, 'OK', 'รอผู้ดูแลอนุมัติ');
  return new;
end $$;

create or replace function public._imp_slug(s text) returns text language sql immutable as $$
  select coalesce(nullif(btrim(regexp_replace(lower(coalesce(s, '')), '[^a-z0-9\u0080-\uFFFF]', '-', 'g'), '-'), ''), 'x')
$$;
create or replace function public._imp_placeholder(p_name text, p_team text) returns public.profiles
language plpgsql security definer set search_path = public, extensions, auth, pg_temp as $$
declare ts text := public._imp_slug(p_team); base text; un text; k int := 2; nm text := left(p_name, 80); uid uuid := gen_random_uuid(); x public.profiles;
begin
  base := 'imp.' || left(public._imp_slug(p_name), greatest(1, 30 - 6 - char_length(ts) - 2)) || '.' || ts;
  base := left(base, 28);
  un := base;
  while exists (select 1 from public.profiles where username = un) loop un := base || k; k := k + 1; end loop;
  -- ชื่อที่แสดงต้องไม่ซ้ำ (unique index) — ถ้าซ้ำกับผู้ใช้อื่น เติมชื่อทีมต่อท้าย (ระบบเดิมไม่บังคับชื่อไม่ซ้ำ)
  k := 2;
  if exists (select 1 from public.profiles where lower(name) = lower(nm) and deleted_at is null) then nm := left(p_name, 80 - char_length(p_team) - 3) || ' (' || p_team || ')'; end if;
  base := nm;
  while exists (select 1 from public.profiles where lower(name) = lower(nm) and deleted_at is null) loop nm := left(base, 80 - char_length(k::text) - 1) || ' ' || k; k := k + 1; end loop;
  perform set_config('sf.placeholder', '1', true);
  insert into auth.users(id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                         confirmation_token, recovery_token, email_change_token_new, email_change)
  values (uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', public._email_for(un),
          extensions.crypt(gen_random_uuid()::text || gen_random_uuid()::text, extensions.gen_salt('bf')), now(),
          '{"provider":"email","providers":["email"]}', jsonb_build_object('username', un, 'name', nm, 'team', p_team,
          'modules', case when p_team = 'AE' then '["budget"]'::jsonb else '["budget","prospect"]'::jsonb end), now(), now(), '', '', '', '');
  perform set_config('sf.placeholder', '', true);
  select * into x from public.profiles where id = uid;
  return x;
end $$;

-- ================= นำเข้าจริง (เรียกภายใต้ _tm_lock หลังตรวจผ่าน) =================
create or replace function public._imp_apply(u public.profiles, r jsonb, cx jsonb, p_file text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare bid int; stamp timestamptz := now(); kv record; nw jsonb; ph public.profiles; owners jsonb := '{}'; e jsonb; v_seq bigint; v_id text; o public.prospects;
        added int := 0; updated int := 0; new_users uuid[] := '{}'; new_ins text[] := '{}'; added_ids text[] := '{}'; old_rows jsonb := '[]'; hist_ids bigint[] := '{}';
        hid bigint; yr int := coalesce((cx->>'year')::int, 0); metric text := cx->>'metric'; tl public.budget_targets; ac public.budget_actuals; info jsonb; changed boolean;
        v_owner uuid; v_sales text; v_quot text[];
begin
  bid := coalesce((select max(id) from public.import_batches), 0) + 1;
  if jsonb_typeof(r->'insurerMap') = 'object' then
    for kv in select key, value from jsonb_each_text(r->'insurerMap') loop
      if kv.value is not null and kv.value <> '' then
        insert into public.import_ins_alias(key, value) values (kv.key, kv.value) on conflict (key) do update set value = excluded.value;
      end if;
    end loop;
  end if;
  if cx->>'kind' = 'prospect' then
    for kv in select x as key, min(o2) o2 from jsonb_array_elements_text(cx->'newIns') with ordinality a(x, o2) group by x order by min(o2) loop
      if not exists (select 1 from public.insurers where name = kv.key) then
        insert into public.insurers(name, ord) values (kv.key, coalesce((select max(ord) from public.insurers), 0) + 1);
        new_ins := new_ins || kv.key;
      end if;
    end loop;
    if cardinality(new_ins) > 0 then perform public._ins_resort(); end if;
    for e in select x from jsonb_array_elements(cx->'newOwners') x loop
      ph := public._imp_placeholder(e->>'name', e->>'team');
      new_users := new_users || ph.id;
      insert into public.import_owner_map(key, value) values (e->>'key', ph.username) on conflict (key) do update set value = excluded.value;
      owners := owners || jsonb_build_object(e->>'key', jsonb_build_object('uid', ph.id, 'name', ph.name));
    end loop;
    if jsonb_typeof(r->'ownerMap') = 'object' then
      for kv in select key, value from jsonb_each_text(r->'ownerMap') loop
        if kv.value is not null and kv.value <> '' and kv.value <> '__new__' then
          insert into public.import_owner_map(key, value) values (kv.key, kv.value) on conflict (key) do update set value = excluded.value;
        end if;
      end loop;
    end if;
    for e in select x from jsonb_array_elements(cx->'newP') x loop
      v_owner := coalesce((e->>'ownerId')::uuid, (owners->(e->>'newKey')->>'uid')::uuid);
      v_sales := case when e->>'ownerId' is null and e->>'newKey' is not null then owners->(e->>'newKey')->>'name' else e->>'sales' end;
      if v_owner is null then raise exception 'พบดีลที่ไม่มีเจ้าของ'; end if;
      v_seq := nextval('public.prospect_seq');
      v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
      while exists (select 1 from public.prospects where id = v_id) or exists (select 1 from public.prospects_trash where id = v_id) loop
        v_seq := nextval('public.prospect_seq'); v_id := 'P' || lpad(v_seq::text, greatest(4, length(v_seq::text)), '0');
      end loop;
      select coalesce(array_agg(x order by n), '{}') into v_quot from jsonb_array_elements_text(e->'quot') with ordinality a(x, n);
      insert into public.prospects(id, seq, team, month, company, products, status, sales, owner_id, eff_date, members, est_premium, comm_pct, insurer_quot,
                                   probability, remark, insurer, updated_by, updated_at, batch)
      values (v_id, v_seq, e->>'team', e->>'month', e->>'company', e->>'products', e->>'status', v_sales, v_owner, nullif(e->>'eff', '')::date,
              (e->>'members')::int, (e->>'est')::numeric, (e->>'comm')::numeric, v_quot, (e->>'prob')::numeric, e->>'remark', e->>'insurer',
              'นำเข้า #' || bid, stamp, bid);
      insert into public.prospect_history(prospect_id, at, usr, text) values (v_id, stamp, u.name, 'นำเข้าจาก Excel (batch #' || bid || ')');
      if e->>'dupHist' is not null then insert into public.prospect_history(prospect_id, at, usr, text) values (v_id, stamp, u.name, e->>'dupHist'); end if;
      added_ids := added_ids || v_id; added := added + 1;
    end loop;
    for e in select x from jsonb_array_elements(cx->'updP') x loop
      select * into o from public.prospects where id = e->>'id' for update;
      old_rows := old_rows || jsonb_build_array(to_jsonb(o));
      select coalesce(array_agg(x order by n), '{}') into v_quot from jsonb_array_elements_text(e->'quot') with ordinality a(x, n);
      update public.prospects set month = e->>'month', members = (e->>'members')::int, est_premium = (e->>'est')::numeric, comm_pct = (e->>'comm')::numeric,
        insurer_quot = v_quot, probability = (e->>'prob')::numeric, booking_date = case when (e->>'prob')::numeric = 1 then booking_date end,
        lost_to = case when (e->>'prob')::numeric = 0 then lost_to else '' end, winback_date = case when (e->>'prob')::numeric = 0 then winback_date end, remark = e->>'remark', insurer = e->>'insurer', sales = e->>'sales', owner_id = (e->>'ownerId')::uuid,
        updated_by = 'นำเข้า #' || bid, updated_at = stamp, batch = bid
        where id = o.id;
      insert into public.prospect_history(prospect_id, at, usr, text) values (o.id, stamp, u.name, 'อัปเดตจากการนำเข้า Excel (batch #' || bid || ')') returning id into hid;
      hist_ids := hist_ids || hid; updated := updated + 1;
    end loop;
  elsif cx->>'kind' = 'target' then
    for e in select x from jsonb_array_elements(cx->'ops') x loop
      select * into tl from public.budget_targets where year = yr and team = e->>'team' and product = e->>'product' and biz = e->>'biz' for update;
      if not found then
        v_id := public._bgt_new_id('T', 'public.budget_target_seq', 3);
        insert into public.budget_targets(id, year, team, product, biz, prem, comm, updated_by, updated_at)
        values (v_id, yr, e->>'team', e->>'product', e->>'biz',
                case when metric = 'prem' then (select array_agg(x::numeric order by n) from jsonb_array_elements_text(e->'vals') with ordinality a(x, n)) else array_fill(0::numeric, array[12]) end,
                case when metric = 'comm' then (select array_agg(x::numeric order by n) from jsonb_array_elements_text(e->'vals') with ordinality a(x, n)) else array_fill(0::numeric, array[12]) end,
                'นำเข้า #' || bid, stamp);
        added_ids := added_ids || v_id; added := added + 1;
      else
        old_rows := old_rows || jsonb_build_array(to_jsonb(tl)); updated := updated + 1;
        update public.budget_targets set
          prem = case when metric = 'prem' then (select array_agg(x::numeric order by n) from jsonb_array_elements_text(e->'vals') with ordinality a(x, n)) else prem end,
          comm = case when metric = 'comm' then (select array_agg(x::numeric order by n) from jsonb_array_elements_text(e->'vals') with ordinality a(x, n)) else comm end,
          updated_by = 'นำเข้า #' || bid, updated_at = stamp where id = tl.id;
      end if;
    end loop;
  else
    for e in select x from jsonb_array_elements(cx->'ops') x loop
      select * into ac from public.budget_actuals where year = yr and month = (e->>'month')::int and team = e->>'team' and member_id = (e->>'uid')::uuid
        and product = e->>'product' and biz = e->>'biz' for update;
      if not found then
        v_id := public._bgt_new_id('A', 'public.budget_actual_seq', 4);
        insert into public.budget_actuals(id, year, month, team, member_id, product, biz, prem, comm, updated_by, updated_at, sample)
        values (v_id, yr, (e->>'month')::int, e->>'team', (e->>'uid')::uuid, e->>'product', e->>'biz',
                case when metric = 'prem' then (e->>'val')::numeric end, case when metric = 'comm' then (e->>'val')::numeric end, 'นำเข้า #' || bid, stamp, false);
        added_ids := added_ids || v_id; added := added + 1;
      else
        old_rows := old_rows || jsonb_build_array(to_jsonb(ac)); updated := updated + 1;
        update public.budget_actuals set prem = case when metric = 'prem' then (e->>'val')::numeric else prem end,
          comm = case when metric = 'comm' then (e->>'val')::numeric else comm end, updated_by = 'นำเข้า #' || bid, updated_at = stamp, sample = false where id = ac.id;
      end if;
    end loop;
  end if;
  info := jsonb_build_object('team', cx->'byTeam', 'product', cx->'byProduct', 'status', cx->'byStatus', 'prob', cx->'byProb');
  changed := added + updated > 0;
  if changed then
    insert into public.import_batches(id, kind, stamp, by_user, file_name, added, updated, skipped, year, new_users, new_insurers, added_ids, old_rows, hist_ids, info)
    values (bid, cx->>'kind', stamp, u.username, p_file, added, updated, (cx->>'dupSkipped')::int, case when cx->>'kind' = 'prospect' then 0 else yr end,
            new_users, new_ins, added_ids, old_rows, hist_ids, info);
  end if;
  perform public._log(u.username, 'IMPORT_COMMIT', p_file, 'OK', 'batch #' || bid || ' ' || (cx->>'kind') || ': เพิ่ม ' || added || ' อัปเดต ' || updated || ' ข้าม ' || (cx->>'dupSkipped')
                      || '; ผู้ใช้ใหม่ ' || cardinality(new_users) || '; บริษัทประกันใหม่ ' || cardinality(new_ins)
                      || case when coalesce((cx->>'dupBlocked')::int, 0) > 0 then '; บล็อกบริษัทซ้ำข้ามทีม ' || (cx->>'dupBlocked') || ' แถว' else '' end);
  return jsonb_build_object('batchId', case when changed then bid end, 'added', added, 'updated', updated, 'skipped', (cx->>'dupSkipped')::int,
    'rejected', (cx->>'errTotal')::int, 'newUsers', cardinality(new_users), 'newInsurers', to_jsonb(new_ins),
    'fileSummary', jsonb_build_object('team', cx->'byTeam', 'product', cx->'byProduct', 'status', cx->'byStatus', 'probability', cx->'byProb'));
end $$;

-- ================= API =================
-- บันทึกเหตุการณ์ฝั่งเบราว์เซอร์ (อัปโหลด/อ่านไฟล์ไม่ได้/ยกเลิก) — ไฟล์ไม่ถูกส่งมา มีแค่ชื่อไฟล์และขนาด
create or replace function public.api_admin_import_event(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; f text := public._imp_fname(b->>'fileName'); ev text := coalesce(b->>'event', '');
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  if ev = 'upload' then
    perform public._log(u.username, 'IMPORT_UPLOAD', f, 'OK', coalesce(public._try_int(b->>'sheets'), 0) || ' sheets, ' || coalesce(public._try_int(b->>'kb'), 0) || ' KB (อ่านในเบราว์เซอร์เท่านั้น ไม่ได้อัปโหลดไฟล์)');
  elsif ev = 'reject' then
    perform public._log(u.username, 'IMPORT_UPLOAD', f, 'REJECTED', 'ไฟล์อ่านไม่ได้: ' || left(coalesce(b->>'reason', ''), 200));
  elsif ev = 'cancel' then
    perform public._log(u.username, 'IMPORT_CANCEL', f, 'OK', 'ยกเลิก/ทิ้งไฟล์');
  else perform public._fail('PT400', 'เหตุการณ์ไม่ถูกต้อง'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_admin_import_analyze(r jsonb, sh jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return public._imp_report(public._imp_analyze(coalesce(r, '{}'), sh));
end $$;

create or replace function public.api_admin_import_commit(r jsonb, sh jsonb, p_file text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; cx jsonb; f text := public._imp_fname(p_file); res jsonb;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  r := coalesce(r, '{}');
  if coalesce(r->'confirm', 'false'::jsonb) <> 'true'::jsonb then perform public._fail('PT400', 'ต้องกดยืนยันก่อนนำเข้า'); end if;
  perform public._tm_lock();
  cx := public._imp_analyze(r, sh);
  if jsonb_array_length(cx->'blocking') > 0 then
    perform public._log(u.username, 'IMPORT_COMMIT', f, 'BLOCKED', (select string_agg(x, '; ' order by o) from jsonb_array_elements_text(cx->'blocking') with ordinality a(x, o)));
    return public._deny(409, 'ยังนำเข้าไม่ได้: ' || (select string_agg(x, ' / ' order by o) from jsonb_array_elements_text(cx->'blocking') with ordinality a(x, o)),
                        jsonb_build_object('report', public._imp_report(cx)));
  end if;
  begin
    res := public._imp_apply(u, r, cx, f);
  exception when others then
    perform public._log(u.username, 'IMPORT_COMMIT', f, 'FAILED(rolled back)', sqlerrm);
    return public._deny(500, 'นำเข้าไม่สำเร็จ — ไม่มีข้อมูลถูกเปลี่ยน: ' || sqlerrm);
  end;
  return res;
end $$;

create or replace function public.api_admin_import_batches() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object('sampleProspects', (select count(*) from public.prospects where updated_by is null and batch is null),
    'batches', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'kind', b.kind, 'at', public._fmt_ts(b.at),
        'by', coalesce((select name from public.profiles where username = b.by_user), b.by_user), 'fileName', b.file_name, 'added', b.added, 'updated', b.updated,
        'skipped', b.skipped, 'rolledBack', b.rolled_back, 'rolledBackAt', public._fmt_ts(b.rolled_back_at), 'year', b.year,
        'newUsers', cardinality(b.new_users), 'newInsurers', to_jsonb(b.new_insurers)) order by b.id desc) from public.import_batches b), '[]'));
end $$;

-- ล้างดีลตัวอย่าง (ไม่เคยถูกแก้ไขและไม่ได้มาจากการนำเข้า) — ไม่แตะดีลที่นำเข้า/สร้าง/แก้ไขโดยผู้ใช้
create or replace function public.api_admin_import_clear_sample() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; n int;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  perform public._p_lock();
  delete from public.prospects where updated_by is null and batch is null;
  get diagnostics n = row_count;
  perform public._log(u.username, 'CLEAR_SAMPLE_PROSPECTS', 'prospects', 'OK', 'ลบดีลตัวอย่าง ' || n || ' รายการ');
  return jsonb_build_object('removed', n);
end $$;

-- ย้อนการนำเข้า: ได้เฉพาะเมื่อแถวของ batch ยังไม่ถูกแก้ต่อ
create or replace function public.api_admin_import_rollback(p_id int) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; b public.import_batches; edited int := 0; removed int := 0; restored int := 0; o jsonb; uid uuid; nm text; n int;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  perform public._tm_lock();
  select * into b from public.import_batches where id = p_id for update;
  if not found then perform public._fail('PT404', 'ไม่พบการนำเข้านี้'); end if;
  if b.rolled_back then perform public._fail('PT409', 'การนำเข้านี้ถูกย้อนไปแล้ว'); end if;
  if b.kind = 'prospect' then
    select count(*) into edited from (select x from unnest(b.added_ids) x union all select e->>'id' from jsonb_array_elements(b.old_rows) e) z
      where not exists (select 1 from public.prospects p where p.id = z.x and p.updated_at = b.stamp and p.batch = b.id);
  elsif b.kind = 'target' then
    select count(*) into edited from public.budget_targets l
      where (l.id = any (b.added_ids) or l.id in (select e->>'id' from jsonb_array_elements(b.old_rows) e)) and l.updated_at is distinct from b.stamp;
  else
    select count(*) into edited from public.budget_actuals a
      where (a.id = any (b.added_ids) or a.id in (select e->>'id' from jsonb_array_elements(b.old_rows) e)) and a.updated_at is distinct from b.stamp;
  end if;
  if edited > 0 then
    perform public._log(u.username, 'IMPORT_ROLLBACK', '#' || p_id, 'BLOCKED', edited || ' แถวถูกแก้ไข/ลบหลังนำเข้า');
    return public._deny(409, 'ย้อนไม่ได้: มี ' || edited || ' รายการถูกแก้ไขหรือลบหลังการนำเข้า (ย้อนได้เฉพาะเมื่อยังไม่ถูกแก้ต่อ)');
  end if;
  if b.kind = 'prospect' then
    perform set_config('sf.no_remark', '1', true);   -- คืนค่าเดิม ไม่ใช่การเขียน Remark ใหม่
    delete from public.prospect_remarks where at = b.stamp and prospect_id in (select e->>'id' from jsonb_array_elements(b.old_rows) e);
    delete from public.prospects where id = any (b.added_ids);
    get diagnostics removed = row_count;
    for o in select e from jsonb_array_elements(b.old_rows) e loop
      update public.prospects p set (team, month, company, company_en, address_th, address_en, business_type, contact_th, contact_en, tel, mobile, tax_id,
          products, status, sales, owner_id, eff_date, members, est_premium, comm_pct, insurer_quot, probability, remark, insurer, updated_by, updated_at,
          next_action, next_date, reason, reason_note, booking_date, lost_to, winback_date, batch) =
        (select x.team, x.month, x.company, x.company_en, x.address_th, x.address_en, x.business_type, x.contact_th, x.contact_en, x.tel, x.mobile, x.tax_id,
          x.products, x.status, x.sales, x.owner_id, x.eff_date, x.members, x.est_premium, x.comm_pct, x.insurer_quot, x.probability, x.remark, x.insurer, x.updated_by, x.updated_at,
          x.next_action, x.next_date, x.reason, coalesce(x.reason_note, ''), x.booking_date, coalesce(x.lost_to, ''), x.winback_date, x.batch from jsonb_populate_record(null::public.prospects, o - 'co_norm' - 'en_norm' - 'tax_digits') x)
        where p.id = o->>'id';
      get diagnostics n = row_count; restored := restored + n;
    end loop;
    perform set_config('sf.no_remark', '', true);
    delete from public.prospect_history where id = any (b.hist_ids);
    -- บัญชีรอเปิดใช้ที่ batch นี้สร้าง: ลบเมื่อไม่มีดีล/ยอด/เป้าอ้างอิงแล้ว
    foreach uid in array b.new_users loop
      if exists (select 1 from public.profiles where id = uid and placeholder)
         and not exists (select 1 from public.prospects where owner_id = uid)
         and not exists (select 1 from public.budget_actuals where member_id = uid)
         and not exists (select 1 from public.budget_ind_targets where member_id = uid) then
        delete from public.import_owner_map where value = (select username from public.profiles where id = uid);
        delete from auth.users where id = uid;   -- โปรไฟล์/ประวัติสมาชิกถูกลบตาม (cascade)
      end if;
    end loop;
    foreach nm in array b.new_insurers loop
      if not exists (select 1 from public.prospects where insurer = nm or nm = any (insurer_quot)) then
        delete from public.insurers where name = nm;
        delete from public.import_ins_alias where value = nm;
      end if;
    end loop;
  elsif b.kind = 'target' then
    delete from public.budget_targets where id = any (b.added_ids);
    get diagnostics removed = row_count;
    for o in select e from jsonb_array_elements(b.old_rows) e loop
      update public.budget_targets set prem = array(select x::numeric from jsonb_array_elements_text(o->'prem') with ordinality a(x, n2) order by n2),
        comm = array(select x::numeric from jsonb_array_elements_text(o->'comm') with ordinality a(x, n2) order by n2),
        updated_by = o->>'updated_by', updated_at = (o->>'updated_at')::timestamptz where id = o->>'id';
      get diagnostics n = row_count; restored := restored + n;
    end loop;
  else
    delete from public.budget_actuals where id = any (b.added_ids);
    get diagnostics removed = row_count;
    for o in select e from jsonb_array_elements(b.old_rows) e loop
      update public.budget_actuals set prem = (o->>'prem')::numeric, comm = (o->>'comm')::numeric, updated_by = o->>'updated_by',
        updated_at = (o->>'updated_at')::timestamptz, sample = (o->>'sample')::boolean where id = o->>'id';
      get diagnostics n = row_count; restored := restored + n;
    end loop;
  end if;
  update public.import_batches set rolled_back = true, rolled_back_at = now() where id = b.id;
  perform public._log(u.username, 'IMPORT_ROLLBACK', '#' || p_id, 'OK', b.kind || ': ลบ ' || removed || ' แถว, คืนค่าเดิม ' || restored || ' แถว');
  return jsonb_build_object('removed', removed, 'restored', restored);
end $$;

-- ข้อมูลที่อ้างอิงทีม: เพิ่มไม่ได้ (batch เก็บแค่ id) — _team_refs / _team_ref_total ไม่เปลี่ยน
