#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

const FilterControlWidth = 19.0_f32

private struct ColumnFilter
{
    column: u32
    values: Array!{String}
    blanks: bool
    savedVisibilityOnly: bool
}

struct WorksheetFilter
{
    enabled: bool
    first:   Address
    last:    Address
    private criteria: Array!{ColumnFilter}
}

impl WorksheetFilter
{
    mtd const isHeader(address: Address)->bool
    {
        return .enabled and address.row == .first.row and
               address.column >= .first.column and address.column <= .last.column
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

    mtd readColumn(scan: *Package.Scanner, offset: u32)
    {
        var criterion = ColumnFilter{column: .first.column + offset}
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
            else if not token.isElement("extLst")
            {
                criterion.savedVisibilityOnly = true
            }
        }

        if .enabled and offset <= .last.column - .first.column and
           (criterion.savedVisibilityOnly or (recognized and (criterion.blanks or not criterion.values.isEmpty())))
        {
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
            var text = ""
            if row
            {
                for ref cell in row.cells where cell.column == criterion.column and not cell.covered
                {
                    text = cell.text
                    break
                }
            }

            if not text.count and criterion.blanks
            {
                continue
            }

            var match = false
            for ref value in criterion.values
            {
                if Utf8.compare(text, value.toString(), .UnicodeNoCase) == 0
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
    mtd readAutoFilter(reference: string)
    {
        let colon = Utf8.indexOf(reference, ':'_rune)
        let first = catch Address.parse(colon == Swag.U64.Max ? reference : reference[until colon]) {
            return
        }
        var last  = first
        if colon != Swag.U64.Max
        {
            last = catch Address.parse(reference[colon + 1 to]) {
                return
            }
        }

        if first.column > last.column or first.row > last.row
        {
            return
        }

        // A header-only range, as in the UN WPP workbook, takes the contiguous data below it.
        // An explicitly saved body range keeps its authored endpoint, including sparse gaps.
        if first.row == last.row
        {
            let start = .findRow(first.row + 1)
            for ref row in .rows[start to]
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

        .autoFilter.enabled = true
        .autoFilter.first   = first
        .autoFilter.last    = last
    }
}

impl Grid
{
    mtd filterButtonRect(address: Address)->Math.Rectangle
    {
        let sheet = .sheet
        if not sheet or not sheet.autoFilter.isHeader(address)
        {
            return {}
        }

        let cell = .cellRect(address, address)
        let size = Math.max(Math.min(Math.min(FilterControlWidth, cell.width), cell.height) - 2, 0)
        let y    = cell.height >= FilterControlWidth * 2 ? cell.bottom() - size - 1 : cell.y + (cell.height - size) / 2
        return {cell.right() - size - 1, y, size, size}
    }

    mtd paintFilterHeaders(painter: *Painter, data: Math.Rectangle)
    {
        let sheet = unwrap .sheet
        let range = ref sheet.autoFilter
        if not range.enabled
        {
            return
        }

        let colors = .themeColors()
        let splitX = data.x + .frozenWidth()
        let splitY = data.y + cast(f32, .frozenOffset())
        let top    = range.first.row < sheet.frozenRows ? data.y : splitY
        let bottom = range.first.row < sheet.frozenRows ? splitY : data.bottom()
        for column in range.first.column until range.last.column + 1
        {
            let frozen = .frozenColumn(column)
            let left   = frozen ? data.x : splitX
            let right  = frozen ? splitX : data.right()
            let pane   = Math.Rectangle.intersect(data, {left, top, right - left, bottom - top})
            let button = .filterButtonRect({range.first.row, column})
            if button.width < 5 or not pane.intersects(button)
            {
                continue
            }

            let active = range.active(column)
            let size   = Math.max(button.width - 6, 4)
            let icon   = .theme().icon(active ? .Filter : .ChevronDown, size)
            painter.pushClippingRect(pane)
            painter.fillRect(button, active ? colors.selection : colors.view_Bk)
            icon.paint(painter, button.x + (button.width - size) / 2, button.y + (button.height - size) / 2,
                       active ? colors.arc : colors.softText)
            painter.popClippingRect()
        }
    }

    mtd setColumnFilter(column: u32, value: string)
    {
        let sheet = unwrap .sheet
        if sheet.autoFilter.usesSavedVisibility(column) or (not sheet.autoFilter.active(column) and not value.count)
        {
            return
        }

        let header = Address{sheet.autoFilter.first.row, column}
        sheet.autoFilter.setValue(column, value)

        // Rebuild offsets while preserving worksheet addresses. Scroll to the filtered header
        // and first matching rows, keeping the horizontal view on the same column.
        let previousX = .originX
        .buildGeometry()
        .originX = previousX
        .originY = Math.max(.rowOffsets[header.row], .frozenOffset())
        .selectAddress(header, reveal: false)
        .syncScroll()
        .sigFilterChanged.call(me)
    }

    mtd editColumnFilter(column: u32)
    {
        let sheet = unwrap .sheet
        if sheet.autoFilter.usesSavedVisibility(column)
        {
            MessageDlg.ok(unwrap .surface, texts().ui_SavedFilterVisibility)
            return
        }

        let dialog = EditDlg.createSingleLine(unwrap .surface,
                                              {title: Format.toString(texts().ui_FilterColumn, columnName(column)),
                                               message: texts().ui_FilterValue,
                                               text: sheet.autoFilter.value(column),
                                               confirmButtonText: texts().ui_ApplyFilter})
        if dialog.doModal() == Dialog.BtnOk
        {
            .setColumnFilter(column, dialog.text())
        }
    }
}
