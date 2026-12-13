# my-w10 build guide — Windows 10 Enterprise LTSC 2021

This guide describes the structure, the build procedure and the full list of changes made by **`my-w10`**, a builder of tuned bootable ISOs of **Windows 10 Enterprise LTSC 2021 (`x86` / `x64`, build 19044)** for old and low-end PCs and for a multi-boot **Ventoy** stick.

The project targets the Ukrainian (`uk-ua`) edition. For other languages see [Building from an ISO in another language](../README.md#building-from-an-iso-in-another-language).

---

## 1. Build procedure step by step

1. **Start the builder:**
   - Open **PowerShell** as **Administrator** and run:
     ```powershell
     irm https://raw.githubusercontent.com/andysu/my-w10/main/start.ps1 | iex
     ```
   - Or run `start.cmd` locally (`start.ps1` elevates itself if needed).
2. **Work folder:**
   - When started from the web, `start.ps1` creates `C:\my-w10-builder` (or uses the current folder when started from the repository) and downloads the current scripts, configs, drivers and `tools\oscdimg.exe` from GitHub (`andysu/my-w10`).
   - It creates `input_iso\`, `updates\`, `output\`, `tools\`, `work\`, `mount\`.
3. **Source ISO:**
   - The script looks for `input_iso\*.iso`. If there is none, it offers:
     - **`[1]`** open `input_iso\` (drop the `.iso` there) or type/drag the full path to a local `.iso`;
     - **`[2]`** paste a direct **URL**; the builder downloads the ISO into `input_iso\`;
     - **`[3]`** show the reference images (`x86`: `uk-ua_windows_10_enterprise_ltsc_2021_x86_dvd_aa372ed6.iso`, `SHA256` `11AC3ECFA6A4B1DDE99A52A9AA4D12DB1EA976B40F20C08F04F412C49F6E2944`; `x64`: `uk-ua_windows_10_enterprise_ltsc_2021_x64_dvd_816da3c3.iso`, `SHA256` `041AFAC3B8693971C4CEA9B28C336C3FB0F08D88A15B13FD2EB1F948E2003775`, `MD5` `06F556A76729445A6088FD81DCEB9E97`) and open a web search for the original image.
   - The builder checks the `SHA256` of the chosen image and detects its architecture.
4. **Security updates (`scripts\fetch_updates.ps1`, called by the pipeline only after the architecture is read from `install.wim`):**
   - Queries the **Microsoft Update Catalog** for the newest cumulative update (`Cumulative Update for Windows 10 Version 21H2 for <arch>-based Systems`), `.NET Framework 4.8.1` (KB5011048), the `.NET 3.5/4.8.1` cumulative update, and the Setup / Safe OS Dynamic Updates, and resolves direct `.msu` / `.cab` links.
   - Uses the cache in `updates\<arch>\` (by name and `KB`), so files are not downloaded twice and `x86` / `x64` never mix.
5. **Image pipeline (`scripts\build_pipeline.ps1`):**
   - Checks free disk space (`>= 15 GB` recommended). Temporary files go to `-ScratchDir` when given (`start.ps1` offers an SSD folder when the work folder is on an HDD). Leftover mounts of an interrupted build are discarded first (`DISM /Unmount-Wim /Discard`, `/Cleanup-Wim`).
   - Mounts and copies the ISO to `work\ISO_Files\`, clears `Read-Only`, converts a source `install.esd` to `install.wim` when needed and reads the architecture from `install.wim` itself (it stops instead of guessing if that fails). Only then are updates and drivers downloaded for that architecture.
   - Picks the newest `.msu` of that architecture: LCU (+SSU), `.NET 4.8.1` (KB5011048), `.NET CU` (ndp481). If any is missing the build stops (override: `-AllowMissingUpdates`). It also downloads the **Setup DU** and **Safe OS DU** (type detected from the catalog description) and the official **Microsoft Defender update kit**.
   - Requires a valid **Microsoft Corporation** signature on every `.msu`/`.cab` and on the Defender script; an invalid signature stops the build.
   - Expands the Setup DU into the setup `sources\` folder.
   - Adds `drivers\<arch>\` to `boot.wim` (every index: `1` WinPE, `2` Setup). With `-ServiceBootWim` it also adds SSU + LCU, runs `/ResetBase` and re-exports with maximum compression; this is off by default because it is two more long DISM passes and setup is already updated by the Setup DU.
   - Mounts `install.wim` (index `1`) into `mount\` and in **one pass**:
     - enables `.NET Framework 3.5` from `sources\sxs` (mandatory, before the updates so that the .NET CU patches 3.5 too);
     - adds `SSU-*.cab` first, then the `LCU` and `.NET` cabs, prints the kernel build "before → after" and verifies the NetFx3 state and the `RollupFix` / `KB5011048` / `DotNetRollup` packages;
     - services the recovery environment `Windows\System32\Recovery\winre.wim`: SSU + Safe OS DU, `/ResetBase`, re-export;
     - adds `drivers\<arch>\`;
     - applies offline registry tweaks (`AllowTelemetry=0`, `DODownloadMode=0`, `DisableWindowsConsumerFeatures=1`, `DiagTrack\Start=4`, `StartupDelayInMSec=0`);
     - cleans `WinSxS` with `DISM /StartComponentCleanup /ResetBase`: superseded component versions are removed, so the image is several hundred MB smaller. Windows Update keeps working, but the updates integrated into the image cannot be uninstalled. `-NoResetBase` keeps them removable.
   - Commits `install.wim`, applies the Microsoft Defender update kit (`DefenderUpdateWinImage.ps1`), prints a summary of everything integrated and compresses the image into `install.esd` (`/Compress:recovery`).
   - Deletes `sources\sxs` from the ISO: .NET 3.5 is already enabled in the image (if it is ever turned off, `post_install.ps1` enables it again from Windows Update). `-KeepSxs` keeps the folder.
   - Copies `scripts\post_install.ps1` to the ISO root and to `sources\$OEM$\$1\post_install.ps1`, creates the `Install_Apps.cmd` shortcut on the public desktop and keeps a copy of the drivers in `ISO_Files\drivers\`.
   - Builds the bootable ISO (`BIOS + UEFI`) `output\Win10_IoT_LTSC_2021_<arch>_<YYYY-MM>.iso` with `tools\oscdimg.exe`, computes its `SHA256` and removes `work\` and `mount\`.
6. **After setup on the target PC (`C:\post_install.ps1`):**
   - After the first sign-in, open `Install_Apps.cmd` on the desktop and pick the optimizations and apps.
   - Automatic mode `[1]` installs the base (tuning, drivers, WinGet, runtimes, Windows Terminal, privacy) and then asks yes/no for each optional app that is missing: Office LTSC 2024 (default no), PDF viewer, 7-Zip, Firefox (default yes), WPD and the light apps (default no). Nothing optional is installed without a "yes".
   - **Principle:** only `.NET Framework 3.5`, updates and drivers are integrated into the image; everything else (WinGet, runtimes, Windows Terminal, Office, apps) is installed on the running system, mostly through WinGet.

---

## 2. Repository contents

| Path | Purpose |
| :--- | :--- |
| `start.ps1` / `start.cmd` | Bootstrapper from GitHub, folder setup, ISO selection/download, pipeline orchestration |
| `config/build.json` | Build settings (`githubUser`, `targetArch`, `windowsVersion`, `appsMode`, `outputIsoPrefix`, `referenceIsos`) |
| `scripts/fetch_tools.ps1` | Checks `tools\oscdimg.exe` and downloads it from GitHub when missing |
| `scripts/fetch_updates.ps1` | Finds and downloads the security / .NET updates and Dynamic Updates from the Microsoft Update Catalog |
| `scripts/build_pipeline.ps1` | Full cycle: ISO extraction, DISM servicing, drivers, offline tweaks, ESD and `oscdimg.exe` |
| `scripts/build_winpe.ps1` | Builds the compact `WinPE_<arch>_<YYYY-MM>.iso` with `7-Zip`, `Explorer++`, drivers and the `winpe_menu.cmd` wizard |
| `scripts/post_install.ps1` | Interactive post-setup configuration: optimizations, privacy, drivers from Windows Update, software |
| `drivers/x86/Intel_RST_14.8.18.1066_32bit_AHCI/` | Modified signed Intel RST `x86` driver (`iaAHCIC.inf`, `iaStorA.sys`, `iaStorF.sys`, certificate `Win-RAID CA.cer`) |
| `drivers/x64/Intel_RST_14.8.16.1063_64bit_AHCI/` | Official WHQL Intel RST `x64` driver from the Microsoft Update Catalog (`iaahcic.inf`, `iaStorA.sys`, `iaStorF.sys`, `iaAHCIC.cat`) |
| `drivers/x64/Intel_RST_VMD_19.5.7.1058_64bit/` | WHQL Intel RST VMD driver (`iaStorVD.inf`) from the Microsoft Update Catalog: Tiger Lake (`DEV_9A0B`), also Alder / Raptor Lake |
| `drivers/x64/Intel_RST_VMD_20.2.6.1025_64bit/` | WHQL Intel RST VMD driver (`iaStorVD.inf`, Windows 10 19041+) from the Microsoft Update Catalog: Alder Lake, Raptor Lake, Meteor Lake, Arrow Lake (`DEV_467F`, `A77F`, `7D0B`, `AD0B`) |
| `tools/oscdimg.exe` | Creates the bootable ISO (`BIOS + UEFI`) |

---

## 3. Optimizations and changes

### System tuning (`post_install.ps1`, section `[2]`)
* **Hardware-aware:** detects the system disk type (SSD/eMMC or HDD), RAM size, the size of `C:` and whether the PC is a laptop. `SysMain` is disabled on SSD only (on HDD it speeds up app launch); memory compression is disabled only with 16 GB of RAM or more; hibernation is turned off on SSD and set to reduced on HDD (`powercfg /h /type reduced`, keeps fast startup); the power plan is "High performance" on desktops and "Balanced" on laptops; `Compact OS` is enabled on disks up to 64 GB; Edge Startup Boost and background mode are turned off.
* **Memory and CPU:** sets `SvcHostSplitThresholdInKB` to the actual RAM size (`Win32_PhysicalMemory`) to reduce the number of `svchost.exe` processes.
* **Disk and storage:** disables `NTFS LastAccess` updates and Reserved Storage (`ReservedStorage=Disabled` via `DISM`, frees 7–10 GB), clears the Explorer folder view cache (`Bags`, `BagMRU`).
* **UI and services:** turns off transparency, window animation (`MinAnimate="0"`), `GameDVR`, removes drag and menu delays (`DragFullWindows="0"`, `MenuShowDelay="200"`, `UserPreferencesMask`, `KeyboardDelay="0"`), sets `MapsBroker`/`StorSvc` to `Manual` and disables `CscService`/`SharedAccess`.
* **Search and taskbar:** the `WSearch` indexing service runs (`Automatic`) and indexing of `C:` is allowed, so apps can be found in Start by typing their name. The taskbar search box (`SearchboxTaskbarMode=0`), Task View button (`ShowTaskViewButton=0`) and Meet Now (`HideSCAMeetNow=1`) are hidden for the current, all existing and all new users (`C:\Users\Default\NTUSER.DAT`).
* **Desktop and browser:** adds "This PC" and the user folder icons to the desktop for all users, enables Windows Update + Microsoft Update (`IsContinuousInnovationOptedIn=1`) and makes **Firefox** use the light **H.264** codec on YouTube (blocks heavy AV1/VP9 through `policies.json`).

### Drivers from Windows Update (`post_install.ps1`, section `[1b]`)
* Restores driver delivery from Windows Update if it was disabled (`DriverSearching\SearchOrderConfig=1`; removes `ExcludeWUDriversInQualityUpdate` and `DontSearchWindowsUpdate`).
* When online, searches Windows Update for `Type='Driver'` updates that are not installed and installs them at once through the Windows Update Agent API, instead of waiting for the scheduled scan.

### Telemetry and privacy (`post_install.ps1`, section `[10]`)
* Disables the `DiagTrack`, `dmwappushservice`, `WerSvc`, `lfsvc` (location) services and 7 diagnostic scheduled tasks (`schtasks`).
* Blocks telemetry (`AllowTelemetry=0`), Cortana, web search in Start, `ConsumerFeatures`, `SoftLanding`, peer-to-peer update delivery (`DODownloadMode=0`), the activity history (`PublishUserActivities=0`, `UploadUserActivities=0`), location (`ConsentStore\location="Deny"`) and automatic map updates.
* Disables `WPBT` (`DisableWpbtExecution=1`, vendor software injected from BIOS/UEFI), device metadata downloads, background UWP apps (`GlobalUserDisabled=1`), the advertising ID, online speech recognition, `TIPC`, automatic sample submission to Defender (`SubmitSamplesConsent=2`) and extra Edge personalization/shortcuts. Device metadata (icons and descriptions) is blocked, driver delivery is not.

### Software (`post_install.ps1`, sections `[1]`, `[3]`–`[9a]`)

| App / component | Why |
| :--- | :--- |
| **`.NET Framework 3.5`** | Integrated into the image (`post_install.ps1` only checks it and enables it if needed). Compatibility with classic Windows apps, banking/accounting clients and utilities. |
| **WinGet** | Microsoft's package manager; installed first in automatic mode. LTSC has no Microsoft Store, so `App Installer` is installed together with its Store dependencies from `DesktopAppInstaller_Dependencies.zip` (`VCLibs`, `UI.Xaml`, `WindowsAppRuntime`): provisioned for new users and registered for the current one. |
| **Runtimes** (`[3a]`) | Visual C++ 2015–2022 (`x86`/`x64`), .NET 10 Desktop Runtime (`x64` + `x86`), WebView2, DirectX June 2010, PowerShell 7 through WinGet; VC++/.NET/WebView2 fall back to official Microsoft links. |
| **Windows Terminal** | Modern terminal with tabs and proper UTF-8. Installed with `winget install Microsoft.WindowsTerminal`, fallback: the official `Windows10_PreinstallKit` (with `VCLibs` and `UI.Xaml`). Adds an "Open in Windows Terminal" context menu entry; making it the default console needs Windows 11 22H2, Windows 10 cannot do it. |
| **Microsoft Office LTSC 2024 Professional Plus** | `ProPlus2024Volume` through ODT (channel `PerpetualVL2024`, `x86`/`x64`, `uk-ua`). `MondoVolume` was removed: the current ODT rejects it with "Invalid product MondoVolume specified". Activation through your KMS/MAK. |
| **PDF viewer** | View and print PDFs (SumatraPDF for the lightest option on weak PCs, or Adobe Reader). |
| **7-Zip** | Fast, light free archiver (`7z`, `zip`, `rar`, `iso`, …) with minimal CPU and RAM use. |
| **Mozilla Firefox (MSI)** | Browser with `policies.json` set to **H.264** on YouTube (blocks heavy AV1/VP9, so video does not stutter on old CPUs). |
| **WPD (Windows Privacy Dashboard)** | Portable privacy audit tool: check and further block telemetry, manage firewall rules for data-collection hosts and remove unneeded components. |
| **Light apps** (`[9a]`, interactive mode) | IrfanView, MPC-HC, Everything, Notepad++ instead of Photos, Movies & TV, fast file search and an editor, which LTSC does not have. |

---

## 4. Writing and booting with Ventoy (`x64` UEFI + `x86` Legacy BIOS)

`scripts\build_pipeline.ps1` builds hybrid ISOs with two boot loaders (`etfsboot.com` for Legacy BIOS and `efisys.bin` for UEFI), so both images (`x86` and `x64`) can live on one **Ventoy** stick.

### Partition style: `MBR` or `GPT`
* **Choose `MBR`** (`Option -> Partition Style -> MBR` in `Ventoy2Disk.exe`, the default).
* **Why `MBR`:** Ventoy creates the main partition for the `.iso` files and a hidden FAT32 `VTOYEFI` partition, so the stick boots both in **Legacy BIOS** (old PCs) and in **UEFI** (modern PCs).
* **Why not `GPT`:** old Legacy BIOS boards often do not see or cannot boot GPT sticks. Use `GPT` only for drives over 2 TB or for UEFI-only use.
* **Secure Boot:** to install `x64` on a PC with Secure Boot on, enable `Option -> Secure Boot Support` in `Ventoy2Disk.exe` (the first boot on such a PC needs a one-time MOK key enrollment).

### Preparing and booting
1. Install Ventoy on the stick with **`MBR`** and copy both files from `output\` to its main partition:
   - `Win10_IoT_LTSC_2021_x64_<YYYY-MM>.iso`
   - `Win10_IoT_LTSC_2021_x86_<YYYY-MM>.iso`
2. The boot mode is chosen in the motherboard **boot menu** (`F8` / `F11` / `F12` / `Esc`):
   - **`x64` (UEFI):** choose **`UEFI: <stick name>`** → in Ventoy pick `Win10_IoT_LTSC_2021_x64_...iso` → `Boot in normal mode`. The target disk must be **GPT**.
   - **`x86` (Legacy BIOS):** choose the stick **without** the `UEFI:` prefix (on UEFI boards enable **CSM / Legacy Boot** first) → in Ventoy pick `Win10_IoT_LTSC_2021_x86_...iso` → `Boot in normal mode`. The target disk must be **MBR**.
   - *(Note: a 64-bit UEFI cannot start the `x86` image; boot the stick in Legacy mode for it.)*

### Alternative: compact WinPE (`scripts\build_winpe.ps1`)
If the `Win10_...iso` does not start in Ventoy's `Normal mode` on the target PC, choose mode `[2]` or `[3]` in `start.ps1` to build `output\WinPE_<arch>_<YYYY-MM>.iso` (~300–380 MB, no Windows ADK needed). One WinPE is built per run, for the architecture of the chosen ISO: build from an `x64` ISO for 64-bit UEFI PCs and from an `x86` ISO for old 32-bit PCs.
- based on the clean `boot.wim` (index 1) of the source ISO, with `drivers\<arch>\`, `7z.exe` / `7z.dll`, `Explorer++` 1.4.0 (GPL-3.0, from its GitHub release, checked by SHA256; menu item `[E]`; skipped if the download fails), optionally **WinNTSetup** (menu item `[W]`: installs Windows 2000/XP/2003 and Vista…11 from ISO/WIM/ESD with drivers, unattended files and tweaks; freeware by JFX, closed source, downloadable only from the links in the [MSFN thread](https://msfn.org/board/topic/149612-winntsetup-v542/) (the author's MEGA folder, last known 2026-12-13: <https://mega.nz/folder/ObATya7C#oR2t79bT-4MGjKxOAYwkbQ>, which `start.ps1` opens; msfn.org is sometimes unreachable, the thread has the current link), so it is not fetched automatically: put the downloaded archives (`start.ps1` offers to open the MSFN page and this folder when the archive for the architecture is missing; the author publishes one per architecture: `WinNTSetup_v542_x86.rar` and `WinNTSetup_v542_x64.rar`; `arm64` and the `v425_Legacy` build are not needed) or the unpacked folders into `<WorkDir>\tools\winntsetup\` and the build unpacks them and picks the `WinNTSetup*.exe` of the right architecture), an English (US) keyboard by default (`[K]` switches to the ISO's layout), `diskpart`, `dism`, `bcdboot`, `bootsect` and the auto-started `winpe_menu.cmd` wizard;
- **Windows XP / Server 2003 (32-bit) from the x86 WinPE** (the x64 WinPE leaves this part out): when the selected ISO (or an XP CD attached as a drive, listed in the menu as `X:\  - Windows XP setup CD`) has `I386\SETUPLDR.BIN`, the wizard offers mode `[X]`. It erases the disk, creates **one** MBR NTFS active partition, copies the setup files to it the way XP's own `winnt.exe` / `winnt32` "local source" does (`$WIN_NT$.~LS\I386`, `$WIN_NT$.~BT` with `WINNT.SIF`, `SETUPLDR.BIN` as `NTLDR`, `NTDETECT.COM`, `TXTSETUP.SIF`) and writes the NT 5 boot code (`bootsect /nt52 /mbr`). An `I386\WINNT.SIF` answer file on the ISO is kept: only its `[Data]` section is replaced (its `UnattendedInstall` stays), and `Repartition` / `AutoPartition` are removed so Setup cannot wipe the partition with its own files. After a reboot the text-mode XP Setup starts from the disk; install to that partition and keep the file system. Legacy BIOS only; XP has no SATA AHCI / NVMe / USB 3 drivers (set SATA to IDE in the BIOS). 64-bit XP (`AMD64`) is not supported yet. Not yet tested on real XP media.
- **Secure Boot.** `start.ps1` asks which UEFI boot manager to put on the WinPE ISO:
  - `[1]` the stock one signed with the 2011 certificate (default): old PCs and most new ones;
  - `[2]` signed with the 2023 certificate (`build_winpe.ps1 -SecureBoot2023`): for PCs where the 2011 boot manager is revoked (BlackLotus mitigation) or whose firmware trusts only *Windows UEFI CA 2023*. The builder adds the newest SSU + LCU from `updates\<arch>\` to WinPE and takes `bootmgfw_EX.efi`, the `_EX` fonts and `efisys_EX.bin` from it. With Secure Boot on, such media does **not** start on PCs without the 2023 certificate. The wizard then also puts the 2023 boot manager on the disks it makes bootable.
- the wizard reads how the PC booted WinPE (`PEFirmwareType`: UEFI or Legacy BIOS), shows it in the header and offers the matching mode by default; a mode that does not match asks for confirmation;
- the disk with the chosen `.iso` and the disk WinPE was booted from cannot be selected as the target;
- finds `*.iso` files on the Ventoy stick and offers:
  1. **Direct install - UEFI (GPT):** EFI (260 MB, also fits 4K-sector disks) + MSR + Windows, extracts `install.esd`/`install.wim` + `$OEM$` + drivers, `DISM /Apply-Image`, writes the UEFI boot loader;
  2. **Direct install - Legacy BIOS (MBR):** MBR layout, `DISM /Apply-Image` + `$OEM$` + drivers, writes the BIOS boot loader (`bcdboot` + `bootsect`);
  3. **Windows Setup from the disk** (layout follows how the PC booted, because Windows Setup installs only to GPT in UEFI mode and only to MBR in BIOS mode):
     - UEFI: `GPT` = EFI 260 MB + MSR + `WinSetup` 6 GB (NTFS) + `Windows`;
     - BIOS: `MBR` = active `System` 500 MB + `WinSetup` 6 GB (NTFS) + `Windows`;
     - the whole `.iso` is unpacked to `WinSetup` (NTFS, so `install.wim`/`install.esd` over 4 GB is fine), the boot manager goes to the system partition (taken from WinPE itself, so Secure Boot trusts it), and a BCD entry *my-w10 Windows Setup* boots `WinSetup\sources\boot.wim` from a ramdisk. After a reboot the normal Windows Setup starts from the disk; install Windows to the `Windows` partition. Setup reuses the system partition, so afterwards `WinSetup` can be deleted and the entry removed in `msconfig` → *Boot*;
  4. **Command Prompt (`cmd.exe`):** manual diagnostics and repair.
