; ---------------------------------------------------------------------------
; ide_context.pb - PureBasic IDE hook (`pbmcp sync`) and `pb_ide_context` tool.
;
; Captures active file, main project file (.pb/.pbp), project root, open tabs,
; cursor position, selected code, and IDE compiler settings into an atomic
; JSON snapshot (`ide-context.json`) so coding agents can read IDE state
; without manual copy-paste.
;
; Source-encoding rule: UTF-8 WITH BOM (see console.pb header).
; ---------------------------------------------------------------------------
EnableExplicit

#IDE_CTX_MAX_SELECTION = 16384
#IDE_CTX_OUTPUT_CAP    = 16000
#IDE_CTX_DEFAULT_LINES = 25

Procedure.s IdeContextPath()
  Protected env$ = GetEnvironmentVariable("PUREBASIC_MCP_IDE_CONTEXT")
  If env$ <> "" : ProcedureReturn ResolvePath(env$) : EndIf
  ProcedureReturn PathJoin(ConfigCacheDir(), "ide-context.json")
EndProcedure

Procedure IdeEnsureParentDir(FilePath$)
  Protected parent$ = GetPathPart(FilePath$)
  If parent$ = "" : ProcedureReturn : EndIf
  While Len(parent$) > 1 And Right(parent$, 1) = #PathSep$
    CompilerIf #PB_Compiler_OS = #PB_OS_Windows
      If Len(parent$) = 3 And Mid(parent$, 2, 1) = ":" : Break : EndIf
    CompilerEndIf
    parent$ = Left(parent$, Len(parent$) - 1)
  Wend
  Protected skip.i = 1
  CompilerIf #PB_Compiler_OS = #PB_OS_Windows
    skip = 3
  CompilerEndIf
  Protected i.i, part$
  For i = skip + 1 To Len(parent$)
    If Mid(parent$, i, 1) = #PathSep$
      part$ = Left(parent$, i - 1)
      If FileSize(part$) = -1 : CreateDirectory(part$) : EndIf
    EndIf
  Next
  If FileSize(parent$) = -1 : CreateDirectory(parent$) : EndIf
EndProcedure

Procedure.s IdeHostOsName()
  CompilerSelect #PB_Compiler_OS
    CompilerCase #PB_OS_Windows : ProcedureReturn "windows"
    CompilerCase #PB_OS_MacOS   : ProcedureReturn "macos"
    CompilerCase #PB_OS_Linux   : ProcedureReturn "linux"
    CompilerDefault             : ProcedureReturn "unknown"
  CompilerEndSelect
EndProcedure

