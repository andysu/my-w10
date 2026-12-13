param(
    [Parameter(Mandatory = $true)]
    [string]$WorkDir,
    [Parameter(Mandatory = $true)]
    [string]$IsoPath,
    [ValidateSet("x86", "x64")]
    [string]$TargetArch = "x64",
    [string]$ScratchDir,     # put work_winpe\ and mount\ on this folder (use an SSD)
    [switch]$SecureBoot2023  # UEFI boot manager signed with "Windows UEFI CA 2023" (adds SSU + LCU to WinPE)
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$scratchRoot = if ([string]::IsNullOrWhiteSpace($ScratchDir)) { $WorkDir } else { $ScratchDir }
if (-not (Test-Path $scratchRoot)) { New-Item -ItemType Directory -Path $scratchRoot -Force | Out-Null }
$workRoot   = Join-Path $scratchRoot "work_winpe"
$isoDir     = Join-Path $workRoot "ISO_Files"
$mountDir   = Join-Path $scratchRoot "mount"
$toolsDir   = Join-Path $WorkDir "tools"
$outputDir  = Join-Path $WorkDir "output"
$oscdimg    = Join-Path $toolsDir "oscdimg.exe"

if (-not (Test-Path $IsoPath)) { throw "ISO file not found: $IsoPath" }
if (-not (Test-Path $oscdimg)) { throw "oscdimg.exe not found: $oscdimg" }
if (-not (Test-Path $outputDir)) { New-Item -ItemType Directory -Path $outputDir -Force | Out-Null }

# 1. Check/get 7z.exe + 7z.dll for the architecture
$sevenZipDir = Join-Path $toolsDir "7z\$TargetArch"
$sevenZipExe = Join-Path $sevenZipDir "7z.exe"
$sevenZipDll = Join-Path $sevenZipDir "7z.dll"

if (-not (Test-Path $sevenZipExe) -or -not (Test-Path $sevenZipDll)) {
    New-Item -ItemType Directory -Path $sevenZipDir -Force | Out-Null
    $msiUrl = if ($TargetArch -eq "x64") { "https://www.7-zip.org/a/7z2409-x64.msi" } else { "https://www.7-zip.org/a/7z2409.msi" }
    $msiTmp = Join-Path $env:TEMP "7z-$TargetArch.msi"
    $msiExt = Join-Path $env:TEMP "7z-ext-$TargetArch"

    Write-Host "    -> Downloading 7-Zip ($TargetArch) for WinPE..." -ForegroundColor Cyan
    try {
        Invoke-WebRequest -Uri $msiUrl -OutFile $msiTmp -UseBasicParsing
        if (Test-Path $msiExt) { Remove-Item $msiExt -Recurse -Force }
        $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList "/a `"$msiTmp`" /qn TARGETDIR=`"$msiExt`"" -Wait -PassThru
        if ($proc.ExitCode -ne 0) { throw "msiexec ended with code $($proc.ExitCode)" }

        $foundExe = Get-ChildItem -Path $msiExt -Filter "7z.exe" -Recurse | Select-Object -First 1
        $foundDll = Get-ChildItem -Path $msiExt -Filter "7z.dll" -Recurse | Select-Object -First 1
        if (-not $foundExe -or -not $foundDll) { throw "7z.exe / 7z.dll not found in the extracted MSI." }

        Copy-Item -Path $foundExe.FullName -Destination $sevenZipExe -Force
        Copy-Item -Path $foundDll.FullName -Destination $sevenZipDll -Force
        Write-Host "    [OK] 7-Zip ($TargetArch) ready." -ForegroundColor Green
    } finally {
        Remove-Item $msiTmp -Force -ErrorAction SilentlyContinue
        Remove-Item $msiExt -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# 1b. Explorer++ (GPL-3.0, github.com/derceg/explorerplusplus): a small file manager for WinPE, menu item [E].
#     The release is not code-signed, so the download is pinned to its SHA256. Optional: the build goes on without it.
$eppVersion = "1.4.0"
$eppSha256 = @{ x86 = "39E70F86895568138AB509D5965E104CBCA56DDA05AC1925FD7E65A57DA7BC40"; x64 = "81EC54586DFEF888B886D409AFA22E31F22D4F6BA35D52D93074B4EE64B79B0C" }
$eppDir = Join-Path $toolsDir "explorerpp\$eppVersion\$TargetArch"
$eppExe = Join-Path $eppDir "Explorer++.exe"
if (-not (Test-Path $eppExe)) {
    $eppZip = Join-Path $env:TEMP "explorerpp_$TargetArch.zip"
    try {
        Write-Host "    -> Downloading Explorer++ $eppVersion ($TargetArch)..." -ForegroundColor Cyan
        Invoke-WebRequest -Uri "https://github.com/derceg/explorerplusplus/releases/download/version-$eppVersion/explorerpp_$TargetArch.zip" -OutFile $eppZip -UseBasicParsing
        $got = (Get-FileHash -Path $eppZip -Algorithm SHA256).Hash
        if ($got -ne $eppSha256[$TargetArch]) { throw "SHA256 mismatch ($got)" }
        New-Item -ItemType Directory -Path $eppDir -Force | Out-Null
        Expand-Archive -Path $eppZip -DestinationPath $eppDir -Force
    } catch {
        Write-Host "    [WARNING] Explorer++ is not added to WinPE: $($_.Exception.Message)" -ForegroundColor Yellow
        Remove-Item -Path $eppDir -Recurse -Force -ErrorAction SilentlyContinue
    } finally {
        Remove-Item -Path $eppZip -Force -ErrorAction SilentlyContinue
    }
}

# 1c. WinNTSetup (freeware by JFX, closed source; official download only via the links in the MSFN thread
#     msfn.org/board/topic/149612). It cannot be fetched by script and is not ours to redistribute, so the user puts the
#     downloaded archive (.zip/.7z/.rar) or the unpacked folder into <WorkDir>\tools\winntsetup\. Optional: menu item [W].
function Get-PeMachine([string]$Path) {
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        try { $b = New-Object byte[] 1024; [void]$fs.Read($b, 0, 1024) } finally { $fs.Close() }
        $pe = [BitConverter]::ToInt32($b, 0x3C)
        if ($pe -lt 0 -or $pe -gt 1000) { return $null }
        switch ([BitConverter]::ToUInt16($b, $pe + 4)) { 0x14C { "x86" } 0x8664 { "x64" } default { $null } }
    } catch { $null }
}
$wnsRoot = Join-Path $toolsDir "winntsetup"
$wnsExe = $null
if (Test-Path $wnsRoot) {
    # The author publishes one archive per architecture (WinNTSetup_v542_x86.rar, _x64.rar, ...): unpack each once
    foreach ($wnsArchive in (Get-ChildItem -Path $wnsRoot -File | Where-Object { $_.Extension -in ".zip", ".7z", ".rar" })) {
        $wnsUnpacked = Join-Path $wnsRoot ("_" + $wnsArchive.BaseName)
        # Unpack once; again if the program itself is missing (antivirus products often delete WinNTSetup*.exe)
        if (-not (Get-ChildItem -Path $wnsUnpacked -Recurse -File -Filter "WinNTSetup*.exe" -ErrorAction SilentlyContinue)) {
            Write-Host "    -> Unpacking $($wnsArchive.Name)..." -ForegroundColor Cyan
            & $sevenZipExe x $wnsArchive.FullName "-o$wnsUnpacked" -y | Out-Null
            if ($LASTEXITCODE -ne 0) { Write-Host "    [WARNING] Could not unpack $($wnsArchive.Name)." -ForegroundColor Yellow }
            Start-Sleep -Seconds 3
            if (-not (Get-ChildItem -Path $wnsUnpacked -Recurse -File -Filter "WinNTSetup*.exe" -ErrorAction SilentlyContinue)) {
                Write-Host "    [WARNING] $($wnsArchive.Name): WinNTSetup*.exe vanished right after unpacking - an antivirus removed it." -ForegroundColor Yellow
                Write-Host "              Restore it from the antivirus quarantine or exclude $wnsRoot, then build again." -ForegroundColor Yellow
            }
        }
    }
    $wnsExe = Get-ChildItem -Path $wnsRoot -Recurse -File -Filter "WinNTSetup*.exe" -ErrorAction SilentlyContinue |
        Where-Object { (Get-PeMachine $_.FullName) -eq $TargetArch } |
        Sort-Object @{ e = { try { [version](($_.VersionInfo.FileVersion -replace '[^\d\.].*$', '').Trim('.')) } catch { [version]"0.0" } } }, LastWriteTime -Descending | Select-Object -First 1
    if (-not $wnsExe) {
        Write-Host "    [WARNING] tools\winntsetup has no $TargetArch WinNTSetup*.exe: WinNTSetup is not added." -ForegroundColor Yellow
    } else {
        $sig = Get-AuthenticodeSignature -LiteralPath $wnsExe.FullName
        $sigText = if ($sig.Status -eq "Valid") { "signed: $($sig.SignerCertificate.Subject)" } else { "not code-signed" }
        Write-Host "    [OK] WinNTSetup found: $($wnsExe.Name) $($wnsExe.VersionInfo.FileVersion) ($sigText)." -ForegroundColor Green
    }
} else {
    Write-Host "    [INFO] WinNTSetup: put the archive from msfn.org/board/topic/149612 into $wnsRoot to get menu item [W]." -ForegroundColor DarkGray
}

# Leftovers of an interrupted build (DISM processes, mounted images, attached ISO): see mount_cleanup.ps1
. (Join-Path $PSScriptRoot "mount_cleanup.ps1")

# 2. Prepare work folders
Clear-StaleMounts -Dirs @($mountDir, $workRoot) -Roots @($scratchRoot, $WorkDir) -IsoPath $IsoPath
foreach ($dir in @($workRoot, $mountDir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
New-Item -ItemType Directory -Path $isoDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $isoDir "sources") -Force | Out-Null

# 3. Copy the minimum boot files from the ISO
Write-Host "    -> Mounting the source ISO and taking the WinPE base..." -ForegroundColor Cyan
$mountResult = Mount-DiskImage -ImagePath $IsoPath -PassThru
$driveLetter = ($mountResult | Get-Volume).DriveLetter
$srcRoot = "${driveLetter}:"

try {
    $srcBootWim = Join-Path $srcRoot "sources\boot.wim"
    if (-not (Test-Path $srcBootWim)) { throw "The selected ISO has no sources\boot.wim" }

    foreach ($folder in @("boot", "efi")) {
        $srcFolder = Join-Path $srcRoot $folder
        if (Test-Path $srcFolder) {
            Copy-Item -Path $srcFolder -Destination (Join-Path $isoDir $folder) -Recurse -Force
        }
    }
    foreach ($rootFile in @("bootmgr", "bootmgr.efi")) {
        $srcFile = Join-Path $srcRoot $rootFile
        if (Test-Path $srcFile) {
            Copy-Item -Path $srcFile -Destination (Join-Path $isoDir $rootFile) -Force
        }
    }

    # Export ONLY index 1 (Microsoft Windows PE) for the smallest size. /Bootable is required: the boot manager
    # starts the image marked as the WIM boot index; index 1 of setup's boot.wim is not marked (Setup, index 2, is), so the exported WIM would have none and WinPE would not boot.
    $dstBootWim = Join-Path $isoDir "sources\boot.wim"
    Write-Host "    -> Exporting clean WinPE (index 1) to boot.wim..." -ForegroundColor Cyan
    & dism.exe /Export-Image /SourceImageFile:"$srcBootWim" /SourceIndex:1 /DestinationImageFile:"$dstBootWim" /Compress:max /Bootable
    if ($LASTEXITCODE -ne 0) { throw "Export of boot.wim index 1 failed" }
} finally {
    Dismount-DiskImage -ImagePath $IsoPath | Out-Null
}

Get-ChildItem -Path $isoDir -Recurse -Force | ForEach-Object {
    if ($_.Attributes -band [System.IO.FileAttributes]::ReadOnly) {
        $_.Attributes = $_.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)
    }
}

# 4. Modify boot.wim: drivers, 7-Zip and the interactive winpe_menu.cmd wizard
$dstBootWim = Join-Path $isoDir "sources\boot.wim"
$driversArchDir = Join-Path $WorkDir "drivers\$TargetArch"
$hasDrivers = (Test-Path $driversArchDir) -and (@(Get-ChildItem -Path $driversArchDir -Filter "*.inf" -Recurse -ErrorAction SilentlyContinue).Count -gt 0)

& dism.exe /Cleanup-Wim | Out-Null
Write-Host "    -> Mounting WinPE to add tools and drivers..." -ForegroundColor Cyan
$mounted = $false
try {
    & dism.exe /Mount-Wim /WimFile:"$dstBootWim" /Index:1 /MountDir:"$mountDir"
    if ($LASTEXITCODE -ne 0) { throw "Could not mount boot.wim" }
    $mounted = $true

    # Index 1 of setup's boot.wim is configured for the upgrade scenario: SYSTEMROOT X:\$windows.~bt\Windows.
    # Booted on its own it stops with "the actual SYSTEMROOT directory (X:\windows) is different from the configured one".
    & dism.exe /Image:"$mountDir" /Set-TargetPath:X:\
    if ($LASTEXITCODE -ne 0) { throw "Could not set the WinPE target path to X:\ (code $LASTEXITCODE)" }

    # Keyboard: English (US) by default; the ISO's own layout (for example Ukrainian) stays as the second one,
    # switchable with [K] in the menu. The text of the menu itself is English already.
    $intl = (& dism.exe /English /Image:"$mountDir" /Get-Intl) -join "`n"
    $kbd2 = if ($intl -match '(?m)^\s*Active keyboard\(s\)\s*:\s*([0-9A-Fa-f]{4}:[0-9A-Fa-f{}-]+)') { $matches[1] } else { "" }
    if ($kbd2 -match '^0409:') { $kbd2 = "" }
    $locales = if ($kbd2) { "0409:00000409;$kbd2" } else { "0409:00000409" }
    & dism.exe /Image:"$mountDir" /Set-InputLocale:$locales | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "    [WARNING] Could not set the WinPE keyboard to English (code $LASTEXITCODE)." -ForegroundColor Yellow }
    [System.IO.File]::WriteAllText((Join-Path $mountDir "Windows\System32\my-w10-kbd2.txt"), $kbd2, [System.Text.Encoding]::ASCII)
    Write-Host "    [OK] WinPE keyboard: English (US)$(if ($kbd2) { ", second layout $kbd2 ([K] in the menu)" })." -ForegroundColor Green

    if ($hasDrivers) {
        Write-Host "    -> Integrating drivers ($TargetArch)..." -ForegroundColor Cyan
        & dism.exe /Image:"$mountDir" /Add-Driver /Driver:"$driversArchDir" /Recurse
        if ($LASTEXITCODE -ne 0) { Write-Host "    [WARNING] Some drivers were not integrated (code $LASTEXITCODE)" -ForegroundColor Yellow }
    }

    $peSys32 = Join-Path $mountDir "Windows\System32"

    # Secure Boot 2023: on PCs where the 2011 boot manager is revoked (BlackLotus mitigation, DBX) or the firmware
    # trusts only "Windows UEFI CA 2023", the stock LTSC 2021 boot manager does not start. The LCU brings the
    # 2023-signed boot files into Windows\Boot\EFI_EX, Fonts_EX and DVD_EX; they replace the UEFI files of the ISO.
    # Such media does NOT boot with Secure Boot on PCs whose firmware has no 2023 certificate yet.
    $efisysEx = $null
    if ($SecureBoot2023) {
        $exBootMgfw = Join-Path $mountDir "Windows\Boot\EFI_EX\bootmgfw_EX.efi"
        if (-not (Test-Path $exBootMgfw)) {
            Write-Host "    -> Secure Boot 2023: adding SSU + LCU to WinPE..." -ForegroundColor Cyan
            $updatesArchDir = Join-Path $WorkDir "updates\$TargetArch"
            $fetchScript = Join-Path $WorkDir "scripts\fetch_updates.ps1"
            if (Test-Path $fetchScript) { & $fetchScript -TargetDir $updatesArchDir -Arch $TargetArch -WindowsVersion "21H2" -LcuOnly }
            # newest LCU of this architecture (not .NET), as in build_pipeline.ps1
            $lcu = @(Get-ChildItem -Path $updatesArchDir -Filter "*.msu" -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match "(?i)-$TargetArch(?:[-_.])" -and $_.Name -notmatch '(?i)-ndp\d*|-kb5011048-' } |
                Sort-Object { if ($_.Name -match '(?i)-kb(\d+)') { [int64]$matches[1] } else { [int64]0 } } -Descending |
                Select-Object -First 1)
            if ($lcu.Count -eq 0) { throw "Secure Boot 2023: no LCU (.msu) for $TargetArch in $updatesArchDir." }
            $sig = Get-AuthenticodeSignature -LiteralPath $lcu[0].FullName
            if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
                throw "The signature of $($lcu[0].Name) is invalid or not from Microsoft."
            }
            $pkgDir = Join-Path $workRoot "pkgs"
            New-Item -ItemType Directory -Path $pkgDir -Force | Out-Null
            Write-Host "       Expanding $($lcu[0].Name)..." -ForegroundColor Gray
            & expand.exe -f:* $lcu[0].FullName $pkgDir | Out-Null
            $cabs = @(Get-ChildItem -Path $pkgDir -Filter "*.cab" | Where-Object { $_.Name -notmatch '^WSUSSCAN' })
            $ordered = @($cabs | Where-Object { $_.Name -match '^SSU-' }) + @($cabs | Where-Object { $_.Name -notmatch '^SSU-' })
            if ($ordered.Count -eq 0) { throw "No .cab packages in $($lcu[0].Name)." }
            foreach ($c in $ordered) {
                Write-Host "       [WinPE] $($c.Name)..." -ForegroundColor Yellow
                & dism.exe /Image:"$mountDir" /Add-Package "/PackagePath:$($c.FullName)"
                if ($LASTEXITCODE -notin @(0, 3010)) { throw "Installing $($c.Name) into WinPE failed (code $LASTEXITCODE)" }
            }
            & dism.exe /Image:"$mountDir" /Cleanup-Image /StartComponentCleanup /ResetBase | Out-Null
            Remove-Item -Path $pkgDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        if (-not (Test-Path $exBootMgfw)) { throw "Secure Boot 2023: after the LCU WinPE has no Windows\Boot\EFI_EX\bootmgfw_EX.efi (an LCU from 2024 or later is needed)." }

        # UEFI boot manager of the ISO: efi\boot\boot<arch>.efi (and bootmgr.efi in the root)
        $efiBootDir = Join-Path $isoDir "efi\boot"
        $efiLoaders = @(Get-ChildItem -Path $efiBootDir -Filter "boot*.efi" -ErrorAction SilentlyContinue)
        if ($efiLoaders.Count -eq 0) { throw "The ISO has no efi\boot\boot*.efi." }
        foreach ($l in $efiLoaders) { Copy-Item -Path $exBootMgfw -Destination $l.FullName -Force }
        $exBootMgr = Join-Path $mountDir "Windows\Boot\EFI_EX\bootmgr_EX.efi"
        if ((Test-Path (Join-Path $isoDir "bootmgr.efi")) -and (Test-Path $exBootMgr)) {
            Copy-Item -Path $exBootMgr -Destination (Join-Path $isoDir "bootmgr.efi") -Force
        }
        $fontsEx = Join-Path $mountDir "Windows\Boot\Fonts_EX"
        $isoFonts = Join-Path $isoDir "efi\microsoft\boot\fonts"
        if (Test-Path $fontsEx) {
            New-Item -ItemType Directory -Path $isoFonts -Force | Out-Null
            Get-ChildItem -Path $fontsEx -Filter "*_EX.ttf" | ForEach-Object {
                Copy-Item -Path $_.FullName -Destination (Join-Path $isoFonts ($_.Name -replace '_EX\.ttf$', '.ttf')) -Force
            }
        }
        $efisysSrc = Join-Path $mountDir "Windows\Boot\DVD_EX\EFI\en-US\efisys_EX.bin"
        if (-not (Test-Path $efisysSrc)) { throw "Secure Boot 2023: WinPE has no Windows\Boot\DVD_EX\EFI\en-US\efisys_EX.bin." }
        $efisysEx = Join-Path $workRoot "efisys_EX.bin"
        Copy-Item -Path $efisysSrc -Destination $efisysEx -Force
        # the wizard uses the 2023 boot files for the disks it makes bootable
        [System.IO.File]::WriteAllText((Join-Path $peSys32 "my-w10-boot2023.flag"), "1", [System.Text.Encoding]::ASCII)
        $issuer = (Get-AuthenticodeSignature -LiteralPath $exBootMgfw).SignerCertificate.Issuer
        Write-Host "    [OK] Secure Boot 2023: UEFI boot manager replaced (signature issuer: $issuer)." -ForegroundColor Green
    }

    Copy-Item -Path $sevenZipExe -Destination (Join-Path $peSys32 "7z.exe") -Force
    Copy-Item -Path $sevenZipDll -Destination (Join-Path $peSys32 "7z.dll") -Force
    if (Test-Path $eppExe) {
        $peEpp = Join-Path $mountDir "Program Files\ExplorerPP"
        New-Item -ItemType Directory -Path $peEpp -Force | Out-Null
        Copy-Item -Path (Join-Path $eppDir "*") -Destination $peEpp -Recurse -Force
        Write-Host "    [OK] Explorer++ $eppVersion added (menu item [E])." -ForegroundColor Green
    }
    Remove-Item -Path (Join-Path $peSys32 "my-w10-wns.txt") -Force -ErrorAction SilentlyContinue
    if ($wnsExe) {
        # The whole program folder (Tools\, ini files) goes along; the menu reads the exe path from my-w10-wns.txt
        $peWns = Join-Path $mountDir "Program Files\WinNTSetup"
        New-Item -ItemType Directory -Path $peWns -Force | Out-Null
        Copy-Item -Path (Join-Path $wnsExe.DirectoryName "*") -Destination $peWns -Recurse -Force
        Get-ChildItem -Path $peWns -Recurse -File | Where-Object { $_.Extension -in ".zip", ".7z", ".rar" } | Remove-Item -Force
        [System.IO.File]::WriteAllText((Join-Path $peSys32 "my-w10-wns.txt"), "%SystemDrive%\Program Files\WinNTSetup\$($wnsExe.Name)", [System.Text.Encoding]::ASCII)
        Write-Host "    [OK] WinNTSetup added (menu item [W])." -ForegroundColor Green
    }
    # bootsect.exe is needed for Legacy (MBR) installs. Many boot.wim images already have it in System32 (owned by
    # TrustedInstaller, so it cannot be overwritten); otherwise copy it from boot\ of the ISO (same architecture as WinPE).
    $bootsectSrc = Join-Path $isoDir "boot\bootsect.exe"
    $bootsectDst = Join-Path $peSys32 "bootsect.exe"
    if (Test-Path $bootsectDst) {
        Write-Host "    [OK] bootsect.exe is already in WinPE." -ForegroundColor DarkGray
    } elseif (Test-Path $bootsectSrc) {
        try { Copy-Item -Path $bootsectSrc -Destination $bootsectDst -Force -ErrorAction Stop }
        catch { Write-Host "    [WARNING] Could not copy bootsect.exe into WinPE: $($_.Exception.Message)" -ForegroundColor Yellow }
    } else {
        Write-Host "    [WARNING] The ISO has no boot\bootsect.exe: Legacy (MBR) installs from WinPE will not write the boot code." -ForegroundColor Yellow
    }

    $menuCmd = @'
@echo off
setlocal EnableDelayedExpansion
title my-w10 WinPE Installer ^& Recovery

rem How this PC booted WinPE: PEFirmwareType 0x1 = Legacy BIOS, 0x2 = UEFI
wpeutil UpdateBootInfo >nul 2>&1
set "FW=BIOS"
for /f "tokens=3" %%A in ('reg query HKLM\System\CurrentControlSet\Control /v PEFirmwareType 2^>nul ^| find /i "PEFirmwareType"') do if "%%A"=="0x2" set "FW=UEFI"
rem Drive WinPE was loaded from (its disk must not be erased)
set "BOOTSRC="
for /f "tokens=3" %%A in ('reg query HKLM\System\CurrentControlSet\Control /v PEBootRamdiskSourceDrive 2^>nul ^| find /i "PEBootRamdiskSourceDrive"') do set "BOOTSRC=%%A"
if defined BOOTSRC set "BOOTSRC=%BOOTSRC:~0,1%"
rem Built with -SecureBoot2023: disks made bootable here get the 2023-signed boot manager
set "BOOT2023=0"
if exist "%SystemRoot%\System32\my-w10-boot2023.flag" set "BOOT2023=1"
set "EFIARCH=x64"
if /i "%PROCESSOR_ARCHITECTURE%"=="x86" set "EFIARCH=ia32"
rem Keyboard: English (US) first; [K] switches to the second layout of the ISO and back
set "KBD1=0409:00000409"
set "KBD2="
if exist "%SystemRoot%\System32\my-w10-kbd2.txt" set /p KBD2=<"%SystemRoot%\System32\my-w10-kbd2.txt"
set "KBD=%KBD1%"
wpeutil SetKeyboardLayout %KBD1% >nul 2>&1
rem File manager (added at build time when the download succeeded)
set "EPP=%SystemDrive%\Program Files\ExplorerPP\Explorer++.exe"
set "WNS="
if exist "%SystemRoot%\System32\my-w10-wns.txt" set /p WNS=<"%SystemRoot%\System32\my-w10-wns.txt"
if defined WNS call set "WNS=%WNS%"

:MAIN_MENU
cls
echo ========================================================================
echo                  my-w10 WinPE: ISO Installer ^& Tools
echo ========================================================================
echo   This PC booted in %FW% mode.   Secure Boot 2023 boot files: %BOOT2023%   Keyboard: %KBD%
echo ========================================================================
echo.
echo Scanning drives for .iso images...
set "ISO_COUNT=0"

for %%D in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do (
    if exist "%%D:\" (
        for %%F in ("%%D:\*.iso") do (
            if exist "%%~fF" (
                set /a ISO_COUNT+=1
                set "ISO_!ISO_COUNT!=%%~fF"
                echo   [!ISO_COUNT!] %%~fF
            )
        )
        for /d %%P in ("%%D:\*") do (
            for %%F in ("%%~fP\*.iso") do (
                if exist "%%~fF" (
                    set /a ISO_COUNT+=1
                    set "ISO_!ISO_COUNT!=%%~fF"
                    echo   [!ISO_COUNT!] %%~fF
                )
            )
        )
    )
)

