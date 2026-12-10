# Setting Up and Using `pbmcp` on macOS (PureBasic IDE + Antigravity + Parallels)

`pbmcp` is a single native binary for macOS (Universal Binary `arm64` + `x86_64`) that connects the **PureBasic IDE**, the **Antigravity CLI (`agy`)**, and (optionally) **Windows PureBasic** inside a **Parallels Desktop** VM into one development loop.

---

## 1. Building and Installing on macOS

### Building the Universal Binary (`arm64` + `x86_64`)

From the repository root:

```bash
# Check source encoding and syntax
bash build.sh check

# Build the Universal Binary ./pbmcp (requires both arm64 and x64 PureBasic bundles)
bash build.sh universal

# Or build only for the current CPU architecture
bash build.sh

# Assemble the self-contained bundle under ./dist/
bash make-dist.sh
```

The `build.sh` script automatically finds PureBasic bundles in `/Applications/PureBasic*.app` (and `~/Applications/PureBasic*.app`), preferring your native CPU architecture and the newest version (for example, `PureBasic 6.50 arm64.app`).

### Installing to `/usr/local/bin` (Optional)

To avoid hardcoding the repository path, copy the binary or create a symlink:

```bash
sudo cp dist/pbmcp /usr/local/bin/pbmcp
```

Verify the binary:

```bash
pbmcp version
lipo -info /usr/local/bin/pbmcp
```

### Automatic Official Docs Index (`pb_docs_search`, `pb_command`)

