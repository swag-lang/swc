#global public

using Core, Pixel

// Identifies one rune position in a [[Gui.RichEditCtrl]] document.
//
// A cursor addresses a display line: with word wrap, one authored line spans several of them.
// Use [[Gui.RichEditCtrl.cursorFromLogicalPosition]] to convert an authored position.
struct RichEditCursor
{
    public
    {
        lineIndex:     u64     // Zero-based display line.
        charPosInLine: u64     // Rune offset within that line.
    }
}

// Frames one rune of the text, such as a delimiter and the one it pairs with.
struct RichEditTextMark
{
    public
    {
        cursor: RichEditCursor     // The framed rune.
        color:  Color     // Color of the frame.
    }
}

impl RichEditCtrl
{
    // Returns the zero-based logical line containing the caret, ignoring wrapped continuations.
    mtd cursorLogicalLineIndex()->u64 => .logicalPositionFromCursor(.cursorPos).lineIndex

    // Returns the zero-based rune offset of the caret within its logical line.
    //
    // Counts runes in wrapped continuations before the caret.
    mtd cursorLogicalCharPos()->u64 => .logicalPositionFromCursor(.cursorPos).charPosInLine

    // Returns the zero-based line the author wrote and the rune offset in it for `cp`.
    //
    // It is the inverse of [[Gui.RichEditCtrl.cursorFromLogicalPosition]]: the result names the
    // same place after word wrap reflows the text.
    mtd logicalPositionFromCursor(cp: RichEditCursor)->{ lineIndex, charPosInLine: u64 }
    {
        var result: #returntype
        for index in 1 until cp.lineIndex + 1 where not .lines[index]!.wordWrap
        {
            result.lineIndex += 1
        }

        result.charPosInLine = cp.charPosInLine
        var index = cp.lineIndex
        while index > 0 and .lines[index]!.wordWrap
        {
            index -= 1
            result.charPosInLine += .lines[index]!.length()
        }

        return result
    }

    // Returns the draw metrics of the face the style index `styleIdx` selects.
    mtd computeTextDrawInfo(styleIdx: RichEditStyleRef)->TextDrawInfo
    {
        let fontR = .font().getFont(.styles[styleIdx].fontMode)
        if fontR
        {
            return Painter.computeTextDrawInfo(nnFont(fontR), 1.0, .deviceScale())
        }

        return {}
    }

    // Returns the height of one display line in logical pixels, line spacing included.
    mtd lineHeight()->f32
    {
        let fontR = .font().getFont(.styles[0].fontMode)
        if not fontR
        {
            return 0
        }

        let font = nnFont(fontR)
        return Math.max(font.height + .lineSpacing, 1.0)
    }

    // Advances the cached horizontal position by one rune.
    mtd advanceRuneX(line: maybe *RichEditLine, i: u64, x: f32, searchSystemFallback = true)->f32
    {
        if not line
        {
            return x
        }

        if line.chars[i] == '\t'
        {
            let provisional = searchSystemFallback ? null : ref line.provisionalWrap
            return x + .tabAdvance(cast(s32, x), searchSystemFallback: searchSystemFallback, provisional: provisional)
        }

        let styleIdx   = line.styles[i]
        let info       = .computeTextDrawInfo(styleIdx)
        let drawFont   = info.drawFont.resolveRune(line.chars[i], searchSystemFallback)
        let glyphIndex = drawFont.glyphIndex(line.chars[i])
        let desc       = drawFont.getGlyphDescByIndex(glyphIndex)
        if not searchSystemFallback and not glyphIndex
        {
            line.provisionalWrap = true
        }

        let hasPrevRune = i and line.chars[i - 1] != '\t' and line.styles[i - 1] == styleIdx

        var offsetX = 0_f32
        if hasPrevRune and info.drawFont.resolveRune(line.chars[i - 1], searchSystemFallback) == drawFont
        {
            let prevGlyphIndex = drawFont.glyphIndex(line.chars[i - 1])
            offsetX = drawFont.kerning(prevGlyphIndex, glyphIndex)
        }

        return Painter.advanceTextX(x, offsetX, desc.advanceX, info).rightX
    }

