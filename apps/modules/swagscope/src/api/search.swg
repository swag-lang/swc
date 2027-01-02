#global public
#global namespace Viewer

using Core, Gui, Pixel

internal func isByteRangeInBounds(count, offset, length: u64)->bool => offset <= count and length <= count - offset

// Options shared by file-backed and plugin-owned text searches.
struct SearchOptions
{
    public
    {
        matchCase:         bool     // Whether letter case has to match.
        wholeWord:         bool     // Whether word characters may touch either side of a match.
        regularExpression: bool     // Whether the query is a regular expression rather than literal text.
        expression:        maybe *Parser.RegExp     // Compiled expression borrowed for one synchronous collection.
    }
}

// Identifies one searchable location owned by a viewer.
//
// `major` and `minor` identify containers such as a PDF page or table cell. `offset` is a byte
// offset inside that container, or inside the source file when both container indexes are zero.
struct SearchMatch
{
    public
    {
        major:  u64     // Zero-based outer container index, such as a page or row.
        minor:  u64     // Zero-based inner container index, such as a span or cell.
        offset: u64     // Byte offset within the container, or within the file for zero indexes.
        length: u64     // Matched length in bytes; zero places the reader at `offset`, as a line jump does.
    }
}

// Reveals one exact match without loading the preceding file content.
alias RevealSearchMatch = func||(SearchMatch, string)->bool

// Returns the rendered bounds of one revealed match in surface coordinates.
//
// Report the band the view itself paints over the occurrence, exactly. The application draws one
// marker around what it is given, so a band that is not the one being framed leaves two
// rectangles of different sizes over one word. Report the wording rather than the line, the row
// or the cell that carries it, so the marker is the size of what was found in every viewer.
alias SearchMatchBounds = func||(SearchMatch, *Math.Rectangle)->bool

// Removes presentation left by the last revealed match.
alias ClearSearch = func||()

// Collects every logical-text match owned by a viewer, and reports whether the collection is
// complete.
//
// The host starts a query with `progress` at zero and an empty array. A viewer whose text is
// produced in the background appends what it can already answer for, records where it stopped
// in `progress`, and answers false; the host then calls again, with the same query, options,
// progress and array, until the viewer answers true. A viewer that has everything at hand
// appends every match and answers true at once.
alias CollectSearchMatches = func||(string, SearchOptions, *u64, *Array!{SearchMatch})->bool

// Reports how a viewer-owned regular expression search ended.
struct RegexSearchReport
{
    public
    {
        error:          String     // User-facing error. A failed search publishes no matches.
        invalidPattern: bool       // The shared field should mark the expression as invalid.
        cancelled:      bool       // The search stopped before it could publish matches.
        capped:         bool       // The result contains the first matches up to the shared limit.
    }
}

// Reads the terminal report once the viewer's collector answers true.
//
// Registering this callback with [[Viewer.SearchApi.collectMatches]] makes that collector own
// regular-expression parsing, validation, and work limits. The host leaves
// [[Viewer.SearchOptions.expression]] empty. The collector appends matches only when it can
// publish the finished result. The host calls [[Viewer.SearchApi.clear]] to discard an unfinished
// result when the query changes or is cancelled.
alias ReportRegexSearch = func||()->RegexSearchReport

// Says what a complete search of a query could not read, when the viewer knows a reason the
// reader cannot see on screen — a scanned page holds a picture of words, not words — or returns an
// empty string to leave the plain count. The host gives it beside a count of nothing, as why, and
// beside a count of matches, as what the count leaves out.
alias ExplainSearch = func||(string)->String

// Applies the shared query as a live visibility filter owned by the viewer.
alias ApplySearchFilter = func||(string, SearchOptions)

// Describes viewer-specific wording and option visibility for the shared search field.
struct SearchPresentation
{
    public
    {
        placeholder:       String          // Short query hint shown while the search field is empty.
        toolTip:           String          // Longer syntax help owned by the presentation value.
        filterPlaceholder: String          // Short hint used when this viewer is in filter mode.
        filterToolTip:     String          // Longer filter help owned by the presentation value.
        useTextOptions:    bool = true     // Whether case, whole-word, and regular-expression options apply.
        canFilter:         bool            // Whether the shared field can switch from finding to filtering.
    }
}

// Describes the active viewer's search syntax in the application's current language.
alias DescribeSearch = func||(*SearchPresentation)

// A byte range in a streamed source. `length` bytes beginning at `offset` are searched; the
// half-open interval is [offset, offset + length). Matches must fit entirely inside it. A zero
// length means no range was requested, so the host searches the whole file.
struct SearchByteRange
{
    public
    {
        offset: u64     // Absolute byte offset of the first searchable byte.
        length: u64     // Number of searchable bytes beginning at `offset`.
    }
}

