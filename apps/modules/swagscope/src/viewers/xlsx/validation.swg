#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

struct ValidationList
{
    ranges:      Array!{MergedCells}
    source:      String
    vector:      WorksheetVector
    savedRange:  bool
    savedValues: Array!{String}
}

func readValidationList(scan: *Package.Scanner, token: *const Package.Token)->ValidationList
{
    var result: #returntype
    let hidden    = token.attribute("showDropDown")
    let shown     = hidden != "1" and hidden != "true"
    var addresses = String.from(token.attribute("sqref") orelse "")
    if not token.empty
    {
        var next: Package.Token
        var readingFormula = false
        var readingAddress = false
        while scan.next(ref next)
        {
            if next.kind == .End and next.isElement("dataValidation")
            {
                break
            }

            if next.isElement("formula1")
            {
                readingFormula = next.kind == .Start and not next.empty
            }
            else if next.isElement("sqref")
            {
                readingAddress = next.kind == .Start and not next.empty
            }
            else if next.kind == .Text and shown
            {
                if readingFormula
                {
                    result.source += next.text
                }
                else if readingAddress
                {
                    addresses += next.text
                }
            }
        }
    }

    if shown
    {
        result.ranges = worksheetRangeList(addresses)
        result.source.trim()
    }

    return result
}

