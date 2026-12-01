# my-w10 — Динамічний конструктор Windows 10 IoT Enterprise LTSC 2021 (x86)

Автоматизований набір скриптів для збирання полегшеного, оновленого та оптимізованого ISO-образу **Windows 10 IoT Enterprise LTSC 2021 (`x86`)** для старих і слабких ПК.

## Швидкий старт

1. Відкрийте **PowerShell** від імені **Адміністратора**.
2. Запустіть конструктор:
   ```powershell
   irm https://raw.githubusercontent.com/andysu/my-w10/main/start.ps1 | iex
   ```
   Або склонуйте/завантажте репозиторій і запустіть `start.cmd`.
3. Коли скрипт попросить — покладіть оригінальний ISO Windows 10 LTSC у теку `input_iso\`.
4. Конструктор автоматично:
   - завантажить необхідні утиліти (`oscdimg.exe`);
   - знайде та завантажить актуальні оновлення безпеки (LCU + .NET) із Microsoft Update Catalog у `updates\`;
   - інтегрує `.NET Framework 3.5`, оновлення, драйвери `Intel RST x86`, твіки та `post_install.ps1`;
   - збере готовий ISO-образ у `output\`.

## Документація
Детальний опис усіх модифікацій, оптимізацій та драйверів дивіться у [docs/LTSC_BUILD_GUIDE.md](docs/LTSC_BUILD_GUIDE.md).