rem XP-BEGIN
rem Windows XP setup CDs (for example an XP ISO attached as a second DVD drive) are listed as drives
for %%D in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if exist "%%D:\I386\SETUPLDR.BIN" (
    set /a ISO_COUNT+=1
    set "ISO_!ISO_COUNT!=%%D:"
    echo   [!ISO_COUNT!] %%D:\  - Windows XP setup CD / folder
)
rem XP-END
if "%ISO_COUNT%"=="0" echo   [^^!] No .iso files found automatically.
echo.
echo   [M] Enter path to .iso manually
echo   [D] Show disk list (diskpart)
echo   [C] Open Command Prompt (cmd.exe)
if exist "%EPP%" echo   [E] Open file manager (Explorer++)
if defined WNS if exist "%WNS%" echo   [W] WinNTSetup: install any Windows (XP ... 11) with more options
if defined KBD2 echo   [K] Switch keyboard (English / %KBD2%)
echo   [R] Reboot PC
echo.
set "PICK="
set /p "PICK=Select ISO number or action (1-%ISO_COUNT%/M/D/C/E/W/K/R): "

if /i "%PICK%"=="E" (
    if exist "%EPP%" (start "" "%EPP%") else (echo [ERROR] Explorer++ is not in this WinPE. & pause)
    goto MAIN_MENU
)

