import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const repo = dirname(dirname(fileURLToPath(import.meta.url)));
const exe = process.env.PBMCP_EXE || join(repo, `pbmcp${process.platform === "win32" ? ".exe" : ""}`);

function scratch(prefix) {
  return mkdtempSync(join(tmpdir(), prefix));
}

function callMcp(argsList, requests, extraEnv = {}) {
  const input = requests.map((r) => JSON.stringify(r)).join("\n") + "\n";
  const env = { ...process.env, PUREBASIC_MCP_NO_METRICS: "1", ...extraEnv };
  const res = spawnSync(exe, argsList, { input, cwd: repo, encoding: "utf8", env });
  assert.ifError(res.error);
  assert.equal(res.status, 0, `pbmcp exited ${res.status}: ${res.stderr}`);
  return res.stdout.trim().split(/\r?\n/).filter(Boolean).map((l) => JSON.parse(l));
}

function initReq(id = 1) {
  return {
    jsonrpc: "2.0",
    id,
    method: "initialize",
    params: { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "ide-ctx-test", version: "1" } },
  };
}

test("ide-context: missing snapshot returns helpful hint mentioning pbmcp sync", { concurrency: false }, () => {
  const dir = scratch("pb-idectx-missing-");
  try {
    const ctxPath = join(dir, "missing-context.json");
    const msgs = callMcp([], [
      initReq(1),
      { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "pb_ide_context", arguments: {} } },
    ], { PUREBASIC_MCP_IDE_CONTEXT: ctxPath });
    const res = msgs.find((m) => m.id === 2)?.result;
    assert.equal(res?.isError, true);
    assert.match(res?.content?.[0]?.text ?? "", /pbmcp sync/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("ide-context: pbmcp sync captures CLI + PB_TOOL_* env, .pbp mainFile, selection and snippet", { concurrency: false }, () => {
  const dir = scratch("pb-idectx-sync-");
  try {
    const ctxPath = join(dir, "cache", "ide-context.json");
    const srcDir = join(dir, "proj", "src");
    mkdirSync(srcDir, { recursive: true });

    const mainFile = join(srcDir, "main.pb");
    const unitFile = join(srcDir, "helper.pbi");
    const pbpFile = join(dir, "proj", "app.pbp");

    writeFileSync(mainFile, "EnableExplicit\nXIncludeFile \"helper.pbi\"\nEnd\n");
    writeFileSync(unitFile, [
      "; Line 1",
      "Procedure.i AddTwo(a.i, b.i)",
      "  Protected sum.i = a + b",
      "  ProcedureReturn sum",
      "EndProcedure",
      "; Line 6",
    ].join("\n"));
    writeFileSync(pbpFile, [
      '<?xml version="1.0" encoding="UTF-8"?>',
      '<project xmlns="http://www.purebasic.com/namespace" version="1.0">',
      '  <section name="targets">',
      '    <target name="Default" enabled="1" default="1">',
      '      <inputfile value="src/main.pb"/>',
      '      <options thread="1"/>',
      '      <subsystem value="Cocoa"/>',
      '    </target>',
      '  </section>',
      '</project>',
    ].join("\n"));

    const syncRes = spawnSync(exe, [
      "sync",
      "--event", "save",
      "--file", unitFile,
      "--cursor", "3x12",
      "--selection", "2x1x3x26",
      "--word", "Protected",
    ], {
      cwd: repo,
      encoding: "utf8",
      env: {
        ...process.env,
        PUREBASIC_MCP_IDE_CONTEXT: ctxPath,
        PB_TOOL_Project: pbpFile,
        PB_TOOL_Compiler: "/Applications/PureBasic 6.50 arm64.app/Contents/Resources/compilers/pbcompiler",
        PB_TOOL_FileList: `${mainFile}\n${unitFile}`,
        PB_TOOL_Thread: "1",
        PB_TOOL_SubSystem: "Cocoa",
      },
    });
    assert.ifError(syncRes.error);
    assert.equal(syncRes.status, 0, syncRes.stderr);
    assert.equal(syncRes.stdout, "", "sync must be silent on stdout");
    assert.equal(existsSync(ctxPath), true, "ide-context.json created");

    const raw = JSON.parse(readFileSync(ctxPath, "utf8"));
    assert.equal(raw.event, "save");
    assert.equal(raw.cursor.line, 3);
    assert.equal(raw.cursor.column, 12);
    assert.match(raw.selection.text, /Procedure\.i AddTwo/);
    assert.equal(raw.ideOptions.thread, true);
    assert.equal(raw.ideOptions.subsystem, "Cocoa");

    const msgs = callMcp(["serve"], [
      initReq(1),
      { jsonrpc: "2.0", id: 2, method: "tools/list", params: {} },
      { jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "pb_ide_context", arguments: { contextLines: 1, includeOpenFiles: true } } },
      { jsonrpc: "2.0", id: 4, method: "tools/call", params: { name: "pb_ide_context", arguments: { contextLines: 1, includeOpenFiles: false } } },
    ], { PUREBASIC_MCP_IDE_CONTEXT: ctxPath });

    const tools = msgs.find((m) => m.id === 2)?.result?.tools ?? [];
    assert.equal(tools.length, 9);
    assert.equal(tools.some((t) => t.name === "pb_ide_context"), true);

    const ctxRes = msgs.find((m) => m.id === 3)?.result;
    assert.equal(ctxRes?.isError, false);
    const txt = ctxRes?.content?.[0]?.text ?? "";
    assert.match(txt, /Active file:.*helper\.pbi/);
    assert.match(txt, /Main file:.*main\.pb/);
    assert.match(txt, /Project file:.*app\.pbp/);
    assert.match(txt, /Cursor:\s+line 3, col 12\s+\(word: Protected\)/);
    assert.match(txt, /--- selection \(2:1-3:26\) ---/);
    assert.match(txt, />>>\s+3 \|   Protected sum\.i = a \+ b/);
    assert.doesNotMatch(txt, /; Line 1/, "contextLines=1 excludes line 1");
    assert.match(txt, /--- open files \(2\) ---/);

    const noOpenTxt = msgs.find((m) => m.id === 4)?.result?.content?.[0]?.text ?? "";
    assert.doesNotMatch(noOpenTxt, /--- open files/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("ide-context: sync reads unsaved selection from --tempfile", { concurrency: false }, () => {
  const dir = scratch("pb-idectx-temp-");
  try {
    const ctxPath = join(dir, "ide-context.json");
    const saved = join(dir, "saved.pb");
    const unsaved = join(dir, "unsaved.tmp");
    writeFileSync(saved, "Define oldVal.i = 1\n");
    writeFileSync(unsaved, "Define unsavedSecret.i = 99\n");

    const syncRes = spawnSync(exe, [
      "sync",
      "--event", "manual",
      "--file", saved,
      "--tempfile", unsaved,
      "--cursor", "1x8",
      "--selection", "1x8x1x21",
    ], { cwd: repo, encoding: "utf8", env: { ...process.env, PUREBASIC_MCP_IDE_CONTEXT: ctxPath } });
    assert.equal(syncRes.status, 0, syncRes.stderr);

    const raw = JSON.parse(readFileSync(ctxPath, "utf8"));
    assert.equal(raw.selection.text, "unsavedSecret");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

if (process.platform === "darwin") {
  test("ide-context: translates both Windows Parallels share prefixes (\\\\Mac\\Home and C:\\Mac\\Home) to macOS home paths", { concurrency: false }, () => {
    const dir = scratch("pb-idectx-prl-");
    try {
      const ctxPath = join(dir, "win-context.json");
      const fakeShare = join(dir, "mac-home");
      const projDir = join(fakeShare, "Projects", "Demo");
      mkdirSync(projDir, { recursive: true });
      const localFile = join(projDir, "win_main.pb");
      const otherFile = join(projDir, "win_lib.pbi");
      writeFileSync(localFile, "EnableExplicit\nMessageRequester(\"Hi\", \"Win\")\nEnd\n");
      writeFileSync(otherFile, "; shared lib\n");

      writeFileSync(ctxPath, JSON.stringify({
        version: 1,
        timestamp: "2026-12-07T18:00:00",
        epoch: Math.floor(Date.now() / 1000),
        event: "save",
        hostOs: "windows",
        activeFile: "\\\\Mac\\Home\\Projects\\Demo\\win_main.pb",
        mainFile: "C:\\Mac\\Home\\Projects\\Demo\\win_main.pb",
        projectFile: "",
        projectRoot: "C:\\Mac\\Home\\Projects\\Demo",
        compilerPath: "C:\\Program Files\\PureBasic\\Compilers\\pbcompiler.exe",
        word: "MessageRequester",
        openFiles: [
          "\\\\Mac\\Home\\Projects\\Demo\\win_main.pb",
          "C:\\Mac\\Home\\Projects\\Demo\\win_lib.pbi",
        ],
        cursor: { line: 2, column: 1 },
        selection: { startLine: 0, startColumn: 0, endLine: 0, endColumn: 0, text: "" },
        ideOptions: { thread: false, console: false, sharedLib: false, onError: false, optimizer: false, debugger: false, xpSkin: true, dpiAware: true, subsystem: "", constants: [] },
      }));

      const envWithoutShareOverride = {
        PUREBASIC_MCP_IDE_CONTEXT: ctxPath,
        PBMCP_PARALLELS_MAC_SHARE: fakeShare,
      };
      delete envWithoutShareOverride.PBMCP_PARALLELS_WIN_SHARE;

      const msgs = callMcp([], [
        initReq(1),
        { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "pb_ide_context", arguments: {} } },
      ], envWithoutShareOverride);
      const res = msgs.find((m) => m.id === 2)?.result;
      assert.equal(res?.isError, false);
      const txt = res?.content?.[0]?.text ?? "";
      assert.ok(txt.includes(`Active file:  ${localFile}`), txt);
      assert.ok(txt.includes(`Main file:    ${localFile}`), txt);
      assert.ok(txt.includes(`Project root: ${projDir}`), txt);
      assert.ok(txt.includes(`  ${otherFile}`), txt);
      assert.match(txt, />>>\s+2 \| MessageRequester\("Hi", "Win"\)/);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
}
