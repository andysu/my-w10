# Посібник з динамічного конструктора Windows 10 IoT Enterprise LTSC 2021 (`my-w10`)

Цей посібник описує структуру, процедуру роботи та повний перелік модифікацій динамічного конструктора **`my-w10`** для створення оптимізованого завантажувального ISO-образу **Windows 10 IoT Enterprise LTSC 2021 (`x86`, Build 19044)** під старі й слабкі ПК та мультизавантажувальну флешку **Ventoy**.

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
     - **`[2]`** вставити пряме посилання (**URL**), за яким конструктор сам викачає ISO у `input_iso\`.
4. **Автоматичний пошук і завантаження оновлень безпеки (`scripts\fetch_updates.ps1`):**
   - Автоматично звертається до **Microsoft Update Catalog**, знаходить найсвіжіше накопичувальне оновлення безпеки (`Cumulative Update for Windows 10 Version 21H2 for x86-based Systems`) та витягує пряме посилання на `.msu`.
   - Перевіряє локальний кеш у `updates\` (за іменем і `KB`), щоб не завантажувати вже наявні файли повторно.
5. **Єдиний конвеєр обробки образу (`scripts\build_pipeline.ps1`):**
   - Перевіряє вільне місце на диску (рекомендовано `>= 15 ГБ`).
   - Монтує та розпаковує ISO у `work\ISO_Files\`, прибирає `Read-Only`, за потреби конвертує вихідний `install.esd` у `install.wim` і визначає архітектуру (`x86`/`x64`).
   - Інтегрує драйвери `drivers\x86\` у `boot.wim` (індекси `1` WinPE та `2` Setup).
   - Монтує `install.wim` (індекс `1`) у `mount\` і за **один прохід**:
     - вмикає `.NET Framework 3.5` із `sources\sxs`;
     - розпаковує `.msu` і двоетапно інтегрує спочатку `SSU-*.cab`, потім `LCU` (`*.cab`);
     - додає драйвери `drivers\x86\`;
     - застосовує офлайн-твіки реєстру (`AllowTelemetry=0`, `DODownloadMode=0`, `DisableWindowsConsumerFeatures=1`, `DiagTrack\Start=4`, `StartupDelayInMSec=0`);
     - очищує `WinSxS` (`DISM /StartComponentCleanup`, без `/ResetBase` для стабільної роботи подальшого Windows Update).
   - Зберігає `install.wim` і стискає його в `install.esd` (`/Compress:recovery`).
   - Копіює `scripts\post_install.ps1` у корінь ISO та в `sources\$OEM$\$1\post_install.ps1`, створює ярлик `Install_Apps.cmd` на спільному Робочому столі, а також зберігає резервну теку драйверів у `ISO_Files\drivers\`.
   - Збирає завантажувальний ISO (`BIOS + UEFI`) у `output\Win10_IoT_LTSC_2021_<arch>_<YYYY-MM>.iso` за допомогою `tools\oscdimg.exe`, обчислює `SHA256` і прибирає тимчасові `work\` та `mount\`.
6. **Післявстановлювальне налаштування на цільовому ПК (`C:\post_install.ps1`):**
   - Після першого запуску Windows відкрийте ярлик `Install_Apps.cmd` на Робочому столі й оберіть потрібні оптимізації та програми.

---

## 2. Склад компонентів репозиторію

| Шлях | Призначення |
| :--- | :--- |
| `start.ps1` / `start.cmd` | Динамічний завантажувач із GitHub, підготовка тек, вибір/завантаження ISO, оркестрація конвеєра |
| `config/build.json` | Базові параметри збірки (`githubUser`, `targetArch`, `windowsVersion`, `appsMode`) |
| `scripts/fetch_tools.ps1` | Перевірка `tools\oscdimg.exe` та дозавантаження з GitHub за потреби |
| `scripts/fetch_updates.ps1` | Пошук і завантаження актуальних `.msu` оновлень безпеки з Microsoft Update Catalog |
| `scripts/build_pipeline.ps1` | Повний цикл розпакування ISO, DISM, драйверів, офлайн-твіків, ESD та `oscdimg.exe` |
| `scripts/post_install.ps1` | Інтерактивне налаштування системи, оптимізації слабких ПК, приватність і встановлення софту |
| `drivers/x86/Intel_RST_14.8.18.1066_32bit_AHCI/` | Модифікований підписаний драйвер Intel RST `x86` (`iaAHCIC.inf`, `iaStorA.sys`, `iaStorF.sys`, сертифікат `Win-RAID CA.cer`) |
| `tools/oscdimg.exe` | Утиліта створення завантажувального ISO (`BIOS + UEFI`) |

---

## 3. Повний перелік оптимізацій та модифікацій

### Оптимізації системи (`post_install.ps1` — розділ `[2]`)
* **Пам'ять і CPU:** вимикає `SysMain` (Superfetch), стиснення пам'яті `MemoryCompression`, налаштовує `SvcHostSplitThresholdInKB` під фактичний обсяг ОЗП (`Win32_PhysicalMemory`) для зменшення кількості процесів `svchost.exe`.
* **Диск і сховище:** вимикає запис `NTFS LastAccess`, гібернацію (`powercfg /h off`, видалення `hiberfil.sys`), зарезервоване сховище (`ReservedStorage=Disabled` через `DISM`, звільняє 7–10 ГБ), індексування пошуку `WSearch` (розвантажує повільні HDD), очищує кеш папок Провідника (`Bags`, `BagMRU`).
* **Інтерфейс та служби:** вимикає прозорість, анімацію вікон (`MinAnimate="0"`), `GameDVR`, прибирає затримки перетягування вікон і меню (`DragFullWindows="0"`, `MenuShowDelay="200"`, `UserPreferencesMask`, `KeyboardDelay="0"`), переводить `MapsBroker`/`StorSvc` у `Manual` і вимикає `CscService`/`SharedAccess`.
* **Робоче середовище та браузер:** додає значки «Цей ПК» та «Мої файли» на Робочий стіл для всіх користувачів, вмикає Windows Update + Microsoft Update (`IsContinuousInnovationOptedIn=1`) і налаштовує **Firefox** на легкий кодек **H.264** на YouTube (вимикає важкі AV1/VP9 через `policies.json`).

### Телеметрія та приватність (`post_install.ps1` — розділ `[10]`)
* Вимикає служби `DiagTrack`, `dmwappushservice`, `WerSvc`, `lfsvc` (геолокація) та 7 діагностичних завдань у Планувальнику (`schtasks`).
* Блокує телеметрію (`AllowTelemetry=0`), Cortana, веб-пошук у меню «Пуск», `ConsumerFeatures`, `SoftLanding`, P2P-роздачу оновлень (`DODownloadMode=0`), журнал активності (`PublishUserActivities=0`, `UploadUserActivities=0`), геолокацію (`ConsentStore\location="Deny"`) та автооновлення карт.
* Забороняє `WPBT` (`DisableWpbtExecution=1` — підкладання вендорського ПЗ з BIOS/UEFI), завантаження метаданих пристроїв з мережі, фонові UWP-програми (`GlobalUserDisabled=1`), рекламний ID, онлайн-розпізнавання мовлення, `TIPC`, автоматичне надсилання зразків у Defender (`SubmitSamplesConsent=2`) та зайву персоналізацію/ярлики Edge.

### Програмний комплекс (`post_install.ps1` — розділи `[1]`, `[3]`–`[9]`)

| Програма / Компонент | Для чого встановлюється |
| :--- | :--- |
| **`.NET Framework 3.5`** | Забезпечує сумісність із класичними та старими Windows-програмами, банківськими/бухгалтерськими клієнтами та утилітами. |
| **WinGet (portable)** | Офіційний пакетний менеджер Microsoft для швидкого встановлення та оновлення ПЗ з консолі (у LTSC немає Microsoft Store, тому розгортається портативно для всіх користувачів). |
| **Windows Terminal** | Сучасний швидкий термінал із вкладками та коректним UTF-8; призначається терміналом за замовчуванням замість застарілого вікна `cmd.exe`. |
| **Microsoft 365 (UA)** | Повний офісний пакет (Word, Excel, PowerPoint) українською мовою — встановлюється опціонально за вибором користувача. |
| **PDF Viewer** | Перегляд і друк PDF-документів (SumatraPDF для максимальної легкості на слабких ПК або Adobe Reader за вибором). |
| **7-Zip** | Швидкий, легкий безкоштовний архіватор (`7z`, `zip`, `rar`, `iso` тощо) з мінімальним навантаженням на CPU та RAM. |
| **Mozilla Firefox (MSI)** | Надійний браузер з автоматичним налаштуванням `policies.json` під **H.264** на YouTube (вимикає важкі AV1/VP9, прибираючи гальмування відео на старих процесорах). |
| **WPD (Windows Privacy Dashboard)** | Портативна утиліта для візуального аудиту приватності Windows: дає змогу перевірити й додатково заблокувати телеметрію, керувати правилами брандмауера для хостів збору даних і вимкнути/видалити зайві компоненти системи. |
