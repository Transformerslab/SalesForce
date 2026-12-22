-- Sales Force on Supabase -- 90: ทีมเริ่มต้น (แก้ได้ในหน้า จัดการสิทธิ์ > ทีมและลูกทีม) -- ใส่เฉพาะตอนที่ยังไม่มีทีมเลย (รันซ้ำแล้วทีมที่ Admin ลบไปไม่กลับมา)
insert into public.teams(id, name, division, product, active, ord)
select * from (values
  ('TM01', 'SM1',  'TS', 'Group EB', true, 0),
  ('TM02', 'SM2',  'TS', 'Group EB', true, 1),
  ('TM03', 'SM3',  'TS', 'Group EB', true, 2),
  ('TM04', 'SM5',  'TS', 'IL',       true, 3),
  ('TM05', 'PSM2', 'TS', 'Group EB', true, 4),
  ('TM06', 'PSM3', 'TS', 'IL',       true, 5),
  ('TM07', 'AE',   'AC', 'Group EB', true, 6)) v(id, name, division, product, active, ord)
where not exists (select 1 from public.teams);
