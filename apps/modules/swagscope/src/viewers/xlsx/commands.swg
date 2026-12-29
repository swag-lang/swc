#global internal
#global namespace Viewers.Xlsx

using Core, Gui

namespace WorkbookCommands
{
    const Sheet       = "scope.xlsx.goToSheet"
    const MoreSheets  = "scope.xlsx.moreSheets"
    const Cell        = "scope.xlsx.goToCell"
    const Pivot       = "scope.xlsx.goToPivot"
    const PivotGroup  = "scope.xlsx.pivotGroup"
    const PivotColumn = "scope.xlsx.pivotColumn"
    const PivotStatus = "scope.xlsx.pivotStatus"
    const PivotValues = "scope.xlsx.choosePivotValues"
    const Filter      = "scope.xlsx.filter"
    const PivotPage   = "scope.xlsx.pivotPage"
    const Zoom        = "scope.xlsx.setZoom"
}

struct SheetOptions
{
    #[CommandLine.ArgParams(help: "Number of a visible sheet, from 1.")]
    sheet: u64
}

private struct FilterOptions
{
    address: String
    value:   String
    choices: Array!{u32}
    clear:   bool
    select:  bool
}

struct CellOptions
{
    #[CommandLine.ArgParams(help: "Address of the cell, with or without its sheet, or a defined name.")]
    address: String
}

// A pivot uses its one-based sheet and pivot numbers in workbook order. An omitted sheet
// addresses the current one. Value indices refer to the saved pivot data.
private struct PivotOptions
{
    sheet, pivot: u64
    value:        String
    choices:      Array!{u32}
    restore:      bool
}

internal func pivotArguments(pivot: u64, value: string = "", sheet: u64 = 0)->Array!{String}
{
    var result: #returntype
    if sheet
    {
        result.add(Format.toString("sheet: %", sheet))
    }

    result.add(Format.toString("pivot: %", pivot + 1))
    if value.count
    {
        result.add(Format.toString("value: %", value))
    }

    return result
}

