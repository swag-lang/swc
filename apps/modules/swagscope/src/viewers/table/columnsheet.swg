#global internal
#global namespace Viewers.Table

using Core, Gui, Pixel

// Named values the column commands read. Columns, places and filters count from one.
struct ColumnOptions
{
    column:     u32
    position:   String     // A place among the columns, or the address of a cell.
    count:      u32
    index:      u64
    width:      f32
    visible:    bool = true
    descending: bool
    filter:     String
    path:       String
}

private impl ColumnOptions
{
    // Returns the column in the file, or one no table has when none was given.
    mtd const columnIndex()->u32 => .column ? .column - 1 : Swag.U32.Max
}

private const ColumnHelp = "Use column: with the one-based number of the column in the file."

// Widths a command can give a column, in logical units.
private const NarrowestColumn = 32.0
private const WidestColumn    = 2_000.0

impl Panel
{
    // Returns the presented columns from the file, after the row numbers when they are shown.
    private mtd presentedSlots()->Array!{u32}
    {
        var result: #returntype
        if .rowNumbers
        {
            result.add(RowNumberSlot)
        }

        result.add(.layout.shown().toSlice())
        return result
    }

    // Returns the heading that stands for a column of the file, or `Swag.U32.Max` when it is hidden.
    mtd const slotOf(column: u32)->u32
    {
        for shown, slot in .slots where shown == column and column != RowNumberSlot
        {
            return cast(u32, slot)
        }

        return Swag.U32.Max
    }

    // Puts the headings in the presented order. Headings that only gain neighbours at the end stay
    // as they are, which is what happens while a file is still being indexed.
    mtd presentColumns()
    {
        let wanted = .presentedSlots()
        let header = .list.header
        let scroll = .list.scrollWnd.scrollPosition()

        .placingColumns = true
        defer .placingColumns = false

        var kept = .slots.count == header.items.count and .slots.count <= wanted.count
        for column, slot in .slots where kept and column != wanted[slot]
        {
            kept = false
        }

        if not kept
        {
            header.clearColumns()
        }

        .slots = wanted
        for column, slot in .slots
        {
            if column == RowNumberSlot
            {
                .presentRowNumbers(cast(u32, slot))
            }
            else
            {
                .presentColumn(column, cast(u32, slot))
            }
        }

        header.setFrozenColumns(.layout.frozen + (.rowNumbers ? 1_u32 : 0_u32))
        .markSort()
        header.fitHeight()
        header.invalidate()
        .list.computeLayout()
        .describeStrip()
        .list.scrollWnd.setScrollPos(scroll.x, scroll.y)
        .list.invalidate()
    }

    private mtd presentColumn(column, slot: u32)
    {
        let header = .list.header
        let layout = .document.columnLayout(column)
        let title  = .document.columns[column].toString()
        let range  = cellPreviewRange(title)
        let name   = title[range.start until range.end]
        let align  = .numeric[column] ? StringHorzAlignment.Right : StringHorzAlignment.Left
        let item   = slot < header.items.count ? header.itemForColumn(slot) :
                     header.addColumn(name, .widthOf(column, layout.longest), {}, align)
        item.name.set(name)
        item.horzAlign = align
        item.detail    = kindName(layout.kind)
    }

    private mtd presentRowNumbers(slot: u32)
    {
        let header = .list.header
        let digits = Format.toString("%", .document.rowCount()).length
        let width  = Math.max(cast(f32, digits) * CellWidth + 24, 48)
        let item   = slot < header.items.count ? header.itemForColumn(slot) : header.addColumn("#", width, {}, .Right)
        item.isResizable = false
        item.isClickable = false
    }

    private mtd widthOf(column: u32, longest: u64)->f32
    {
        let chosen = .layout.widths[column]
        return chosen > 0 ? chosen : Math.clamp(cast(f32, longest) * CellWidth + 32, ColumnMinWidth, ColumnMaxWidth)
    }

    // Keeps the widths the reader drags, which outlive hiding and moving their columns.
    mtd keepColumnWidths()
    {
        if .placingColumns or .slots.count != .list.header.items.count
        {
            return
        }

        for column, slot in .slots where column != RowNumberSlot
        {
            let width = .list.header.itemWidthForColumn(cast(u32, slot))
            if width != .widthOf(column, .document.columnLayout(column).longest)
            {
                .layout.widths[column] = width
            }
        }
    }