if /i "%PICK%"=="W" (
    if defined WNS if exist "%WNS%" (start "" "%WNS%" & goto MAIN_MENU)
    echo [ERROR] WinNTSetup is not in this WinPE: put its archive into tools\winntsetup before the build.
    pause
    goto MAIN_MENU
)

if /i "%PICK%"=="K" (
    if defined KBD2 (
        if "!KBD!"=="%KBD1%" (set "KBD=%KBD2%") else (set "KBD=%KBD1%")
        wpeutil SetKeyboardLayout !KBD! >nul 2>&1
    )
    goto MAIN_MENU
)
if /i "%PICK%"=="C" (
    cls
    echo Type 'winpe_menu' to return to menu.
    cmd.exe /k
    goto MAIN_MENU
)
if /i "%PICK%"=="R" (
    wpeutil reboot
    goto MAIN_MENU
)
if /i "%PICK%"=="D" (
    cls
    echo list disk | diskpart
    echo.
    pause
    goto MAIN_MENU
)
if /i "%PICK%"=="M" (
    set "ISO_PATH="
    set /p "ISO_PATH=Full path to .iso (or the drive of a Windows XP CD, e.g. E:): "
    set "ISO_PATH=!ISO_PATH:"=!"
    if not exist "!ISO_PATH!" (
        echo [ERROR] File not found: !ISO_PATH!
        pause
        goto MAIN_MENU
    )
    goto SELECT_DISK
)

