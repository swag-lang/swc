#global internal
#global namespace Viewers.PlainText

using Core, Pixel, Gui

private var g_ZoomPercent: u32 = 100

private const HistoryBackCommand     = "scope.text.history.back"
private const HistoryForwardCommand  = "scope.text.history.forward"
private const BookmarkAddCommand     = "scope.text.bookmark.add"
private const BookmarkBackCommand    = "scope.text.bookmark.previous"
private const BookmarkForwardCommand = "scope.text.bookmark.next"
private const BookmarkRenameCommand  = "scope.text.bookmark.rename"

private struct RenameBookmarkOptions
{
    #[CommandLine.ArgParams(help: "Number of the bookmark, from 1.")]
    bookmark: u64
}

// Whether basic text numbers its lines. The choice follows the reader from file to file.
internal var g_LineNumbers: bool

// Whether basic text marks its spaces and tabulations. The choice follows the reader from file to file.
private var g_Blanks: bool

// Width of a tab stop in basic text, in spaces. The choice follows the reader from file to file.
private var g_TabWidth: s32 = 4

// Whether a log opens on its last lines. The choice follows the reader from file to file.
private var g_LogsAtEnd: bool

// Whether basic text uses its fixed-width reading face.
private var g_Monospace: bool

internal func defaultMonospace()->bool => g_Monospace

internal func setDefaultMonospace(enabled: bool)
{
    g_Monospace = enabled
}

internal func opensLogsAtEnd()->bool => g_LogsAtEnd

internal func setOpensLogsAtEnd(enabled: bool)
{
    g_LogsAtEnd = enabled
}

internal func defaultTabWidth()->s32 => g_TabWidth

internal func setDefaultTabWidth(width: s32)
{
    g_TabWidth = width == 2 or width == 4 or width == 8 ? width : 4
}

// Stable identity and smoke input of the text plugin.
const ViewerKey    = "text"
const SmokeFixture = "txt/comprehensive.txt"

// What the text surface owns by name, like every other format-specific viewer.
private const NamedExtensions = ".txt;.text;.log;.nfo;.diz;.rst;.adoc;.asc;.srt;.vtt;.sub;.ssa;.ass;.lrc;.diff;.patch;readme;license;licence;changelog;authors;copying;install;news;todo"

private func pluginName()->string => texts().ui_Name

// Offers the text surface for whatever reads as text, once the formats have had their turn.
//
// Reading the head is a weak question asked alone: a PDF, an office document and a font all open
// with enough printable bytes to pass it, and offering to read one of them as a page of text says
// something untrue about the file. The formats that recognize themselves answer first, so what
// reaches this probe is either a file nothing claimed — an extensionless note, a log named `.dat`,
// a UTF-16 export — or a document whose viewer reads text anyway, where the raw source is a second
// reading of the same thing rather than a contradiction of the first.
private func pluginProbe(content: Viewer.ProbeContent)->bool
{
    if content.claimed and not content.claimedText
    {
        return false
    }

    if not content.head.count
    {
        return false
    }

    return Viewer.probeTextHead(content.head).accepted
}

// Describes the text viewer to the host.
//
// The surface registers the extensions and extensionless names it owns, and answers for any other
// file whose beginning reads as text, whichever encoding spells it.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = ViewerKey
        .resolveName  = ref pluginName
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Text)
        .create       = ref createViewer
        .probe        = ref pluginProbe
        .textual      = true
        .smokeFixture = SmokeFixture
        .addSelectors(NamedExtensions)
    }

    return result
}

private
{
    const StreamChunkSize = 16 * 1024_u64

    const RevealContextSize = 16 * 1024_u64
    const LensHistoryLimit  = 64_u64
    const BookmarkNameLimit = 128_u64

    // Bytes the window is counted over to name the cursor line when the gutter does not ask for it.
    const QuietLineCountLimit = 4 * 1024 * 1024_u64

    // The encodings offered in the action bar, in the order the selector lists them.
    const Encodings: [6] Text.Encoding = [.Utf8, .Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be, .Windows1252]
}

// A session bookmark survives replacement of the resident text window.
internal struct Bookmark
{
    label:  String
    line:   u64
    offset: u64
}

// Text view available for readable content independently of the format-specific viewers.
private struct TextPosition
{
    valid, estimated: bool
    offset, byteOffset, caretColumn, line, column: u64
}

#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late
    {
        info:          *Wnd
        editor:        *RichEditCtrl
        optionsButton: *IconButton
        zoomLabel:     *IconButton
    }

    read:                          Read
    residentText:                  String
    pendingMatchBytes:             u64
    pendingMatch:                  String
    pendingFind:                   bool
    pendingCaret:                  bool     // Whether the window being read is to place the caret at `pendingSeekOffset`.
    pendingCaretColumn:            u64
    pendingHasCaretColumn:         bool
    hasEstimatedLine:              bool
    estimatedLine:                 u64
    pendingNavigation:             Input.Key
    internal lensHistory:          Array!{u64}
    internal lensHistoryIndex:     u64  = Swag.U64.Max
    internal replayingLensHistory: bool
    fileIdentity:                  String
    internal bookmarkIdentity:     String
    internal bookmarks:            Array!{Bookmark}
    internal bookmarksStale:       bool
    internal bookmarksPersistable: bool = true
    retiring:                      bool
    readFailed:                    bool
    fileName:                      String
    fileSize:                      u64
    bytesRead:                     u64
    residentStart:                 u64
    residentEnd:                   u64     // Exclusive end of the decoded source shown in the editor.
    residentOffsetY:               f32
    virtualHeight:                 f32
    loadTimer:                     maybe *Timer
    statisticsTask:                Swag.Task!{TextStatistics}
    hasStatistics:                 bool
    statistics:                    TextStatistics
    statisticsEncoding:            Text.Encoding
    statisticsStart:               u64
    logNavigation:                 LogNavigation
    followLog:                     bool
    hasText:                       bool
    pauseStreaming:                bool
    pendingSeek:                   bool
    pendingSeekOffset:             u64
    repositioning:                 bool
    encoding:                      Text.Encoding
    displayedEncoding:             Text.Encoding
    contentStart:                  u64
    wrapping:                      bool = true
    lineNumbers:                   bool
    blanks:                        bool
    monospace:                     bool
    tabWidth:                      s32  = 4
    windowLine:                    u64     // Number of the resident window's first line, or zero when it is not counted.
    lines:                         Viewer.LineCounter
    windowLineCount:               Viewer.WindowLineCount
    zoomPercent:                   u32  = 100
    services:                      Viewer.HostServices
}

// Reports whether `evt` is the wrap shortcut, Ctrl+Shift+W. The editor's hook and
// the panel both answer it, so the shortcut behaves the same wherever the focus is.
private func isWrapKey(evt: *const KeyEvent)->bool => evt.kind == .Pressed and evt.key == .W and evt.modifiers == .CtrlShift

impl Panel
{
    mtd searchBounds(result: *Math.Rectangle)->bool
    {
        if not .pendingMatch.isEmpty()
        {
            return false
        }

        return Viewer.richEditMatchBounds(.editor, result)
    }

    mtd clearSearch()
    {
        if .pendingFind
        {
            if .read.started and .read.replace
            {
                .read.cancel()
            }

            .pendingSeek  = false
            .pendingFind  = false
            .pendingCaret = false
            .pendingMatch.clear()
        }

        Viewer.clearRichEditMatch(.editor)
    }

    // Returns the number of the line under the cursor in the whole file, or zero when the lines
    // before the resident window are not counted. The editor holds one window of the file, so its
    // own line index starts again at every window.
    mtd currentLine()->u64 => .windowLine ? .windowLine + .editor.cursorLogicalLineIndex() : 0

    // Returns the exact source byte under the caret, even when the whole-file line is unknown.
    mtd currentByteOffset()->u64
    {
        let line = .currentLine()
        var start: u64
        if line
        {
            start = .lines.offsetOfLine(.fileName, line, .encoding, .contentStart)
        }
        else
        {
            // Count only the resident text so a distant line need not force a whole-file scan.
            var residentLines: Viewer.LineCounter
            start = residentLines.offsetOfLine(.fileName,
                                               .editor.cursorLogicalLineIndex() + 1,
                                               .encoding,
                                               .residentStart)
        }

        if start == Swag.U64.Max
        {
            return Swag.U64.Max
        }

        return .offsetOfColumn(start, .editor.cursorLogicalCharPos() + 1).offset
    }