    // Gives `column` a width, or the one that fits its content for zero.
    mtd setColumnWidth(column: u32, width: f32)
    {
        if column >= .layout.widths.count or width < 0 or not Math.isFinite(width)
        {
            return
        }

        .layout.widths[column] = width > 0 ? Math.clamp(width, NarrowestColumn, WidestColumn) : 0
        let slot = .slotOf(column)
        if slot != Swag.U32.Max
        {
            .placingColumns = true
            defer .placingColumns = false
            .list.header.setItemWidthForColumn(slot, .widthOf(column, .document.columnLayout(column).longest))
        }

        .fitWidth()
    }

    mtd setColumnShown(column: u32, shown: bool)
    {
        if .layout.setShown(column, shown)
        {
            .presentationChanged()
        }
    }

    mtd showAllColumns()
    {
        if .layout.showAll()
        {
            .presentationChanged()
        }
    }

    // Moves `column` to `place` among the columns shown.
    mtd moveColumn(column, place: u32)
        where ends .layout.order
    {
        if .layout.move(column, place)
        {
            .presentationChanged()
        }
    }

    mtd freezeColumns(count: u32)
    {
        if .layout.setFrozen(count)
        {
            .presentationChanged()
        }
    }

    // Shows every column of the file, in its order, at its fitted width.
    mtd resetColumns()
    {
        .layout.reset()
        .list.header.clearColumns()
        .slots.clear()
        .presentationChanged()
    }

    mtd toggleRowNumbers()
    {
        .rowNumbers = not .rowNumbers
        .presentationChanged()
    }

    // The columns shown decide what a search covers and which column the foot adds up.
    private mtd presentationChanged()
    {
        .presentColumns()
        .refreshDetails()
        .services.searchChanged(me)
    }

    private mtd openSheet(at: Math.Point, build: OptionSheet.Builder)
    {
        let sheet = OptionSheet.View.create(me, build, owner: me)
        sheet.doModal(at, autoDestroy: true)
    }

    // Opens the settings of one column under its heading, or of the cell the reader pointed at.
    mtd openColumnSheet(slot: u32, at: Math.Point, row = Swag.U64.Max)
        where ends any SurfaceWnd
        where ends any Wnd
        where ends me
    {
        if slot < .slots.count and .slots[slot] != RowNumberSlot
        {
            .openSheet(at, func|view = me, column = .slots[slot], row|(page) { view.describeColumn(page, column, row) })
        }
    }

    // Lists the columns with a switch each, and what gives them back.
    mtd describeColumns(page: *OptionSheet.Page)
    {
        let strings = texts()
        page.addHeading(strings.ui_ColumnsTitle)
        page.addAction(strings.ui_ShowAllColumns, func|view = me|() { view.sendCommandEvent("scope.table.showAllColumns") }, disabled: .layout.hiddenCount() == 0)
        page.addAction(strings.ui_ResetColumns, func|view = me|() { view.sendCommandEvent("scope.table.resetColumns") })
        page.addToggle(strings.ui_RowNumbers, .rowNumbers, func|view = me|(_) { view.sendCommandEvent("scope.table.rowNumbers") })
        page.addHeading(countText(.document.columns.count, strings.ui_OneColumn, strings.ui_Columns))
        for column in .layout.order
        {
            page.addToggle(cellLabel(.document.columns[column]), not .layout.hidden[column], func|view = me, column|(shown)
            {
                view.sendCommand!{ColumnOptions}("scope.table.showColumn", {column: column + 1, visible: shown})
            })
        }
    }

    // Returns the text of one cell of the file, which borrows the page it stands on.
    private mtd const sourceCell(row: u64, column: u32)->string
    {
        return row < .document.rowCount() ? .document.cell(.document.row(row), column) : ""
    }

