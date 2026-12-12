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
   - `build_pipeline.ps1` визначає архітектуру з `install.wim`, лише після цього завантажує оновлення саме для неї й обов'язково інтегрує `.NET Framework 3.5` та оновлення безпеки (`SSU` -> `LCU` -> `.NET 4.8.1` -> `.NET CU`, з перевіркою архітектури та підсумком збірки ядра) і драйвери `drivers\<arch>\` (`Intel RST x86` / `Intel RST x64 WHQL`), офлайн-твіки, `post_install.ps1` (`$OEM$\$1\`) та ярлик `Install_Apps.cmd` (WinGet, Windows Terminal, Office та програми ставляться вже на встановлену Windows, переважно через WinGet), а також стискає `install.wim` в `install.esd`;
   - готовий завантажувальний ISO (`BIOS + UEFI` для Ventoy) зберігається в `output\`.

## Запис і завантаження (`Ventoy` / `Rufus`)

- **Ventoy (`x64` + `x86` на одній флешці):** форматуйте флешку у схемі **`MBR`** (вона підтримує одночасно і UEFI, і Legacy BIOS) і копіюйте обидва ISO з `output\` на флешку.
  - **`x64` (UEFI):** у Boot Menu ПК обирайте флешку з префіксом **`UEFI:`** (цільовий диск — `GPT`) → `Boot in normal mode`.
  - **`x86` (Legacy BIOS):** у Boot Menu ПК обирайте флешку **без префікса `UEFI:`** (за потреби увімкніть `CSM / Legacy Option ROMs` у BIOS, цільовий диск — `MBR`) → `Boot in normal mode`.
  - **Не використовуйте `wimboot mode`** у Ventoy: у цьому режимі завантажується лише `boot.wim` без монтування самого ISO, через що інсталятор не бачить `install.esd` і запитує «драйвер носія/диска».
- **Rufus (`MBR`):** якщо на деяких ПК (зокрема окремих моделях Dell із UEFI-первинним BIOS) `x86`-образ не стартує у `Normal mode` Ventoy у Legacy-режимі, запишіть `x86` ISO через **Rufus у схемі `MBR`** — це розпаковує файли на фізичний розділ флешки та гарантує запуск.
- **Компактний WinPE (`WinPE_<arch>_<YYYY-MM>.iso`):** у `start.ps1` можна обрати збірку легкого WinPE (~300–380 МБ) із `7-Zip`, `DISM`, `DiskPart`, `BCDBoot`, драйверами та вбудованим майстром `winpe_menu.cmd`. Він завантажується через Ventoy, знаходить `.iso` прямо на флешці й дозволяє встановити Windows у UEFI (`GPT`), Legacy (`MBR`) або розпакувати ISO на тимчасовий розділ диска в обхід проблем `wimboot`.

## Документація
Детальний опис архітектури, процедури збирання, драйверів, налаштування Ventoy та всіх оптимізацій дивіться у [docs/LTSC_BUILD_GUIDE.md](docs/LTSC_BUILD_GUIDE.md). Що впроваджено для сучасної, швидкої та економної системи: [docs/RECOMMENDATIONS.md](docs/RECOMMENDATIONS.md). Відкриті пункти: [TODO.md](TODO.md).
