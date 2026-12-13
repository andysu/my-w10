param(
    [Parameter(Mandatory = $true)]
    [string]$WorkDir,
    [Parameter(Mandatory = $true)]
    [string]$IsoPath,
    [string]$TargetArch = "auto",
    [switch]$KeepWork,
    [switch]$AllowMissingUpdates,
    [switch]$NoResetBase,    # skip /ResetBase on install.wim (keeps integrated updates removable)
    [switch]$KeepSxs,        # keep sources\sxs on the ISO
    [switch]$ServiceBootWim, # also add SSU + LCU to boot.wim (two long DISM passes; Setup DU already updates setup)
    [string]$ScratchDir      # put work\ and mount\ on this folder (use an SSD: DISM is very slow on an HDD)
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# Temporary files (extracted ISO, mount points) go to -ScratchDir when given, otherwise into the work folder
$scratchRoot = if ([string]::IsNullOrWhiteSpace($ScratchDir)) { $WorkDir } else { $ScratchDir }
if (-not (Test-Path $scratchRoot)) { New-Item -ItemType Directory -Path $scratchRoot -Force | Out-Null }
$workRoot   = Join-Path $scratchRoot "work"
$isoDir     = Join-Path $workRoot "ISO_Files"
$mountDir   = Join-Path $scratchRoot "mount"
$updatesRootDir = Join-Path $WorkDir "updates"
$toolsDir       = Join-Path $WorkDir "tools"
$outputDir      = Join-Path $WorkDir "output"
$oscdimg        = Join-Path $toolsDir "oscdimg.exe"

$cfgPath = Join-Path $WorkDir "config\build.json"
$cfg = if (Test-Path $cfgPath) {
    try { Get-Content -Path $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
} else { $null }
$outputIsoPrefix = if ($cfg -and $cfg.outputIsoPrefix) { [string]$cfg.outputIsoPrefix } else { "Win10_IoT_LTSC_2021" }

if (-not (Test-Path $IsoPath)) { throw "ISO file not found: $IsoPath" }
if (-not (Test-Path $oscdimg)) { throw "oscdimg.exe not found: $oscdimg" }

# 1. Check free disk space (at least 15 GB)
$driveRoot = [System.IO.Path]::GetPathRoot((Resolve-Path $scratchRoot).Path)
$driveInfo = Get-PSDrive -Name $driveRoot.TrimEnd(':\') -ErrorAction SilentlyContinue
if ($driveInfo -and ($driveInfo.Free / 1GB) -lt 15) {
    Write-Host "    [WARNING] Less than 15 GB free on $driveRoot ($([math]::Round($driveInfo.Free / 1GB, 1)) GB)." -ForegroundColor Yellow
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
            throw "Folder $d is still in use (a mounted image or open files). Close Explorer/antivirus in this folder or restart the PC and try again."
        }
    }
}
# Prepare clean work folders
Clear-StaleMounts @($mountDir, (Join-Path $scratchRoot "mount_re"), (Join-Path $scratchRoot "mount_def"), $workRoot)
foreach ($d in @($workRoot, $mountDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
New-Item -ItemType Directory -Path $isoDir -Force | Out-Null
New-Item -ItemType Directory -Path $outputDir -Force | Out-Null

# 2. Extract the source ISO
Write-Host "    -> Mounting and extracting the ISO: $IsoPath" -ForegroundColor Cyan
$mountedIso = $null
try {
    $mountedIso = Mount-DiskImage -ImagePath $IsoPath -StorageType ISO -PassThru
    $vol = $mountedIso | Get-Volume
    $driveLetter = $vol.DriveLetter
    if (-not $driveLetter) { throw "Could not get the drive letter of the mounted ISO." }

    & robocopy.exe "$($driveLetter):\" $isoDir /E /R:1 /W:1 /NFL /NDL /NP /MT:8 | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed while copying the ISO (code $LASTEXITCODE)." }
} finally {
    if ($mountedIso) {
        Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
    }
}

# Clear Read-Only attributes
Get-ChildItem -Path $isoDir -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
    try { $_.Attributes = $_.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly) } catch {}
}

$wimFile = Join-Path $isoDir "sources\install.wim"
$esdFile = Join-Path $isoDir "sources\install.esd"
$bootWim = Join-Path $isoDir "sources\boot.wim"

