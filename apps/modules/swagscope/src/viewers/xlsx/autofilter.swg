#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

const FilterControlWidth = 19.0_f32

enum FilterEditKind
{
    Value
    Comparison
    DateGroup
}

private struct ColumnFilter
{
    column:              u32
    values:              Array!{String}
    comparisons:         Array!{FilterComparison}
    dates:               Array!{FilterDateGroup}
    andComparisons:      bool
    blanks:              bool
    savedVisibilityOnly: bool
}

private impl ColumnFilter
{
    mtd const selects(text: string)->bool
    {
        if not text.count
        {
            return .blanks
        }

        var first = 0_u64
        var last  = .values.count
        while first < last
        {
            let middle = (first + last) / 2
            let order  = Utf8.compare(.values[middle].toString(), text, .UnicodeNoCase)
            if order == 0
            {
                return true
            }

            if order < 0
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return false
    }
}

struct WorksheetFilter
{
    enabled:          bool
    date1904:         bool
    first:            Address
    last:             Address
    private criteria: Array!{ColumnFilter}
}

impl WorksheetFilter
{
    mtd const isHeader(address: Address)->bool
    {
        return .enabled and
               address.row == .first.row and
               address.column >= .first.column and
               address.column <= .last.column
    }

    mtd const value(column: u32)->string
    {
        for ref criterion in .criteria where criterion.column == column
        {
            if criterion.values.count == 1 and not criterion.blanks
            {
                return criterion.values[0]
            }

            return ""
        }

        return ""
    }

    mtd const active(column: u32)->bool
    {
        for ref criterion in .criteria where criterion.column == column
        {
            return true
        }

        return false
    }

    mtd const usesSavedVisibility(column: u32)->bool
    {
        for ref criterion in .criteria where criterion.column == column
        {
            return criterion.savedVisibilityOnly
        }

        return false
    }

