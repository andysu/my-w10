param(
    [string]$TargetDir = "updates",
    [string]$Arch = "x86",
    [string]$WindowsVersion = "21H2",
    [switch]$IncludePreview,
    [switch]$IncludeDynamic,
    [switch]$CheckOnly,
    [switch]$LcuOnly          # only the LCU (WinPE needs no .NET)
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if (-not (Test-Path $TargetDir)) {
    New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
}

$archNorm = if ($Arch -match "86|32") { "x86" } else { "x64" }
$headers = @{
    "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
}

function Find-LatestCatalogUpdate {
    param(
        [string]$Query,
        [string]$Label,
        [string]$RequiredArch = "x86",
        [switch]$IsDotNet,
        [switch]$AllowPreview,
        [switch]$AllowDynamic,
        [switch]$ReturnAll
    )

    $searchUrl = "https://www.catalog.update.microsoft.com/Search.aspx?q=" + [Uri]::EscapeDataString($Query)
    $resp = Invoke-WebRequest -Uri $searchUrl -Headers $headers -UseBasicParsing -TimeoutSec 30
    $html = $resp.Content

    # Find the update table rows: <tr id="<guid>_R..."> ... </tr>
    $rowMatches = [regex]::Matches($html, '<tr[^>]+id="([0-9a-fA-F-]{36})_R\d+"[^>]*>(.*?)</tr>', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    $candidates = @()

    foreach ($m in $rowMatches) {
        $uid = $m.Groups[1].Value
        $rowHtml = $m.Groups[2].Value

        $titleMatch = [regex]::Match($rowHtml, 'goToDetails\(["'']' + $uid + '["'']\)[^>]*>\s*(.*?)\s*</a>', [System.Text.RegularExpressions.RegexOptions]::Singleline)
        if (-not $titleMatch.Success) { continue }
        $title = [System.Net.WebUtility]::HtmlDecode(($titleMatch.Groups[1].Value -replace '<[^>]+>', '').Trim())

        if (-not $AllowPreview -and $title -match '\bPreview\b') { continue }
        if (-not $AllowDynamic -and $title -match '\bDynamic\b') { continue }

        if ($IsDotNet) {
            # The Microsoft catalog does not write "x86" for x86 .NET packages, but names x64/ARM64 explicitly
            if ($RequiredArch -eq "x86") {
                if ($title -match '\b(x64|ARM64)\b') { continue }
            } else {
                if ($title -notmatch "\b$RequiredArch\b") { continue }
            }
        } else {
            if ($title -notmatch "$RequiredArch-based") { continue }
        }

        # Take the date from the table column or from the YYYY-MM prefix of the title
        $parsedDate = [datetime]::MinValue
        $dateMatch = [regex]::Match($rowHtml, '(\d{1,2}/\d{1,2}/\d{4})|(\d{4}\.\d{2}\.\d{2})')
        if ($dateMatch.Success) {
            [void][datetime]::TryParseExact($dateMatch.Value, @("M/d/yyyy", "MM/dd/yyyy", "yyyy.MM.dd"), [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$parsedDate)
        }
        if ($parsedDate -eq [datetime]::MinValue -and $title -match '^(\d{4})-(\d{2})\b') {
            $parsedDate = [datetime]::new([int]$matches[1], [int]$matches[2], 1)
        }

        $kbMatch = [regex]::Match($title, '(KB\d{6,8})')
        $kb = if ($kbMatch.Success) { $kbMatch.Groups[1].Value } else { "" }

        $candidates += [PSCustomObject]@{
            UpdateId = $uid
            Title    = $title
            KB       = $kb
            Date     = $parsedDate
            Label    = $Label
        }
    }

    if ($candidates.Count -eq 0) { return $null }
    if ($ReturnAll) { return @($candidates | Sort-Object Date -Descending) }
    return ($candidates | Sort-Object Date -Descending | Select-Object -First 1)
}

function Get-CatalogDownloadUrls {
    param([string]$UpdateId)

    $bodyObj = "[{`"size`":0,`"languages`":`"`",`"uidInfo`":`"$UpdateId`",`"updateID`":`"$UpdateId`"}]"

    $postBody = "updateIDs=" + [Uri]::EscapeDataString($bodyObj)
    $resp = Invoke-WebRequest -Uri "https://www.catalog.update.microsoft.com/DownloadDialog.aspx" -Method Post -Body $postBody -ContentType "application/x-www-form-urlencoded" -Headers $headers -UseBasicParsing -TimeoutSec 30

    $urlMatches = [regex]::Matches($resp.Content, "https?://[^\s'""<>]+\.(?:msu|cab)")
    $urls = @()
    foreach ($um in $urlMatches) {
        $urls += $um.Value
    }
    return ($urls | Select-Object -Unique)
}

$queries = @(
    @{ Label = "LCU (Windows 10 $WindowsVersion $archNorm)"; Query = "Cumulative Update for Windows 10 Version $WindowsVersion for $archNorm-based Systems"; IsDotNet = $false; SkipNdp48 = $false },
    @{ Label = ".NET Framework 4.8.1 Base (KB5011048 $WindowsVersion $archNorm)"; Query = "KB5011048 Windows 10 Version $WindowsVersion"; IsDotNet = $true; SkipNdp48 = $false },
    @{ Label = ".NET 3.5/4.8.1 Cumulative ($WindowsVersion $archNorm)"; Query = "Cumulative Update for .NET Framework 3.5, 4.8 and 4.8.1 for Windows 10 Version $WindowsVersion"; IsDotNet = $true; SkipNdp48 = $true }
)

if ($LcuOnly) { $queries = @($queries[0]) }
$foundAny = $false
foreach ($q in $queries) {
    Write-Host "    -> Searching: $($q.Label)..." -ForegroundColor Gray
    try {
        $item = Find-LatestCatalogUpdate -Query $q.Query -Label $q.Label -RequiredArch $archNorm -IsDotNet:$q.IsDotNet -AllowPreview:$IncludePreview
        if (-not $item) {
            Write-Host "       [WARNING] No catalog entry found for: $($q.Query)" -ForegroundColor Yellow
            continue
        }
        $foundAny = $true
        Write-Host "       Found: $($item.Title) [$($item.Date.ToString('yyyy-MM-dd'))]" -ForegroundColor Cyan

        $urls = Get-CatalogDownloadUrls -UpdateId $item.UpdateId
        if (-not $urls -or $urls.Count -eq 0) {
            Write-Host "       [WARNING] Could not get a direct download link." -ForegroundColor Yellow
            continue
        }

        foreach ($u in $urls) {
            if ($q.SkipNdp48 -and $u -match '-ndp48_' -and ($urls -match '-ndp481_')) {
                continue
            }
            $fileName = [System.IO.Path]::GetFileName(([Uri]$u).AbsolutePath)
            $destPath = Join-Path $TargetDir $fileName
            $existingByKb = if ($item.KB) { Get-ChildItem -Path $TargetDir -Filter "*$($item.KB.ToLowerInvariant())*" -ErrorAction SilentlyContinue } else { $null }

            if ((Test-Path $destPath) -or $existingByKb) {
                Write-Host "       [OK] Already in the cache: $fileName" -ForegroundColor Green
                continue
            }

            if ($CheckOnly) {
                Write-Host "       [CHECK] Direct link: $u" -ForegroundColor Green
                continue
            }

            Write-Host "       -> Downloading $fileName..." -ForegroundColor Gray
            if (Get-Command Start-BitsTransfer -ErrorAction SilentlyContinue) {
                try {
                    Start-BitsTransfer -Source $u -Destination $destPath -DisplayName "my-w10: $fileName" -ErrorAction Stop
                } catch {
                    Invoke-WebRequest -Uri $u -OutFile $destPath -UseBasicParsing -TimeoutSec 600
                }
            } else {
                Invoke-WebRequest -Uri $u -OutFile $destPath -UseBasicParsing -TimeoutSec 600
            }
            Write-Host "       [OK] Saved: $destPath" -ForegroundColor Green
        }
    } catch {
        Write-Host "       [WARNING] Microsoft Update Catalog request failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

if (-not $foundAny) {
    Write-Host "    [INFO] Local .msu/.cab files in $TargetDir will be used, if present." -ForegroundColor Yellow
}

# -------------------------------------------------------------------------
# Dynamic Update: Setup DU (setup files in sources\) and Safe OS DU (WinRE).
# The type is shown only in the description on the catalog details page (SetupUpdate / SafeOSUpdate / ComponentUpdate).
# -------------------------------------------------------------------------
function Get-CatalogUpdateDescription([string]$UpdateId) {
    try {
        $r = Invoke-WebRequest -Uri "https://www.catalog.update.microsoft.com/ScopedViewInline.aspx?updateid=$UpdateId" -Headers $headers -UseBasicParsing -TimeoutSec 30
        $m = [regex]::Match($r.Content, 'id="ScopedViewHandler_desc">\s*([^<]*)<')
        if ($m.Success) { return $m.Groups[1].Value.Trim().TrimEnd(':') }
    } catch {}
    return ""
}

if ($IncludeDynamic) {
    Write-Host "    -> Searching Dynamic Update (Setup DU / Safe OS DU) for $archNorm..." -ForegroundColor Gray
    try {
        $duAll = @(Find-LatestCatalogUpdate -Query "Dynamic Update for Windows 10 Version $WindowsVersion for $archNorm-based Systems" -Label "Dynamic Update" -RequiredArch $archNorm -AllowDynamic -ReturnAll)
        $wanted = @{ "setupdu" = $null; "safeos" = $null }
        # Client "YYYY-MM Dynamic Update for Windows 10 ..." only (no server ones and no "Dynamic Cumulative Update")
        $duClient = @($duAll | Where-Object { $_.Title -match '(?i)Dynamic Update for Windows 10 Version' -and $_.Title -notmatch '(?i)Cumulative' })
        foreach ($du in ($duClient | Select-Object -First 8)) {
            if ($wanted["setupdu"] -and $wanted["safeos"]) { break }
            $desc = Get-CatalogUpdateDescription $du.UpdateId
            # Per Microsoft documentation: Setup DU = "SetupUpdate", Safe OS DU = "ComponentUpdate"
            $kind = if ($desc -match '(?i)^SetupUpdate') { "setupdu" } elseif ($desc -match '(?i)^ComponentUpdate|safe\s*os') { "safeos" } else { $null }
            Write-Host "       $($du.Title) -> $(if ($desc) { $desc } else { '?' })" -ForegroundColor DarkGray
            if ($kind -and -not $wanted[$kind]) { $wanted[$kind] = $du }
        }
        foreach ($kind in @("setupdu", "safeos")) {
            $du = $wanted[$kind]
            if (-not $du) { Write-Host "       [INFO] $kind for $archNorm not found in the catalog, skipping." -ForegroundColor Yellow; continue }
            $kindDir = Join-Path $TargetDir "dynamic\$kind"
            if (-not (Test-Path $kindDir)) { New-Item -ItemType Directory -Path $kindDir -Force | Out-Null }
            Write-Host "       Found [$kind]: $($du.Title)" -ForegroundColor Cyan
            foreach ($u in (Get-CatalogDownloadUrls -UpdateId $du.UpdateId)) {
                $fileName = [System.IO.Path]::GetFileName(([Uri]$u).AbsolutePath)
                $destPath = Join-Path $kindDir $fileName
                if (Test-Path $destPath) { Write-Host "       [OK] Already in the cache: $fileName" -ForegroundColor Green; continue }
                if ($CheckOnly) { Write-Host "       [CHECK] $u" -ForegroundColor Green; continue }
                # Keep only the current package of this type in the folder
                Get-ChildItem -Path $kindDir -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
                Write-Host "       -> Downloading $fileName..." -ForegroundColor Gray
                Invoke-WebRequest -Uri $u -OutFile $destPath -UseBasicParsing -TimeoutSec 600
                Write-Host "       [OK] Saved: $destPath" -ForegroundColor Green
            }
        }
    } catch {
        Write-Host "       [WARNING] Dynamic Update search failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}
