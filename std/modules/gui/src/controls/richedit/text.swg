using Core, Pixel

impl RichEditCtrl
{
    // Returns the selected text and its styles. A rectangle gives one line for each line it spans.
    mtd selectionData()->struct { text: Array!{rune}, styles: Array!{u8} }
    {
        var result: #returntype

        let start = .selectionStart()
        let end   = .selectionEnd()
        if not .hasSelRect or .lines.isEmpty()
        {
            let range = .textRangeData(start, end)
            return {range.text, range.styles}
        }

        .computeRectangularSelection()
        for lineIndex in start.lineIndex to end.lineIndex
        {
            var rankBeg, rankEnd: u64
            if .selectionRectRange(lineIndex, ref rankBeg, ref rankEnd)
            {
                let line = unwrap .lines[lineIndex]
                result.text.add(line.chars.toSlice()[rankBeg until rankEnd])
                result.styles.add(line.styles.toSlice()[rankBeg until rankEnd])
            }

            result.text.add('\n')
            result.styles.add(0)
        }

        return result
    }

    mtd textRangeData(start, end: RichEditCursor)->struct { text: Array!{rune}, styles: Array!{u8} }
    {
        var result: #returntype

        // An empty document (no line) has no text to extract.
        if .lines.isEmpty()
        {
            return result
        }

        // First line
        var line  = unwrap .lines[start.lineIndex]
        var count = line.length()
        if count
        {
            let pchar  = line.chars.storage()
            let pstyle = line.styles.storage()
            if start.lineIndex == end.lineIndex
            {
                count = end.charPosInLine
            }

            for var i = start.charPosInLine; i < count; i += 1
            {
                result.text.add(pchar[i])
                result.styles.add(pstyle[i])
            }
        }

        if start.lineIndex != end.lineIndex and not .lines[start.lineIndex + 1]!.wordWrap
        {
            result.text.add('\n')
            result.styles.add(0)
        }

        // Inside lines
        if end.lineIndex > start.lineIndex + 1
        {
            // Pre allocate string to optimize append
            count = 0
            for var i = start.lineIndex + 1; i < end.lineIndex; i += 1
            {
                count += .lines[i]!.length()
            }

            result.text.reserve(result.text.count + count)
            result.styles.reserve(result.styles.count + count)

            for var i = start.lineIndex + 1; i < end.lineIndex; i += 1
            {
                result.text.add(.lines[i]!.chars.toSlice())
                result.styles.add(.lines[i]!.styles.toSlice())
                if not .lines[i + 1]!.wordWrap
                {
                    result.text.add('\n')
                    result.styles.add(0)
                }
            }
        }

        // Last line
        if start.lineIndex != end.lineIndex
        {
            line  = unwrap .lines[end.lineIndex]
            count = line.length()
            if count
            {
                let pchar  = line.chars.storage()
                let pstyle = line.styles.storage()
                for i in end.charPosInLine
                {
                    result.text.add(pchar[i])
                    result.styles.add(pstyle[i])
                }
            }
        }

        return result
    }

    mtd joinWrappedLines(lineIndex: u64)
        where ends .freeLines
    {
        // Make one single line with current wrapped lines
        var i       = lineIndex + 1
        let dstLine = unwrap .lines[lineIndex]
        while i < .lines.count
        {
            let srcLine = unwrap .lines[i]
            if not srcLine.wordWrap
            {
                break
            }

            if .cursorPos.lineIndex == i
            {
                .cursorPos.lineIndex     = lineIndex
                .cursorPos.charPosInLine += dstLine.chars.count
            }

            if .selBeg.lineIndex == i
            {
                .selBeg.lineIndex     = lineIndex
                .selBeg.charPosInLine += dstLine.chars.count
            }

            dstLine.chars.add(srcLine.chars.toSlice())
            dstLine.styles.add(srcLine.styles.toSlice())
            i += 1
        }

        // A cursor below the joined block keeps the place it points at: the display lines removed
        // above it move it up by as many. Without this a selection revealed on a later line drifts
        // toward the top of the document every time a line above it stops being wrapped.
        let removed = i - lineIndex - 1
        if removed
        {
            if .cursorPos.lineIndex >= i
            {
                .cursorPos.lineIndex -= removed
            }

            if .selBeg.lineIndex >= i
            {
                .selBeg.lineIndex -= removed
            }
        }

        // Remove current wrapped lines
        while i != lineIndex + 1
        {
            .deleteLine(lineIndex + 1)
            i -= 1
        }
    }

