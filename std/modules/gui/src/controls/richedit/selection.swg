#global public

using Core

private impl RichEditCtrl
{
    internal mtd isWholeSelection()->bool
    {
        if .hasSelRect or .isSelectionEmpty()
        {
            return false
        }

        var first, last: RichEditCursor
        .moveCursorStartFile(ref first)
        .moveCursorEndFile(ref last)
        let start = .selectionStart()
        let end   = .selectionEnd()
        return start.lineIndex == first.lineIndex and
               start.charPosInLine == first.charPosInLine and
               end.lineIndex == last.lineIndex and
               end.charPosInLine == last.charPosInLine
    }

    mtd selectionRectRange(lineIndex: u64, rankBeg, rankEnd: *u64)->bool
    {
        let line = unwrap .lines[lineIndex]
        let len  = line.length()

        var x  = .leftMargin()
        var rb = 0_u64
        while x < .selRectangle.x and rb < len
        {
            x  += .runeSize(line, rb, x).x
            rb += 1
        }

        // Line is not concerned
        if x < .selRectangle.x
        {
            return false
        }

        var re = rb
        while x < .selRectangle.right() and re < len
        {
            x  += .runeSize(line, re, x).x
            re += 1
        }

        deref rankBeg = rb
        deref rankEnd = re
        return true
    }

    // Whether the selection is a caret on each of several lines: a rectangle without width.
    mtd isColumnCaret()->bool => .hasSelRect and .selBeg.charPosInLine == .cursorPos.charPosInLine

    mtd computeRectangularSelection()
    {
        if not .hasSelRect
        {
            return
        }

        let size = .xGlyphSize()

        var ptBeg = .cursorDisplayPosition(.selBeg)
        var ptEnd = .cursorDisplayPosition(.cursorPos)

        if ptBeg.x > ptEnd.x
        {
            swap(ref ptBeg, ref ptEnd)
        }

        .selRectangle.x = ptBeg.x
        .selRectangle.y = Math.min(ptBeg.y, ptEnd.y) - size.y
        .selRectangle.setRight(ptEnd.x)
        .selRectangle.setBottom(Math.max(ptBeg.y, ptEnd.y))
    }
}

impl RichEditCtrl
{
    // Selects the complete document.
    mtd selectAll()
    {
        .moveCursorStartFile(ref .selBeg)
        .moveCursorEndFile(ref .cursorPos)
        .setRectangularSelection(false)
        .reportCaretMove()
    }

    // Selects whether the selection is a rectangle of columns rather than a run of text.
    mtd setRectangularSelection(selRect: bool)
    {
        .hasSelRect = selRect
    }

    // Collapses the selection at the active cursor.
    mtd clearSelection()
    {
        .selBeg = .cursorPos
        .setRectangularSelection(false)
    }

    // Selects from the anchor `start` to the caret `end`.
    mtd setSelection(start, end: RichEditCursor)
    {
        .selBeg    = start
        .cursorPos = end
        .checkSelection()
        .reportCaretMove()
    }

    // Returns whether the anchor and the caret are at the same position.
    mtd isSelectionEmpty()->bool => .selBeg.lineIndex == .cursorPos.lineIndex and .selBeg.charPosInLine == .cursorPos.charPosInLine

    // Returns the first end of the selection in document order; a rectangle answers its top-left corner.
    mtd selectionStart()->RichEditCursor
    {
        if .hasSelRect
        {
            var result: #returntype
            result.lineIndex     = Math.min(.selBeg.lineIndex, .cursorPos.lineIndex)
            result.charPosInLine = Math.min(.selBeg.charPosInLine, .cursorPos.charPosInLine)
            return result
        }

        if .selBeg.lineIndex < .cursorPos.lineIndex
        {
            return .selBeg
        }

        if .selBeg.lineIndex > .cursorPos.lineIndex
        {
            return .cursorPos
        }

        if .selBeg.charPosInLine <= .cursorPos.charPosInLine
        {
            return .selBeg
        }

        return .cursorPos
    }