    // Records Lens destinations as file offsets, independent of the resident window.
    private mtd recordLensDestination(offset, from: u64)
    {
        if .replayingLensHistory or offset > .fileSize
        {
            return
        }

        let origin = Math.min(from, .fileSize)

        if not .lensHistory.count
        {
            .lensHistory.add(origin)
            .lensHistoryIndex = 0
        }
        else if .lensHistoryIndex < .lensHistory.count and .lensHistory[.lensHistoryIndex] != origin
        {
            .lensHistory.resize(.lensHistoryIndex + 1)
            .lensHistory.add(origin)
            .lensHistoryIndex = .lensHistory.count - 1
        }

        if .lensHistoryIndex < .lensHistory.count and .lensHistory[.lensHistoryIndex] == offset
        {
            return
        }

        if .lensHistoryIndex != Swag.U64.Max and .lensHistoryIndex + 1 < .lensHistory.count
        {
            .lensHistory.resize(.lensHistoryIndex + 1)
        }

        .lensHistory.add(offset)
        .lensHistoryIndex = .lensHistory.count - 1

        if .lensHistory.count > LensHistoryLimit
        {
            .lensHistory.remove(0, .lensHistory.count - LensHistoryLimit)
            .lensHistoryIndex = .lensHistory.count - 1
        }
    }

    // Opens a Lens destination and records its file offset with the current caret as a return point.
    internal mtd revealLensDestination(offset: u64,
                                       text: string = "",
                                       caret = true,
                                       caretColumn = Swag.U64.Max,
                                       estimatedLine = 0_u64,
                                       matchLength = Swag.U64.Max)->bool
        where ends .lensHistory
        where ends any Application
    {
        if offset > .fileSize
        {
            return false
        }

        let current     = .currentByteOffset()
        let from        = current == Swag.U64.Max ? .residentStart : current
        var destination = Math.min(offset, .fileSize)
        if caretColumn != Swag.U64.Max and caretColumn
        {
            destination = .offsetOfColumn(destination, caretColumn + 1).offset
        }

        if not .revealOffset(offset, text, caret: caret, caretColumn: caretColumn, estimatedLine: estimatedLine, matchLength: matchLength)
        {
            return false
        }

        .recordLensDestination(destination, from)
        return true
    }

    // Returns to a recorded Lens destination, without adding another history visit.
    private mtd navigateLensHistory(direction: s32)->bool
    {
        if not .canNavigateLensHistory(direction)
        {
            return false
        }

        let next = cast(u64, cast(s64, .lensHistoryIndex) + direction)
        .replayingLensHistory = true
        defer .replayingLensHistory = false
        let offset = .lensHistory[next]
        if not .revealOffset(offset, "", caret: true)
        {
            return false
        }

        .lensHistoryIndex = next
        return true
    }

    private mtd canNavigateLensHistory(direction: s32)->bool
    {
        if .lensHistoryIndex == Swag.U64.Max
        {
            return false
        }

        let next = cast(s64, .lensHistoryIndex) + direction
        return next >= 0 and next < cast(s64, .lensHistory.count)
    }

    mtd handleLensHistoryKey(evt: *const KeyEvent)->bool
    {
        let direction = Viewer.historyKeyDirection(evt)
        if not direction or not .canNavigateLensHistory(direction)
        {
            return false
        }

        .sendCommandEvent(direction < 0 ? HistoryBackCommand : HistoryForwardCommand)
        return true
    }

    mtd handleBookmarkKey(evt: *const KeyEvent)->bool
    {
        if evt.kind != .Pressed or evt.modifiers != .CtrlShift
        {
            return false
        }

        if evt.key == .B
        {
            .sendCommandEvent(BookmarkAddCommand)
            return true
        }

        let direction = evt.key == .PageUp ? -1 : evt.key == .PageDown ? 1 : 0
        if not direction or
           .refreshBookmarkStaleness() or
           .bookmarkIndexInDirection(direction) == Swag.U64.Max
        {
            return false
        }

        .sendCommandEvent(direction < 0 ? BookmarkBackCommand : BookmarkForwardCommand)
        return true
    }

    mtd refreshBookmarkStaleness()->bool
    {
        if .bookmarks.isEmpty()
        {
            .bookmarksStale = false
            return false
        }

        let currentIdentity = viewerFileIdentity(.fileName)
        .bookmarksStale = not viewerFileIdentityMatches(.fileName, .bookmarkIdentity, currentIdentity)
        if not .bookmarksStale and currentIdentity != .bookmarkIdentity
        {
            .bookmarkIdentity = currentIdentity
        }

        return .bookmarksStale
    }

    mtd canBookmarkCurrentPosition()->bool
    {
        if .bookmarks.count >= ViewerTextBookmarkLimit or
           .fileIdentity.isEmpty() or
           .refreshBookmarkStaleness() or
           viewerFileIdentity(.fileName) != .fileIdentity
        {
            return false
        }

        return .currentByteOffset() != Swag.U64.Max
    }

    // Stores a named current position after its source file and byte offset are checked.
    internal mtd addCurrentPositionBookmark(label: string)->bool
    {
        if not .canBookmarkCurrentPosition()
        {
            return false
        }

        let line   = .currentLine()
        let offset = .currentByteOffset()
        return .storeBookmark(label, line, offset)
    }

    // Adds a bookmark at an exact byte position; `line` is zero when the whole-file line is unknown.
    internal mtd storeBookmark(label: string, line, offset: u64)->bool
    {
        let name = Latin1.trim(label)
        if name.count == 0 or
           name.count > BookmarkNameLimit or
           offset == Swag.U64.Max or
           offset > .fileSize or
           .bookmarks.count >= ViewerTextBookmarkLimit or
           .fileIdentity.isEmpty() or
           .refreshBookmarkStaleness() or
           viewerFileIdentity(.fileName) != .fileIdentity
        {
            return false
        }

        for bookmark in .bookmarks where Utf8.compare(bookmark.label, name, .Latin1NoCase) == 0
        {
            return false
        }

        if .bookmarks.isEmpty()
        {
            .bookmarkIdentity = .fileIdentity
        }

        .bookmarks.add(Bookmark{String.from(name), line, offset})
        .bookmarksStale = false
        return true
    }

    internal mtd restoreBookmarks(saved: [..] const Bookmark, identity: string)
        where ends .bookmarks
    {
        .bookmarks.clear()
        for bookmark in saved
        {
            .bookmarks.add(bookmark)
        }

        .bookmarkIdentity = identity
        discard .refreshBookmarkStaleness()
    }

    internal mtd renameBookmark(index: u64, label: string)->bool
    {
        if index >= .bookmarks.count
        {
            return false
        }

        let name = Latin1.trim(label)
        if name.count == 0 or name.count > BookmarkNameLimit
        {
            return false
        }

        for bookmark, other in .bookmarks where other != index and
                                                Utf8.compare(bookmark.label, name, .Latin1NoCase) == 0
        {
            return false
        }

        .bookmarks[index].label = String.from(name)
        return true
    }

    mtd navigateToBookmark(index: u64)->bool
    {
        if index >= .bookmarks.count or .refreshBookmarkStaleness()
        {
            return false
        }

        return .revealLensDestination(.bookmarks[index].offset)
    }

    mtd bookmarkIndexInDirection(direction: s32)->u64
    {
        if .bookmarks.isEmpty() or .refreshBookmarkStaleness()
        {
            return Swag.U64.Max
        }

        let currentLine   = .currentLine()
        let currentOffset = .currentByteOffset()
        if currentOffset == Swag.U64.Max
        {
            return Swag.U64.Max
        }

        var found = Swag.U64.Max
        if direction < 0
        {
            var best = 0_u64
            for bookmark, index in .bookmarks where bookmark.offset < currentOffset and
                                                    (not currentLine or not bookmark.line or bookmark.line != currentLine) and
                                                    (found == Swag.U64.Max or bookmark.offset > best)
            {
                found = index
                best  = bookmark.offset
            }
        }
        else
        {
            var best = Swag.U64.Max
            for bookmark, index in .bookmarks where bookmark.offset > currentOffset and
                                                    (not currentLine or not bookmark.line or bookmark.line != currentLine) and
                                                    (found == Swag.U64.Max or bookmark.offset < best)
            {
                found = index
                best  = bookmark.offset
            }
        }

        return found
    }

    mtd navigateBookmark(direction: s32)->bool
    {
        let found = .bookmarkIndexInDirection(direction)
        if found == Swag.U64.Max
        {
            return false
        }

        return .navigateToBookmark(found)
    }

    internal mtd promptBookmarkCurrentPosition()
        where ends any Surface
    {
        if not .canBookmarkCurrentPosition()
        {
            return
        }

        let strings = texts()
        let dialog  = EditDlg.createSingleLine(unwrap .surface, {title: strings.ui_BookmarkCurrentPosition,
                                                                 message: strings.ui_BookmarkNameHint,
                                                                 text: .currentLine() ? Format.toString(strings.ui_BookmarkDefaultName, .currentLine()) :
                                                                 Format.toString(strings.ui_BookmarkOffsetName, .currentByteOffset()),
                                                                 confirmButtonText: strings.ui_BookmarkAdd})
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        if not .addCurrentPositionBookmark(dialog.text())
        {
            MessageDlg.error(.surface,
                             strings.ui_BookmarkNameInvalid,
                             options: {title: strings.ui_BookmarkCurrentPosition})
        }
    }

