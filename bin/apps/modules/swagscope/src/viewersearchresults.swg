#global internal

using Core, Gui, Pixel

private struct SearchResultSamples
{
    snippets: Array!{String}
    before:   String
    match:    String
    after:    String
}

// Shows the current file search index without paying to read or retain offscreen snippets.
struct ViewerSearchResults
{
    using wnd: Wnd

    version:     File.Version
    snippets:    Array!{String}
    first:       u32 = Swag.U32.Max
    unavailable: bool
    timer:       maybe *Timer

    contextIndex = Swag.U32.Max
    contextReady: bool

    load:         Swag.Task!{SearchResultSamples}
    loadMatches:  Array!{Viewer.SearchMatch}
    loadContext:  Viewer.SearchMatch
    loadContextIndex = Swag.U32.Max
    loadPath:     String
    loadVersion:  File.Version
    loadEncoding: Text.Encoding
    loadFirst:    u32
    publishLoad:  bool

    late
    {
        window:       *ViewerWindow
        list:         *ListCtrl
        contextLabel: *Label
    }
}

impl ViewerSearchResults
{
    private const VisibleRows  = 6_u32
    private const BatchRows    = 16_u32
    private const SampleRunes  = 64_u64
    private const ContextRunes = 24_u64
    private const ContextLines = 3_u32

