-- Sales Force on Supabase -- 91: รายชื่อบริษัทประกัน (ตรงกับ Insurers ใน server.cs) -- รันซ้ำได้ ไม่ทับของเดิม
insert into public.insurers(name, ord)
select x, o from unnest(array['MTL','GEN','TLI','AZAY','OCEAN','BLA','MSIG','SE LIFE','FALCON','TIP','STARR','PACIFIC CROSS','CHUBB',
  'TOKIO MARINE','DHIPAYA','GT','LMG','AIA','KT-AXA','RABBIT LIFE','ALLIANZ','SAHA LIFE','PHILLIP LIFE','THAI HEALTH','OTHER']) with ordinality a(x, o)
on conflict (name) do nothing;