if "%PICK%"=="" goto MAIN_MENU
set "ISO_PATH=!ISO_%PICK%!"
if "%ISO_PATH%"=="" (
    echo [ERROR] Invalid selection.
    pause
    goto MAIN_MENU
)

:SELECT_DISK
cls
echo Selected ISO: "%ISO_PATH%"
echo This PC booted in %FW% mode.
call :FIND_PROTECTED
echo.
echo Disks and volumes:
echo ------------------------------------------------------------------------
> "%TEMP%\dl.txt" echo list disk
>> "%TEMP%\dl.txt" echo list volume
diskpart /s "%TEMP%\dl.txt"
echo ------------------------------------------------------------------------
if defined PROT_ISO echo   Disk %PROT_ISO% holds the ISO file - it cannot be selected.
if defined PROT_BOOT echo   Disk %PROT_BOOT% is the WinPE boot media - it cannot be selected.
echo.
set "DISK_NUM="
set /p "DISK_NUM=Enter target Disk number (e.g. 0) or B to go back: "
if /i "%DISK_NUM%"=="B" goto MAIN_MENU
if "%DISK_NUM%"=="" goto SELECT_DISK
set "NONNUM="
for /f "delims=0123456789" %%A in ("%DISK_NUM%") do set "NONNUM=1"
if defined NONNUM goto SELECT_DISK
if "%DISK_NUM%"=="%PROT_ISO%" (
    echo [BLOCKED] Disk %DISK_NUM% holds the selected ISO file. Put the ISO on another disk.
    pause
    goto SELECT_DISK
)
if "%DISK_NUM%"=="%PROT_BOOT%" (
    echo [BLOCKED] Disk %DISK_NUM% is the media WinPE was booted from.
    pause
    goto SELECT_DISK
)

