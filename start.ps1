<#
.SYNOPSIS
    Динамічний завантажувач та оркестратор конструктора Windows 10 IoT LTSC 2021 (my-w10).
.DESCRIPTION
    Може запускатися як локально (.\start.ps1), так і безпосередньо з GitHub:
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

# 1. Перевірка прав Адміністратора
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

# 2. Визначення робочої теки
if ([string]::IsNullOrWhiteSpace($WorkDir)) {
    if ($PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot "scripts\post_install.ps1"))) {
        $WorkDir = $PSScriptRoot
    } else {
        $WorkDir = "C:\my-w10-builder"
    }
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

# 3. Завантаження / оновлення компонентів з GitHub (якщо не вимкнено і налаштовано реальний repo)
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

# 4. Підготовка стандартних робочих тек
foreach ($sub in @("input_iso", "updates", "output", "tools", "work", "mount")) {
    $p = Join-Path $WorkDir $sub
    if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
}

# 5. Перевірка необхідних утиліт (oscdimg.exe)
Write-Host ""
Write-Host "[2/5] Перевірка утиліт збирання..." -ForegroundColor Cyan
$fetchToolsScript = Join-Path $WorkDir "scripts\fetch_tools.ps1"
if (Test-Path $fetchToolsScript) {
    & $fetchToolsScript -WorkDir $WorkDir
}

# 6. Очікування оригінального ISO від користувача
Write-Host ""
Write-Host "[3/5] Пошук оригінального ISO Windows 10 LTSC..." -ForegroundColor Cyan
$inputIsoDir = Join-Path $WorkDir "input_iso"
$isoFile = Get-ChildItem -Path $inputIsoDir -Filter "*.iso" -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 1

$refIsoName = "uk-ua_windows_10_enterprise_ltsc_2021_x86_dvd_aa372ed6.iso"
$refSha256  = "11AC3ECFA6A4B1DDE99A52A9AA4D12DB1EA976B40F20C08F04F412C49F6E2944"
$refSha1    = "7D8FFA6AB46DC38A74D9F429C4CDEC74013FAFA4"

while (-not $isoFile) {
    Write-Host "    [!] У теці $inputIsoDir ще немає файлу *.iso!" -ForegroundColor Yellow
    Write-Host "    Оберіть спосіб надати оригінальний ISO Windows 10 LTSC:" -ForegroundColor White
    Write-Host "      [1] Покласти ISO у $inputIsoDir (або ввести/перетягнути шлях до файлу)" -ForegroundColor Green
    Write-Host "      [2] Завантажити ISO за прямим посиланням (URL)" -ForegroundColor Cyan
    Write-Host "      [3] Знайти оригінальний ISO за хешем (SHA256/SHA1) у браузері" -ForegroundColor Yellow
    Write-Host "      [Q] Вихід" -ForegroundColor Gray
    Write-Host ""
    Write-Host "    Еталон ($refIsoName):" -ForegroundColor DarkGray
    Write-Host "      SHA256: $refSha256" -ForegroundColor DarkGray
    Write-Host "      SHA1  : $refSha1" -ForegroundColor DarkGray
    Write-Host ""
    $isoChoice = (Read-Host "Ваш вибір (1/2/3/Q)").Trim()

    if ($isoChoice -match '^(q|Q)$') {
        Write-Host "Роботу скасовано користувачем." -ForegroundColor Yellow
        exit 0
    } elseif ($isoChoice -eq "3") {
        Write-Host ""
        Write-Host "    Відкриваю пошук в інтернеті за хешем оригінального ISO..." -ForegroundColor Cyan
        Write-Host "    SHA256: $refSha256" -ForegroundColor Green
        Write-Host "    SHA1  : $refSha1" -ForegroundColor Green
        try {
            Start-Process ("https://www.google.com/search?q=" + $refSha256)
            Start-Process ("https://www.google.com/search?q=" + $refSha1)
        } catch {}
        Write-Host ""
    } elseif ($isoChoice -eq "2") {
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
    } else {
        try { Start-Process explorer.exe -ArgumentList "`"$inputIsoDir`"" } catch {}
        $manualPath = Read-Host "Покладіть ISO у теку та натисніть Enter (або перетягніть .iso сюди)"
        if (-not [string]::IsNullOrWhiteSpace($manualPath)) {
            $manualPath = $manualPath.Trim('"').Trim("'")
            if (Test-Path $manualPath -PathType Leaf) {
                $isoFile = Get-Item $manualPath
                break
            }
        }
    }
    $isoFile = Get-ChildItem -Path $inputIsoDir -Filter "*.iso" -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 1
}

Write-Host "    [OK] Знайдено ISO: $($isoFile.FullName)" -ForegroundColor Green
Write-Host "    -> Перевірка контрольної суми SHA256..." -ForegroundColor Gray
$isoHash = (Get-FileHash -LiteralPath $isoFile.FullName -Algorithm SHA256).Hash
if ($isoHash -eq $refSha256) {
    Write-Host "    [OK] SHA256 збігається з оригінальним MSDN ISO ($refIsoName)!" -ForegroundColor Green
} else {
    Write-Host "    [INFO] SHA256 образу: $isoHash" -ForegroundColor Yellow
}

# 7. Пошук та завантаження актуальних оновлень безпеки
Write-Host ""
Write-Host "[4/5] Пошук і завантаження актуальних оновлень безпеки..." -ForegroundColor Cyan
$fetchUpdatesScript = Join-Path $WorkDir "scripts\fetch_updates.ps1"
if (Test-Path $fetchUpdatesScript) {
    & $fetchUpdatesScript -TargetDir (Join-Path $WorkDir "updates") -Arch "x86"
}

# 8. Запуск єдиного конвеєра збирання ISO
Write-Host ""
Write-Host "[5/5] Запуск конвеєра обробки ISO..." -ForegroundColor Cyan
$pipelineScript = Join-Path $WorkDir "scripts\build_pipeline.ps1"
if (Test-Path $pipelineScript) {
    & $pipelineScript -WorkDir $WorkDir -IsoPath $isoFile.FullName
} else {
    Write-Host "    [INFO] Скрипт build_pipeline.ps1 ще не додано (Етап 3)." -ForegroundColor Yellow
}
