#global internal
#global namespace Viewers.Code

using Core, Pixel, Gui

private var g_ZoomPercent: u32 = 100

// Whether source code marks its spaces and tabulations. The choice follows the reader from file to file.
private var g_Blanks:         bool
private var g_DelimiterMarks: bool = true

// Whether source code wraps long lines. The choice follows the reader from file to file.
internal var g_Wrapping: bool

// Whether source code shows logical line numbers. The choice follows the reader from file to file.
internal var g_LineNumbers: bool = true

// Width of a tab stop in source code, in spaces. The choice follows the reader from file to file.
private var g_TabWidth: s32 = 4

internal func defaultTabWidth()->s32 => g_TabWidth

internal func setDefaultTabWidth(width: s32)
{
    g_TabWidth = width == 2 or width == 4 or width == 8 ? width : 4
}

// Test-only override for the directory containing per-file language choices. The application
// uses the user-data directory; functional tests give each case an isolated temporary one.
internal var g_CodeOverrideDirectory: String

private const LanguageOverrideHeader = "SwagScope code language v1\n"

// Returns the directory used for the small, viewer-owned language preference records.
private func languageOverrideDirectory()->String
{
    if g_CodeOverrideDirectory.count
    {
        return g_CodeOverrideDirectory
    }

    return Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope", "code-language")
}

// Produces an opaque filename from a canonical path. The clear path is never written to disk.
internal func languageOverridePath(fileName: string)->String
{
    let absolute = catch Path.absolute(fileName) { return "" }
    let digest   = Hash.Sha256.compute(cast([..] const u8, absolute.toString()))
    var name: String
    for word in digest
    {
        name += Format.toString("%{X08}", word)
    }

    return Path.combine(languageOverrideDirectory(), Format.toString("%.txt", name))
}

// Includes file metadata in the preference identity so a replacement at the same path does not
// inherit the previous file's manual choice. Hashing the metadata keeps the record opaque.
internal func languageOverrideIdentity(fileName: string)->String
{
    let absolute = catch Path.absolute(fileName) { return "" }
    let info     = catch File.info(absolute) { return "" }
    let material = Format.toString("scope-code-language-v1\n%\n%\n%\n%",
                                   absolute,
                                   info.size,
                                   Hash.hash64(info.creationTime),
                                   Hash.hash64(info.lastWriteTime))
    let digest = Hash.Sha256.compute(cast([..] const u8, material.toString()))
    var result: String
    for word in digest
    {
        result += Format.toString("%{X08}", word)
    }

    return result
}

private func languageOverrideName(language: SourceLanguage, swag: bool)->string
{
    if swag
    {
        return "Swag"
    }

    // The user-facing name of Plain Text is translated, so keep a stable storage token instead.
    return language == .PlainText ? "PlainText" : displayName(language)
}

// Loads only a known language name and a record for the current file version. Damaged or
// unsupported records are ignored and detection remains the fallback.
func readLanguageOverride(fileName: string)->String
{
    let path     = languageOverridePath(fileName)
    let identity = languageOverrideIdentity(fileName)
    if not path.count or not identity.count or not File.exists(path)
    {
        return ""
    }

    let contents = catch File.readAllText(path) { return "" }
    if not Utf8.startsWith(contents, LanguageOverrideHeader)
    {
        return ""
    }

    let lines = Tokenize.split(contents[LanguageOverrideHeader.count to], '\n'_u8)
    if lines.count != 2 or lines[0] != identity
    {
        return ""
    }

    let name = lines[1]
    if name == "Swag" or name == "PlainText"
    {
        return name
    }

    for language in SourceLanguage where languageOverrideName(language, false) == name
    {
        return name
    }

    return ""
}

// Saves an explicit language choice atomically; a failed preference write must not affect the
// reader's ability to view the source.
private func writeLanguageOverride(fileName: string, language: SourceLanguage, swag: bool)
{
    let path     = languageOverridePath(fileName)
    let identity = languageOverrideIdentity(fileName)
    if not path.count or not identity.count
    {
        return
    }

    catch Directory.create(languageOverrideDirectory(), recurse: true)
    {
        return
    }
    // The choice is a convenience: a failure to keep it is not reported.
    catch File.writeAllTextAtomic(path.toString(),
                                  Format.toString("%\n%\n%\n", LanguageOverrideHeader, identity, languageOverrideName(language, swag)))
}

// What the search for the partner of a delimiter found.
enum DelimiterOutcome
{
    Matched
    Unmatched     // The file holds no partner.
    Beyond        // The partner can only lie outside the text read so far.
}

struct DelimiterMatch
{
    outcome: DelimiterOutcome
    cursor:  RichEditCursor     // The partner, or the delimiter itself without one.
}

// Reports whether `c` opens or closes a pair the source viewer matches: (), [] or {}.
func isDelimiter(c: rune)->bool => c == '(' or c == ')' or c == '[' or c == ']' or c == '{' or c == '}'

// Returns the delimiter that closes or opens the pair `c` belongs to.
func delimiterPartner(c: rune)->rune
{
    switch c
    {
    case '(': return ')'
    case ')': return '('
    case '[': return ']'
    case ']': return '['
    case '{': return '}'
    }

    return '{'
}

private func pluginProbe(content: Viewer.ProbeContent)->bool => not content.claimed and shebang(cast(string, content.head)).found

// Describes the source-code viewer to the host.
//
// A file with no known extension is still offered the viewer when it opens with an interpreter
// line, which is how a script without a suffix names the language it is written in.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "code"
        .staticName   = "Code"
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Code)
        .create       = ref createViewer
        .probe        = ref pluginProbe
        .textual      = true
        .smokeFixture = "cpp/sample.cpp"
        .addSelectors([
            ".swg", ".swgs", ".c", ".h", ".cc", ".cpp", ".cxx", ".hh", ".hpp", ".hxx", ".inl",
            ".ipp", ".cs", ".java", ".js", ".jsx", ".mjs", ".cjs", ".ts", ".tsx", ".mts", ".cts",
            ".go", ".rs", ".py", ".pyw", ".pyi", ".rb", ".rake", ".gemspec", ".sh", ".bash", ".zsh",
            ".fish", ".ps1", ".psm1", ".psd1", ".php", ".phtml", ".lua", ".sql", ".json", ".jsonc",
            ".json5", ".xml", ".xsd", ".xsl", ".xslt", ".csproj", ".vcxproj", ".props", ".targets",
            ".css", ".scss", ".sass", ".less", ".yaml", ".yml", ".toml", ".ini", ".cfg", ".conf",
            ".properties", ".kt", ".kts", ".swift", ".dart", ".r", ".pl", ".pm", ".vb", ".glsl",
            ".vert", ".frag", ".geom", ".comp", ".hlsl", ".fx", ".cmake", ".bat", ".cmd", ".htm",
            ".html", ".shtml", ".xht", ".xhtml", ".asm", ".s", ".incasm", ".zig", ".nim", ".nims",
            ".nimble", ".hs", ".lhs", ".scala", ".sc", ".groovy", ".gvy", ".gy", ".gsh", ".ex",
            ".exs", ".erl", ".hrl", ".clj", ".cljs", ".cljc", ".edn", ".jl", ".f", ".for", ".f77",
            ".f90", ".f95", ".f03", ".f08", ".pas", ".pp", ".lpr", ".d", ".di", ".m", ".mm", ".tcl",
            ".tk", ".awk", ".vim", ".tex", ".sty", ".cls", ".bib", ".proto", ".graphql", ".gql",
            ".gradle", ".mk", ".mak", ".make", "makefile", "gnumakefile", "bsdmakefile",
            ".dockerfile", "dockerfile", "containerfile", "cmakelists.txt", "justfile", "rakefile",
            "gemfile", "vagrantfile", "podfile", "brewfile", "jenkinsfile", "meson.build",
            ".gitignore", ".gitattributes", ".gitmodules", ".editorconfig", ".clang-format",
            ".clang-tidy", ".prettierrc", ".eslintrc", ".npmrc", ".yarnrc", ".env", ".nix",
            ".diff", ".patch"])
    }

    return result
}

