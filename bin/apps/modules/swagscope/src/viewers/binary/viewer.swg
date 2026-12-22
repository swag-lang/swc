#global internal
#global namespace Viewers.Binary

using Core, Pixel, Gui

// Describes the executable and archive inspector to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "binary"
        .staticName   = "Binary"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Binary)
        .create       = ref createViewer
        .smokeFixture = "ico/appicon.ico"
        .probe        = func(probe: Viewer.ProbeContent)->bool => isDicomPart10(probe.head) or
                                                                  isDjvuFile(probe.head) or
                                                                  isSqliteDatabase(probe.head) or
                                                                  isTnef(probe.head)
        .addSelectors([
            ".exe", ".dll", ".sys", ".ocx", ".cpl", ".scr", ".efi", ".drv", ".mui", ".mun",
            ".winmd", ".node", ".pyd", ".obj", ".o", ".lib", ".a", ".so", ".elf", ".ko", ".axf",
            ".dylib", ".bundle", ".wasm", ".scc", ".zip", ".jar", ".war", ".apk", ".aar", ".epub",
            ".whl", ".nupkg", ".vsix", ".crx", ".xpi", ".docx", ".xlsx", ".pptx", ".odt", ".ods",
            ".odp", ".otf", ".woff", ".woff2", ".ico", ".cur", ".gz", ".tgz", ".bz2", ".tbz2",
            ".xz", ".txz", ".zst", ".tzst", ".7z", ".rar", ".cab", ".msi", ".doc", ".xls", ".ppt",
            ".ps", ".eps", ".class", ".dex", ".sqlite", ".sqlite3", ".db", ".gpkg", ".pdb", ".mid", ".midi", ".wav",
            ".avi", ".webp", ".mp3", ".flac", ".ogg", ".oga", ".ogv", ".mp4", ".m4a", ".m4v",
            ".mov", ".3gp", ".3g2", ".mkv", ".webm", ".dcm", ".dicom", ".djv", ".djvu", ".msg", ".oft", ".tnef", "winmail.dat", "*"])
    }

    return result
}

private
{
    const OffsetWidth    = 116.0
    const DetailMinWidth = 200.0
    const FillRows       = 128_u64
    const CommandWidth   = 80.0
}

// Commands shared by the context menu, keyboard, and command bar.
struct Action {}

impl Action
{
    const CopyAll            = "scope.binary.copyAll"
    const CopyLine           = "scope.binary.copyLine"
    const ExpandAll          = "scope.binary.expandAll"
    const CollapseAll        = "scope.binary.collapseAll"
    const GoTo               = "scope.binary.goTo"
    const Back               = "scope.binary.back"
    const Forward            = "scope.binary.forward"
    const ExtractAttachments = "scope.binary.extractAttachments"
}

// Lanes one row of the report is read across.
enum Column
{
    Field      // Structure or field name, and the tree indentation.
    Value      // The value itself, in the spelling its type is read in.
    Offset     // Where in the file the value was read.
    Detail     // What the value means.
}

// Structured view of a binary file.
//
// Every format reader produces the same thing — a flat, levelled list of rows — so this view knows
// nothing about executables, libraries or containers. It turns rows into a tree, maps a file offset
// back onto the row that covers it, and copies the whole report as text.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late
    {
        commands:      *Wnd
        backButton:    *IconButton
        forwardButton: *IconButton
        list:          *ListCtrl
        page:          *ReportPage
    }

    hasPage: bool     // Whether the format gave an overview the report page can show.

    previewBand:             maybe *StackLayoutCtrl
    doc:                     Document
    pendingDoc:              Document
    rowLines:                Array!{maybe *ListLine}     // Line created for each report row, in row order.
    fillParents:             Array!{maybe *ListLine}
    fillIndex:               u64
    details:                 String
    failureReason:           String
    loadFileName:            String
    loadTexts:               Texts
    loadTask:                Swag.Task!{bool}     // Reads the image into `pendingDoc`; true when it opened.
    loadTimer:               maybe *Timer
    filterTimer:             maybe *Timer
    loadPublished:           bool
    services:                Viewer.HostServices
    retireRequested:         bool
    retired:                 bool
    reloadLanguageRequested: bool
    restoreExpanded:         Array!{bool}
    restoreSelected:         u64 = Swag.U64.Max
    history:                 Array!{u64}
    historyIndex:            u64 = Swag.U64.Max
    historyNavigating:       bool
    searchRow:               u64 = Swag.U64.Max
    searchColumn:            u64
    searchOffset:            u64
    searchLength:            u64
    searchVisibleIndex:      u32 = Swag.U32.Max
    filterQuery:             String
    filterOptions:           Viewer.SearchOptions
    filterIncluded:          Array!{bool}
    notice:                  maybe *Toast     // Says how the last attachment extraction went.
}

impl Panel
{
    // Returns the exact text displayed in one logical report cell.
    private mtd cellText(rowIndex, column: u64)->String
    {
        let row = ref .doc.report.rows[rowIndex]
        switch column
        {
        case cast(u64, Column.Field):  return row.label
        case cast(u64, Column.Value):  return row.value
        case cast(u64, Column.Offset): return row.offset == Swag.U64.Max ? String.from("") : hexText(row.offset, 8)
        case cast(u64, Column.Detail): return row.detail
        default: return String.from("")
        }
    }

