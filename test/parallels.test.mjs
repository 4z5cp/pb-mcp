import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const repo = dirname(dirname(fileURLToPath(import.meta.url)));
const exe = process.env.PBMCP_EXE || join(repo, `pbmcp${process.platform === "win32" ? ".exe" : ""}`);

function scratch(prefix) {
  return mkdtempSync(join(tmpdir(), prefix));
}

function callTool(name, args, extraEnv = {}) {
  const input = [
    JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "parallels-test", version: "1" } },
    }),
    JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name, arguments: args } }),
  ].join("\n") + "\n";
  const env = { ...process.env, PUREBASIC_MCP_NO_METRICS: "1", ...extraEnv };
  const res = spawnSync(exe, [], { input, cwd: repo, encoding: "utf8", env });
  assert.ifError(res.error);
  assert.equal(res.status, 0, `pbmcp exited ${res.status}: ${res.stderr}`);
  const msg = res.stdout.trim().split(/\r?\n/).filter(Boolean).map((l) => JSON.parse(l)).find((m) => m.id === 2);
  return {
    text: msg?.result?.content?.[0]?.text ?? "",
    isError: msg?.result?.isError === true,
    stderr: res.stderr,
  };
}

if (process.platform === "darwin") {
  test("parallels: invalid target returns validation error", { concurrency: false }, () => {
    const dir = scratch("pb-prl-target-");
    try {
      const file = join(dir, "ok.pb");
      writeFileSync(file, "EnableExplicit\nEnd\n");
      const res = callTool("pb_check", { file, target: "solaris" });
      assert.equal(res.isError, true);
      assert.match(res.text, /MCP error -32602/);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("parallels (mock): pb_check stages under Mac share, passes Windows flags, and parses errors", { concurrency: false }, () => {
    const dir = scratch("pb-prl-mock-");
    try {
      const shareRoot = join(dir, "mac-home");
      const stageDir = join(shareRoot, "win-stage");
      const projDir = join(shareRoot, "proj");
      mkdirSync(stageDir, { recursive: true });
      mkdirSync(projDir, { recursive: true });

      const logFile = join(dir, "prlctl.log");
      const mockCli = join(dir, "mock-prlctl.sh");
      writeFileSync(mockCli, `#!/bin/bash
echo "ARGS:$*" >> ${JSON.stringify(logFile)}
if [ "$1" = "status" ]; then
  echo "VM $2 exist running"
  exit 0
fi
if [ "$1" = "exec" ]; then
  shift 3
  if [ "$1" = "cmd.exe" ]; then
    echo "YES"
    exit 0
  fi
  for a in "$@"; do
    if [ "$a" = "/VERSION" ]; then
      echo "PureBasic 6.40 (Windows - x64) - (c) 2026 Fantaisie Software"
      exit 0
    fi
  done
  last=""
  for a in "$@"; do last="$a"; done
  if echo "$last" | grep -qi "bad.pb"; then
    echo "Error: Line 3 - UndefinedWinCall() is not a function."
    exit 1
  fi
  echo "Syntax check finished without error."
  exit 0
fi
exit 1
`);
      chmodSync(mockCli, 0o755);

      const okFile = join(projDir, "ok.pb");
      writeFileSync(okFile, [
        "EnableExplicit",
        "End",
        "; IDE Options = PureBasic 6.40 (Windows - x64)",
        "; EnableThread",
        "; EnableXP",
        "; DPIAware",
        "; Constant = WIN_FLAG=1",
      ].join("\n"));

      const badFile = join(projDir, "bad.pb");
      writeFileSync(badFile, "EnableExplicit\nDefine a.i\nUndefinedWinCall()\nEnd\n");

      const mockEnv = {
        PBMCP_PARALLELS_CLI: mockCli,
        PBMCP_PARALLELS_VM: "Windows 11",
        PBMCP_PARALLELS_MAC_SHARE: shareRoot,
        PBMCP_PARALLELS_STAGE_DIR: stageDir,
      };

      const okRes = callTool("pb_check", { file: okFile, target: "windows" }, mockEnv);
      assert.equal(okRes.isError, false, okRes.text);
      assert.match(okRes.text, /^OK —/);
      assert.match(okRes.text, /IDE flags: \/THREAD \/XP \/DPIAWARE \/CONSTANT WIN_FLAG=1/);

      const badRes = callTool("pb_check", { file: badFile, target: "windows" }, mockEnv);
      assert.equal(badRes.isError, true, badRes.text);
      assert.match(badRes.text, /Line 3: UndefinedWinCall\(\) is not a function/);

      const verRes = callTool("pb_version", {}, mockEnv);
      assert.equal(verRes.isError, false);
      assert.equal(verRes.stderr, "");
      assert.match(verRes.text, /Parallels Windows: VM 'Windows 11' running, PureBasic 6\.40/);

      const logged = readFileSync(logFile, "utf8");
      assert.match(logged, /\/CHECK \/THREAD \/XP \/DPIAWARE \/CONSTANT WIN_FLAG=1 C:\\Mac\\Home\\win-stage\\pbmcp-/);
      assert.deepEqual(readdirSync(stageDir).filter((n) => n.startsWith("pbmcp-")), []);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("parallels (mock): stopped VM returns actionable error and pb_run executes Windows exe", { concurrency: false }, () => {
    const dir = scratch("pb-prl-run-");
    try {
      const shareRoot = join(dir, "mac-home");
      const stageDir = join(shareRoot, "win-stage");
      const projDir = join(shareRoot, "proj");
      mkdirSync(stageDir, { recursive: true });
      mkdirSync(projDir, { recursive: true });

      const stoppedCli = join(dir, "stopped-prlctl.sh");
      writeFileSync(stoppedCli, `#!/bin/bash
if [ "$1" = "status" ]; then
  echo "VM $2 exist stopped"
  exit 0
fi
exit 1
`);
      chmodSync(stoppedCli, 0o755);

      const src = join(projDir, "win_hello.pb");
      writeFileSync(src, "OpenConsole()\nPrintN(\"hi\")\nCloseConsole()\nEnd\n");

      const stoppedRes = callTool("pb_check", { file: src, target: "windows" }, {
        PBMCP_PARALLELS_CLI: stoppedCli,
        PBMCP_PARALLELS_VM: "Windows 11",
        PBMCP_PARALLELS_MAC_SHARE: shareRoot,
        PBMCP_PARALLELS_STAGE_DIR: stageDir,
      });
      assert.equal(stoppedRes.isError, true);
      assert.match(stoppedRes.text, /Parallels VM 'Windows 11' is not running \(status: stopped\)/);

      const runCli = join(dir, "run-prlctl.mjs");
      writeFileSync(runCli, `#!${process.execPath}
import { writeFileSync } from "node:fs";
const args = process.argv.slice(2);
if (args[0] === "status") {
  console.log(\`VM \${args[1]} exist running\`);
  process.exit(0);
}
if (args[0] === "exec") {
  const rest = args.slice(3);
  if (rest[0] === "cmd.exe") {
    console.log("YES");
    process.exit(0);
  }
  if (rest.includes("/VERSION")) {
    console.log("PureBasic 5.73 LTS (Windows - x64)");
    process.exit(0);
  }
  if (/pbcompiler\\.exe$/i.test(rest[0] || "")) {
    const exeIdx = rest.indexOf("/EXE");
    if (exeIdx >= 0 && rest[exeIdx + 1]) {
      const winExe = rest[exeIdx + 1];
      const rel = winExe.replace(/^C:\\\\Mac\\\\Home\\\\/i, "").replace(/\\\\/g, "/");
      writeFileSync(${JSON.stringify(shareRoot)} + "/" + rel, "MZ");
    }
    process.exit(0);
  }
  console.log("WIN_STDOUT:" + rest.join(" "));
  process.exit(0);
}
process.exit(1);
`);
      chmodSync(runCli, 0o755);

      const runRes = callTool("pb_run", { file: src, args: ["arg1"], target: "windows" }, {
        PBMCP_PARALLELS_CLI: runCli,
        PBMCP_PARALLELS_VM: "Windows 11",
        PBMCP_PARALLELS_MAC_SHARE: shareRoot,
        PBMCP_PARALLELS_STAGE_DIR: stageDir,
      });
      assert.equal(runRes.isError, false, runRes.text);
      assert.match(runRes.text, /exit 0 /);
      assert.match(runRes.text, /WIN_STDOUT:C:\\Mac\\Home\\win-stage\\pbmcp-.*win_hello\.exe arg1/);
      assert.deepEqual(readdirSync(stageDir).filter((n) => n.startsWith("pbmcp-")), []);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("parallels (mock): scans all PureBasic* folders and picks newest Windows compiler version", { concurrency: false }, () => {
    const dir = scratch("pb-prl-scan-");
    try {
      const mockCli = join(dir, "scan-prlctl.mjs");
      writeFileSync(mockCli, `#!${process.execPath}
const args = process.argv.slice(2);
if (args[0] === "status") {
  console.log(\`VM \${args[1]} exist running\`);
  process.exit(0);
}
if (args[0] === "exec") {
  const rest = args.slice(3);
  if (rest[0] === "cmd.exe" && rest[1] === "/c") {
    const cmdStr = rest.slice(2).join(" ");
    if (cmdStr.includes("if exist C:\\\\Mac\\\\Home")) { console.log("YES"); process.exit(0); }
    if (cmdStr.includes("echo %LOCALAPPDATA%")) { console.log("C:\\\\Users\\\\dev\\\\AppData\\\\Local"); process.exit(0); }
    if (cmdStr.includes("dir /b /ad") && cmdStr.includes("C:\\\\Program Files\\\\PureBasic*")) {
      console.log("PureBasic");
      console.log("PureBasic 6.50");
      console.log("PureBasic6.21");
      process.exit(0);
    }
    process.exit(1);
  }
  const exe = rest[0] || "";
  if (rest.includes("/VERSION")) {
    if (exe.includes("PureBasic 6.50")) console.log("PureBasic 6.50 (Windows - x64)");
    else if (exe.includes("PureBasic6.21")) console.log("PureBasic 6.21 (Windows - x64)");
    else console.log("PureBasic 5.73 LTS (Windows - x64)");
    process.exit(0);
  }
}
process.exit(1);
`);
      chmodSync(mockCli, 0o755);

      const verRes = callTool("pb_version", {}, {
        PBMCP_PARALLELS_CLI: mockCli,
        PBMCP_PARALLELS_VM: "Windows 11",
      });
      assert.equal(verRes.isError, false, verRes.text);
      assert.match(verRes.text, /Parallels Windows: VM 'Windows 11' running, PureBasic 6\.50 — C:\\Program Files\\PureBasic 6\.50\\Compilers\\pbcompiler\.exe/);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  if (process.env.PBMCP_TEST_PARALLELS === "1") {
    test("parallels (live VM): pb_check and pb_run execute inside Windows 11", { concurrency: false }, () => {
      const dir = scratch("pb-prl-live-");
      try {
        const verRes = callTool("pb_version", {});
        assert.equal(verRes.isError, false, verRes.text);
        assert.match(verRes.text, /Parallels Windows: VM 'Windows 11' running, PureBasic 6\.50 — C:\\Program Files\\PureBasic 6\.50\\Compilers\\pbcompiler\.exe/);
        const goodWin = join(dir, "live_win.pb");
        writeFileSync(goodWin, [
          "EnableExplicit",
          "CompilerIf #PB_Compiler_OS <> #PB_OS_Windows",
          '  CompilerError "Expected Windows compiler"',
          "CompilerEndIf",
          "OpenConsole()",
          'PrintN("Hello from Windows PureBasic! arg=" + ProgramParameter(0))',
          "CloseConsole()",
          "End",
          "",
          "; IDE Options = PureBasic 5.73 LTS (Windows - x64)",
          "; EnableThread",
          "; EnableXP",
          "; DPIAware",
        ].join("\n"));

        const badWin = join(dir, "bad_win.pb");
        writeFileSync(badWin, "EnableExplicit\nDefine x.i\nMissingWinFunc(x)\nEnd\n");

        const chkOk = callTool("pb_check", { file: goodWin, target: "windows" });
        assert.equal(chkOk.isError, false, chkOk.text);
        assert.match(chkOk.text, /^OK —/);
        assert.match(chkOk.text, /IDE flags: \/THREAD \/XP \/DPIAWARE/);

        const chkErr = callTool("pb_check", { file: badWin, target: "windows" });
        assert.equal(chkErr.isError, true, chkErr.text);
        assert.match(chkErr.text, /Line 3:/);

        const runOk = callTool("pb_run", { file: goodWin, args: ["ok42"], target: "windows" });
        assert.equal(runOk.isError, false, runOk.text);
        assert.match(runOk.text, /Hello from Windows PureBasic! arg=ok42/);
      } finally {
        rmSync(dir, { recursive: true, force: true });
      }
    });
  }
}
