using Core, Pixel

impl RichEditCtrl
{
    mtd textRangeData(start, end: RichEditCursor)->struct { text: Array!{rune}, styles: Array!{u8} }
    {
        var result: #returntype

        // An empty document (no line) has no text to extract.
        if .lines.isEmpty()
        {
            return result
        }

        if not .hasSelRect
        {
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
        }
        else
        {
            var li = start.lineIndex
            while li <= end.lineIndex
            {
                var rankBeg, rankEnd: u64
                if .selectionRectRange(li, ref rankBeg, ref rankEnd)
                {
                    for i in rankEnd - rankBeg
                    {
                        result.text.add(.lines[li]!.chars[rankBeg + i])
                        result.styles.add(.lines[li]!.styles[rankBeg + i])
                    }
                }

                result.text.add('\n')
                result.styles.add(0)
                li += 1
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

    mtd insertTextPrivate(cp: *RichEditCursor, runes: Array!{rune}, nstyles: Array!{u8}, selRect: bool)
        where ends .lines
    {
        if runes.isEmpty()
        {
            return
        }

        Swag.assert(runes.count == nstyles.count)
        if .lines.isEmpty()
        {
            .newLine(0)
        }

        if not selRect
        {
            for i in runes.count
            {
                let c = runes[i]
                let s = nstyles[i]
                .insertRunePrivate(cp, c, s)
            }
        }
        else
        {
            var lineIndex = cp.lineIndex
            var posInLine = cp.charPosInLine

            var rankBeg, rankEnd: u64
            for
            {
                let line = unwrap .lines[lineIndex]
                if rankEnd == runes.count or runes[rankEnd] == '\n'
                {
                    var posIns = posInLine
                    if posIns > line.length()
                    {
                        posIns = line.length()
                    }

                    line.insertRunes(posIns, Swag.makeSlice(runes.buffer + rankBeg, rankEnd - rankBeg), Swag.makeSlice(nstyles.buffer + rankBeg, rankEnd - rankBeg))
                    if rankEnd == runes.count
                    {
                        break
                    }

                    if rankEnd >= runes.count - 1
                    {
                        break
                    }

                    lineIndex += 1
                    if lineIndex == .lines.count
                    {
                        .newLine(lineIndex)
                        posInLine = 0
                    }

                    rankEnd += 1
                    rankBeg = rankEnd
                    continue
                }

                if rankEnd == runes.count
                {
                    break
                }

                rankEnd += 1
            }

            cp.lineIndex     = lineIndex
            cp.charPosInLine = posInLine + (rankEnd - rankBeg)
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

    mtd deleteTextPrivate(posStart, posEnd: RichEditCursor, selRect: bool)
    {
        // Nothing to delete
        if posStart.lineIndex == posEnd.lineIndex and posStart.charPosInLine == posEnd.charPosInLine
        {
            return
        }

        if not selRect
        {
            let ps = posStart
            var pe = posEnd

            // Remove inside lines
            while pe.lineIndex > ps.lineIndex + 1
            {
                .deleteLine(ps.lineIndex + 1)
                pe.lineIndex -= 1
            }

            let lineSrc = unwrap .lines[ps.lineIndex]
            let lineEnd = unwrap .lines[pe.lineIndex]

            if ps.lineIndex == pe.lineIndex
            {
                lineSrc.removeRunes(ps.charPosInLine, pe.charPosInLine - ps.charPosInLine)
            }
            else
            {
                lineSrc.removeRunes(ps.charPosInLine, lineSrc.length() - ps.charPosInLine)
                lineEnd.removeRunes(0, pe.charPosInLine)
                if lineEnd.length()
                {
                    lineSrc.insertRunes(ps.charPosInLine, lineEnd, 0, lineEnd.length())
                }

                .deleteLine(pe.lineIndex)
            }
        }
        else
        {
            var ps = posStart
            var pe = posEnd
            if ps.lineIndex > pe.lineIndex
            {
                swap(ref ps, ref pe)
            }

            var li = ps.lineIndex
            while li <= pe.lineIndex
            {
                var rankBeg, rankEnd: u64
                if .selectionRectRange(li, ref rankBeg, ref rankEnd)
                {
                    let ln = unwrap .lines[li]
                    ln.removeRunes(rankBeg, rankEnd - rankBeg)
                }

                li += 1
            }
        }

        .recomputeScroll = true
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
        let res = .textRangeData(.selectionStart(), .selectionEnd())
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
                    let converted = Utf8.byteIndex(utf8.toSlice(), origin.charPosInLine)
                    if converted.success
                    {
                        byteStart = converted.index
                    }
                }

                let found = Utf8.indexOf(utf8.toSlice(), text, byteStart, .Latin1NoCase)
                if found == Swag.U64.Max
                {
                    continue
                }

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
        let undo = Memory.new!{RichEditUndo}()
        undo.type  = .Insert
        undo.runes = Unicode.fromUtf8(text)
        undo.styles.resize(undo.runes.count)
        undo.selBeg     = .selBeg
        undo.cursorPos  = .cursorPos
        undo.hasSelRect = .hasSelRect
        undo.serial     = 0
        .resetUndo()
        .toUndo.add(undo)
        .insertTextPrivate(ref .cursorPos, text, 0)
        .clearSelection()
        .setModified(true)
        .reportCaretMove()
    }

    // Inserts `text` at the caret with one style index per rune from `txtStyles`.
    mtd insertText(text: string, txtStyles: Array!{u8})
        where drops RichEditUndo
    {
        let undo = Memory.new!{RichEditUndo}()
        undo.type       = .Insert
        undo.runes      = Unicode.fromUtf8(text)
        undo.styles     = txtStyles
        undo.selBeg     = .selBeg
        undo.cursorPos  = .cursorPos
        undo.hasSelRect = .hasSelRect
        undo.serial     = 0
        .resetUndo()
        .toUndo.add(undo)
        .insertTextPrivate(ref .cursorPos, undo.runes, undo.styles, .hasSelRect)
        .clearSelection()
        .setModified(true)
        .reportCaretMove()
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

        // Start a new undo action when the next rune cannot join the current insertion.
        var forceUndo = false
        var pundo     = .currentUndo ? .undoMgr[.currentUndo - 1] : null
        if not .hasSelRect and not .isSelectionEmpty()
        {
            forceUndo = true
        }
        else if .hasSelRect and .cursorPos.charPosInLine != .selBeg.charPosInLine
        {
            forceUndo = true
        }
        else if not .currentUndo
        {
            forceUndo = true
        }
        else if pundo and not pundo.concatChars
        {
            forceUndo = true
        }
        else if pundo and pundo.cursorPos.lineIndex != .cursorPos.lineIndex
        {
            forceUndo = true
        }
        else if pundo and .cursorPos.charPosInLine != pundo.cursorPos.charPosInLine + pundo.runes.count
        {
            forceUndo = true
        }

        if forceUndo
        {
            .resetUndo()

            // Delete actual selection
            if not .hasSelRect and not .isSelectionEmpty()
            {
                .deleteSelection()
            }
            else if .hasSelRect and .cursorPos.charPosInLine != .selBeg.charPosInLine
            {
                .deleteSelection()
            }
            else
            {
                .serialUndo += 1
            }

            // Register action of deletion for overmode
            if .overwriteMode and .cursorPos.charPosInLine != .lines[.cursorPos.lineIndex]!.length()
            {
                pundo                    = Memory.new!{RichEditUndo}()
                pundo.type               = .Delete
                pundo.concatChars        = true
                pundo.selBeg             = .selBeg
                pundo.cursorPos          = .cursorPos
                pundo.serial             = .serialUndo
                pundo.begSelectionBefore = .selBeg
                pundo.endSelectionBefore = .cursorPos
                .undoMgr.add(pundo)
                .currentUndo += 1
            }

            // Register action of insertion
            pundo                    = Memory.new!{RichEditUndo}()
            pundo.type               = .Insert
            pundo.concatChars        = true
            pundo.selBeg             = .selBeg
            pundo.cursorPos          = .cursorPos
            pundo.serial             = .serialUndo
            pundo.begSelectionBefore = .selBeg
            pundo.endSelectionBefore = .cursorPos
            pundo.hasSelRect         = .hasSelRect
            .undoMgr.add(pundo)
            .currentUndo += 1
        }

        var az: [4] u8
        let cpt = Utf8.encodeRune(az, c)

        // Add a deletion
        if .currentUndo > 1
        {
            pundo = unwrap .undoMgr[.currentUndo - 2]
            if pundo.type == .Delete and pundo.concatChars
            {
                if .cursorPos.charPosInLine != .lines[.cursorPos.lineIndex]!.length()
                {
                    let r = .runeAt(.cursorPos)
                    pundo.runes.add(r.char)
                    pundo.styles.add(r.style)
                    discard .moveCursorRight(ref pundo.selBeg)
                    .deleteTextPrivate(.cursorPos, pundo.selBeg, false)
                    .clearSelection()
                }
            }
        }

        // Append the character to the last undo
        pundo = unwrap .undoMgr[.currentUndo - 1]
        pundo.runes.add(c)

        // Get the style from the previous character
        let line = unwrap .lines[.cursorPos.lineIndex]
        var st: u8
        if not .cursorPos.charPosInLine and line.length()
        {
            st = line.styles[0]
        }
        else if .cursorPos.charPosInLine and .cursorPos.charPosInLine - 1 < line.length()
        {
            st = line.styles[.cursorPos.charPosInLine - 1]
        }

        pundo.styles.add(st)

        // Do action
        if .hasSelRect
        {
            let sb = .selectionStart()
            let se = .selectionEnd()
            for caretI in sb.lineIndex to se.lineIndex
            {
                var cp = se
                cp.lineIndex = caretI
                if cp.charPosInLine > .lines[cp.lineIndex]!.length()
                {
                    continue
                }

                .insertTextPrivate(ref cp, Swag.makeString(ref az[0], cpt), st)
            }

            .moveCursorRight(ref .selBeg)
            .moveCursorRight(ref .cursorPos)
        }
        else
        {
            .insertTextPrivate(ref .cursorPos, Swag.makeString(ref az[0], cpt), st)
            .clearSelection()
        }

        pundo.begSelectionAfter = .selBeg
        pundo.endSelectionAfter = .cursorPos
        .setModified(true)
    }

    // Inserts `txt` at the start of each selected line, as one undoable step.
    mtd insertBegLine(txt: string)
        where drops RichEditUndo
    {
        var first       = true
        let insertedLen = Utf8.countRunes(cast([..] const u8, txt))

        var beg = .selectionStart()
        let end = .selectionEnd()

        var savepos0 = .selBeg
        var savepos1 = .cursorPos
        beg.charPosInLine = 0

        let multiline = end.lineIndex > beg.lineIndex

        while beg.lineIndex <= end.lineIndex
        {
            if beg.lineIndex == end.lineIndex and end.charPosInLine == 0 and multiline
            {
                break
            }

            .pushUndo()
            if not first
            {
                .serialUndo -= 1
            }

            .cursorPos = beg
            .selBeg    = beg
            .insertText(txt)

            .popUndo()

            if beg.lineIndex == savepos0.lineIndex and savepos0.charPosInLine
            {
                savepos0.charPosInLine += insertedLen
            }

            if beg.lineIndex == savepos1.lineIndex and savepos1.charPosInLine
            {
                savepos1.charPosInLine += insertedLen
            }

            beg.lineIndex += 1
            first         = false
        }

        .selBeg    = savepos0
        .cursorPos = savepos1

        // A dummy undo just to restore the selection
        if not first
        {
            .pushUndo()
            .serialUndo -= 1
            .undoRestoreSelection()
            .popUndo()
        }

        .setModified(true)
    }

    // Removes `txt`, or the whitespace up to the previous tab stop, before the text of each selected line.
    //
    // The removals form one undoable step. Unless `lastLine` is true, a selection within one line
    // that starts at its first column leaves the line unchanged.
    mtd deleteBegLine(txt: string, lastLine: bool)
        where drops RichEditUndo
    {
        let arrR   = Unicode.fromUtf8(txt)
        var first  = true
        let lenTxt = arrR.count
        var beg    = .selectionStart()
        let end    = .selectionEnd()

        if not lastLine
        {
            if beg.charPosInLine == 0 and beg.lineIndex == end.lineIndex
            {
                return
            }
        }
        else
        {
            beg.charPosInLine = 0
        }

        let multiline = beg.lineIndex != end.lineIndex
        let size      = .xGlyphSize()
        var savepos0  = .selBeg
        var savepos1  = .cursorPos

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
                .pushUndo()
                if not first
                {
                    .serialUndo -= 1
                }

                .selBeg    = beg
                .cursorPos = beg1
                .deleteSelectionPrivate(beg, beg1, false)
                .popUndo()

                if beg.lineIndex == savepos0.lineIndex and savepos0.charPosInLine
                {
                    savepos0.charPosInLine -= beg1.charPosInLine - beg.charPosInLine
                }

                if beg.lineIndex == savepos1.lineIndex and savepos1.charPosInLine
                {
                    savepos1.charPosInLine -= beg1.charPosInLine - beg.charPosInLine
                }
            }

            first = false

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

        // A dummy undo just to restore the selection
        if not first
        {
            .pushUndo()
            .serialUndo -= 1
            .undoRestoreSelection()
            .popUndo()
        }

        .setModified(true)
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