    // Gives every lane a stable semantic ink derived from the current theme.
    private mtd styleLine(rowIndex: u64, line: *ListLine)
    {
        let row    = ref .doc.report.rows[rowIndex]
        let colors = .themeColors()
        let theme  = .theme()

        line.colorFg = row.kind == .Note ? theme.palette.caution.mark : {}
        line.itemAt(cast(u32, Column.Value)).colorFg  = theme.palette.alternate.mark
        line.itemAt(cast(u32, Column.Offset)).colorFg = colors.label_TextFaint
        line.itemAt(cast(u32, Column.Detail)).colorFg = colors.label_TextLight

        if row.kind == .Group
        {
            line.itemAt(cast(u32, Column.Field)).name.set(row.label, {bold: true})
        }
    }

    // Empties the tree so that [[Panel.fillListStep]] rebuilds it from the first report row.
    mtd beginFillList()
    {
        .list.clear()
        .rowLines.clear()
        .rowLines.resize(.doc.report.rows.count)
        .fillParents.clear()
        .fillIndex = 0
    }

    // Adds the next bounded batch of report rows to the tree, and returns whether the whole report is in.
    //
    // Rows arrive in report order, so a parent line always exists before the rows it owns, and a
    // bounded batch per GUI turn keeps a large report from freezing the window.
    mtd fillListStep()->bool
    {
        let end = Math.min(.fillIndex + FillRows, .doc.report.rows.count)

        for index in .fillIndex until end where .filterIncluded.isEmpty() or .filterIncluded[index]
        {
            let row   = ref .doc.report.rows[index]
            let depth = cast(u64, row.level)
            var parent: maybe *ListLine = null
            if depth and depth <= .fillParents.count
            {
                parent = .fillParents[depth - 1]
            }

            with let line = .list.createLine(parent)
            {
                .setItem(cast(u32, Column.Field), row.label)
                .setItem(cast(u32, Column.Value), row.value)
                .setItem(cast(u32, Column.Detail), row.detail)
            }

            if row.offset != Swag.U64.Max
            {
                let position = hexText(row.offset, 8)
                line.setItem(cast(u32, Column.Offset), position)
            }
            else
            {
                line.setItem(cast(u32, Column.Offset), "")
            }

            .styleLine(index, line)

            .fillParents.resize(depth + 1)
            .fillParents[depth] = line
            .rowLines[index]    = line
        }

        .fillIndex = end
        if end != .doc.report.rows.count
        {
            return false
        }

        .applyExpansion()
        .restoreSelection()
        .list.computeLayout()
        return true
    }

    // Opens the groups the report asked to start open.
    //
    // A row the list has not made visible cannot be expanded through the list, so the deeper groups
    // are only marked; expanding a root then inserts its whole marked subtree in one pass.
    private mtd applyExpansion()
    {
        if not .filterQuery.isEmpty()
        {
            .expandEveryGroup()
            return
        }

        for row, index in .doc.report.rows
        {
            let open = index < .restoreExpanded.count ? .restoreExpanded[index] : row.open
            if open and row.level and .rowLines[index]
            {
                .rowLines[index]!.expanded = true
            }
        }

        for row, index in .doc.report.rows
        {
            let open = index < .restoreExpanded.count ? .restoreExpanded[index] : row.open
            if open and not row.level and .rowLines[index]
            {
                .list.expand(unwrap .rowLines[index])
            }
        }

        .restoreExpanded.clear()
    }

    // Opens every group of the tree.
    //
    // Deeper groups are only marked; expanding each root then inserts its marked subtree in one pass.
    private mtd expandEveryGroup()
    {
        for row, index in .doc.report.rows where row.level and .rowLines[index]
        {
            .rowLines[index]!.expanded = true
        }

        for row, index in .doc.report.rows where not row.level and .rowLines[index]
        {
            .list.expand(unwrap .rowLines[index])
        }
    }

    // Selects again the row that was selected before the tree was rebuilt.
    private mtd restoreSelection()
    {
        if .restoreSelected >= .rowLines.count or not .rowLines[.restoreSelected]
        {
            if .filterQuery.isEmpty()
            {
                .restoreSelected = Swag.U64.Max
            }

            return
        }

        discard .selectReportRow(.restoreSelected, recordHistory: false)
        .restoreSelected = Swag.U64.Max
    }

    // Opens or closes every group at once.
    mtd setExpandedAll(expand: bool)
    {
        .list.collapseAll()
        if expand
        {
            .expandEveryGroup()
        }

        .list.computeLayout()
        .invalidate()
    }

    // Selects the innermost report row whose bytes contain `offset`, and returns whether one does.
    //
    // This is what turns a file offset into a place in the file's layout. Group rows carry the range
    // they cover, so an offset deep inside a section's payload still lands on that section.
    mtd revealOffset(offset: u64)->bool
    {
        let index = .doc.report.rowAt(offset)
        if index == Swag.U64.Max
        {
            return false
        }

        return .selectReportRow(index)
    }

    // Shows the report page, or the structure tree under it when `page` is false.
    //
    // A file whose format gives no overview has no page: its tree is all there is.
    mtd showPage(page: bool)
    {
        let shown = page and .hasPage
        .page.show(shown)
        .list.show(not shown)
        .applyLayout()
        .layoutColumns()
    }