    const ContextCommand = "scope.search.results.context"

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
                        pane.toggleContext()
                    }
                    else
                    {
                        pane.activate(pane.list.focusIndex)
                    }

                    evt.accepted = true
                }
                else if evt.key == .Escape
                {
                    pane.window.closeSearchResults()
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
    {
        let texts = appStrings()
        .list.header.itemAt(0).name.set(texts.ui_SearchResultOffset)
        .list.header.itemAt(1).name.set(texts.ui_SearchResultText)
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

        let metrics = .themeMetrics()
        let count   = Math.clamp(.list.lineCount(), 1, VisibleRows)
        let height  = metrics.header_Height + 2 * metrics.list_Padding + count * .list.lineHeight()
        let context = .contextLabel.isLocallyVisible() ? ContextLines * metrics.label_Height : 0
        return Math.min(height + context, available)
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

    mtd showContextMenu(surfacePos: Math.Point)
    {
        if .list.focusIndex >= .list.lineCount()
        {
            return
        }

        let texts = appStrings()
        let menu  = MenuCtrl.createPopup(.list, owner: .list)
        menu.addItem(.contextIndex == .list.focusIndex ? texts.ui_HideSearchResultContext : texts.ui_ShowSearchResultContext,
                     ContextCommand,
                     rightName: "Ctrl Enter")
        let picked = menu.doModal(surfacePos, .TopLeft, autoDestroy: true) orelse ""
        if picked == ContextCommand
        {
            .toggleContext()
        }
    }

    private mtd contextSelectionChanged()
    {
        if .contextIndex != Swag.U32.Max and .contextIndex != .list.focusIndex
        {
            .clearContext()
            .window.layoutSearchBar()
        }
    }

    private mtd toggleContext()
    {
        let index = .list.focusIndex
        if index >= .list.lineCount()
        {
            return
        }

        if .contextIndex == index
        {
            .clearContext()
        }
        else
        {
            .clearContext()
            .contextIndex = index
            .contextLabel.setText(appStrings().ui_Loading)
            .contextLabel.show()
        }

        .window.layoutSearchBar()
        if .contextIndex == index
        {
            .list.ensureVisibleLine(index)
        }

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
        .clearContext()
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
           .needsContext() or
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
            }
        }

        let rows        = .visibleRows()
        let loadRows    = rows.end > rows.first and not .coversRows(rows.first, rows.end)
        let loadContext = .needsContext()
        if not loadRows and not loadContext
        {
            return
        }

        .loadFirst        = rows.first
        .loadPath         = .window.currentFile
        .loadVersion      = .version
        .loadEncoding     = .window.searchEncoding
        .loadContextIndex = Swag.U32.Max
        .publishLoad      = true
        if loadRows
        {
            .loadMatches.add(.window.searchMatches.toSlice()[rows.first until rows.end])
        }

        if loadContext
        {
            .loadContextIndex = .contextIndex
            .loadContext      = .window.searchMatches[.contextIndex]
        }

        let pane = me
        .load.submit(func|pane|()->SearchResultSamples fail
        {
            let context = pane.loadContextIndex != Swag.U32.Max ? ref pane.loadContext : null
            return try readSamples(pane.loadPath, pane.loadVersion, pane.loadEncoding, pane.loadMatches.toSlice(), context)
        },
                     priority: .Background)
        .schedule()
    }

    private func readSamples(path: string,
                             version: File.Version,
                             encoding: Text.Encoding,
                             matches: [..] const Viewer.SearchMatch,
                             context: maybe *const Viewer.SearchMatch)->SearchResultSamples fail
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
        let sample = Utf8.byteIndex(text, SampleRunes)
        var result = displaySample(text.toString(), sample.index)
        if sample.success or count < match.length
        {
            result += '…'
        }

        return result
    }

    private func displaySample(text: string, end = Swag.U64.Max)->String
    {
        var result: #returntype
        var read:   u64
        while read < Math.min(end, text.count)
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
                             match: Viewer.SearchMatch,
                             result: *SearchResultSamples) fail
    {
        if match.offset > size or match.length > size - match.offset
        {
            fail Errors.InvalidFormatError{}
        }

        // Each side has its own fixed buffer. A long match never moves the context reads away
        // from the two boundaries of the occurrence.
        var bytes: [4 * ContextRunes + 4] u8
        let beforeStart = match.offset - Math.min(match.offset, bytes.count)
        let prefix      = bytes[until match.offset - beforeStart]
        if not (try source.readExactAt(beforeStart, prefix))
        {
            fail Errors.InvalidFormatError{}
        }

        let decodedBefore = Text.decode(prefix[leadingPartialRune(prefix, beforeStart, encoding) to], encoding)
        let beforeBreak   = Utf8.lastIndexOfAny(decodedBefore, ['\r'_rune, '\n'_rune])
        let beforeLine    = beforeBreak == Swag.U64.Max ? decodedBefore.toString() : decodedBefore.toString()[beforeBreak + 1 to]
        let beforeRunes   = Utf8.countRunes(beforeLine)
        let keptFrom      = Utf8.byteIndex(beforeLine, beforeRunes - Math.min(beforeRunes, ContextRunes)).index
        if keptFrom or (beforeStart and beforeBreak == Swag.U64.Max)
        {
            result.before += '…'
        }

        result.before += displaySample(beforeLine[keptFrom to])
        result.match  = try readMatch(source, encoding, match)

        let afterStart = match.offset + match.length
        let suffix     = bytes[until Math.min(size - afterStart, bytes.count)]
        if not (try source.readExactAt(afterStart, suffix))
        {
            fail Errors.InvalidFormatError{}
        }

        let decodedAfter = Text.decode(suffix, encoding)
        let afterBreak   = Utf8.indexOfAny(decodedAfter, ['\r'_rune, '\n'_rune])
        let afterLine    = decodedAfter.toString()[until Math.min(afterBreak, decodedAfter.length)]
        let kept         = Utf8.byteIndex(afterLine, ContextRunes)
        result.after = displaySample(afterLine, kept.index)
        if kept.success or (afterStart + suffix.count < size and afterBreak == Swag.U64.Max)
        {
            result.after += '…'
        }
    }

    // Subtracting a multiple of four preserves source code-unit alignment. A left buffer can
    // still start inside a UTF-8 rune or on the trailing half of a UTF-16 surrogate pair.
    private func leadingPartialRune(bytes: [..] const u8, offset: u64, encoding: Text.Encoding)->u64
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

    mtd opDrop()
    {
        .window.stopTimer(ref .timer)
        .load.cancel()
        .load.wait()
    }
}
