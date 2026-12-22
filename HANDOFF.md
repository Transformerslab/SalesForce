# HANDOFF — ทำต่อด้วย Claude Code (Sales Force บน Supabase)

อ่าน `README.md` ก่อน (สถานะ + ขั้นตอนติดตั้ง) ไฟล์นี้คือกติกาสำหรับคนที่จะทำระยะถัดไปต่อ

## เป้าหมาย
ย้ายระบบ Sales Force เดิม (.NET `server.cs` ~2,000 บรรทัด 55 endpoint) ไปอยู่บน Supabase ทั้งหมด: หน้าเว็บบน GitHub Pages + ฐานข้อมูล/ล็อกอิน/กติกาสิทธิ์ใน Supabase ไม่มีเซิร์ฟเวอร์ของเราเอง ผู้ใช้ราว 20 คน สิทธิ์ CEO เห็นทุกทีม / Manager เห็นทีมตัวเอง / Member เห็นของตัวเอง ผู้ใช้เป็นคนไทย ข้อความหน้าจอและ error เป็นภาษาไทย

## สถาปัตยกรรม (ต้องรักษาไว้)
- `web/index.html` เรียก `fetch('/api/...')` เหมือนระบบเดิม `web/adapter.js` ดักแล้วแปลงเป็น `sb.rpc('api_xxx', ...)` หน้าเว็บไม่ควรรู้จัก Supabase โดยตรง เพิ่ม endpoint ใหม่ = เพิ่มแถวในตาราง `routes` ของ adapter + ฟังก์ชัน `api_*` ใน `sql/`
- **ทุกตารางปิด RLS และไม่มี policy** ผู้ใช้เข้าถึงข้อมูลได้เฉพาะผ่านฟังก์ชัน `public.api_*` (`security definer`) ที่ตรวจสิทธิ์เอง ห้ามเปิด policy ให้อ่านตารางตรงๆ
- ฟังก์ชัน `api_*` คืน `jsonb` รูปเดียวกับ JSON ที่ endpoint เดิมคืน (camelCase) เพื่อให้หน้าเว็บเดิมใช้ต่อได้
- ข้อผิดพลาด 2 แบบ (สำคัญ):
  - ความผิดพลาดทั่วไป -> `perform public._fail('PT400'|'PT403'|'PT404'|'PT409'|'PT429', 'ข้อความไทย')` (raise exception) adapter แปลง SQLSTATE เป็น HTTP status (ต้องขึ้นต้น `PT` เพราะ PostgREST ส่ง `PTxyz` เป็น HTTP xyz — ห้ามใช้ `P0xxx` ซึ่งจะกลายเป็น HTTP 500)
  - **การปฏิเสธที่ต้องบันทึก audit** (เช่นบล็อกบริษัทซ้ำ, ปฏิเสธสิทธิ์) -> `perform public._log(...)` แล้ว `return public._deny(status, 'ข้อความ', extra_jsonb)` **ห้าม raise** เพราะ raise จะย้อนธุรกรรมและ audit log ที่เพิ่งเขียนหายไป
