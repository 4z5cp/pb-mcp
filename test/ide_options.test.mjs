import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const repo = dirname(dirname(fileURLToPath(import.meta.url)));
const exe = process.env.PBMCP_EXE || join(repo, `pbmcp${process.platform === "win32" ? ".exe" : ""}`);
const env = { ...process.env, PUREBASIC_MCP_NO_METRICS: "1" };

function scratch(prefix) {
  return mkdtempSync(join(tmpdir(), prefix));
}

function callTool(name, args) {
  const input = [
    JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "ide-opts-test", version: "1" } },
    }),
    JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name, arguments: args } }),
  ].join("\n") + "\n";
  const result = spawnSync(exe, [], { input, cwd: repo, encoding: "utf8", env });
  assert.ifError(result.error);
  assert.equal(result.status, 0, `pbmcp exited ${result.status}: ${result.stderr}`);
  const lines = result.stdout.trim().split(/\r?\n/).filter(Boolean).map((l) => JSON.parse(l));
  const msg = lines.find((m) => m.id === 2);
  return {
    text: msg?.result?.content?.[0]?.text ?? "",
    isError: msg?.result?.isError === true,
  };
}

test("ide-options: pb_check reads ; IDE Options and honors useIdeOptions=false", { concurrency: false }, () => {
  const dir = scratch("pb-ideopts-");
  try {
    const file = join(dir, "threaded.pb");
    writeFileSync(file, [
      "EnableExplicit",
      "CompilerIf #PB_Compiler_Thread And Defined(APP_TEST_MODE, #PB_Constant)",
      "  Define ok.i = #APP_TEST_MODE",
      "CompilerElse",
      '  CompilerError "Missing IDE options"',
      "CompilerEndIf",
      "End",
      "",
      "; IDE Options = PureBasic 6.50 (MacOS X - arm64)",
      "; EnableThread",
      "; Constant = APP_TEST_MODE=1",
      "",
    ].join("\n"));

    const resOn = callTool("pb_check", { file });
    assert.equal(resOn.isError, false, resOn.text);
    assert.match(resOn.text, /^OK —/);
    assert.match(resOn.text, /IDE flags: .*--thread.*--constant APP_TEST_MODE=1/);

    const resOff = callTool("pb_check", { file, useIdeOptions: false });
    assert.equal(resOff.isError, true, resOff.text);
    assert.match(resOff.text, /Missing IDE options/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("ide-options: pb_check reads .pbp project XML target options and constants", { concurrency: false }, () => {
  const dir = scratch("pb-pbp-");
  try {
    const srcDir = join(dir, "src");
    mkdirSync(srcDir, { recursive: true });
    const file = join(srcDir, "app.pb");
    writeFileSync(file, [
      "EnableExplicit",
      "CompilerIf #PB_Compiler_Thread And #PBP_FLAG = 7 And Defined(PBP_DISABLED, #PB_Constant) = 0",
      "  Define v.i = #PBP_FLAG",
      "CompilerElse",
      '  CompilerError "Missing or wrong PBP options"',
      "CompilerEndIf",
      "End",
      "",
    ].join("\n"));

    const pbp = join(dir, "demo.pbp");
    writeFileSync(pbp, [
      '<?xml version="1.0" encoding="UTF-8"?>',
      '<project xmlns="http://www.purebasic.com/namespace" version="1.0" creator="PureBasic">',
      '  <section name="targets">',
      '    <target name="Main" enabled="1" default="1">',
      '      <inputfile value="src/app.pb"/>',
      '      <options thread="1" onerror="1" optimizer="1" purifier="1" debug="1"/>',
      '      <format exe="console"/>',
      '      <constants>',
      '        <constant value="#PBP_FLAG=7" enable="1"/>',
      '        <constant value="#PBP_DISABLED=1" enable="0"/>',
      '      </constants>',
      '    </target>',
      '  </section>',
      '</project>',
      "",
    ].join("\n"));

    const res = callTool("pb_check", { file, projectFile: pbp });
    assert.equal(res.isError, false, res.text);
    assert.match(res.text, /^OK —/);
    assert.match(res.text, /--thread/);
    assert.match(res.text, /--linenumbering/);
    assert.match(res.text, /--optimizer/);
    assert.match(res.text, /--constant PBP_FLAG=7/);
    assert.doesNotMatch(res.text, /--purifier/);
    assert.doesNotMatch(res.text, /PBP_DISABLED/);

    const badProj = callTool("pb_check", { file, projectFile: join(dir, "missing.pbp") });
    assert.equal(badProj.isError, true);
    assert.match(badProj.text, /Project file not found:/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("ide-options: pb_run inherits thread and constant flags in console mode", { concurrency: false }, () => {
  const dir = scratch("pb-run-opts-");
  try {
    const file = join(dir, "run_opts.pb");
    writeFileSync(file, [
      "EnableExplicit",
      "OpenConsole()",
      'PrintN("thread=" + Str(#PB_Compiler_Thread) + " flag=" + Str(#RUN_FLAG))',
      "CloseConsole()",
      "End",
      "",
      "; IDE Options = PureBasic 6.50 (MacOS X - arm64)",
      "; EnableThread",
      "; Constant = RUN_FLAG=42",
      "",
    ].join("\n"));

    const res = callTool("pb_run", { file });
    assert.equal(res.isError, false, res.text);
    assert.match(res.text, /exit 0 /);
    assert.match(res.text, /thread=1 flag=42/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("ide-options: unsafe subsystem and constant values are safely ignored", { concurrency: false }, () => {
  const dir = scratch("pb-unsafe-opts-");
  try {
    const file = join(dir, "safe.pb");
    writeFileSync(file, [
      "EnableExplicit",
      "Define ok.i = 1",
      "End",
      "",
      "; IDE Options = PureBasic 6.50",
      "; SubSystem = bad --version",
      "; Constant = BAD=1 --help",
      "; Constant = GOOD=9",
      "",
    ].join("\n"));

    const res = callTool("pb_check", { file });
    assert.equal(res.isError, false, res.text);
    assert.match(res.text, /IDE flags: --constant GOOD=9$/m);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("docs-index: version CLI falls back to ConfigCacheDir when no index sits next to binary", { concurrency: false }, () => {
  const cleanEnv = { ...process.env };
  delete cleanEnv.PUREBASIC_MCP_INDEX;
  const r = spawnSync(exe, ["version"], { cwd: repo, encoding: "utf8", env: cleanEnv });
  assert.ifError(r.error);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /Docs index: PB \d+\.\d+,/);
  assert.match(r.stdout, /purebasic-mcp[\/\\]index-\d+\.\d+\.json/);
});
