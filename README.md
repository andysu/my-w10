# my-w10 — dynamic builder for Windows 10 Enterprise LTSC 2021 (x86 / x64)

An automated builder that produces a slim, fully updated and tuned ISO of **Windows 10 Enterprise LTSC 2021 (`x86` or `x64`, build 19044)** for old and low-end PCs.

> **Language edition.** The project is set up for the **Ukrainian (`uk-ua`)** edition: reference ISO hashes, the Office language, the Firefox build and the console messages of the scripts are Ukrainian. Updates, drivers, Dynamic Update and the Defender kit are language-neutral. To build from an ISO in another language, follow [Building from an ISO in another language](#building-from-an-iso-in-another-language) below.

Supported reference images (`uk-ua`):
- **`x86`**: `uk-ua_windows_10_enterprise_ltsc_2021_x86_dvd_aa372ed6.iso`
- **`x64`**: `uk-ua_windows_10_enterprise_ltsc_2021_x64_dvd_816da3c3.iso`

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
   - it integrates, mandatorily, `.NET Framework 3.5` and the security updates (`SSU` → `LCU` → `.NET 4.8.1` → `.NET CU`), plus Setup / Safe OS Dynamic Update, the Microsoft Defender update kit, the storage drivers in `drivers\<arch>\` (`Intel RST`) and the **wired Ethernet drivers** (onboard, PCI, PCIe; see below);
   - it applies offline registry tweaks, cleans WinSxS with `/ResetBase`, copies `post_install.ps1` (`$OEM$\$1\`) and the `Install_Apps.cmd` shortcut, compresses `install.wim` into `install.esd` and removes `sources\sxs` (no longer needed once .NET 3.5 is in the image);
   - the bootable ISO (`BIOS + UEFI`, works with Ventoy) is written to `output\`.
5. After Windows is installed, run `Install_Apps.cmd` on the desktop. WinGet, runtimes, Windows Terminal, Office and apps are installed on the running system, mostly through WinGet. Only .NET 3.5, updates and drivers go into the image.
   - Automatic mode `[1]` installs the base: tuning, drivers from Windows Update, WinGet, runtimes, Windows Terminal, privacy settings.
   - **Office and the other apps are optional.** Mode `[1]` asks yes/no for each one that is not installed yet: Office (default **no**), PDF viewer, 7-Zip, Firefox (default yes), WPD and the light apps (default no). Mode `[2]` asks about every item, including the base.

## Ethernet drivers: internet right after setup

- `config/net_drivers.json` lists 13 common **wired Ethernet** families: onboard, PCI and PCIe chips from Realtek (RTL8111/8168, RTL810x, RTL8125, RTL8126), Intel (I210/I211, I217/I218, I219, I225, I226), Killer and Marvell/Aquantia, one Hardware ID per family. Wi-Fi and USB adapters are deliberately left out: a cable is the reliable way to get online for the first time, and Windows Update then delivers the Wi-Fi driver.
- Older chips (Intel 82579/82574L, Atheros AR81xx, Broadcom NetXtreme) have no Windows 10 package in the catalog, so they are not in the list. As far as I know Windows 10 ships built-in drivers for many of them, but this was not tested.
- `scripts/fetch_net_drivers.ps1` searches the Microsoft Update Catalog for WHQL drivers for Windows 10 (`Vibranium` = 2004–22H2, so 21H2 / LTSC 2021 is covered). It checks the Microsoft signature, detects the package architecture from the PE header of its `.sys` files and drops older duplicates whose Hardware IDs are covered by a newer package. Results are cached in `drivers_net\<arch>\`. The catalog throttles bursts of searches, so the script paces its requests, retries empty answers, and when the catalog does not answer it keeps the package already in the cache instead of dropping it.
- The packages are added to `install.wim` only (setup itself does not need a network), one by one, so a single failing driver does not stop the build.
- Families with no Windows 10 package in the catalog are skipped and listed at the end of the step. In the December 2026 test run, `x64` covered all 13 families (7 packages, 11 MB) and `x86` covered 7 (4 packages, 8 MB): there are no 32-bit drivers for the newer Intel I217–I226, Realtek RTL8126 and Killer E2x00 chips.
- For `x86`, drivers do not need a signature (DISM requires one only for 64-bit images). To support a chip the catalog lacks, put the vendor's 32-bit driver into `drivers\x86\<name>\`; the pipeline adds every `.inf` there to the image.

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
7. **Script messages (optional)** — the console text of `start.ps1`, `scripts/*.ps1` and the WinPE menu is Ukrainian. Translating it is cosmetic: it does not change what is built. Keep the files in UTF-8 with BOM and CRLF (`start.ps1` UTF-8 **without** BOM), which `.github/workflows/validate.yml` checks.
8. **Nothing to change** for `fetch_updates.ps1` (LCU, .NET, Dynamic Update are language-neutral), the Defender kit, `drivers\`, `config/net_drivers.json`, WinGet packages, or the registry tweaks: they use GUIDs and registry names, not localized display names.
9. **Check the result.** Run the build, then confirm in the log that the step summary lists the LCU, `KB5011048`, the .NET CU and `NetFx3 : Enabled`. Install in a VM and check that the setup, the lock screen and Office are in the target language.

Adding a second language *next to* Ukrainian (two editions from one repository) works the same way: add both sets of entries to `referenceIsos`/`$refIsos` (the ISO is matched by hash) and make the Office/Firefox language follow the system with `MatchOS` and a culture lookup (`(Get-Culture).Name`).

## Writing and booting (`Ventoy` / `Rufus`)

- **Ventoy (`x64` + `x86` on one stick):** format the stick with the **`MBR`** partition style (it supports both UEFI and Legacy BIOS) and copy both ISOs from `output\`.
  - **`x64` (UEFI):** in the PC boot menu choose the entry with the **`UEFI:`** prefix (target disk `GPT`) → `Boot in normal mode`.
  - **`x86` (Legacy BIOS):** choose the stick **without** the `UEFI:` prefix (enable `CSM / Legacy Option ROMs` in the BIOS if needed; target disk `MBR`) → `Boot in normal mode`.
  - **Do not use Ventoy's `wimboot mode`:** it boots only `boot.wim` without mounting the ISO, so setup cannot see `install.esd` and asks for a "media/disk driver".
- **Rufus (`MBR`):** if on some PCs (for example some Dell models with a UEFI-first BIOS) the `x86` image does not start in Ventoy's `Normal mode` in Legacy mode, write the `x86` ISO with **Rufus using `MBR`**: it extracts the files to a physical partition and always boots.
- **Compact WinPE (`WinPE_<arch>_<YYYY-MM>.iso`):** `start.ps1` can also build a light WinPE (~300–380 MB) with `7-Zip`, `DISM`, `DiskPart`, `BCDBoot`, drivers and the `winpe_menu.cmd` wizard. It boots from Ventoy, finds the `.iso` on the stick and installs Windows in UEFI (`GPT`) or Legacy (`MBR`) mode, or unpacks the ISO to a temporary partition to avoid `wimboot` issues.

## Documentation

- [docs/LTSC_BUILD_GUIDE.md](docs/LTSC_BUILD_GUIDE.md) — architecture, the build step by step, drivers, Ventoy and every optimization.
- [docs/RECOMMENDATIONS.md](docs/RECOMMENDATIONS.md) — what is implemented for a modern, fast and lean system, and how to make the ISO smaller.
- [TODO.md](TODO.md) — open items.
