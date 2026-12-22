-- Sales Force on Supabase -- 91: รายชื่อบริษัทประกัน (ตรงกับ Insurers ใน server.cs) -- ใส่เฉพาะตอนที่ยังไม่มีรายชื่อเลย (รันซ้ำแล้วชื่อที่ Admin ลบไปไม่กลับมา)
insert into public.insurers(name, ord)
select x, o from unnest(array['MTL','GEN','TLI','AZAY','OCEAN','BLA','MSIG','SE LIFE','FALCON','TIP','STARR','PACIFIC CROSS','CHUBB',
  'TOKIO MARINE','DHIPAYA','GT','LMG','AIA','KT-AXA','RABBIT LIFE','ALLIANZ','SAHA LIFE','PHILLIP LIFE','THAI HEALTH','OTHER']) with ordinality a(x, o)
where not exists (select 1 from public.insurers);
