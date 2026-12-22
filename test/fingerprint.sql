-- ลายนิ้วมือของฟังก์ชันทั้งหมด (อ่านอย่างเดียว) -- รันกับฐานจริงแล้วเทียบกับบรรทัด "ลายนิ้วมือ" ที่ test/check-upgrade.sh แสดง ต้องตรงกันทุกตัว
select count(*) || ' ' || md5(string_agg(p.proname || md5(replace(p.prosrc, chr(13), '')), ',' order by p.proname collate "C", md5(replace(p.prosrc, chr(13), '')))) as fingerprint
from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public';
