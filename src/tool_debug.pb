; ---------------------------------------------------------------------------
; tool_debug.pb - live GUI/console debug runner (pb_debug_start,
; pb_debug_read, pb_debug_stop).
;
; Builds the target PureBasic project using IDE/.pbp options (with independent
; per-flag overrides), launches the app non-blockingly under PureBasic's CLI
; debugger (`--debugger` / `/DEBUGGER`), captures live `Debug` output as well
; as compiler and runtime error/warning logs, and stops it cleanly on request
; on macOS, Windows, Linux, and macOS -> Parallels Windows VM.
;
; Source-encoding rule: UTF-8 WITH BOM (see console.pb header).
; ---------------------------------------------------------------------------
EnableExplicit

#DBG_DEFAULT_WAIT_MS  = 1000
#DBG_MAX_WAIT_MS      = 10000
#DBG_LOG_CAP          = 16000
#DBG_ERR_CAP          = 8000

Structure DebugSessionT
  active.i
  sessionId.s
  target.s            ; "macos", "windows", "linux"
  viaParallels.i
  sourceFile.s
  projectFile.s
  projectRoot.s
  compilerPath.s
  flagsSummary.s
  stageDir.s
  stageEntryDir.s
  origEntryDir.s
  launchCwd.s
  launchCwdTag.s      ; "staged", "project", or "custom"
  winStageEntryDir.s
  winOrigEntryDir.s
  exePath.s
  logPath.s
  childPidFile.s
  winPidFile.s
  winExitFile.s
  readOffset.q
  prog.i
  pid.i
  startedMs.i
  exited.i
  exitCode.i
  exitCodeUnknown.i
  stoppedByUser.i
  terminatedOnError.i
  compileDurationMs.i
  compileArgsUsed.s
  List compileErrors.DiagT()
  List compileWarnings.DiagT()
EndStructure

Global gDbg.DebugSessionT
Global gDbgSeq.i = 0

; ---------------------------------------------------------------------------
; helpers
; ---------------------------------------------------------------------------

