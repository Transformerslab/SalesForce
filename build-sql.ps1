# รวมไฟล์ใน sql/ ตามลำดับชื่อ เป็นไฟล์เดียว: sql/_all.sql (วางทั้งไฟล์ใน Supabase > SQL Editor แล้วกด Run)
$root = $PSScriptRoot
$out = Join-Path $root 'sql\_all.sql'
$parts = Get-ChildItem (Join-Path $root 'sql\*.sql') | Where-Object { $_.Name -ne '_all.sql' } | Sort-Object Name
$text = ($parts | ForEach-Object { "-- ===== $($_.Name) =====`n" + [IO.File]::ReadAllText($_.FullName, [Text.Encoding]::UTF8) }) -join "`n`n"
[IO.File]::WriteAllText($out, $text, (New-Object Text.UTF8Encoding($false)))
"สร้าง $out จาก $($parts.Count) ไฟล์"