    internal mtd promptRenameBookmark(index: u64)
        where ends any Surface
    {
        if index >= .bookmarks.count
        {
            return
        }

        let strings = texts()
        let dialog  = EditDlg.createSingleLine(unwrap .surface, {title: Format.toString(strings.ui_RenameBookmark, .bookmarks[index].label),
                                                                 message: strings.ui_BookmarkNameHint,
                                                                 text: .bookmarks[index].label,
                                                                 confirmButtonText: strings.ui_Rename})
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        if not .renameBookmark(index, dialog.text())
        {
            MessageDlg.error(.surface,
                             strings.ui_BookmarkNameInvalid,
                             options: {title: Format.toString(strings.ui_RenameBookmark, .bookmarks[index].label)})
        }
    }

    internal mtd clearBookmarks()
        where ends .bookmarks
    {
        .bookmarks.clear()
        .bookmarkIdentity = .fileIdentity
        .bookmarksStale   = false
    }

    internal mtd confirmClearBookmarks()
        where ends .bookmarks
    {
        if .bookmarks.isEmpty()
        {
            return
        }

        var options: MessageDlgOptions
        options.title = texts().ui_ClearBookmarks
        if MessageDlg.confirm(unwrap .surface, texts().ui_ClearBookmarksMessage, options: options) == Dialog.BtnYes
        {
            .clearBookmarks()
        }
    }

    // Turns a one-based character column into a file byte offset without assuming UTF-8 storage.
    // The read ends at the requested character or the first line break, whichever comes first.
    mtd offsetOfColumn(lineStart, column: u64)->struct {offset: u64, column: u64}
    {
        if column <= 1
        {
            return {lineStart, 1}
        }

        let unit      = Text.unitSize(.encoding)
        let available = .fileSize - Math.min(lineStart, .fileSize)
        let requested = column - 1 > (Swag.U64.Max - 8) / 4 ? Swag.U64.Max : (column - 1) * 4 + 8
        let byteLimit = Math.min(available, requested)
        var file      = catch File.openReadLive(.fileName) { return {lineStart, 1} }
        defer file.close()
        discard catch file.seek(.Begin, lineStart) { return {lineStart, 1} }

        var bytes: Array!{u8}
        bytes.resize(byteLimit)
        let count = catch file.read(bytes.toSlice()) { return {lineStart, 1} }
        bytes.resize(count)
        let source = bytes.toSlice()

        var at      = 0_u64
        var reached = 1_u64
        while at < count
        {
            var width     = unit
            var lineBreak = false
            if .encoding == .Utf8
            {
                let decoded = Utf8.decodeRune(source[at to])
                width     = Math.max(cast(u64, decoded.eat), 1)
                lineBreak = decoded.c == '\n' or decoded.c == '\r'
            }
            else if .encoding == .Utf16Le or .encoding == .Utf16Be
            {
                if count - at < 2
                {
                    break
                }

                let first = .encoding == .Utf16Le ?
                            cast(u16, bytes[at]) | (cast(u16, bytes[at + 1]) << 8) :
                            (cast(u16, bytes[at]) << 8) | cast(u16, bytes[at + 1])
                lineBreak = first == 10 or first == 13
                if first >= 0xD800 and first <= 0xDBFF and count - at >= 4
                {
                    let second = .encoding == .Utf16Le ?
                                 cast(u16, bytes[at + 2]) | (cast(u16, bytes[at + 3]) << 8) :
                                 (cast(u16, bytes[at + 2]) << 8) | cast(u16, bytes[at + 3])
                    if second >= 0xDC00 and second <= 0xDFFF
                    {
                        width = 4
                    }
                }
            }
            else if .encoding == .Utf32Le or .encoding == .Utf32Be
            {
                if count - at < 4
                {
                    break
                }

                let value = .encoding == .Utf32Le ?
                            cast(u32, bytes[at]) | (cast(u32, bytes[at + 1]) << 8) |
                            (cast(u32, bytes[at + 2]) << 16) | (cast(u32, bytes[at + 3]) << 24) :
                            (cast(u32, bytes[at]) << 24) | (cast(u32, bytes[at + 1]) << 16) |
                            (cast(u32, bytes[at + 2]) << 8) | cast(u32, bytes[at + 3])
                lineBreak = value == 10 or value == 13
            }
            else
            {
                lineBreak = bytes[at] == 10 or bytes[at] == 13
            }

            if lineBreak
            {
                return {lineStart + at, reached}
            }

            at      += width
            reached += 1
            if reached == column
            {
                return {lineStart + at, reached}
            }
        }

        return {lineStart + at, reached}
    }

    // Counts decoded characters from `lineStart` to a boundary-aligned byte offset.
    mtd columnAtOffset(lineStart, offset: u64)->u64
    {
        let countLimit = Math.min(offset - Math.min(lineStart, offset), .fileSize - Math.min(lineStart, .fileSize))
        var file       = catch File.openReadLive(.fileName) { return 1 }
        defer file.close()
        discard catch file.seek(.Begin, lineStart) { return 1 }

        var bytes: Array!{u8}
        bytes.resize(countLimit)
        let count = catch file.read(bytes.toSlice()) { return 1 }
        bytes.resize(count)
        let source = bytes.toSlice()

        var at     = 0_u64
        var column = 1_u64
        while at < count
        {
            var width     = 0_u64
            var lineBreak = false
            if .encoding == .Utf8
            {
                let decoded = Utf8.decodeRune(source[at to])
                width     = Math.max(cast(u64, decoded.eat), 1)
                lineBreak = decoded.c == '\n' or decoded.c == '\r'
            }
            else if .encoding == .Utf16Le or .encoding == .Utf16Be
            {
                if count - at < 2
                {
                    break
                }

                let first = .encoding == .Utf16Le ?
                            cast(u16, bytes[at]) | (cast(u16, bytes[at + 1]) << 8) :
                            (cast(u16, bytes[at]) << 8) | cast(u16, bytes[at + 1])
                lineBreak = first == 10 or first == 13
                var size = 2_u64
                if first >= 0xD800 and first <= 0xDBFF and count - at >= 4
                {
                    let second = .encoding == .Utf16Le ?
                                 cast(u16, bytes[at + 2]) | (cast(u16, bytes[at + 3]) << 8) :
                                 (cast(u16, bytes[at + 2]) << 8) | cast(u16, bytes[at + 3])
                    if second >= 0xDC00 and second <= 0xDFFF
                    {
                        size = 4
                    }
                }

                width = size
            }
            else if .encoding == .Utf32Le or .encoding == .Utf32Be
            {
                if count - at < 4
                {
                    break
                }

                let value = .encoding == .Utf32Le ?
                            cast(u32, bytes[at]) | (cast(u32, bytes[at + 1]) << 8) |
                            (cast(u32, bytes[at + 2]) << 16) | (cast(u32, bytes[at + 3]) << 24) :
                            (cast(u32, bytes[at]) << 24) | (cast(u32, bytes[at + 1]) << 16) |
                            (cast(u32, bytes[at + 2]) << 8) | cast(u32, bytes[at + 3])
                lineBreak = value == 10 or value == 13
                width     = 4
            }
            else
            {
                lineBreak = bytes[at] == 10 or bytes[at] == 13
                width     = 1
            }

            if lineBreak
            {
                break
            }

            at     += width
            column += 1
        }

        return column
    }

    // Keeps file-offset jumps on a decoded character boundary for the active encoding.
    mtd alignOffset(offset: u64)->u64
    {
        if .fileSize <= .contentStart
        {
            return .contentStart
        }

        let target = Math.clamp(offset, .contentStart, .fileSize - 1)
        if .encoding != .Utf8
        {
            let unit = Text.unitSize(.encoding)
            return .contentStart + (target - .contentStart) / unit * unit
        }

        if target <= .contentStart
        {
            return .contentStart
        }

        let start = Math.max(.contentStart, target > 3 ? target - 3 : 0)
        var file  = catch File.openReadLive(.fileName) { return target }
        defer file.close()
        discard catch file.seek(.Begin, start) { return target }
        var bytes: [4] u8
        let count = catch file.read(bytes) { return target }
        for index in count where start + index <= target
        {
            let decoded = Utf8.decodeRune(bytes[index until count])
            let width   = Math.max(cast(u64, decoded.eat), 1)
            if start + index + width > target
            {
                return start + index
            }
        }

        return target
    }