private
{
    const StreamChunkSize   = 16 * 1024_u64
    const RevealContextSize = 64 * 1024_u64
}

// The source-code viewer: a read-only editor colored by the Swag lexer or the generic one,
// over a bounded window of the file streamed in the background.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late editor: *RichEditCtrl

    // Whether every line of the resident window is colored since the window last changed, which
    // pairing brackets needs and a jump between brackets would otherwise redo every time.
    lexed: bool

    // The last delimiter searched for a partner, in lines the author wrote.
    delimiterMarks:   bool     // Whether the delimiter at the caret and its partner are framed.
    delimiterKnown:   bool
    delimiterOutcome: DelimiterOutcome
    delimiterLine:    u64
    delimiterChar:    u64
    partnerLine:      u64
    partnerChar:      u64

    info:              maybe *Wnd
    jsonStructure:     maybe *JsonTree.Panel
    xmlStructure:      maybe *XmlTree.Panel
    tomlStructure:     maybe *TomlTree.Panel
    iniStructure:      maybe *IniTree.Panel
    patchOutline:      maybe *DocumentOutline
    patchIdentity:     String
    symbolOutline:     maybe *DocumentOutline
    symbolLoad:        Viewer.BackgroundLoad!{SourceSymbols}
    symbols:           SourceSymbols
    symbolIdentity:    String      // Version of the file the symbols describe.
    symbolsStale:      bool        // Whether the language or the decoder changed during the scan.
    tracksSymbols:     bool        // Whether this view reads the symbols of its file.
    readingSymbol:     u64 = Swag.U64.Max     // Innermost symbol at the reading position.
    firstLine:         u64 = 1     // Number of the first resident line in the gutter.
    optionsButton:     maybe *IconButton
    zoomLabel:         maybe *IconButton
    zoomPercent:       u32 = 100
    swagLexer:         RichEditLexerSwag
    codeLexer:         GenericLexer
    lexer:             SeededLexer     // Gives either lexer the state of the lines before the window.
    language:          SourceLanguage
    swag:              bool
    languageName:      String
    languageEvidence:  String
    stream:            File.FileStream
    fileName:          String
    fileSize:          u64
    detectedText:      Viewer.TextProbe
    encoding:          Text.Encoding
    contentStart:      u64
    bytesRead:         u64
    residentStart:     u64
    residentEnd:       u64     // Exclusive end of the decoded source shown in the editor.
    residentText:      String
    residentOffsetY:   f32
    virtualHeight:     f32
    loadTimer:         maybe *Timer
    hasText:           bool
    pauseStreaming:    bool
    pendingSeek:       bool
    pendingSeekOffset: u64
    repositioning:     bool
    wrapping:          bool
    lineNumbers:       bool
    blanks:            bool
    tabWidth:          s32
    lines:             Viewer.LineCounter
    windowLineCount:   Viewer.WindowLineCount
    services:          Viewer.HostServices
    failureReason:     String

    // The state of the lexer where the window starts is read in the background, from the nearest
    // state already known.
    lexLoad:        Viewer.BackgroundLoad!{LexicalScan}
    lexCheckpoints: Array!{LexicalCheckpoint}     // Sorted by offset, for the key below.
    lexKey:         String                        // File version, language and decoder of the checkpoints.
    scanKey:        String                        // Key of the scan in flight.
    scanFrom:       LexicalCheckpoint             // Where that scan starts; left alone while it runs.

    // The whole file counted in the background for the information sheet, apart from the window
    // the editor streams.
    statisticsTask:     Swag.Task!{TextStatistics}
    statisticsEncoding: Text.Encoding
    statisticsStart:    u64
    statistics:         TextStatistics
    hasStatistics:      bool
    retiring:           bool
}

impl Panel
{
    mtd hasMore()->bool => .stream.isOpen() and .bytesRead < .fileSize

    mtd needsMore()->bool
        => .hasMore() and
           not .pauseStreaming and
           Viewer.needsMoreText(.editor, .bytesRead - .residentStart, .residentOffsetY)

    // Extrapolates the full document height from the bytes read so far and places the resident
    // window within it, so the scroll bar spans the whole file while only part of it is loaded.
    mtd updateEstimatedHeight()
    {
        let consumed = .bytesRead - .residentStart
        if not consumed
        {
            return
        }

        if .bytesRead >= .fileSize and .residentStart == .contentStart
        {
            .editor.setEstimatedDocumentHeight(0)
            return
        }

        let loadedHeight = .editor.loadedDocumentHeight()
        if loadedHeight <= 0
        {
            if .repositioning or .residentStart == .contentStart
            {
                .residentOffsetY = .fileSize ? .virtualHeight * cast(f32, .residentStart) / cast(f32, .fileSize) : 0
            }

            if .virtualHeight > 0
            {
                .editor.setVirtualDocumentRange(.residentOffsetY, .virtualHeight)
            }

            return
        }

        .virtualHeight = Math.max(.virtualHeight, loadedHeight * cast(f32, .fileSize) / cast(f32, consumed), loadedHeight)
        if .repositioning or .residentStart == .contentStart
        {
            .residentOffsetY = .fileSize ? .virtualHeight * cast(f32, .residentStart) / cast(f32, .fileSize) : 0
        }

        .editor.setVirtualDocumentRange(.residentOffsetY, .virtualHeight)
    }

    // Puts a replacement window where the text it shares with the previous one already was.
    private mtd placeWindow(anchored: f32)
    {
        let target = Viewer.placedWindowOffset(.editor, anchored, .residentOffsetY, .residentStart == .contentStart)
        .residentOffsetY = target
        .virtualHeight   = Math.max(.virtualHeight, target + .editor.loadedDocumentHeight())
        .editor.setVirtualDocumentRange(target, .virtualHeight)
        if target != anchored
        {
            let position = .editor.scrollPosition()
            .editor.setScrollPosition(Math.Point{position.x, position.y + target - anchored})
        }
    }

    // Squares the estimate with what a paint has just laid out: a window read before the first
    // paint has none yet, and the window holding the end of the file ends the document.
    mtd settleHeight()
    {
        let loadedHeight = .editor.loadedDocumentHeight()
        if loadedHeight <= 0
        {
            return
        }

        if .virtualHeight <= 0
        {
            if .hasMore()
            {
                .updateEstimatedHeight()
            }

            return
        }

        if .hasMore() or .residentStart <= .contentStart
        {
            return
        }

        let end = .residentOffsetY + loadedHeight
        if Math.abs(end - .virtualHeight) >= 1
        {
            .virtualHeight = end
            .editor.setVirtualDocumentRange(.residentOffsetY, end)
        }
    }

    mtd scheduleMore()
        where ends any Application
    {
        if .loadTimer or (not .pendingSeek and not .needsMore())
        {
            return
        }

        .loadTimer = .addTimer(8_ms)
    }

    mtd stopLoading()
        where ends any Application
    {
        .stopTimer(ref .loadTimer)

        .stream.close()
    }

    mtd finishLoading()
    {
        .stream.close()
        .bytesRead = .fileSize
        if .residentStart == .contentStart
        {
            .editor.setEstimatedDocumentHeight(0)
        }
    }

    mtd showReadError(reason: string)
    {
        .stopLoading()
        .failureReason = reason
        if .failureReason.isEmpty()
        {
            .failureReason = texts().err_Read
        }

        .editor.setEstimatedDocumentHeight(0)
        if .hasText
        {
            .services.failed(me, .failureReason)
        }
    }

