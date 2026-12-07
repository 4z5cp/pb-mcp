import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const repo = dirname(dirname(fileURLToPath(import.meta.url)));
const exe = process.env.PBMCP_EXE || join(repo, `pbmcp${process.platform === "win32" ? ".exe" : ""}`);

function scratch(prefix) {
  return mkdtempSync(join(tmpdir(), prefix));
}

// Persistent stdio MCP session so pb_debug_start/read/stop share state.
async function withMcpSession(extraEnv, fn) {
  const env = { ...process.env, PUREBASIC_MCP_NO_METRICS: "1", ...extraEnv };
  const child = spawn(exe, ["serve"], { cwd: repo, env, stdio: ["pipe", "pipe", "pipe"] });
  let buf = "";
  let stderr = "";
  const pending = new Map();
  let nextId = 1;

  child.stdout.setEncoding("utf8");
  child.stderr.setEncoding("utf8");
  child.stderr.on("data", (d) => { stderr += d; });
  child.stdout.on("data", (chunk) => {
    buf += chunk;
    let nl;
    while ((nl = buf.indexOf("\n")) >= 0) {
      const line = buf.slice(0, nl).trim();
      buf = buf.slice(nl + 1);
      if (!line) continue;
      const msg = JSON.parse(line);
      if (msg.id != null && pending.has(msg.id)) {
        const resolve = pending.get(msg.id);
        pending.delete(msg.id);
        resolve(msg);
      }
    }
  });

  function sendReq(method, params) {
    const id = nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error(`timeout waiting for response ${id} (${method})`));
      }, 30000);
      pending.set(id, (msg) => {
        clearTimeout(timer);
        resolve(msg);
      });
      child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
    });
  }

  async function callTool(name, args = {}) {
    const resp = await sendReq("tools/call", { name, arguments: args });
    const res = resp.result;
    return {
      isError: res?.isError === true,
      text: res?.content?.[0]?.text ?? "",
    };
  }

  try {
    await sendReq("initialize", {
      protocolVersion: "2025-03-26",
      capabilities: {},
      clientInfo: { name: "tool-debug-test", version: "1" },
    });
    await fn({ callTool, getStderr: () => stderr });
  } finally {
    child.stdin.end();
    await new Promise((resolve) => {
      const t = setTimeout(() => { child.kill("SIGKILL"); resolve(); }, 3000);
      child.on("exit", () => { clearTimeout(t); resolve(); });
    });
  }
}

