#!/usr/bin/env bash
# รันชุดทดสอบ SQL บน Postgres ในเครื่อง (Linux/macOS) -- เทียบเท่า run-tests.ps1 -- สร้างฐานข้อมูล sf ใหม่ทุกครั้ง
# ใช้: test/run-tests.sh            (ค่าเริ่มต้น: psql ใน PATH, ผู้ใช้ postgres, พอร์ต 5432)
#      PGPORT=54329 PSQL="sudo -u postgres psql" test/run-tests.sh
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
PSQL="${PSQL:-psql -U postgres}"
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
[ "$fail" -eq 0 ]