// Describes a streamed-file search prepared by a viewer.
struct SearchPlan
{
    public
    {
        span:      u64        // Greatest number of source bytes one match can cover.
        byteRange: SearchByteRange     // Absolute half-open range; length zero searches the whole file.
        error:     String     // Explanation shown beside the shared field when the query is invalid.
    }
}

// Parses a viewer-specific query before the host opens and scans the file.
alias PrepareSearch = func||(string, *SearchPlan)->EditBoxCheckResult

// Collects candidates inside one host-owned streamed source window.
alias CollectFileMatches = func||(string, u64, *Array!{SearchMatch})

// Lets a viewer borrow the host-owned result index while the current query remains active.
alias UseSearchMatches = func||(maybe *Array!{SearchMatch})

// Configures the optional search behavior of one attached document view.
//
// A null `collectMatches` asks the host to scan file bytes. Callbacks capture the concrete
// viewer pointer by value. The host copies the callbacks and invokes them only while the
// attached view is alive; the captured pointers borrow that view.
struct SearchApi
{
    public
    {
        revealMatch:        maybe RevealSearchMatch           // Makes one host-selected match visible.
        matchBounds:        maybe SearchMatchBounds           // Reports the revealed match geometry.
        clear:              maybe ClearSearch                 // Removes the current match presentation.
        collectMatches:     maybe CollectSearchMatches        // Replaces host file scanning with viewer search.
        filter:             maybe ApplySearchFilter           // Reuses the shared query as a viewer-owned visibility filter.
        describe:           maybe DescribeSearch              // Supplies localized query presentation.
        prepare:            maybe PrepareSearch               // Validates a streamed-file query before scanning.
        collectFileMatches: maybe CollectFileMatches          // Scans one host-owned streamed source window.
        useMatches:         maybe UseSearchMatches            // Borrows the active host result index.
        explainSearch:      maybe ExplainSearch               // Says what a complete search could not read, when the viewer knows.
        fileEncoding:       maybe func||()->Text.Encoding     // Active decoder when the host starts a text search; defaults to UTF-8.
        reportRegexSearch:  maybe ReportRegexSearch           // Delegates regex compilation and reads the result status.
    }
}

// Reports whether `match` is bounded by non-word runes in `source`.
func isWholeWordMatch(source: string, match, length: u64)->bool => Text.isWholeWordMatch(source, match, length)

// Prepares the shared text matcher with the viewer search options.
//
// A compiled expression in `options` is borrowed for the matcher's lifetime; the matcher owns a
// compiled expression when the option is empty. Invalid regular expressions fail.
func createNameMatcher(query: string, options: SearchOptions)->Text.NameMatcher fail
    where result from options
{
    return try Text.NameMatcher.create(query,
                                       {
                                           matchCase: options.matchCase,
                                           wholeWord: options.wholeWord,
                                           regularExpression: options.regularExpression,
                                           comparisonType: .UnicodeNoCase},
                                       options.expression)
}

// Prepares the shared list filter with the viewer search options.
//
// Words can match in any order; see [[Core.Text.NameFilter]] for the syntax. Enable `wildcards` when
// the filtered texts are file names. Invalid regular expressions fail.
func createNameFilter(query: string, options: SearchOptions, wildcards = false)->Text.NameFilter fail
{
    return try Text.NameFilter.create(query,
                                      {
                                          matchCase: options.matchCase,
                                          wholeWord: options.wholeWord,
                                          regularExpression: options.regularExpression,
                                          comparisonType: .UnicodeNoCase},
                                      wildcards)
}

// Appends every non-overlapping match in one text container.
func collectTextMatches(source, query: string, options: SearchOptions, major, minor, baseOffset: u64, result: *Array!{SearchMatch})
    where ends result
{
    if not query.count
    {
        return
    }

    var matcher = catch createNameMatcher(query, options)
    {
        return
    }

    collectTextMatches(source, ref matcher, major, minor, baseOffset, result)
}

// Appends matches from a prepared query without recompiling it for each text field.
func collectTextMatches(source: string, matcher: *Text.NameMatcher, major, minor, baseOffset: u64, result: *Array!{SearchMatch})
    where matcher keeps source
    where ends any Parser.RegExp
    where ends matcher
    where ends result
{
    for span in matcher.findAll(source)
    {
        result.add(SearchMatch{major, minor, baseOffset + span.start, span.length})
    }
}