    // Returns the last end of the selection in document order; a rectangle answers its bottom-right corner.
    mtd selectionEnd()->RichEditCursor
    {
        if .hasSelRect
        {
            var result: #returntype
            result.lineIndex     = Math.max(.selBeg.lineIndex, .cursorPos.lineIndex)
            result.charPosInLine = Math.max(.selBeg.charPosInLine, .cursorPos.charPosInLine)
            return result
        }

        if .selBeg.lineIndex < .cursorPos.lineIndex
        {
            return .cursorPos
        }

        if .selBeg.lineIndex > .cursorPos.lineIndex
        {
            return .selBeg
        }

        if .selBeg.charPosInLine <= .cursorPos.charPosInLine
        {
            return .cursorPos
        }

        return .selBeg
    }

    // Returns the band the editor fills behind the current selection, in surface coordinates.
    //
    // It is the rectangle the view paints, so a caller drawing over the editor — a search marker,
    // a callout — lands on the wording rather than beside it. A selection spanning several lines
    // answers the block that encloses them. The rectangle is empty when nothing is selected, and
    // it is not clipped to the viewport: a selection scrolled out of sight answers where it would
    // be, which is what lets a caller decide between following it and hiding.
    //
    // The geometry belongs here because only the control knows which of its windows draws the
    // text. Its outer view is the scrolling frame, inset by that frame's own padding and holding
    // none of the scroll; measuring against it puts every mark a padding away from the words.
    mtd selectionRect()->Math.Rectangle
    {
        var result: #returntype
        if .isSelectionEmpty()
        {
            return result
        }

        let first  = .selectionStart()
        let last   = .selectionEnd()
        let height = .xGlyphSize().y
        let start  = .cursorDisplayPosition(first)
        let end    = .cursorDisplayPosition(last)
        let view   = .edView

        if first.lineIndex == last.lineIndex
        {
            result = Math.Rectangle{start.x, start.y - height, Math.max(end.x - start.x, 2), height}
        }
        else
        {
            result = Math.Rectangle{view.clientRect().x, start.y - height, view.clientRect().width, Math.max(end.y - start.y + height, height)}
        }

        result.offset(-view.scrollPos.x, -view.scrollPos.y)
        result = view.localToSurface(result)
        return result
    }

    // Normalizes selection endpoints and refreshes selection geometry.
    mtd checkSelection()
    {
        if .lines.isEmpty()
        {
            .selBeg       = {}
            .cursorPos    = {}
            .selRectangle = {}
            return
        }

        if .selBeg.lineIndex >= .lines.count
        {
            .selBeg.lineIndex = .lines.count - 1
        }

        if .cursorPos.lineIndex >= .lines.count
        {
            .cursorPos.lineIndex = .lines.count - 1
        }

        if .firstVisibleLineView >= .lines.count or .lastVisibleLineView >= .lines.count
        {
            .firstVisibleLineView = 0
            .lastVisibleLineView  = 0
            .dirtyFirstLineView   = true
            .invalidate()
        }

        let back = unwrap .lines.back()
        if .selBeg.lineIndex == .lines.count - 1 and .selBeg.charPosInLine > back.length()
        {
            .selBeg.charPosInLine = back.length()
        }

        if .cursorPos.lineIndex == .lines.count - 1 and .cursorPos.charPosInLine > back.length()
        {
            .cursorPos.charPosInLine = back.length()
        }

        .computeRectangularSelection()
    }

    // Deletes the selected text, as one undoable step.
    mtd deleteSelection()
        where drops RichEditUndo
    {
        if .isReadOnly()
        {
            return
        }

        if .isSelectionEmpty()
        {
            return
        }

        .pushUndo()
        let begin = .selectionStart()
        let end   = .selectionEnd()
        if .hasSelRect
        {
            .computeRectangularSelection()

            var column = begin.charPosInLine
            for lineIndex in begin.lineIndex to end.lineIndex
            {
                var rankBeg, rankEnd: u64
                if .selectionRectRange(lineIndex, ref rankBeg, ref rankEnd)
                {
                    .recordDeletion({lineIndex, rankBeg}, {lineIndex, rankEnd})
                }
            }

            // The caret stays on every line of the rectangle, in a column that its two ends have.
            column = Math.min(column, .lines[.selBeg.lineIndex]!.length(), .lines[.cursorPos.lineIndex]!.length())
            .selBeg.charPosInLine    = column
            .cursorPos.charPosInLine = column
        }
        else
        {
            .recordDeletion(begin, end)
            .cursorPos = begin
            .selBeg    = begin
        }

        let changed = not .toUndo.isEmpty()
        .popUndo()
        .computeScrollY()
        if changed
        {
            .setModified(true)
        }

        .reportCaretMove()
    }