On the first MCP call (`pb_docs_search`, `pb_command`, `pb_version`), `pbmcp` automatically checks its cache (`~/.cache/purebasic-mcp/` on macOS/Linux or `%LOCALAPPDATA%\purebasic-mcp\` on Windows):
- If the index is missing, older than the installed help files, or built for a different PureBasic version, `pbmcp` **automatically builds** it directly from the installed PureBasic help files with no `tools/` scripts or Node.js required.
- **Both help formats** are supported:
  - **New format (PureBasic 6.50+):** `Help/Help.zip` (DocMaker sources inside the archive);
  - **Legacy formats (PureBasic < 6.50):** unpacked HTML help directories (`help/purebasic` on macOS/Linux) and `PureBasic.chm` (on Windows).

You can also build or refresh the index manually from the CLI:

```bash
# Auto-detect from the active PureBasic installation
pbmcp index

# Force a rebuild
pbmcp index --force

# Build from a specific source (Help.zip, HTML directory, or PureBasic.chm on Windows)
pbmcp index --source "/Applications/PureBasic 6.41 arm64.app/Contents/Resources/help/purebasic" --pb-version 6.41
```

To disable automatic index building and use only an existing cache file or `PUREBASIC_MCP_INDEX`, set `PBMCP_AUTO_INDEX=0`.

---

## 2. Connecting to Antigravity CLI (`agy`)

Add the MCP server to your global `~/.gemini/config/mcp_config.json` file (set `command` to `/usr/local/bin/pbmcp` or `/path/to/pb-mcp/pbmcp`):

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

> **Tip:** To give `agy` built-in PureBasic coding rules, copy `skills/purebasic` (or `dist/skills/purebasic`) into your user skills folder (`~/.gemini/config/skills/purebasic`).

### Shared Single-Process Mode for Multiple Agents (`pbmcp http` + `launchd`)

In standard stdio mode (`"command": ...`, `"args": ["serve"]`), `agy` spawns a dedicated `pbmcp serve` process for every open agent (for example, 8 agents → 8 processes) because `stdin`/`stdout` pipes cannot be shared. If you keep many agents open at once, you can run **one shared background process** (`pbmcp http`) via macOS `launchd` and point all agents to `http://127.0.0.1:6817/mcp`.

1. **Generate a bearer token and create `~/.config/purebasic-mcp/http-auth.json`:**
   ```bash
   mkdir -p ~/.config/purebasic-mcp ~/.cache/purebasic-mcp
   chmod 700 ~/.config/purebasic-mcp
   python3 -c '
   import hashlib, json, secrets
   t = secrets.token_hex(32)
   with open("/Users/<your-user>/.config/purebasic-mcp/http-auth.json", "w") as f:
       json.dump({"clients": [{"id": "local-agy", "tokenSha256": hashlib.sha256(t.encode()).hexdigest()}]}, f, indent=2)
   print("Bearer token (paste into mcp_config.json):", t)
   '
   chmod 600 ~/.config/purebasic-mcp/http-auth.json
   ```
   *(Replace `/Users/<your-user>` with your macOS home directory and copy the printed 64-hex token into `mcp_config.json` in step 3.)*

2. **Create and load the LaunchAgent `~/Library/LaunchAgents/com.purebasic.pbmcp.plist`:**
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
   Validate and start the service:
   ```bash
   plutil -lint ~/Library/LaunchAgents/com.purebasic.pbmcp.plist
   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.purebasic.pbmcp.plist
   ```

3. **Switch `~/.gemini/config/mcp_config.json` to local Streamable HTTP:**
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
   Restart any open `agy` sessions so every agent connects to the single shared `pbmcp http` process.

- **Restarting after upgrading `pbmcp`:**
  ```bash
  launchctl kickstart -k gui/$(id -u)/com.purebasic.pbmcp
  ```
- **Shared-process caveat:** docs lookups, `pb_check`, `pb_run`, and `pb_ide_context` work independently across agents, whereas `pb_debug_start`/`pb_debug_stop` tracks one active debug session per server process, so avoid running two debug sessions at the same time from different agents.

---

## 3. Setting Up the IDE Context Hooks (`pbmcp sync`)

Open **Tools → Configure Tools** in the PureBasic IDE and add the following external tools.

### Tool 1 (Required): Sync on Save (`Cmd+S`)

- **Name:** `pbmcp sync (Save)`
- **Commandline:** `/usr/local/bin/pbmcp` *(or `/path/to/pb-mcp/pbmcp`)*
- **Arguments:**
  ```text
  sync --event save --file "%FILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"
  ```
- **Event to trigger the tool:** `Source code saved`
- **Options on the right:**
  - `[x] Run hidden`
  - `[x] Hide Tool from the Main menu`
  - `[ ] Wait until tool quits` *(leave unchecked so saving stays instant)*

### Tool 2 (Required): Sync Before Compile/Run (`F5`)

- **Name:** `pbmcp sync (Compile)`
- **Commandline:** `/usr/local/bin/pbmcp`
- **Arguments:**
  ```text
  sync --event compile --file "%FILE" --compilefile "%COMPILEFILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"
  ```
- **Event to trigger the tool:** `Before Compile/Run`
- **Options on the right:** `[x] Run hidden`, `[x] Hide Tool from the Main menu`

### Tool 3 (Optional): Manual Sync for Unsaved Selections

Lets you send your current cursor position and unsaved code selection to `agy` without saving the file to disk:

- **Name:** `pbmcp sync (Manual)`
- **Commandline:** `/usr/local/bin/pbmcp`
- **Arguments:**
  ```text
  sync --event manual --file "%FILE" --tempfile "%TEMPFILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"
  ```
- **Event to trigger the tool:** `Menu or Shortcut` (assign a shortcut such as `Cmd+Option+S`)
- **Options on the right:** `[x] Run hidden`

### How It Works

Each trigger runs `pbmcp sync` silently and writes an atomic snapshot to:

```text
~/.cache/purebasic-mcp/ide-context.json
```

When you ask `agy` in the terminal to inspect, update, or check your code, the agent calls **`pb_ide_context`** and immediately sees:
- the active file (`activeFile`), main project file (`mainFile`, auto-detected from `.pbp` or `; MainFile =`), and `projectRoot`;
- the cursor position and word under the cursor;
- the selected code snippet;
- a line-numbered code window around the cursor (`>>>`);
- open IDE tabs and active IDE compiler settings.

---

## 4. Automatic `; IDE Options`, `.pbp` Projects, and Compiler Selection

The **`pb_check`** and **`pb_run`** tools automatically read the `; IDE Options = ...` block at the bottom of your file and the active target settings from a `.pbp` project file (via `projectFile`):

- Supported options: `; EnableThread` (`--thread`), `; SubSystem = ...` (`--subsystem`), `; ExecutableFormat = Console` (`--console`), `; EnableOnError` (`--linenumbering`), `; Optimizer` (`--optimizer`), `; Constant = NAME=VALUE` (`--constant`), plus Windows-only flags (`; EnableXP`, `; EnableAdmin`, `; EnableUser`, `; DPIAware`, and `; ExecutableFormat = Shared .dll`).
- Pass `useIdeOptions: false` to disable automatic flag reading for a single call.
- To pin a specific macOS PureBasic version instead of auto-discovery, set either:
  - `PBMCP_PB_COMPILER="/Applications/PureBasic 6.41 arm64.app/Contents/Resources/compilers/pbcompiler"` **or**
  - `PUREBASIC_HOME="/Applications/PureBasic 6.41 arm64.app/Contents/Resources"`.

### Live GUI/Console Debug Sessions (`pb_debug_start`, `pb_debug_read`, `pb_debug_stop`)

To launch a PureBasic GUI (or console) application interactively while letting the agent observe live `Debug` output and error/warning logs:
- **`pb_debug_start`** compiles the project using IDE snapshot defaults, `.pbp`, and `; IDE Options` and launches it non-blockingly on macOS (via a PTY so `Debug` output flushes immediately) or in Windows via Parallels (`target: "windows"`).
- **Working directory options (`useProjectDir`, `workingDir`):** by default the launched app runs inside a temporary staged copy of the project so original files are untouched; pass `useProjectDir: true` to use the real source directory as its working directory (or `workingDir` for a custom directory) while still keeping build outputs and debug logs in the temporary staging folder.
- **Independent per-flag overrides:** passing e.g. `"debugger": false` disables only `--debugger` while preserving `--thread`, `--linenumbering`, `--optimizer`, `subsystem`, and constants from IDE/`.pbp` untouched (same for `purifier`, `thread`, `optimizer`, `lineNumbering`, `console`, `subsystem`, `constants`, or `useIdeOptions: false`).
- **`pb_debug_read`** returns incremental (`sinceLastRead: true`) or full **Debug Output** and **Error & Warning Log** entries (`[Warning]`, `[Error]` with file and line numbers) plus live process status.
- **`pb_debug_stop`** terminates the running app cleanly and cleans up its staged directory.

---

## 5. Connecting Windows PureBasic in Parallels Desktop

When your Windows VM is running with PureBasic installed (default VM name `"Windows 11"`), `agy` on macOS can check and run Windows-specific code directly:

- Calling `pb_check` with `"target": "windows"` stages the project into `~/.cache/purebasic-mcp/win-stage` (visible from Windows as `C:\Mac\Home\...` or `\\Mac\Home\...`) and runs `pbcompiler.exe /CHECK` inside the VM using `prlctl exec`.
- Calling `pb_run` with `"target": "windows"` compiles a Windows console `.exe` inside the VM, runs it, captures `stdout`/`stderr`, and cleans up all temporary files.

### Environment Variables for the Parallels Bridge

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `PBMCP_PARALLELS_VM` | `Windows 11` | Parallels VM name or UUID |
| `PBMCP_PARALLELS_WIN_PB` | *(auto-probed)* | Explicit path to `pbcompiler.exe` inside the Windows VM |
| `PBMCP_PARALLELS_WIN_SHARE` | *(auto `C:\Mac\Home` / `\\Mac\Home`)* | Windows path mapped to your macOS home folder |
| `PBMCP_PARALLELS_MAC_SHARE` | `$HOME` | macOS directory shared with Windows |
| `PBMCP_PARALLELS_STAGE_DIR` | `~/.cache/purebasic-mcp/win-stage` | Shared staging folder for `target: "windows"` |
| `PBMCP_PARALLELS_DISABLE` | `0` | Set to `1` to skip VM probing in `pb_version` |

### What to Set Up Inside the Parallels Windows VM

To let **`agy` on macOS** also see what you are editing inside the **Windows PureBasic IDE** running in Parallels, complete these steps inside the Windows VM:

1. **Enable Mac home folder sharing** in Parallels VM settings:
   **Actions → Configure → Options → Sharing → Share Mac** (by default, your macOS home folder is exposed in Windows as both `C:\Mac\Home` and `\\Mac\Home`).
2. **Build `pbmcp.exe` inside Windows** (from `cmd.exe` inside the VM, in the shared `pb-mcp` folder):
   ```bat
   cd /d C:\Mac\Home\path\to\pb-mcp
   build.cmd
   pbmcp.exe version
   ```
   *(Works with both PureBasic 6.40+ and 5.73 LTS; optionally copy `pbmcp.exe` to a local folder like `C:\Tools\pbmcp.exe`.)*
3. **Point Windows to the shared snapshot file** (run once in `cmd.exe`, then restart the Windows PureBasic IDE):
   ```bat
   setx PUREBASIC_MCP_IDE_CONTEXT "C:\Mac\Home\.cache\purebasic-mcp\ide-context.json"
   ```
   *(Either `C:\Mac\Home\...` or `\\Mac\Home\...` works.)*
4. **Configure External Tools in the Windows PureBasic IDE (`Tools → Configure Tools`)**:
   - **Sync on Save (`Ctrl+S`):**
     - **Name:** `pbmcp sync (Save)`
     - **Commandline:** `C:\Mac\Home\path\to\pb-mcp\pbmcp.exe` *(or `C:\Tools\pbmcp.exe`)*
     - **Arguments:** `sync --event save --file "%FILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"`
     - **Trigger:** `Source code saved`
     - **Options:** `[x] Run hidden`, `[x] Hide Tool from the Main menu`, `[ ] Wait until tool quits`
   - **Sync Before Compile/Run (`F5`):**
     - **Name:** `pbmcp sync (Compile)`
     - **Commandline:** path to `pbmcp.exe`
     - **Arguments:** `sync --event compile --file "%FILE" --compilefile "%COMPILEFILE" --cursor %CURSOR --selection %SELECTION --word "%WORD" --project "%PROJECT"`
     - **Trigger:** `Before Compile/Run`
     - **Options:** `[x] Run hidden`, `[x] Hide Tool from the Main menu`
   - *(Optional)* **Manual sync for unsaved selections (`Menu or Shortcut`):** use `--event manual` and `--tempfile "%TEMPFILE"`.

Once configured:
- `pb_ide_context` on macOS **automatically translates both prefixes** (`\\Mac\Home\...` and `C:\Mac\Home\...`) back to local macOS paths, so for any project stored in your shared Mac folder `agy` sees the live file from disk, cursor position, and selection.
- For files stored only on the VM's local `C:\` drive (outside `C:\Mac\Home`), `pb_ide_context` still reports the file path, cursor position, word under cursor, and selected snippet from the snapshot, though it cannot read the rest of the file from macOS disk.

---

## 6. Quick Verification and Tests

```bash
# Check detected compilers, docs index, and Parallels VM status
pbmcp version

# Run the acceptance and unit test suites
node test/run_tests.mjs
node --test test/project.test.mjs test/ide_options.test.mjs test/ide_context.test.mjs test/parallels.test.mjs test/http.test.mjs

# Run the live Parallels VM test against a running "Windows 11" VM
PBMCP_TEST_PARALLELS=1 node --test --test-name-pattern "live VM" test/parallels.test.mjs
```