# If the source ISO has install.esd, export it to install.wim
if (-not (Test-Path $wimFile) -and (Test-Path $esdFile)) {
    Write-Host "    -> Converting the source install.esd to install.wim..." -ForegroundColor Gray
    & dism.exe /Export-Image /SourceImageFile:"$esdFile" /SourceIndex:1 /DestinationImageFile:"$wimFile" /Compress:max
    if ($LASTEXITCODE -ne 0) { throw "Export install.esd -> install.wim failed" }
    Remove-Item -Path $esdFile -Force -ErrorAction SilentlyContinue
}
if (-not (Test-Path $wimFile)) { throw "install.wim not found in the extracted ISO." }

# 3. Detect the image architecture ONLY from install.wim (updates are downloaded only after this)
$wimInfo = (& dism.exe /English /Get-WimInfo /WimFile:"$wimFile" /Index:1) -join "`n"
$detectedArch = $null
if ($wimInfo -match 'Architecture\s*:\s*(\S+)') {
    $rawArch = $matches[1].Trim().ToLowerInvariant()
    if ($rawArch -in @("amd64", "x64", "9")) { $detectedArch = "x64" }
    elseif ($rawArch -in @("x86", "0")) { $detectedArch = "x86" }
}
if (-not $detectedArch) { throw "Could not detect the install.wim architecture (DISM: '$rawArch'). Updates are not downloaded blindly." }
if ($TargetArch -in @("x86", "x64") -and $TargetArch -ne $detectedArch) {
    Write-Host "    [WARNING] -TargetArch $TargetArch was given, but the image is ${detectedArch}: using $detectedArch." -ForegroundColor Yellow
}
Write-Host "    [OK] Image architecture (from install.wim): $detectedArch" -ForegroundColor Green

# 3a. Download updates for this architecture (the updates\<arch>\ cache is not downloaded again)
$updatesArchDir = Join-Path $updatesRootDir $detectedArch
$fetchScript = Join-Path $WorkDir "scripts\fetch_updates.ps1"
$winVer = if ($cfg -and $cfg.windowsVersion) { [string]$cfg.windowsVersion } else { "21H2" }
Write-Host "    -> Searching and downloading security and .NET updates for $detectedArch..." -ForegroundColor Cyan
if (Test-Path $fetchScript) {
    & $fetchScript -TargetDir $updatesArchDir -Arch $detectedArch -WindowsVersion $winVer -IncludeDynamic
} else {
    Write-Host "    [WARNING] $fetchScript not found: using only the cache in $updatesArchDir." -ForegroundColor Yellow
}

# 3b. Pick the mandatory set: newest LCU (+SSU inside), .NET 4.8.1 (KB5011048), .NET CU (ndp481)
function Get-KbNumber([System.IO.FileInfo]$File) {
    if ($File.Name -match '(?i)-kb(\d+)') { return [int64]$matches[1] } else { return [int64]0 }
}
function Select-RequiredUpdates {
    param([System.IO.FileInfo[]]$Files, [string]$Arch)
    $archRx = "(?i)-$Arch(?:[-_.])"
    $mine = @($Files | Where-Object { $_.Name -match $archRx })
    foreach ($s in @($Files | Where-Object { $_.Name -notmatch $archRx })) {
        Write-Host "    [INFO] Skipped $($s.Name): not for $Arch" -ForegroundColor DarkGray
    }
    $net481 = $mine | Where-Object { $_.Name -match '(?i)-kb5011048-' } | Select-Object -First 1
    $netCu  = $mine | Where-Object { $_.Name -match '(?i)-ndp481' -and $_.Name -notmatch '(?i)-kb5011048-' } |
        Sort-Object { Get-KbNumber $_ } -Descending | Select-Object -First 1
    # LCU: everything that is not .NET; of several months in the cache take the newest (highest KB number)
    $lcu    = $mine | Where-Object { $_.Name -notmatch '(?i)-ndp\d*|-kb5011048-' } |
        Sort-Object { Get-KbNumber $_ } -Descending | Select-Object -First 1
    return [PSCustomObject]@{ LCU = $lcu; Net481 = $net481; NetCU = $netCu }
}

$candidates = @(Get-ChildItem -Path $updatesArchDir -Filter "*.msu" -ErrorAction SilentlyContinue)
$candidates += @(Get-ChildItem -Path $updatesRootDir -Filter "*.msu" -ErrorAction SilentlyContinue)
$req = Select-RequiredUpdates -Files $candidates -Arch $detectedArch