    // Selects report row `index` after opening its ancestors, and returns whether it could be selected.
    private mtd selectReportRow(index: u64, recordHistory = true)->bool
    {
        if index >= .rowLines.count
        {
            return false
        }

        if .page.isLocallyVisible()
        {
            .showPage(false)
        }

        let line = .rowLines[index]
        if not line
        {
            return false
        }

        .expandTo(line)
        let visible = .visibleIndexOf(line)
        if visible == Swag.U32.Max
        {
            return false
        }

        .list.unselectAll()
        .list.selectLine(visible)
        .list.setFocusedIndex(visible)
        .list.setFocus()
        .searchVisibleIndex = visible
        if recordHistory
        {
            .recordHistory(index)
        }

        return true
    }

    private mtd reportIndexOf(line: maybe *ListLine)->u64
    {
        if not line
        {
            return Swag.U64.Max
        }

        for rowLine, index in .rowLines where rowLine == line
        {
            return index
        }

        return Swag.U64.Max
    }

    private mtd selectedReportIndex()->u64 => .reportIndexOf(.list.selectedLine())

    private mtd recordHistory(index: u64)
    {
        if .historyNavigating or index >= .doc.report.rows.count
        {
            return
        }

        if .historyIndex < .history.count and .history[.historyIndex] == index
        {
            return
        }

        if .historyIndex != Swag.U64.Max and .historyIndex + 1 < .history.count
        {
            .history.resize(.historyIndex + 1)
        }

        .history.add(index)
        .historyIndex = .history.count - 1
        .refreshHistoryCommands()
    }

    private mtd refreshHistoryCommands()
    {
        .backButton.enable(.historyIndex != Swag.U64.Max and .historyIndex != 0)
        .forwardButton.enable(.historyIndex != Swag.U64.Max and .historyIndex + 1 < .history.count)
        let available = .backButton.isEnabled() or .forwardButton.isEnabled()
        if .backButton.isLocallyVisible() != available
        {
            .backButton.show(available)
            .forwardButton.show(available)
            .services.chromeChanged(me)
        }
    }

    // Moves `direction` steps through the rows selected so far, and returns whether a row was selected.
    mtd navigateHistory(direction: s32)->bool
    {
        if .historyIndex == Swag.U64.Max
        {
            return false
        }

        let next = cast(s64, .historyIndex) + direction
        if next < 0 or next >= cast(s64, .history.count)
        {
            return false
        }

        .historyNavigating = true
        defer .historyNavigating = false
        if not .selectReportRow(.history[cast(u64, next)], recordHistory: false)
        {
            return false
        }

        .historyIndex = cast(u64, next)
        .refreshHistoryCommands()
        return true
    }

    // Collects every occurrence of `text` in the cells of the rows the filter keeps.
    //
    // The decoded report is searched rather than the raw bytes, so every match is text the reader can
    // see.
    mtd collectMatches(text: string, options: Viewer.SearchOptions, result: *Array!{Viewer.SearchMatch})
    {
        var matcher = catch Viewer.createNameMatcher(text, options) { return; }
        for row, rowIndex in .doc.report.rows where .filterIncluded.isEmpty() or .filterIncluded[rowIndex]
        {
            Viewer.collectTextMatches(row.label, ref matcher, rowIndex, cast(u64, Column.Field), 0, result)
            Viewer.collectTextMatches(row.value, ref matcher, rowIndex, cast(u64, Column.Value), 0, result)
            if row.offset != Swag.U64.Max
            {
                let offset = hexText(row.offset, 8)
                Viewer.collectTextMatches(offset, ref matcher, rowIndex, cast(u64, Column.Offset), 0, result)
            }

            Viewer.collectTextMatches(row.detail, ref matcher, rowIndex, cast(u64, Column.Detail), 0, result)
        }
    }

    // Selects the row of `match` and outlines its text, and returns whether it could be revealed.
    mtd revealMatch(match: Viewer.SearchMatch, _: string)->bool
    {
        if match.major >= .doc.report.rows.count or match.minor > cast(u64, Column.Detail)
        {
            return false
        }

        .clearSearchHighlight()
        if not .selectReportRow(match.major)
        {
            return false
        }

        let source = .cellText(match.major, match.minor)
        if match.offset + match.length > source.length
        {
            return false
        }

        .searchRow    = match.major
        .searchColumn = match.minor
        .searchOffset = match.offset
        .searchLength = match.length
        .list.invalidate()
        return true
    }

    // Writes the bounds of the outlined match to `result`, and returns whether one is visible.
    mtd searchBounds(result: *Math.Rectangle)->bool
    {
        if .searchVisibleIndex == Swag.U32.Max or
           .searchRow >= .rowLines.count or
           not .rowLines[.searchRow]
        {
            return false
        }

        let source = .cellText(.searchRow, .searchColumn)
        return Viewer.listCellMatchBounds(.list, .searchVisibleIndex, cast(u32, .searchColumn), source, .searchOffset, .searchLength, result)
    }

    // Removes the outline and the selection a search left behind.
    mtd clearSearch()
    {
        .clearSearchHighlight()
        .searchVisibleIndex = Swag.U32.Max
        .list.unselectAll()
        .list.invalidate()
    }

    private mtd clearSearchHighlight()
    {
        .searchRow    = Swag.U64.Max
        .searchColumn = 0
        .searchOffset = 0
        .searchLength = 0
    }