    // Appends the next chunk of the stream to the editor while the resident window has room,
    // keeping the scroll position. A zero byte stops the load with an error, as the file is then
    // not text.
    mtd loadNextChunk()
    {
        if .bytesRead - .residentStart >= Viewer.ResidentWindowSize
        {
            return
        }

        if not .hasMore()
        {
            return
        }

        let oldPosition = .editor.scrollPosition()
        let chunk       = catch .stream.readTextChunk(StreamChunkSize, .encoding) as e
        {
            .showReadError(Viewer.failureText(e))
            return
        }

        if Utf8.indexOf(chunk.toSlice(), 0_rune) != Swag.U64.Max
        {
            .showReadError(texts().err_ZeroByte)
            return
        }

        if chunk.isEmpty()
        {
            .finishLoading()
            return
        }

        .residentText += chunk
        .editor.addText(chunk)
        .lexed = false
        .delimiterKnown = false
        var positionErrorOutcome: Swag.Error
        var position: #decltype(expect .stream.position())
        catch { position = try .stream.position() } into positionErrorOutcome
        let positionError = positionErrorOutcome.value()
        if positionError == null
        {
            .bytesRead   = position
            .residentEnd = position
        }

        .hasText = true
        .updateEstimatedHeight()
        .editor.setScrollPosition(oldPosition)
        if not .hasMore()
        {
            .finishLoading()
        }
    }

    // Reloads the resident window to start shortly before `offset` and highlights `text` there. A
    // start inside a UTF-8 sequence does not decode, so it moves forward up to three bytes to reach
    // the next character. Returns false when the file cannot be read there.
    //
    // With `caret`, the caret is placed at `offset` and brought into view even without text to
    // highlight; without it, an empty `text` only loads the part of the file around `offset`.
    mtd revealOffset(offset: u64, text: string, caret = false, matchLength = Swag.U64.Max)->bool
    {
        .pendingSeek = false
        if matchLength != Swag.U64.Max and
           offset >= .residentStart and
           offset <= .bytesRead and
           matchLength <= .bytesRead - offset
        {
            Viewer.highlightSourceMatch(.editor, .residentText, offset - .residentStart, matchLength, .encoding)
            return true
        }

        return .reloadWindow(offset, .encoding, .contentStart, text, caret, matchLength)
    }

    // Read the replacement before dropping the current stream, so a failed seek or decoder
    // leaves the visible source and its interpretation intact.
    private mtd reloadWindow(offset: u64, encoding: Text.Encoding, contentStart: u64, text: string, caret = false, matchLength = Swag.U64.Max)->bool
    {
        var stream    = catch File.openReadLive(.fileName) { return false }
        let requested = Math.clamp(offset, contentStart, .fileSize)
        let unit      = Text.unitSize(encoding)
        let aligned   = requested - (requested - contentStart) % unit
        let context   = Math.min(aligned - contentStart, RevealContextSize)
        let start     = aligned - (context - context % unit)
        for adjustment in 4_u32
        {
            let actual = Math.min(start + adjustment * unit, aligned)
            catch stream.seek(.Begin, actual) { return false }
            var chunk = catch stream.readTextChunk(Viewer.ResidentWindowSize, encoding) { continue }
            if Utf8.indexOf(chunk.toSlice(), 0_rune) != Swag.U64.Max
            {
                return false
            }

            // The window starts on a line when one begins before the requested byte, so the
            // lexer resumes between two lines. It is read again from there: a window short of
            // its size would never ask for what follows it.
            var first = actual
            if actual > contentStart
            {
                let feed = Utf8.indexOf(chunk, '\n'_rune, 0)
                if feed != Swag.U64.Max
                {
                    let skipped = Viewer.sourceByteCount(chunk[until feed + 1], encoding)
                    if actual + skipped <= requested
                    {
                        first += skipped
                        catch stream.seek(.Begin, first) { return false }
                        chunk = catch stream.readTextChunk(Viewer.ResidentWindowSize, encoding) { return false }
                        if Utf8.indexOf(chunk.toSlice(), 0_rune) != Swag.U64.Max
                        {
                            return false
                        }
                    }
                }
            }

            let position = catch stream.position() { return false }

            var anchored: f32
            let keeps = encoding == .encoding and
                        .hasText and
                        Viewer.anchoredWindowOffset(.editor, .wrapping, .residentText, .residentStart, .residentEnd, .residentOffsetY, chunk, first, position, encoding, ref anchored)

            .stopLoading()
            .pendingSeek   = false
            .repositioning = true
            defer .repositioning = false

            let previousHeight = Math.max(.virtualHeight, .editor.scrollableClientRect().height)
            if encoding != .encoding
            {
                .lines.reset()
            }

            .encoding       = encoding
            .contentStart   = contentStart
            .residentStart  = first
            .bytesRead      = position
            .residentEnd    = position
            .stream         = #move stream
            .hasText        = not chunk.isEmpty()
            .lexed          = false
            .delimiterKnown = false
            .virtualHeight  = previousHeight
            .residentText   = chunk
            discard .requestLexicalState()
            .editor.setText(.residentText)
            .numberWindow()
            .updateEstimatedHeight()
            if keeps
            {
                .placeWindow(anchored)
            }

            if text.count or caret
            {
                let length = matchLength == Swag.U64.Max ? Viewer.sourceByteCount(text, encoding) : matchLength
                Viewer.highlightSourceMatch(.editor, .residentText, requested - first, length, encoding)
            }

            .scheduleMore()
            return true
        }

        return false
    }

    // Seeds the lexer for the window that starts at `residentStart`. Returns true when the state
    // is known now; otherwise a scan reads it and the window is colored again when it arrives.
    mtd requestLexicalState()->bool
    {
        .lexer.seeded = false
        if .retiring or .residentStart <= .contentStart or (not .swag and .language == .PlainText)
        {
            return false
        }

        let key = Format.toString("%\n% % % %",
                                  viewerFileIdentity(.fileName),
                                  .swag,
                                  .language,
                                  .encoding,
                                  .contentStart)
        if key != .lexKey
        {
            .lexKey = key
            .lexCheckpoints.clear()
        }

        var from = LexicalCheckpoint{offset: .contentStart}
        for checkpoint in .lexCheckpoints where checkpoint.offset <= .residentStart
        {
            from = checkpoint
        }

        if from.offset == .residentStart
        {
            .lexer.seed   = from.line
            .lexer.seeded = true
            return true
        }

        // The scan in flight is for another window. It hands back what it read, then the
        // window in force asks again.
        if .lexLoad.started
        {
            .lexLoad.task.cancel()
            return false
        }

        .scanKey  = key
        .scanFrom = from
        let language     = .language
        let swag         = .swag
        let encoding     = .encoding
        let contentStart = .contentStart
        let target       = .residentStart
        .lexLoad.start(func|view = me, language, swag, encoding, contentStart, target|()->LexicalScan fail
        {
            return try scanLexicalState(view.fileName, language, swag, encoding, contentStart, view.scanFrom, target)
        },
                       me)
        return false
    }

    // Records what a finished scan read, then colors the window with the state it found.
    private mtd finishLexicalState()
    {
        var scan: LexicalScan
        let stopped = .lexLoad.task.isCancelled()
        let failure = .lexLoad.finish(ref scan)
        if .scanKey == .lexKey
        {
            for checkpoint in scan.checkpoints
            {
                var at = 0_u64
                while at < .lexCheckpoints.count and .lexCheckpoints[at].offset < checkpoint.offset
                {
                    at += 1
                }

                if at == .lexCheckpoints.count or .lexCheckpoints[at].offset != checkpoint.offset
                {
                    .lexCheckpoints.insertAt(at, checkpoint)
                }
            }
        }

        if .scanKey == .lexKey and scan.complete and scan.target == .residentStart
        {
            .lexer.seed   = scan.seed
            .lexer.seeded = true
            .colorAgain()
        }
        else if failure.isEmpty() and (stopped or .scanKey != .lexKey or scan.target != .residentStart)
        {
            if .requestLexicalState()
            {
                .colorAgain()
            }
        }
    }

