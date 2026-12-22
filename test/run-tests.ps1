param([string]$PgBin = "$env:TEMP\pgtest\x\pgsql\bin", [int]$Port = 54329)
# รันชุดทดสอบ SQL บน Postgres ในเครื่อง (ไม่ต้องใช้ Supabase) -- สร้างฐานข้อมูล sf ใหม่ทุกครั้ง
$ErrorActionPreference = 'Continue'
$root = Split-Path $PSScriptRoot -Parent
$env:PGCLIENTENCODING = 'UTF8'
& "$PgBin\psql.exe" -p $Port -U postgres -q -c "drop database if exists sf" -c "create database sf" 2>&1 | Out-Null
$files = @("$root\test\00_stub_supabase.sql") + (Get-ChildItem "$root\sql\*.sql" | Where-Object Name -ne '_all.sql' | Sort-Object Name | ForEach-Object FullName) + (Get-ChildItem "$root\test\*_test.sql" | Sort-Object { [int]($_.Name -replace '\D') } | ForEach-Object FullName)
$all = foreach ($f in $files) { & "$PgBin\psql.exe" -p $Port -U postgres -d sf -q -f $f 2>&1 | ForEach-Object { "$_" } }
$lines = $all | Where-Object { $_ -match 'PASS:|FAIL:|ERROR' } | ForEach-Object { ($_ -replace '^psql.*?(NOTICE|ERROR):\s+', '$1 ') }
$lines
$pass = ($lines | Where-Object { $_ -match 'PASS:' }).Count
$fail = ($lines | Where-Object { $_ -match 'FAIL:|ERROR' }).Count
"---- ผ่าน $pass / ล้มเหลว $fail ----"
