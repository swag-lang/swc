#global internal
#global namespace Viewers.Xlsx

using Core, Gui

namespace WorkbookCommands
{
    const Sheet        = "scope.xlsx.goToSheet"
    const MoreSheets   = "scope.xlsx.moreSheets"
    const Cell         = "scope.xlsx.goToCell"
    const Pivot        = "scope.xlsx.goToPivot"
    const PivotGroup   = "scope.xlsx.pivotGroup"
    const PivotColumn  = "scope.xlsx.pivotColumn"
    const PivotStatus  = "scope.xlsx.pivotStatus"
    const PivotValues  = "scope.xlsx.choosePivotValues"
    const PivotPage    = "scope.xlsx.pivotPage"
}

private struct SheetOptions
{
    sheet: u64
}

private struct CellOptions
{
    address: String
}

// A pivot uses its one-based sheet and pivot numbers in workbook order. An omitted sheet
// addresses the current one. Value indices refer to the saved pivot data.
private struct PivotOptions
{
    sheet, pivot: u64
    value: String
    choices: Array!{u32}
    restore: bool
}

internal func pivotArguments(pivot: u64, value: string = "", sheet: u64 = 0)->Array!{String}
{
    var result: #returntype
    if sheet
    {
        result.add(Format.toString("--sheet=%", sheet))
    }

    result.add(Format.toString("--pivot=%", pivot + 1))
    if value.count
    {
        result.add(Format.toString("--value=%", value))
    }

    return result
}

impl Panel
{
    mtd addWorkbookCommands(entries: *Viewer.LensEntries)
    {
        let local = texts()
        .addSheetCommands(entries)
        entries.addArgumentCommand(WorkbookCommands.Cell, local.cmd_GoToCell, .GoTo, func|view = me|(args) { view.goToCellCommand(args) }, disabled: .visible.isEmpty())
        entries.addArgumentCommand(WorkbookCommands.Pivot, local.ui_PivotTable, .GoTo, func|view = me|(args) { view.runPivotCommand(WorkbookCommands.Pivot, args) }, list: false)
        entries.addArgumentCommand(WorkbookCommands.PivotGroup, local.ui_AllPivotGroups, .Filter, func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotGroup, args) }, list: false)
        entries.addArgumentCommand(WorkbookCommands.PivotColumn, local.ui_AllPivotColumns, .Filter, func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotColumn, args) }, list: false)
        entries.addArgumentCommand(WorkbookCommands.PivotStatus, local.ui_ChoosePivotValues, .Filter, func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotStatus, args) }, disabled: .pivotLoad.started, list: false)
        entries.addArgumentCommand(WorkbookCommands.PivotValues, local.ui_ChoosePivotValues, .Filter, func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotValues, args) }, disabled: .pivotLoad.started, list: false)
        entries.addArgumentCommand(WorkbookCommands.PivotPage, local.ui_ApplyFilter, .Filter, func|view = me|(args) { view.runPivotCommand(WorkbookCommands.PivotPage, args) }, disabled: .pivotLoad.started, list: false)
    }

    mtd addSheetCommands(entries: *Viewer.LensEntries)
    {
        entries.addArgumentCommand(WorkbookCommands.Sheet, appStrings().ui_MoreSheetsTip, .GoTo, func|view = me|(args) { view.goToSheetCommand(args) }, list: false)
        entries.add(appStrings().ui_MoreSheetsTip, .GoTo, func|view = me|() { view.sheetStrip.showMore() }, disabled: not .sheetStrip.more.isLocallyVisible(), bindId: WorkbookCommands.MoreSheets)
        if entries.query.isEmpty() and entries.prefix == .None
        {
            return
        }

        for index in .visible
        {
            let name   = .workbook.sheets[index].name
            let option = Format.toString("--sheet=%", index + 1)
            entries.addInvocation(WorkbookCommands.Sheet, [option.toString()], name, .File, checked: .sheet == index)
        }
    }

    mtd goToSheetCommand(arguments: [..] const string)
    {
        var options: SheetOptions
        discard catch CommandLine.parse(ref options, arguments) { return; }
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
        discard catch CommandLine.parse(ref options, arguments) { return; }
        let target = catch .cellDestination(options.address)
        {
            let named = catch .definedCellDestination(options.address) { return; }
            .showSheet(named.sheet)
            .revealCell(named.first)
            if named.first.row != named.last.row or named.first.column != named.last.column
            {
                .grid?.selectAddress(named.last, reveal: false, extend: true)
            }

            return
        }

        .showSheet(target.sheet)
        .revealCell(target.address)
    }

    mtd runPivotCommand(id: WndId, arguments: [..] const string)
    {
        var options: PivotOptions
        let parsed = catch CommandLine.parse(ref options, arguments) { return; }
        if not options.pivot or (parsed.isSet.sheet and not options.sheet)
        {
            return
        }

        let sheet = options.sheet ? options.sheet - 1 : .sheet
        let index = options.pivot - 1
        if sheet >= .workbook.sheets.count or not Slice.contains(.visible.toSlice(), sheet) or index >= .workbook.sheets[sheet].pivots.count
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
            if not pivot.cache.page or .pivotLoad.started or (options.restore and parsed.isSet.choices)
            {
                return
            }

            for choice in options.choices where choice >= pivot.cache.choices.count
            {
                return
            }

            .requestPivotPage(sheet, index, options.choices.toSlice(), not options.restore)

        default:
            let value = options.value == "all" ? Swag.U32.Max : catch StrConv.toU32(options.value) { return; }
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

func addPivotInvocation(entries: *Viewer.LensEntries, id: WndId, sheet, pivot: u64, value, title: string,
                        icon: ThemeIcons = .Filter, checked = false, disabled = false)->maybe *Lens.Entry
{
    let owned = pivotArguments(pivot, value, sheet + 1)
    let args  = CommandLine.argumentViews(owned.toSlice())
    return entries.addInvocation(id, args.toSlice(), title, icon, checked: checked, disabled: disabled)
}

impl Grid
{
    mtd postPivotCommand(id: WndId, index: u64, value: u32)
    {
        let token = value == Swag.U32.Max ? String.from("all") : Format.toString("%", value)
        let options = pivotArguments(index, token)
        let arguments = CommandLine.argumentViews(options.toSlice())
        .postCommandEvent(id, arguments.toSlice())
    }
}