- ตรวจผู้ใช้ด้วย `_me()` (login/อนุมัติ/เปิดใช้งาน/ไม่ติดสถานะต้องเปลี่ยนรหัสผ่าน) และตรวจโมดูลด้วย `_module_ok(u,'prospect')`
- ทุกครั้งที่เพิ่ม/แก้ฟังก์ชัน ต้องรัน `99_lockdown.sql` ใหม่ (ฟังก์ชัน `api_*` เปิดให้ผู้ล็อกอิน, ฟังก์ชัน `_*` ปิดจากภายนอก) แล้ว `build-sql.ps1` เพื่อสร้าง `sql/_all.sql`
- `_team_refs(team)` / `_team_ref_total(team)` (ฉบับล่าสุดอยู่ใน `07_team_moves.sql`) นับดีล เป้า ยอดจริง ประวัติสมาชิก ผู้ใช้จริง และการย้ายที่รอมีผล ถ้าระยะถัดไปเพิ่มตารางที่อ้างอิงทีม ให้ `create or replace` เพิ่มการนับในไฟล์ใหม่
- Budget เขียนผ่าน `_bgt_lock()` (advisory lock) ทุกครั้ง ฟังก์ชันใหม่ที่เพิ่ม/แก้ `budget_targets` / `budget_actuals` / `budget_ind_targets` (เช่น นำเข้า Excel) ต้องเรียก `_bgt_lock()` ก่อนตรวจและบันทึก
- ประวัติสมาชิกทีม (`member_history`) อัปเดตอัตโนมัติด้วยทริกเกอร์ `profiles_hist` (เรียก `_reconcile`) ทุกครั้งที่ role/team/pending ของ `profiles` เปลี่ยน (ใช้เดือนปัจจุบัน) โค้ดที่ต้องใช้เดือนอื่น (ย้ายทีม `_do_move`, เปลี่ยน Manager) **ปรับประวัติก่อน** (`_close_hist`/`_reconcile` ด้วยเดือนที่มีผล) แล้วจึงแก้ `profiles` ทริกเกอร์จะเห็นว่าประวัติตรงแล้วจึงไม่ทำอะไรเพิ่ม รายงานที่หาสมาชิกตามเดือนต้องอ่านผ่าน `_eff_hists()` (รวมการย้ายล่วงหน้าที่ยังไม่ถึงเดือน)
- Prospect เขียนผ่าน `_p_lock()` (advisory lock) ทุกครั้ง ฟังก์ชันใหม่ที่เพิ่ม/แก้ prospects (เช่น โอนดีล, นำเข้า Excel) ต้องเรียก `_p_lock()` ก่อนตรวจซ้ำและบันทึก งานที่แก้ทั้งดีล ยอดจริง และทีมของผู้ใช้ (ย้ายทีม) ใช้ `_tm_lock()` (= `_p_lock()` แล้ว `_bgt_lock()` ลำดับนี้เสมอ กัน deadlock)
- นำเข้า Excel: `api_admin_import_analyze` / `api_admin_import_commit` รับ `sh` = ข้อมูล Sheet ที่เบราว์เซอร์สกัดแล้ว (รูปแบบอยู่ที่หัวไฟล์ `08_import.sql`) ห้ามเปลี่ยนให้รับไฟล์ทั้งไฟล์ ตัวนำเข้าสร้างบัญชีรอเปิดใช้ด้วยการเพิ่มแถวใน `auth.users` และตั้ง `sf.placeholder = 1` ชั่วคราว ทริกเกอร์ `_on_auth_user_created` (ฉบับล่าสุดอยู่ใน `08_import.sql`) จึงสร้างโปรไฟล์ที่ไม่ต้องรออนุมัติ ถ้าแก้ทริกเกอร์ต้องคงกรณีนี้ไว้
- หน้าเว็บ: โค้ดอยู่ใน `web/app.js` (ไม่ใช่ใน `index.html`) เพราะ CSP ห้ามสคริปต์ inline และ handler แบบ `onclick="..."` ถ้าสร้าง HTML ด้วย template string ให้ผูก event ด้วย `.onclick = ...` หลังใส่ HTML เท่านั้น
- สำรองข้อมูล: ตารางใหม่ใน `public` ต้องเพิ่มใน `api_admin_backup` (`09_backup.sql`) ชุดทดสอบระยะที่ 6 ตรวจว่าครบ
- **ตำแหน่ง (ระยะที่ 8):** Admin / VP / AVP (ไม่สังกัดทีม) / M / AM / Sale Rep. ใช้ตัวช่วยใน `02_core.sql`: `_sees_all(u)` (Admin หรือ VP/AVP ที่ได้สิทธิ์ครบทุกทีม), `_teamless(role)`, `_senior_role(role)` (แต่งตั้งได้เฉพาะ Admin), `_is_sales(role)` (AM, Sale Rep. = เห็นเฉพาะงานตัวเอง), `_team_role(role)` (ถือดีลได้), `_scope_teams(u)` (VP/AVP = ทีมใน `team_access`) ให้ใช้ตัวช่วยเหล่านี้แทนการเทียบชื่อตำแหน่งตรงๆ · ตั้ง/แก้ Budget ตัดสินที่ `_bgt_can_manage` (Admin = ไม่ได้เสมอ)
- **รายการตัวเลือก (ระยะที่ 9):** ห้ามเขียนรายชื่อ Division / Product / Type / ตำแหน่งตายตัวในโค้ด ใช้ `_m_names(kind, active)` และ `_m_ok(kind, ชื่อ, ค่าเดิม)` · `profiles.role` = ระดับสิทธิ์เสมอ ส่วน `profiles.pos_name` = ชื่อตำแหน่งที่ Admin ตั้งเพิ่ม (ใช้แสดงเท่านั้น ห้ามใช้ตรวจสิทธิ์) · ตารางใหม่ที่อ้างค่าเหล่านี้ต้องเพิ่มใน `_m_used`
- **บัญชีที่ลบแล้ว:** `profiles.deleted_at` ไม่ว่าง = เก็บไว้แค่ชื่อสำหรับดีล/ยอดเดิม `profiles.id` ไม่มี foreign key ไป `auth.users` แล้ว (ทริกเกอร์ `on_auth_user_deleted` ลบโปรไฟล์ตามแทน) โค้ดใหม่ที่ค้นผู้ใช้ด้วยชื่อหรือแสดงรายชื่อต้องกรอง `deleted_at is null`
- **Remark:** ทริกเกอร์ `prospects_remark_log` เก็บทุกข้อความลง `prospect_remarks` ถ้าเขียนโค้ดที่คืนค่าเดิม (ไม่ใช่การเขียน Remark ใหม่) ให้ตั้ง `sf.no_remark` = 1 ชั่วคราว
- ดีลที่ลบย้ายไป `prospects_trash` (ไม่ใช่คอลัมน์ deleted_at) โค้ดที่อ่าน `prospects` จึงไม่ต้องกรองดีลที่ลบ · รหัสดีลใหม่ต้องไม่ชนรหัสใน `prospects_trash` (ทำแล้วในหน้าจอและตัวนำเข้า) · การแก้ข้อมูลที่ต้องเก็บก่อน/หลัง ใช้ `_log_change(usr, action, target, result, detail, before, after)`
- การย้ายทีมล่วงหน้าที่ถึงเดือนแล้วถูกใช้จริงใน `_me()` (เรียก `_apply_due()`) ฉบับล่าสุดของ `_me` อยู่ใน `07_team_moves.sql` ถ้าแก้ `_me` ต้องคงการเรียกนี้ไว้ และฟังก์ชันที่เรียก `_me()` ต้องไม่ประกาศเป็น `stable`/`immutable` (เพราะ `_me` อาจเขียนข้อมูล)

