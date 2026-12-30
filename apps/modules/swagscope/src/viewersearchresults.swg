#global internal

using Core, Gui, Pixel

private struct SearchResultSamples
{
    snippets: Array!{String}
    lines:    Viewer.LineNumberBatch
    before:   String
    match:    String
    after:    String
}

private struct SearchResultContextRequest
{
    match:  Viewer.SearchMatch
    radius: u64
}

// Shows the current file search index without paying to read or retain offscreen snippets.
struct ViewerSearchResults
{
    using wnd: Wnd

    projected:     bool
    projectedView: maybe *Wnd
    version:       File.Version
    snippets:      Array!{String}
    first:         u32 = Swag.U32.Max
    unavailable:   bool
    timer:         maybe *Timer

    contextIndex  = Swag.U32.Max
    contextRadius = ViewerSearchResults.DefaultContextRadius
    contextReady: bool

    lineNumbers:    Array!{u64}
    lineCursor:     Viewer.LineNumberCursor
    lineOffsets:    Array!{u64}
    discardOffsets: bool
    loadLineFirst:  u64
    loadLineEnd:    u64
    loadLineCursor: Viewer.LineNumberCursor

    load:         Swag.Task!{SearchResultSamples}
    loadMatches:  Array!{Viewer.SearchMatch}
    loadContext:  SearchResultContextRequest
    loadContextIndex = Swag.U32.Max
    loadPath:     String
    loadVersion:  File.Version
    loadEncoding: Text.Encoding
    loadFirst:    u32
    publishLoad:  bool

    late
    {
        window:       *ViewerWindow
        overview:     *ViewerSearchOverview
        list:         *ListCtrl
        contextLabel: *Label
    }
}

impl ViewerSearchResults
{
    private const VisibleRows          = 6_u32
    private const BatchRows            = 16_u32
    private const SampleRunes          = 64_u64
    private const ContextLines         = 3_u32
    private const DefaultContextRadius = 24_u64
    private const MaxContextRadius     = 48_u64
    private const ContextRadiusChoices = [12_u64, DefaultContextRadius, MaxContextRadius]

    const ContextCommand = "scope.search.results.context"
    const LineReadBudget = 4 * 1024 * 1024_u64

    func create(window: *ViewerWindow)->*ViewerSearchResults
    {
        let pane = Wnd.create!{ViewerSearchResults}(window.searchBar, {}, "scope.search.results.pane")
        pane.window             = window
        pane.backgroundStyle    = .Transparent
        pane.overview           = ViewerSearchOverview.create(pane)
        pane.overview.sigChoose += func|pane|(_, row) { pane.activate(row) }
        with pane.list = ListCtrl.createMultiColumns(pane, {}, "scope.search.results.list")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .listView.backgroundStyle = .Transparent
            .setFirstColumnIconMargin(false)
            .updateFlags(.HotTrack | .Ellipsis | .PreserveSelectionOnEmptyClick)
            .scrollWnd.updateFlags(.DisableHorizontal)
            .header.form = .Transparent
            .header.updateFlags(remove: .Clickable | .Separators)
            .addColumn(appStrings().ui_SearchResultLine, align: .Right)
            .addColumn(appStrings().ui_SearchResultOffset, align: .Right)
            .addColumn(appStrings().ui_SearchResultText)
            .onFillVirtualLine = func(list, line, index)
            {
                if line
                {
                    let results = unwrap list.ancestorByType!{ViewerSearchResults}()
                    results.fillRow(line, index)
                }
            }

            .listView.hookOnEvent = func|pane|(_, evt)
            {
                if pane.projected and evt is ResizeEvent
                {
                    pane.schedule()
                }

                return false
            }

            .scrollWnd.sigScrollPositionChanged += func|pane|(_, _, _)
            {
                pane.schedule()
            }

            .sigLeftDoubleClicked += func|pane|(_, _)
            {
                pane.activate(pane.list.focusIndex)
            }

            .sigSelectionChanged += func|pane|(_)
            {
                pane.contextSelectionChanged()
            }

            .sigRightClicked += func|pane|(_, point)
            {
                pane.contextSelectionChanged()
                pane.showContextMenu(pane.list.listView.localToSurface(point))
            }

            .sigKeyPressed += func|pane|(_, evt)
            {
                if evt.key == .Return
                {
                    if evt.modifiers == .Control
                    {
                        pane.window.sendCommandEvent(ContextCommand)
                    }
                    else
                    {
                        pane.activate(pane.list.focusIndex)
                    }

                    evt.accepted = true
                }
                else if evt.key == .F10 and
                        evt.modifiers == .Shift and
                        pane.list.focusIndex < pane.list.lineCount()
                {
                    pane.list.ensureVisibleLine(pane.list.focusIndex)
                    let view   = pane.list.listView
                    let rect   = view.paddedClientRect()
                    let bottom = rect.y + (pane.list.focusIndex + 1) * pane.list.lineHeight() - pane.list.scrollWnd.scrollPosition().y
                    pane.showContextMenu(view.localToSurface(Math.Point{rect.x, bottom}))
                    evt.accepted = true
                }
                else if evt.key == .Escape
                {
                    pane.window.sendCommandEvent(pane.projected ? ViewerCommands.SearchProjection : ViewerCommands.SearchResults)
                    evt.accepted = true
                }
            }
        }

