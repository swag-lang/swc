using Core, Pixel

// Air kept past the caret after the longest line, so typing there does not scroll at every rune.
private const CaretAir = 32_f32

// Paints a [[Gui.RichEditCtrl]] document and handles its direct input gestures.
#[Swag.Opaque]
public struct RichEditView
{
    public using wnd: Wnd     // Embedded window behavior and presentation.

    // The control this view paints for, and the transient state of one editing gesture.

    internal
    {
        #[Swag.View]
        ed:               maybe *RichEditCtrl     // Control owning the document.
        visibleCaret:     bool                    // Whether the blinking caret is currently drawn.
        selMode:          bool                    // Whether a mouse selection gesture is in progress.
        #[Swag.View]
        timerCaret:       maybe *Timer            // Timer driving the caret blink.
        firstLineSelMode: u64                     // Line the current selection gesture started on.
        lastClientRect:   Math.Rectangle          // Client rectangle of the last layout.
    }
}

impl IWnd for RichEditView
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        if .timerCaret
        {
            .surface!.app.removeTimer(.timerCaret)
            .timerCaret = null
        }

        if .selMode
        {
            .selMode = false
            if .mouseCapture() == me
            {
                .releaseMouse()
            }
        }

        .ed = null
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        let ed = .ed
        if ed and ed.flags.has(.WordWrap)
        {
            ed.recomputeScroll = true
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let edn = unwrap .ed
        evt.accepted = false
        switch evt.kind
        {
        case .DoubleClick:
            if evt.button == .Left
            {
                edn.selectWord()
                evt.accepted = true
            }

        case .Pressed:
            if evt.button == .Left
            {
                evt.accepted = true
                let pt = .surfaceToLocal(evt.surfacePos) + .scrollPos
                let cp = edn.cursorAt(pt)
                .firstLineSelMode = cp.lineIndex
                edn.setCursorPos(cp)
                if not evt.modifiers.has(.Shift)
                {
                    edn.selBeg = cp
                }

                .selMode = true
                edn.setRectangularSelection(evt.modifiers.has(.Alt))
                edn.ensureCaretIsVisible()
                .captureMouse()
            }
            else if evt.button == .Right
            {
                evt.accepted = true
                edn.setFocus()
                edn.showContextMenu(evt.surfacePos)
            }

        case .Released:
            if .selMode
            {
                evt.accepted = true
                .selMode     = false
                .releaseMouse()
            }

        case .Move:
            if .selMode
            {
                evt.accepted = true
                let pt = .surfaceToLocal(evt.surfacePos) + .scrollPos
                let cp = edn.cursorAt(pt)
                if edn.cursorPos.lineIndex != cp.lineIndex or edn.cursorPos.charPosInLine != cp.charPosInLine
                {
                    if edn.hasSelRect
                    {
                        edn.setCursorPos(cp)
                        edn.checkSelection()
                    }
                    else
                    {
                        edn.setCursorPos(cp)
                    }

                    edn.ensureCaretIsVisible()
                }
            }

        default:
            break
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        let edn = unwrap .ed
        if evt.kind == .Pressed
        {
            // Lose focus with escape or enter
            if edn.flags.has(.AutoLoseFocus)
            {
                if evt.key == .Escape or (evt.key == .Enter and evt.modifiers.equals(.None))
                {
                    evt.accepted = false
                    .releaseFocus()
                    return
                }
            }

            // Enter inserts a line through the following character event. Other keys belong
            // to the editor only when its shortcut table names a command for them.
            if edn.commandForShortcut(evt.key, evt.modifiers) == .None and
               (evt.key != .Return or edn.isReadOnly())
            {
                evt.accepted = false
                return
            }

            evt.accepted = true
            edn.keyPressed(evt.key, evt.modifiers)
            .forceVisibleCaret()
        }
        else if evt.kind == .Character
        {
            evt.accepted = true
            edn.charPressed(evt.key, evt.character, evt.modifiers)
            .forceVisibleCaret()
        }
    }

    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        switch evt.kind
        {
        case .Gained:
            .timerCaret   = .surface!.app.addTimer(500_ms, me)
            .visibleCaret = true
            .invalidate()

        case .Lost:
            .surface!.app.removeTimer(unwrap .timerCaret)
            .timerCaret   = null
            .visibleCaret = false
            .invalidate()

        default:
            break
        }
    }

    mtd impl onTimerEvent(_: *TimerEvent)
    {
        .visibleCaret = not .visibleCaret
        .invalidate()
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let edn     = unwrap .ed
        let painter = evt.paintContext.painter
        let colors  = .themeColors()

        let marginLeft = edn.leftMargin()
        var x          = 0_f32
        var y          = edn.residentContentOffset
        let size       = edn.xGlyphSize()
        var clientRect = .clientRect()
        clientRect.width = edn.scrollWnd.paddedClientRect().width
        let wrapping = edn.flags.has(.WordWrap)

        // Only a wrapped document follows the viewport. Without wrapping no line's shape and no
        // scroll extent depends on the client rectangle, so a resize costs the repaint and
        // nothing else; forcing the extent pass there re-lexed and re-measured every line of the
        // file on each frame of a border drag, which no large document can keep up with.
        let sizing       = .surface?.isSizing orelse false
        let widthChanged = .lastClientRect.width != clientRect.width
        if widthChanged and wrapping and not sizing
        {
            edn.recomputeWrap = true
        }

        // The recorded rectangle is deliberately left behind for the duration of a border drag,
        // so the comparison above still holds on the first frame after it. That frame is where a
        // wrapped document reflows, once, instead of at every size the pointer passes through.
        if not sizing
        {
            .lastClientRect = clientRect
        }

        if edn.recomputeWrap
        {
            edn.recomputeScroll = true
        }

        // Force visible caret
        if edn.forceCaretVisible
        {
            edn.ensureCaretIsVisibleInternal(edn.forceCaretVisibleCenter)
        }

        if wrapping and
           not edn.recomputeScroll and
           size.y > 0 and
           .visibleWrapIsProvisional(edn, y, size.y, clientRect.bottom())
        {
            edn.recomputeScroll = true
        }

        // Start to the first visible line, if known
        var i: u64
        if edn.dirtyFirstLineView or edn.recomputeScroll
        {
            i = 0
            edn.firstVisibleLineView = Swag.U64.Max
        }
        else if edn.firstVisibleLineView < edn.lines.count
        {
            i = edn.firstVisibleLineView
            y = edn.lines[i]!.drawingRect.y
        }
        else
        {
            // A streaming owner can expose virtual height below the last resident line. In that
            // gap no line is visible, so the previous frame legitimately leaves the cached index
            // at its sentinel value. Start a safe scan until the next chunk reaches this viewport.
            i = 0
        }

        if edn.recomputeScroll
        {
            edn.countVisibleLines = 0
        }

        edn.dirtyFirstLineView = false

        let firstHidden = true
        var maxx        = 0_f32

        // An append can dirty a wrapped continuation. Reflow its authored line without
        // rebuilding the thousands of unchanged lines before it on every streamed chunk.
        if edn.recomputeScroll
        {
            var authored = 0_u64
            for line, index in edn.lines
            {
                if not line!.wordWrap
                {
                    authored = index
                }
                else if line.dirtyStyle
                {
                    edn.lines[authored]!.dirtyStyle = true
                }
            }
        }

        // The text scrolls sideways under the line numbers, never over them.
        let gutterWidth = edn.gutterWidth()
        if gutterWidth > 0
        {
            painter.pushClippingRect({clientRect.x + marginLeft, clientRect.y, Math.max(clientRect.width - marginLeft, 0), clientRect.height})
        }

        // All lines
        while i < edn.lines.count
        {
            // Is the line visible ?
            var bvis = true
            if y + size.y < .scrollPos.y or y - .scrollPos.y > clientRect.bottom()
            {
                bvis = false
            }

            // Store the first visible line index
            if bvis and
               edn.firstVisibleLineView == Swag.U64.Max and
               (edn.lines[i]!.isVisible() or firstHidden)
            {
                edn.firstVisibleLineView = i
            }

            if edn.recomputeScroll
            {
                edn.countVisibleLines += 1
            }

            edn.lastVisibleLineView = i

            let l = unwrap edn.lines[i]

            l.drawingRect.x      = marginLeft
            l.drawingRect.y      = y
            l.drawingRect.width  = x - marginLeft
            l.drawingRect.height = size.y

            // Current line
            if bvis and
               edn.isSelectionEmpty() and
               i == edn.cursorPos.lineIndex and
               edn.flags.has(.CurLineBorder)
            {
                var fullRect = l.drawingRect
                fullRect.y -= .scrollPos.y
                fullRect.setRight(clientRect.right() - edn.rightMargin())
                fullRect.inflate(-1)
                painter.drawRect(fullRect, colors.richEdit_CurLineBorder, 1)
            }

            // A wrapped line may enter the viewport through one of its continuation rows.
            let wrapVisible = bvis or
                              (wrapping and
                               not l.wordWrap and
                               l.provisionalWrap and
                               y < .scrollPos.y and
                               .wrapReachesViewport(edn, i, y, size.y))
            if not l.wordWrap and (l.dirtyStyle or edn.recomputeWrap or (l.provisionalWrap and wrapVisible))
            {
                edn.joinWrappedLines(i)

                // Lexing reads the text, not the viewport: a reflow must not redo it.
                if l.dirtyStyle
                {
                    if edn.lexer
                    {
                        let prevLine = i ? edn.lines[i - 1] : null
                        let nextLine = i != edn.lines.count - 1 ? edn.lines[i + 1] : null
                        edn.lexer.compute(prevLine, l, nextLine)
                    }

                    l.dirtyStyle = false
                }

                edn.wrap(i, wrapVisible)
                if wrapping and
                   not wrapVisible and
                   l.provisionalWrap and
                   y < .scrollPos.y and
                   .wrapReachesViewport(edn, i, y, size.y)
                {
                    edn.joinWrappedLines(i)
                    edn.wrap(i, true)
                }
            }

            if bvis or (edn.recomputeScroll and not wrapping)
            {
                x = .paintLine(evt.paintContext, i, y - .scrollPos.y, bvis)
            }

            maxx = Math.max(maxx, x)
            y    += size.y
            i    += 1
            if not edn.recomputeScroll and y >= .scrollPos.y + clientRect.bottom()
            {
                break
            }
        }

        .paintTextMarks(painter)

        // Caret
        if .visibleCaret
        {
            let colorCaret = .themeColors().richEdit_Caret
            if edn.hasSelRect
            {
                let selBeg = edn.selectionStart()
                let selEnd = edn.selectionEnd()
                for caretI in selBeg.lineIndex to selEnd.lineIndex
                {
                    var cp = edn.cursorPos
                    cp.lineIndex = caretI
                    if cp.charPosInLine > edn.lines[cp.lineIndex]!.length()
                    {
                        continue
                    }

                    var posCaret = edn.caretRect(cp)
                    posCaret.x -= .scrollPos.x
                    posCaret.y -= .scrollPos.y
                    painter.fillRect(posCaret, colorCaret)
                }
            }
            else
            {
                var posCaret = edn.caretRect(edn.cursorPos)
                posCaret.x -= .scrollPos.x
                posCaret.y -= .scrollPos.y
                painter.fillRect(posCaret, colorCaret)
            }
        }

        if gutterWidth > 0
        {
            painter.popClippingRect()
            .paintLineNumbers(painter)
        }

        // Scroll size
        edn.loadedContentHeight = cast(f32, (edn.countVisibleLines * size.y))
        y = Math.max(edn.residentContentOffset + edn.loadedContentHeight, edn.estimatedContentHeight)
        if wrapping
        {
            maxx = 0
        }
        else
        {
            // The caret after the longest line needs its own width, and some air past it keeps
            // typing at the end of a line from scrolling at every rune. That air is not content:
            // it widens a document that already overflows the view, and never makes a document
            // whose every line fits scroll for it.
            let caretWidth = edn.overwriteMode ? size.x : (size.y > 0 ? 1.0 : 0.0)
            let content    = maxx + caretWidth
            let air        = content + CaretAir
            maxx = content > clientRect.width ? air : Math.min(air, clientRect.width)

            // A line measured offscreen may extend farther once its fallback face is resolved.
            if not edn.recomputeScroll
            {
                maxx = Math.max(maxx, edn.scrollWnd.scrollSize.x)
            }
        }

        edn.recomputeScroll = false
        edn.recomputeWrap   = false
        edn.scrollWnd.setScrollSize(maxx, y)

        // Force visible caret
        if edn.forceCaretVisible
        {
            edn.forceCaretVisible = false
            edn.ensureCaretIsVisibleInternal(edn.forceCaretVisibleCenter)
            edn.forceSelectionVisible = false
        }
    }
}