    // Reports whether report row `rowIndex` matches the filter query in its label, value, detail or
    // hexadecimal offset.
    private mtd rowMatchesFilter(rowIndex: u64, matcher: *Text.NameMatcher)->bool
    {
        let row = ref .doc.report.rows[rowIndex]
        var matches: Array!{Viewer.SearchMatch}
        Viewer.collectTextMatches(row.label, matcher, 0, 0, 0, ref matches)
        Viewer.collectTextMatches(row.value, matcher, 0, 0, 0, ref matches)
        Viewer.collectTextMatches(row.detail, matcher, 0, 0, 0, ref matches)
        if row.offset != Swag.U64.Max
        {
            let offset = hexText(row.offset, 8)
            Viewer.collectTextMatches(offset, matcher, 0, 0, 0, ref matches)
        }

        return not matches.isEmpty()
    }

    // Marks the rows the filter keeps: every direct match, and each ancestor needed to reach one.
    //
    // Filtering therefore never turns a nested field into an orphan row or leaves it behind a
    // collapsed parent.
    private mtd rebuildFilterIndex()
    {
        .filterIncluded.clear()
        if .filterQuery.isEmpty()
        {
            return
        }

        if not Viewer.patternIsValid(.filterQuery, .filterOptions)
        {
            return
        }

        var matcher = assume Viewer.createNameMatcher(.filterQuery, .filterOptions)
        .filterIncluded.resize(.doc.report.rows.count)
        for index in .doc.report.rows.count
        {
            .filterIncluded[index] = .rowMatchesFilter(index, ref matcher)
        }

        // Rows are stored in preorder, so walking backward from a direct match finds each parent
        // at the first preceding shallower level. Mark that chain without leaking a match into an
        // earlier sibling branch.
        for matched in .doc.report.rows.count where .filterIncluded[matched]
        {
            var depth  = cast(u64, .doc.report.rows[matched].level)
            var parent = matched
            while depth and parent
            {
                parent -= 1
                let candidateDepth = cast(u64, .doc.report.rows[parent].level)
                if candidateDepth >= depth
                {
                    continue
                }

                .filterIncluded[parent] = true
                depth = candidateDepth
            }
        }
    }

    // Shows only the rows matching `query` and their ancestors, or every row when `query` is empty.
    mtd applyFilter(query: string, options: Viewer.SearchOptions)
    {
        let enteringFilter = .filterQuery.isEmpty() and query.count
        if enteringFilter and .loadPublished
        {
            .captureViewState()
        }

        .filterQuery   = query
        .filterOptions = options
        .filterOptions.expression = null
        if not .loadPublished
        {
            return
        }

        if query.count and .page.isLocallyVisible()
        {
            .showPage(false)
        }

        .rebuildFilterIndex()
        .stopTimer(ref .filterTimer)

        .beginFillList()
        if .fillListStep()
        {
            .layoutColumns()
            .invalidate()
        }
        else if not .loadTimer
        {
            .filterTimer = .addTimer(1_ms)
        }
    }

    // Opens every group between the root and `line`, outermost first.
    private mtd expandTo(line: *ListLine)
    {
        var chain: Array!{*ListLine}
        var walk = line.parent
        while walk
        {
            chain.add(walk)
            walk = walk.parent
        }

        for ancestor in chain.reversed()
        {
            .list.expand(ancestor)
        }
    }

    // Returns where `line` currently sits among the visible rows, or `Swag.U32.Max`.
    private mtd visibleIndexOf(line: *ListLine)->u32
    {
        for index in .list.lineCount() where .list.lineAt(index) == line
        {
            return index
        }

        return Swag.U32.Max
    }

    // Puts the whole report on the clipboard, as indented text.
    mtd copyReport()
    {
        let text = .doc.report.toText()
        Clipboard.setString(text)
    }

    // Puts the visible cells of the selected row on the clipboard.
    mtd copySelectedLine()
    {
        let line = .list.selectedLine()
        if not line
        {
            return
        }

        var text: String
        for column in 4
        {
            let item = line.itemAt(cast(u32, column))
            if item.name.text.isEmpty()
            {
                continue
            }

            if not text.isEmpty()
            {
                text += "  "
            }

            text += item.name.text
        }

        Clipboard.setString(text)
    }

    // Returns the file offset of the selected row, or zero when no selected row has one.
    private mtd selectedOffset()->u64
    {
        let selected = .selectedReportIndex()
        if selected < .doc.report.rows.count and .doc.report.rows[selected].offset != Swag.U64.Max
        {
            return .doc.report.rows[selected].offset
        }

        return 0
    }

    // Selects the row covering the offset `text` names, and returns whether there is one.
    //
    // `text` follows the go-to grammar every viewer shares; a signed offset and `caret` refer to the
    // selected row.
    mtd goToTypedOffset(text: string)->bool
    {
        let target = parseFileOffset(text, .selectedOffset(), .doc.image.fileSize)
        if target == Swag.U64.Max
        {
            return false
        }

        return .revealOffset(target)
    }

