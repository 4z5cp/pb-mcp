# Настройка и использование `pbmcp` на macOS (PureBasic IDE + Antigravity + Parallels)

`pbmcp` — единый нативный бинарник для macOS (Universal Binary `arm64` + `x86_64`), который связывает **PureBasic IDE**, CLI-агента **Antigravity (`agy`)** и (опционально) **Windows PureBasic** в виртуальной машине **Parallels Desktop** в один цикл разработки.

---

## 1. Сборка и установка на macOS

### Сборка Universal Binary (`arm64` + `x86_64`)

Из корня репозитория:

```bash
# Проверка кодировки и синтаксиса
bash build.sh check

# Сборка универсального бинарника ./pbmcp (требуются оба бандла: arm64 и x64)
bash build.sh universal

# Или сборка только под текущую архитектуру
bash build.sh

# Сборка автономного пакета в ./dist/
bash make-dist.sh
```

Скрипт `build.sh` автоматически ищет установленные бандлы `/Applications/PureBasic*.app` (и `~/Applications/PureBasic*.app`), отдавая приоритет вашей архитектуре и более новой версии (например, `PureBasic 6.50 arm64.app`).

### Установка в `/usr/local/bin` (по желанию)

Чтобы не привязываться к пути репозитория, скопируйте бинарник или создайте символическую ссылку:

```bash
sudo cp dist/pbmcp /usr/local/bin/pbmcp
```

Проверка работы:

```bash
pbmcp version
lipo -info /usr/local/bin/pbmcp
```

### Автоматический индекс официальной справки (`pb_docs_search`, `pb_command`)