$missing = @()
if (-not $req.LCU)    { $missing += "LCU (cumulative security update + SSU)" }
if (-not $req.Net481) { $missing += ".NET Framework 4.8.1 (KB5011048)" }
if (-not $req.NetCU)  { $missing += ".NET Framework 3.5/4.8.1 Cumulative Update" }
if ($missing.Count -gt 0) {
    Write-Host ""
    Write-Host "    [!!!] Required updates missing for ${detectedArch}:" -ForegroundColor Red
    $missing | ForEach-Object { Write-Host "          - $_" -ForegroundColor Red }
    if (-not $AllowMissingUpdates) {
        throw "Build stopped: required updates missing in $updatesArchDir (put the .msu files there manually or run again with -AllowMissingUpdates)."
    }
    Write-Host "    [WARNING] Continuing without them (-AllowMissingUpdates)." -ForegroundColor Yellow
}

# Order: LCU (SSU -> LCU) -> .NET 4.8.1 -> .NET CU
$msuFiles = @($req.LCU, $req.Net481, $req.NetCU | Where-Object { $_ })
Write-Host "    [OK] Updates to integrate ($detectedArch):" -ForegroundColor Green
$msuFiles | ForEach-Object { Write-Host "         - $($_.Name)" -ForegroundColor Gray }

$driversArchDir = Join-Path $WorkDir "drivers\$detectedArch"
$hasDrivers = (Test-Path $driversArchDir) -and (@(Get-ChildItem -Path $driversArchDir -Filter "*.inf" -Recurse -ErrorAction SilentlyContinue).Count -gt 0)


# 3c. Digital signatures: everything that goes into the image must be signed by Microsoft
function Assert-MicrosoftSigned([string]$Path) {
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw "The signature of $([System.IO.Path]::GetFileName($Path)) is invalid or not from Microsoft (status: $($sig.Status)). Delete the file from the cache and try again."
    }
}
Write-Host "    -> Checking Microsoft digital signatures..." -ForegroundColor Cyan
foreach ($m in $msuFiles) { Assert-MicrosoftSigned $m.FullName }

# 3d. Dynamic Update: Setup DU (-> sources\) and Safe OS DU (-> WinRE). Wanted, but not mandatory.
function Get-NewestCab([string]$Dir) {
    Get-ChildItem -Path $Dir -Filter "*.cab" -ErrorAction SilentlyContinue | Sort-Object { Get-KbNumber $_ } -Descending | Select-Object -First 1
}
$setupDuCab  = Get-NewestCab (Join-Path $updatesArchDir "dynamic\setupdu")
$safeOsDuCab = Get-NewestCab (Join-Path $updatesArchDir "dynamic\safeos")
foreach ($c in @($setupDuCab, $safeOsDuCab) | Where-Object { $_ }) { Assert-MicrosoftSigned $c.FullName }