    // Returns the advance of rune `i` of `line` drawn from `x`, and the line height.
    mtd runeSize(line: maybe *RichEditLine, i: u64, x: f32)->Math.Point
    {
        var size: #returntype
        size.x = .advanceRuneX(line, i, x) - x
        size.y = .lineHeight()
        return size
    }

    // Returns the cursor for a position expressed in the lines the author wrote.
    //
    // A cursor addresses a display line, and word wrap turns one authored line into several of
    // them, so a caller that knows a place as "line N of the text, rune M" — a search result, a
    // diagnostic, a bookmark — cannot use that pair directly: with wrapping on it lands on
    // whichever display line happens to carry the same index, which is a different sentence
    // further up the document. Converting here walks the display lines, counting only the ones
    // that start an authored line and then spending the rune offset across its continuations.
    //
    // A line index past the end answers the end of the document, and a rune offset past the end
    // of its line answers that line's end.
    mtd cursorFromLogicalPosition(lineIndex, charPosInLine: u64)->RichEditCursor
    {
        var result: #returntype
        if .lines.isEmpty()
        {
            return result
        }

        var index    = Swag.U64.Max
        var authored = 0_u64
        for i in .lines.count where not .lines[i]!.wordWrap
        {
            if authored == lineIndex
            {
                index = i
                break
            }

            authored += 1
        }

        if index == Swag.U64.Max
        {
            result.lineIndex     = .lines.count - 1
            result.charPosInLine = .lines[result.lineIndex]!.length()
            return result
        }

        // Wrapping moves runes between display lines without adding or dropping any, so the
        // authored line is exactly its display lines end to end.
        var remaining = charPosInLine
        while remaining >= .lines[index]!.length() and
              index + 1 < .lines.count and
              .lines[index + 1]!.wordWrap
        {
            remaining -= .lines[index]!.length()
            index     += 1
        }

        result.lineIndex     = index
        result.charPosInLine = Math.min(remaining, .lines[index]!.length())
        return result
    }

    // Returns where `cp` is drawn in the text view: its left edge, and the bottom of its line.
    mtd cursorDisplayPosition(cp: RichEditCursor)->Math.Point
    {
        var result: #returntype
        result.x = .leftMargin()
        result.y = .lineHeight()
        if .lines.isEmpty()
        {
            return result
        }

        let lineIndex = Math.min(cp.lineIndex, .lines.count - 1)
        let line      = unwrap .lines[lineIndex]
        result.y = line.drawingRect.bottom()

        for i in Math.min(cp.charPosInLine, line.length())
        {
            result.x = .advanceRuneX(line, i, result.x)
        }

        return result
    }

    // Returns the distance from `x` to the next tab stop, in logical pixels.
    //
    // When `numBlanks` is not null, it receives how many space advances `x` lies past the previous stop.
    mtd tabAdvance(x: s32, numBlanks: maybe *s32 = null, searchSystemFallback = true, provisional: maybe *bool = null)->s32
    {
        let of         = cast(s32, (x - .leftMargin()))
        let font       = nnFont(.font().getFont(.styles[0].fontMode))
        let spaceFont  = font.resolveRune(' ', searchSystemFallback)
        let spaceIndex = spaceFont.glyphIndex(' ')
        if provisional and not spaceIndex
        {
            deref provisional = true
        }

        let space      = spaceFont.getGlyphDescByIndex(spaceIndex)
        let advance    = space.advanceX * font.scale()
        let spaceWidth = advance > 0 ? advance : Math.max(cast(f32, font.size) * 0.25, 1)
        let sx         = Math.max(cast(s32, (spaceWidth * .effectiveTabSize())), 1)

        var tab = (of / sx) * sx
        tab = of - tab
        if numBlanks
        {
            deref numBlanks = cast(s32, (tab / spaceWidth))
        }

        tab = sx - tab
        return tab
    }

    // Returns the width of the letter X in the default face, and the line height.
    mtd xGlyphSize()->Math.Point
    {
        let fontR = .font().getFont(.styles[0].fontMode)
        if not fontR
        {
            return {}
        }

        let font   = nnFont(fontR)
        var result = Painter.measureRune('X', font)
        result.y = .lineHeight()
        return result
    }