    mtd wrap(lineIndex: u64, searchSystemFallback: bool)
    {
        let line = unwrap .lines[lineIndex]
        line.provisionalWrap = false
        if not .flags.has(.WordWrap)
        {
            return
        }

        if not .font().getFont(.styles[0].fontMode)
        {
            return
        }

        let right = .scrollWnd.paddedClientRect().width - .rightMargin()
        var cuts: Array!{u64}
        var start, i, wordEnd: u64
        var x     = .leftMargin()

        // Advance once per rune instead of shaping every growing prefix. A word longer than
        // the viewport also needs a cut, including input interpreted with the wrong encoding.
        while i < line.length()
        {
            var next = .advanceRuneX(line, i, x, searchSystemFallback)
            if i == start and start and line.chars[i] != '\t'
            {
                // A new display line has no preceding glyph to kern against.
                let info  = .computeTextDrawInfo(line.styles[i])
                let font  = info.drawFont.resolveRune(line.chars[i], searchSystemFallback)
                let glyph = font.getGlyphMetrics(font.glyphIndex(line.chars[i]))
                next = Painter.advanceTextX(x, 0, glyph.advanceX, info).rightX
            }

            if next > right and i > start
            {
                let cut = wordEnd > start ? wordEnd : i
                cuts.add(cut)
                start   = cut
                i       = cut
                wordEnd = cut
                x       = .leftMargin()
                continue
            }

            x = next
            i += 1
            if not Unicode.isLetterOrDigit(line.chars[i - 1])
            {
                wordEnd = i
            }
        }

        // Split from the end so every rune is copied once, even for a single huge logical line.
        var end = line.length()
        for cut in cuts.reversed()
        {
            // A cursor below the line being split keeps the place it points at, one display
            // line further down; one on the split line follows the runes it sits among.
            // Leaving the first case out is what made a search reveal land on whatever
            // sentence happened to carry the same index once a line above it wrapped.
            if .cursorPos.lineIndex > lineIndex
            {
                .cursorPos.lineIndex += 1
            }
            else if .cursorPos.lineIndex == lineIndex and .cursorPos.charPosInLine >= cut
            {
                .cursorPos.lineIndex     += 1
                .cursorPos.charPosInLine -= cut
            }

            if .selBeg.lineIndex > lineIndex
            {
                .selBeg.lineIndex += 1
            }
            else if .selBeg.lineIndex == lineIndex and .selBeg.charPosInLine >= cut
            {
                .selBeg.lineIndex     += 1
                .selBeg.charPosInLine -= cut
            }

            with let nextLine = .newLine(lineIndex + 1)
            {
                .wordWrap        = true
                .provisionalWrap = line.provisionalWrap
                .chars.add(line.chars.toSlice()[cut until end])
                .styles.add(line.styles.toSlice()[cut until end])
                .dirtyStyle       = false
                .lexerEndingState = line.lexerEndingState
                .lexerCptCmt      = line.lexerCptCmt
            }

            end = cut
        }

        line.chars.resize(end)
        line.styles.resize(end)
    }