; Resolve optional compiler override ("arm64", "x64", bundle .app, or pbcompiler).
Procedure.s DbgFindMacCompilerByArch(WantArch$)
  Protected lcWant$ = LCase(Trim(WantArch$))
  Protected bestScore.i = -1, bestComp$ = ""
  Protected Dim roots$(1)
  roots$(0) = "/Applications"
  roots$(1) = GetHomeDirectory() + "Applications"
  Protected r.i
  For r = 0 To 1
    Protected h.i = ExamineDirectory(#PB_Any, roots$(r), "PureBasic*.app")
    If h = 0 : Continue : EndIf
    While NextDirectoryEntry(h)
      If DirectoryEntryType(h) = #PB_DirectoryEntry_Directory
        Protected bName$ = DirectoryEntryName(h)
        Protected comp$ = PathJoin(PathJoin(roots$(r), bName$), "Contents/Resources/compilers/pbcompiler")
        If FileSize(comp$) < 0 : Continue : EndIf
        Protected lc$ = LCase(bName$)
        Protected hasArm.i = Bool(FindString(lc$, "arm64", 1) > 0)
        Protected hasX64.i = Bool(FindString(lc$, "x64", 1) > 0 Or FindString(lc$, "x86_64", 1) > 0)
        Protected sc.i = 0
        If lcWant$ = "arm64"
          If hasArm : sc + 10000
          ElseIf Not hasX64 : sc + 5000
          Else : Continue
          EndIf
        Else
          If hasX64 : sc + 10000
          ElseIf Not hasArm : sc + 5000
          Else : Continue
          EndIf
        EndIf
        Protected re.i = CreateRegularExpression(#PB_Any, "(\d+)\.(\d+)")
        Protected verSc.i = 600
        If re
          If ExamineRegularExpression(re, lc$) And NextRegularExpressionMatch(re)
            verSc = Val(RegularExpressionGroup(re, 1)) * 100 + Val(RegularExpressionGroup(re, 2))
          EndIf
          FreeRegularExpression(re)
        EndIf
        If sc + verSc > bestScore
          bestScore = sc + verSc
          bestComp$ = comp$
        EndIf
      EndIf
    Wend
    FinishDirectory(h)
  Next
  ProcedureReturn bestComp$
EndProcedure

Procedure.s DbgResolveMacCompiler(CompilerArg$, SnapCompiler$, *errOut.String)
  *errOut\s = ""
  Protected arg$ = Trim(CompilerArg$)
  If arg$ <> ""
    Protected lc$ = LCase(arg$)
    If lc$ = "arm64" Or lc$ = "x64" Or lc$ = "x86_64"
      Protected arch$ = "x64"
      If lc$ = "arm64" : arch$ = "arm64" : EndIf
      Protected found$ = DbgFindMacCompilerByArch(arch$)
      If found$ = ""
        *errOut\s = "No PureBasic macOS compiler found for architecture '" + arg$ + "'"
        ProcedureReturn ""
      EndIf
      ProcedureReturn found$
    EndIf
    Protected cand$ = ResolvePath(arg$)
    If FileSize(cand$) = -2
      Protected inApp$ = PathJoin(cand$, "Contents/Resources/compilers/pbcompiler")
      If FileSize(inApp$) >= 0 : ProcedureReturn inApp$ : EndIf
      Protected inHome$ = PathJoin(cand$, "compilers/pbcompiler")
      If FileSize(inHome$) >= 0 : ProcedureReturn inHome$ : EndIf
    ElseIf FileSize(cand$) >= 0
      ProcedureReturn cand$
    EndIf
    *errOut\s = "Specified PureBasic compiler not found: " + arg$
    ProcedureReturn ""
  EndIf

  If SnapCompiler$ <> "" And Left(SnapCompiler$, 1) = "/" And FileSize(SnapCompiler$) >= 0
    ProcedureReturn SnapCompiler$
  EndIf
  ProcedureReturn ConfigCompiler()
EndProcedure

; Compute PureBasic resources home for a macOS pbcompiler path, or "" if unrelated.
Procedure.s DbgMacHomeForCompiler(CompilerPath$)
  Protected suffix$ = "/compilers/pbcompiler"
  If Len(CompilerPath$) > Len(suffix$) And Right(CompilerPath$, Len(suffix$)) = suffix$
    ProcedureReturn Left(CompilerPath$, Len(CompilerPath$) - Len(suffix$))
  EndIf
  ProcedureReturn ""
EndProcedure

; Read raw bytes from LogPath$ starting at StartOffset into a UTF-8 normalized string.
Procedure.s DbgReadLogChunk(LogPath$, StartOffset.q, *newOffset.Quad)
  *newOffset\q = StartOffset
  Protected sz.q = FileSize(LogPath$)
  If sz <= 0 Or sz <= StartOffset
    ProcedureReturn ""
  EndIf
  Protected f.i = ReadFile(#PB_Any, LogPath$)
  If f = 0 : ProcedureReturn "" : EndIf
  FileSeek(f, StartOffset)
  Protected toRead.i = sz - StartOffset
  If toRead > #MAX_CAPTURE_CHARS : toRead = #MAX_CAPTURE_CHARS : EndIf
  Protected *buf = AllocateMemory(toRead + 2)
  If *buf = 0 : CloseFile(f) : ProcedureReturn "" : EndIf
  Protected got.i = ReadData(f, *buf, toRead)
  CloseFile(f)
  If got <= 0
    FreeMemory(*buf)
    ProcedureReturn ""
  EndIf
  *newOffset\q = StartOffset + got
  Protected s$ = PeekS(*buf, got, #PB_UTF8 | #PB_ByteLength)
  If s$ = "" And got > 0
    s$ = PeekS(*buf, got, #PB_Ascii | #PB_ByteLength)
  EndIf
  FreeMemory(*buf)
  s$ = ReplaceString(s$, Chr(13) + Chr(10), Chr(10))
  s$ = ReplaceString(s$, Chr(13), Chr(10))
  ProcedureReturn s$
EndProcedure

; Rewrite staged or truncated Windows share paths back to clean project paths.
Procedure.s DbgNormalizeLogPath(Line$)
  Protected out$ = Line$
  out$ = ReplaceString(out$, "File: ac\Home\", "File: C:\Mac\Home\")
  If gDbg\winStageEntryDir <> "" And gDbg\origEntryDir <> ""
    out$ = ReplaceString(out$, gDbg\winStageEntryDir, gDbg\origEntryDir, #PB_String_NoCase)
  EndIf
  If gDbg\stageEntryDir <> "" And gDbg\origEntryDir <> ""
    out$ = ReplaceString(out$, gDbg\stageEntryDir, gDbg\origEntryDir)
  EndIf
  ProcedureReturn out$
EndProcedure

Procedure.i DbgIsMacNoiseLine(Line$)
  If FindString(Line$, "Error received in message reply handler: Connection invalid", 1) > 0 : ProcedureReturn #True : EndIf
  If FindString(Line$, "com.apple.hiservices-xpcservice", 1) > 0 : ProcedureReturn #True : EndIf
  If FindString(Line$, "+[NSXPCSharedListener endpointForReply", 1) > 0 : ProcedureReturn #True : EndIf
  If FindString(Line$, "sandbox_extension_issue_file_to_process failed", 1) > 0 : ProcedureReturn #True : EndIf
  ProcedureReturn #False
EndProcedure

; Parse raw debugger + program log text into separate Error/Warning and Debug Output blocks.
Procedure DbgSplitLogText(RawChunk$, *outDebug.String, *outErrors.String, *hitErrorExit.Integer)
  *outDebug\s = ""
  *outErrors\s = ""
  *hitErrorExit\i = #False
  If RawChunk$ = "" : ProcedureReturn : EndIf

  Protected nLines.i = CountString(RawChunk$, Chr(10)) + 1
  Protected i.i, line$, trimmed$
  For i = 1 To nLines
    line$ = StringField(RawChunk$, i, Chr(10))
    If i = nLines And line$ = "" : Continue : EndIf
    ; Strip BSD script(1) EOF marker (^D + backspaces) and control characters.
    line$ = ReplaceString(line$, Chr(8), "")
    line$ = ReplaceString(line$, Chr(4), "")
    If Left(line$, 2) = "^D"
      line$ = LTrim(Mid(line$, 3))
    EndIf
    trimmed$ = Trim(line$)
    If DbgIsMacNoiseLine(line$) : Continue : EndIf

    If Left(line$, 16) = "[Debugger Error]"
      Protected errMsg$ = DbgNormalizeLogPath(Trim(Mid(line$, 17)))
      If FindString(errMsg$, "Cannot call Debugger because STDIN is not connected", 1) > 0 Or
         FindString(errMsg$, "a terminal device! The program will be terminated.", 1) > 0
        *hitErrorExit\i = #True
        Continue
      EndIf
      If errMsg$ <> ""
        If *outErrors\s <> "" : *outErrors\s + Chr(10) : EndIf
        *outErrors\s + "[Error] " + errMsg$
      EndIf
    ElseIf Left(line$, 18) = "[Debugger Warning]"
      Protected warnMsg$ = DbgNormalizeLogPath(Trim(Mid(line$, 19)))
      If warnMsg$ <> ""
        If *outErrors\s <> "" : *outErrors\s + Chr(10) : EndIf
        *outErrors\s + "[Warning] " + warnMsg$
      EndIf
    ElseIf Left(line$, 10) = "[Debugger]"
      Protected dbgMsg$ = Mid(line$, 11)
      If Left(dbgMsg$, 2) = "  " : dbgMsg$ = Mid(dbgMsg$, 3)
      ElseIf Left(dbgMsg$, 1) = " " : dbgMsg$ = Mid(dbgMsg$, 2)
      EndIf
      If *outDebug\s <> "" : *outDebug\s + Chr(10) : EndIf
      *outDebug\s + dbgMsg$
    ElseIf trimmed$ <> ""
      If *outDebug\s <> "" : *outDebug\s + Chr(10) : EndIf
      *outDebug\s + line$
    EndIf
  Next
EndProcedure

; Poll process running state and update exit flags cleanly.
Procedure DbgPollState()
  If Not gDbg\active Or gDbg\exited : ProcedureReturn : EndIf

  If gDbg\viaParallels
    If gDbg\winExitFile <> "" And FileSize(gDbg\winExitFile) >= 0
      Protected codeText$ = TrimAll(ReadSourceWhole(gDbg\winExitFile))
      gDbg\exited = #True
      If codeText$ <> ""
        gDbg\exitCode = Val(codeText$)
        gDbg\exitCodeUnknown = #False
      Else
        gDbg\exitCode = 0
        gDbg\exitCodeUnknown = #True
      EndIf
    EndIf
    If gDbg\prog And Not ProgramRunning(gDbg\prog)
      If Not gDbg\exited
        gDbg\exited = #True
        gDbg\exitCode = ProgramExitCode(gDbg\prog)
        If gDbg\exitCode < 0 : gDbg\exitCodeUnknown = #True : EndIf
      EndIf
      CloseProgram(gDbg\prog)
      gDbg\prog = 0
    ElseIf gDbg\exited And gDbg\prog
      CloseProgram(gDbg\prog)
      gDbg\prog = 0
    EndIf
    ProcedureReturn
  EndIf

  If gDbg\prog
    If Not ProgramRunning(gDbg\prog)
      gDbg\exited = #True
      gDbg\exitCode = ProgramExitCode(gDbg\prog)
      CloseProgram(gDbg\prog)
      gDbg\prog = 0
    EndIf
  Else
    gDbg\exited = #True
  EndIf
EndProcedure

Procedure.s DbgStatusLabel()
  If Not gDbg\active : ProcedureReturn "inactive" : EndIf
  If gDbg\stoppedByUser : ProcedureReturn "stopped by pb_debug_stop" : EndIf
  If gDbg\exited
    If gDbg\terminatedOnError
      ProcedureReturn "exited on debugger error (exit " + Str(gDbg\exitCode) + ")"
    ElseIf gDbg\exitCodeUnknown
      ProcedureReturn "exited (exit code unknown)"
    EndIf
    ProcedureReturn "exited (exit " + Str(gDbg\exitCode) + ")"
  EndIf
  Protected secs.d = (ElapsedMilliseconds() - gDbg\startedMs) / 1000.0
  ProcedureReturn "running (" + StrD(secs, 1) + " s)"
EndProcedure

; Terminate active debug session (if any) and clean its temporary staging dir.
Procedure DbgStopAndCleanup(*finalDebug.String, *finalErrors.String, *finalStatus.String)
  *finalDebug\s = ""
  *finalErrors\s = ""
  *finalStatus\s = ""
  If Not gDbg\active : ProcedureReturn : EndIf

  DbgPollState()
  If Not gDbg\exited
    gDbg\stoppedByUser = #True
    If gDbg\viaParallels
      CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
        Protected winPid.i = 0
        If gDbg\winPidFile <> "" And FileSize(gDbg\winPidFile) > 0
          winPid = Val(TrimAll(ReadSourceWhole(gDbg\winPidFile)))
        EndIf
        If winPid > 0
          Protected killProc.RunResT
          RunProcessCapture(ParallelsCliPath(), "exec " + ProcQ(ParallelsVmName()) + " --current-user taskkill /PID " + Str(winPid) + " /T /F", "", 5000, @killProc)
        EndIf
        If gDbg\prog
          If ProgramRunning(gDbg\prog)
            KillProgram(gDbg\prog)
            WaitProgram(gDbg\prog, 1500)
          EndIf
          CloseProgram(gDbg\prog)
          gDbg\prog = 0
        EndIf
      CompilerEndIf
    Else
      If gDbg\prog
        CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
          If gDbg\childPidFile <> "" And FileSize(gDbg\childPidFile) > 0
            Protected childPid.i = Val(TrimAll(ReadSourceWhole(gDbg\childPidFile)))
            If childPid > 0
              If RunProgram("kill", "-TERM " + Str(childPid), "", #PB_Program_Wait | #PB_Program_Hide)
                Delay(200)
              EndIf
              RunProgram("kill", "-KILL " + Str(childPid), "", #PB_Program_Wait | #PB_Program_Hide)
            EndIf
          EndIf
        CompilerEndIf
        If gDbg\pid > 0
          KillTree(gDbg\pid)
        EndIf
        If ProgramRunning(gDbg\prog)
          KillProgram(gDbg\prog)
          WaitProgram(gDbg\prog, 1500)
        EndIf
        CloseProgram(gDbg\prog)
        gDbg\prog = 0
      EndIf
    EndIf
    gDbg\exited = #True
  EndIf

  If gDbg\logPath <> "" And FileSize(gDbg\logPath) > 0
    Protected newOfs.Quad, hitErrExit.Integer
    Protected chunk$ = DbgReadLogChunk(gDbg\logPath, gDbg\readOffset, @newOfs)
    gDbg\readOffset = newOfs\q
    DbgSplitLogText(chunk$, *finalDebug, *finalErrors, @hitErrExit)
    If hitErrExit\i : gDbg\terminatedOnError = #True : EndIf
  EndIf

  *finalStatus\s = DbgStatusLabel()

  If gDbg\stageDir <> ""
    CleanupTempDir(gDbg\stageDir)
    gDbg\stageDir = ""
  EndIf

  gDbg\active = #False
  ClearList(gDbg\compileErrors())
  ClearList(gDbg\compileWarnings())
EndProcedure

Procedure DebugSessionShutdown()
  If gDbg\active
    Protected d.String, e.String, s.String
    DbgStopAndCleanup(@d, @e, @s)
  EndIf
EndProcedure

; Helper to build the human-readable "Flags:" summary line with flag origins.
Procedure.s DbgFormatFlagsSummary(*opts.IdeOptionsT, TargetOs.i,
                                  OrigDbg$, OrigPur$, OrigThr$, OrigErr$, OrigOpt$, OrigCon$, OrigSub$,
                                  List OrigConsts$())
  Protected out$ = ""
  Protected isWin.i = Bool(TargetOs = #PB_OS_Windows)
  If *opts\debugger
    If isWin : out$ + "/DEBUGGER (" + OrigDbg$ + ")" : Else : out$ + "--debugger (" + OrigDbg$ + ")" : EndIf
  Else
    out$ + "debugger=off (" + OrigDbg$ + ")"
  EndIf
  If *opts\debugger And *opts\purifier
    If isWin : out$ + " /PURIFIER (" + OrigPur$ + ")" : Else : out$ + " --purifier (" + OrigPur$ + ")" : EndIf
  EndIf
  If *opts\thread
    If isWin : out$ + " /THREAD (" + OrigThr$ + ")" : Else : out$ + " --thread (" + OrigThr$ + ")" : EndIf
  EndIf
  If *opts\onError
    If isWin : out$ + " /LINENUMBERING (" + OrigErr$ + ")" : Else : out$ + " --linenumbering (" + OrigErr$ + ")" : EndIf
  EndIf
  If *opts\optimizer
    If isWin : out$ + " /OPTIMIZER (" + OrigOpt$ + ")" : Else : out$ + " --optimizer (" + OrigOpt$ + ")" : EndIf
  EndIf
  If *opts\console
    If isWin : out$ + " /CONSOLE (" + OrigCon$ + ")" : Else : out$ + " --console (" + OrigCon$ + ")" : EndIf
  EndIf
  If *opts\subsystem <> ""
    If isWin : out$ + " /SUBSYSTEM " + *opts\subsystem + " (" + OrigSub$ + ")" : Else : out$ + " --subsystem " + *opts\subsystem + " (" + OrigSub$ + ")" : EndIf
  EndIf
  ForEach OrigConsts$()
    If out$ <> "" : out$ + " " : EndIf
    out$ + OrigConsts$()
  Next
  ProcedureReturn out$
EndProcedure

; Format compile log + status + live Debug Output and Error Log sections.
Procedure.s DbgFormatReadOutput(Title$, DebugDelta$, ErrorsDelta$, IncludeCompileLog.i)
  Protected out$ = Title$
  out$ + Chr(10) + "Session:  " + gDbg\sessionId + " [" + gDbg\target + "]"
  out$ + Chr(10) + "Source:   " + gDbg\sourceFile
  If gDbg\launchCwd <> ""
    out$ + Chr(10) + "WorkDir:  " + gDbg\launchCwd
    If gDbg\launchCwdTag <> "" : out$ + " (" + gDbg\launchCwdTag + ")" : EndIf
  EndIf
  If gDbg\flagsSummary <> ""
    out$ + Chr(10) + "Flags:    " + gDbg\flagsSummary
  EndIf
  out$ + Chr(10) + "Status:   " + DbgStatusLabel()

  Protected errLog$ = ""
  If IncludeCompileLog
    If ListSize(gDbg\compileErrors()) > 0
      out$ + Chr(10) + Chr(10) + "--- Error Log (Compile Errors: " + Str(ListSize(gDbg\compileErrors())) + ") ---"
      ForEach gDbg\compileErrors()
        out$ + Chr(10) + "Line " + Str(gDbg\compileErrors()\line) + ": " + gDbg\compileErrors()\message
      Next
      If ListSize(gDbg\compileWarnings()) > 0
        ForEach gDbg\compileWarnings()
          out$ + Chr(10) + "[Compiler Warning] Line " + Str(gDbg\compileWarnings()\line) + ": " + gDbg\compileWarnings()\message
        Next
      EndIf
      ProcedureReturn CapText(out$, #DBG_LOG_CAP)
    EndIf
    ForEach gDbg\compileWarnings()
      If errLog$ <> "" : errLog$ + Chr(10) : EndIf
      errLog$ + "[Compiler Warning] Line " + Str(gDbg\compileWarnings()\line) + ": " + gDbg\compileWarnings()\message
    Next
  EndIf

  If ErrorsDelta$ <> ""
    If errLog$ <> "" : errLog$ + Chr(10) : EndIf
    errLog$ + ErrorsDelta$
  EndIf

  out$ + Chr(10) + Chr(10) + "--- Error & Warning Log ---"
  If TrimAll(errLog$) = ""
    out$ + Chr(10) + "(none)"
  Else
    out$ + Chr(10) + CapText(errLog$, #DBG_ERR_CAP)
  EndIf

  out$ + Chr(10) + Chr(10) + "--- Debug Output ---"
  If TrimAll(DebugDelta$) = ""
    out$ + Chr(10) + "(no new output)"
  Else
    out$ + Chr(10) + CapText(DebugDelta$, #DBG_LOG_CAP)
  EndIf

  ProcedureReturn CapText(out$, #DBG_LOG_CAP + #DBG_ERR_CAP)
EndProcedure

; Escape single quotes for PowerShell string literal '...'
Procedure.s DbgPsQuote(S$)
  ProcedureReturn "'" + ReplaceString(S$, "'", "''") + "'"
EndProcedure

; Escape single quotes for POSIX /bin/sh literal '...'
Procedure.s DbgShQuote(S$)
  ProcedureReturn "'" + ReplaceString(S$, "'", ~"'\"'\"'") + "'"
EndProcedure

; ---------------------------------------------------------------------------
; pb_debug_start
; ---------------------------------------------------------------------------
Procedure ToolDebugStart(IdValue.i, Args.i)
  ; Validate optional arguments first.
  Protected fileOut.String, projRootOut.String, projFileOut.String
  Protected targetOut.String, compilerOut.String, subOut.String, workDirOut.String
  Protected issue$ = "", issues$ = ""

  issue$ = ValidateStrArg(Args, "file", 0, #False, @fileOut)
  If issue$ <> "" : issues$ = issue$ : EndIf

  issue$ = ValidateStrArg(Args, "projectRoot", 0, #False, @projRootOut)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf

  issue$ = ValidateStrArg(Args, "projectFile", 0, #False, @projFileOut)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf

  issue$ = ValidateStrArg(Args, "target", 20, #False, @targetOut)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf

  issue$ = ValidateStrArg(Args, "compiler", 0, #False, @compilerOut)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf

  issue$ = ValidateStrArg(Args, "workingDir", 0, #False, @workDirOut)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf

  Protected useIde.i = #True
  issue$ = ValidateBoolArg(Args, "useIdeOptions", @useIde)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf

  Protected useProjectDir.i = #False
  issue$ = ValidateBoolArg(Args, "useProjectDir", @useProjectDir)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf

  Protected argDebugger.i = #False, hasArgDebugger.i = #False
  Protected argPurifier.i = #False, hasArgPurifier.i = #False
  Protected argThread.i = #False, hasArgThread.i = #False
  Protected argOptimizer.i = #False, hasArgOptimizer.i = #False
  Protected argLineNum.i = #False, hasArgLineNum.i = #False
  Protected argConsole.i = #False, hasArgConsole.i = #False
  Protected hasArgSubsystem.i = #False, argSubsystem$ = ""
  Protected startupWaitMs.i = #DBG_DEFAULT_WAIT_MS

  If Args
    If GetJSONMember(Args, "debugger") : hasArgDebugger = #True : EndIf
    If GetJSONMember(Args, "purifier") : hasArgPurifier = #True : EndIf
    If GetJSONMember(Args, "thread") : hasArgThread = #True : EndIf
    If GetJSONMember(Args, "optimizer") : hasArgOptimizer = #True : EndIf
    If GetJSONMember(Args, "lineNumbering") : hasArgLineNum = #True : EndIf
    If GetJSONMember(Args, "console") : hasArgConsole = #True : EndIf
    Protected subM.i = GetJSONMember(Args, "subsystem")
    If subM
      hasArgSubsystem = #True
      If JSONType(subM) <> #PB_JSON_String
        If issues$ <> "" : issues$ + "; " : EndIf
        issues$ + "Expected string, received " + JsonTypeName(subM) + " at subsystem"
      Else
        argSubsystem$ = Trim(GetJSONString(subM))
        If argSubsystem$ <> "" And Not IdeValidSubsystem(argSubsystem$)
          If issues$ <> "" : issues$ + "; " : EndIf
          issues$ + "Invalid subsystem name at subsystem"
        EndIf
      EndIf
    EndIf
  EndIf

  issue$ = ValidateBoolArg(Args, "debugger", @argDebugger)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf
  issue$ = ValidateBoolArg(Args, "purifier", @argPurifier)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf
  issue$ = ValidateBoolArg(Args, "thread", @argThread)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf
  issue$ = ValidateBoolArg(Args, "optimizer", @argOptimizer)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf
  issue$ = ValidateBoolArg(Args, "lineNumbering", @argLineNum)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf
  issue$ = ValidateBoolArg(Args, "console", @argConsole)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf
  issue$ = ValidateIntArg(Args, "startupWaitMs", 0, #DBG_MAX_WAIT_MS, @startupWaitMs)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf

  ; Validate optional arrays: constants and args.
  NewList argConsts$()
  NewList progArgs$()
  If Args
    Protected constM.i = GetJSONMember(Args, "constants")
    If constM
      If JSONType(constM) <> #PB_JSON_Array
        If issues$ <> "" : issues$ + "; " : EndIf
        issues$ + "Expected array, received " + JsonTypeName(constM) + " at constants"
      Else
        Protected ci.i, ce.i
        For ci = 0 To JSONArraySize(constM) - 1
          ce = GetJSONElement(constM, ci)
          If JSONType(ce) <> #PB_JSON_String
            If issues$ <> "" : issues$ + "; " : EndIf
            issues$ + "Expected string at constants." + Str(ci)
            Break
          EndIf
          Protected normC$ = IdeNormalizeConstant(GetJSONString(ce))
          If normC$ = ""
            If issues$ <> "" : issues$ + "; " : EndIf
            issues$ + "Invalid constant expression at constants." + Str(ci)
            Break
          EndIf
          AddElement(argConsts$()) : argConsts$() = normC$
        Next
      EndIf
    EndIf

    Protected argsM.i = GetJSONMember(Args, "args")
    If argsM
      If JSONType(argsM) <> #PB_JSON_Array
        If issues$ <> "" : issues$ + "; " : EndIf
        issues$ + "Expected array, received " + JsonTypeName(argsM) + " at args"
      Else
        Protected ai.i, ae.i
        For ai = 0 To JSONArraySize(argsM) - 1
          ae = GetJSONElement(argsM, ai)
          If JSONType(ae) <> #PB_JSON_String
            If issues$ <> "" : issues$ + "; " : EndIf
            issues$ + "Expected string at args." + Str(ai)
            Break
          EndIf
          AddElement(progArgs$()) : progArgs$() = GetJSONString(ae)
        Next
      EndIf
    EndIf
  EndIf

  Protected targetLc$ = LCase(Trim(targetOut\s))
  If targetLc$ <> "" And targetLc$ <> "native" And targetLc$ <> "macos" And targetLc$ <> "windows"
    If issues$ <> "" : issues$ + "; " : EndIf
    issues$ + "Expected 'macos', 'windows', or 'native' at target"
  EndIf

  If issues$ <> ""
    SendInvalidParams(IdValue, "pb_debug_start", issues$)
    ProcedureReturn
  EndIf

  ; Load IDE snapshot for defaults (active/main file, projectFile, compiler, flags).
  Protected snap.IdeSnapshotT
  IdeLoadSnapshot(@snap)

  Protected absFile$ = ""
  If fileOut\s <> ""
    absFile$ = ResolvePath(fileOut\s)
  ElseIf snap\valid And snap\mainFile <> ""
    absFile$ = snap\mainFile
  ElseIf snap\valid And snap\activeFile <> ""
    absFile$ = snap\activeFile
  EndIf

  If absFile$ = ""
    SendTextResult(IdValue, "No source file specified and no active IDE context snapshot found. Pass 'file' or save/sync a file in PureBasic IDE first.", #True)
    ProcedureReturn
  EndIf
  If FileSize(absFile$) < 0
    SendTextResult(IdValue, "File not found: " + absFile$, #True)
    ProcedureReturn
  EndIf

  Protected normAbs$ = ProjectNormalizedPath(absFile$)
  Protected snapApplies.i = #False
  If snap\valid
    If fileOut\s = ""
      snapApplies = #True
    ElseIf snap\mainFile <> "" And ProjectNormalizedPath(snap\mainFile) = normAbs$
      snapApplies = #True
    ElseIf snap\activeFile <> "" And ProjectNormalizedPath(snap\activeFile) = normAbs$
      snapApplies = #True
    ElseIf snap\projectRoot <> "" And ProjectPathWithin(normAbs$, ProjectNormalizedPath(snap\projectRoot))
      snapApplies = #True
    EndIf
  EndIf

  Protected projectFile$ = ""
  If projFileOut\s <> ""
    projectFile$ = ResolvePath(projFileOut\s)
  ElseIf snapApplies And snap\projectFile <> "" And FileSize(snap\projectFile) >= 0
    projectFile$ = snap\projectFile
  EndIf

  Protected projectRoot$ = ""
  If projRootOut\s <> ""
    projectRoot$ = ResolvePath(projRootOut\s)
  ElseIf snapApplies And snap\projectRoot <> "" And ProjectPathWithin(normAbs$, ProjectNormalizedPath(snap\projectRoot))
    projectRoot$ = snap\projectRoot
  Else
    projectRoot$ = GetPathPart(absFile$)
  EndIf

  ; Target selection: explicit -> IDE snapshot hostOs -> host OS.
  If targetLc$ = ""
    If snapApplies And (snap\hostOs = "windows" Or snap\hostOs = "macos")
      targetLc$ = snap\hostOs
    Else
      CompilerIf #PB_Compiler_OS = #PB_OS_Windows
        targetLc$ = "windows"
      CompilerElseIf #PB_Compiler_OS = #PB_OS_MacOS
        targetLc$ = "macos"
      CompilerElse
        targetLc$ = "linux"
      CompilerEndIf
    EndIf
  ElseIf targetLc$ = "native"
    CompilerIf #PB_Compiler_OS = #PB_OS_Windows
      targetLc$ = "windows"
    CompilerElseIf #PB_Compiler_OS = #PB_OS_MacOS
      targetLc$ = "macos"
    CompilerElse
      targetLc$ = "linux"
    CompilerEndIf
  EndIf

  Protected viaParallels.i = #False
  Protected targetOsConst.i = #PB_Compiler_OS
  If targetLc$ = "windows"
    targetOsConst = #PB_OS_Windows
    CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
      viaParallels = #True
    CompilerElseIf #PB_Compiler_OS <> #PB_OS_Windows
      SendTextResult(IdValue, "target 'windows' via Parallels is only available on macOS hosts.", #True)
      ProcedureReturn
    CompilerEndIf
  ElseIf targetLc$ = "macos"
    targetOsConst = #PB_OS_MacOS
    CompilerIf #PB_Compiler_OS <> #PB_OS_MacOS
      SendTextResult(IdValue, "target 'macos' requires a macOS host.", #True)
      ProcedureReturn
    CompilerEndIf
  EndIf

  ; Resolve compiler path.
  Protected compiler$ = "", winPb$ = "", winVer$ = "", winShare$ = ""
  If viaParallels
    CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
      Protected pWinPb.String, pWinVer.String, pWinShare.String, pErr.String
      If Not ParallelsEnsureReady(@pWinPb, @pWinVer, @pWinShare, @pErr)
        SendTextResult(IdValue, pErr\s, #True)
        ProcedureReturn
      EndIf
      winPb$ = pWinPb\s : winVer$ = pWinVer\s : winShare$ = pWinShare\s
      compiler$ = winPb$
      If compilerOut\s <> ""
        compiler$ = compilerOut\s
      ElseIf snapApplies And snap\hostOs = "windows" And snap\compilerPath <> ""
        compiler$ = snap\compilerPath
      EndIf
    CompilerEndIf
  Else
    CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
      Protected macCompErr.String
      Protected snapMacComp$ = ""
      If snapApplies And snap\hostOs = "macos" : snapMacComp$ = snap\compilerPath : EndIf
      compiler$ = DbgResolveMacCompiler(compilerOut\s, snapMacComp$, @macCompErr)
      If macCompErr\s <> ""
        SendTextResult(IdValue, macCompErr\s, #True)
        ProcedureReturn
      EndIf
    CompilerElse
      If compilerOut\s <> "" And FileSize(ResolvePath(compilerOut\s)) >= 0
        compiler$ = ResolvePath(compilerOut\s)
      Else
        compiler$ = ConfigCompiler()
      EndIf
    CompilerEndIf
    If compiler$ = ""
      SendTextResult(IdValue, "PureBasic compiler not found. Install PureBasic (or set PUREBASIC_HOME) and restart the server.", #True)
      ProcedureReturn
    EndIf
  EndIf

  Protected isWinNativeWorkDir.i = #False
  Protected customCwd$ = ""
  If workDirOut\s <> ""
    If viaParallels And ((Len(workDirOut\s) >= 2 And Mid(workDirOut\s, 2, 1) = ":") Or Left(workDirOut\s, 2) = "\\")
      isWinNativeWorkDir = #True
      customCwd$ = workDirOut\s
    Else
      customCwd$ = ResolvePath(workDirOut\s)
      If FileSize(customCwd$) <> -2
        SendTextResult(IdValue, "Working directory not found or is not a directory: " + customCwd$, #True)
        ProcedureReturn
      EndIf
    EndIf
  EndIf

  ; Build effective compiler options: IDE/.pbp defaults + independent argument overrides.
  Protected opts.IdeOptionsT
  IdeOptionsReset(@opts)
  Protected origDbg$ = "default", origPur$ = "default", origThr$ = "default"
  Protected origErr$ = "default", origOpt$ = "default", origCon$ = "default", origSub$ = "default"
  NewList constLabels$()

  If useIde
    Protected srcText$ = ReadSourceWhole(absFile$)
    IdeOptionsParseSource(srcText$, @opts, GetPathPart(absFile$))
    If projectFile$ <> ""
      IdeOptionsParsePbp(projectFile$, @opts)
    EndIf
    If snapApplies And snap\opts\hasOptions
      Protected snapMatch.i = Bool((snap\mainFile <> "" And ProjectNormalizedPath(snap\mainFile) = normAbs$) Or
                                   (snap\activeFile <> "" And ProjectNormalizedPath(snap\activeFile) = normAbs$) Or
                                   (projectFile$ <> "" And snap\projectFile <> "" And ProjectNormalizedPath(snap\projectFile) = ProjectNormalizedPath(projectFile$)))
      If snapMatch
        If snap\opts\thread : opts\thread = #True : EndIf
        If snap\opts\onError : opts\onError = #True : EndIf
        If snap\opts\optimizer : opts\optimizer = #True : EndIf
        If snap\opts\purifier : opts\purifier = #True : EndIf
        If snap\opts\debugger : opts\debugger = #True : EndIf
        If snap\opts\console : opts\console = #True : EndIf
        If opts\subsystem = "" And snap\opts\subsystem <> "" : opts\subsystem = snap\opts\subsystem : EndIf
        ForEach snap\opts\constants()
          IdeAddConstant(@opts, snap\opts\constants())
        Next
      EndIf
    EndIf
    If opts\debugger : origDbg$ = "IDE" : EndIf
    If opts\purifier : origPur$ = "IDE" : EndIf
    If opts\thread : origThr$ = "IDE" : EndIf
    If opts\onError : origErr$ = "IDE" : EndIf
    If opts\optimizer : origOpt$ = "IDE" : EndIf
    If opts\console : origCon$ = "IDE" : EndIf
    If opts\subsystem <> "" : origSub$ = "IDE" : EndIf
    ForEach opts\constants()
      AddElement(constLabels$())
      constLabels$() = "CONST:" + opts\constants() + " (IDE)"
    Next
  EndIf

  ; Default debugger to #True when not explicitly overridden.
  opts\debugger = #True
  If hasArgDebugger
    opts\debugger = argDebugger
    origDbg$ = "arg"
  EndIf
  If hasArgPurifier
    opts\purifier = argPurifier
    origPur$ = "arg"
  EndIf
  If hasArgThread
    opts\thread = argThread
    origThr$ = "arg"
  EndIf
  If hasArgOptimizer
    opts\optimizer = argOptimizer
    origOpt$ = "arg"
  EndIf
  If hasArgLineNum
    opts\onError = argLineNum
    origErr$ = "arg"
  EndIf
  If hasArgConsole
    opts\console = argConsole
    origCon$ = "arg"
  EndIf
  If hasArgSubsystem
    opts\subsystem = argSubsystem$
    origSub$ = "arg"
  EndIf

  ForEach argConsts$()
    IdeAddOrReplaceConstant(@opts, argConsts$())
    Protected ceq.i = FindString(argConsts$(), "=", 1)
    Protected cKey$ = LCase(Left(argConsts$(), ceq))
    Protected replacedLabel.i = #False
    ForEach constLabels$()
      If FindString(LCase(constLabels$()), "const:" + cKey$, 1) = 1
        constLabels$() = "CONST:" + argConsts$() + " (arg)"
        replacedLabel = #True
        Break
      EndIf
    Next
    If Not replacedLabel
      AddElement(constLabels$())
      constLabels$() = "CONST:" + argConsts$() + " (arg)"
    EndIf
  Next

  ; Stop any previous active session cleanly before starting a new one.
  DebugSessionShutdown()

  Protected stageBase$ = ""
  If viaParallels
    CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
      stageBase$ = ParallelsStageDir()
    CompilerEndIf
  EndIf

  Protected copy.TempCopyT
  MakeTempCopy(absFile$, projectRoot$, @copy, stageBase$)
  If copy\ok = #False
    SendTextResult(IdValue, copy\error, #True)
    ProcedureReturn
  EndIf

  ; Prepare session record.
  gDbgSeq + 1
  gDbg\active = #True
  gDbg\sessionId = "dbg-" + Str(gDbgSeq)
  gDbg\target = targetLc$
  gDbg\viaParallels = viaParallels
  gDbg\sourceFile = absFile$
  gDbg\projectFile = projectFile$
  gDbg\projectRoot = projectRoot$
  gDbg\compilerPath = compiler$
  gDbg\flagsSummary = DbgFormatFlagsSummary(@opts, targetOsConst, origDbg$, origPur$, origThr$, origErr$, origOpt$, origCon$, origSub$, constLabels$())
  gDbg\stageDir = copy\dir
  gDbg\stageEntryDir = GetPathPart(copy\file)
  gDbg\origEntryDir = GetPathPart(absFile$)
  gDbg\winStageEntryDir = ""
  gDbg\winOrigEntryDir = ""
  gDbg\logPath = PathJoin(copy\dir, "pbmcp-debug.log")
  gDbg\childPidFile = ""
  gDbg\winPidFile = ""
  gDbg\winExitFile = ""
  gDbg\readOffset = 0
  gDbg\prog = 0
  gDbg\pid = 0
  gDbg\startedMs = ElapsedMilliseconds()
  gDbg\exited = #False
  gDbg\exitCode = 0
  gDbg\exitCodeUnknown = #False
  gDbg\stoppedByUser = #False
  gDbg\terminatedOnError = #False
  ClearList(gDbg\compileErrors())
  ClearList(gDbg\compileWarnings())

  Protected base$ = GetFilePart(copy\file)
  Protected dot.i = Len(base$)
  If dot > 3 And LCase(Right(base$, 3)) = ".pb" : dot - 3 : EndIf
  Protected stem$ = Left(base$, dot)
  Protected compileCwd$ = gDbg\stageEntryDir
  Protected launchCwd$ = gDbg\stageEntryDir
  Protected launchCwdTag$ = "staged"
  If isWinNativeWorkDir
    launchCwd$ = customCwd$
    launchCwdTag$ = "custom"
  ElseIf customCwd$ <> ""
    launchCwd$ = customCwd$
    launchCwdTag$ = "custom"
  ElseIf useProjectDir
    launchCwd$ = gDbg\origEntryDir
    launchCwdTag$ = "project"
  EndIf
  gDbg\launchCwd = launchCwd$
  gDbg\launchCwdTag = launchCwdTag$
  Protected compileFlags$ = IdeOptionsBuildDebugFlags(@opts, targetOsConst, opts\debugger, opts\purifier)
  Protected compileRes.RunResT

  If viaParallels
    CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
      Protected exeWinHost$ = PathJoin(compileCwd$, stem$ + ".exe")
      gDbg\exePath = exeWinHost$
      gDbg\winStageEntryDir = ParallelsMacToWinPath(compileCwd$, winShare$)
      gDbg\winOrigEntryDir = ParallelsMacToWinPath(gDbg\origEntryDir, winShare$)
      Protected winSrc$ = ParallelsMacToWinPath(copy\file, winShare$)
      Protected winExe$ = ParallelsMacToWinPath(exeWinHost$, winShare$)
      Protected winCwd$ = ""
      If isWinNativeWorkDir
        winCwd$ = launchCwd$
      Else
        winCwd$ = ParallelsMacToWinPath(launchCwd$, winShare$)
      EndIf
      Protected winLog$ = ParallelsMacToWinPath(gDbg\logPath, winShare$)
      Protected errLogHost$ = PathJoin(copy\dir, "pbmcp-debug-err.log")
      Protected winErrLog$ = ParallelsMacToWinPath(errLogHost$, winShare$)
      Protected stdinHost$ = PathJoin(copy\dir, "pbmcp-stdin.txt")
      Protected winStdin$ = ParallelsMacToWinPath(stdinHost$, winShare$)
      Protected pidHost$ = PathJoin(copy\dir, "pbmcp-pid.txt")
      Protected exitHost$ = PathJoin(copy\dir, "pbmcp-exit.txt")
      gDbg\winPidFile = pidHost$
      gDbg\winExitFile = exitHost$
      Protected winPidP$ = ParallelsMacToWinPath(pidHost$, winShare$)
      Protected winExitP$ = ParallelsMacToWinPath(exitHost$, winShare$)
      Protected ps1Host$ = PathJoin(copy\dir, "pbmcp-launch.ps1")
      Protected winPs1$ = ParallelsMacToWinPath(ps1Host$, winShare$)

      If winCwd$ = ""
        Protected dummyCwdD.String, dummyCwdE.String, dummyCwdS.String
        DbgStopAndCleanup(@dummyCwdD, @dummyCwdE, @dummyCwdS)
        SendTextResult(IdValue, "Working directory is outside Parallels shared folder (" + ParallelsMacShareRoot() + "): " + launchCwd$, #True)
        ProcedureReturn
      EndIf

      If winSrc$ = "" Or winExe$ = "" Or winLog$ = ""
        Protected dummyD.String, dummyE.String, dummyS.String
        DbgStopAndCleanup(@dummyD, @dummyE, @dummyS)
        SendTextResult(IdValue, "Staged file is outside Parallels shared folder (" + ParallelsMacShareRoot() + ")", #True)
        ProcedureReturn
      EndIf

      Protected pCmd$ = "exec " + ProcQ(ParallelsVmName()) + " --current-user " + ProcQ(compiler$)
      If compileFlags$ <> "" : pCmd$ + " " + compileFlags$ : EndIf
      pCmd$ + " /EXE " + ProcQ(winExe$) + " " + ProcQ(winSrc$)
      RunProcessCapture(ParallelsCliPath(), pCmd$, "", #COMPILE_TIMEOUT_MS + 15000, @compileRes)
      gDbg\compileDurationMs = compileRes\durationMs
      ParseDiagnostics(compileRes\stdout, gDbg\compileErrors(), gDbg\compileWarnings())

      If compileRes\spawnFailed Or compileRes\exitCode <> 0 Or ListSize(gDbg\compileErrors()) > 0 Or FileSize(exeWinHost$) < 0
        If ListSize(gDbg\compileErrors()) = 0
          AddElement(gDbg\compileErrors())
          gDbg\compileErrors()\line = 0
          gDbg\compileErrors()\message = TrimAll(compileRes\stdout + " " + compileRes\stderr)
          If gDbg\compileErrors()\message = "" : gDbg\compileErrors()\message = "Windows compilation failed" : EndIf
        EndIf
        gDbg\exited = #True
        gDbg\exitCode = 1
        Protected failOut$ = DbgFormatReadOutput("DEBUG START FAILED (" + Str(gDbg\compileDurationMs) + " ms)", "", "", #True)
        DebugSessionShutdown()
        SendTextResult(IdValue, failOut$, #True)
        ProcedureReturn
      EndIf

      ; Write empty stdin file and PowerShell launcher script to capture live stdout, PID, and ExitCode.
      Protected fIn.i = CreateFile(#PB_Any, stdinHost$)
      If fIn : CloseFile(fIn) : EndIf
      Protected ps$ = "$ErrorActionPreference = 'Continue'" + Chr(10)
      ps$ + "$p = Start-Process -FilePath " + DbgPsQuote(winExe$)
      If ListSize(progArgs$()) > 0
        ps$ + " -ArgumentList @("
        Protected pFirst.i = #True
        ForEach progArgs$()
          If Not pFirst : ps$ + ", " : EndIf
          ps$ + DbgPsQuote(progArgs$())
          pFirst = #False
        Next
        ps$ + ")"
      EndIf
      ps$ + " -WorkingDirectory " + DbgPsQuote(winCwd$) + " -NoNewWindow -PassThru" +
            " -RedirectStandardOutput " + DbgPsQuote(winLog$) +
            " -RedirectStandardError " + DbgPsQuote(winErrLog$) +
            " -RedirectStandardInput " + DbgPsQuote(winStdin$) + Chr(10)
      ps$ + "$h = $p.Handle" + Chr(10)
      ps$ + "Set-Content -Path " + DbgPsQuote(winPidP$) + " -Value $p.Id -NoNewline" + Chr(10)
      ps$ + "$p.WaitForExit()" + Chr(10)
      ps$ + "if (Test-Path " + DbgPsQuote(winErrLog$) + ") {" + Chr(10)
      ps$ + "  $et = Get-Content " + DbgPsQuote(winErrLog$) + " -Raw -ErrorAction SilentlyContinue" + Chr(10)
      ps$ + "  if ($et) { Add-Content -Path " + DbgPsQuote(winLog$) + " -Value $et -NoNewline }" + Chr(10)
      ps$ + "}" + Chr(10)
      ps$ + "Set-Content -Path " + DbgPsQuote(winExitP$) + " -Value $p.ExitCode -NoNewline" + Chr(10)

      Protected fPs.i = CreateFile(#PB_Any, ps1Host$)
      If fPs = 0
        DebugSessionShutdown()
        SendTextResult(IdValue, "Cannot write Parallels launcher script: " + ps1Host$, #True)
        ProcedureReturn
      EndIf
      WriteString(fPs, ps$, #PB_UTF8)
      CloseFile(fPs)

      Protected launchArgs$ = "exec " + ProcQ(ParallelsVmName()) + " --current-user powershell -NoProfile -ExecutionPolicy Bypass -File " + ProcQ(winPs1$)
      gDbg\prog = RunProgram(ParallelsCliPath(), launchArgs$, "", #PB_Program_Open)
    CompilerEndIf
  Else
    ; Native compile + launch (macOS, Linux, Windows).
    Protected outTarget$ = "", launchBin$ = ""
    CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
      If opts\console
        outTarget$ = PathJoin(compileCwd$, stem$)
        launchBin$ = outTarget$
      Else
        outTarget$ = PathJoin(compileCwd$, stem$ + ".app")
        launchBin$ = PathJoin(outTarget$, "Contents/MacOS/" + stem$)
      EndIf
    CompilerElse
      outTarget$ = PathJoin(compileCwd$, stem$ + #ExeSuffix$)
      launchBin$ = outTarget$
    CompilerEndIf
    gDbg\exePath = outTarget$

    Protected savedHome$ = GetEnvironmentVariable("PUREBASIC_HOME")
    CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
      Protected customHome$ = DbgMacHomeForCompiler(compiler$)
      If customHome$ <> "" : SetEnvironmentVariable("PUREBASIC_HOME", customHome$) : EndIf
    CompilerEndIf

    Protected cParams$ = compileFlags$
    CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
      ; Match PureBasic IDE's -ibp flag so macOS GUI .app bundles keep
      ; GetCurrentDirectory() in the project folder instead of .app/Contents/.
      If Not opts\console
        If cParams$ <> "" : cParams$ + " " : EndIf
        cParams$ + "--ignorebundlepath"
      EndIf
    CompilerEndIf
    If cParams$ <> "" : cParams$ + " " : EndIf
    cParams$ + #SW_EXE$ + " " + ProcQ(outTarget$) + " " + ProcQ(copy\file)
    RunProcessCapture(compiler$, cParams$, compileCwd$, #COMPILE_TIMEOUT_MS, @compileRes)

    CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
      If customHome$ <> ""
        SetEnvironmentVariable("PUREBASIC_HOME", savedHome$)
      EndIf
    CompilerEndIf

    gDbg\compileDurationMs = compileRes\durationMs
    ParseDiagnostics(compileRes\stdout, gDbg\compileErrors(), gDbg\compileWarnings())

    If compileRes\spawnFailed Or compileRes\exitCode <> 0 Or ListSize(gDbg\compileErrors()) > 0 Or FileSize(launchBin$) < 0
      If ListSize(gDbg\compileErrors()) = 0
        AddElement(gDbg\compileErrors())
        gDbg\compileErrors()\line = 0
        gDbg\compileErrors()\message = TrimAll(compileRes\stdout + " " + compileRes\stderr)
        If gDbg\compileErrors()\message = "" : gDbg\compileErrors()\message = "Compilation failed" : EndIf
      EndIf
      gDbg\exited = #True
      gDbg\exitCode = 1
      Protected natFail$ = DbgFormatReadOutput("DEBUG START FAILED (" + Str(gDbg\compileDurationMs) + " ms)", "", "", #True)
      DebugSessionShutdown()
      SendTextResult(IdValue, natFail$, #True)
      ProcedureReturn
    EndIf

    CompilerIf #PB_Compiler_OS = #PB_OS_Windows
      Protected wLaunch$ = "/c " + Chr(34) + ProcQ(launchBin$)
      Protected joinedW$ = JoinArgs(progArgs$())
      If joinedW$ <> "" : wLaunch$ + " " + joinedW$ : EndIf
      wLaunch$ + " <nul >>" + ProcQ(gDbg\logPath) + " 2>&1" + Chr(34)
      gDbg\prog = RunProgram("cmd.exe", wLaunch$, launchCwd$, #PB_Program_Open | #PB_Program_Hide)
    CompilerElse
      Protected shPath$ = PathJoin(copy\dir, "pbmcp-launch.sh")
      CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
        ; Launch via /usr/bin/script -qF so macOS libc line-buffers debugger stdout immediately,
        ; while silencing script's own stdio to /dev/null so nothing leaks into MCP JSON-RPC stdout.
        gDbg\childPidFile = PathJoin(copy\dir, "pbmcp-child.pid")
        Protected shBody$ = "echo $$ > " + DbgShQuote(gDbg\childPidFile) + Chr(10)
        shBody$ + "cd " + DbgShQuote(launchCwd$) + " || exit 127" + Chr(10)
        shBody$ + "exec " + DbgShQuote(launchBin$)
        ForEach progArgs$()
          shBody$ + " " + DbgShQuote(progArgs$())
        Next
        shBody$ + " </dev/null" + Chr(10)
        Protected fSh.i = CreateFile(#PB_Any, shPath$)
        If fSh
          WriteString(fSh, shBody$, #PB_UTF8)
          CloseFile(fSh)
        EndIf
        Protected outerShPath$ = PathJoin(copy\dir, "pbmcp-outer.sh")
        Protected outerBody$ = "exec /usr/bin/script -qF " + DbgShQuote(gDbg\logPath) + " /bin/sh " + DbgShQuote(shPath$) + " </dev/null >/dev/null 2>&1" + Chr(10)
        Protected fOuter.i = CreateFile(#PB_Any, outerShPath$)
        If fOuter
          WriteString(fOuter, outerBody$, #PB_UTF8)
          CloseFile(fOuter)
        EndIf
        Protected pgParams$ = "_pgexec " + ProcQ(launchCwd$) + " /bin/sh " + ProcQ(outerShPath$)
        gDbg\prog = RunProgram(ProgramFilename(), pgParams$, launchCwd$, #PB_Program_Open)
        If gDbg\prog = 0
          gDbg\prog = RunProgram("/bin/sh", ProcQ(outerShPath$), launchCwd$, #PB_Program_Open)
        EndIf
      CompilerElse
        Protected shBody$ = "cd " + DbgShQuote(launchCwd$) + " || exit 127" + Chr(10)
        shBody$ + "exec " + DbgShQuote(launchBin$)
        ForEach progArgs$()
          shBody$ + " " + DbgShQuote(progArgs$())
        Next
        shBody$ + " </dev/null >>" + DbgShQuote(gDbg\logPath) + " 2>&1" + Chr(10)
        Protected fSh.i = CreateFile(#PB_Any, shPath$)
        If fSh
          WriteString(fSh, shBody$, #PB_UTF8)
          CloseFile(fSh)
        EndIf
        gDbg\prog = RunProgram("/bin/sh", ProcQ(shPath$), launchCwd$, #PB_Program_Open)
      CompilerEndIf
    CompilerEndIf
  EndIf

  If gDbg\prog = 0
    DebugSessionShutdown()
    SendTextResult(IdValue, "Failed to launch compiled debug executable: " + gDbg\exePath, #True)
    ProcedureReturn
  EndIf
  gDbg\pid = ProgramID(gDbg\prog)
  gDbg\startedMs = ElapsedMilliseconds()

  ; Wait up to startupWaitMs so immediate Debug output or instant crash is captured.
  Protected w0.i = ElapsedMilliseconds()
  While ElapsedMilliseconds() - w0 < startupWaitMs
    DbgPollState()
    If gDbg\exited : Break : EndIf
    Delay(25)
  Wend
  DbgPollState()

  Protected newOfs.Quad, hitErrExit.Integer, dbgTxt.String, errTxt.String
  Protected rawChunk$ = DbgReadLogChunk(gDbg\logPath, gDbg\readOffset, @newOfs)
  gDbg\readOffset = newOfs\q
  DbgSplitLogText(rawChunk$, @dbgTxt, @errTxt, @hitErrExit)
  If hitErrExit\i : gDbg\terminatedOnError = #True : EndIf

  Protected startReport$ = DbgFormatReadOutput("DEBUG STARTED (compiled in " + Str(gDbg\compileDurationMs) + " ms)", dbgTxt\s, errTxt\s, #True)
  SendTextResult(IdValue, startReport$, #False)
EndProcedure

; ---------------------------------------------------------------------------
; pb_debug_read
; ---------------------------------------------------------------------------
Procedure ToolDebugRead(IdValue.i, Args.i)
  Protected sinceLast.i = #True, waitMs.i = 0
  Protected issues$ = "", issue$ = ""
  issue$ = ValidateBoolArg(Args, "sinceLastRead", @sinceLast)
  If issue$ <> "" : issues$ = issue$ : EndIf
  issue$ = ValidateIntArg(Args, "waitMs", 0, #DBG_MAX_WAIT_MS, @waitMs)
  If issue$ <> "" : If issues$ <> "" : issues$ + "; " : EndIf : issues$ + issue$ : EndIf
  If issues$ <> ""
    SendInvalidParams(IdValue, "pb_debug_read", issues$)
    ProcedureReturn
  EndIf

  If Not gDbg\active
    SendTextResult(IdValue, "No active debug session. Start one with pb_debug_start.", #True)
    ProcedureReturn
  EndIf

  If waitMs > 0 And Not gDbg\exited And FileSize(gDbg\logPath) <= gDbg\readOffset
    Protected prevSz.q = gDbg\readOffset
    Protected w0.i = ElapsedMilliseconds()
    While ElapsedMilliseconds() - w0 < waitMs
      DbgPollState()
      If gDbg\exited : Break : EndIf
      If FileSize(gDbg\logPath) > prevSz : Delay(50) : Break : EndIf
      Delay(25)
    Wend
  EndIf
  DbgPollState()

  Protected startOfs.q = gDbg\readOffset
  If Not sinceLast : startOfs = 0 : EndIf

  Protected newOfs.Quad, hitErrExit.Integer, dbgTxt.String, errTxt.String
  Protected rawChunk$ = DbgReadLogChunk(gDbg\logPath, startOfs, @newOfs)
  If newOfs\q > gDbg\readOffset : gDbg\readOffset = newOfs\q : EndIf
  DbgSplitLogText(rawChunk$, @dbgTxt, @errTxt, @hitErrExit)
  If hitErrExit\i : gDbg\terminatedOnError = #True : EndIf

  Protected msg$ = DbgFormatReadOutput("DEBUG LOG SNAPSHOT", dbgTxt\s, errTxt\s, Bool(Not sinceLast))
  SendTextResult(IdValue, msg$, #False)
EndProcedure

; ---------------------------------------------------------------------------
; pb_debug_stop
; ---------------------------------------------------------------------------
Procedure ToolDebugStop(IdValue.i, Args.i)
  If Not gDbg\active
    SendTextResult(IdValue, "No active debug session running.", #False)
    ProcedureReturn
  EndIf

  Protected sessId$ = gDbg\sessionId
  Protected src$ = gDbg\sourceFile
  Protected tgt$ = gDbg\target
  Protected flags$ = gDbg\flagsSummary
  Protected finalDebug.String, finalErrors.String, finalStatus.String
  DbgStopAndCleanup(@finalDebug, @finalErrors, @finalStatus)

  Protected out$ = "DEBUG STOPPED"
  out$ + Chr(10) + "Session:  " + sessId$ + " [" + tgt$ + "]"
  out$ + Chr(10) + "Source:   " + src$
  If flags$ <> "" : out$ + Chr(10) + "Flags:    " + flags$ : EndIf
  out$ + Chr(10) + "Status:   " + finalStatus\s
  If TrimAll(finalErrors\s) <> ""
    out$ + Chr(10) + Chr(10) + "--- Error & Warning Log ---" + Chr(10) + CapText(finalErrors\s, #DBG_ERR_CAP)
  EndIf
  If TrimAll(finalDebug\s) <> ""
    out$ + Chr(10) + Chr(10) + "--- Debug Output ---" + Chr(10) + CapText(finalDebug\s, #DBG_LOG_CAP)
  EndIf
  SendTextResult(IdValue, out$, #False)
EndProcedure