// Finds stable matches in one text window, returning the first unsearched file offset.
internal func collectFileTextMatches(bytes, query: string, encoding: Text.Encoding, options: SearchOptions, baseOffset, firstOffset, stableEnd: u64, result: *Array!{SearchMatch})->u64
    where ends result
{
    var decoded: String
    var text = bytes
    if encoding != .Utf8
    {
        decoded = Text.decode(cast([..] const u8, bytes), encoding)
        text    = decoded
    }

    // Keep the carried prefix for boundary checks, but begin matching where the preceding
    // read stopped so repeated literals keep the same phase across reads.
    let start = decodedTextOffset(text, firstOffset - baseOffset, encoding)
    var rules = options
    rules.wholeWord = false
    var matcher = catch createNameMatcher(query, rules)
    {
        return stableEnd
    }

    var decodedOffset = start
    var sourceOffset  = firstOffset
    for span in matcher.findAll(text[start to])
    {
        let begin = start + span.start
        let end   = begin + span.length
        let at    = sourceOffset + sourceByteCount(text[decodedOffset until begin], encoding)
        if at >= stableEnd
        {
            break
        }

        let length = sourceByteCount(text[begin until end], encoding)
        if not options.wholeWord or isWholeWordMatch(text, begin, span.length)
        {
            result.add({offset: at, length: length})
        }

        sourceOffset  = at + length
        decodedOffset = end
    }

    return Math.max(stableEnd, sourceOffset)
}

// Reads the matched wording for a rendered view. The query may be a pattern rather than text.
internal func readMatchText(fileName: string, match: SearchMatch)->String fail
{
    var stream = try File.openReadLive(fileName)
    var bytes: Array!{u8}
    bytes.resize(match.length)
    if not try stream.readExactAt(match.offset, bytes.toSlice())
    {
        return {}
    }

    return String.from(cast(string, bytes.toSlice()))
}

// Reports whether a non-empty regular-expression query can be compiled.
func patternIsValid(query: string, options: SearchOptions)->bool
{
    if not query.count or not options.regularExpression
    {
        return true
    }

    var matcherError: Swag.Error
    discard catch createNameMatcher(query, options) into matcherError
    return matcherError.value() == null
}

// Selects a source-file byte range in a decoded editor window.
func highlightSourceMatch(editor: *RichEditCtrl, decoded: string, at, length: u64, encoding: Text.Encoding)
{
    let begin = decodedTextOffset(decoded, at, encoding)
    let count = decodedTextOffset(decoded[begin to], length, encoding)
    highlightRichEditMatch(editor, decoded, begin, count)
}

// Selects an exact UTF-8 byte range in a rich editor whose text came from `source`.
//
// `source` is the text as it was handed to the editor, so a byte offset in it names an authored
// line and a rune inside it. The editor is asked to turn that pair into a cursor, because word
// wrap has since split those lines and an authored index is not a display index.
func highlightRichEditMatch(editor: *RichEditCtrl, source: string, start, length: u64)
{
    // Converts a byte offset in `source` into an authored line and rune position, ignoring carriage
    // returns.
    func cursorAt(source: string, byteOffset: u64)->RichEditCursor
    {
        var result: #returntype
        var scan = 0_u64
        while scan < Math.min(byteOffset, source.count)
        {
            let {c, eat} = Utf8.decodeRune(source[scan to])
            if not eat
            {
                break
            }

            scan += eat
            advanceSourceCursor(ref result, c)
        }

        return result
    }

    let first = cursorAt(source, start)
    let last  = cursorAt(source, Math.min(start + length, source.count))
    editor.setSelection(editor.cursorFromLogicalPosition(first.lineIndex, first.charPosInLine), editor.cursorFromLogicalPosition(last.lineIndex, last.charPosInLine))
    editor.ensureSelectionIsVisible(center: true)
    editor.invalidate()
}

private func advanceSourceCursor(cursor: *RichEditCursor, c: rune)
{
    if c == '\n'
    {
        cursor.lineIndex     += 1
        cursor.charPosInLine = 0
    }
    else if c != '\r'
    {
        cursor.charPosInLine += 1
    }
}