    // Deletes the selection or the rune immediately before the cursor.
    mtd deleteLeft()
        where drops RichEditUndo
    {
        if .isReadOnly()
        {
            return
        }

        .pushUndo()

        if .isSelectionEmpty()
        {
            .moveCursorLeft(ref .cursorPos)
        }
        else if .isColumnCaret() and .cursorPos.charPosInLine
        {
            .cursorPos.charPosInLine -= 1
        }

        .deleteSelection()
        .popUndo()
    }

    // Deletes the selection or the rune immediately after the cursor.
    mtd deleteRight()
        where drops RichEditUndo
    {
        if .isReadOnly() or .lines.isEmpty()
        {
            return
        }

        .pushUndo()
        if .isSelectionEmpty()
        {
            .moveCursorRight(ref .selBeg)
        }
        else if .isColumnCaret() and .selBeg.charPosInLine < .lines[.selBeg.lineIndex]!.length()
        {
            .selBeg.charPosInLine += 1
        }

        .deleteSelection()
        .popUndo()
    }

    // Deletes the selection or the word immediately before the cursor.
    mtd deleteWordLeft()
        where ends .undoMgr
        where drops RichEditUndo
    {
        if .isReadOnly()
        {
            return
        }

        .pushUndo()
        if .isSelectionEmpty() or .isColumnCaret()
        {
            .clearSelection()
            .moveCursorWordLeft(ref .cursorPos)
        }

        .deleteSelection()
        .clearSelection()
        .popUndo()
    }

    // Deletes the selection or the word immediately after the cursor.
    mtd deleteWordRight()
        where ends .undoMgr
        where drops RichEditUndo
    {
        if .isReadOnly()
        {
            return
        }

        .pushUndo()
        if .isSelectionEmpty() or .isColumnCaret()
        {
            .clearSelection()
            .moveCursorWordRight(ref .cursorPos, true)
        }

        .deleteSelection()
        .clearSelection()
        .popUndo()
    }

    private mtd registerClipboardFormat()
    {
        .clipFormat = catch Clipboard.registerFormat("std.richedit.style") orelse 0
    }

    // Copies the selected text to the active clipboard backend.
    mtd copyToClipboard()
    {
        if .isSelectionEmpty()
        {
            return
        }

        let res = .selectionData()

        .registerClipboardFormat()
        if .clipFormat
        {
            Clipboard.addTypedData(.clipFormat, null, res.styles.toSlice())
        }

        let txt = Utf8.fromUnicode(res.text.toSlice())
        Clipboard.addString(txt)
    }

    // Replaces the selection with text from the active clipboard backend.
    mtd pasteFromClipboard()
        where ends .undoMgr
        where drops RichEditUndo
    {
        let txt = Clipboard.getString()
        .registerClipboardFormat()

        .pushUndo()
        .deleteSelection()

        // The styles are used only with the text they were copied with, one for each rune.
        var txtStyles: Array!{u8}
        if .clipFormat and Clipboard.hasFormat(.clipFormat)
        {
            txtStyles = Clipboard.getTypedData(.clipFormat, null)
        }

        if not txtStyles.isEmpty() and txtStyles.count == Utf8.countRunes(txt)
        {
            .insertText(txt, txtStyles)
        }
        else
        {
            .insertText(txt)
        }

        .popUndo()
        .forceCaretVisible = true
    }

    // Deletes every selected logical line, or the cursor line when no selection exists.
    mtd deleteLine()
        where drops RichEditUndo
    {
        if .isReadOnly() or .lines.isEmpty()
        {
            return
        }

        .pushUndo()
        var beg = .selectionStart()
        var end = .selectionEnd()
        if end.charPosInLine == 0 and beg.lineIndex != end.lineIndex
        {
            .moveCursorLeft(ref end)
        }

        beg.charPosInLine = 0
        end.charPosInLine = .lines[end.lineIndex]!.length()
        .setRectangularSelection(false)
        .selBeg    = beg
        .cursorPos = end
        .moveCursorRight(ref .cursorPos)
        .copyToClipboard()
        .deleteSelection()
        .popUndo()
    }