impl ValidationList
{
    // An inline Excel list is a single quoted formula with comma-separated entries.
    mtd const inlineValues()->Array!{String}
    {
        var result: #returntype
        let formula = .source.toString()
        let first   = formula.count and formula[0] == '=' ? 1_u64 : 0_u64
        if formula.count < first + 2 or formula[first] != '"' or formula[formula.count - 1] != '"'
        {
            return result
        }

        let end   = formula.count - 1
        var index = first + 1
        var item: String
        while index < end
        {
            let byte = formula[index]
            index += 1
            if byte == ','_u8
            {
                result.add(#move item)
                item = {}
                continue
            }

            if byte == '"'_u8
            {
                if index == end or formula[index] != '"'_u8
                {
                    return {}
                }

                index += 1
            }

            item += byte
        }

        result.add(#move item)
        return result
    }
}

private func tableValidationVector(reference: string, sheets: [..] const Sheet)->WorksheetVector
{
    let bracket = Utf8.indexOf(reference, '['_rune)
    if bracket == Swag.U64.Max or
       bracket == 0 or
       bracket + 2 >= reference.count or
       reference[reference.count - 1] != ']'_u8
    {
        return {}
    }

    let tableName  = reference[until bracket]
    let columnName = reference[bracket + 1 until reference.count - 1]
    for ref sheet, index in sheets
    {
        for ref table in sheet.structuredTables where Utf8.compare(table.name, tableName, .UnicodeNoCase) == 0
        {
            let vector = tableValidationColumn(table, index, columnName)
            if vector.sheet < sheets.count
            {
                return vector
            }
        }
    }

    return {}
}

func tableValidationColumn(table: *const StructuredTable, index: u64, columnName: string)->WorksheetVector
{
    for ref column, offset in table.columnNames where Utf8.compare(column.toString(), columnName, .UnicodeNoCase) == 0
    {
        let first = table.range.first.row + table.headerRows
        let end   = table.range.last.row + 1 - table.totalRows
        return {sheet: index, first: {first, table.range.first.column + cast(u32, offset)}, rows: end - first, cols: 1}
    }

    return {}
}

private func validationVector(source: string, sheets: [..] const Sheet, index: u64, names: [..] const DefinedName)->WorksheetVector
{
    var reference = source
    var visited: HashSet!{u64}
    for
    {
        reference = Latin1.trim(reference)
        if reference.count and reference[0] == '='_u8
        {
            reference = Latin1.trim(reference[1 to])
        }

        let vector = catch worksheetVector(reference, sheets, index) orelse {}
        if vector.sheet < sheets.count
        {
            return vector
        }

        let table = tableValidationVector(reference, sheets)
        if table.sheet < sheets.count
        {
            return table
        }

        let name = definedName(names, reference, index)
        if not name or visited.contains(cast(u64, name))
        {
            break
        }

        visited.add(cast(u64, name))
        reference = name.value.toString()
    }

    return {}
}

impl Workbook
{
    mtd bindValidationSources(names: [..] const DefinedName)
    {
        let stored = .sheets.toSlice()
        for ref sheet, index in .sheets
        {
            for ref validation in sheet.validationLists where validation.vector.sheet >= .sheets.count and
                                                              not validation.source.isEmpty() and
                                                              validation.source[0] != '"'_u8
            {
                validation.vector = validationVector(validation.source, stored, index, names)
            }
        }
    }

    // The projected source is temporary. Keep the validation choices with the owner so
    // opening a different worksheet cannot replace the cells its list relies on.
    mtd cacheReferenceValidation(index: u64, planned: *const WorksheetRequests, loaded: [..] const u64, budget: *u64)
    {
        let sheet = ref .sheets[index]
        for ref rule in sheet.validationLists where not Swag.isCancelled() and
                                                    rule.vector.sheet < .sheets.count and
                                                    rule.vector.sheet != index
        {
            let vector = rule.vector
            rule.vector = {}
            if not vector.rows
            {
                rule.savedRange = true
                continue
            }

            if not planned.has(vector) or not Slice.contains(loaded, vector.sheet)
            {
                continue
            }

            var bytes  = 0_u64
            let copied = visitValidationCells(ref .sheets[vector.sheet], vector, func|rule, budget, bytes = ref bytes|(cell)->bool
            {
                let size = cell.text.count + 2 * #sizeof(String)
                if size > deref budget - deref bytes or Swag.isCancelled()
                {
                    return false
                }

                deref bytes += size
                rule.savedValues.add(String.from(cell.text))
                return true
            })

            if copied
            {
                rule.savedRange  = true
                deref budget     -= bytes
                sheet.cacheBytes += bytes
            }
            else
            {
                rule.savedValues = {}
            }
        }
    }
}

private func visitValidationCells(sheet: *const Sheet, vector: WorksheetVector, visit: func||(*const Cell)->bool)->bool
{
    if vector.rows > 1
    {
        let end = vector.first.row + vector.rows
        for index in sheet.findRow(vector.first.row) until sheet.rows.count
        {
            let row = ref sheet.rows[index]
            if row.index >= end
            {
                break
            }

            for ref cell in row.cells where cell.column == vector.first.column and not cell.covered
            {
                if not visit(cell)
                {
                    return false
                }

                break
            }
        }
    }
    else if vector.rows
    {
        for index in vector.cols
        {
            if let cell = sheet.cellAt(vector.address(index)) where not cell.covered
            {
                if not visit(cell)
                {
                    return false
                }
            }
        }
    }

    return true
}

impl Sheet
{
    mtd const validationAt(address: Address)->maybe *const ValidationList
    {
        for ref rule in .validationLists
        {
            for range in rule.ranges where address.row >= range.first.row and
                                           address.row <= range.last.row and
                                           address.column >= range.first.column and
                                           address.column <= range.last.column
            {
                return rule
            }
        }

        return null
    }
}

impl Grid
{
    mtd const selectedValidation()->maybe *const ValidationList
    {
        let sheet = .sheet
        if not sheet or not .hasSelection or .hasRectangle() or .hasFilterControl(.selected)
        {
            return null
        }

        return sheet.validationAt(.selected)
    }

    mtd validationButtonRect(data: Math.Rectangle)->Math.Rectangle
    {
        if not .selectedValidation()
        {
            return {}
        }

        let range = .mergedRange(.selected)
        let cell  = .cellRect(range.first, range.last)
        let pane  = .dataPane(.selected, data)
        let size  = Math.max(Math.min(FilterControlWidth - 2, cell.height - 2), 0)
        if size < 5 or not pane.intersects(cell)
        {
            return {}
        }

        let x      = cell.right() + size <= pane.right() ? cell.right() : cell.right() - size - 1
        let button = Math.Rectangle{x, cell.y + (cell.height - size) / 2, size, size}
        return Math.Rectangle.intersect(button, pane)
    }

    mtd paintValidationButton(painter: *Painter, data: Math.Rectangle)
        where ends painter
    {
        let button = .validationButtonRect(data)
        if button.width >= 5 and button.height >= 5
        {
            ComboBox.paintCompactDropDown(.theme(), painter, button, Argb.White, .validationHot, applied: false)
        }
    }

    // The button hangs on the cursor, which the active pane of a free split holds.
    private mtd activeValidationButton(data: Math.Rectangle)->Math.Rectangle
    {
        let right  = .activeRight or .splitX() <= 0
        let bottom = .activeBottom or .splitY() <= 0
        let saved  = .enterPane(right, bottom)
        defer .leavePane(right, bottom, saved)

        var button = .validationButtonRect(data)
        button.x += right ? .splitX() : 0
        button.y += bottom ? .splitY() : 0
        return button
    }

    private mtd validationAnchor()->Math.Point
    {
        let data   = .dataRect()
        var button = .activeValidationButton(data)
        if button.width < 5
        {
            .selectAddress(.selected)
            button = .activeValidationButton(data)
        }

        return .localToSurface(Math.Point{Math.max(data.x, button.x), Math.max(data.y, button.bottom() + 1)})
    }

    private mtd appendValidationValue(popup: *PopupListCtrl, value, current: string)
    {
        let saved = cast(u32, popup.items.count)
        popup.addItem(value.count ? value : texts().ui_FilterBlank)
        if popup.selectedIndex == Swag.U32.Max and current == value
        {
            popup.setSelectedIndex(saved)
        }
    }

    private mtd showValidationRange(rule: *const ValidationList)
    {
        let active  = .sheet!.cellAt(.selected)
        let current = active ? active.text : ""
        let popup   = PopupListCtrl.create(me)
        popup.fitVertically     = true
        popup.markSelectionOnly = true

        if rule.savedRange
        {
            for ref value in rule.savedValues
            {
                .appendValidationValue(popup, value.toString(), current)
            }
        }
        else
        {
            let vector = rule.vector
            let sheet  = ref .validationSheets[vector.sheet]
            discard visitValidationCells(sheet, vector, func|grid = me, popup, current|(cell)->bool
            {
                grid.appendValidationValue(popup, cell.text, current)
                return true
            })
        }

        let at = .validationAnchor()
        if popup.items.isEmpty()
        {
            popup.destroy()
            let menu = MenuCtrl.createPopup(me, owner: me)
            menu.addLabel(texts().ui_AllowedValues)
            menu.addNote(texts().ui_ValidationListEmpty)
            discard menu.doModal(at, autoDestroy: true, dispatchCommand: false)
            return
        }

        .validationPopup?.cancel()
        .validationPopup = popup
        popup.sigClosed  = func|grid = me|(closed, _)
        {
            grid.validationPopup = null
            closed.destroy()
            grid.setFocus()
        }

        let range = .mergedRange(.selected)
        let cell  = .cellRect(range.first, range.last)
        let left  = .localToSurface(Math.Point{Math.max(.dataPane(.selected, .dataRect()).x, cell.x), 0}).x
        popup.scrollWnd.view.focusPolicy = .Click
        popup.show(left, at.y, cell.width)
        popup.scrollWnd.view.setFocus()
    }

    mtd showValidationChoices()
    {
        let rule = .selectedValidation()
        if not rule
        {
            return
        }

        if rule.savedRange or rule.vector.sheet < .validationSheets.count
        {
            .showValidationRange(rule)
            return
        }

        let menu = MenuCtrl.createPopup(me, owner: me)
        menu.addLabel(texts().ui_AllowedValues)
        let values = rule.inlineValues()
        if values.isEmpty()
        {
            menu.addNote(texts().ui_ValidationListUnavailable)
        }

        for ref value in values
        {
            menu.addNote(value.isEmpty() ? texts().ui_FilterBlank : value.toString())
        }

        discard menu.doModal(.validationAnchor(), autoDestroy: true, dispatchCommand: false)
    }
}
