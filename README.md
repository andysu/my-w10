# my-w10 — dynamic builder for Windows 10 Enterprise LTSC 2021 (x86 / x64)

An automated builder that produces a slim, fully updated and tuned ISO of **Windows 10 Enterprise LTSC 2021 (`x86` or `x64`, build 19044)** for old and low-end PCs.

> **Language edition.** The project is set up for the **Ukrainian (`uk-ua`)** edition: reference ISO hashes, the Office language and the Firefox build are Ukrainian; the console messages of the scripts are English. Updates, drivers, Dynamic Update and the Defender kit are language-neutral. To build from an ISO in another language, follow [Building from an ISO in another language](#building-from-an-iso-in-another-language) below.

Supported reference images (`uk-ua`):
- **`x86`**: `uk-ua_windows_10_enterprise_ltsc_2021_x86_dvd_aa372ed6.iso`
- **`x64`**: `uk-ua_windows_10_enterprise_ltsc_2021_x64_dvd_816da3c3.iso`

## Editions and support dates

The builder only prepares the image. **Activation and licensing are outside the scope of this project**: the builder contains no product keys and does not change or activate the edition, which stays the one of the source ISO. Use a licence that fits your case.

| Edition | Build | Security updates until |
| :--- | :--- | :--- |
| Windows 10 Enterprise LTSC 2021 (the reference ISOs) | 19044 (21H2) | 12 January 2027 |
| Windows 10 IoT Enterprise LTSC 2021 | 19044 (21H2) | 13 January 2032 |
| Windows 11 Enterprise LTSC 2024 | 26100 (24H2) | 9 October 2029 |
| Windows 11 IoT Enterprise LTSC 2024 | 26100 (24H2) | 10 October 2034 |

Enterprise LTSC 2021 and IoT Enterprise LTSC 2021 share the build and the cumulative updates, so the builder handles both the same way. The LTSC 2024 editions are Windows 11 and are not supported by this builder.

## Quick start (one command)

1. Open **PowerShell** as **Administrator**.
2. Run the builder:
   ```powershell
   irm https://raw.githubusercontent.com/andysu/my-w10/main/start.ps1 | iex
   ```
   *(Or download/clone the repository and run `start.cmd`.)*
3. When asked for the original Windows 10 LTSC ISO, choose:
   - **`[1]`** put the `.iso` into `input_iso\` (or type/drag the path to the file);
   - **`[2]`** paste a direct download **URL** and the builder downloads the ISO into `input_iso\` itself.
4. Everything else runs automatically:
   - the scripts and `tools\oscdimg.exe` are downloaded from this repository;
   - `build_pipeline.ps1` detects the architecture from `install.wim`, and only then downloads the updates for that architecture from the Microsoft Update Catalog;
   - it integrates, mandatorily, `.NET Framework 3.5` and the security updates (`SSU` → `LCU` → `.NET 4.8.1` → `.NET CU`), plus Setup / Safe OS Dynamic Update, the Microsoft Defender update kit and the storage drivers in `drivers\<arch>\` (`Intel RST`);
   - it applies offline registry tweaks, cleans WinSxS with `/ResetBase`, copies `post_install.ps1` (`$OEM$\$1\`) and the `Install_Apps.cmd` shortcut, compresses `install.wim` into `install.esd` and removes `sources\sxs` (no longer needed once .NET 3.5 is in the image);
   - the bootable ISO (`BIOS + UEFI`, works with Ventoy) is written to `output\`.
5. After Windows is installed, run `Install_Apps.cmd` on the desktop. WinGet, runtimes, Windows Terminal, Office and apps are installed on the running system, mostly through WinGet. Only .NET 3.5, updates and drivers go into the image.
   - Automatic mode `[1]` installs the base: tuning, drivers from Windows Update, WinGet, runtimes, Windows Terminal, privacy settings.
   - **Office and the other apps are optional.** Mode `[1]` asks yes/no for each one that is not installed yet: Office (default **no**), PDF viewer, 7-Zip, Firefox (default yes), WPD and the light apps (default no). Mode `[2]` asks about every item, including the base.

## Build speed: use an SSD

DISM writes tens of thousands of small files while it services an image. On an old HDD the build takes hours; on an SSD it takes a fraction of that.
- `start.ps1` checks the disk of the work folder. If it is an HDD (or a USB disk), it lists the SSDs with more than 30 GB free and offers a folder there for the temporary files (`work\`, `mount\`), for example `E:\my-w10-scratch`. The update cache and the finished ISO stay in the work folder.
- The same option exists as `build_pipeline.ps1 -ScratchDir <folder>` and `build_winpe.ps1 -ScratchDir <folder>`.
- The LCU is no longer added to `boot.wim` by default: that meant two more long DISM passes, and setup itself is already updated by the Setup Dynamic Update. `build_pipeline.ps1 -ServiceBootWim` turns it back on.
- An interrupted build used to leave an image mounted in `mount\`, and the next build then failed with `0xC1420114`. Both scripts now discard leftover mounts and run `DISM /Cleanup-Wim` before they start, and stop with a clear message if a folder is still in use.

## Drivers

Only the storage drivers in `drivers\<arch>\` are integrated, so that setup sees the disk. Network drivers are not: after setup, Windows Update installs drivers for devices that have none.
- `x86`: Intel RST 14.8 AHCI (SATA controllers of older chipsets).
- `x64`: Intel RST 14.8 AHCI, plus **Intel RST VMD** (`iaStorVD`, WHQL packages from the Microsoft Update Catalog). Laptops with Intel 11th gen and newer (Dell, HP, Lenovo…) often ship with Intel VMD on, and without this driver setup finds no NVMe disk. RST VMD `19.5.7.1058` covers Tiger Lake (11th gen); `20.2.6.1025` covers Alder Lake, Raptor Lake, Meteor Lake and Arrow Lake (12th gen to Core Ultra 200). Where both match, Windows picks the newer one.
- **No `x86` VMD driver exists**, and these laptops are UEFI-only (no CSM), so they cannot run 32-bit Windows 10: install `x64`. If setup still finds no disk, turn VMD off in the BIOS (for example `Storage → AHCI/NVMe`).
- For `x86`, drivers do not need a signature (per Microsoft's DISM documentation, one is required only for 64-bit images). Any `.inf` driver placed in `drivers\<arch>\<name>\` is added to `install.wim` and `boot.wim`.

How Windows Update delivers drivers after setup, and what `post_install.ps1` adds:
- Windows 10 installs drivers from Windows Update for devices that have **no driver** (device installation setting `SearchOrderConfig=1`), but only during the scheduled scan, often hours after setup, and only once the PC is online.
- Newer drivers for devices that already work are offered as optional updates (Settings → Update & Security → View optional updates).
- Step `[1b]` of `post_install.ps1` restores driver delivery if a third-party tweaker disabled it (`SearchOrderConfig`, `ExcludeWUDriversInQualityUpdate`, `DontSearchWindowsUpdate`), then searches Windows Update for missing drivers right away and installs them through the Windows Update Agent API.

## Building from an ISO in another language

The build steps, updates and drivers do not depend on the language. Only the following places do. Change them in a fork (or in your local copy) and run `start.cmd` from it.

1. **Get the source ISO.** Use an original Windows 10 Enterprise LTSC 2021 ISO (`x86` and/or `x64`) in the target language, for example `en-us_windows_10_enterprise_ltsc_2021_x64_dvd_d289cf96.iso`. Take its `SHA256` from the publisher (Visual Studio subscriptions / VLSC) or compute it with `Get-FileHash -Algorithm SHA256`.
   - Do **not** add a language pack to the Ukrainian image instead. Installing from an ISO in the target language gives a fully localized setup, WinRE, `sources\sxs` and inbox components.
2. **Reference ISOs** — `config/build.json` → `referenceIsos`: set `fileName`, `sha256` (and optionally `sha1` / `md5`) for each architecture. These are used to verify the ISO and to show the user which image to get.
3. **Fallback reference list** — `start.ps1`, the `$refIsos` array: the same values. It is used when `start.ps1` runs through `irm | iex` without `config/build.json`. Keep both places identical. (An unknown hash is not fatal: the build prints the hash and continues, but the check is only useful with the right values.)
4. **Office language** — `scripts/post_install.ps1`, ODT configuration: `<Language ID="uk-ua" />` → your culture code (`en-us`, `de-de`, `pl-pl`, …), or `MatchOS` to follow the Windows display language. Also update the `uk-ua` text in the two `Write-Host` lines and the menu item `(UA)` next to it.
5. **Firefox language** — `scripts/post_install.ps1`, the two `download.mozilla.org` URLs: `lang=uk` → `lang=en-US`, `lang=de`, `lang=pl`, …
6. **Output name (optional)** — `config/build.json` → `outputIsoPrefix` (default `Win10_IoT_LTSC_2021`), for example `Win10_LTSC_2021_en-us`.
7. **Script messages** — the console text of `start.cmd`, `start.ps1`, `scripts/*.ps1` and the WinPE menu is English, so nothing to change. Prompts also accept Ukrainian answers (`так`, `т`, `Н`). Keep the files in UTF-8 with BOM and CRLF (`start.ps1` UTF-8 **without** BOM), which `.github/workflows/validate.yml` checks.
8. **Nothing to change** for `fetch_updates.ps1` (LCU, .NET, Dynamic Update are language-neutral), the Defender kit, `drivers\`, WinGet packages, or the registry tweaks: they use GUIDs and registry names, not localized display names.
9. **Check the result.** Run the build, then confirm in the log that the step summary lists the LCU, `KB5011048`, the .NET CU and `NetFx3 : Enabled`. Install in a VM and check that the setup, the lock screen and Office are in the target language.

Adding a second language *next to* Ukrainian (two editions from one repository) works the same way: add both sets of entries to `referenceIsos`/`$refIsos` (the ISO is matched by hash) and make the Office/Firefox language follow the system with `MatchOS` and a culture lookup (`(Get-Culture).Name`).

## Writing and booting (`Ventoy` / `Rufus`)

- **Ventoy (`x64` + `x86` on one stick):** format the stick with the **`MBR`** partition style (it supports both UEFI and Legacy BIOS) and copy both ISOs from `output\`.
  - **`x64` (UEFI):** in the PC boot menu choose the entry with the **`UEFI:`** prefix (target disk `GPT`) → `Boot in normal mode`.
  - **`x86` (Legacy BIOS):** choose the stick **without** the `UEFI:` prefix (enable `CSM / Legacy Option ROMs` in the BIOS if needed; target disk `MBR`) → `Boot in normal mode`.
  - **Do not use Ventoy's `wimboot mode`:** it boots only `boot.wim` without mounting the ISO, so setup cannot see `install.esd` and asks for a "media/disk driver".
- **Rufus (`MBR`):** if on some PCs (for example some Dell models with a UEFI-first BIOS) the `x86` image does not start in Ventoy's `Normal mode` in Legacy mode, write the `x86` ISO with **Rufus using `MBR`**: it extracts the files to a physical partition and always boots.
- **Compact WinPE (`WinPE_<arch>_<YYYY-MM>.iso`):** `start.ps1` can also build a light WinPE (~300–380 MB) with `7-Zip`, the `Explorer++` file manager (menu item `[E]`), optionally `WinNTSetup` (menu item `[W]`, put its archive from MSFN into `tools\winntsetup\`), `DISM`, `DiskPart`, `BCDBoot`, drivers and the `winpe_menu.cmd` wizard. The keyboard is English (US) by default; `[K]` switches to the ISO's own layout. The x86 WinPE can also prepare a disk for **Windows XP** (32-bit, Legacy BIOS): one partition with the setup files, then XP Setup starts from that disk (see the guide). It boots from Ventoy, detects whether the PC booted in UEFI or Legacy mode, finds the `.iso` on the stick and installs Windows in UEFI (`GPT`) or Legacy (`MBR`) mode, or unpacks the ISO to a `WinSetup` partition and makes the disk boot Windows Setup (UEFI or Legacy). The disk with the ISO and the boot stick are protected from erasing. Optionally it carries the Secure Boot 2023 boot manager. Details in [docs/LTSC_BUILD_GUIDE.md](docs/LTSC_BUILD_GUIDE.md#alternative-compact-winpe-scriptsbuild_winpeps1).

## Documentation

- [docs/LTSC_BUILD_GUIDE.md](docs/LTSC_BUILD_GUIDE.md) — architecture, the build step by step, drivers, Ventoy and every optimization.
- [docs/RECOMMENDATIONS.md](docs/RECOMMENDATIONS.md) — what is implemented for a modern, fast and lean system, and how to make the ISO smaller.
- [TODO.md](TODO.md) — open items.

## Authorship

The code and documentation of this project were written entirely by AI assistants (Google Gemini and Anthropic Claude). The author (andysu) did the supervision and the architecture: goals, design decisions, review and testing on real hardware and virtual machines.

## License

The scripts and documentation are under the [MIT License](LICENSE): use, copy, change, sell or embed them in anything; just keep the copyright and licence notice in copies. Third-party files kept here (the Intel drivers in `drivers/`, `tools/oscdimg.exe`) and the programs a build downloads (7-Zip, Explorer++, WinNTSetup, Windows updates, Office, ...) stay under their own owners' licences (see [NOTICE](NOTICE)).
