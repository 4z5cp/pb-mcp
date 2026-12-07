; ---------------------------------------------------------------------------
; index_builder.pb - native PureBasic docs index builder (schemaVersion 1).
;
; Builds the docs index JSON directly from an installed PureBasic help tree:
;   - New format (PB 6.50+): Help/Help.zip (DocMaker .txt sources inside zip)
;   - Old format (PB < 6.50, macOS/Linux/unpacked): HTML help directory
;   - Old format (PB < 6.50, Windows): PureBasic.chm via hh.exe -decompile
;
; Also checks index freshness (missing, corrupt/empty, older than help file,
; or built for a different PureBasic version) so MCP calls stay up to date
; automatically without requiring Node.js or tools/.
;
; Source-encoding rule: UTF-8 WITH BOM (see console.pb header).
; ---------------------------------------------------------------------------
EnableExplicit

#IDX_SRC_NONE    = 0
#IDX_SRC_HELPZIP = 1
#IDX_SRC_HTMLDIR = 2
#IDX_SRC_CHM     = 3

#IDX_LOCK_TIMEOUT_MS = 15000

Global gIdxZipReady.i = #False

Structure IdxLibEntryT
  name.s
  lc.s
EndStructure

Structure IdxCmdEntryT
  name.s
  library.s
  sortKey.s
  rawJson.s
  ord.i
EndStructure

Structure IdxRefEntryT
  id.s
  title.s
  file.s
  summary.s
  rawJson.s
EndStructure

Declare.i IdxBuildIndex(SrcKind.i, SrcPath$, PbVersion$, SrcMtime.q, OutPath$, Verbose.i)

; Enable PureBasic's built-in zip archive reader once per process.
Procedure IdxEnsureZip()
  If Not gIdxZipReady
    UseZipPacker()
    gIdxZipReady = #True
  EndIf
EndProcedure

; Format current UTC timestamp as ISO-8601.
Procedure.s IdxIsoUtcNow()
  ProcedureReturn FormatDate("%yyyy-%mm-%ddT%hh:%ii:%ss.000Z", DateUTC())
EndProcedure

; Convert "X.YY" version text to a comparable integer (e.g. "6.50" -> 6050).
Procedure.i IdxVersionScore(Ver$)
  If Ver$ = "" Or Ver$ = "?" Or LCase(Ver$) = "unknown" Or LCase(Ver$) = "none"
    ProcedureReturn 0
  EndIf
  Protected major.i = Val(StringField(Ver$, 1, "."))
  Protected minor.i = Val(StringField(Ver$, 2, "."))
  If major <= 0 And minor <= 0 : ProcedureReturn 0 : EndIf
  ProcedureReturn major * 1000 + minor
EndProcedure

; Ensure parent directories exist before writing OutPath$.
Procedure IdxEnsureParentDir(FilePath$)
  Protected dir$ = GetPathPart(FilePath$)
  If dir$ = "" : ProcedureReturn : EndIf
  If Right(dir$, 1) = #PathSep$ : dir$ = Left(dir$, Len(dir$) - 1) : EndIf
  If dir$ = "" : ProcedureReturn : EndIf
  Protected skip.i = 1
  CompilerIf #PB_Compiler_OS = #PB_OS_Windows
    If Mid(dir$, 2, 1) = ":" : skip = 3 : EndIf
  CompilerEndIf
  Protected i.i, part$
  For i = skip + 1 To Len(dir$)
    If Mid(dir$, i, 1) = #PathSep$
      part$ = Left(dir$, i - 1)
      If FileSize(part$) = -1 : CreateDirectory(part$) : EndIf
    EndIf
  Next
  If FileSize(dir$) = -1 : CreateDirectory(dir$) : EndIf
EndProcedure

; Replace FinalPath$ with TmpPath$ cleanly on all OSes.
Procedure.i IdxAtomicReplace(TmpPath$, FinalPath$)
  If FileSize(TmpPath$) <= 0 : ProcedureReturn #False : EndIf
  If FileSize(FinalPath$) >= 0
    DeleteFile(FinalPath$)
  EndIf
  If RenameFile(TmpPath$, FinalPath$)
    ProcedureReturn #True
  EndIf
  ; Fallback: copy then delete temp file if rename across filesystems fails.
  If CopyFile(TmpPath$, FinalPath$)
    DeleteFile(TmpPath$)
    ProcedureReturn #True
  EndIf
  DeleteFile(TmpPath$)
  ProcedureReturn #False
EndProcedure

