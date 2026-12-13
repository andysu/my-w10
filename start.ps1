<#
.SYNOPSIS
    Bootstrapper and orchestrator of the Windows 10 IoT LTSC 2021 builder (my-w10).
.DESCRIPTION
    Runs locally (.\start.ps1) or straight from GitHub:
    irm https://raw.githubusercontent.com/andysu/my-w10/main/start.ps1 | iex
#>
if (-not $GithubUser)   { $GithubUser = "andysu" }
if (-not $GithubRepo)   { $GithubRepo = "my-w10" }
if (-not $GithubBranch) { $GithubBranch = "main" }
if (-not $WorkDir)      { $WorkDir = "" }
if (-not (Get-Variable -Name SkipRepoSync -ErrorAction SilentlyContinue)) { $SkipRepoSync = $false }

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# 1. Check administrator rights
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "[!] Потрібні права Адміністратора для DISM та монтування образів. Перезапуск..." -ForegroundColor Yellow
    if ($PSCommandPath -and (Test-Path $PSCommandPath)) {
        Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -Verb RunAs
    } else {
        $remoteUrl = "https://raw.githubusercontent.com/$GithubUser/$GithubRepo/$GithubBranch/start.ps1"
        Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -Command `"irm '$remoteUrl' | iex`"" -Verb RunAs
    }
    exit 0
}

# 2. Determine the work folder
if ([string]::IsNullOrWhiteSpace($WorkDir)) {
    $defaultDir = if ($PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot "scripts\post_install.ps1"))) {
        $PSScriptRoot
    } else {
        "C:\my-w10-builder"
    }
    Write-Host "Вкажіть робочу теку для компонентів, ISO та збірки" -ForegroundColor White
    $customDir = (Read-Host "Шлях до теки (Enter = $defaultDir)").Trim().Trim('"').Trim("'")
    $WorkDir = if ([string]::IsNullOrWhiteSpace($customDir)) { $defaultDir } else { $customDir }
}

if (-not (Test-Path $WorkDir)) {
    New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
}
Set-Location $WorkDir
$Host.UI.RawUI.WindowTitle = "my-w10 Builder ($WorkDir)"

Clear-Host
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "        ДИНАМІЧНИЙ КОНСТРУКТОР WINDOWS 10 IoT LTSC 2021 (my-w10)         " -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "Робоча тека: $WorkDir" -ForegroundColor Gray
Write-Host ""

# 3. Download / update components from GitHub (unless disabled, and only for a configured repo)
$localHasScripts = Test-Path (Join-Path $WorkDir "scripts\fetch_updates.ps1")
if (-not $SkipRepoSync -and -not [string]::IsNullOrWhiteSpace($GithubUser)) {
    Write-Host "[1/5] Завантаження актуальних компонентів з GitHub ($GithubUser/$GithubRepo)..." -ForegroundColor Cyan
    $zipUrl = "https://codeload.github.com/$GithubUser/$GithubRepo/zip/refs/heads/$GithubBranch"
    $tmpZip = Join-Path $env:TEMP "my-w10-$GithubBranch.zip"
    $tmpExtract = Join-Path $env:TEMP "my-w10-extract"
    try {
        Invoke-WebRequest -Uri $zipUrl -OutFile $tmpZip -UseBasicParsing
        if (Test-Path $tmpExtract) { Remove-Item $tmpExtract -Recurse -Force }
        Expand-Archive -Path $tmpZip -DestinationPath $tmpExtract -Force
        $repoFolder = Get-ChildItem -Path $tmpExtract -Directory | Select-Object -First 1
        if ($repoFolder) {
            Copy-Item -Path (Join-Path $repoFolder.FullName "*") -Destination $WorkDir -Recurse -Force
            Write-Host "    [OK] Компоненти оновлено з GitHub." -ForegroundColor Green
        }
    } catch {
        if ($localHasScripts) {
            Write-Host "    [УВАГА] Не вдалося оновити з GitHub ($($_.Exception.Message)). Використовую локальні файли." -ForegroundColor Yellow
        } else {
            throw
        }
    } finally {
        Remove-Item $tmpZip -Force -ErrorAction SilentlyContinue
        Remove-Item $tmpExtract -Recurse -Force -ErrorAction SilentlyContinue
    }
} elseif (-not $localHasScripts) {
    throw "Не знайдено локальних скриптів у $WorkDir\scripts і не вказано GitHub користувача (-GithubUser)."
} else {
    Write-Host "[1/5] Використовуються локальні компоненти в $WorkDir" -ForegroundColor Gray
}

