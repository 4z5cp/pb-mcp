# Changelog

Notable changes to pbmcp. The server version lives in `src/jsonrpc.pb`
(`#SERVER_VERSION$`); every rebuild stamps its compile date automatically
(`pbmcp version` / the `pb_version` tool report both).

## 0.5.0

### Added

- **macOS support and Universal Binary** — native `#PB_OS_MacOS` support in
  `config.pb`, `console.pb`, `main.pb`, and `tool_check.pb` (`_dup`/non-buffered
  `_write` stdout, `lstat`/`lstat$INODE64`, `/var`/`/tmp` canonicalization,
  built-in `_pgexec` process-group isolation), plus `bash build.sh universal`
  to combine `arm64` and `x86_64` into one ad-hoc signed Universal Binary.
- **PureBasic IDE context hook (`pbmcp sync` + `pb_ide_context`)** — new
  `src/ide_context.pb` captures active file, main `.pb`/`.pbp` file, project
  root, open tabs, cursor, selection, and IDE options into an atomic
  `ide-context.json` snapshot; `pb_ide_context` exposes it with a numbered
  code window around the cursor and translates Parallels `\\Mac\Home\...`
  paths back to macOS.
- **Automatic `; IDE Options` and `.pbp` parsing** — new `src/ide_options.pb`
  parses `; IDE Options` trailers and `.pbp` target XML settings so `pb_check`
  and `pb_run` apply `--thread`/`/THREAD`, `--subsystem`, `--linenumbering`,
  `--optimizer`, `--console`, `--constant`, and Windows flags automatically
  (controlled via `useIdeOptions` and `projectFile`).
- **Parallels Desktop bridge (macOS → Windows VM)** — new
  `src/parallels_bridge.pb` adds `target: "windows"` to `pb_check` and
  `pb_run`, staging into `~/.cache/purebasic-mcp/win-stage` and running
  Windows `pbcompiler.exe` and compiled `.exe` binaries via `prlctl`.
  `pb_version` and `pbmcp version` report VM and compiler status.
- **Cache-directory docs-index fallback** — when the embedded index is an
  empty placeholder and no `index-*.json` sits next to the binary, `docs_index.pb`
  falls back to the newest `index-*.json` in `ConfigCacheDir()`.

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