impl RichEditView
{
    // Frames the visible runes the owner asked to mark.
    private mtd paintTextMarks(painter: *Painter)
    {
        let edn = unwrap .ed
        if not edn.queryTextMarks
        {
            return
        }

        var marks: Array!{RichEditTextMark}
        edn.queryTextMarks(ref marks)
        for mark in marks
        {
            let index = mark.cursor.lineIndex
            if index < edn.firstVisibleLineView or
               index > edn.lastVisibleLineView or
               index >= edn.lines.count or
               mark.cursor.charPosInLine >= edn.lines[index]!.length()
            {
                continue
            }

            let corner = edn.cursorDisplayPosition(mark.cursor)
            let size   = edn.runeSize(edn.lines[index], mark.cursor.charPosInLine, corner.x)
            painter.drawRect({corner.x - .scrollPos.x, corner.y - size.y - .scrollPos.y, size.x, size.y}, mark.color, 1)
        }
    }

    // Display rows have a fixed pitch. Check only the viewport before requesting a fresh layout.
    private mtd visibleWrapIsProvisional(editor: *RichEditCtrl, originY, lineHeight, viewportBottom: f32)->bool
    {
        let top    = Math.ceil((.scrollPos.y - originY) / lineHeight) - 1
        let bottom = Math.floor((.scrollPos.y + viewportBottom - originY) / lineHeight) + 1
        let count  = cast(f32, editor.lines.count)
        let first  = cast(u64, Math.clamp(top, 0, count))
        let end    = cast(u64, Math.clamp(bottom, 0, count))
        for i in first until end where editor.lines[i]!.provisionalWrap
        {
            return true
        }

        return false
    }

