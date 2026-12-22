-- Sales Force on Supabase -- 92: รายการตัวเลือกเริ่มต้น (แก้ได้ในหน้า จัดการสิทธิ์ > ข้อมูลตัวเลือก)
-- แต่ละรายการใส่เฉพาะตอนที่ยังว่างอยู่ รันซ้ำแล้วไม่ทับของที่ Admin แก้หรือลบไว้
insert into public.master_items(kind, name, ord)
select v.kind, v.name, v.ord from (values
  ('division', 'TS', 1), ('division', 'AC', 2),
  ('bgt_product', 'Group EB', 1), ('bgt_product', 'IL', 2),
  ('p_product', 'Group EB', 1), ('p_product', 'CO-OP', 2), ('p_product', 'IL', 3), ('p_product', 'Family Club', 4),
  ('type', 'AE', 1), ('type', 'Sale', 2)) v(kind, name, ord)
where not exists (select 1 from public.master_items m where m.kind = v.kind);
-- ตำแหน่งหลักของระบบต้องมีครบเสมอ
insert into public.master_items(kind, name, base, ord)
select 'position', x, x, o from unnest(array['VP', 'AVP', 'M', 'AM', 'Sale Rep.']) with ordinality a(x, o)
on conflict (kind, name) do nothing;