При первом запуске или обращении к MCP-инструментам (`pb_docs_search`, `pb_command`, `pb_version`) `pbmcp` сам проверяет кэш (`~/.cache/purebasic-mcp/` на macOS/Linux или `%LOCALAPPDATA%\purebasic-mcp\` на Windows):
- если индекс отсутствует, устарел относительно файлов справки или собран для другой версии PureBasic — он **автоматически собирается** из установленного PureBasic без `tools/` и Node.js;
- поддерживаются **оба формата**:
  - **Новый (PureBasic 6.50+):** `Help/Help.zip` (исходники DocMaker внутри архива);
  - **Старый (PureBasic < 6.50):** HTML-папка справки (`help/purebasic` на macOS/Linux) и `PureBasic.chm` (на Windows).

При необходимости индекс можно собрать или обновить вручную из командной строки:

```bash
# Автоматически из активной установленной версии PureBasic
pbmcp index

# Принудительная пересборка
pbmcp index --force

# Сборка из конкретного источника (Help.zip, папка HTML или PureBasic.chm на Windows)
pbmcp index --source "/Applications/PureBasic 6.41 arm64.app/Contents/Resources/help/purebasic" --pb-version 6.41
```

Чтобы отключить автосборку и использовать только готовый индекс (или переменную `PUREBASIC_MCP_INDEX`), задайте `PBMCP_AUTO_INDEX=0`.

---

## 2. Подключение к Antigravity CLI (`agy`)

Добавьте MCP-сервер в глобальный файл настроек `~/.gemini/config/mcp_config.json` (укажите актуальный путь к бинарнику — `/usr/local/bin/pbmcp` или `/path/to/pb-mcp/pbmcp`):

```json
{
  "mcpServers": {
    "purebasic": {
      "command": "/usr/local/bin/pbmcp",
      "args": ["serve"],
      "env": {
        "PBMCP_PARALLELS_VM": "Windows 11"
      }
    }
  }
}
```

> **Совет:** Чтобы в `agy` сразу действовали правила PureBasic-разработки, скопируйте папку `skills/purebasic` (или `dist/skills/purebasic`) в каталог пользовательских скиллов (`~/.gemini/config/skills/purebasic`).

### Один общий процесс для нескольких агентов (`pbmcp http` + `launchd`)

В стандартном stdio-режиме (`"command": ...`, `"args": ["serve"]`) клиент `agy` запускает отдельный экземпляр `pbmcp serve` для каждого открытого агента (например, 8 агентов → 8 процессов), потому что `stdin`/`stdout` нельзя расшарить между процессами. Если вы держите открытыми сразу много агентов, можно запустить **один общий фоновый процесс** `pbmcp http` через macOS `launchd` и подключить к нему все агенты по локальному HTTP (`127.0.0.1:6817`).

1. **Создайте Bearer-токен и файл авторизации `~/.config/purebasic-mcp/http-auth.json`:**
   ```bash
   mkdir -p ~/.config/purebasic-mcp ~/.cache/purebasic-mcp
   chmod 700 ~/.config/purebasic-mcp
   python3 -c '
   import hashlib, json, secrets
   t = secrets.token_hex(32)
   with open("/Users/<your-user>/.config/purebasic-mcp/http-auth.json", "w") as f:
       json.dump({"clients": [{"id": "local-agy", "tokenSha256": hashlib.sha256(t.encode()).hexdigest()}]}, f, indent=2)
   print("Bearer token (сохраните в mcp_config.json):", t)
   '
   chmod 600 ~/.config/purebasic-mcp/http-auth.json
   ```
   *(Замените `/Users/<your-user>` на ваш реальный домашний каталог, а выведенную 64-символьную hex-строку подставьте в конфиг `agy` на шаге 3.)*

2. **Создайте и загрузите LaunchAgent `~/Library/LaunchAgents/com.purebasic.pbmcp.plist`:**
   ```xml
   <?xml version="1.0" encoding="UTF-8"?>
   <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
   <plist version="1.0">
   <dict>
     <key>Label</key>
     <string>com.purebasic.pbmcp</string>
     <key>ProgramArguments</key>
     <array>
       <string>/usr/local/bin/pbmcp</string>
       <string>http</string>
       <string>--port</string>
       <string>6817</string>
       <string>--auth-file</string>
       <string>/Users/<your-user>/.config/purebasic-mcp/http-auth.json</string>
       <string>--allow-compiler-tools</string>
     </array>
     <key>EnvironmentVariables</key>
     <dict>
       <key>HOME</key>
       <string>/Users/<your-user></string>
       <key>PATH</key>
       <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
       <key>PBMCP_PARALLELS_VM</key>
       <string>Windows 11</string>
     </dict>
     <key>RunAtLoad</key>
     <true/>
     <key>KeepAlive</key>
     <true/>
     <key>StandardOutPath</key>
     <string>/Users/<your-user>/.cache/purebasic-mcp/http.stdout.log</string>
     <key>StandardErrorPath</key>
     <string>/Users/<your-user>/.cache/purebasic-mcp/http.stderr.log</string>
   </dict>
   </plist>
   ```
   Проверьте и запустите сервис:
   ```bash
   plutil -lint ~/Library/LaunchAgents/com.purebasic.pbmcp.plist
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.purebasic.pbmcp.plist
   ```

3. **Переключите `~/.gemini/config/mcp_config.json` на локальный HTTP:**
   ```json
   {
     "mcpServers": {
       "purebasic": {
         "url": "http://127.0.0.1:6817/mcp",
         "headers": {
           "Authorization": "Bearer <your-64-hex-token>"
         }
       }
     }
   }
   ```
   После обновления файла перезапустите открытые сессии `agy` — все агенты подключатся к одному процессу `pbmcp http`.

- **Перезапуск после обновления бинарника:**
  ```bash
  launchctl kickstart -k gui/$(id -u)/com.purebasic.pbmcp
  ```
- **Ограничение общего процесса:** все инструменты справки, `pb_check`, `pb_run` и `pb_ide_context` полностью изолированы между агентами, а вот живая отладочная сессия (`pb_debug_start`/`pb_debug_stop`) у одного HTTP-сервера одна — не запускайте два отладчика параллельно из разных агентов.

---

## 3. Настройка «глаз» агента в PureBasic IDE (`pbmcp sync`)

Откройте в PureBasic IDE меню **Tools → Configure Tools** и добавьте внешние инструменты.

### Инструмент 1 (обязательный): синхронизация при сохранении (`Cmd+S`)

- **Name:** `pbmcp sync (Save)`
- **Commandline:** `/usr/local/bin/pbmcp` *(или `/path/to/pb-mcp/pbmcp`)*
- **Arguments:**
  ```text
  sync --event save --file "%FILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"
  ```
- **Event to trigger the tool:** `Source code saved`
- **Опции справа:**
  - `[x] Run hidden`
  - `[x] Hide Tool from the Main menu`
  - `[ ] Wait until tool quits` *(должно быть выключено, чтобы сохранение оставалось мгновенным)*

### Инструмент 2 (обязательный): синхронизация перед запуском/компиляцией (`F5`)

- **Name:** `pbmcp sync (Compile)`
- **Commandline:** `/usr/local/bin/pbmcp`
- **Arguments:**
  ```text
  sync --event compile --file "%FILE" --compilefile "%COMPILEFILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"
  ```
- **Event to trigger the tool:** `Before Compile/Run`
- **Опции справа:** `[x] Run hidden`, `[x] Hide Tool from the Main menu`

### Инструмент 3 (по желанию): ручная синхронизация несохранённого выделения

Позволяет передать в `agy` фрагмент кода и курсор без сохранения файла на диск:

- **Name:** `pbmcp sync (Manual)`
- **Commandline:** `/usr/local/bin/pbmcp`
- **Arguments:**
  ```text
  sync --event manual --file "%FILE" --tempfile "%TEMPFILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"
  ```
- **Event to trigger the tool:** `Menu or Shortcut` (назначьте удобную клавишу, например `Cmd+Option+S`)
- **Опции справа:** `[x] Run hidden`

### Как это работает

При каждом срабатывании хук `pbmcp sync` без вывода в консоль атомарно обновляет файл снимка:

```text
~/.cache/purebasic-mcp/ide-context.json
```

Когда вы в терминале просите `agy` посмотреть, доработать или проверить текущий код, агент вызывает инструмент **`pb_ide_context`** и сразу получает:
- открытый файл (`activeFile`), главный файл проекта (`mainFile`, включая автоопределение из `.pbp` или `; MainFile =`), корень проекта (`projectRoot`);
- позицию курсора и слово под ним;
- выделенный фрагмент кода;
- окно исходного кода с нумерацией строк вокруг курсора (`>>>`);
- список открытых вкладок и активные настройки компиляции IDE.

---

## 4. Автоматические флаги `; IDE Options` и `.pbp`, выбор компилятора

Инструменты **`pb_check`** и **`pb_run`** автоматически считывают блок `; IDE Options = ...` из конца файла и настройки активной цели из файла проекта `.pbp` (параметр `projectFile`):

- Поддерживаемые директивы: `; EnableThread` (`--thread`), `; SubSystem = ...` (`--subsystem`), `; ExecutableFormat = Console` (`--console`), `; EnableOnError` (`--linenumbering`), `; Optimizer` (`--optimizer`), `; Constant = NAME=VALUE` (`--constant`), а для Windows-сборок также `; EnableXP`, `; EnableAdmin`, `; EnableUser`, `; DPIAware` и `; ExecutableFormat = Shared .dll`.
- При необходимости авточтение опций можно отключить параметром `useIdeOptions: false`.
- Чтобы принудительно зафиксировать конкретную версию PureBasic на macOS вместо автопоиска, задайте переменную окружения:
  - `PBMCP_PB_COMPILER="/Applications/PureBasic 6.41 arm64.app/Contents/Resources/compilers/pbcompiler"` **или**
  - `PUREBASIC_HOME="/Applications/PureBasic 6.41 arm64.app/Contents/Resources"`.

### Живой запуск GUI/консольных программ с отладчиком (`pb_debug_start`, `pb_debug_read`, `pb_debug_stop`)

Если нужно запустить GUI-приложение (окно открывается на экране как обычно), а агенту — видеть вывод `Debug` и лог ошибок/предупреждений в реальном времени:
- **`pb_debug_start`** собирает проект (по умолчанию берёт главный файл, компилятор и опции из снимка IDE, `.pbp` и `; IDE Options`) и неблокирующе запускает приложение на macOS (через PTY для мгновенного вывода `Debug`) или в Windows через Parallels (`target: "windows"`).
- **Рабочий каталог отладки (`useProjectDir`, `workingDir`):** по умолчанию программа запускается во временной копии папки проекта, чтобы не оставлять артефакты и не менять реальные конфиги; передача `useProjectDir: true` запускает приложение в реальном каталоге исходников, а `workingDir` задаёт произвольную рабочую папку (при этом бинарник и логи всё равно остаются во временной папке).
- **Независимое переопределение флагов:** передача, например, `"debugger": false` отключает только `--debugger`, сохраняя `--thread`, `--linenumbering`, `--optimizer`, `subsystem` и константы из IDE без изменений (аналогично работают `purifier`, `thread`, `optimizer`, `lineNumbering`, `console`, `subsystem`, `constants` и `useIdeOptions: false`).
- **`pb_debug_read`** читает накопившийся или только новый (`sinceLastRead: true`) **Debug Output** и **Error & Warning Log** (ошибки компиляции, `[Warning]` и `[Error]` с указанием файла и строки).
- **`pb_debug_stop`** корректно завершает запущенную программу и удаляет временную папку сборки.

---

## 5. Подключение Windows PureBasic в Parallels Desktop

Если у вас запущена виртуальная машина Windows с установленным PureBasic (имя ВМ по умолчанию — `"Windows 11"`), агент `agy` на macOS может напрямую проверять и запускать Windows-код:

- Вызов `pb_check` с `"target": "windows"` переносит копию проекта в общую папку `~/.cache/purebasic-mcp/win-stage` (видна из Windows как `C:\Mac\Home\...` или `\\Mac\Home\...`) и запускает реальный `pbcompiler.exe /CHECK` внутри ВМ через `prlctl exec`.
- Вызов `pb_run` с `"target": "windows"` компилирует консольный `.exe` внутри ВМ, запускает его, перехватывает `stdout`/`stderr` и удаляет временные файлы.

### Переменные окружения для моста Parallels

| Переменная | По умолчанию | Назначение |
| :--- | :--- | :--- |
| `PBMCP_PARALLELS_VM` | `Windows 11` | Имя или UUID виртуальной машины Parallels |
| `PBMCP_PARALLELS_WIN_PB` | *(автопоиск)* | Явный путь к `pbcompiler.exe` внутри Windows ВМ |
| `PBMCP_PARALLELS_WIN_SHARE` | *(авто `C:\Mac\Home` / `\\Mac\Home`)* | Путь в Windows, соответствующий домашней папке macOS |
| `PBMCP_PARALLELS_MAC_SHARE` | `$HOME` | Папка на macOS, расшаренная с Windows |
| `PBMCP_PARALLELS_STAGE_DIR` | `~/.cache/purebasic-mcp/win-stage` | Общая папка для временного стейджинга |
| `PBMCP_PARALLELS_DISABLE` | `0` | Поставьте `1`, чтобы отключить опрос ВМ в `pb_version` |

### Что нужно сделать внутри виртуальной машины Parallels (Windows)

Чтобы **agy на macOS** не только проверял Windows-код, но и видел, что происходит в **Windows PureBasic IDE** внутри Parallels, выполните следующие шаги внутри Windows ВМ:

1. **Включите общий доступ к домашней папке Mac** в настройках ВМ Parallels:
   **Actions → Configure → Options → Sharing → Share Mac** (по умолчанию домашняя папка macOS открывается в Windows как `C:\Mac\Home` и `\\Mac\Home`).
2. **Соберите `pbmcp.exe` внутри Windows** (в терминале `cmd.exe` внутри ВМ, перейдя в расшаренную папку с проектом `pb-mcp`):
   ```bat
   cd /d C:\Mac\Home\path\to\pb-mcp
   build.cmd
   pbmcp.exe version
   ```
   *(Поддерживается как PureBasic 6.40+, так и 5.73 LTS; при желании можно скопировать `pbmcp.exe` в удобный каталог, например `C:\Tools\pbmcp.exe`.)*
3. **Укажите общий файл контекста в переменных окружения Windows** (выполните один раз в `cmd.exe`, после чего перезапустите Windows PureBasic IDE):
   ```bat
   setx PUREBASIC_MCP_IDE_CONTEXT "C:\Mac\Home\.cache\purebasic-mcp\ide-context.json"
   ```
   *(Можно использовать как `C:\Mac\Home\...`, так и `\\Mac\Home\...`.)*
4. **Добавьте хуки в Windows PureBasic IDE (`Tools → Configure Tools`)**:
   - **Синхронизация при сохранении (`Ctrl+S`):**
     - **Name:** `pbmcp sync (Save)`
     - **Commandline:** `C:\Mac\Home\path\to\pb-mcp\pbmcp.exe` *(или `C:\Tools\pbmcp.exe`)*
     - **Arguments:** `sync --event save --file "%FILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"`
     - **Trigger:** `Source code saved`
     - **Опции:** `[x] Run hidden`, `[x] Hide Tool from the Main menu`, `[ ] Wait until tool quits`
   - **Синхронизация перед компиляцией/запуском (`F5`):**
     - **Name:** `pbmcp sync (Compile)`
     - **Commandline:** путь к `pbmcp.exe`
     - **Arguments:** `sync --event compile --file "%FILE" --compilefile "%COMPILEFILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"`
     - **Trigger:** `Before Compile/Run`
     - **Опции:** `[x] Run hidden`, `[x] Hide Tool from the Main menu`
   - *(По желанию)* **Ручная синхронизация выделения без сохранения (`Menu or Shortcut`):** используйте `--event manual` и `--tempfile "%TEMPFILE"`.

После этого:
- Инструмент `pb_ide_context` на macOS **автоматически переводит оба префикса** (`\\Mac\Home\...` и `C:\Mac\Home\...`) в локальные пути macOS, поэтому для проектов, лежащих в общей папке Mac, `agy` видит и полный файл с диска, и курсор, и выделение.
- Если файл открыт только на локальном диске `C:\` внутри ВМ (вне `C:\Mac\Home`), `pb_ide_context` покажет путь, курсор, слово и выделенный фрагмент из снимка (хотя не сможет прочитать остальной файл с диска macOS).

---

## 6. Быстрая проверка и тесты

```bash
# Проверка обнаруженных компиляторов, индекса и ВМ Parallels
pbmcp version

# Полный набор приёмочных и модульных тестов
node test/run_tests.mjs
node --test test/project.test.mjs test/ide_options.test.mjs test/ide_context.test.mjs test/parallels.test.mjs test/http.test.mjs

# Живой тест компиляции и запуска внутри работающей ВМ Parallels ("Windows 11")
PBMCP_TEST_PARALLELS=1 node --test --test-name-pattern "live VM" test/parallels.test.mjs
```
