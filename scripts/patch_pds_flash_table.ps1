$ErrorActionPreference = 'Stop'
$p = 'C:\Pango\PDS_2025.2-ads\arch\vendor\pango\arch\cdt\flash_list_cd.cfl'
if (-not (Test-Path $p)) { Write-Host "[ERROR] not found: $p"; exit 1 }

$c = [IO.File]::ReadAllText($p)
if ($c.Contains('XT25BF128')) { Write-Host 'already patched'; exit 0 }

$bak = $p + '.orig_bak'
if (-not (Test-Path $bak)) { Copy-Item $p $bak }

$anchor = '            ["W25Q128Q",'
$i = $c.IndexOf($anchor)
if ($i -lt 0) { Write-Host '[ERROR] anchor W25Q128Q not found'; exit 1 }
$nl = $c.IndexOf("`n", $i)
if ($nl -lt 0) { Write-Host '[ERROR] line end not found'; exit 1 }

$line = '            ["XT25BF128",     "0x000B4018",    "0x8000000",     ["3000", "700", "2000", "150", "200000",  "40000", "false"],   ["SPI X1, 24-bit address", "SPI X2, 24-bit address", "SPI X4, 24-bit address"], false],'
$c = $c.Insert($nl + 1, $line + "`n")
[IO.File]::WriteAllText($p, $c, (New-Object System.Text.UTF8Encoding($false)))
Write-Host 'patched OK'
exit 0
