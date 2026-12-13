# =========================================================================
# Interactive configuration and optimization script for Windows 10 LTSC 2021
# Supports x86 (32-bit) and x64 (64-bit)
# Deployment FOR ALL USERS (All Users / Provisioned Packages)
# Components (WinGet, Terminal, apps) are installed after the OS setup, mostly through WinGet
# Fast downloads through curl.exe and .NET WebClient
# =========================================================================

# 1. Check administrator rights and self-elevate
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "[!] Administrator rights are required. Requesting elevation..." -ForegroundColor Yellow
    Start-Process powershell.exe -ArgumentList ("-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"") -Verb RunAs
    exit
}

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# Speed up network operations in PowerShell (turns off the slow progress bar)
$ProgressPreference = 'SilentlyContinue'
try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls13
} catch {}

# Fast file download (curl.exe -> .NET WebClient -> WebRequest)
function Download-FastFile {
    param(
        [Parameter(Mandatory=$true)][string]$Url,
        [Parameter(Mandatory=$true)][string]$OutFile
    )
    $parent = Split-Path -Parent $OutFile
    if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }

    # 1. Try the native, fast curl.exe
    $curlPath = "$env:SystemRoot\System32\curl.exe"
    if (Test-Path $curlPath) {
        & $curlPath -s -L "$Url" -o "$OutFile"
        if ($LASTEXITCODE -eq 0 -and (Test-Path $OutFile) -and ((Get-Item $OutFile).Length -gt 0)) {
            return
        }
    }

    # 2. Try the system .NET WebClient
    try {
        $client = New-Object System.Net.WebClient
        $client.Headers.Add('User-Agent', 'Mozilla/5.0')
        $client.DownloadFile($Url, $OutFile)
        if ((Test-Path $OutFile) -and ((Get-Item $OutFile).Length -gt 0)) {
            return
        }
    } catch {}

    # 3. Fallback: WebRequest
    Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing
}

# -------------------------------------------------------------------------
# DETECTION OF ALREADY INSTALLED APPS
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

