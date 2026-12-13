# A modern, fast and lean system: what is implemented

Status of `my-w10` as of December 2026. Every recommendation of the earlier report is implemented. Activation and licensing are outside the scope of the project (see [Editions and support dates](../README.md#editions-and-support-dates)).

> Project principle: only **.NET Framework 3.5, updates and drivers** are integrated into the image. Everything else is installed on the running system by `post_install.ps1`, mostly through WinGet.

---

## 1. Image (`scripts/build_pipeline.ps1`)

| What | Where | Required |
| :--- | :--- | :---: |
| `.NET Framework 3.5` from `sources\sxs` (before the updates, so the .NET CU patches it too) | `install.wim` | yes |
| SSU + LCU (newest in the cache) | `install.wim`; `boot.wim` only with `-ServiceBootWim` | yes |
| `.NET Framework 4.8.1` (KB5011048) + `.NET 3.5/4.8.1 CU` (ndp481) | `install.wim` | yes |
| **Safe OS Dynamic Update** + SSU | `winre.wim` (recovery environment) | if in the catalog |
| **Setup Dynamic Update** | setup `sources\` | if in the catalog |
| **Microsoft Defender update kit** (platform, engine, signatures) | `install.wim` | if available |
| Storage drivers `drivers\<arch>\` (Intel RST AHCI; on `x64` also Intel RST VMD for 11th gen and newer) | `install.wim`, `boot.wim`, WinPE | if present |

- Updates and drivers are downloaded **only after** the architecture is read from `install.wim`.
- The Dynamic Update type comes from the catalog description: `SetupUpdate` → Setup DU, `ComponentUpdate` → Safe OS DU. Server packages and "Dynamic Cumulative Update" entries are skipped.
- Every `.msu`, `.cab` and the Defender script must carry a valid **Microsoft Corporation** signature; otherwise the build stops.
- `winre.wim` (and `boot.wim` with `-ServiceBootWim`) are cleaned (`/ResetBase`) and re-exported after servicing.
- Network drivers are not integrated; Windows Update installs them after setup (`post_install.ps1` step `[1b]` triggers the scan at once).
- **Signatures on `x86`:** per Microsoft's DISM documentation, signed drivers are required only for 64-bit images, and 32-bit Windows 10 does not enforce kernel driver signing unless Secure Boot is on, which 32-bit PCs rarely have. Not tested here. Any vendor driver can therefore go into `drivers\x86\` (the modified Intel RST `x86` driver already works this way).
- **Build speed:** keep the temporary files on an SSD (`-ScratchDir`, offered by `start.ps1` when the work folder is on an HDD). On an old HDD the DISM steps take hours.

---

## 2. After setup (`scripts/post_install.ps1`)

### 2.1. Runtimes (step `[3a]`, always in automatic mode)

| Component | WinGet ID | Fallback without WinGet |
| :--- | :--- | :--- |
| Visual C++ 2015–2022 (`x86`; also `x64` on 64-bit) | `Microsoft.VCRedist.2015+.x86` / `.x64` | `aka.ms/vs/17/release/vc_redist.<arch>.exe` |
| .NET 10 Desktop Runtime (`x64` and `x86` on 64-bit) | `Microsoft.DotNet.DesktopRuntime.10` | `aka.ms/dotnet/10.0/windowsdesktop-runtime-win-<arch>.exe` |
| WebView2 Runtime | `Microsoft.EdgeWebView2Runtime` | Microsoft's official bootstrapper |
| DirectX End-User Runtime (June 2010) | `Microsoft.DirectX` | — |
| PowerShell 7 | `Microsoft.PowerShell` | — |

### 2.2. Light apps instead of what LTSC lacks (step `[9a]`, chosen in interactive mode)

| Missing in LTSC | Replacement | WinGet ID |
| :--- | :--- | :--- |
| Photos | IrfanView | `IrfanSkiljan.IrfanView` |
| Movies & TV, Store codecs | MPC-HC (hardware decoding) | `clsid2.mpc-hc` |
| Fast file search | Everything | `voidtools.Everything` |
| Text editor | Notepad++ | `Notepad++.Notepad++` |

### 2.3. Drivers from Windows Update (step `[1b]`)

Restores driver delivery if it was disabled and installs missing drivers from Windows Update at once, instead of waiting for the scheduled scan.

### 2.4. Hardware-aware tuning (step `[2]`)

| Setting | SSD / eMMC | HDD |
| :--- | :--- | :--- |
| SysMain (Superfetch) | off | **on** (speeds up app launch) |
| Hibernation | off | **reduced** (`powercfg /h /type reduced`, keeps fast startup) |

| Setting | Condition | Action |
| :--- | :--- | :--- |
| Memory compression | RAM < 16 GB | **on** (less paging) |
| | RAM ≥ 16 GB | off |
| Power plan | desktop / laptop | "High performance" / "Balanced" |
| Compact OS | `C:` ≤ 64 GB | `compact /compactos:always` |
| Microsoft Edge | always | `StartupBoostEnabled=0`, `BackgroundModeEnabled=0` |
| Memory Integrity (HVCI) | — | not enabled (very slow on old CPUs without MBEC) |

---

## 3. Making the output ISO smaller

Already done: `install.esd` with `/Compress:recovery` (the strongest compression DISM has, about 30 % smaller than a `max`-compressed WIM), `/ResetBase` on `install.wim` and `winre.wim`, removal of `sources\sxs`, re-export of every serviced image, and one architecture per ISO. `build_pipeline.ps1 -NoResetBase` and `-KeepSxs` turn the two size options off.

The sizes below are typical values from servicing Windows 10 21H2 images, not measurements of this project's ISO. Measure your own build before and after.

| Option | Typical saving in the ISO | Trade-off | Verdict |
| :--- | :---: | :--- | :--- |
| **`/ResetBase` on `install.wim`** after the LCU (drops superseded component versions from WinSxS) | 300–600 MB | installed updates cannot be uninstalled; Windows Update keeps working | **implemented** (default) |
| **Remove `sources\sxs`** from the ISO after NetFx3 is integrated | 70–100 MB | `post_install` then enables .NET 3.5 from Windows Update if ever needed (it is already enabled in the image) | **implemented** (default) |
| **Skip the Defender update kit** | 100–150 MB | Defender updates its platform and signatures online in the first hour | optional; keep for offline installs |
| **Remove optional features and capabilities** (Internet Explorer 11, Windows Media Player, WordPad, Math Recognizer, Steps Recorder, Quick Assist, handwriting/speech/OCR language features, Windows Hello Face) with `DISM /Remove-Capability` and `/Disable-Feature /Remove` | 150–400 MB | each removed item must be added back from Windows Update or an FoD source | optional, a curated list |
| Remove index 1 (WinPE) from `boot.wim` | 30–60 MB (WIM already stores shared files once) | loses the "Repair your computer" boot environment of the media | not worth it |
| Remove WinRE from `install.wim` | 400–500 MB | no recovery environment on the installed system | not recommended |
| Delete `support\`, language folders or other setup files | under 20 MB | risk of breaking setup | not worth it |

Remaining options by impact: feature/capability removal, then the Defender kit. Wi-Fi drivers are no longer integrated, which also keeps 100–130 MB Intel Wi-Fi packages out of the image.

---

## 4. Open items

None. Activation and licensing are outside the scope of the project; editions and their support dates are listed in [README.md](../README.md#editions-and-support-dates).