    // Resolves a line, line and column, byte offset, or percentage in the active decoder.
    private mtd typedPosition(argument: string)->TextPosition
    {
        let query = Latin1.trim(argument)
        if not query.count
        {
            return {}
        }

        var separator = Swag.U64.Max
        var digits    = true
        for value, index in query
        {
            if value == ':' and separator == Swag.U64.Max and index > 0 and index + 1 < query.count
            {
                separator = index
            }
            else if not Latin1.isDigit(value)
            {
                digits = false
            }
        }

        if digits
        {
            let wantedText = separator == Swag.U64.Max ? query : query[0 until separator]
            let wanted     = catch StrConv.toU64(wantedText) { return {} }
            if not wanted
            {
                return {}
            }

            let sample    = .lines.estimateOffsetOfLine(.fileName, wanted, .encoding, .contentStart)
            var start     = Swag.U64.Max
            var estimated = false
            if sample != Swag.U64.Max
            {
                let anchor   = wanted >= .lines.numberedLine ? .lines.numberedOffset : .contentStart
                let distance = sample >= anchor ? sample - anchor : anchor - sample
                if distance > Viewer.LineCountScanLimit
                {
                    start     = sample
                    estimated = true
                }
            }

            if start == Swag.U64.Max
            {
                start = .lines.offsetOfLine(.fileName, wanted, .encoding, .contentStart)
                if start == Swag.U64.Max
                {
                    if sample == Swag.U64.Max
                    {
                        return {}
                    }

                    start     = sample
                    estimated = true
                }
                else
                {
                    let actualLine = .lines.lineAt(.fileName, start, .encoding, .contentStart)
                    if actualLine != wanted
                    {
                        return {}
                    }
                }
            }

            if estimated
            {
                if start == Swag.U64.Max
                {
                    return {}
                }

                start = .alignOffset(start)
            }

            var column = 0_u64
            if separator != Swag.U64.Max
            {
                column = .offsetOfColumn(start, catch StrConv.toU64(query[separator + 1 to]) orelse 1).column
            }

            return {valid: true, offset: start, caretColumn: column ? column - 1 : 0,
                    line: wanted, column: column, estimated: estimated, byteOffset: 0}
        }

        let isOffset = Utf8.startsWith(query, "0x") or
                       Utf8.startsWith(query, "0X") or
                       Utf8.startsWith(query, "0d") or
                       Utf8.startsWith(query, "0D") or
                       query[query.count - 1] == '%'
        if not isOffset
        {
            return {}
        }

        let target = parseFileOffset(query, 0, .fileSize)
        if target == Swag.U64.Max
        {
            return {}
        }

        let offset      = .alignOffset(target)
        let line        = .lines.lineAt(.fileName, offset, .encoding, .contentStart)
        var start       = offset
        var caretColumn = 0_u64
        if line
        {
            let lineStart = .lines.offsetOfLine(.fileName, line, .encoding, .contentStart)
            if lineStart != Swag.U64.Max
            {
                start       = lineStart
                caretColumn = .columnAtOffset(lineStart, offset) - 1
            }
        }

        return {valid: true, offset: start, caretColumn: caretColumn,
                line: 0, column: 0, estimated: false, byteOffset: offset}
    }

    // Invokes the named position command in the active text viewer.
    mtd goToPosition(argument: string)
        where ends .lensHistory
        where ends any Application
    {
        let position = .typedPosition(argument)
        if position.valid
        {
            discard .revealLensDestination(position.offset,
                                           "",
                                           caret: true,
                                           caretColumn: position.caretColumn,
                                           estimatedLine: position.estimated ? position.line : 0)
        }
    }

    // False leaves non-position queries to the existing whole-file text search.
    mtd describeTypedPosition(results: *Lens.Results)->bool
        where ends .itf
        where ends .style
        where ends me
        where ends results.sections
    {
        if results.prefix != .Line
        {
            return false
        }

        let query    = Latin1.trim(results.query.toString())
        let position = .typedPosition(query)
        if not position.valid
        {
            return false
        }

        let strings = appStrings()
        let section = results.addSection(strings.lens_InFile)
        var title: String
        var lead:  String
        if position.line
        {
            if position.column
            {
                title = Format.toString(strings.lens_GoToLineColumn, position.line, position.column)
                lead  = Format.toString("%:%", position.line, position.column)
            }
            else
            {
                title = Format.toString(strings.lens_GoToLine, position.line)
                lead  = Format.toString("%", position.line)
            }

            if position.estimated
            {
                title = Format.toString("% · %", title, texts().ui_Estimated)
            }
        }
        else
        {
            title = Viewer.jumpRowText(strings.lens_GoToOffset, Format.toString("0x%{X}", position.byteOffset), query)
        }

        with let entry = section.addEntry(title)
        {
            .id     = ViewerCommands.GoToLine
            .target = me
            .arguments.add(Format.toString("position: %", query))
            .lead = lead
        }

        return true
    }

    mtd detailsText()->String
    {
        var result = String.from(.encodingName())
        let line   = .currentLine()
        if .displayedEncoding == .encoding and line
        {
            result += Format.toString(" · %", Format.toString(texts().ui_CurrentLine, line))
            let column = .editor.cursorLogicalCharPos() + 1
            let offset = .currentByteOffset()
            result += Format.toString(" · %", Format.toString(texts().ui_CurrentColumn, column))
            if offset != Swag.U64.Max
            {
                result += Format.toString(" · %", Format.toString(texts().ui_CurrentByte, Format.toString("%{X}", offset)))
            }
        }
        else if .displayedEncoding == .encoding and .hasEstimatedLine
        {
            result += Format.toString(" · %", Format.toString(texts().ui_EstimatedLine, .estimatedLine))
            result += Format.toString(" · %", Format.toString(texts().ui_CurrentColumn, .editor.cursorLogicalCharPos() + 1))
            result += Format.toString(" · %", Format.toString(texts().ui_EstimatedOffset, Format.toString("%{X}", .residentStart)))
        }

        // Statistics describe the byte interpretation that produced them. Switching encoding
        // keeps the already finished worker available for retirement, but its totals must not be
        // presented as facts about the newly decoded document.
        if not .hasStatistics or
           .statisticsEncoding != .encoding or
           .statisticsStart != .contentStart
        {
            return result
        }

        let lines      = .statistics.lines == 1 ? String.from(texts().ui_OneLine) : Format.toString(texts().ui_Lines, .statistics.lines)
        let words      = .statistics.words == 1 ? String.from(texts().ui_OneWord) : Format.toString(texts().ui_Words, .statistics.words)
        let characters = .statistics.characters == 1 ? String.from(texts().ui_OneCharacter) : Format.toString(texts().ui_Characters, .statistics.characters)
        result += Format.toString(" · % · % · %", lines, words, characters)
        return result
    }

    mtd reportStatistics()
    {
        .services.showDetails(me, .detailsText())
    }

    mtd retranslate()
    {
        .optionsButton.toolTip = appStrings().ui_Options
        .zoomLabel.toolTip     = texts().ui_ZoomMenu
        .reportStatistics()
    }

    // Counts lines and words in the background for the current encoding and content start. The
    // totals reach the information band when the count's [[Gui.TaskEvent]] arrives.
    mtd startStatistics()
    {
        .hasStatistics      = false
        .statisticsEncoding = .encoding
        .statisticsStart    = .contentStart

        let view     = me
        let start    = .statisticsStart
        let encoding = .statisticsEncoding
        .statisticsTask.submit(func|view, start, encoding|()->TextStatistics fail => try TextStatisticsCounter.countFile(view.fileName, start, encoding),
                               .taskNotifier(ref .statisticsTask),
                               .Background)
    }

    // Counts again for the current interpretation. A count still running is asked to stop, and
    // its end starts the new one.
    mtd restartStatistics()
    {
        if .statisticsTask.isPending()
        {
            .statisticsTask.cancel()
            return
        }

        .startStatistics()
    }

    // Stops loading and statistics so the viewer can be destroyed. Returns false while the
    // statistics count or the background read is still finishing; the caller retries.
    mtd retire()->bool
    {
        .retiring = true
        .stopLoading()

        .statisticsTask.cancel()
        let lineCountStopped = .windowLineCount.retire()
        let logStopped       = .logNavigation.load.retire()
        let headingsStopped  = .logNavigation.events?.retire() orelse true
        if not lineCountStopped or not logStopped or not headingsStopped or .statisticsTask.isPending()
        {
            return false
        }

        if .read.started
        {
            if not .read.isDone()
            {
                return false
            }

            .read.wait()
        }

        return true
    }

    mtd encodingName()->string => Viewer.encodingName(.encoding)

    // Reports whether the beginning of a file reads as text.
    //
    // The basic renderer is a fallback for textual content, not an alternate spelling of every
    // binary format.
    func supports(fileName: string)->bool => Viewer.probeTextFile(fileName).accepted

    mtd hasMore()->bool => not .readFailed and .bytesRead < .fileSize

    mtd needsMore()->bool
        => .hasMore() and
           not .pauseStreaming and
           Viewer.needsMoreText(.editor, .bytesRead - .residentStart, .residentOffsetY)