    // Describes what a reader can do with one column. A pointed cell of `row` offers its own value
    // as a filter first.
    mtd describeColumn(page: *OptionSheet.Page, column: u32, row: u64)
    {
        // Runs a command on this column, with one more argument when it takes one.
        func run(view: *Panel, id: WndId, column: u32, argument: string = "")
        {
            let option = Format.toString("column: %", column + 1)
            let both   = [option.toString(), argument]
            view.sendCommandEvent(id, both[until (argument.count ? 2 : 1)])
        }

        let strings = texts()
        let app     = appStrings()
        let view    = me
        if row < .document.rowCount()
        {
            let value = .sourceCell(row, column)
            let label = value.count ? cellLabel(value) : String.from(strings.ui_FrequencyEmpty)
            page.addAction(Format.toString(strings.ui_FilterTo, label),
                           func|view, column, row|()
                           {
                               run(view, "scope.table.filterColumn", column, Format.toString("filter: =%", view.sourceCell(row, column)))
                           },
                           closesSheet: true)
            page.addAction(Format.toString(strings.ui_FilterOut, label),
                           func|view, column, row|()
                           {
                               run(view, "scope.table.filterColumn", column, Format.toString("filter: !=%", view.sourceCell(row, column)))
                           },
                           closesSheet: true)
        }

        page.addHeading(cellLabel(.document.columns[column]))
        let theme = .theme()
        let size  = themeRowIconSize(.themeMetrics())
        page.addAction(strings.ui_FilterColumn, func|view, column|() { run(view, "scope.table.filterColumn", column) }, closesSheet: true, icon: theme.icon(.Filter, size))
        page.addLink(strings.ui_ColumnFrequencies, "", func|view, column|(report) { view.describeFrequencies(report, column) }, icon: theme.icon(.Histogram, size))

        let first = .sortColumn == column
        page.addChoice(app.cmd_SortAscending, first and not .descending, func|view, column|() { run(view, "scope.table.sortColumn", column, "descending: false") })
        page.addChoice(app.cmd_SortDescending, first and .descending, func|view, column|() { run(view, "scope.table.sortColumn", column, "descending: true") })
        if .sortColumn < .document.columns.count and not first
        {
            var known, down: bool
            for sort in .thenBy where sort.column == column
            {
                known = true
                down  = sort.descending
            }

            page.addChoice(strings.ui_ThenAscending, known and not down, func|view, column|() { run(view, "scope.table.thenByColumn", column, "descending: false") })
            page.addChoice(strings.ui_ThenDescending, known and down, func|view, column|() { run(view, "scope.table.thenByColumn", column, "descending: true") })
        }

        let place = .layout.placeOf(column)
        let shown = cast(u32, .document.columns.count - .layout.hiddenCount())
        page.addHeading(strings.ui_ColumnPlace)
        page.addAction(strings.ui_MoveLeft,
                       func|view, column, place|() { run(view, "scope.table.moveColumn", column, Format.toString("position: %", place)) },
                       disabled: not place or place >= shown,
                       closesSheet: true)
        page.addAction(strings.ui_MoveRight,
                       func|view, column, place|() { run(view, "scope.table.moveColumn", column, Format.toString("position: %", place + 2)) },
                       disabled: place >= shown - 1,
                       closesSheet: true)

        let frozen = place < .layout.frozen
        page.addToggle(strings.ui_FreezeColumns,
                       frozen,
                       func|view, place, frozen|(_)
                       {
                           view.sendCommand!{ColumnOptions}("scope.table.freezeColumns", {count: frozen ? 0_u32 : place + 1})
                       },
                       disabled: place >= shown)
        page.addAction(strings.ui_FitColumn, func|view, column|() { run(view, "scope.table.columnWidth", column, "width: 0") }, closesSheet: true)
        page.addAction(strings.ui_HideColumn, func|view, column|() { run(view, "scope.table.showColumn", column, "visible: false") }, disabled: shown == 1, closesSheet: true)
    }

    // Asks for the condition of a filter on `column`.
    mtd createFilterDialog(column: u32)->*EditDlg
        where ends any Surface
    {
        let strings = texts()
        let name    = cellLabel(.document.columns[column])
        let title   = Format.toString(strings.ui_FilterTitle, name)
        let kind    = .kindOf(column)
        let help    = kind == .Text ? strings.ui_FilterHelp : strings.ui_FilterHelpTyped
        let error   = kind == .Date ? strings.err_FilterDate : (kind == .Text ? strings.err_FilterText : strings.err_FilterQuantity)
        let dialog  = EditDlg.createSingleLine(unwrap .surface, {title: title, message: help})
        dialog.edit!.setValidator(func|dialog, column, kind, help, error|(edit: *EditBox)->EditBoxCheckResult
        {
            let typed = edit.text()
            let valid = not typed.count or parseColumnFilter(column, typed, kind).valid
            dialog.setMessage(valid ? help : error)
            return valid ? .Valid : .InvalidVisible
        })

        dialog.validateResult = func|view = me, dialog, column|(_, result)->bool
        {
            return result != Dialog.BtnOk or view.addFilter(column, dialog.text())
        }

        return dialog
    }