; Read a text file as UTF-8 (stripping optional BOM, fallback to Ascii if needed)
; and normalize line endings to LF.
Procedure.s IdxReadTextFile(Path$)
  Protected f.i = ReadFile(#PB_Any, Path$)
  If f = 0 : ProcedureReturn "" : EndIf
  Protected n.i = Lof(f)
  If n <= 0 : CloseFile(f) : ProcedureReturn "" : EndIf
  Protected *buf = AllocateMemory(n + 2)
  If *buf = 0 : CloseFile(f) : ProcedureReturn "" : EndIf
  Protected got.i = ReadData(f, *buf, n)
  CloseFile(f)
  If got <= 0 : FreeMemory(*buf) : ProcedureReturn "" : EndIf

  Protected ofs.i = 0
  If got >= 3 And PeekA(*buf) = $EF And PeekA(*buf + 1) = $BB And PeekA(*buf + 2) = $BF
    ofs = 3
  EndIf
  Protected s$ = PeekS(*buf + ofs, got - ofs, #PB_UTF8 | #PB_ByteLength)
  If s$ = "" And got - ofs > 0
    s$ = PeekS(*buf + ofs, got - ofs, #PB_Ascii | #PB_ByteLength)
  EndIf
  FreeMemory(*buf)
  s$ = ReplaceString(s$, Chr(13) + Chr(10), Chr(10))
  s$ = ReplaceString(s$, Chr(13), Chr(10))
  ProcedureReturn s$
EndProcedure

; Decompress current pack entry into a UTF-8 string with LF line endings.
Procedure.s IdxReadPackEntryUtf8(Pack.i)
  Protected sz.i = PackEntrySize(Pack, #PB_Packer_UncompressedSize)
  If sz <= 0 : ProcedureReturn "" : EndIf
  Protected *buf = AllocateMemory(sz + 2)
  If *buf = 0 : ProcedureReturn "" : EndIf
  Protected got.i = UncompressPackMemory(Pack, *buf, sz)
  If got <= 0 : FreeMemory(*buf) : ProcedureReturn "" : EndIf

  Protected ofs.i = 0
  If got >= 3 And PeekA(*buf) = $EF And PeekA(*buf + 1) = $BB And PeekA(*buf + 2) = $BF
    ofs = 3
  EndIf
  Protected s$ = PeekS(*buf + ofs, got - ofs, #PB_UTF8 | #PB_ByteLength)
  If s$ = "" And got - ofs > 0
    s$ = PeekS(*buf + ofs, got - ofs, #PB_Ascii | #PB_ByteLength)
  EndIf
  FreeMemory(*buf)
  s$ = ReplaceString(s$, Chr(13) + Chr(10), Chr(10))
  s$ = ReplaceString(s$, Chr(13), Chr(10))
  ProcedureReturn s$
EndProcedure

; True if a directory looks like an unpacked PureBasic HTML help root.
Procedure.i IdxIsHtmlDocsDir(Dir$)
  If Dir$ = "" Or FileSize(Dir$) <> -2 : ProcedureReturn #False : EndIf
  If FileSize(PathJoin(Dir$, PathJoin("reference", "commandindex.html"))) >= 0 : ProcedureReturn #True : EndIf
  If FileSize(PathJoin(Dir$, PathJoin("Reference", "commandindex.html"))) >= 0 : ProcedureReturn #True : EndIf
  If FileSize(PathJoin(Dir$, PathJoin("window", "openwindow.html"))) >= 0 : ProcedureReturn #True : EndIf
  If FileSize(PathJoin(Dir$, PathJoin("Window", "openwindow.html"))) >= 0 : ProcedureReturn #True : EndIf
  ProcedureReturn #False
EndProcedure

; Locate help source inside an installed PureBasic home directory.
; Checks Help.zip (6.50+), HTML help folder, and PureBasic.chm (Windows < 6.50).
Procedure.i IdxFindHelpSource(PbHome$, *outKind.Integer, *outPath.String, *outMtime.Quad)
  *outKind\i = #IDX_SRC_NONE
  *outPath\s = ""
  *outMtime\q = 0
  If PbHome$ = "" : ProcedureReturn #False : EndIf

  Protected home$ = PbHome$
  If Right(home$, 1) = #PathSep$ : home$ = Left(home$, Len(home$) - 1) : EndIf

  ; 1. New format: Help/Help.zip
  Protected Dim zipCandidates$(3)
  zipCandidates$(0) = PathJoin(home$, PathJoin("Help", "Help.zip"))
  zipCandidates$(1) = PathJoin(home$, PathJoin("help", "Help.zip"))
  zipCandidates$(2) = PathJoin(home$, PathJoin("Help", "help.zip"))
  zipCandidates$(3) = PathJoin(home$, PathJoin("help", "help.zip"))
  Protected i.i, p$
  For i = 0 To 3
    p$ = zipCandidates$(i)
    If FileSize(p$) > 0
      *outKind\i = #IDX_SRC_HELPZIP
      *outPath\s = p$
      *outMtime\q = GetFileDate(p$, #PB_Date_Modified)
      ProcedureReturn #True
    EndIf
  Next

  ; 2. Old HTML help directory (macOS/Linux < 6.50)
  Protected Dim dirCandidates$(3)
  dirCandidates$(0) = PathJoin(home$, PathJoin("help", "purebasic"))
  dirCandidates$(1) = PathJoin(home$, PathJoin("Help", "PureBasic"))
  dirCandidates$(2) = PathJoin(home$, "help")
  dirCandidates$(3) = PathJoin(home$, "Help")
  Protected ci$
  For i = 0 To 3
    p$ = dirCandidates$(i)
    If IdxIsHtmlDocsDir(p$)
      *outKind\i = #IDX_SRC_HTMLDIR
      *outPath\s = p$
      ci$ = PathJoin(p$, PathJoin("reference", "commandindex.html"))
      If FileSize(ci$) >= 0
        *outMtime\q = GetFileDate(ci$, #PB_Date_Modified)
      Else
        *outMtime\q = GetFileDate(p$, #PB_Date_Modified)
      EndIf
      ProcedureReturn #True
    EndIf
  Next

  ; 3. Old Windows .chm file (Windows < 6.50)
  CompilerIf #PB_Compiler_OS = #PB_OS_Windows
    Protected Dim chmCandidates$(2)
    chmCandidates$(0) = home$ + "\PureBasic.chm"
    chmCandidates$(1) = home$ + "\Help\PureBasic.chm"
    chmCandidates$(2) = home$ + "\help\PureBasic.chm"
    For i = 0 To 2
      p$ = chmCandidates$(i)
      If FileSize(p$) > 0
        *outKind\i = #IDX_SRC_CHM
        *outPath\s = p$
        *outMtime\q = GetFileDate(p$, #PB_Date_Modified)
        ProcedureReturn #True
      EndIf
    Next
  CompilerEndIf

  ProcedureReturn #False
EndProcedure

; Resolve an explicit --source <path> CLI argument to kind + normalized path.
Procedure.i IdxDetectSourceFromPath(InputPath$, *outKind.Integer, *outPath.String, *outMtime.Quad)
  *outKind\i = #IDX_SRC_NONE
  *outPath\s = ""
  *outMtime\q = 0
  If InputPath$ = "" : ProcedureReturn #False : EndIf

  Protected abs$ = ResolvePath(InputPath$)
  Protected sz.q = FileSize(abs$)
  If sz >= 0
    If LCase(Right(abs$, 4)) = ".zip"
      *outKind\i = #IDX_SRC_HELPZIP
      *outPath\s = abs$
      *outMtime\q = GetFileDate(abs$, #PB_Date_Modified)
      ProcedureReturn #True
    ElseIf LCase(Right(abs$, 4)) = ".chm"
      *outKind\i = #IDX_SRC_CHM
      *outPath\s = abs$
      *outMtime\q = GetFileDate(abs$, #PB_Date_Modified)
      ProcedureReturn #True
    EndIf
    ProcedureReturn #False
  EndIf

  If sz = -2
    If IdxIsHtmlDocsDir(abs$)
      *outKind\i = #IDX_SRC_HTMLDIR
      *outPath\s = abs$
      Protected ci$ = PathJoin(abs$, PathJoin("reference", "commandindex.html"))
      If FileSize(ci$) >= 0
        *outMtime\q = GetFileDate(ci$, #PB_Date_Modified)
      Else
        *outMtime\q = GetFileDate(abs$, #PB_Date_Modified)
      EndIf
      ProcedureReturn #True
    EndIf
    If IdxFindHelpSource(abs$, *outKind, *outPath, *outMtime)
      ProcedureReturn #True
    EndIf
    ; Also accept a macOS .app bundle path directly.
    Protected macRes$ = PathJoin(abs$, "Contents/Resources")
    If FileSize(macRes$) = -2
      If IdxFindHelpSource(macRes$, *outKind, *outPath, *outMtime)
        ProcedureReturn #True
      EndIf
    EndIf
  EndIf

  ProcedureReturn #False
EndProcedure

; Return #True when IndexPath$ is missing, invalid, empty, older than SrcMtime,
; or built for a different PureBasic version than ExpectedVer$.
Procedure.i IdxNeedsRebuild(IndexPath$, ExpectedVer$, SrcMtime.q)
  If FileSize(IndexPath$) <= 200 : ProcedureReturn #True : EndIf
  If SrcMtime > 0
    Protected idxMtime.q = GetFileDate(IndexPath$, #PB_Date_Modified)
    If idxMtime > 0 And idxMtime < SrcMtime : ProcedureReturn #True : EndIf
  EndIf

  Protected j.i = LoadJSON(#PB_Any, IndexPath$)
  If j = 0 : ProcedureReturn #True : EndIf

  Protected rebuild.i = #False
  Protected root.i = JSONValue(j)
  Protected cmds.i = GetJSONMember(root, "commands")
  Protected refs.i = GetJSONMember(root, "reference")
  If cmds = 0 Or JSONType(cmds) <> #PB_JSON_Array Or refs = 0 Or JSONType(refs) <> #PB_JSON_Array
    rebuild = #True
  ElseIf JSONArraySize(cmds) = 0
    rebuild = #True
  Else
    Protected idxVer$ = MemberStr(root, "purebasicVersion", "")
    If ExpectedVer$ <> "" And LCase(ExpectedVer$) <> "unknown" And idxVer$ <> ExpectedVer$
      rebuild = #True
    EndIf
  EndIf
  FreeJSON(j)
  ProcedureReturn rebuild
EndProcedure

; Stream frozen schemaVersion 1 JSON to OutPath$ safely via a temp file.
Procedure.i IdxWriteIndexJson(OutPath$, PbVersion$, SourceKind$, SourcePath$, SourceMtime.q,
                              List Libs.IdxLibEntryT(), Map LibCounts.i(),
                              List Cmds.IdxCmdEntryT(), List Refs.IdxRefEntryT())
  IdxEnsureParentDir(OutPath$)
  Protected tmp$ = OutPath$ + ".tmp." + Str(ElapsedMilliseconds())
  Protected fh.i = CreateFile(#PB_Any, tmp$)
  If fh = 0 : ProcedureReturn #False : EndIf

  SortStructuredList(Libs(), #PB_Sort_Ascending, OffsetOf(IdxLibEntryT\lc), #PB_String)
  SortStructuredList(Cmds(), #PB_Sort_Ascending, OffsetOf(IdxCmdEntryT\sortKey), #PB_String)

  Protected ver$ = PbVersion$
  If ver$ = "" : ver$ = "unknown" : EndIf

  WriteString(fh, ~"{\"schemaVersion\":1,\"generatedAt\":" + JsonQ(IdxIsoUtcNow()) +
                  ~",\"purebasicVersion\":" + JsonQ(ver$) +
                  ~",\"source\":{\"kind\":" + JsonQ(SourceKind$) +
                  ~",\"path\":" + JsonQ(SourcePath$) +
                  ~",\"mtime\":" + Str(SourceMtime) + ~"},\"libraries\":{", #PB_UTF8)

  Protected first.i = #True, cnt.i
  ForEach Libs()
    cnt = LibCounts(Libs()\name)
    If Not first : WriteString(fh, ",", #PB_UTF8) : EndIf
    WriteString(fh, JsonQ(Libs()\name) + ~":{\"dir\":" + JsonQ(Libs()\name) +
                    ~",\"commandCount\":" + Str(cnt) + "}", #PB_UTF8)
    first = #False
  Next

  WriteString(fh, ~"},\"commands\":[", #PB_UTF8)
  first = #True
  ForEach Cmds()
    If Not first : WriteString(fh, ",", #PB_UTF8) : EndIf
    WriteString(fh, Cmds()\rawJson, #PB_UTF8)
    first = #False
  Next

  WriteString(fh, ~"],\"reference\":[", #PB_UTF8)
  first = #True
  ForEach Refs()
    If Not first : WriteString(fh, ",", #PB_UTF8) : EndIf
    If Refs()\rawJson <> ""
      WriteString(fh, Refs()\rawJson, #PB_UTF8)
    Else
      WriteString(fh, ~"{\"id\":" + JsonQ(Refs()\id) +
                      ~",\"title\":" + JsonQ(Refs()\title) +
                      ~",\"file\":" + JsonQ(Refs()\file) +
                      ~",\"summary\":" + JsonQ(Refs()\summary) + "}", #PB_UTF8)
    EndIf
    first = #False
  Next

  WriteString(fh, "]}", #PB_UTF8)
  CloseFile(fh)
  ProcedureReturn IdxAtomicReplace(tmp$, OutPath$)
EndProcedure

; ===========================================================================
; New format builder: Help/Help.zip (DocMaker .txt files, PureBasic 6.50+)
; ===========================================================================

Procedure.i IdxIsIdentChar(Ch.i)
  If (Ch >= 'a' And Ch <= 'z') Or (Ch >= 'A' And Ch <= 'Z') Or (Ch >= '0' And Ch <= '9') Or Ch = '_' Or Ch = '$'
    ProcedureReturn #True
  EndIf
  ProcedureReturn #False
EndProcedure

Procedure.i IdxIsConstChar(Ch.i)
  If (Ch >= 'a' And Ch <= 'z') Or (Ch >= 'A' And Ch <= 'Z') Or (Ch >= '0' And Ch <= '9') Or Ch = '_'
    ProcedureReturn #True
  EndIf
  ProcedureReturn #False
EndProcedure

; Check if a directive line equals Target$ (case-insensitive) at a word boundary.
Procedure.i IdxStartsDirective(Line$, Target$)
  Protected n.i = Len(Target$)
  If Len(Line$) < n : ProcedureReturn #False : EndIf
  If LCase(Left(Line$, n)) <> LCase(Target$) : ProcedureReturn #False : EndIf
  If Len(Line$) = n : ProcedureReturn #True : EndIf
  Protected ch.i = Asc(Mid(Line$, n + 1, 1))
  If ch <= 32 Or ch = '"' : ProcedureReturn #True : EndIf
  ProcedureReturn #False
EndProcedure

; Skip spaces and tabs from Pos (1-based).
Procedure.i IdxSkipSpaces(S$, Pos.i)
  Protected n.i = Len(S$)
  While Pos <= n
    Protected ch.i = Asc(Mid(S$, Pos, 1))
    If ch <> 32 And ch <> 9 : Break : EndIf
    Pos + 1
  Wend
  ProcedureReturn Pos
EndProcedure

; Read either a quoted string "..." or a bare token, advancing *Pos\i.
Procedure.s IdxReadArg(S$, *Pos.Integer)
  Protected p.i = IdxSkipSpaces(S$, *Pos\i)
  Protected n.i = Len(S$)
  If p > n : *Pos\i = p : ProcedureReturn "" : EndIf
  If Mid(S$, p, 1) = Chr(34)
    Protected qEnd.i = FindString(S$, Chr(34), p + 1)
    If qEnd > 0
      *Pos\i = qEnd + 1
      ProcedureReturn Mid(S$, p + 1, qEnd - p - 1)
    EndIf
    *Pos\i = n + 1
    ProcedureReturn Mid(S$, p + 1)
  EndIf
  Protected start.i = p
  While p <= n
    Protected ch.i = Asc(Mid(S$, p, 1))
    If Not IdxIsIdentChar(ch) And ch <> '#' : Break : EndIf
    p + 1
  Wend
  *Pos\i = p
  ProcedureReturn Mid(S$, start, p - start)
EndProcedure

; Replace DocMaker inline tags with 1 or 2 arguments (e.g. @ReferenceLink "a" "b").
Procedure.s IdxStripInlineTag(S$, Tag$, TwoArgs.i)
  Protected out$ = "", pos.i = 1, n.i = Len(S$), tagLen.i = Len(Tag$)
  While pos <= n
    Protected hit.i = FindString(S$, Tag$, pos, #PB_String_NoCase)
    If hit = 0
      out$ + Mid(S$, pos)
      Break
    EndIf
    ; Verify boundary after Tag$ so @OS does not match @OSVersion.
    Protected after.i = hit + tagLen
    Protected validBoundary.i = #True
    If after <= n
      Protected ch.i = Asc(Mid(S$, after, 1))
      If ch > 32 And ch <> '"' : validBoundary = #False : EndIf
    EndIf
    If Not validBoundary
      out$ + Mid(S$, pos, after - pos)
      pos = after
      Continue
    EndIf
    out$ + Mid(S$, pos, hit - pos)
    Protected cur.Integer
    cur\i = after
    Protected a1$ = IdxReadArg(S$, @cur)
    Protected rep$ = a1$
    If TwoArgs
      Protected saved.i = cur\i
      Protected nextP.i = IdxSkipSpaces(S$, cur\i)
      If nextP <= n And Mid(S$, nextP, 1) = Chr(34)
        cur\i = nextP
        Protected a2$ = IdxReadArg(S$, @cur)
        If a2$ <> "" : rep$ = a2$ : EndIf
      Else
        cur\i = saved
      EndIf
    EndIf
    out$ + rep$
    pos = cur\i
  Wend
  ProcedureReturn out$
EndProcedure

; Clean all DocMaker inline markup into plain text suitable for MCP output.
Procedure.s IdxCleanDocMaker(S$)
  If S$ = "" : ProcedureReturn "" : EndIf
  Protected out$ = S$

  ; Remove structural inline formatting wrappers first.
  Protected Dim loneTags$(11)
  loneTags$(0) = "@EndFixedFont" : loneTags$(1) = "@FixedFont"
  loneTags$(2) = "@EndIndent"    : loneTags$(3) = "@Indent"
  loneTags$(4) = "@EndCode"      : loneTags$(5) = "@Code"
  loneTags$(6) = "@EndOS"        : loneTags$(7) = "@OS"
  loneTags$(8) = "@NoReturnValue": loneTags$(9) = "@NoParameters"
  loneTags$(10) = "@EndBold"     : loneTags$(11) = "@EndItalic"
  Protected i.i
  For i = 0 To 11
    out$ = ReplaceString(out$, loneTags$(i), "", #PB_String_NoCase)
  Next

  ; @Linebreak -> newline
  out$ = ReplaceString(out$, "@Linebreak", Chr(10), #PB_String_NoCase)

  ; Two-argument link tags -> visible label
  out$ = IdxStripInlineTag(out$, "@ReferenceLink", #True)
  out$ = IdxStripInlineTag(out$, "@LibraryLink", #True)
  out$ = IdxStripInlineTag(out$, "@InternetLink", #True)
  out$ = IdxStripInlineTag(out$, "@Link", #True)

  ; Single-argument formatting/link tags -> inner text
  out$ = IdxStripInlineTag(out$, "@FastLink", #False)
  out$ = IdxStripInlineTag(out$, "@Keyword", #False)
  out$ = IdxStripInlineTag(out$, "@Bold", #False)
  out$ = IdxStripInlineTag(out$, "@Italic", #False)
  out$ = IdxStripInlineTag(out$, "@Underline", #False)
  out$ = IdxStripInlineTag(out$, "@Green", #False)
  out$ = IdxStripInlineTag(out$, "@Red", #False)
  out$ = IdxStripInlineTag(out$, "@Blue", #False)
  out$ = IdxStripInlineTag(out$, "@Orange", #False)
  out$ = IdxStripInlineTag(out$, "@FunctionColor", #False)
  out$ = IdxStripInlineTag(out$, "@ConstantColor", #False)

  ; @@CommandName -> CommandName() (avoid duplicating () if already present)
  Protected res$ = "", pos.i = 1, n.i = Len(out$), hit.i, j.i
  While pos <= n
    hit = FindString(out$, "@@", pos)
    If hit = 0
      res$ + Mid(out$, pos)
      Break
    EndIf
    res$ + Mid(out$, pos, hit - pos)
    j = hit + 2
    While j <= n And IdxIsIdentChar(Asc(Mid(out$, j, 1)))
      j + 1
    Wend
    If j > hit + 2
      res$ + Mid(out$, hit + 2, j - hit - 2)
      If j > n Or Mid(out$, j, 1) <> "("
        res$ + "()"
      EndIf
      pos = j
    Else
      res$ + "@@"
      pos = hit + 2
    EndIf
  Wend
  out$ = res$

  ; @#ConstName -> #ConstName
  res$ = "" : pos = 1 : n = Len(out$)
  While pos <= n
    hit = FindString(out$, "@#", pos)
    If hit = 0
      res$ + Mid(out$, pos)
      Break
    EndIf
    res$ + Mid(out$, pos, hit - pos) + "#"
    pos = hit + 2
  Wend

  ProcedureReturn HtmlTrimAll(HtmlCleanText(res$))
EndProcedure

; Extract the command name from "@Function Result.f(.d) = Abs(Number.f(.d))".
; Split on "=" FIRST so parenthesized return types like ".f(.d)" are skipped.
Procedure.s IdxExtractFnName(SyntaxLine$)
  Protected s$ = Trim(SyntaxLine$)
  Protected eq.i = FindString(s$, "=")
  If eq > 0 : s$ = Trim(Mid(s$, eq + 1)) : EndIf
  Protected paren.i = FindString(s$, "(")
  If paren > 0 : s$ = Trim(Left(s$, paren - 1)) : EndIf
  ProcedureReturn s$
EndProcedure

; Normalize one OSSpecificFunctions.txt tag into the frozen os[] token.
Procedure.s IdxNormalizeOsToken(Tag$)
  Select LCase(Trim(Tag$))
    Case "windows", "windowsopengl" : ProcedureReturn "Windows"
    Case "linux"                    : ProcedureReturn "Linux"
    Case "macos", "osx"             : ProcedureReturn "MacOS"
    Case "all"                      : ProcedureReturn "All"
  EndSelect
  ProcedureReturn Trim(Tag$)
EndProcedure

; Parse OSSpecificFunctions.txt into OsMap$("lowercase_fn") = "Windows,Linux".
Procedure IdxParseOsSpecific(Txt$, Map OsMap$())
  ClearMap(OsMap$())
  Protected total.i = CountString(Txt$, Chr(10)) + 1, i.i
  For i = 1 To total
    Protected line$ = Trim(StringField(Txt$, i, Chr(10)))
    If line$ = "" Or Left(line$, 1) = ";" Or Left(line$, 1) = "#" : Continue : EndIf
    Protected colon.i = FindString(line$, ":")
    If colon <= 1 : Continue : EndIf
    Protected fn$ = LCase(Trim(Left(line$, colon - 1)))
    Protected rest$ = Trim(Mid(line$, colon + 1))
    Protected dash.i = FindString(rest$, " - ")
    If dash > 0 : rest$ = Trim(Left(rest$, dash - 1)) : EndIf
    Protected norm$ = "", nTags.i = CountString(rest$, ",") + 1, k.i, tag$
    For k = 1 To nTags
      tag$ = IdxNormalizeOsToken(StringField(rest$, k, ","))
      If tag$ = "" : Continue : EndIf
      If FindString("," + norm$ + ",", "," + tag$ + ",") = 0
        If norm$ <> "" : norm$ + "," : EndIf
        norm$ + tag$
      EndIf
    Next
    If fn$ <> "" And norm$ <> ""
      OsMap$(fn$) = norm$
    EndIf
  Next
EndProcedure

; Scan raw DocMaker text for @#PB_... constants and record constant reference hits.
Procedure IdxHarvestConstants(RawTxt$, TargetFile$, Label$, Map UsedRefKeys.i(), List ConstRefs.IdxRefEntryT())
  Protected n.i = Len(RawTxt$), pos.i = 1, hit.i, j.i
  While pos <= n
    hit = FindString(RawTxt$, "@#", pos)
    If hit = 0 : Break : EndIf
    j = hit + 2
    While j <= n And IdxIsConstChar(Asc(Mid(RawTxt$, j, 1)))
      j + 1
    Wend
    If j > hit + 2
      Protected name$ = "#" + Mid(RawTxt$, hit + 2, j - hit - 2)
      Protected key$ = LCase(name$)
      If Not FindMapElement(UsedRefKeys(), key$)
        UsedRefKeys(key$) = #True
        Protected summary$ = "PureBasic constant"
        If Label$ <> "" : summary$ + " - see " + Label$ : EndIf
        AddElement(ConstRefs())
        ConstRefs()\id = key$
        ConstRefs()\title = name$
        ConstRefs()\file = TargetFile$
        ConstRefs()\summary = summary$
        ConstRefs()\rawJson = ~"{\"id\":" + JsonQ(key$) +
                              ~",\"title\":" + JsonQ(name$) +
                              ~",\"file\":" + JsonQ(TargetFile$) +
                              ~",\"summary\":" + JsonQ(summary$) + "}"
      EndIf
      pos = j
    Else
      pos = hit + 2
    EndIf
  Wend
EndProcedure

; Emit one parsed DocMaker command into Cmds() and harvest its @# constants.
Procedure IdxEmitDocMakerCommand(Lib$, Name$, List Syntax$(), DescRaw$,
                                 List ParamNames$(), List ParamDescs$(),
                                 RetRaw$, RemRaw$, ExRaw$, SeeRaw$, CmdRawBlock$,
                                 Map OsMap$(), List Cmds.IdxCmdEntryT(), Map CmdNames.i(),
                                 Map UsedRefKeys.i(), List ConstRefs.IdxRefEntryT())
  If Name$ = "" : ProcedureReturn : EndIf
  Protected libLc$ = LCase(Lib$)
  Protected nameLc$ = LCase(Name$)
  Protected relFile$ = libLc$ + "/" + nameLc$ + ".html"

  Protected desc$ = IdxCleanDocMaker(DescRaw$)
  Protected ret$ = IdxCleanDocMaker(RetRaw$)
  Protected rem$ = IdxCleanDocMaker(RemRaw$)
  Protected ex$ = Trim(ExRaw$, Chr(10))

  ; Extract SeeAlso names (from @@Cmd or comma-separated tokens).
  Protected NewList seeAlso$()
  Protected cleanSee$ = ReplaceString(SeeRaw$, "@@", "")
  cleanSee$ = ReplaceString(cleanSee$, Chr(10), ",")
  Protected nSee.i = CountString(cleanSee$, ",") + 1, k.i, item$, dup.i
  For k = 1 To nSee
    item$ = Trim(StringField(cleanSee$, k, ","))
    If Right(item$, 2) = "()" : item$ = Trim(Left(item$, Len(item$) - 2)) : EndIf
    If item$ <> ""
      dup = #False
      ForEach seeAlso$()
        If LCase(seeAlso$()) = LCase(item$) : dup = #True : Break : EndIf
      Next
      If Not dup
        AddElement(seeAlso$())
        seeAlso$() = item$
      EndIf
    EndIf
  Next

  ; OS list from OSSpecificFunctions.txt, defaulting to ["All"].
  Protected osStr$ = OsMap$(nameLc$)
  If osStr$ = "" : osStr$ = "All" : EndIf

  Protected out$ = ~"{\"name\":" + JsonQ(Name$) +
                   ~",\"library\":" + JsonQ(libLc$) +
                   ~",\"file\":" + JsonQ(relFile$) +
                   ~",\"syntax\":["
  Protected first.i = #True
  ForEach Syntax$()
    If Not first : out$ + "," : EndIf
    out$ + JsonQ(Syntax$())
    first = #False
  Next
  out$ + ~"],\"description\":" + JsonQ(desc$) + ~",\"parameters\":["

  first = #True
  Protected pIdx.i = 0
  ResetList(ParamNames$())
  ResetList(ParamDescs$())
  While NextElement(ParamNames$()) And NextElement(ParamDescs$())
    If Not first : out$ + "," : EndIf
    out$ + ~"{\"name\":" + JsonQ(ParamNames$()) +
           ~",\"description\":" + JsonQ(IdxCleanDocMaker(ParamDescs$())) + "}"
    first = #False
    pIdx + 1
  Wend

  out$ + ~"],\"returnValue\":" + JsonQ(ret$) +
         ~",\"remarks\":" + JsonQ(rem$) +
         ~",\"example\":" + JsonQ(ex$) +
         ~",\"os\":["
  Protected nOs.i = CountString(osStr$, ",") + 1
  For k = 1 To nOs
    If k > 1 : out$ + "," : EndIf
    out$ + JsonQ(Trim(StringField(osStr$, k, ",")))
  Next
  out$ + ~"],\"seeAlso\":["
  first = #True
  ForEach seeAlso$()
    If Not first : out$ + "," : EndIf
    out$ + JsonQ(seeAlso$())
    first = #False
  Next
  out$ + "]}"

  AddElement(Cmds())
  Cmds()\name = Name$
  Cmds()\library = libLc$
  Cmds()\ord = ListSize(Cmds()) - 1
  Cmds()\sortKey = libLc$ + Chr(1) + nameLc$ + Chr(1) + RSet(Str(Cmds()\ord), 8, "0")
  Cmds()\rawJson = out$
  CmdNames(nameLc$) = #True

  IdxHarvestConstants(CmdRawBlock$, relFile$, Name$, UsedRefKeys(), ConstRefs())
EndProcedure

; Parse one DocMaker library .txt file (e.g. English/Array.txt).
Procedure IdxParseDocMakerLib(Lib$, Txt$, Map OsMap$(), List Cmds.IdxCmdEntryT(), Map CmdNames.i(),
                              Map UsedRefKeys.i(), List ConstRefs.IdxRefEntryT(), *cmdAdded.Integer)
  Protected total.i = CountString(Txt$, Chr(10)) + 1, i.i
  Protected inCode.i = #False
  Protected inCmd.i = #False
  Protected sec.i = 0 ; 0=none 1=syn 2=desc 3=param 4=ret 5=rem 6=ex 7=see
  Protected curName$ = ""
  Protected NewList curSyn$()
  Protected curDesc$ = "", curRet$ = "", curRem$ = "", curEx$ = "", curSee$ = ""
  Protected NewList pNames$()
  Protected NewList pDescs$()
  Protected curParam$ = "", rawBlock$ = ""

  For i = 1 To total
    Protected rawLine$ = StringField(Txt$, i, Chr(10))
    Protected trim$ = Trim(rawLine$)

    If inCode
      If LCase(trim$) = "@endcode"
        inCode = #False
        If sec = 2 : curDesc$ + Chr(10)
        ElseIf sec = 3 : curParam$ + Chr(10)
        ElseIf sec = 4 : curRet$ + Chr(10)
        ElseIf sec = 5 : curRem$ + Chr(10)
        EndIf
      Else
        rawBlock$ + rawLine$ + Chr(10)
        If sec = 6
          If curEx$ <> "" : curEx$ + Chr(10) : EndIf
          curEx$ + rawLine$
        ElseIf sec = 2
          curDesc$ + rawLine$ + Chr(10)
        ElseIf sec = 3
          curParam$ + rawLine$ + Chr(10)
        ElseIf sec = 4
          curRet$ + rawLine$ + Chr(10)
        ElseIf sec = 5
          curRem$ + rawLine$ + Chr(10)
        EndIf
      EndIf
      Continue
    EndIf

    If trim$ = ""
      If inCmd
        If sec = 2 : curDesc$ + Chr(10)
        ElseIf sec = 3 : curParam$ + Chr(10)
        ElseIf sec = 4 : curRet$ + Chr(10)
        ElseIf sec = 5 : curRem$ + Chr(10)
        ElseIf sec = 6 And curEx$ <> "" : curEx$ + Chr(10)
        EndIf
      EndIf
      Continue
    EndIf

    ; Comments outside @Code are DocMaker comments (ignore them cleanly).
    If Left(trim$, 1) = ";"
      Continue
    EndIf

    If LCase(trim$) = "@code"
      inCode = #True
      Continue
    EndIf

    If IdxStartsDirective(trim$, "@Function")
      Protected synText$ = Trim(Mid(trim$, 10))
      If inCmd And sec <> 1
        ; Flush previous command before starting the next @Function.
        If ListSize(pNames$()) > 0 And LastElement(pDescs$())
          pDescs$() = curParam$
        EndIf
        IdxEmitDocMakerCommand(Lib$, curName$, curSyn$(), curDesc$, pNames$(), pDescs$(),
                               curRet$, curRem$, curEx$, curSee$, rawBlock$,
                               OsMap$(), Cmds(), CmdNames(), UsedRefKeys(), ConstRefs())
        *cmdAdded\i + 1
        inCmd = #False
      EndIf
      If Not inCmd
        inCmd = #True
        sec = 1
        curName$ = IdxExtractFnName(synText$)
        ClearList(curSyn$())
        curDesc$ = "" : curRet$ = "" : curRem$ = "" : curEx$ = "" : curSee$ = ""
        ClearList(pNames$()) : ClearList(pDescs$())
        curParam$ = "" : rawBlock$ = ""
      EndIf
      AddElement(curSyn$()) : curSyn$() = synText$
      rawBlock$ + rawLine$ + Chr(10)
      Continue
    EndIf

    If Not inCmd : Continue : EndIf

    If IdxStartsDirective(trim$, "@Description")
      sec = 2
      Protected dInline$ = Trim(Mid(trim$, 13))
      If dInline$ <> "" : curDesc$ + dInline$ + Chr(10) : EndIf
      rawBlock$ + rawLine$ + Chr(10)
    ElseIf IdxStartsDirective(trim$, "@Parameter")
      If ListSize(pNames$()) > 0 And LastElement(pDescs$())
        pDescs$() = curParam$
      EndIf
      sec = 3
      Protected pCur.Integer : pCur\i = 11
      AddElement(pNames$()) : pNames$() = IdxReadArg(trim$, @pCur)
      AddElement(pDescs$()) : pDescs$() = ""
      curParam$ = ""
      rawBlock$ + rawLine$ + Chr(10)
    ElseIf IdxStartsDirective(trim$, "@OptionalParameter")
      If ListSize(pNames$()) > 0 And LastElement(pDescs$())
        pDescs$() = curParam$
      EndIf
      sec = 3
      Protected opCur.Integer : opCur\i = 19
      AddElement(pNames$()) : pNames$() = IdxReadArg(trim$, @opCur) + " (optional)"
      AddElement(pDescs$()) : pDescs$() = ""
      curParam$ = ""
      rawBlock$ + rawLine$ + Chr(10)
    ElseIf IdxStartsDirective(trim$, "@NoParameters")
      sec = 0
    ElseIf IdxStartsDirective(trim$, "@ReturnValue")
      sec = 4
      Protected rInline$ = Trim(Mid(trim$, 13))
      If rInline$ <> "" : curRet$ + rInline$ + Chr(10) : EndIf
      rawBlock$ + rawLine$ + Chr(10)
    ElseIf IdxStartsDirective(trim$, "@NoReturnValue")
      sec = 0
    ElseIf IdxStartsDirective(trim$, "@Remarks")
      sec = 5
      rawBlock$ + rawLine$ + Chr(10)
    ElseIf IdxStartsDirective(trim$, "@ExampleFile") Or IdxStartsDirective(trim$, "@Image") Or
           IdxStartsDirective(trim$, "@SupportedOS") Or IdxStartsDirective(trim$, "@Callback") Or
           IdxStartsDirective(trim$, "@Library") Or IdxStartsDirective(trim$, "@Overview") Or
           IdxStartsDirective(trim$, "@CommandList") Or IdxStartsDirective(trim$, "@Section")
      sec = 0
    ElseIf IdxStartsDirective(trim$, "@Example")
      sec = 6
      rawBlock$ + rawLine$ + Chr(10)
    ElseIf IdxStartsDirective(trim$, "@SeeAlso")
      sec = 7
      Protected sInline$ = Trim(Mid(trim$, 9))
      If sInline$ <> "" : curSee$ + sInline$ + "," : EndIf
      rawBlock$ + rawLine$ + Chr(10)
    ElseIf IdxStartsDirective(trim$, "@FixedFont") Or IdxStartsDirective(trim$, "@EndFixedFont") Or
           IdxStartsDirective(trim$, "@Indent") Or IdxStartsDirective(trim$, "@EndIndent") Or
           IdxStartsDirective(trim$, "@OS") Or IdxStartsDirective(trim$, "@EndOS")
      ; Formatting wrappers: skip the directive line itself, stay in current section.
      Continue
    Else
      rawBlock$ + rawLine$ + Chr(10)
      Select sec
        Case 2 : curDesc$ + rawLine$ + Chr(10)
        Case 3 : curParam$ + rawLine$ + Chr(10)
        Case 4 : curRet$ + rawLine$ + Chr(10)
        Case 5 : curRem$ + rawLine$ + Chr(10)
        Case 6
          If curEx$ <> "" : curEx$ + Chr(10) : EndIf
          curEx$ + rawLine$
        Case 7 : curSee$ + trim$ + ","
      EndSelect
    EndIf
  Next

  If inCmd
    If ListSize(pNames$()) > 0 And LastElement(pDescs$())
      pDescs$() = curParam$
    EndIf
    IdxEmitDocMakerCommand(Lib$, curName$, curSyn$(), curDesc$, pNames$(), pDescs$(),
                           curRet$, curRem$, curEx$, curSee$, rawBlock$,
                           OsMap$(), Cmds(), CmdNames(), UsedRefKeys(), ConstRefs())
    *cmdAdded\i + 1
  EndIf
EndProcedure

; Parse one DocMaker reference .txt page (e.g. English/Reference/enumerations.txt).
Procedure IdxParseDocMakerRef(RefId$, Txt$, Map CmdNames.i(), Map UsedRefKeys.i(),
                              List Refs.IdxRefEntryT(), List KwRefs.IdxRefEntryT(), List ConstRefs.IdxRefEntryT())
  Protected idLc$ = LCase(RefId$)
  Protected relFile$ = "reference/" + idLc$ + ".html"
  Protected total.i = CountString(Txt$, Chr(10)) + 1, i.i
  Protected title$ = "", summary$ = "", descBuf$ = ""
  Protected sec.i = 0 ; 0=other 1=syntax 2=description
  Protected inCode.i = #False
  Protected NewList kws$()

  For i = 1 To total
    Protected rawLine$ = StringField(Txt$, i, Chr(10))
    Protected trim$ = Trim(rawLine$)
    If trim$ = ""
      If sec = 2 And Trim(descBuf$) <> "" And summary$ = ""
        summary$ = IdxCleanDocMaker(descBuf$)
        summary$ = ReplaceString(summary$, Chr(10), " ")
        If Len(summary$) > 300 : summary$ = Left(summary$, 300) : EndIf
      EndIf
      Continue
    EndIf
    If inCode
      If LCase(trim$) = "@endcode" : inCode = #False : EndIf
      Continue
    EndIf
    If Left(trim$, 1) = ";" : Continue : EndIf
    If LCase(trim$) = "@code" : inCode = #True : Continue : EndIf

    If IdxStartsDirective(trim$, "@Title")
      If title$ = "" : title$ = IdxCleanDocMaker(Trim(Mid(trim$, 7))) : EndIf
      sec = 0
    ElseIf IdxStartsDirective(trim$, "@Syntax")
      sec = 1
    ElseIf IdxStartsDirective(trim$, "@Description")
      sec = 2
      Protected dRest$ = Trim(Mid(trim$, 13))
      If dRest$ <> "" : descBuf$ + dRest$ + " " : EndIf
    ElseIf Left(trim$, 1) = "@" And Not IdxStartsDirective(trim$, "@Keyword") And
           Not IdxStartsDirective(trim$, "@#") And Not IdxStartsDirective(trim$, "@@") And
           Not IdxStartsDirective(trim$, "@ReferenceLink") And Not IdxStartsDirective(trim$, "@LibraryLink") And
           Not IdxStartsDirective(trim$, "@Bold") And Not IdxStartsDirective(trim$, "@FixedFont") And
           Not IdxStartsDirective(trim$, "@EndFixedFont") And Not IdxStartsDirective(trim$, "@Indent") And
           Not IdxStartsDirective(trim$, "@EndIndent")
      If sec = 2 And Trim(descBuf$) <> "" And summary$ = ""
        summary$ = IdxCleanDocMaker(descBuf$)
        summary$ = ReplaceString(summary$, Chr(10), " ")
        If Len(summary$) > 300 : summary$ = Left(summary$, 300) : EndIf
      EndIf
      sec = 0
    Else
      If sec = 2 And summary$ = ""
        descBuf$ + rawLine$ + " "
      EndIf
      If sec = 1
        ; Extract @Keyword symbols from @Syntax blocks for keyword search hits.
        Protected kpos.i = 1, klen.i = Len(rawLine$), khit.i
        While kpos <= klen
          khit = FindString(rawLine$, "@Keyword", kpos, #PB_String_NoCase)
          If khit = 0 : Break : EndIf
          Protected kcur.Integer : kcur\i = khit + 8
          Protected kw$ = IdxReadArg(rawLine$, @kcur)
          If kw$ <> "" And IdxIsIdentChar(Asc(Left(kw$, 1)))
            AddElement(kws$()) : kws$() = kw$
          EndIf
          kpos = kcur\i
        Wend
      EndIf
    EndIf
  Next

  If summary$ = "" And Trim(descBuf$) <> ""
    summary$ = IdxCleanDocMaker(descBuf$)
    summary$ = ReplaceString(summary$, Chr(10), " ")
    If Len(summary$) > 300 : summary$ = Left(summary$, 300) : EndIf
  EndIf
  If title$ = "" : title$ = RefId$ : EndIf

  UsedRefKeys(LCase(title$)) = #True
  UsedRefKeys(idLc$) = #True

  AddElement(Refs())
  Refs()\id = idLc$
  Refs()\title = title$
  Refs()\file = relFile$
  Refs()\summary = summary$

  ForEach kws$()
    Protected key$ = LCase(kws$())
    If key$ = LCase(title$) Or FindMapElement(UsedRefKeys(), key$) Or FindMapElement(CmdNames(), key$)
      Continue
    EndIf
    UsedRefKeys(key$) = #True
    Protected ksum$ = "PureBasic keyword - see " + title$
    AddElement(KwRefs())
    KwRefs()\id = key$
    KwRefs()\title = kws$()
    KwRefs()\file = relFile$
    KwRefs()\summary = ksum$
  Next

  IdxHarvestConstants(Txt$, relFile$, title$, UsedRefKeys(), ConstRefs())
EndProcedure

; Build docs index JSON from a PB 6.50+ Help.zip archive.
Procedure.i IdxBuildFromHelpZip(ZipPath$, PbVersion$, SrcMtime.q, OutPath$, Verbose.i)
  IdxEnsureZip()
  Protected pack.i = OpenPack(#PB_Any, ZipPath$, #PB_PackerPlugin_Zip)
  If pack = 0
    If Verbose : ConsoleError("pbmcp: cannot open Help.zip: " + ZipPath$) : EndIf
    ProcedureReturn #False
  EndIf

  Protected osTxt$ = ""
  If ExaminePack(pack)
    While NextPackEntry(pack)
      If PackEntryType(pack) = #PB_Packer_File
        Protected eName$ = ReplaceString(PackEntryName(pack), "\", "/")
        If LCase(eName$) = "osspecificfunctions.txt"
          osTxt$ = IdxReadPackEntryUtf8(pack)
          Break
        EndIf
      EndIf
    Wend
  EndIf

  Protected NewMap osMap$()
  If osTxt$ <> "" : IdxParseOsSpecific(osTxt$, osMap$()) : EndIf

  Protected NewList libFiles$()
  Protected NewList refFiles$()
  If ExaminePack(pack)
    While NextPackEntry(pack)
      If PackEntryType(pack) = #PB_Packer_File
        Protected p$ = ReplaceString(PackEntryName(pack), "\", "/")
        Protected lc$ = LCase(p$)
        If Left(lc$, 8) = "english/" And Right(lc$, 4) = ".txt"
          Protected rest$ = Mid(p$, 9)
          If FindString(rest$, "/") = 0
            AddElement(libFiles$()) : libFiles$() = p$
          ElseIf Left(LCase(rest$), 10) = "reference/" And FindString(Mid(rest$, 11), "/") = 0
            AddElement(refFiles$()) : refFiles$() = p$
          EndIf
        EndIf
      EndIf
    Wend
  EndIf

  ; Sort entry lists so libraries and references are built deterministically.
  SortList(libFiles$(), #PB_Sort_Ascending | #PB_Sort_NoCase)
  SortList(refFiles$(), #PB_Sort_Ascending | #PB_Sort_NoCase)

  Protected NewList libs.IdxLibEntryT()
  Protected NewMap libCounts.i()
  Protected NewList cmds.IdxCmdEntryT()
  Protected NewMap cmdNames.i()
  Protected NewMap usedRefKeys.i()
  Protected NewList refs.IdxRefEntryT()
  Protected NewList constRefs.IdxRefEntryT()
  Protected NewList kwRefs.IdxRefEntryT()

  ; Read pack entries into maps first, then parse in deterministic sorted order.
  Protected NewMap libTexts$()
  Protected NewMap refTexts$()
  If ExaminePack(pack)
    While NextPackEntry(pack)
      If PackEntryType(pack) = #PB_Packer_File
        Protected pn$ = ReplaceString(PackEntryName(pack), "\", "/")
        Protected plc$ = LCase(pn$)
        If Left(plc$, 8) = "english/" And Right(plc$, 4) = ".txt"
          Protected pr$ = Mid(pn$, 9)
          If FindString(pr$, "/") = 0
            libTexts$(pn$) = IdxReadPackEntryUtf8(pack)
          ElseIf Left(LCase(pr$), 10) = "reference/" And FindString(Mid(pr$, 11), "/") = 0
            refTexts$(pn$) = IdxReadPackEntryUtf8(pack)
          EndIf
        EndIf
      EndIf
    Wend
  EndIf
  ClosePack(pack)

  ForEach libFiles$()
    Protected fn$ = GetFilePart(libFiles$())
    Protected libName$ = Left(fn$, Len(fn$) - 4)
    Protected added.Integer : added\i = 0
    IdxParseDocMakerLib(libName$, libTexts$(libFiles$()), osMap$(), cmds(), cmdNames(), usedRefKeys(), constRefs(), @added)
    If added\i > 0
      Protected libLc$ = LCase(libName$)
      AddElement(libs())
      libs()\name = libLc$
      libs()\lc = libLc$
      libCounts(libLc$) = libCounts(libLc$) + added\i
    EndIf
  Next

  ForEach refFiles$()
    Protected rfn$ = GetFilePart(refFiles$())
    Protected refId$ = Left(rfn$, Len(rfn$) - 4)
    IdxParseDocMakerRef(refId$, refTexts$(refFiles$()), cmdNames(), usedRefKeys(), refs(), kwRefs(), constRefs())
  Next

  ForEach constRefs()
    AddElement(refs())
    refs() = constRefs()
  Next
  ForEach kwRefs()
    AddElement(refs())
    refs() = kwRefs()
  Next

  If ListSize(cmds()) = 0
    If Verbose : ConsoleError("pbmcp: no commands parsed from Help.zip: " + ZipPath$) : EndIf
    ProcedureReturn #False
  EndIf

  Protected ok.i = IdxWriteIndexJson(OutPath$, PbVersion$, "help-zip", ZipPath$, SrcMtime, libs(), libCounts(), cmds(), refs())
  If Verbose And ok
    PrintN("Indexed " + Str(ListSize(cmds())) + " commands, " + Str(ListSize(refs())) + " reference entries from " + ZipPath$ + " -> " + OutPath$)
  EndIf
  ProcedureReturn ok
EndProcedure

; ===========================================================================
; Old format builder: HTML help directory & Windows .chm
; ===========================================================================

Procedure.i IdxIsSkippedHtmlDir(Name$)
  If Left(Name$, 1) = "." Or Left(Name$, 1) = "#" Or Left(Name$, 1) = "$" : ProcedureReturn #True : EndIf
  Select LCase(Name$)
    Case "helppictures", "examples", "mainguide", "catalogs", "residents", "sdk",
         "subsystems", "themes", "purelibraries", "compilers", "images"
      ProcedureReturn #True
  EndSelect
  ProcedureReturn #False
EndProcedure

; Strip all HTML tags from a snippet, keeping <br> as newline and decoding entities.
Procedure.s IdxHtmlText(Snippet$)
  Protected s$ = Snippet$, out$ = "", pos.i = 1, n.i = Len(s$), lt.i, gt.i, tag$
  While pos <= n
    lt = FindString(s$, "<", pos)
    If lt = 0
      out$ + Mid(s$, pos)
      Break
    EndIf
    If lt > pos : out$ + Mid(s$, pos, lt - pos) : EndIf
    gt = FindString(s$, ">", lt + 1)
    If gt = 0 : Break : EndIf
    tag$ = LCase(Trim(Mid(s$, lt + 1, gt - lt - 1)))
    If Left(tag$, 2) = "br"
      out$ + Chr(10)
    Else
      out$ + " "
    EndIf
    pos = gt + 1
  Wend
  ProcedureReturn HtmlDecodeEntities(out$)
EndProcedure

; Parse one reference HTML page for title, summary, and Syntax keyword aliases.
Procedure IdxParseHtmlReference(RefPath$, FileName$, Map UsedRefKeys.i(), Map CmdNames.i(),
                                List Refs.IdxRefEntryT(), List KwRefs.IdxRefEntryT())
  Protected html$ = IdxReadTextFile(RefPath$)
  If html$ = "" : ProcedureReturn : EndIf
  Protected id$ = FileName$
  If LCase(Right(id$, 5)) = ".html" : id$ = Left(id$, Len(id$) - 5) : EndIf

  Protected title$ = ""
  Protected reTitle.i = CreateRegularExpression(#PB_Any, "<title[^>]*>(.*?)</title>", #PB_RegularExpression_NoCase | #PB_RegularExpression_DotAll)
  If reTitle
    If ExamineRegularExpression(reTitle, html$) And NextRegularExpressionMatch(reTitle)
      title$ = HtmlTrimAll(IdxHtmlText(RegularExpressionGroup(reTitle, 1)))
    EndIf
    FreeRegularExpression(reTitle)
  EndIf
  If LCase(Left(title$, 9)) = "purebasic"
    Protected tail$ = HtmlTrimAll(Mid(title$, 10))
    If Left(tail$, 1) = "-" : title$ = HtmlTrimAll(Mid(tail$, 2)) : EndIf
  EndIf
  If title$ = "" : title$ = FileName$ : EndIf

  Protected summary$ = ""
  Protected cleanHtml$ = ReplaceString(html$, "<br>", "", #PB_String_NoCase)
  cleanHtml$ = ReplaceString(cleanHtml$, "<br/>", "", #PB_String_NoCase)
  cleanHtml$ = ReplaceString(cleanHtml$, "<br />", "", #PB_String_NoCase)
  Protected rePara.i = CreateRegularExpression(#PB_Any, "<p(?:\s[^>]*)?>(.*?)</p>", #PB_RegularExpression_NoCase | #PB_RegularExpression_DotAll)
  If rePara
    If ExamineRegularExpression(rePara, cleanHtml$)
      While NextRegularExpressionMatch(rePara)
        Protected pTxt$ = IdxHtmlText(RegularExpressionGroup(rePara, 1))
        If Len(HtmlTrimAll(pTxt$)) > 40
          summary$ = ReplaceString(HtmlCleanText(pTxt$), Chr(10), " ")
          If Len(summary$) > 300 : summary$ = Left(summary$, 300) : EndIf
          Break
        EndIf
      Wend
    EndIf
    FreeRegularExpression(rePara)
  EndIf

  Protected relFile$ = "reference/" + LCase(FileName$)
  UsedRefKeys(LCase(title$)) = #True
  UsedRefKeys(LCase(id$)) = #True

  AddElement(Refs())
  Refs()\id = id$
  Refs()\title = title$
  Refs()\file = relFile$
  Refs()\summary = summary$

  ; Harvest keywords inside Syntax blocks (#3A3966 online, #006666 classic CHM/local HTML).
  Protected reSyn.i = CreateRegularExpression(#PB_Any, ~"<b(?:\\s[^>]*)?>\\s*Syntax\\s*</b>(.*?)(?:<b(?:\\s[^>]*)?>(?!<font)|$)", #PB_RegularExpression_NoCase | #PB_RegularExpression_DotAll)
  Protected reKw.i = CreateRegularExpression(#PB_Any, ~"color\\s*=\\s*\"?#(?:3A3966|006666)\"?>([A-Za-z][A-Za-z0-9_]*)<", #PB_RegularExpression_NoCase)
  If reSyn And reKw
    If ExamineRegularExpression(reSyn, html$)
      While NextRegularExpressionMatch(reSyn)
        Protected synBlock$ = RegularExpressionGroup(reSyn, 1)
        If ExamineRegularExpression(reKw, synBlock$)
          While NextRegularExpressionMatch(reKw)
            Protected kw$ = RegularExpressionGroup(reKw, 1)
            Protected kwLc$ = LCase(kw$)
            If kwLc$ = LCase(title$) Or FindMapElement(UsedRefKeys(), kwLc$) Or FindMapElement(CmdNames(), kwLc$)
              Continue
            EndIf
            UsedRefKeys(kwLc$) = #True
            AddElement(KwRefs())
            KwRefs()\id = kwLc$
            KwRefs()\title = kw$
            KwRefs()\file = relFile$
            KwRefs()\summary = "PureBasic keyword - see " + title$
          Wend
        EndIf
      Wend
    EndIf
  EndIf
  If reSyn : FreeRegularExpression(reSyn) : EndIf
  If reKw : FreeRegularExpression(reKw) : EndIf
EndProcedure

; Parse pbconstants.html rows into ConstRefs() matching build-online-index.mjs.
Procedure IdxParseHtmlConstants(ConstHtmlPath$, Map UsedRefKeys.i(), List ConstRefs.IdxRefEntryT())
  Protected html$ = IdxReadTextFile(ConstHtmlPath$)
  If html$ = "" : ProcedureReturn : EndIf
  Protected reRow.i = CreateRegularExpression(#PB_Any,
    ~"<tr><td[^>]*>.*?(#[A-Za-z0-9_]+)(?:</font>)?</td><td[^>]*>(?:<font[^>]*>)?<a\\s[^>]*?href\\s*=\\s*\"?([^\"\\s>]+)\"?[^>]*>(.*?)</a>",
    #PB_RegularExpression_NoCase | #PB_RegularExpression_DotAll)
  If reRow = 0 : ProcedureReturn : EndIf
  If ExamineRegularExpression(reRow, html$)
    While NextRegularExpressionMatch(reRow)
      Protected name$ = HtmlTrimAll(IdxHtmlText(RegularExpressionGroup(reRow, 1)))
      Protected href$ = HtmlTrimAll(RegularExpressionGroup(reRow, 2))
      Protected label$ = HtmlTrimAll(IdxHtmlText(RegularExpressionGroup(reRow, 3)))
      Protected key$ = LCase(name$)
      If name$ = "" Or FindMapElement(UsedRefKeys(), key$) : Continue : EndIf
      UsedRefKeys(key$) = #True

      Protected target$
      If LCase(Left(href$, 13)) = "../reference/"
        target$ = "reference/" + Mid(href$, 14)
      ElseIf Left(href$, 3) = "../"
        target$ = Mid(href$, 4)
      Else
        target$ = "reference/" + href$
      EndIf
      If Right(LCase(target$), 6) = "/.html" : target$ = "reference/pbconstants.html" : EndIf

      Protected summary$ = "PureBasic constant"
      If label$ <> "" And LCase(label$) <> key$ : summary$ + " - see " + label$ : EndIf

      AddElement(ConstRefs())
      ConstRefs()\id = key$
      ConstRefs()\title = name$
      ConstRefs()\file = target$
      ConstRefs()\summary = summary$
    Wend
  EndIf
  FreeRegularExpression(reRow)
EndProcedure

; Build docs index JSON from an unpacked HTML documentation tree.
Procedure.i IdxBuildFromHtmlDir(DocsRoot$, PbVersion$, SourceKind$, SourcePath$, SourceMtime.q, OutPath$, Verbose.i)
  If FileSize(DocsRoot$) <> -2
    If Verbose : ConsoleError("pbmcp: HTML docs directory not found: " + DocsRoot$) : EndIf
    ProcedureReturn #False
  EndIf

  Protected h.i = ExamineDirectory(#PB_Any, DocsRoot$, "*")
  If h = 0
    If Verbose : ConsoleError("pbmcp: cannot read HTML docs directory: " + DocsRoot$) : EndIf
    ProcedureReturn #False
  EndIf

  Protected NewList libs.IdxLibEntryT()
  Protected refDir$ = ""
  While NextDirectoryEntry(h)
    If DirectoryEntryType(h) = #PB_DirectoryEntry_Directory
      Protected dName$ = DirectoryEntryName(h)
      If IdxIsSkippedHtmlDir(dName$) : Continue : EndIf
      If LCase(dName$) = "reference"
        refDir$ = PathJoin(DocsRoot$, dName$)
      Else
        AddElement(libs())
        libs()\name = dName$
        libs()\lc = LCase(dName$)
      EndIf
    EndIf
  Wend
  FinishDirectory(h)
  SortStructuredList(libs(), #PB_Sort_Ascending, OffsetOf(IdxLibEntryT\lc), #PB_String)

  Protected NewMap libCounts.i()
  Protected NewList cmds.IdxCmdEntryT()
  Protected NewMap cmdNames.i()
  Protected NewMap usedRefKeys.i()
  Protected NewList refs.IdxRefEntryT()
  Protected NewList constRefs.IdxRefEntryT()
  Protected NewList kwRefs.IdxRefEntryT()

  ForEach libs()
    Protected libDir$ = PathJoin(DocsRoot$, libs()\name)
    Protected lh.i = ExamineDirectory(#PB_Any, libDir$, "*")
    If lh = 0 : Continue : EndIf
    Protected NewList htmlFiles$()
    While NextDirectoryEntry(lh)
      If DirectoryEntryType(lh) = #PB_DirectoryEntry_File
        Protected fn$ = DirectoryEntryName(lh)
        If LCase(Right(fn$, 5)) = ".html" And LCase(fn$) <> "index.html"
          AddElement(htmlFiles$()) : htmlFiles$() = fn$
        EndIf
      EndIf
    Wend
    FinishDirectory(lh)
    SortList(htmlFiles$(), #PB_Sort_Ascending | #PB_Sort_NoCase)

    Protected count.i = 0
    ForEach htmlFiles$()
      Protected pagePath$ = PathJoin(libDir$, htmlFiles$())
      Protected pageHtml$ = IdxReadTextFile(pagePath$)
      If pageHtml$ = "" : Continue : EndIf
      HtmlParseTree(pageHtml$)
      Protected rawJson$ = HtmlCommandJson(libs()\lc, libs()\lc + "/" + LCase(htmlFiles$()))
      If gHtmlName$ = ""
        gHtmlName$ = Left(htmlFiles$(), Len(htmlFiles$()) - 5)
      EndIf
      AddElement(cmds())
      cmds()\name = gHtmlName$
      cmds()\library = libs()\lc
      cmds()\ord = ListSize(cmds()) - 1
      cmds()\sortKey = libs()\lc + Chr(1) + LCase(gHtmlName$) + Chr(1) + RSet(Str(cmds()\ord), 8, "0")
      cmds()\rawJson = rawJson$
      cmdNames(LCase(gHtmlName$)) = #True
      count + 1
    Next
    If count > 0
      libCounts(libs()\name) = count
    Else
      DeleteElement(libs())
    EndIf
  Next

  If refDir$ <> ""
    Protected rh.i = ExamineDirectory(#PB_Any, refDir$, "*")
    If rh
      Protected NewList refFiles$()
      Protected constPath$ = ""
      While NextDirectoryEntry(rh)
        If DirectoryEntryType(rh) = #PB_DirectoryEntry_File
          Protected rfn$ = DirectoryEntryName(rh)
          Protected rlc$ = LCase(rfn$)
          If Right(rlc$, 5) = ".html" And rlc$ <> "index.html" And rlc$ <> "commandindex.html"
            AddElement(refFiles$()) : refFiles$() = rfn$
            If rlc$ = "pbconstants.html" : constPath$ = PathJoin(refDir$, rfn$) : EndIf
          EndIf
        EndIf
      Wend
      FinishDirectory(rh)
      SortList(refFiles$(), #PB_Sort_Ascending | #PB_Sort_NoCase)

      ForEach refFiles$()
        IdxParseHtmlReference(PathJoin(refDir$, refFiles$()), refFiles$(), usedRefKeys(), cmdNames(), refs(), kwRefs())
      Next
      If constPath$ <> ""
        IdxParseHtmlConstants(constPath$, usedRefKeys(), constRefs())
      EndIf
    EndIf
  EndIf

  ForEach constRefs()
    AddElement(refs())
    refs() = constRefs()
  Next
  ForEach kwRefs()
    AddElement(refs())
    refs() = kwRefs()
  Next

  If ListSize(cmds()) = 0
    If Verbose : ConsoleError("pbmcp: no HTML command pages found under: " + DocsRoot$) : EndIf
    ProcedureReturn #False
  EndIf

  ; Normalize stored library keys to lowercase for consistency.
  ForEach libs()
    Protected c.i = libCounts(libs()\name)
    If libs()\name <> libs()\lc
      DeleteMapElement(libCounts(), libs()\name)
      libs()\name = libs()\lc
      libCounts(libs()\name) = c
    EndIf
  Next

  Protected ok.i = IdxWriteIndexJson(OutPath$, PbVersion$, SourceKind$, SourcePath$, SourceMtime, libs(), libCounts(), cmds(), refs())
  If Verbose And ok
    PrintN("Indexed " + Str(ListSize(cmds())) + " commands, " + Str(ListSize(refs())) + " reference entries from " + DocsRoot$ + " -> " + OutPath$)
  EndIf
  ProcedureReturn ok
EndProcedure

; Decompile a Windows .chm file via hh.exe into a temp directory and parse its HTML tree.
; Note: hh.exe -decompile silently skips extraction when paths are quoted or contain spaces,
; so we copy the .chm into a clean temp working directory and pass relative names ("out" "help.chm").
Procedure.i IdxBuildFromChm(ChmPath$, PbVersion$, SrcMtime.q, OutPath$, Verbose.i)
  CompilerIf #PB_Compiler_OS = #PB_OS_Windows
    If FileSize(ChmPath$) <= 0
      If Verbose : ConsoleError("pbmcp: CHM file not found: " + ChmPath$) : EndIf
      ProcedureReturn #False
    EndIf
    Protected tmpBase$ = GetTemporaryDirectory() + "pbmcp-chm-" + Str(ElapsedMilliseconds())
    Protected outDir$ = tmpBase$ + "\out"
    Protected tmpChm$ = tmpBase$ + "\help.chm"
    If Not CreateDirectory(tmpBase$) Or Not CreateDirectory(outDir$)
      DeleteDirectory(tmpBase$, "*", #PB_FileSystem_Recursive | #PB_FileSystem_Force)
      If Verbose : ConsoleError("pbmcp: cannot create temp CHM dir: " + tmpBase$) : EndIf
      ProcedureReturn #False
    EndIf
    If Not CopyFile(ChmPath$, tmpChm$)
      DeleteDirectory(tmpBase$, "*", #PB_FileSystem_Recursive | #PB_FileSystem_Force)
      If Verbose : ConsoleError("pbmcp: cannot copy CHM to temp dir: " + tmpChm$) : EndIf
      ProcedureReturn #False
    EndIf
    Protected prog.i = RunProgram("hh.exe", "-decompile out help.chm", tmpBase$, #PB_Program_Open | #PB_Program_Hide)
    If prog = 0
      DeleteDirectory(tmpBase$, "*", #PB_FileSystem_Recursive | #PB_FileSystem_Force)
      If Verbose : ConsoleError("pbmcp: failed to run hh.exe -decompile") : EndIf
      ProcedureReturn #False
    EndIf
    Protected t0.i = ElapsedMilliseconds()
    While ProgramRunning(prog) And ElapsedMilliseconds() - t0 < 30000
      Delay(25)
    Wend
    If ProgramRunning(prog) : KillProgram(prog) : EndIf
    CloseProgram(prog)

    Protected ok.i = IdxBuildFromHtmlDir(outDir$, PbVersion$, "chm", ChmPath$, SrcMtime, OutPath$, Verbose)
    DeleteDirectory(tmpBase$, "*", #PB_FileSystem_Recursive | #PB_FileSystem_Force)
    ProcedureReturn ok
  CompilerElse
    If Verbose : ConsoleError("pbmcp: .chm extraction is only supported on Windows: " + ChmPath$) : EndIf
    ProcedureReturn #False
  CompilerEndIf
EndProcedure

; Dispatch index build by help source format.
Procedure.i IdxBuildIndex(SrcKind.i, SrcPath$, PbVersion$, SrcMtime.q, OutPath$, Verbose.i)
  Select SrcKind
    Case #IDX_SRC_HELPZIP
      ProcedureReturn IdxBuildFromHelpZip(SrcPath$, PbVersion$, SrcMtime, OutPath$, Verbose)
    Case #IDX_SRC_HTMLDIR
      ProcedureReturn IdxBuildFromHtmlDir(SrcPath$, PbVersion$, "html-dir", SrcPath$, SrcMtime, OutPath$, Verbose)
    Case #IDX_SRC_CHM
      ProcedureReturn IdxBuildFromChm(SrcPath$, PbVersion$, SrcMtime, OutPath$, Verbose)
  EndSelect
  ProcedureReturn #False
EndProcedure

; Automatically ensure cache/index-<version>.json exists and matches the
; installed PureBasic help files. Silent on success/failure (safe inside MCP).
Procedure.i IdxAutoEnsureCacheIndex(*outPath.String, *outBuilt.Integer)
  *outPath\s = ""
  *outBuilt\i = #False
  If GetEnvironmentVariable("PBMCP_AUTO_INDEX") = "0"
    ProcedureReturn #False
  EndIf

  Protected pbHome$ = ConfigPbHome()
  If pbHome$ = "" : ProcedureReturn #False : EndIf

  Protected srcKind.Integer, srcPath.String, srcMtime.Quad
  If Not IdxFindHelpSource(pbHome$, @srcKind, @srcPath, @srcMtime)
    ProcedureReturn #False
  EndIf

  Protected pbVer$ = ConfigVersion()
  If pbVer$ = "" : pbVer$ = "unknown" : EndIf

  ConfigEnsureCacheDir()
  Protected target$ = PathJoin(ConfigCacheDir(), "index-" + pbVer$ + ".json")

  If IdxNeedsRebuild(target$, pbVer$, srcMtime\q)
    If IdxBuildIndex(srcKind\i, srcPath\s, pbVer$, srcMtime\q, target$, #False)
      *outBuilt\i = #True
    EndIf
  EndIf

  If FileSize(target$) > 200
    *outPath\s = target$
    ProcedureReturn #True
  EndIf
  ProcedureReturn #False
EndProcedure

; CLI entry point: pbmcp index [--force] [--source <path>] [--out <file>] [--pb-version <v>]
Procedure RunIndexMode()
  Protected force.i = #False
  Protected srcArg$ = "", outArg$ = "", verArg$ = ""
  Protected cnt.i = CountProgramParameters(), i.i = 1
  While i < cnt
    Protected p$ = ProgramParameter(i)
    Select p$
      Case "--force", "-f"
        force = #True
      Case "--source"
        If i + 1 >= cnt : ConsoleError("pbmcp index: --source requires a path") : End 2 : EndIf
        i + 1 : srcArg$ = ProgramParameter(i)
      Case "--out"
        If i + 1 >= cnt : ConsoleError("pbmcp index: --out requires a path") : End 2 : EndIf
        i + 1 : outArg$ = ProgramParameter(i)
      Case "--pb-version"
        If i + 1 >= cnt : ConsoleError("pbmcp index: --pb-version requires a version string") : End 2 : EndIf
        i + 1 : verArg$ = ProgramParameter(i)
      Default
        ConsoleError("Usage: " + #BinName$ + " index [--force] [--source <path>] [--out <file>] [--pb-version <ver>]")
        End 2
    EndSelect
    i + 1
  Wend

  Protected srcKind.Integer, srcPath.String, srcMtime.Quad
  If srcArg$ <> ""
    If Not IdxDetectSourceFromPath(srcArg$, @srcKind, @srcPath, @srcMtime)
      ConsoleError("pbmcp index: no supported PureBasic help source found at: " + srcArg$)
      End 1
    EndIf
  Else
    Protected pbHome$ = ConfigPbHome()
    If pbHome$ = "" Or Not IdxFindHelpSource(pbHome$, @srcKind, @srcPath, @srcMtime)
      ConsoleError("pbmcp index: PureBasic help files not found (pass --source <Help.zip|helpDir|PureBasic.chm>)")
      End 1
    EndIf
  EndIf

  Protected pbVer$ = verArg$
  If pbVer$ = "" And srcArg$ = ""
    pbVer$ = ConfigVersion()
  EndIf
  If pbVer$ = "" : pbVer$ = "unknown" : EndIf

  Protected outPath$
  If outArg$ <> ""
    outPath$ = ResolvePath(outArg$)
  Else
    ConfigEnsureCacheDir()
    outPath$ = PathJoin(ConfigCacheDir(), "index-" + pbVer$ + ".json")
  EndIf

  If Not force And Not IdxNeedsRebuild(outPath$, pbVer$, srcMtime\q)
    PrintN("Docs index is already up to date (PB " + pbVer$ + "): " + outPath$)
    End 0
  EndIf

  If Not IdxBuildIndex(srcKind\i, srcPath\s, pbVer$, srcMtime\q, outPath$, #True)
    End 1
  EndIf
  End 0
EndProcedure