    mtd insertRunePrivate(cp: *RichEditCursor, c: rune, txtStyle: RichEditStyleRef)
        where ends .lines
    {
        if c == '\r'
        {
            return
        }

        if c == '\n'
        {
            let linep = unwrap .lines[cp.lineIndex]
            discard .newLine(cp.lineIndex + 1)
            let line = unwrap .lines[cp.lineIndex + 1]
            if cp.charPosInLine < linep.length()
            {
                line.insertRunes(0, linep, cp.charPosInLine, linep.length() - cp.charPosInLine)
            }

            linep.setLength(cp.charPosInLine)
            cp.lineIndex     += 1
            cp.charPosInLine = 0
        }
        else if c == '\t' and .flags.has(.TabToSpaces)
        {
            let line = unwrap .lines[cp.lineIndex]
            for _ in .effectiveTabSize()
            {
                let posIns = Math.min(cp.charPosInLine, line.length())
                line.insertRune(posIns, ' ', txtStyle)
                cp.charPosInLine += 1
            }
        }
        else
        {
            let line   = unwrap .lines[cp.lineIndex]
            let posIns = Math.min(cp.charPosInLine, line.length())
            line.insertRune(posIns, c, txtStyle)
            cp.charPosInLine += 1
        }

        .recomputeScroll = true
    }

    mtd insertTextPrivate(cp: *RichEditCursor, runes: Array!{rune}, runeStyles: Array!{u8})
        where ends .lines
    {
        if runes.isEmpty()
        {
            return
        }

        Swag.assert(runes.count == runeStyles.count)
        if .lines.isEmpty()
        {
            .newLine(0)
        }

        for c, i in runes
        {
            .insertRunePrivate(cp, c, runeStyles[i])
        }

        .recomputeScroll = true
    }

    mtd insertTextPrivate(cp: *RichEditCursor, text: string, txtStyle: RichEditStyleRef)
        where ends .lines
    {
        if .lines.isEmpty()
        {
            .newLine(0)
        }
        else if cp.lineIndex == .lines.count
        {
            .newLine(cp.lineIndex)
        }

        var str = text
        for
        {
            let {c, eat} = Utf8.decodeRune(str)
            if not eat
            {
                break
            }

            str = Tokenize.eatCount(str, cast(u64, eat))
            .insertRunePrivate(cp, c, txtStyle)
        }

        .recomputeScroll = true
    }

    mtd deleteTextPrivate(posStart, posEnd: RichEditCursor)
    {
        if posStart.lineIndex == posEnd.lineIndex
        {
            .lines[posStart.lineIndex]!.removeRunes(posStart.charPosInLine, posEnd.charPosInLine - posStart.charPosInLine)
            .recomputeScroll = true
            return
        }

        // Inside lines
        var lastLine = posEnd.lineIndex
        while lastLine > posStart.lineIndex + 1
        {
            .deleteLine(posStart.lineIndex + 1)
            lastLine -= 1
        }

        // The rest of the last line joins what stays of the first one.
        let lineSrc = unwrap .lines[posStart.lineIndex]
        let lineEnd = unwrap .lines[lastLine]
        lineSrc.removeRunes(posStart.charPosInLine, lineSrc.length() - posStart.charPosInLine)
        lineEnd.removeRunes(0, posEnd.charPosInLine)
        if lineEnd.length()
        {
            lineSrc.insertRunes(posStart.charPosInLine, lineEnd, 0, lineEnd.length())
        }

        .deleteLine(lastLine)
        .recomputeScroll = true
    }

    func samePlace(a, b: RichEditCursor)->bool => a.lineIndex == b.lineIndex and a.charPosInLine == b.charPosInLine

    // Where `cp` stands once the runes from `beg` to `end`, both on one line, are removed.
    func cursorAfterRemoval(cp, beg, end: RichEditCursor)->RichEditCursor
    {
        if cp.lineIndex != beg.lineIndex or cp.charPosInLine <= beg.charPosInLine
        {
            return cp
        }

        if cp.charPosInLine <= end.charPosInLine
        {
            return beg
        }

        return {cp.lineIndex, cp.charPosInLine - (end.charPosInLine - beg.charPosInLine)}
    }

    func isWord(c: rune)->bool => Unicode.isLetterOrDigit(c) or c == '_'

    func zapWordChar(c: rune)->bool
    {
        if isWord(c)
        {
            return false
        }

        if Unicode.isSpace(c)
        {
            return false
        }

        if c != '(' and c != ')' and c != '[' and c != ']' and c != '{' and c != '}'
        {
            return true
        }

        return false
    }
}

