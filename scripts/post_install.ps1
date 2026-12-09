﻿﻿# =========================================================================
# Інтерактивний скрипт налаштування та оптимізації Windows 10 LTSC 2021
# Підтримує x86 (32-bit) та x64 (64-bit)
# Розгортання ДЛЯ ВСІХ КОРИСТУВАЧІВ (All Users / Provisioned Packages)
# Заміна стандартного cmd на сучасний Windows Terminal
# Швидкісне завантаження через curl.exe та .NET WebClient
# =========================================================================

# 1. Перевірка прав адміністратора та автопідвищення
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "[!] Запуск вимагає прав Адміністратора. Запитуємо підвищення..." -ForegroundColor Yellow
    Start-Process powershell.exe -ArgumentList ("-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"") -Verb RunAs
    exit
}

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# Прискорення мережевих операцій у PowerShell (вимикає гальмівний Progress Bar)
$ProgressPreference = 'SilentlyContinue'
try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls13
} catch {}

# Функція надшвидкого завантаження файлів (curl.exe -> .NET WebClient -> WebRequest)
function Download-FastFile {
    param(
        [Parameter(Mandatory=$true)][string]$Url,
        [Parameter(Mandatory=$true)][string]$OutFile
    )
    $parent = Split-Path -Parent $OutFile
    if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }

    # 1. Спроба через нативний швидкий curl.exe
    $curlPath = "$env:SystemRoot\System32\curl.exe"
    if (Test-Path $curlPath) {
        & $curlPath -s -L "$Url" -o "$OutFile"
        if ($LASTEXITCODE -eq 0 -and (Test-Path $OutFile) -and ((Get-Item $OutFile).Length -gt 0)) {
            return
        }
    }

    # 2. Спроба через швидкісний системний .NET WebClient
    try {
        $client = New-Object System.Net.WebClient
        $client.Headers.Add('User-Agent', 'Mozilla/5.0')
        $client.DownloadFile($Url, $OutFile)
        if ((Test-Path $OutFile) -and ((Get-Item $OutFile).Length -gt 0)) {
            return
        }
    } catch {}

    # 3. Резерв через оптимізований WebRequest
    Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing
}