test("debug: GUI live Debug + Warning + incremental read + stop", { concurrency: false }, async () => {
  const dir = scratch("pb-dbg-gui-");
  try {
    const src = join(dir, "gui_live.pb");
    writeFileSync(src, [
      "EnableExplicit",
      'If OpenWindow(0, 100, 100, 220, 80, "Live Test", #PB_Window_Invisible)',
      '  Debug "tick-1"',
      '  DebuggerWarning("warn-1")',
      "  Delay(150)",
      '  Debug "tick-2"',
      "  Define t0.i = ElapsedMilliseconds()",
      "  Repeat",
      "    While WindowEvent() : Wend",
      "    Delay(20)",
      "  Until ElapsedMilliseconds() - t0 > 10000",
      "  CloseWindow(0)",
      "EndIf",
      "",
    ].join("\n"));

    await withMcpSession({}, async ({ callTool }) => {
      const start = await callTool("pb_debug_start", { file: src, startupWaitMs: 3000 });
      assert.equal(start.isError, false, start.text);
      assert.match(start.text, /DEBUG STARTED/);
      assert.match(start.text, /Status:\s+running/);
      assert.match(start.text, /tick-1/);
      assert.match(start.text, /tick-2/);
      assert.match(start.text, /\[Warning\] warn-1/);

      const read2 = await callTool("pb_debug_read", { sinceLastRead: true });
      assert.equal(read2.isError, false, read2.text);
      assert.doesNotMatch(read2.text, /tick-1/, "sinceLastRead=true must not repeat tick-1");

      const readFull = await callTool("pb_debug_read", { sinceLastRead: false });
      assert.equal(readFull.isError, false, readFull.text);
      assert.match(readFull.text, /tick-1/);
      assert.match(readFull.text, /\[Warning\] warn-1/);

      const stop = await callTool("pb_debug_stop", {});
      assert.equal(stop.isError, false, stop.text);
      assert.match(stop.text, /DEBUG STOPPED/);
      assert.match(stop.text, /stopped by pb_debug_stop/);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("debug: GUI runtime debugger error reports Error Log and exits cleanly", { concurrency: false }, async () => {
  const dir = scratch("pb-dbg-err-");
  try {
    const src = join(dir, "gui_err.pb");
    writeFileSync(src, [
      "EnableExplicit",
      'If OpenWindow(0, 100, 100, 220, 80, "Err Test", #PB_Window_Invisible)',
      '  Debug "before-err"',
      "  CloseWindow(999)",
      "  CloseWindow(0)",
      "EndIf",
      "",
    ].join("\n"));

    await withMcpSession({}, async ({ callTool }) => {
      const start = await callTool("pb_debug_start", { file: src, startupWaitMs: 3000 });
      assert.equal(start.isError, false, start.text);
      assert.match(start.text, /before-err/);
      assert.match(start.text, /\[Error\] The specified #Window is not initialised\./);
      assert.match(start.text, /Line: 4/);
      assert.match(start.text, /exited on debugger error \(exit 1\)/);

      // Session remains readable with sinceLastRead=false after crash until stop/next start.
      const full = await callTool("pb_debug_read", { sinceLastRead: false });
      assert.equal(full.isError, false, full.text);
      assert.match(full.text, /before-err/);
      assert.match(full.text, /Line: 4/);

      const stop = await callTool("pb_debug_stop", {});
      assert.equal(stop.isError, false, stop.text);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("debug: inherits IDE options and overrides debugger flag independently", { concurrency: false }, async () => {
  const dir = scratch("pb-dbg-flags-");
  try {
    const src = join(dir, "flags.pb");
    writeFileSync(src, [
      "EnableExplicit",
      "OpenConsole()",
      'PrintN("dbg=" + Str(#PB_Compiler_Debugger) + " thr=" + Str(#PB_Compiler_Thread) + " val=" + Str(#MY_VAL))',
      "CloseConsole()",
      "",
      "; IDE Options = PureBasic 6.50",
      "; EnableThread",
      "; EnableOnError",
      "; Optimizer",
      "; UseDebugger",
      "; ExecutableFormat = Console",
      "; Constant = MY_VAL=7",
      "",
    ].join("\n"));

    await withMcpSession({}, async ({ callTool }) => {
      // Disabling debugger must keep thread, optimizer, lineNumbering, and constants from IDE.
      const resOff = await callTool("pb_debug_start", {
        file: src,
        debugger: false,
        startupWaitMs: 1500,
      });
      assert.equal(resOff.isError, false, resOff.text);
      assert.match(resOff.text, /Flags:.*debugger=off \(arg\)/);
      assert.match(resOff.text, /Flags:.*--thread \(IDE\)/);
      assert.match(resOff.text, /Flags:.*CONST:MY_VAL=7 \(IDE\)/);
      assert.match(resOff.text, /dbg=0 thr=1 val=7/);

      // Disabling useIdeOptions drops IDE thread/constants while honoring explicit flags.
      const resNoIde = await callTool("pb_debug_start", {
        file: src,
        useIdeOptions: false,
        debugger: true,
        console: true,
        constants: ["MY_VAL=42"],
        startupWaitMs: 1500,
      });
      assert.equal(resNoIde.isError, false, resNoIde.text);
      assert.match(resNoIde.text, /dbg=1 thr=0 val=42/);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("debug: uses IDE snapshot defaults when file argument is omitted", { concurrency: false }, async () => {
  const dir = scratch("pb-dbg-snap-");
  const otherDir = scratch("pb-dbg-unrelated-");
  try {
    const src = join(dir, "snap_app.pb");
    const unrelatedSrc = join(otherDir, "standalone.pb");
    const ctxPath = join(dir, "ide-context.json");
    writeFileSync(src, [
      "EnableExplicit",
      "OpenConsole()",
      'PrintN("from-snapshot thr=" + Str(#PB_Compiler_Thread) + " opt=" + Str(#MY_FLAG))',
      "CloseConsole()",
      "",
    ].join("\n"));
    writeFileSync(unrelatedSrc, [
      "EnableExplicit",
      "OpenConsole()",
      'PrintN("unrelated thr=" + Str(#PB_Compiler_Thread))',
      "CloseConsole()",
      "",
    ].join("\n"));

    writeFileSync(ctxPath, JSON.stringify({
      version: 1,
      hostOs: process.platform === "darwin" ? "macos" : "windows",
      activeFile: src,
      mainFile: src,
      projectFile: "",
      projectRoot: dir,
      compilerPath: "",
      ideOptions: {
        thread: true,
        console: true,
        sharedLib: false,
        onError: true,
        optimizer: false,
        purifier: false,
        debugger: true,
        xpSkin: false,
        admin: false,
        userMode: false,
        dpiAware: false,
        subsystem: "",
        constants: ["MY_FLAG=99"],
      },
    }));

    await withMcpSession({ PUREBASIC_MCP_IDE_CONTEXT: ctxPath }, async ({ callTool }) => {
      const res = await callTool("pb_debug_start", { startupWaitMs: 1500 });
      assert.equal(res.isError, false, res.text);
      assert.match(res.text, /from-snapshot thr=1 opt=99/);

      // A standalone file outside the IDE projectRoot must NOT inherit snapshot options.
      const resUnrelated = await callTool("pb_debug_start", {
        file: unrelatedSrc,
        console: true,
        startupWaitMs: 1500,
      });
      assert.equal(resUnrelated.isError, false, resUnrelated.text);
      assert.match(resUnrelated.text, /unrelated thr=0/);
      assert.doesNotMatch(resUnrelated.text, /--thread \(IDE\)/);
      assert.doesNotMatch(resUnrelated.text, /MY_FLAG/);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
    rmSync(otherDir, { recursive: true, force: true });
  }
});

test("debug: compile error returns structured Error Log without launching", { concurrency: false }, async () => {
  const dir = scratch("pb-dbg-compileerr-");
  try {
    const src = join(dir, "bad.pb");
    writeFileSync(src, [
      "EnableExplicit",
      "x = 123",
      "",
    ].join("\n"));

    await withMcpSession({}, async ({ callTool }) => {
      const res = await callTool("pb_debug_start", { file: src });
      assert.equal(res.isError, true);
      assert.match(res.text, /DEBUG START FAILED/);
      assert.match(res.text, /Line 2:/);

      const after = await callTool("pb_debug_read", {});
      assert.equal(after.isError, true);
      assert.match(after.text, /No active debug session/);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("debug: GUI .app keeps project working directory and reads relative settings.ini", { concurrency: false }, async () => {
  const dir = scratch("pb-dbg-cwd-");
  try {
    writeFileSync(join(dir, "settings.ini"), "[Rotator]\nPort = /dev/tty.usbmodemTEST\n");
    const src = join(dir, "cwd_app.pb");
    writeFileSync(src, [
      "EnableExplicit",
      'If OpenWindow(0, 100, 100, 220, 80, "CWD Test", #PB_Window_Invisible)',
      '  Debug "CWD=" + GetCurrentDirectory()',
      '  If OpenPreferences("settings.ini", #PB_Preference_GroupSeparator)',
      '    PreferenceGroup("Rotator")',
      '    Define p$ = ReadPreferenceString("Port", "COM1")',
      '    Debug "PORT=" + p$',
      "    ClosePreferences()",
      "  Else",
      '    Debug "PORT=OPEN_FAILED"',
      "  EndIf",
      "  CloseWindow(0)",
      "EndIf",
      "",
    ].join("\n"));

    const pbp = join(dir, "cwd_app.pbp");
    writeFileSync(pbp, [
      '<?xml version="1.0" encoding="UTF-8"?>',
      '<project xmlns="http://www.purebasic.com/namespace" version="1.0" creator="PureBasic">',
      '  <section name="targets">',
      '    <target name="Default Target" enabled="1" default="1">',
      '      <inputfile value="cwd_app.pb"/>',
      '      <options thread="1" debug="1"/>',
      '      <purifier enable="1"/>',
      "    </target>",
      "  </section>",
      "</project>",
      "",
    ].join("\n"));

    await withMcpSession({}, async ({ callTool }) => {
      const res = await callTool("pb_debug_start", {
        file: src,
        projectFile: pbp,
        startupWaitMs: 3000,
      });
      assert.equal(res.isError, false, res.text);
      assert.match(res.text, /Flags:.*--purifier \(IDE\)/);
      assert.match(res.text, /PORT=\/dev\/tty\.usbmodemTEST/);
      assert.doesNotMatch(res.text, /\.app\/Contents\//);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("debug: useProjectDir and workingDir run in real directory and persist writes", { concurrency: false }, async () => {
  const dir = scratch("pb-dbg-projdir-");
  const customDir = scratch("pb-dbg-customdir-");
  try {
    writeFileSync(join(dir, "settings.ini"), "[App]\nVal = initial\n");
    writeFileSync(join(customDir, "settings.ini"), "[App]\nVal = from_custom\n");
    const src = join(dir, "workdir_app.pb");
    writeFileSync(src, [
      "EnableExplicit",
      'If OpenWindow(0, 100, 100, 220, 80, "WorkDir Test", #PB_Window_Invisible)',
      '  If OpenPreferences("settings.ini", #PB_Preference_GroupSeparator)',
      '    PreferenceGroup("App")',
      '    Define before$ = ReadPreferenceString("Val", "MISSING")',
      '    Debug "BEFORE=" + before$',
      '    WritePreferenceString("Val", "updated_by_debug")',
      "    ClosePreferences()",
      "  EndIf",
      "  CloseWindow(0)",
      "EndIf",
      "",
    ].join("\n"));

    await withMcpSession({}, async ({ callTool }) => {
      // Case A: default staged copy isolates writes from the real directory.
      const resStaged = await callTool("pb_debug_start", {
        file: src,
        startupWaitMs: 3000,
      });
      assert.equal(resStaged.isError, false, resStaged.text);
      assert.match(resStaged.text, /WorkDir:.*\(staged\)/);
      assert.match(resStaged.text, /BEFORE=initial/);
      assert.match(readFileSync(join(dir, "settings.ini"), "utf8"), /Val = initial/);

      // Case B: useProjectDir=true reads and persists writes in the real directory without leaving build artifacts.
      const resProj = await callTool("pb_debug_start", {
        file: src,
        useProjectDir: true,
        startupWaitMs: 3000,
      });
      assert.equal(resProj.isError, false, resProj.text);
      assert.match(resProj.text, /WorkDir:.*\(project\)/);
      assert.match(resProj.text, /BEFORE=initial/);
      assert.match(readFileSync(join(dir, "settings.ini"), "utf8"), /Val\s*=\s*updated_by_debug/);
      assert.deepEqual(readdirSync(dir).sort(), ["settings.ini", "workdir_app.pb"]);

      // Case C: workingDir overrides useProjectDir and uses the specified directory.
      const resCustom = await callTool("pb_debug_start", {
        file: src,
        useProjectDir: true,
        workingDir: customDir,
        startupWaitMs: 3000,
      });
      assert.equal(resCustom.isError, false, resCustom.text);
      assert.match(resCustom.text, /WorkDir:.*\(custom\)/);
      assert.match(resCustom.text, /BEFORE=from_custom/);
      assert.match(readFileSync(join(customDir, "settings.ini"), "utf8"), /Val\s*=\s*updated_by_debug/);

      // Case D: non-existent workingDir returns a clear validation error.
      const resMissing = await callTool("pb_debug_start", {
        file: src,
        workingDir: join(dir, "does_not_exist"),
      });
      assert.equal(resMissing.isError, true);
      assert.match(resMissing.text, /Working directory not found/);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
    rmSync(customDir, { recursive: true, force: true });
  }
});

test("debug (Parallels live VM): Windows GUI Debug, Warning, Error, and Stop", {
  concurrency: false,
  skip: process.platform !== "darwin" || process.env.PBMCP_TEST_PARALLELS !== "1",
}, async () => {
  const dir = scratch("pb-dbg-winlive-");
  try {
    const src = join(dir, "win_live.pb");
    writeFileSync(src, [
      "EnableExplicit",
      'If OpenWindow(0, 100, 100, 220, 80, "Win Live Test", #PB_Window_Invisible)',
      '  Debug "win-tick-1"',
      '  DebuggerWarning("win-warn-1")',
      "  CloseWindow(999)",
      "  CloseWindow(0)",
      "EndIf",
      "",
    ].join("\n"));

    await withMcpSession({}, async ({ callTool }) => {
      const res = await callTool("pb_debug_start", {
        file: src,
        target: "windows",
        startupWaitMs: 4000,
      });
      assert.equal(res.isError, false, res.text);
      assert.match(res.text, /\[windows\]/);
      assert.match(res.text, /win-tick-1/);
      assert.match(res.text, /\[Warning\] win-warn-1/);
      assert.match(res.text, /\[Error\] The specified #Window is not initialised\./);
      assert.match(res.text, /Line: 5/);
    });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
