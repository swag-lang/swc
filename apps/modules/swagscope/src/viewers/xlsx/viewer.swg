#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

// Offers sheet values before the generic ZIP package structure.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "xlsx"
        .staticName   = "Workbook"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Xlsx)
        .create       = ref createViewer
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "xlsx/sample.xlsx"
        .addSelectors(".xlsx;.xlsm;.xltx;.xltm")
    }

    return result
}

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    return try renderWorkbookThumbnail(fileName, maxSide, colors, func(path)->Workbook fail => try Workbook.load(path, prioritizeActive: true))
}

// Reads a whole workbook, and can publish the first rows of a large sheet before it returns.
alias WorkbookLoader = func(string, maybe PublishFirstRows)->Workbook fail

private struct FirstRowsReadyEvent
{
    using event: Event
    workbook:    Workbook
}

impl IEvent for FirstRowsReadyEvent {}

// Where the reader left the first rows when the whole sheet replaces them.
private struct PreviewPosition
{
    first:     Address
    offset:    Math.Point
    selected:  Address
    anchor:    Address
    selection: MergedCells
}

#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    firstRowsShown:   bool     // The workbook in view holds only the first rows of its active sheet.
    openedX:          f32      // Where those rows were first shown.
    openedY:          f64
    openedCell:       Address
    workbook:         Workbook
    load:             Viewer.BackgroundLoad!{Workbook}
    sheetLoad:        Viewer.BackgroundLoad!{Workbook}
    sheetLoadIndex:   u64 = Swag.U64.Max
    pendingSheet:     u64 = Swag.U64.Max
    pendingSelection: WorksheetSelection
    cacheAccess:      u64
    pivotLoad:        Viewer.BackgroundLoad!{PivotCacheTotals}
    pivotLoadSheet:   u64
    pivotLoadIndex:   u64
    pivotLoadStatus:  u32
    pivotLoadIsPage:  bool
    pivotLoadChoices: Array!{u32}
    services:         Viewer.HostServices
    failure:          Viewer.FailureDiagnostic
    view:             maybe *HtmlView
    grid:             maybe *Grid
    gridHost:         maybe *Wnd
    selection:        Address
    textMode:         bool
    showHiddenRanges: bool
    sheet:            u64 = Swag.U64.Max
    visible:          Array!{u64}
    showHidden:       bool

    using steps: Viewer.PageSteps

    late
    {
        status:     *Label
        sheetStrip: *SheetStrip
        outline:    *DocumentOutline
    }
}

private struct WorksheetSelection
{
    first:   Address
    last:    Address
    named:   bool
    present: bool
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.xlsx.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .fitGridMargins()
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .pivotLoad.claim(evt)
        {
            .finishPivotFilter()
            return
        }

