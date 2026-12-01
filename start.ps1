<#
.SYNOPSIS
    Динамічний завантажувач та оркестратор конструктора Windows 10 IoT LTSC 2021 (my-w10).
.DESCRIPTION
    Може запускатися як локально (.\start.ps1), так і безпосередньо з GitHub:
    irm https://raw.githubusercontent.com/andysu/my-w10/main/start.ps1 | iex
#>
param(
    [string]$GithubUser = "andysu",
    [string]$GithubRepo = "my-w10",
    [string]$GithubBranch = "main",
    [string]$WorkDir = "",
    [switch]$SkipRepoSync
)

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

while (-not $isoFile) {
    Write-Host "    [!] У теці $inputIsoDir ще немає файлу *.iso!" -ForegroundColor Yellow
    Write-Host "    Будь ласка, покладіть оригінальний ISO Windows 10 LTSC у теку:" -ForegroundColor White
    Write-Host "      $inputIsoDir" -ForegroundColor Green
    Write-Host ""
    try { Start-Process explorer.exe -ArgumentList "`"$inputIsoDir`"" } catch {}
    $manualPath = Read-Host "Покладіть ISO у теку та натисніть Enter (або введіть повний шлях до .iso)"
    if (-not [string]::IsNullOrWhiteSpace($manualPath)) {
        $manualPath = $manualPath.Trim('"').Trim("'")
        if (Test-Path $manualPath -PathType Leaf) {
            $isoFile = Get-Item $manualPath
            break
        }
    }
    $isoFile = Get-ChildItem -Path $inputIsoDir -Filter "*.iso" -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 1
}

Write-Host "    [OK] Знайдено ISO: $($isoFile.FullName)" -ForegroundColor Green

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