    // Returns the rectangle the caret is drawn in at `cp`: a bar, or an underline in overwrite mode.
    mtd caretRect(cp: RichEditCursor)->Math.Rectangle
    {
        let font = .font().getFont(.styles[0].fontMode)
        if not font
        {
            return {}
        }

        let pt       = .cursorDisplayPosition(cp)
        let top      = pt.y - .lineHeight()
        let baseline = top + font.ascent
        let bottom   = Math.min(pt.y, baseline - font.descent)
        if .overwriteMode
        {
            return {pt.x, bottom - 2, .xGlyphSize().x, 2}
        }

        let capTop = Math.max(top, baseline - font.capHeight)
        return {pt.x, capTop, 1, Math.max(bottom - capTop, 1)}
    }

    internal mtd ensureCaretIsVisibleInternal(center: bool)
    {
        .checkSelection()
        .ensureCursorOrSelectionIsVisible(.cursorPos, center, .forceSelectionVisible)
        .invalidate()
    }

    // Scrolls just enough to reveal the active caret.
    mtd ensureCaretIsVisible(center = false)
    {
        .forceCaretVisible       = true
        .forceCaretVisibleCenter = center
        .forceSelectionVisible   = false
        .ensureCaretIsVisibleInternal(center)
    }

    // Scrolls to reveal a selection on one display line, optionally centering the caret vertically.
    //
    // An overflowing selection starts at the left text edge. Selections spanning display lines
    // follow the active caret.
    mtd ensureSelectionIsVisible(center = false)
    {
        .forceCaretVisible       = true
        .forceCaretVisibleCenter = center
        .forceSelectionVisible   = true
        .ensureCaretIsVisibleInternal(center)
    }

    // Scrolls to reveal a cursor, optionally centering it in the viewport.
    mtd ensureCursorIsVisible(cp: RichEditCursor, center: bool)
    {
        .ensureCursorOrSelectionIsVisible(cp, center, false)
    }

    private mtd ensureCursorOrSelectionIsVisible(cp: RichEditCursor, center, includeSelection: bool)
    {
        let size   = .xGlyphSize()
        let decalx = size.x * 10

        let clientRect = .edView.clientRect()

        let pos = .cursorDisplayPosition(cp)
        var sx  = .edView.scrollPos.x
        var sy  = .edView.scrollPos.y

        if includeSelection and not .isSelectionEmpty() and .selBeg.lineIndex == cp.lineIndex
        {
            let anchor = .cursorDisplayPosition(.selBeg).x
            let left   = Math.min(anchor, pos.x) - .leftMargin()
            let right  = Math.max(anchor, pos.x) - clientRect.width + .rightMargin()
            sx = Math.min(Math.max(sx, right), left)
        }
        else if pos.x < sx + .leftMargin()
        {
            sx = pos.x - decalx
        }
        else if pos.x + size.x > sx + clientRect.width - .rightMargin()
        {
            sx = pos.x + decalx - clientRect.width + .rightMargin()
        }

        // Need to change vertical scroll
        if pos.y - size.y < sy
        {
            sy = pos.y - size.y
            if center
            {
                sy -= clientRect.height / 2
            }
        }
        else if pos.y > sy + clientRect.height
        {
            sy = pos.y - clientRect.height
            if center
            {
                sy += clientRect.height / 2
            }
        }

        if sy != .edView.scrollPos.y
        {
            .dirtyFirstLineView = true
        }

        .scrollWnd.setScrollPos(sx, sy)
    }

