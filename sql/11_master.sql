-- Sales Force on Supabase -- 11: หน้า "ข้อมูลตัวเลือก" (ระยะที่ 9, เฉพาะ Admin)
-- Admin เพิ่ม / เปิด-ปิด / เรียงลำดับ / ลบ (เฉพาะที่ไม่มีข้อมูลใช้อยู่) ได้เอง: Division, Product, Type, ตำแหน่ง, บริษัทประกัน
-- เปลี่ยนชื่อไม่ได้ เพราะข้อมูลเดิมอ้างด้วยชื่อ (เพิ่มชื่อใหม่แล้วปิดชื่อเดิมแทน)

create or replace function public._m_items(p_kind text) returns table(name text, base text, active boolean, ord int) language sql stable security definer set search_path = public, pg_temp as $$
  select m.name, m.base, m.active, m.ord from public.master_items m where m.kind = p_kind and p_kind <> 'insurer'
  union all
  select i.name, null, i.active, i.ord from public.insurers i where p_kind = 'insurer'
$$;

-- จำนวนข้อมูลที่ใช้ค่านี้อยู่ (รวมดีลในถังขยะ เพราะกู้คืนได้)
create or replace function public._m_used(p_kind text, p_name text) returns bigint language sql stable security definer set search_path = public, pg_temp as $$
  select case p_kind
    when 'division' then (select count(*) from public.teams where division = p_name)
    when 'bgt_product' then (select count(*) from public.teams where product = p_name) + (select count(*) from public.budget_targets where product = p_name)
                          + (select count(*) from public.budget_actuals where product = p_name)
    when 'p_product' then (select count(*) from public.prospects where products = p_name) + (select count(*) from public.prospects_trash where row->>'products' = p_name)
    when 'type' then (select count(*) from public.profiles where sales_type = p_name and deleted_at is null)
    when 'position' then (select count(*) from public.profiles where coalesce(pos_name, role) = p_name and deleted_at is null)
    when 'insurer' then (select count(*) from public.prospects where insurer = p_name or p_name = any (insurer_quot))
                      + (select count(*) from public.prospects_trash where row->>'insurer' = p_name or coalesce(row->'insurer_quot', '[]'::jsonb) ? p_name)
    else 0 end
$$;

-- ผ่านเฉพาะ Admin: คืน null ถ้าผ่าน
create or replace function public._m_gate(u public.profiles, p_action text, p_target text) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if u.role = 'Admin' and public._has(u, 'admin') then return null; end if;
  if p_action <> '' then perform public._log(u.username, p_action, coalesce(p_target, ''), 'DENIED(admin-only)'); end if;
  return public._deny(403, 'จัดการข้อมูลตัวเลือกได้เฉพาะ Admin');
end $$;

create or replace function public._m_kind(b jsonb) returns text language plpgsql stable security definer set search_path = public, pg_temp as $$
declare k text := b->>'kind';
begin
  if k is null or k <> all (array['division', 'bgt_product', 'p_product', 'type', 'position', 'insurer']) then perform public._fail('PT400', 'ประเภทรายการไม่ถูกต้อง'); end if;
  return k;
end $$;

create or replace function public._m_view(p_kind text) returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('name', x.name, 'base', x.base, 'active', x.active, 'fixed', x.base is not null and x.base = x.name,
           'used', public._m_used(p_kind, x.name)) order by x.ord, x.name), '[]'::jsonb) from public._m_items(p_kind) x
$$;

create or replace function public.api_admin_master() returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb;
begin
  u := public._me();
  g := public._m_gate(u, '', ''); if g is not null then return g; end if;
  return jsonb_build_object('lists', (select jsonb_object_agg(k, public._m_view(k)) from unnest(array['division', 'bgt_product', 'p_product', 'type', 'position', 'insurer']) k),
    'bases', jsonb_build_array('VP', 'AVP', 'M', 'AM', 'Sale Rep.'), 'insurerSort', public._ins_mode());
end $$;

