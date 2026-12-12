param(
    [string]$TargetDir = "drivers_net\x64",
    [string]$Arch = "x64",
    [string]$ConfigPath = "config\net_drivers.json",
    [switch]$CheckOnly
)

# Downloads WHQL wired Ethernet drivers (onboard, PCI, PCIe) from the Microsoft Update Catalog
# for Windows 10 (Vibranium = 2004-22H2, so LTSC 2021 / 21H2 too), so the internet works right after setup.
# The package architecture comes from the PE header of its .sys files (the catalog does not state it).

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$archNorm = if ($Arch -match "86|32") { "x86" } else { "x64" }
$wantMachine = if ($archNorm -eq "x86") { 0x014C } else { 0x8664 }
$headers = @{
    "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
}
$catalog = "https://www.catalog.update.microsoft.com"

if (-not (Test-Path $ConfigPath)) { throw "Не знайдено список адаптерів: $ConfigPath" }
$list = @((Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json).drivers)
New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null

# Cache of checked packages: updateId -> architecture (so packages of the other architecture are not downloaded again)
$cacheFile = Join-Path (Split-Path $TargetDir -Parent) "catalog_arch_cache.json"
$archCache = @{}
if (Test-Path $cacheFile) {
    try { (Get-Content $cacheFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $archCache[$_.Name] = $_.Value } } catch {}
}
function Save-ArchCache {
    $o = New-Object PSObject
    foreach ($k in $archCache.Keys) { $o | Add-Member -NotePropertyName $k -NotePropertyValue $archCache[$k] }
    $o | ConvertTo-Json | Set-Content -LiteralPath $cacheFile -Encoding UTF8
}

function Get-PeMachine([string]$Path) {
    try {
        $fs = [IO.File]::OpenRead($Path)
        try {
            $br = New-Object IO.BinaryReader($fs)
            if ($br.ReadUInt16() -ne 0x5A4D) { return 0 }
            $fs.Position = 0x3C; $pe = $br.ReadInt32()
            $fs.Position = $pe
            if ($br.ReadUInt32() -ne 0x00004550) { return 0 }
            return [int]$br.ReadUInt16()
        } finally { $fs.Dispose() }
    } catch { return 0 }
}

function Find-CatalogDrivers([string]$HwId) {
    $q = "$HwId Vibranium"
    # Under load the catalog returns empty pages: up to 4 attempts with a growing pause
    $found = $null
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        try {
            $resp = Invoke-WebRequest -Uri "$catalog/Search.aspx?q=$([Uri]::EscapeDataString($q))" -Headers $headers -UseBasicParsing -TimeoutSec 60
            $found = [regex]::Matches($resp.Content, '<tr[^>]+id="([0-9a-fA-F-]{36})_R\d+"[^>]*>(.*?)</tr>', 'Singleline')
            # An empty page is not proof of 'no package': a throttled catalog also returns one, so retry
            if ($found.Count -gt 0) { break }
        } catch {
            if ($attempt -eq 4) { throw }
        }
        Start-Sleep -Seconds (5 * $attempt)
    }
    if (-not $found) { return @() }
    $seen = @{}
    $rows = foreach ($m in $found) {
        $id = $m.Groups[1].Value
        if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = $true
        $c = @([regex]::Matches($m.Groups[2].Value, '<td[^>]*>(.*?)</td>', 'Singleline') | ForEach-Object {
            ([regex]::Replace($_.Groups[1].Value, '<[^>]+>', '') -replace '&amp;', '&' -replace '\s+', ' ').Trim()
        })
        if ($c.Count -lt 7) { continue }
        # Windows 10 packages only (Vibranium and later are compatible with 21H2), no Windows 11 / Server
        if ($c[2] -notmatch 'Windows 10|Windows - Client, version 21H2') { continue }
        # Network drivers only: the same Hardware ID also appears in Bluetooth/combo packages
        if ($c[3] -notmatch 'Network' -or $c[1] -match 'Bluetooth') { continue }
        $date = [datetime]::MinValue
        [void][datetime]::TryParse($c[4], [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$date)
        $ver = $null; [void][version]::TryParse(($c[5] -replace '[^\d\.]', ''), [ref]$ver)
        [pscustomobject]@{ Id = $id; Title = $c[1]; Date = $date; Version = $ver; VersionText = $c[5] }
    }
    return @($rows | Sort-Object @{ Expression = { $_.Version }; Descending = $true }, @{ Expression = { $_.Date }; Descending = $true })
}