    // Extracts the attachments of the opened mail message into the folder named by `--folder`, or
    // into the folder a dialog asks for when there is no argument, and says how it went.
    mtd extractAttachmentsCommand(arguments: [..] const string)
    {
        if .doc.report.attachments.isEmpty()
        {
            return
        }

        var folder: String
        if arguments.count
        {
            var request: MailExtractRequest
            let parsed = catch CommandLine.parse(ref request, arguments) as error
            {
                .showAttachmentNotice(texts().ui_AttachmentsFailed, Errors.message(error), .Failure)
                return
            }

            discard parsed
            folder = #move request.folder
        }

        if folder.isEmpty()
        {
            let surface = .surface
            if not surface
            {
                return
            }

            with var options: FileDlgOptions
            {
                .mode  = .SelectFolder
                .title = texts().ui_MenuExtractAttachments
            }

            let dialog = FileDlg.create(surface, options)
            if dialog.doModal() != Dialog.BtnOk
            {
                return
            }

            folder = dialog.selectedPath()
        }

        let strings = texts()
        let result  = catch extractMailAttachments(ref .doc.report, folder.toString()) as error
        {
            .showAttachmentNotice(strings.ui_AttachmentsFailed, Errors.message(error), .Failure)
            return
        }

        var message = result.written == 1 ? String.from(strings.ui_AttachmentExtracted) : Format.toString(strings.ui_AttachmentsExtracted, result.written)
        if result.kept
        {
            message = Format.toString(strings.ui_AttachmentsKept, message, result.kept)
        }

        .showAttachmentNotice(message, folder.toString(), .Done)
    }

    private mtd showAttachmentNotice(message, detail: string, tone: ToastTone)
    {
        if not .notice
        {
            .notice = Toast.create(me, "scope.binary.notice")
        }

        .notice.show(message, detail, tone)
    }

    // Asks for a file offset and selects the row that covers it.
    mtd promptGoToOffset()
    {
        let surface = .surface
        if not surface or not .doc.image.fileSize
        {
            return
        }

        let currentText = hexText(.selectedOffset(), 8)

        with var options: EditDlgOptions
        {
            .title   = texts().ui_MenuGoTo
            .message = texts().ui_GoToMessage
            .text    = currentText.toString()
        }

        let dialog = EditDlg.createSingleLine(surface, options)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        let typed = dialog.text()
        discard .goToTypedOffset(typed)
    }

    // Creates the popup menu that offers every command of the viewer.
    mtd createCommandMenu()->*MenuCtrl
    {
        with let menu = MenuCtrl.createPopup(me, owner: me)
        {
            .addItem(Action.CopyAll)
            .addItem(Action.CopyLine)
            .addSeparator()
            .addItem(Action.ExpandAll)
            .addItem(Action.CollapseAll)
            .addSeparator()
            .addItem(Action.GoTo)
            .addItem(Action.Back)
            .addItem(Action.Forward)
            .addSeparator()
            .addItem(Action.ExtractAttachments)
        }

        return menu
    }

    // Shows the command menu at `surfacePos`, in surface coordinates.
    mtd showContextMenu(surfacePos: Math.Point)
    {
        let menu = .createCommandMenu()
        discard menu.doModal(surfacePos, .TopLeft, autoDestroy: true)
    }

    // Divides the visible width into the four lanes a row is read across.
    //
    // The meaning lane takes what the other three leave, because it is the only one whose content
    // has no natural width: a flag list is as long as the flags that are set.
    mtd layoutColumns()
    {
        if .list == null
        {
            return
        }

        let room  = Math.max(.list.listView.paddedClientRect().width, 480.0)
        let field = Math.max(room * 0.28, 180.0)
        let value = Math.max(room * 0.20, 130.0)
        let lanes = field + value + OffsetWidth + DetailMinWidth

        .list.setColumnWidth(cast(u32, Column.Field), field)
        .list.setColumnWidth(cast(u32, Column.Value), value)
        .list.setColumnWidth(cast(u32, Column.Offset), OffsetWidth)
        .list.setColumnWidth(cast(u32, Column.Detail), DetailMinWidth)

        // The separators and the leading padding belong to the header's width but to no lane, so
        // what they take is measured rather than guessed: a lane sized past it puts a horizontal
        // scrollbar under a table that had room for its content.
        let chrome = .list.header.contentWidth() - lanes
        let detail = Math.max(room - chrome - field - value - OffsetWidth, DetailMinWidth)
        .list.setColumnWidth(cast(u32, Column.Detail), detail)
        .list.computeLayout()
    }

    // Shows a card above the report for every image the document extracted.
    mtd fillPreviews()
    {
        if .doc.previews.isEmpty()
        {
            return
        }

        with let band = StackLayoutCtrl.create(me, .HorizontalCenter, {0, 0, 0, 152})
        {
            .dockStyle       = .Top
            .backgroundStyle = .View
            .padding         = {12, 10, 12, 8}
            .spacing         = 8
        }

        .previewBand = band

        for preview in .doc.previews
        {
            let tile = StackLayoutCtrl.create(band, .Top, {0, 0, 160, 132})
            tile.spacing = 4
            with let image = ImageView.create(tile, {0, 0, 160, 104})
            {
                .backgroundStyle = .View
                .setImage(preview.image)
            }

            with let label = Label.create(tile, preview.label, {0, 0, 160, 24}, null, .SecondaryText | .Ellipsis)
            {
                .setTextAlignment(.Center, .Center)
            }
        }
    }

    // Fits every preview card into one restrained row.
    //
    // Large icon families get smaller cards instead of forcing a second permanent toolbar-sized band
    // into the document.
    mtd layoutPreviews()
    {
        if not .previewBand
        {
            return
        }

        let band  = .previewBand
        let count = band.children.count
        if not count
        {
            return
        }

        let room = Math.max(band.paddedClientRect().width - cast(f32, count - 1) * band.spacing, 1)

        // Leave one logical pixel per card for device-pixel rounding at fractional DPI scales.
        let width = Math.min(160.0, (room - cast(f32, count)) / cast(f32, count))
        for child in band.children
        {
            child.resize(width, 132)
            for item in child.children
            {
                item.resize(width, item.position.height)
            }
        }

        band.computeLayout()
    }
}