    // Extrapolates the full document height from the bytes read so far and places the resident
    // window within it, so the scroll bar spans the whole file while only part of it is loaded.
    // `appended` leaves the window where it is, as text added after it moves none of it.
    mtd updateEstimatedHeight(appended = false)
    {
        let consumed = .bytesRead - .residentStart
        if not consumed
        {
            return
        }

        if .bytesRead >= .fileSize and not .residentStart
        {
            .editor.setEstimatedDocumentHeight(0)
            return
        }

        let loadedHeight = .editor.loadedDocumentHeight()
        if loadedHeight > 0
        {
            .virtualHeight = Math.max(.virtualHeight, loadedHeight * cast(f32, .fileSize) / cast(f32, consumed), loadedHeight)
        }

        if .virtualHeight <= 0
        {
            .residentOffsetY = 0
            return
        }

        // The resident window sits where its first byte falls in the estimate, which is what makes
        // a scroll position name the right part of the file. A raised estimate moves it, and the
        // reader's view moves by as much, so the text on screen stays where it was.
        let previousOffset = .residentOffsetY
        if not appended or .residentStart <= .contentStart
        {
            .residentOffsetY = .fileSize ? .virtualHeight * cast(f32, .residentStart) / cast(f32, .fileSize) : 0
        }

        .editor.setVirtualDocumentRange(.residentOffsetY, .virtualHeight)
        if .repositioning or not .residentStart or .residentOffsetY == previousOffset
        {
            return
        }

        .repositioning = true
        defer .repositioning = false
        let position = .editor.scrollPosition()
        .editor.setScrollPosition(Math.Point{position.x, position.y + .residentOffsetY - previousOffset})
    }

    // Puts a replacement window where the text it shares with the previous one already was.
    private mtd placeWindow(anchored: f32)
    {
        let target = Viewer.placedWindowOffset(.editor, anchored, .residentOffsetY, .residentStart <= .contentStart)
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

    // Schedules the next read when the reader needs one and none is in flight. The short delay
    // lets a burst of scrolling settle on its last position; a read in flight continues the
    // stream itself, from its task event.
    mtd scheduleMore()
        where ends any Application
    {
        if .retiring or .read.started or .loadTimer
        {
            return
        }

        if .pendingSeek or .needsMore()
        {
            .loadTimer = .addTimer(8_ms)
        }
    }

    // Reports whether text is still being read for the view.
    mtd const isStreaming()->bool => .read.started or .pendingSeek or .loadTimer != null

    mtd stopLoading()
        where ends any Application
    {
        .stopTimer(ref .loadTimer)
        .pendingSeek = false
        .pendingHasCaretColumn = false
        if .read.started
        {
            .read.cancel()
        }
    }

    mtd finishLoading()
    {
        .bytesRead = .fileSize
        if not .residentStart
        {
            .editor.setEstimatedDocumentHeight(0)
        }
    }

    mtd showReadError()
    {
        .stopLoading()
        .readFailed = true
        let message = texts().ui_NotText
        if not .hasText
        {
            .editor.setText(message)
        }
        else
        {
            .editor.addText(Format.toString("\n\n%", message))
        }

        .editor.setEstimatedDocumentHeight(0)
    }

    // Publishes a finished read, or starts the next one; never waits for I/O. A newer seek retires
    // the old result before reusing its storage.
    mtd loadNextChunk()
    {
        if .retiring
        {
            return
        }

        if .read.started
        {
            if not .read.isDone()
            {
                return
            }

            .read.wait()
            if .read.wasCancelled()
            {
                .scheduleMore()
                return
            }

            if .read.failed
            {
                if .read.invalidUtf8
                {
                    .applyEncoding(.Windows1252)
                    return
                }

                .showReadError()
                return
            }

            .repositioning = true
            defer .repositioning = false
            let oldPosition = .editor.scrollPosition()
            var anchored: f32
            var keeps = false
            if .read.replace
            {
                keeps = .read.encoding == .displayedEncoding and
                        .hasText and
                        Viewer.anchoredWindowOffset(.editor, .wrapping, .residentText, .residentStart, .residentEnd, .residentOffsetY, .read.text, .read.start, .read.end, .read.encoding, ref anchored)

                .residentStart = .read.start
                .contentStart  = .read.contentStart
                if .statisticsStart != .contentStart
                {
                    .restartStatistics()
                }

                .residentText = .read.text
                .editor.setText(.residentText)
            }
            else
            {
                .residentText += .read.text
                .editor.addText(.read.text)
            }

            .displayedEncoding = .read.encoding
            .bytesRead         = .read.end
            .residentEnd       = .read.end
            .hasText           = .hasText or not .read.text.isEmpty()
            if .read.replace
            {
                .numberWindow()
            }

            .updateEstimatedHeight(appended: not .read.replace)
            .editor.setScrollPosition(oldPosition)
            if keeps
            {
                .placeWindow(anchored)
            }

            if not .pendingMatch.isEmpty() or .pendingCaret
            {
                let at = Math.max(.pendingSeekOffset, .residentStart) - .residentStart
                Viewer.highlightSourceMatch(.editor, .residentText, at, .pendingMatchBytes, .encoding)
                if .pendingHasCaretColumn
                {
                    .editor.setCursorPos(.editor.cursorFromLogicalPosition(0, .pendingCaretColumn))
                    .pendingHasCaretColumn = false
                }

                .pendingMatch.clear()
                .pendingCaret = false
                .pendingFind  = false
            }

            if .pendingNavigation == .Home or .pendingNavigation == .End
            {
                .editor.keyPressed(.pendingNavigation, .Control)
                .pendingNavigation = .None
            }

            .reportStatistics()

            if .read.text.isEmpty() or not .hasMore()
            {
                .finishLoading()
            }

            .read.text.clear()
            return
        }

        if .pendingSeek
        {
            .pendingSeek = false
            let requested = Math.min(.pendingSeekOffset, .fileSize)
            var start     = requested > RevealContextSize ? requested - RevealContextSize : 0

            // A typed column is relative to the target line, so start the window at that line.
            if .pendingHasCaretColumn
            {
                start = requested
            }

            .read.startRead(.fileName, .encoding, start, 64 * 1024, true, me)
        }
        else if .needsMore()
        {
            .read.contentStart = .contentStart
            .read.startRead(.fileName, .encoding, .bytesRead, StreamChunkSize, false, me)
        }

        .scheduleMore()
    }

    // Highlights `text` at `offset` when it already lies in the resident text in the displayed
    // encoding; otherwise cancels the read in progress and reloads there, highlighting the match
    // once it arrives.
    //
    // With `caret`, the caret is placed at `offset` and brought into view even without text to
    // highlight; without it, an empty `text` only loads the part of the file around `offset` and
    // leaves the view where it is.
    mtd revealOffset(offset: u64, text: string, caret = false, caretColumn = Swag.U64.Max, estimatedLine = 0_u64, matchLength = Swag.U64.Max, find = false)->bool
        where ends any Application
    {
        let length = matchLength == Swag.U64.Max ? Viewer.sourceByteCount(text, .encoding) : matchLength
        if (text.count or caret) and
           caretColumn == Swag.U64.Max and
           .displayedEncoding == .encoding and
           not .pendingSeek and
           not (.read.started and .read.replace) and
           offset >= .residentStart and
           offset <= .bytesRead and
           length <= .bytesRead - offset
        {
            Viewer.highlightSourceMatch(.editor, .residentText, offset - .residentStart, length, .encoding)
            .reportStatistics()
            return true
        }

        if .read.started
        {
            .read.cancel()
        }

        .pendingSeek           = true
        .pendingSeekOffset     = Math.min(offset, .fileSize)
        .pendingMatchBytes     = length
        .pendingMatch          = text
        .pendingCaret          = caret
        .pendingFind           = find
        .pendingHasCaretColumn = caretColumn != Swag.U64.Max
        .pendingCaretColumn    = caretColumn == Swag.U64.Max ? 0 : caretColumn
        .hasEstimatedLine      = estimatedLine != 0
        .estimatedLine         = estimatedLine
        .pendingNavigation     = .None
        .readFailed            = false
        .scheduleMore()
        return true
    }

    internal mtd seekFileEnd()
        where ends any Application
    {
        .pauseStreaming = true
        discard .revealOffset(.fileSize, "")
        .pendingNavigation = .End
    }

    // Returns a log that opened at its end to its start, where a restored reading places itself.
    internal mtd leaveFileEnd()
        where ends any Application
    {
        if .pauseStreaming
        {
            .pauseStreaming = false
            discard .revealOffset(0, "")
        }
    }

    // Applies wrapping and line numbers to the editor and to the buttons that switch them.
    mtd updateWrap()
        where ends any Application
    {
        var flags = RichEditFlags.ReadOnly
        if .wrapping
        {
            flags.add(.WordWrap)
        }

        if .lineNumbers and .windowLine
        {
            flags.add(.LineNumbers)
        }

        if .blanks
        {
            flags.add(.DrawBlanks | .DrawLineEndings)
        }

        // The event list keeps the focus while it moves through the text.
        if .isLog()
        {
            flags.add(.ShowFocusSel)
        }

        .editor.tabSize = .tabWidth
        .editor.setFlags(flags)
        .scheduleMore()
    }

    // Counts the lines before the window in its displayed encoding. Without the gutter, the
    // line under the cursor is reported only when a nearby count is available.
    mtd numberWindow()
        where ends any Application
    {
        let limit = .lineNumbers ? Viewer.LineCountScanLimit : QuietLineCountLimit
        .setWindowLine(.windowLineCount.count(me, .fileName, ref .lines, .residentStart, .displayedEncoding, .contentStart, limit))
        .updateWrap()
    }

    private mtd setWindowLine(line: u64)
    {
        .windowLine = line
        if .windowLine
        {
            .hasEstimatedLine = false
            .estimatedLine    = 0
            if .lineNumbers
            {
                .editor.setFirstLineNumber(.windowLine)
            }
        }
    }

    mtd toggleLineNumbers()
        where ends any Application
    {
        .lineNumbers  = not .lineNumbers
        g_LineNumbers = .lineNumbers
        .numberWindow()
    }

    mtd toggleBlanks()
        where ends any Application
    {
        .blanks  = not .blanks
        g_Blanks = .blanks
        .updateWrap()
    }

    // Sets the tab stops of the text every `width` spaces.
    mtd setTabWidth(width: s32)
        where ends any Application
    {
        if width != 2 and width != 4 and width != 8
        {
            return
        }

        .tabWidth  = width
        g_TabWidth = width
        .updateWrap()
    }

    // Rereads the resident window under `encoding`, keeping the reader where they were.
    //
    // A byte-order mark only belongs to the encoding that writes it, so a file read against
    // another one shows its mark as content rather than hiding bytes that mean nothing there.
    mtd applyEncoding(encoding: Text.Encoding)
        where ends any Application
    {
        if encoding == .encoding
        {
            return
        }

        .encoding = encoding
        .lines.reset()
        discard .windowLineCount.retire()

        .contentStart = 0
        discard .revealOffset(.residentStart, "")
        .restartStatistics()
        .reportStatistics()
    }

    mtd toggleWrap()
        where ends any Application
    {
        .wrapping = not .wrapping
        .updateWrap()
    }

    mtd setMonospace(enabled: bool)
    {
        if enabled == .monospace
        {
            return
        }

        .monospace  = enabled
        g_Monospace = enabled
        .applyMeasure()
        .updateEstimatedHeight()
        .scheduleMore()
    }

    mtd setZoom(percent: u32, remember = true)
    {
        .zoomPercent = Viewer.clampZoom(percent)
        if remember
        {
            g_ZoomPercent = .zoomPercent
        }

        .applyMeasure()
        .zoomLabel.setText(Viewer.zoomText(.zoomPercent))
        .updateEstimatedHeight()
    }

    // A fixed-width reading needs the wider source column to keep ordinary tables intact.
    private mtd const readingColumn()->f32
        => (.monospace ? Viewer.CodeColumn : Viewer.ProseColumn) * cast(f32, .zoomPercent) / 100

    // Sets the text in the chosen reading face at the zoom in force.
    mtd applyMeasure()
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let scale = cast(f32, .zoomPercent) / 100
        let size  = cast(u32, Math.max(Math.round(cast(f32, Viewer.ProseFontSize) * scale), 1))
        let theme = .theme()
        let font  = .monospace ? theme.createDefaultFontFs(size) : theme.createDefaultFont(size)
        .editor.style.setFont(font, .Regular)
        Viewer.setLinePitch(.editor, font, size, Viewer.ProsePitch)
        Viewer.centerColumn(.editor, .readingColumn())
    }

