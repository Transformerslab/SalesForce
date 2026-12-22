-- Sales Force on Supabase -- 04: ทีม (พื้นฐาน) + ชื่อหัวข้อ/ลำดับเมนู
-- หมายเหตุ: การย้ายทีมล่วงหน้า / เปลี่ยน M / โอนดีล / เรียงลำดับทีม อยู่ใน 07_team_moves.sql (แทนที่ api_admin_teams ของไฟล์นี้)

-- จำนวนข้อมูลที่อ้างอิงทีม (ระยะถัดไปจะแทนที่ด้วยการนับ prospects / เป้า / ยอดจริง / ประวัติ)
create or replace function public._team_refs(p_team text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select jsonb_build_object('deals', 0, 'openDeals', 0, 'targets', 0, 'actuals', 0, 'history', 0,
    'users', (select count(*) from public.profiles where team = p_team and not pending))
$$;
create or replace function public._team_ref_total(p_team text) returns int language sql stable security definer set search_path = public, pg_temp as $$
  select (select count(*) from public.profiles where team = p_team and not pending)::int
$$;
create or replace function public._team_open_deals(p_team text) returns int language sql stable as $$ select 0 $$;

create or replace function public._valid_team_name(n text) returns text language plpgsql immutable as $$
begin
  n := btrim(coalesce(n, ''));
  if char_length(n) < 1 or char_length(n) > 20 or n ~ '[[:cntrl:]<>"''&/\\%?#]' then
    return 'ชื่อทีมไม่ถูกต้อง (1–20 ตัวอักษร ห้ามอักขระพิเศษ)';
  end if;
  return null;
end $$;

create or replace function public.api_admin_teams() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  return jsonb_build_object(
    'divisions', to_jsonb(public._m_names('division', true)), 'products', to_jsonb(public._m_names('bgt_product', true)),
    'month', to_char(now() at time zone 'Asia/Bangkok', 'YYYY-MM'),
    'teams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'division', t.division, 'product', t.product, 'active', t.active, 'order', t.ord,
        'manager', (select jsonb_build_object('id', m.username, 'name', m.name) from public.profiles m where m.role = 'M' and m.team = t.name and not m.pending and m.active limit 1),
        'members', coalesce((select jsonb_agg(jsonb_build_object('id', m.username, 'name', m.name, 'active', m.active, 'placeholder', m.placeholder, 'openDeals', public._open_deals(m.username)) order by m.username)
                              from public.profiles m where public._is_sales(m.role) and m.team = t.name and not m.pending), '[]'::jsonb),
        'refs', public._team_refs(t.name), 'canDelete', public._team_ref_total(t.name) = 0) order by t.ord, t.name) from public.teams t), '[]'::jsonb),
    'moves', '[]'::jsonb, 'history', '[]'::jsonb,
    'candidates', coalesce((select jsonb_agg(jsonb_build_object('id', x.username, 'name', x.name, 'role', x.role, 'team', x.team) order by x.username)
                             from public.profiles x where not public._teamless(x.role) and not x.pending and x.active and x.team is not null), '[]'::jsonb));
end $$;

