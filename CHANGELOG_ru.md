# Журнал изменений (`CHANGELOG_ru`)

Основные доработки, дополнения и исправления, внесённые в `pbmcp` начиная с версии **0.5.0** (подробная англоязычная история более ранних версий находится в `CHANGELOG.md`). Номер версии сервера задаётся в `src/jsonrpc.pb` (`#SERVER_VERSION$`), а дата сборки подставляется автоматически при компиляции (`pbmcp version` и инструмент `pb_version`).

## 0.5.0

### Добавлено

- **Поддержка macOS и сборка Universal Binary** — нативная поддержка `#PB_OS_MacOS` в `src/config.pb`, `src/console.pb`, `src/main.pb` и `src/tool_check.pb` (прямой небуферизованный вывод `stdout` через `_dup`/`_write`, `lstat`/`lstat$INODE64`, нормализация `/var`/`/tmp`, встроенная изоляция группы процессов `_pgexec`), а также команда `bash build.sh universal` для объединения `arm64` и `x86_64` в единый подписанный (ad-hoc) Universal Binary и упаковка через `bash make-dist.sh`.
- **Хук контекста PureBasic IDE (`pbmcp sync` + `pb_ide_context`)** — новый модуль `src/ide_context.pb` атомарно сохраняет активный файл, главный файл проекта (`.pb`/`.pbp`), корень проекта, открытые вкладки, позицию курсора, выделенный фрагмент и параметры IDE в снимок `ide-context.json`. Инструмент `pb_ide_context` отдаёт эти данные агенту с нумерованным окном кода вокруг курсора и автоматически переводит оба префикса общих папок Parallels на Windows (`\\Mac\Home\...` и `C:\Mac\Home\...`) в пути macOS. Покрыто тестами в `test/ide_context.test.mjs`.
- **Автоматический разбор `; IDE Options` и проектов `.pbp`** — новый модуль `src/ide_options.pb` считывает блок `; IDE Options` из конца исходника и настройки активной цели из XML файла `.pbp`, чтобы `pb_check` и `pb_run` автоматически применяли `--thread`/`/THREAD`, `--subsystem`, `--linenumbering`, `--optimizer`, `--console`, `--constant` и специфичные флаги Windows (управляется параметрами `useIdeOptions` и `projectFile`). Покрыто тестами в `test/ide_options.test.mjs`.
- **Мост в Parallels Desktop (macOS → Windows VM)** — новый модуль `src/parallels_bridge.pb` добавляет параметр `target: "windows"` для `pb_check` и `pb_run`: переносит дерево проекта в `~/.cache/purebasic-mcp/win-stage`, запускает `pbcompiler.exe` и скомпилированные `.exe` внутри Windows-ВМ через `prlctl`. Инструменты `pb_version` и `pbmcp version` также показывают состояние ВМ и путь к компилятору. Покрыто тестами в `test/parallels.test.mjs`.
- **Встроенный сборщик индекса документации и автообновление (`pbmcp index`)** — новый модуль `src/index_builder.pb` (совместно с `src/docs_index.pb` и `src/main.pb`) строит и обновляет индекс справки формата `schemaVersion: 1` без `tools/` и Node.js:
  - Поддерживаются **оба формата** документации:
    - **Новый формат (PureBasic 6.50+):** архив `Help/Help.zip` (исходники DocMaker `.txt` и `OSSpecificFunctions.txt` через встроенный в PureBasic `UseZipPacker()`).
    - **Старые форматы (PureBasic < 6.50):** распакованные каталоги HTML-справки (например, `help/purebasic` на macOS/Linux) и файлы `PureBasic.chm` (на Windows через `hh.exe -decompile`).
  - При первом обращении к MCP (`pb_docs_search`, `pb_command`, `pb_version`) автоматически проверяется, есть ли индекс в кэше, не повреждён ли он, не устарел ли относительно установленных файлов справки и совпадает ли с версией PureBasic — при необходимости индекс тихо пересобирается (отключить автосборку можно переменной `PBMCP_AUTO_INDEX=0`).
  - Добавлена CLI-команда `pbmcp index [--force] [--source <путь>] [--out <файл>] [--pb-version <версия>]`. Покрыто тестами в `test/docs_index_build.test.mjs`.
- **Руководства по настройке для macOS и Parallels** — добавлены инструкции на русском и английском языках (`how_to_use_on_MacOS_ru.md` и `how_to_use_on_MacOS_en.md`): сборка Universal Binary, подключение к Antigravity CLI (`agy`), настройка инструментов `pbmcp sync` в PureBasic IDE на macOS и в Windows-ВМ, работа моста Parallels и автоиндексация справки.

### Изменено

- **Выбор самой новой установленной версии PureBasic на Windows** — `src/config.pb`, `src/parallels_bridge.pb` и `build.cmd` сканируют все каталоги `PureBasic*` в `C:\Program Files`, `%LOCALAPPDATA%\Programs`, `C:\` и `C:\Program Files (x86)`, а не останавливаются на первом найденном, отдавая приоритет более новой версии (например, `PureBasic 6.50` вместо `5.73`).
- **Выбор индекса кэша с учётом установленной версии PureBasic** — `src/docs_index.pb` в первую очередь ищет `index-<установленная_версия>.json` в `ConfigCacheDir()` (и заменяет более старый встроенный индекс, если на машине установлен более новый PureBasic), и только затем откатывается к самому новому по времени файлу `index-*.json`.
- **Инициализация `ConfigInit()` в главном потоке до фонового предзагрузчика** — `src/main.pb` определяет путь и версию PureBasic в основном потоке до запуска фонового потока `DocsPreloadStart()`.

### Исправлено

- **Совместимость сборки Windows-версии под PureBasic 5.73** — в `src/http.pb` и `build.cmd` добавлены резервные объявления и флаги, чтобы `pbmcp.exe` без ошибок компилировался и под старым PureBasic 5.73 на Windows.
- **Разбор сигнатур `Math.txt` и комментариев DocMaker** — в `src/index_builder.pb` разбор `@Function` сначала делит строку по `=`, а затем ищет `(`, чтобы сигнатуры вида `Result.f(.d) = Abs(...)` корректно давали имя `Abs`, а строки комментариев `; @Function` вне блоков `@Code` игнорировались.
- **Индексация классических HTML и Windows `.chm`** — `src/index_builder.pb` распознаёт ключевые слова в блоках `Syntax` с цветом `#006666` наравне с онлайн-цветом `#3A3966`, а при разборе `.chm` на Windows копирует файл во временный каталог без пробелов и кавычек (`hh.exe -decompile out help.chm`), обходя молчаливый отказ `hh.exe` на путях с пробелами и кавычками в Windows 11.
