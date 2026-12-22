#!/usr/bin/env bash
# เตรียมเครื่องมือทดสอบในเครื่อง (Linux): Postgres 16 พอร์ต 54329 + PostgREST + ตัวจำลอง Supabase -- รันซ้ำได้ ข้ามสิ่งที่พร้อมแล้ว
# ใช้: test/setup-local.sh          เตรียมและเปิด Postgres
#      test/setup-local.sh stop     ปิด Postgres ทดสอบ
# ต้องมี: postgresql-16, dotnet-sdk-10.0, node + playwright, python3 + openpyxl (ข้อมูลทั้งหมดเป็นข้อมูลสมมติ)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
W="${SF_TEST_DIR:-${TMPDIR:-/tmp}/sf-test}"
B="${PG_BIN:-/usr/lib/postgresql/16/bin}"
as_pg() { if [ "$(id -u)" -eq 0 ]; then (cd / && runuser -u postgres -- "$@"); else "$@"; fi; }   # Postgres ไม่ยอมรันเป็น root
if [ "${1:-}" = stop ]; then as_pg "$B/pg_ctl" -D "$W/pg" -m fast stop; exit; fi

miss=""
[ -x "$B/initdb" ] || miss="$miss postgresql-16"
command -v dotnet >/dev/null || miss="$miss dotnet-sdk-10.0"
[ -z "$miss" ] || { echo "ขาดโปรแกรม:$miss  ติดตั้งด้วย: apt-get update && apt-get install -y$miss"; exit 1; }
python3 -c 'import openpyxl' 2>/dev/null || pip install -q openpyxl 2>/dev/null || pip install -q --break-system-packages openpyxl

mkdir -p "$W"
if ! "$B/pg_isready" -q -h 127.0.0.1 -p 54329; then
  if [ ! -f "$W/pg/PG_VERSION" ]; then
    mkdir -p "$W/pg"; [ "$(id -u)" -ne 0 ] || chown postgres "$W/pg"
    as_pg "$B/initdb" -D "$W/pg" -U postgres -A trust -E UTF8 --locale=C.UTF-8 >/dev/null
  fi
  as_pg "$B/pg_ctl" -D "$W/pg" -l "$W/pg/server.log" -o "-p 54329 -c listen_addresses=127.0.0.1 -c unix_socket_directories='' -c fsync=off" -w start >/dev/null
fi

if [ ! -x "$W/postgrest" ]; then
  curl -fsSL -o "$W/postgrest.tar.xz" https://github.com/PostgREST/postgrest/releases/download/v12.2.3/postgrest-v12.2.3-linux-static-x64.tar.xz
  echo "9f71269e61ac3a940281e93ff415760f5957e430e475ba4c3889f3ede7d5527c  $W/postgrest.tar.xz" | sha256sum -c --quiet
  tar -xJf "$W/postgrest.tar.xz" -C "$W"
fi
if [ ! -f "$W/fake/ok" ] || [ "$root/test/fake-supabase.cs" -nt "$W/fake/ok" ]; then
  dotnet build "$root/test/fake-supabase.cs" -o "$W/fake" >"$W/fake-build.log" 2>&1 || { tail -20 "$W/fake-build.log"; exit 1; }
  touch "$W/fake/ok"
fi
mkdir -p "$W/xl"; python3 "$root/test/e2e/make-import-xlsx.py" "$W/xl"
echo "พร้อมทดสอบ: Postgres 127.0.0.1:54329 (โฟลเดอร์ $W)"