rem XP-BEGIN
rem Windows XP / Server 2003 media (I386\SETUPLDR.BIN, no install.wim) has its own install mode
call :DETECT_XP
if defined XP_DIR goto XP_MODE
rem XP-END

set "REC=2"
if "%FW%"=="UEFI" set "REC=1"
echo.
echo Select installation mode for Disk %DISK_NUM%:
echo   [1] Direct install - UEFI (GPT)
echo   [2] Direct install - Legacy BIOS (MBR)
echo   [3] Copy ISO to a 6GB "WinSetup" partition on Disk %DISK_NUM% and boot
echo       Windows Setup from it (%FW% layout, like this PC booted)
echo   [B] Back
echo.
set "MODE="
set /p "MODE=Choose mode (1/2/3/B, Enter = %REC%): "
if "%MODE%"=="" set "MODE=%REC%"
if /i "%MODE%"=="B" goto MAIN_MENU
if not "%MODE%"=="1" if not "%MODE%"=="2" if not "%MODE%"=="3" goto SELECT_DISK

set "MISMATCH="
if "%MODE%"=="1" if "%FW%"=="BIOS" set "MISMATCH=UEFI"
if "%MODE%"=="2" if "%FW%"=="UEFI" set "MISMATCH=Legacy BIOS"
if defined MISMATCH (
    echo.
    echo [WARNING] This PC booted WinPE in %FW% mode, but you chose a %MISMATCH% install.
    echo           The disk will boot only after switching the firmware to %MISMATCH% mode
    echo           or in another PC that boots in %MISMATCH% mode.
    set "GO="
    set /p "GO=Continue anyway? (Y/N): "
    if /i not "!GO!"=="Y" goto SELECT_DISK
)

echo.
echo [WARNING] ALL DATA ON DISK %DISK_NUM% WILL BE ERASED!
set "CONFIRM="
set /p "CONFIRM=Type YES to continue: "
if /i not "%CONFIRM%"=="YES" goto MAIN_MENU

if "%MODE%"=="1" goto INSTALL_UEFI
if "%MODE%"=="2" goto INSTALL_MBR
if "%MODE%"=="3" goto COPY_ISO_DISK
goto MAIN_MENU

:DETECT_WIM
rem "7z l" exits with 0 even when the file is not in the archive, so look for the name in the listing.
rem No ( ) blocks here: %ERRORLEVEL% inside a block is expanded once, before the block runs.
set "WIM_NAME="
7z.exe l -ba "%ISO_PATH%" "sources\install.esd" 2>nul | find /i "install.esd" >nul
if not errorlevel 1 set "WIM_NAME=install.esd"
if defined WIM_NAME exit /b
7z.exe l -ba "%ISO_PATH%" "sources\install.wim" 2>nul | find /i "install.wim" >nul
if not errorlevel 1 set "WIM_NAME=install.wim"
exit /b

:APPLY_IMAGE
call :DETECT_WIM
if "%WIM_NAME%"=="" (
    echo [ERROR] Neither sources\install.esd nor sources\install.wim found in ISO!
    pause
    exit /b 1
)
echo.
echo [2/4] Extracting sources\%WIM_NAME% from ISO...
mkdir "W:\_winpe_tmp" >nul 2>&1
7z.exe e "%ISO_PATH%" "sources\%WIM_NAME%" -o"W:\_winpe_tmp" -y
if errorlevel 1 (
    echo [ERROR] Failed to extract %WIM_NAME%!
    pause
    exit /b 1
)

echo.
echo [3/4] Applying Windows image to W:\ via DISM (this takes a few minutes)...
dism.exe /Apply-Image /ImageFile:"W:\_winpe_tmp\%WIM_NAME%" /Index:1 /ApplyDir:W:\
if errorlevel 1 (
    echo [ERROR] DISM /Apply-Image failed!
    pause
    exit /b 1
)

echo.
echo Copying $OEM$ post-install files and drivers (if present)...
7z.exe x "%ISO_PATH%" "sources\$OEM$\$1\*" -o"W:\_winpe_tmp\oem" -y >nul 2>&1
if exist "W:\_winpe_tmp\oem\sources\$OEM$\$1" (
    xcopy "W:\_winpe_tmp\oem\sources\$OEM$\$1\*" "W:\" /E /H /Y /I >nul 2>&1
)
7z.exe x "%ISO_PATH%" "drivers\*" -o"W:\" -y >nul 2>&1
rmdir /s /q "W:\_winpe_tmp" >nul 2>&1
exit /b 0

:INSTALL_UEFI
echo.
echo [1/4] Partitioning Disk %DISK_NUM% as GPT (UEFI)...
> "%TEMP%\dp.txt" (
    echo select disk %DISK_NUM%
    echo clean
    echo convert gpt
    echo create partition efi size=260
    echo format quick fs=fat32 label="System"
    echo assign letter=S
    echo create partition msr size=16
    echo create partition primary
    echo format quick fs=ntfs label="Windows"
    echo assign letter=W
)
diskpart /s "%TEMP%\dp.txt"
if errorlevel 1 (
    echo [ERROR] DiskPart failed!
    pause
    goto MAIN_MENU
)
call :APPLY_IMAGE
if errorlevel 1 goto MAIN_MENU

echo.
echo [4/4] Writing UEFI bootloader...
bcdboot.exe W:\Windows /s S: /f UEFI
if errorlevel 1 (
    echo [ERROR] bcdboot failed!
    pause
    goto MAIN_MENU
)
if "%BOOT2023%"=="1" call :USE_EX_BOOT "W:\Windows"
goto INSTALL_DONE

:INSTALL_MBR
echo.
echo [1/4] Partitioning Disk %DISK_NUM% as MBR (Legacy BIOS)...
> "%TEMP%\dp.txt" (
    echo select disk %DISK_NUM%
    echo clean
    echo convert mbr
    echo create partition primary
    echo format quick fs=ntfs label="Windows"
    echo active
    echo assign letter=W
)
diskpart /s "%TEMP%\dp.txt"
if errorlevel 1 (
    echo [ERROR] DiskPart failed!
    pause
    goto MAIN_MENU
)
call :APPLY_IMAGE
if errorlevel 1 goto MAIN_MENU

echo.
echo [4/4] Writing Legacy BIOS bootloader...
bcdboot.exe W:\Windows /s W: /f BIOS
if errorlevel 1 (
    echo [ERROR] bcdboot failed!
    pause
    goto MAIN_MENU
)
bootsect.exe /nt60 W: /mbr
if errorlevel 1 (
    echo [ERROR] bootsect failed: the disk may not boot in Legacy mode.
    pause
    goto MAIN_MENU
)
goto INSTALL_DONE

