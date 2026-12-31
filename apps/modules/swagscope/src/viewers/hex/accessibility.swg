#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Hex

using Core, Gui

private const GridNode    = Accessibility.NodeId{.Grid, 0}
private const MaximumRows = 96_u64

private impl GridView
{
    mtd accessibleCell(offset: u64, row: u64, byte: u8, visible: bool)->Accessibility.Node
    {
        var result: #returntype
        result.id     = {.Cell, offset}
        result.parent = {.Row, row * .bytesPerRow}
        result.name   = Format.toString(texts().ui_AccessibleByte, offsetHex(offset))
        let character = cast(rune, isPrintable(byte) ? byte : '.'_u8)
        result.value = Format.toString("% (%)", formatDigits(byte, 2), character)
        if .isEnabled()
        {
            result.actions = .Focus | .ExtendSelection
        }

        if visible
        {
            let column = offset % .bytesPerRow
            let clip   = .clientRect()
            let top    = .rowTop(row)
            let text   = Math.Rectangle.intersect(clip, {.textCellX(column) - .scrollPos.x, top, .charWidth, .rowHeight})
            let bounds = text.isEmpty() ? Math.Rectangle.intersect(clip, {.hexCellX(column) - .scrollPos.x, top, .cellWidth(), .rowHeight}) : text
            if not bounds.isEmpty()
            {
                result.bounds = .localToSurface(bounds)
            }
        }

        if result.bounds.isEmpty()
        {
            result.state |= .Offscreen
        }

        if offset == .caret and .hasFocus()
        {
            result.state |= .Focused
        }

        if .hasSelection() and offset >= .selectionStart() and offset <= .selectionEnd()
        {
            result.state |= .Selected
        }

        return result
    }

    mtd accessibleRow(row: u64, visible: bool)->Accessibility.Node
    {
        let address = row * .bytesPerRow
        var result: #returntype
        result.id     = {.Row, address}
        result.parent = GridNode
        result.name   = Format.toString(texts().ui_AccessibleRow, offsetHex(address))
        if visible
        {
            let clip = .clientRect()
            result.bounds = .localToSurface(Math.Rectangle.intersect(clip, {0, .rowTop(row), clip.width, .rowHeight}))
        }

        if result.bounds.isEmpty()
        {
            result.state = .Offscreen
        }

        return result
    }
}

impl Accessibility.ISource for GridView
{
    mtd impl snapshot()->Array!{Accessibility.Node}
    {
        var result: #returntype
        var root = Accessibility.Node{id: GridNode, parent: GridNode, name: texts().ui_Name, bounds: .localToSurface(.clientRect())}
        if .isEnabled()
        {
            root.actions = .Focus
            if .hasSelection()
            {
                root.actions |= .Copy
            }
        }

        if not .doc.fileSize
        {
            root.value = texts().ui_Empty
            if .hasFocus()
            {
                root.state = .Focused
            }

            result.add(#move root)
            return result
        }

        root.value = .hasSelection() ?
                     Format.toString(texts().ui_AccessibleSelection, offsetHex(.caret), .selectionLength(), offsetHex(.selectionStart())) :
                     Format.toString(texts().ui_AccessibleCaret, offsetHex(.caret))

        let first = Math.min(.topRow * .bytesPerRow, .doc.fileSize)
        let count = Math.min(Math.min(.visibleRows(), MaximumRows) * .bytesPerRow, .doc.fileSize - first)
        if not .doc.covers(first, count)
        {
            root.state   = .Unavailable
            root.actions &= ~.Copy
            result.add(#move root)
            return result
        }

        result.add(#move root)
        let last = first + count
        for offset in first until last
        {
            let row = offset / .bytesPerRow
            if offset % .bytesPerRow == 0
            {
                result.add(.accessibleRow(row, true))
            }

            var node = .accessibleCell(offset, row, .doc.byteAt(offset), true)
            if not node.state.has(.Offscreen) or node.state.has(.Focused)
            {
                result.add(#move node)
            }
        }

        if .hasFocus() and (.caret < first or .caret >= last)
        {
            let bytes = .doc.read(.caret, 1)
            if not bytes.isEmpty()
            {
                let row = .caret / .bytesPerRow
                result.add(.accessibleRow(row, false))
                result.add(.accessibleCell(.caret, row, bytes[0], false))
            }
        }

        return result
    }

    mtd impl perform(id: Accessibility.NodeId, action: Accessibility.Action)->bool
    {
        if .isPendingDestroy or not .isEnabled() or not .isVisible()
        {
            return false
        }

        if id == GridNode
        {
            switch action
            {
            case .Focus: .setFocus()
            case .Copy where .hasSelection() and not .doc.readFailed: .sendCommandEvent(Action.CopyBytes)
            default:     return false
            }

            return true
        }

        if id.role != .Cell or
           id.address >= .doc.fileSize or
           .doc.readFailed or
           (action != .Focus and action != .ExtendSelection)
        {
            return false
        }

        .setFocus()
        .moveCaret(id.address, action == .ExtendSelection)
        return true
    }
}