    private mtd wrapReachesViewport(editor: *RichEditCtrl, lineIndex: u64, originY, lineHeight: f32)->bool
    {
        var index = lineIndex + 1
        var endY  = originY + lineHeight
        while index < editor.lines.count and editor.lines[index]!.wordWrap
        {
            endY += lineHeight
            if endY >= .scrollPos.y
            {
                return true
            }

            index += 1
        }

        return false
    }

    mtd forceVisibleCaret()
    {
        if .timerCaret
        {
            .visibleCaret = true
            .timerCaret.restart()
            .invalidate()
        }
    }

    // Paints the number of each visible logical line, right-aligned two blank advances before the
    // text. A wrapped continuation carries no number of its own.
    mtd paintLineNumbers(painter: *Painter)
    {
        let edn = unwrap .ed
        if edn.firstVisibleLineView >= edn.lines.count
        {
            return
        }

        let fontR = edn.font().getFont(edn.styles[0].fontMode)
        if not fontR
        {
            return
        }

        let font   = nnFont(fontR)
        let colors = .themeColors()
        let right  = edn.leftMargin() - 2 * edn.xGlyphSize().x
        let bottom = .scrollPos.y + .clientRect().height

        var number = edn.firstLineNumber
        for before in edn.firstVisibleLineView where not edn.lines[before]!.wordWrap
        {
            number += 1
        }

        var index = edn.firstVisibleLineView
        while index < edn.lines.count
        {
            let line = unwrap edn.lines[index]
            if line.drawingRect.y > bottom
            {
                break
            }

            if not line.wordWrap
            {
                if line.isVisible()
                {
                    let text  = Format.toString("%", number)
                    let width = Painter.measureString(text, font).width
                    let color = index == edn.cursorPos.lineIndex ? colors.richEdit_Text : colors.richEdit_TextSpecial
                    painter.drawString(right - width, line.drawingRect.y - .scrollPos.y, text, font, color)
                }

                number += 1
            }

            index += 1
        }
    }