    // Colors the resident window again, once the state before it changed.
    private mtd colorAgain()
    {
        .editor.lexAll()
        .lexed          = true
        .delimiterKnown = false
        .editor.invalidate()
    }

    // Uses whole-file numbering when the start can be counted within the scan budget.
    mtd numberWindow()
    {
        var line = 0_u64
        if .lineNumbers
        {
            line = .windowLineCount.count(me, .fileName, ref .lines, .residentStart, .encoding, .contentStart, Viewer.LineCountScanLimit)
        }
        else
        {
            discard .windowLineCount.retire()
        }

        .setWindowLine(line)
    }

    private mtd setWindowLine(line: u64)
    {
        if line
        {
            .editor.setFirstLineNumber(line)
            .firstLine = line
        }

        var flags = RichEditFlags.ReadOnly
        if line
        {
            flags.add(.LineNumbers)
        }

        if .wrapping
        {
            flags.add(.WordWrap)
        }

        if .blanks
        {
            flags.add(.DrawBlanks | .DrawLineEndings)
        }

        if .jsonStructure or
           .xmlStructure or
           .tomlStructure or
           .iniStructure or
           .patchOutline or
           .symbolOutline
        {
            flags.add(.ShowFocusSel)
        }

        .editor.tabSize = .tabWidth
        if flags != .editor.flags
        {
            .editor.setFlags(flags)
        }
    }

    mtd setZoom(percent: u32, remember = true)
    {
        .zoomPercent = Viewer.clampZoom(percent)
        if remember
        {
            g_ZoomPercent = .zoomPercent
        }

        .applyMeasure()
        .zoomLabel?.setText(Viewer.zoomText(.zoomPercent))
        .updateEstimatedHeight()
    }