impl IActionUI for Action
{
    mtd impl accept(cxt: ActionContext)->bool
    {
        switch cxt.id
        {
        case Action.CopyAll, Action.CopyLine, Action.ExpandAll, Action.CollapseAll,
             Action.GoTo, Action.Back, Action.Forward, Action.ExtractAttachments:
            return true
        }

        return false
    }

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let view  = assume cast(*Panel, cxt.wnd)
        let texts = texts()
        let theme = view.theme()

        switch cxt.id
        {
        case Action.CopyAll:
            evt.updatedFields |= .Name | .Icon | .Shortcut
            evt.name          = texts.ui_MenuCopyAll
            evt.icon          = theme.icon(.Copy)
            evt.shortcut      = "Ctrl C"

        case Action.CopyLine:
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name          = texts.ui_MenuCopyLine
            evt.icon          = theme.icon(.Copy)
            evt.disabled      = view.list.selectedLine() == null

        case Action.ExpandAll:
            evt.updatedFields |= .Name | .Icon | .Shortcut
            evt.name          = texts.ui_MenuExpand
            evt.icon          = theme.icon(.ChevronRight)
            evt.shortcut      = "Ctrl E"

        case Action.CollapseAll:
            evt.updatedFields |= .Name | .Icon | .Shortcut
            evt.name          = texts.ui_MenuCollapse
            evt.icon          = theme.icon(.ChevronDown)
            evt.shortcut      = "Ctrl Shift E"

        case Action.GoTo:
            evt.icon          = theme.icon(.GoTo)
            evt.updatedFields |= .Name | .Icon | .Shortcut | .Disabled
            evt.name          = texts.ui_MenuGoTo
            evt.shortcut      = "Ctrl G"
            evt.disabled      = not view.doc.image.fileSize

        case Action.Back:
            evt.updatedFields |= .Name | .Icon | .Shortcut | .Disabled
            evt.name          = texts.ui_MenuBack
            evt.icon          = theme.icon(.ChevronLeft)
            evt.shortcut      = "Alt Left"
            evt.disabled      = view.historyIndex == Swag.U64.Max or not view.historyIndex

        case Action.ExtractAttachments:
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name          = texts.ui_MenuExtractAttachments
            evt.icon          = theme.icon(.SaveAs)
            evt.disabled      = view.doc.report.attachments.isEmpty()

        case Action.Forward:
            evt.updatedFields |= .Name | .Icon | .Shortcut | .Disabled
            evt.name          = texts.ui_MenuForward
            evt.icon          = theme.icon(.ChevronRight)
            evt.shortcut      = "Alt Right"
            evt.disabled      = view.historyIndex == Swag.U64.Max or view.historyIndex + 1 >= view.history.count
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let view = assume cast(*Panel, cxt.wnd)
        switch cxt.id
        {
        case Action.CopyAll:            view.copyReport()
        case Action.CopyLine:           view.copySelectedLine()
        case Action.ExpandAll:          view.setExpandedAll(true)
        case Action.CollapseAll:        view.setExpandedAll(false)
        case Action.GoTo:               view.promptGoToOffset()
        case Action.Back:               discard view.navigateHistory(-1)
        case Action.Forward:            discard view.navigateHistory(1)
        case Action.ExtractAttachments: view.extractAttachmentsCommand([])
        }

        return true
    }
}

impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.binary.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        switch evt.kind
        {
        case .LanguageChanged:
            .retranslate()
            .requestLanguageReload()

        case .ThemeChanged:
            for line, index in .rowLines where line
            {
                .styleLine(index, line)
            }

            .list.invalidate()

        default:
            evt.accepted = false
        }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .filterTimer
        {
            if not .fillListStep()
            {
                return
            }

            .stopTimer(ref .filterTimer)
            .layoutColumns()
            .invalidate()
            return
        }

        if evt.timer != .loadTimer
        {
            evt.accepted = false
            return
        }

        .continueFill()
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if evt.task != ref .loadTask or not .loadTask.isDone()
        {
            evt.accepted = false
            return
        }

        let opened = assume .loadTask.take()
        if .retireRequested
        {
            return
        }

        if .reloadLanguageRequested
        {
            .reloadLanguageRequested = false
            .pendingDoc = {}
            .startLoad()
            return
        }

        if not opened
        {
            .publishLoadFailure(.pendingDoc.image.failureReason)
            return
        }

        if .previewBand
        {
            .previewBand.destroy()
            .previewBand = null
        }

        .list.clear()
        .searchRow          = Swag.U64.Max
        .searchVisibleIndex = Swag.U32.Max
        .doc                = #move .pendingDoc
        .details            = .doc.report.summary
        .loadPublished      = true
        .rebuildFilterIndex()
        .beginFillList()
        .services.showDetails(me, .details)

        // An executable opens on its report page; the tree is a lens entry away.
        .hasPage = not .doc.report.overview.sections.isEmpty()
        .page.setDocument(ref .doc, Path.fileName(.loadFileName) orelse "")
        .showPage(true)

        // The report fills the list a slice per frame, so a large one never stalls the window.
        .loadTimer = .addTimer(1_ms)
        .continueFill()
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .layoutPreviews()
        .layoutColumns()
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        let control      = evt.modifiers.has(.Control)
        let alt          = evt.modifiers.has(.Alt)
        let controlShift = control and evt.modifiers.has(.Shift)
        switch evt.key
        {
        case .E where controlShift: .sendCommandEvent(Action.CollapseAll)
        case .E where control:      .sendCommandEvent(Action.ExpandAll)
        case .C where control:      .sendCommandEvent(Action.CopyAll)
        case .G where control:      .sendCommandEvent(Action.GoTo)
        case .Left where alt:       .sendCommandEvent(Action.Back)
        case .Right where alt:      .sendCommandEvent(Action.Forward)
        default: evt.accepted = false
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .retireBlocking()
    }
}

