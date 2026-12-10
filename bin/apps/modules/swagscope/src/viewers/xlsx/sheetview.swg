#global internal
#global namespace Viewers.Xlsx

using Core

const UnsetWorksheetAddress = Address{Swag.U32.Max, 0}

struct SavedWorksheetSelection
{
    active: Address = UnsetWorksheetAddress
    range:  MergedCells = {first: UnsetWorksheetAddress, last: UnsetWorksheetAddress}
}

struct SavedWorksheetView
{
    topLeft:   Address = UnsetWorksheetAddress
    selection: SavedWorksheetSelection
}

private func readSavedWorksheetSelection(token: *const Package.Token)->SavedWorksheetSelection
{
    var result: #returntype
    result.active = catch Address.parse(token.attribute("activeCell") orelse "") orelse UnsetWorksheetAddress
    let ranges = worksheetRangeList(token.attribute("sqref") orelse "")
    for range in ranges
    {
        if result.active == UnsetWorksheetAddress
        {
            result.active = range.first
        }

        if result.active.row >= range.first.row and result.active.row <= range.last.row and
           result.active.column >= range.first.column and result.active.column <= range.last.column
        {
            result.range = range
            break
        }
    }

    return result
}

impl Sheet
{
    mtd readSavedWorksheetView(scan: *Package.Scanner, view: *const Package.Token) fail
    {
        .showGridLines = (view.attribute("showGridLines") orelse "1") != "0" and view.attribute("showGridLines") != "false"
        .savedView.topLeft = catch Address.parse(view.attribute("topLeftCell") orelse "") orelse UnsetWorksheetAddress
        if view.empty
        {
            return
        }

        var activePane: String
        var fallback: SavedWorksheetSelection
        var token: Package.Token
        while scan.next(ref token)
        {
            if token.kind == .End and token.isElement("sheetView")
            {
                break
            }

            if token.kind != .Start
            {
                continue
            }

            if token.isElement("pane")
            {
                activePane = token.attribute("activePane") orelse ""
                let state = token.attribute("state")
                if state == "frozen" or state == "frozenSplit"
                {
                    try .readFrozenWorksheetPane(ref token)
                    .savedView.topLeft = catch Address.parse(token.attribute("topLeftCell") orelse "") orelse .savedView.topLeft
                }
            }
            else if token.isElement("selection")
            {
                let selection = readSavedWorksheetSelection(ref token)
                if selection.active == UnsetWorksheetAddress
                {
                    continue
                }

                if fallback.active == UnsetWorksheetAddress
                {
                    fallback = selection
                }

                let pane = token.attribute("pane") orelse "topLeft"
                if activePane == pane
                {
                    .savedView.selection = selection
                }
            }
        }

        if .savedView.selection.active == UnsetWorksheetAddress
        {
            .savedView.selection = fallback
        }
    }

    private mtd readFrozenWorksheetPane(token: *const Package.Token) fail
    {
        // Frozen panes split at integral cells.
        if let split = token.attribute("xSplit")
        {
            let columns = catch StrConv.toU32(split) { fail Errors.InvalidFormatError{texts().err_Invalid} }
            if columns > 255
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            .frozenColumns = columns
        }

        if let split = token.attribute("ySplit")
        {
            let rows = catch StrConv.toU32(split) { fail Errors.InvalidFormatError{texts().err_Invalid} }
            if rows > 256
            {
                fail Errors.UnsupportedFormatError{texts().err_TooLarge}
            }

            .frozenRows = rows
        }
    }
}
