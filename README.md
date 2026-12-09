# my-w10 — Динамічний конструктор Windows 10 IoT Enterprise LTSC 2021 (x86 / x64)

Автоматизований конструктор для збирання полегшеного, оновленого та оптимізованого ISO-образу **Windows 10 Enterprise LTSC 2021 (`x86` або `x64`)** для старих і слабких ПК.

Підтримувані еталонні образи (`uk-ua`):
- **`x86`**: `uk-ua_windows_10_enterprise_ltsc_2021_x86_dvd_aa372ed6.iso`
- **`x64`**: `uk-ua_windows_10_enterprise_ltsc_2021_x64_dvd_816da3c3.iso`

## Швидкий старт (1 команда)

1. Відкрийте **PowerShell** від імені **Адміністратора**.
2. Запустіть конструктор:
   ```powershell
   irm https://raw.githubusercontent.com/andysu/my-w10/main/start.ps1 | iex
   ```
   *(Або завантажте/склонуйте репозиторій та запустіть `start.cmd`.)*
3. Коли скрипт запропонує надати оригінальний ISO Windows 10 LTSC, оберіть:
   - **`[1]`** — покладіть `.iso` у теку `input_iso\` (або вкажіть/перетягніть шлях до файлу);
   - **`[2]`** — вставте пряме посилання (**URL**), і конструктор сам завантажить ISO у `input_iso\`.
4. Далі все виконується автоматично:
   - завантажуються компоненти та `tools\oscdimg.exe` з репозиторію;
   - через `fetch_updates.ps1` автоматично визначається архітектура ISO (`x86` / `x64`), знаходяться й викачуються актуальні оновлення безпеки (`LCU` + `.NET`) із Microsoft Update Catalog у `updates\<arch>\`;
   - `build_pipeline.ps1` розпаковує ISO, інтегрує `.NET Framework 3.5`, оновлення безпеки (`SSU` -> `LCU` -> `.NET`), драйвери `drivers\<arch>\` (`Intel RST x86` / `Intel RST x64 WHQL`), офлайн-твіки, `post_install.ps1` (`$OEM$\$1\`) та ярлик `Install_Apps.cmd`, а також стискає `install.wim` в `install.esd`;
   - готовий завантажувальний ISO (`BIOS + UEFI` для Ventoy) зберігається в `output\`.

## Документація
Детальний опис архітектури, процедури збирання, драйверів та всіх оптимізацій дивіться у [docs/LTSC_BUILD_GUIDE.md](docs/LTSC_BUILD_GUIDE.md).