impl Panel
{
    // Writes the column headers again in the active language.
    mtd retranslate()
    {
        let texts = texts()
        .list.header.itemAt(cast(u32, Column.Field)).name  = texts.ui_ColField
        .list.header.itemAt(cast(u32, Column.Value)).name  = texts.ui_ColValue
        .list.header.itemAt(cast(u32, Column.Offset)).name = texts.ui_ColOffset
        .list.header.itemAt(cast(u32, Column.Detail)).name = texts.ui_ColDetail
        .list.header.invalidate()
    }

    private mtd captureViewState()
    {
        .restoreExpanded.clear()
        .restoreExpanded.resize(.rowLines.count)
        for line, index in .rowLines where line
        {
            .restoreExpanded[index] = line.expanded
        }

        .restoreSelected = .selectedReportIndex()
    }

    // Fills one more slice of the list, and finishes the load once the whole report is shown.
    private mtd continueFill()
    {
        if not .fillListStep()
        {
            return
        }

        .fillPreviews()
        .applyLayout()
        .layoutPreviews()
        .layoutColumns()
        .finishLoadTimer()
    }

    // Reports whether the report is still being read or shown.
    mtd const isLoading()->bool => .loadTask.isPending() or .loadTask.isDone() or .loadTimer != null

    // Rebuilds the report in the new language, keeping the expanded rows and the selection. A load
    // in progress is asked to reload once it finishes.
    private mtd requestLanguageReload()
    {
        if .retireRequested
        {
            return
        }

        .captureViewState()
        if .loadTask.isPending() or .loadTask.isDone()
        {
            .reloadLanguageRequested = true
            return
        }

        .pendingDoc = {}
        .startLoad()
    }

    // Reads and analyzes the image in the background, in the language active now. Its end
    // arrives as a [[Gui.TaskEvent]].
    private mtd startLoad(notify = true)
    {
        .loadTexts     = deref texts()
        .loadPublished = false
        .stopTimer(ref .loadTimer)

        let view = me
        .loadTask.submit(func|view|()->bool
        {
            setTextsOverride(ref view.loadTexts)
            defer setTextsOverride(null)
            return view.pendingDoc.open(view.loadFileName)
        },
                         .taskNotifier(ref .loadTask),
                         .Background)

        if notify
        {
            .services.loadingChanged(me)
        }
    }

    private mtd publishLoadFailure(reason: string)
    {
        .failureReason = reason
        .finishLoadTimer()
        .services.failed(me, .failureReason)
    }

    private mtd finishLoadTimer()
    {
        .stopTimer(ref .loadTimer)

        .stopTimer(ref .filterTimer)

        .services.loadingChanged(me)
    }

    // Asks the background read to stop, and returns whether it has ended so the viewer can be released.
    mtd retire()->bool
    {
        if .retired
        {
            return true
        }

        if not .retireRequested
        {
            .retireRequested = true
            .stopTimer(ref .loadTimer)
            .loadTask.cancel()
        }

        if .loadTask.isPending()
        {
            return false
        }

        .retired = true
        return true
    }

    // Stops the background read and waits for it to end, so the viewer can be released at once.
    mtd retireBlocking()
    {
        discard .retire()
        .loadTask.wait()
        .retired = true
    }

    // Gives the lens the way back and forward through the report.
    mtd describeLens(entries: *Viewer.LensEntries)
    {
        entries.addPositionCommand("scope.binary.menuGoTo",
                                   texts().ui_MenuGoTo,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       if not position.count
                                       {
                                           view.promptGoToOffset()
                                           return
                                       }

                                       let offset = parseFileOffset(position, view.selectedOffset(), view.doc.image.fileSize)
                                       if offset != Swag.U64.Max
                                       {
                                           discard view.revealOffset(offset)
                                       }
                                   },
                                   disabled: not .doc.image.fileSize,
                                   defaultKey: {modifiers: .Control, key: .G})

        // `:` and an offset, in the grammar of Go to Offset, select the row that covers it.
        if entries.prefix == .Line
        {
            let target = parseFileOffset(entries.query.toString(), .selectedOffset(), .doc.image.fileSize)
            if target != Swag.U64.Max
            {
                let value = Format.toString("%{X}", target)
                entries.addOptionInvocation("scope.binary.menuGoTo", "position", entries.query, Viewer.jumpRowText(appStrings().lens_GoToOffset, value, entries.query), .GoTo)
            }

            return
        }

        let strings = texts()
        if .doc.kind == .Scc
        {
            entries.add(strings.ui_ExploreContents,
                        .ExploreFolder,
                        func|view = me|()
                        {
                            maybeViewerWindowFor(view)?.openExplorer(view.loadFileName)
                        },
                        bindId: "scope.binary.exploreContents")
        }

        if .hasPage
        {
            let page = .page.isLocallyVisible()
            entries.add(page ? strings.ui_ShowStructure : strings.ui_ShowReport,
                        page ? .Outline : .File,
                        func|view = me, page|()
                        {
                            view.showPage(not page)
                            if page
                            {
                                view.list.setFocus()
                            }
                        },
                        bindId: "scope.binary.toggleStructure")
        }