public impl RichEditCtrl
{
    // Removes the whole document, its undo history, and the selection.
    mtd clear()
        where drops RichEditUndo
    {
        .clearUndo()
        for l in .lines
        {
            .freeLines.add(l)
        }

        // Ownership moved to the free list above: detach without freeing,
        // otherwise the recycled pointers in .freeLines would dangle.
        .lines.detachAll()
        .countVisibleLines      = 0
        .cursorPos              = {}
        .selBeg                 = {}
        .selRectangle           = {}
        .hasSelRect             = false
        .dirtyFirstLineView     = true
        .firstVisibleLineView   = 0
        .lastVisibleLineView    = 0
        .loadedContentHeight    = 0
        .residentContentOffset  = 0
        .estimatedContentHeight = 0
        .recomputeScroll        = true
        .edView.invalidate()
        .reportCaretMove()
    }

    // Returns the selected plain text.
    mtd selectedText()->String
    {
        let res = .selectionData()
        return Utf8.fromUnicode(res.text.toSlice())
    }

    // Returns the complete plain text.
    mtd text()->String
    {
        var sel0: RichEditCursor
        var sel1: RichEditCursor
        .moveCursorStartFile(ref sel0)
        .moveCursorEndFile(ref sel1)
        let res = .textRangeData(sel0, sel1)
        return Utf8.fromUnicode(res.text.toSlice())
    }

    // Returns the complete text and one style reference per rune.
    mtd textAndStyles()->struct { text: Core.Array!{rune}, styles: Core.Array!{u8} }
    {
        var sel0: RichEditCursor
        var sel1: RichEditCursor
        .moveCursorStartFile(ref sel0)
        .moveCursorEndFile(ref sel1)
        return .textRangeData(sel0, sel1)
    }

    // Replaces the complete document text and clears incompatible cursor state.
    mtd setText(text: string)
        where ends .lines
        where drops RichEditUndo
    {
        .clear()

        var cp: RichEditCursor
        .insertTextPrivate(ref cp, text, 0)

        .resetModified()
        .invalidate()
    }

    // Appends `text` at the end of the document with the style index `txtStyle`, without recording an undo step.
    mtd addText(text: string, txtStyle: RichEditStyleRef = 0)
        where ends .lines
    {
        var cp: RichEditCursor
        if .lines.count
        {
            cp.lineIndex     = .lines.count - 1
            cp.charPosInLine = .lines[cp.lineIndex]!.length()
        }

        .insertTextPrivate(ref cp, text, txtStyle)

        // No undo step brings back the document without the added text.
        .modifiedUndoMarker = Swag.U64.Max
        .setModified(true)
    }

    // Selects the next case-insensitive occurrence of `text` and keeps it visible.
    //
    // Search starts after the current selection and wraps once at the end of the document.
    mtd findText(text: string)->bool
    {
        if not text.count or not .lines.count
        {
            return false
        }

        let origin = .selectionEnd()
        for pass in 2
        {
            let firstLine = pass ? 0 : origin.lineIndex
            let lastLine  = pass ? origin.lineIndex : .lines.count - 1
            for lineIndex in firstLine to lastLine
            {
                let utf8      = Utf8.fromUnicode(.lines[lineIndex]!.chars.toSlice())
                var byteStart = 0_u64
                if not pass and lineIndex == origin.lineIndex
                {
                    let converted = Utf8.byteIndex(utf8.toSlice(), cast(Utf8.RuneIndex, origin.charPosInLine))
                    if converted.success
                    {
                        byteStart = cast(u64, converted.index)
                    }
                }

                let found = Utf8.indexOf(utf8.toSlice(), text, byteStart, .Latin1NoCase)
                if found == Swag.U64.Max
                {
                    continue
                }

                .setRectangularSelection(false)
                var start: RichEditCursor
                start.lineIndex     = lineIndex
                start.charPosInLine = Utf8.countRunes(utf8.toSlice()[0 until found])
                var end = start
                end.charPosInLine += Utf8.countRunes(text)
                .setSelection(start, end)
                .forceCaretVisibleCenter = true
                .invalidate()
                return true
            }

            if origin.lineIndex == 0
            {
                break
            }
        }

        return false
    }

