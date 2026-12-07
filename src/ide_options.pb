; ---------------------------------------------------------------------------
; ide_options.pb - parser for PureBasic `; IDE Options` and `.pbp` projects.
;
; Reads compiler settings stored by the PureBasic IDE at the end of `.pb`
; files or inside `.pbp` project XML files and converts them to safe compiler
; flags for both macOS/Linux and Windows targets.
;
; Source-encoding rule: UTF-8 WITH BOM (see console.pb header).
; ---------------------------------------------------------------------------
EnableExplicit

Structure IdeOptionsT
  hasOptions.i
  sourceKind.s   ; "", "source", "pbp", or "source+pbp"
  thread.i
  console.i
  sharedLib.i
  onError.i
  optimizer.i
  purifier.i
  debugger.i
  xpSkin.i
  admin.i
  userMode.i
  dpiAware.i
  subsystem.s
  mainFile.s
  List constants.s()
EndStructure

Procedure IdeOptionsReset(*opts.IdeOptionsT)
  *opts\hasOptions = #False
  *opts\sourceKind = ""
  *opts\thread     = #False
  *opts\console    = #False
  *opts\sharedLib  = #False
  *opts\onError    = #False
  *opts\optimizer  = #False
  *opts\purifier   = #False
  *opts\debugger   = #False
  *opts\xpSkin     = #False
  *opts\admin      = #False
  *opts\userMode   = #False
  *opts\dpiAware   = #False
  *opts\subsystem  = ""
  *opts\mainFile   = ""
  ClearList(*opts\constants())
EndProcedure

; Wrap an argument in quotes only if it contains whitespace.
Procedure.s IdeQuoteArg(Arg$)
  If Arg$ = "" : ProcedureReturn Chr(34) + Chr(34) : EndIf
  If FindString(Arg$, " ", 1) Or FindString(Arg$, Chr(9), 1)
    ProcedureReturn Chr(34) + Arg$ + Chr(34)
  EndIf
  ProcedureReturn Arg$
EndProcedure

; Validate subsystem name: 1..64 chars, starts with alphanumeric, only [A-Za-z0-9_.-].
Procedure.i IdeValidSubsystem(Name$)
  Protected s$ = Trim(Name$)
  Protected n.i = Len(s$)
  If n < 1 Or n > 64 : ProcedureReturn #False : EndIf
  Protected i.i, c.i
  For i = 1 To n
    c = Asc(Mid(s$, i, 1))
    If i = 1
      If Not ((c >= 65 And c <= 90) Or (c >= 97 And c <= 122) Or (c >= 48 And c <= 57))
        ProcedureReturn #False
      EndIf
    Else
      If Not ((c >= 65 And c <= 90) Or (c >= 97 And c <= 122) Or (c >= 48 And c <= 57) Or c = 95 Or c = 45 Or c = 46)
        ProcedureReturn #False
      EndIf
    EndIf
  Next
  ProcedureReturn #True
EndProcedure

; Normalize and validate `#NAME=VALUE` or `NAME=VALUE`. Returns "" if invalid.
Procedure.s IdeNormalizeConstant(Expr$)
  Protected s$ = Trim(Expr$)
  If s$ = "" : ProcedureReturn "" : EndIf
  If Left(s$, 1) = "#" : s$ = Trim(Mid(s$, 2)) : EndIf
  If Len(s$) > 128 : ProcedureReturn "" : EndIf
  If Left(s$, 1) = "-" Or Left(s$, 1) = "/" : ProcedureReturn "" : EndIf
  If FindString(s$, Chr(10), 1) Or FindString(s$, Chr(13), 1) Or FindString(s$, Chr(34), 1)
    ProcedureReturn ""
  EndIf
  Protected eq.i = FindString(s$, "=", 1)
  If eq < 2 : ProcedureReturn "" : EndIf
  Protected name$ = Trim(Left(s$, eq - 1))
  Protected val$ = Trim(Mid(s$, eq + 1))
  If name$ = "" Or val$ = "" : ProcedureReturn "" : EndIf
  Protected i.i, c.i
  For i = 1 To Len(name$)
    c = Asc(Mid(name$, i, 1))
    If i = 1
      If Not ((c >= 65 And c <= 90) Or (c >= 97 And c <= 122) Or c = 95)
        ProcedureReturn ""
      EndIf
    Else
      If Not ((c >= 65 And c <= 90) Or (c >= 97 And c <= 122) Or (c >= 48 And c <= 57) Or c = 95)
        ProcedureReturn ""
      EndIf
    EndIf
  Next
  ; Reject spaces inside the value to prevent flag injection on the command line.
  If FindString(val$, " ", 1) Or FindString(val$, Chr(9), 1)
    ProcedureReturn ""
  EndIf
  ProcedureReturn name$ + "=" + val$
