-- ทดสอบระยะที่ 10 (สิทธิ์ Export รายคน) -- รันต่อจาก phase1-9
do $$
declare r jsonb; un text; n int;
begin
  reset role;
  perform t.ok((select column_default = 'false' from information_schema.columns where table_schema = 'public' and table_name = 'profiles' and column_name = 'can_export'), 'บัญชีใหม่เริ่มที่ Export ไม่ได้');
  perform t.user2('xadmin', 'X Admin', 'Admin', null, '{budget,prospect,admin}');
  insert into public.teams(id, name, division, product, active, ord) values ('XA', 'TXA', 'TS', 'Group EB', true, 99), ('XB', 'TXB', 'TS', 'Group EB', true, 100) on conflict (id) do nothing;
  perform t.user2('xvp', 'X VP', 'VP', null, '{budget,prospect,admin}');
  perform t.user2('xm', 'X M', 'M', 'TXA', '{budget,prospect,admin}');
  perform t.user2('xs', 'X S', 'Sale Rep.', 'TXA', '{budget,prospect}');
  perform t.user2('xs2', 'X S2', 'Sale Rep.', 'TXA', '{budget,prospect}');
  perform t.user2('xnobgt', 'X NoBgt', 'Sale Rep.', 'TXB', '{prospect}');
  reset role;
  perform t.user2('xpend', 'X Pend', 'Sale Rep.', 'TXA', '{prospect}');
  reset role; update public.profiles set pending = true, active = false where username = 'xpend';
  delete from public.team_access a using public.profiles p where p.id = a.user_id and p.username = 'xvp' and a.team_id <> 'XA';
  perform t.as_user('xs');  perform public.api_prospect_create(t.body('บริษัท เอ็กซ์หนึ่ง จำกัด', ''));
  perform t.as_user('xs2'); perform public.api_prospect_create(t.body('บริษัท เอ็กซ์สอง จำกัด', ''));

  -- เริ่มต้น: ทุกคนยกเว้น Admin Export ไม่ได้
  foreach un in array array['xvp', 'xm', 'xs'] loop
    perform t.as_user(un);
    perform t.ok(not (public.api_me()->>'canExport')::boolean and not (public.api_prospects_meta()->>'canExport')::boolean, un || ': ไม่เห็นปุ่ม Export');
    perform t.denied($q$select public.api_prospects_export('{}')$q$, 403, un || ': Export Prospect ถูกปฏิเสธ');
    perform t.denied($q$select public.api_export_check('{"kind":"performance"}')$q$, 403, un || ': Export Budget ถูกปฏิเสธ');
    perform t.denied(format($q$select public.api_admin_export_set('{"id":"%s","allow":true}')$q$, un), 403, un || ': ให้สิทธิ์ตัวเองไม่ได้');
    perform t.denied('select public.api_admin_exports()', 403, un || ': เปิดหน้าสิทธิ์ Export ไม่ได้');
  end loop;
  perform t.as_user('xadmin');
  perform t.ok((public.api_me()->>'canExport')::boolean and public.api_export_check('{"kind":"target"}')->>'ok' = 'true' and public.api_prospects_export('{}') ? 'csv', 'Admin Export ได้เสมอ');

  -- Admin ให้สิทธิ์รายคน
  r := public.api_admin_exports();
  perform t.ok(r->'users' @> '[{"id":"xadmin","canExport":true,"always":true},{"id":"xs","canExport":false,"always":false}]', 'หน้าสิทธิ์ Export แสดงสถานะรายคน');
  perform t.ok(not (r->'users' @> '[{"id":"xpend"}]'), 'บัญชีรออนุมัติไม่อยู่ในรายการ');
  r := public.api_admin_export_set('{"id":"xs","allow":true}');
  perform t.ok((r->>'canExport')::boolean, 'ให้สิทธิ์ Sale Rep. ได้');
  perform public.api_admin_export_set('{"id":"xvp","allow":true}');
  perform t.as_user('xs');
  r := public.api_prospects_export('{}');
  perform t.ok(r->>'csv' like '%เอ็กซ์หนึ่ง%' and r->>'csv' not like '%เอ็กซ์สอง%', 'Sale Rep. ที่ได้สิทธิ์ Export ได้เฉพาะดีลของตัวเอง');
  perform t.ok(public.api_export_check('{"kind":"performance"}')->>'ok' = 'true', 'Export Budget ได้');
  perform t.fails($q$select public.api_export_check('{"kind":"x"}')$q$, 'PT400', 'ประเภทไฟล์ผิด');
  perform t.as_user('xvp');
  r := public.api_prospects_export('{}');
  perform t.ok(r->>'csv' like '%เอ็กซ์หนึ่ง%' and r->>'csv' like '%เอ็กซ์สอง%', 'VP ที่ได้สิทธิ์ Export ทีมที่ดูแล');
  perform t.as_user('xs2');
  perform t.denied($q$select public.api_prospects_export('{}')$q$, 403, 'คนอื่นในทีมเดียวกันยัง Export ไม่ได้');

  -- แก้ข้อมูลผู้ใช้แล้วสิทธิ์ไม่หาย / ให้สิทธิ์ผ่านหน้าผู้ใช้ไม่ได้
  perform t.as_user('xadmin');
  perform public.api_admin_update_user('xs', '{"role":"AM","type":"Sale","team":"TXA","active":true,"modules":["budget","prospect"]}');
  perform public.api_admin_update_user('xs2', '{"role":"AM","type":"Sale","team":"TXA","active":true,"modules":["budget","prospect"],"canExport":true,"can_export":true}');
  reset role;
  perform t.ok((t.prof('xs')).can_export and not (t.prof('xs2')).can_export, 'บันทึกหน้าผู้ใช้ไม่เปลี่ยนสิทธิ์ Export');

  -- ถอนสิทธิ์มีผลทันที
  perform t.as_user('xadmin');
  perform public.api_admin_export_set('{"id":"xs","allow":false}');
  perform t.as_user('xs');
  perform t.denied($q$select public.api_prospects_export('{}')$q$, 403, 'ถอนสิทธิ์แล้ว Export Prospect ไม่ได้ทันที');
  perform t.denied($q$select public.api_export_check('{"kind":"actual"}')$q$, 403, 'ถอนสิทธิ์แล้ว Export Budget ไม่ได้ทันที');

  -- ข้อจำกัดอื่น
  perform t.as_user('xadmin');
  perform t.fails($q$select public.api_admin_export_set('{"id":"xadmin","allow":false}')$q$, 'PT400', 'ถอนสิทธิ์ของ Admin ไม่ได้');
  perform t.fails($q$select public.api_admin_export_set('{"id":"nope","allow":true}')$q$, 'PT404', 'ไม่พบผู้ใช้');
  perform t.fails($q$select public.api_admin_export_set('{"id":"xpend","allow":true}')$q$, 'PT404', 'ให้สิทธิ์บัญชีรออนุมัติไม่ได้');
  perform t.fails($q$select public.api_admin_export_set('{"id":"xs","allow":"yes"}')$q$, 'PT400', 'ค่าไม่ถูกต้อง');
  perform public.api_admin_export_set('{"id":"xnobgt","allow":true}');
  perform t.as_user('xnobgt');
  perform t.denied($q$select public.api_export_check('{"kind":"performance"}')$q$, 403, 'ไม่มีเมนู Budget: Export Budget ไม่ได้ แม้มีสิทธิ์ Export');
  reset role;
  perform t.ok(exists (select 1 from public.audit_log where action = 'EXPORT_ACCESS' and target = 'xs' and result = 'OK' and detail like 'ให้สิทธิ์%')
           and exists (select 1 from public.audit_log where action = 'EXPORT_ACCESS' and target = 'xs' and result = 'OK' and detail like 'ถอนสิทธิ์%')
           and exists (select 1 from public.audit_log where action = 'EXPORT_ACCESS' and usr = 'xm' and result = 'DENIED(admin-only)'), 'audit บันทึกการให้/ถอนสิทธิ์และการพยายามให้สิทธิ์ตัวเอง');
  perform t.ok(exists (select 1 from public.audit_log where action = 'EXPORT' and usr = 'xs' and target = 'budget-performance' and result = 'OK')
           and exists (select 1 from public.audit_log where action = 'EXPORT' and usr = 'xs' and target = 'budget-actual' and result = 'DENIED'), 'audit บันทึกการ Export Budget');
  perform t.ok(not has_function_privilege('anon', 'public.api_export_check(jsonb)', 'execute') and not has_function_privilege('anon', 'public.api_admin_export_set(jsonb)', 'execute'), 'คนที่ไม่ล็อกอินเรียกไม่ได้');
end $$;