create or replace function public.api_admin_create_team(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; err text; v_name text; v_div text; v_prod text; v_id text; v_ord int; dup text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  err := public._valid_team_name(b->>'name');
  if err is not null then perform public._fail('PT400', err); end if;
  v_name := btrim(b->>'name'); v_div := coalesce(b->>'division', (public._m_names('division', true))[1]); v_prod := coalesce(b->>'product', (public._m_names('bgt_product', true))[1]);
  if not public._m_ok('division', v_div) or not public._m_ok('bgt_product', v_prod) then perform public._fail('PT400', 'Division/Product ไม่ถูกต้อง'); end if;
  select name into dup from public.teams where upper(regexp_replace(name, '\s', '', 'g')) = upper(regexp_replace(v_name, '\s', '', 'g'));
  if dup is not null then
    perform public._log(u.username, 'TEAM_CREATE', v_name, 'DENIED(duplicate)');
    return public._deny(409, 'ชื่อทีมซ้ำกับ "' || dup || '" (ไม่สนตัวพิมพ์และช่องว่าง)');
  end if;
  select 'TM' || lpad((count(*) + 1)::text, 2, '0') into v_id from public.teams;
  while exists (select 1 from public.teams where id = v_id) loop v_id := v_id || 'x'; end loop;
  select coalesce(max(ord) + 1, 0) into v_ord from public.teams;
  insert into public.teams(id, name, division, product, active, ord) values (v_id, v_name, v_div, v_prod, true, v_ord);
  perform public._log(u.username, 'TEAM_CREATE', v_name, 'OK', 'division=' || v_div || ' product=' || v_prod);
  return jsonb_build_object('id', v_id, 'name', v_name);
end $$;

create or replace function public.api_admin_update_team(p_id text, b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t public.teams; err text; v_name text; v_div text; v_prod text; v_active boolean; mem int; od int; ch text[] := '{}'; old text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.teams where id = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบทีม'); end if;
  v_name := coalesce(nullif(btrim(coalesce(b->>'name', '')), ''), t.name);
  if v_name <> t.name then
    err := public._valid_team_name(v_name);
    if err is not null then perform public._fail('PT400', err); end if;
    if exists (select 1 from public.teams x where x.id <> t.id and upper(regexp_replace(x.name, '\s', '', 'g')) = upper(regexp_replace(v_name, '\s', '', 'g'))) then
      perform public._log(u.username, 'TEAM_RENAME', t.name, 'DENIED(duplicate)', v_name);
      return public._deny(409, 'ชื่อทีมซ้ำกับทีมอื่น (ไม่สนตัวพิมพ์และช่องว่าง)');
    end if;
  end if;
  v_div := coalesce(b->>'division', t.division); v_prod := coalesce(b->>'product', t.product);
  v_active := coalesce((b->>'active')::boolean, t.active);
  if not public._m_ok('division', v_div, t.division) or not public._m_ok('bgt_product', v_prod, t.product) then perform public._fail('PT400', 'Division/Product ไม่ถูกต้อง'); end if;
  if t.active and not v_active then
    select count(*) into mem from public.profiles where team = t.name and not pending and active;
    od := public._team_open_deals(t.name);
    if mem > 0 or od > 0 then
      perform public._log(u.username, 'TEAM_DEACTIVATE', t.name, 'DENIED', 'members=' || mem || ' openDeals=' || od);
      return public._deny(409, 'ปิดทีมไม่ได้: ยังมีสมาชิก/M ' || mem || ' คน และดีลที่เปิดอยู่ ' || od || ' รายการ — ย้ายออกก่อน');
    end if;
  end if;
  old := t.name;
  if v_name <> old then ch := array_append(ch, ('name ' || old || '->' || v_name)); end if;
  if t.division <> v_div then ch := array_append(ch, ('division ' || t.division || '->' || v_div)); end if;
  if t.product <> v_prod then ch := array_append(ch, ('product ' || t.product || '->' || v_prod)); end if;
  if t.active <> v_active then ch := array_append(ch, ('active ' || t.active || '->' || v_active)); end if;
  update public.teams set name = v_name, division = v_div, product = v_prod, active = v_active where id = t.id;   -- ชื่อทีมใน profiles เปลี่ยนตามอัตโนมัติ (on update cascade)
  if cardinality(ch) > 0 then
    perform public._log(u.username, case when t.active <> v_active then (case when v_active then 'TEAM_ACTIVATE' else 'TEAM_DEACTIVATE' end) else 'TEAM_UPDATE' end, v_name, 'OK', array_to_string(ch, '; '));
  end if;
  return jsonb_build_object('id', t.id, 'name', v_name, 'active', v_active);
end $$;

create or replace function public.api_admin_delete_team(p_id text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; t public.teams;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  select * into t from public.teams where id = p_id;
  if not found then perform public._fail('PT404', 'ไม่พบทีม'); end if;
  if public._team_ref_total(t.name) > 0 then
    perform public._log(u.username, 'TEAM_DELETE', t.name, 'DENIED(has data)', public._team_refs(t.name)::text);
    return public._deny(409, 'ลบทีมที่มีข้อมูลอ้างอิง (ดีล/เป้า/ยอดจริง/ประวัติสมาชิก/ผู้ใช้) ไม่ได้ — ใช้ "ปิดใช้งาน" แทน');
  end if;
  delete from public.teams where id = t.id;
  perform public._log(u.username, 'TEAM_DELETE', t.name, 'OK');
  return jsonb_build_object('ok', true);
end $$;

-- ---------- ชื่อหัวข้อ/ลำดับเมนูและแท็บ ----------
create or replace function public._ui_defs() returns jsonb language sql immutable as $$
  select '[
    {"group":"nav","title":"เมนูหลัก (แถบด้านซ้าย)","items":[["budget","Budget"],["prospect","Prospect"]]},
    {"group":"budget","title":"แท็บในเมนู Budget","items":[["dash","ภาพรวม"],["perf","ผลงาน"],["rank","อันดับ"],["entry","กรอกยอดจริง"],["target","ตั้งเป้า"]]},
    {"group":"prospect","title":"แท็บในเมนู Prospect","items":[["today","งานวันนี้"],["dash","ภาพรวม"],["list","รายการทั้งหมด"]]}
  ]'::jsonb
$$;

-- ลำดับคีย์ของกลุ่ม (ใช้ค่าที่แอดมินตั้งถ้าครบและถูกต้อง ไม่เช่นนั้นใช้ค่าเริ่มต้น)
create or replace function public._ui_keys(g jsonb, ord jsonb) returns text[] language plpgsql immutable as $$
declare keys text[]; o text[];
begin
  keys := array(select e->>0 from jsonb_array_elements(g->'items') e);
  if ord ? (g->>'group') then
    o := array(select jsonb_array_elements_text(ord->(g->>'group')));
    if cardinality(o) = cardinality(keys) and (select count(distinct x) from unnest(o) x) = cardinality(o) and o <@ keys then keys := o; end if;
  end if;
  return keys;
end $$;

create or replace function public._ui_view() returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare labels jsonb; ord jsonb; res jsonb := '[]'::jsonb; g jsonb; items jsonb; k text; def text; lbl text;
begin
  select value into labels from public.ui_config where key = 'labels'; labels := coalesce(labels, '{}'::jsonb);
  select value into ord from public.ui_config where key = 'order'; ord := coalesce(ord, '{}'::jsonb);
  for g in select * from jsonb_array_elements(public._ui_defs()) loop
    items := '[]'::jsonb;
    foreach k in array public._ui_keys(g, ord) loop
      select e->>1 into def from jsonb_array_elements(g->'items') e where e->>0 = k;
      lbl := coalesce(nullif(labels->>((g->>'group') || '.' || k), ''), def);
      items := items || jsonb_build_object('key', k, 'label', lbl, 'defaultLabel', def);
    end loop;
    res := res || jsonb_build_object('group', g->>'group', 'title', g->>'title', 'items', items);
  end loop;
  return jsonb_build_object('groups', res);
end $$;

create or replace function public._ui_summary() returns text language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v jsonb := public._ui_view(); g jsonb; parts text[] := '{}';
begin
  for g in select * from jsonb_array_elements(v->'groups') loop
    parts := parts || ((g->>'title') || ': ' || (select string_agg(i->>'label', ' > ') from jsonb_array_elements(g->'items') i));
  end loop;
  return array_to_string(parts, ' · ');
end $$;

create or replace function public.api_ui_config() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles;
begin
  u := public._me();
  return public._ui_view();
end $$;

create or replace function public.api_admin_set_ui_config(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  u public.profiles; new_labels jsonb := '{}'::jsonb; new_order jsonb; kv record; parts text[]; t text; g jsonb; names text[]; ord_arr text[]; keys text[]; before_v jsonb; after_v jsonb; has_item boolean; ok_group boolean; ord_key text;
begin
  u := public._me();
  if not public._module_ok(u, 'admin') then return public._deny(403, 'ไม่มีสิทธิ์ใช้งานเมนูนี้'); end if;
  new_order := coalesce((select value from public.ui_config where key = 'order'), '{}'::jsonb);
  if jsonb_typeof(b->'labels') = 'object' then
    for kv in select key, value from jsonb_each_text(b->'labels') loop
      parts := string_to_array(kv.key, '.');
      select exists(select 1 from jsonb_array_elements(public._ui_defs()) d, jsonb_array_elements(d->'items') i
                    where d->>'group' = parts[1] and i->>0 = parts[2]) into has_item;
      if cardinality(parts) <> 2 or not has_item then perform public._fail('PT400', 'ไม่รู้จักหัวข้อ: ' || kv.key); end if;
      t := btrim(coalesce(kv.value, ''));
      if t = '' then continue; end if;
      if char_length(t) > 24 or t ~ '[[:cntrl:]<>]' then perform public._fail('PT400', 'ชื่อหัวข้อต้องยาว 1–24 ตัวอักษร และห้ามมี < >'); end if;
      new_labels := new_labels || jsonb_build_object(kv.key, t);
    end loop;
  end if;
  for g in select * from jsonb_array_elements(public._ui_defs()) loop
    select array_agg(lower(coalesce(new_labels->>((g->>'group') || '.' || (i->>0)), i->>1))) into names from jsonb_array_elements(g->'items') i;
    if (select count(distinct x) from unnest(names) x) <> cardinality(names) then
      perform public._fail('PT400', 'ชื่อหัวข้อซ้ำกันในกลุ่ม "' || (g->>'title') || '"');
    end if;
  end loop;
  if jsonb_typeof(b->'order') = 'object' then
    for kv in select key, value from jsonb_each(b->'order') loop
      select d into g from jsonb_array_elements(public._ui_defs()) d where d->>'group' = kv.key;
      if g is null then perform public._fail('PT400', 'ไม่รู้จักกลุ่ม: ' || kv.key); end if;
      ord_arr := array(select jsonb_array_elements_text(kv.value));
      keys := array(select e->>0 from jsonb_array_elements(g->'items') e);
      if cardinality(ord_arr) <> cardinality(keys) or (select count(distinct x) from unnest(ord_arr) x) <> cardinality(ord_arr) or not (ord_arr <@ keys) then
        perform public._fail('PT400', 'ลำดับของ "' || (g->>'title') || '" ไม่ครบ/ไม่ถูกต้อง');
      end if;
      new_order := new_order || jsonb_build_object(kv.key, kv.value);
    end loop;
  end if;
  before_v := public._ui_view();
  if jsonb_typeof(b->'labels') = 'object' then
    insert into public.ui_config(key, value) values ('labels', new_labels) on conflict (key) do update set value = excluded.value;
  end if;
  insert into public.ui_config(key, value) values ('order', new_order) on conflict (key) do update set value = excluded.value;
  after_v := public._ui_view();
  perform public._log(u.username, 'UI_CONFIG', 'ui', 'OK', case when before_v = after_v then 'ไม่มีการเปลี่ยนแปลง' else 'แก้ชื่อ/ลำดับหัวข้อ: ' || public._ui_summary() end);
  return after_v;
end $$;