    // Sets the source in the fixed face at the zoom in force, on its lines, in its numbered column.
    mtd applyMeasure()
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let scale = cast(f32, .zoomPercent) / 100
        let base  = .themeMetrics().defaultFixedFontSize
        let size  = cast(u32, Math.max(Math.round(cast(f32, base) * scale), 1))
        let font  = .theme().createDefaultFontFs(size)
        .editor.style.setFont(font, .Regular)
        Viewer.setLinePitch(.editor, font, size, Viewer.CodePitch)
    }

    mtd toggleBlanks()
        where ends any Application
    {
        .blanks  = not .blanks
        g_Blanks = .blanks
        .applyEditorFlag(.DrawBlanks | .DrawLineEndings, .blanks)
    }

    mtd toggleWrap()
        where ends any Application
    {
        .wrapping  = not .wrapping
        g_Wrapping = .wrapping
        .applyEditorFlag(.WordWrap, .wrapping)
    }

    mtd toggleLineNumbers()
    {
        .lineNumbers  = not .lineNumbers
        g_LineNumbers = .lineNumbers
        .numberWindow()
    }

    private mtd applyEditorFlag(flag: RichEditFlags, enabled: bool)
    {
        var flags = .editor.flags
        if enabled
        {
            flags.add(flag)
        }
        else
        {
            flags.remove(flag)
        }

        .editor.setFlags(flags)
        .scheduleMore()
    }

    mtd setTabWidth(width: s32)
        where ends any Application
    {
        if width != 2 and width != 4 and width != 8
        {
            return
        }

        .tabWidth       = width
        g_TabWidth      = width
        .editor.tabSize = width
        .editor.setFlags(.editor.flags)
        .scheduleMore()
    }

    // Rereads the code around the current resident window with the selected decoder.
    mtd applyEncoding(encoding: Text.Encoding)
    {
        if encoding == .encoding
        {
            return
        }

        let contentStart = encoding == .detectedText.encoding ? .detectedText.contentStart : 0
        if not .reloadWindow(.residentStart, encoding, contentStart, "", caret: true)
        {
            .services.showDetails(me, Format.toString(texts().ui_EncodingUnavailable, Viewer.encodingName(encoding)))
            return
        }

        .hasStatistics = false
        if .statisticsTask.isPending()
        {
            .statisticsTask.cancel()
        }
        else
        {
            .startStatistics()
        }

        .startSymbols()
        .showLanguageDetails()
        .services.informationChanged(me)
    }

    mtd startStatistics()
    {
        .statisticsEncoding = .encoding
        .statisticsStart    = .contentStart

        let view     = me
        let start    = .statisticsStart
        let encoding = .statisticsEncoding
        .statisticsTask.submit(func|view, start, encoding|()->TextStatistics fail => try TextStatisticsCounter.countFile(view.fileName, start, encoding),
                               .taskNotifier(ref .statisticsTask),
                               .Background)
    }

    mtd retire()->bool
        where ends any Application
    {
        .retiring = true
        .stopLoading()
        .statisticsTask.cancel()
        let lineCountStopped = .windowLineCount.retire()
        let jsonStopped      = .jsonStructure?.retire() orelse true
        let xmlStopped       = .xmlStructure?.retire() orelse true
        let tomlStopped      = .tomlStructure?.retire() orelse true
        let iniStopped       = .iniStructure?.retire() orelse true
        let patchStopped     = .patchOutline?.retire() orelse true
        let symbolsStopped   = .symbolLoad.retire()
        let lexStopped       = .lexLoad.retire()
        return lineCountStopped and
               jsonStopped and
               xmlStopped and
               tomlStopped and
               iniStopped and
               patchStopped and
               symbolsStopped and
               lexStopped and
               not .statisticsTask.isPending()
    }

    // Returns where the delimiter at the caret stands — the one after it, or else the one before
    // it — or an invalid cursor when neither is a parenthesis, a bracket or a brace.
    mtd delimiterAtCaret()->RichEditCursor
    {
        var cp = .editor.cursorFromLogicalPosition(.editor.cursorLogicalLineIndex(), .editor.cursorLogicalCharPos())
        if isDelimiter(.editor.runeAt(cp).char)
        {
            return cp
        }

        if cp.charPosInLine
        {
            cp.charPosInLine -= 1
            if isDelimiter(.editor.runeAt(cp).char)
            {
                return cp
            }
        }

        return {Swag.U64.Max, 0}
    }

    // Looks for the delimiter that pairs with the one at `start`, within the text read so far. Only
    // delimiters drawn in the same style count, so one inside a string or a comment pairs with
    // neither code nor another string.
    mtd matchDelimiter(start: RichEditCursor)->DelimiterMatch
    {
        // Lines are colored as they are painted; the pair may lie on lines never shown.
        if not .lexed
        {
            .editor.lexAll()
            .lexed = true
        }

        let first   = .editor.runeAt(start)
        let partner = delimiterPartner(first.char)
        let forward = first.char == '(' or first.char == '[' or first.char == '{'

        var cp    = start
        var depth = 0_u64
        while forward ? .stepForward(ref cp) : .stepBackward(ref cp)
        {
            let at = .editor.runeAt(cp)
            if at.style != first.style
            {
                continue
            }

            if at.char == first.char
            {
                depth += 1
            }
            else if at.char == partner
            {
                if not depth
                {
                    return {.Matched, cp}
                }

                depth -= 1
            }
        }

        let whole = forward ? .bytesRead >= .fileSize : .residentStart <= .contentStart
        return {whole ? .Unmatched : .Beyond, start}
    }

    // Moves the caret to the delimiter that pairs with the one at the caret. Returns false when
    // there is no pair to reach.
    mtd goToMatchingDelimiter()->bool
    {
        let start = .delimiterAtCaret()
        if start.lineIndex == Swag.U64.Max
        {
            return false
        }

        let match = .matchDelimiter(start)
        if match.outcome != .Matched
        {
            .services.showDetails(me, Format.toString(texts().ui_DelimiterUnavailable, .languageName))
            return false
        }

        .editor.setCursorPos(match.cursor)
        .editor.ensureCaretIsVisible(center: true)
        .editor.invalidate()
        .showLanguageDetails()
        return true
    }

    // Frames the delimiter at the caret and its partner. A frame of its own color marks one that
    // pairs with nothing, and a faint one a partner outside the text read so far.
    mtd markDelimiters(marks: *Array!{RichEditTextMark})
        where ends marks
    {
        if not .delimiterMarks
        {
            return
        }

        let start = .delimiterAtCaret()
        if start.lineIndex == Swag.U64.Max
        {
            return
        }

        // The editor paints at every blink of the caret, while a pair changes only with the caret
        // and the text. Lines the author wrote outlive a reflow.
        let place = .editor.logicalPositionFromCursor(start)
        if not .delimiterKnown or
           place.lineIndex != .delimiterLine or
           place.charPosInLine != .delimiterChar
        {
            let match   = .matchDelimiter(start)
            let partner = .editor.logicalPositionFromCursor(match.cursor)
            .delimiterKnown   = true
            .delimiterLine    = place.lineIndex
            .delimiterChar    = place.charPosInLine
            .delimiterOutcome = match.outcome
            .partnerLine      = partner.lineIndex
            .partnerChar      = partner.charPosInLine
        }

        let colors = .themeColors()
        switch #complete .delimiterOutcome
        {
        case .Matched:
            marks.add({start, colors.richEdit_Text})
            marks.add({.editor.cursorFromLogicalPosition(.partnerLine, .partnerChar), colors.richEdit_Text})

        case .Unmatched:
            marks.add({start, colors.edit_ErrorBorder})

        case .Beyond:
            marks.add({start, colors.label_TextFaint})
        }
    }

    mtd toggleDelimiterMarks()
    {
        .delimiterMarks  = not .delimiterMarks
        g_DelimiterMarks = .delimiterMarks
        .editor.invalidate()
    }

    // Restores the language summary after a delimiter search temporarily reports its result.
    private mtd showLanguageDetails()
    {
        .services.showDetails(me, .readingDetails())
    }

    mtd languageDetails()->String
    {
        let details = Format.toString(texts().ui_Details, .languageName, Viewer.encodingName(.encoding))
        if not .hasStatistics
        {
            return details
        }

        let strings = PlainText.texts()
        let lines   = .statistics.lines == 1 ? String.from(strings.ui_OneLine) : Format.toString(strings.ui_Lines, .statistics.lines)
        return Format.toString("% · %", details, lines)
    }

    // Returns the reading line: the language, the encoding, then the symbols being read.
    mtd readingDetails()->String
    {
        let details = .languageDetails()
        if .readingSymbol >= .symbols.items.count
        {
            return details
        }

        return Format.toString(texts().ui_Details, details, .symbols.path(.readingSymbol))
    }

    // Reads the symbols of the file again, for the language and the decoder in force.
    mtd startSymbols()
    {
        if not .tracksSymbols
        {
            return
        }

        if .symbolLoad.started
        {
            .symbolsStale = true
            .symbolLoad.task.cancel()
            return
        }

        if not hasSymbols(.language, .swag)
        {
            if .symbolOutline
            {
                .symbolOutline.preparing = false
            }

            .publishSymbols({})
            return
        }

        if .symbolOutline
        {
            .symbolOutline.failure.clear()
            .symbolOutline.preparing = true
            .symbolOutline.refresh()
        }

        .symbolIdentity = viewerFileIdentity(.fileName)

        // `highlightAs` and `applyEncoding` change these while the scan runs.
        let language = .language
        let swag     = .swag
        let encoding = .encoding
        let start    = .contentStart
        .symbolLoad.start(func|view = me, language, swag, encoding, start|()->SourceSymbols fail
        {
            return try loadSourceSymbols(view.fileName, language, swag, encoding, start)
        },
                          me)
    }

    // Collects the finished scan, or starts it again when its language or decoder changed since.
    private mtd finishSymbols()
    {
        var symbols: SourceSymbols
        let failure = .symbolLoad.finish(ref symbols)
        if .symbolsStale
        {
            .symbolsStale = false
            .startSymbols()
            return
        }

        if .symbolOutline
        {
            .symbolOutline.preparing = false
            .symbolOutline.failure   = failure.isEmpty() and symbols.partial ? texts().ui_SymbolsPartial : failure.toString()
        }

        .publishSymbols(#move symbols)
    }

    private mtd publishSymbols(symbols: #move SourceSymbols)
    {
        .symbols       = #move symbols
        .readingSymbol = Swag.U64.Max
        if .symbolOutline
        {
            let headings = .symbols.headings()
            .symbolOutline.publish(headings.toSlice())
        }

        .followSymbols()
        .showLanguageDetails()
    }

    // Returns the file offset of the rune at `character` of the resident `line`, both zero-based.
    // A position past the end of the line stops there.
    mtd logicalOffset(line, character: u64)->u64
    {
        let text = .residentText.toString()
        var scan = 0_u64
        for _ in line
        {
            let feed = Utf8.indexOf(text, '\n'_rune, scan)
            if feed == Swag.U64.Max
            {
                break
            }

            scan = feed + 1
        }

        var column = 0_u64
        while column < character and scan < text.count and text[scan] != '\n' and text[scan] != '\r'
        {
            scan   += Utf8.countBytesAt(text[scan to])
            column += 1
        }

        return .residentStart + Viewer.sourceByteCount(text[until scan], .encoding)
    }

    // Returns the position being read: the caret while it is on screen, or else the top of the view.
    mtd readingPlace()->struct {line, character: u64}
    {
        let caret = .editor.cursorLogicalLineIndex()
        let top   = .editor.topLogicalLineNumber()
        if top < .firstLine
        {
            return {caret, .editor.cursorLogicalCharPos()}
        }

        let first = top - .firstLine
        let lines = cast(u64, .editor.paddedClientRect().height / Math.max(.editor.lineHeight(), 1))
        return caret >= first and caret <= first + lines ? {caret, .editor.cursorLogicalCharPos()} : {first, 0_u64}
    }

    // Shows the symbol that holds the reading position when it changes.
    mtd followSymbols()
    {
        if .symbols.items.isEmpty() or .repositioning
        {
            return
        }

        // The whole line counts, so the line of a declaration belongs to it whatever its indentation.
        let place  = .readingPlace()
        let symbol = .symbols.enclosing(.logicalOffset(place.line, Swag.U64.Max))
        if symbol == .readingSymbol
        {
            return
        }

        .readingSymbol = symbol
        .symbolOutline?.followOpenReading()
        .showLanguageDetails()
    }

    // Marks the symbol being read in the outline, or the last one before the reading position
    // between two declarations.
    mtd markSymbol()
        where ends any ListCtrl
    {
        let place  = .readingPlace()
        let offset = .logicalOffset(place.line, Swag.U64.Max)
        let symbol = .symbols.enclosing(offset)
        .symbolOutline?.markReading(symbol == Swag.U64.Max ? offset : .symbols.items[symbol].offset)
    }

    // Returns the symbol a step of `direction` reaches from the reading position, or `U64.Max`.
    mtd adjacentSymbol(direction: s32)->u64
    {
        if .symbols.items.isEmpty()
        {
            return Swag.U64.Max
        }

        let place  = .readingPlace()
        let offset = .logicalOffset(place.line, place.character)
        return direction > 0 ? .symbols.next(offset) : .symbols.previous(offset)
    }

    mtd stepSymbol(direction: s32)
    {
        let symbol = .adjacentSymbol(direction)
        if symbol != Swag.U64.Max
        {
            .revealSymbol(.symbols.items[symbol].offset)
        }
    }

    // Selects the name of the symbol named at `offset` of the file, wherever it lies.
    mtd revealSymbol(offset: u64)
    {
        // The offsets describe the version that was scanned.
        if .symbolIdentity.isEmpty() or viewerFileIdentity(.fileName) != .symbolIdentity
        {
            if .symbolOutline
            {
                .symbolOutline.failure = texts().ui_SymbolsChanged
                .symbolOutline.refresh()
            }

            .services.showDetails(me, texts().ui_SymbolsChanged)
            return
        }

        for symbol in .symbols.items where symbol.offset == offset
        {
            discard .revealOffset(offset, "", caret: true, matchLength: symbol.length)
            .followSymbols()
            return
        }
    }

    // Moves `cp` to the next rune of the text; the end of a line reads as a line feed.
    private mtd stepForward(cp: *RichEditCursor)->bool
    {
        cp.charPosInLine += 1
        if .editor.runeAt(deref cp).char
        {
            return true
        }

        deref cp = {cp.lineIndex + 1, 0}
        return .editor.runeAt(deref cp).char != 0
    }

    // Moves `cp` to the previous rune of the text; the end of a line reads as a line feed.
    private mtd stepBackward(cp: *RichEditCursor)->bool
    {
        if cp.charPosInLine
        {
            cp.charPosInLine -= 1
            return true
        }

        if not cp.lineIndex
        {
            return false
        }

        deref cp = {cp.lineIndex - 1, 0}
        .editor.moveCursorEndLine(cp)
        return true
    }

    // Offers the reading controls and the source-specific commands in the lens.
    mtd describeLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        Viewer.describeZoomPresets(entries, "scope.code.setZoom", .zoomPercent, me, func(view, percent) { view.setZoom(percent) })
        .jsonStructure?.describeLens(entries)
        .xmlStructure?.describeLens(entries)
        .tomlStructure?.describeLens(entries)
        .iniStructure?.describeLens(entries)
        entries.addZoom(.In, .zoomPercent, func|view = me, percent = Viewer.zoomTarget(.In, me.zoomPercent)|() { view.setZoom(percent) })
        entries.addZoom(.Out, .zoomPercent, func|view = me, percent = Viewer.zoomTarget(.Out, me.zoomPercent)|() { view.setZoom(percent) })
        entries.addZoom(.Reset, .zoomPercent, func|view = me, percent = Viewer.zoomTarget(.Reset, me.zoomPercent)|() { view.setZoom(percent) })
        entries.add(appStrings().cmd_ZoomMenu, .ZoomLevels, func|view = me|() { view.showZoomMenu() }, bindId: "scope.code.zoomMenu")

        // A typed language name offers to color the source as that language instead.
        if entries.query.count or entries.collectingShortcuts or entries.collectingCommands
        {
            entries.add(Format.toString(texts().ui_HighlightAs, "Swag"), .FileCode, func|view = me|() { view.highlightAs(.C, swag: true) }, checked: .languageName == "Swag", bindId: "scope.code.language.swag")
            for language in SourceLanguage
            {
                let name    = displayName(language)
                let command = Format.toString("scope.code.language.%", Format.toString("%", language).toLower())
                entries.add(Format.toString(texts().ui_HighlightAs, name),
                            .FileCode,
                            func|view = me, language|() { view.highlightAs(language) },
                            checked: .languageName == name,
                            bindId: command)
            }
        }

        // The pair is offered only when the caret stands by a bracket, which is when it means something.
        if .delimiterAtCaret().lineIndex != Swag.U64.Max
        {
            entries.add(texts().ui_MatchingDelimiter, .GoTo, func|view = me|() { discard view.goToMatchingDelimiter() }, defaultKey: {modifiers: .Control, key: .Oem6}, bindId: "scope.code.matchingDelimiter")
        }

        if .tracksSymbols and hasSymbols(.language, .swag)
        {
            entries.add(texts().ui_NextSymbol,
                        .ChevronDown,
                        func|view = me|() { view.stepSymbol(1) },
                        disabled: .adjacentSymbol(1) == Swag.U64.Max,
                        defaultKey: {modifiers: .Control, key: .PageDown},
                        bindId: "scope.code.nextSymbol")
            entries.add(texts().ui_PreviousSymbol,
                        .ChevronUp,
                        func|view = me|() { view.stepSymbol(-1) },
                        disabled: .adjacentSymbol(-1) == Swag.U64.Max,
                        defaultKey: {modifiers: .Control, key: .PageUp},
                        bindId: "scope.code.previousSymbol")
        }

        entries.add(texts().ui_Wrap, .Wrap, func|view = me|() { view.toggleWrap() }, checked: .wrapping, defaultKey: {modifiers: .CtrlShift, key: .W}, bindId: "scope.code.wrap")
        entries.add(texts().ui_Numbers, .LineNumbers, func|view = me|() { view.toggleLineNumbers() }, checked: .lineNumbers, bindId: "scope.code.numbers")
        entries.add(texts().ui_Blanks, .Whitespace, func|view = me|() { view.toggleBlanks() }, checked: .blanks, bindId: "scope.code.blanks")
        entries.add(texts().ui_DelimiterMarks, .FileCode, func|view = me|() { view.toggleDelimiterMarks() }, checked: .delimiterMarks, bindId: "scope.code.delimiterMarks")

        // The tab stops answer a query, as the languages do, rather than fill the empty lens.
        for width in Viewer.TabWidths where entries.query.count or entries.collectingShortcuts or entries.collectingCommands
        {
            entries.add(Viewer.tabWidthRowText(texts().ui_TabWidth, width), .FitWidth, func|view = me, width|() { view.setTabWidth(width) }, checked: .tabWidth == width, bindId: Format.toString("scope.code.tabWidth.%", width))
        }

        PlainText.describeEncodingCommands(me, entries, "scope.code")
        if .optionsButton
        {
            entries.add(appStrings().cmd_Options, .Options, func|view = me|() { view.showOptions() }, bindId: "scope.code.options")
        }
    }

    mtd describeOptions(page: *OptionSheet.Page) => PlainText.describeReadingOptions(me, page, "scope.code")

    mtd showOptions()
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        let button = .optionsButton
        if not button
        {
            return
        }

        let sheet = OptionSheet.View.create(button, func|view = me|(page) { view.describeOptions(page) }, owner: me)
        sheet.doModal(button, autoDestroy: true)
    }

    mtd showZoomMenu()
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        if not .zoomLabel
        {
            return
        }

        Viewer.showZoomChoices(me, .zoomLabel, .zoomPercent, "scope.code.setZoom")
    }

    // Creates the streamed, syntax-colored view of `fileName` under `contentParent`.
    //
    // `info` receives the zoom control when the view is hosted with an information group, and
    // `services` hear about read errors discovered once text is already shown.
    func create(contentParent: *Wnd, fileName: string, services: Viewer.HostServices = {}, info: maybe *Wnd = null)->*Panel
    {
        with let result = Wnd.create!{Panel}(contentParent, "scope.code")
        {
            .backgroundStyle = .View
            .fileName        = fileName
            .services        = services
            .info            = info
            .wrapping        = g_Wrapping
            .lineNumbers     = g_LineNumbers
            .blanks          = g_Blanks
            .delimiterMarks  = g_DelimiterMarks
            .tabWidth        = g_TabWidth
        }

        result.createEditor()
        if info
        {
            result.createReadingControls(info)
        }

        result.selectLexer()
        result.hookEvents()
        result.startReading()

        result.applyLayout()
        result.setZoom(g_ZoomPercent)
        result.scheduleMore()
        return result
    }

    // Decides whether scrolling from `oldPosition` to `newPosition` leaves the resident window,
    // and asks for the part of the file it reaches when it does.
    mtd followScroll(oldPosition, newPosition: Math.Point)
        where ends any Application
    {
        if .repositioning
        {
            return
        }

        if .pauseStreaming and newPosition.y < oldPosition.y
        {
            .pauseStreaming = false
        }

        let viewport     = .editor.paddedClientRect()
        let loadedHeight = .editor.loadedDocumentHeight()

        var residentHeight = 0_f32
        if loadedHeight > 0
        {
            residentHeight = loadedHeight
        }
        else if .fileSize
        {
            let scaledBytes = .virtualHeight * cast(f32, .bytesRead - .residentStart)
            residentHeight = scaledBytes / cast(f32, .fileSize)
        }

        let residentEnd = .residentOffsetY + residentHeight
        let before      = .residentStart > 0 and
                          newPosition.y < oldPosition.y and
                          newPosition.y < .residentOffsetY + viewport.height * Viewer.StreamLookAhead
        let after = .hasMore() and
                    .bytesRead - .residentStart >= Viewer.ResidentWindowSize and
                    newPosition.y > oldPosition.y and
                    newPosition.y + viewport.height * Viewer.StreamLookAhead > residentEnd
        // Only a side that has more of the file can be left. The viewport is measured with the
        // margins of the editor, so at the end of the file it reaches past the last line.
        let outside = (.residentStart > .contentStart and newPosition.y < .residentOffsetY) or
                      (.hasMore() and newPosition.y + viewport.height > residentEnd)
        .pendingSeek = .virtualHeight > 0 and (before or after or outside)
        if .pendingSeek
        {
            .pendingSeekOffset = Viewer.seekOffset(newPosition.y,
                                                   Math.abs(newPosition.y - oldPosition.y),
                                                   viewport.height,
                                                   .residentOffsetY,
                                                   loadedHeight,
                                                   .virtualHeight,
                                                   .residentStart,
                                                   .residentEnd,
                                                   .fileSize)

            // A continuous gesture must have its bytes before the next paint, even when
            // the timer was delayed. Ordinary prefetch still runs on the short timer.
            if outside and Math.abs(newPosition.y - oldPosition.y) <= viewport.height
            {
                if not before and not after and .needsMore()
                {
                    .pendingSeek = false
                    .loadNextChunk()
                }
                else
                {
                    discard .revealOffset(.pendingSeekOffset, "")
                }
            }
        }

        .scheduleMore()
    }

    // Creates the read-only editor that shows the resident window of the file.
    private mtd createEditor()
    {
        with .editor = RichEditCtrl.create(me)
        {
            .dockStyle = .Center
            .style.setFont(me.theme().createDefaultFontFs(me.themeMetrics().defaultFixedFontSize), .Regular)
            .queryTextMarks = func|view = me|(marks)
            {
                view.markDelimiters(marks)
            }

            .querySelectionScope = func|view = me|()->RichEditSelectionScope
            {
                return Viewer.loadedTextSelection(view.residentStart,
                                                  view.residentEnd,
                                                  view.contentStart,
                                                  view.fileSize,
                                                  readFailed: not view.failureReason.isEmpty())
            }
        }
    }

    // Creates the options and zoom controls on the host's line of readings.
    private mtd createReadingControls(info: *Wnd)
    {
        with .optionsButton = Viewer.createInfoOptionsButton(info)
        {
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.code.options") }
        }

        with .zoomLabel = Viewer.createZoomButton(info, "scope.code.zoom", texts().ui_ZoomMenu)
        {
            .dockStyle  = .Right
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.code.zoomMenu") }
        }
    }

    // Colors the editor with the Swag lexer for Swag sources, and with the generic lexer configured
    // for the file's language otherwise.
    private mtd selectLexer()
    {
        let savedName = readLanguageOverride(.fileName)
        if savedName.count
        {
            .languageEvidence = "manual selection"
            if savedName == "Swag"
            {
                .swag         = true
                .languageName = "Swag"
                .useLexer(ref .swagLexer)
                return
            }

            if savedName == "PlainText"
            {
                .language     = .PlainText
                .languageName = displayName(.PlainText)
                .codeLexer.configure(.PlainText)
                .useLexer(ref .codeLexer)
                return
            }

            for language in SourceLanguage where displayName(language) == savedName
            {
                .language     = language
                .languageName = displayName(language)
                .codeLexer.configure(language)
                .useLexer(ref .codeLexer)
                return
            }
        }

        let extension = Path.lowercaseExtension(.fileName)
        if extension == ".swg" or extension == ".swgs"
        {
            .swag             = true
            .languageName     = "Swag"
            .languageEvidence = Format.toString(texts().ui_ExtensionEvidence, extension)
            .useLexer(ref .swagLexer)
        }
        else
        {
            let language = detectLanguage(.fileName)
            .language         = language
            .languageName     = displayName(language)
            .languageEvidence = detectionEvidence(.fileName)
            .codeLexer.configure(language)
            .useLexer(ref .codeLexer)
        }
    }

    // Installs `lexer` behind the one that seeds the first line of the window.
    private mtd useLexer(lexer: IRichEditLexer)
    {
        .lexer.inner = lexer
        .editor.setLexer(ref .lexer)
    }

    // Colors the source as `language`, or as Swag with `swag`, whatever its name says, and colors
    // the lines already shown again. The choice holds for this file only.
    internal mtd highlightAs(language: SourceLanguage, swag = false)
    {
        .language = language
        .swag     = swag
        if swag
        {
            .languageName     = "Swag"
            .languageEvidence = "manual selection"
            .useLexer(ref .swagLexer)
        }
        else
        {
            .languageName     = displayName(language)
            .languageEvidence = "manual selection"
            .codeLexer.configure(language)
            .useLexer(ref .codeLexer)
        }

        discard .requestLexicalState()
        .colorAgain()
        writeLanguageOverride(.fileName, language, swag)
        .startSymbols()
        .showLanguageDetails()
    }

    // Follows scrolling with the resident window, routes the keys the code view answers for, and
    // keeps painting and resizing from reloading text.
    private mtd hookEvents()
    {
        .editor.sigScrollPositionChanged += func|view = me|(_, oldPosition, newPosition)
        {
            view.followScroll(oldPosition, newPosition)
            view.followSymbols()
        }

        .editor.sigCaretMoved += func|view = me|(_)
        {
            view.followSymbols()
        }

        .hookOnChildEvent = func|view = me|(_, evt)
        {
            let zoom = Viewer.requestedZoom(evt, view.zoomPercent)
            if zoom
            {
                if evt is KeyEvent
                {
                    Viewer.sendZoomCommand(view, "scope.code.setZoom", zoom)
                }
                else
                {
                    view.setZoom(zoom)
                }

                return true
            }

            switch evt
            {
            case PaintEvent as paintEvt:
                Viewer.paintResidentText(paintEvt, ref view.repositioning)
                if paintEvt.target is RichEditView
                {
                    view.settleHeight()
                }

                return true

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and
                                          keyEvt.key == .End and
                                          (keyEvt.modifiers == .None or keyEvt.modifiers == .Control):
                view.pauseStreaming = true
                discard view.revealOffset(view.fileSize, "")
                view.repositioning = true
                view.editor.keyPressed(.End, .Control)
                view.repositioning = false
                return true

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and
                                          keyEvt.key == .Home and
                                          (keyEvt.modifiers == .None or keyEvt.modifiers == .Control):
                view.pauseStreaming = false
                discard view.revealOffset(0, "")
                view.repositioning = true
                view.editor.keyPressed(.Home, .Control)
                view.repositioning = false
                return true

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and keyEvt.key == .W and keyEvt.modifiers == .CtrlShift:
                view.sendCommandEvent("scope.code.wrap")
                return true

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and keyEvt.key == .Oem6 and keyEvt.modifiers == .Control:
                view.sendCommandEvent("scope.code.matchingDelimiter")
                return true

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and
                                          (keyEvt.key == .PageDown or keyEvt.key == .PageUp) and
                                          keyEvt.modifiers == .Control and
                                          view.tracksSymbols and
                                          hasSymbols(view.language, view.swag):
                view.sendCommandEvent(keyEvt.key == .PageDown ? "scope.code.nextSymbol" : "scope.code.previousSymbol")
                return true

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and (keyEvt.key == .Down or keyEvt.key == .PageDown or keyEvt.key == .Space):
                view.pauseStreaming = false
                view.scheduleMore()
                return false

            default:
                return false
            }
        }

        .hookOnEvent = func|view = me|(_, evt)
        {
            if evt is ResizeEvent
            {
                view.updateEstimatedHeight()
                view.scheduleMore()
            }

            return false
        }
    }

    // Opens the source stream and reads its first chunk, or records why it cannot be read.
    private mtd startReading()
    {
        .stream = catch File.openReadLive(.fileName) as e
        {
            .showReadError(Viewer.failureText(e))
            return
        }

        let size = catch .stream.size() as e
        {
            .showReadError(Viewer.failureText(e))
            return
        }

        .fileSize = size
        let probe = catch Viewer.probeTextStream(ref .stream) as e
        {
            .showReadError(Viewer.failureText(e))
            return
        }

        .detectedText  = probe
        .encoding      = probe.encoding
        .contentStart  = probe.contentStart
        .residentStart = .contentStart
        .residentEnd   = .contentStart
        .bytesRead     = .contentStart
        catch .stream.seek(.Begin, .contentStart) as e
        {
            .showReadError(Viewer.failureText(e))
            return
        }

        .numberWindow()
        if size <= .contentStart
        {
            .finishLoading()
        }
        else
        {
            .loadNextChunk()
        }
    }
}

impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.code.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    // The count of the whole file arrives: the sheet can give its lines and how they end.
    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .windowLineCount.handles(evt)
        {
            var line: u64
            if .windowLineCount.collect(me, .fileName, ref .lines, ref line) and line
            {
                .setWindowLine(line)
            }

            return
        }

        if .lexLoad.claim(evt)
        {
            .finishLexicalState()
            return
        }

        if .symbolLoad.claim(evt)
        {
            .finishSymbols()
            return
        }

        if evt.task != ref .statisticsTask or not .statisticsTask.isDone()
        {
            return
        }

        let cancelled = .statisticsTask.isCancelled()
        var countError: Swag.Error
        catch { .statistics = try .statisticsTask.take() } into countError
        if .retiring
        {
            return
        }

        if cancelled or .statisticsEncoding != .encoding or .statisticsStart != .contentStart
        {
            .startStatistics()
            return
        }

        .hasStatistics = countError.isEmpty()
        if .hasStatistics
        {
            .showLanguageDetails()
        }

        .services.informationChanged(me)
    }

    mtd impl onPaint(_: *PaintEvent)
    {
        if .pendingSeek
        {
            discard .revealOffset(.pendingSeekOffset, "")
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            if .optionsButton
            {
                .optionsButton.toolTip = appStrings().ui_Options
            }

            if .zoomLabel
            {
                .zoomLabel.toolTip = texts().ui_ZoomMenu
            }
        }

        // A theme carries its own faces: the fixed face is set again in the new one.
        if evt.kind == .ThemeChanged
        {
            .applyMeasure()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        discard .retire()
        .windowLineCount.wait()
        .statisticsTask.wait()
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .loadTimer
        {
            evt.accepted = false
            return
        }

        .stopTimer(ref .loadTimer)
        if .pendingSeek
        {
            let offset = .pendingSeekOffset
            .pendingSeek = false
            discard .revealOffset(offset, "")
            return
        }

        .updateEstimatedHeight()
        if .needsMore()
        {
            .loadNextChunk()
        }

        .scheduleMore()
    }
}