:COPY_ISO_DISK
rem Layout follows how this PC booted: Windows Setup in UEFI mode installs only to GPT, in BIOS mode only to MBR.
rem S: = small system partition (boot manager + BCD; Windows Setup reuses it, so it stays),
rem T: = "WinSetup" with the whole ISO (NTFS: no 4 GB limit for install.wim/esd; can be deleted after setup),
rem rest = "Windows". The BCD on S: boots T:\sources\boot.wim from a ramdisk, i.e. normal Windows Setup.
echo.
echo [1/4] Partitioning Disk %DISK_NUM% (%FW%): System + 6GB WinSetup + Windows...
if "%FW%"=="UEFI" (
    > "%TEMP%\dp.txt" (
        echo select disk %DISK_NUM%
        echo clean
        echo convert gpt
        echo create partition efi size=260
        echo format quick fs=fat32 label="System"
        echo assign letter=S
        echo create partition msr size=16
        echo create partition primary size=6144
        echo format quick fs=ntfs label="WinSetup"
        echo assign letter=T
        echo create partition primary
        echo format quick fs=ntfs label="Windows"
    )
) else (
    > "%TEMP%\dp.txt" (
        echo select disk %DISK_NUM%
        echo clean
        echo convert mbr
        echo create partition primary size=500
        echo format quick fs=ntfs label="System"
        echo active
        echo assign letter=S
        echo create partition primary size=6144
        echo format quick fs=ntfs label="WinSetup"
        echo assign letter=T
        echo create partition primary
        echo format quick fs=ntfs label="Windows"
    )
)
diskpart /s "%TEMP%\dp.txt"
if errorlevel 1 (
    echo [ERROR] DiskPart failed!
    pause
    goto MAIN_MENU
)
echo.
echo [2/4] Extracting full ISO to T:\...
7z.exe x "%ISO_PATH%" -o"T:\" -y
if errorlevel 1 (
    echo [ERROR] Extraction failed!
    pause
    goto MAIN_MENU
)
if not exist "T:\sources\boot.wim" (
    echo [ERROR] T:\sources\boot.wim not found: this ISO cannot start Windows Setup.
    pause
    goto MAIN_MENU
)
echo.
echo [3/4] Copying the boot manager to S:\ (%FW%)...
if "%FW%"=="UEFI" goto SETUP_BOOT_UEFI

copy /y "T:\bootmgr" "S:\bootmgr" >nul
if errorlevel 1 copy /y "%SystemRoot%\Boot\PCAT\bootmgr" "S:\bootmgr" >nul
xcopy "T:\boot\*" "S:\Boot\" /E /H /Y /I >nul
call :MAKE_SETUP_BCD "S:\Boot\BCD" "\windows\system32\boot\winload.exe"
if errorlevel 1 goto SETUP_BCD_FAIL
bootsect.exe /nt60 S: /mbr
if errorlevel 1 (
    echo [ERROR] bootsect failed: the disk is not bootable.
    pause
    goto MAIN_MENU
)
goto SETUP_DONE

:SETUP_BOOT_UEFI
xcopy "T:\efi\microsoft\boot\*" "S:\EFI\Microsoft\Boot\" /E /H /Y /I >nul
mkdir "S:\EFI\Boot" >nul 2>&1
rem The boot manager that started this WinPE is trusted by this PC's Secure Boot; take it from WinPE, else from the ISO.
set "BMSRC=%SystemRoot%\Boot\EFI\bootmgfw.efi"
if "%BOOT2023%"=="1" if exist "%SystemRoot%\Boot\EFI_EX\bootmgfw_EX.efi" set "BMSRC=%SystemRoot%\Boot\EFI_EX\bootmgfw_EX.efi"
if not exist "%BMSRC%" set "BMSRC=T:\efi\boot\boot%EFIARCH%.efi"
copy /y "%BMSRC%" "S:\EFI\Microsoft\Boot\bootmgfw.efi" >nul
copy /y "%BMSRC%" "S:\EFI\Boot\boot%EFIARCH%.efi" >nul
if not exist "S:\EFI\Boot\boot%EFIARCH%.efi" (
    echo [ERROR] No UEFI boot manager found.
    pause
    goto MAIN_MENU
)
if "%BOOT2023%"=="1" call :COPY_EX_FONTS "%SystemRoot%"
call :MAKE_SETUP_BCD "S:\EFI\Microsoft\Boot\BCD" "\windows\system32\boot\winload.efi"
if errorlevel 1 goto SETUP_BCD_FAIL

:SETUP_DONE
echo.
echo [4/4] Done.
echo ========================================================================
echo   Remove the USB drive and reboot. Boot from Disk %DISK_NUM%
echo   (in UEFI mode pick the disk itself or "UEFI: ..." in the boot menu):
echo   Windows Setup starts from the "WinSetup" partition.
echo   In Setup, install Windows to the "Windows" partition.
echo   Afterwards the "WinSetup" partition can be deleted and the
echo   "my-w10 Windows Setup" entry removed with msconfig, Boot tab.
echo ========================================================================
pause
goto MAIN_MENU

:SETUP_BCD_FAIL
echo [ERROR] Could not create the BCD store for Windows Setup.
pause
goto MAIN_MENU

:MAKE_SETUP_BCD
rem %1 = BCD store to create, %2 = winload path inside boot.wim. No ( ) blocks: see :DETECT_WIM.
set "STORE=%~1"
del /f /q /a "%STORE%" >nul 2>&1
del /f /q /a "%STORE%.LOG*" >nul 2>&1
bcdedit /createstore "%STORE%" >nul
if errorlevel 1 exit /b 1
bcdedit /store "%STORE%" /create {bootmgr} /d "Windows Boot Manager" >nul
bcdedit /store "%STORE%" /set {bootmgr} device partition=S: >nul
if "%FW%"=="UEFI" bcdedit /store "%STORE%" /set {bootmgr} path \EFI\Microsoft\Boot\bootmgfw.efi >nul
bcdedit /store "%STORE%" /set {bootmgr} timeout 5 >nul
bcdedit /store "%STORE%" /create {ramdiskoptions} /d "Ramdisk options" >nul
bcdedit /store "%STORE%" /set {ramdiskoptions} ramdisksdidevice partition=T: >nul
bcdedit /store "%STORE%" /set {ramdiskoptions} ramdisksdipath \boot\boot.sdi >nul
set "GUID="
for /f "tokens=2 delims={}" %%G in ('bcdedit /store "%STORE%" /create /d "my-w10 Windows Setup" /application osloader') do set "GUID={%%G}"
if not defined GUID exit /b 1
bcdedit /store "%STORE%" /set %GUID% device ramdisk=[T:]\sources\boot.wim,{ramdiskoptions} >nul
bcdedit /store "%STORE%" /set %GUID% osdevice ramdisk=[T:]\sources\boot.wim,{ramdiskoptions} >nul
bcdedit /store "%STORE%" /set %GUID% path %~2 >nul
bcdedit /store "%STORE%" /set %GUID% systemroot \windows >nul
bcdedit /store "%STORE%" /set %GUID% winpe yes >nul
bcdedit /store "%STORE%" /set %GUID% detecthal yes >nul
bcdedit /store "%STORE%" /displayorder %GUID% /addlast >nul
bcdedit /store "%STORE%" /default %GUID% >nul
if errorlevel 1 exit /b 1
exit /b 0

:USE_EX_BOOT
rem %1 = installed Windows folder. Replaces the UEFI boot manager on S: with the 2023-signed one (bcdboot /bootex).
if not exist "%~1\Boot\EFI_EX\bootmgfw_EX.efi" (
    echo [WARNING] %~1\Boot\EFI_EX not found: the disk keeps the 2011-signed boot manager.
    pause
    exit /b 0
)
copy /y "%~1\Boot\EFI_EX\bootmgfw_EX.efi" "S:\EFI\Microsoft\Boot\bootmgfw.efi" >nul
copy /y "%~1\Boot\EFI_EX\bootmgfw_EX.efi" "S:\EFI\Boot\boot%EFIARCH%.efi" >nul
call :COPY_EX_FONTS "%~1"
echo   2023-signed boot manager installed.
exit /b 0

