# PureBasic MCP workflow and limitations

## Confirm the toolchain

- PureBasic 6.40 is this skill's baseline. Use `pb_version` when compiler or documentation-version compatibility matters, and confirm both against the project's actual target before applying guidance on later versions.
- Use `pb_docs_search` to find command names. Use `pb_command` to check exact syntax, parameters, return values, flags, and supported OS. Do not infer names or flags from another language or an older PB version.
- For reference pages, `pb_command` may return the full-text URL rather than the page contents. Fetch that official URL when details are needed; do not inspect MCP server internals.

## HTTP deployments

The optional HTTP transport requires a verifier file and bearer authorization on
every request. Its default profile exposes only `pb_docs_search` and
`pb_command`; compiler tools require explicit `--allow-compiler-tools` and a
trusted, isolated host. HTTP remains loopback-only behind a separately
configured HTTPS gateway. See the repository's `INSTALL.md` for deployment,
token-handling, and client compatibility details.

## Compile and run

- `pb_ide_context` reads the latest PureBasic IDE snapshot saved by `pbmcp sync` (active file, main project file, project root, cursor line/column, selected code, open tabs, and IDE compiler settings).
- `pb_check` compiles a temporary copy of the main source file and does not modify the project. Use it after each coherent edit batch; isolate a change sooner when needed to diagnose a failure. Both `pb_check` and `pb_run` automatically read `; IDE Options` trailers and optional `projectFile` (`.pbp`) settings (`useIdeOptions` defaults to `true`), including thread-safe (`--thread` / `/THREAD`), subsystem, optimizer, and compile-time constants. On macOS with Parallels Desktop, pass `target: "windows"` to check or run Windows-specific code in the configured Windows VM.
- `pb_run` compiles and executes a console program. Use it only for bounded, noninteractive tests. Do not run a GUI, screen/keyboard loop, or a program waiting for user input; it may block until timeout. Record observed output and exit status.
- `pb_check` and `pb_run` stage the selected project tree into a bounded temporary workspace, so portable relative `XIncludeFile`s resolve like a native build. Pass `projectRoot` when the project reaches outside the entry file's directory (for example a parent-relative include); the default root is the entry file's parent. Symlinks/junctions, dangling links, oversized trees, and special entries are rejected with an actionable error — keep regular files inside the chosen root. `pb_run` executes inside the staged copy with the entry directory as cwd, so executable-relative DLL/assets lookups work; files the program writes are ephemeral and removed with the workspace, and nothing is copied back to the original tree.
- Prefer MCP over invoking `pbcompiler` through shells where argument translation may alter compiler switches. Use another compiler route only when MCP cannot verify the project and the alternative is safe and available.

## Failures and unavailable tools

- Distinguish source errors from tool/environment failures. Use the compiler's reported location and message, inspect the relevant source, and consult the 6.40 docs before changing code.
- Do not claim verification when a tool failed, timed out, or checked only a different file than the changed project. State precisely what was and was not verified.
- If MCP is unavailable in another session, use the official documentation and project's own compiler/test workflow if accessible. Do not invent command syntax or claim a compile check.
