#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

struct ValidationList
{
    ranges: Array!{MergedCells}
    source: String
}

private func validationRanges(source: string)->Array!{MergedCells}
{
    var result: #returntype
    var first = 0_u64
    for last in 0 until source.count + 1
    {
        if last == source.count or Latin1.isSpace(source[last])
        {
            if first < last
            {
                let range = catch conditionalRange(source[first until last]) { first = last + 1; continue; }
                result.add(range)
            }

            first = last + 1
        }
    }

    return result
}

func readValidationList(scan: *Package.Scanner, token: *const Package.Token)->ValidationList
{
    var result: #returntype
    let hidden = token.attribute("showDropDown")
    let shown  = hidden != "1" and hidden != "true"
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
        result.ranges = validationRanges(addresses)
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
        let first = formula.count and formula[0] == '=' ? 1_u64 : 0_u64
        if formula.count < first + 2 or formula[first] != '"' or formula[formula.count - 1] != '"'
        {
            return result
        }

        let end = formula.count - 1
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

impl Sheet
{
    mtd const validationAt(address: Address)->maybe *const ValidationList
    {
        for ref rule in .validationLists
        {
            for range in rule.ranges where address.row >= range.first.row and address.row <= range.last.row and
                                           address.column >= range.first.column and address.column <= range.last.column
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

        let x = cell.right() + size <= pane.right() ? cell.right() : cell.right() - size - 1
        let button = Math.Rectangle{x, cell.y + (cell.height - size) / 2, size, size}
        return Math.Rectangle.intersect(button, pane)
    }

    mtd paintValidationButton(painter: *Painter, data: Math.Rectangle)
    {
        let button = .validationButtonRect(data)
        if button.width >= 5 and button.height >= 5
        {
            ComboBox.paintCompactDropDown(.theme(), painter, button, Argb.White, .validationHot, applied: false)
        }
    }

    mtd showValidationChoices()
    {
        let rule = .selectedValidation()
        if not rule
        {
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

        let data = .dataRect()
        var button = .validationButtonRect(data)
        if button.width < 5
        {
            .selectAddress(.selected)
            button = .validationButtonRect(data)
        }

        let at = .localToSurface(Math.Point{Math.max(data.x, button.x), Math.max(data.y, button.bottom() + 1)})
        discard menu.doModal(at, autoDestroy: true, dispatchCommand: false)
    }
}