        if .sheetLoad.claim(evt)
        {
            .finishSheetLoad()
            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        .finishLoad()
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = .handleKey(evt)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged and not .workbook.sheets.isEmpty()
        {
            .publishSheets()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}

private impl Panel
{
    internal mtd showFirstRows(book: *Workbook)
    {
        if not .load.isPending() or .load.retiring or .firstRowsShown
        {
            return
        }

        .clearSheet()
        .workbook       = #move deref book
        .firstRowsShown = true
        .sheet          = .workbook.activeSheet
        .publishSheets()
        if let grid = .grid
        {
            .openedX    = grid.originX
            .openedY    = grid.originY
            .openedCell = grid.selected
        }

        .services.loadingChanged(me)
    }

    // Replaces the first rows, when they were shown, by the whole workbook.
    mtd finishLoad()
    {
        // The grid borrows the sheet that the finished load replaces.
        var position: PreviewPosition
        let moved   = .firstRowsShown and .previewPosition(ref position)
        let zoom    = .firstRowsShown and .sheet < .workbook.sheets.count ? .workbook.sheets[.sheet].zoom : 0
        let pending = .pendingSheet
        let cells   = .pendingSelection
        if .firstRowsShown
        {
            .clearSheet()
            .firstRowsShown = false
        }

        let cancelled = .load.task.isCancelled()
        .failure = .load.finishDiagnostic(ref .workbook)
        if cancelled
        {
            return
        }

        if .failure.kind != .None
        {
            .workbook = {}
            .services.failed(me, ref .failure)
            return
        }

        .sheet = .workbook.activeSheet
        if zoom
        {
            .workbook.sheets[.sheet].zoom = zoom
        }

        .publishSheets()
        if moved and .grid
        {
            .grid.restorePosition(position.first, position.offset, position.selected, position.anchor, position.selection)
        }

        if pending < .workbook.sheets.count
        {
            .requestSheet(pending, cells)
        }

        .services.loadingChanged(me)
    }

    // Returns whether the reader has moved since the first rows were shown.
    mtd previewPosition(position: *PreviewPosition)->bool
    {
        let grid = .grid
        if not grid or grid.rowOffsets.count < 2 or grid.columnOffsets.count < 2
        {
            return false
        }

        if grid.selected == .openedCell and
           grid.selection.first == grid.selection.last and
           grid.originX == .openedX and
           grid.originY == .openedY
        {
            return false
        }

        position.first.row = grid.rowAt(grid.originY)
        while cast(u64, position.first.column) + 2 < grid.columnOffsets.count and grid.columnOffsets[position.first.column + 1] <= grid.originX
        {
            position.first.column += 1
        }

        position.offset    = {grid.originX - grid.columnOffsets[position.first.column], cast(f32, grid.originY - grid.rowOffsets[position.first.row])}
        position.selected  = grid.selected
        position.anchor    = grid.selectionAnchor
        position.selection = grid.selection
        return true
    }

    mtd fitGridMargins()
    {
        if not .gridHost
        {
            return
        }

        let metrics  = .themeMetrics()
        let rows     = 3 * .workbook.sheets[.sheet].defaultRowHeight
        let room     = .clientRect().height - HeaderHeight - rows - metrics.scrollBar_Size
        let vertical = Math.clamp(Math.floor(room * 0.5), 0.0, metrics.floating_Inset)
        let side     = Math.min(metrics.floating_Inset, Math.floor(.clientRect().width * 0.04))
        .gridHost.margin = {side, vertical, side, vertical}
    }

    internal mtd retire()->bool
    {
        let workbookReady = .load.retire()
        let sheetsReady   = .sheetLoad.retire()
        let pivotReady    = .pivotLoad.retire()
        return workbookReady and sheetsReady and pivotReady
    }

    mtd refreshNavigation()
    {
        var position = Swag.U64.Max
        for index, ordinal in .visible where index == .sheet
        {
            position = ordinal
        }

        if .steps.updateSteps(position, .visible.count)
        {
            .services.chromeChanged(me)
        }

        .previousButton.toolTip = texts().ui_Previous
        .nextButton.toolTip     = texts().ui_Next
        .sheetStrip.setActive(.sheet)
        if .sheet < .workbook.sheets.count
        {
            // The sheet strip names the sheet in view once there are several to choose from.
            var details = .workbook.sheets[.sheet].details()
            if .grid
            {
                if not .sheetStrip.isLocallyVisible()
                {
                    details = Format.toString("% · %", .workbook.sheets[.sheet].name, details)
                }

                if .grid.hasSelection
                {
                    // The active cell survives when the pane drops trailing fields.
                    details = Format.toString("% · %", .grid.selectionLabel(), details)
                }
            }

            .services.showDetails(me, details)
        }
        else
        {
            .services.showDetails(me, .workbook.details())
        }
    }

    mtd publishSheets()
    {
        .visible.clear()
        var headings: Array!{DocumentHeading}
        for page, index in .workbook.sheets where .showHidden or not page.hidden
        {
            .visible.add(index)
            let name = page.hidden ? Format.toString(texts().ui_Hidden, page.name) : page.name
            headings.add(DocumentHeading{name, 1, index})
        }

        // Publishing can reset the list selection. Choose the sheet after the rows exist.
        .outline.publish(headings.toSlice())
        .sheetStrip.setSheets(ref .workbook, .visible.toSlice())
        .sheetStrip.show(.visible.count > 1)
        .services.chromeChanged(me)
        var target = Swag.U64.Max
        for index in .visible where index == .sheet
        {
            target = index
        }

        if target == Swag.U64.Max and not .visible.isEmpty()
        {
            target = .visible[0]
        }

        if target == Swag.U64.Max
        {
            .sheet = target
            .clearSheet()

            .status.setText(texts().ui_AllHidden)
            .status.show()
            .applyLayout()
        }
        else
        {
            .showSheet(target)
        }

        .refreshNavigation()
    }

    internal mtd showSheet(index: u64) => .requestSheet(index, {})

    internal mtd showCells(index: u64, first, last: Address, named = false)
    {
        .requestSheet(index, WorksheetSelection{first, last, named, true})
    }

    mtd requestSheet(index: u64, selection: WorksheetSelection)
    {
        if index >= .workbook.sheets.count or (.workbook.sheets[index].hidden and not .showHidden)
        {
            return
        }

        let abandoned = .pendingSheet < .workbook.sheets.count and .pendingSheet != index
        .pendingSheet     = Swag.U64.Max
        .pendingSelection = {}
        if not .workbook.sheetReady(index)
        {
            .pendingSheet     = index
            .pendingSelection = selection
            if .firstRowsShown
            {
                // The whole workbook opens the sheet once it is ready.
            }
            else if .sheetLoad.started and .sheetLoadIndex != index
            {
                .sheetLoad.task.cancel()
            }
            else if not .sheetLoad.started
            {
                .startSheetLoad(index)
            }

            .services.showDetails(me, texts().ui_Preparing)
            return
        }

        if abandoned and .sheetLoad.started
        {
            .sheetLoad.task.cancel()
        }

        .activateSheet(index)
        if selection.present and (not selection.named or .namedRangeVisible(ref .workbook.sheets[index], selection.first, selection.last))
        {
            .revealCell(selection.first)
            if selection.first != selection.last
            {
                .grid?.selectAddress(selection.last, reveal: false, extend: true)
            }
        }
    }

    mtd activateSheet(index: u64)
    {
        .touchSheet(index)
        if index != .sheet or (not .view and not .grid)
        {
            .sheet = index
            .buildSheet()
        }

        for row, position in .outline.rows where cast(u64, row.userData0) == index + 1
        {
            if .outline.list.selectedLine() != row
            {
                .outline.list.selectLine(cast(u32, position))
            }

            break
        }

        .refreshNavigation()
    }

    mtd startSheetLoad(index: u64)
    {
        let fileName = .load.fileName.toString()
        let version  = ref .workbook.sourceVersion
        .sheetLoadIndex = index
        .sheetLoad.start(func|fileName, version, index|()->Workbook fail
        {
            try checkWorkbookVersion(fileName, deref version)
            return try Workbook.load(fileName, requested: index)
        },
                         me)
    }

    mtd finishSheetLoad()
    {
        let index     = .sheetLoadIndex
        let cancelled = .sheetLoad.task.isCancelled()
        var result: Workbook
        let failure   = .sheetLoad.finishDiagnostic(ref result)
        if not cancelled and
           failure.kind == .None and
           .workbook.sourceVersion.sameVersion(result.sourceVersion)
        {
            for state, position in result.loads where state == .Ready
            {
                let previous = ref .workbook.sheets[position]
                .workbook.cells           -= previous.cells
                .workbook.omittedFormats  -= previous.omittedFormats
                deref previous            = #move result.sheets[position]
                .workbook.loads[position] = state
                .workbook.cells           += previous.cells
                .workbook.omittedFormats  += previous.omittedFormats
                .touchSheet(position)
            }
        }
        else if not cancelled
        {
            .workbook.loads[index] = .Unavailable
            if .pendingSheet == index
            {
                .pendingSheet     = Swag.U64.Max
                .pendingSelection = {}
                let message = failure.text()
                .services.showDetails(me, failure.kind == .None ? texts().err_Changed : message.toString())
            }
        }

        if .pendingSheet < .workbook.sheets.count
        {
            // requestSheet clears its pending state before activating the sheet.
            .requestSheet(.pendingSheet, #copy .pendingSelection)
        }

        .evictSheets(index)
    }

    mtd touchSheet(index: u64)
    {
        .cacheAccess += 1
        .workbook.sheets[index].cacheAccess = .cacheAccess
    }

    mtd evictSheets(recent: u64)
    {
        var retained = 0_u64
        for ref sheet in .workbook.sheets
        {
            retained += sheet.cacheBytes
        }

        while retained > .workbook.cacheBudget
        {
            var oldest = Swag.U64.Max
            for ref sheet, index in .workbook.sheets where sheet.cacheBytes and
                                                           index != .sheet and
                                                           index != recent and
                                                           index != .pendingSheet and
                                                           (not .pivotLoad.started or index != .pivotLoadSheet)
            {
                if oldest == Swag.U64.Max or sheet.cacheAccess < .workbook.sheets[oldest].cacheAccess
                {
                    oldest = index
                }
            }

            if oldest == Swag.U64.Max
            {
                return
            }

            let sheet = ref .workbook.sheets[oldest]
            retained                 -= sheet.cacheBytes
            .workbook.cells          -= sheet.cells
            .workbook.omittedFormats -= sheet.omittedFormats
            deref sheet              = Sheet{name: sheet.name, hidden: sheet.hidden, chartSheet: sheet.chartSheet}
            .workbook.loads[oldest]  = .Deferred
        }
    }

    mtd clearSheet()
    {
        .view?.hide()
        .view?.destroy()
        .view = null
        .gridHost?.hide()
        .gridHost?.destroy()
        .gridHost = null
        .grid     = null
    }

    mtd buildSheet(preserveSelection = false)
    {
        let address = .selection
        .clearSheet()
        let sheet = ref .workbook.sheets[.sheet]
        .textMode = .textMode and sheet.canReadAsText()
        if .textMode
        {
            var style = HtmlStyle.theme()
            style.maxContentWidth = 680
            with .view = HtmlView.createText(me, sheet.readingHtml(.showHiddenRanges, .workbook.sheetRichText(.sheet)), style)
            {
                .dockStyle = .Center
                .margin    = {.themeMetrics().floating_Inset, 0, .themeMetrics().floating_Inset, 0}
            }
        }
        else
        {
            with .gridHost = Wnd.create!{Wnd}(me, "scope.xlsx.grid")
            {
                .dockStyle       = .Center
                .backgroundStyle = .Transparent
            }

            .fitGridMargins()
            .grid = Grid.create(.gridHost, sheet, ref .workbook.styles, ref .workbook.formats, .showHiddenRanges)
            .grid.validationSheets = .workbook.sheets.toSlice()
            .grid.richText         = .workbook.sheetRichText(.sheet)
            .grid.sigDocumentLink  += func|view = me|(_, link, external)
            {
                if external
                {
                    view.sendCommand!{LinkOptions}(ViewerCommands.OpenLink, {url: link})
                    return
                }

                view.sendCommand!{CellOptions}(WorkbookCommands.Cell, {address: link})
            }

            .grid.sigFilterChanged += func|view = me|(_)
            {
                view.services.searchChanged(view)
            }
        }

        .status.hide()
        .applyLayout()
        if let grid = .grid
        {
            if preserveSelection
            {
                grid.selectAddress(address)
            }
            else
            {
                grid.restoreSavedView(sheet.savedView)
            }

            .selection       = grid.selected
            grid.sigSelected += func|view = me|(_)
            {
                if view.grid
                {
                    view.selection = view.grid.selected
                }

                view.refreshNavigation()
            }
        }

        .refreshNavigation()
    }

    internal mtd setTextMode(enabled: bool)
    {
        if .textMode == enabled or (enabled and (.sheet >= .workbook.sheets.count or not .workbook.sheets[.sheet].canReadAsText()))
        {
            return
        }

        .textMode = enabled
        if .sheet < .workbook.sheets.count
        {
            .buildSheet(true)
        }
    }

    internal mtd setHiddenRanges(enabled: bool)
    {
        if .showHiddenRanges == enabled
        {
            return
        }

        .showHiddenRanges = enabled
        if .sheet < .workbook.sheets.count
        {
            .buildSheet(true)
        }
    }

    internal mtd turn(direction: s32)
    {
        let current = .pendingSheet < .workbook.sheets.count ? .pendingSheet : .sheet
        for index, position in .visible where index == current
        {
            if direction < 0 and position > 0
            {
                .showSheet(.visible[position - 1])
            }
            else if direction > 0 and position + 1 < .visible.count
            {
                .showSheet(.visible[position + 1])
            }

            return
        }
    }

    internal mtd setShowHidden(enabled: bool)
    {
        if .showHidden == enabled
        {
            return
        }

        .showHidden = enabled
        .publishSheets()
    }

    mtd handleKey(key: *const KeyEvent)->bool
    {
        if key.kind != .Pressed
        {
            return false
        }

        let direction = Viewer.pageKeyDirection(key)
        if not direction
        {
            return false
        }

        .steps.turn(direction)
        return true
    }

    // Search displayed values and cell notes in workbook and row order. The cursor holds a sheet index and
    // an index into its sparse rows so each timer tick can yield without rescanning a sheet.
    mtd collectCellMatches(query: string, options: Viewer.SearchOptions, progress: *u64, matches: *Array!{Viewer.SearchMatch})->bool
    {
        if .load.isPending()
        {
            return false
        }

        var matcher    = catch Viewer.createNameMatcher(query, options) { return true }
        var sheetIndex = deref progress >> 32
        var rowIndex   = deref progress & 0xFFFF_FFFF
        var remaining  = 8_192_s64
        while sheetIndex < .workbook.sheets.count
        {
            let sheet = ref .workbook.sheets[sheetIndex]
            if (.showHidden or not sheet.hidden) and (.workbook.loads.isEmpty() or .workbook.loads[sheetIndex] != .Unavailable)
            {
                if not .workbook.sheetReady(sheetIndex)
                {
                    deref progress = (sheetIndex << 32) | rowIndex
                    if not .sheetLoad.started
                    {
                        .startSheetLoad(sheetIndex)
                    }

                    return false
                }

                // Notes follow the rows of their sheet in saved order.
                while rowIndex < sheet.rows.count + sheet.notes.count
                {
                    if rowIndex >= sheet.rows.count
                    {
                        let note = ref sheet.notes[rowIndex - sheet.rows.count]
                        rowIndex  += 1
                        remaining -= 1
                        let cell = sheet.cellAt(note.address)
                        if .addressIsShown(sheet, note.address) and
                           not (cell and matcher.isMatch(cell.text)) and
                           matcher.isMatch(note.text)
                        {
                            let address = (cast(u64, note.address.row) << 32) | note.address.column
                            matches.add(Viewer.SearchMatch{sheetIndex, address, 0, note.text.count})
                        }

                        if remaining <= 0
                        {
                            deref progress = (sheetIndex << 32) | rowIndex
                            return false
                        }

                        continue
                    }

                    let row = ref sheet.rows[rowIndex]
                    rowIndex += 1
                    if (.showHiddenRanges or (not row.hidden and row.height > 0)) and sheet.acceptsFilteredRow(row.index, row)
                    {
                        for ref cell in row.cells where not cell.covered and cell.text.count
                        {
                            let column = sheet.columns[cell.column]
                            if not .showHiddenRanges and (column.hidden or column.width <= 0)
                            {
                                continue
                            }

                            // One result per matching cell, including cells with repeated text.
                            if matcher.isMatch(cell.text)
                            {
                                let address = (cast(u64, row.index) << 32) | cell.column
                                matches.add(Viewer.SearchMatch{sheetIndex, address, 0, cell.text.count})
                            }
                        }
                    }

                    remaining -= cast(s64, row.cells.count + 1)
                    if remaining <= 0
                    {
                        deref progress = (sheetIndex << 32) | rowIndex
                        return false
                    }
                }
            }

            sheetIndex += 1
            rowIndex   = 0
        }

        return true
    }

    // Tells whether the grid lets a reader reach the cell: its row passes any filter and neither
    // its row nor its column is hidden, unless hidden ranges are shown.
    mtd const addressIsShown(sheet: *const Sheet, address: Address)->bool
    {
        let index = sheet.findRow(address.row)
        if index < sheet.rows.count and sheet.rows[index].index == address.row
        {
            let row = ref sheet.rows[index]
            if not sheet.acceptsFilteredRow(row.index, row) or (not .showHiddenRanges and (row.hidden or row.height <= 0))
            {
                return false
            }
        }

        if address.column >= sheet.columns.count
        {
            return true
        }

        let column = sheet.columns[address.column]
        return .showHiddenRanges or not (column.hidden or column.width <= 0)
    }

    mtd revealCellMatch(match: Viewer.SearchMatch)->bool
    {
        if match.major >= .workbook.sheets.count
        {
            return false
        }

        let address = Address{cast(u32, match.minor >> 32), cast(u32, match.minor & 0xFFFF_FFFF)}
        let sheet   = ref .workbook.sheets[match.major]
        if sheet.hidden and not .showHidden
        {
            return false
        }

        if not .workbook.sheetReady(match.major)
        {
            .showCells(match.major, address, address)
            return true
        }

        if (not sheet.cellAt(address) and not sheet.noteAt(address)) or
           not .addressIsShown(sheet, address)
        {
            return false
        }

        .showSheet(match.major)
        .revealCell(address)
        return .grid and
               .grid.hasSelection and
               .grid.selected.row == address.row and
               .grid.selected.column == address.column
    }

    // Shows the cell at `address` of the sheet in view in the grid, selected and in view.
    internal mtd revealCell(address: Address)
    {
        if .textMode
        {
            .setTextMode(false)
        }

        .grid?.selectAddress(address)
    }

    mtd const cellQualifier(query: string)->struct {sheet: u64, address: string, qualified: bool} fail
    {
        let text      = Latin1.trim(query)
        let delimiter = Utf8.lastIndexOf(text, '!'_rune)
        var result: #returntype = {sheet: .sheet, address: text, qualified: false}
        if delimiter != Swag.U64.Max
        {
            let name = try decodeWorksheetName(text[until delimiter])
            result.sheet = Swag.U64.Max
            for index in .visible where Utf8.compare(.workbook.sheets[index].name, name, .UnicodeNoCase) == 0
            {
                result.sheet = index
                break
            }

            result.qualified = true
            result.address   = text[delimiter + 1 to]
        }

        if result.sheet >= .workbook.sheets.count
        {
            fail Errors.InvalidFormatError{}
        }

        return result
    }

    mtd const parseCellAddress(address: string)->Address fail
    {
        var cleaned: String
        var sawRow = false
        for byte, index in address
        {
            if byte == '$'_u8
            {
                if index != 0 and
                   (sawRow or
                    not cleaned.count or
                    index + 1 >= address.count or
                    not Latin1.isDigit(address[index + 1]))
                {
                    fail Errors.InvalidFormatError{}
                }

                sawRow = index != 0
                continue
            }

            sawRow  = sawRow or Latin1.isDigit(byte)
            cleaned += Latin1.toUpper(byte)
        }

        return try Address.parse(cleaned)
    }

    // Resolves a local or worksheet-qualified A1 address.
    internal mtd const cellDestination(query: string)->struct {sheet: u64, address: Address, qualified: bool} fail
    {
        let target = try .cellQualifier(query)
        return {sheet: target.sheet, address: try .parseCellAddress(target.address), qualified: target.qualified}
    }

    mtd const parseAbsoluteCellAddress(text: string)->Address fail
    {
        if not Utf8.startsWith(text, "$") or Utf8.indexOf(text, '$'_rune, 1_u64) == Swag.U64.Max
        {
            fail Errors.InvalidFormatError{}
        }

        return try .parseCellAddress(text)
    }

    // A named range only selects addresses that retain bounds in the current grid projection.
    mtd const namedEndpointVisible(sheet: *const Sheet, address: Address)->bool
    {
        let column = sheet.columns[address.column]
        let index  = sheet.findRow(address.row)
        let row    = index < sheet.rows.count and sheet.rows[index].index == address.row ? ref sheet.rows[index] : null
        let height = row ? row.height : sheet.defaultRowHeight
        return (.showHiddenRanges or
                (not column.hidden and
                 column.width > 0 and
                 (not row or not row.hidden) and
                 height > 0)) and
               sheet.acceptsFilteredRow(address.row, row)
    }

    // Resolves a saved worksheet-qualified absolute cell or rectangle without evaluating names.
    internal mtd const definedCellDestination(query: string)->struct {sheet: u64, first: Address, last: Address, name: string} fail
    {
        let queryScope = try .cellQualifier(query)
        let name       = definedName(.workbook.definedNames.toSlice(), queryScope.address, queryScope.sheet)
        if not name
        {
            fail Errors.InvalidFormatError{}
        }

        let value     = name.value.toString()
        let reference = Utf8.startsWith(value, "=") ? value[1 to] : value
        let target    = try .cellQualifier(reference)
        if not target.qualified
        {
            fail Errors.InvalidFormatError{}
        }

        let colon = Utf8.indexOf(target.address, ':'_rune)
        let first = try .parseAbsoluteCellAddress(target.address[until Math.min(colon, target.address.count)])
        let last  = colon == Swag.U64.Max ? first : try .parseAbsoluteCellAddress(target.address[colon + 1 to])
        let sheet = ref .workbook.sheets[target.sheet]
        if sheet.chartSheet or
           last.row < first.row or
           last.column < first.column or
           (.workbook.sheetReady(target.sheet) and not .namedRangeVisible(sheet, first, last))
        {
            fail Errors.InvalidFormatError{}
        }

        return {sheet: target.sheet, first: first, last: last, name: name.name.toString()}
    }

    mtd const namedRangeVisible(sheet: *const Sheet, first, last: Address)->bool
    {
        return last.row < sheet.rowCount and
               last.column < sheet.columns.count and
               .namedEndpointVisible(sheet, first) and
               .namedEndpointVisible(sheet, last)
    }

    internal mtd setPivotGroup(sheetIndex, pivotIndex: u64, group: u32)
    {
        let address = .workbook.sheets[sheetIndex].pivots[pivotIndex].filterHeader
        .showSheet(sheetIndex)
        .revealCell(address)
        .grid?.applyPivotGroup(pivotIndex, group)
    }

    internal mtd setPivotColumn(sheetIndex, pivotIndex: u64, column: u32)
    {
        let address = .workbook.sheets[sheetIndex].pivots[pivotIndex].columns.header
        .showSheet(sheetIndex)
        .revealCell(address)
        .grid?.applyPivotColumn(pivotIndex, column)
    }

    internal mtd requestPivotStatus(sheetIndex, pivotIndex: u64, status: u32)
    {
        let pivot = ref .workbook.sheets[sheetIndex].pivots[pivotIndex]
        if pivot.cache.page
        {
            var choices: Array!{u32}
            if status != Swag.U32.Max
            {
                choices.add(status)
            }

            .requestPivotPage(sheetIndex, pivotIndex, choices.toSlice(), status != Swag.U32.Max)
            return
        }

        if .pivotLoad.started or status == pivot.status
        {
            return
        }

        if status == Swag.U32.Max or not pivot.totals.present.isEmpty()
        {
            .showSheet(sheetIndex)
            .applyPivotStatus(sheetIndex, pivotIndex, status)
            return
        }

        let plan = ref pivot.cache
        if plan.records.isEmpty() or status >= plan.choices.count
        {
            return
        }

        .pivotLoadStatus = status
        .pivotLoadIsPage = false
        .beginPivotCache(sheetIndex, pivotIndex)
    }

    internal mtd requestPivotPage(sheetIndex, pivotIndex: u64, choices: [..] const u32, edited: bool)
        where ends .pivotLoadChoices
    {
        if .pivotLoad.started
        {
            return
        }

        let pivot = ref .workbook.sheets[sheetIndex].pivots[pivotIndex]
        if not pivot.cache.page or (not edited and not pivot.pageEdited)
        {
            return
        }

        if not edited or choices.count == 0 or not pivot.totals.present.isEmpty()
        {
            .showSheet(sheetIndex)
            .applyPivotPage(sheetIndex, pivotIndex, choices, edited)
            return
        }

        .pivotLoadIsPage = true
        .pivotLoadChoices.clear()
        .pivotLoadChoices.add(choices)
        .beginPivotCache(sheetIndex, pivotIndex)
    }

    mtd beginPivotCache(sheetIndex, pivotIndex: u64)
    {
        .pivotLoadSheet = sheetIndex
        .pivotLoadIndex = pivotIndex
        .showSheet(sheetIndex)
        .services.showDetails(me, texts().ui_ReadingPivotCache)
        .pivotLoad.start(func|view = me|()->PivotCacheTotals fail
        {
            let inputs = ref view.workbook.sheets[view.pivotLoadSheet].pivots[view.pivotLoadIndex].cache
            return try loadPivotCacheTotals(view.load.fileName, inputs)
        },
                         me)
    }

    mtd finishPivotFilter()
    {
        var totals: PivotCacheTotals
        let failure = .pivotLoad.finish(ref totals)
        if failure.count
        {
            .refreshNavigation()
            if .sheet == .pivotLoadSheet
            {
                MessageDlg.ok(unwrap .surface, texts().ui_PivotCacheFailed)
            }

            return
        }

        .workbook.sheets[.pivotLoadSheet].pivots[.pivotLoadIndex].totals = #move totals
        if .pivotLoadIsPage
        {
            .applyPivotPage(.pivotLoadSheet, .pivotLoadIndex, .pivotLoadChoices.toSlice(), true)
            .pivotLoadChoices.clear()
        }
        else
        {
            .applyPivotStatus(.pivotLoadSheet, .pivotLoadIndex, .pivotLoadStatus)
        }
    }

    mtd applyPivotPage(sheetIndex, pivotIndex: u64, choices: [..] const u32, edited: bool)
    {
        let sheet   = ref .workbook.sheets[sheetIndex]
        let address = sheet.pivots[pivotIndex].cache.pageCell
        if sheet.setPivotPageChoices(pivotIndex, choices, edited, ref .workbook.formats)
        {
            .refreshPivotSelection(sheetIndex, address)
        }
        else
        {
            .refreshNavigation()
            if .sheet == sheetIndex
            {
                MessageDlg.ok(unwrap .surface, texts().ui_PivotNeedsSpace)
            }
        }
    }

    mtd applyPivotStatus(sheetIndex, pivotIndex: u64, status: u32)
    {
        let sheet   = ref .workbook.sheets[sheetIndex]
        let address = sheet.pivots[pivotIndex].filterHeader
        if sheet.setPivotStatus(pivotIndex, status, ref .workbook.formats)
        {
            .refreshPivotSelection(sheetIndex, address)
        }
    }

    mtd refreshPivotSelection(sheetIndex: u64, address: Address)
    {
        if .sheet == sheetIndex
        {
            .revealCell(address)
            .grid?.refreshPivotProjection(address)
        }
        else
        {
            .services.searchChanged(me)
        }
    }

    mtd describeLens(entries: *Viewer.LensEntries)
    {
        .addWorkbookCommands(entries)
        if entries.prefix == .Line
        {
            let query  = entries.query.toString()
            let option = Format.toString("address: %", query)
            let target = catch .cellDestination(query)
            {
                let named = catch .definedCellDestination(query)
                {
                    return
                }
                let first = named.first
                let last  = named.last
                let index = named.sheet
                var label = first.label()
                let range = first.row != last.row or first.column != last.column
                if range
                {
                    label += Format.toString(":%", last.label())
                }

                let title = Format.toString(texts().ui_GoToDefinedName, named.name, .workbook.sheets[index].name, label)
                if let entry = entries.addInvocation(WorkbookCommands.Cell, [option.toString()], title, .GoTo, answered: true)
                {
                    entry.lead = label
                }

                return
            }

            let address = target.address
            let index   = target.sheet
            let label   = address.label()
            let title   = target.qualified ? Format.toString(texts().ui_GoToSheetCell, label, .workbook.sheets[index].name) :
                          Format.toString(texts().ui_GoToCell, label)
            let entry = entries.addInvocation(WorkbookCommands.Cell, [option.toString()], title, .GoTo, answered: true)
            if entry
            {
                entry.lead = label
            }

            return
        }

        .steps.addPageJump(entries)
        .steps.addPageTurn(entries, -1, texts().ui_Previous, {.Control, .PageUp})
        .steps.addPageTurn(entries, 1, texts().ui_Next, {.Control, .PageDown})
        if .workbook.hiddenSheets
        {
            entries.add(texts().ui_ShowHidden, .File, func|view = me|() { view.setShowHidden(not view.showHidden) }, checked: .showHidden, bindId: "scope.xlsx.showHidden")
        }

        let chartSheet = .sheet < .workbook.sheets.count and .workbook.sheets[.sheet].chartSheet
        entries.add(texts().ui_Grid, .File, func|view = me|() { view.setTextMode(false) }, disabled: chartSheet, checked: not chartSheet and not .textMode, bindId: "scope.xlsx.grid")
        let canReadAsText = .sheet < .workbook.sheets.count and .workbook.sheets[.sheet].canReadAsText()
        entries.add(texts().ui_ReadText, .Wrap, func|view = me|() { view.setTextMode(true) }, disabled: not canReadAsText, checked: .textMode, bindId: "scope.xlsx.readText")
        if .grid and not chartSheet and not .textMode
        {
            Viewer.describeZoomPresets(entries, WorkbookCommands.Zoom, .workbook.sheets[.sheet].zoom, me, func(view, percent) { view.grid?.setZoom(percent) })
        }

        if .grid
        {
            if .grid.hasSelection and .workbook.sheets[.sheet].noteAt(.grid.selected)
            {
                entries.add(texts().ui_ReadNote, .File, func|view = me|() { view.grid?.showSelectedNote() }, bindId: "scope.xlsx.readNote")
            }

            if .grid.selectedFormulaCell()
            {
                entries.add(texts().ui_InspectFormula, .File, func|view = me|() { view.grid?.showSelectedFormula() }, bindId: "scope.xlsx.inspectFormula")
            }

            if .grid.hasSelection and .workbook.sheets[.sheet].hyperlinkAt(.grid.selected)
            {
                entries.add(texts().ui_FollowLink,
                            .GoTo,
                            func|view = me|() { discard (view.grid?.openSelectedLink() orelse false) },
                            defaultKey: {modifiers: .Control, key: .Return},
                            bindId: "scope.xlsx.followLink")
            }

            let copyTitle = .grid.hasRectangle() ? texts().ui_CopyRange : texts().ui_CopyCell
            entries.add(copyTitle, .Copy, func|view = me|() { view.grid?.copy() }, disabled: not .grid.hasSelection, defaultKey: {modifiers: .Control, key: .C}, bindId: "scope.xlsx.copyCell")
        }

        for index in .visible
        {
            let sheet = ref .workbook.sheets[index]
            for ref pivot, pivotIndex in sheet.pivots
            {
                let address = pivot.range.first
                let entry   = addPivotInvocation(entries,
                                                 WorkbookCommands.Pivot,
                                                 index,
                                                 pivotIndex,
                                                 "",
                                                 Format.toString(texts().ui_GoToPivot, pivot.name),
                                                 icon: .GoTo)
                if entry
                {
                    entry.lead = address.label()
                }

                for _, groupIndex in pivot.groups where pivot.groups.count > 1
                {
                    let group = cast(u32, groupIndex)
                    let label = pivot.groupLabel(sheet, group)
                    if label.count
                    {
                        let title = Format.toString(texts().ui_FocusPivotGroup, pivot.rows[0], label)
                        discard addPivotInvocation(entries, WorkbookCommands.PivotGroup, index, pivotIndex, Format.toString("%", group), title, checked: pivot.selected == group)
                    }
                }

                if pivot.selected != Swag.U32.Max
                {
                    discard addPivotInvocation(entries, WorkbookCommands.PivotGroup, index, pivotIndex, "all", Format.toString(texts().ui_ResetPivotGroups, pivot.name))
                }

                let axis = ref pivot.columns
                if not axis.field.isEmpty() and not pivot.groups.isEmpty()
                {
                    for column in axis.first until axis.last + 1
                    {
                        if let cell = sheet.cellAt({pivot.filterHeader.row, column})
                        {
                            let label = cell.text.count ? cell.text : texts().ui_FilterBlank
                            let title = Format.toString(texts().ui_FocusPivotGroup, axis.field, label)
                            discard addPivotInvocation(entries, WorkbookCommands.PivotColumn, index, pivotIndex, Format.toString("%", column), title, checked: axis.selected == column)
                        }
                    }

                    if axis.selected != Swag.U32.Max
                    {
                        discard addPivotInvocation(entries, WorkbookCommands.PivotColumn, index, pivotIndex, "all", Format.toString(texts().ui_ResetPivotColumns, axis.field))
                    }
                }

                if pivot.cache.page
                {
                    let title = Format.toString("% · %", texts().ui_ChoosePivotValues, pivot.cache.fieldName)
                    discard addPivotInvocation(entries, WorkbookCommands.PivotValues, index, pivotIndex, "", title, disabled: .pivotLoad.started)
                }

                for ref choice, statusIndex in pivot.cache.choices
                {
                    let status  = cast(u32, statusIndex)
                    let label   = choice.label.isEmpty() ? texts().ui_FilterBlank : choice.label.toString()
                    let title   = Format.toString(texts().ui_FocusPivotGroup, pivot.cache.fieldName, label)
                    let checked = pivot.cache.page ? pivot.pageEdited and
                                                     pivot.pageChoices.count == 1 and
                                                     pivot.pageChoices[0] == status :
                                  pivot.status == status
                    discard addPivotInvocation(entries,
                                               WorkbookCommands.PivotStatus,
                                               index,
                                               pivotIndex,
                                               Format.toString("%", status),
                                               title,
                                               checked: checked,
                                               disabled: .pivotLoad.started)
                }

                if pivot.status != Swag.U32.Max or pivot.pageEdited
                {
                    if pivot.cache.page
                    {
                        var options = pivotArguments(pivotIndex, sheet: index + 1)
                        options.add("restore: true")
                        let arguments = CommandLine.argumentViews(options.toSlice())
                        entries.addInvocation(WorkbookCommands.PivotPage, arguments.toSlice(), texts().ui_RestorePivotPage, .Filter, disabled: .pivotLoad.started)
                    }
                    else
                    {
                        let title = Format.toString(texts().ui_ResetPivotStatus, pivot.cache.fieldName)
                        discard addPivotInvocation(entries, WorkbookCommands.PivotStatus, index, pivotIndex, "all", title, disabled: .pivotLoad.started)
                    }
                }
            }
        }

        if .sheet < .workbook.sheets.count and .workbook.sheets[.sheet].hiddenRanges
        {
            entries.add(texts().ui_HiddenRanges, .File, func|view = me|() { view.setHiddenRanges(not view.showHiddenRanges) }, checked: .showHiddenRanges, bindId: "scope.xlsx.hiddenRanges")
        }
    }

    func create(host: Viewer.Host)->*Panel
    {
        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.xlsx")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .services        = host.services()
        }

        let controls = host.createCommandGroup(Viewer.pageArrowsWidth(result.themeMetrics()))
        result.steps.bindCommands(result, "scope.xlsx.previous", "scope.xlsx.next", "scope.xlsx.goToPage")
        result.steps.createArrows(controls, .Sheet, func|view = result|(dir) { view.turn(dir) }, func|view = result|(index) { view.showSheet(view.visible[index]) })
        result.sheetStrip = SheetStrip.create(host.createInfoGroup(SheetStrip.MaxWidth), result)
        result.sheetStrip.hide()

        result.status = Viewer.createLoadingLabel(result, texts().ui_Preparing)
        result.status.setLocalizedText(func()->string => texts().ui_Preparing)

        result.hookOnChildEvent = func|result|(_, evt)
        {
            if evt is KeyEvent as key
            {
                return result.handleKey(key)
            }

            return false
        }

        result.refreshNavigation()
        result.applyLayout()
        return result
    }
}

func createViewer(host: Viewer.Host)
{
    createWorkbookViewer(host, func(fileName: string, publish: maybe PublishFirstRows)->Workbook fail => try Workbook.load(fileName, prioritizeActive: true, publish: publish))
}

impl Panel
{
    // Describes the loaded workbook and its active sheet in the information sheet.
    internal mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        var data: MediaInfoData
        .workbook.properties.describe(ref data)
        if .sheet < .workbook.sheets.count
        {
            for ref pivot in .workbook.sheets[.sheet].pivots
            {
                data.addText(texts().ui_PivotTable, Format.toString("% · %–%", pivot.name, pivot.range.first.label(), pivot.range.last.label()))
                .describeTableStyle(ref data, texts().ui_PivotStyle, ref pivot.appearance.style)

                for field in pivot.rows
                {
                    data.addText(texts().ui_PivotRow, field.toString())
                }

                for field in pivot.values
                {
                    data.addText(texts().ui_PivotValue, field.toString())
                }
            }
        }

        if .sheet < .workbook.sheets.count
        {
            for ref table in .workbook.sheets[.sheet].structuredTables
            {
                .describeTableStyle(ref data, texts().ui_TableStyle, ref table.style)
            }
        }

        data.describe(sheet)
    }

    mtd const describeTableStyle(data: *MediaInfoData, label: string, style: *const TableStyleDefinition)
        where ends data.rows
    {
        if style.name.isEmpty()
        {
            return
        }

        let caption = style.elements.isEmpty() ? Format.toString(texts().ui_PivotStyleOmitted, style.name) :
                      style.limited ? Format.toString(texts().ui_PivotStyleLimited, style.name) : style.name
        data.addText(label, caption.toString())
    }
}

func createWorkbookViewer(host: Viewer.Host, loader: WorkbookLoader)
{
    let view = Panel.create(host)
    host.attachView(view)
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })
    view.outline = DocumentOutline.create(host)
    view.outline.sigSelected += func|view|(_, index) { view.sendCommand!{SheetOptions}(WorkbookCommands.Sheet, {sheet: index + 1}) }
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setSearch({
        collectMatches: func|view|(query, options, progress, matches) => view.collectCellMatches(query, options, progress, matches),
        revealMatch: func|view|(match, _) => view.revealCellMatch(match)})
    view.load.fileName = host.fileName()
    view.hookOnEvent   = func|view|(_, event)->bool
    {
        if event is FirstRowsReadyEvent as ready
        {
            view.showFirstRows(ref ready.workbook)
            return true
        }

        return false
    }

    let app = view.app()
    view.load.start(func|view, loader, app|()->Workbook fail
    {
        let publish = func|view, app|(book: *Workbook)
        {
            if not Swag.isCancelled()
            {
                let event = Event.create!{FirstRowsReadyEvent}()
                event.target   = ref view.wnd
                event.workbook = #move deref book
                app.postEvent(event)
            }
        }

        return try loader(view.load.fileName, publish)
    },
                    view)

    var lifecycle = Viewer.loadLifecycle(view)
    lifecycle.needsLoadingOverlay = func|view|()->bool => view.load.isPending() and not view.firstRowsShown
    host.setLifecycle(lifecycle)
}