function Get-WinGetExe {
    # Only the real WinGet from the App Installer package (alias in WindowsApps); the old portable copy in Program Files does not count
    $alias = "$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe"
    if (Test-Path $alias) { return $alias }
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue | Where-Object { $_.Source -notlike "*\Program Files\Microsoft\winget\*" } | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

function Test-Installed-WinGet {
    $exe = Get-WinGetExe
    if (-not $exe) { return $false }
    try {
        $v = & $exe --version 2>$null
        return ($LASTEXITCODE -eq 0 -and [bool]$v)
    } catch { return $false }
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

# Detect the architecture of the installed system
$is64Bit = [Environment]::Is64BitOperatingSystem
$sysArch = if ($is64Bit) { "x64" } else { "x86" }

$Host.UI.RawUI.WindowTitle = "Windows 10 LTSC setup and optimization ($sysArch)"

# Initial system scan
$status7z       = Test-Installed-7Zip
$statusFirefox  = Test-Installed-Firefox
$statusOffice   = Test-Installed-Office
$statusPdf      = Test-Installed-PdfViewer
$statusTerminal = Test-Installed-Terminal
$statusWinget   = Test-Installed-WinGet
$statusWpd      = Test-Installed-WPD

function Get-StatusLabel([bool]$installed) {
    if ($installed) { return "[INSTALLED]" } else { "[MISSING]" }
}

Clear-Host
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "      WINDOWS 10 LTSC 2021 SETUP AND OPTIMIZATION ($sysArch)" -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "Current component status (for all users):" -ForegroundColor White
Write-Host " - WinGet          : $(Get-StatusLabel $statusWinget)" -ForegroundColor $(if ($statusWinget) { "Green" } else { "DarkGray" })
Write-Host " - 7-Zip           : $(Get-StatusLabel $status7z)" -ForegroundColor $(if ($status7z) { "Green" } else { "DarkGray" })
Write-Host " - Mozilla Firefox : $(Get-StatusLabel $statusFirefox)" -ForegroundColor $(if ($statusFirefox) { "Green" } else { "DarkGray" })
Write-Host " - Office 2024     : $(Get-StatusLabel $statusOffice)" -ForegroundColor $(if ($statusOffice) { "Green" } else { "DarkGray" })
Write-Host " - PDF Viewer      : $(Get-StatusLabel $statusPdf)" -ForegroundColor $(if ($statusPdf) { "Green" } else { "DarkGray" })
Write-Host " - Windows Terminal: $(Get-StatusLabel $statusTerminal)" -ForegroundColor $(if ($statusTerminal) { "Green" } else { "DarkGray" })
Write-Host " - WPD (Privacy)   : $(Get-StatusLabel $statusWpd)" -ForegroundColor $(if ($statusWpd) { "Green" } else { "DarkGray" })
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Choose a mode:" -ForegroundColor White
Write-Host " [1] Automatic setup (optimization, drivers, WinGet, runtimes, Terminal; Office and apps optional)" -ForegroundColor Yellow
Write-Host " [2] Interactive (choose every item yourself)" -ForegroundColor Gray
Write-Host " [3] Only optimization for low-end PCs (no software installed)" -ForegroundColor Gray
Write-Host " [4] Only install WinGet (+ Store components: VCLibs, UI.Xaml, WindowsAppRuntime)" -ForegroundColor Gray
Write-Host " [5] Completely remove WinGet and all its components (Terminal is kept)" -ForegroundColor Gray
Write-Host ""

$modeChoice = Read-Host "Enter the mode number [1, 2, 3, 4 or 5] (default: 1)"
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

# Component selection logic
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
$doRuntimes    = $false
$doLightApps   = @()
$doWuDrivers   = $false

# Light replacements for apps LTSC lacks (interactive mode only)
$lightApps = @(
    @{ Id = "IrfanSkiljan.IrfanView"; Name = "IrfanView (image viewer instead of Photos)" },
    @{ Id = "clsid2.mpc-hc";          Name = "MPC-HC (video player with hardware decoding)" },
    @{ Id = "voidtools.Everything";   Name = "Everything (instant file search without a heavy index)" },
    @{ Id = "Notepad++.Notepad++";    Name = "Notepad++ (text editor)" }
)

if ($modeChoice -eq "1") {
    $doOptimize  = $true
    $doWuDrivers = $true
    $doWinget    = (-not $statusWinget)   # WinGet first: Terminal and apps are installed through it
    $doRuntimes  = $true
    $doTerminal  = (-not $statusTerminal)
    $doTelemetry = $true

    # Optional apps: never installed silently, each one is offered (already installed ones are skipped)
    Write-Host ""
    Write-Host "--- Additional apps (optional) ---" -ForegroundColor Cyan
    if (-not $statusOffice)  { $doOffice  = Ask-User "Install Microsoft Office LTSC 2024 Professional Plus (UA)?" $false }
    if (-not $statusPdf)     { $doPdf     = Ask-User "Install a PDF viewer?" $true }
    if (-not $status7z)      { $do7zip    = Ask-User "Install 7-Zip?" $true }
    if (-not $statusFirefox) { $doFirefox = Ask-User "Install Mozilla Firefox?" $true }
    if (-not $statusWpd)     { $doWpd     = Ask-User "Install WPD (Windows Privacy Dashboard)?" $false }
    foreach ($la in $lightApps) {
        if (Ask-User "Install $($la.Name)?" $false) { $doLightApps += $la }
    }
} elseif ($modeChoice -eq "3") {
    $doOptimize  = $true
    $doWuDrivers = $true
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
    Write-Host "--- Interactive setup of each component ---" -ForegroundColor Cyan
    $doOptimize  = Ask-User "1. Apply optimizations for this hardware (SSD/HDD, RAM, power, Compact OS, Edge, VisualFX)?" $true

    $doWinget    = Ask-User "2. Install WinGet (needed to install Terminal and apps)? $(Get-StatusLabel $statusWinget)" (-not $statusWinget)

    $doRuntimes  = Ask-User "2a. Install runtimes (VC++ 2015-2022, .NET 10, WebView2, DirectX, PowerShell 7)?" $true

    $defTerm = (-not $statusTerminal)
    $doTerminal  = Ask-User "3. Install Windows Terminal? $(Get-StatusLabel $statusTerminal)" $defTerm

    $defOffice = (-not $statusOffice)
    $doOffice    = Ask-User "4. Install Microsoft Office LTSC 2024 Professional Plus (UA)? $(Get-StatusLabel $statusOffice)" $false

    $defPdf = (-not $statusPdf)
    $doPdf       = Ask-User "5. Install a PDF viewer? $(Get-StatusLabel $statusPdf)" $defPdf

    $def7z = (-not $status7z)
    $do7zip      = Ask-User "6. Install 7-Zip? $(Get-StatusLabel $status7z)" $def7z

    $defFf = (-not $statusFirefox)
    $doFirefox   = Ask-User "7. Install Mozilla Firefox? $(Get-StatusLabel $statusFirefox)" $defFf

    $defWpd = (-not $statusWpd)
    $doWpd       = Ask-User "8. Install WPD (Windows Privacy Dashboard: telemetry and components)? $(Get-StatusLabel $statusWpd)" $defWpd

    Write-Host "8a. Light apps instead of the ones LTSC lacks (through WinGet):" -ForegroundColor Cyan
    foreach ($la in $lightApps) {
        if (Ask-User "    - $($la.Name)?" $true) { $doLightApps += $la }
    }

    $doWuDrivers = Ask-User "9a. Find and install missing drivers from Windows Update now?" $true

    $doTelemetry = Ask-User "9. Turn off telemetry and background tracking completely?" $true
}

Write-Host ""
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "                          STARTING" -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host ""

# -------------------------------------------------------------------------
# 1. Enable .NET Framework 3.5
# -------------------------------------------------------------------------
if ($doNetFx3) {
    Write-Host "[1] Checking .NET Framework 3.5..." -ForegroundColor Cyan
    try {
        $net35 = Get-WindowsOptionalFeature -Online -FeatureName "NetFx3" -ErrorAction SilentlyContinue
        if ($net35.State -eq "Enabled") {
            Write-Host "    [OK] .NET Framework 3.5 is already enabled." -ForegroundColor Green
        } else {
            # Source: sources\sxs of the installation ISO/stick (if attached), otherwise Windows Update
            $sxs = Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
                ForEach-Object { Join-Path $_.Root "sources\sxs" } |
                Where-Object { Test-Path (Join-Path $_ "*netfx3*.cab") } | Select-Object -First 1
            if ($sxs) {
                Write-Host "    -> Enabling .NET Framework 3.5 from $sxs..." -ForegroundColor Gray
                Enable-WindowsOptionalFeature -Online -FeatureName "NetFx3" -All -NoRestart -Source $sxs -LimitAccess -ErrorAction Stop | Out-Null
            } else {
                Write-Host "    -> Enabling .NET Framework 3.5 through Windows Update..." -ForegroundColor Gray
                Enable-WindowsOptionalFeature -Online -FeatureName "NetFx3" -All -NoRestart -ErrorAction Stop | Out-Null
            }
            Write-Host "    [OK] .NET Framework 3.5 enabled." -ForegroundColor Green
        }
    } catch {
        Write-Host "    [WARNING] Enable-WindowsOptionalFeature: $($_.Exception.Message). Trying DISM..." -ForegroundColor Yellow
        & dism.exe /online /enable-feature /featurename:NetFx3 /all /norestart
        if ($LASTEXITCODE -notin @(0, 3010)) { Write-Host "    [WARNING] .NET 3.5 is not enabled (code $LASTEXITCODE)." -ForegroundColor Yellow }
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
        Write-Host "    [OK] Firefox uses the light H.264 codec for YouTube (AV1/VP9 off)." -ForegroundColor Green
    }
}

# -------------------------------------------------------------------------
# 1b. Drivers from Windows Update
# Windows 10 installs drivers for devices without one by itself (SearchOrderConfig=1), but only during
# the scheduled scan, hours after setup. Here: allow drivers from WU again
# (if a third-party tweaker disabled it) and search for and install missing drivers right away through the Windows Update Agent.
# -------------------------------------------------------------------------
if ($doWuDrivers) {
    Write-Host "[1b] Drivers from Windows Update..." -ForegroundColor Cyan
    Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching" -Name "SearchOrderConfig" -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
    foreach ($p in "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate", "HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Update") {
        Remove-ItemProperty -Path $p -Name "ExcludeWUDriversInQualityUpdate" -ErrorAction SilentlyContinue
    }
    Remove-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching" -Name "DontSearchWindowsUpdate" -ErrorAction SilentlyContinue
    if (-not (Test-Connection -ComputerName "www.msftconnecttest.com" -Count 1 -Quiet -ErrorAction SilentlyContinue)) {
        Write-Host "    [WARNING] No internet: Windows Update will install the drivers later, once the network is up." -ForegroundColor Yellow
    } else {
        try {
            $session = New-Object -ComObject Microsoft.Update.Session
            $session.ClientApplicationID = "my-w10 post_install"
            $searcher = $session.CreateUpdateSearcher()
            $searcher.ServerSelection = 2   # ssWindowsUpdate: drivers are on Windows Update only, not in WSUS by default
            Write-Host "    -> Searching drivers for devices (up to a few minutes)..." -ForegroundColor Gray
            $res = $searcher.Search("IsInstalled=0 and Type='Driver' and IsHidden=0")
            if ($res.Updates.Count -eq 0) {
                Write-Host "    [OK] All devices already have current drivers from Windows Update." -ForegroundColor Green
            } else {
                $coll = New-Object -ComObject Microsoft.Update.UpdateColl
                foreach ($u in $res.Updates) {
                    if (-not $u.EulaAccepted) { $u.AcceptEula() }
                    Write-Host "       + $($u.Title)" -ForegroundColor Gray
                    [void]$coll.Add($u)
                }
                $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
                $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
                $r = $inst.Install()
                $okCount = 0
                for ($i = 0; $i -lt $coll.Count; $i++) { if ($r.GetUpdateResult($i).ResultCode -in 2, 3) { $okCount++ } }
                Write-Host "    [OK] Drivers installed: $okCount of $($coll.Count)$(if ($r.RebootRequired) { ' (restart required)' })" -ForegroundColor Green
            }
        } catch {
            Write-Host "    [WARNING] Driver search failed: $($_.Exception.Message). Windows Update will install them later." -ForegroundColor Yellow
        }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 2. Optimizations for low-end PCs
# -------------------------------------------------------------------------
if ($doOptimize) {
    Write-Host "[2] Optimizing the system for low-end PCs..." -ForegroundColor Cyan
    
    # 0. Hardware: system disk type, RAM size, size of C:, laptop or desktop
    $sysDiskIsSsd = $false
    $sysDiskLabel = "unknown"
    try {
        $sysPart = Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(':') -ErrorAction Stop
        $pd = Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.DeviceId -eq [string]$sysPart.DiskNumber } | Select-Object -First 1
        if ($pd) {
            # Old controllers/eMMC report MediaType=Unspecified; SSD/eMMC have SpindleSpeed = 0
            $sysDiskIsSsd = ($pd.MediaType -eq "SSD") -or ($pd.MediaType -eq "Unspecified" -and $pd.SpindleSpeed -eq 0)
            $sysDiskLabel = if ($sysDiskIsSsd) { "SSD" } else { "HDD" }
        }
    } catch {}
    $ramGB  = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
    $sysGB  = [math]::Round((Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'").Size / 1GB)
    $isLaptop = [bool](Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
    Write-Host "    [INFO] Disk $env:SystemDrive : $sysDiskLabel, $sysGB GB; RAM: $ramGB GB; $(if ($isLaptop) { 'laptop' } else { 'desktop' })" -ForegroundColor DarkGray

    # 1. SysMain: speeds up app launch on HDD, so disable it on SSD only
    if ($sysDiskIsSsd) {
        Write-Host "    -> SSD: turning off SysMain (Superfetch)..." -ForegroundColor Gray
        Stop-Service "SysMain" -Force -ErrorAction SilentlyContinue
        Set-Service "SysMain" -StartupType Disabled -ErrorAction SilentlyContinue
    } else {
        Write-Host "    -> HDD: SysMain stays on (speeds up app start)..." -ForegroundColor Gray
        Set-Service "SysMain" -StartupType Automatic -ErrorAction SilentlyContinue
        Start-Service "SysMain" -ErrorAction SilentlyContinue
    }

    # 2. Memory compression: reduces paging with little RAM, so disable it only from 16 GB
    try {
        if ($ramGB -ge 15) {   # 16 GB is reported as ~15.9
            Write-Host "    -> RAM $ramGB GB: turning off memory compression..." -ForegroundColor Gray
            Disable-MMAgent -MemoryCompression -ErrorAction Stop | Out-Null
        } else {
            Write-Host "    -> RAM $ramGB GB: memory compression stays on (fewer disk reads)..." -ForegroundColor Gray
            Enable-MMAgent -MemoryCompression -ErrorAction Stop | Out-Null
        }
    } catch {}

    # 3. NTFS LastAccess
    Write-Host "    -> Optimizing disk I/O..." -ForegroundColor Gray
    & fsutil behavior set disablelastaccess 1 | Out-Null

    # 4. Hibernation: off on SSD (disk space); on HDD keep a reduced file for fast startup
    if ($sysDiskIsSsd) {
        Write-Host "    -> SSD: turning off hibernation (removing hiberfil.sys)..." -ForegroundColor Gray
        & powercfg /h off | Out-Null
    } else {
        Write-Host "    -> HDD: reduced hibernation (fast startup without a full hiberfil.sys)..." -ForegroundColor Gray
        & powercfg /h on | Out-Null
        & powercfg /h /type reduced | Out-Null
    }

    # 4a. Power plan: desktop = High performance, laptop = Balanced
    $highPerf = "8c5e7fda-e8bf-4a96-9a85-cf5a1d6d1d1c"
    $balanced = "381b4222-f694-41f0-9685-ff5bb260df2e"
    if ($isLaptop) {
        Write-Host "    -> Laptop: Balanced power plan..." -ForegroundColor Gray
        & powercfg /setactive $balanced | Out-Null
    } else {
        Write-Host "    -> Desktop: High performance power plan..." -ForegroundColor Gray
        & powercfg /setactive $highPerf 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) {
            & powercfg /duplicatescheme $highPerf $highPerf 2>$null | Out-Null
            & powercfg /setactive $highPerf 2>$null | Out-Null
        }
    }

    # 4b. Compact OS on small disks (up to 64 GB): frees 2-3 GB and reduces reads on HDD/eMMC
    if ($sysGB -gt 0 -and $sysGB -le 64) {
        Write-Host "    -> Disk $sysGB GB: compressing system files (Compact OS, a few minutes)..." -ForegroundColor Gray
        & compact.exe /compactos:always | Out-Null
    }

    # 4c. Microsoft Edge does not stay in memory after it is closed
    $edgePol = "HKLM:\SOFTWARE\Policies\Microsoft\Edge"
    if (-not (Test-Path $edgePol)) { New-Item -Path $edgePol -Force | Out-Null }
    Set-ItemProperty -Path $edgePol -Name "StartupBoostEnabled"   -Value 0 -Type DWord -Force | Out-Null
    Set-ItemProperty -Path $edgePol -Name "BackgroundModeEnabled" -Value 0 -Type DWord -Force | Out-Null
    Write-Host "    -> Edge: Startup Boost and running in the background after closing turned off." -ForegroundColor Gray

    # 5. Visual Effects
    Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "EnableTransparency" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path "HKCU:\Control Panel\Desktop\WindowMetrics" -Name "MinAnimate" -Value "0" -Type String -Force -ErrorAction SilentlyContinue

    # 6. GameDVR
    Set-ItemProperty -Path "HKCU:\System\GameConfigStore" -Name "GameDVR_Enabled" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR")) {
        New-Item -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -Force | Out-Null
    }
    Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -Name "AllowGameDVR" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

    # 7. Enable Windows automatic updates and updates for other Microsoft products (Microsoft Update)
    Write-Host "    -> Turning on automatic Windows Update and Microsoft Update..." -ForegroundColor Gray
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

        # Turn on "Get the latest updates as soon as they're available"
        $wuUxKey = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
        if (-not (Test-Path $wuUxKey)) { New-Item -Path $wuUxKey -Force | Out-Null }
        Set-ItemProperty -Path $wuUxKey -Name "IsContinuousInnovationOptedIn" -Value 1 -Type DWord -Force | Out-Null

        # Official COM interface for "Receive updates for other Microsoft products"
        $muSvcMgr = New-Object -ComObject "Microsoft.Update.ServiceManager"
        $muSvcMgr.AddService2("7971f918-a847-4430-9279-4a52d1efe18d", 7, "") | Out-Null

        # Start a background update scan (does not block the script)
        if (Test-Path "$env:SystemRoot\System32\UsoClient.exe") {
            Start-Process "$env:SystemRoot\System32\UsoClient.exe" -ArgumentList "StartScan" -WindowStyle Hidden -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Host "    [WARNING] Could not fully register Microsoft Update: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # 8. Desktop icons: "This PC" and the user folder (for all users)
    Write-Host "    -> Adding the This PC and user files icons to the desktop..." -ForegroundColor Gray
    function Set-DesktopSystemIcons([string]$HivePath) {
        foreach ($sub in @("NewStartPanel", "ClassicStartMenu")) {
            $iconKey = "$HivePath\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\$sub"
            if (-not (Test-Path $iconKey)) { New-Item -Path $iconKey -Force | Out-Null }
            Set-ItemProperty -Path $iconKey -Name "{20D04FE0-3AEA-1069-A2D8-08002B30309D}" -Value 0 -Type DWord -Force | Out-Null # This PC
            Set-ItemProperty -Path $iconKey -Name "{59031a47-3f72-44a7-89c5-5595fe6b30ee}" -Value 0 -Type DWord -Force | Out-Null # User folder (user profile)
        }
    }
    Set-DesktopSystemIcons "HKCU:"
    Set-DesktopSystemIcons "Registry::HKEY_USERS\.DEFAULT"
    Get-ChildItem "Registry::HKEY_USERS" -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like "S-1-5-21-*" -and $_.PSChildName -notlike "*_Classes" } | ForEach-Object {
        Set-DesktopSystemIcons "Registry::HKEY_USERS\$($_.PSChildName)"
    }

    # 9. Lighter video codec (H.264 instead of heavy AV1/VP9 for YouTube in Firefox)
    if (Test-Installed-Firefox) {
        Set-FirefoxYouTubeH264
    }

    # 10. Tune svchost.exe to the RAM size (fewer background processes, less RAM)
    Write-Host "    -> Setting SvcHostSplitThresholdInKB for the amount of RAM..." -ForegroundColor Gray
    try {
        $ramSum = (Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop | Measure-Object Capacity -Sum).Sum
        $ramKB = [int]($ramSum / 1KB)
        if ($ramKB -gt 0) {
            Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control" -Name "SvcHostSplitThresholdInKB" -Value $ramKB -Type DWord -Force | Out-Null
        }
    } catch {}

    # 11. Disable Reserved Storage (frees 7-10 GB on small disks)
    Write-Host "    -> Turning off Reserved Storage..." -ForegroundColor Gray
    & dism.exe /Online /Set-ReservedStorageState /State:Disabled 2>$null | Out-Null

    # 12. Faster UI response (no menu delays or window redraw)
    Write-Host "    -> Speeding up UI and keyboard response..." -ForegroundColor Gray
    Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "DragFullWindows" -Value "0" -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "MenuShowDelay" -Value "200" -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "UserPreferencesMask" -Value ([byte[]](144,18,3,128,16,0,0,0)) -Type Binary -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -Path "HKCU:\Control Panel\Keyboard" -Name "KeyboardDelay" -Value "0" -Type String -Force -ErrorAction SilentlyContinue

    # 13. Tune extra services (less HDD/CPU load)
    Write-Host "    -> Optimizing background services (CscService, SharedAccess, MapsBroker, StorSvc)..." -ForegroundColor Gray
    foreach ($svcManual in @("MapsBroker", "StorSvc")) {
        Set-Service -Name $svcManual -StartupType Manual -ErrorAction SilentlyContinue
    }
    foreach ($svcDisable in @("CscService", "SharedAccess")) {
        Stop-Service -Name $svcDisable -Force -ErrorAction SilentlyContinue
        Set-Service -Name $svcDisable -StartupType Disabled -ErrorAction SilentlyContinue
    }

    # 13a. Search indexing (WSearch) is needed so that typing in Start finds apps
    Write-Host "    -> Turning on search indexing (WSearch) for $env:SystemDrive..." -ForegroundColor Gray
    Set-Service -Name "WSearch" -StartupType Automatic -ErrorAction SilentlyContinue
    Start-Service -Name "WSearch" -ErrorAction SilentlyContinue
    try {
        # Allow content indexing on the system disk (the "Allow files on this drive to have contents indexed" attribute)
        $sysVol = Get-CimInstance -ClassName Win32_Volume -Filter "DriveLetter='$env:SystemDrive'" -ErrorAction Stop
        if ($sysVol -and -not $sysVol.IndexingEnabled) {
            Set-CimInstance -InputObject $sysVol -Property @{ IndexingEnabled = $true } -ErrorAction Stop
        }
    } catch {
        Write-Host "    [WARNING] Could not turn on indexing for ${env:SystemDrive}: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    $wsearch = Get-Service -Name "WSearch" -ErrorAction SilentlyContinue
    if ($wsearch -and $wsearch.Status -eq "Running") {
        Write-Host "    [OK] Indexing is running (the first Start menu indexing takes a few minutes)." -ForegroundColor Green
    } else {
        Write-Host "    [WARNING] The WSearch service is not running: Start menu search will be slow." -ForegroundColor Yellow
    }

    # 13b. Taskbar: hide the search box/button, Task View and Meet Now
    #      Search stays available: press Start (Win) and type the app name.
    Write-Host "    -> Cleaning up the taskbar (search, Task View, Meet Now)..." -ForegroundColor Gray
    function Set-TaskbarButtons([string]$HivePath) {
        $searchKey = "$HivePath\Software\Microsoft\Windows\CurrentVersion\Search"
        $advKey    = "$HivePath\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
        $polKey    = "$HivePath\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer"
        foreach ($k in @($searchKey, $advKey, $polKey)) {
            if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
        }
        Set-ItemProperty -Path $searchKey -Name "SearchboxTaskbarMode" -Value 0 -Type DWord -Force | Out-Null
        Set-ItemProperty -Path $advKey    -Name "ShowTaskViewButton"   -Value 0 -Type DWord -Force | Out-Null
        Set-ItemProperty -Path $polKey    -Name "HideSCAMeetNow"       -Value 1 -Type DWord -Force | Out-Null
    }
    Set-TaskbarButtons "HKCU:"
    Get-ChildItem "Registry::HKEY_USERS" -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like "S-1-5-21-*" -and $_.PSChildName -notlike "*_Classes" } | ForEach-Object {
        Set-TaskbarButtons "Registry::HKEY_USERS\$($_.PSChildName)"
    }
    # Profile template for new users (C:\Users\Default\NTUSER.DAT)
    $defHive = Join-Path $env:SystemDrive "Users\Default\NTUSER.DAT"
    if (Test-Path $defHive) {
        & reg.exe load "HKU\MYW10_DEFAULT" "$defHive" 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            try { Set-TaskbarButtons "Registry::HKEY_USERS\MYW10_DEFAULT" } finally {
                [gc]::Collect()
                & reg.exe unload "HKU\MYW10_DEFAULT" 2>$null | Out-Null
            }
        }
    }
    # Meet Now: also a machine-wide policy for everyone
    $hklmPol = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer"
    if (-not (Test-Path $hklmPol)) { New-Item -Path $hklmPol -Force | Out-Null }
    Set-ItemProperty -Path $hklmPol -Name "HideSCAMeetNow" -Value 1 -Type DWord -Force | Out-Null
    # Restart Explorer so the taskbar updates at once
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue

    # 14. Clear the Explorer folder type detection cache
    foreach ($bagPath in @(
        "HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\Bags",
        "HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\BagMRU"
    )) {
        if (Test-Path $bagPath) {
            Remove-Item -Path $bagPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Write-Host "    [OK] Low-end PC optimizations applied!" -ForegroundColor Green
    Write-Host ""
}

# -------------------------------------------------------------------------
# HELPERS FOR WINGET CLEANUP AND OFFLINE DEPLOYMENT
# -------------------------------------------------------------------------
function Remove-AppxSafely {
    param([string]$Pattern, [string]$Label)
    $found = Get-AppxPackage -AllUsers $Pattern -ErrorAction SilentlyContinue
    if (-not $found) { return }
    foreach ($pkg in $found) {
        Write-Host "      Removing AppX: $($pkg.PackageFullName)" -ForegroundColor Gray
        try { Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop } catch {}
        try { Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction Stop } catch {
            Write-Host "      [WARNING] $($pkg.Name): $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
}

function Invoke-CleanWinGet {
    Write-Host "[CLEANUP] Completely removing WinGet and all its components (Terminal is kept)..." -ForegroundColor Yellow

    # 1. Stop processes
    Write-Host "    [1/8] Stopping winget / AppInstaller background processes..." -ForegroundColor Cyan
    Get-Process winget, AppInstaller*, WindowsPackageManagerServer -ErrorAction SilentlyContinue | ForEach-Object {
        Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
    }

    # 2. Remove the WinGet AppX packages
    Write-Host "    [2/8] Removing DesktopAppInstaller and Winget.Source..." -ForegroundColor Cyan
    Remove-AppxSafely -Pattern "*DesktopAppInstaller*" -Label "DesktopAppInstaller"
    Remove-AppxSafely -Pattern "*Winget.Source*" -Label "Winget.Source"

    # 3. Remove dependencies (first WinAppRuntime Main/Singleton/DDLM, then WindowsAppRuntime)
    Write-Host "    [3/8] Removing the WinAppRuntime / WindowsAppRuntime dependencies..." -ForegroundColor Cyan
    Remove-AppxSafely -Pattern "*WinAppRuntime*" -Label "WinAppRuntime"
    Remove-AppxSafely -Pattern "*WindowsAppRuntime*" -Label "WindowsAppRuntime"

    $hasTerminal = Get-AppxPackage -AllUsers "*WindowsTerminal*" -ErrorAction SilentlyContinue
    if (-not $hasTerminal) {
        Remove-AppxSafely -Pattern "*UI.Xaml*" -Label "UI.Xaml"
        Remove-AppxSafely -Pattern "*VCLibs*" -Label "VCLibs"
    } else {
        Write-Host "      [INFO] Windows Terminal found: VCLibs and UI.Xaml are kept for it." -ForegroundColor Gray
    }

    # 4. Remove DISM provisioning
    Write-Host "    [4/8] Removing DISM provisioned packages..." -ForegroundColor Cyan
    $provPatterns = @("*DesktopAppInstaller*", "*Winget*", "*WinAppRuntime*", "*WindowsAppRuntime*")
    $prov = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object {
        $n = $_.DisplayName
        ($provPatterns | Where-Object { $n -like $_ }).Count -gt 0
    }
    foreach ($p in $prov) {
        Write-Host "      Removing provisioned: $($p.PackageName)" -ForegroundColor Gray
        Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction SilentlyContinue | Out-Null
    }

    # 5. Remove binaries/launchers and the portable folder
    Write-Host "    [5/8] Removing the System32 launchers and C:\Program Files\Microsoft\winget..." -ForegroundColor Cyan
    foreach ($t in @("C:\Windows\System32\winget.exe", "C:\Windows\System32\winget.cmd", "C:\Program Files\Microsoft\winget")) {
        if (Test-Path -LiteralPath $t) {
            Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 6. Clear App Execution Aliases in every profile
    Write-Host "    [6/8] Removing App Execution Aliases from user profiles..." -ForegroundColor Cyan
    foreach ($pat in @(
        "C:\Users\*\AppData\Local\Microsoft\WindowsApps\winget.exe",
        "C:\Users\*\AppData\Local\Microsoft\WindowsApps\AppInstaller.exe",
        "C:\Users\*\AppData\Local\Microsoft\WindowsApps\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\*"
    )) {
        Get-Item -Path $pat -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 7. Clean the registry and PATH (Machine + User)
    Write-Host "    [7/8] Cleaning App Paths in the registry and PATH..." -ForegroundColor Cyan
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

    # 8. Clear local caches, the module and temp folders
    Write-Host "    [8/8] Removing user caches and temporary files..." -ForegroundColor Cyan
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
            Write-Host "      Removing: $rootDir" -ForegroundColor Gray
            Remove-Item -LiteralPath $rootDir -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $rootDir) {
                & takeown.exe /f "$rootDir" /a /r /d y | Out-Null
                & icacls.exe "$rootDir" /grant "Administrators:(OI)(CI)F" /t /c /q | Out-Null
                Remove-Item -LiteralPath $rootDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Write-Host "    [OK] WinGet and its components completely removed!" -ForegroundColor Green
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

function Get-GitHubLatestRelease([string]$Repo) {
    try {
        return Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -UseBasicParsing -Headers @{ "User-Agent" = "my-w10" } -ErrorAction Stop
    } catch { return $null }
}

function Get-ReleaseAssetUrl($Release, [string]$NamePattern, [string]$Fallback) {
    if ($Release -and $Release.assets) {
        $asset = $Release.assets | Where-Object { $_.name -match $NamePattern } | Select-Object -First 1
        if ($asset) { return $asset.browser_download_url }
    }
    return $Fallback
}

# Extracts the .appx/.msix of the right architecture from the dependency archive (x64/ folder or _x64_ in the name)
function Expand-ArchDependencies {
    param([string]$ZipPath, [string]$Arch, [string]$DestinationDir)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    New-Item -ItemType Directory -Force -Path $DestinationDir | Out-Null
    $result = @()
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        foreach ($e in $zip.Entries) {
            if ($e.Name -notmatch '(?i)\.(appx|msix)$') { continue }
            $inArchFolder = $e.FullName -match "(?i)(^|/)$Arch/"
            $archInName   = $e.Name -match "(?i)_${Arch}_"
            if (-not ($inArchFolder -or $archInName)) { continue }
            $out = Join-Path $DestinationDir $e.Name
            $inS = $e.Open(); $outS = [System.IO.File]::Create($out)
            try { $inS.CopyTo($outS) } finally { $outS.Dispose(); $inS.Dispose() }
            $result += Get-Item -LiteralPath $out
        }
    } finally { $zip.Dispose() }
    return $result
}

# Install MSIX/AppX without the Microsoft Store: frameworks first (VCLibs, UI.Xaml, WindowsAppRuntime),
# then provisioning for new users and registration for the current one.
function Install-AppxForAllUsers {
    param(
        [Parameter(Mandatory)][string]$PackagePath,
        [System.IO.FileInfo[]]$DependencyFiles = @(),
        [string]$LicensePath,
        [string]$Label = "package"
    )
    $depPaths = @($DependencyFiles | Where-Object { $_ } | ForEach-Object { $_.FullName })
    foreach ($d in $depPaths) {
        try {
            Add-AppxPackage -Path $d -ErrorAction Stop
            Write-Host "      [OK] Dependency: $([System.IO.Path]::GetFileName($d))" -ForegroundColor DarkGray
        } catch {
            $msg = ($_.Exception.Message -split "`r?`n")[0]
            Write-Host "      [INFO] $([System.IO.Path]::GetFileName($d)): $msg" -ForegroundColor DarkGray
        }
    }

    $prov = @{ Online = $true; PackagePath = $PackagePath; ErrorAction = "Stop" }
    if ($depPaths.Count -gt 0) { $prov.DependencyPackagePath = $depPaths }
    if ($LicensePath -and (Test-Path -LiteralPath $LicensePath)) { $prov.LicensePath = $LicensePath } else { $prov.SkipLicense = $true }
    try {
        Add-AppxProvisionedPackage @prov | Out-Null
    } catch {
        Write-Host "      [WARNING] Provisioning '$Label' for new users failed: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # An error here means the package is NOT installed, so it is not suppressed
    Add-AppxPackage -Path $PackagePath -ErrorAction Stop
}

function Invoke-WinGetInstall([string]$Id, [string[]]$Extra = @()) {
    $wg = Get-WinGetExe
    if (-not $wg) { return $false }
    & $wg install --id $Id -e --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity @Extra | Out-Host
    return ($LASTEXITCODE -eq 0)
}

# The old "portable" layout (unpacked winget.exe without package identity) does not work; remove its traces
function Remove-LegacyPortableWinGet {
    $legacyDir = "C:\Program Files\Microsoft\winget"
    if (Test-Path $legacyDir) {
        Write-Host "    -> Removing the old portable WinGet copy ($legacyDir)..." -ForegroundColor Gray
        Remove-Item -LiteralPath $legacyDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    $appPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\winget.exe"
    if (Test-Path $appPath) { Remove-Item -Path $appPath -Recurse -Force -ErrorAction SilentlyContinue }
    $sysPath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    if ($sysPath -like "*$legacyDir*") {
        $clean = ($sysPath -split ';' | Where-Object { $_ -and ($_.TrimEnd('\') -ne $legacyDir) }) -join ';'
        [Environment]::SetEnvironmentVariable("Path", $clean, "Machine")
    }
}

if ($doCleanWinget) {
    Invoke-CleanWinGet
}

# -------------------------------------------------------------------------
# 3. Install WinGet with its Store components (VCLibs, UI.Xaml, WindowsAppRuntime)
# -------------------------------------------------------------------------
if ($doWinget) {
    Write-Host "[3] Checking and installing WinGet ($sysArch)..." -ForegroundColor Cyan

    $proceedWinget = $true
    if (Test-Installed-WinGet) {
        Write-Host "    [OK] A working WinGet is already present ($(& (Get-WinGetExe) --version 2>$null)). Skipping." -ForegroundColor Green
        $proceedWinget = $false
    }

    if ($proceedWinget) {
        $tempWingetDir = "$env:TEMP\WinGet_Bootstrap"
        New-Item -ItemType Directory -Force -Path $tempWingetDir | Out-Null
        try {
            Remove-LegacyPortableWinGet

            $bundleFile = Join-Path $tempWingetDir "Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle"
            $depsZip    = Join-Path $tempWingetDir "DesktopAppInstaller_Dependencies.zip"
            $licFile    = Join-Path $tempWingetDir "winget_License1.xml"

            # 1. Offline packages next to the script / on the stick (sources\), or download from github.com/microsoft/winget-cli
            $offBundle = Find-OfflineAsset "Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle"
            $offDeps   = Find-OfflineAsset "DesktopAppInstaller_Dependencies.zip"
            if ($offBundle -and $offDeps) {
                Write-Host "    -> Using the offline WinGet packages: $offBundle" -ForegroundColor Green
                Copy-Item -LiteralPath $offBundle -Destination $bundleFile -Force
                Copy-Item -LiteralPath $offDeps -Destination $depsZip -Force
                $offLic = Get-ChildItem -Path (Split-Path -Parent $offBundle) -Filter "*License1.xml" -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($offLic) { Copy-Item -LiteralPath $offLic.FullName -Destination $licFile -Force }
            } else {
                Write-Host "    -> Downloading WinGet and its dependencies from github.com/microsoft/winget-cli..." -ForegroundColor Gray
                $wgBase = "https://github.com/microsoft/winget-cli/releases/download/v1.30.320"
                $rel = Get-GitHubLatestRelease "microsoft/winget-cli"
                $bundleUrl = Get-ReleaseAssetUrl $rel '^Microsoft\.DesktopAppInstaller_8wekyb3d8bbwe\.msixbundle$' "$wgBase/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle"
                $depsUrl   = Get-ReleaseAssetUrl $rel '^DesktopAppInstaller_Dependencies\.zip$' "$wgBase/DesktopAppInstaller_Dependencies.zip"
                $licUrl    = Get-ReleaseAssetUrl $rel '_License1\.xml$' "$wgBase/e53e159d00e04f729cc2180cffd1c02e_License1.xml"
                Download-FastFile -Url $bundleUrl -OutFile $bundleFile
                Download-FastFile -Url $depsUrl -OutFile $depsZip
                try { Download-FastFile -Url $licUrl -OutFile $licFile } catch {}
            }

            # 2. Components that normally come through the Microsoft Store: VCLibs, UI.Xaml, WindowsAppRuntime
            $depFiles = @(Expand-ArchDependencies -ZipPath $depsZip -Arch $sysArch -DestinationDir (Join-Path $tempWingetDir "deps"))
            if ($depFiles.Count -eq 0) { throw "DesktopAppInstaller_Dependencies.zip has no packages for $sysArch" }
            Write-Host "    -> Installing the Store components ($sysArch) and App Installer..." -ForegroundColor Gray
            Install-AppxForAllUsers -PackagePath $bundleFile -DependencyFiles $depFiles -LicensePath $licFile -Label "WinGet (App Installer)"

            # 3. Verify
            Refresh-SystemPath
            if (Test-Installed-WinGet) {
                $wg = Get-WinGetExe
                & $wg source update 2>$null | Out-Null
                Write-Host "    [OK] WinGet $(& $wg --version 2>$null) installed (current user + new users)." -ForegroundColor Green
            } else {
                Write-Host "    [WARNING] The package is installed, but winget.exe does not respond yet. Sign out and in again, then check 'winget --version'." -ForegroundColor Yellow
            }
        } catch {
            Write-Host "    [ERROR] Could not install WinGet: $($_.Exception.Message)" -ForegroundColor Red
        } finally {
            Remove-Item -Recurse -Force -Path $tempWingetDir -ErrorAction SilentlyContinue
        }
        Write-Host ""
    }
}

Refresh-SystemPath
$hasWinget = Test-Installed-WinGet

# Install a package through WinGet; "already installed / no newer version" also counts as success
function Install-WinGetPackage {
    param([string]$Id, [string[]]$Extra = @())
    $wg = Get-WinGetExe
    if (-not $wg) { return $false }
    & $wg install --id $Id -e --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity @Extra | Out-Host
    # 0x8A15002B = no newer version, 0x8A150061 = package already installed
    return ($LASTEXITCODE -in @(0, -1978335189, -1978335135))
}

# -------------------------------------------------------------------------
# 3a. Runtimes: VC++ 2015-2022, .NET 10 Desktop Runtime, WebView2, DirectX, PowerShell 7
# -------------------------------------------------------------------------
if ($doRuntimes) {
    Write-Host "[3a] Installing runtimes (VC++, .NET 10, WebView2, DirectX, PowerShell 7)..." -ForegroundColor Cyan
    $vcArgs  = "/install /quiet /norestart"
    $netArgs = "/install /quiet /norestart"
    $runtimes = @(
        @{ Name = "Visual C++ 2015-2022 (x86)"; Id = "Microsoft.VCRedist.2015+.x86"; Extra = @()
           Url = "https://aka.ms/vs/17/release/vc_redist.x86.exe"; Args = $vcArgs }
    )
    if ($is64Bit) {
        $runtimes += @{ Name = "Visual C++ 2015-2022 (x64)"; Id = "Microsoft.VCRedist.2015+.x64"; Extra = @()
                        Url = "https://aka.ms/vs/17/release/vc_redist.x64.exe"; Args = $vcArgs }
    }
    $runtimes += @{ Name = ".NET 10 Desktop Runtime ($sysArch)"; Id = "Microsoft.DotNet.DesktopRuntime.10"; Extra = @("--architecture", $sysArch)
                    Url = "https://aka.ms/dotnet/10.0/windowsdesktop-runtime-win-$sysArch.exe"; Args = $netArgs }
    if ($is64Bit) {
        # 32-bit .NET apps on a 64-bit system need a separate x86 runtime (--force: otherwise WinGet treats the package as installed)
        $runtimes += @{ Name = ".NET 10 Desktop Runtime (x86, for 32-bit apps)"; Id = "Microsoft.DotNet.DesktopRuntime.10"; Extra = @("--architecture", "x86", "--force")
                        Url = "https://aka.ms/dotnet/10.0/windowsdesktop-runtime-win-x86.exe"; Args = $netArgs }
    }
    $runtimes += @{ Name = "WebView2 Runtime"; Id = "Microsoft.EdgeWebView2Runtime"; Extra = @()
                    Url = "https://go.microsoft.com/fwlink/p/?LinkId=2124703"; Args = "/silent /install" }
    $runtimes += @{ Name = "DirectX End-User Runtime (June 2010)"; Id = "Microsoft.DirectX"; Extra = @(); Url = $null; Args = $null }
    $runtimes += @{ Name = "PowerShell 7"; Id = "Microsoft.PowerShell"; Extra = @(); Url = $null; Args = $null }

    $rtFailed = @()
    foreach ($rt in $runtimes) {
        Write-Host "    -> $($rt.Name)..." -ForegroundColor Gray
        $ok = $false
        if ($hasWinget) { $ok = Install-WinGetPackage -Id $rt.Id -Extra $rt.Extra }
        if (-not $ok -and $rt.Url) {
            Write-Host "       Fallback: the official Microsoft installer..." -ForegroundColor DarkGray
            $exe = Join-Path $env:TEMP ("myw10_rt_" + [guid]::NewGuid().ToString("N") + ".exe")
            try {
                Download-FastFile -Url $rt.Url -OutFile $exe
                $p = Start-Process -FilePath $exe -ArgumentList $rt.Args -Wait -PassThru
                # 1638 = a newer version is already installed, 3010 = reboot required
                $ok = ($p.ExitCode -in @(0, 1638, 3010))
            } catch {
                Write-Host "       [WARNING] $($_.Exception.Message)" -ForegroundColor Yellow
            } finally {
                Remove-Item -LiteralPath $exe -Force -ErrorAction SilentlyContinue
            }
        }
        if ($ok) { Write-Host "    [OK] $($rt.Name)" -ForegroundColor Green }
        else { Write-Host "    [WARNING] $($rt.Name) is not installed." -ForegroundColor Yellow; $rtFailed += $rt.Name }
    }
    if ($rtFailed.Count -eq 0) { Write-Host "    [OK] All runtimes installed." -ForegroundColor Green }
    else { Write-Host "    [WARNING] Not installed: $($rtFailed -join ', ')" -ForegroundColor Yellow }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 4. Install Windows Terminal (through WinGet, fallback: PreinstallKit)
# -------------------------------------------------------------------------
if ($doTerminal) {
    Write-Host "[4] Installing Windows Terminal..." -ForegroundColor Cyan
    $termDir = "$env:TEMP\Terminal_Bootstrap"
    New-Item -ItemType Directory -Force -Path $termDir | Out-Null

    try {
        $installedVia = $null

        # 1. Main path: WinGet (it brings the UI.Xaml / VCLibs dependencies itself)
        if (Test-Installed-WinGet) {
            Write-Host "    -> winget install Microsoft.WindowsTerminal..." -ForegroundColor Gray
            [void](Invoke-WinGetInstall -Id "Microsoft.WindowsTerminal")
            if (Get-AppxPackage -Name "Microsoft.WindowsTerminal" -ErrorAction SilentlyContinue) { $installedVia = "WinGet" }
        }

        # 2. Fallback: the official Windows10_PreinstallKit: msixbundle + VCLibs + UI.Xaml + licence (no Microsoft Store)
        if (-not $installedVia) {
            Write-Host "    -> Downloading the Windows Terminal PreinstallKit (with Store dependencies)..." -ForegroundColor Gray
            $rel = Get-GitHubLatestRelease "microsoft/terminal"
            $kitUrl = Get-ReleaseAssetUrl $rel '_Windows10_PreinstallKit\.zip$' "https://github.com/microsoft/terminal/releases/download/v1.25.3131.0/Microsoft.WindowsTerminal_1.25.3131.0_8wekyb3d8bbwe.msixbundle_Windows10_PreinstallKit.zip"
            $kitZip = Join-Path $termDir "PreinstallKit.zip"
            $kitDir = Join-Path $termDir "kit"
            Download-FastFile -Url $kitUrl -OutFile $kitZip
            Expand-ZipSafe -SourceZip $kitZip -DestinationDir $kitDir

            $bundle = Get-ChildItem -Path $kitDir -Filter "*.msixbundle" -Recurse | Select-Object -First 1
            if (-not $bundle) { throw "No .msixbundle in the PreinstallKit" }
            $lic  = Get-ChildItem -Path $kitDir -Filter "*License*.xml" -Recurse | Select-Object -First 1
            $deps = @(Get-ChildItem -Path $kitDir -Recurse -Include *.appx, *.msix | Where-Object {
                $_.Name -match "(?i)_${sysArch}_" -or $_.DirectoryName -match "(?i)\\$sysArch$"
            })
            $licPath = if ($lic) { $lic.FullName } else { $null }
            Install-AppxForAllUsers -PackagePath $bundle.FullName -DependencyFiles $deps -LicensePath $licPath -Label "Windows Terminal"
            if (Get-AppxPackage -Name "Microsoft.WindowsTerminal" -ErrorAction SilentlyContinue) { $installedVia = "PreinstallKit" }
        }

        if (-not $installedVia) { throw "the Microsoft.WindowsTerminal package is not registered" }
        Write-Host "    [OK] Windows Terminal installed ($installedVia)." -ForegroundColor Green

        # "Open in Windows Terminal" context menu entry (through the wt.exe alias, so Terminal updates do not break it)
        foreach ($ck in @("HKLM:\SOFTWARE\Classes\Directory\shell\wt", "HKLM:\SOFTWARE\Classes\Directory\Background\shell\wt")) {
            New-Item -Path $ck -Force | Out-Null
            Set-ItemProperty -Path $ck -Name "(Default)" -Value "Open in Windows Terminal" -Force
            New-Item -Path "$ck\command" -Force | Out-Null
            Set-ItemProperty -Path "$ck\command" -Name "(Default)" -Value "wt.exe -d `"%V`"" -Force
        }

        # Console delegation (Terminal instead of conhost) exists only from Windows 11 22H2; Windows 10 ignores the keys
        $osBuild = [int](Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion").CurrentBuildNumber
        if ($osBuild -ge 22621) {
            foreach ($hive in @("HKCU:", "Registry::HKEY_USERS\.DEFAULT")) {
                $regTarget = "$hive\Console\%%Startup"
                if (-not (Test-Path $regTarget)) { New-Item -Path $regTarget -Force | Out-Null }
                Set-ItemProperty -Path $regTarget -Name "DelegationConsole" -Value "{2EACA947-7F5F-4CFA-BA87-8F7FBEEFBE69}" -Force | Out-Null
                Set-ItemProperty -Path $regTarget -Name "DelegationTerminal" -Value "{E12CFF52-A866-4C77-9A90-F570A7AA2C6B}" -Force | Out-Null
            }
            Write-Host "    [OK] Windows Terminal set as the default console." -ForegroundColor Green
        } else {
            Write-Host "    [INFO] Windows 10 cannot replace the default console: start Terminal from the Start menu, Win+R -> wt or the folder context menu." -ForegroundColor DarkGray
        }
    } catch {
        Write-Host "    [ERROR] Windows Terminal is not installed: $($_.Exception.Message)" -ForegroundColor Red
    } finally {
        Remove-Item -Recurse -Force -Path $termDir -ErrorAction SilentlyContinue
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 5. Install Microsoft Office LTSC 2024 Professional Plus (UA) with the Office Deployment Tool
#    (ODT no longer accepts MondoVolume: "Invalid product MondoVolume specified")
# -------------------------------------------------------------------------
if ($doOffice) {
    Write-Host "[5] Installing Microsoft Office LTSC 2024 Professional Plus (uk-ua, $sysArch)..." -ForegroundColor Cyan
    if (Test-Installed-Office) {
        Write-Host "    [OK] Microsoft Office is already installed. Skipping." -ForegroundColor Green
    } else {
        $officeDir = "$env:TEMP\Office_ODT"
        New-Item -ItemType Directory -Force -Path $officeDir | Out-Null
        try {
            $odtSetup = Join-Path $officeDir "setup.exe"
            $odtXml   = Join-Path $officeDir "configuration.xml"
            $odtUrl   = "https://officecdn.microsoft.com/pr/wsus/setup.exe"
            $officeEdition = if ($is64Bit) { "64" } else { "32" }

            Write-Host "    -> Downloading the official Office Deployment Tool (ODT)..." -ForegroundColor Gray
            Download-FastFile -Url $odtUrl -OutFile $odtSetup

            $xmlContent = @"
<Configuration>
  <Add OfficeClientEdition="$officeEdition" Channel="PerpetualVL2024">
    <Product ID="ProPlus2024Volume">
      <Language ID="uk-ua" />
      <ExcludeApp ID="Lync" />
      <ExcludeApp ID="OneDrive" />
    </Product>
  </Add>
  <Updates Enabled="TRUE" Channel="PerpetualVL2024" />
  <RemoveMSI />
  <Display Level="Full" AcceptEULA="TRUE" />
  <Property Name="AUTOACTIVATE" Value="0" />
</Configuration>
"@
            [System.IO.File]::WriteAllText($odtXml, $xmlContent, (New-Object System.Text.UTF8Encoding($false)))

            Write-Host "    -> Starting the Office LTSC 2024 install ($officeEdition-bit, uk-ua)..." -ForegroundColor Gray
            $p = Start-Process -FilePath $odtSetup -ArgumentList "/configure `"$odtXml`"" -WorkingDirectory $officeDir -Wait -PassThru
            if ($p.ExitCode -eq 0 -and (Test-Installed-Office)) {
                Write-Host "    [OK] Microsoft Office LTSC 2024 ($sysArch) installed. Activation is up to you (KMS/MAK)." -ForegroundColor Green
            } else {
                Write-Host "    [WARNING] The Office installer ended with code $($p.ExitCode)." -ForegroundColor Yellow
            }
        } catch {
            Write-Host "    [WARNING] Office install failed: $($_.Exception.Message)" -ForegroundColor Yellow
        } finally {
            Remove-Item -Recurse -Force -Path $officeDir -ErrorAction SilentlyContinue
        }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 6. Install a PDF viewer
# -------------------------------------------------------------------------
if ($doPdf) {
    Write-Host "[6] Installing a PDF viewer..." -ForegroundColor Cyan
    if (Test-Installed-PdfViewer) {
        Write-Host "    [OK] A PDF viewer is already installed. Skipping." -ForegroundColor Green
    } else {
        $installedPdf = $false
        if ($hasWinget) {
            $adobeId = if ($is64Bit) { "Adobe.Acrobat.Reader.64-bit" } else { "Adobe.Acrobat.Reader.32-bit" }
            Write-Host "    -> Trying to install Adobe Acrobat Reader ($adobeId)..." -ForegroundColor Gray
            & winget install --id $adobeId -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
            if ($LASTEXITCODE -eq 0) { $installedPdf = $true }
        }
        if (-not $installedPdf) {
            Write-Host "    -> Installing the very light and fast SumatraPDF viewer..." -ForegroundColor Gray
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
        if ($installedPdf) { Write-Host "    [OK] PDF viewer installed!" -ForegroundColor Green }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 7. Install 7-Zip
# -------------------------------------------------------------------------
if ($do7zip) {
    Write-Host "[7] Installing 7-Zip..." -ForegroundColor Cyan
    if (Test-Installed-7Zip) {
        Write-Host "    [OK] 7-Zip is already installed. Skipping." -ForegroundColor Green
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
        if ($installed7z) { Write-Host "    [OK] 7-Zip installed!" -ForegroundColor Green }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 8. Install Mozilla Firefox (Enterprise MSI)
# -------------------------------------------------------------------------
if ($doFirefox) {
    Write-Host "[8] Installing Mozilla Firefox..." -ForegroundColor Cyan
    if (Test-Installed-Firefox) {
        Write-Host "    [OK] Mozilla Firefox is already installed. Skipping." -ForegroundColor Green
    } else {
        $installedFF = $false
        if ($hasWinget) {
            Write-Host "    -> Installing through WinGet..." -ForegroundColor Gray
            & winget install --id Mozilla.Firefox -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
            if ($LASTEXITCODE -eq 0) { $installedFF = $true }
        }
        if (-not $installedFF) {
            try {
                Write-Host "    -> Downloading the official offline Mozilla MSI package..." -ForegroundColor Gray
                $ffMsi = "$env:TEMP\firefox_setup.msi"
                $ffUrl = if ($is64Bit) {
                    "https://download.mozilla.org/?product=firefox-msi-latest-ssl&os=win64&lang=uk"
                } else {
                    "https://download.mozilla.org/?product=firefox-msi-latest-ssl&os=win&lang=uk"
                }
                Download-FastFile -Url $ffUrl -OutFile $ffMsi

                Write-Host "    -> Installing through Windows Installer (msiexec /qn)..." -ForegroundColor Gray
                $process = Start-Process msiexec.exe -ArgumentList "/i `"$ffMsi`" /qn /norestart" -Wait -PassThru
                if ($process.ExitCode -eq 0) { $installedFF = $true }
                Remove-Item $ffMsi -Force -ErrorAction SilentlyContinue
            } catch {
                Write-Host "    [WARNING] Could not install Firefox: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
        if ($installedFF) {
            Write-Host "    [OK] Mozilla Firefox installed!" -ForegroundColor Green
            if ($doOptimize) { Set-FirefoxYouTubeH264 }
        }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 9. Install WPD (Windows Privacy Dashboard) FOR ALL USERS
# -------------------------------------------------------------------------
if ($doWpd) {
    Write-Host "[9] Installing WPD (Windows Privacy Dashboard)..." -ForegroundColor Cyan
    if (Test-Installed-WPD) {
        Write-Host "    [OK] WPD is already installed. Skipping." -ForegroundColor Green
    } else {
        $wpdTempZip = "$env:TEMP\wpd_latest.zip"
        $wpdDir = "$env:ProgramFiles\WPD"
        $wpdExe = "$wpdDir\WPD.exe"
        try {
            Write-Host "    -> Downloading the latest WPD (https://wpd.app/get/latest.zip)..." -ForegroundColor Gray
            Download-FastFile -Url "https://wpd.app/get/latest.zip" -OutFile $wpdTempZip
            if ((Test-Path $wpdTempZip) -and ((Get-Item $wpdTempZip).Length -gt 100000)) {
                Expand-ZipSafe -SourceZip $wpdTempZip -DestinationDir $wpdDir
                if (Test-Path $wpdExe) {
                    & icacls.exe "$wpdDir" /grant "Administrators:(OI)(CI)F" /grant "Users:(OI)(CI)RX" /t /c /q | Out-Null

                    # Register in the system App Paths (run it with Win+R or the wpd command)
                    $appWpd = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\wpd.exe"
                    if (-not (Test-Path $appWpd)) { New-Item -Path $appWpd -Force | Out-Null }
                    Set-ItemProperty -Path $appWpd -Name "(Default)" -Value $wpdExe -ErrorAction SilentlyContinue
                    Set-ItemProperty -Path $appWpd -Name "Path" -Value $wpdDir -ErrorAction SilentlyContinue

                    # Shortcut in the common Start menu for all users (no desktop shortcuts)
                    try {
                        $startMenuDir = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs"
                        $ws = New-Object -ComObject WScript.Shell
                        $sc = $ws.CreateShortcut("$startMenuDir\WPD.lnk")
                        $sc.TargetPath = $wpdExe
                        $sc.WorkingDirectory = $wpdDir
                        $sc.Description = "Windows Privacy Dashboard"
                        $sc.Save()
                    } catch {}

                    Write-Host "    [OK] WPD installed to $wpdDir (in the Start menu and as the wpd command)!" -ForegroundColor Green
                }
            } else {
                Write-Host "    [WARNING] Could not download the current WPD from wpd.app." -ForegroundColor Yellow
            }
        } catch {
            Write-Host "    [WARNING] WPD install failed: $($_.Exception.Message)" -ForegroundColor Yellow
        } finally {
            Remove-Item -LiteralPath $wpdTempZip -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 9a. Light replacements for apps LTSC lacks (through WinGet)
# -------------------------------------------------------------------------
if ($doLightApps.Count -gt 0) {
    Write-Host "[9a] Installing light apps through WinGet..." -ForegroundColor Cyan
    if (-not $hasWinget) {
        Write-Host "    [WARNING] WinGet is not available, skipping ($(@($doLightApps | ForEach-Object { $_.Id }) -join ', '))." -ForegroundColor Yellow
    } else {
        foreach ($la in $doLightApps) {
            Write-Host "    -> $($la.Name)..." -ForegroundColor Gray
            if (Install-WinGetPackage -Id $la.Id) { Write-Host "    [OK] $($la.Id)" -ForegroundColor Green }
            else { Write-Host "    [WARNING] $($la.Id) is not installed (code $LASTEXITCODE)." -ForegroundColor Yellow }
        }
    }
    Write-Host ""
}

# -------------------------------------------------------------------------
# 10. Turn off telemetry and tracking
# -------------------------------------------------------------------------
if ($doTelemetry) {
    Write-Host "[10] Turning off telemetry and diagnostic services..." -ForegroundColor Cyan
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

    # Activity history (Activity Feed)
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "EnableActivityFeed" 1
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "PublishUserActivities" 0
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\System" "UploadUserActivities" 0

    # Location and automatic map updates
    Set-RegString "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location" "Value" "Deny"
    Set-RegDword "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Sensor\Overrides\{BFA794E4-F964-4FDB-90F6-51056BFE4B44}" "SensorPermissionState" 0
    Set-RegDword "HKLM:\SYSTEM\Maps" "AutoUpdateEnabled" 0

    # Block WPBT (vendor software injected from BIOS/UEFI) and device metadata downloads
    Set-RegDword "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager" "DisableWpbtExecution" 1
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata" "PreventDeviceMetadataFromNetwork" 1

    # Turn off background UWP apps, the advertising ID, online speech recognition and TIPC
    Set-RegDword "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications" "GlobalUserDisabled" 1
    Set-RegDword "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" "Enabled" 0
    Set-RegDword "HKCU:\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy" "HasAccepted" 0
    Set-RegDword "HKCU:\Software\Microsoft\Input\TIPC" "Enabled" 0

    # Microsoft Edge policies (no update shortcut, no personalization)
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate" "CreateDesktopShortcutDefault" 0
    Set-RegDword "HKLM:\SOFTWARE\Policies\Microsoft\Edge" "PersonalizationReportingEnabled" 0

    # Block automatic sample submission to Microsoft Defender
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
    Write-Host "    [OK] Telemetry and background services turned off!" -ForegroundColor Green
    Write-Host ""
}

Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "                       SETUP COMPLETED SUCCESSFULLY!                     " -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "Press any key to exit..." -ForegroundColor Gray
$null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
