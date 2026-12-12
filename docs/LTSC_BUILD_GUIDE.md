# Посібник з динамічного конструктора Windows 10 IoT Enterprise LTSC 2021 (`my-w10`)

Цей посібник описує структуру, процедуру роботи та повний перелік модифікацій динамічного конструктора **`my-w10`** для створення оптимізованого завантажувального ISO-образу **Windows 10 Enterprise LTSC 2021 (`x86` / `x64`, Build 19044)** під старі й слабкі ПК та мультизавантажувальну флешку **Ventoy**.

---

## 1. Процедура збирання крок за кроком

1. **Запуск конструктора:**
   - Встановіть/відкрийте **PowerShell** від імені **Адміністратора** та виконайте:
     ```powershell
     irm https://raw.githubusercontent.com/andysu/my-w10/main/start.ps1 | iex
     ```
   - Або запустіть локально `start.cmd` (з правами Адміністратора — `start.ps1` підвищить їх автоматично).
2. **Розгортання робочої теки:**
   - При запуску з мережі `start.ps1` створює робочу теку `C:\my-w10-builder` (або працює в поточній теці, якщо запущено з репозиторію), завантажує свіжу версію всіх скриптів, конфігів, драйверів і `tools\oscdimg.exe` з GitHub (`andysu/my-w10`).
   - Створює робочі теки: `input_iso\`, `updates\`, `output\`, `tools\`, `work\`, `mount\`.
3. **Надання оригінального ISO:**
   - Скрипт перевіряє `input_iso\*.iso`. Якщо файлу ще немає, з'являється меню вибору:
     - **`[1]`** відкрити `input_iso\` (покласти туди `.iso`) або перетягнути/ввести повний шлях до локального `.iso`;
     - **`[2]`** вставити пряме посилання (**URL**), за яким конструктор сам викачає ISO у `input_iso\`;
     - **`[3]`** показати еталонні образи (`x86`: `uk-ua_windows_10_enterprise_ltsc_2021_x86_dvd_aa372ed6.iso`, `SHA256`: `11AC3ECFA6A4B1DDE99A52A9AA4D12DB1EA976B40F20C08F04F412C49F6E2944`; `x64`: `uk-ua_windows_10_enterprise_ltsc_2021_x64_dvd_816da3c3.iso`, `SHA256`: `041AFAC3B8693971C4CEA9B28C336C3FB0F08D88A15B13FD2EB1F948E2003775`, `MD5`: `06F556A76729445A6088FD81DCEB9E97`) та відкрити пошук оригінального образу в браузері.
   - Після вибору образу конструктор перевіряє його `SHA256` та автоматично визначає архітектуру (`x86` або `x64`).
4. **Автоматичний пошук і завантаження оновлень безпеки (`scripts\fetch_updates.ps1`, викликається з конвеєра лише після визначення архітектури з `install.wim`):**
   - Автоматично звертається до **Microsoft Update Catalog**, знаходить найсвіжіше накопичувальне оновлення безпеки (`Cumulative Update for Windows 10 Version 21H2 for <arch>-based Systems`) та оновлення `.NET Framework 4.8.1` / `3.5`, і витягує прямі посилання на `.msu`.
   - Перевіряє локальний кеш у `updates\<arch>\` (за іменем і `KB`), щоб не завантажувати вже наявні файли повторно та не змішувати `x86` і `x64`.
5. **Єдиний конвеєр обробки образу (`scripts\build_pipeline.ps1`):**
   - Перевіряє вільне місце на диску (рекомендовано `>= 15 ГБ`).
   - Монтує та розпаковує ISO у `work\ISO_Files\`, прибирає `Read-Only`, за потреби конвертує вихідний `install.esd` у `install.wim` і визначає архітектуру (`x86`/`x64`) з самого `install.wim` (якщо не вдалося — зупиняється, а не вгадує); лише після цього завантажує оновлення для цієї архітектури.
   - Бере найновіші `.msu` потрібної архітектури: LCU (+SSU), `.NET 4.8.1` (KB5011048), `.NET CU` (ndp481); якщо чогось бракує — збирання зупиняється (обхід: `-AllowMissingUpdates`). Додатково завантажує **Setup DU** і **Safe OS DU** (тип визначається за описом у каталозі) та офіційний **Microsoft Defender update kit**.
   - Перевіряє цифровий підпис **Microsoft Corporation** кожного `.msu`/`.cab` і скрипта Defender; недійсний підпис зупиняє збирання.
   - Розпаковує Setup DU у `sources\` інсталятора.
   - Оновлює `boot.wim` (усі індекси: `1` WinPE, `2` Setup): SSU + LCU + драйвери `drivers\<arch>\`, `/ResetBase`, повторне стиснення.
   - Монтує `install.wim` (індекс `1`) у `mount\` і за **один прохід**:
     - обов'язково вмикає `.NET Framework 3.5` із `sources\sxs` (до оновлень, щоб .NET CU пропатчив і 3.5);
     - інтегрує спочатку `SSU-*.cab`, потім `LCU` та `.NET` (`*.cab`), після чого показує збірку ядра «до → після» і перевіряє стан NetFx3 та пакети `RollupFix` / `KB5011048` / `DotNetRollup`;
     - оновлює середовище відновлення `Windows\System32\Recovery\winre.wim`: SSU + Safe OS DU, `/ResetBase`, повторне стиснення;
     - додає драйвери `drivers\<arch>\`;
     - застосовує офлайн-твіки реєстру (`AllowTelemetry=0`, `DODownloadMode=0`, `DisableWindowsConsumerFeatures=1`, `DiagTrack\Start=4`, `StartupDelayInMSec=0`);
     - очищує `WinSxS` (`DISM /StartComponentCleanup`, без `/ResetBase` для стабільної роботи подальшого Windows Update).
   - Зберігає `install.wim`, застосовує до нього Microsoft Defender update kit (`DefenderUpdateWinImage.ps1`), виводить підсумок усього інтегрованого й стискає образ в `install.esd` (`/Compress:recovery`).
   - Копіює `scripts\post_install.ps1` у корінь ISO та в `sources\$OEM$\$1\post_install.ps1`, створює ярлик `Install_Apps.cmd` на спільному Робочому столі, а також зберігає резервну теку драйверів у `ISO_Files\drivers\`.
   - Збирає завантажувальний ISO (`BIOS + UEFI`) у `output\Win10_IoT_LTSC_2021_<arch>_<YYYY-MM>.iso` за допомогою `tools\oscdimg.exe`, обчислює `SHA256` і прибирає тимчасові `work\` та `mount\`.
6. **Післявстановлювальне налаштування на цільовому ПК (`C:\post_install.ps1`):**
   - Після першого запуску Windows відкрийте ярлик `Install_Apps.cmd` на Робочому столі й оберіть потрібні оптимізації та програми.
   - **Принцип:** в образ інтегруються лише `.NET Framework 3.5`, оновлення й драйвери; усі інші компоненти (WinGet, Windows Terminal, Office, програми) ставляться на вже встановлену систему, переважно через WinGet.

---

## 2. Склад компонентів репозиторію

| Шлях | Призначення |
| :--- | :--- |
| `start.ps1` / `start.cmd` | Динамічний завантажувач із GitHub, підготовка тек, вибір/завантаження ISO, оркестрація конвеєра |
| `config/build.json` | Базові параметри збірки (`githubUser`, `targetArch`, `windowsVersion`, `appsMode`) |
| `scripts/fetch_tools.ps1` | Перевірка `tools\oscdimg.exe` та дозавантаження з GitHub за потреби |
| `scripts/fetch_updates.ps1` | Пошук і завантаження актуальних `.msu` оновлень безпеки з Microsoft Update Catalog |
| `scripts/build_pipeline.ps1` | Повний цикл розпакування ISO, DISM, драйверів, офлайн-твіків, ESD та `oscdimg.exe` |
| `scripts/build_winpe.ps1` | Збирання компактного `WinPE_<arch>_<YYYY-MM>.iso` з `7-Zip`, драйверами та майстром `winpe_menu.cmd` |
| `scripts/post_install.ps1` | Інтерактивне налаштування системи, оптимізації слабких ПК, приватність і встановлення софту |
| `drivers/x86/Intel_RST_14.8.18.1066_32bit_AHCI/` | Модифікований підписаний драйвер Intel RST `x86` (`iaAHCIC.inf`, `iaStorA.sys`, `iaStorF.sys`, сертифікат `Win-RAID CA.cer`) |
| `drivers/x64/Intel_RST_14.8.16.1063_64bit_AHCI/` | Офіційний WHQL-драйвер Intel RST `x64` із Microsoft Update Catalog (`iaahcic.inf`, `iaStorA.sys`, `iaStorF.sys`, `iaAHCIC.cat`) |
| `tools/oscdimg.exe` | Утиліта створення завантажувального ISO (`BIOS + UEFI`) |

---

## 3. Повний перелік оптимізацій та модифікацій

### Оптимізації системи (`post_install.ps1` — розділ `[2]`)
* **Під залізо:** визначає тип системного диска (SSD/eMMC чи HDD), обсяг ОЗП, розмір `C:` і чи це ноутбук. `SysMain` вимикається лише на SSD (на HDD прискорює запуск програм); стиснення пам'яті вимикається лише при ОЗП ≥ 16 ГБ; гібернація на SSD вимикається, на HDD стає зменшеною (`powercfg /h /type reduced`); схема живлення — «Висока продуктивність» для настільних ПК і «Збалансована» для ноутбуків; на дисках до 64 ГБ вмикається `Compact OS`; для Edge вимикаються `StartupBoost` і фонова робота.
* **Пам'ять і CPU:** налаштовує `SvcHostSplitThresholdInKB` під фактичний обсяг ОЗП (`Win32_PhysicalMemory`) для зменшення кількості процесів `svchost.exe`.
* **Диск і сховище:** вимикає запис `NTFS LastAccess`, зарезервоване сховище (`ReservedStorage=Disabled` через `DISM`, звільняє 7–10 ГБ), очищує кеш папок Провідника (`Bags`, `BagMRU`).
* **Інтерфейс та служби:** вимикає прозорість, анімацію вікон (`MinAnimate="0"`), `GameDVR`, прибирає затримки перетягування вікон і меню (`DragFullWindows="0"`, `MenuShowDelay="200"`, `UserPreferencesMask`, `KeyboardDelay="0"`), переводить `MapsBroker`/`StorSvc` у `Manual` і вимикає `CscService`/`SharedAccess`.
* **Пошук і панель задач:** служба індексування `WSearch` працює (`Automatic`), індексування диска `C:` дозволено, тож програму в Пуску можна знайти простим набором назви. З панелі задач прибрано поле пошуку (`SearchboxTaskbarMode=0`), кнопку «Подання завдань» (`ShowTaskViewButton=0`) і «Провести нараду» (`HideSCAMeetNow=1`). Діє для поточного, усіх наявних і нових користувачів (`C:\Users\Default\NTUSER.DAT`).
* **Робоче середовище та браузер:** додає значки «Цей ПК» та «Мої файли» на Робочий стіл для всіх користувачів, вмикає Windows Update + Microsoft Update (`IsContinuousInnovationOptedIn=1`) і налаштовує **Firefox** на легкий кодек **H.264** на YouTube (вимикає важкі AV1/VP9 через `policies.json`).

### Телеметрія та приватність (`post_install.ps1` — розділ `[10]`)
* Вимикає служби `DiagTrack`, `dmwappushservice`, `WerSvc`, `lfsvc` (геолокація) та 7 діагностичних завдань у Планувальнику (`schtasks`).
* Блокує телеметрію (`AllowTelemetry=0`), Cortana, веб-пошук у меню «Пуск», `ConsumerFeatures`, `SoftLanding`, P2P-роздачу оновлень (`DODownloadMode=0`), журнал активності (`PublishUserActivities=0`, `UploadUserActivities=0`), геолокацію (`ConsentStore\location="Deny"`) та автооновлення карт.
* Забороняє `WPBT` (`DisableWpbtExecution=1` — підкладання вендорського ПЗ з BIOS/UEFI), завантаження метаданих пристроїв з мережі, фонові UWP-програми (`GlobalUserDisabled=1`), рекламний ID, онлайн-розпізнавання мовлення, `TIPC`, автоматичне надсилання зразків у Defender (`SubmitSamplesConsent=2`) та зайву персоналізацію/ярлики Edge.

### Програмний комплекс (`post_install.ps1` — розділи `[1]`, `[3]`–`[9]`)

| Програма / Компонент | Для чого встановлюється |
| :--- | :--- |
| **`.NET Framework 3.5`** | Інтегрується в образ (`post_install.ps1` лише перевіряє і за потреби вмикає). Забезпечує сумісність із класичними та старими Windows-програмами, банківськими/бухгалтерськими клієнтами та утилітами. |
| **WinGet** | Офіційний пакетний менеджер Microsoft; ставиться першим кроком в авто-режимі. У LTSC немає Microsoft Store, тому разом з `App Installer` встановлюються його «Store-залежності» з `DesktopAppInstaller_Dependencies.zip` (`VCLibs`, `UI.Xaml`, `WindowsAppRuntime`): provisioning для нових користувачів + реєстрація для поточного. |
| **Windows Terminal** | Сучасний термінал із вкладками та коректним UTF-8. Ставиться через `winget install Microsoft.WindowsTerminal`, резерв — офіційний `Windows10_PreinstallKit` (із `VCLibs` та `UI.Xaml`). Додає пункт «Відкрити у Windows Terminal»; заміна консолі за замовчуванням є лише з Windows 11 22H2, у Windows 10 її немає. |
| **Microsoft Office LTSC 2024 Professional Plus (UA)** | `ProPlus2024Volume` через ODT (канал `PerpetualVL2024`, `x86`/`x64`, українською). `MondoVolume` прибрано: актуальний ODT відхиляє його з помилкою «Invalid product MondoVolume specified». Активація — через ваш KMS/MAK. |
| **Середовища виконання** (`[3a]`) | Visual C++ 2015–2022 (`x86`/`x64`), .NET 10 Desktop Runtime (`x64` + `x86`), WebView2, DirectX June 2010, PowerShell 7 — через WinGet, для VC++/.NET/WebView2 є резерв з офіційних посилань Microsoft. |
| **Легкі програми** (`[9a]`, інтерактивний режим) | IrfanView, MPC-HC, Everything, Notepad++ замість відсутніх у LTSC «Фотографій», «Кіно й ТБ», швидкого пошуку та редактора. |
| **PDF Viewer** | Перегляд і друк PDF-документів (SumatraPDF для максимальної легкості на слабких ПК або Adobe Reader за вибором). |
| **7-Zip** | Швидкий, легкий безкоштовний архіватор (`7z`, `zip`, `rar`, `iso` тощо) з мінімальним навантаженням на CPU та RAM. |
| **Mozilla Firefox (MSI)** | Надійний браузер з автоматичним налаштуванням `policies.json` під **H.264** на YouTube (вимикає важкі AV1/VP9, прибираючи гальмування відео на старих процесорах). |
| **WPD (Windows Privacy Dashboard)** | Портативна утиліта для візуального аудиту приватності Windows: дає змогу перевірити й додатково заблокувати телеметрію, керувати правилами брандмауера для хостів збору даних і вимкнути/видалити зайві компоненти системи. |

---

## 4. Запис та завантаження через Ventoy (`x64` UEFI + `x86` Legacy BIOS)

Оскільки `scripts\build_pipeline.ps1` збирає гібридні ISO-образи з подвійним завантажувачем (`etfsboot.com` для Legacy BIOS та `efisys.bin` для UEFI), обидва образи (`x86` і `x64`) можна розмістити на одній флешці **Ventoy**.

### Розмітка флешки: `MBR` або `GPT`
* **Обирайте `MBR`** (`Option -> Partition Style -> MBR` у `Ventoy2Disk.exe`, значення за замовчуванням).
* **Чому `MBR`:** при розмітці MBR Ventoy створює основний розділ для `.iso` та прихований системний FAT32-розділ `VTOYEFI`. Завдяки цьому флешка одночасно підтримує завантаження і в **Legacy BIOS** (на старих ПК), і в **UEFI** (на сучасних ПК).
* **Чому не `GPT`:** старі материнські плати з Legacy BIOS часто не бачать флешки з GPT або не можуть з них завантажитися. `GPT` варто обирати лише для накопичувачів понад 2 ТБ або за умови використання виключно в UEFI.
* **Secure Boot:** якщо потрібно ставити `x64` на ПК з увімкненим Secure Boot, активуйте `Option -> Secure Boot Support` у `Ventoy2Disk.exe` (при першому запуску на такому ПК знадобиться одноразово підтвердити MOK-ключ).

### Порядок підготовки та запуску
1. Встановіть Ventoy на флешку зі схемою **`MBR`** і скопіюйте обидва файли з `output\` на основний розділ флешки:
   - `Win10_IoT_LTSC_2021_x64_<YYYY-MM>.iso`
   - `Win10_IoT_LTSC_2021_x86_<YYYY-MM>.iso`
2. Режим завантаження визначається вибором у **Boot Menu** материнської плати (`F8` / `F11` / `F12` / `Esc`):
   - **Для `x64` (UEFI):** оберіть пункт **`UEFI: <Назва флешки>`** → у меню Ventoy виберіть `Win10_IoT_LTSC_2021_x64_...iso` → `Boot in normal mode`. Цільовий диск для Windows має бути в **GPT**.
   - **Для `x86` (Legacy BIOS):** оберіть флешку **без префікса `UEFI:`** (на материнських платах з UEFI попередньо увімкніть **CSM / Legacy Boot**) → у меню Ventoy виберіть `Win10_IoT_LTSC_2021_x86_...iso` → `Boot in normal mode`. Цільовий диск має бути в **MBR**.
   - *(Примітка: з-під 64-бітного UEFI образ `x86` не запуститься — для нього флешку потрібно завантажувати саме в Legacy-режимі.)*

### Альтернатива через компактний WinPE (`scripts\build_winpe.ps1`)
Якщо на цільовому ПК не спрацьовує прямий запуск `Win10_...iso` через Ventoy (`Normal mode`), оберіть у `start.ps1` режим `[2]` або `[3]` для збірки `output\WinPE_<arch>_<YYYY-MM>.iso` (~300–380 МБ, без потреби у Windows ADK):
- базується на чистому `boot.wim` (індекс 1) із наданого ISO, містить драйвери `drivers\<arch>\`, `7z.exe` / `7z.dll`, `diskpart`, `dism`, `bcdboot`, `bootsect` та автозапускний майстер `winpe_menu.cmd`;
- автоматично знаходить `*.iso` на флешці Ventoy та пропонує:
  1. **Direct Install - UEFI (GPT):** розмітка GPT, витягування `install.esd`/`install.wim` + `$OEM$` + драйверів, `DISM /Apply-Image`, запис завантажувача UEFI;
  2. **Direct Install - Legacy (MBR):** розмітка MBR, `DISM /Apply-Image` + `$OEM$` + драйвери, запис завантажувача BIOS (`bcdboot` + `bootsect`);
  3. **Copy ISO to temp 6GB partition:** створення тимчасового активного розділу на диску й розпакування туди повного `.iso` для запуску рідного `setup.exe` без флешки;
  4. **Command Prompt (`cmd.exe`):** ручна діагностика та відновлення.