    mtd showZoomMenu()
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        Viewer.showZoomChoices(me, .zoomLabel, .zoomPercent, "scope.text.setZoom")
    }
}

impl IWnd for Panel
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        discard .retire()
        .read.wait()
        .windowLineCount.wait()
        .statisticsTask.wait()
        .logNavigation.load.task.wait()
        if let events = .logNavigation.events
        {
            events.load.task.wait()
        }
    }

    // Publishes the statistics count that just ended.
    mtd finishStatistics()
    {
        if not .statisticsTask.isDone()
        {
            return
        }

        // A count that was asked to stop, or that describes an interpretation the reader has
        // since left, is replaced rather than shown.
        let stopped = .statisticsTask.isCancelled()
        var countErrorOutcome: Swag.Error
        var counted: #decltype(expect .statisticsTask.take())
        catch { counted = try .statisticsTask.take() } into countErrorOutcome
        let countError = countErrorOutcome.value()
        if .retiring
        {
            return
        }

        if stopped or .statisticsEncoding != .encoding or .statisticsStart != .contentStart
        {
            .startStatistics()
            return
        }

        .statistics    = counted
        .hasStatistics = countError == null
        .reportStatistics()
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .loadTimer
        {
            evt.accepted = false
            return
        }

        .stopTimer(ref .loadTimer)
        .updateEstimatedHeight()
        .loadNextChunk()
        .scheduleMore()
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .finishLogNavigation(evt)
        {
            return
        }

        if .windowLineCount.handles(evt)
        {
            var line: u64
            if .windowLineCount.collect(me, .fileName, ref .lines, ref line) and line
            {
                .setWindowLine(line)
                if .lineNumbers
                {
                    .updateWrap()
                }

                .reportStatistics()
            }

            return
        }

        if not .read.claim(evt)
        {
            if evt.task != ref .statisticsTask
            {
                evt.accepted = false
            }
            else
            {
                .finishStatistics()
            }

            return
        }

        .updateEstimatedHeight()
        .loadNextChunk()
        .scheduleMore()
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        // A theme carries its own faces: the reading face is set again in the new one.
        switch evt.kind
        {
        case .LanguageChanged: .retranslate()
        case .ThemeChanged:    .applyMeasure()
        case .ChildFocusChanged, .PressedElsewhere, .KeyboardLayoutChanged, .ShortcutsChanged: break
        }

        evt.accepted = evt.kind == .LanguageChanged
    }

    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        if Utf8.startsWith(evt.id, "scope.text.")
        {
            evt.accepted = Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
            return
        }

        evt.accepted = evt.id == ViewerCommands.GoToLine and not evt.arguments.isEmpty()
        if evt.accepted
        {
            let arguments = CommandLine.argumentViews(evt.arguments.toSlice())
            let position  = Commands.isNamed(#typeof(Viewer.PositionOptions), arguments[0]) ? Viewer.positionArgument(arguments.toSlice()) : String.from(arguments[0])
            if not position.isEmpty()
            {
                .goToPosition(position)
            }
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if .handleLensHistoryKey(evt)
        {
            evt.accepted = true
        }
        else if .handleBookmarkKey(evt)
        {
            evt.accepted = true
        }
        else if Viewer.isZoomKey(evt)
        {
            Viewer.sendZoomCommand(me, "scope.text.setZoom", Viewer.zoomAfterKey(evt, .zoomPercent))
        }
        else if isWrapKey(evt)
        {
            .sendCommandEvent("scope.text.wrap")
        }
        else
        {
            evt.accepted = false
        }
    }
}

impl Panel
{
    // Creates the streamed text view of the host's file, with its options and zoom on the line of readings.
    func create(host: Viewer.Host)->*Panel
    {
        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.text")
        {
            // The document host owns the rounded view ground. Keeping the viewer transparent lets
            // those antialiased corners remain visible instead of repainting them with a square view.
            .backgroundStyle = .Transparent
            .fileName        = host.fileName()
            .services        = host.services()
        }

        let probed = Viewer.probeTextFile(host.fileName())
        result.encoding         = probed.encoding
        result.contentStart     = probed.contentStart
        result.lineNumbers      = g_LineNumbers
        result.blanks           = g_Blanks
        result.monospace        = g_Monospace
        result.tabWidth         = g_TabWidth
        result.fileIdentity     = viewerFileIdentity(host.fileName())
        result.bookmarkIdentity = result.fileIdentity
        result.lensHistory.clear()
        result.lensHistoryIndex     = Swag.U64.Max
        result.replayingLensHistory = false

        result.createReadingControls(host)
        result.createEditor()
        result.hookEvents()
        result.startReading()
        if result.isLog()
        {
            result.logNavigation.eventLimit = logEventLimit()
            result.logNavigation.events = LogEvents.create(host, result)
            if g_LogsAtEnd and result.fileSize
            {
                result.seekFileEnd()
            }
        }

        result.numberWindow()
        result.setZoom(g_ZoomPercent)
        result.applyLayout()
        result.scheduleMore()
        result.startStatistics()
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
        .pendingSeek = .displayedEncoding != .encoding or (.virtualHeight > 0 and (before or after or outside))
        .pendingMatch.clear()
        .pendingCaret          = false
        .pendingHasCaretColumn = false
        .pendingNavigation     = .None

        // Returning to resident text also supersedes an in-flight replacement.
        if .read.started and (.pendingSeek or .read.replace)
        {
            .read.cancel()
        }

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
        }

