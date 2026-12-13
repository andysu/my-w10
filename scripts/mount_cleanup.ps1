# Cleanup after an interrupted build (window closed, Ctrl+C, reboot), dot-sourced by build_pipeline.ps1 and build_winpe.ps1.
# Leftovers that break the next build:
#   - dism.exe / DismHost.exe still running on our folders;
#   - images still mounted (or registered as mounted after a reboot) in mount\, mount_re\, mount_def\;
#   - registry hives of the image (SOFTWARE, SYSTEM, NTUSER.DAT...) still loaded by a killed DISM, which lock the files;
#   - the source ISO still attached as a virtual drive;
#   - mount folders whose files belong to TrustedInstaller, so Remove-Item cannot delete them.

function Test-PathUnder([string]$Path, [string[]]$Roots) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $p = $Path.TrimEnd('\') + '\'
    foreach ($r in $Roots) {
        if ([string]::IsNullOrWhiteSpace($r)) { continue }
        if ($p.StartsWith($r.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Stop-StaleDism([string[]]$Roots) {
    $ErrorActionPreference = "Continue"
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='dism.exe' or Name='DismHost.exe'" -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }
    $alive = @{}
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | ForEach-Object { $alive[[int]$_.ProcessId] = $true }
    # dism.exe that works on our folders
    $ours = @()
    foreach ($p in $procs) {
        if ($p.Name -ine 'dism.exe') { continue }
        $cmd = [string]$p.CommandLine
        foreach ($r in $Roots) {
            if ($r -and $r.Length -gt 3 -and $cmd.IndexOf($r.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase) -ge 0) { $ours += $p; break }
        }
    }
    $ourIds = @($ours | ForEach-Object { [int]$_.ProcessId })
    # their DismHost.exe, and DismHost.exe whose dism.exe is already gone (it still holds the mounted image)
    $hosts = @($procs | Where-Object {
        $_.Name -ieq 'DismHost.exe' -and (($ourIds -contains [int]$_.ParentProcessId) -or -not $alive.ContainsKey([int]$_.ParentProcessId))
    })
    foreach ($p in @($ours) + @($hosts)) {
        Write-Host "    -> Stopping leftover $($p.Name) (PID $($p.ProcessId)) of an interrupted build..." -ForegroundColor Yellow
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
    }
    if ($ours.Count + $hosts.Count -gt 0) { Start-Sleep -Seconds 3 }
}

function Dismount-StaleHives([string[]]$Dirs) {
    # A killed DISM leaves the offline hives of the image loaded as HKLM\{guid}E:/.../config/SOFTWARE etc.
    # They lock the files, so neither /Unmount-Wim nor Remove-Item can free the folder until they are unloaded.
    $ErrorActionPreference = "Continue"
    $hives = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\hivelist' -ErrorAction SilentlyContinue
    if (-not $hives) { return }
    foreach ($h in $hives.PSObject.Properties) {
        if ($h.Name -notlike '\REGISTRY\*') { continue }
        $file = ([string]$h.Value).Trim([char]0, [char]32)   # hivelist values end with a NUL character
        $hit = $false
        foreach ($d in $Dirs) {
            if (-not $d -or $d.Length -lt 4) { continue }
            $rel = $d.Substring(2).TrimEnd('\') + '\'          # E:\my-w10\mount -> \my-w10\mount\ (the file is a \Device\... path)
            $slash = $d.TrimEnd('\').Replace('\', '/') + '/'   # DISM names the key after the path with forward slashes
            if ($file.IndexOf($rel, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                $h.Name.IndexOf($slash, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hit = $true; break }
        }
        if (-not $hit) { continue }
        $key = $h.Name -replace '^\\REGISTRY\\MACHINE\\', 'HKLM\' -replace '^\\REGISTRY\\USER\\', 'HKU\'
        Write-Host "    -> Unloading leftover registry hive $(($file -split '\\')[-1])..." -ForegroundColor Yellow
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
        & reg.exe unload "$key" 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Host "       [WARNING] Could not unload $key (code $LASTEXITCODE)." -ForegroundColor Yellow }
    }
}

function Get-RegisteredMounts {
    # DISM keeps its mounts in the registry, so they survive a reboot even when the folder no longer works
    Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\WIMMount\Mounted Images' -ErrorAction SilentlyContinue | ForEach-Object {
        $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
        if ($p -and $p.'Mount Path') { [pscustomobject]@{ MountPath = [string]$p.'Mount Path'; WimPath = [string]$p.'WIM Path' } }
    }
}

function Remove-FolderForce([string]$Dir) {
    $ErrorActionPreference = "Continue"   # native tools write to stderr; under "Stop" PowerShell 5.1 would abort on it
    if (-not (Test-Path -LiteralPath $Dir)) { return }
    Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath $Dir)) { return }
    # Files of a mounted Windows image belong to TrustedInstaller: take ownership for Administrators (SID, so it
    # works in any language), grant full control, then delete again
    & icacls.exe "$Dir" /setowner "*S-1-5-32-544" /T /C /Q 2>&1 | Out-Null
    & icacls.exe "$Dir" /grant "*S-1-5-32-544:(OI)(CI)F" /T /C /Q 2>&1 | Out-Null
    & attrib.exe -R -S -H "$Dir\*" /S /D 2>&1 | Out-Null
    Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction SilentlyContinue
}

# $Dirs: mount folders and work folders to empty. $Roots: folders whose DISM processes and mounts are ours.
function Clear-StaleMounts {
    param([string[]]$Dirs, [string[]]$Roots, [string]$IsoPath)
    $ErrorActionPreference = "Continue"
    $Roots = @($Roots | Where-Object { $_ }) + @($Dirs | Where-Object { $_ })

    Stop-StaleDism $Roots

    if ($IsoPath -and (Test-Path -LiteralPath $IsoPath)) {
        $img = Get-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue
        if ($img -and $img.Attached) {
            Write-Host "    -> Detaching the source ISO left attached by an interrupted build..." -ForegroundColor Yellow
            Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
        }
    }

    # every registered mount inside our folders, plus the mount folders themselves
    $mounts = @(@(Get-RegisteredMounts | Where-Object { Test-PathUnder $_.MountPath $Roots } | ForEach-Object { $_.MountPath }) +
        @($Dirs | Where-Object { $_ -and (Test-Path -LiteralPath (Join-Path $_ 'Windows')) }) | Sort-Object -Unique)
    Dismount-StaleHives (@($Dirs) + @($mounts))
    foreach ($m in $mounts) {
        Write-Host "    -> Discarding the leftover mounted image in $m..." -ForegroundColor Yellow
        & dism.exe /English /Unmount-Wim /MountDir:"$m" /Discard 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            # "needs remount" / "invalid" state (for example after a reboot): remount, then discard
            & dism.exe /English /Remount-Wim /MountDir:"$m" 2>&1 | Out-Null
            & dism.exe /English /Unmount-Wim /MountDir:"$m" /Discard 2>&1 | Out-Null
        }
    }
    & dism.exe /English /Cleanup-Wim 2>&1 | Out-Null
    & dism.exe /English /Cleanup-Mountpoints 2>&1 | Out-Null
    Dismount-StaleHives $Dirs

    foreach ($d in $Dirs) {
        Remove-FolderForce $d
        if (Test-Path -LiteralPath $d) {
            throw "Folder $d is still in use (open files). Close Explorer and other programs in this folder, or restart the PC, and run the build again."
        }
    }
}