function Get-DriverCabUrl([string]$UpdateId) {
    $body = "updateIDs=" + [Uri]::EscapeDataString("[{`"size`":0,`"languages`":`"`",`"uidInfo`":`"$UpdateId`",`"updateID`":`"$UpdateId`"}]")
    $resp = Invoke-WebRequest -Uri "$catalog/DownloadDialog.aspx" -Method Post -Body $body -ContentType "application/x-www-form-urlencoded" -Headers $headers -UseBasicParsing -TimeoutSec 60
    return @([regex]::Matches($resp.Content, "https?://[^\s'""<>]+\.cab") | ForEach-Object { $_.Value } | Select-Object -Unique) | Select-Object -First 1
}

# Downloads a package to a temp folder, checks the signature and architecture; returns the folder with the expanded driver or $null
function Get-DriverPackage([string]$UpdateId, [string]$Dest) {
    $tmp = Join-Path $env:TEMP ("myw10_drv_" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path "$tmp\x" -Force | Out-Null
    try {
        $url = Get-DriverCabUrl $UpdateId
        if (-not $url) { return $null }
        $cab = Join-Path $tmp "drv.cab"
        Invoke-WebRequest -Uri $url -OutFile $cab -UseBasicParsing -TimeoutSec 600
        $sig = Get-AuthenticodeSignature -FilePath $cab
        if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch "O=Microsoft Corporation") {
            Write-Host "       [УВАГА] Недійсний підпис пакета $UpdateId — пропуск." -ForegroundColor Yellow
            $archCache[$UpdateId] = "bad"; return $null
        }
        & expand.exe -F:* $cab "$tmp\x" | Out-Null
        $machines = @(Get-ChildItem "$tmp\x" -Recurse -Filter *.sys -File | ForEach-Object { Get-PeMachine $_.FullName } | Where-Object { $_ } | Select-Object -Unique)
        $pkgArch = if ($machines -contains 0x8664) { "x64" } elseif ($machines -contains 0x014C) { "x86" } elseif ($machines -contains 0xAA64) { "arm64" } else { "unknown" }
        $archCache[$UpdateId] = $pkgArch
        if ($machines -notcontains $wantMachine) { return $null }
        if (-not (Get-ChildItem "$tmp\x" -Recurse -Filter *.inf -File)) { return $null }
        if (Test-Path $Dest) { Remove-Item $Dest -Recurse -Force }
        Move-Item -LiteralPath "$tmp\x" -Destination $Dest
        return $Dest
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "    -> Мережеві драйвери ($archNorm): $($list.Count) сімейств адаптерів у списку..." -ForegroundColor Cyan
$keep = @{}      # updateId -> Hardware IDs of the families that need this package

# A cached package whose INF lists this Hardware ID. Used when the catalog does not answer (it throttles bursts of
# searches and then returns empty pages), so a failed search never drops a driver that was downloaded before.
function Find-CachedPackage([string]$HwId) {
    foreach ($dir in Get-ChildItem -LiteralPath $TargetDir -Directory -ErrorAction SilentlyContinue) {
        foreach ($inf in Get-ChildItem -LiteralPath $dir.FullName -Recurse -Filter *.inf -File -ErrorAction SilentlyContinue) {
            if ([IO.File]::ReadAllText($inf.FullName).IndexOf($HwId, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $dir.Name }
        }
    }
    return $null
}
function Use-CachedPackage($d, [string]$Why) {
    $id = Find-CachedPackage $d.hwid
    if (-not $id) { return $false }
    $script:keep[$id] = @($script:keep[$id]) + $d.hwid | Where-Object { $_ }
    Write-Host "       [OK] $($d.name): пакет із кешу ($Why)" -ForegroundColor Green
    return $true
}

$ok = 0; $missing = @()
foreach ($d in $list) {
    Start-Sleep -Milliseconds 2500   # pace the searches: the catalog throttles bursts
    try {
        $cands = Find-CatalogDrivers $d.hwid
        if ($cands.Count -eq 0) {
            if (Use-CachedPackage $d "каталог не відповів") { $ok++; continue }
            $missing += $d.name; Write-Host "       [--] $($d.name): немає пакета для Windows 10" -ForegroundColor DarkGray; continue
        }

        # Package already downloaded: newest cached version for this architecture
        $hit = $cands | Where-Object { $archCache[$_.Id] -eq $archNorm -and (Test-Path (Join-Path $TargetDir $_.Id)) } | Select-Object -First 1
        if ($hit -and $hit.Version -eq $cands[0].Version) {
            $keep[$hit.Id] = @($keep[$hit.Id]) + $d.hwid | Where-Object { $_ }; $ok++
            Write-Host "       [OK] $($d.name): $($hit.VersionText) (кеш)" -ForegroundColor Green
            continue
        }

        $got = $null
        # Try the newest version, then older ones, until a package of the right architecture is found (at most 8 downloads)
        $tries = 0
        foreach ($c in $cands) {
            if ($tries -ge 8) { break }
            if ($archCache.ContainsKey($c.Id) -and $archCache[$c.Id] -ne $archNorm) { continue }
            $dest = Join-Path $TargetDir $c.Id
            if ($keep.ContainsKey($c.Id) -or (Test-Path $dest)) { $got = $c; break }
            if ($CheckOnly) { $got = $c; break }
            $tries++
            if (Get-DriverPackage -UpdateId $c.Id -Dest $dest) { $got = $c; break }
        }
        if ($got) {
            $keep[$got.Id] = @($keep[$got.Id]) + $d.hwid | Where-Object { $_ }; $ok++
            Write-Host "       [OK] $($d.name): $($got.Title)" -ForegroundColor Green
        } else {
            $missing += $d.name
            Write-Host "       [--] $($d.name): немає пакета $archNorm для Windows 10" -ForegroundColor DarkGray
        }
    } catch {
        if (Use-CachedPackage $d "помилка каталогу") { $ok++; continue }
        $missing += $d.name
        Write-Host "       [УВАГА] $($d.name): $($_.Exception.Message)" -ForegroundColor Yellow
    }
}
Save-ArchCache

# A family with no package of its own may still be covered by another package found above
# (on x86, for example, rt640x86.inf also lists RTL8111/8168 and RTL8125, e1r6832.inf lists I210)
if (-not $CheckOnly -and $missing.Count -gt 0) {
    $infTexts = foreach ($id in @($keep.Keys)) {
        foreach ($inf in Get-ChildItem -LiteralPath (Join-Path $TargetDir $id) -Recurse -Filter *.inf -File -ErrorAction SilentlyContinue) {
            [pscustomobject]@{ Id = $id; Inf = $inf.Name; Text = [IO.File]::ReadAllText($inf.FullName) }
        }
    }
    $stillMissing = @()
    foreach ($name in $missing) {
        $d = $list | Where-Object { $_.name -eq $name } | Select-Object -First 1
        $cover = $infTexts | Where-Object { $_.Text.IndexOf($d.hwid, [StringComparison]::OrdinalIgnoreCase) -ge 0 } | Select-Object -First 1
        if ($cover) {
            $keep[$cover.Id] = @($keep[$cover.Id]) + $d.hwid | Where-Object { $_ }
            $ok++
            Write-Host "       [OK] $name`: покривається пакетом $($cover.Inf)" -ForegroundColor Green
        } else { $stillMissing += $name }
    }
    $missing = $stillMissing
}

