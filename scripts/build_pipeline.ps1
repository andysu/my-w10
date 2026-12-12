param(
    [Parameter(Mandatory = $true)]
    [string]$WorkDir,
    [Parameter(Mandatory = $true)]
    [string]$IsoPath,
    [string]$TargetArch = "auto",
    [switch]$KeepWork,
    [switch]$AllowMissingUpdates
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$workRoot   = Join-Path $WorkDir "work"
$isoDir     = Join-Path $workRoot "ISO_Files"
$mountDir   = Join-Path $WorkDir "mount"
$updatesRootDir = Join-Path $WorkDir "updates"
$toolsDir       = Join-Path $WorkDir "tools"
$outputDir      = Join-Path $WorkDir "output"
$oscdimg        = Join-Path $toolsDir "oscdimg.exe"

$cfgPath = Join-Path $WorkDir "config\build.json"
$cfg = if (Test-Path $cfgPath) {
    try { Get-Content -Path $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
} else { $null }
$outputIsoPrefix = if ($cfg -and $cfg.outputIsoPrefix) { [string]$cfg.outputIsoPrefix } else { "Win10_IoT_LTSC_2021" }

if (-not (Test-Path $IsoPath)) { throw "ISO файл не знайдено: $IsoPath" }
if (-not (Test-Path $oscdimg)) { throw "Не знайдено oscdimg.exe: $oscdimg" }

# 1. Перевірка вільного місця (мінімум 15 ГБ)
$driveRoot = [System.IO.Path]::GetPathRoot((Resolve-Path $WorkDir).Path)
$driveInfo = Get-PSDrive -Name $driveRoot.TrimEnd(':\') -ErrorAction SilentlyContinue
if ($driveInfo -and ($driveInfo.Free / 1GB) -lt 15) {
    Write-Host "    [УВАГА] На диску $driveRoot менше 15 ГБ вільного місця ($([math]::Round($driveInfo.Free / 1GB, 1)) ГБ)." -ForegroundColor Yellow
}

# Підготовка чистих робочих тек
foreach ($d in @($workRoot, $mountDir)) {
    if (Test-Path $d) { Remove-Item -Path $d -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $d -Force | Out-Null
}
New-Item -ItemType Directory -Path $isoDir -Force | Out-Null
New-Item -ItemType Directory -Path $outputDir -Force | Out-Null

# 2. Розпакування вихідного ISO
Write-Host "    -> Монтування та розпакування ISO: $IsoPath" -ForegroundColor Cyan
$mountedIso = $null
try {
    $mountedIso = Mount-DiskImage -ImagePath $IsoPath -StorageType ISO -PassThru
    $vol = $mountedIso | Get-Volume
    $driveLetter = $vol.DriveLetter
    if (-not $driveLetter) { throw "Не вдалося отримати літеру змонтованого ISO." }

    & robocopy.exe "$($driveLetter):\" $isoDir /E /R:1 /W:1 /NFL /NDL /NP /MT:8 | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Помилка robocopy при копіюванні ISO (код $LASTEXITCODE)." }
} finally {
    if ($mountedIso) {
        Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
    }
}

# Зняття атрибутів Read-Only
Get-ChildItem -Path $isoDir -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
    try { $_.Attributes = $_.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly) } catch {}
}

$wimFile = Join-Path $isoDir "sources\install.wim"
$esdFile = Join-Path $isoDir "sources\install.esd"
$bootWim = Join-Path $isoDir "sources\boot.wim"

# Якщо у вихідному ISO install.esd — експортуємо у install.wim
if (-not (Test-Path $wimFile) -and (Test-Path $esdFile)) {
    Write-Host "    -> Конвертація вихідного install.esd у install.wim..." -ForegroundColor Gray
    & dism.exe /Export-Image /SourceImageFile:"$esdFile" /SourceIndex:1 /DestinationImageFile:"$wimFile" /Compress:max
    if ($LASTEXITCODE -ne 0) { throw "Помилка експорту install.esd -> install.wim" }
    Remove-Item -Path $esdFile -Force -ErrorAction SilentlyContinue
}
if (-not (Test-Path $wimFile)) { throw "Не знайдено install.wim у розпакованому ISO." }

# 3. Визначення архітектури образу — ВИКЛЮЧНО з install.wim (оновлення качаються лише після цього)
$wimInfo = (& dism.exe /English /Get-WimInfo /WimFile:"$wimFile" /Index:1) -join "`n"
$detectedArch = $null
if ($wimInfo -match 'Architecture\s*:\s*(\S+)') {
    $rawArch = $matches[1].Trim().ToLowerInvariant()
    if ($rawArch -in @("amd64", "x64", "9")) { $detectedArch = "x64" }
    elseif ($rawArch -in @("x86", "0")) { $detectedArch = "x86" }
}
if (-not $detectedArch) { throw "Не вдалося визначити архітектуру install.wim (DISM: '$rawArch'). Оновлення не завантажуються навмання." }
if ($TargetArch -in @("x86", "x64") -and $TargetArch -ne $detectedArch) {
    Write-Host "    [УВАГА] Передано -TargetArch $TargetArch, але образ насправді $detectedArch — використовую $detectedArch." -ForegroundColor Yellow
}
Write-Host "    [OK] Архітектура образу (з install.wim): $detectedArch" -ForegroundColor Green

# 3a. Завантаження оновлень саме для цієї архітектури (кеш у updates\<arch>\ не перекачується)
$updatesArchDir = Join-Path $updatesRootDir $detectedArch
$fetchScript = Join-Path $WorkDir "scripts\fetch_updates.ps1"
$winVer = if ($cfg -and $cfg.windowsVersion) { [string]$cfg.windowsVersion } else { "21H2" }
Write-Host "    -> Пошук і завантаження оновлень безпеки та .NET для $detectedArch..." -ForegroundColor Cyan
if (Test-Path $fetchScript) {
    & $fetchScript -TargetDir $updatesArchDir -Arch $detectedArch -WindowsVersion $winVer -IncludeDynamic
} else {
    Write-Host "    [УВАГА] Не знайдено $fetchScript — використовую лише кеш $updatesArchDir." -ForegroundColor Yellow
}

# 3b. Вибір обов'язкового набору: найновіші LCU (+SSU всередині), .NET 4.8.1 (KB5011048), .NET CU (ndp481)
function Get-KbNumber([System.IO.FileInfo]$File) {
    if ($File.Name -match '(?i)-kb(\d+)') { return [int64]$matches[1] } else { return [int64]0 }
}
function Select-RequiredUpdates {
    param([System.IO.FileInfo[]]$Files, [string]$Arch)
    $archRx = "(?i)-$Arch(?:[-_.])"
    $mine = @($Files | Where-Object { $_.Name -match $archRx })
    foreach ($s in @($Files | Where-Object { $_.Name -notmatch $archRx })) {
        Write-Host "    [INFO] Пропущено $($s.Name): не для $Arch" -ForegroundColor DarkGray
    }
    $net481 = $mine | Where-Object { $_.Name -match '(?i)-kb5011048-' } | Select-Object -First 1
    $netCu  = $mine | Where-Object { $_.Name -match '(?i)-ndp481' -and $_.Name -notmatch '(?i)-kb5011048-' } |
        Sort-Object { Get-KbNumber $_ } -Descending | Select-Object -First 1
    # LCU: усе, що не .NET; з кількох місяців у кеші беремо найновіший (найбільший номер KB)
    $lcu    = $mine | Where-Object { $_.Name -notmatch '(?i)-ndp\d*|-kb5011048-' } |
        Sort-Object { Get-KbNumber $_ } -Descending | Select-Object -First 1
    return [PSCustomObject]@{ LCU = $lcu; Net481 = $net481; NetCU = $netCu }
}

$candidates = @(Get-ChildItem -Path $updatesArchDir -Filter "*.msu" -ErrorAction SilentlyContinue)
$candidates += @(Get-ChildItem -Path $updatesRootDir -Filter "*.msu" -ErrorAction SilentlyContinue)
$req = Select-RequiredUpdates -Files $candidates -Arch $detectedArch

$missing = @()
if (-not $req.LCU)    { $missing += "LCU (накопичувальне оновлення безпеки + SSU)" }
if (-not $req.Net481) { $missing += ".NET Framework 4.8.1 (KB5011048)" }
if (-not $req.NetCU)  { $missing += ".NET Framework 3.5/4.8.1 Cumulative Update" }
if ($missing.Count -gt 0) {
    Write-Host ""
    Write-Host "    [!!!] Бракує обов'язкових оновлень для ${detectedArch}:" -ForegroundColor Red
    $missing | ForEach-Object { Write-Host "          - $_" -ForegroundColor Red }
    if (-not $AllowMissingUpdates) {
        throw "Збирання зупинено: немає обов'язкових оновлень у $updatesArchDir (покладіть .msu вручну або перезапустіть з -AllowMissingUpdates)."
    }
    Write-Host "    [УВАГА] Продовжую без них (-AllowMissingUpdates)." -ForegroundColor Yellow
}

# Порядок: LCU (SSU -> LCU) -> .NET 4.8.1 -> .NET CU
$msuFiles = @($req.LCU, $req.Net481, $req.NetCU | Where-Object { $_ })
Write-Host "    [OK] Оновлення для інтеграції ($detectedArch):" -ForegroundColor Green
$msuFiles | ForEach-Object { Write-Host "         - $($_.Name)" -ForegroundColor Gray }

$driversArchDir = Join-Path $WorkDir "drivers\$detectedArch"
$hasDrivers = (Test-Path $driversArchDir) -and (@(Get-ChildItem -Path $driversArchDir -Filter "*.inf" -Recurse -ErrorAction SilentlyContinue).Count -gt 0)

# 3c. Цифрові підписи: усе, що потрапляє в образ, має бути підписане Microsoft
function Assert-MicrosoftSigned([string]$Path) {
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw "Підпис $([System.IO.Path]::GetFileName($Path)) недійсний або не від Microsoft (статус: $($sig.Status)). Видаліть файл із кешу й повторіть."
    }
}
Write-Host "    -> Перевірка цифрових підписів Microsoft..." -ForegroundColor Cyan
foreach ($m in $msuFiles) { Assert-MicrosoftSigned $m.FullName }

