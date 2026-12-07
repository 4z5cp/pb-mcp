; ---------------------------------------------------------------------------
; parallels_bridge.pb - macOS <-> Parallels Desktop Windows PureBasic bridge.
;
; Allows `pb_check` and `pb_run` with `target: "windows"` to stage project
; files in a shared folder under $HOME (~/.cache/purebasic-mcp/win-stage),
; run the Windows pbcompiler.exe inside the running Parallels VM via prlctl,
; and return structured diagnostics or console output back to macOS.
;
; Source-encoding rule: UTF-8 WITH BOM (see console.pb header).
; ---------------------------------------------------------------------------
EnableExplicit

CompilerIf #PB_Compiler_OS = #PB_OS_MacOS

Global gPrlCachedVm$    = ""
Global gPrlCachedWinPb$ = ""
Global gPrlCachedVer$   = ""
Global gPrlCachedShare$ = ""

Procedure.s ParallelsCliPath()
  Protected env$ = GetEnvironmentVariable("PBMCP_PARALLELS_CLI")
  If env$ <> "" : ProcedureReturn env$ : EndIf
  ProcedureReturn "/usr/local/bin/prlctl"
EndProcedure

Procedure.s ParallelsVmName()
  Protected env$ = GetEnvironmentVariable("PBMCP_PARALLELS_VM")
  If env$ <> "" : ProcedureReturn env$ : EndIf
  ProcedureReturn "Windows 11"
EndProcedure

Procedure.s ParallelsMacShareRoot()
  Protected env$ = GetEnvironmentVariable("PBMCP_PARALLELS_MAC_SHARE")
  If env$ = "" : env$ = GetHomeDirectory() : EndIf
  ProcedureReturn ProjectNormalizedPath(env$)
EndProcedure

Procedure.s ParallelsStageDir()
  Protected env$ = GetEnvironmentVariable("PBMCP_PARALLELS_STAGE_DIR")
  If env$ <> "" : ProcedureReturn ResolvePath(env$) : EndIf
  ProcedureReturn PathJoin(ConfigCacheDir(), "win-stage")
EndProcedure

