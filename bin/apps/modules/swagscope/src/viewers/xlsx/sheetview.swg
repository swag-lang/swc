#global internal
#global namespace Viewers.Xlsx

using Core

const UnsetWorksheetAddress = Address{Swag.U32.Max, 0}

struct SavedWorksheetSelection
{
    active: Address     = UnsetWorksheetAddress
    range:  MergedCells = {first: UnsetWorksheetAddress, last: UnsetWorksheetAddress}
}

// The scale range Excel and Calc allow a worksheet view, in percent.
const MinSheetZoom = 10_u32
const MaxSheetZoom = 400_u32

// A free split (Calc's split mode 1) scrolls each side of its bars on its own origin. The bars sit
// at fixed pixel distances from the data area; a distance of zero leaves that axis unsplit.
// The left and top origins belong to the panes before a bar, the right and bottom origins to
// the panes after it. Without a bar on an axis, its right (or bottom) origin is the only one.
struct FreeSplit
{
    x:            f32
    y:            f32
    leftColumn:   u32
    rightColumn:  u32
    topRow:       u32
    bottomRow:    u32
    activeRight:  bool = true
    activeBottom: bool = true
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

        if result.active.row >= range.first.row and
           result.active.row <= range.last.row and
           result.active.column >= range.first.column and
           result.active.column <= range.last.column
        {
            result.range = range
            break
        }
    }

    return result
}

// OOXML stores pane splits as doubles. A frozen split still counts whole cells.
private func frozenCellCount(source: string, maximum: u32)->u32 fail
{
    let value = catch StrConv.toF64(source) { fail Errors.InvalidFormatError{texts().err_Invalid} }
    if not Math.isFinite(value) or value < 0 or value != Math.floor(value)
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    if value > cast(f64, maximum)
    {
        fail Errors.UnsupportedFormatError{texts().err_TooLarge}
    }

    return cast(u32, value)
}

// A split pane stores its bar distance in twentieths of a point, 15 of which make a pixel at 96 dpi.
private func splitDistance(source: string)->f32
{
    let value = catch StrConv.toF64(source) orelse 0.0
    if not Math.isFinite(value) or value <= 0
    {
        return 0
    }

    return cast(f32, Math.min(value / 15, 32767))
}

impl Sheet
{
    mtd readSavedWorksheetView(scan: *Package.Scanner, view: *const Package.Token) fail
    {
        .showGridLines     = (view.attribute("showGridLines") orelse "1") != "0" and view.attribute("showGridLines") != "false"

        // Only the normal view carries `zoomScale`; the page layout and break preview have their own scales.
        if (view.attribute("view") orelse "normal") == "normal"
        {
            .zoom = Math.clamp(catch StrConv.toU32(view.attribute("zoomScale") orelse "") orelse 100, MinSheetZoom, MaxSheetZoom)
        }

        .savedView.topLeft = catch Address.parse(view.attribute("topLeftCell") orelse "") orelse UnsetWorksheetAddress
        if view.empty
        {
            return
        }

        var activePane: String
        var fallback:   SavedWorksheetSelection
        var token:      Package.Token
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
                else if state == "split"
                {
                    .readSplitWorksheetPane(ref token, activePane)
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

    // A split pane is Calc's free split: the sheet view's top left cell starts the panes before
    // a bar, and the pane's own top left cell starts the bottom-right pane, whose origin the grid keeps
    // as its scrolled position. An axis without a bar has the pane's cell as its only origin.
    private mtd readSplitWorksheetPane(token: *const Package.Token, activePane: string)
    {
        let x = splitDistance(token.attribute("xSplit") orelse "")
        let y = splitDistance(token.attribute("ySplit") orelse "")
        if x <= 0 and y <= 0
        {
            return
        }

        let view = .savedView.topLeft == UnsetWorksheetAddress ? Address{} : .savedView.topLeft
        let pane = catch Address.parse(token.attribute("topLeftCell") orelse "") orelse view
        .freeSplit = {
            x:            x,
            y:            y,
            leftColumn:   x > 0 ? view.column : pane.column,
            rightColumn:  pane.column,
            topRow:       y > 0 ? view.row : pane.row,
            bottomRow:    pane.row,
            activeRight:  x <= 0 or activePane == "topRight" or activePane == "bottomRight",
            activeBottom: y <= 0 or activePane == "bottomLeft" or activePane == "bottomRight",
        }
        .savedView.topLeft = pane
    }

    private mtd readFrozenWorksheetPane(token: *const Package.Token) fail
    {
        if let split = token.attribute("xSplit")
        {
            .frozenColumns = try frozenCellCount(split, 255)
        }

        if let split = token.attribute("ySplit")
        {
            .frozenRows = try frozenCellCount(split, 256)
        }
    }
}