# 4. Prepare the standard work folders and read the configuration
foreach ($sub in @("input_iso", "updates", "updates\x86", "updates\x64", "output", "tools", "work", "mount")) {
    $p = Join-Path $WorkDir $sub
    if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
}

$cfgPath = Join-Path $WorkDir "config\build.json"
$cfg = if (Test-Path $cfgPath) {
    try { Get-Content -Path $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
} else { $null }

$cfgArch = if ($cfg -and $cfg.targetArch) { [string]$cfg.targetArch } else { "auto" }

$refIsos = @(
    [PSCustomObject]@{
        arch     = "x86"
        fileName = "uk-ua_windows_10_enterprise_ltsc_2021_x86_dvd_aa372ed6.iso"
        sha256   = "11AC3ECFA6A4B1DDE99A52A9AA4D12DB1EA976B40F20C08F04F412C49F6E2944"
        sha1     = "7D8FFA6AB46DC38A74D9F429C4CDEC74013FAFA4"
    },
    [PSCustomObject]@{
        arch     = "x64"
        fileName = "uk-ua_windows_10_enterprise_ltsc_2021_x64_dvd_816da3c3.iso"
        sha256   = "041AFAC3B8693971C4CEA9B28C336C3FB0F08D88A15B13FD2EB1F948E2003775"
        md5      = "06F556A76729445A6088FD81DCEB9E97"
        sha1     = ""
    }
)
if ($cfg -and $cfg.referenceIsos -and @($cfg.referenceIsos).Count -gt 0) {
    $refIsos = @($cfg.referenceIsos)
}

function Get-IsoArchitecture {
    param(
        [Parameter(Mandatory = $true)]
        [string]$IsoPath,
        [string]$FallbackArch = "auto"
    )

    $mounted = $null
    try {
        $mounted = Mount-DiskImage -ImagePath $IsoPath -StorageType ISO -PassThru -ErrorAction Stop
        $vol = $mounted | Get-Volume -ErrorAction SilentlyContinue
        $driveLetter = $vol.DriveLetter
        if ($driveLetter) {
            $wimOrEsd = $null
            foreach ($rel in @("sources\install.wim", "sources\install.esd")) {
                $candidate = "$($driveLetter):\$rel"
                if (Test-Path $candidate) { $wimOrEsd = $candidate; break }
            }
            if ($wimOrEsd) {
                $wimInfo = (& dism.exe /English /Get-WimInfo /WimFile:"$wimOrEsd" /Index:1 2>$null) -join "`n"
                if ($wimInfo -match 'Architecture\s*:\s*(\S+)') {
                    $rawArch = $matches[1].Trim().ToLowerInvariant()
                    if ($rawArch -in @("amd64", "x64", "9")) { return "x64" }
                    if ($rawArch -in @("x86", "0")) { return "x86" }
                }
            }
        }
    } catch {
        Write-Host "    [УВАГА] Не вдалося визначити архітектуру через DISM: $($_.Exception.Message)" -ForegroundColor Yellow
    } finally {
        if ($mounted) {
            Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
        }
    }

    $name = [System.IO.Path]::GetFileName($IsoPath)
    if ($name -match '(?i)(x64|amd64)') { return "x64" }
    if ($name -match '(?i)x86') { return "x86" }
    if ($FallbackArch -in @("x86", "x64")) { return $FallbackArch }
    return "x86"
}

# 5. Check the required tools (oscdimg.exe)
Write-Host ""
Write-Host "[2/5] Перевірка утиліт збирання..." -ForegroundColor Cyan
$fetchToolsScript = Join-Path $WorkDir "scripts\fetch_tools.ps1"
if (Test-Path $fetchToolsScript) {
    & $fetchToolsScript -WorkDir $WorkDir
}

# 6. Wait for the original ISO from the user
Write-Host ""
Write-Host "[3/5] Пошук оригінального ISO Windows 10 LTSC..." -ForegroundColor Cyan
$inputIsoDir = Join-Path $WorkDir "input_iso"
$isoFiles = @(Get-ChildItem -Path $inputIsoDir -Filter "*.iso" -ErrorAction SilentlyContinue | Sort-Object Name)
$isoFile = $null

if ($isoFiles.Count -eq 1) {
    $isoFile = $isoFiles[0]
} elseif ($isoFiles.Count -gt 1) {
    Write-Host "    Знайдено кілька ISO-образів у ${inputIsoDir}:" -ForegroundColor White
    for ($i = 0; $i -lt $isoFiles.Count; $i++) {
        $sizeGb = [math]::Round($isoFiles[$i].Length / 1GB, 2)
        Write-Host ("      [{0}] {1} ({2} ГБ)" -f ($i + 1), $isoFiles[$i].Name, $sizeGb) -ForegroundColor Cyan
    }
    $selRaw = (Read-Host "Оберіть номер образу (1-$($isoFiles.Count), Enter = 1)").Trim()
    $selIdx = 1
    if ($selRaw -match '^\d+$') {
        $parsed = [int]$selRaw
        if ($parsed -ge 1 -and $parsed -le $isoFiles.Count) { $selIdx = $parsed }
    }
    $isoFile = $isoFiles[$selIdx - 1]
}

while (-not $isoFile) {
    Write-Host "    [!] У теці $inputIsoDir ще немає файлу *.iso!" -ForegroundColor Yellow
    Write-Host "    Оберіть спосіб надати оригінальний ISO Windows 10 LTSC:" -ForegroundColor White
    Write-Host "      [1] Обрати .iso файл через вікно вибору файлу (рекомендовано)" -ForegroundColor Green
    Write-Host "      [2] Відкрити теку $inputIsoDir (покласти ISO або вставити шлях через Ctrl+V)" -ForegroundColor Cyan
    Write-Host "      [3] Завантажити ISO за прямим посиланням (URL)" -ForegroundColor Cyan
    Write-Host "      [4] Знайти оригінальний ISO за назвою або хешем у браузері" -ForegroundColor Yellow
    Write-Host "      [Q] Вихід" -ForegroundColor Gray
    Write-Host ""
    Write-Host "    Підтримувані еталонні образи:" -ForegroundColor DarkGray
    foreach ($ref in $refIsos) {
        Write-Host "      [$($ref.arch)] $($ref.fileName)" -ForegroundColor DarkGray
        if ($ref.sha256) { Write-Host "            SHA256: $($ref.sha256)" -ForegroundColor DarkGray }
        if ($ref.sha1)   { Write-Host "            SHA1  : $($ref.sha1)" -ForegroundColor DarkGray }
        if ($ref.md5)    { Write-Host "            MD5   : $($ref.md5)" -ForegroundColor DarkGray }
    }
    Write-Host ""
    $isoChoice = (Read-Host "Ваш вибір (1/2/3/4/Q)").Trim()

    if ($isoChoice -match '^(q|Q)$') {
        Write-Host "Роботу скасовано користувачем." -ForegroundColor Yellow
        exit 0
    } elseif ($isoChoice -eq "4") {
        Write-Host ""
        $archPick = (Read-Host "Яку архітектуру шукати? [1] x86  [2] x64 (Enter = x64)").Trim()
        $targetRef = if ($archPick -eq "1") {
            $refIsos | Where-Object { $_.arch -eq "x86" } | Select-Object -First 1
        } else {
            $refIsos | Where-Object { $_.arch -eq "x64" } | Select-Object -First 1
        }
        if (-not $targetRef) { $targetRef = $refIsos | Select-Object -First 1 }

        Write-Host "    Відкриваю пошук в інтернеті для $($targetRef.fileName)..." -ForegroundColor Cyan
        try {
            if ($targetRef.sha256) {
                Write-Host "    SHA256: $($targetRef.sha256)" -ForegroundColor Green
                Start-Process ("https://www.google.com/search?q=" + $targetRef.sha256)
            }
            if ($targetRef.sha1) {
                Write-Host "    SHA1  : $($targetRef.sha1)" -ForegroundColor Green
                Start-Process ("https://www.google.com/search?q=" + $targetRef.sha1)
            }
            if ($targetRef.md5) {
                Write-Host "    MD5   : $($targetRef.md5)" -ForegroundColor Green
                Start-Process ("https://www.google.com/search?q=" + $targetRef.md5)
            }
            if (-not $targetRef.sha256 -and -not $targetRef.sha1 -and -not $targetRef.md5) {
                Start-Process ("https://www.google.com/search?q=" + [Uri]::EscapeDataString("`"$($targetRef.fileName)`""))
            }
        } catch {}
        Write-Host ""
    } elseif ($isoChoice -eq "3") {
        $isoUrl = (Read-Host "Вставте прямий URL на .iso").Trim('"').Trim("'")
        if (-not [string]::IsNullOrWhiteSpace($isoUrl)) {
            try {
                $uri = [Uri]$isoUrl
                $dlName = [System.IO.Path]::GetFileName($uri.AbsolutePath)
                if ([string]::IsNullOrWhiteSpace($dlName) -or $dlName -notmatch '\.iso$') {
                    $dlName = "source_win10_ltsc.iso"
                }
                $dlDest = Join-Path $inputIsoDir $dlName
                Write-Host "    -> Завантаження $dlName у $inputIsoDir..." -ForegroundColor Cyan
                if (Get-Command Start-BitsTransfer -ErrorAction SilentlyContinue) {
                    try {
                        Start-BitsTransfer -Source $isoUrl -Destination $dlDest -DisplayName "my-w10: $dlName" -ErrorAction Stop
                    } catch {
                        Invoke-WebRequest -Uri $isoUrl -OutFile $dlDest -UseBasicParsing -TimeoutSec 1800
                    }
                } else {
                    Invoke-WebRequest -Uri $isoUrl -OutFile $dlDest -UseBasicParsing -TimeoutSec 1800
                }
                if (Test-Path $dlDest -PathType Leaf) {
                    $isoFile = Get-Item $dlDest
                    break
                }
            } catch {
                Write-Host "    [ПОМИЛКА] Не вдалося завантажити ISO: $($_.Exception.Message)" -ForegroundColor Red
            }
        }
    } elseif ($isoChoice -eq "2") {
        try { Start-Process explorer.exe -ArgumentList "`"$inputIsoDir`"" } catch {}
        $manualPath = Read-Host "Покладіть ISO у теку та натисніть Enter (або вставте шлях через Ctrl+V)"
        if (-not [string]::IsNullOrWhiteSpace($manualPath)) {
            $manualPath = $manualPath.Trim().Trim('"').Trim("'")
            if (Test-Path $manualPath -PathType Leaf) {
                $isoFile = Get-Item $manualPath
                break
            } else {
                Write-Host "    [УВАГА] Файл не знайдено: $manualPath" -ForegroundColor Yellow
            }
        }
    } else {
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            $dlg = New-Object System.Windows.Forms.OpenFileDialog
            $dlg.Title = "Оберіть оригінальний ISO-образ Windows 10 LTSC"
            $dlg.Filter = "ISO образи (*.iso)|*.iso|Усі файли (*.*)|*.*"
            $dlg.InitialDirectory = $inputIsoDir
            $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true }
            $res = $dlg.ShowDialog($owner)
            $owner.Dispose()
            if ($res -eq [System.Windows.Forms.DialogResult]::OK -and (Test-Path $dlg.FileName -PathType Leaf)) {
                $isoFile = Get-Item $dlg.FileName
                break
            }
        } catch {
            Write-Host "    [УВАГА] Не вдалося відкрити вікно вибору файлу: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    $isoFile = Get-ChildItem -Path $inputIsoDir -Filter "*.iso" -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 1
}

Write-Host "    [OK] Знайдено ISO: $($isoFile.FullName)" -ForegroundColor Green
Write-Host "    -> Перевірка контрольної суми SHA256..." -ForegroundColor Gray
$isoHash = (Get-FileHash -LiteralPath $isoFile.FullName -Algorithm SHA256).Hash
$matchedRef = $refIsos | Where-Object { $_.sha256 -and ($_.sha256 -eq $isoHash) } | Select-Object -First 1
if ($matchedRef) {
    Write-Host "    [OK] SHA256 збігається з оригінальним MSDN ISO ($($matchedRef.fileName))!" -ForegroundColor Green
} else {
    Write-Host "    [INFO] SHA256 образу: $isoHash" -ForegroundColor Yellow
}

Write-Host "    -> Визначення архітектури образу..." -ForegroundColor Gray
$targetArch = if ($cfgArch -in @("x86", "x64")) {
    $cfgArch
} else {
    Get-IsoArchitecture -IsoPath $isoFile.FullName -FallbackArch $cfgArch
}
Write-Host "    [OK] Цільова архітектура: $targetArch" -ForegroundColor Green

Write-Host ""
Write-Host "Оберіть режим збирання:" -ForegroundColor White
Write-Host "  [1] Повний інсталяційний ISO Windows 10 IoT LTSC (за замовчуванням)" -ForegroundColor Green
Write-Host "  [2] Лише компактний WinPE ISO (універсальний інсталятор з .iso)" -ForegroundColor Cyan
Write-Host "  [3] Обидва (Windows 10 IoT LTSC ISO + WinPE ISO)" -ForegroundColor Yellow
$buildMode = (Read-Host "Ваш вибір (1/2/3, Enter = 1)").Trim()
if ($buildMode -notin @("1", "2", "3")) { $buildMode = "1" }

$winpeScript = Join-Path $WorkDir "scripts\build_winpe.ps1"

# 6a. DISM writes tens of thousands of small files while servicing an image: on an HDD that takes hours,
#     on an SSD minutes. If the work folder is on an HDD, offer an SSD folder for the temporary files.
function Get-VolumeMedia([string]$Letter) {
    try {
        $part = Get-Partition -DriveLetter $Letter -ErrorAction Stop
        $pd = Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.DeviceId -eq [string]$part.DiskNumber } | Select-Object -First 1
        if (-not $pd) { return "?" }
        if ($pd.BusType -eq "USB") { return "USB" }
        if ($pd.MediaType -eq "SSD" -or ($pd.MediaType -eq "Unspecified" -and $pd.SpindleSpeed -eq 0)) { return "SSD" }
        if ($pd.MediaType -eq "HDD") { return "HDD" }
    } catch {}
    return "?"
}
$scratchDir = ""
$workLetter = (Resolve-Path $WorkDir).Path.Substring(0, 1)
$workMedia = Get-VolumeMedia $workLetter
if ($workMedia -in @("HDD", "USB")) {
    Write-Host ""
    Write-Host "    [УВАГА] Робоча тека $WorkDir на повільному диску ($workMedia): обробка образу DISM займе години." -ForegroundColor Yellow
    $ssdVols = @(Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq "Fixed" -and $_.SizeRemaining -gt 30GB } |
        Where-Object { (Get-VolumeMedia ([string]$_.DriveLetter)) -eq "SSD" } | Sort-Object SizeRemaining -Descending)
    if ($ssdVols.Count -gt 0) {
        Write-Host "    SSD з вільним місцем для тимчасових файлів (work, mount):" -ForegroundColor Gray
        $ssdVols | ForEach-Object { Write-Host ("      {0}:  {1} ГБ вільно" -f $_.DriveLetter, [math]::Round($_.SizeRemaining / 1GB)) -ForegroundColor Gray }
        $defScratch = "$($ssdVols[0].DriveLetter):\my-w10-scratch"
        $ans = (Read-Host "    Тимчасова тека на SSD (Enter = $defScratch, N = лишити на $workLetter`:)").Trim()
        if ($ans -notin @("N", "n", "Н", "н")) { $scratchDir = if ($ans) { $ans.Trim('"') } else { $defScratch } }
        if ($scratchDir) { Write-Host "    [OK] Тимчасові файли: $scratchDir (кеш оновлень і готовий ISO лишаються в $WorkDir)" -ForegroundColor Green }
    } else {
        Write-Host "    SSD з понад 30 ГБ вільного місця не знайдено — збирання буде повільним." -ForegroundColor Yellow
    }
}
$scratchArgs = @{}
if ($scratchDir) { $scratchArgs["ScratchDir"] = $scratchDir }

if ($buildMode -in @("1", "3")) {
    # 7. Run the ISO build pipeline.
    #    The pipeline downloads the updates (LCU+SSU, .NET 4.8.1, .NET CU) itself, only AFTER reading the architecture from install.wim.
    Write-Host ""
    Write-Host "[4/5] Запуск конвеєра обробки ISO (оновлення завантажаться після перевірки архітектури install.wim)..." -ForegroundColor Cyan
    $pipelineScript = Join-Path $WorkDir "scripts\build_pipeline.ps1"
    if (Test-Path $pipelineScript) {
        & $pipelineScript -WorkDir $WorkDir -IsoPath $isoFile.FullName -TargetArch $targetArch @scratchArgs
    } else {
        Write-Host "    [INFO] Скрипт build_pipeline.ps1 ще не додано (Етап 3)." -ForegroundColor Yellow
    }
}

if ($buildMode -in @("2", "3")) {
    Write-Host ""
    Write-Host "[WinPE] Збирання компактного WinPE ISO ($targetArch)..." -ForegroundColor Cyan
    Write-Host "  Завантажувач UEFI для Secure Boot:" -ForegroundColor White
    Write-Host "  [1] Стандартний, підпис 2011 (за замовчуванням: старі та більшість нових ПК)" -ForegroundColor Green
    Write-Host "  [2] Підпис 2023: для ПК, де завантажувач 2011 відкликано або довіряють лише сертифікату 2023." -ForegroundColor Cyan
    Write-Host "      Додає LCU у WinPE (довше). З увімкненим Secure Boot НЕ стартує на ПК без сертифіката 2023." -ForegroundColor DarkGray
    $sbChoice = (Read-Host "Ваш вибір (1/2, Enter = 1)").Trim()
    $peArgs = $scratchArgs.Clone()
    if ($sbChoice -eq "2") { $peArgs["SecureBoot2023"] = $true }
    if (Test-Path $winpeScript) {
        & $winpeScript -WorkDir $WorkDir -IsoPath $isoFile.FullName -TargetArch $targetArch @peArgs
    } else {
        Write-Host "    [ПОМИЛКА] Скрипт build_winpe.ps1 не знайдено!" -ForegroundColor Red
    }
}