        .scheduleMore()
    }

    // Gives the lens the layout of the text, its encodings and its zoom.
    mtd describeLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
        where entries.positionInvoke keeps me
    {
        Viewer.describeZoomPresets(entries, "scope.text.setZoom", .zoomPercent, me, func(view, percent) { view.setZoom(percent) })
        entries.addPositionCommand("scope.text.bookmark.goTo",
                                   texts().ui_NextBookmark,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       let index = catch StrConv.toU64(position)
                                       {
                                           return
                                       }
                                       if index and index <= view.bookmarks.count
                                       {
                                           discard view.navigateToBookmark(index - 1)
                                       }
                                   },
                                   list: false)

        .describeLogLens(entries)
        let strings = texts()
        discard .refreshBookmarkStaleness()
        let canGoBack          = .canNavigateLensHistory(-1)
        let canGoForward       = .canNavigateLensHistory(1)
        let bookmarkIsStale    = .bookmarksStale
        let canBookmark        = .canBookmarkCurrentPosition()
        let canBookmarkBack    = not bookmarkIsStale and .bookmarkIndexInDirection(-1) != Swag.U64.Max
        let canBookmarkForward = not bookmarkIsStale and .bookmarkIndexInDirection(1) != Swag.U64.Max
        entries.add(strings.ui_Back,
                    .ChevronLeft,
                    func|view = me|() { discard view.navigateLensHistory(-1) },
                    disabled: not canGoBack,
                    defaultKey: {modifiers: .Alt, key: .Left},
                    bindId: HistoryBackCommand)
        entries.add(strings.ui_Forward,
                    .ChevronRight,
                    func|view = me|() { discard view.navigateLensHistory(1) },
                    disabled: not canGoForward,
                    defaultKey: {modifiers: .Alt, key: .Right},
                    bindId: HistoryForwardCommand)
        entries.add(strings.ui_BookmarkCurrentPosition,
                    .GoTo,
                    func|view = me|() { view.promptBookmarkCurrentPosition() },
                    disabled: not canBookmark,
                    defaultKey: {modifiers: Input.KeyModifiers.Control | .Shift, key: .B},
                    bindId: BookmarkAddCommand)
        entries.add(strings.ui_PreviousBookmark,
                    .ChevronLeft,
                    func|view = me|() { discard view.navigateBookmark(-1) },
                    disabled: not canBookmarkBack,
                    defaultKey: {modifiers: Input.KeyModifiers.Control | .Shift, key: .PageUp},
                    bindId: BookmarkBackCommand)
        entries.add(strings.ui_NextBookmark,
                    .ChevronRight,
                    func|view = me|() { discard view.navigateBookmark(1) },
                    disabled: not canBookmarkForward,
                    defaultKey: {modifiers: Input.KeyModifiers.Control | .Shift, key: .PageDown},
                    bindId: BookmarkForwardCommand)
        entries.add(strings.ui_ClearBookmarks,
                    .Edit,
                    func|view = me|() { view.confirmClearBookmarks() },
                    disabled: .bookmarks.isEmpty(),
                    bindId: "scope.text.bookmark.clear")
        entries.addArgumentCommand(BookmarkRenameCommand,
                                   strings.ui_RenameBookmark,
                                   .Edit,
                                   func|view = me|(arguments)
                                   {
                                       var options: RenameBookmarkOptions
                                       discard catch Commands.parse(ref options, arguments)
                                       {
                                           return
                                       }
                                       if options.bookmark and options.bookmark <= view.bookmarks.count
                                       {
                                           view.promptRenameBookmark(options.bookmark - 1)
                                       }
                                   },
                                   disabled: .bookmarks.isEmpty(),
                                   list: false,
                                   argumentHelp: "Use bookmark: with the one-based number of the bookmark to rename.",
                                   argumentType: RenameBookmarkOptions)
        for bookmark, index in .bookmarks
        {
            let name        = bookmark.label
            let line        = bookmark.line
            let stale       = bookmarkIsStale
            let destination = entries.addOptionInvocation("scope.text.bookmark.goTo",
                                                          "position",
                                                          Format.toString("%", index + 1),
                                                          name,
                                                          .GoTo,
                                                          disabled: stale)
            if destination
            {
                destination.detail = stale ? strings.ui_BookmarkStale :
                                     line ? Format.toString(strings.ui_BookmarkLine, line) :
                                     Format.toString(strings.ui_BookmarkOffset, bookmark.offset)
            }

            entries.addOptionInvocation(BookmarkRenameCommand,
                                        "bookmark",
                                        Format.toString("%", index + 1),
                                        Format.toString(strings.ui_RenameBookmark, name),
                                        .Edit)
        }

        entries.add(strings.ui_Wrap, .Wrap, func|view = me|() { view.toggleWrap() }, checked: .wrapping, defaultKey: {modifiers: .CtrlShift, key: .W}, bindId: "scope.text.wrap")
        entries.add(strings.ui_Numbers, .LineNumbers, func|view = me|() { view.toggleLineNumbers() }, checked: .lineNumbers, bindId: "scope.text.numbers")
        entries.add(strings.ui_Blanks, .Whitespace, func|view = me|() { view.toggleBlanks() }, checked: .blanks, bindId: "scope.text.blanks")

        for width in Viewer.TabWidths where entries.query.count or entries.collectingShortcuts or entries.collectingCommands
        {
            entries.add(Viewer.tabWidthRowText(strings.ui_TabWidth, width), .FitWidth, func|view = me, width|() { view.setTabWidth(width) }, checked: .tabWidth == width, bindId: Format.toString("scope.text.tabWidth.%", width))
        }

        entries.add(strings.ui_Monospace, .MatchCase, func|view = me|() { view.setMonospace(not view.monospace) }, checked: .monospace, bindId: "scope.text.monospace")
        describeEncodingCommands(me, entries, "scope.text")

        entries.addZoom(.In, .zoomPercent, func|view = me, percent = Viewer.zoomTarget(.In, me.zoomPercent)|() { view.setZoom(percent) })
        entries.addZoom(.Out, .zoomPercent, func|view = me, percent = Viewer.zoomTarget(.Out, me.zoomPercent)|() { view.setZoom(percent) })
        entries.addZoom(.Reset, .zoomPercent, func|view = me, percent = Viewer.zoomTarget(.Reset, me.zoomPercent)|() { view.setZoom(percent) })
        entries.add(appStrings().cmd_ZoomMenu, .ZoomLevels, func|view = me|() { view.showZoomMenu() }, bindId: "scope.text.zoomMenu")
        entries.add(appStrings().cmd_Options, .Options, func|view = me|() { view.showOptions() }, bindId: "scope.text.options")
    }

    // Opens the text presentation and encoding choices.
    mtd showOptions()
        where ends any IconButton
        where ends any SurfaceWnd
        where ends me
    {
        let sheet = OptionSheet.View.create(.optionsButton, func|view = me|(page) { view.describeOptions(page) }, owner: me)
        sheet.doModal(.optionsButton, autoDestroy: true)
    }

    mtd describeOptions(page: *OptionSheet.Page)
    {
        describeReadingOptions(me, page, "scope.text")
        let icon = .theme().icon(.MatchCase, themeRowIconSize(.themeMetrics()))
        page.addToggle(texts().ui_Monospace, .monospace, func|view = me|(_) { view.sendCommandEvent("scope.text.monospace") }, icon: icon)
    }

    // Creates the options and the zoom of the text on the line of readings.
    private mtd createReadingControls(host: Viewer.Host)
    {
        .info = host.createInfoGroup(Viewer.InfoOptionsWidth + Viewer.ZoomSlotWidth)
        with .optionsButton = Viewer.createInfoOptionsButton(.info)
        {
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.text.options") }
        }

        with .zoomLabel = Viewer.createZoomButton(.info, "scope.text.zoom", texts().ui_ZoomMenu)
        {
            .dockStyle  = .Right
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.text.zoomMenu") }
        }
    }

    // Creates the read-only editor that shows the resident window of the file.
    private mtd createEditor()
    {
        with .editor = RichEditCtrl.create(me)
        {
            .dockStyle   = .Center
            .marginLeft  = Viewer.ColumnInset
            .marginRight = Viewer.ColumnInset
            .style.setFont(me.theme().createDefaultFont(Viewer.ProseFontSize), .Regular)
            .querySelectionScope = func|view = me|()->RichEditSelectionScope
            {
                return Viewer.loadedTextSelection(view.residentStart,
                                                  view.residentEnd,
                                                  view.contentStart,
                                                  view.fileSize,
                                                  readFailed: view.readFailed)
            }

            .sigScrollPositionChanged += func|view = me|(_, oldPosition, newPosition)
            {
                view.followScroll(oldPosition, newPosition)
            }

            // The column follows the width the editor really has: the panel is told of its own
            // resize before it places the editor, and would centre the text on the previous width.
            .hookOnEvent = func|view = me|(_, evt)
            {
                if evt is ResizeEvent
                {
                    Viewer.centerColumn(view.editor, view.readingColumn())
                }

                return false
            }
        }
    }

    // Routes the keys the text view answers for, and keeps painting and resizing from reloading text.
    private mtd hookEvents()
    {
        .hookOnChildEvent = func|view = me|(_, evt)
        {
            let zoom = Viewer.requestedZoom(evt, view.zoomPercent)
            if zoom
            {
                view.setZoom(zoom)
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

            case KeyEvent as keyEvt where isWrapKey(keyEvt):
                view.sendCommandEvent("scope.text.wrap")
                return true

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and
                                          keyEvt.key == .End and
                                          (keyEvt.modifiers == .None or keyEvt.modifiers == .Control):
                view.seekFileEnd()
                return true

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and
                                          keyEvt.key == .Home and
                                          (keyEvt.modifiers == .None or keyEvt.modifiers == .Control):
                view.pauseStreaming = false
                discard view.revealOffset(0, "")
                view.pendingNavigation = .Home
                return true

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and (keyEvt.key == .Down or keyEvt.key == .PageDown):
                view.pauseStreaming = false
                view.scheduleMore()
                let line = view.editor.cursorLogicalLineIndex()
                keyEvt.target!.processEvent(evt)
                if view.editor.cursorLogicalLineIndex() != line
                {
                    view.reportStatistics()
                }

                return keyEvt.accepted

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and keyEvt.key == .Space:
                view.pauseStreaming = false
                view.scheduleMore()
                return false

            case KeyEvent as keyEvt where keyEvt.kind == .Pressed and
                                          view.editor.commandForShortcut(keyEvt.key, keyEvt.modifiers) != .None:
                let line = view.editor.cursorLogicalLineIndex()
                keyEvt.target!.processEvent(evt)
                if view.editor.cursorLogicalLineIndex() != line
                {
                    view.reportStatistics()
                }

                return keyEvt.accepted

            // A press is left to its own route: an ancestor, such as the workspace that makes
            // this pane the active one, has to see it. The release then reports where it led.
            case MouseEvent as mouseEvt where mouseEvt.kind == .Released:
                mouseEvt.target!.processEvent(evt)
                view.reportStatistics()
                return mouseEvt.accepted

            case MouseEvent as mouseEvt where mouseEvt.kind == .Move:
                let line = view.editor.cursorLogicalLineIndex()
                mouseEvt.target!.processEvent(evt)
                if view.editor.cursorLogicalLineIndex() != line
                {
                    view.reportStatistics()
                }

                return mouseEvt.accepted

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

    // Measures the file and starts reading its first chunk, or shows why it cannot be read.
    private mtd startReading()
    {
        var openErrorOutcome: Swag.Error
        var stream: #decltype(expect File.openReadLive(.fileName))
        catch { stream = try File.openReadLive(.fileName) } into openErrorOutcome
        let openError = openErrorOutcome.value()
        if openError != null
        {
            .showReadError()
            return
        }

        let size = catch stream.size()
        {
            .showReadError()
            return
        }

        .fileSize = size
        if not size
        {
            return
        }

        // A byte-order mark is part of the file and not part of the text, so reading starts past
        // it and every offset the view reports stays a file offset.
        .bytesRead     = .contentStart
        .residentStart = .contentStart
        .residentEnd   = .contentStart
        .loadNextChunk()
    }
}

// What the information sheet says of a text file.
impl Panel
{
    // Describes the text in the information sheet: its lines, words and characters once they are
    // counted for the encoding in force, then that encoding and how its lines end. Where the
    // cursor stands is a reading of the foot of the document, not of the file.
    mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        var data: MediaInfoData
        data.add(.Text, group: true)
        data.add(.Encoding, .encodingName())
        var longestLine = 0_u64
        if .hasStatistics and .statisticsEncoding == .encoding and .statisticsStart == .contentStart
        {
            data.addTextStatistics(ref .statistics)
            longestLine = .statistics.longestLine
        }

        data.describe(sheet)
        if longestLine
        {
            sheet.addLink(Format.toString(appStrings().lens_GoToLine, longestLine), ViewerCommands.TextLongestLine)
        }
    }

    // Reveals the current longest line when its information-sheet command is received.
    mtd revealLongestLine()->bool
    {
        if not .isLocallyVisible() or
           not .hasStatistics or
           .statisticsEncoding != .encoding or
           .statisticsStart != .contentStart or
           not .statistics.longestLine
        {
            return false
        }

        let line   = .statistics.longestLine
        let offset = .lines.offsetOfLine(.fileName, line, .encoding, .contentStart)
        if offset != Swag.U64.Max
        {
            return .revealLensDestination(offset, "", caret: true)
        }

        let estimate = .lines.estimateOffsetOfLine(.fileName, line, .encoding, .contentStart)
        if estimate == Swag.U64.Max
        {
            return false
        }

        return .revealLensDestination(estimate, "", caret: true, estimatedLine: line)
    }
}

private func encodingCommandId(prefix: string, encoding: Text.Encoding)->String
    => Format.toString("%.encoding.%", prefix, Format.toString("%", encoding).toLower())

// Both readers list the same formats and mark the decoder currently in use.
func describeEncodingCommands!{T}(view: *T, entries: *Viewer.LensEntries, bindPrefix: string)
{
    for encoding in Encodings where entries.query.count or entries.collectingShortcuts or entries.collectingCommands
    {
        let name = Format.toString("% · %", texts().ui_Encoding, Viewer.encodingName(encoding))
        entries.add(name,
                    .FileCode,
                    func|view, encoding|() { view.applyEncoding(encoding) },
                    checked: encoding == view.encoding,
                    bindId: encodingCommandId(bindPrefix, encoding))
    }
}

// Builds the reading options shared by the basic text and source-code viewers.
func describeReadingOptions!{T}(view: *T, page: *OptionSheet.Page, bindPrefix: string)
{
    let strings = texts()
    let theme   = view.theme()
    let size    = themeRowIconSize(view.themeMetrics())
    page.addToggle(strings.ui_Wrap, view.wrapping, func|view, bindPrefix|(_) { view.sendCommandEvent(Format.toString("%.wrap", bindPrefix)) }, icon: theme.icon(.Wrap, size))
    page.addToggle(strings.ui_Numbers, view.lineNumbers, func|view, bindPrefix|(_) { view.sendCommandEvent(Format.toString("%.numbers", bindPrefix)) }, icon: theme.icon(.LineNumbers, size))
    page.addToggle(strings.ui_Blanks, view.blanks, func|view, bindPrefix|(_) { view.sendCommandEvent(Format.toString("%.blanks", bindPrefix)) }, icon: theme.icon(.Whitespace, size))

    let tabWidths = func|view, bindPrefix|(widths: *OptionSheet.Page)
    {
        for width in Viewer.TabWidths
        {
            widths.addChoice(Format.toString("%", width), width == view.tabWidth, func|view, bindPrefix, width|() { view.sendCommandEvent(Format.toString("%.tabWidth.%", bindPrefix, width)) })
        }
    }

    page.addLink(strings.ui_TabWidth, Format.toString("%", view.tabWidth), tabWidths, icon: theme.icon(.FitWidth, size))

    let encodings = func|view, bindPrefix|(choices: *OptionSheet.Page)
    {
        for encoding in Encodings
        {
            choices.addChoice(Viewer.encodingName(encoding), encoding == view.encoding, func|view, bindPrefix, encoding|() { view.sendCommandEvent(encodingCommandId(bindPrefix, encoding)) })
        }
    }

    page.addLink(strings.ui_Encoding, Viewer.encodingName(view.encoding), encodings, icon: theme.icon(.FileCode, size))
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)
    host.attachView(view)
    host.setDetails(view.detailsText())
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })

    with var search: Viewer.SearchApi
    {
        .fileEncoding = func|view|()->Text.Encoding => view.encoding
        .revealMatch  = func|view|(match, text)->bool => view.revealOffset(match.offset, text, caret: true, matchLength: match.length, find: true)
        .matchBounds  = func|view|(_, bounds)->bool { return view.searchBounds(bounds) }
        .clear        = func|view|() => view.clearSearch()
    }

    host.setSearch(search)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })

    with var lifecycle: Viewer.LifecycleApi
    {
        .isLoading = func|view|()->bool => view.isStreaming()
        .retire    = func|view|()->bool => view.retire()
    }

    host.setLifecycle(lifecycle)
}