    // Returns the cursor closest to `pt`, a point of the text view, skipping lines a fold hides.
    mtd cursorAt(pt: Math.Point)->RichEditCursor
    {
        var cp: #returntype
        if .lines.isEmpty()
        {
            return cp
        }

        var found = false

        // Before the first visible line
        if pt.y < .lines[0]!.drawingRect.y
        {
            cp.lineIndex     = 0
            cp.charPosInLine = 0
            found            = true
        }
        else
        {
            for entry, i in .lines
            {
                let line = unwrap entry
                var rect = line.drawingRect
                if pt.y < rect.y or pt.y >= rect.bottom()
                {
                    continue
                }

                // Before the first character
                let count = line.length()
                if pt.x < rect.x or not count
                {
                    found            = true
                    cp.lineIndex     = i
                    cp.charPosInLine = 0
                    break
                }

                if count
                {
                    for j in count
                    {
                        let size = .runeSize(line, j, rect.x)
                        rect.width = size.x
                        if rect.contains(pt)
                        {
                            cp.lineIndex     = i
                            cp.charPosInLine = j
                            if pt.x >= rect.horzCenter()
                            {
                                cp.charPosInLine += 1
                            }

                            found = true
                            break
                        }

                        rect.x = rect.right()
                    }
                }

                if found
                {
                    break
                }

                // At the end of line
                if pt.x >= rect.x
                {
                    cp.lineIndex     = i
                    cp.charPosInLine = count
                    found            = true
                    break
                }
            }
        }

        // At the end of file
        if not found
        {
            cp.lineIndex     = .lines.count - 1
            cp.charPosInLine = .lines[cp.lineIndex]!.length()
        }

        // Check visibility
        if not .lines[cp.lineIndex]!.isVisible()
        {
            .moveCursorDown(ref cp)
        }

        if not .lines[cp.lineIndex]!.isVisible()
        {
            .moveCursorUp(ref cp)
        }

        return cp
    }

    // Moves the caret to `cp` without changing the selection anchor.
    mtd setCursorPos(cp: RichEditCursor)
    {
        .cursorPos = cp
        .reportCaretMove()
    }

    // Moves a cursor one rune to the left and reports whether it changed.
    #[Swag.Discardable]
    mtd moveCursorLeft(cp: *RichEditCursor)->bool
    {
        if cp.charPosInLine == 0
        {
            let prev = .previousVisibleLine(cp.lineIndex)
            if prev == cp.lineIndex
            {
                return false
            }

            cp.lineIndex     = prev
            cp.charPosInLine = .lines[prev]!.length()
        }
        else
        {
            cp.charPosInLine -= 1
        }

        return true
    }

    // Moves a cursor one rune to the right and reports whether it changed.
    #[Swag.Discardable]
    mtd moveCursorRight(cp: *RichEditCursor)->bool
    {
        if .lines.isEmpty()
        {
            return false
        }

        if cp.charPosInLine == .lines[cp.lineIndex]!.length()
        {
            let next = .nextVisibleLine(cp.lineIndex)
            if next == cp.lineIndex
            {
                return false
            }

            cp.lineIndex     = next
            cp.charPosInLine = 0
        }
        else
        {
            cp.charPosInLine += 1
        }

        return true
    }

    // Moves a cursor to the closest position on the preceding visual line.
    #[Swag.Discardable]
    mtd moveCursorUp(cp: *RichEditCursor)->bool
    {
        if .lines.isEmpty()
        {
            return false
        }

        let pt = .cursorDisplayPosition(cp)
        return .moveCursorUp(cp, pt)
    }

    // Moves a cursor to the closest position on the following visual line.
    #[Swag.Discardable]
    private mtd moveCursorUp(cp: *RichEditCursor, posPrev: Math.Point)->bool
    {
        let prev = .previousVisibleLine(cp.lineIndex)
        if prev == cp.lineIndex
        {
            return false
        }

        cp.lineIndex = prev
        var line = unwrap .lines[cp.lineIndex]
        cp.charPosInLine = Math.min(line.length(), cp.charPosInLine)
        var posNew = .cursorDisplayPosition(cp)

        if posPrev.x == posNew.x
        {
            return true
        }

        if posNew.x < posPrev.x
        {
            while posNew.x < posPrev.x and cp.charPosInLine < line.length()
            {
                posNew.x         += .runeSize(line, cp.charPosInLine, posNew.x).x
                cp.charPosInLine += 1
            }
        }
        else
        {
            line = unwrap .lines[cp.lineIndex]
            while posNew.x > posPrev.x and cp.charPosInLine
            {
                cp.charPosInLine -= 1
                posNew.x         -= .runeSize(line, cp.charPosInLine, posNew.x).x
            }
        }

        return true
    }