EndProcedure

Procedure IdeAddConstant(*opts.IdeOptionsT, Expr$)
  Protected norm$ = IdeNormalizeConstant(Expr$)
  If norm$ = "" : ProcedureReturn : EndIf
  ForEach *opts\constants()
    If LCase(*opts\constants()) = LCase(norm$) : ProcedureReturn : EndIf
  Next
  AddElement(*opts\constants())
  *opts\constants() = norm$
EndProcedure

; Add or replace a constant by name (case-insensitive before '=').
Procedure IdeAddOrReplaceConstant(*opts.IdeOptionsT, Expr$)
  Protected norm$ = IdeNormalizeConstant(Expr$)
  If norm$ = "" : ProcedureReturn : EndIf
  Protected eq.i = FindString(norm$, "=", 1)
  Protected key$ = LCase(Left(norm$, eq))
  ForEach *opts\constants()
    If Left(LCase(*opts\constants()), Len(key$)) = key$
      *opts\constants() = norm$
      ProcedureReturn
    EndIf
  Next
  AddElement(*opts\constants())
  *opts\constants() = norm$
EndProcedure

Procedure.s IdeResolveRelativePath(BaseDir$, Path$)
  Protected p$ = Trim(Path$)
  If p$ = "" : ProcedureReturn "" : EndIf
  CompilerIf #PB_Compiler_OS <> #PB_OS_Windows
    p$ = ReplaceString(p$, "\", "/")
    If Left(p$, 1) = "/" : ProcedureReturn ResolvePath(p$) : EndIf
  CompilerElse
    p$ = ReplaceString(p$, "/", "\")
    If (Len(p$) >= 2 And Mid(p$, 2, 1) = ":") Or Left(p$, 2) = "\\" Or Left(p$, 1) = "\"
      ProcedureReturn ResolvePath(p$)
    EndIf
  CompilerEndIf
  If BaseDir$ = "" : ProcedureReturn ResolvePath(p$) : EndIf
  ProcedureReturn ResolvePath(PathJoin(BaseDir$, p$))
EndProcedure

; Parse `; IDE Options = ...` trailer lines from PureBasic source text.
Procedure.i IdeOptionsParseSource(SourceText$, *opts.IdeOptionsT, BaseDir$ = "")
  If SourceText$ = "" : ProcedureReturn #False : EndIf
  Protected norm$ = ReplaceString(SourceText$, Chr(13) + Chr(10), Chr(10))
  norm$ = ReplaceString(norm$, Chr(13), Chr(10))
  Protected nLines.i = CountString(norm$, Chr(10)) + 1
  Protected i.i, line$, body$, eq.i, key$, val$, lcKey$, lcVal$
  Protected inBlock.i = #False, found.i = #False

  For i = 1 To nLines
    line$ = Trim(StringField(norm$, i, Chr(10)))
    If line$ = "" : Continue : EndIf
    If Not inBlock
      If Left(LCase(line$), 13) = "; ide options"
        eq = FindString(line$, "=", 1)
        If eq > 0 And LCase(Trim(Left(line$, eq - 1))) = "; ide options"
          inBlock = #True
          found = #True
        EndIf
      EndIf
      Continue
    EndIf

    If Left(line$, 1) <> ";" : Break : EndIf
    body$ = Trim(Mid(line$, 2))
    If body$ = "" : Continue : EndIf

    eq = FindString(body$, "=", 1)
    If eq > 0
      key$ = Trim(Left(body$, eq - 1))
      val$ = Trim(Mid(body$, eq + 1))
      lcKey$ = LCase(key$)
      lcVal$ = LCase(val$)
      Select lcKey$
        Case "subsystem"
          If IdeValidSubsystem(val$) : *opts\subsystem = val$ : EndIf
        Case "executableformat"
          If lcVal$ = "console"
            *opts\console = #True
            *opts\sharedLib = #False
          ElseIf FindString(lcVal$, "shared", 1) > 0
            *opts\sharedLib = #True
            *opts\console = #False
          EndIf
        Case "mainfile"
          *opts\mainFile = IdeResolveRelativePath(BaseDir$, val$)
        Case "constant"
          IdeAddConstant(*opts, val$)
      EndSelect
    Else
      lcKey$ = LCase(body$)
      Select lcKey$
        Case "enablethread"     : *opts\thread    = #True
        Case "enableonerror"    : *opts\onError   = #True
        Case "optimizer"        : *opts\optimizer = #True
        Case "enablepurifier"   : *opts\purifier  = #True
        Case "usedebugger"      : *opts\debugger  = #True
        Case "disabledebugger"  : *opts\debugger  = #False
        Case "enablexp"         : *opts\xpSkin    = #True
        Case "enableadmin"      : *opts\admin     = #True
        Case "enableuser"       : *opts\userMode  = #True
        Case "dpiaware"         : *opts\dpiAware  = #True
      EndSelect
    EndIf
  Next

  If found
    *opts\hasOptions = #True
    If *opts\sourceKind = "" : *opts\sourceKind = "source"
    ElseIf *opts\sourceKind = "pbp" : *opts\sourceKind = "source+pbp"
    EndIf
  EndIf
  ProcedureReturn found
EndProcedure

; Parse active/default target settings from a PureBasic `.pbp` project XML file.
Procedure.i IdeOptionsParsePbp(PbpPath$, *opts.IdeOptionsT)
  If PbpPath$ = "" Or FileSize(PbpPath$) < 0 : ProcedureReturn #False : EndIf
  Protected xml.i = LoadXML(#PB_Any, PbpPath$)
  If xml = 0 : ProcedureReturn #False : EndIf
  If XMLStatus(xml) <> #PB_XML_Success
    FreeXML(xml)
    ProcedureReturn #False
  EndIf

  Protected root.i = MainXMLNode(xml)
  If root = 0 : FreeXML(xml) : ProcedureReturn #False : EndIf

  Protected targetsSec.i = 0
  Protected child.i = ChildXMLNode(root)
  While child
    If XMLNodeType(child) = #PB_XML_Normal And LCase(GetXMLNodeName(child)) = "section"
      If LCase(GetXMLAttribute(child, "name")) = "targets"
        targetsSec = child
        Break
      EndIf
    EndIf
    child = NextXMLNode(child)
  Wend

  If targetsSec = 0 : FreeXML(xml) : ProcedureReturn #False : EndIf

  Protected chosenTarget.i = 0, firstEnabled.i = 0, firstTarget.i = 0
  Protected tNode.i = ChildXMLNode(targetsSec)
  While tNode
    If XMLNodeType(tNode) = #PB_XML_Normal And LCase(GetXMLNodeName(tNode)) = "target"
      If firstTarget = 0 : firstTarget = tNode : EndIf
      If GetXMLAttribute(tNode, "enabled") = "1" And firstEnabled = 0 : firstEnabled = tNode : EndIf
      If GetXMLAttribute(tNode, "default") = "1"
        chosenTarget = tNode
        Break
      EndIf
    EndIf
    tNode = NextXMLNode(tNode)
  Wend
  If chosenTarget = 0 : chosenTarget = firstEnabled : EndIf
  If chosenTarget = 0 : chosenTarget = firstTarget : EndIf

  If chosenTarget = 0 : FreeXML(xml) : ProcedureReturn #False : EndIf

  Protected baseDir$ = GetPathPart(PbpPath$)
  Protected n.i = ChildXMLNode(chosenTarget)
  Protected nodeName$, attr$, cNode.i, en$
  While n
    If XMLNodeType(n) = #PB_XML_Normal
      nodeName$ = LCase(GetXMLNodeName(n))
      Select nodeName$
        Case "inputfile"
          attr$ = GetXMLAttribute(n, "value")
          If attr$ <> "" : *opts\mainFile = IdeResolveRelativePath(baseDir$, attr$) : EndIf
        Case "options"
          If GetXMLAttribute(n, "thread") <> "" : *opts\thread = Bool(GetXMLAttribute(n, "thread") = "1") : EndIf
          If GetXMLAttribute(n, "onerror") <> "" : *opts\onError = Bool(GetXMLAttribute(n, "onerror") = "1") : EndIf
          If GetXMLAttribute(n, "optimizer") <> "" : *opts\optimizer = Bool(GetXMLAttribute(n, "optimizer") = "1") : EndIf
          If GetXMLAttribute(n, "purifier") <> "" : *opts\purifier = Bool(GetXMLAttribute(n, "purifier") = "1") : EndIf
          If GetXMLAttribute(n, "debug") <> "" : *opts\debugger = Bool(GetXMLAttribute(n, "debug") = "1") : EndIf
          If GetXMLAttribute(n, "xpskin") <> "" : *opts\xpSkin = Bool(GetXMLAttribute(n, "xpskin") = "1") : EndIf
          If GetXMLAttribute(n, "admin") <> "" : *opts\admin = Bool(GetXMLAttribute(n, "admin") = "1") : EndIf
          If GetXMLAttribute(n, "user") <> "" : *opts\userMode = Bool(GetXMLAttribute(n, "user") = "1") : EndIf
          If GetXMLAttribute(n, "dpiaware") <> "" : *opts\dpiAware = Bool(GetXMLAttribute(n, "dpiaware") = "1") : EndIf
        Case "purifier"
          If GetXMLAttribute(n, "enable") <> ""
            *opts\purifier = Bool(GetXMLAttribute(n, "enable") = "1")
          EndIf
        Case "subsystem"
          attr$ = GetXMLAttribute(n, "value")
          If IdeValidSubsystem(attr$) : *opts\subsystem = attr$ : EndIf
        Case "format"
          attr$ = LCase(Trim(GetXMLAttribute(n, "exe")))
          If attr$ = "console"
            *opts\console = #True
            *opts\sharedLib = #False
          ElseIf attr$ = "dll" Or attr$ = "dylib" Or attr$ = "so" Or attr$ = "shared"
            *opts\sharedLib = #True
            *opts\console = #False
          ElseIf attr$ = "default" Or attr$ = "window" Or attr$ = "gui"
            *opts\console = #False
            *opts\sharedLib = #False
          EndIf
        Case "constants"
          cNode = ChildXMLNode(n)
          While cNode
            If XMLNodeType(cNode) = #PB_XML_Normal And LCase(GetXMLNodeName(cNode)) = "constant"
              en$ = GetXMLAttribute(cNode, "enable")
              If en$ = "" Or en$ = "1"
                IdeAddConstant(*opts, GetXMLAttribute(cNode, "value"))
              EndIf
            EndIf
            cNode = NextXMLNode(cNode)
          Wend
      EndSelect
    EndIf
    n = NextXMLNode(n)
  Wend

  FreeXML(xml)
  *opts\hasOptions = #True
  If *opts\sourceKind = "" : *opts\sourceKind = "pbp"
  ElseIf *opts\sourceKind = "source" : *opts\sourceKind = "source+pbp"
  EndIf
  ProcedureReturn #True
EndProcedure

Procedure IdeAppendFlag(List Flags$(), Flag$)
  If Flag$ = "" : ProcedureReturn : EndIf
  AddElement(Flags$())
  Flags$() = Flag$
EndProcedure

; Convert parsed IDE options into pbcompiler command-line flags.
; Mode$ is "check" or "run". Never emits --debugger or --purifier.
Procedure.s IdeOptionsBuildFlags(*opts.IdeOptionsT, TargetOs.i, Mode$)
  If *opts\hasOptions = #False : ProcedureReturn "" : EndIf
  NewList flags$()

  If TargetOs = #PB_OS_Windows
    If *opts\thread : IdeAppendFlag(flags$(), "/THREAD") : EndIf
    If *opts\onError : IdeAppendFlag(flags$(), "/LINENUMBERING") : EndIf
    If *opts\optimizer : IdeAppendFlag(flags$(), "/OPTIMIZER") : EndIf
    If *opts\xpSkin : IdeAppendFlag(flags$(), "/XP") : EndIf
    If *opts\admin : IdeAppendFlag(flags$(), "/ADMIN") : EndIf
    If *opts\userMode : IdeAppendFlag(flags$(), "/USER") : EndIf
    If *opts\dpiAware : IdeAppendFlag(flags$(), "/DPIAWARE") : EndIf
    If *opts\subsystem <> "" And IdeValidSubsystem(*opts\subsystem)
      IdeAppendFlag(flags$(), "/SUBSYSTEM " + IdeQuoteArg(*opts\subsystem))
    EndIf
    If Mode$ = "check"
      If *opts\sharedLib
        IdeAppendFlag(flags$(), "/DLL")
      ElseIf *opts\console
        IdeAppendFlag(flags$(), "/CONSOLE")
      EndIf
    EndIf
    ForEach *opts\constants()
      IdeAppendFlag(flags$(), "/CONSTANT " + IdeQuoteArg(*opts\constants()))
    Next
  Else
    If *opts\thread : IdeAppendFlag(flags$(), "--thread") : EndIf
    If *opts\onError : IdeAppendFlag(flags$(), "--linenumbering") : EndIf
    If *opts\optimizer : IdeAppendFlag(flags$(), "--optimizer") : EndIf
    If *opts\subsystem <> "" And IdeValidSubsystem(*opts\subsystem)
      IdeAppendFlag(flags$(), "--subsystem " + IdeQuoteArg(*opts\subsystem))
    EndIf
    If Mode$ = "check" And *opts\console And Not *opts\sharedLib
      IdeAppendFlag(flags$(), "--console")
    EndIf
    ForEach *opts\constants()
      IdeAppendFlag(flags$(), "--constant " + IdeQuoteArg(*opts\constants()))
    Next
  EndIf

  Protected out$ = "", first.i = #True
  ForEach flags$()
    If Not first : out$ + " " : EndIf
    out$ + flags$()
    first = #False
  Next
  ProcedureReturn out$
EndProcedure

; Convert resolved IDE options into compiler flags for pb_debug_start.
; Emits --debugger / /DEBUGGER and --purifier / /PURIFIER only when requested.
Procedure.s IdeOptionsBuildDebugFlags(*opts.IdeOptionsT, TargetOs.i, IncludeDebugger.i, IncludePurifier.i)
  NewList flags$()

  If TargetOs = #PB_OS_Windows
    If IncludeDebugger : IdeAppendFlag(flags$(), "/DEBUGGER") : EndIf
    If IncludeDebugger And IncludePurifier : IdeAppendFlag(flags$(), "/PURIFIER") : EndIf
    If *opts\thread : IdeAppendFlag(flags$(), "/THREAD") : EndIf
    If *opts\onError : IdeAppendFlag(flags$(), "/LINENUMBERING") : EndIf
    If *opts\optimizer : IdeAppendFlag(flags$(), "/OPTIMIZER") : EndIf
    If *opts\xpSkin : IdeAppendFlag(flags$(), "/XP") : EndIf
    If *opts\admin : IdeAppendFlag(flags$(), "/ADMIN") : EndIf
    If *opts\userMode : IdeAppendFlag(flags$(), "/USER") : EndIf
    If *opts\dpiAware : IdeAppendFlag(flags$(), "/DPIAWARE") : EndIf
    If *opts\subsystem <> "" And IdeValidSubsystem(*opts\subsystem)
      IdeAppendFlag(flags$(), "/SUBSYSTEM " + IdeQuoteArg(*opts\subsystem))
    EndIf
    If *opts\console And Not *opts\sharedLib
      IdeAppendFlag(flags$(), "/CONSOLE")
    EndIf
    ForEach *opts\constants()
      IdeAppendFlag(flags$(), "/CONSTANT " + IdeQuoteArg(*opts\constants()))
    Next
  Else
    If IncludeDebugger : IdeAppendFlag(flags$(), "--debugger") : EndIf
    If IncludeDebugger And IncludePurifier : IdeAppendFlag(flags$(), "--purifier") : EndIf
    If *opts\thread : IdeAppendFlag(flags$(), "--thread") : EndIf
    If *opts\onError : IdeAppendFlag(flags$(), "--linenumbering") : EndIf
    If *opts\optimizer : IdeAppendFlag(flags$(), "--optimizer") : EndIf
    If *opts\subsystem <> "" And IdeValidSubsystem(*opts\subsystem)
      IdeAppendFlag(flags$(), "--subsystem " + IdeQuoteArg(*opts\subsystem))
    EndIf
    If *opts\console And Not *opts\sharedLib
      IdeAppendFlag(flags$(), "--console")
    EndIf
    ForEach *opts\constants()
      IdeAppendFlag(flags$(), "--constant " + IdeQuoteArg(*opts\constants()))
    Next
  EndIf

  Protected out$ = "", first.i = #True
  ForEach flags$()
    If Not first : out$ + " " : EndIf
    out$ + flags$()
    first = #False
  Next
  ProcedureReturn out$
EndProcedure