        let metrics = pane.themeMetrics()
        with pane.contextLabel = Label.create(pane, "", {0, 0, 0, ContextLines * metrics.label_Height}, "scope.search.results.context.text", .WordWrap | .Ellipsis)
        {
            .dockStyle = .Bottom
            .setMaxLines(ContextLines)
            .setTextAlignment(.Left, .Top)
            .setTextPadding({metrics.list_Padding, metrics.list_Padding, metrics.list_Padding, 0})
            .hide()
        }

        pane.hide()
        return pane
    }

    mtd retranslate()
        where ends any Header.items
    {
        let texts = appStrings()
        .overview.toolTip = texts.ui_SearchResultOverview
        .list.header.itemAt(0).name.set(texts.ui_SearchResultLine)
        .list.header.itemAt(1).name.set(texts.ui_SearchResultOffset)
        .list.header.itemAt(2).name.set(texts.ui_SearchResultText)
        .list.setEmptyText(.unavailable ? texts.ui_SearchResultsUnavailable : texts.ui_NoMatch)
        .list.header.invalidate()
        if .needsContext()
        {
            .contextLabel.setText(texts.ui_Loading)
        }
    }

    mtd heightFor(available: f32)->f32
    {
        if not .isLocallyVisible()
        {
            return 0
        }

        let metrics  = .themeMetrics()
        let count    = Math.clamp(.list.lineCount(), 1, VisibleRows)
        let height   = metrics.header_Height + 2 * metrics.list_Padding + count * .list.lineHeight()
        let context  = .contextLabel.isLocallyVisible() ? ContextLines * metrics.label_Height : 0
        let overview = .overview.isLocallyVisible() ? metrics.label_Height : 0
        return Math.min(height + context + overview, available)
    }

    mtd arrange(rect: Math.Rectangle)
    {
        .setPosition(rect)
        let metrics = .themeMetrics()
        let width   = .list.listView.paddedClientRect().width
        let line    = Math.min(width * 0.24, metrics.list_LineHeight * 3)
        let offset  = Math.min(width * 0.4, metrics.list_LineHeight * 4)
        .list.setColumnWidth(0, line)
        .list.setColumnWidth(1, offset)
        .list.setColumnWidth(2, Math.max(0, width - line - offset))
        .schedule()
    }

    mtd open()
        where ends any Header.items
    {
        .unavailable = false
        .retranslate()
        .show()
        .follow(.window.searchIndex)
    }

    mtd openProjection()
    {
        if not .isLocallyVisible()
        {
            .open()
        }

        .projected       = true
        .backgroundStyle = .View
        .setParent(.window.documentPanel)
        .bringToFront()
        if not .verifySource()
        {
            return
        }

        if let view = .window.currentView
        {
            if view.isLocallyVisible()
            {
                .projectedView = view
                view.hide()
            }
        }
    }

    mtd showInline()
    {
        .projected       = false
        .backgroundStyle = .Transparent
        .setParent(.window.searchBar)
        .setPadding(0, 0, 0, 0)
        if .projectedView == .window.currentView
        {
            .window.currentView?.show()
        }

        .projectedView = null
    }

    mtd arrangeProjection(searchBottom: f32)
    {
        let area  = .window.documentPanel.clientRect()
        let below = .window.documentPanel.surfaceToLocal(Math.Point{0, searchBottom}).y
        let space = .themeMetrics().floating_Inset
        let top   = Math.max(0, below - area.y) + space
        if .padding.x != space or .padding.y != top
        {
            .setPadding(space, top, space, space)
            .applyLayout()
        }

        .arrange(area)
    }

    mtd close()
    {
        if not .isLocallyVisible()
        {
            return
        }

        .hide()
        if .projected
        {
            .showInline()
        }

        .clearRows()
    }

    mtd navigateProjection(direction: s32)
    {
        let count = .list.lineCount()
        if not count or not .verifySource()
        {
            return
        }

        let index = .list.focusIndex
        let next  = direction < 0 ? (index > 0 and index < count ? index - 1 : count - 1) :
                    (index < count - 1 ? index + 1 : 0)
        .list.setFocusedIndex(next)
        .list.selectLine(next)
    }

    mtd follow(index: u64)
    {
        if not .isLocallyVisible() or .unavailable
        {
            return
        }

        let count = cast(u32, .window.searchMatches.count)
        if .list.lineCount() != count
        {
            .clearRows()
            .list.setVirtualCount(count)
            .overview.setMatches(.version.size(), .window.searchByteRange, .window.searchMatches.toSlice())
        }

        if index < count
        {
            .list.setFocusedIndex(cast(u32, index))
            .list.selectLine(cast(u32, index))
        }

        .overview.select(index < count ? .window.searchMatches[index].offset : Swag.U64.Max)
        .schedule()
    }

    mtd canShowContext()->bool => .isLocallyVisible() and .list.focusIndex < .list.lineCount()

    mtd isContextExpanded()->bool => .canShowContext() and .contextIndex == .list.focusIndex

    mtd setContextRadius(radius: u64)
        where ends any Application
    {
        if not .canShowContext() or not Slice.contains(ContextRadiusChoices, radius)
        {
            return
        }

        if radius != .contextRadius or not .isContextExpanded()
        {
            .contextRadius = radius
            .expandContext()
        }
    }

    mtd describeContextCommands(results: *Lens.Results)
    {
        if not .canShowContext() or
           results.prefix == .Line or
           (results.prefix == .None and results.query.isEmpty())
        {
            return
        }

        let texts = appStrings()
        var section: maybe *Lens.Section
        for radius in ContextRadiusChoices
        {
            let title = Format.toString(texts.ui_SearchResultContextRadius, radius)
            var hit   = Lens.match(results.folded, title)
            if not hit.matched
            {
                continue
            }

            if not section
            {
                section = results.addSection(texts.ui_ShowSearchResultContext)
            }

            with let row = section.addEntry(title, #move hit)
            {
                .id        = ContextCommand
                .target    = me.window
                .glyph     = me.theme().icon(.Information, themeRowIconSize(me.themeMetrics()))
                .checked   = me.isContextExpanded() and me.contextRadius == radius
                .checkable = true
                .arguments.add(Format.toString("radius: %", radius))
            }
        }
    }

    mtd showContextMenu(surfacePos: Math.Point)
        where ends any SurfaceWnd
    {
        if not .canShowContext()
        {
            return
        }

        let texts = appStrings()
        let menu  = MenuCtrl.createPopup(.list, owner: .window)
        menu.onPrepareItem = func(_, item) { item.icon = {} }
        menu.addItem(.contextIndex == .list.focusIndex ? texts.ui_HideSearchResultContext : texts.ui_ShowSearchResultContext,
                     ContextCommand,
                     shortcut: "Ctrl Enter")
        menu.addSeparator()
        for radius in ContextRadiusChoices
        {
            let option = Format.toString("radius: %", radius)
            let item   = menu.addRadioItem(Format.toString(texts.ui_SearchResultContextRadius, radius), ContextCommand, checked: radius == .contextRadius)
            item.setArguments([option.toString()])
        }

        discard menu.doModal(surfacePos, .TopLeft, autoDestroy: true)
    }

    private mtd contextSelectionChanged()
    {
        if .projected and .list.focusIndex < .list.lineCount()
        {
            .overview.select(.window.searchMatches[.list.focusIndex].offset)
            .window.refreshSearchReadout()
        }

        if .contextIndex != Swag.U32.Max and .contextIndex != .list.focusIndex
        {
            .clearContext()
            .window.layoutSearchBar()
        }
    }

    mtd toggleContext()
        where ends any Application
    {
        if .contextIndex != Swag.U32.Max and .contextIndex == .list.focusIndex
        {
            .clearContext()
            .window.layoutSearchBar()
            return
        }

        .expandContext()
    }

    private mtd expandContext()
    {
        let index = .list.focusIndex
        if index >= .list.lineCount()
        {
            return
        }

        .clearContext()
        .contextIndex = index
        .contextLabel.setText(appStrings().ui_Loading)
        .contextLabel.show()
        .window.layoutSearchBar()
        .list.ensureVisibleLine(index)
        .schedule()
    }

    private mtd clearContext()
    {
        .contextIndex = Swag.U32.Max
        .contextReady = false
        .contextLabel.hide()
        .contextLabel.setText("")
        .contextLabel.toolTip = ""
        if .loadContextIndex != Swag.U32.Max and .publishLoad
        {
            .publishLoad = false
            .load.cancel()
        }
    }

    private mtd needsContext()->bool => .contextIndex != Swag.U32.Max and not .contextReady

    private mtd showContext(samples: *const SearchResultSamples)
    {
        var rich: RichString
        rich.append(samples.before)
        rich.append(samples.match, {bold: true})
        rich.append(samples.after)
        .contextLabel.toolTip = rich.text
        .contextLabel.setRichText(#move rich)
        .contextReady = true
    }

    private mtd activate(index: u32)
    {
        if .isLocallyVisible() and index < .list.lineCount()
        {
            .window.sendCommand!{SearchMatchOptions}(ViewerCommands.SearchMatch, {match: cast(u64, index) + 1})
        }
    }

    mtd revealMatch(index: u64)
    {
        if index >= .window.searchMatches.count or not .verifySource()
        {
            return
        }

        let projected = .projected
        if projected
        {
            .window.closeSearchResults()
        }

        .window.revealSearchResult(index)
        if projected
        {
            .window.viewerFocusTarget()?.setFocus()
        }
        else
        {
            .list.setFocus()
        }
    }

    private mtd verifySource()->bool
    {
        let observed = catch File.version(.window.currentFile) orelse {}
        if .version.sameVersion(observed)
        {
            return true
        }

        .invalidateSource()
        return false
    }

    private mtd fillRow(line: *ListLine, index: u32)
    {
        if index >= .window.searchMatches.count
        {
            return
        }

        let number = index < .lineNumbers.count ? Format.toString("%", .lineNumbers[index]) : String.from("…")
        let offset = Format.toString("%", .window.searchMatches[index].offset)
        .setLocationCell(line, 0, number)
        .setLocationCell(line, 1, offset)

        if index >= .first and index - .first < .snippets.count
        {
            line.setItem(2, .snippets[index - .first])
        }
        else
        {
            line.setItem(2, "…")
        }
    }

    private mtd setLocationCell(line: *ListLine, column: u32, text: string)
    {
        with let item = line.setItem(column, text)
        {
            .mono      = true
            .colorFg   = me.themeColors().faintText
            .horzAlign = .Right
        }
    }

    private mtd clearRows()
    {
        .publishLoad = false
        .load.cancel()
        .snippets.clear()
        .first       = Swag.U32.Max
        .lineNumbers = {}
        .lineCursor  = {}

        // A cancelled worker still borrows its snapshot until take retires it.
        .discardOffsets = .load.isPending() or .load.isDone()
        if not .discardOffsets
        {
            .lineOffsets = {}
        }

        .clearContext()
        .overview.clear()
        .list.setVirtualCount(0)
        .schedule()
    }

    private mtd invalidateSource()
    {
        .unavailable = true
        if .projected
        {
            .window.closeSearchResults()
            return
        }

        .clearRows()
        .retranslate()
        .window.layoutSearchBar()
    }

    private mtd schedule()
    {
        if .timer
        {
            return
        }

        let rows = .visibleRows()
        if .load.isPending() or
           .load.isDone() or
           .needsContext() or
           rows.end > .lineNumbers.count or
           (rows.end > rows.first and not .coversRows(rows.first, rows.end))
        {
            // The owning window still receives timer events after the pane is hidden.
            .timer = .window.addTimer(Viewer.BackgroundPollInterval)
        }
    }

    mtd tick()
        where ends any Application
    {
        .window.stopTimer(ref .timer)
        .advance()
    }

    private mtd visibleRows()->struct { first: u32, end: u32 }
    {
        var result: #returntype
        if not .isLocallyVisible() or .unavailable or not .list.lineCount()
        {
            return result
        }

        let first = .list.firstVisibleLineIndex()
        if first != Swag.U32.Max
        {
            result.first = first
            let end = .list.lastVisibleLineIndex() + 1
            result.end = .projected ? end : Math.min(end, first + BatchRows)
        }

        return result
    }

    private mtd coversRows(first, end: u32)->bool => first >= .first and end - .first <= .snippets.count

    private mtd advance()
    {
        if .load.isPending()
        {
            .schedule()
            return
        }

        if .load.isDone()
        {
            var failure: Swag.Error
            var samples = catch .load.take() into failure orelse {}
            .loadMatches.clear()
            .loadPath.clear()
            if .discardOffsets
            {
                .lineOffsets    = {}
                .discardOffsets = false
            }

            if .publishLoad
            {
                .publishLoad = false
                if failure.value()
                {
                    .invalidateSource()
                    return
                }

                if not samples.snippets.isEmpty()
                {
                    .snippets = #move samples.snippets
                    .first    = .loadFirst
                    .list.listView.invalidate()
                }

                if .loadContextIndex == .contextIndex and .needsContext()
                {
                    .showContext(ref samples)
                }

                if .loadLineFirst < .loadLineEnd
                {
                    .lineCursor = samples.lines.cursor
                    if not samples.lines.numbers.isEmpty()
                    {
                        .lineNumbers.add(samples.lines.numbers.toSlice())
                        .list.listView.invalidate()
                    }
                }
            }
        }

        let rows        = .visibleRows()
        let loadRows    = rows.end > rows.first and not .coversRows(rows.first, rows.end)
        let loadContext = .needsContext()

        // The user can read or activate a result while its line number is being counted.
        // Excerpts and a newly requested context go first, even for a distant result.
        let loadLines = not loadRows and not loadContext and rows.end > .lineNumbers.count
        if not loadRows and not loadContext and not loadLines
        {
            return
        }

        .loadFirst        = rows.first
        .loadPath         = .window.currentFile
        .loadVersion      = .version
        .loadEncoding     = .window.searchEncoding
        .loadContextIndex = Swag.U32.Max
        .loadLineFirst    = 0
        .loadLineEnd      = 0
        .publishLoad      = true
        if loadRows
        {
            .loadMatches.add(.window.searchMatches.toSlice()[rows.first until rows.end])
        }

        if loadContext
        {
            .loadContextIndex = .contextIndex
            .loadContext      = {match: .window.searchMatches[.contextIndex], radius: .contextRadius}
        }

        if loadLines
        {
            if .lineOffsets.isEmpty()
            {
                // Capture only offsets, once for this result set, at the same cap as Find.
                .lineOffsets.resize(.window.searchMatches.count)
                for match, index in .window.searchMatches
                {
                    .lineOffsets[index] = match.offset
                }
            }

            .loadLineFirst  = .lineNumbers.count
            .loadLineEnd    = rows.end
            .loadLineCursor = .lineCursor
        }

        let pane = me
        .load.submit(func|pane|()->SearchResultSamples fail
        {
            let context = pane.loadContextIndex != Swag.U32.Max ? ref pane.loadContext : null
            let offsets = pane.lineOffsets.toSlice()[pane.loadLineFirst until pane.loadLineEnd]
            return try readSamples(pane.loadPath,
                                   pane.loadVersion,
                                   pane.loadEncoding,
                                   pane.loadMatches.toSlice(),
                                   context,
                                   offsets,
                                   pane.loadLineCursor)
        },
                     priority: .Background)
        .schedule()
    }

    private func readSamples(path: string,
                             version: File.Version,
                             encoding: Text.Encoding,
                             matches: [..] const Viewer.SearchMatch,
                             context: maybe *const SearchResultContextRequest,
                             lineOffsets: [..] const u64,
                             lineCursor: Viewer.LineNumberCursor)->SearchResultSamples fail
    {
        var result: #returntype
        if Swag.isCancelled()
        {
            return result
        }

        if not version.sameVersion(try File.version(path))
        {
            fail Errors.InvalidFormatError{}
        }

        var source = try File.open(path, .Open, .Read, .ReadWrite | .Delete)
        if not version.sameVersion(try source.version())
        {
            fail Errors.InvalidFormatError{}
        }

        for match in matches
        {
            if Swag.isCancelled()
            {
                return result
            }

            result.snippets.add(try readMatch(ref source, encoding, match))
        }

        if context and not Swag.isCancelled()
        {
            try readContext(ref source, version.size(), encoding, deref context, ref result)
        }

        if lineOffsets.count and not Swag.isCancelled()
        {
            result.lines = try Viewer.readLineNumbers(ref source, version.size(), encoding, lineOffsets, lineCursor, LineReadBudget)
        }

        if not version.sameVersion(try File.version(path))
        {
            fail Errors.InvalidFormatError{}
        }

        return result
    }

    private func readMatch(source: *File.FileStream, encoding: Text.Encoding, match: Viewer.SearchMatch)->String fail
    {
        var bytes: [4 * SampleRunes + 4] u8
        let count = Math.min(match.length, bytes.count)
        let piece = bytes[until count]
        if not (try source.readExactAt(match.offset, piece))
        {
            fail Errors.InvalidFormatError{}
        }

        let text   = Text.decode(piece, encoding)
        let sample = Utf8.byteIndex(text, cast(Utf8.RuneIndex, SampleRunes))
        var result = displaySample(text.toString(), sample.index)
        if sample.success or count < match.length
        {
            result += '…'
        }

        return result
    }

    private func displaySample(text: string, end: Utf8.ByteOffset = cast(Utf8.ByteOffset, Swag.U64.Max))->String
    {
        var result: #returntype
        var read:   u64
        while read < Math.min(cast(u64, end), text.count)
        {
            let {c, eat} = Utf8.decodeRune(text[read to])
            switch c
            {
            case '\n':
                result += '↵'

            case '\t':
                result += '⇥'

            case '\r':
                if read + eat >= text.count or text[read + eat] != '\n'
                {
                    result += '↵'
                }

            default:
                result += c < 0x20 or c == 0x7F ? '·' : c
            }

            read += eat
        }

        return result
    }

    private func readContext(source: *File.FileStream,
                             size: u64,
                             encoding: Text.Encoding,
                             context: SearchResultContextRequest,
                             result: *SearchResultSamples) fail
    {
        // A left buffer can still start inside a UTF-8 rune or on a UTF-16 low surrogate.
        func leadingPartialRune(bytes: [..] const u8, offset: u64, encoding: Text.Encoding)->u64
        {
            if offset == 0 and Text.hasBom(bytes, encoding)
            {
                return Text.bomLength(encoding)
            }

            if encoding == .Utf8
            {
                var start: u64
                while start < bytes.count and bytes[start] & 0xC0 == 0x80
                {
                    start += 1
                }

                return start
            }

            if (encoding == .Utf16Le or encoding == .Utf16Be) and bytes.count >= 2
            {
                let littleEndian = Math.make16(bytes[1], bytes[0])
                let unit         = encoding == .Utf16Le ? littleEndian : Math.byteSwap(littleEndian)
                if unit >= Utf16.Surr2 and unit < Utf16.Surr3
                {
                    return 2
                }
            }

            return 0
        }

        let {match, radius} = context
        if match.offset > size or match.length > size - match.offset
        {
            fail Errors.InvalidFormatError{}
        }

        // Each side has its own fixed buffer. A long match never moves the context reads away
        // from the two boundaries of the occurrence.
        var bytes: [4 * MaxContextRadius + 4] u8
        let span        = 4 * radius + 4
        let beforeStart = match.offset - Math.min(match.offset, span)
        let prefix      = bytes[until match.offset - beforeStart]
        if not (try source.readExactAt(beforeStart, prefix))
        {
            fail Errors.InvalidFormatError{}
        }

        let decodedBefore = Text.decode(prefix[leadingPartialRune(prefix, beforeStart, encoding) to], encoding)
        let beforeBreak   = Utf8.lastIndexOfAny(decodedBefore, ['\r'_rune, '\n'_rune])
        let beforeLine    = beforeBreak == Swag.U64.Max ? decodedBefore.toString() : decodedBefore.toString()[beforeBreak + 1 to]
        let beforeRunes   = Utf8.countRunes(beforeLine)
        let skippedRunes  = cast(Utf8.RuneIndex, beforeRunes - Math.min(beforeRunes, radius))
        let keptFrom      = cast(u64, Utf8.byteIndex(beforeLine, skippedRunes).index)
        if keptFrom or (beforeStart and beforeBreak == Swag.U64.Max)
        {
            result.before += '…'
        }

        result.before += displaySample(beforeLine[keptFrom to])
        result.match  = try readMatch(source, encoding, match)

        let afterStart = match.offset + match.length
        let suffix     = bytes[until Math.min(size - afterStart, span)]
        if not (try source.readExactAt(afterStart, suffix))
        {
            fail Errors.InvalidFormatError{}
        }

        let decodedAfter = Text.decode(suffix, encoding)
        let afterBreak   = Utf8.indexOfAny(decodedAfter, ['\r'_rune, '\n'_rune])
        let afterLine    = decodedAfter.toString()[until Math.min(afterBreak, decodedAfter.length)]
        let kept         = Utf8.byteIndex(afterLine, cast(Utf8.RuneIndex, radius))
        result.after = displaySample(afterLine, kept.index)
        if kept.success or (afterStart + suffix.count < size and afterBreak == Swag.U64.Max)
        {
            result.after += '…'
        }
    }

    mtd opDrop()
    {
        .window.stopTimer(ref .timer)
        .load.cancel()
        .load.wait()
    }
}