    mtd paintString(bc: *PaintContext, x, y: f32, str: string, strStyle: RichEditRuneStyle, shaped: *ShapedRun, visible: bool, clipLeft, clipRight: f32)->f32
    {
        let edn     = unwrap .ed
        let painter = bc.painter

        let fontR = edn.font().getFont(strStyle.fontMode)
        if not fontR or not str.count
        {
            return x
        }

        let font = nnFont(fontR)

        let info       = Painter.computeTextDrawInfo(font, 1.0, .deviceScale())
        let snapPixels = info.snapPixels
        Painter.shapeRunInto(shaped, str, info.drawFont, searchSystemFallback: visible)

        var right = x
        for glyph in shaped.glyphs
        {
            right = Painter.advanceTextX(right, glyph.offsetX, glyph.advanceX, info).rightX
        }

        if not visible
        {
            return right
        }

        let first = shaped.hasInk ? Math.min(x, right, x + shaped.inkBounds.x) : Math.min(x, right)
        let last  = shaped.hasInk ? Math.max(x, right, x + shaped.inkBounds.right()) : Math.max(x, right)
        if first > clipRight or last < clipLeft
        {
            return right
        }

        // Background rectangle. Its edges land on whole device pixels, so the backgrounds of two
        // adjacent runs meet without a seam; the run itself ends at its exact pen position.
        if strStyle.colBk.a
        {
            let left = snapPixels ? Math.round(x * info.deviceScale) / info.deviceScale : x
            let end  = snapPixels ? Math.round(right * info.deviceScale) / info.deviceScale : right
            var rect: Math.Rectangle
            rect.x      = left
            rect.y      = y
            rect.width  = Math.max(end - left, 0.0)
            rect.height = edn.xGlyphSize().y
            painter.fillRect(rect, strStyle.colBk)
        }

        painter.drawShapedRun(x, y, shaped, font, Brush.createSolid(strStyle.colFg), strStyle.underline)
        return right
    }