:COPY_EX_FONTS
rem %1 = Windows folder with Boot\Fonts_EX; the files lose the _EX suffix on S:
if not exist "%~1\Boot\Fonts_EX\" exit /b 0
mkdir "S:\EFI\Microsoft\Boot\Fonts" >nul 2>&1
for %%F in ("%~1\Boot\Fonts_EX\*_EX.ttf") do (
    set "FN=%%~nF"
    copy /y "%%~fF" "S:\EFI\Microsoft\Boot\Fonts\!FN:~0,-3!.ttf" >nul
)
exit /b 0

:FIND_PROTECTED
rem Disks holding the selected ISO and the WinPE boot media. No ( ) blocks: %DOL% changes in :DISK_OF.
set "PROT_ISO="
set "PROT_BOOT="
call :DISK_OF %ISO_PATH:~0,1%
set "PROT_ISO=%DOL%"
if not defined BOOTSRC exit /b 0
if /i "%BOOTSRC%"=="X" exit /b 0
call :DISK_OF %BOOTSRC%
set "PROT_BOOT=%DOL%"
exit /b 0

:DISK_OF
rem %1 = drive letter -> DOL = disk number. "detail volume" marks the volume's disk with "*" (any language).
set "DOL="
> "%TEMP%\dv.txt" echo select volume %1
>> "%TEMP%\dv.txt" echo detail volume
rem WinPE has no findstr: "find" picks the lines with "*", the first token must be the "*" itself.
for /f "tokens=1,3" %%A in ('diskpart /s "%TEMP%\dv.txt" ^| find "*"') do if "%%A"=="*" set "DOL=%%B"
exit /b 0

rem XP-BEGIN
:DETECT_XP
rem Windows XP / Server 2003 (NT 5.x Setup): I386\SETUPLDR.BIN on the ISO. No ( ) blocks: see :DETECT_WIM.
set "XP_DIR="
set "XP_X64="
set "XP_SRC=ISO"
if exist "%ISO_PATH%\I386\SETUPLDR.BIN" set "XP_SRC=DIR"
if "%XP_SRC%"=="DIR" set "XP_DIR=I386"
if "%XP_SRC%"=="DIR" if exist "%ISO_PATH%\AMD64\SETUPLDR.BIN" set "XP_X64=1"
if "%XP_SRC%"=="DIR" exit /b 0
7z.exe l -ba "%ISO_PATH%" "I386\SETUPLDR.BIN" 2>nul | find /i "SETUPLDR.BIN" >nul
if not errorlevel 1 set "XP_DIR=I386"
7z.exe l -ba "%ISO_PATH%" "AMD64\SETUPLDR.BIN" 2>nul | find /i "SETUPLDR.BIN" >nul
if not errorlevel 1 set "XP_X64=1"
exit /b 0

:XP_MODE
echo.
echo This ISO is Windows XP / Server 2003 (text-mode Setup from the I386 folder).
if defined XP_X64 (
    echo [ERROR] 64-bit XP / 2003 media - AMD64 folder - is not supported yet.
    pause
    goto MAIN_MENU
)
echo.
echo   [X] Install Windows XP on Disk %DISK_NUM%: ONE partition - MBR, NTFS, active.
echo       The setup files are copied to that partition and XP Setup starts from it
echo       after a reboot; XP is installed onto the same partition.
echo   [B] Back
echo.
echo   XP has no SATA AHCI, NVMe or USB 3 drivers: set SATA to IDE / Compatible
echo   in the BIOS, otherwise Setup stops with a blue screen 0x7B.
echo.
set "MODE="
set /p "MODE=Choose mode (X/B): "
if /i not "%MODE%"=="X" goto MAIN_MENU
if "%FW%"=="UEFI" (
    echo.
    echo [WARNING] This PC booted WinPE in UEFI mode. Windows XP boots only in Legacy BIOS:
    echo           enable CSM / Legacy boot in the firmware before booting from Disk %DISK_NUM%.
    set "GO="
    set /p "GO=Continue anyway? (Y/N): "
    if /i not "!GO!"=="Y" goto MAIN_MENU
)
echo.
echo [WARNING] ALL DATA ON DISK %DISK_NUM% WILL BE ERASED!
set "CONFIRM="
set /p "CONFIRM=Type YES to continue: "
if /i not "%CONFIRM%"=="YES" goto MAIN_MENU

rem Same layout as XP's own winnt.exe / winnt32 "local source" install:
rem   \$WIN_NT$.~LS\I386  full source       \$WIN_NT$.~BT  text-mode boot files + WINNT.SIF
rem   \NTLDR = SETUPLDR.BIN, \NTDETECT.COM, \TXTSETUP.SIF; NT 5 boot code (bootsect /nt52) starts it.
set "XPD=Q"
echo.
echo [1/5] Partitioning Disk %DISK_NUM%: one MBR NTFS partition...
> "%TEMP%\dp.txt" (
    echo select disk %DISK_NUM%
    echo clean
    echo convert mbr
    echo create partition primary
    echo format quick fs=ntfs label="WinXP"
    echo active
    echo assign letter=%XPD%
)
diskpart /s "%TEMP%\dp.txt"
if errorlevel 1 goto XP_FAIL_DP
if not exist "%XPD%:\" goto XP_FAIL_DP

echo.
echo [2/5] Copying the XP source to %XPD%:\$WIN_NT$.~LS\I386...
if "%XP_SRC%"=="DIR" goto XP_COPY_DIR
7z.exe x "%ISO_PATH%" "I386" -o"%XPD%:\$WIN_NT$.~LS" -y >nul
if errorlevel 1 goto XP_FAIL_COPY
7z.exe l -ba "%ISO_PATH%" "$OEM$" 2>nul | find /i "$OEM$" >nul
if not errorlevel 1 7z.exe x "%ISO_PATH%" "$OEM$" -o"%XPD%:\$WIN_NT$.~LS" -y >nul
goto XP_COPIED
:XP_COPY_DIR
xcopy "%ISO_PATH%\I386\*" "%XPD%:\$WIN_NT$.~LS\I386\" /E /H /I /Y /Q >nul
if errorlevel 1 goto XP_FAIL_COPY
if exist "%ISO_PATH%\$OEM$\" xcopy "%ISO_PATH%\$OEM$\*" "%XPD%:\$WIN_NT$.~LS\$OEM$\" /E /H /I /Y /Q >nul
:XP_COPIED
if not exist "%XPD%:\$WIN_NT$.~LS\I386\SETUPLDR.BIN" goto XP_FAIL_COPY
rem Files copied from a CD are read-only; Setup must be able to delete its temporary folders later
attrib -R "%XPD%:\$WIN_NT$.~LS\*" /S /D >nul 2>&1

echo [3/5] Preparing the text-mode boot folder %XPD%:\$WIN_NT$.~BT...
xcopy "%XPD%:\$WIN_NT$.~LS\I386\*" "%XPD%:\$WIN_NT$.~BT\" /E /H /I /Y /Q >nul
if errorlevel 1 goto XP_FAIL_COPY
attrib -R "%XPD%:\$WIN_NT$.~BT\*" /S /D >nul 2>&1
set "XP_SIF_OLD="
if exist "%XPD%:\$WIN_NT$.~BT\WINNT.SIF" set "XP_SIF_OLD=1"
if exist "%XPD%:\$WIN_NT$.~BT\WINNT.SIF" ren "%XPD%:\$WIN_NT$.~BT\WINNT.SIF" WINNT.ORI
call :XP_WRITE_DATA "%XPD%:\$WIN_NT$.~BT\WINNT.SIF"
if defined XP_SIF_OLD call :XP_MERGE_SIF "%XPD%:\$WIN_NT$.~BT\WINNT.ORI" "%XPD%:\$WIN_NT$.~BT\WINNT.SIF"