# 3e. Official Microsoft Defender update kit for installation images (platform + engine + signatures)
function Get-DefenderKit {
    $defDir = Join-Path $updatesArchDir "defender"
    New-Item -ItemType Directory -Path $defDir -Force | Out-Null
    try {
        # the x64 fwlink returns the current packageVersion; the same number works for x86
        $probe = (Invoke-WebRequest -Uri "https://go.microsoft.com/fwlink/?linkid=2144531" -Method Head -UseBasicParsing -TimeoutSec 60).BaseResponse.ResponseUri.AbsoluteUri
        if ($probe -match 'packageVersion=([0-9.]+)') {
            $ver = $matches[1]
            $verDir = Join-Path $defDir $ver
            if (-not (Test-Path (Join-Path $verDir "defender-dism-$detectedArch.cab"))) {
                $zipUrl = "https://definitionupdates.microsoft.com/packages/content/defender-update-kit-$detectedArch.zip?packageType=DismPackage&packageVersion=$ver&arch=$detectedArch"
                $zip = Join-Path $defDir "kit.zip"
                Write-Host "    -> Downloading Defender update kit $ver ($detectedArch)..." -ForegroundColor Gray
                Invoke-WebRequest -Uri $zipUrl -OutFile $zip -UseBasicParsing -TimeoutSec 1800
                Get-ChildItem -Path $defDir -Directory -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                Expand-Archive -Path $zip -DestinationPath $verDir -Force
                Remove-Item -Path $zip -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {
        Write-Host "    [WARNING] Could not update the Defender update kit: $($_.Exception.Message). Using the cache, if present." -ForegroundColor Yellow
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
Write-Host "    [OK] Signatures checked. Setup DU: $(if ($setupDuCab) { $setupDuCab.Name } else { 'none' }); Safe OS DU: $(if ($safeOsDuCab) { $safeOsDuCab.Name } else { 'none' }); Defender kit: $(if ($defKit) { 'yes' } else { 'none' })" -ForegroundColor Green

# 3f. Expand the .msu files once (the same SSU/LCU are needed for install.wim, WinRE and boot.wim)
$pkgRoot = Join-Path $workRoot "pkgs"
$pkgSets = @()
$pi = 0
foreach ($msu in $msuFiles) {
    $pi++
    $dir = Join-Path $pkgRoot "p$pi"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Write-Host "       Expanding $($msu.Name)..." -ForegroundColor Gray
    & expand.exe -f:* $msu.FullName $dir | Out-Null
    $cabs = @(Get-ChildItem -Path $dir -Filter "*.cab" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^WSUSSCAN' })
    if ($cabs.Count -eq 0) { throw "No .cab packages in $($msu.Name) (damaged or unusual MSU format)." }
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
        if ($LASTEXITCODE -notin @(0, 3010)) { throw "Installing $($c.Name) into $What failed (code $LASTEXITCODE)" }
    }
}

function Dismount-Safe([string]$Dir) {
    & dism.exe /Unmount-Wim /MountDir:"$Dir" /Discard | Out-Null
}

& dism.exe /Cleanup-Wim | Out-Null

# 4. Setup Dynamic Update -> setup sources\
if ($setupDuCab) {
    Write-Host "    -> Setup Dynamic Update -> sources\ ($($setupDuCab.Name))..." -ForegroundColor Cyan
    & expand.exe -F:* $setupDuCab.FullName (Join-Path $isoDir "sources") | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Expanding the Setup DU failed (code $LASTEXITCODE)" }
} else {
    Write-Host "    [INFO] No Setup Dynamic Update: setup stays as on the ISO." -ForegroundColor Yellow
}

# 4a. boot.wim (every index: 1 = WinPE, 2 = Windows Setup): drivers; SSU + LCU, cleanup and compression only with -ServiceBootWim.
# The LCU in boot.wim means two long DISM passes (often the slowest part of the build); setup itself is updated by the Setup DU.
$bootLcu = if ($ServiceBootWim) { $lcuSet } else { $null }
if (-not $ServiceBootWim) { Write-Host "    [INFO] boot.wim: no LCU (faster; to enable: -ServiceBootWim)." -ForegroundColor DarkGray }
if (Test-Path $bootWim) {
    $bootInfo = (& dism.exe /English /Get-WimInfo /WimFile:"$bootWim") -join "`n"
    $bootIdx = @([regex]::Matches($bootInfo, '(?m)^Index\s*:\s*(\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    foreach ($idx in $bootIdx) {
        if (-not $bootLcu -and -not $hasDrivers) { break }
        $bootMounted = $false
        try {
            Write-Host "    -> boot.wim [$idx]: $(if ($bootLcu) { 'SSU + LCU ' })$(if ($hasDrivers) { '+ drivers' })..." -ForegroundColor Cyan
            & dism.exe /Mount-Wim /WimFile:"$bootWim" /Index:$idx /MountDir:"$mountDir"
            if ($LASTEXITCODE -ne 0) { throw "Could not mount boot.wim index $idx" }
            $bootMounted = $true
            if ($bootLcu) {
                Add-Packages $mountDir $bootLcu.Ssu "boot.wim:$idx SSU"
                Add-Packages $mountDir $bootLcu.Main "boot.wim:$idx LCU"
            }
            if ($hasDrivers) {
                & dism.exe /Image:"$mountDir" /Add-Driver /Driver:"$driversArchDir" /Recurse
                if ($LASTEXITCODE -ne 0) { throw "Adding drivers to boot.wim index $idx failed" }
            }
            if ($bootLcu) { & dism.exe /Image:"$mountDir" /Cleanup-Image /StartComponentCleanup /ResetBase | Out-Null }
            & dism.exe /Unmount-Wim /MountDir:"$mountDir" /Commit
            if ($LASTEXITCODE -ne 0) { throw "Saving boot.wim index $idx failed" }
            $bootMounted = $false
        } finally {
            if ($bootMounted) { Dismount-Safe $mountDir }
        }
    }
    if ($bootLcu) {
        Write-Host "    -> Compressing the updated boot.wim..." -ForegroundColor Gray
        $bootNew = Join-Path $workRoot "boot_new.wim"
        foreach ($idx in $bootIdx) {
            & dism.exe /Export-Image /SourceImageFile:"$bootWim" /SourceIndex:$idx /DestinationImageFile:"$bootNew" /Compress:max | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "Export of boot.wim index $idx failed" }
        }
        Move-Item -LiteralPath $bootNew -Destination $bootWim -Force
    }
}

# 5. Main servicing of install.wim in a single mount
Write-Host "    -> Mounting install.wim (index 1)..." -ForegroundColor Cyan
$wimMounted = $false
try {
    & dism.exe /Mount-Wim /WimFile:"$wimFile" /Index:1 /MountDir:"$mountDir"
    if ($LASTEXITCODE -ne 0) { throw "Could not mount install.wim!" }
    $wimMounted = $true

    # Integrated into the image: .NET Framework 3.5 + updates (SSU/LCU, .NET 4.8.1, .NET CU, Safe OS DU, Defender) + drivers.
    # Terminal, WinGet, Office and apps are installed after setup (post_install.ps1).
    $kernelPath = Join-Path $mountDir "Windows\System32\ntoskrnl.exe"
    $buildBefore = (Get-Item $kernelPath -ErrorAction SilentlyContinue).VersionInfo.FileVersionRaw
    $integrated = @()

    # 5.0 .NET Framework 3.5 (mandatory), BEFORE the updates, so the .NET CU patches 3.5 too
    $sxsDir = Join-Path $isoDir "sources\sxs"
    if (-not (Get-ChildItem -Path $sxsDir -Filter "*netfx3*.cab" -ErrorAction SilentlyContinue)) {
        throw "The ISO has no sources\sxs\*netfx3*.cab: cannot integrate .NET Framework 3.5."
    }
    Write-Host "    -> Integrating .NET Framework 3.5 (NetFx3) from sources\sxs..." -ForegroundColor Cyan
    & dism.exe /Image:"$mountDir" /Enable-Feature /FeatureName:NetFx3 /All /Source:"$sxsDir" /LimitAccess
    if ($LASTEXITCODE -notin @(0, 3010)) { throw ".NET Framework 3.5 integration failed (code $LASTEXITCODE)" }
    $integrated += "NetFx3 (.NET Framework 3.5)"

    # 5a. Updates: SSU -> LCU -> .NET 4.8.1 (KB5011048) -> .NET CU
    Write-Host "    -> Integrating security and .NET Framework updates..." -ForegroundColor Cyan
    foreach ($set in $pkgSets) {
        Add-Packages $mountDir $set.Ssu "SSU"
        Add-Packages $mountDir $set.Main "install.wim"
        $integrated += @($set.Main | ForEach-Object { $_.Name })
    }

    $buildAfter = (Get-Item $kernelPath -ErrorAction SilentlyContinue).VersionInfo.FileVersionRaw
    if ($buildBefore -and $buildAfter) {
        Write-Host "    [OK] OS build: $buildBefore -> $buildAfter" -ForegroundColor Green
    }

    # Verify what is actually in the image
    $featInfo = (& dism.exe /English /Image:"$mountDir" /Get-FeatureInfo /FeatureName:NetFx3) -join "`n"
    $netfx3State = if ($featInfo -match '(?m)^State\s*:\s*(\w+)') { $matches[1] } else { "Unknown" }
    $pkgList = (& dism.exe /English /Image:"$mountDir" /Get-Packages /Format:Table) -join "`n"
    Write-Host "    [OK] NetFx3: $netfx3State" -ForegroundColor $(if ($netfx3State -eq "Enabled") { "Green" } else { "Red" })
    if ($netfx3State -ne "Enabled") { throw ".NET Framework 3.5 is not enabled in the image (state: $netfx3State)" }
    foreach ($pat in @("RollupFix", "KB5011048", "DotNetRollup")) {
        $hit = ($pkgList -split "`n" | Where-Object { $_ -match $pat } | Select-Object -First 1)
        if ($hit) { Write-Host "    [OK] $($hit.Trim())" -ForegroundColor Green }
        else { Write-Host "    [INFO] Package '$pat' not found in the DISM list (check the log above)." -ForegroundColor Yellow }
    }

    # 5b. WinRE (Windows\System32\Recovery\winre.wim): SSU + Safe OS Dynamic Update
    $winrePath = Join-Path $mountDir "Windows\System32\Recovery\winre.wim"
    if ((Test-Path -LiteralPath $winrePath) -and ($safeOsDuCab -or ($lcuSet -and $lcuSet.Ssu.Count -gt 0))) {
        Write-Host "    -> Updating the WinRE recovery environment (SSU + Safe OS DU)..." -ForegroundColor Cyan
        $reWork  = Join-Path $workRoot "winre"
        $reMount = Join-Path $scratchRoot "mount_re"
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
            if ($LASTEXITCODE -ne 0) { throw "Could not mount winre.wim" }
            $reMounted = $true
            if ($lcuSet) { Add-Packages $reMount $lcuSet.Ssu "WinRE SSU" }
            if ($safeOsDuCab) { Add-Packages $reMount @($safeOsDuCab) "WinRE Safe OS DU" }
            & dism.exe /Image:"$reMount" /Cleanup-Image /StartComponentCleanup /ResetBase | Out-Null
            & dism.exe /Unmount-Wim /MountDir:"$reMount" /Commit
            if ($LASTEXITCODE -ne 0) { throw "Saving winre.wim failed" }
            $reMounted = $false
        } finally {
            if ($reMounted) { Dismount-Safe $reMount }
        }
        $reNew = Join-Path $reWork "winre_new.wim"
        & dism.exe /Export-Image /SourceImageFile:"$reWim" /SourceIndex:1 /DestinationImageFile:"$reNew" /Compress:max | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Export of winre.wim failed" }
        $origAttr = (Get-Item -LiteralPath $winrePath -Force).Attributes
        (Get-Item -LiteralPath $winrePath -Force).Attributes = "Normal"
        Copy-Item -LiteralPath $reNew -Destination $winrePath -Force
        (Get-Item -LiteralPath $winrePath -Force).Attributes = $origAttr
        Remove-Item -Path $reWork, $reMount -Recurse -Force -ErrorAction SilentlyContinue
        if ($safeOsDuCab) { $integrated += "WinRE: $($safeOsDuCab.Name)" }
    } else {
        Write-Host "    [INFO] WinRE is not updated (no winre.wim or Safe OS DU)." -ForegroundColor Yellow
    }

    # 5c. Add drivers to install.wim
    if ($hasDrivers) {
        Write-Host "    -> Integrating drivers ($detectedArch) into install.wim..." -ForegroundColor Cyan
        & dism.exe /Image:"$mountDir" /Add-Driver /Driver:"$driversArchDir" /Recurse
    }

    # 5d. Offline registry tweaks (settings only, no components)
    Write-Host "    -> Applying offline registry tweaks..." -ForegroundColor Cyan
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

    # 5e. WinSxS cleanup. /ResetBase by default: removes superseded component versions after the LCU
    # (the image is hundreds of MB smaller). Windows Update works as usual, but updates integrated into the image cannot be uninstalled.
    if ($NoResetBase) {
        Write-Host "    -> Cleaning WinSxS (StartComponentCleanup, without /ResetBase)..." -ForegroundColor Cyan
        & dism.exe /Image:"$mountDir" /Cleanup-Image /StartComponentCleanup
    } else {
        Write-Host "    -> Cleaning WinSxS (StartComponentCleanup /ResetBase)..." -ForegroundColor Cyan
        & dism.exe /Image:"$mountDir" /Cleanup-Image /StartComponentCleanup /ResetBase
        if ($LASTEXITCODE -ne 0) {
            Write-Host "    [WARNING] /ResetBase ended with code ${LASTEXITCODE}: running the normal cleanup." -ForegroundColor Yellow
            & dism.exe /Image:"$mountDir" /Cleanup-Image /StartComponentCleanup
        } else {
            $integrated += "WinSxS: /ResetBase (superseded components removed)"
        }
    }

    # Commit the changes
    Write-Host "    -> Saving install.wim..." -ForegroundColor Cyan
    & dism.exe /Unmount-Wim /MountDir:"$mountDir" /Commit
    if ($LASTEXITCODE -ne 0) { throw "Saving install.wim failed" }
    $wimMounted = $false
} finally {
    if ($wimMounted) { Dismount-Safe $mountDir }
}

# 5f. Microsoft Defender update kit (Microsoft's script mounts install.wim itself)
if ($defKit) {
    Write-Host "    -> Updating Microsoft Defender in install.wim (official update kit)..." -ForegroundColor Cyan
    $defMount = Join-Path $scratchRoot "mount_def"
    if (Test-Path $defMount) { Remove-Item -Path $defMount -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $defMount -Force | Out-Null
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $defKit.Script -WorkingDirectory $defMount -Action AddUpdate -ImagePath $wimFile -ImageIndex 1 -Package $defKit.Cab
    if ($LASTEXITCODE -eq 0) {
        $integrated += "Microsoft Defender ($([System.IO.Path]::GetFileName($defKit.Cab)))"
    } else {
        Write-Host "    [WARNING] Defender update kit ended with code ${LASTEXITCODE}: Defender will update through Windows Update." -ForegroundColor Yellow
        Dismount-Safe $defMount
        & dism.exe /Cleanup-Wim | Out-Null
    }
    Remove-Item -Path $defMount -Recurse -Force -ErrorAction SilentlyContinue
} else {
    Write-Host "    [INFO] Defender update kit unavailable: Defender will update through Windows Update." -ForegroundColor Yellow
}

Write-Host "    [OK] Integrated into the image ($($integrated.Count)):" -ForegroundColor Green
$integrated | ForEach-Object { Write-Host "         - $_" -ForegroundColor Gray }

# 6. Compress install.wim -> install.esd
Write-Host "    -> Converting install.wim to install.esd (/compress:recovery)..." -ForegroundColor Cyan
& dism.exe /Export-Image /SourceImageFile:"$wimFile" /SourceIndex:1 /DestinationImageFile:"$esdFile" /Compress:recovery
if ($LASTEXITCODE -ne 0) { throw "Conversion install.wim -> install.esd failed" }
Remove-Item -Path $wimFile -Force -ErrorAction SilentlyContinue

# 6a. sources\sxs is no longer needed: .NET 3.5 is already enabled in the image (verified in step 5).
# If it is ever turned off, post_install.ps1 enables it again from Windows Update.
$sxsOnIso = Join-Path $isoDir "sources\sxs"
if (-not $KeepSxs -and (Test-Path $sxsOnIso)) {
    $sxsMB = [math]::Round(((Get-ChildItem -LiteralPath $sxsOnIso -Recurse -File | Measure-Object Length -Sum).Sum) / 1MB)
    Remove-Item -LiteralPath $sxsOnIso -Recurse -Force
    Write-Host "    [OK] sources\sxs removed from the ISO (-$sxsMB MB)." -ForegroundColor Green
}

# 7. Add post_install.ps1, the Install_Apps.cmd shortcut and a backup copy of the drivers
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

# 8. Build the final ISO
$stamp = (Get-Date).ToString("yyyy-MM")
$outIso = Join-Path $outputDir "${outputIsoPrefix}_${detectedArch}_${stamp}.iso"
$etfsboot = Join-Path $isoDir "boot\etfsboot.com"
$efisys   = Join-Path $isoDir "efi\microsoft\boot\efisys.bin"

if (-not (Test-Path $etfsboot)) { throw "BIOS boot loader not found: $etfsboot" }
if (-not (Test-Path $efisys)) { throw "UEFI boot loader not found: $efisys" }

Write-Host "    -> Creating the bootable ISO: $outIso" -ForegroundColor Cyan
& $oscdimg -m -o -u2 -udfver102 "-bootdata:2#p0,e,b$etfsboot#pEF,e,b$efisys" $isoDir $outIso
if ($LASTEXITCODE -ne 0) { throw "oscdimg.exe failed (code $LASTEXITCODE)" }

$hash = (Get-FileHash -Path $outIso -Algorithm SHA256).Hash
Write-Host ""
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "                    BUILD COMPLETED SUCCESSFULLY!                        " -ForegroundColor Green
Write-Host "=========================================================================" -ForegroundColor Cyan
Write-Host "Finished ISO: $outIso" -ForegroundColor White
Write-Host "SHA256     : $hash" -ForegroundColor Gray

if (-not $KeepWork) {
    Write-Host "-> Removing the temporary work and mount folders..." -ForegroundColor Gray
    Remove-Item -Path $workRoot -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $mountDir -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($extra in @("mount_re", "mount_def")) { Remove-Item -Path (Join-Path $scratchRoot $extra) -Recurse -Force -ErrorAction SilentlyContinue }
}
