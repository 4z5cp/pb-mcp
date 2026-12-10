# Changelog

Notable changes to pbmcp. The server version lives in `src/jsonrpc.pb`
(`#SERVER_VERSION$`); every rebuild stamps its compile date automatically
(`pbmcp version` / the `pb_version` tool report both).

## 0.5.0

### Added

- **macOS support and Universal Binary** — native `#PB_OS_MacOS` support in
  `src/config.pb`, `src/console.pb`, `src/main.pb`, and `src/tool_check.pb`
  (`_dup`/non-buffered `_write` stdout, `lstat`/`lstat$INODE64`, `/var`/`/tmp`
  canonicalization, built-in `_pgexec` process-group isolation), plus
  `bash build.sh universal` to combine `arm64` and `x86_64` into one ad-hoc
  signed Universal Binary and `bash make-dist.sh` packaging.
- **PureBasic IDE context hook (`pbmcp sync` + `pb_ide_context`)** — new
  `src/ide_context.pb` captures active file, main `.pb`/`.pbp` file, project
  root, open tabs, cursor, selection, and IDE options into an atomic
  `ide-context.json` snapshot; `pb_ide_context` exposes it with a numbered
  code window around the cursor and translates both Parallels Windows share
  prefixes (`\\Mac\Home\...` and `C:\Mac\Home\...`) back to macOS paths.
  Covered by `test/ide_context.test.mjs`.
- **Automatic `; IDE Options` and `.pbp` parsing** — new `src/ide_options.pb`
  parses `; IDE Options` trailers and `.pbp` target XML settings so `pb_check`
  and `pb_run` apply `--thread`/`/THREAD`, `--subsystem`, `--linenumbering`,
  `--optimizer`, `--console`, `--constant`, and Windows flags automatically
  (controlled via `useIdeOptions` and `projectFile`). Covered by
  `test/ide_options.test.mjs`.
- **Parallels Desktop bridge (macOS → Windows VM)** — new
  `src/parallels_bridge.pb` adds `target: "windows"` to `pb_check` and
  `pb_run`, staging into `~/.cache/purebasic-mcp/win-stage` and running
  Windows `pbcompiler.exe` and compiled `.exe` binaries via `prlctl`.
  `pb_version` and `pbmcp version` report VM and compiler status. Covered by
  `test/parallels.test.mjs`.
- **Live GUI/console debugger session tools (`pb_debug_start`, `pb_debug_read`, `pb_debug_stop`)** —
  new `src/tool_debug.pb` launches PureBasic GUI or console apps non-blockingly
  under PureBasic's CLI debugger (using a PTY via `script -qF` on macOS for
  immediate `Debug` flush, and PowerShell redirection on Windows/Parallels),
  inherits active file, compiler, and flags from the IDE snapshot/`.pbp`/`; IDE Options`
  with independent per-flag overrides (`debugger`, `purifier`, `thread`,
  `optimizer`, `lineNumbering`, `console`, `subsystem`, `constants`,
  `useIdeOptions`), optional real/custom working directory execution
  (`useProjectDir`, `workingDir`) while keeping build artifacts in the staged
  folder, separates **Debug Output** from **Error & Warning Log**,
  and cleans up processes via `pb_debug_stop`. Covered by `test/tool_debug.test.mjs`.
- **Built-in native docs index builder and auto-refresh (`pbmcp index`)** —
  new `src/index_builder.pb` (with `src/docs_index.pb` and `src/main.pb`
  integration) builds and refreshes the `schemaVersion: 1` docs index without
  requiring `tools/` or Node.js:
  - Supports **both** the new PureBasic 6.50+ `Help/Help.zip` format
    (DocMaker `.txt` + `OSSpecificFunctions.txt` via PureBasic's built-in
    `UseZipPacker()`) and legacy formats (unpacked HTML help directories such
    as `help/purebasic` on macOS/Linux < 6.50, and `PureBasic.chm` via
    `hh.exe -decompile` on Windows < 6.50).
  - Automatically checks on first MCP access (`pb_docs_search`, `pb_command`,
    `pb_version`) whether the cached index is missing, invalid, older than
    the installed help files, or built for a different PureBasic version, and
    rebuilds it silently (`PBMCP_AUTO_INDEX=0` disables auto-build).
  - Adds the `pbmcp index [--force] [--source <path>] [--out <file>] [--pb-version <ver>]`
    CLI command. Covered by `test/docs_index_build.test.mjs`.
