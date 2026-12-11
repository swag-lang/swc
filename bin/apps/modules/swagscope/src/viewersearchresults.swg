#global internal

using Core, Gui

// Shows the current file search index without paying to read or retain offscreen snippets.
struct ViewerSearchResults
{
    using wnd: Wnd

    version:     File.Version
    snippets:    Array!{String}
    first:       u32 = Swag.U32.Max
    unavailable: bool
    timer:       maybe *Timer

    load:         Swag.Task!{Array!{String}}
    loadMatches:  Array!{Viewer.SearchMatch}
    loadPath:     String
    loadVersion:  File.Version
    loadEncoding: Text.Encoding
    loadFirst:    u32
    publishLoad:  bool

    late
    {
        window: *ViewerWindow
        list:   *ListCtrl
    }
}

impl ViewerSearchResults
{
    private const VisibleRows = 6_u32
    private const BatchRows   = 16_u32
    private const SampleRunes = 64_u64

    func create(window: *ViewerWindow)->*ViewerSearchResults
    {
        let pane = Wnd.create!{ViewerSearchResults}(window.searchBar, {}, "scope.search.results.pane")
        pane.window = window
        pane.backgroundStyle = .Transparent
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

            .scrollWnd.sigScrollPositionChanged += func|pane|(_, _, _)
            {
                pane.schedule()
            }

            .sigLeftDoubleClicked += func|pane|(_, _)
            {
                pane.activate(pane.list.focusIndex)
            }

            .sigKeyPressed += func|pane|(_, evt)
            {
                if evt.key == .Return
                {
                    pane.activate(pane.list.focusIndex)
                    evt.accepted = true
                }
                else if evt.key == .Escape
                {
                    pane.window.closeSearchResults()
                    evt.accepted = true
                }
            }
        }

        pane.hide()
        return pane
    }

    mtd retranslate()
    {
        let texts = appStrings()
        .list.header.itemAt(0).name.set(texts.ui_SearchResultOffset)
        .list.header.itemAt(1).name.set(texts.ui_SearchResultText)
        .list.setEmptyText(.unavailable ? texts.ui_SearchResultsUnavailable : texts.ui_NoMatch)
        .list.header.invalidate()
    }

    mtd heightFor(available: f32)->f32
    {
        if not .isLocallyVisible()
        {
            return 0
        }

        let metrics = .themeMetrics()
        let count   = Math.clamp(.list.lineCount(), 1, VisibleRows)
        let height  = metrics.header_Height + 2 * metrics.list_Padding + count * .list.lineHeight()
        return Math.min(height, available)
    }

    mtd arrange(rect: Math.Rectangle)
    {
        .setPosition(rect)
        let metrics = .themeMetrics()
        let width   = .list.listView.paddedClientRect().width
        let offset  = Math.min(width * 0.4, metrics.list_LineHeight * 4)
        .list.setColumnWidth(0, offset)
        .list.setColumnWidth(1, Math.max(0, width - offset))
        .schedule()
    }

    mtd open()
    {
        .unavailable = false
        .retranslate()
        .show()
        .follow(.window.searchIndex)
    }

    mtd close()
    {
        if not .isLocallyVisible()
        {
            return
        }

        .hide()
        .clearRows()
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
        }

        if index < count
        {
            .list.setFocusedIndex(cast(u32, index))
            .list.selectLine(cast(u32, index))
        }

        .schedule()
    }

    private mtd activate(index: u32)
    {
        if not .isLocallyVisible() or index >= .list.lineCount()
        {
            return
        }

        let observed = catch File.version(.window.currentFile) orelse {}
        if not .version.sameVersion(observed)
        {
            .invalidateSource()
            return
        }

        .window.revealSearchResult(index)
        .list.setFocus()
    }

    private mtd fillRow(line: *ListLine, index: u32)
    {
        if index >= .window.searchMatches.count
        {
            return
        }

        let offset    = Format.toString("%", .window.searchMatches[index].offset)
        with let item = line.setItem(0, offset)
        {
            .mono      = true
            .colorFg   = me.themeColors().faintText
            .horzAlign = .Right
        }

        if index >= .first and index - .first < .snippets.count
        {
            line.setItem(1, .snippets[index - .first])
        }
        else
        {
            line.setItem(1, "…")
        }
    }

    private mtd clearRows()
    {
        .publishLoad = false
        .load.cancel()
        .snippets.clear()
        .first = Swag.U32.Max
        .list.setVirtualCount(0)
        .schedule()
    }

    private mtd invalidateSource()
    {
        .unavailable = true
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
           (rows.end > rows.first and not .coversRows(rows.first, rows.end))
        {
            // The owning window still receives timer events after the pane is hidden.
            .timer = .window.addTimer(Viewer.BackgroundPollInterval)
        }
    }

    mtd tick()
    {
        .window.stopTimer(ref .timer)
        .advance()
    }

    private mtd visibleRows()->{ first: u32, end: u32 }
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
            result.end   = Math.min(.list.lastVisibleLineIndex() + 1, first + BatchRows)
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
            if .publishLoad
            {
                .publishLoad = false
                if failure.value()
                {
                    .invalidateSource()
                    return
                }

                .snippets = #move samples
                .first    = .loadFirst
                .list.listView.invalidate()
            }
        }

        let rows = .visibleRows()
        if rows.end <= rows.first or .coversRows(rows.first, rows.end)
        {
            return
        }

        .loadFirst    = rows.first
        .loadPath     = .window.currentFile
        .loadVersion  = .version
        .loadEncoding = .window.searchEncoding
        .publishLoad  = true
        .loadMatches.add(.window.searchMatches.toSlice()[rows.first until rows.end])
        let pane = me
        .load.submit(func|pane|()->Array!{String} fail
        {
            return try loadRows(pane.loadPath, pane.loadVersion, pane.loadEncoding, pane.loadMatches.toSlice())
        },
                     priority: .Background)
        .schedule()
    }

    private func loadRows(path: string,
                          version: File.Version,
                          encoding: Text.Encoding,
                          matches: [..] const Viewer.SearchMatch)->Array!{String} fail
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
        for match in matches
        {
            if Swag.isCancelled()
            {
                return result
            }

            var bytes: [4 * SampleRunes + 4] u8
            let count = Math.min(match.length, bytes.count)
            let piece = bytes[until count]
            if not (try source.readExactAt(match.offset, piece))
            {
                fail Errors.InvalidFormatError{}
            }

            let decoded = Text.decode(piece, encoding)
            let text    = decoded.toString()
            var sample: String
            var read    = 0_u64
            for SampleRunes where read < text.count
            {
                let {c, eat} = Utf8.decodeRune(text[read to])
                switch c
                {
                case '\n':
                    sample += '↵'

                case '\t':
                    sample += '⇥'

                case '\r':
                    if read + eat >= text.count or text[read + eat] != '\n'
                    {
                        sample += '↵'
                    }

                default:
                    sample += c < 0x20 or c == 0x7F ? '·' : c
                }

                read += eat
            }

            if read < text.count or count < match.length
            {
                sample += '…'
            }

            result.add(#move sample)
        }

        if not version.sameVersion(try File.version(path))
        {
            fail Errors.InvalidFormatError{}
        }

        return result
    }

    mtd opDrop()
    {
        .window.stopTimer(ref .timer)
        .load.cancel()
        .load.wait()
    }
}