// What the information sheet says of a source file.
impl Panel
{
    // Describes the source in the information sheet: its lines once the whole file is counted,
    // then its language, its encoding and how its lines end.
    mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        var data: MediaInfoData
        data.add(.Text, group: true)
        let evidence = .languageEvidence == "manual selection" ? texts().ui_ManualDetails : .languageEvidence.toString()
        data.add(.Language, Format.toString("% · %", .languageName, evidence))
        data.add(.Encoding, Viewer.encodingName(.encoding))
        if .hasStatistics
        {
            data.addTextStatistics(ref .statistics, withWords: false)
        }

        data.describe(sheet)
    }
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host.contentParent(), host.fileName(), host.services(), host.createInfoGroup(Viewer.InfoOptionsWidth + Viewer.ZoomSlotWidth))
    if not view.failureReason.isEmpty()
    {
        host.reject(view.failureReason)
        view.destroy()
        return
    }

    host.attachView(view)
    host.setDetails(view.languageDetails())
    let json       = Path.hasExtension(host.fileName(), ".json")
    let toml       = Path.hasExtension(host.fileName(), ".toml")
    let properties = Path.hasExtension(host.fileName(), ".properties")
    let config     = properties or Path.hasExtension(host.fileName(), ".ini")
    let xml        = not json and not toml and not config and detectLanguage(host.fileName()) == .Xml
    if json or xml or toml or config
    {
        let reveal = func|view|(offset: u64, length: u64)
        {
            if view.encoding == .Utf8
            {
                discard view.revealOffset(offset, "", caret: true, matchLength: length)
            }
        }

        if json
        {
            view.jsonStructure = JsonTree.Panel.create(host, reveal)
        }
        else if xml
        {
            view.xmlStructure = XmlTree.Panel.create(host, reveal)
        }
        else if toml
        {
            view.tomlStructure = TomlTree.Panel.create(host, reveal)
        }
        else
        {
            view.iniStructure = IniTree.Panel.create(host, reveal, properties ? IniTree.Dialect.Properties : .Ini)
        }

        view.numberWindow()
    }
    else if detectLanguage(host.fileName()) == .Diff
    {
        let outline = DocumentOutline.create(host)
        view.patchOutline  = outline
        view.patchIdentity = viewerFileIdentity(view.fileName)
        outline.toggle.sigCheckedChanged += func|view, outline|(toggle)
        {
            if toggle.isChecked
            {
                outline.startReading(view.fileName, ref loadPatchOutline)
            }
        }

        outline.sigSelected += func|view, outline|(_, offset)
        {
            if view.encoding == .Utf8 and
               not view.patchIdentity.isEmpty() and
               viewerFileIdentity(view.fileName) == view.patchIdentity
            {
                discard view.revealOffset(offset, "", caret: true)
            }
            else
            {
                outline.failure = view.encoding == .Utf8 ? texts().ui_PatchOutlineChanged : texts().err_PatchOutlineEncoding
                outline.refresh()
            }
        }

        view.numberWindow()
    }
    else if hasSymbols(view.language, view.swag)
    {
        let outline = DocumentOutline.create(host)
        outline.follow      = func|view|() { view.markSymbol() }
        outline.sigSelected += func|view|(_, offset) { view.revealSymbol(offset) }
        view.symbolOutline  = outline
        view.numberWindow()
    }

    with var search: Viewer.SearchApi
    {
        .fileEncoding = func|view|()->Text.Encoding => view.encoding
        .revealMatch  = func|view|(match, text)->bool => view.revealOffset(match.offset, text, caret: true, matchLength: match.length)
        .matchBounds  = func|view|(_, bounds)->bool => Viewer.richEditMatchBounds(view.editor, bounds)
        .clear        = func|view|() => Viewer.clearRichEditMatch(view.editor)
    }

    host.setSearch(search)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })

    view.startStatistics()
    view.tracksSymbols = true
    view.startSymbols()
    host.setLifecycle({isLoading: func|view|()->bool => view.loadTimer != null,
                       retire: func|view|()->bool => view.retire()})
}