; Translate a macOS path under ParallelsMacShareRoot() to a Windows path.
Procedure.s ParallelsMacToWinPath(MacPath$, WinShare$)
  Protected macNorm$ = ProjectNormalizedPath(MacPath$)
  Protected rootNorm$ = ParallelsMacShareRoot()
  If macNorm$ = "" Or rootNorm$ = "" Or WinShare$ = "" : ProcedureReturn "" : EndIf

  Protected cleanShare$ = WinShare$
  While Len(cleanShare$) > 1 And Right(cleanShare$, 1) = "\"
    If Len(cleanShare$) = 3 And Mid(cleanShare$, 2, 1) = ":" : Break : EndIf
    cleanShare$ = Left(cleanShare$, Len(cleanShare$) - 1)
  Wend

  If macNorm$ = rootNorm$
    ProcedureReturn cleanShare$
  EndIf
  Protected prefix$ = rootNorm$
  If Right(prefix$, 1) <> "/" : prefix$ + "/" : EndIf
  If Left(macNorm$, Len(prefix$)) <> prefix$
    ProcedureReturn ""
  EndIf

  Protected rel$ = ReplaceString(Mid(macNorm$, Len(prefix$) + 1), "/", "\")
  If Right(cleanShare$, 1) = "\" : ProcedureReturn cleanShare$ + rel$ : EndIf
  ProcedureReturn cleanShare$ + "\" + rel$
EndProcedure

Procedure.s ParallelsQueryVmStatus(VmName$)
  Protected cli$ = ParallelsCliPath()
  If FileSize(cli$) < 0 : ProcedureReturn "prlctl-missing" : EndIf
  Protected proc.RunResT
  RunProcessCapture(cli$, "status " + ProcQ(VmName$), "", 5000, @proc)
  If proc\spawnFailed : ProcedureReturn "unavailable" : EndIf
  Protected out$ = LCase(TrimAll(proc\stdout))
  If FindString(out$, "running", 1) > 0 : ProcedureReturn "running" : EndIf
  If FindString(out$, "suspended", 1) > 0 : ProcedureReturn "suspended" : EndIf
  If FindString(out$, "paused", 1) > 0 : ProcedureReturn "paused" : EndIf
  If FindString(out$, "stopped", 1) > 0 : ProcedureReturn "stopped" : EndIf
  ProcedureReturn "unavailable"
EndProcedure

Procedure.s ParallelsDetectCompilerVersion(VmName$, WinPb$)
  Protected proc.RunResT
  RunProcessCapture(ParallelsCliPath(), "exec " + ProcQ(VmName$) + " --current-user " + ProcQ(WinPb$) + " /VERSION", "", 10000, @proc)
  If proc\spawnFailed : ProcedureReturn "" : EndIf
  Protected out$ = proc\stdout
  Protected version$ = ""
  Protected re.i = CreateRegularExpression(#PB_Any, "PureBasic\s+(\d+\.\d+)")
  If re
    If ExamineRegularExpression(re, out$)
      If NextRegularExpressionMatch(re)
        version$ = RegularExpressionGroup(re, 1)
      EndIf
    EndIf
    FreeRegularExpression(re)
  EndIf
  ProcedureReturn version$
EndProcedure

Procedure.i ParallelsVersionScore(Ver$)
  If Ver$ = "" : ProcedureReturn 0 : EndIf
  Protected major.i = Val(StringField(Ver$, 1, "."))
  Protected minor.i = Val(StringField(Ver$, 2, "."))
  ProcedureReturn major * 100000 + minor * 1000
EndProcedure

; Scan a Windows parent directory inside the VM for PureBasic* installs.
Procedure ParallelsScanWinParent(VmName$, ParentDir$, ArchBonus.i, *bestScore.Integer, *bestPb.String, *bestVer.String)
  If ParentDir$ = "" : ProcedureReturn : EndIf
  Protected pattern$ = ParentDir$
  If Right(pattern$, 1) <> "\" : pattern$ + "\" : EndIf
  pattern$ + "PureBasic*"

  Protected dirProc.RunResT
  RunProcessCapture(ParallelsCliPath(), "exec " + ProcQ(VmName$) + " --current-user cmd.exe /c dir /b /ad " + ProcQ(pattern$), "", 5000, @dirProc)
  If dirProc\spawnFailed Or dirProc\exitCode <> 0 : ProcedureReturn : EndIf

  Protected norm$ = ReplaceString(dirProc\stdout, Chr(13) + Chr(10), Chr(10))
  norm$ = ReplaceString(norm$, Chr(13), Chr(10))
  Protected n.i = CountString(norm$, Chr(10)) + 1
  Protected i.i, folder$, baseDir$, candPb$, ver$, sc.i
  baseDir$ = ParentDir$
  If Right(baseDir$, 1) = "\" : baseDir$ = Left(baseDir$, Len(baseDir$) - 1) : EndIf

  For i = 1 To n
    folder$ = Trim(StringField(norm$, i, Chr(10)))
    If folder$ = "" Or LCase(folder$) = "yes" : Continue : EndIf
    If Left(LCase(folder$), 9) <> "purebasic" : Continue : EndIf
    If FindString(folder$, "\", 1) Or FindString(folder$, "/", 1) Or FindString(folder$, ":", 1) : Continue : EndIf
    candPb$ = baseDir$ + "\" + folder$ + "\Compilers\pbcompiler.exe"
    ver$ = ParallelsDetectCompilerVersion(VmName$, candPb$)
    If ver$ <> ""
      sc = ParallelsVersionScore(ver$) + ArchBonus
      If sc > *bestScore\i
        *bestScore\i = sc
        *bestPb\s = candPb$
        *bestVer\s = ver$
      EndIf
    EndIf
  Next
EndProcedure

Procedure.i ParallelsEnsureReady(*winPb.String, *winVer.String, *winShare.String, *errOut.String)
  *winPb\s = "" : *winVer\s = "" : *winShare\s = "" : *errOut\s = ""
  Protected vm$ = ParallelsVmName()
  Protected cli$ = ParallelsCliPath()
  If FileSize(cli$) < 0
    *errOut\s = "Parallels CLI not found: " + cli$
    ProcedureReturn #False
  EndIf

  Protected status$ = ParallelsQueryVmStatus(vm$)
  If status$ <> "running"
    *errOut\s = "Parallels VM '" + vm$ + "' is not running (status: " + status$ + ")"
    ProcedureReturn #False
  EndIf

  Protected envWinPb$ = GetEnvironmentVariable("PBMCP_PARALLELS_WIN_PB")
  Protected envWinShare$ = GetEnvironmentVariable("PBMCP_PARALLELS_WIN_SHARE")

  If gPrlCachedVm$ = vm$ And gPrlCachedWinPb$ <> "" And envWinPb$ = "" And envWinShare$ = ""
    *winPb\s = gPrlCachedWinPb$
    *winVer\s = gPrlCachedVer$
    *winShare\s = gPrlCachedShare$
    ProcedureReturn #True
  EndIf

  ; Resolve Windows share path for macOS $HOME.
  Protected share$ = envWinShare$
  If share$ = ""
    Protected shareProc.RunResT
    RunProcessCapture(cli$, "exec " + ProcQ(vm$) + " --current-user cmd.exe /c if exist C:\Mac\Home echo YES", "", 5000, @shareProc)
    If FindString(UCase(shareProc\stdout), "YES", 1) > 0
      share$ = "C:\Mac\Home"
    Else
      share$ = "\\Mac\Home"
    EndIf
  EndIf

  ; Resolve Windows pbcompiler.exe and detect its version.
  Protected foundPb$ = "", foundVer$ = ""
  If envWinPb$ <> ""
    foundPb$ = envWinPb$
    foundVer$ = ParallelsDetectCompilerVersion(vm$, foundPb$)
    If foundVer$ = ""
      *errOut\s = "Windows PureBasic compiler failed version check inside VM '" + vm$ + "': " + foundPb$
      ProcedureReturn #False
    EndIf
  Else
    Protected bestScore.Integer, bestPb.String, bestVer.String
    bestScore\i = -1 : bestPb\s = "" : bestVer\s = ""
    ParallelsScanWinParent(vm$, "C:\Program Files", 10000, @bestScore, @bestPb, @bestVer)
    ParallelsScanWinParent(vm$, "C:\", 5000, @bestScore, @bestPb, @bestVer)
    ParallelsScanWinParent(vm$, "C:\Program Files (x86)", 0, @bestScore, @bestPb, @bestVer)

    Protected ladProc.RunResT
    RunProcessCapture(cli$, "exec " + ProcQ(vm$) + " --current-user cmd.exe /c echo %LOCALAPPDATA%", "", 5000, @ladProc)
    Protected lad$ = TrimAll(ladProc\stdout)
    If lad$ <> "" And UCase(lad$) <> "YES" And UCase(lad$) <> "%LOCALAPPDATA%" And FindString(lad$, ":\", 1) > 0
      ParallelsScanWinParent(vm$, lad$ + "\Programs", 10000, @bestScore, @bestPb, @bestVer)
    EndIf

    foundPb$ = bestPb\s
    foundVer$ = bestVer\s

    ; Fallback to fixed candidate paths when directory listing is unavailable.
    If foundPb$ = ""
      Protected NewList winCands$()
      AddElement(winCands$()) : winCands$() = "C:\Program Files\PureBasic\Compilers\pbcompiler.exe"
      AddElement(winCands$()) : winCands$() = "C:\Program Files (x86)\PureBasic\Compilers\pbcompiler.exe"
      AddElement(winCands$()) : winCands$() = "C:\PureBasic\Compilers\pbcompiler.exe"
      ForEach winCands$()
        foundVer$ = ParallelsDetectCompilerVersion(vm$, winCands$())
        If foundVer$ <> ""
          foundPb$ = winCands$()
          Break
        EndIf
      Next
    EndIf
    If foundPb$ = ""
      *errOut\s = "Windows PureBasic compiler not found inside VM '" + vm$ + "' (set PBMCP_PARALLELS_WIN_PB)"
      ProcedureReturn #False
    EndIf
  EndIf

  If envWinPb$ = "" And envWinShare$ = ""
    gPrlCachedVm$ = vm$
    gPrlCachedWinPb$ = foundPb$
    gPrlCachedVer$ = foundVer$
    gPrlCachedShare$ = share$
  EndIf
  *winPb\s = foundPb$
  *winVer\s = foundVer$
  *winShare\s = share$
  ProcedureReturn #True
EndProcedure

; Optional status line for `pb_version` and `pbmcp version`.
Procedure.s ParallelsStatusLine()
  If GetEnvironmentVariable("PBMCP_PARALLELS_DISABLE") = "1" : ProcedureReturn "" : EndIf
  If FileSize(ParallelsCliPath()) < 0 : ProcedureReturn "" : EndIf
  Protected vm$ = ParallelsVmName()
  Protected winPb.String, winVer.String, winShare.String, errOut.String
  If ParallelsEnsureReady(@winPb, @winVer, @winShare, @errOut)
    ProcedureReturn "Parallels Windows: VM '" + vm$ + "' running, PureBasic " + winVer\s + " — " + winPb\s
  EndIf
  Protected status$ = ParallelsQueryVmStatus(vm$)
  ProcedureReturn "Parallels Windows: VM '" + vm$ + "' (" + status$ + ")"
EndProcedure

; Run pb_check inside the Parallels Windows VM via shared staging directory.
Procedure ParallelsRunCheck(AbsFile$, ProjectRoot$, *c.CheckResT, UseIdeOptions.i = #True, ProjectFile$ = "")
  ClearList(*c\errors())
  *c\ok = #False
  *c\lineCount = 0
  *c\durationMs = 0
  *c\timedOut = #False
  *c\rawTail = ""
  *c\sourceText = ""
  *c\stagingError = ""
  *c\appliedFlags = ""

  Protected src$ = ReadSourceWhole(AbsFile$)
  *c\sourceText = src$
  *c\lineCount = SourceLines(src$)

  Protected winPb.String, winVer.String, winShare.String, errOut.String
  If Not ParallelsEnsureReady(@winPb, @winVer, @winShare, @errOut)
    *c\stagingError = errOut\s
    ProcedureReturn
  EndIf

  If UseIdeOptions
    Protected ideOpts.IdeOptionsT
    IdeOptionsReset(@ideOpts)
    IdeOptionsParseSource(src$, @ideOpts, GetPathPart(AbsFile$))
    If ProjectFile$ <> ""
      IdeOptionsParsePbp(ProjectFile$, @ideOpts)
    EndIf
    *c\appliedFlags = IdeOptionsBuildFlags(@ideOpts, #PB_OS_Windows, "check")
  EndIf

  Protected copy.TempCopyT
  MakeTempCopy(AbsFile$, ProjectRoot$, @copy, ParallelsStageDir())
  If copy\ok = #False
    *c\stagingError = copy\error
    ProcedureReturn
  EndIf

  Protected winFile$ = ParallelsMacToWinPath(copy\file, winShare\s)
  If winFile$ = ""
    CleanupTempDir(copy\dir)
    *c\stagingError = "staged file is outside Parallels shared folder (" + ParallelsMacShareRoot() + "): " + copy\file
    ProcedureReturn
  EndIf

  Protected vm$ = ParallelsVmName()
  Protected params$ = "exec " + ProcQ(vm$) + " --current-user " + ProcQ(winPb\s) + " /CHECK"
  If *c\appliedFlags <> "" : params$ + " " + *c\appliedFlags : EndIf
  params$ + " " + ProcQ(winFile$)

  Protected proc.RunResT
  RunProcessCapture(ParallelsCliPath(), params$, "", #CHECK_TIMEOUT_MS + 15000, @proc)
  CleanupTempDir(copy\dir)

  NewList warningsLocal.DiagT()
  ParseDiagnostics(proc\stdout, *c\errors(), warningsLocal())
  *c\durationMs = proc\durationMs
  *c\timedOut = proc\timedOut
  *c\ok = Bool(proc\spawnFailed = #False And proc\exitCode = 0 And proc\timedOut = #False And ListSize(*c\errors()) = 0)

  If *c\ok = #False And ListSize(*c\errors()) = 0 And proc\spawnFailed = #False
    Protected combined$ = proc\stdout
    If TrimAll(proc\stderr) <> "" : combined$ + Chr(10) + proc\stderr : EndIf
    Protected stripped$ = TrimAll(combined$)
    If stripped$ = "" : stripped$ = "Windows compiler produced no output" : EndIf
    Protected nLines.i = CountString(stripped$, Chr(10)) + 1
    Protected startLine.i = nLines - 9
    If startLine < 1 : startLine = 1 : EndIf
    Protected tail$ = "", i.i
    For i = startLine To nLines
      If tail$ <> "" : tail$ + Chr(10) : EndIf
      tail$ + StringField(stripped$, i, Chr(10))
    Next
    *c\rawTail = tail$
  EndIf
EndProcedure

; Compile and run a Windows console program inside the Parallels VM.
Procedure ParallelsRunConsoleProgram(AbsFile$, ProjectRoot$, List ProgArgs$(), TimeoutMs.i, *res.RunResultT, UseIdeOptions.i = #True, ProjectFile$ = "")
  ClearList(*res\compileErrors())
  *res\ok = #False
  *res\compileDurationMs = 0
  *res\noExecutable = #False
  *res\timedOut = #False
  *res\durationMs = 0
  *res\hasRun = #False
  *res\stagingError = ""

  Protected t0.i = ElapsedMilliseconds()

  Protected winPb.String, winVer.String, winShare.String, errOut.String
  If Not ParallelsEnsureReady(@winPb, @winVer, @winShare, @errOut)
    *res\stagingError = errOut\s
    *res\durationMs = ElapsedMilliseconds() - t0
    ProcedureReturn
  EndIf

  Protected extraFlags$ = ""
  If UseIdeOptions
    Protected ideOpts.IdeOptionsT
    IdeOptionsReset(@ideOpts)
    IdeOptionsParseSource(ReadSourceWhole(AbsFile$), @ideOpts, GetPathPart(AbsFile$))
    If ProjectFile$ <> ""
      IdeOptionsParsePbp(ProjectFile$, @ideOpts)
    EndIf
    extraFlags$ = IdeOptionsBuildFlags(@ideOpts, #PB_OS_Windows, "run")
  EndIf

  Protected copy.TempCopyT
  MakeTempCopy(AbsFile$, ProjectRoot$, @copy, ParallelsStageDir())
  If copy\ok = #False
    *res\stagingError = copy\error
    *res\durationMs = ElapsedMilliseconds() - t0
    ProcedureReturn
  EndIf

  Protected base$ = GetFilePart(copy\file)
  Protected dot.i = Len(base$)
  If dot > 3 And LCase(Right(base$, 3)) = ".pb" : dot - 3 : EndIf
  Protected runCwd$ = GetPathPart(copy\file)
  Protected exe$ = PathJoin(runCwd$, Left(base$, dot) + ".exe")
  If FileSize(exe$) >= 0 And DeleteFile(exe$, #PB_FileSystem_Force) = 0
    CleanupTempDir(copy\dir)
    *res\stagingError = "project staging failed: cannot remove stale staged executable " + exe$
    *res\durationMs = ElapsedMilliseconds() - t0
    ProcedureReturn
  EndIf

  Protected winFile$ = ParallelsMacToWinPath(copy\file, winShare\s)
  Protected winExe$ = ParallelsMacToWinPath(exe$, winShare\s)
  If winFile$ = "" Or winExe$ = ""
    CleanupTempDir(copy\dir)
    *res\stagingError = "staged file is outside Parallels shared folder (" + ParallelsMacShareRoot() + "): " + copy\file
    *res\durationMs = ElapsedMilliseconds() - t0
    ProcedureReturn
  EndIf

  Protected vm$ = ParallelsVmName()
  Protected cli$ = ParallelsCliPath()
  Protected compileParams$ = "exec " + ProcQ(vm$) + " --current-user " + ProcQ(winPb\s) + " /CONSOLE"
  If extraFlags$ <> "" : compileParams$ + " " + extraFlags$ : EndIf
  compileParams$ + " /EXE " + ProcQ(winExe$) + " " + ProcQ(winFile$)

  RunProcessCapture(cli$, compileParams$, "", #COMPILE_TIMEOUT_MS + 15000, @*res\compileRes)
  *res\compileDurationMs = *res\compileRes\durationMs
  NewList ignoredWarnings.DiagT()
  ParseDiagnostics(*res\compileRes\stdout, *res\compileErrors(), ignoredWarnings())
  If *res\compileRes\spawnFailed = #False And *res\compileRes\exitCode <> 0 And *res\compileRes\timedOut = #False And ListSize(*res\compileErrors()) = 0
    ; Retry once on transient Windows AV or shared-folder file-lock failures.
    Delay(250)
    RunProcessCapture(cli$, compileParams$, "", #COMPILE_TIMEOUT_MS + 15000, @*res\compileRes)
    *res\compileDurationMs = *res\compileRes\durationMs
    ParseDiagnostics(*res\compileRes\stdout, *res\compileErrors(), ignoredWarnings())
  EndIf

  Protected compileFailed.i = Bool(*res\compileRes\spawnFailed Or *res\compileRes\exitCode <> 0 Or ListSize(*res\compileErrors()) > 0)
  If compileFailed = #False
    If FileSize(exe$) < 0
      *res\noExecutable = #True
    Else
      Protected runParams$ = "exec " + ProcQ(vm$) + " --current-user " + ProcQ(winExe$)
      Protected joinedArgs$ = JoinArgs(ProgArgs$())
      If joinedArgs$ <> "" : runParams$ + " " + joinedArgs$ : EndIf
      RunProcessCapture(cli$, runParams$, "", TimeoutMs + 5000, @*res\runRes)
      *res\hasRun = #True
      *res\timedOut = *res\runRes\timedOut
      If *res\timedOut
        Protected killRes.RunResT
        RunProcessCapture(cli$, "exec " + ProcQ(vm$) + " --current-user taskkill /IM " + ProcQ(GetFilePart(exe$)) + " /T /F", "", 5000, @killRes)
      EndIf
    EndIf
  EndIf

  CleanupTempDir(copy\dir)
  *res\durationMs = ElapsedMilliseconds() - t0
  *res\ok = Bool(*res\hasRun And *res\runRes\exitCode = 0 And *res\runRes\timedOut = #False)
EndProcedure

CompilerEndIf