// Selects the first occurrence already on screen, without queuing a caret scroll.
internal func selectVisibleSourceMatch(editor: *RichEditCtrl, text: string, encoding: Text.Encoding, residentStart, residentEnd: u64, matches: [..] const SearchMatch)->u64
{
    let scroll     = editor.scrollPosition()
    let view       = editor.paddedClientRect()
    let top        = editor.cursorAt(scroll)
    var fileOffset = residentStart
    var decoded: u64
    var cursor:  RichEditCursor
    for match, index in matches where match.offset >= residentStart
    {
        if match.offset >= residentEnd
        {
            break
        }

        while fileOffset < match.offset and decoded < text.count
        {
            let runeText = Utf8.decodeRune(text[decoded to])
            if not runeText.eat
            {
                return Swag.U64.Max
            }

            decoded    += runeText.eat
            fileOffset += sourceRuneWidth(runeText.c, runeText.eat, encoding)
            advanceSourceCursor(ref cursor, runeText.c)
        }

        if fileOffset != match.offset or decoded >= text.count
        {
            break
        }

        let first = editor.cursorFromLogicalPosition(cursor.lineIndex, cursor.charPosInLine)
        if first.lineIndex < top.lineIndex or (first.lineIndex == top.lineIndex and first.charPosInLine < top.charPosInLine)
        {
            continue
        }

        let point = editor.cursorDisplayPosition(first)
        if point.y - editor.lineHeight() >= scroll.y + view.height
        {
            break
        }

        if point.y > scroll.y and
           point.x >= scroll.x and
           point.x < scroll.x + view.width and
           match.length <= residentEnd - match.offset
        {
            let length  = decodedTextOffset(text[decoded to], match.length, encoding)
            let matched = text[decoded until decoded + length]
            var last    = cursor
            Utf8.visitRunes(matched)
            {
                advanceSourceCursor(ref last, c)
            }

            editor.setSelection(first, editor.cursorFromLogicalPosition(last.lineIndex, last.charPosInLine))
            editor.invalidate()
            return index
        }
    }

    return Swag.U64.Max
}

// Reports the visible selection of a rich editor in surface coordinates.
//
// It is the band the editor fills behind the selected run, so the marker drawn around it frames
// that band instead of sitting across it.
func richEditMatchBounds(editor: *RichEditCtrl, result: *Math.Rectangle)->bool
{
    deref result = editor.selectionRect()
    return not result.isEmpty()
}

// Removes the rich-editor selection left by the last revealed match.
func clearRichEditMatch(editor: *RichEditCtrl)
{
    editor.clearSelection()
    editor.invalidate()
}

// Reports where the matched part of one cell's text is drawn, in surface coordinates.
//
// `text` is what the cell displays and `offset`/`length` the part of it that matched, so a row
// in a table, a tree and a report is marked on its wording exactly as a word in a document is.
// A whole row would put a band the width of the window beside markers that hug five letters.
// The band is the height of the list's font, centered in the row: a row carries leading the way
// a line of text does.
//
// Returns false when the row is not laid out or the range falls outside the text. The rectangle
// is not clipped to the viewport, as no reported band is: the host intersects every one of them
// with the view it is drawing over, and decides there whether to follow the result or hide the
// marker.
func listCellMatchBounds(list: *ListCtrl, index: u32, column: u32, text: string, offset, length: u64, result: *Math.Rectangle)->bool
{
    if not isByteRangeInBounds(text.count, offset, length)
    {
        return false
    }

    let slot = list.cellTextRect(index, column)
    if slot.isEmpty()
    {
        return false
    }

    let font   = unwrap list.font().regular
    let prefix = Painter.measureString(text[until offset], font).width
    let width  = Painter.measureString(text[offset until offset + length], font).width

    var local = Math.Rectangle{slot.x + prefix, slot.y + (slot.height - font.height) * 0.5, Math.max(width, 2), font.height}
    local.intersect(slot)
    if local.isEmpty()
    {
        return false
    }

    deref result = list.listView.localToSurface(local)
    return not result.isEmpty()
}

// A row can already be visible while the column containing its match is scrolled out.
// `leading` is the width frozen columns cover at the start of the view.
internal func revealListSearchBounds(list: *ListCtrl, bounds: Math.Rectangle, leading = 0.0)
{
    var view   = list.listView.surfaceRect()
    let scroll = list.scrollWnd.scrollPosition()
    view.moveLeft(leading)
    if bounds.x < view.x
    {
        list.scrollWnd.setScrollPos(scroll.x + bounds.x - view.x, scroll.y)
    }
    else if bounds.right() > view.right()
    {
        list.scrollWnd.setScrollPos(scroll.x + bounds.right() - view.right(), scroll.y)
    }
}

// Returns the search hooks of a viewer that holds its whole text.
//
// The viewer collects every match at once with `collectMatches`, reveals one with `revealMatch`,
// reports where the revealed match is drawn with `searchBounds`, and removes that highlight with
// `clearSearch`. Hooks of its own, such as a filter, are added to the result.
func searchApi!{T}(view: *T)->SearchApi
{
    with var result: #returntype
    {
        .collectMatches = func|view|(text, options, _, matches)->bool
        {
            view.collectMatches(text, options, matches)
            return true
        }

        .revealMatch = func|view|(match, text)->bool
        {
            return view.revealMatch(match, text)
        }

        .matchBounds = func|view|(_, bounds)->bool
        {
            return view.searchBounds(bounds)
        }

        .clear = func|view|()
        {
            view.clearSearch()
        }
    }

    return result
}
