#global public
#global namespace Viewer

using Gui, Core

// Side of a reading cell on the line of readings at the foot of a document, and the glyph in it.
//
// The line is quieter than a command bar: its cells are 28 wide, as the ones of the
// top strip are, and they carry the 16 of every glyph.
const ReadingCellSize = 28.0

// Reports whether `wnd` is an icon cell: a button that shows a glyph and no words.
func isIconCell(wnd: *Wnd)->bool
{
    if wnd is IconButton as button
    {
        return button.flags.has(.IconOnly) or button.icon.isValid() and button.name.isEmpty()
    }

    return false
}

// Reports whether `wnd` is a button of a row: an icon cell, or a button reading a value and opening
// a menu, such as the zoom.
func isRowButton(wnd: *Wnd)->bool
{
    if wnd is IconButton as button
    {
        return isIconCell(wnd) or button.arrowPosition != .None
    }

    return false
}

// Spaces the reading buttons of `row` by the one gap of the chart, whatever each viewer set.
//
// Every viewer builds its own row of icons, and each used to carry its own margins: eight here, ten
// there, none on the line of readings. The gap between two neighboring cells is a measure of the
// theme, `action_Gap`, the same as between the actions of the top strip, so the host imposes it each
// time a row is laid out and no viewer can drift from it.
//
// The cells are taken in the order the eye reads them: the ones docked to the left in the order they
// were created, then the ones docked to the right from the innermost to the outermost. Two cells that
// follow each other on the same side are `action_Gap` apart. With `tight`, a left cell and a right cell
// that follow each other are as well: the row is laid out at the width of its content, so nothing
// stands between them. A floating bar is as wide as its author wants, and its two sides are not
// neighbors.
func spaceIconRow(row: *Wnd, tight = false)
{
    let gap = row.themeMetrics().action_Gap

    // Visibility changes while a viewer is open. Clear the last layout first, or a cell that is
    // alone after a button is hidden keeps its old gap. This also clears a zoom button's own margin:
    // the host supplies the chart gap between groups, so keeping both gaps would double the space.
    for child in row.children where isRowButton(child)
    {
        child.margin.x = 0
        child.margin.z = 0
    }

    var previous:     maybe *Wnd
    var previousSide: DockStyle = .None
    for pass in 2
    {
        let wanted = pass == 0 ? DockStyle.Left : DockStyle.Right
        for i in row.children.count
        {
            // The right cells are met from the innermost, the last one created.
            let child = pass == 0 ? row.children[i] : row.children[row.children.count - 1 - i]
            if child.dockStyle != wanted or not child.isLocallyVisible()
            {
                continue
            }

            if isRowButton(child)
            {
                if previous and isRowButton(previous) and (tight or previousSide == wanted)
                {
                    previous.margin.z = 0
                    child.margin.x    = gap
                }
            }

            previous     = child
            previousSide = wanted
        }
    }
}

// Returns the width and height `row` wants when it is laid out at the width of its content: the
// controls docked to a side side by side with their margins, and the widest of the others.
func measureIconRow(row: *Wnd, available: Math.Point)->Math.Point
{
    var result:     #returntype
    var horizontal: f32
    var center:     f32
    for child in row.children where child.isLocallyVisible()
    {
        // A control docked on a side keeps its own width whatever its words need.
        let size  = child.itf.measureContent(available)
        let side  = child.dockStyle == .Left or child.dockStyle == .Right
        let width = (side ? Math.max(size.x, child.position.width) : size.x) + child.margin.x + child.margin.z
        if side
        {
            horizontal += width
        }
        else
        {
            center = Math.max(center, width)
        }

        result.y = Math.max(result.y, size.y + child.margin.y + child.margin.w)
    }

    result.x = horizontal + center
    return result
}

// Returns the child standing at the trailing end of `group`, or the one at its leading end.
//
// Of the children docked to the right, the first created stands at the edge; of the ones docked to
// the left, the last created does. A center child lies between both sides. A group with nothing
// docked to the requested edge answers with the nearest child on the other side.
func outerChild(group: *Wnd, trailing: bool)->maybe *Wnd
{
    var firstRight: maybe *Wnd
    var lastRight:  maybe *Wnd
    var firstLeft:  maybe *Wnd
    var lastLeft:   maybe *Wnd
    var center:     maybe *Wnd
    for child in group.children where child.isLocallyVisible()
    {
        if child.dockStyle == .Right
        {
            firstRight = firstRight orelse child
            lastRight  = child
        }
        else if child.dockStyle == .Left
        {
            firstLeft = firstLeft orelse child
            lastLeft  = child
        }
        else if child.dockStyle == .Center or child.dockStyle == .CenterKeepSizeVert
        {
            center = center orelse child
        }
    }

    if trailing
    {
        return firstRight orelse center orelse lastLeft
    }

    return firstLeft orelse center orelse lastRight
}
