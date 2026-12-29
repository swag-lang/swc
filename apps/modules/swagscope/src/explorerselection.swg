#global internal

using Core, Gui

// The files chosen together in the Explorer, in the order they were chosen.
//
// A cell asks whether it is chosen each time it is painted, and every reading of the choice asks
// it of the whole listing, so the entries are hashed beside their order: choosing a folder of
// thousands of files must not cost a scan of the choice per file.
struct ExplorerSelection
{
    order:   Array!{u64}
    members: HashSet!{u64}
}

impl ExplorerSelection
{
    mtd const isEmpty()->bool => .order.isEmpty()
    mtd const contains(index: u64)->bool => .members.contains(index)

    // Returns the entry chosen last. The selection must not be empty.
    mtd const last()->u64 => .order.back()

    // Chooses the entry `index`, which keeps its place when it is chosen already.
    mtd add(index: u64)
        where ends .order
    {
        if .members.contains(index)
        {
            return
        }

        .members.add(index)
        .order.add(index)
    }

    mtd remove(index: u64)
    {
        .members.remove(index)
        .order.removeOrdered(index)
    }

    mtd clear()
    {
        .members.clear()
        .order.clear()
    }
}

// A file owns a drag that starts on it. Only a gap in a grid of ordinary files
// can start a box. Keep the existing selection intact until the button comes up.
impl ExplorerGrid
{
    mtd selectionBox()->Math.Rectangle
    {
        let end = .boxPoint + .scrollPos
        return {Math.min(.boxStart.x, end.x), Math.min(.boxStart.y, end.y),
                Math.abs(end.x - .boxStart.x), Math.abs(end.y - .boxStart.y)}
    }

    mtd trackBox(evt: *MouseEvent)->bool
    {
        if evt.kind == .Pressed and evt.button == .Left
        {
            .endBox(false)
            let point = .surfaceToLocal(evt.surfacePos)
            if evt.modifiers != .None or .rows or .board == .Album or not .explorer.window.workspace or
               .explorer.listing.isArchive or .explorer.shown.isEmpty() or .rowAt(point) < .explorer.shown.count
            {
                return false
            }

            .setFocus()
            .explorer.scroll.setScrollPos(.scrollPos)
            .boxStart   = point + .scrollPos
            .boxPoint   = point
            .boxPending = true
            .captureMouse()
            return true
        }

        if not .boxPending
        {
            return false
        }

        if .mouseCapture() != me
        {
            .endBox(false)
            return false
        }

        if evt.kind == .Released and evt.button == .Left
        {
            .boxPoint = .surfaceToLocal(evt.surfacePos)
            .endBox(true)
            return true
        }

        if evt.kind == .Move
        {
            .boxPoint = .surfaceToLocal(evt.surfacePos)
            if not .boxActive and .exceedsDragThreshold(.localToSurface(.boxStart - .scrollPos), evt.surfacePos)
            {
                .boxActive = true
                .boxTimer = .addTimer(16_ms)
            }

            if .boxActive
            {
                .invalidate()
            }
        }

        return true
    }

    mtd scrollBox()
    {
        if .mouseCapture() != me or not .isVisible() or not .app().mouse.isButtonPressed(.Left)
        {
            .endBox(false)
            return
        }

        let edge = Math.min(.cell.y * 0.25, .clientRect().height * 0.25)
        if edge <= 0
        {
            return
        }

        let top    = Math.saturate(1 - .boxPoint.y / edge)
        let bottom = Math.saturate(1 - (.clientRect().height - .boxPoint.y) / edge)
        let delta  = (bottom * bottom - top * top) * .explorer.scroll.verticalScrollStep * 0.25
        if delta != 0
        {
            .explorer.scroll.setScrollPos(.scrollPos.x, .scrollPos.y + delta)
        }
    }

    mtd endBox(commit: bool)
    {
        if not .boxPending
        {
            return
        }

        let apply = commit and .boxActive
        .boxPending, .boxActive = false
        .stopTimer(ref .boxTimer)
        if .mouseCapture() == me
        {
            .releaseMouse()
        }

        .invalidate()
        if not apply
        {
            return
        }

        let rect = .selectionBox()
        let rows = .flow.visibleRange(rect.y, rect.height)
        let explorer = .explorer
        explorer.selectedFiles.clear()
        for row in rows.first until Math.min(rows.end, explorer.shown.count)
        {
            let index = explorer.shown[row]
            if not explorer.entries[index].directory and rect.intersects(.tileRect(row))
            {
                explorer.selectedFiles.add(index)
            }
        }

        explorer.selected = explorer.selectedFiles.isEmpty() ? Swag.U64.Max : explorer.selectedFiles.last()
        .selectionAnchor = explorer.selected
        explorer.showMediaInfo()
        .startNameScroll()
    }
}
