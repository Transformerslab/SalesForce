#!/usr/bin/env bash
# รันชุดทดสอบ SQL บน Postgres ในเครื่อง (Linux/macOS) -- เทียบเท่า run-tests.ps1 -- สร้างฐานข้อมูล sf ใหม่ทุกครั้ง
# ใช้: test/setup-local.sh && test/run-tests.sh   (ค่าเริ่มต้น: Postgres ทดสอบที่ 127.0.0.1:54329)
#      PSQL="psql -h ... -p ... -U postgres" test/run-tests.sh   (ใช้ Postgres ตัวอื่น)
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
PSQL="${PSQL:-psql -h 127.0.0.1 -p 54329 -U postgres}"
export PGCLIENTENCODING=UTF8
$PSQL -q -c "drop database if exists sf" -c "create database sf" >/dev/null 2>&1
files=("$root/test/00_stub_supabase.sql")
for f in $(ls "$root"/sql/*.sql | grep -v '/_all.sql$' | sort); do files+=("$f"); done
for f in $(ls "$root"/test/*_test.sql | sort -V); do files+=("$f"); done
out="$(for f in "${files[@]}"; do $PSQL -d sf -q -f "$f" 2>&1; done)"
lines="$(printf '%s\n' "$out" | grep -E 'PASS:|FAIL:|ERROR' | sed -E 's/^psql.*(NOTICE|ERROR):[[:space:]]+/\1 /')"
printf '%s\n' "$lines"
pass=$(printf '%s\n' "$lines" | grep -c 'PASS:')
fail=$(printf '%s\n' "$lines" | grep -cE 'FAIL:|ERROR')
echo "---- ผ่าน $pass / ล้มเหลว $fail ----"
[ "$pass" -gt 0 ] || { echo "ไม่มีข้อใดรันเลย: Postgres เปิดอยู่ไหม? ลอง test/setup-local.sh"; exit 1; }
[ "$fail" -eq 0 ]