## แผนระยะที่เหลือ
2. ~~**Prospect**~~ **ทำแล้ว** (`sql/05_prospects.sql`, `test/phase2_test.sql`) ดู README หัวข้อ "Prospect: สิ่งที่ต่างจากระบบเดิม"
3. ~~**Budget**~~ **ทำแล้ว** (`sql/06_budget.sql`, `test/phase3_test.sql`) ดู README หัวข้อ "Budget: สิ่งที่ต่างจากระบบเดิม"
4. ~~**ย้ายทีม / Manager / โอนดีล**~~ **ทำแล้ว** (`sql/07_team_moves.sql`, `test/phase4_test.sql`) ดู README หัวข้อ "ย้ายทีม / Manager / โอนดีล: สิ่งที่ต่างจากระบบเดิม"
5. ~~**นำเข้า Excel**~~ **ทำแล้ว** (`sql/08_import.sql`, `web/xlsx-local.js`, `test/phase5_test.sql`) อ่านไฟล์ในเบราว์เซอร์ด้วยตัวอ่านที่เขียนเอง (ไม่ใช้ไลบรารีภายนอก) ส่งเฉพาะค่าที่แมปเป็น JSON ดู README หัวข้อ "นำเข้า Excel: สิ่งที่ต่างจากระบบเดิม"
6. ~~**เก็บงาน**~~ **ทำแล้ว** (`sql/09_backup.sql`, `web/app.js`, `test/phase6_test.sql`) ดู README หัวข้อ "สำรองข้อมูล", "ความปลอดภัยของหน้าเว็บ", "มือถือ"
7. ~~**บทบาท Admin / Senior Manager + ลบแบบกู้คืนได้ + Audit ก่อน/หลัง**~~ **ทำแล้ว** (แก้ใน `sql/01..09`, `web/app.js`, `test/phase7_test.sql`) ตามคำขอของผู้ใช้ (ไม่มีในระบบเดิม) (ชื่อบทบาทถูกแทนที่ในระยะที่ 8)
8. ~~**ตำแหน่งใหม่ + Type + สิทธิ์ดูรายทีม + Remark ย้อนหลัง + ลบผู้ใช้**~~ **ทำแล้ว** (`sql/10_delete_user.sql` และแก้ใน `sql/01..09`, `web/app.js`, `test/phase8_test.sql`) ตามคำขอของผู้ใช้ ดู README หัวข้อ "ตำแหน่งและสิทธิ์"
9. ~~**ข้อมูลตัวเลือกที่ Admin จัดการเอง**~~ **ทำแล้ว** (`sql/11_master.sql`, `sql/92_seed_master.sql` และแก้ใน `sql/01..09`, `web/app.js`, `test/phase9_test.sql`) ดู README หัวข้อ "ข้อมูลตัวเลือก"
10. ~~**สิทธิ์ Export รายคน**~~ **ทำแล้ว** (`sql/12_export.sql`, `profiles.can_export`, `test/phase10_test.sql`) ดู README หัวข้อ "สิทธิ์ Export" · ปุ่ม Export ใหม่ทุกปุ่มต้องตรวจ `_can_export(u)` ในฐานข้อมูล ไม่ใช่แค่ซ่อนปุ่ม