    // Inserts `text` at the caret with style index zero.
    //
    // Call it between [[Gui.RichEditCtrl.pushUndo]] and [[Gui.RichEditCtrl.popUndo]], which
    // commit the undo record it prepares.
    mtd insertText(text: string)
        where drops RichEditUndo
    {
        let runes = Unicode.fromUtf8(text)
        var txtStyles: Array!{u8}
        txtStyles.resize(runes.count)
        .setRectangularSelection(false)
        .insertText(text, txtStyles)
    }

    // Inserts `text` at the caret with one style index per rune from `txtStyles`.
    mtd insertText(text: string, txtStyles: Array!{u8})
        where drops RichEditUndo
    {
        let runes = Unicode.fromUtf8(text)
        if runes.isEmpty()
        {
            return
        }

        if .hasSelRect
        {
            .insertColumns(runes, txtStyles)
        }
        else
        {
            .recordInsertion(ref .cursorPos, runes, txtStyles)
        }

        .clearSelection()
        .setModified(true)
        .reportCaretMove()
    }

    // Inserts each line of `runes` in the column of the caret, on the caret line and those below it.
    //
    // A line shorter than the column receives its text at its end, and the document grows when it
    // has too few lines.
    private mtd insertColumns(runes: Array!{rune}, runeStyles: Array!{u8})
    {
        let column    = .cursorPos.charPosInLine
        var lineIndex = .cursorPos.lineIndex
        var begin     = 0_u64
        while begin < runes.count
        {
            var end = begin
            while end < runes.count and runes[end] != '\n'
            {
                end += 1
            }

            if lineIndex < .lines.count
            {
                .cursorPos = {lineIndex, Math.min(column, .lines[lineIndex]!.length())}
            }
            else if lineIndex
            {
                .cursorPos = {lineIndex - 1, .lines[lineIndex - 1]!.length()}
                .recordTyping(ref .cursorPos, '\n')
            }

            if end > begin
            {
                var row:       Array!{rune}
                var rowStyles: Array!{u8}
                row.add(runes.toSlice()[begin until end])
                rowStyles.add(runeStyles.toSlice()[begin until end])
                .recordInsertion(ref .cursorPos, row, rowStyles)
            }

            lineIndex += 1
            begin     = end + 1
        }
    }

    // Returns the rune and style at a document cursor.
    mtd runeAt(cp: RichEditCursor)->struct { char: rune, style: RichEditStyleRef }
    {
        var result: #returntype
        if cp.lineIndex >= .lines.count
        {
            return result
        }

        let len = .lines[cp.lineIndex]!.chars.count
        if cp.charPosInLine > len
        {
            return result
        }

        if cp.charPosInLine == len
        {
            return {char: '\n', style: 0}
        }

        result.char  = .lines[cp.lineIndex]!.chars[cp.charPosInLine]
        result.style = .lines[cp.lineIndex]!.styles[cp.charPosInLine]
        return result
    }