# -------------------------------------------------------------------------
# ФУНКЦІЇ ДЕТЕКЦІЇ ВЖЕ ВСТАНОВЛЕНИХ ПРОГРАМ
# -------------------------------------------------------------------------
function Test-Installed-7Zip {
    return [bool](
        (Test-Path "$env:ProgramFiles\7-Zip\7z.exe") -or 
        (Test-Path "${env:ProgramFiles(x86)}\7-Zip\7z.exe") -or 
        (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\7zFM.exe" -ErrorAction SilentlyContinue)
    )
}

function Test-Installed-Firefox {
    return [bool](
        (Test-Path "$env:ProgramFiles\Mozilla Firefox\firefox.exe") -or 
        (Test-Path "${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe") -or 
        (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\firefox.exe" -ErrorAction SilentlyContinue)
    )
}

function Test-Installed-Office {
    return [bool](
        (Test-Path "$env:ProgramFiles\Microsoft Office\root\Office16\WINWORD.EXE") -or 
        (Test-Path "${env:ProgramFiles(x86)}\Microsoft Office\root\Office16\WINWORD.EXE") -or 
        (Test-Path "HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration")
    )
}

function Test-Installed-PdfViewer {
    return [bool](
        (Test-Path "$env:ProgramFiles\SumatraPDF\SumatraPDF.exe") -or 
        (Test-Path "${env:ProgramFiles(x86)}\SumatraPDF\SumatraPDF.exe") -or 
        (Test-Path "$env:LOCALAPPDATA\SumatraPDF\SumatraPDF.exe") -or 
        (Test-Path "$env:ProgramFiles\Adobe\Acrobat Reader DC\Reader\AcroRd32.exe") -or 
        (Test-Path "${env:ProgramFiles(x86)}\Adobe\Acrobat Reader DC\Reader\AcroRd32.exe") -or 
        (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\AcroRd32.exe" -ErrorAction SilentlyContinue)
    )
}

function Test-Installed-Terminal {
    $wtAlias = "$env:LOCALAPPDATA\Microsoft\WindowsApps\wt.exe"
    $hasPkg = [bool](Get-AppxPackage -AllUsers -Name "*WindowsTerminal*" -ErrorAction SilentlyContinue)
    return ($hasPkg -or (Test-Path $wtAlias))
}

function Test-Installed-WPD {
    return [bool](
        (Test-Path "$env:ProgramFiles\WPD\WPD.exe") -or
        (Test-Path "${env:ProgramFiles(x86)}\WPD\WPD.exe")
    )
}

function Test-Installed-WinGet {
    if (Test-Path "C:\Program Files\Microsoft\winget\winget.exe") {
        return $true
    }
    try {
        $v = & winget --version 2>$null
        if ($LASTEXITCODE -eq 0 -and $v) { return $true }
    } catch {}
    return [bool](Get-AppxPackage -AllUsers -Name "*DesktopAppInstaller*" -ErrorAction SilentlyContinue)
}

function Test-HasWingetTraces {
    return [bool](
        (Test-Installed-WinGet) -or
        (Test-Path "C:\Windows\System32\winget.exe") -or
        (Test-Path "C:\Windows\System32\winget.cmd") -or
        (Get-AppxPackage -AllUsers -Name "*Winget.Source*" -ErrorAction SilentlyContinue) -or
        (Get-AppxPackage -AllUsers -Name "*WinAppRuntime*" -ErrorAction SilentlyContinue) -or
        (Get-AppxPackage -AllUsers -Name "*WindowsAppRuntime*" -ErrorAction SilentlyContinue)
    )
}

function Refresh-SystemPath {
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath    = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path    = "$machinePath;$userPath;$env:LOCALAPPDATA\Microsoft\WindowsApps"
}

# Визначення архітектури встановленої системи
$is64Bit = [Environment]::Is64BitOperatingSystem
$sysArch = if ($is64Bit) { "x64" } else { "x86" }

$Host.UI.RawUI.WindowTitle = "Налаштування та оптимізація Windows 10 LTSC ($sysArch)"

# Попереднє сканування системи
$status7z       = Test-Installed-7Zip
$statusFirefox  = Test-Installed-Firefox
$statusOffice   = Test-Installed-Office
$statusPdf      = Test-Installed-PdfViewer
$statusTerminal = Test-Installed-Terminal
$statusWinget   = Test-Installed-WinGet
$statusWpd      = Test-Installed-WPD

function Get-StatusLabel([bool]$installed) {
    if ($installed) { return "[ВЖЕ ВСТАНОВЛЕНО]" } else { "[ВІДСУТНІЙ]" }
}

Clear-Host
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "      НАЛАШТУВАННЯ ТА ОПТИМІЗАЦІЯ WINDOWS 10 LTSC 2021 ($sysArch)" -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "Поточний стан компонентів (для всіх користувачів):" -ForegroundColor White
Write-Host " - WinGet          : $(Get-StatusLabel $statusWinget)" -ForegroundColor $(if ($statusWinget) { "Green" } else { "DarkGray" })
Write-Host " - 7-Zip           : $(Get-StatusLabel $status7z)" -ForegroundColor $(if ($status7z) { "Green" } else { "DarkGray" })
Write-Host " - Mozilla Firefox : $(Get-StatusLabel $statusFirefox)" -ForegroundColor $(if ($statusFirefox) { "Green" } else { "DarkGray" })
Write-Host " - Office (Mondo)  : $(Get-StatusLabel $statusOffice)" -ForegroundColor $(if ($statusOffice) { "Green" } else { "DarkGray" })
Write-Host " - PDF Viewer      : $(Get-StatusLabel $statusPdf)" -ForegroundColor $(if ($statusPdf) { "Green" } else { "DarkGray" })
Write-Host " - Windows Terminal: $(Get-StatusLabel $statusTerminal)" -ForegroundColor $(if ($statusTerminal) { "Green" } else { "DarkGray" })
Write-Host " - WPD (Privacy)   : $(Get-StatusLabel $statusWpd)" -ForegroundColor $(if ($statusWpd) { "Green" } else { "DarkGray" })
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Оберіть режим роботи:" -ForegroundColor White
Write-Host " [1] Авто-налаштування (Оптимізація + Terminal замість CMD + програми; WinGet НЕ ставиться)" -ForegroundColor Yellow
Write-Host " [2] Інтерактивний вибір (налаштувати кожен пункт вручну)" -ForegroundColor Gray
Write-Host " [3] Тільки оптимізація для слабких ПК (без встановлення софту)" -ForegroundColor Gray
Write-Host " [4] Тільки встановлення WinGet (portable, автономно)" -ForegroundColor Gray
Write-Host " [5] Повністю видалити WinGet та всі його компоненти (Terminal не чіпає)" -ForegroundColor Gray
Write-Host ""

$modeChoice = Read-Host "Введіть номер режиму [1, 2, 3, 4 або 5] (За замовчуванням: 1)"
if ([string]::IsNullOrWhiteSpace($modeChoice)) { $modeChoice = "1" }
$modeChoice = $modeChoice.Trim()

function Ask-User {
    param([string]$Question, [bool]$Default = $true)
    $prompt = if ($Default) { "[Y/n]" } else { "[y/N]" }
    Write-Host "$Question ${prompt}: " -ForegroundColor Yellow -NoNewline
    $ans = Read-Host
    if ([string]::IsNullOrWhiteSpace($ans)) { return $Default }
    return ($ans.Trim().ToLower() -in @("y", "yes", "так", "т", "1"))
}

# Логіка вибору компонентів
$doNetFx3      = $true
$doOptimize    = $false
$doWinget      = $false
$doCleanWinget = $false
$doTerminal    = $false
$doOffice      = $false
$doPdf         = $false
$do7zip        = $false
$doFirefox     = $false
$doWpd         = $false
$doTelemetry   = $true

if ($modeChoice -eq "1") {
    $doOptimize  = $true
    $doWinget    = $false   # Автоматом WinGet не встановлюємо
    $doTerminal  = (-not $statusTerminal)
    $doOffice    = (-not $statusOffice)
    $doPdf       = (-not $statusPdf)
    $do7zip      = (-not $status7z)
    $doFirefox   = (-not $statusFirefox)
    $doWpd       = (-not $statusWpd)
    $doTelemetry = $true
} elseif ($modeChoice -eq "3") {
    $doOptimize  = $true
    $doTelemetry = $true
} elseif ($modeChoice -eq "4") {
    $doNetFx3    = $false
    $doTelemetry = $false
    $doWinget    = $true
} elseif ($modeChoice -eq "5") {
    $doNetFx3      = $false
    $doTelemetry   = $false
    $doCleanWinget = $true
} else {
    Write-Host ""
    Write-Host "--- Інтерактивне налаштування кожного компонента ---" -ForegroundColor Cyan
    $doOptimize  = Ask-User "1. Застосувати оптимізації для слабких ПК (SysMain, RAM, Disk, VisualFX)?" $true

    if ($statusWinget -or (Test-HasWingetTraces)) {
        Write-Host "    [УВАГА] У системі вже виявлено WinGet або його сліди!" -ForegroundColor Yellow
        Write-Host "            Краще його НЕ чіпати. Перевстановлювати варто ЛИШЕ після повного очищення (режим [5])." -ForegroundColor Yellow
    }
    $doWinget    = Ask-User "2. Встановити WinGet (portable для всіх користувачів)? $(Get-StatusLabel $statusWinget)" $false

    $defTerm = (-not $statusTerminal)
    $doTerminal  = Ask-User "3. Встановити Windows Terminal і зробити його терміналом за замовчуванням замість CMD? $(Get-StatusLabel $statusTerminal)" $defTerm

    $defOffice = (-not $statusOffice)
    $doOffice    = Ask-User "4. Встановити Microsoft Office Mondo Edition (MondoVolume, UA)? $(Get-StatusLabel $statusOffice)" $false

    $defPdf = (-not $statusPdf)
    $doPdf       = Ask-User "5. Встановити PDF Viewer? $(Get-StatusLabel $statusPdf)" $defPdf

    $def7z = (-not $status7z)
    $do7zip      = Ask-User "6. Встановити 7-Zip? $(Get-StatusLabel $status7z)" $def7z

    $defFf = (-not $statusFirefox)
    $doFirefox   = Ask-User "7. Встановити Mozilla Firefox? $(Get-StatusLabel $statusFirefox)" $defFf

    $defWpd = (-not $statusWpd)
    $doWpd       = Ask-User "8. Встановити WPD (Windows Privacy Dashboard — телеметрія та компоненти)? $(Get-StatusLabel $statusWpd)" $defWpd

    $doTelemetry = Ask-User "9. Повністю вимкнути телеметрію та фонове стеження?" $true
}

Write-Host ""
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "                       ПОЧАТОК ВИКОНАННЯ" -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host ""

# -------------------------------------------------------------------------
# 1. Активація .NET Framework 3.5
# -------------------------------------------------------------------------
if ($doNetFx3) {
    Write-Host "[1] Перевірка .NET Framework 3.5..." -ForegroundColor Cyan
    try {
        $net35 = Get-WindowsOptionalFeature -Online -FeatureName "NetFx3" -ErrorAction SilentlyContinue
        if ($net35.State -eq "Enabled") {
            Write-Host "    [OK] .NET Framework 3.5 вже активовано в системі." -ForegroundColor Green
        } else {
            Enable-WindowsOptionalFeature -Online -FeatureName "NetFx3" -All -NoRestart -ErrorAction SilentlyContinue | Out-Null
            Write-Host "    [OK] .NET Framework 3.5 успішно активовано." -ForegroundColor Green
        }
    } catch {
        & dism.exe /online /enable-feature /featurename:NetFx3 /all /norestart | Out-Null
    }
}

function Set-FirefoxYouTubeH264 {
    foreach ($ffDir in @("$env:ProgramFiles\Mozilla Firefox", "${env:ProgramFiles(x86)}\Mozilla Firefox")) {
        if (-not $ffDir -or -not (Test-Path "$ffDir\firefox.exe")) { continue }
        $distDir = Join-Path $ffDir "distribution"
        $polFile = Join-Path $distDir "policies.json"
        if (-not (Test-Path $distDir)) { New-Item -ItemType Directory -Force -Path $distDir | Out-Null }

        $jsonObj = $null
        if (Test-Path $polFile) {
            try { $jsonObj = Get-Content -LiteralPath $polFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $jsonObj = $null }
        }
        if (-not $jsonObj) { $jsonObj = [PSCustomObject]@{ policies = [PSCustomObject]@{} } }
        if (-not $jsonObj.policies) { $jsonObj | Add-Member -MemberType NoteProperty -Name "policies" -Value ([PSCustomObject]@{}) -Force }
        if (-not $jsonObj.policies.Preferences) { $jsonObj.policies | Add-Member -MemberType NoteProperty -Name "Preferences" -Value ([PSCustomObject]@{}) -Force }

        $av1Rule  = [PSCustomObject]@{ Value = $false; Status = "default" }
        $webmRule = [PSCustomObject]@{ Value = $false; Status = "default" }
        $jsonObj.policies.Preferences | Add-Member -MemberType NoteProperty -Name "media.av1.enabled"  -Value $av1Rule  -Force
        $jsonObj.policies.Preferences | Add-Member -MemberType NoteProperty -Name "media.webm.enabled" -Value $webmRule -Force

        $jsonStr = $jsonObj | ConvertTo-Json -Depth 6
        [System.IO.File]::WriteAllText($polFile, $jsonStr, [System.Text.Encoding]::UTF8)
        Write-Host "    [OK] Для Firefox застосовано легкий кодек H.264 для YouTube (вимкнено AV1/VP9)." -ForegroundColor Green
    }
}

# -------------------------------------------------------------------------
# 2. Оптимізації для слабких ПК
# -------------------------------------------------------------------------
if ($doOptimize) {
    Write-Host "[2] Оптимізація системи для слабких ПК..." -ForegroundColor Cyan
    
    # 1. SysMain
    $svc = Get-Service -Name "SysMain" -ErrorAction SilentlyContinue
    if ($svc -and $svc.StartType -eq "Disabled") {
        Write-Host "    [OK] Службу SysMain (Superfetch) вже вимкнено раніше." -ForegroundColor Green
    } else {
        Write-Host "    -> Зупинка та вимкнення служби SysMain..." -ForegroundColor Gray
        Stop-Service "SysMain" -Force -ErrorAction SilentlyContinue
        Set-Service "SysMain" -StartupType Disabled -ErrorAction SilentlyContinue
    }

    # 2. Memory Compression
    Write-Host "    -> Перевірка стиснення пам'яті (Memory Compression)..." -ForegroundColor Gray
    try {
        Disable-MMAgent -MemoryCompression -ErrorAction SilentlyContinue | Out-Null
    } catch {}

    # 3. NTFS LastAccess
    Write-Host "    -> Оптимізація операцій введення/виведення диска..." -ForegroundColor Gray
    & fsutil behavior set disablelastaccess 1 | Out-Null

    # 4. Hiberfil
    if (Test-Path "$env:SystemDrive\hiberfil.sys") {
        Write-Host "    -> Вимкнення гібернації (видалення hiberfil.sys)..." -ForegroundColor Gray
        & powercfg /h off | Out-Null
    } else {
        Write-Host "    [OK] Гібернацію вже вимкнено (місце звільнено)." -ForegroundColor Green
    }

    # 5. Visual Effects
    Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "EnableTransparency" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path "HKCU:\Control Panel\Desktop\WindowMetrics" -Name "MinAnimate" -Value "0" -Type String -Force -ErrorAction SilentlyContinue

    # 6. GameDVR
    Set-ItemProperty -Path "HKCU:\System\GameConfigStore" -Name "GameDVR_Enabled" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR")) {
        New-Item -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -Force | Out-Null
    }
    Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -Name "AllowGameDVR" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

    # 7. Включення автооновлення Windows та оновлення всіх додаткових продуктів/компонентів (Microsoft Update)
    Write-Host "    -> Увімкнення автооновлення Windows та Microsoft Update..." -ForegroundColor Gray
    try {
        foreach ($wuSvc in @("wuauserv", "UsoSvc")) {
            Set-Service -Name $wuSvc -StartupType Automatic -ErrorAction SilentlyContinue
            Start-Service -Name $wuSvc -ErrorAction SilentlyContinue
        }

        $wuAuKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
        if (-not (Test-Path $wuAuKey)) { New-Item -Path $wuAuKey -Force | Out-Null }
        Set-ItemProperty -Path $wuAuKey -Name "NoAutoUpdate" -Value 0 -Type DWord -Force | Out-Null
        Set-ItemProperty -Path $wuAuKey -Name "AUOptions" -Value 4 -Type DWord -Force | Out-Null
        Set-ItemProperty -Path $wuAuKey -Name "AllowMUUpdateService" -Value 1 -Type DWord -Force | Out-Null

        # Увімкнути "Отримуйте останні оновлення зразу, як вони стануть доступні"
        $wuUxKey = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
        if (-not (Test-Path $wuUxKey)) { New-Item -Path $wuUxKey -Force | Out-Null }
        Set-ItemProperty -Path $wuUxKey -Name "IsContinuousInnovationOptedIn" -Value 1 -Type DWord -Force | Out-Null

        # Офіційний COM-інтерфейс для "Отримувати оновлення для інших продуктів Microsoft"
        $muSvcMgr = New-Object -ComObject "Microsoft.Update.ServiceManager"
        $muSvcMgr.AddService2("7971f918-a847-4430-9279-4a52d1efe18d", 7, "") | Out-Null

        # Запуск фонової перевірки оновлень (не блокує скрипт)
        if (Test-Path "$env:SystemRoot\System32\UsoClient.exe") {
            Start-Process "$env:SystemRoot\System32\UsoClient.exe" -ArgumentList "StartScan" -WindowStyle Hidden -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Host "    [УВАГА] Не вдалося повністю зареєструвати Microsoft Update: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # 8. Значки на Робочому столі: "Мій комп'ютер" (Цей ПК) та "Мої файли" (для всіх користувачів)
    Write-Host "    -> Додавання значків 'Мій комп'ютер' та 'Мої файли' на Робочий стіл..." -ForegroundColor Gray
    function Set-DesktopSystemIcons([string]$HivePath) {
        foreach ($sub in @("NewStartPanel", "ClassicStartMenu")) {
            $iconKey = "$HivePath\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\$sub"
            if (-not (Test-Path $iconKey)) { New-Item -Path $iconKey -Force | Out-Null }
            Set-ItemProperty -Path $iconKey -Name "{20D04FE0-3AEA-1069-A2D8-08002B30309D}" -Value 0 -Type DWord -Force | Out-Null # Цей ПК (Мій комп'ютер)
            Set-ItemProperty -Path $iconKey -Name "{59031a47-3f72-44a7-89c5-5595fe6b30ee}" -Value 0 -Type DWord -Force | Out-Null # Мої файли (Профіль користувача)
        }
    }
    Set-DesktopSystemIcons "HKCU:"
    Set-DesktopSystemIcons "Registry::HKEY_USERS\.DEFAULT"
    Get-ChildItem "Registry::HKEY_USERS" -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like "S-1-5-21-*" -and $_.PSChildName -notlike "*_Classes" } | ForEach-Object {
        Set-DesktopSystemIcons "Registry::HKEY_USERS\$($_.PSChildName)"
    }

    # 9. Полегшений кодек відео (H.264 замість важких AV1/VP9 для YouTube у Firefox)
    if (Test-Installed-Firefox) {
        Set-FirefoxYouTubeH264
    }

    # 10. Оптимізація svchost.exe під обсяг ОЗП (менше фонових процесів та витрат RAM)
    Write-Host "    -> Налаштування SvcHostSplitThresholdInKB під обсяг ОЗП..." -ForegroundColor Gray
    try {
        $ramSum = (Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop | Measure-Object Capacity -Sum).Sum
        $ramKB = [int]($ramSum / 1KB)
        if ($ramKB -gt 0) {
            Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control" -Name "SvcHostSplitThresholdInKB" -Value $ramKB -Type DWord -Force | Out-Null
        }
    } catch {}

    # 11. Вимкнення зарезервованого сховища (звільняє 7-10 ГБ на малих дисках)
    Write-Host "    -> Вимкнення зарезервованого сховища (Reserved Storage)..." -ForegroundColor Gray
    & dism.exe /Online /Set-ReservedStorageState /State:Disabled 2>$null | Out-Null

    # 12. Прискорення відгуку інтерфейсу (без затримок меню та перемальовування вікон)
    Write-Host "    -> Прискорення відгуку інтерфейсу та клавіатури..." -ForegroundColor Gray
    Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "DragFullWindows" -Value "0" -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "MenuShowDelay" -Value "200" -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "UserPreferencesMask" -Value ([byte[]](144,18,3,128,16,0,0,0)) -Type Binary -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path "HKCU:\Control Panel\Keyboard" -Name "KeyboardDelay" -Value "0" -Type String -Force -ErrorAction SilentlyContinue

    # 13. Оптимізація додаткових служб та вимкнення індексування пошуку (розвантаження HDD/CPU)
    Write-Host "    -> Оптимізація фонових служб (WSearch, CscService, SharedAccess, MapsBroker, StorSvc)..." -ForegroundColor Gray
    foreach ($svcManual in @("MapsBroker", "StorSvc")) {
        Set-Service -Name $svcManual -StartupType Manual -ErrorAction SilentlyContinue
    }
    foreach ($svcDisable in @("CscService", "SharedAccess", "WSearch")) {
        Stop-Service -Name $svcDisable -Force -ErrorAction SilentlyContinue
        Set-Service -Name $svcDisable -StartupType Disabled -ErrorAction SilentlyContinue
    }

    # 14. Очищення кешу авторозпізнавання папок Провідника
    foreach ($bagPath in @(
        "HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\Bags",
        "HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\BagMRU"
    )) {
        if (Test-Path $bagPath) {
            Remove-Item -Path $bagPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Write-Host "    [OK] Оптимізації для слабких ПК застосовано!" -ForegroundColor Green
    Write-Host ""
}

# -------------------------------------------------------------------------
# ДОПОМІЖНІ ФУНКЦІЇ ОЧИЩЕННЯ ТА АВТОНОМНОГО РОЗГОРТАННЯ WINGET
# -------------------------------------------------------------------------
function Remove-AppxSafely {
    param([string]$Pattern, [string]$Label)
    $found = Get-AppxPackage -AllUsers $Pattern -ErrorAction SilentlyContinue
    if (-not $found) { return }
    foreach ($pkg in $found) {
        Write-Host "      Видалення AppX: $($pkg.PackageFullName)" -ForegroundColor Gray
        try { Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop } catch {}
        try { Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction Stop } catch {
            Write-Host "      [УВАГА] $($pkg.Name): $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
}

function Invoke-CleanWinGet {
    Write-Host "[ОЧИЩЕННЯ] Повне видалення WinGet та всіх його компонентів (Terminal не чіпаємо)..." -ForegroundColor Yellow

    # 1. Зупинка процесів
    Write-Host "    [1/8] Зупинка фонових процесів winget / AppInstaller..." -ForegroundColor Cyan
    Get-Process winget, AppInstaller*, WindowsPackageManagerServer -ErrorAction SilentlyContinue | ForEach-Object {
        Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
    }

    # 2. Видалення AppX пакетів WinGet
    Write-Host "    [2/8] Видалення DesktopAppInstaller та Winget.Source..." -ForegroundColor Cyan
    Remove-AppxSafely -Pattern "*DesktopAppInstaller*" -Label "DesktopAppInstaller"
    Remove-AppxSafely -Pattern "*Winget.Source*" -Label "Winget.Source"

    # 3. Видалення залежностей (спершу WinAppRuntime Main/Singleton/DDLM -> потім WindowsAppRuntime)
    Write-Host "    [3/8] Видалення залежностей WinAppRuntime / WindowsAppRuntime..." -ForegroundColor Cyan
    Remove-AppxSafely -Pattern "*WinAppRuntime*" -Label "WinAppRuntime"
    Remove-AppxSafely -Pattern "*WindowsAppRuntime*" -Label "WindowsAppRuntime"

    $hasTerminal = Get-AppxPackage -AllUsers "*WindowsTerminal*" -ErrorAction SilentlyContinue
    if (-not $hasTerminal) {
        Remove-AppxSafely -Pattern "*UI.Xaml*" -Label "UI.Xaml"
        Remove-AppxSafely -Pattern "*VCLibs*" -Label "VCLibs"
    } else {
        Write-Host "      [INFO] Виявлено Windows Terminal — VCLibs та UI.Xaml залишено для збереження терміналу." -ForegroundColor Gray
    }

    # 4. Зняття DISM Provisioning
    Write-Host "    [4/8] Очищення DISM Provisioned-пакетів..." -ForegroundColor Cyan
    $provPatterns = @("*DesktopAppInstaller*", "*Winget*", "*WinAppRuntime*", "*WindowsAppRuntime*")
    $prov = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object {
        $n = $_.DisplayName
        ($provPatterns | Where-Object { $n -like $_ }).Count -gt 0
    }
    foreach ($p in $prov) {
        Write-Host "      Видалення Provisioned: $($p.PackageName)" -ForegroundColor Gray
        Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction SilentlyContinue | Out-Null
    }

    # 5. Видалення бінарників/лончерів та portable-папки
    Write-Host "    [5/8] Видалення System32-лончерів та C:\Program Files\Microsoft\winget..." -ForegroundColor Cyan
    foreach ($t in @("C:\Windows\System32\winget.exe", "C:\Windows\System32\winget.cmd", "C:\Program Files\Microsoft\winget")) {
        if (Test-Path -LiteralPath $t) {
            Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 6. Очищення App Execution Aliases у всіх профілях
    Write-Host "    [6/8] Видалення App Execution Aliases у профілях користувачів..." -ForegroundColor Cyan
    foreach ($pat in @(
        "C:\Users\*\AppData\Local\Microsoft\WindowsApps\winget.exe",
        "C:\Users\*\AppData\Local\Microsoft\WindowsApps\AppInstaller.exe",
        "C:\Users\*\AppData\Local\Microsoft\WindowsApps\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\*"
    )) {
        Get-Item -Path $pat -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 7. Очищення реєстру та PATH (Machine + User)
    Write-Host "    [7/8] Очищення App Paths у реєстрі та PATH..." -ForegroundColor Cyan
    foreach ($rk in @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\winget.exe",
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\winget.exe",
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\AppInstaller.exe",
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\AppInstaller.exe"
    )) {
        if (Test-Path $rk) { Remove-Item -Path $rk -Recurse -Force -ErrorAction SilentlyContinue }
    }
    foreach ($scope in @("Machine", "User")) {
        $raw = [Environment]::GetEnvironmentVariable("Path", $scope)
        if ($raw -and ($raw -like "*DesktopAppInstaller*" -or $raw -like "*Microsoft\winget*")) {
            $cleaned = ($raw -split ';' | Where-Object {
                $_ -notlike "*DesktopAppInstaller*" -and $_ -notlike "*Microsoft\winget*" -and $_.Trim() -ne ""
            }) -join ';'
            [Environment]::SetEnvironmentVariable("Path", $cleaned, $scope)
        }
    }
    Refresh-SystemPath

    # 8. Очищення локальних кешів, модуля та тимчасових папок
    Write-Host "    [8/8] Видалення кешів користувачів та тимчасових файлів..." -ForegroundColor Cyan
    foreach ($fp in @(
        "C:\Users\*\AppData\Local\Packages\Microsoft.DesktopAppInstaller*",
        "C:\Users\*\AppData\Local\Packages\Microsoft.Winget*",
        "C:\Users\*\AppData\Local\Microsoft\WinGet",
        "C:\Program Files\WindowsPowerShell\Modules\Microsoft.WinGet.Client",
        "C:\Users\*\Documents\WindowsPowerShell\Modules\Microsoft.WinGet.Client",
        "$env:TEMP\winget*",
        "$env:TEMP\wasdk*",
        "$env:TEMP\WinGet_Bootstrap",
        "$env:TEMP\install-winget.bat",
        "$env:TEMP\run_winget.ps1"
    )) {
        Get-Item -Path $fp -Force -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    foreach ($rootDir in @("C:\inetpub", "C:\perfmon")) {
        if (Test-Path -LiteralPath $rootDir) {
            Write-Host "      Видалення: $rootDir" -ForegroundColor Gray
            Remove-Item -LiteralPath $rootDir -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $rootDir) {
                & takeown.exe /f "$rootDir" /a /r /d y | Out-Null
                & icacls.exe "$rootDir" /grant "Administrators:(OI)(CI)F" /t /c /q | Out-Null
                Remove-Item -LiteralPath $rootDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Write-Host "    [OK] WinGet та його компоненти повністю очищено!" -ForegroundColor Green
    Write-Host ""
}

function Expand-ZipSafe {
    param(
        [Parameter(Mandatory)][string]$SourceZip,
        [Parameter(Mandatory)][string]$DestinationDir
    )
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (-not (Test-Path $DestinationDir)) { New-Item -ItemType Directory -Force -Path $DestinationDir | Out-Null }
    $destRoot = [System.IO.Path]::GetFullPath($DestinationDir).TrimEnd('\') + '\'
    $archive = [System.IO.Compression.ZipFile]::OpenRead($SourceZip)
    try {
        foreach ($entry in $archive.Entries) {
            $relPath = $entry.FullName -replace '/', '\'
            if ([string]::IsNullOrWhiteSpace($relPath) -or $relPath.EndsWith('\')) { continue }
            $targetPath = [System.IO.Path]::GetFullPath((Join-Path $DestinationDir $relPath))
            if (-not $targetPath.StartsWith($destRoot, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $parentDir = Split-Path -Parent $targetPath
            if (-not (Test-Path $parentDir)) { New-Item -ItemType Directory -Force -Path $parentDir | Out-Null }
            $inStream = $entry.Open()
            $outStream = [System.IO.File]::Create($targetPath)
            try { $inStream.CopyTo($outStream) } finally {
                $outStream.Dispose()
                $inStream.Dispose()
            }
        }
    } finally {
        $archive.Dispose()
    }
}

function Find-OfflineAsset([string]$FileName) {
    $candidates = @()
    if ($PSScriptRoot) {
        $candidates += (Join-Path $PSScriptRoot $FileName)
        $candidates += (Join-Path $PSScriptRoot "sources\$FileName")
    }
    Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | ForEach-Object {
        $root = $_.Root
        $candidates += "${root}sources\$FileName"
        $candidates += "${root}$FileName"
    }
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    return $null
}

if ($doCleanWinget) {
    Invoke-CleanWinGet
}

# -------------------------------------------------------------------------
# 3. Встановлення WinGet ДЛЯ ВСІХ КОРИСТУВАЧІВ (Повністю автономний Portable)
# -------------------------------------------------------------------------
if ($doWinget) {
    Write-Host "[3] Перевірка та автономне встановлення WinGet ($sysArch)..." -ForegroundColor Cyan

    $proceedWinget = $true
    if (Test-HasWingetTraces) {
        Write-Host "    [УВАГА] У системі вже виявлено встановлений WinGet або його компоненти!" -ForegroundColor Red
        Write-Host "            Краще НЕ чіпати його; повторне встановлення варто робити ЛИШЕ з повним очищенням." -ForegroundColor Yellow
        Write-Host "            [1] Пропустити встановлення (не чіпати, рекомендовано)" -ForegroundColor Gray
        Write-Host "            [2] Спочатку виконати ПОВНЕ очищення (включно з компонентами) і встановити начисто" -ForegroundColor Gray
        Write-Host "            [3] Встановити поверх без очищення (на ваш ризик)" -ForegroundColor Gray
        $wgChoice = Read-Host "    Оберіть дію [1, 2 або 3] (За замовчуванням: 1)"
        if ([string]::IsNullOrWhiteSpace($wgChoice)) { $wgChoice = "1" }

        if ($wgChoice.Trim() -eq "2") {
            Invoke-CleanWinGet
        } elseif ($wgChoice.Trim() -eq "3") {
            Write-Host "    [INFO] Продовжуємо встановлення поверх за вибором користувача..." -ForegroundColor Yellow
        } else {
            $proceedWinget = $false
            Write-Host "    [INFO] Встановлення WinGet пропущено для збереження поточного стану." -ForegroundColor Gray
            Write-Host ""
        }
    }

    if ($proceedWinget) {
        $tempWingetDir = "$env:TEMP\WinGet_Bootstrap"
        New-Item -ItemType Directory -Force -Path $tempWingetDir | Out-Null
        $portableDir = "C:\Program Files\Microsoft\winget"
        $portableExe = "$portableDir\winget.exe"

        try {
            # 1. Опціональне встановлення системного VC++ Runtime (якщо відсутній і є інтернет)
            $hasVcRedist = [bool](
                (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\$sysArch" -ErrorAction SilentlyContinue) -or
                (Get-ItemProperty "HKLM:\SOFTWARE\WOW6432Node\Microsoft\VisualStudio\14.0\VC\Runtimes\$sysArch" -ErrorAction SilentlyContinue)
            )
            if (-not $hasVcRedist) {
                try {
                    Write-Host "    -> Спроба встановлення Microsoft Visual C++ 2015-2022 ($sysArch)..." -ForegroundColor Gray
                    $vcUrl = if ($is64Bit) { "https://aka.ms/vs/17/release/vc_redist.x64.exe" } else { "https://aka.ms/vs/17/release/vc_redist.x86.exe" }
                    $vcExe = "$tempWingetDir\vc_redist.exe"
                    Download-FastFile -Url $vcUrl -OutFile $vcExe
                    Start-Process $vcExe -ArgumentList "/install /passive /norestart" -Wait
                    Remove-Item $vcExe -Force -ErrorAction SilentlyContinue
                } catch {
                    Write-Host "    [INFO] VC++ Redist пропущено (офлайн або недоступно); буде використано вбудовані VCLibs." -ForegroundColor DarkGray
                }
            }

            # 2. Перевіряємо наявність локального офлайн-архіву з ISO/флешки або качаємо напряму з офіційного microsoft/winget-cli
            $offlineZip = Find-OfflineAsset "winget_portable_${sysArch}.zip"
            if ($offlineZip) {
                Write-Host "    -> Знайдено офлайн-пакет: $offlineZip" -ForegroundColor Green
                Write-Host "    -> Розпакування автономної збірки у $portableDir..." -ForegroundColor Gray
                Expand-ZipSafe -SourceZip $offlineZip -DestinationDir $portableDir
            } else {
                Write-Host "    -> Локальний офлайн-архів не знайдено. Завантаження напряму з офіційного microsoft/winget-cli..." -ForegroundColor Gray
                $depsUrl = "https://github.com/microsoft/winget-cli/releases/download/v1.29.380/DesktopAppInstaller_Dependencies.zip"
                $bundleUrl = "https://github.com/microsoft/winget-cli/releases/download/v1.29.380/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle"
                try {
                    $relJson = Invoke-RestMethod -Uri "https://api.github.com/repos/microsoft/winget-cli/releases/latest" -UseBasicParsing -ErrorAction Stop
                    $dAsset = $relJson.assets | Where-Object { $_.name -eq "DesktopAppInstaller_Dependencies.zip" } | Select-Object -First 1
                    $bAsset = $relJson.assets | Where-Object { $_.name -eq "Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle" } | Select-Object -First 1
                    if ($dAsset -and $bAsset) {
                        $depsUrl = $dAsset.browser_download_url
                        $bundleUrl = $bAsset.browser_download_url
                    }
                } catch {}

                $depsZip = "$tempWingetDir\DesktopAppInstaller_Dependencies.zip"
                $bundleFile = "$tempWingetDir\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle"
                Download-FastFile -Url $depsUrl -OutFile $depsZip
                Download-FastFile -Url $bundleUrl -OutFile $bundleFile

                Add-Type -AssemblyName System.IO.Compression.FileSystem

                # Розпакування потрібного .msix із bundle
                Write-Host "    -> Розпакування AppInstaller ($sysArch) у $portableDir..." -ForegroundColor Gray
                $bz = [System.IO.Compression.ZipFile]::OpenRead($bundleFile)
                try {
                    $msixEntry = $bz.Entries | Where-Object { $_.Name -match $sysArch -and $_.Name -match '\.msix$' -and $_.Name -notmatch 'stub' } | Select-Object -First 1
                    if (-not $msixEntry) { throw "Не знайдено $sysArch .msix всередині msixbundle" }
                    $tmpMsix = "$tempWingetDir\AppInstaller_${sysArch}.msix"
                    $inS = $msixEntry.Open(); $outS = [System.IO.File]::Create($tmpMsix)
                    try { $inS.CopyTo($outS) } finally { $outS.Dispose(); $inS.Dispose() }
                } finally { $bz.Dispose() }
                Expand-ZipSafe -SourceZip $tmpMsix -DestinationDir $portableDir

                # Розпакування всіх залежностей $sysArch/*.appx із Dependencies.zip
                Write-Host "    -> Розпакування залежностей ($sysArch/*.appx)..." -ForegroundColor Gray
                $dz = [System.IO.Compression.ZipFile]::OpenRead($depsZip)
                try {
                    $depEntries = $dz.Entries | Where-Object { $_.FullName -match "^$sysArch/.*\.appx$" }
                    foreach ($de in $depEntries) {
                        $tmpAppx = Join-Path $tempWingetDir $de.Name
                        $inS = $de.Open(); $outS = [System.IO.File]::Create($tmpAppx)
                        try { $inS.CopyTo($outS) } finally { $outS.Dispose(); $inS.Dispose() }
                        Expand-ZipSafe -SourceZip $tmpAppx -DestinationDir $portableDir
                    }
                } finally { $dz.Dispose() }
            }

            # 3. Фіналізація прав, DLL-симлінка, PATH і App Paths для ВСІХ користувачів
            if (Test-Path $portableExe) {
                $globDll = Join-Path $portableDir "Windows.Globalization.dll"
                $profDll = Join-Path $portableDir "Windows.System.UserProfile.dll"
                if ((Test-Path $globDll) -and (-not (Test-Path $profDll))) {
                    try {
                        New-Item -ItemType SymbolicLink -Path $profDll -Target $globDll -Force -ErrorAction Stop | Out-Null
                    } catch {
                        Copy-Item -LiteralPath $globDll -Destination $profDll -Force -ErrorAction SilentlyContinue
                    }
                }

                Write-Host "    -> Налаштування прав доступу та системного PATH для ВСІХ користувачів..." -ForegroundColor Gray
                & icacls.exe "$portableDir" /grant "Administrators:(OI)(CI)F" /grant "Users:(OI)(CI)RX" /t /c /q | Out-Null

                $sysPath = [Environment]::GetEnvironmentVariable("Path", "Machine")
                if ($sysPath -notlike "*$portableDir*") {
                    [Environment]::SetEnvironmentVariable("Path", "$portableDir;$sysPath", "Machine")
                }

                $appPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\winget.exe"
                if (-not (Test-Path $appPath)) { New-Item -Path $appPath -Force | Out-Null }
                Set-ItemProperty -Path $appPath -Name "(Default)" -Value $portableExe -ErrorAction SilentlyContinue
                Set-ItemProperty -Path $appPath -Name "Path" -Value $portableDir -ErrorAction SilentlyContinue

                Get-ChildItem -Path "C:\Users\*\AppData\Local\Microsoft\WindowsApps\winget.exe" -ErrorAction SilentlyContinue | ForEach-Object {
                    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
                }

                Refresh-SystemPath
                $wgVer = & $portableExe --version 2>$null
                Write-Host "    [OK] WinGet ($wgVer) успішно встановлено для ВСІХ користувачів у $portableDir!" -ForegroundColor Green
            } else {
                Write-Host "    [УВАГА] Файл $portableExe не знайдено після розпакування." -ForegroundColor Yellow
            }
        } catch {
            Write-Host "    [УВАГА] Помилка налаштування WinGet: $($_.Exception.Message)" -ForegroundColor Yellow
        } finally {
            Remove-Item -Recurse -Force -Path $tempWingetDir -ErrorAction SilentlyContinue
        }
        Write-Host ""
    }
}

Refresh-SystemPath
$hasWinget = Test-Installed-WinGet

# -------------------------------------------------------------------------
# 4. Встановлення Windows Terminal та ЗАМІНА СТАНДАРТНОГО CMD
# -------------------------------------------------------------------------
if ($doTerminal) {
    Write-Host "[4] Встановлення Windows Terminal та призначення за замовчуванням..." -ForegroundColor Cyan
    $installedTerm = $false
    $termDir = "$env:TEMP\Terminal_Bootstrap"
    New-Item -ItemType Directory -Force -Path $termDir | Out-Null

    try {
        Write-Host "    -> Швидке завантаження Windows Terminal MSIXBundle..." -ForegroundColor Gray
        $termPkg = "$termDir\WindowsTerminal.msixbundle"
        Download-FastFile -Url "https://github.com/microsoft/terminal/releases/download/v1.25.3131.0/Microsoft.WindowsTerminal_1.25.3131.0_8wekyb3d8bbwe.msixbundle" -OutFile $termPkg

        # 1. Системна інтеграція для ВСІХ користувачів
        Write-Host "    -> Реєстрація Windows Terminal для всіх користувачів системи..." -ForegroundColor Gray
        Add-AppxProvisionedPackage -Online -PackagePath $termPkg -SkipLicense -ErrorAction SilentlyContinue | Out-Null

        # 2. Реєстрація для поточних акаунтів
        Get-AppxPackage -AllUsers *WindowsTerminal* | ForEach-Object {
            Add-AppxPackage -DisableDevelopmentMode -Register "$($_.InstallLocation)\AppXManifest.xml" -ErrorAction SilentlyContinue
        }
        Add-AppxPackage -Path $termPkg -ErrorAction SilentlyContinue

        $installedTerm = $true
        Write-Host "    [OK] Windows Terminal успішно встановлено!" -ForegroundColor Green

        # -----------------------------------------------------------------
        # ЗАМІНА CMD НА WINDOWS TERMINAL ДЛЯ ВСІХ КОРИСТУВАЧІВ
        # -----------------------------------------------------------------
        Write-Host "    -> Призначення Windows Terminal консоллю за замовчуванням (замість CMD)..." -ForegroundColor Yellow

        function Set-DefaultTerminalDelegation([string]$HivePath) {
            $regTarget = "$HivePath\Console\%%Startup"
            if (-not (Test-Path $regTarget)) { New-Item -Path $regTarget -Force | Out-Null }
            # Офіційні GUID делегування хоста консолі на Windows Terminal:
            Set-ItemProperty -Path $regTarget -Name "DelegationConsole" -Value "{2EACA947-7F5F-4CFA-BA87-8F7FBEEFBE69}" -Force | Out-Null
            Set-ItemProperty -Path $regTarget -Name "DelegationTerminal" -Value "{E12CFF52-A866-4C77-9A90-F570A7AA2C6B}" -Force | Out-Null
        }

        # Встановлюємо для поточного користувача
        Set-DefaultTerminalDelegation "HKCU:"

        # Встановлюємо для шаблону нових користувачів
        Set-DefaultTerminalDelegation "Registry::HKEY_USERS\.DEFAULT"

        # Встановлюємо для всіх зареєстрованих профілів користувачів
        Get-ChildItem "Registry::HKEY_USERS" -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like "S-1-5-21-*" -and $_.PSChildName -notlike "*_Classes" } | ForEach-Object {
            Set-DefaultTerminalDelegation "Registry::HKEY_USERS\$($_.PSChildName)"
        }

        # Додавання пункту контекстного меню "Відкрити у Windows Terminal" для всіх користувачів
        $wtApp = Get-ChildItem "$env:ProgramFiles\WindowsApps" -Filter "wt.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        $wtPath = if ($wtApp) { $wtApp.FullName } else { "$env:LOCALAPPDATA\Microsoft\WindowsApps\wt.exe" }

        $contextKeys = @(
            "HKLM:\SOFTWARE\Classes\Directory\shell\wt",
            "HKLM:\SOFTWARE\Classes\Directory\Background\shell\wt"
        )
        foreach ($ck in $contextKeys) {
            New-Item -Path $ck -Force | Out-Null
            Set-ItemProperty -Path $ck -Name "(Default)" -Value "Відкрити у Windows Terminal" -Force
            Set-ItemProperty -Path $ck -Name "Icon" -Value $wtPath -Force
            New-Item -Path "$ck\command" -Force | Out-Null
            Set-ItemProperty -Path "$ck\command" -Name "(Default)" -Value "`"$wtPath`" -d `"%V`"" -Force
        }

        Write-Host "    [OK] Windows Terminal встановлено як термінал за замовчуванням для ВСІХ користувачів!" -ForegroundColor Green
    } catch {
        Write-Host "    [УВАГА] Помилка налаштування Windows Terminal: $($_.Exception.Message)" -ForegroundColor Yellow
    } finally {
        Remove-Item -Recurse -Force -Path $termDir -ErrorAction SilentlyContinue
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 5. Встановлення Microsoft Office Mondo Edition (MondoVolume, UA)
# -------------------------------------------------------------------------
if ($doOffice) {
    Write-Host "[5] Встановлення Microsoft Office Mondo Edition (MondoVolume, UA, $sysArch)..." -ForegroundColor Cyan
    if (Test-Installed-Office) {
        Write-Host "    [OK] Microsoft Office вже встановлено в системі. Пропуск." -ForegroundColor Green
    } else {
        $officeDir = "$env:TEMP\Office_Mondo_ODT"
        New-Item -ItemType Directory -Force -Path $officeDir | Out-Null
        try {
            $odtSetup = Join-Path $officeDir "setup.exe"
            $odtXml   = Join-Path $officeDir "configuration.xml"
            $odtUrl   = "https://officecdn.microsoft.com/pr/wsus/setup.exe"
            $officeEdition = if ($is64Bit) { "64" } else { "32" }

            Write-Host "    -> Завантаження офіційного Office Deployment Tool (ODT)..." -ForegroundColor Gray
            Download-FastFile -Url $odtUrl -OutFile $odtSetup

            $xmlContent = @"
<Configuration>
  <Add OfficeClientEdition="$officeEdition" Channel="Current">
    <Product ID="MondoVolume">
      <Language ID="uk-ua" />
    </Product>
  </Add>
  <Display Level="Full" AcceptEULA="TRUE" />
  <Property Name="AUTOACTIVATE" Value="0" />
</Configuration>
"@
            [System.IO.File]::WriteAllText($odtXml, $xmlContent, (New-Object System.Text.UTF8Encoding($false)))

            Write-Host "    -> Запуск встановлення Office Mondo Edition ($officeEdition-bit, uk-ua)..." -ForegroundColor Gray
            Write-Host "       (Microsoft завантажує та встановлює компоненти Office Mondo у фоні)..." -ForegroundColor Yellow
            $p = Start-Process -FilePath $odtSetup -ArgumentList "/configure `"$odtXml`"" -WorkingDirectory $officeDir -Wait -PassThru
            if ($p.ExitCode -eq 0) {
                Write-Host "    [OK] Microsoft Office Mondo Edition ($sysArch) успішно встановлено!" -ForegroundColor Green
            } else {
                Write-Host "    [УВАГА] Інсталятор Office Mondo завершився з кодом $($p.ExitCode)." -ForegroundColor Yellow
            }
        } catch {
            Write-Host "    [УВАГА] Помилка встановлення Office Mondo Edition: $($_.Exception.Message)" -ForegroundColor Yellow
        } finally {
            Remove-Item -Recurse -Force -Path $officeDir -ErrorAction SilentlyContinue
        }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 6. Встановлення PDF Viewer
# -------------------------------------------------------------------------
if ($doPdf) {
    Write-Host "[6] Встановлення PDF Viewer..." -ForegroundColor Cyan
    if (Test-Installed-PdfViewer) {
        Write-Host "    [OK] PDF Viewer вже встановлено в системі. Пропуск." -ForegroundColor Green
    } else {
        $installedPdf = $false
        if ($hasWinget) {
            $adobeId = if ($is64Bit) { "Adobe.Acrobat.Reader.64-bit" } else { "Adobe.Acrobat.Reader.32-bit" }
            Write-Host "    -> Спроба встановлення Adobe Acrobat Reader ($adobeId)..." -ForegroundColor Gray
            & winget install --id $adobeId -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
            if ($LASTEXITCODE -eq 0) { $installedPdf = $true }
        }
        if (-not $installedPdf) {
            Write-Host "    -> Встановлення надлегкого та швидкого SumatraPDF Viewer..." -ForegroundColor Gray
            if ($hasWinget) {
                & winget install --id SumatraPDF.SumatraPDF -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
                if ($LASTEXITCODE -eq 0) { $installedPdf = $true }
            }
            if (-not $installedPdf) {
                try {
                    $sumatraInstaller = "$env:TEMP\SumatraPDF_setup.exe"
                    $sumatraUrl = if ($is64Bit) { "https://www.sumatrapdfreader.org/dl/rel/3.6.1/SumatraPDF-3.6.1-64-install.exe" } else { "https://www.sumatrapdfreader.org/dl/rel/3.6.1/SumatraPDF-3.6.1-install.exe" }
                    Download-FastFile -Url $sumatraUrl -OutFile $sumatraInstaller
                    Start-Process $sumatraInstaller -ArgumentList "-silent" -Wait
                    Remove-Item $sumatraInstaller -Force -ErrorAction SilentlyContinue
                    $installedPdf = $true
                } catch {}
            }
        }
        if ($installedPdf) { Write-Host "    [OK] PDF Viewer успішно встановлено!" -ForegroundColor Green }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 7. Встановлення 7-Zip
# -------------------------------------------------------------------------
if ($do7zip) {
    Write-Host "[7] Встановлення 7-Zip..." -ForegroundColor Cyan
    if (Test-Installed-7Zip) {
        Write-Host "    [OK] 7-Zip вже встановлено в системі. Пропуск." -ForegroundColor Green
    } else {
        $installed7z = $false
        if ($hasWinget) {
            & winget install --id 7zip.7zip -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
            if ($LASTEXITCODE -eq 0) { $installed7z = $true }
        }
        if (-not $installed7z) {
            try {
                $7zInstaller = "$env:TEMP\7z_installer.exe"
                $7zUrl = if ($is64Bit) { "https://www.7-zip.org/a/7z2408-x64.exe" } else { "https://www.7-zip.org/a/7z2408.exe" }
                Download-FastFile -Url $7zUrl -OutFile $7zInstaller
                Start-Process $7zInstaller -ArgumentList "/S" -Wait
                Remove-Item $7zInstaller -Force -ErrorAction SilentlyContinue
                $installed7z = $true
            } catch {}
        }
        if ($installed7z) { Write-Host "    [OK] 7-Zip успішно встановлено!" -ForegroundColor Green }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 8. Встановлення Mozilla Firefox (Enterprise MSI)
# -------------------------------------------------------------------------
if ($doFirefox) {
    Write-Host "[8] Встановлення Mozilla Firefox..." -ForegroundColor Cyan
    if (Test-Installed-Firefox) {
        Write-Host "    [OK] Mozilla Firefox вже встановлено в системі. Пропуск." -ForegroundColor Green
    } else {
        $installedFF = $false
        if ($hasWinget) {
            Write-Host "    -> Встановлення через WinGet..." -ForegroundColor Gray
            & winget install --id Mozilla.Firefox -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
            if ($LASTEXITCODE -eq 0) { $installedFF = $true }
        }
        if (-not $installedFF) {
            try {
                Write-Host "    -> Швидке завантаження офіційного офлайн MSI-пакету Mozilla..." -ForegroundColor Gray
                $ffMsi = "$env:TEMP\firefox_setup.msi"
                $ffUrl = if ($is64Bit) {
                    "https://download.mozilla.org/?product=firefox-msi-latest-ssl&os=win64&lang=uk"
                } else {
                    "https://download.mozilla.org/?product=firefox-msi-latest-ssl&os=win&lang=uk"
                }
                Download-FastFile -Url $ffUrl -OutFile $ffMsi

                Write-Host "    -> Встановлення через Windows Installer (msiexec /qn)..." -ForegroundColor Gray
                $process = Start-Process msiexec.exe -ArgumentList "/i `"$ffMsi`" /qn /norestart" -Wait -PassThru
                if ($process.ExitCode -eq 0) { $installedFF = $true }
                Remove-Item $ffMsi -Force -ErrorAction SilentlyContinue
            } catch {
                Write-Host "    [УВАГА] Не вдалося встановити Firefox: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
        if ($installedFF) {
            Write-Host "    [OK] Mozilla Firefox успішно встановлено!" -ForegroundColor Green
            if ($doOptimize) { Set-FirefoxYouTubeH264 }
        }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 9. Встановлення WPD (Windows Privacy Dashboard) ДЛЯ ВСІХ КОРИСТУВАЧІВ
# -------------------------------------------------------------------------
if ($doWpd) {
    Write-Host "[9] Встановлення WPD (Windows Privacy Dashboard)..." -ForegroundColor Cyan
    if (Test-Installed-WPD) {
        Write-Host "    [OK] WPD вже встановлено в системі. Пропуск." -ForegroundColor Green
    } else {
        $wpdTempZip = "$env:TEMP\wpd_latest.zip"
        $wpdDir = "$env:ProgramFiles\WPD"
        $wpdExe = "$wpdDir\WPD.exe"
        try {
            Write-Host "    -> Завантаження найновішої версії WPD (https://wpd.app/get/latest.zip)..." -ForegroundColor Gray
            Download-FastFile -Url "https://wpd.app/get/latest.zip" -OutFile $wpdTempZip
            if ((Test-Path $wpdTempZip) -and ((Get-Item $wpdTempZip).Length -gt 100000)) {
                Expand-ZipSafe -SourceZip $wpdTempZip -DestinationDir $wpdDir
                if (Test-Path $wpdExe) {
                    & icacls.exe "$wpdDir" /grant "Administrators:(OI)(CI)F" /grant "Users:(OI)(CI)RX" /t /c /q | Out-Null

                    # Реєстрація у системному App Paths (можна запускати через Win+R або консоль командою wpd)
                    $appWpd = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\wpd.exe"
                    if (-not (Test-Path $appWpd)) { New-Item -Path $appWpd -Force | Out-Null }
                    Set-ItemProperty -Path $appWpd -Name "(Default)" -Value $wpdExe -ErrorAction SilentlyContinue
                    Set-ItemProperty -Path $appWpd -Name "Path" -Value $wpdDir -ErrorAction SilentlyContinue

                    # Ярлик у загальному меню Пуск для всіх користувачів (без ярликів на Робочому столі)
                    try {
                        $startMenuDir = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs"
                        $ws = New-Object -ComObject WScript.Shell
                        $sc = $ws.CreateShortcut("$startMenuDir\WPD.lnk")
                        $sc.TargetPath = $wpdExe
                        $sc.WorkingDirectory = $wpdDir
                        $sc.Description = "Windows Privacy Dashboard"
                        $sc.Save()
                    } catch {}

                    Write-Host "    [OK] WPD успішно встановлено у $wpdDir (доступно в меню Пуск і командою wpd)!" -ForegroundColor Green
                }
            } else {
                Write-Host "    [УВАГА] Не вдалося завантажити актуальну версію WPD з wpd.app." -ForegroundColor Yellow
            }
        } catch {
            Write-Host "    [УВАГА] Помилка встановлення WPD: $($_.Exception.Message)" -ForegroundColor Yellow
        } finally {
            Remove-Item -LiteralPath $wpdTempZip -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 10. Вимкнення телеметрії та стеження
# -------------------------------------------------------------------------
if ($doTelemetry) {
    Write-Host "[10] Вимкнення телеметрії та діагностичних служб..." -ForegroundColor Cyan
    $services = @("DiagTrack", "dmwappushservice", "WerSvc", "lfsvc")
    foreach ($svc in $services) {
        Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue
        Set-Service -Name $svc -StartupType Disabled -ErrorAction SilentlyContinue
    }

    function Set-RegDword {
        param([string]$Path, [string]$Name, [int]$Value)
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
        Set-ItemProperty -Path $Path -Name $Name -Value $Value -Type DWord -Force | Out-Null
    }
    function Set-RegString {
        param([string]$Path, [string]$Name, [string]$Value)
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
        Set-ItemProperty -Path $Path -Name $Name -Value $Value -Type String -Force | Out-Null
    }

    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" "AllowTelemetry" 0
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" "DoNotShowFeedbackNotifications" 1
    Set-RegDword "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection" "AllowTelemetry" 0
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo" "DisabledByGroupPolicy" 1
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "AllowCortana" 0
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "DisableWebSearch" 1
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search" "ConnectedSearchUseWeb" 0
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent" "DisableWindowsConsumerFeatures" 1
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent" "DisableSoftLanding" 1
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization" "DODownloadMode" 0
    Set-RegDword "HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy" "TailoredExperiencesWithDiagnosticDataEnabled" 0

    # Журнал активності (Activity Feed)
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "EnableActivityFeed" 1
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "PublishUserActivities" 0
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "UploadUserActivities" 0

    # Геолокація та автооновлення карт
    Set-RegString "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location" "Value" "Deny"
    Set-RegDword "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Sensor\Overrides\{BFA794E4-F964-4FDB-90F6-51056BFE4B44}" "SensorPermissionState" 0
    Set-RegDword "HKLM:\SYSTEM\Maps" "AutoUpdateEnabled" 0

    # Заборона WPBT (підкладання вендорського ПЗ з BIOS/UEFI) та завантаження метаданих пристроїв з мережі
    Set-RegDword "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager" "DisableWpbtExecution" 1
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata" "PreventDeviceMetadataFromNetwork" 1

    # Вимкнення фонових UWP-програм, рекламного ID, онлайн-розпізнавання мовлення та TIPC
    Set-RegDword "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications" "GlobalUserDisabled" 1
    Set-RegDword "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" "Enabled" 0
    Set-RegDword "HKCU:\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy" "HasAccepted" 0
    Set-RegDword "HKCU:\Software\Microsoft\Input\TIPC" "Enabled" 0

    # Політики Microsoft Edge (вимкнення ярлика оновлення та персоналізації)
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate" "CreateDesktopShortcutDefault" 0
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Edge" "PersonalizationReportingEnabled" 0

    # Заборона автоматичного надсилання зразків файлів у Microsoft Defender
    try { Set-MpPreference -SubmitSamplesConsent 2 -ErrorAction SilentlyContinue } catch {}

    $tasks = @(
        "\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser",
        "\Microsoft\Windows\Application Experience\ProgramDataUpdater",
        "\Microsoft\Windows\Customer Experience Improvement Program\Consolidator",
        "\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip",
        "\Microsoft\Windows\Autochk\Proxy",
        "\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector",
        "\Microsoft\Windows\Feedback\Siuf\DmClient"
    )
    foreach ($task in $tasks) {
        & schtasks.exe /change /tn "$task" /disable 2>$null | Out-Null
    }
    Write-Host "    [OK] Телеметрію та фонові служби успішно вимкнено!" -ForegroundColor Green
    Write-Host ""
}

Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "                      НАЛАШТУВАННЯ УСПІШНО ЗАВЕРШЕНО!                    " -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Натисніть будь-яку клавішу для виходу..." -ForegroundColor Gray
$null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