# De-duplication: several families (e.g. Realtek RTL8111/8125/8126) often yield different versions of one driver (rt640x64.inf).
# An older package is dropped if the INF of a newer one with the same name lists all of its Hardware IDs.
function Get-DriverInfo([string]$Dir) {
    $inf = Get-ChildItem -LiteralPath $Dir -Recurse -Filter *.inf -File | Select-Object -First 1
    if (-not $inf) { return $null }
    $text = [IO.File]::ReadAllText($inf.FullName)
    $ver = [version]"0.0"
    $m = [regex]::Match($text, '(?im)^\s*DriverVer\s*=\s*[^,]*,\s*([\d\.]+)')
    if ($m.Success) { [void][version]::TryParse($m.Groups[1].Value, [ref]$ver) }
    return [pscustomobject]@{ Inf = $inf.Name.ToLowerInvariant(); Ver = $ver; Text = $text }
}
if (-not $CheckOnly) {
    $infos = @{}
    foreach ($id in @($keep.Keys)) { $p = Join-Path $TargetDir $id; if (Test-Path $p) { $infos[$id] = Get-DriverInfo $p } }
    foreach ($grp in ($infos.GetEnumerator() | Where-Object { $_.Value } | Group-Object { $_.Value.Inf } | Where-Object { $_.Count -gt 1 })) {
        $sorted = @($grp.Group | Sort-Object { $_.Value.Ver } -Descending)
        for ($i = 1; $i -lt $sorted.Count; $i++) {
            $old = $sorted[$i].Key
            $newer = $sorted[0..($i - 1)] | Where-Object { $keep.ContainsKey($_.Key) } | Where-Object {
                $txt = $_.Value.Text
                @($keep[$old] | Where-Object { $txt.IndexOf($_, [StringComparison]::OrdinalIgnoreCase) -lt 0 }).Count -eq 0
            } | Select-Object -First 1
            if ($newer) {
                $keep[$newer.Key] = @($keep[$newer.Key]) + @($keep[$old]) | Select-Object -Unique
                $keep.Remove($old)
                Write-Host "       [-] Дублікат $($grp.Name) $($sorted[$i].Value.Ver) покривається версією $($newer.Value.Ver)" -ForegroundColor DarkGray
            }
        }
    }
}

if (-not $CheckOnly) {
    # Remove outdated versions that no adapter in the list needs any more
    Get-ChildItem -LiteralPath $TargetDir -Directory -ErrorAction SilentlyContinue | Where-Object { -not $keep.ContainsKey($_.Name) } | ForEach-Object {
        Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
    $sizeMB = [math]::Round(((Get-ChildItem -LiteralPath $TargetDir -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum) / 1MB)
    Write-Host "    [OK] Мережеві драйвери: $ok з $($list.Count) сімейств, $($keep.Count) пакетів, $sizeMB МБ у $TargetDir" -ForegroundColor Green
} else {
    Write-Host "    [OK] Знайдено пакети для $ok з $($list.Count) сімейств (лише перевірка)." -ForegroundColor Green
}
if ($missing.Count -gt 0) { Write-Host "    [INFO] Без пакета: $($missing -join '; ')" -ForegroundColor DarkGray }
