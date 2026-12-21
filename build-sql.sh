#!/usr/bin/env bash
# รวมไฟล์ใน sql/ ตามลำดับชื่อ เป็นไฟล์เดียว: sql/_all.sql (เทียบเท่า build-sql.ps1 สำหรับ Linux/macOS)
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
out="$root/sql/_all.sql"
parts=$(ls "$root"/sql/*.sql | grep -v '/_all.sql$' | LC_ALL=C sort)
first=1
: > "$out.tmp"
for f in $parts; do
  [ $first -eq 1 ] || printf '\n\n' >> "$out.tmp"
  first=0
  printf -- '-- ===== %s =====\n' "$(basename "$f")" >> "$out.tmp"
  sed '1s/^\xEF\xBB\xBF//' "$f" >> "$out.tmp"
done
mv "$out.tmp" "$out"
echo "สร้าง $out จาก $(echo "$parts" | wc -l) ไฟล์"