; Translate Windows Parallels shared paths (e.g. \\Mac\Home\... or C:\Mac\Home\...) to local macOS paths.
Procedure.s IdeTranslatePathForHost(Path$, SnapshotOs$)
  If Path$ = "" : ProcedureReturn "" : EndIf
  CompilerIf #PB_Compiler_OS = #PB_OS_MacOS
    Protected NewList winShares$()
    Protected envShare$ = GetEnvironmentVariable("PBMCP_PARALLELS_WIN_SHARE")
    If envShare$ <> ""
      AddElement(winShares$()) : winShares$() = envShare$
    Else
      AddElement(winShares$()) : winShares$() = "\\Mac\Home"
      AddElement(winShares$()) : winShares$() = "C:\Mac\Home"
    EndIf

    Protected normIn$ = ReplaceString(Path$, "/", "\")
    Protected lcIn$ = LCase(normIn$)
    Protected macShare$ = GetEnvironmentVariable("PBMCP_PARALLELS_MAC_SHARE")
    If macShare$ = "" : macShare$ = GetHomeDirectory() : EndIf
    While Len(macShare$) > 1 And Right(macShare$, 1) = "/"
      macShare$ = Left(macShare$, Len(macShare$) - 1)
    Wend

    ForEach winShares$()
      Protected normShare$ = ReplaceString(winShares$(), "/", "\")
      While Len(normShare$) > 1 And Right(normShare$, 1) = "\"
        If Len(normShare$) = 3 And Mid(normShare$, 2, 1) = ":" : Break : EndIf
        normShare$ = Left(normShare$, Len(normShare$) - 1)
      Wend
      Protected lcShare$ = LCase(normShare$)
      If lcIn$ = lcShare$ Or Left(lcIn$, Len(lcShare$) + 1) = lcShare$ + "\"
        Protected rest$ = ReplaceString(Mid(normIn$, Len(normShare$) + 1), "\", "/")
        If rest$ = "" : ProcedureReturn macShare$ : EndIf
        If Left(rest$, 1) <> "/" : rest$ = "/" + rest$ : EndIf
        ProcedureReturn macShare$ + rest$
      EndIf
    Next
  CompilerEndIf
  ProcedureReturn Path$
EndProcedure

Procedure IdeParseCursor(Text$, *line.Integer, *col.Integer)
  *line\i = 0 : *col\i = 0
  Protected s$ = LCase(Trim(Text$))
  If s$ = "" : ProcedureReturn : EndIf
  Protected sep.i = FindString(s$, "x", 1)
  If sep <= 1 : ProcedureReturn : EndIf
  Protected l.i = Val(Left(s$, sep - 1))
  Protected c.i = Val(Mid(s$, sep + 1))
  If l > 0
    *line\i = l
    If c > 0 : *col\i = c : Else : *col\i = 1 : EndIf
  EndIf
EndProcedure

Procedure IdeParseSelection(Text$, *sl.Integer, *sc.Integer, *el.Integer, *ec.Integer)
  *sl\i = 0 : *sc\i = 0 : *el\i = 0 : *ec\i = 0
  Protected s$ = LCase(Trim(Text$))
  If s$ = "" Or CountString(s$, "x") <> 3 : ProcedureReturn : EndIf
  Protected sl.i = Val(StringField(s$, 1, "x"))
  Protected sc.i = Val(StringField(s$, 2, "x"))
  Protected el.i = Val(StringField(s$, 3, "x"))
  Protected ec.i = Val(StringField(s$, 4, "x"))
  If sl <= 0 Or el <= 0 : ProcedureReturn : EndIf
  If sc <= 0 : sc = 1 : EndIf
  If ec <= 0 : ec = 1 : EndIf
  If sl = el And sc = ec : ProcedureReturn : EndIf
  *sl\i = sl : *sc\i = sc : *el\i = el : *ec\i = ec
EndProcedure

; Extract 1-based LINESTARTxCOLSTARTxLINEENDxCOLEND range from source text.
Procedure.s IdeExtractSelection(SourceText$, StartLine.i, StartCol.i, EndLine.i, EndCol.i)
  If SourceText$ = "" Or StartLine <= 0 Or EndLine <= 0 : ProcedureReturn "" : EndIf
  If StartLine = EndLine And StartCol = EndCol : ProcedureReturn "" : EndIf
  If StartLine > EndLine Or (StartLine = EndLine And StartCol > EndCol)
    Swap StartLine, EndLine
    Swap StartCol, EndCol
  EndIf
  Protected norm$ = ReplaceString(SourceText$, Chr(13) + Chr(10), Chr(10))
  norm$ = ReplaceString(norm$, Chr(13), Chr(10))
  Protected total.i = CountString(norm$, Chr(10)) + 1
  If StartLine > total : ProcedureReturn "" : EndIf
  If EndLine > total : EndLine = total : EndIf

  Protected out$ = "", i.i, line$
  For i = StartLine To EndLine
    line$ = StringField(norm$, i, Chr(10))
    If i = StartLine And i = EndLine
      If StartCol <= Len(line$)
        Protected takeLen.i = EndCol - StartCol
        If takeLen > 0
          out$ = Mid(line$, StartCol, takeLen)
        EndIf
      EndIf
    ElseIf i = StartLine
      If StartCol <= Len(line$)
        out$ = Mid(line$, StartCol)
      EndIf
    ElseIf i = EndLine
      out$ + Chr(10)
      If EndCol > 1
        out$ + Left(line$, EndCol - 1)
      EndIf
    Else
      out$ + Chr(10) + line$
    EndIf
    If Len(out$) > #IDE_CTX_MAX_SELECTION
      out$ = Left(out$, #IDE_CTX_MAX_SELECTION)
      Break
    EndIf
  Next
  ProcedureReturn out$
EndProcedure

; If a directory contains exactly one .pbp file, return its full path.
Procedure.s IdeFindSinglePbpInDir(Dir$)
  If Dir$ = "" Or FileSize(Dir$) <> -2 : ProcedureReturn "" : EndIf
  Protected h.i = ExamineDirectory(#PB_Any, Dir$, "*.pbp")
  If h = 0 : ProcedureReturn "" : EndIf
  Protected found$ = "", count.i = 0
  While NextDirectoryEntry(h)
    If DirectoryEntryType(h) = #PB_DirectoryEntry_File
      count + 1
      If count = 1
        found$ = PathJoin(Dir$, DirectoryEntryName(h))
      Else
        found$ = ""
        Break
      EndIf
    EndIf
  Wend
  FinishDirectory(h)
  ProcedureReturn found$
EndProcedure

; ---------------------------------------------------------------------------
; `pbmcp sync` - fast, silent IDE hook mode
; ---------------------------------------------------------------------------
Procedure RunSyncMode()
  Protected event$ = "manual"
  Protected fileArg$ = "", tempFile$ = "", compileFile$ = ""
  Protected cursorArg$ = "", selectionArg$ = "", wordArg$ = ""
  Protected projectArg$ = "", compilerArg$ = ""

  Protected count.i = CountProgramParameters()
  Protected i.i = 1
  While i < count
    Select ProgramParameter(i)
      Case "--event"       : If i + 1 < count : i + 1 : event$ = ProgramParameter(i) : EndIf
      Case "--file"        : If i + 1 < count : i + 1 : fileArg$ = ProgramParameter(i) : EndIf
      Case "--tempfile"    : If i + 1 < count : i + 1 : tempFile$ = ProgramParameter(i) : EndIf
      Case "--compilefile" : If i + 1 < count : i + 1 : compileFile$ = ProgramParameter(i) : EndIf
      Case "--cursor"      : If i + 1 < count : i + 1 : cursorArg$ = ProgramParameter(i) : EndIf
      Case "--selection"   : If i + 1 < count : i + 1 : selectionArg$ = ProgramParameter(i) : EndIf
      Case "--word"        : If i + 1 < count : i + 1 : wordArg$ = ProgramParameter(i) : EndIf
      Case "--project"     : If i + 1 < count : i + 1 : projectArg$ = ProgramParameter(i) : EndIf
      Case "--compiler"    : If i + 1 < count : i + 1 : compilerArg$ = ProgramParameter(i) : EndIf
    EndSelect
    i + 1
  Wend

  Protected envIde$       = GetEnvironmentVariable("PB_TOOL_IDE")
  Protected envCompiler$  = GetEnvironmentVariable("PB_TOOL_Compiler")
  Protected envProject$   = GetEnvironmentVariable("PB_TOOL_Project")
  Protected envFileList$  = GetEnvironmentVariable("PB_TOOL_FileList")
  Protected envCursor$    = GetEnvironmentVariable("PB_TOOL_Cursor")
  Protected envSelection$ = GetEnvironmentVariable("PB_TOOL_Selection")
  Protected envWord$      = GetEnvironmentVariable("PB_TOOL_Word")

  If cursorArg$ = "" : cursorArg$ = envCursor$ : EndIf
  If selectionArg$ = "" : selectionArg$ = envSelection$ : EndIf
  If wordArg$ = "" : wordArg$ = envWord$ : EndIf
  If compilerArg$ = "" : compilerArg$ = envCompiler$ : EndIf

  Protected activeFile$ = ""
  If fileArg$ <> "" : activeFile$ = ResolvePath(fileArg$) : EndIf
  If activeFile$ = "" And compileFile$ <> "" : activeFile$ = ResolvePath(compileFile$) : EndIf
  If activeFile$ = "" And tempFile$ <> "" : activeFile$ = ResolvePath(tempFile$) : EndIf

  ; Resolve projectFile (.pbp) and explicit project directory.
  Protected projectFile$ = ""
  Protected projectDir$ = ""
  If envProject$ <> ""
    Protected resolvedEnvProj$ = ResolvePath(envProject$)
    If FileSize(resolvedEnvProj$) >= 0 And LCase(Right(resolvedEnvProj$, 4)) = ".pbp"
      projectFile$ = resolvedEnvProj$
    ElseIf FileSize(resolvedEnvProj$) = -2
      projectDir$ = resolvedEnvProj$
    EndIf
  EndIf
  If projectArg$ <> ""
    Protected resolvedArgProj$ = ResolvePath(projectArg$)
    If FileSize(resolvedArgProj$) >= 0 And LCase(Right(resolvedArgProj$, 4)) = ".pbp"
      projectFile$ = resolvedArgProj$
    ElseIf FileSize(resolvedArgProj$) = -2
      If projectDir$ = "" : projectDir$ = resolvedArgProj$ : EndIf
      If projectFile$ = "" : projectFile$ = IdeFindSinglePbpInDir(resolvedArgProj$) : EndIf
    EndIf
  EndIf

  ; Read source text (preferring %TEMPFILE or %COMPILEFILE for unsaved edits).
  Protected readPath$ = ""
  If tempFile$ <> "" And FileSize(ResolvePath(tempFile$)) >= 0
    readPath$ = ResolvePath(tempFile$)
  ElseIf compileFile$ <> "" And FileSize(ResolvePath(compileFile$)) >= 0
    readPath$ = ResolvePath(compileFile$)
  ElseIf activeFile$ <> "" And FileSize(activeFile$) >= 0
    readPath$ = activeFile$
  EndIf
  Protected srcText$ = ""
  If readPath$ <> "" And FileSize(readPath$) <= 512 * 1024
    srcText$ = ReadSourceWhole(readPath$)
  EndIf

  Protected ideOpts.IdeOptionsT
  IdeOptionsReset(@ideOpts)
  If srcText$ <> ""
    Protected baseDir$ = ""
    If activeFile$ <> "" : baseDir$ = GetPathPart(activeFile$) : EndIf
    IdeOptionsParseSource(srcText$, @ideOpts, baseDir$)
  EndIf
  If projectFile$ <> ""
    IdeOptionsParsePbp(projectFile$, @ideOpts)
  EndIf

  ; Overlay PB_TOOL_* flags provided directly by the PureBasic IDE.
  If GetEnvironmentVariable("PB_TOOL_Thread") = "1" : ideOpts\thread = #True : EndIf
  If GetEnvironmentVariable("PB_TOOL_Debugger") = "1" : ideOpts\debugger = #True : EndIf
  If GetEnvironmentVariable("PB_TOOL_Purifier") = "1" : ideOpts\purifier = #True : EndIf
  If GetEnvironmentVariable("PB_TOOL_OnError") = "1" : ideOpts\onError = #True : EndIf
  If GetEnvironmentVariable("PB_TOOL_XPSkin") = "1" : ideOpts\xpSkin = #True : EndIf
  Protected envSub$ = GetEnvironmentVariable("PB_TOOL_SubSystem")
  If envSub$ <> "" And IdeValidSubsystem(envSub$) : ideOpts\subsystem = envSub$ : EndIf

  Protected mainFile$ = ideOpts\mainFile
  If mainFile$ = "" : mainFile$ = activeFile$ : EndIf

  Protected projectRoot$ = projectDir$
  If projectRoot$ = "" And projectFile$ <> "" : projectRoot$ = GetPathPart(projectFile$) : EndIf
  If projectRoot$ = "" And mainFile$ <> "" : projectRoot$ = GetPathPart(mainFile$) : EndIf
  If Len(projectRoot$) > 1 And Right(projectRoot$, 1) = #PathSep$
    CompilerIf #PB_Compiler_OS = #PB_OS_Windows
      If Not (Len(projectRoot$) = 3 And Mid(projectRoot$, 2, 1) = ":")
        projectRoot$ = Left(projectRoot$, Len(projectRoot$) - 1)
      EndIf
    CompilerElse
      projectRoot$ = Left(projectRoot$, Len(projectRoot$) - 1)
    CompilerEndIf
  EndIf

  Protected curLine.i, curCol.i
  IdeParseCursor(cursorArg$, @curLine, @curCol)
  Protected selSL.i, selSC.i, selEL.i, selEC.i
  IdeParseSelection(selectionArg$, @selSL, @selSC, @selEL, @selEC)
  Protected selText$ = IdeExtractSelection(srcText$, selSL, selSC, selEL, selEC)

  Protected json.i = CreateJSON(#PB_Any)
  If json = 0 : ProcedureReturn : EndIf
  Protected root.i = JSONValue(json)
  SetJSONObject(root)
  SetJSONInteger(AddJSONMember(root, "version"), 1)
  SetJSONString(AddJSONMember(root, "timestamp"), FormatDate("%yyyy-%mm-%ddT%hh:%ii:%ss", Date()))
  SetJSONQuad(AddJSONMember(root, "epoch"), Date())
  SetJSONString(AddJSONMember(root, "event"), event$)
  SetJSONString(AddJSONMember(root, "hostOs"), IdeHostOsName())
  SetJSONString(AddJSONMember(root, "activeFile"), activeFile$)
  SetJSONString(AddJSONMember(root, "mainFile"), mainFile$)
  SetJSONString(AddJSONMember(root, "projectFile"), projectFile$)
  SetJSONString(AddJSONMember(root, "projectRoot"), projectRoot$)
  SetJSONString(AddJSONMember(root, "compilerPath"), compilerArg$)
  SetJSONString(AddJSONMember(root, "idePath"), envIde$)
  SetJSONString(AddJSONMember(root, "word"), wordArg$)

  Protected openArr.i = AddJSONMember(root, "openFiles")
  SetJSONArray(openArr)
  If envFileList$ <> ""
    Protected normFiles$ = ReplaceString(envFileList$, Chr(13) + Chr(10), Chr(10))
    Protected nf.i = CountString(normFiles$, Chr(10)) + 1
    Protected fi.i, fItem$
    For fi = 1 To nf
      fItem$ = Trim(StringField(normFiles$, fi, Chr(10)))
      If fItem$ <> ""
        SetJSONString(AddJSONElement(openArr), ResolvePath(fItem$))
      EndIf
    Next
  ElseIf activeFile$ <> ""
    SetJSONString(AddJSONElement(openArr), activeFile$)
  EndIf

  Protected curObj.i = AddJSONMember(root, "cursor")
  SetJSONObject(curObj)
  SetJSONInteger(AddJSONMember(curObj, "line"), curLine)
  SetJSONInteger(AddJSONMember(curObj, "column"), curCol)

  Protected selObj.i = AddJSONMember(root, "selection")
  SetJSONObject(selObj)
  SetJSONInteger(AddJSONMember(selObj, "startLine"), selSL)
  SetJSONInteger(AddJSONMember(selObj, "startColumn"), selSC)
  SetJSONInteger(AddJSONMember(selObj, "endLine"), selEL)
  SetJSONInteger(AddJSONMember(selObj, "endColumn"), selEC)
  SetJSONString(AddJSONMember(selObj, "text"), selText$)

  Protected optsObj.i = AddJSONMember(root, "ideOptions")
  SetJSONObject(optsObj)
  SetJSONBoolean(AddJSONMember(optsObj, "thread"), ideOpts\thread)
  SetJSONBoolean(AddJSONMember(optsObj, "console"), ideOpts\console)
  SetJSONBoolean(AddJSONMember(optsObj, "sharedLib"), ideOpts\sharedLib)
  SetJSONBoolean(AddJSONMember(optsObj, "onError"), ideOpts\onError)
  SetJSONBoolean(AddJSONMember(optsObj, "optimizer"), ideOpts\optimizer)
  SetJSONBoolean(AddJSONMember(optsObj, "purifier"), ideOpts\purifier)
  SetJSONBoolean(AddJSONMember(optsObj, "debugger"), ideOpts\debugger)
  SetJSONBoolean(AddJSONMember(optsObj, "xpSkin"), ideOpts\xpSkin)
  SetJSONBoolean(AddJSONMember(optsObj, "admin"), ideOpts\admin)
  SetJSONBoolean(AddJSONMember(optsObj, "userMode"), ideOpts\userMode)
  SetJSONBoolean(AddJSONMember(optsObj, "dpiAware"), ideOpts\dpiAware)
  SetJSONString(AddJSONMember(optsObj, "subsystem"), ideOpts\subsystem)
  Protected constArr.i = AddJSONMember(optsObj, "constants")
  SetJSONArray(constArr)
  ForEach ideOpts\constants()
    SetJSONString(AddJSONElement(constArr), ideOpts\constants())
  Next

  Protected target$ = IdeContextPath()
  IdeEnsureParentDir(target$)
  Protected tmpOut$ = target$ + ".tmp." + Str(ElapsedMilliseconds()) + "." + Str(Random(999999))
  If SaveJSON(json, tmpOut$)
    CompilerIf #PB_Compiler_OS = #PB_OS_Windows
      If FileSize(target$) >= 0 : DeleteFile(target$, #PB_FileSystem_Force) : EndIf
    CompilerEndIf
    If RenameFile(tmpOut$, target$) = 0
      DeleteFile(tmpOut$, #PB_FileSystem_Force)
    EndIf
  EndIf
  FreeJSON(json)
EndProcedure

; ---------------------------------------------------------------------------
; `pb_ide_context` MCP tool
; ---------------------------------------------------------------------------
Procedure.s IdeFormatAge(Epoch.q)
  If Epoch <= 0 : ProcedureReturn "unknown age" : EndIf
  Protected diff.q = Date() - Epoch
  If diff < 0 : diff = 0 : EndIf
  If diff < 5 : ProcedureReturn "just now" : EndIf
  If diff < 60 : ProcedureReturn Str(diff) + "s ago" : EndIf
  If diff < 3600 : ProcedureReturn Str(diff / 60) + "m ago" : EndIf
  If diff < 86400 : ProcedureReturn Str(diff / 3600) + "h ago" : EndIf
  ProcedureReturn Str(diff / 86400) + "d ago"
EndProcedure

Procedure.s IdeBuildCodeWindow(SourceText$, CursorLine.i, ContextLines.i)
  If SourceText$ = "" : ProcedureReturn "" : EndIf
  Protected norm$ = ReplaceString(SourceText$, Chr(13) + Chr(10), Chr(10))
  norm$ = ReplaceString(norm$, Chr(13), Chr(10))
  Protected total.i = SourceLines(norm$)
  If total <= 0 : ProcedureReturn "" : EndIf

  Protected firstLine.i = 1, lastLine.i = total
  If CursorLine > 0
    firstLine = CursorLine - ContextLines
    If firstLine < 1 : firstLine = 1 : EndIf
    lastLine = CursorLine + ContextLines
    If lastLine > total : lastLine = total : EndIf
  Else
    Protected maxWindow.i = ContextLines * 2 + 1
    If lastLine > maxWindow : lastLine = maxWindow : EndIf
  EndIf

  Protected width.i = Len(Str(lastLine))
  If width < 3 : width = 3 : EndIf

  Protected out$ = "", i.i, prefix$, lineStr$
  For i = firstLine To lastLine
    If i = CursorLine
      prefix$ = ">>> "
    Else
      prefix$ = "    "
    EndIf
    lineStr$ = StringField(norm$, i, Chr(10))
    If out$ <> "" : out$ + Chr(10) : EndIf
    out$ + prefix$ + RSet(Str(i), width, " ") + " | " + lineStr$
  Next
  ProcedureReturn out$
EndProcedure

Procedure.s IdeFormatOptionsSummary(OptsObj.i)
  If OptsObj = 0 Or JSONType(OptsObj) <> #PB_JSON_Object : ProcedureReturn "(none)" : EndIf
  Protected parts$ = ""
  Protected m.i
  m = GetJSONMember(OptsObj, "thread") : If m And GetJSONBoolean(m) : parts$ + "thread " : EndIf
  m = GetJSONMember(OptsObj, "console") : If m And GetJSONBoolean(m) : parts$ + "console " : EndIf
  m = GetJSONMember(OptsObj, "sharedLib") : If m And GetJSONBoolean(m) : parts$ + "shared " : EndIf
  m = GetJSONMember(OptsObj, "onError") : If m And GetJSONBoolean(m) : parts$ + "onerror " : EndIf
  m = GetJSONMember(OptsObj, "optimizer") : If m And GetJSONBoolean(m) : parts$ + "optimizer " : EndIf
  m = GetJSONMember(OptsObj, "debugger") : If m And GetJSONBoolean(m) : parts$ + "debugger " : EndIf
  m = GetJSONMember(OptsObj, "xpSkin") : If m And GetJSONBoolean(m) : parts$ + "xpskin " : EndIf
  m = GetJSONMember(OptsObj, "dpiAware") : If m And GetJSONBoolean(m) : parts$ + "dpiaware " : EndIf
  Protected sub$ = MemberStr(OptsObj, "subsystem", "")
  If sub$ <> "" : parts$ + "subsystem=" + sub$ + " " : EndIf
  Protected cArr.i = GetJSONMember(OptsObj, "constants")
  If cArr And JSONType(cArr) = #PB_JSON_Array And JSONArraySize(cArr) > 0
    Protected k.i
    For k = 0 To JSONArraySize(cArr) - 1
      parts$ + "const:" + GetJSONString(GetJSONElement(cArr, k)) + " "
    Next
  EndIf
  parts$ = Trim(parts$)
  If parts$ = "" : ProcedureReturn "(default)" : EndIf
  ProcedureReturn parts$
EndProcedure

Procedure ToolIdeContext(IdValue.i, Args.i)
  Protected contextLines.i = #IDE_CTX_DEFAULT_LINES
  Protected includeOpen.i = #True
  Protected issues$ = "", issue$

  issue$ = ValidateIntArg(Args, "contextLines", 0, 150, @contextLines)
  If issue$ <> "" : issues$ = issue$ : EndIf
  issue$ = ValidateBoolArg(Args, "includeOpenFiles", @includeOpen)
  If issue$ <> ""
    If issues$ <> "" : issues$ + "; " : EndIf
    issues$ + issue$
  EndIf
  If issues$ <> ""
    SendInvalidParams(IdValue, "pb_ide_context", issues$)
    ProcedureReturn
  EndIf

  Protected path$ = IdeContextPath()
  If FileSize(path$) < 0
    SendTextResult(IdValue, "No IDE context snapshot found at " + path$ + "." + Chr(10) +
      "Configure PureBasic IDE external tools to run `pbmcp sync` on Save (Cmd+S) or Before Compile/Run (F5), or save a file in the IDE.", #True)
    ProcedureReturn
  EndIf

  Protected json.i = LoadJSON(#PB_Any, path$)
  If json = 0
    SendTextResult(IdValue, "IDE context snapshot is invalid JSON: " + path$, #True)
    ProcedureReturn
  EndIf

  Protected root.i = JSONValue(json)
  Protected snapshotOs$ = MemberStr(root, "hostOs", "")
  Protected event$ = MemberStr(root, "event", "")
  Protected ts$ = MemberStr(root, "timestamp", "")
  Protected epoch.q = 0
  Protected epochM.i = GetJSONMember(root, "epoch")
  If epochM And JSONType(epochM) = #PB_JSON_Number : epoch = GetJSONQuad(epochM) : EndIf

  Protected activeFile$ = IdeTranslatePathForHost(MemberStr(root, "activeFile", ""), snapshotOs$)
  Protected mainFile$ = IdeTranslatePathForHost(MemberStr(root, "mainFile", ""), snapshotOs$)
  Protected projectFile$ = IdeTranslatePathForHost(MemberStr(root, "projectFile", ""), snapshotOs$)
  Protected projectRoot$ = IdeTranslatePathForHost(MemberStr(root, "projectRoot", ""), snapshotOs$)
  Protected compilerPath$ = MemberStr(root, "compilerPath", "")
  Protected word$ = MemberStr(root, "word", "")

  Protected curLine.i = 0, curCol.i = 0
  Protected curObj.i = GetJSONMember(root, "cursor")
  If curObj And JSONType(curObj) = #PB_JSON_Object
    Protected lm.i = GetJSONMember(curObj, "line")
    Protected cm.i = GetJSONMember(curObj, "column")
    If lm And JSONType(lm) = #PB_JSON_Number : curLine = GetJSONInteger(lm) : EndIf
    If cm And JSONType(cm) = #PB_JSON_Number : curCol = GetJSONInteger(cm) : EndIf
  EndIf

  Protected selObj.i = GetJSONMember(root, "selection")
  Protected selText$ = "", selSL.i = 0, selSC.i = 0, selEL.i = 0, selEC.i = 0
  If selObj And JSONType(selObj) = #PB_JSON_Object
    selText$ = MemberStr(selObj, "text", "")
    Protected m1.i = GetJSONMember(selObj, "startLine")
    Protected m2.i = GetJSONMember(selObj, "startColumn")
    Protected m3.i = GetJSONMember(selObj, "endLine")
    Protected m4.i = GetJSONMember(selObj, "endColumn")
    If m1 And JSONType(m1) = #PB_JSON_Number : selSL = GetJSONInteger(m1) : EndIf
    If m2 And JSONType(m2) = #PB_JSON_Number : selSC = GetJSONInteger(m2) : EndIf
    If m3 And JSONType(m3) = #PB_JSON_Number : selEL = GetJSONInteger(m3) : EndIf
    If m4 And JSONType(m4) = #PB_JSON_Number : selEC = GetJSONInteger(m4) : EndIf
  EndIf

  Protected out$ = "PureBasic IDE Context"
  If event$ <> "" : out$ + " (" + event$ + ", " + IdeFormatAge(epoch) + ")" : EndIf
  If snapshotOs$ <> "" : out$ + " [" + snapshotOs$ + "]" : EndIf
  If ts$ <> "" : out$ + Chr(10) + "Synced at:    " + ts$ : EndIf
  If activeFile$ <> "" : out$ + Chr(10) + "Active file:  " + activeFile$ : EndIf
  If mainFile$ <> "" : out$ + Chr(10) + "Main file:    " + mainFile$ : EndIf
  If projectFile$ <> "" : out$ + Chr(10) + "Project file: " + projectFile$ : EndIf
  If projectRoot$ <> "" : out$ + Chr(10) + "Project root: " + projectRoot$ : EndIf
  If compilerPath$ <> "" : out$ + Chr(10) + "Compiler:     " + compilerPath$ : EndIf
  out$ + Chr(10) + "IDE options:  " + IdeFormatOptionsSummary(GetJSONMember(root, "ideOptions"))
  If curLine > 0
    out$ + Chr(10) + "Cursor:       line " + Str(curLine) + ", col " + Str(curCol)
    If word$ <> "" : out$ + "  (word: " + word$ + ")" : EndIf
  ElseIf word$ <> ""
    out$ + Chr(10) + "Word:         " + word$
  EndIf

  If selSL > 0 And selEL > 0
    out$ + Chr(10) + Chr(10) + "--- selection (" + Str(selSL) + ":" + Str(selSC) + "-" + Str(selEL) + ":" + Str(selEC) + ") ---"
    If selText$ <> ""
      out$ + Chr(10) + selText$
    Else
      out$ + Chr(10) + "(range recorded, source text unavailable)"
    EndIf
  EndIf

  If contextLines > 0 And activeFile$ <> ""
    If FileSize(activeFile$) >= 0 And FileSize(activeFile$) <= 512 * 1024
      Protected liveSrc$ = ReadSourceWhole(activeFile$)
      Protected snippet$ = IdeBuildCodeWindow(liveSrc$, curLine, contextLines)
      If snippet$ <> ""
        out$ + Chr(10) + Chr(10) + "--- code around cursor (+/-" + Str(contextLines) + " lines) ---" + Chr(10) + snippet$
      EndIf
    ElseIf FileSize(activeFile$) < 0
      out$ + Chr(10) + Chr(10) + "(active file not accessible on this host: " + activeFile$ + ")"
    EndIf
  EndIf

  If includeOpen
    Protected openArr.i = GetJSONMember(root, "openFiles")
    If openArr And JSONType(openArr) = #PB_JSON_Array And JSONArraySize(openArr) > 0
      out$ + Chr(10) + Chr(10) + "--- open files (" + Str(JSONArraySize(openArr)) + ") ---"
      Protected k.i
      For k = 0 To JSONArraySize(openArr) - 1
        out$ + Chr(10) + "  " + IdeTranslatePathForHost(GetJSONString(GetJSONElement(openArr, k)), snapshotOs$)
      Next
    EndIf
  EndIf

  FreeJSON(json)
  SendTextResult(IdValue, CapText(out$, #IDE_CTX_OUTPUT_CAP), #False)
EndProcedure

Structure IdeSnapshotT
  valid.i
  hostOs.s
  activeFile.s
  mainFile.s
  projectFile.s
  projectRoot.s
  compilerPath.s
  opts.IdeOptionsT
EndStructure

Procedure.i IdeSnapBool(Obj.i, Key$, DefaultVal.i = #False)
  If Obj = 0 : ProcedureReturn DefaultVal : EndIf
  Protected m.i = GetJSONMember(Obj, Key$)
  If m And JSONType(m) = #PB_JSON_Boolean
    ProcedureReturn GetJSONBoolean(m)
  EndIf
  ProcedureReturn DefaultVal
EndProcedure

; Load the latest ide-context.json snapshot and translate Windows share paths on macOS.
Procedure.i IdeLoadSnapshot(*snap.IdeSnapshotT)
  *snap\valid = #False
  *snap\hostOs = ""
  *snap\activeFile = ""
  *snap\mainFile = ""
  *snap\projectFile = ""
  *snap\projectRoot = ""
  *snap\compilerPath = ""
  IdeOptionsReset(@*snap\opts)

  Protected ctxPath$ = IdeContextPath()
  If FileSize(ctxPath$) < 0 : ProcedureReturn #False : EndIf
  Protected json.i = LoadJSON(#PB_Any, ctxPath$)
  If json = 0 : ProcedureReturn #False : EndIf

  Protected root.i = JSONValue(json)
  *snap\hostOs = LCase(MemberStr(root, "hostOs", ""))
  *snap\activeFile = IdeTranslatePathForHost(MemberStr(root, "activeFile", ""), *snap\hostOs)
  *snap\mainFile = IdeTranslatePathForHost(MemberStr(root, "mainFile", ""), *snap\hostOs)
  *snap\projectFile = IdeTranslatePathForHost(MemberStr(root, "projectFile", ""), *snap\hostOs)
  *snap\projectRoot = IdeTranslatePathForHost(MemberStr(root, "projectRoot", ""), *snap\hostOs)
  *snap\compilerPath = MemberStr(root, "compilerPath", "")

  Protected optsObj.i = GetJSONMember(root, "ideOptions")
  If optsObj And JSONType(optsObj) = #PB_JSON_Object
    *snap\opts\hasOptions = #True
    *snap\opts\sourceKind = "snapshot"
    *snap\opts\thread = IdeSnapBool(optsObj, "thread")
    *snap\opts\console = IdeSnapBool(optsObj, "console")
    *snap\opts\sharedLib = IdeSnapBool(optsObj, "sharedLib")
    *snap\opts\onError = IdeSnapBool(optsObj, "onError")
    *snap\opts\optimizer = IdeSnapBool(optsObj, "optimizer")
    *snap\opts\purifier = IdeSnapBool(optsObj, "purifier")
    *snap\opts\debugger = IdeSnapBool(optsObj, "debugger")
    *snap\opts\xpSkin = IdeSnapBool(optsObj, "xpSkin")
    *snap\opts\admin = IdeSnapBool(optsObj, "admin")
    *snap\opts\userMode = IdeSnapBool(optsObj, "userMode")
    *snap\opts\dpiAware = IdeSnapBool(optsObj, "dpiAware")
    Protected sub$ = MemberStr(optsObj, "subsystem", "")
    If sub$ <> "" And IdeValidSubsystem(sub$) : *snap\opts\subsystem = sub$ : EndIf
    Protected constArr.i = GetJSONMember(optsObj, "constants")
    If constArr And JSONType(constArr) = #PB_JSON_Array
      Protected ci.i
      For ci = 0 To JSONArraySize(constArr) - 1
        Protected ce.i = GetJSONElement(constArr, ci)
        If JSONType(ce) = #PB_JSON_String
          IdeAddConstant(*snap\opts, GetJSONString(ce))
        EndIf
      Next
    EndIf
  EndIf

  FreeJSON(json)
  *snap\valid = #True
  ProcedureReturn #True
EndProcedure