    // Registers one command that reads its values from [[ColumnOptions]].
    private mtd addOptionCommand(entries: *Viewer.LensEntries, id: WndId, title: string, icon: ThemeIcons, help: string, run: func(*Panel, *const ColumnOptions))
    {
        entries.addArgumentCommand(id,
                                   title,
                                   icon,
                                   func|view = me, run|(args)
                                   {
                                       var options: ColumnOptions
                                       discard catch Commands.parse(ref options, args)
                                       {
                                           return
                                       }
                                       run(view, ref options)
                                   },
                                   list: false,
                                   argumentHelp: help,
                                   argumentType: ColumnOptions)
    }

    // Registers the commands that shape the view and offers the ones on one column to a query, since
    // a table has as many of each as it has columns.
    mtd describeViewCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        let strings = texts()
        let view    = me
        .addOptionCommand(entries, "scope.table.goToSourceRow", strings.cmd_GoToSourceRow, .GoTo, "Use position: with a one-based row of the file, or with row:column.", func(view, options) { view.goToAddress(options.position, source: true) })
        .addOptionCommand(entries,
                          "scope.table.goToColumn",
                          strings.cmd_GoToColumn,
                          .GoTo,
                          ColumnHelp,
                          func(view, options) { view.revealColumn(options.columnIndex()) })
        entries.addArgumentCommand(MoveCellCommand,
                                   strings.cmd_MoveCell,
                                   .GoTo,
                                   func|view|(args)
                                   {
                                       var options: CellMove
                                       let parsed = catch Commands.parse(ref options, args)
                                       {
                                           return
                                       }
                                       if parsed.isSet(ref options.direction)
                                       {
                                           view.moveCell(options.direction)
                                       }
                                   },
                                   disabled: not .document.rowCount(),
                                   list: false,
                                   argumentHelp: "Use direction: Left, Right, Up or Down.",
                                   argumentType: CellMove)

        .addOptionCommand(entries, "scope.table.thenByColumn", strings.cmd_ThenBy, .Sort, "Use column: with a one-based column number. Use descending: true for the reverse order.", func(view, options)
        {
            if options.column and options.column <= view.document.columns.count
            {
                view.addSort(options.columnIndex(), options.descending)
            }
        })
        .addOptionCommand(entries,
                          "scope.table.removeSort",
                          strings.ui_RemoveSort,
                          .Remove,
                          ColumnHelp,
                          func(view, options) { view.removeSort(options.columnIndex()) })
        .addOptionCommand(entries, "scope.table.filterColumn", strings.ui_FilterColumn, .Filter, "Use column: with a one-based column number. Use filter: with text to find, !text, =value, !=value, <value, <=value, >value, >=value or /expression/. Without filter, the command asks for it.", func(view, options) { view.filterColumn(options.columnIndex(), options.filter) })
        .addOptionCommand(entries, "scope.table.removeFilter", strings.cmd_RemoveFilter, .Remove, "Use index: with the one-based number of a filter in force.", func(view, options)
        {
            if options.index
            {
                view.removeFilter(options.index - 1)
            }
        })
        .addOptionCommand(entries,
                          "scope.table.columnOptions",
                          strings.cmd_ColumnOptions,
                          .Options,
                          ColumnHelp,
                          func(view, options) { view.openColumnOptions(options.columnIndex()) })
        .addOptionCommand(entries, "scope.table.showColumn", strings.cmd_ShowColumn, .Eye, "Use column: with a one-based column number. Use visible: false to hide it.", func(view, options) { view.setColumnShown(options.columnIndex(), options.visible) })
        .addOptionCommand(entries, "scope.table.moveColumn", strings.cmd_MoveColumn, .Columns, "Use column: with a one-based column number. Use position: with its one-based place among the columns shown.", func(view, options)
        {
            let place = catch StrConv.toU32(options.position)
            {
                return
            }
            if place
            {
                view.moveColumn(options.columnIndex(), place - 1)
            }
        })
        .addOptionCommand(entries, "scope.table.freezeColumns", strings.ui_FreezeColumns, .Lock, "Use count: with the number of leading columns to keep in place, or zero for none.", func(view, options) { view.freezeColumns(options.count) })
        .addOptionCommand(entries, "scope.table.columnWidth", strings.cmd_ColumnWidth, .FitWidth, "Use column: with a one-based column number. Use width: in pixels, or zero to fit the content.", func(view, options) { view.setColumnWidth(options.columnIndex(), options.width) })
        .addOptionCommand(entries, "scope.table.exportRows", strings.ui_ExportRows, .Export, "Use path: with a .csv, .tsv or .jsonl file. Without it, the command asks where to write.", func(view, options) { view.promptExport(options.path) })
        if entries.prefix == .Line
        {
            return
        }

