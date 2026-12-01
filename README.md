# Системный виджет

Небольшое окно поверх рабочего стола с показателями системы: загрузка и температура ЦП,
память, диски и их здоровье, видеокарта, сеть, пинг, Wi‑Fi, трафик, самые «тяжёлые»
процессы, батарея. Две темы, мини-графики, значок в трее с цифрой, уведомления
о критических значениях, горячая клавиша, прилипание к краям экрана.

Температуры, видеокарта и вентиляторы берутся из **Libre Hardware Monitor** (WMI
`root\LibreHardwareMonitor`), остальное — из самой Windows.

## Скачать

**[⬇ SystemWidget-Setup-1.0.0.exe](https://github.com/DmitriyOMS/SystemWidget/releases/download/v1.0.0/SystemWidget-Setup-1.0.0.exe)** —
инсталлятор (2 МБ, Windows 10/11, права администратора не нужны) ·
[руководство пользователя (PDF)](https://github.com/DmitriyOMS/SystemWidget/releases/download/v1.0.0/SystemWidget-Guide.pdf) ·
[все версии](https://github.com/DmitriyOMS/SystemWidget/releases)

У инсталлятора нет цифровой подписи: если Windows покажет «Windows защитила ваш компьютер»,
нажмите «Подробнее» → «Выполнить в любом случае».

## Что где лежит

| Путь | Что там |
| --- | --- |
| `app/` | Программа на C#, .NET Framework 4.8 (входит в Windows 10/11 — ставить ничего не нужно) |
| `app/WidgetForm.cs` | Окно виджета: строки, раскладка, мини-графики, трей, уведомления, самопроверка |
| `app/SettingsForm.cs` | Окно настроек: показатели, оформление, поведение, уведомления |
| `app/Sampler.cs` | Фоновый сбор: датчики LHM, процессы, пинг, Wi‑Fi, SMART |
| `app/Settings.cs` | Настройки, учёт трафика, автозапуск |
| `app/Metrics.cs`, `Theme.cs`, `Native.cs` | Список показателей, темы и шрифты, вызовы Windows |
| `installer/SystemWidget.iss` | Инсталлятор Inno Setup 6 |
| `build.cmd`, `build.ps1` | Сборка: программа → самопроверка → инсталлятор, журнал в `build.log` |
| `artifacts/installer/` | Готовый `SystemWidget-Setup-<версия>.exe` |
| `docs/Техническое описание.md` | Подробное описание: решения, устройство кода, все процессы, проверки, ограничения |
| `docs/Руководство/` | Руководство пользователя: `.md` и снимки окон `img/`; готовый PDF — в [Releases](https://github.com/DmitriyOMS/SystemWidget/releases) |
| `tools/guide_to_pdf.py` | Сборка руководства в PDF (Markdown → HTML → PDF через Microsoft Edge) |
| `logo.svg`, `logo.ico`, `Make-Icon.ps1` | Логотип и сборка значка из него |
| `SystemWidget.ps1`, `SystemWidget.cmd` | Прежняя версия на PowerShell (больше не развивается) |

Данные программы: `%LOCALAPPDATA%\SystemWidget\` — `settings.json` и `traffic.json`
(тот же формат, что у версии на PowerShell). Программа ставится в
`%LOCALAPPDATA%\Programs\SystemWidget\`, без прав администратора.

## Сборка

Двойной щелчок по `build.cmd`. Нужны .NET SDK и Inno Setup 6. Номер версии — `<Version>`
в `app/SystemWidget.csproj`, инсталлятор берёт его оттуда.

Руководство в PDF: снимки окон — `SystemWidget.exe --check --snapshot docs\Руководство\img`
(с `SYSTEMWIDGET_DATA`, указывающей на пустую папку, чтобы были настройки по умолчанию),
затем `python tools/guide_to_pdf.py` (с ключом `--public` — версия для публикации
без личного логотипа автора, в `artifacts/SystemWidget-Guide.pdf`).

**Скачать готовую программу:** [Releases](https://github.com/DmitriyOMS/SystemWidget/releases) —
инсталлятор `SystemWidget-Setup-<версия>.exe` и руководство `SystemWidget-Guide.pdf`.

Самопроверка без окна: `SystemWidget.exe --check --report отчёт.txt [--snapshot папка]` —
собирает все показатели, проверяет основные и (с `--snapshot`) сохраняет картинки
виджета и всех страниц настроек.