        entries.add(strings.ui_MenuBack, .ChevronLeft, func|view = me|() { discard view.navigateHistory(-1) }, disabled: not .backButton.isEnabled(), defaultKey: {modifiers: .Alt, key: .Left}, bindId: "scope.binary.menuBack")
        entries.add(strings.ui_MenuForward, .ChevronRight, func|view = me|() { discard view.navigateHistory(1) }, disabled: not .forwardButton.isEnabled(), defaultKey: {modifiers: .Alt, key: .Right}, bindId: "scope.binary.menuForward")

        // The commands of the report's context menu, so none of them needs a right click.
        entries.add(strings.ui_MenuCopyAll, .Copy, func|view = me|() { view.copyReport() }, defaultKey: {modifiers: .Control, key: .C}, bindId: "scope.binary.menuCopyAll")
        entries.add(strings.ui_MenuCopyLine, .Copy, func|view = me|() { view.copySelectedLine() }, disabled: .list.selectedLine() == null, bindId: "scope.binary.menuCopyLine")
        entries.add(strings.ui_MenuExpand, .ChevronRight, func|view = me|() { view.setExpandedAll(true) }, defaultKey: {modifiers: .Control, key: .E}, bindId: "scope.binary.menuExpand")
        entries.add(strings.ui_MenuCollapse, .ChevronDown, func|view = me|() { view.setExpandedAll(false) }, defaultKey: {modifiers: .CtrlShift, key: .E}, bindId: "scope.binary.menuCollapse")
        entries.addArgumentCommand(Action.ExtractAttachments,
                                   strings.ui_MenuExtractAttachments,
                                   .SaveAs,
                                   func|view = me|(args) { view.extractAttachmentsCommand(args) },
                                   disabled: .doc.report.attachments.isEmpty(),
                                   argumentHelp: "Use --folder to choose where the attachments are written.")
    }

    // Creates the command group `host` registers for this viewer, and the history buttons in it.
    private mtd createCommandBar(host: Viewer.Host)
    {
        .commands = host.createCommandGroup(CommandWidth)

        let texts = texts()
        with .backButton = Viewer.createActionButton(.commands, .ChevronLeft)
        {
            .dockStyle = .Left
            .toolTip   = texts.ui_MenuBack
            .enable(false)
            .hide()
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.binary.menuBack") }
        }

        with .forwardButton = Viewer.createActionButton(.commands, .ChevronRight)
        {
            .dockStyle = .Left
            .toolTip   = texts.ui_MenuForward
            .enable(false)
            .hide()
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.binary.menuForward") }
        }
    }

    // Creates the tree the report is read in.
    //
    // The whole report is read in the fixed-width font: every second lane is a number, and a column
    // of hexadecimal that does not line up is a column that has to be read twice.
    private mtd createReportList()
    {
        let texts = texts()
        with .list = ListCtrl.createMultiColumns(me)
        {
            .dockStyle = .Center
            .style.setFont(me.theme().createDefaultFontFamilyFs(me.themeMetrics().defaultFixedFontSize))
            .setSelectionMode(.Single)
            .setFirstColumnIconMargin(false)
            .updateFlags(.HotTrack | .AlternateLines | .Ellipsis)
            .addColumn(texts.ui_ColField, 320)
            .addColumn(texts.ui_ColValue, 200)
            .addColumn(texts.ui_ColOffset, OffsetWidth)
            .addColumn(texts.ui_ColDetail, 320)
            .sigRightClicked     += func|view = me|(_, position) { view.showContextMenu(view.list.listView.localToSurface(position)) }
            .sigSelectionChanged += func|view = me|(list) { view.recordHistory(view.reportIndexOf(list.selectedLine())) }
        }
    }

    // Creates the viewer of the file `host` opens, and starts reading that file in the background.
    func create(host: Viewer.Host)->*Panel
    {
        let services = host.services()

        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.binary")
        {
            .backgroundStyle = .View
            .registerAction!{Action}()
            .services = services
        }

        result.createCommandBar(host)
        result.createReportList()
        with result.page = ReportPage.create(result)
        {
            .hide()
        }

        result.applyLayout()
        result.layoutColumns()
        result.loadFileName = host.fileName()
        result.startLoad(notify: false)
        return result
    }
}

// Creates the integrated binary format view.
impl Panel
{
    // Describes the binary in the information sheet: the structure its report recognized.
    mtd describeInformation(sheet: *InfoSheet)
    {
        if .doc.report.summary.isEmpty()
        {
            return
        }

        var data: MediaInfoData
        data.add(.Binary, group: true)
        data.add(.Format, .doc.report.summary)
        data.describe(sheet)
    }
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)
    host.attachView(view)
    host.setDetails(view.details)
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })

    with var search = Viewer.searchApi(view)
    {
        .describe = func(presentation)
        {
            presentation.canFilter         = true
            presentation.filterPlaceholder = texts().ui_Filter
            presentation.filterToolTip     = texts().ui_FilterTip
        }

        .filter = func|view|(text, options) => view.applyFilter(text, options)
    }

    host.setSearch(search)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })

    with var lifecycle: Viewer.LifecycleApi
    {
        .isLoading = func|view|()->bool => view.isLoading()
        .retire    = func|view|()->bool => view.retire()
    }

    host.setLifecycle(lifecycle)
}