        let empty = .document.columns.isEmpty()
        entries.add(strings.ui_ColumnsCommand, .Columns, func|view|() { view.openSheet(view.sheetPoint(), func|view|(page) { view.describeColumns(page) }) }, disabled: empty, bindId: "scope.table.columns")
        entries.add(strings.ui_RowNumbers, .LineNumbers, func|view|() { view.toggleRowNumbers() }, checked: .rowNumbers, disabled: empty, bindId: "scope.table.rowNumbers")
        entries.add(strings.ui_ShowAllColumns, .Eye, func|view|() { view.showAllColumns() }, disabled: .layout.hiddenCount() == 0, bindId: "scope.table.showAllColumns")
        entries.add(strings.ui_ResetColumns, .Undo, func|view|() { view.resetColumns() }, disabled: empty, bindId: "scope.table.resetColumns")
        entries.add(strings.ui_ClearFilters, .RemoveAll, func|view|() { view.clearFilters() }, disabled: .filters.isEmpty(), bindId: "scope.table.clearFilters")
        entries.add(strings.ui_ClearSort, .Sort, func|view|() { view.clearSort() }, disabled: .sortColumn == Swag.U32.Max, bindId: "scope.table.clearSort")
        entries.addInvocation("scope.table.exportRows", [], strings.ui_ExportRows, .Export, disabled: not .canExport())
        if .exportLoad.isPending() or entries.requestedId.count
        {
            entries.add(strings.ui_StopExport, .Stop, func|view|() { view.exportLoad.task.cancel() }, disabled: not .exportLoad.isPending(), bindId: "scope.table.stopExport")
        }

        if entries.requestedId.count or (not entries.query.count and entries.prefix != .Action)
        {
            return
        }

        for name, column in .document.columns
        {
            let label  = cellLabel(name.toString())
            let option = Format.toString("column: %", column + 1)
            let hidden = .layout.hidden[column]
            entries.addInvocation("scope.table.filterColumn", [option.toString()], Format.toString(strings.ui_FilterNamed, label), .Filter)
            entries.addInvocation("scope.table.columnOptions", [option.toString()], Format.toString(strings.ui_NamedOptions, label), .Options)
            entries.addInvocation("scope.table.showColumn",
                                  [option.toString(), hidden ? "visible: true" : "visible: false"],
                                  Format.toString(hidden ? strings.ui_ShowNamed : strings.ui_HideNamed, label),
                                  .Eye)
        }
    }

    // Applies a filter given in full, and asks for one otherwise.
    private mtd filterColumn(column: u32, text: string)
    {
        if text.count
        {
            discard .addFilter(column, text)
        }
        else if column < .document.columns.count and .surface
        {
            discard .createFilterDialog(column).doModal()
        }
    }

    private mtd openColumnOptions(column: u32)
    {
        if column >= .document.columns.count
        {
            return
        }

        let slot = .slotOf(column)
        var at   = .sheetPoint()
        if slot != Swag.U32.Max
        {
            let header = .list.header
            let left   = header.itemViewPositionForColumn(slot) + header.itemWidthForColumn(slot) * 0.5
            at.x = header.surfaceRect().x + Math.clamp(left, 0, header.clientRect().width)
        }

        .openSheet(at, func|view = me, column|(page) { view.describeColumn(page, column, Swag.U64.Max) })
    }

    // Where a sheet about the whole table opens: under the headings, in their middle.
    private mtd sheetPoint()->Math.Point
    {
        let rect = .list.header.surfaceRect()
        return {rect.horzCenter(), rect.bottom()}
    }
}