# 3d. Dynamic Update: Setup DU (-> sources\) і Safe OS DU (-> WinRE). Бажані, але не обов'язкові.
function Get-NewestCab([string]$Dir) {
    Get-ChildItem -Path $Dir -Filter "*.cab" -ErrorAction SilentlyContinue | Sort-Object { Get-KbNumber $_ } -Descending | Select-Object -First 1
}
$setupDuCab  = Get-NewestCab (Join-Path $updatesArchDir "dynamic\setupdu")
$safeOsDuCab = Get-NewestCab (Join-Path $updatesArchDir "dynamic\safeos")
foreach ($c in @($setupDuCab, $safeOsDuCab) | Where-Object { $_ }) { Assert-MicrosoftSigned $c.FullName }

# 3e. Офіційний Microsoft Defender update kit для інсталяційних образів (платформа + рушій + сигнатури)
function Get-DefenderKit {
    $defDir = Join-Path $updatesArchDir "defender"
    New-Item -ItemType Directory -Path $defDir -Force | Out-Null
    try {
        # fwlink x64 віддає актуальну packageVersion; той самий номер діє і для x86
        $probe = (Invoke-WebRequest -Uri "https://go.microsoft.com/fwlink/?linkid=2144531" -Method Head -UseBasicParsing -TimeoutSec 60).BaseResponse.ResponseUri.AbsoluteUri
        if ($probe -match 'packageVersion=([0-9.]+)') {
            $ver = $matches[1]
            $verDir = Join-Path $defDir $ver
            if (-not (Test-Path (Join-Path $verDir "defender-dism-$detectedArch.cab"))) {
                $zipUrl = "https://definitionupdates.microsoft.com/packages/content/defender-update-kit-$detectedArch.zip?packageType=DismPackage&packageVersion=$ver&arch=$detectedArch"
                $zip = Join-Path $defDir "kit.zip"
                Write-Host "    -> Завантаження Defender update kit $ver ($detectedArch)..." -ForegroundColor Gray
                Invoke-WebRequest -Uri $zipUrl -OutFile $zip -UseBasicParsing -TimeoutSec 1800
                Get-ChildItem -Path $defDir -Directory -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                Expand-Archive -Path $zip -DestinationPath $verDir -Force
                Remove-Item -Path $zip -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {
        Write-Host "    [УВАГА] Не вдалося оновити Defender update kit: $($_.Exception.Message). Використаю кеш, якщо є." -ForegroundColor Yellow
    }
    $kitCab = Get-ChildItem -Path $defDir -Filter "defender-dism-$detectedArch.cab" -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $kitCab) { return $null }
    $kitPs1 = Join-Path $kitCab.DirectoryName "DefenderUpdateWinImage.ps1"
    if (-not (Test-Path $kitPs1)) { return $null }
    return [PSCustomObject]@{ Cab = $kitCab.FullName; Script = $kitPs1 }
}
$defKit = Get-DefenderKit
if ($defKit) {
    Assert-MicrosoftSigned $defKit.Cab
    Assert-MicrosoftSigned $defKit.Script
}
Write-Host "    [OK] Підписи перевірено. Setup DU: $(if ($setupDuCab) { $setupDuCab.Name } else { 'немає' }); Safe OS DU: $(if ($safeOsDuCab) { $safeOsDuCab.Name } else { 'немає' }); Defender kit: $(if ($defKit) { 'є' } else { 'немає' })" -ForegroundColor Green

# 3f. Одноразове розпакування .msu (ті самі SSU/LCU потрібні для install.wim, WinRE і boot.wim)
$pkgRoot = Join-Path $workRoot "pkgs"
$pkgSets = @()
$pi = 0
foreach ($msu in $msuFiles) {
    $pi++
    $dir = Join-Path $pkgRoot "p$pi"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Write-Host "       Розпакування $($msu.Name)..." -ForegroundColor Gray
    & expand.exe -f:* $msu.FullName $dir | Out-Null
    $cabs = @(Get-ChildItem -Path $dir -Filter "*.cab" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^WSUSSCAN' })
    if ($cabs.Count -eq 0) { throw "У $($msu.Name) не знайдено .cab-пакетів (пошкоджений або незвичний формат MSU)." }
    $pkgSets += [PSCustomObject]@{
        Msu  = $msu
        Ssu  = @($cabs | Where-Object { $_.Name -match '^SSU-' })
        Main = @($cabs | Where-Object { $_.Name -notmatch '^SSU-' })
    }
}
$lcuSet = $pkgSets | Where-Object { $req.LCU -and $_.Msu.FullName -eq $req.LCU.FullName } | Select-Object -First 1

function Add-Packages([string]$Image, $Cabs, [string]$What) {
    foreach ($c in @($Cabs | Where-Object { $_ })) {
        Write-Host "       [$What] $($c.Name)..." -ForegroundColor Yellow
        & dism.exe /Image:"$Image" /Add-Package "/PackagePath:$($c.FullName)"
        if ($LASTEXITCODE -notin @(0, 3010)) { throw "Помилка встановлення $($c.Name) у $What (код $LASTEXITCODE)" }
    }
}

function Dismount-Safe([string]$Dir) {
    & dism.exe /Unmount-Wim /MountDir:"$Dir" /Discard | Out-Null
}

& dism.exe /Cleanup-Wim | Out-Null

# 4. Setup Dynamic Update -> sources\ інсталятора
if ($setupDuCab) {
    Write-Host "    -> Setup Dynamic Update -> sources\ ($($setupDuCab.Name))..." -ForegroundColor Cyan
    & expand.exe -F:* $setupDuCab.FullName (Join-Path $isoDir "sources") | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Помилка розпакування Setup DU (код $LASTEXITCODE)" }
} else {
    Write-Host "    [INFO] Setup Dynamic Update відсутній — інсталятор лишається з ISO." -ForegroundColor Yellow
}

# 4a. boot.wim (усі індекси: 1 = WinPE, 2 = Windows Setup): SSU + LCU + драйвери, очищення, стиснення
if (Test-Path $bootWim) {
    $bootInfo = (& dism.exe /English /Get-WimInfo /WimFile:"$bootWim") -join "`n"
    $bootIdx = @([regex]::Matches($bootInfo, '(?m)^Index\s*:\s*(\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    foreach ($idx in $bootIdx) {
        if (-not $lcuSet -and -not $hasDrivers) { break }
        $bootMounted = $false
        try {
            Write-Host "    -> boot.wim [$idx]: $(if ($lcuSet) { 'SSU + LCU ' })$(if ($hasDrivers) { '+ драйвери' })..." -ForegroundColor Cyan
            & dism.exe /Mount-Wim /WimFile:"$bootWim" /Index:$idx /MountDir:"$mountDir"
            if ($LASTEXITCODE -ne 0) { throw "Не вдалося змонтувати boot.wim індекс $idx" }
            $bootMounted = $true
            if ($lcuSet) {
                Add-Packages $mountDir $lcuSet.Ssu "boot.wim:$idx SSU"
                Add-Packages $mountDir $lcuSet.Main "boot.wim:$idx LCU"
            }
            if ($hasDrivers) {
                & dism.exe /Image:"$mountDir" /Add-Driver /Driver:"$driversArchDir" /Recurse
                if ($LASTEXITCODE -ne 0) { throw "Помилка додавання драйверів у boot.wim індекс $idx" }
            }
            if ($lcuSet) { & dism.exe /Image:"$mountDir" /Cleanup-Image /StartComponentCleanup /ResetBase | Out-Null }
            & dism.exe /Unmount-Wim /MountDir:"$mountDir" /Commit
            if ($LASTEXITCODE -ne 0) { throw "Помилка збереження boot.wim індекс $idx" }
            $bootMounted = $false
        } finally {
            if ($bootMounted) { Dismount-Safe $mountDir }
        }
    }
    if ($lcuSet) {
        Write-Host "    -> Стиснення оновленого boot.wim..." -ForegroundColor Gray
        $bootNew = Join-Path $workRoot "boot_new.wim"
        foreach ($idx in $bootIdx) {
            & dism.exe /Export-Image /SourceImageFile:"$bootWim" /SourceIndex:$idx /DestinationImageFile:"$bootNew" /Compress:max | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "Помилка експорту boot.wim індекс $idx" }
        }
        Move-Item -LiteralPath $bootNew -Destination $bootWim -Force
    }
}

# 5. Основна обробка install.wim за одне монтування
Write-Host "    -> Монтування install.wim (індекс 1)..." -ForegroundColor Cyan
$wimMounted = $false
try {
    & dism.exe /Mount-Wim /WimFile:"$wimFile" /Index:1 /MountDir:"$mountDir"
    if ($LASTEXITCODE -ne 0) { throw "Не вдалося змонтувати install.wim!" }
    $wimMounted = $true

    # В образ інтегруються: .NET Framework 3.5 + оновлення (SSU/LCU, .NET 4.8.1, .NET CU, Safe OS DU, Defender) + драйвери.
    # Terminal, WinGet, Office та програми ставляться після встановлення (post_install.ps1).
    $kernelPath = Join-Path $mountDir "Windows\System32\ntoskrnl.exe"
    $buildBefore = (Get-Item $kernelPath -ErrorAction SilentlyContinue).VersionInfo.FileVersionRaw
    $integrated = @()

    # 5.0 .NET Framework 3.5 (обов'язково) — ДО оновлень, щоб .NET CU пропатчив і 3.5
    $sxsDir = Join-Path $isoDir "sources\sxs"
    if (-not (Get-ChildItem -Path $sxsDir -Filter "*netfx3*.cab" -ErrorAction SilentlyContinue)) {
        throw "У ISO немає sources\sxs\*netfx3*.cab — неможливо інтегрувати .NET Framework 3.5."
    }
    Write-Host "    -> Інтеграція .NET Framework 3.5 (NetFx3) із sources\sxs..." -ForegroundColor Cyan
    & dism.exe /Image:"$mountDir" /Enable-Feature /FeatureName:NetFx3 /All /Source:"$sxsDir" /LimitAccess
    if ($LASTEXITCODE -notin @(0, 3010)) { throw "Помилка інтеграції .NET Framework 3.5 (код $LASTEXITCODE)" }
    $integrated += "NetFx3 (.NET Framework 3.5)"

    # 5a. Оновлення: SSU -> LCU -> .NET 4.8.1 (KB5011048) -> .NET CU
    Write-Host "    -> Інтеграція оновлень безпеки та .NET Framework..." -ForegroundColor Cyan
    foreach ($set in $pkgSets) {
        Add-Packages $mountDir $set.Ssu "SSU"
        Add-Packages $mountDir $set.Main "install.wim"
        $integrated += @($set.Main | ForEach-Object { $_.Name })
    }

    $buildAfter = (Get-Item $kernelPath -ErrorAction SilentlyContinue).VersionInfo.FileVersionRaw
    if ($buildBefore -and $buildAfter) {
        Write-Host "    [OK] Збірка ядра: $buildBefore -> $buildAfter" -ForegroundColor Green
    }

    # Контроль: що реально стоїть в образі
    $featInfo = (& dism.exe /English /Image:"$mountDir" /Get-FeatureInfo /FeatureName:NetFx3) -join "`n"
    $netfx3State = if ($featInfo -match '(?m)^State\s*:\s*(\w+)') { $matches[1] } else { "Unknown" }
    $pkgList = (& dism.exe /English /Image:"$mountDir" /Get-Packages /Format:Table) -join "`n"
    Write-Host "    [OK] NetFx3: $netfx3State" -ForegroundColor $(if ($netfx3State -eq "Enabled") { "Green" } else { "Red" })
    if ($netfx3State -ne "Enabled") { throw ".NET Framework 3.5 не увімкнено в образі (стан: $netfx3State)" }
    foreach ($pat in @("RollupFix", "KB5011048", "DotNetRollup")) {
        $hit = ($pkgList -split "`n" | Where-Object { $_ -match $pat } | Select-Object -First 1)
        if ($hit) { Write-Host "    [OK] $($hit.Trim())" -ForegroundColor Green }
        else { Write-Host "    [INFO] Пакет '$pat' у списку DISM не знайдено (перевірте журнал вище)." -ForegroundColor Yellow }
    }

    # 5b. WinRE (Windows\System32\Recovery\winre.wim): SSU + Safe OS Dynamic Update
    $winrePath = Join-Path $mountDir "Windows\System32\Recovery\winre.wim"
    if ((Test-Path -LiteralPath $winrePath) -and ($safeOsDuCab -or ($lcuSet -and $lcuSet.Ssu.Count -gt 0))) {
        Write-Host "    -> Оновлення середовища відновлення WinRE (SSU + Safe OS DU)..." -ForegroundColor Cyan
        $reWork  = Join-Path $workRoot "winre"
        $reMount = Join-Path $WorkDir "mount_re"
        foreach ($d in @($reWork, $reMount)) {
            if (Test-Path $d) { Remove-Item -Path $d -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -ItemType Directory -Path $d -Force | Out-Null
        }
        $reWim = Join-Path $reWork "winre.wim"
        Copy-Item -LiteralPath $winrePath -Destination $reWim -Force
        (Get-Item -LiteralPath $reWim -Force).Attributes = "Normal"
        $reMounted = $false
        try {
            & dism.exe /Mount-Wim /WimFile:"$reWim" /Index:1 /MountDir:"$reMount"
            if ($LASTEXITCODE -ne 0) { throw "Не вдалося змонтувати winre.wim" }
            $reMounted = $true
            if ($lcuSet) { Add-Packages $reMount $lcuSet.Ssu "WinRE SSU" }
            if ($safeOsDuCab) { Add-Packages $reMount @($safeOsDuCab) "WinRE Safe OS DU" }
            & dism.exe /Image:"$reMount" /Cleanup-Image /StartComponentCleanup /ResetBase | Out-Null
            & dism.exe /Unmount-Wim /MountDir:"$reMount" /Commit
            if ($LASTEXITCODE -ne 0) { throw "Помилка збереження winre.wim" }
            $reMounted = $false
        } finally {
            if ($reMounted) { Dismount-Safe $reMount }
        }
        $reNew = Join-Path $reWork "winre_new.wim"
        & dism.exe /Export-Image /SourceImageFile:"$reWim" /SourceIndex:1 /DestinationImageFile:"$reNew" /Compress:max | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Помилка експорту winre.wim" }
        $origAttr = (Get-Item -LiteralPath $winrePath -Force).Attributes
        (Get-Item -LiteralPath $winrePath -Force).Attributes = "Normal"
        Copy-Item -LiteralPath $reNew -Destination $winrePath -Force
        (Get-Item -LiteralPath $winrePath -Force).Attributes = $origAttr
        Remove-Item -Path $reWork, $reMount -Recurse -Force -ErrorAction SilentlyContinue
        if ($safeOsDuCab) { $integrated += "WinRE: $($safeOsDuCab.Name)" }
    } else {
        Write-Host "    [INFO] WinRE не оновлюється (немає winre.wim або Safe OS DU)." -ForegroundColor Yellow
    }

    # 5c. Інтеграція драйверів у install.wim
    if ($hasDrivers) {
        Write-Host "    -> Інтеграція драйверів ($detectedArch) у install.wim..." -ForegroundColor Cyan
        & dism.exe /Image:"$mountDir" /Add-Driver /Driver:"$driversArchDir" /Recurse
    }

    # 5d. Офлайн-твіки реєстру (лише параметри, без компонентів)
    Write-Host "    -> Застосування офлайн-твіків реєстру..." -ForegroundColor Cyan
    $hiveSw = Join-Path $mountDir "Windows\System32\config\SOFTWARE"
    $hiveSys = Join-Path $mountDir "Windows\System32\config\SYSTEM"
    & reg.exe load HKLM\MYW10_SW "$hiveSw" | Out-Null
    & reg.exe load HKLM\MYW10_SYS "$hiveSys" | Out-Null
    try {
        & reg.exe add "HKLM\MYW10_SW\Policies\Microsoft\Windows\DataCollection" /v AllowTelemetry /t REG_DWORD /d 0 /f | Out-Null
        & reg.exe add "HKLM\MYW10_SW\Policies\Microsoft\Windows\DeliveryOptimization" /v DODownloadMode /t REG_DWORD /d 0 /f | Out-Null
        & reg.exe add "HKLM\MYW10_SW\Policies\Microsoft\Windows\CloudContent" /v DisableWindowsConsumerFeatures /t REG_DWORD /d 1 /f | Out-Null
        & reg.exe add "HKLM\MYW10_SYS\ControlSet001\Services\DiagTrack" /v Start /t REG_DWORD /d 4 /f | Out-Null
        & reg.exe add "HKLM\MYW10_SW\Microsoft\Windows\CurrentVersion\Explorer\Serialize" /v StartupDelayInMSec /t REG_DWORD /d 0 /f | Out-Null
    } finally {
        [gc]::Collect()
        & reg.exe unload HKLM\MYW10_SW | Out-Null
        & reg.exe unload HKLM\MYW10_SYS | Out-Null
    }

    # 5e. Безпечне очищення WinSxS (без /ResetBase, щоб уникнути 0x80073712 у Windows Update)
    Write-Host "    -> Очищення WinSxS (StartComponentCleanup)..." -ForegroundColor Cyan
    & dism.exe /Image:"$mountDir" /Cleanup-Image /StartComponentCleanup

    # Збереження змін
    Write-Host "    -> Збереження install.wim..." -ForegroundColor Cyan
    & dism.exe /Unmount-Wim /MountDir:"$mountDir" /Commit
    if ($LASTEXITCODE -ne 0) { throw "Помилка збереження install.wim" }
    $wimMounted = $false
} finally {
    if ($wimMounted) { Dismount-Safe $mountDir }
}

# 5f. Microsoft Defender update kit (скрипт Microsoft сам монтує install.wim)
if ($defKit) {
    Write-Host "    -> Оновлення Microsoft Defender в install.wim (офіційний update kit)..." -ForegroundColor Cyan
    $defMount = Join-Path $WorkDir "mount_def"
    if (Test-Path $defMount) { Remove-Item -Path $defMount -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $defMount -Force | Out-Null
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $defKit.Script -WorkingDirectory $defMount -Action AddUpdate -ImagePath $wimFile -ImageIndex 1 -Package $defKit.Cab
    if ($LASTEXITCODE -eq 0) {
        $integrated += "Microsoft Defender ($([System.IO.Path]::GetFileName($defKit.Cab)))"
    } else {
        Write-Host "    [УВАГА] Defender update kit завершився з кодом $LASTEXITCODE — Defender оновиться через Windows Update." -ForegroundColor Yellow
        Dismount-Safe $defMount
        & dism.exe /Cleanup-Wim | Out-Null
    }
    Remove-Item -Path $defMount -Recurse -Force -ErrorAction SilentlyContinue
} else {
    Write-Host "    [INFO] Defender update kit недоступний — Defender оновиться через Windows Update." -ForegroundColor Yellow
}

Write-Host "    [OK] Інтегровано в образ ($($integrated.Count)):" -ForegroundColor Green
$integrated | ForEach-Object { Write-Host "         - $_" -ForegroundColor Gray }

# 6. Стиснення install.wim -> install.esd
Write-Host "    -> Конвертація install.wim в install.esd (/compress:recovery)..." -ForegroundColor Cyan
& dism.exe /Export-Image /SourceImageFile:"$wimFile" /SourceIndex:1 /DestinationImageFile:"$esdFile" /Compress:recovery
if ($LASTEXITCODE -ne 0) { throw "Помилка конвертації install.wim -> install.esd" }
Remove-Item -Path $wimFile -Force -ErrorAction SilentlyContinue

# 7. Інтеграція post_install.ps1, ярлика Install_Apps.cmd та резервної теки драйверів
$postInstallSrc = Join-Path $WorkDir "scripts\post_install.ps1"
if (Test-Path $postInstallSrc) {
    Copy-Item -Path $postInstallSrc -Destination (Join-Path $isoDir "post_install.ps1") -Force
    $oemRoot = Join-Path $isoDir 'sources\$OEM$\$1'
    $oemDesktop = Join-Path $oemRoot 'Users\Public\Desktop'
    New-Item -ItemType Directory -Path $oemDesktop -Force | Out-Null
    Copy-Item -Path $postInstallSrc -Destination (Join-Path $oemRoot "post_install.ps1") -Force

    $launcherCmd = @(
        "@echo off",
        "net session >nul 2>&1 || (powershell -NoProfile -Command `"Start-Process '%~f0' -Verb RunAs`" & exit /b)",
        "powershell -NoProfile -ExecutionPolicy Bypass -File `"C:\post_install.ps1`""
    ) -join "`r`n"
    [System.IO.File]::WriteAllText((Join-Path $oemDesktop "Install_Apps.cmd"), $launcherCmd, (New-Object System.Text.UTF8Encoding($false)))
}

if ($hasDrivers) {
    $isoDriversDir = Join-Path $isoDir "drivers"
    New-Item -ItemType Directory -Path $isoDriversDir -Force | Out-Null
    Copy-Item -Path (Join-Path $driversArchDir "*") -Destination $isoDriversDir -Recurse -Force
}

# 8. Збирання фінального ISO
$stamp = (Get-Date).ToString("yyyy-MM")
$outIso = Join-Path $outputDir "${outputIsoPrefix}_${detectedArch}_${stamp}.iso"
$etfsboot = Join-Path $isoDir "boot\etfsboot.com"
$efisys   = Join-Path $isoDir "efi\microsoft\boot\efisys.bin"

if (-not (Test-Path $etfsboot)) { throw "Не знайдено завантажувач BIOS: $etfsboot" }
if (-not (Test-Path $efisys)) { throw "Не знайдено завантажувач UEFI: $efisys" }

Write-Host "    -> Генерація завантажувального ISO: $outIso" -ForegroundColor Cyan
& $oscdimg -m -o -u2 -udfver102 "-bootdata:2#p0,e,b$etfsboot#pEF,e,b$efisys" $isoDir $outIso
if ($LASTEXITCODE -ne 0) { throw "Помилка oscdimg.exe (код $LASTEXITCODE)" }

$hash = (Get-FileHash -Path $outIso -Algorithm SHA256).Hash
Write-Host ""
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "                    ЗБІРКУ УСПІШНО ЗАВЕРШЕНО!                            " -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "Готовий ISO: $outIso" -ForegroundColor White
Write-Host "SHA256     : $hash" -ForegroundColor Gray

if (-not $KeepWork) {
    Write-Host "-> Очищення тимчасових тек work та mount..." -ForegroundColor Gray
    Remove-Item -Path $workRoot -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $mountDir -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($extra in @("mount_re", "mount_def")) { Remove-Item -Path (Join-Path $WorkDir $extra) -Recurse -Force -ErrorAction SilentlyContinue }
}
