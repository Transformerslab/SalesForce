#!/usr/bin/env bash
# ลองอัปเดตทับ: สร้างฐานด้วย SQL ของเวอร์ชันที่ใช้งานจริงอยู่ (พร้อมข้อมูลทดสอบ) แล้วรัน sql/_all.sql ปัจจุบันทับ 2 รอบ ต้องไม่มี error และข้อมูลไม่หาย
# ใช้: test/check-upgrade.sh [commit ที่ใช้งานจริงอยู่]    ค่าเริ่มต้น origin/main
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"; cd "$root"; ref="${1:-origin/main}"
export PATH="${PG_BIN:-/usr/lib/postgresql/16/bin}:$PATH" PGCLIENTENCODING=UTF8
U="postgres://postgres@127.0.0.1:54329"
./build-sql.sh >/dev/null; test/setup-local.sh >/dev/null
fresh() { psql -q "$U/postgres" -c "drop database if exists $1 with (force)" -c "create database $1" 2>/dev/null; }
fresh up_old; fresh up_new
{ git show "$ref:test/00_stub_supabase.sql"; echo; git show "$ref:sql/_all.sql"; echo
  for f in $(git ls-tree --name-only "$ref" test/ | grep '_test.sql$' | sort -V); do git show "$ref:$f"; echo; done; } | psql -q "$U/up_old" >/dev/null 2>&1
q() { psql -tA "$U/$1" -c "$2"; }
tabs=$(q up_old "select string_agg(tablename, ' ' order by tablename) from pg_tables where schemaname='public'")
counts() { for t in $tabs; do echo "$t=$(q up_old "select count(*) from public.$t")"; done; }
before=$(counts); [ "$(q up_old 'select count(*) from public.profiles')" -gt 0 ] || { echo "FAIL: ฐานเวอร์ชันเดิมไม่มีข้อมูล"; exit 1; }
for k in 1 2; do
  psql -q -v ON_ERROR_STOP=1 --single-transaction "$U/up_old" < sql/_all.sql 2>&1 | { grep -v NOTICE || true; }
  [ "${PIPESTATUS[0]}" -eq 0 ] || { echo "FAIL: อัปเดตรอบที่ $k มี error"; exit 1; }
done
bad=0
if ! diff <(echo "$before") <(counts); then echo "^ จำนวนแถวเปลี่ยน (< ก่อน  > หลัง) ต้องอธิบายได้ทุกบรรทัด"; bad=1; fi
{ cat test/00_stub_supabase.sql; echo; cat sql/_all.sql; } | psql -q "$U/up_new" >/dev/null 2>&1
a=$(psql -tA "$U/up_old" -f test/fingerprint.sql); b=$(psql -tA "$U/up_new" -f test/fingerprint.sql)
[ "$a" = "$b" ] || { echo "FAIL: ฟังก์ชันหลังอัปเดต ($a) ไม่ตรงกับติดตั้งใหม่ ($b) อาจมีฟังก์ชันเก่าค้าง"; bad=1; }
x=$(q up_old "select string_agg(relname, ', ') from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and relkind='r' and not relrowsecurity"); [ -z "$x" ] || { echo "FAIL: ตารางไม่เปิด RLS: $x"; bad=1; }
x=$(q up_old "select string_agg(proname, ', ') from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and proname like '\_%' and (has_function_privilege('authenticated',p.oid,'execute') or has_function_privilege('anon',p.oid,'execute'))"); [ -z "$x" ] || { echo "FAIL: ฟังก์ชันภายในเปิดให้ภายนอก: $x"; bad=1; }
echo "ลายนิ้วมือ: $b"
[ $bad -eq 0 ] && echo "---- อัปเดตทับ $(git rev-parse --short "$ref") ได้ ข้อมูลครบ ----" || exit 1