    // Moves a cursor to the closest position on the following visual line.
    #[Swag.Discardable]
    mtd moveCursorDown(cp: *RichEditCursor)->bool
    {
        if .lines.isEmpty()
        {
            return false
        }

        let pt = .cursorDisplayPosition(cp)
        return .moveCursorDown(cp, pt)
    }

    #[Swag.Discardable]
    private mtd moveCursorDown(cp: *RichEditCursor, posPrev: Math.Point)->bool
    {
        let next = .nextVisibleLine(cp.lineIndex)
        if next == cp.lineIndex
        {
            return false
        }

        cp.lineIndex = next
        var line = unwrap .lines[cp.lineIndex]
        cp.charPosInLine = Math.min(line.length(), cp.charPosInLine)
        var posNew = .cursorDisplayPosition(cp)

        if posPrev.x == posNew.x
        {
            return true
        }

        if posNew.x < posPrev.x
        {
            while posNew.x < posPrev.x and cp.charPosInLine < line.length()
            {
                posNew.x         += .runeSize(line, cp.charPosInLine, posNew.x).x
                cp.charPosInLine += 1
            }
        }
        else
        {
            line = unwrap .lines[cp.lineIndex]
            while posNew.x > posPrev.x and cp.charPosInLine
            {
                cp.charPosInLine -= 1
                posNew.x         -= .runeSize(line, cp.charPosInLine, posNew.x).x
            }
        }

        return true
    }

    // Moves a cursor to the start of its logical line.
    mtd moveCursorStartLine(cp: *RichEditCursor)
    {
        if .lines.isEmpty()
        {
            return
        }

        var index = cp.lineIndex
        while index > 0 and .lines[index]!.wordWrap
        {
            index -= 1
        }

        var firstBlank = not cp.charPosInLine
        if cp.charPosInLine
        {
            firstBlank = false
            var scanIndex = cp.lineIndex
            var scanPos   = cp.charPosInLine
            while true
            {
                let scanLine = unwrap .lines[scanIndex]
                while scanPos
                {
                    scanPos -= 1
                    if not Unicode.isSpace(scanLine.chars[scanPos])
                    {
                        firstBlank = true
                        break
                    }
                }

                if firstBlank or scanIndex == index
                {
                    break
                }

                scanIndex -= 1
                scanPos   = .lines[scanIndex]!.length()
            }
        }

        cp.lineIndex     = index
        cp.charPosInLine = 0
        if firstBlank
        {
            let line = unwrap .lines[index]
            while cp.charPosInLine < line.length() and Unicode.isSpace(line.chars[cp.charPosInLine])
            {
                cp.charPosInLine += 1
            }
        }
    }

    // Moves a cursor to the end of its logical line.
    mtd moveCursorEndLine(cp: *RichEditCursor)
    {
        if .lines.isEmpty()
        {
            return
        }

        while cp.lineIndex + 1 < .lines.count and .lines[cp.lineIndex + 1]!.wordWrap
        {
            cp.lineIndex += 1
        }

        cp.charPosInLine = .lines[cp.lineIndex]!.length()
    }

    // Moves a cursor to the start of the document.
    mtd moveCursorStartFile(cp: *RichEditCursor)
    {
        cp.lineIndex     = .firstVisibleLine()
        cp.charPosInLine = 0
    }

    // Moves a cursor to the end of the document.
    mtd moveCursorEndFile(cp: *RichEditCursor)
    {
        if .lines.isEmpty()
        {
            cp.lineIndex, cp.charPosInLine = 0
            return
        }

        cp.lineIndex     = .lastVisibleLine()
        cp.charPosInLine = .lines[cp.lineIndex]!.length()
    }

    // Moves a cursor upward by one viewport page.
    mtd moveCursorPageUp(cp: *RichEditCursor)
    {
        if .lines.isEmpty()
        {
            return
        }

        let client = .edView.clientRect()
        var count  = cast(s64, (client.height / .xGlyphSize().y))
        while count
        {
            if cp.lineIndex == 0
            {
                break
            }

            .moveCursorUp(cp)
            count -= 1
        }
    }