-- b: {kind, name, base?}
create or replace function public.api_admin_master_add(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; k text; nm text; bs text; dup text; mx int; o int;
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_ADD', b->>'name'); if g is not null then return g; end if;
  k := public._m_kind(b);
  perform pg_advisory_xact_lock(7261009);
  nm := regexp_replace(btrim(coalesce(b->>'name', '')), '\s+', ' ', 'g');
  mx := case when k = 'insurer' then 40 when k in ('division', 'type', 'position') then 20 else 30 end;
  if nm = '' or char_length(nm) > mx then perform public._fail('PT400', 'กรุณากรอกชื่อ (ไม่เกิน ' || mx || ' ตัวอักษร)'); end if;
  if nm ~ '[[:cntrl:]<>"|]' then perform public._fail('PT400', 'ชื่อห้ามมีเครื่องหมาย < > " |'); end if;
  if k = 'insurer' and nm like '%/%' then perform public._fail('PT400', 'ชื่อบริษัทประกันห้ามมี / (ใช้คั่นหลายบริษัทในไฟล์นำเข้า)'); end if;
  if upper(nm) = 'ALL' or (k = 'position' and upper(nm) = 'ADMIN') then perform public._fail('PT400', 'ชื่อ "' || nm || '" สงวนไว้ให้ระบบใช้'); end if;
  select x.name into dup from public._m_items(k) x where upper(regexp_replace(x.name, '\s', '', 'g')) = upper(regexp_replace(nm, '\s', '', 'g')) limit 1;
  if found then perform public._fail('PT409', 'มี "' || dup || '" อยู่แล้ว (ไม่สนตัวพิมพ์และช่องว่าง) ถ้าปิดใช้อยู่ให้เปิดใช้แทน'); end if;
  if k = 'position' then
    bs := b->>'base';
    if bs is null or bs <> all (array['VP', 'AVP', 'M', 'AM', 'Sale Rep.']) then perform public._fail('PT400', 'กรุณาเลือกว่าตำแหน่งใหม่ใช้สิทธิ์เหมือนตำแหน่งใด'); end if;
  end if;
  select coalesce(max(x.ord), 0) + 1 into o from public._m_items(k) x;
  if k = 'insurer' then insert into public.insurers(name, ord) values (nm, o); perform public._ins_resort();
  else insert into public.master_items(kind, name, base, ord) values (k, nm, bs, o); end if;
  perform public._log(u.username, 'MASTER_ADD', k || ':' || nm, 'OK', case when bs is not null then 'ใช้สิทธิ์เหมือน ' || bs else '' end);
  return jsonb_build_object('ok', true, 'items', public._m_view(k));
end $$;

-- เปิด/ปิดใช้ b: {kind, name, active}
create or replace function public.api_admin_master_update(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; k text; x record; act boolean;
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_UPDATE', b->>'name'); if g is not null then return g; end if;
  k := public._m_kind(b);
  if jsonb_typeof(b->'active') is distinct from 'boolean' then perform public._fail('PT400', 'ข้อมูลไม่ถูกต้อง'); end if;
  act := (b->>'active')::boolean;
  perform pg_advisory_xact_lock(7261009);
  select * into x from public._m_items(k) i where i.name = b->>'name';
  if not found then perform public._fail('PT404', 'ไม่พบรายการนี้ กรุณารีเฟรช'); end if;
  if x.base = x.name and not act then perform public._fail('PT400', 'ตำแหน่งหลักของระบบปิดไม่ได้'); end if;
  if x.active and not act and (select count(*) from public._m_items(k) i where i.active) <= 1 then perform public._fail('PT400', 'ต้องมีรายการที่เปิดใช้อย่างน้อย 1 รายการ'); end if;
  if x.active <> act then
    if k = 'insurer' then update public.insurers i set active = act where i.name = x.name;
    else update public.master_items m set active = act where m.kind = k and m.name = x.name; end if;
    perform public._log(u.username, 'MASTER_UPDATE', k || ':' || x.name, 'OK', case when act then 'เปิดใช้' else 'ปิดใช้' end);
  end if;
  return jsonb_build_object('ok', true, 'items', public._m_view(k));
end $$;

-- เรียงลำดับ b: {kind, names: [ทุกชื่อตามลำดับใหม่]} -- จัดลำดับบริษัทประกันเอง = เลิกเรียงอัตโนมัติ
create or replace function public.api_admin_master_order(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; k text; ns text[]; cur text[];
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_ORDER', b->>'kind'); if g is not null then return g; end if;
  k := public._m_kind(b);
  if jsonb_typeof(b->'names') is distinct from 'array' then perform public._fail('PT400', 'ข้อมูลไม่ถูกต้อง'); end if;
  perform pg_advisory_xact_lock(7261009);
  select array_agg(x order by o) into ns from jsonb_array_elements_text(b->'names') with ordinality a(x, o);
  select array_agg(i.name order by i.ord, i.name) into cur from public._m_items(k) i;
  if (select array_agg(x order by x collate "C") from unnest(ns) x) is distinct from (select array_agg(x order by x collate "C") from unnest(cur) x) then
    perform public._fail('PT409', 'รายการเปลี่ยนไปแล้ว กรุณารีเฟรชแล้วเรียงใหม่');
  end if;
  if ns <> cur then
    if k = 'insurer' then
      insert into public.ui_config(key, value) values ('insurer_sort', '"manual"') on conflict (key) do update set value = excluded.value;
      update public.insurers i set ord = a.o from unnest(ns) with ordinality a(x, o) where i.name = a.x;
    else update public.master_items m set ord = a.o from unnest(ns) with ordinality a(x, o) where m.kind = k and m.name = a.x; end if;
    perform public._log(u.username, 'MASTER_ORDER', k, 'OK', array_to_string(ns, ', '));
  end if;
  return jsonb_build_object('ok', true, 'items', public._m_view(k));
end $$;

-- ระยะที่ 11: วิธีเรียงบริษัทประกัน b: {mode: "alpha" | "manual"}
create or replace function public.api_admin_insurer_sort(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; md text := b->>'mode';
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_ORDER', 'insurer'); if g is not null then return g; end if;
  if md is null or md not in ('alpha', 'manual') then perform public._fail('PT400', 'วิธีเรียงไม่ถูกต้อง'); end if;
  perform pg_advisory_xact_lock(7261009);
  if public._ins_mode() <> md then
    insert into public.ui_config(key, value) values ('insurer_sort', to_jsonb(md)) on conflict (key) do update set value = excluded.value;
    perform public._ins_resort();
    perform public._log(u.username, 'MASTER_ORDER', 'insurer', 'OK', case when md = 'alpha' then 'เรียงตามตัวอักษรอัตโนมัติ' else 'จัดลำดับเอง' end);
  end if;
  return jsonb_build_object('ok', true, 'mode', md, 'items', public._m_view('insurer'));
end $$;

-- ลบ (เฉพาะที่ไม่มีข้อมูลใช้อยู่) b: {kind, name}
create or replace function public.api_admin_master_delete(b jsonb) returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.profiles; g jsonb; k text; x record; n bigint;
begin
  u := public._me();
  g := public._m_gate(u, 'MASTER_DELETE', b->>'name'); if g is not null then return g; end if;
  k := public._m_kind(b);
  perform pg_advisory_xact_lock(7261009);
  perform public._tm_lock();   -- กันดีล/เป้าใหม่ที่ใช้ค่านี้ถูกบันทึกระหว่างลบ
  select * into x from public._m_items(k) i where i.name = b->>'name';
  if not found then perform public._fail('PT404', 'ไม่พบรายการนี้ กรุณารีเฟรช'); end if;
  if x.base = x.name then perform public._fail('PT400', 'ตำแหน่งหลักของระบบลบไม่ได้'); end if;
  n := public._m_used(k, x.name);
  if n > 0 then
    perform public._log(u.username, 'MASTER_DELETE', k || ':' || x.name, 'DENIED(in use)', n || ' รายการ');
    return public._deny(409, 'ลบไม่ได้: มีข้อมูลใช้ "' || x.name || '" อยู่ ' || n || ' รายการ — ปิดใช้งานแทน');
  end if;
  if x.active and (select count(*) from public._m_items(k) i where i.active) <= 1 then perform public._fail('PT400', 'ต้องมีรายการที่เปิดใช้อย่างน้อย 1 รายการ'); end if;
  if k = 'insurer' then
    delete from public.import_ins_alias where value = x.name;   -- ไม่ให้การนำเข้าครั้งหน้าจับคู่กลับมาที่ชื่อที่ลบแล้ว
    delete from public.insurers i where i.name = x.name;
  else delete from public.master_items m where m.kind = k and m.name = x.name; end if;
  perform public._log(u.username, 'MASTER_DELETE', k || ':' || x.name, 'OK', case when x.base is not null then 'สิทธิ์ ' || x.base else '' end);
  return jsonb_build_object('ok', true, 'items', public._m_view(k));
end $$;