    mtd paintLine(bc: *PaintContext, lineIndex: u64, py: f32, visible: bool)->f32
        where ends any Painter
    {
        let edn  = unwrap .ed
        let line = unwrap edn.lines[lineIndex]
        let y    = py

        // Dummy character for empty lines, so that a selected line display something
        var dummyChar  = ' '_rune
        var dummyStyle = 0_u8
        var count      = line.length()
        var pChar      = cast([*] rune, ref dummyChar)
        var pStyle     = cast([*] u8, ref dummyStyle)
        if count
        {
            pChar  = line.chars.storage()
            pStyle = line.styles.storage()
        }
        else
        {
            count = 1
        }

        // Measure the whole line for scrolling, but submit glyphs only where the current
        // scissor can show them. The margin covers device snapping and bitmap subpixel variants.
        let painter   = bc.painter
        let transform = painter.transform()
        let clip      = painter.clippingRect()
        let cull      = painter.hasClippingRect() and
                        transform.isTranslationOnly() and
                        painter.contentScale() == .deviceScale()
        let margin    = Math.max(2.0, 2 / painter.contentScale())
        let clipLeft  = cull ? clip.x - transform.tx - margin : Swag.F32.NegInf
        let clipRight = cull ? clip.right() - transform.tx + margin : Swag.F32.Inf

        var shaped: ShapedRun
        var str:    String
        str.reserve(line.length())

        var oldStyle, newStyle: RichEditRuneStyle
        oldStyle = edn.styles[0]
        var x = edn.leftMargin() - .scrollPos.x

        let sel0 = edn.selectionStart()
        let sel1 = edn.selectionEnd()
        let size = edn.xGlyphSize()

        var i = 0_u64
        while i < count
        {
            defer
            {
                i      += 1
                pChar  += 1
                pStyle += 1
            }

            newStyle = edn.styles[deref pStyle]

            let cr = deref pChar
            let isTabulation = cr == '\t'

            var selected = false
            if visible and edn.hasSelRect
            {
                var cp1: RichEditCursor
                cp1.charPosInLine = i
                cp1.lineIndex     = lineIndex
                var charPos = edn.cursorDisplayPosition(cp1)
                charPos.y -= size.y * 0.5
                if edn.selRectangle.contains(charPos)
                {
                    selected = true
                }
            }
            else if visible
            {
                if (lineIndex > sel0.lineIndex and lineIndex < sel1.lineIndex) or
                   (lineIndex != sel1.lineIndex and
                    lineIndex == sel0.lineIndex and
                    i >= sel0.charPosInLine) or
                   (lineIndex != sel0.lineIndex and
                    lineIndex == sel1.lineIndex and
                    i < sel1.charPosInLine) or
                   (lineIndex == sel0.lineIndex and
                    sel0.lineIndex == sel1.lineIndex and
                    i >= sel0.charPosInLine and
                    i < sel1.charPosInLine)
                {
                    selected = true
                }
            }

            if selected
            {
                if .hasFocus()
                {
                    newStyle = edn.stylesSelect[0]
                }
                else if edn.flags.has(.ShowFocusSel)
                {
                    newStyle = edn.stylesSelect[1]
                }

                if not newStyle.colFg.a
                {
                    newStyle.colFg = edn.styles[deref pStyle].colFg
                }

                newStyle.fontMode  = edn.styles[deref pStyle].fontMode
                newStyle.underline = edn.styles[deref pStyle].underline
            }

            // A blank is marked over its own advance rather than replaced by a printable rune,
            // whose different width would move every rune after it away from the caret.
            let markBlank = edn.flags.has(.DrawBlanks) and cr == ' ' and pChar != ref dummyChar

            // Paint accumulated string if we have a change of style
            let styleChange = newStyle != oldStyle
            if styleChange or isTabulation or markBlank
            {
                x        = .paintString(bc, x, y, str, oldStyle, ref shaped, visible, clipLeft, clipRight)
                oldStyle = newStyle
                str.clear()
            }

            if isTabulation
            {
                let x1 = x
                x += edn.tabAdvance(cast(s32, x), searchSystemFallback: visible)

                // Background color for tabulations
                if visible and oldStyle.colBk.a
                {
                    bc.painter.fillRect(Math.Rectangle{x1, y, x - x1, size.y}, oldStyle.colBk)
                }

                // A tabulation is a line across its whole advance, ended by a bar at the stop.
                if visible and edn.flags.has(.DrawBlanks)
                {
                    let color  = .themeColors().richEdit_TextSpecial
                    let middle = Math.round(y + size.y * 0.5)
                    let left   = x1 + size.x * 0.25
                    let right  = x - size.x * 0.25
                    if right > left
                    {
                        bc.painter.fillRect(Math.Rectangle{left, middle, right - left, 1}, color)
                        bc.painter.fillRect(Math.Rectangle{right - 1, middle - size.y * 0.2, 1, size.y * 0.4 + 1}, color)
                    }
                }
            }
            else if markBlank
            {
                let x1 = x
                str += cr
                x   = .paintString(bc, x, y, str, newStyle, ref shaped, visible, clipLeft, clipRight)
                str.clear()
                if visible
                {
                    bc.painter.fillCircle((x1 + x) * 0.5, y + size.y * 0.5, Math.max(size.x * 0.1, 1), .themeColors().richEdit_TextSpecial)
                }
            }
            else
            {
                str += cr
            }
        }

        // Remaining string
        if not str.isEmpty()
        {
            let x1 = .paintString(bc, x, y, str, oldStyle, ref shaped, visible, clipLeft, clipRight)
            x = x1
        }

        // A soft wrap continues on the next display line and has no source break to mark.
        if visible and
           edn.flags.has(.DrawLineEndings) and
           lineIndex + 1 < edn.lines.count and
           not edn.lines[lineIndex + 1]!.wordWrap
        {
            let end   = line.length() ? x : edn.leftMargin() - .scrollPos.x
            let style = RichEditRuneStyle{colFg: .themeColors().richEdit_TextSpecial}
            discard .paintString(bc, end, y, "¶", style, ref shaped, true, clipLeft, clipRight)
        }

        return x + .scrollPos.x
    }
}