    // Types `ch` at the caret, replacing the selection, as one undoable step with the runes typed next to it.
    mtd insertRune(ch: rune)
        where drops RichEditUndo
    {
        let c = ch
        if .lines.isEmpty()
        {
            .newLine(0)
        }

        // A rune typed after another one joins its undo step, up to the end of the line or a save.
        let joins = .undoCounter == 0 and .canJoinTyping()
        if joins and not .hasSelRect and not .isOverwriting()
        {
            .resetUndo()
            let undo  = unwrap .undoMgr[.currentUndo - 1]
            let style = .typingStyle(.cursorPos)
            undo.runes.add(c)
            undo.styles.add(style)
            .insertRunePrivate(ref .cursorPos, c, style)
            .clearSelection()
            undo.end = .cursorPos
            undo.begSelectionAfter = .cursorPos
            undo.endSelectionAfter = .cursorPos
            .setModified(true)
            .reportCaretMove()
            return
        }

        .pushUndo()
        if joins
        {
            .serialUndo -= 1
        }

        if not .isSelectionEmpty() and not .isColumnCaret()
        {
            .deleteSelection()
        }

        if .isColumnCaret() and c != '\n'
        {
            // The caret stands on several lines, and each one that reaches its column receives the rune.
            let column = .cursorPos.charPosInLine
            var after  = column
            for lineIndex in .selectionStart().lineIndex to .selectionEnd().lineIndex where column <= .lines[lineIndex]!.length()
            {
                var cp = RichEditCursor{lineIndex, column}
                .recordTyping(ref cp, c)
                after = cp.charPosInLine
            }

            .selBeg.charPosInLine    = after
            .cursorPos.charPosInLine = after
        }
        else
        {
            if .isOverwriting()
            {
                .recordDeletion(.cursorPos, {.cursorPos.lineIndex, .cursorPos.charPosInLine + 1})
            }

            .recordTyping(ref .cursorPos, c)
            .clearSelection()
        }

        .popUndo()
        .undoMgr[.currentUndo - 1]!.concatChars = true
        .setModified(true)
        .reportCaretMove()
    }

    // Whether a rune typed now belongs to the same undo step as the one typed last.
    private mtd canJoinTyping()->bool
    {
        if not .currentUndo or .currentUndo == .modifiedUndoMarker
        {
            return false
        }

        let last = unwrap .undoMgr[.currentUndo - 1]
        return last.concatChars and
               last.columnsAfter == .hasSelRect and
               last.start.lineIndex == last.end.lineIndex and
               samePlace(last.begSelectionAfter, .selBeg) and
               samePlace(last.endSelectionAfter, .cursorPos)
    }

    // Whether a rune typed at the caret replaces the one that follows.
    private mtd isOverwriting()->bool => .overwriteMode and .cursorPos.charPosInLine < .lines[.cursorPos.lineIndex]!.length()

    // Returns the style that a rune typed at `cp` takes: the one of the preceding rune, or of the first one.
    private mtd typingStyle(cp: RichEditCursor)->RichEditStyleRef
    {
        let line = unwrap .lines[cp.lineIndex]
        return line.length() ? line.styles[cp.charPosInLine ? cp.charPosInLine - 1 : 0] : 0
    }

    // Records the insertion of one typed rune at `cp`, and moves it after the rune.
    private mtd recordTyping(cp: *RichEditCursor, c: rune)
    {
        var runes:      Array!{rune}
        var runeStyles: Array!{u8}
        runes.add(c)
        runeStyles.add(.typingStyle(deref cp))
        .recordInsertion(cp, runes, runeStyles)
    }

    // Inserts `txt` at the start of each selected line, as one undoable step.
    mtd insertBegLine(txt: string)
        where drops RichEditUndo
    {
        let insertedLen = Utf8.countRunes(cast([..] const u8, txt))

        var beg = .selectionStart()
        let end = .selectionEnd()

        var savepos0 = .selBeg
        var savepos1 = .cursorPos
        beg.charPosInLine = 0

        let multiline = end.lineIndex > beg.lineIndex

        .pushUndo()
        .setRectangularSelection(false)
        while beg.lineIndex <= end.lineIndex
        {
            if beg.lineIndex == end.lineIndex and end.charPosInLine == 0 and multiline
            {
                break
            }

            .cursorPos = beg
            .selBeg    = beg
            .insertText(txt)

            if beg.lineIndex == savepos0.lineIndex and savepos0.charPosInLine
            {
                savepos0.charPosInLine += insertedLen
            }

            if beg.lineIndex == savepos1.lineIndex and savepos1.charPosInLine
            {
                savepos1.charPosInLine += insertedLen
            }

            beg.lineIndex += 1
        }

        .selBeg    = savepos0
        .cursorPos = savepos1
        .popUndo()
        .reportCaretMove()
    }

