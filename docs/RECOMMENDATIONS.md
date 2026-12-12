# Сучасна, швидка й економна система: що впроваджено

Звіт для поточного стану `my-w10` (грудень 2026). Усі рекомендації попереднього звіту впроваджено. Окремим пунктом лишається лише перехід на ліцензію IoT (див. [TODO.md](../TODO.md)).

> Принцип проєкту: в образ інтегруються **.NET Framework 3.5, оновлення та драйвери**. Усе інше ставиться на вже встановлену систему через `post_install.ps1`, переважно через WinGet.

---

## 1. Образ (`scripts/build_pipeline.ps1`)

| Що | Куди | Обов'язковість |
| :--- | :--- | :---: |
| `.NET Framework 3.5` із `sources\sxs` (до оновлень, щоб .NET CU пропатчив і його) | `install.wim` | обов'язково |
| SSU + LCU (найновіший у кеші) | `install.wim`, `boot.wim` (усі індекси) | обов'язково |
| `.NET Framework 4.8.1` (KB5011048) + `.NET 3.5/4.8.1 CU` (ndp481) | `install.wim` | обов'язково |
| **Safe OS Dynamic Update** + SSU | `winre.wim` (середовище відновлення) | якщо є в каталозі |
| **Setup Dynamic Update** | `sources\` інсталятора | якщо є в каталозі |
| **Microsoft Defender update kit** (платформа, рушій, сигнатури) | `install.wim` | якщо доступний |
| Драйвери `drivers\<arch>\` | `install.wim`, `boot.wim` | якщо є |

- Оновлення завантажуються **лише після** визначення архітектури з самого `install.wim`.
- Тип Dynamic Update визначається за описом у каталозі Microsoft: `SetupUpdate` → Setup DU, `ComponentUpdate` → Safe OS DU. Серверні пакети й «Dynamic Cumulative Update» відкидаються.
- Перед інтеграцією в кожного `.msu`, `.cab` і скрипта Defender перевіряється цифровий підпис **Microsoft Corporation**. Якщо підпис недійсний, збирання зупиняється.
- `boot.wim` і `winre.wim` після оновлення очищуються (`/ResetBase`) і стискаються повторним експортом.

---

## 2. Після встановлення (`scripts/post_install.ps1`)

### 2.1. Середовища виконання (крок `[3a]`, в авто-режимі завжди)

| Компонент | WinGet ID | Резерв без WinGet |
| :--- | :--- | :--- |
| Visual C++ 2015–2022 (`x86`; на 64-біт також `x64`) | `Microsoft.VCRedist.2015+.x86` / `.x64` | `aka.ms/vs/17/release/vc_redist.<arch>.exe` |
| .NET 10 Desktop Runtime (на 64-біт — `x64` і `x86`) | `Microsoft.DotNet.DesktopRuntime.10` | `aka.ms/dotnet/10.0/windowsdesktop-runtime-win-<arch>.exe` |
| WebView2 Runtime | `Microsoft.EdgeWebView2Runtime` | офіційний bootstrapper Microsoft |
| DirectX End-User Runtime (June 2010) | `Microsoft.DirectX` | — |
| PowerShell 7 | `Microsoft.PowerShell` | — |

### 2.2. Легкі програми замість відсутніх у LTSC (крок `[9a]`, вибір в інтерактивному режимі)

| Що бракує в LTSC | Замінник | WinGet ID |
| :--- | :--- | :--- |
| «Фотографії» | IrfanView | `IrfanSkiljan.IrfanView` |
| «Кіно й ТБ», кодеки зі Store | MPC-HC (апаратне декодування) | `clsid2.mpc-hc` |
| Швидкий пошук файлів | Everything | `voidtools.Everything` |
| Текстовий редактор | Notepad++ | `Notepad++.Notepad++` |

### 2.3. Оптимізації під конкретне залізо (крок `[2]`)

| Параметр | SSD / eMMC | HDD |
| :--- | :--- | :--- |
| SysMain (Superfetch) | вимкнено | **увімкнено** (прискорює запуск програм) |
| Гібернація | вимкнено | **зменшена** (`powercfg /h /type reduced`, швидкий запуск лишається) |

| Параметр | Умова | Дія |
| :--- | :--- | :--- |
| Стиснення пам'яті | ОЗП < 16 ГБ | **увімкнено** (менше свопінгу) |
| | ОЗП ≥ 16 ГБ | вимкнено |
| Схема живлення | настільний ПК / ноутбук | «Висока продуктивність» / «Збалансована» |
| Compact OS | диск `C:` ≤ 64 ГБ | `compact /compactos:always` |
| Microsoft Edge | завжди | `StartupBoostEnabled=0`, `BackgroundModeEnabled=0` |
| Memory Integrity (HVCI) | — | не вмикається (на старих CPU без MBEC сильно гальмує) |

---

## 3. Відкриті пункти

- **Ліцензія Windows 10 IoT Enterprise LTSC 2021** — оновлення безпеки Enterprise LTSC 2021 закінчуються **12.01.2027**. Деталі в [TODO.md](../TODO.md).
