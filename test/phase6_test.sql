-- ทดสอบระยะที่ 6 (สำรองข้อมูล) -- รันต่อจาก phase1-5 (ใช้ตัวช่วยใน schema t)
do $$
declare x jsonb; d jsonb; tb text; n int;
begin
  reset role;
  perform t.user2('p6ceo', 'P6 Admin', 'Admin', null, '{budget,prospect,admin}');
  perform t.user2('p6ceo2', 'P6 VP Adm', 'VP', null, '{budget,prospect,admin}');
  perform t.user2('p6mgr', 'P6 Manager', 'M', (select name from public.teams where active order by ord limit 1), '{budget,prospect,admin}');

  -- สิทธิ์
  perform t.as_user('p6mgr');
  perform t.denied('select public.api_admin_backup()', 403, 'สำรองข้อมูล: Manager ที่มีสิทธิ์ admin ใช้ไม่ได้ (เฉพาะ Admin)');
  reset role;
  perform t.ok(t.audit_last('BACKUP') = '- | DENIED | เฉพาะ Admin', 'สำรองข้อมูล: audit DENIED');
  perform t.as_user('p6ceo2');
  perform t.denied('select public.api_admin_backup()', 403, 'สำรองข้อมูล: VP ใช้ไม่ได้แม้มีสิทธิ์ admin');
  perform t.as_user(null);
  perform t.fails('select public.api_admin_backup()', '42501', 'สำรองข้อมูล: ยังไม่ล็อกอิน (anon) เรียกไม่ได้');

  -- Admin
  perform t.as_user('p6ceo');
  x := public.api_admin_backup();
  reset role;
  d := x->'data';
  perform t.ok(x->>'filename' ~ '^salesforce-backup-\d\d-\d\d-\d{4}-\d{4}\.json$', 'สำรองข้อมูล: ชื่อไฟล์มีวันเวลา');
  perform t.ok(d->>'format' = 'salesforce-backup' and d->>'version' = '1' and d->>'createdBy' = 'p6ceo', 'สำรองข้อมูล: หัวไฟล์');
  perform t.ok((select array_agg(k order by k) from jsonb_object_keys(d->'tables') k)
               = (select array_agg(c.relname::text order by c.relname::text) from pg_class c join pg_namespace s on s.oid = c.relnamespace where s.nspname = 'public' and c.relkind = 'r'),
               'สำรองข้อมูล: ครบทุกตารางใน public (ถ้าเพิ่มตารางใหม่ต้องเพิ่มใน api_admin_backup)');
  n := 0;
  for tb in select k from jsonb_object_keys(d->'tables') k loop
    -- audit_log ในฐานข้อมูลมากกว่า 1 แถว = บันทึก BACKUP OK ที่เขียนหลังอ่านข้อมูล
    if jsonb_array_length(d->'tables'->tb) + (case when tb = 'audit_log' then 1 else 0 end) <> t.q(format('select count(*) from public.%I', tb))::int or (d->'rows'->>tb)::int <> jsonb_array_length(d->'tables'->tb) then
      n := n + 1; raise notice 'FAIL: สำรองข้อมูล: จำนวนแถวไม่ตรง %', tb;
    end if;
  end loop;
  perform t.ok(n = 0, 'สำรองข้อมูล: จำนวนแถวทุกตารางตรงกับฐานข้อมูล');
  perform t.ok((d->'tables'->'prospects'->0) ? 'company' and not ((d->'tables'->'prospects'->0) ? 'co_norm'), 'สำรองข้อมูล: ดีลไม่มีคอลัมน์ที่คำนวณเอง');
  perform t.ok((select bool_and(e ? 'username' and e ? 'role' and not (e ? 'email') and not (e ? 'encrypted_password')) from jsonb_array_elements(d->'tables'->'profiles') e)
               and x::text not like '%encrypted_password%', 'สำรองข้อมูล: ไม่มีรหัสผ่านหรือข้อมูล auth');
  perform t.ok(t.audit_last('BACKUP') ~ '^- \| OK \| \d+ แถว$', 'สำรองข้อมูล: audit OK พร้อมจำนวนแถว');
  perform t.ok(t.q($q$select count(*) from public.audit_log where action = 'BACKUP' and usr = 'p6ceo' and result = 'OK'$q$) = '1', 'สำรองข้อมูล: บันทึก audit 1 ครั้งต่อการดาวน์โหลด');
end $$;
