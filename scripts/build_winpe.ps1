param(
    [Parameter(Mandatory = $true)]
    [string]$WorkDir,
    [Parameter(Mandatory = $true)]
    [string]$IsoPath,
    [ValidateSet("x86", "x64")]
    [string]$TargetArch = "x64",
    [string]$ScratchDir      # put work_winpe\ and mount\ on this folder (use an SSD)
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

if (-not (Test-Path $IsoPath)) { throw "ISO файл не знайдено: $IsoPath" }
if (-not (Test-Path $oscdimg)) { throw "Не знайдено oscdimg.exe: $oscdimg" }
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

    Write-Host "    -> Завантаження 7-Zip ($TargetArch) для інтеграції в WinPE..." -ForegroundColor Cyan
    try {
        Invoke-WebRequest -Uri $msiUrl -OutFile $msiTmp -UseBasicParsing
        if (Test-Path $msiExt) { Remove-Item $msiExt -Recurse -Force }
        $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList "/a `"$msiTmp`" /qn TARGETDIR=`"$msiExt`"" -Wait -PassThru
        if ($proc.ExitCode -ne 0) { throw "msiexec завершився з кодом $($proc.ExitCode)" }

        $foundExe = Get-ChildItem -Path $msiExt -Filter "7z.exe" -Recurse | Select-Object -First 1
        $foundDll = Get-ChildItem -Path $msiExt -Filter "7z.dll" -Recurse | Select-Object -First 1
        if (-not $foundExe -or -not $foundDll) { throw "Не знайдено 7z.exe / 7z.dll у розпакованому MSI." }

        Copy-Item -Path $foundExe.FullName -Destination $sevenZipExe -Force
        Copy-Item -Path $foundDll.FullName -Destination $sevenZipDll -Force
        Write-Host "    [OK] 7-Zip ($TargetArch) підготовлено." -ForegroundColor Green
    } finally {
        Remove-Item $msiTmp -Force -ErrorAction SilentlyContinue
        Remove-Item $msiExt -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Leftovers of an interrupted build: an image still mounted in a mount folder makes the next mount fail
# (0xC1420114) and Remove-Item cannot delete it. Discard such mounts, clean up DISM, then verify the folders are gone.
function Clear-StaleMounts([string[]]$Dirs) {
    foreach ($d in $Dirs) {
        if (Test-Path $d) { & dism.exe /English /Unmount-Wim /MountDir:"$d" /Discard 2>&1 | Out-Null }
    }
    & dism.exe /English /Cleanup-Wim 2>&1 | Out-Null
    foreach ($d in $Dirs) {
        if (Test-Path $d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
        if (Test-Path $d) {
            throw "Тека $d досі зайнята (змонтований образ або відкриті файли). Закрийте Провідник/антивірус у цій теці або перезавантажте ПК і повторіть."
        }
    }
}
# 2. Prepare work folders
Clear-StaleMounts @($mountDir, $workRoot)
foreach ($dir in @($workRoot, $mountDir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
New-Item -ItemType Directory -Path $isoDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $isoDir "sources") -Force | Out-Null

# 3. Copy the minimum boot files from the ISO
Write-Host "    -> Монтування джерела ISO та витягування бази WinPE..." -ForegroundColor Cyan
$mountResult = Mount-DiskImage -ImagePath $IsoPath -PassThru
$driveLetter = ($mountResult | Get-Volume).DriveLetter
$srcRoot = "${driveLetter}:"

try {
    $srcBootWim = Join-Path $srcRoot "sources\boot.wim"
    if (-not (Test-Path $srcBootWim)) { throw "У вибраному ISO відсутній sources\boot.wim" }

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

    # Export ONLY index 1 (Microsoft Windows PE) for the smallest size
    $dstBootWim = Join-Path $isoDir "sources\boot.wim"
    Write-Host "    -> Експорт чистого WinPE (індекс 1) у boot.wim..." -ForegroundColor Cyan
    & dism.exe /Export-Image /SourceImageFile:"$srcBootWim" /SourceIndex:1 /DestinationImageFile:"$dstBootWim" /Compress:max
    if ($LASTEXITCODE -ne 0) { throw "Помилка експорту boot.wim індекс 1" }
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
Write-Host "    -> Монтування WinPE для додавання інструментів та драйверів..." -ForegroundColor Cyan
$mounted = $false
try {
    & dism.exe /Mount-Wim /WimFile:"$dstBootWim" /Index:1 /MountDir:"$mountDir"
    if ($LASTEXITCODE -ne 0) { throw "Не вдалося змонтувати boot.wim" }
    $mounted = $true

    if ($hasDrivers) {
        Write-Host "    -> Інтеграція драйверів ($TargetArch)..." -ForegroundColor Cyan
        & dism.exe /Image:"$mountDir" /Add-Driver /Driver:"$driversArchDir" /Recurse
        if ($LASTEXITCODE -ne 0) { Write-Host "    [УВАГА] Деякі драйвери не інтегрувалися (код $LASTEXITCODE)" -ForegroundColor Yellow }
    }

    $peSys32 = Join-Path $mountDir "Windows\System32"
    Copy-Item -Path $sevenZipExe -Destination (Join-Path $peSys32 "7z.exe") -Force
    Copy-Item -Path $sevenZipDll -Destination (Join-Path $peSys32 "7z.dll") -Force
    # bootsect.exe is needed for Legacy (MBR) installs. Many boot.wim images already have it in System32 (owned by
    # TrustedInstaller, so it cannot be overwritten); otherwise copy it from boot\ of the ISO (same architecture as WinPE).
    $bootsectSrc = Join-Path $isoDir "boot\bootsect.exe"
    $bootsectDst = Join-Path $peSys32 "bootsect.exe"
    if (Test-Path $bootsectDst) {
        Write-Host "    [OK] bootsect.exe уже є у WinPE." -ForegroundColor DarkGray
    } elseif (Test-Path $bootsectSrc) {
        try { Copy-Item -Path $bootsectSrc -Destination $bootsectDst -Force -ErrorAction Stop }
        catch { Write-Host "    [УВАГА] Не вдалося скопіювати bootsect.exe у WinPE: $($_.Exception.Message)" -ForegroundColor Yellow }
    } else {
        Write-Host "    [УВАГА] У ISO немає boot\bootsect.exe — встановлення в режимі Legacy (MBR) з WinPE не запише завантажувальний код." -ForegroundColor Yellow
    }

    $menuCmd = @'
@echo off
setlocal EnableDelayedExpansion
title my-w10 WinPE Installer ^& Recovery

:MAIN_MENU
cls
echo ========================================================================
echo                  my-w10 WinPE: ISO Installer ^& Tools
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

if "%ISO_COUNT%"=="0" echo   [!] No .iso files found automatically.
echo.
echo   [M] Enter path to .iso manually
echo   [D] Show disk list (diskpart)
echo   [C] Open Command Prompt (cmd.exe)
echo   [R] Reboot PC
echo.
set "PICK="
set /p "PICK=Select ISO number or action (1-%ISO_COUNT%/M/D/C/R): "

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
    set /p "ISO_PATH=Full path to .iso: "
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
echo.
echo Available physical disks:
echo ------------------------------------------------------------------------
echo list disk | diskpart
echo ------------------------------------------------------------------------
echo.
set "DISK_NUM="
set /p "DISK_NUM=Enter target Disk number (e.g. 0) or B to go back: "
if /i "%DISK_NUM%"=="B" goto MAIN_MENU
if "%DISK_NUM%"=="" goto SELECT_DISK

echo.
echo Select installation mode for Disk %DISK_NUM%:
echo   [1] Direct Install - UEFI (GPT)   [Recommended for x64]
echo   [2] Direct Install - Legacy (MBR) [Recommended for x86 / old PCs]
echo   [3] Copy ISO to temp 6GB partition on Disk %DISK_NUM% (Setup from HDD)
echo   [B] Back
echo.
set "MODE="
set /p "MODE=Choose mode (1/2/3/B): "
if /i "%MODE%"=="B" goto MAIN_MENU
if not "%MODE%"=="1" if not "%MODE%"=="2" if not "%MODE%"=="3" goto SELECT_DISK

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
    echo create partition efi size=100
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
echo.
echo [1/3] Partitioning Disk %DISK_NUM%: 6GB Setup partition + Windows partition...
rem DiskPart cannot shrink a partition that is not formatted yet, so both partitions are created with their final sizes.
> "%TEMP%\dp.txt" (
    echo select disk %DISK_NUM%
    echo clean
    echo convert mbr
    echo create partition primary size=6144
    echo format quick fs=ntfs label="WinSetup"
    echo active
    echo assign letter=T
    echo create partition primary
    echo format quick fs=ntfs label="Windows"
)
diskpart /s "%TEMP%\dp.txt"
if errorlevel 1 (
    echo [ERROR] DiskPart failed!
    pause
    goto MAIN_MENU
)
echo.
echo [2/3] Extracting full ISO to T:\...
7z.exe x "%ISO_PATH%" -o"T:\" -y
if errorlevel 1 (
    echo [ERROR] Extraction failed!
    pause
    goto MAIN_MENU
)
echo.
echo [3/3] Making T:\ bootable (MBR)...
bootsect.exe /nt60 T: /mbr
if errorlevel 1 (
    echo [ERROR] bootsect failed: T:\ is not bootable.
    pause
    goto MAIN_MENU
)
echo.
echo ========================================================================
echo   DONE! Remove USB drive and reboot to start Windows Setup from HDD!
echo   In Setup, install Windows to the "Windows" partition; the 6GB
echo   "WinSetup" partition can be deleted afterwards.
echo ========================================================================
pause
goto MAIN_MENU

:INSTALL_DONE
echo.
echo ========================================================================
echo   WINDOWS INSTALLATION COMPLETE!
echo   Remove USB drive and press any key to reboot into Windows OOBE.
echo ========================================================================
pause
wpeutil reboot
goto MAIN_MENU
'@

    [System.IO.File]::WriteAllText((Join-Path $peSys32 "winpe_menu.cmd"), $menuCmd, [System.Text.Encoding]::ASCII)

    $startnetPath = Join-Path $peSys32 "startnet.cmd"
    $startnetContent = @(
        "@echo off",
        "wpeinit",
        "call winpe_menu.cmd"
    ) -join "`r`n"
    [System.IO.File]::WriteAllText($startnetPath, $startnetContent, [System.Text.Encoding]::ASCII)

    Write-Host "    -> Збереження змін у WinPE (Commit)..." -ForegroundColor Cyan
    & dism.exe /Unmount-Wim /MountDir:"$mountDir" /Commit
    if ($LASTEXITCODE -ne 0) { throw "Помилка збереження boot.wim" }
    $mounted = $false
} finally {
    if ($mounted) {
        & dism.exe /Unmount-Wim /MountDir:"$mountDir" /Discard | Out-Null
    }
}

# 5. Build the compact bootable WinPE ISO
$stamp = (Get-Date).ToString("yyyy-MM")
$outIso = Join-Path $outputDir "WinPE_${TargetArch}_${stamp}.iso"
$etfsboot = Join-Path $isoDir "boot\etfsboot.com"
$efisys   = Join-Path $isoDir "efi\microsoft\boot\efisys.bin"

if (-not (Test-Path $etfsboot)) { throw "Не знайдено завантажувач BIOS: $etfsboot" }
if (-not (Test-Path $efisys)) { throw "Не знайдено завантажувач UEFI: $efisys" }

Write-Host "    -> Генерація WinPE ISO: $outIso" -ForegroundColor Cyan
& $oscdimg -m -o -u2 -udfver102 "-bootdata:2#p0,e,b$etfsboot#pEF,e,b$efisys" $isoDir $outIso
if ($LASTEXITCODE -ne 0) { throw "Помилка oscdimg.exe (код $LASTEXITCODE)" }

$hash = (Get-FileHash -Path $outIso -Algorithm SHA256).Hash
$sizeMb = [math]::Round((Get-Item $outIso).Length / 1MB, 1)
Write-Host ""
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "                   WINPE ISO УСПІШНО ЗІБРАНО!                            " -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "Файл   : $outIso ($sizeMb МБ)" -ForegroundColor White
Write-Host "SHA256 : $hash" -ForegroundColor Gray

Remove-Item -Path $workRoot -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path $mountDir -Recurse -Force -ErrorAction SilentlyContinue
