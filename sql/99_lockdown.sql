-- Sales Force on Supabase -- 99: ล็อกสิทธิ์การเรียกฟังก์ชัน (รันเป็นไฟล์สุดท้าย และรันซ้ำทุกครั้งที่เพิ่ม/แก้ฟังก์ชัน)
-- กติกา: ฟังก์ชันที่ขึ้นต้น "api_" = ผู้ที่ล็อกอินแล้ว (authenticated) เรียกได้ ตรวจสิทธิ์จริงอยู่ในฟังก์ชัน
--        ฟังก์ชันที่ขึ้นต้น "_" = ตัวช่วยภายใน เรียกจากภายนอกไม่ได้
--        api_register_check = เปิดให้เรียกก่อนล็อกอินได้ (ใช้ตรวจข้อมูลก่อนสมัคร) เช่นเดียวกับ api_forgot_password (ฝากคำขอรีเซ็ตรหัสผ่าน)
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and (p.proname like 'api\_%' or p.proname like '\_%')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname like 'api\_%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
    if f.proname in ('api_register_check', 'api_forgot_password') then execute format('grant execute on function %s to anon, authenticated', f.sig); end if;
  end loop;
end $$;
-- ทุกตารางและ sequence ใน public: เปิด RLS (ไม่มี policy) และถอนสิทธิ์ anon/authenticated ทั้งหมด (รวมตารางที่เพิ่มในระยะถัดไปอัตโนมัติ)
do $$
declare t record;
begin
  for t in select c.oid::regclass as rel, c.relkind from pg_class c join pg_namespace n on n.oid = c.relnamespace
           where n.nspname = 'public' and c.relkind in ('r', 'p', 'S', 'v', 'm')
  loop
    execute format('revoke all on %s from public, anon, authenticated', t.rel);
    if t.relkind in ('r', 'p') then execute format('alter table %s enable row level security', t.rel); end if;
  end loop;
end $$;