impl Panel
{
    mtd addWorkbookCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        let local = texts()
        .addSheetCommands(entries)
        entries.addArgumentCommand(WorkbookCommands.Filter,
                                   local.ui_ApplyFilter,
                                   .Filter,
                                   func|view = me|(args) { view.runFilterCommand(args) },
                                   disabled: not .grid,
                                   argumentHelp: "Use address: with a filter header cell. Then pass value:, clear: true, or select: true with choices: and zero-based numbers. Without a value, open the filter editor.",
                                   argumentType: FilterOptions)
        entries.addArgumentCommand(WorkbookCommands.Cell,
                                   local.cmd_GoToCell,
                                   .GoTo,
                                   func|view = me|(args) { view.goToCellCommand(args) },
                                   disabled: .visible.isEmpty(),
                                   argumentHelp: "Use address: with a cell address, sheet-qualified address, or defined name.",
                                   argumentType: CellOptions)
        entries.addArgumentCommand(WorkbookCommands.Pivot,
                                   local.ui_PivotTable,
                                   .GoTo,
                                   func|view = me|(args) { view.runPivotCommand(WorkbookCommands.Pivot, args) },
                                   list: false,
                                   argumentHelp: "Use pivot: with a one-based pivot number, and sheet: with a one-based sheet number. Without a sheet, use the current one.",
                                   argumentType: PivotOptions)
        entries.addArgumentCommand(WorkbookCommands.PivotGroup,
                                   local.ui_AllPivotGroups,
                                   .Filter,
                                   func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotGroup, args) },
                                   list: false,
                                   argumentHelp: "Use pivot: and optional sheet: with one-based numbers, and value: with a zero-based group or all.",
                                   argumentType: PivotOptions)
        entries.addArgumentCommand(WorkbookCommands.PivotColumn,
                                   local.ui_AllPivotColumns,
                                   .Filter,
                                   func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotColumn, args) },
                                   list: false,
                                   argumentHelp: "Use pivot: and optional sheet: with one-based numbers, and value: with a zero-based column or all.",
                                   argumentType: PivotOptions)
        entries.addArgumentCommand(WorkbookCommands.PivotStatus,
                                   local.ui_ChoosePivotValues,
                                   .Filter,
                                   func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotStatus, args) },
                                   disabled: .pivotLoad.started,
                                   list: false,
                                   argumentHelp: "Use pivot: and optional sheet: with one-based numbers, and value: with a zero-based status or all.",
                                   argumentType: PivotOptions)
        entries.addArgumentCommand(WorkbookCommands.PivotValues,
                                   local.ui_ChoosePivotValues,
                                   .Filter,
                                   func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotValues, args) },
                                   disabled: .pivotLoad.started,
                                   list: false,
                                   argumentHelp: "Use pivot: and optional sheet: with one-based numbers to open the pivot value chooser.",
                                   argumentType: PivotOptions)
        entries.addArgumentCommand(WorkbookCommands.PivotPage,
                                   local.ui_ApplyFilter,
                                   .Filter,
                                   func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotPage, args) },
                                   disabled: .pivotLoad.started,
                                   list: false,
                                   argumentHelp: "Use pivot: and optional sheet: with one-based numbers. Then pass choices: with zero-based saved value indices, or restore: true.",
                                   argumentType: PivotOptions)
    }

    mtd addSheetCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        entries.addArgumentCommand(WorkbookCommands.Sheet, appStrings().ui_MoreSheetsTip, .GoTo, func|view = me|(args) { view.goToSheetCommand(args) }, list: false, argumentHelp: "Use sheet: with the one-based number of a visible sheet.", argumentType: SheetOptions)
        entries.add(appStrings().ui_MoreSheetsTip, .GoTo, func|view = me|() { view.sheetStrip.showMore() }, disabled: not .sheetStrip.more.isLocallyVisible(), bindId: WorkbookCommands.MoreSheets)
        if entries.query.isEmpty() and entries.prefix == .None
        {
            return
        }

        for index in .visible
        {
            let name   = .workbook.sheets[index].name
            let option = Format.toString("sheet: %", index + 1)
            entries.addInvocation(WorkbookCommands.Sheet, [option.toString()], name, .File, checked: .sheet == index)
        }
    }

    mtd goToSheetCommand(arguments: [..] const string)
    {
        var options: SheetOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if options.sheet and Slice.contains(.visible.toSlice(), options.sheet - 1)
        {
            .showSheet(options.sheet - 1)
        }
    }

    mtd goToCellCommand(arguments: [..] const string)
    {
        if not arguments.count
        {
            .sendCommandEvent(ViewerCommands.GoToLine)
            return
        }

        var options: CellOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        let target = catch .cellDestination(options.address)
        {
            let named = catch .definedCellDestination(options.address)
            {
                return
            }
            .showCells(named.sheet, named.first, named.last, true)
            return
        }

        .showCells(target.sheet, target.address, target.address)
    }

    mtd runFilterCommand(arguments: [..] const string)
    {
        let grid = .grid
        if not grid
        {
            return
        }

        let sheet   = unwrap grid.sheet
        var options: FilterOptions
        let parsed  = catch Commands.parse(ref options, arguments)
        {
            return
        }
        let address = parsed.isSet(ref options.address) ? catch Address.parse(options.address)
        {
            return
        } : grid.selected
        let filter  = sheet.filterAt(address)
        if not filter
        {
            let pivot = sheet.pivotFilterAt(address)
            if pivot != Swag.U64.Max and
               not parsed.isSet(ref options.value) and
               not parsed.isSet(ref options.choices) and
               not options.clear and
               not options.select
            {
                grid.editPivotFilter(pivot, address)
            }

            return
        }

        if not parsed.isSet(ref options.value) and
           not parsed.isSet(ref options.choices) and
           not options.clear and
           not options.select
        {
            grid.editColumnFilter(address)
            return
        }

        if filter.usesSavedVisibility(address.column)
        {
            return
        }

        if options.clear and
           not parsed.isSet(ref options.value) and
           not options.select and
           not parsed.isSet(ref options.choices)
        {
            grid.setColumnFilter(address, "")
        }
        else if options.select and not options.clear and not parsed.isSet(ref options.value)
        {
            let available = filter.valueChoices(sheet, address.column)
            var values: Array!{string}
            for choice in options.choices
            {
                if choice >= available.count
                {
                    return
                }

                values.add(available[choice].value)
            }

            filter.setValues(address.column, values.toSlice())
            grid.refreshFilter(address)
        }
        else if parsed.isSet(ref options.value) and
                not options.clear and
                not options.select and
                not parsed.isSet(ref options.choices)
        {
            let kind = filter.editKind(address.column)
            if kind == .Value
            {
                grid.setColumnFilter(address, options.value)
            }
            else
            {
                catch grid.setAdvancedFilter(address, kind, options.value)
                {
                    MessageDlg.ok(unwrap grid.surface, texts().ui_InvalidFilter)
                }
            }
        }
    }

    mtd runPivotCommand(id: WndId, arguments: [..] const string)
    {
        var options: PivotOptions
        let parsed = catch Commands.parse(ref options, arguments)
        {
            return
        }
        if not options.pivot or (parsed.isSet(ref options.sheet) and not options.sheet)
        {
            return
        }

        let sheet = options.sheet ? options.sheet - 1 : .sheet
        let index = options.pivot - 1
        if sheet >= .workbook.sheets.count or
           not Slice.contains(.visible.toSlice(), sheet) or
           index >= .workbook.sheets[sheet].pivots.count
        {
            return
        }

        let pivot = ref .workbook.sheets[sheet].pivots[index]
        switch id
        {
        case WorkbookCommands.Pivot:
            .showSheet(sheet)
            .revealCell(pivot.range.first)

        case WorkbookCommands.PivotValues:
            if pivot.cache.page and not .pivotLoad.started
            {
                .showSheet(sheet)
                .revealCell(pivot.cache.pageCell)
                .grid?.editPivotPageChoices(index)
            }

        case WorkbookCommands.PivotPage:
            if not pivot.cache.page or
               .pivotLoad.started or
               (options.restore and parsed.isSet(ref options.choices))
            {
                return
            }

            for choice in options.choices where choice >= pivot.cache.choices.count
            {
                return
            }

            .requestPivotPage(sheet, index, options.choices.toSlice(), not options.restore)

        default:
            let value = options.value == "all" ? Swag.U32.Max : catch StrConv.toU32(options.value)
            {
                return
            }
            switch id
            {
            case WorkbookCommands.PivotGroup:
                if value == Swag.U32.Max or value < pivot.groups.count
                {
                    .setPivotGroup(sheet, index, value)
                }

            case WorkbookCommands.PivotColumn:
                let axis = ref pivot.columns
                if not axis.field.isEmpty() and (value == Swag.U32.Max or (value >= axis.first and value <= axis.last))
                {
                    .setPivotColumn(sheet, index, value)
                }

            case WorkbookCommands.PivotStatus:
                if not .pivotLoad.started and (value == Swag.U32.Max or value < pivot.cache.choices.count)
                {
                    .requestPivotStatus(sheet, index, value)
                }
            }
        }
    }
}

func addPivotInvocation(entries: *Viewer.LensEntries, id: WndId, sheet, pivot: u64, value, title: string, icon: ThemeIcons = .Filter, checked = false, disabled = false)->maybe *Lens.Entry
    where result from nothing
{
    let owned = pivotArguments(pivot, value, sheet + 1)
    let args  = CommandLine.argumentViews(owned.toSlice())
    return entries.addInvocation(id, args.toSlice(), title, icon, checked: checked, disabled: disabled)
}

func filterArguments(address: Address)->Array!{String}
{
    var arguments: #returntype
    arguments.add(Format.toString("address: %", address.label()))
    return arguments
}

func addChoiceArguments(arguments: *Array!{String}, choices: [..] const u32)
    where ends arguments
{
    if choices.count
    {
        arguments.add("choices:")
        for choice in choices
        {
            arguments.add(Format.toString("%", choice))
        }
    }
}

func addPivotMenuChoice(menu: *MenuCtrl, label: string, id: WndId, pivot: u64, value: string, checked: bool)
    where ends menu.items
{
    let options   = pivotArguments(pivot, value)
    let arguments = CommandLine.argumentViews(options.toSlice())
    menu.addRadioItem(label, id, checked: checked).setArguments(arguments.toSlice())
}