    // Removes `txt`, or the whitespace up to the previous tab stop, before the text of each selected line.
    //
    // The removals form one undoable step. Unless `lastLine` is true, a selection within one line
    // that starts at its first column leaves the line unchanged.
    mtd deleteBegLine(txt: string, lastLine: bool)
        where drops RichEditUndo
    {
        if .lines.isEmpty()
        {
            return
        }

        let arrR   = Unicode.fromUtf8(txt)
        let lenTxt = arrR.count
        var beg    = .selectionStart()
        let end    = .selectionEnd()

        let multiline = beg.lineIndex != end.lineIndex
        if lastLine or multiline
        {
            beg.charPosInLine = 0
        }
        else if beg.charPosInLine == 0
        {
            return
        }

        let size     = .xGlyphSize()
        var savepos0 = .selBeg
        var savepos1 = .cursorPos
        var changed  = false

        .pushUndo()
        .setRectangularSelection(false)
        while beg.lineIndex <= end.lineIndex
        {
            // Go to the first non white character
            let line = unwrap .lines[beg.lineIndex]
            if multiline
            {
                while beg.charPosInLine < line.length() and Unicode.isSpace(line.chars[beg.charPosInLine])
                {
                    if beg.charPosInLine + lenTxt <= line.length() and Slice.equals(line.chars.toSlice()[beg.charPosInLine until beg.charPosInLine + lenTxt], arrR.toSlice())
                    {
                        break
                    }

                    beg.charPosInLine += 1
                }
            }

            var beg1 = beg
            if beg.charPosInLine + lenTxt <= line.length() and Slice.equals(line.chars.toSlice()[beg.charPosInLine until beg.charPosInLine + lenTxt], arrR.toSlice())
            {
                beg1.charPosInLine += lenTxt
            }
            else if line.length() and beg.charPosInLine
            {
                if Unicode.isSpace(line.chars[beg.charPosInLine - 1])
                {
                    // X is the request position
                    var charPt  = .cursorDisplayPosition(beg)
                    var x       = cast(f32, .tabAdvance(cast(s32, charPt.x)))
                    let tabSize = .effectiveTabSize()
                    x = (tabSize * size.x) - x
                    if x == 0
                    {
                        x = tabSize * size.x
                    }

                    x = charPt.x - x

                    while charPt.x > x and
                          beg.charPosInLine and
                          Unicode.isSpace(line.chars[beg.charPosInLine - 1])
                    {
                        beg.charPosInLine -= 1
                        charPt = .cursorDisplayPosition(beg)
                    }
                }
            }

            // Delete
            if beg1.charPosInLine != beg.charPosInLine
            {
                .recordDeletion(beg, beg1)
                savepos0 = cursorAfterRemoval(savepos0, beg, beg1)
                savepos1 = cursorAfterRemoval(savepos1, beg, beg1)
                changed  = true
            }

            // Next line
            if beg.lineIndex == end.lineIndex
            {
                break
            }

            beg.lineIndex     += 1
            beg.charPosInLine = 0
            if beg.lineIndex == end.lineIndex and end.charPosInLine == 0
            {
                break
            }
        }

        .selBeg    = savepos0
        .cursorPos = savepos1
        .popUndo()

        if changed
        {
            .setModified(true)
            .reportCaretMove()
        }
    }

    // Returns the size the whole document needs, margins and padding included, in logical pixels.
    mtd evaluateSize()->struct { w: f32, h: f32 }
    {
        var result: #returntype

        let x = .xGlyphSize()

        result.h = cast(f32, (.lines.count * x.y))

        let fontR = .font().getFont(.styles[0].fontMode)
        if fontR
        {
            let font = nnFont(fontR)
            for l in .lines
            {
                let arr     = Painter.glyphs(l!.chars, font)
                let measure = Painter.measureString(arr, font)
                result.w = Math.max(result.w, measure.width)
            }
        }

        result.w += .leftMargin() + .rightMargin()
        result.h += .themeMetrics().richEdit_Padding * 2
        result.w += .themeMetrics().richEdit_Padding * 2
        return result
    }
}
