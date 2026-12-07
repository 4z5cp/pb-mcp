import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const repo = dirname(dirname(fileURLToPath(import.meta.url)));
const exe = process.env.PBMCP_EXE || join(repo, `pbmcp${process.platform === "win32" ? ".exe" : ""}`);

const PB650_HELP_ZIP = "/Applications/PureBasic 6.50 arm64.app/Contents/Resources/Help/Help.zip";
const PB641_HTML_DIR = "/Applications/PureBasic 6.41 arm64.app/Contents/Resources/help/purebasic";

function scratch(prefix) {
  return mkdtempSync(join(tmpdir(), prefix));
}

function callMcp(requests, extraEnv = {}) {
  const input = requests.map((r) => JSON.stringify(r)).join("\n") + "\n";
  const env = { ...process.env, PUREBASIC_MCP_NO_METRICS: "1", ...extraEnv };
  if (!("PUREBASIC_MCP_INDEX" in extraEnv)) delete env.PUREBASIC_MCP_INDEX;
  const res = spawnSync(exe, ["serve"], { input, cwd: repo, encoding: "utf8", env });
  assert.ifError(res.error);
  assert.equal(res.status, 0, `pbmcp exited ${res.status}: ${res.stderr}`);
  assert.equal(res.stderr, "", `expected silent stderr in serve mode, got: ${res.stderr}`);
  return res.stdout.trim().split(/\r?\n/).filter(Boolean).map((l) => JSON.parse(l));
}

function initReq(id = 1) {
  return {
    jsonrpc: "2.0",
    id,
    method: "initialize",
    params: { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "docs-build-test", version: "1" } },
  };
}