    mtd setValue(column: u32, value: string)
        where ends .criteria
    {
        if not .isHeader({.first.row, column}) or .usesSavedVisibility(column)
        {
            return
        }

        for ref criterion, index in .criteria where criterion.column == column
        {
            .criteria.removeAt(index)
            break
        }

        if value.count
        {
            var criterion = ColumnFilter{column: column}
            criterion.values.add(String.from(value))
            .criteria.add(#move criterion)
        }
    }

    mtd setValues(column: u32, values: [..] const string)
        where ends .criteria
    {
        if not .isHeader({.first.row, column}) or .usesSavedVisibility(column)
        {
            return
        }

        var edited = ColumnFilter{column: column}
        for value in values
        {
            if value.count
            {
                edited.values.add(String.from(value))
            }
            else
            {
                edited.blanks = true
            }
        }

        edited.values.sort(func(a, b) => Utf8.compare(a.toString(), b.toString(), .UnicodeNoCase))
        for ref old, index in .criteria where old.column == column
        {
            .criteria.removeAt(index)
            break
        }

        .criteria.add(#move edited)
    }

    mtd const valueChoices(sheet: *const Sheet, column: u32)->Array!{FilterValueChoice}
    {
        var seen: HashSet!{string}
        var next  = .first.row + 1
        let start = sheet.findRow(next)
        for index in start until sheet.rows.count
        {
            let row = ref sheet.rows[index]
            if row.index > .last.row
            {
                break
            }

            if row.index > next
            {
                seen.add("")
            }

            var text = ""
            for ref cell in row.cells where cell.column == column and not cell.covered
            {
                text = cell.text
                break
            }

            seen.add(text)
            next = row.index + 1
        }

        if next <= .last.row
        {
            seen.add("")
        }

        var current: maybe *const ColumnFilter
        for ref criterion in .criteria where criterion.column == column
        {
            current = criterion
            for ref value in criterion.values
            {
                seen.add(value.toString())
            }

            if criterion.blanks
            {
                seen.add("")
            }

            break
        }

        var ordered: Array!{string}
        ordered.reserve(seen.count)
        for text in seen
        {
            ordered.add(text)
        }

        ordered.sort(func(a, b) => Utf8.compare(a, b, .UnicodeNoCase))
        var result: #returntype
        for text, index in ordered
        {
            if index and Utf8.compare(text, ordered[index - 1], .UnicodeNoCase) == 0
            {
                continue
            }

            result.add(FilterValueChoice{text, current and current.selects(text)})
        }

        return result
    }

    mtd const editKind(column: u32)->FilterEditKind
    {
        for ref criterion in .criteria where criterion.column == column
        {
            if not criterion.comparisons.isEmpty()
            {
                return .Comparison
            }

            if not criterion.dates.isEmpty()
            {
                return .DateGroup
            }

            break
        }

        return .Value
    }

    mtd const editText(column: u32)->String
    {
        for ref criterion in .criteria where criterion.column == column
        {
            var text: String
            for ref comparison, index in criterion.comparisons
            {
                if index
                {
                    text += criterion.andComparisons ? " && " : " || "
                }

                text += comparison.label()
            }

            for ref date, index in criterion.dates
            {
                if index
                {
                    text += ", "
                }

                text += date.label
            }

            if not text.isEmpty()
            {
                return text
            }
        }

        return String.from(.value(column))
    }

    mtd setAdvanced(column: u32, kind: FilterEditKind, text: string) fail
    {
        if not .isHeader({.first.row, column}) or .usesSavedVisibility(column)
        {
            return
        }

        if not Latin1.trim(text).count
        {
            .setValue(column, "")
            return
        }

        var edited = ColumnFilter{column: column}
        if kind == .Comparison
        {
            edited.andComparisons = Utf8.contains(text, " && ")
            let clauses = Tokenize.split(text, edited.andComparisons ? " && " : " || ", removeEmpty: false)
            if clauses.count > 2
            {
                fail Errors.InvalidFormatError{}
            }

            for clause in clauses
            {
                edited.comparisons.add(try parseFilterComparison(Latin1.trim(clause)))
            }
        }
        else
        {
            for group in Tokenize.split(text, ','_u8, removeEmpty: false)
            {
                edited.dates.add(try FilterDateGroup.parse(Latin1.trim(group)))
            }
        }

        for ref old, index in .criteria where old.column == column
        {
            // Date groups can share an OOXML list with ordinary values and blanks.
            if kind == .DateGroup
            {
                edited.values = #move old.values
                edited.blanks = old.blanks
            }

            .criteria.removeAt(index)
            break
        }

        .criteria.add(#move edited)
    }

    mtd readColumn(scan: *Package.Scanner, offset: u32)
    {
        let span       = .last.column - .first.column
        var criterion  = ColumnFilter{column: .first.column + Math.min(offset, span)}
        var recognized = false
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .End and token.isElement("filterColumn")
            {
                break
            }

            if token.kind != .Start
            {
                continue
            }

            if token.isElement("filters")
            {
                recognized = true
                let calendar = token.attribute("calendarType") orelse "gregorian"
                criterion.savedVisibilityOnly = criterion.savedVisibilityOnly or calendar != "gregorian"
                criterion.blanks = token.attribute("blank") == "1" or token.attribute("blank") == "true"
            }
            else if token.isElement("filter")
            {
                if let value = token.attribute("val")
                {
                    if value.count
                    {
                        criterion.values.add(String.from(value))
                    }
                    else
                    {
                        criterion.blanks = true
                    }
                }
            }
            else if token.isElement("customFilters")
            {
                recognized = true
                criterion.andComparisons = token.attribute("and") == "1" or token.attribute("and") == "true"
            }
            else if token.isElement("customFilter")
            {
                let op = catch savedFilterOperator(token.attribute("operator") orelse "equal")
                {
                    criterion.savedVisibilityOnly = true
                    continue
                }

                if let operand = token.attribute("val")
                {
                    criterion.comparisons.add(FilterComparison.create(op, operand))
                }
            }
            else if token.isElement("dateGroupItem")
            {
                let group = catch savedDateGroup(ref token)
                {
                    criterion.savedVisibilityOnly = true
                    continue
                }

                criterion.dates.add(group)
            }
            else if not token.isElement("extLst")
            {
                criterion.savedVisibilityOnly = true
            }
        }

        if .enabled and
           offset <= span and
           (criterion.savedVisibilityOnly or
            (recognized and
             (criterion.blanks or
              not criterion.values.isEmpty() or
              not criterion.comparisons.isEmpty() or
              not criterion.dates.isEmpty())))
        {
            criterion.values.sort(func(a, b) => Utf8.compare(a.toString(), b.toString(), .UnicodeNoCase))
            .criteria.add(#move criterion)
        }
    }

    // XLSX writes filter exclusions and manually hidden rows using the same flag. Only
    // attribute a hidden row to the saved filter when the supported criteria reject it.
    mtd const hidOnSave(row: *const Row)->bool
    {
        for ref criterion in .criteria where criterion.savedVisibilityOnly
        {
            return false
        }

        return not .accepts(row.index, row)
    }

    mtd const accepts(index: u32, row: maybe *const Row)->bool
    {
        if .criteria.isEmpty() or index <= .first.row or index > .last.row
        {
            return true
        }

        for ref criterion in .criteria where not criterion.savedVisibilityOnly
        {
            var selected: maybe *const Cell = null
            if row
            {
                for ref cell in row.cells where cell.column == criterion.column and not cell.covered
                {
                    selected = cell
                    break
                }
            }

            if not criterion.comparisons.isEmpty()
            {
                var passes = criterion.andComparisons
                for ref comparison in criterion.comparisons
                {
                    let match = comparison.matches(selected)
                    passes = criterion.andComparisons ? passes and match : passes or match
                }

                if not passes
                {
                    return false
                }

                continue
            }

            let text  = selected ? selected.text : ""
            var match = criterion.selects(text)

            if not match and selected and not criterion.dates.isEmpty()
            {
                let key = filterDateKey(selected, .date1904)
                for ref group in criterion.dates where group.matches(key)
                {
                    match = true
                    break
                }
            }

            if not match
            {
                return false
            }
        }

        return true
    }
}

impl Sheet
{
    mtd readFilter(scan: *Package.Scanner, start: *const Package.Token, extendHeader = false)->WorksheetFilter
    {
        var result    = WorksheetFilter{date1904: .autoFilter.date1904}
        let reference = start.attribute("ref") orelse ""
        let colon     = Utf8.indexOf(reference, ':'_rune)
        let first     = catch Address.parse(colon == Swag.U64.Max ? reference : reference[until colon])
        {
            return result
        }

        var last = first
        if colon != Swag.U64.Max
        {
            last = catch Address.parse(reference[colon + 1 to])
            {
                return result
            }
        }

        if first.column > last.column or first.row > last.row
        {
            return result
        }

        // A header-only range, as in the UN WPP workbook, takes the contiguous data below it.
        // An explicitly saved body range keeps its authored endpoint, including sparse gaps.
        if extendHeader and first.row == last.row
        {
            let firstData = .findRow(first.row + 1)
            for ref row in .rows[firstData to]
            {
                if row.index != last.row + 1
                {
                    break
                }

                var hasValue = false
                for ref cell in row.cells where cell.column >= first.column and cell.column <= last.column
                {
                    if cell.text.count or cell.formula.count
                    {
                        hasValue = true
                        break
                    }
                }

                if not hasValue
                {
                    break
                }

                last.row = row.index
            }
        }

        result.enabled = true
        result.first   = first
        result.last    = last
        if not start.empty
        {
            var token: Package.Token
            while scan.next(ref token)
            {
                if token.kind == .End and token.isElement("autoFilter")
                {
                    break
                }

                if token.kind == .Start and token.isElement("filterColumn") and not token.empty
                {
                    let offset = catch StrConv.toU32(token.attribute("colId") orelse "") orelse Swag.U32.Max
                    result.readColumn(scan, offset)
                }
            }
        }

        return result
    }
}

impl Grid
{
    mtd const hasFilterControl(address: Address)->bool
    {
        let sheet = .sheet
        return sheet and (sheet.filterAt(address) != null or sheet.pivotFilterAt(address) != Swag.U64.Max)
    }

    mtd filterButtonRect(address: Address)->Math.Rectangle
    {
        if not .hasFilterControl(address)
        {
            return {}
        }

        let cell = .cellRect(address, address)
        let size = Math.max(Math.min(Math.min(FilterControlWidth, cell.width), cell.height) - 2, 0)
        let y    = cell.height >= FilterControlWidth * 2 ? cell.bottom() - size - 1 : cell.y + (cell.height - size) / 2
        return {cell.right() - size - 1, y, size, size}
    }

    mtd paintFilterHeaders(painter: *Painter, data: Math.Rectangle)
        where ends painter
    {
        let sheet = unwrap .sheet
        .paintFilterRange(painter, data, ref sheet.autoFilter)
        for ref range in sheet.tableFilters
        {
            .paintFilterRange(painter, data, range)
        }

        for ref pivot in sheet.pivots where not pivot.groups.isEmpty()
        {
            if pivot.hasRowFilter() and not sheet.filterAt(pivot.filterHeader)
            {
                let active = pivot.selected != Swag.U32.Max or (not pivot.cache.page and pivot.status != Swag.U32.Max)
                .paintFilterButton(painter, data, pivot.filterHeader, active)
            }

            if not pivot.columns.field.isEmpty() and not sheet.filterAt(pivot.columns.header)
            {
                .paintFilterButton(painter, data, pivot.columns.header, pivot.columns.selected != Swag.U32.Max)
            }

            if pivot.cache.page and not sheet.filterAt(pivot.cache.pageCell)
            {
                let active = pivot.pageEdited ? pivot.pageChoices.count != pivot.cache.choices.count : pivot.cache.savedPageFiltered
                .paintFilterButton(painter, data, pivot.cache.pageCell, active)
            }
        }
    }

    private mtd paintFilterRange(painter: *Painter, data: Math.Rectangle, range: *const WorksheetFilter)
    {
        if not range.enabled
        {
            return
        }

        let row = .cellRect(range.first, range.first)
        if row.height <= 0 or row.bottom() <= data.y or row.y >= data.bottom()
        {
            return
        }

        for column in range.first.column until range.last.column + 1
        {
            .paintFilterButton(painter, data, {range.first.row, column}, range.active(column))
        }
    }

    private mtd paintFilterButton(painter: *Painter, data: Math.Rectangle, address: Address, applied: bool)
    {
        let sheet  = unwrap .sheet
        let pane   = .dataPane(address, data)
        let button = .filterButtonRect(address)
        if button.width < 5 or not pane.intersects(button)
        {
            return
        }

        var ground: Color = Argb.White
        if let cell = sheet.cellAt(address)
        {
            let fill = sheet.namedLook(address, cell.style, .styles, includeFont: false).fill
            if fill
            {
                ground = Color.fromArgb(fill)
            }
        }

        let hot = .filterHot and .hovered.row == address.row and .hovered.column == address.column
        painter.pushClippingRect(pane)
        ComboBox.paintCompactDropDown(.theme(), painter, button, ground, hot, applied)
        painter.popClippingRect()
    }

    mtd editHeaderFilter(address: Address)
    {
        let arguments = filterArguments(address)
        let tokens    = CommandLine.argumentViews(arguments.toSlice())
        .sendCommandEvent(WorkbookCommands.Filter, tokens.toSlice())
    }

    private mtd addPivotChoice(page: *OptionSheet.Page, label: string, id: WndId, index: u64, value: u32, checked: bool, disabled: bool = false)
    {
        page.addChoice(label, checked, func|grid = me, id, index, value|()
        {
            let argument = value == Swag.U32.Max ? String.from("all") : Format.toString("%", value)
            grid.sendCommand!{PivotOptions}(id, {pivot: index + 1, value: argument})
        }, disabled: disabled)
    }

    private mtd describePivotGroups(page: *OptionSheet.Page, index: u64)
    {
        let sheet = unwrap .sheet
        let pivot = ref sheet.pivots[index]
        page.addHeading(pivot.rows[0])
        .addPivotChoice(page, texts().ui_AllPivotGroups, WorkbookCommands.PivotGroup, index, Swag.U32.Max, pivot.selected == Swag.U32.Max)
        for _, group in pivot.groups
        {
            let label = pivot.groupLabel(sheet, cast(u32, group))
            if label.count
            {
                .addPivotChoice(page, label, WorkbookCommands.PivotGroup, index, cast(u32, group), pivot.selected == group)
            }
        }

        if not pivot.cache.page and not pivot.cache.choices.isEmpty()
        {
            page.addLink(pivot.cache.fieldName,
                         "",
                         func|grid = me, index|(choices) { grid.describePivotCache(choices, index) },
                         icon: .theme().icon(.Filter, themeRowIconSize(.themeMetrics())))
        }
    }

    private mtd describePivotCache(page: *OptionSheet.Page, index: u64)
    {
        let pivot = ref .sheet!.pivots[index]
        if pivot.cache.page
        {
            page.addHeading(pivot.cache.fieldName)
        }

        let all      = pivot.cache.page ? texts().ui_RestorePivotPage : texts().ui_AllPivotGroups
        let restored = pivot.cache.page ? not pivot.pageEdited : pivot.status == Swag.U32.Max
        let disabled = .sendComputeCommandStateEvent(WorkbookCommands.PivotStatus).disabled
        .addPivotChoice(page, all, WorkbookCommands.PivotStatus, index, Swag.U32.Max, restored, disabled)
        for ref choice, choiceIndex in pivot.cache.choices
        {
            let label   = choice.label.isEmpty() ? texts().ui_FilterBlank : choice.label.toString()
            let checked = pivot.cache.page ? pivot.pageEdited and pivot.pageChoices.count == 1 and pivot.pageChoices[0] == choiceIndex :
                          pivot.status == choiceIndex
            .addPivotChoice(page, label, WorkbookCommands.PivotStatus, index, cast(u32, choiceIndex), checked, disabled)
        }

        if pivot.cache.page
        {
            page.addAction(Format.toString("%…", texts().ui_ChoosePivotValues),
                           func|grid = me, index|() { grid.sendCommand!{PivotOptions}(WorkbookCommands.PivotValues, {pivot: index + 1}) },
                           disabled: .sendComputeCommandStateEvent(WorkbookCommands.PivotValues).disabled,
                           closesSheet: true,
                           icon: .theme().icon(.Filter, themeRowIconSize(.themeMetrics())))
        }
    }

    private mtd describePivotColumns(page: *OptionSheet.Page, index: u64)
    {
        let sheet = unwrap .sheet
        let pivot = ref sheet.pivots[index]
        let axis  = ref pivot.columns
        page.addHeading(axis.field)
        .addPivotChoice(page, texts().ui_AllPivotColumns, WorkbookCommands.PivotColumn, index, Swag.U32.Max, axis.selected == Swag.U32.Max)
        for column in axis.first until axis.last + 1
        {
            if let cell = sheet.cellAt({pivot.filterHeader.row, column})
            {
                .addPivotChoice(page, cell.text.count ? cell.text : texts().ui_FilterBlank, WorkbookCommands.PivotColumn, index, column, axis.selected == column)
            }
        }
    }

    mtd editPivotFilter(index: u64, header: Address)
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let pivot  = ref .sheet!.pivots[index]
        let column = header.row == pivot.columns.header.row and
                     header.column == pivot.columns.header.column and
                     not pivot.columns.field.isEmpty()
        let cached = pivot.cache.page and
                     header.row == pivot.cache.pageCell.row and
                     header.column == pivot.cache.pageCell.column
        let build = func|grid = me, index, column, cached|(page: *OptionSheet.Page)
        {
            if column
            {
                grid.describePivotColumns(page, index)
            }
            else if cached
            {
                grid.describePivotCache(page, index)
            }
            else
            {
                grid.describePivotGroups(page, index)
            }
        }

        let button = .filterButtonRect(header)
        let below  = .localToSurface(Math.Point{button.x, button.bottom() + 1})
        let sheet  = OptionSheet.View.create(me, build, owner: me)
        sheet.afterChoice = .Close
        sheet.doModal(below, autoDestroy: true)
    }

    mtd applyPivotGroup(index: u64, group: u32)
    {
        let sheet = unwrap .sheet
        if sheet.setPivotGroup(index, group, .formats)
        {
            .refreshPivotProjection(sheet.pivots[index].filterHeader)
        }
    }

    mtd applyPivotColumn(index: u64, column: u32)
    {
        let sheet = unwrap .sheet
        if sheet.setPivotColumn(index, column, .formats)
        {
            .refreshPivotProjection(sheet.pivots[index].columns.header)
        }
    }

    mtd refreshPivotProjection(header: Address)
    {
        .hover(false, {})
        if .rowOffsets.count != cast(u64, .sheet!.rowCount) + 1
        {
            let x = .originX
            .buildGeometry()
            .originX = x
        }

        .selectAddress(header)
        .invalidate()
        .sigFilterChanged.call(me)
    }

    mtd setColumnFilter(header: Address, value: string)
    {
        let filter = .sheet!.filterAt(header)
        if not filter or
           filter.usesSavedVisibility(header.column) or
           (not filter.active(header.column) and not value.count)
        {
            return
        }

        filter.setValue(header.column, value)
        .refreshFilter(header)
    }

    mtd setAdvancedFilter(header: Address, kind: FilterEditKind, value: string) fail
    {
        if let filter = .sheet!.filterAt(header)
        {
            try filter.setAdvanced(header.column, kind, value)
            .refreshFilter(header)
        }
    }

    mtd refreshFilter(header: Address)
    {
        // Keep the other tables in view while changing this one's row layout. Worksheet filters
        // still return the reader to the filtered header and the first matching records.
        let top = .sheet!.autoFilter.isHeader(header) ? header.row : .rowAt(.originY)

        // Rebuild offsets while preserving worksheet addresses. Scroll to the filtered header
        // and first matching rows, keeping the horizontal view on the same column.
        let previousX = .originX
        .buildGeometry()
        .originX = previousX
        .originY = Math.max(.rowOffsets[top], .frozenOffset())
        .selectAddress(header, reveal: false)
        .syncScroll()
        .sigFilterChanged.call(me)
    }

    mtd editColumnFilter(header: Address)
        where ends any Surface
    {
        let filter = .sheet!.filterAt(header)
        if not filter
        {
            return
        }

        let column = header.column
        if filter.usesSavedVisibility(column)
        {
            MessageDlg.ok(unwrap .surface, texts().ui_SavedFilterVisibility)
            return
        }

        let kind = filter.editKind(column)
        if kind == .Value and filter.active(column)
        {
            .editFilterValues(header, filter)
            return
        }

        var message = texts().ui_FilterValue
        switch kind
        {
        case .Value:      break
        case .Comparison: message = texts().ui_FilterComparison
        case .DateGroup:  message = texts().ui_FilterDates
        }

        let dialog = EditDlg.createSingleLine(unwrap .surface, {title: Format.toString(texts().ui_FilterColumn, columnName(column)),
                                                                message: message,
                                                                text: filter.editText(column),
                                                                confirmButtonText: texts().ui_ApplyFilter})
        if dialog.doModal() == Dialog.BtnOk
        {
            var arguments = filterArguments(header)
            arguments.add(Format.toString("value: %", dialog.text()))
            let tokens = CommandLine.argumentViews(arguments.toSlice())
            .sendCommandEvent(WorkbookCommands.Filter, tokens.toSlice())
        }
    }
}
