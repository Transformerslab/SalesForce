#!/usr/bin/env bash
# ทดสอบหน้าเว็บด้วยเบราว์เซอร์จริงกับ Postgres + PostgREST ในเครื่อง ทุกชุดรันพร้อมกัน (ชุดละฐานข้อมูล/พอร์ต)
# ใช้: test/run-e2e.sh                    ทุกชุด
#      test/run-e2e.sh budget positions   เฉพาะบางชุด
# ภาพหน้าจอและผลละเอียดอยู่ที่ $SF_TEST_DIR/e2e/<ชุด>/ (ค่าเริ่มต้น /tmp/sf-test)
# เพิ่มชุดใหม่: เขียน test/e2e/<ชื่อ>.js แล้วเพิ่มใน SUITES เป็น <ชื่อ>:<รัน phase1..N_test.sql เป็นข้อมูลตั้งต้น> (มีข้อมูลเพิ่มให้ใส่ <ชื่อ>.seed.sql)
set -u
SUITES="lists:9 mobile-csp:6 positions:8 export-access:10 prospect:2 budget:3 team-moves:4 import:5 trash-audit:7 export-xlsx:3 dates-reasons:11 password:12 est-budget:13 renewal:14"
root="$(cd "$(dirname "$0")/.." && pwd)"
export W="${SF_TEST_DIR:-${TMPDIR:-/tmp}/sf-test}" root PATH="${PG_BIN:-/usr/lib/postgresql/16/bin}:$PATH" PGCLIENTENCODING=UTF8
export KEY="test-secret-test-secret-test-secret-1234"   # กุญแจปลอมสำหรับเครื่องทดสอบเท่านั้น

run_one() {
  local i="$1" n="${2%%:*}" ph="${2##*:}" db rp wp D a b f
  db="e2e_${n//-/_}"; rp=$((3100+i)); wp=$((54410+i)); D="$W/e2e/$n"; rm -rf "$D"; mkdir -p "$D"
  psql -q "$PGU/postgres" -c "drop database if exists $db with (force)" -c "create database $db" >/dev/null 2>&1
  { for f in "$root/test/00_stub_supabase.sql" $(ls "$root"/sql/*.sql | grep -v '/_all.sql$' | LC_ALL=C sort) $(seq -f "$root/test/phase%g_test.sql" 1 "$ph") "$root/test/e2e/$n.seed.sql"; do [ ! -f "$f" ] || { cat "$f"; echo; }; done; } > "$D/seed.sql"
  psql -q "$PGU/$db" < "$D/seed.sql" > "$D/seed.log" 2>&1
  printf 'db-uri = "%s"\ndb-schemas = "public"\ndb-anon-role = "anon"\njwt-secret = "%s"\nserver-host = "127.0.0.1"\nserver-port = %s\n' "$PGU/$db" "$KEY" "$rp" > "$D/postgrest.conf"
  "$W/postgrest" "$D/postgrest.conf" > "$D/postgrest.log" 2>&1 & a=$!
  (cd "$W/fake" && SF_DB="$db" SF_REST="http://127.0.0.1:$rp" exec dotnet fake-supabase.dll "$root/web" "$KEY" "$wp") > "$D/fake.log" 2>&1 & b=$!
  for _ in $(seq 1 120); do curl -s -o /dev/null --noproxy '*' "http://127.0.0.1:$wp/" && grep -q "Schema cache loaded" "$D/postgrest.log" && break; sleep 0.25; done
  SF_BASE="http://127.0.0.1:$wp/" SF_DB_URL="$PGU/$db" timeout 240 node "$root/test/e2e/$n.js" "$D" "$W/xl" > "$D/out.txt" 2>&1; local rc=$?
  kill "$a" "$b" 2>/dev/null; wait "$a" "$b" 2>/dev/null
  local p x; p=$(grep -c '^PASS' "$D/out.txt"); x=$(grep -c '^FAIL' "$D/out.txt")
  echo "$n: ผ่าน $p / ล้มเหลว $x"
  if [ "$x" -gt 0 ] || [ "$p" -eq 0 ] || [ $rc -eq 124 ] || grep -q '^CRASH' "$D/out.txt"; then grep -vE '^(PASS|INFO)' "$D/out.txt" | head -8 | cut -c1-300; echo "  !! ไม่ผ่าน ดู $D/out.txt"; return 1; fi
}
export PGU="postgres://postgres@127.0.0.1:54329"; export -f run_one
if [ "${1:-}" = --one ]; then run_one "$2" "$3"; exit; fi

"$root/test/setup-local.sh" || exit 1
i=0; jobs=()
for s in $SUITES; do i=$((i+1)); if [ $# -eq 0 ] || [[ " $* " == *" ${s%%:*} "* ]]; then jobs+=("$i" "$s"); fi; done
[ ${#jobs[@]} -gt 0 ] || { echo "ไม่รู้จักชุดนี้ ชุดที่มี: $SUITES"; exit 1; }
printf '%s\0' "${jobs[@]}" | xargs -0 -n 2 -P "${SF_JOBS:-4}" "$0" --one && echo "---- ผ่านทุกชุด ----" || { echo "---- มีชุดที่ไม่ผ่าน ----"; exit 1; }