    // Selects the word containing the active cursor.
    mtd selectWord()
    {
        defer .reportCaretMove()
        if .lines.isEmpty()
        {
            return
        }

        let line = unwrap .lines[.cursorPos.lineIndex]
        let len  = line.length()
        if not len
        {
            return
        }

        if .cursorPos.charPosInLine == len
        {
            .cursorPos.charPosInLine -= 1
        }

        let cp = .cursorPos.charPosInLine ? line.chars[.cursorPos.charPosInLine - 1] : 0_rune
        let c  = .cursorPos.charPosInLine == len ? 0_rune : line.chars[.cursorPos.charPosInLine]
        let cn = .cursorPos.charPosInLine != len - 1 ? line.chars[.cursorPos.charPosInLine + 1] : 0_rune

        if Unicode.isSpace(c) and
           not Unicode.isSpace(cp) and
           not Unicode.isSpace(cn) and
           .cursorPos.charPosInLine
        {
            .cursorPos.charPosInLine -= 1
        }

        .selBeg = .cursorPos

        // Blanks
        if Unicode.isSpace(line.chars[.selBeg.charPosInLine])
        {
            while .selBeg.charPosInLine and Unicode.isSpace(line.chars[.selBeg.charPosInLine - 1])
            {
                .selBeg.charPosInLine -= 1
            }

            while .cursorPos.charPosInLine < len and Unicode.isSpace(line.chars[.cursorPos.charPosInLine])
            {
                .cursorPos.charPosInLine += 1
            }

            return
        }

        // A word
        if isWord(line.chars[.cursorPos.charPosInLine])
        {
            while .selBeg.charPosInLine and isWord(line.chars[.selBeg.charPosInLine - 1])
            {
                .selBeg.charPosInLine -= 1
            }

            while .cursorPos.charPosInLine < len and isWord(line.chars[.cursorPos.charPosInLine])
            {
                .cursorPos.charPosInLine += 1
            }

            return
        }

        // Nothing
        if not zapWordChar(line.chars[.selBeg.charPosInLine])
        {
            if .selBeg.charPosInLine == len
            {
                .selBeg.charPosInLine -= 1
            }
            else
            {
                .cursorPos.charPosInLine += 1
            }

            return
        }

        while .selBeg.charPosInLine and zapWordChar(line.chars[.selBeg.charPosInLine - 1])
        {
            .selBeg.charPosInLine -= 1
        }

        while .cursorPos.charPosInLine < len and zapWordChar(line.chars[.cursorPos.charPosInLine])
        {
            .cursorPos.charPosInLine += 1
        }
    }

    // Scrolls the viewport upward by one logical line.
    mtd scrollLineUp()
    {
        let pt   = .scrollWnd.scrollPosition()
        let size = .xGlyphSize()

        var sy = (pt.y / size.y) * size.y
        sy -= size.y

        .scrollWnd.setScrollPos(pt.x, sy)
        sy = .scrollWnd.scrollPosition().y

        let clientRect = .edView.clientRect()
        var pos        = .caretRect(.cursorPos)
        while pos.bottom() > sy + clientRect.height
        {
            if not .moveCursorUp(ref .cursorPos)
            {
                break
            }

            .clearSelection()
            pos = .caretRect(.cursorPos)
        }
    }

    // Scrolls the viewport downward by one logical line.
    mtd scrollLineDown()
    {
        let pt   = .scrollWnd.scrollPosition()
        let size = .xGlyphSize()

        var sy = (pt.y / size.y) * size.y
        sy += size.y

        .scrollWnd.setScrollPos(pt.x, sy)
        sy = .scrollWnd.scrollPosition().y

        var pos = .caretRect(.cursorPos)
        while pos.y < sy
        {
            if not .moveCursorDown(ref .cursorPos)
            {
                break
            }

            .clearSelection()
            pos = .caretRect(.cursorPos)
        }
    }
}