ทุกระยะทำครบแล้ว ขั้นถัดไปคือติดตั้งกับ Supabase จริงและทดสอบตามเช็กลิสต์ข้อ 6 ใน README

## แหล่งอ้างอิงของกติกาเดิม
ตรรกะที่ต้องย้ายอยู่ใน `reference/server.cs` (สำเนาของระบบเดิม ใช้เป็นสเปกอ่านอย่างเดียว ไม่ได้ใช้รัน) ให้อ่านเป็น "สเปก" แล้วเขียนเป็น SQL ที่ทำงานเท่ากัน ห้ามเดา โดยเฉพาะกติกาบล็อกบริษัทซ้ำ (`NormCo`, `DupFind`, `DupBlocks`), สิทธิ์ `CanSeeP`, การคำนวณ Forecast
**ข้อควรระวัง:** `seed.json` ในชุดเดิมมีตัวเลขเบี้ยจริง **ห้ามนำขึ้น GitHub/Claude/บริการภายนอก** ใช้ข้อมูลสมมติเท่านั้น ห้ามนำไฟล์ Excel จริงขึ้น repo

## วิธีทดสอบ (ต้องผ่านก่อนส่งทุกระยะ)
- SQL: `test/run-tests.ps1` (Windows) หรือ `test/run-tests.sh` (Linux/macOS: `PSQL="psql -h 127.0.0.1 -p 54329 -U postgres" test/run-tests.sh`) ใช้ Postgres ธรรมดาในเครื่อง (ไม่ต้องมี Supabase) สร้างฐาน `sf` ใหม่ทุกครั้ง รัน `test/00_stub_supabase.sql` (จำลอง `auth`) + `sql/*.sql` + `test/*_test.sql` ค่าเริ่มต้นชี้ไปที่ `%TEMP%\pgtest\x\pgsql\bin` พอร์ต 54329 ปรับด้วยพารามิเตอร์ ติดตั้ง Postgres 17 (ZIP จาก EnterpriseDB) ในเครื่องก่อน ชุดทดสอบปัจจุบัน 777 ข้อ ต้องไม่มี `FAIL`/`ERROR` เพิ่มไฟล์ `test/phaseN_test.sql` ตามรูปแบบ `phase1_test.sql` (helper `t.as_user`, `t.fails`, `t.denied`, `t.signup`)
- หน้าเว็บ: ใช้ `test/fake-supabase.cs` (ต้องใช้ .NET 10 SDK เพราะเป็น `dotnet run ไฟล์.cs`; บน Ubuntu 24.04 ติดตั้งด้วย `apt-get install dotnet-sdk-10.0`) (`dotnet run fake-supabase.cs -- <web> <jwt-secret> <port>`) + PostgREST ชี้ฐานทดสอบ เปิดหน้าด้วยเบราว์เซอร์ทดสอบทุกหน้าที่แตะ (หยุด PostgREST และตัวจำลองก่อนรัน `run-tests.ps1` ไม่งั้น drop ฐานข้อมูลไม่ได้) PostgREST ต้องมี PATH ชี้ `bin` ของ Postgres (ต้องการ libpq)
- ทดสอบสิทธิ์ทุกบทบาท (anon / pending / Sale Rep. / AM / M / AVP / VP / Admin) และกรณีเรียก RPC ตรงข้ามหน้าเว็บ

## สิ่งที่ยังไม่เคยตรวจกับ Supabase จริง
ดู `README.md` หัวข้อ "สถานะ" ทดสอบตามเช็กลิสต์ข้อ 6 ทันทีที่มีโปรเจกต์จริง และ **แจ้งผลตามจริง** ถ้าอะไรไม่ผ่านหรือยังไม่ได้ทดสอบ

## คำสั่งเริ่มต้นที่แนะนำให้ใส่ใน Claude Code
> อ่าน HANDOFF.md และ README.md ในโฟลเดอร์นี้ จากนั้นช่วยติดตั้งกับ Supabase จริงและทดสอบตามเช็กลิสต์ข้อ 6 ใน README (ทุกขั้นที่แตะ Supabase จริงต้องถามก่อน) ตามสถาปัตยกรรมและกติกาใน HANDOFF.md โดยใช้ `server.cs` เดิมเป็นสเปก เขียนชุดทดสอบ SQL เพิ่ม รันให้ผ่านทั้งหมด และทดสอบหน้าเว็บกับตัวจำลองในเครื่อง ห้ามใช้ข้อมูลจริง ห้ามเผยแพร่หรืออัปโหลดอะไรขึ้นอินเทอร์เน็ต และรายงานสิ่งที่ยังไม่ได้ทดสอบตามจริง