test("CLI index: builds PB 6.50 index from Help.zip", {
  concurrency: false,
  skip: !existsSync(PB650_HELP_ZIP),
}, () => {
  const dir = scratch("pb-idx-650-");
  try {
    const outPath = join(dir, "index-6.50.json");
    const res = spawnSync(exe, [
      "index", "--force", "--source", PB650_HELP_ZIP, "--pb-version", "6.50", "--out", outPath,
    ], { cwd: repo, encoding: "utf8" });
    assert.ifError(res.error);
    assert.equal(res.status, 0, `pbmcp index failed: ${res.stderr}`);
    assert.ok(existsSync(outPath), "output index file created");

    const data = JSON.parse(readFileSync(outPath, "utf8"));
    assert.equal(data.schemaVersion, 1);
    assert.equal(data.purebasicVersion, "6.50");
    assert.equal(data.source?.kind, "help-zip");
    assert.ok(data.commands.length >= 1900, `expected >= 1900 commands, got ${data.commands.length}`);
    assert.ok(data.reference.length >= 1500, `expected >= 1500 reference entries, got ${data.reference.length}`);

    const byName = new Map(data.commands.map((c) => [c.name, c]));
    for (const cmd of [
      "ExtractArray", "JoinArray", "WindowResolutionX", "XmlDialogGadget",
      "DisableGadgetRedraw", "UseOSImageDecoder", "EncodeSound", "WaterHeight", "Abs", "OpenWindow",
    ]) {
      assert.ok(byName.has(cmd), `missing command ${cmd}`);
    }

    const ow = byName.get("OpenWindow");
    assert.deepEqual(ow.os, ["All"]);
    assert.ok(
      ow.parameters.some((p) => p.description.includes("#PB_Window_Modal")),
      "OpenWindow should include #PB_Window_Modal from PB 6.50",
    );

    const refTitles = new Set(data.reference.map((r) => r.title));
    assert.ok(refTitles.has("#PB_Window_Modal"), "missing #PB_Window_Modal constant ref");
    assert.ok(refTitles.has("#PB_File_Atomic"), "missing #PB_File_Atomic constant ref");
    assert.ok(refTitles.has("Enumeration"), "missing Enumeration keyword alias");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("CLI index: builds PB 6.41 index from legacy HTML help dir", {
  concurrency: false,
  skip: !existsSync(PB641_HTML_DIR),
}, () => {
  const dir = scratch("pb-idx-641-");
  try {
    const outPath = join(dir, "index-6.41.json");
    const res = spawnSync(exe, [
      "index", "--force", "--source", PB641_HTML_DIR, "--pb-version", "6.41", "--out", outPath,
    ], { cwd: repo, encoding: "utf8" });
    assert.ifError(res.error);
    assert.equal(res.status, 0, `pbmcp index failed: ${res.stderr}`);
    assert.ok(existsSync(outPath), "output index file created");

    const data = JSON.parse(readFileSync(outPath, "utf8"));
    assert.equal(data.schemaVersion, 1);
    assert.equal(data.purebasicVersion, "6.41");
    assert.equal(data.source?.kind, "html-dir");
    assert.ok(data.commands.length >= 1800, `expected >= 1800 commands, got ${data.commands.length}`);

    const byName = new Set(data.commands.map((c) => c.name));
    assert.ok(byName.has("OpenWindow"));
    assert.ok(byName.has("CreateFile"));
    const refTitles = new Set(data.reference.map((r) => r.title));
    assert.ok(refTitles.has("Enumeration"));
    assert.ok(refTitles.has("#PB_Any"));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("MCP serve auto-builds index on first call, skips rebuild when fresh, and rebuilds when stale", {
  concurrency: false,
  skip: !existsSync(PB650_HELP_ZIP),
}, () => {
  const dir = scratch("pb-idx-auto-");
  try {
    const cacheHome = join(dir, "xdg-cache");
    const pbCacheDir = join(cacheHome, "purebasic-mcp");
    const expectedIndex = join(pbCacheDir, "index-6.50.json");

    // Seed only an old 6.41 cache file to verify auto-upgrade to installed 6.50.
    mkdirSync(pbCacheDir, { recursive: true });
    writeFileSync(join(pbCacheDir, "index-6.41.json"), JSON.stringify({
      schemaVersion: 1,
      generatedAt: "2026-01-01T00:00:00.000Z",
      purebasicVersion: "6.41",
      source: { kind: "test" },
      libraries: { window: { dir: "window", commandCount: 1 } },
      commands: [{
        name: "OldCmd", library: "window", file: "window/oldcmd.html",
        syntax: ["OldCmd()"], description: "Old placeholder command",
        parameters: [], returnValue: "", remarks: "", example: "", os: ["All"], seeAlso: [],
      }],
      reference: [],
    }));

    const env = { XDG_CACHE_HOME: cacheHome, PBMCP_PRELOAD: "0" };

    // 1. First MCP session must auto-build index-6.50.json silently and answer 6.50 commands.
    const msgs1 = callMcp([
      initReq(1),
      { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "pb_version", arguments: {} } },
      { jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "pb_docs_search", arguments: { query: "ExtractArray" } } },
      { jsonrpc: "2.0", id: 4, method: "tools/call", params: { name: "pb_command", arguments: { name: "WindowResolutionX" } } },
    ], env);

    const verTxt = msgs1.find((m) => m.id === 2)?.result?.content?.[0]?.text ?? "";
    assert.match(verTxt, /Docs index: PB 6\.50,/);
    assert.ok(existsSync(expectedIndex), "auto-built index-6.50.json should exist");

    const searchTxt = msgs1.find((m) => m.id === 3)?.result?.content?.[0]?.text ?? "";
    assert.match(searchTxt, /ExtractArray \(array\)/);

    const cmdTxt = msgs1.find((m) => m.id === 4)?.result?.content?.[0]?.text ?? "";
    assert.match(cmdTxt, /WindowResolutionX\(#Window\)/);

    const mtimeAfterBuild = statSync(expectedIndex).mtimeMs;

    // 2. Second MCP session must reuse the up-to-date cache without rewriting it.
    const msgs2 = callMcp([
      initReq(1),
      { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "pb_version", arguments: {} } },
    ], env);
    assert.match(msgs2.find((m) => m.id === 2)?.result?.content?.[0]?.text ?? "", /Docs index: PB 6\.50,/);
    assert.equal(statSync(expectedIndex).mtimeMs, mtimeAfterBuild, "fresh index must not be rebuilt");

    // 3. Make cached index older than Help.zip; next MCP call must rebuild automatically.
    const oldTime = new Date(2000, 0, 1);
    utimesSync(expectedIndex, oldTime, oldTime);
    const msgs3 = callMcp([
      initReq(1),
      { jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "pb_version", arguments: {} } },
    ], env);
    assert.match(msgs3.find((m) => m.id === 2)?.result?.content?.[0]?.text ?? "", /Docs index: PB 6\.50,/);
    assert.ok(statSync(expectedIndex).mtimeMs > oldTime.getTime() + 1000, "stale index must be rebuilt");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