- **macOS & Parallels setup guides** — added `how_to_use_on_MacOS_en.md` and
  `how_to_use_on_MacOS_ru.md` covering Universal Binary builds, Antigravity MCP
  configuration, PureBasic IDE external tools on macOS and Windows VM, the
  Parallels bridge, and automatic docs indexing.

### Changed

- **Windows PureBasic discovery picks the newest installed version** — updated
  `src/config.pb`, `src/parallels_bridge.pb`, and `build.cmd` to scan all
  `PureBasic*` directories across `C:\Program Files`, `%LOCALAPPDATA%\Programs`,
  `C:\`, and `C:\Program Files (x86)` instead of stopping at the first match,
  preferring newer installs (e.g. `PureBasic 6.50` over `5.73`).
- **Version-aware cache index selection** — `src/docs_index.pb` prefers
  `index-<installedVersion>.json` in `ConfigCacheDir()` (and supersedes an
  older embedded index when a newer PureBasic version is installed) before
  falling back to newest `index-*.json` by mtime.
- **Main-thread `ConfigInit()` before background preload** — `src/main.pb`
  completes PureBasic path and version discovery on the main thread before
  spawning the background docs preload worker.
- **Adaptive idle sleep in `pbmcp http`** — `src/http.pb` uses a 2 ms poll
  interval while connections are open or traffic was recent (< 2 s) and backs
  off to 25 ms when idle to reduce background CPU wakeups for long-running
  daemons; `how_to_use_on_MacOS_en.md` and `how_to_use_on_MacOS_ru.md` now
  document running one shared `pbmcp http` service via macOS `launchd`.

### Fixed

- **Windows PB 5.73 build compatibility** — updated `src/http.pb` and
  `build.cmd` with fallback declarations/flags so `pbmcp.exe` also compiles
  cleanly under PureBasic 5.73 on Windows.
- **DocMaker `Math.txt` and comment parsing** — `src/index_builder.pb` splits
  `@Function` signatures on `=` before `(` so parenthesized return types such
  as `Result.f(.d) = Abs(...)` resolve to `Abs`, and ignores commented-out
  `; @Function` lines outside `@Code` blocks.
- **Classic HTML/CHM keyword and extraction fixes** — `src/index_builder.pb`
  recognizes `#006666` Syntax keywords alongside online `#3A3966` in local
  HTML/CHM docs, and copies `.chm` files into a clean temporary working
  directory (`hh.exe -decompile out help.chm`) so `hh.exe` does not silently
  fail on quoted or space-containing paths on Windows 11.
- **IDE snapshot scoping in `pb_debug_start`** — `src/tool_debug.pb` applies
  IDE snapshot defaults (`projectFile`, `projectRoot`, `target`, compiler,
  flags) only when `file` is omitted or belongs to the snapshot's active file
  or project root, so unrelated standalone files do not inherit another
  project's `.pbp` or options.
- **macOS GUI `.app` working directory in `pb_debug_start`** — `src/tool_debug.pb`
  passes `--ignorebundlepath` (matching PureBasic IDE's `-ibp`) when compiling
  macOS GUI `.app` bundles so `GetCurrentDirectory()` stays in the project
  directory instead of switching into `.app/Contents/` and breaking relative
  paths such as `settings.ini`.
- **`.pbp` `<purifier enable="1"/>` parsing** — `src/ide_options.pb`
  (`IdeOptionsParsePbp`) now parses the standalone `<purifier enable="1"/>`
  child element inside `.pbp` targets in addition to `<options purifier="1"/>`.

## 0.4.0

### Added

- **Streamable HTTP transport** — `pbmcp http [--port N] --auth-file PATH`
  serves stateless Streamable HTTP on the IPv4 loopback only (default port
  6817). HTTP mode negotiates MCP protocol `2025-11-25`; stdio keeps
  `2025-03-26`. New `src/http.pb`; unknown HTTP options are rejected with an
  actionable error.
- **Mandatory bearer authentication** — every `http` invocation requires
  `--auth-file` with a credential verifier file
  (`{"clients":[{"id":...,"tokenSha256":...}]}`, 1–32 clients; SHA-256
  digests only, never plaintext tokens); no anonymous mode exists. Each
  request must carry exactly one `Authorization: Bearer <token>`:
  missing/invalid tokens get an empty 401 with
  `WWW-Authenticate: Bearer realm="pbmcp"`, duplicate or combined headers
  get 400. Preconfigured bearer auth, not MCP OAuth/authorization
  discovery. INSTALL.md documents token provisioning and a canonical Caddy
  2.10+ HTTPS gateway recipe for internet deployment (a VPN/SSH tunnel
  remains the simpler alternative).
- **HTTP tool profile** — HTTP by default exposes only `pb_docs_search` and
  `pb_command`; `pb_check`, `pb_run` and `pb_version` are hidden from
  `tools/list` and direct calls return the MCP `isError` unavailable-tool
  result instead of a transport error. `--allow-compiler-tools` opts the
  whole process in to all five tools — for trusted clients on an isolated
  host, not a sandbox.
- **Admission control and audit** — per-client token bucket (burst 10, then
  1 request/second) answers exhausted clients with an empty 429 carrying an
  integer `Retry-After`; redacted JSON-line audit events (validated client
  ID, method/tool name, status, elapsed time) go to stderr — never tokens,
  raw headers, paths or tool arguments.
- **Project staging for `pb_check` and `pb_run`** — both tools accept an
  optional `projectRoot` (absolute, or relative to the server's startup
  directory). The complete tree (default: the entry file's parent) is copied
  to a bounded temporary workspace, so parent-relative `XIncludeFile`s
  resolve like a native build and originals are never modified.
  - Limits: 10,000 entries, 256 MiB of regular-file bytes, nesting depth 64,
    15 s staging time; exceeding one returns an actionable error.
  - VCS metadata (`.git`, `.hg`, `.svn`) is excluded; symlinks (Linux) and
    junctions/reparse points (Windows), including dangling ones, are
    rejected instead of followed.
- **`pb_run` executes inside the staged copy** — compiles beside the staged
  entry file and runs with that directory as cwd, so relative resources and
  executable-relative DLL placement (`GetPathPart(ProgramFilename())`)
  work as in a native build. Stale staged executables are removed before
  compiling; files the program writes are ephemeral and deleted with the
  workspace (nothing is copied back).

### Changed

- **Docs-index preload default follows the runtime**: builds without a
  thread-safe runtime (the Windows non-`/THREAD` build) now default the
  serve-mode preload **off** and load the index lazily on the first docs
  call; `PBMCP_PRELOAD=1` force-enables it. Overlapping the preload
  worker's runtime calls with the request loop corrupted the heap on the
  non-TS build (0xC0000005/0xC0000354 in ~8-15% of docs-call sessions);
  thread-safe builds (`--thread`, required on Linux) keep the warm preload.
- Linux build (`build.sh`) passes `--thread` — required; the non-TS runtime
  heap-corrupts when the preload thread runs concurrently.
- `pb_check` best-practice notes stay always-on; the tool description now
  documents the project-staging behavior and `projectRoot` parameter.

### Fixed

- Allocation failures no longer corrupt the protocol: OOM when building a
  JSON-RPC response or growing a stdout buffer exits (1) instead of
  dereferencing null; HTML reads detect short reads and abort cleanly.

## 0.3.3

- `version` / `--version` / `-v` CLI mode; version stays consistent between
  the CLI line and `serverInfo.version`.
- `pb_check` best-practices support (procedure-scope hints, always-on lint).
- Earlier releases predate this changelog.