echo [4/5] Copying the Setup loader to %XPD%:\ ...
copy /y "%XPD%:\$WIN_NT$.~LS\I386\SETUPLDR.BIN" "%XPD%:\NTLDR" >nul
if errorlevel 1 goto XP_FAIL_COPY
copy /y "%XPD%:\$WIN_NT$.~LS\I386\NTDETECT.COM" "%XPD%:\NTDETECT.COM" >nul
if errorlevel 1 goto XP_FAIL_COPY
copy /y "%XPD%:\$WIN_NT$.~LS\I386\TXTSETUP.SIF" "%XPD%:\TXTSETUP.SIF" >nul
if errorlevel 1 goto XP_FAIL_COPY
if exist "%XPD%:\$WIN_NT$.~LS\I386\BOOTFONT.BIN" copy /y "%XPD%:\$WIN_NT$.~LS\I386\BOOTFONT.BIN" "%XPD%:\BOOTFONT.BIN" >nul

echo [5/5] Writing the Windows XP boot code (NT 5)...
bootsect.exe /nt52 %XPD%: /mbr
if errorlevel 1 (
    echo [ERROR] bootsect failed: the disk is not bootable.
    pause
    goto MAIN_MENU
)
echo.
echo ========================================================================
echo   Remove the USB drive and reboot. Boot from Disk %DISK_NUM% in Legacy BIOS mode:
echo   the blue Windows XP Setup starts. Install to the existing partition C:
echo   and choose "Leave the current file system intact (no changes)".
echo   Do NOT format it: the setup files are on that partition.
if defined XP_SIF_OLD echo   Your I386\WINNT.SIF answers are used: [Data] replaced, Repartition / AutoPartition removed.
echo ========================================================================
pause
goto MAIN_MENU

:XP_WRITE_DATA
rem %1 = WINNT.SIF to create. [Data] tells text-mode Setup it runs from a local source on this disk.
> "%~1" (
    echo [Data]
    echo MsDosInitiated="1"
    echo floppyless="1"
    echo AutoPartition="0"
    echo UseSignatures="no"
    echo InstallDir="\WINDOWS"
    echo winntupgrade="no"
    echo win9xupgrade="no"
    echo OriSrc="A:\I386"
    echo OriTyp="5"
)
exit /b 0

:XP_MERGE_SIF
rem %1 = the ISO's WINNT.SIF, %2 = ours (already has [Data]). Append the user's answers, except:
rem   the [Data] section (ours wins) and Repartition / AutoPartition, which would wipe or pick
rem   another partition and lose the setup files. No delayed expansion: "!" in values must survive.
setlocal DisableDelayedExpansion
set "SKIP="
for /f "usebackq delims=" %%L in ("%~1") do (
    > "%TEMP%\sifl.txt" echo(%%L
    set "HDR="
    find "[" "%TEMP%\sifl.txt" >nul && (find "=" "%TEMP%\sifl.txt" >nul || set "HDR=1")
    if defined HDR (
        set "SKIP="
        find /i "[Data]" "%TEMP%\sifl.txt" >nul && set "SKIP=1"
    )
    set "DROP="
    if defined SKIP set "DROP=1"
    if defined SKIP if not defined HDR find /i "UnattendedInstall" "%TEMP%\sifl.txt" >nul && (set "DROP=" & set "XP_UNATT=1")
    if not defined HDR find /i "Repartition" "%TEMP%\sifl.txt" >nul && set "DROP=1"
    if not defined HDR find /i "AutoPartition" "%TEMP%\sifl.txt" >nul && set "DROP=1"
    if defined XP_UNATT >> "%~2.data" echo(%%L
    if not defined XP_UNATT if not defined DROP >> "%~2.rest" echo(%%L
    set "XP_UNATT="
)
if exist "%~2.data" type "%~2.data" >> "%~2"
if exist "%~2.rest" type "%~2.rest" >> "%~2"
del "%~2.data" "%~2.rest" >nul 2>&1
del "%TEMP%\sifl.txt" >nul 2>&1
endlocal
exit /b 0

:XP_FAIL_DP
echo [ERROR] DiskPart failed: the XP partition was not created.
pause
goto MAIN_MENU

:XP_FAIL_COPY
echo [ERROR] Copying the XP setup files failed.
pause
goto MAIN_MENU
rem XP-END

:INSTALL_DONEecho.
echo ========================================================================
echo   WINDOWS INSTALLATION COMPLETE!
echo   Remove USB drive and press any key to reboot into Windows OOBE.
echo ========================================================================
pause
wpeutil reboot
goto MAIN_MENU
'@

    # cmd.exe needs CRLF: with LF only (script fetched by irm) goto/call can miss labels
    # Windows XP (32-bit only) is installed from the x86 WinPE; the x64 WinPE does not carry that part of the wizard
    if ($TargetArch -ne "x86") { $menuCmd = [regex]::Replace($menuCmd, '(?ms)^rem XP-BEGIN\r?\n.*?^rem XP-END\r?\n', '') }
    [System.IO.File]::WriteAllText((Join-Path $peSys32 "winpe_menu.cmd"), ($menuCmd -replace "`r?`n", "`r`n"), [System.Text.Encoding]::ASCII)

    $startnetPath = Join-Path $peSys32 "startnet.cmd"
    $startnetContent = @(
        "@echo off",
        "wpeinit",
        "call winpe_menu.cmd"
    ) -join "`r`n"
    [System.IO.File]::WriteAllText($startnetPath, $startnetContent, [System.Text.Encoding]::ASCII)

    Write-Host "    -> Saving WinPE changes (commit)..." -ForegroundColor Cyan
    & dism.exe /Unmount-Wim /MountDir:"$mountDir" /Commit
    if ($LASTEXITCODE -ne 0) { throw "Saving boot.wim failed" }
    $mounted = $false
} finally {
    if ($mounted) {
        & dism.exe /Unmount-Wim /MountDir:"$mountDir" /Discard | Out-Null
    }
}

if ($SecureBoot2023) {
    # after the LCU the WIM keeps superseded data: export it again to shrink it
    Write-Host "    -> Compressing the updated boot.wim..." -ForegroundColor Gray
    $bootNew = Join-Path $workRoot "boot_new.wim"
    & dism.exe /Export-Image /SourceImageFile:"$dstBootWim" /SourceIndex:1 /DestinationImageFile:"$bootNew" /Compress:max /Bootable | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Export of boot.wim failed" }
    Move-Item -LiteralPath $bootNew -Destination $dstBootWim -Force
}

# 5. Build the compact bootable WinPE ISO
$stamp = (Get-Date).ToString("yyyy-MM")
$outIso = Join-Path $outputDir "WinPE_${TargetArch}_${stamp}.iso"
$etfsboot = Join-Path $isoDir "boot\etfsboot.com"
$efisys   = if ($efisysEx) { $efisysEx } else { Join-Path $isoDir "efi\microsoft\boot\efisys.bin" }

if (-not (Test-Path $etfsboot)) { throw "BIOS boot loader not found: $etfsboot" }
if (-not (Test-Path $efisys)) { throw "UEFI boot loader not found: $efisys" }

Write-Host "    -> Creating the WinPE ISO: $outIso" -ForegroundColor Cyan
& $oscdimg -m -o -u2 -udfver102 "-bootdata:2#p0,e,b$etfsboot#pEF,e,b$efisys" $isoDir $outIso
if ($LASTEXITCODE -ne 0) { throw "oscdimg.exe failed (code $LASTEXITCODE)" }

$hash = (Get-FileHash -Path $outIso -Algorithm SHA256).Hash
$sizeMb = [math]::Round((Get-Item $outIso).Length / 1MB, 1)
Write-Host ""
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "                   WINPE ISO BUILT SUCCESSFULLY!                         " -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "File   : $outIso ($sizeMb MB)" -ForegroundColor White
Write-Host "SHA256 : $hash" -ForegroundColor Gray

Remove-Item -Path $workRoot -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path $mountDir -Recurse -Force -ErrorAction SilentlyContinue