    // Moves a cursor downward by one viewport page.
    mtd moveCursorPageDown(cp: *RichEditCursor)
    {
        if .lines.isEmpty()
        {
            return
        }

        let client = .edView.clientRect()
        var count  = cast(s64, (client.height / .xGlyphSize().y))
        while count
        {
            if cp.lineIndex == .lines.count - 1
            {
                break
            }

            .moveCursorDown(cp)
            count -= 1
        }
    }

    // Moves a cursor to the preceding word boundary.
    mtd moveCursorWordLeft(cp: *RichEditCursor)
    {
        if .lines.isEmpty()
        {
            return
        }

        var line = unwrap .lines[cp.lineIndex]
        if cp.charPosInLine == 0
        {
            .moveCursorLeft(cp)
            return
        }

        if Unicode.isSpace(line.chars[cp.charPosInLine - 1])
        {
            if not .moveCursorLeft(cp)
            {
                return
            }

            line = unwrap .lines[cp.lineIndex]
            while cp.charPosInLine != 0 and Unicode.isSpace(line.chars[cp.charPosInLine - 1])
            {
                if not .moveCursorLeft(cp)
                {
                    return
                }

                line = unwrap .lines[cp.lineIndex]
            }

            if not cp.charPosInLine
            {
                return
            }
        }

        if isWord(line.chars[cp.charPosInLine - 1])
        {
            while cp.charPosInLine != 0 and isWord(line.chars[cp.charPosInLine - 1])
            {
                if not .moveCursorLeft(cp)
                {
                    return
                }

                line = unwrap .lines[cp.lineIndex]
            }
        }
        else if zapWordChar(line.chars[cp.charPosInLine - 1])
        {
            while cp.charPosInLine != 0 and zapWordChar(line.chars[cp.charPosInLine - 1])
            {
                if not .moveCursorLeft(cp)
                {
                    return
                }

                line = unwrap .lines[cp.lineIndex]
            }
        }
        else
        {
            .moveCursorLeft(cp)
        }
    }

    // Moves a cursor to the following word boundary, optionally including trailing space.
    mtd moveCursorWordRight(cp: *RichEditCursor, withSpace: bool)
    {
        if .lines.isEmpty()
        {
            return
        }

        var line = unwrap .lines[cp.lineIndex]
        if cp.charPosInLine == line.length() or Unicode.isSpace(line.chars[cp.charPosInLine])
        {
            if not .moveCursorRight(cp)
            {
                return
            }

            line = unwrap .lines[cp.lineIndex]
            while cp.charPosInLine != line.length() and Unicode.isSpace(line.chars[cp.charPosInLine])
            {
                if not .moveCursorRight(cp)
                {
                    return
                }

                line = unwrap .lines[cp.lineIndex]
            }
        }
        else if isWord(line.chars[cp.charPosInLine])
        {
            while cp.charPosInLine != line.length() and isWord(line.chars[cp.charPosInLine])
            {
                if not .moveCursorRight(cp)
                {
                    return
                }

                line = unwrap .lines[cp.lineIndex]
            }

            if withSpace
            {
                while cp.charPosInLine != line.length() and Unicode.isSpace(line.chars[cp.charPosInLine])
                {
                    if not .moveCursorRight(cp)
                    {
                        return
                    }

                    line = unwrap .lines[cp.lineIndex]
                }
            }
        }
        else if zapWordChar(line.chars[cp.charPosInLine])
        {
            while cp.charPosInLine != line.length() and zapWordChar(line.chars[cp.charPosInLine])
            {
                if not .moveCursorRight(cp)
                {
                    return
                }

                line = unwrap .lines[cp.lineIndex]
            }

            while cp.charPosInLine != line.length() and Unicode.isSpace(line.chars[cp.charPosInLine])
            {
                if not .moveCursorRight(cp)
                {
                    return
                }

                line = unwrap .lines[cp.lineIndex]
            }
        }
        else
        {
            .moveCursorRight(cp)
        }
    }
}
