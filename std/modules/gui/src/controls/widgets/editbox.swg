#global public

using Core, Pixel

// Selects the background and border geometry of an [[Gui.EditBox]].
enum EditBoxForm
{
    Rectangle            // Uses a rectangular background and standard border.
    RoundedRectangle     // Uses a rounded rectangular background and border.
    Flat                 // Uses a flat background and border.
    Transparent          // Draws no background unless validation fails.
}

// Selects the input an [[Gui.EditBox]] accepts and validates.
enum EditBoxInputMode
{
    Text                // Accepts unrestricted UTF-8 text.
    SignedInteger       // Accepts a signed 64-bit integer in the configured range.
    UnsignedInteger     // Accepts an unsigned 64-bit integer in the configured range.
    FloatingPoint       // Accepts a 64-bit floating-point value in the configured range.
    Hexadecimal         // Accepts an unsigned 64-bit hexadecimal value in the configured range.
}

// Reports the outcome of validating the content of an [[Gui.EditBox]].
enum EditBoxCheckResult
{
    Incomplete         // Allows an incomplete prefix, such as "-" or an exponent prefix, while editing.
    Valid              // Accepts the content.
    InvalidSilent      // Rejects the latest edit without showing an error state.
    InvalidVisible     // Keeps the content and shows an error state.
}

// Configures editing, alignment, clearing, and file-drop behavior of an [[Gui.EditBox]].
#[Swag.EnumFlags]
enum EditBoxFlags
{
    None = 0     // Uses editable left-aligned text without a clear button.

    // Makes the box an edit of its own that Enter and Escape end.
    //
    // Enter submits it, Escape puts back the text the box held when it took the focus, and both
    // release the focus and keep the key. This is for a box that stands for a passing task —
    // renaming an item in place, filtering a list — and never for a field of a form, whose Enter
    // belongs to the dialog's default action. A form field's Escape returns focus to the dialog
    // without restoring its text; a second Escape dismisses the dialog.
    ReleaseFocusOnEnterOrEscape
    ReadOnly         // Prevents edits while preserving focus and selection.
    RightAligned     // Aligns text to the trailing edge.
    ClearButton      // Shows a clear button while content is non-empty.

    // Makes a file dragged from the desktop replace the content with its path.
    //
    // This is what a field naming a document is for: one file dropped anywhere on the box
    // fills it, exactly as picking that file from a browse dialog would, and the box emits its
    // usual change notification. A drag carrying several files is refused, because a single
    // field has nothing to say about the others. Without this flag a box still takes dropped
    // *text*, which is what every text field on the desktop does.
    AcceptFileDrop
}

// Edits and validates a single line of text, optionally as a bounded numeric value.
struct EditBox
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.
    }

    textStorage: String     // Current UTF-8 text content.

    public
    {
        sigTextChanged: SigArray!{func||(*Wnd)}     // Emitted once after text changes.
        sigCommitted:   SigArray!{func||(*Wnd)}     // Emitted on focus loss unless the edit is cancelled.
        sigFocusLost:   SigArray!{func||(*Wnd)}     // Emitted after keyboard focus is lost.
        sigSubmitted:   SigArray!{func||(*Wnd)}     // Emitted when Enter is pressed.
        sigCancelled:   SigArray!{func||(*Wnd)}     // Emitted when Escape is pressed.

        readonly
        {
            icon:           Icon              // Optional leading icon.
            unit:           String            // Optional trailing unit, such as "kg".
            reading:        String            // Faint reading at the trailing edge, such as how many results a search found.
            prefix:         String            // Optional leading word written in the field before the text, such as the axis "x".
            form  = EditBoxForm.Rectangle     // Current background geometry.
            flags = EditBoxFlags.None         // Active interaction and presentation options.
            maximumLength:  s32               // Maximum rune count, or zero for no limit.
            leadingMargin:  f32               // Extra leading inset in logical units, for words a parent writes before the text.
            trailingMargin: f32               // Extra trailing inset in logical units.
            validator:      maybe func||(*EditBox)->EditBoxCheckResult     // Custom validator, or null for built-in validation.

            using inputMode: union(EditBoxInputMode)     // Current validation mode and bounds of numeric input.
            {
                case .SignedInteger: minMaxS64: struct {min, max: s64} = {min: Swag.S64.Min, max: Swag.S64.Max}          // Signed integer bounds
                case .UnsignedInteger, .Hexadecimal: minMaxU64: struct {min, max: u64} = {min: 0, max: Swag.U64.Max}     // Unsigned integer bounds
                case .FloatingPoint: minMaxF64: struct {min, max: f64} = {min: -Swag.F64.Max, max: Swag.F64.Max}         // Floating-point bounds
            } = .Text
        }
    }

    // Text the box held when it took the focus. It is what Escape puts back, so an edit
    // the reader backs out of leaves the value the surface around it had written here.
    originalText: String

    aniBk:     BlendColor = {speed: 4}     // Color animation of the background.
    aniBorder: BlendColor = {speed: 4}     // Color animation of the border.

    isInvalid:          bool                  // Whether the content is invalid.
    isHot:              bool                  // Whether the mouse is over the box.
    isDragging:         bool                  // Whether the user is selecting text with the mouse.
    selBeg, selEnd:     u64                   // Selection anchor and caret, as byte offsets.
    #[Swag.View]
    timerCaret:         maybe *Timer          // Timer driving the caret blink.
    #[Swag.View]
    clearBtn:           maybe *IconButton     // Clear button, while shown.
    #[Swag.View]
    fileDropHighlight:  maybe *FileDropHighlight
    clearBtnTextMargin: f32      // Text margin reserved for the clear button.
    visibleCaret:       bool     // Whether the blinking caret is currently drawn.
    posSelBeg:          f32      // X position of the selection anchor, in pixels.
    posSelEnd:          f32      // X position of the caret, in pixels.
    scrollPosX:         f32      // Horizontal scroll offset.
    countRunes:         s32      // Number of runes in the text.
}

impl IWnd for EditBox
{
    // Handles gaining and losing keyboard focus.
    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        switch evt.kind
        {
        case .Gained:
            .originalText = .textStorage
            .timerCaret   = .surface!.app.addTimer(500_ms, me)
            .visibleCaret = true
            .computeCaretPos()
            .invalidate()

        case .Lost:

            // A Lost callback can redirect focus before the incoming editor receives Gained.
            // Retire this caret before callbacks can start another focus transition.
            if .timerCaret
            {
                .surface!.app.removeTimer(.timerCaret)
                .timerCaret = null
            }

            .visibleCaret = false
            .sigCommitted.call(me)
            .sigFocusLost.call(me)
            .invalidate()

        default:
            break
        }
    }

    // Renders the EditBox, including background, border, text, selection and caret.
    mtd impl onPaint(evt: *PaintEvent)
    {
        .syncClearButton()

        let bc      = evt.paintContext
        let painter = evt.paintContext.painter

        let theme   = .theme()
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let rects   = .themeRects()

        var subRectBk:     maybe *ThemeImageRect
        var subRectBorder: maybe *ThemeImageRect
        var colorBk:       Color
        var colorBorder:   Color
        var colorText:     Color
        var colorUnit:     Color

        switch .form
        {
        case .Rectangle, .Transparent:
            subRectBk     = ref rects.edit_SquareBk
            subRectBorder = ref rects.edit_SquareBorder

        case .RoundedRectangle:
            subRectBk     = ref rects.edit_RoundBk
            subRectBorder = ref rects.edit_RoundBorder

        case .Flat:
            subRectBk     = ref rects.edit_FlatBk
            subRectBorder = ref rects.edit_FlatBorder
        }

        colorText = colors.edit_Text
        colorUnit = colors.edit_TextUnit

        switch
        {
        case bc.isDisabled:
            colorBorder = colors.edit_DisabledBorder
            colorBk     = colors.edit_DisabledBk
            colorText   = colors.edit_DisabledText
            colorUnit   = colors.edit_DisabledText

        // A rejected value or visible keyboard focus replaces the hairline with a stronger
        // outline on a field that draws its own border.
        case .isInvalid:
            colorBorder = colors.edit_ErrorBorder
            colorBk     = colors.edit_ErrorBk
            if subRectBorder == ref rects.edit_SquareBorder
            {
                subRectBorder = ref rects.edit_SquareStrongBorder
            }

        case .flags.has(.ReadOnly):

            // Shown but not editable: render like a disabled box so it reads as read-only,
            // while the widget stays focusable (it can be navigated to and copied from).
            colorBorder = colors.edit_DisabledBorder
            colorBk     = colors.edit_DisabledBk
            colorText   = colors.edit_DisabledText
            colorUnit   = colors.edit_DisabledText

        case .hasFocus():
            colorBk     = colors.edit_FocusBk
            colorBorder = .isHot ? colors.edit_HotBorder : colors.edit_Border
            if .hasVisibleFocus()
            {
                colorBorder = colors.edit_FocusBorder
                if subRectBorder == ref rects.edit_SquareBorder
                {
                    subRectBorder = ref rects.edit_SquareStrongBorder
                }
            }

        // On a floating sheet — a dialog — the surface is the field's own fill, so a field at rest
        // there is a well of the window's ground, which the focus lifts out of.
        case .isHot:
            colorBorder = colors.edit_HotBorder
            colorBk     = .standsOnSheet() ? colors.edit_WellBk : colors.edit_HotBk

        default:
            colorBorder = colors.edit_Border
            colorBk     = .standsOnSheet() ? colors.edit_WellBk : colors.edit_Bk
        }

        .aniBk.apply(me, colorBk)
        .aniBorder.apply(me, colorBorder)

        var clientRect = .clientRect()
        if .form != .Transparent
        {
            theme.drawSubRect(painter, clientRect, subRectBk, .aniBk.cur())
        }

        if .form != .Transparent or .isInvalid
        {
            theme.drawSubRect(painter, clientRect, subRectBorder, .aniBorder.cur())
        }

        clientRect = .editRect()

        // Icon, plainly centered: the line beside it is centered on its own capitals, so the two
        // are level on the middle of the box and stay level whatever face the box is set in.
        if .icon.isValid()
        {
            // The icon follows the value ink, so an unavailable box does not keep a full-ink
            // glyph beside a greyed value.
            .icon.paint(bc.painter, clientRect.x, clientRect.vertCenter() - .icon.sizeY * 0.5, colorText)
            clientRect.x     += .icon.sizeX + metrics.iconText_Margin
            clientRect.width -= .icon.sizeX + metrics.iconText_Margin
        }

        // Placeholder note
        if not .name.isEmpty() and .textStorage.isEmpty()
        {
            var format: RichStringFormat
            format.palette[0]    = colors.edit_Note
            format.vertAlignment = .OpticalCenter
            format.flags         = .Clip
            format.font          = .font()
            Theme.drawIconText(bc.painter, clientRect, {}, ref .name, format, metrics.iconText_Margin)
        }

        // Caret rectangle and the snapped run width are reused below to place the
        // selection, the content and the caret. Text is measured with the same pixel
        // snapping it is drawn with, otherwise the drawn run is a touch wider than
        // measured and the last glyph spills past the clip (or the trailing unit sits
        // a few pixels off). This must match caretRect/computeCaretPos so the caret
        // tracks the scrolled text. The scroll offset itself is computed by
        // updateScroll (which mirrors this clientRect) so it can be unit-tested.
        let fontR    = nnFont(.font().regular)
        let caretPos = .caretRect()
        let sizeX    = Painter.measureStringSnapped(.textStorage.toString(), fontR, deviceScale: .deviceScale())
        .updateScroll()

        painter.pushClippingRect(clientRect)
        painter.translateTransform(-.scrollPosX, 0)

        // The one line the box holds is centered on the band it is read on, not on its line box:
        // set in the fixed-width family a box centered the other way puts its text a couple of
        // pixels above the middle of its frame, and beside a box set in the interface family a
        // couple of pixels below it. The selection and the caret follow the line, so they are
        // placed from the same Y.
        let y = fontR.opticalLineTop(clientRect.vertCenter())

        // Selection
        if .selBeg != .selEnd and .hasFocus()
        {
            var pos = clientRect
            if .flags.has(.RightAligned)
            {
                pos.x = pos.right() - sizeX + .posSelBeg
            }
            else
            {
                pos.x += .posSelBeg
            }

            pos.x      -= .rightTextMargin()
            pos.y      = y
            pos.height = fontR.height
            pos.width  = .posSelEnd - .posSelBeg
            bc.painter.fillRect(pos, colors.edit_SelectedBk)
        }

        // Content
        let editRight = clientRect.right()
        if .flags.has(.RightAligned)
        {
            clientRect.x = clientRect.right() - sizeX - .rightTextMargin()
        }

        bc.painter.drawString(clientRect.x, y, .textStorage, fontR, colorText)

        // Left-aligned boxes let the unit trail the value inside the scrolled content.
        if not .unit.isEmpty() and not .flags.has(.RightAligned)
        {
            bc.painter.drawString(clientRect.x + sizeX + metrics.editBox_UnitMargin, y, .unit, fontR, colorUnit)
        }

        // Caret
        if .visibleCaret and .hasFocus()
        {
            // Snap the caret to whole device pixels so it stays a crisp bar on
            // scaled displays.
            var cp = caretPos
            cp.x     = painter.snapToDeviceX(cp.x)
            cp.width = painter.hairline(cp.width)
            painter.fillRect(cp, colors.edit_Caret)
        }

        painter.popClippingRect()
        painter.translateTransform(.scrollPosX, 0)

        // The reading stands after the text, outside the scroll, in the faint ink.
        if not .reading.isEmpty()
        {
            let mono = .readingFont()
            let edit = .editRect()
            discard paintTextLine(bc.painter, edit.right() + metrics.iconText_Margin, edit.vertCenter(), .reading, mono, colors.faintText)
        }

        // Right-aligned boxes pin the unit to the right edge, outside the scroll
        // transform, so it stays put while the value text scrolls underneath.
        if not .unit.isEmpty() and .flags.has(.RightAligned)
        {
            let unitW = Painter.measureString(.unit, fontR).width
            bc.painter.drawString(editRight - unitW, y, .unit, fontR, colorUnit)
        }

        // The prefix stands at the leading edge, outside the scrolled text and its clip, in the
        // ink of the unit.
        if not .prefix.isEmpty()
        {
            bc.painter.drawString(.paddedClientRect().x, y, .prefix, fontR, colorUnit)
        }
    }

    // Processes mouse interaction with the EditBox (clicks, drags, hover, wheel).
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let pos = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Wheel:
            evt.accepted = false
            return

        case .DoubleClick:
            if evt.button != .Left
            {
                break
            }

            let word = .wordRangeAt(.selEnd)
            .setSelection(word.start, word.end)

        case .Pressed:
            if evt.button != .Left
            {
                break
            }

            let x = .byteIndexAt(pos.x)
            .setSelection(x, x)
            .forceVisibleCaret()
            evt.accepted = true
            .isDragging  = true
            .captureMouse()

        case .Released:
            if evt.button != .Left
            {
                break
            }

            if .isDragging
            {
                .releaseMouse()
            }

            .isDragging  = false
            evt.accepted = true

        case .Move:
            if not .isDragging
            {
                break
            }

            evt.accepted = true
            let x = .byteIndexAt(pos.x)
            .setSelection(.selBeg, x)

        case .Enter:
            .isHot = true
            .invalidate()

        case .Leave:
            .isHot = false
            .invalidate()

        default:
            break
        }
    }

    // Takes text, and optionally a file path, released on the box.
    //
    // The caret follows the pointer while the payload hovers, so the reader sees where the text
    // will land before letting go. A path always replaces the whole content, because a field
    // naming one document has no second place to put it. Only copy and link are ever answered:
    // this box never asks a source to delete what it dragged, and a file is read, not moved.
    mtd impl onDragDropEvent(evt: *DragDropEvent)
    {
        let takesFile = .flags.has(.AcceptFileDrop) and evt.data.singleFile() != null
        let takesText = not takesFile and evt.data.hasText()
        if evt.kind == .Leave
        {
            .fileDropHighlight?.leave()
        }

        if .flags.has(.ReadOnly) or (not takesFile and not takesText)
        {
            evt.accepted = false
            return
        }

        let effect = pickDropEffect(evt.allowed & (DropEffect.Copy | DropEffect.Link), evt.modifiers)
        if takesFile
        {
            if evt.kind == .Leave or evt.kind == .Drop or effect == .None
            {
                .fileDropHighlight?.leave()
            }
            else
            {
                if not .fileDropHighlight
                {
                    .fileDropHighlight = FileDropHighlight.create(me, "")
                }

                .fileDropHighlight.showTargetIn(.clientRect())
            }

            if evt.kind == .Drop and effect != .None
            {
                .setFocus()
                .setText(evt.data.singleFile())
            }

            evt.effect = effect
            return
        }

        switch evt.kind
        {
        case .Enter:
            .isHot = true
            .invalidate()

        case .Leave:
            .isHot = false
            .invalidate()

        case .Over:
            .moveCaretToDropPoint(evt.surfacePos)

        case .Drop:
            .isHot = false
            .setFocus()
            .moveCaretToDropPoint(evt.surfacePos)
            .insertLine(evt.data.text.toString())
        }

        evt.effect = effect
    }

    // Blinking caret timer handler.
    mtd impl onTimerEvent(_: *TimerEvent)
    {
        .visibleCaret = not .visibleCaret

        // Repaint the whole (small) edit box on each blink. Invalidating only the
        // caret rectangle is fragile: the caret is painted inside the horizontal
        // scroll transform (translateTransform(-scrollPosX)), so for a scrolled
        // right-aligned box a caret-rect in widget space lands far off, and the
        // surface unions it into a huge dirty region drawn as a black bar. A full
        // (bounded) invalidate has no rectangle to misplace.
        .invalidate()
    }

    // Handles keyboard input (navigation, edition, clipboard shortcuts, etc.).
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind == .Pressed
        {
            evt.accepted = .keyPressed(evt.key, evt.modifiers)
            if evt.accepted
            {
                .forceVisibleCaret()
            }
        }
        else if evt.kind == .Character and not .flags.has(.ReadOnly)
        {
            if evt.character < 32
            {
                evt.accepted = false
            }
            else
            {
                .forceVisibleCaret()
                .insertRune(evt.character)
            }
        }
    }
}

private impl EditBox
{
    // Keeps the optional clear button in sync with the current flags and text.
    mtd syncClearButton()
    {
        let mustShow = .flags.has(.ClearButton) and not .textStorage.isEmpty()
        if not mustShow
        {
            if .clearBtn
            {
                .clearBtn.destroy()
                .clearBtn = null
                .clearBtnTextMargin = 0
                .applyLayout()
            }

            return
        }

        if not .clearBtn
        {
            .clearBtn = IconButton.create(me, .theme().icon(ThemeIcons.WndClose, 18), {0, 0, 24, 24})
            .clearBtn.dockStyle = .Right
            .clearBtn.setForm(IconButtonForm.Circle)
            .clearBtn.sigPressed += func|edit = me|(_)
            {
                edit.setText(null)
                edit.setFocus()
            }

            .clearBtnTextMargin = .clearBtn.position.width + .themeMetrics().iconText_Margin
            .applyLayout()
        }
    }

    // Handles individual key presses as well as shortcut combinations.
    mtd keyPressed(key: Input.Key, modifiers: Input.KeyModifiers)->bool
    {
        let ctrl  = modifiers.has(.Control)
        let shift = modifiers.has(.Shift)

        switch key
        {
        case .A:
            if ctrl and not shift
            {
                .setSelection(0, .textStorage.length)
                return true
            }

        case .Insert:
            if ctrl and not shift and .selBeg != .selEnd
            {
                return Clipboard.copyText(.selectedText())
            }
            else if shift and not ctrl
            {
                .insertLine(Clipboard.getString().toString())
                return true
            }

        case .C:
            if ctrl and .selBeg != .selEnd
            {
                return Clipboard.copyText(.selectedText())
            }

        case .X:
            if ctrl and .selBeg != .selEnd
            {
                discard Clipboard.copyText(.selectedText())
                .deleteSelection()
                return true
            }

        case .V:
            if ctrl
            {
                .insertLine(Clipboard.getString().toString())
                return true
            }

        // Enter and Escape belong to the box only when it is an edit of its own — see
        // [[Gui.EditBoxFlags.ReleaseFocusOnEnterOrEscape]]. A plain field is one control of the
        // window around it: it says what happened through its signals and hands the key on, so
        // Enter presses the dialog's default action. Escape first returns focus to the dialog;
        // another Escape can then dismiss it.
        case .Return:
            .sigSubmitted.call(me)
            if not .flags.has(.ReleaseFocusOnEnterOrEscape)
            {
                return false
            }

            .releaseFocus()
            return true

        case .Escape:
            if not .flags.has(.ReleaseFocusOnEnterOrEscape)
            {
                .sigCancelled.call(me)
                return false
            }

            .cancelEdit(.topView())
            return true

        case .Left:
            if not shift and .selBeg != .selEnd
            {
                .selEnd = .selectionStartIndex()
            }
            else if ctrl
            {
                .selEnd = .moveCaretLeftStartWord(.selEnd)
            }
            else
            {
                .selEnd = .moveCaretLeft(.selEnd)
            }

            if shift
            {
                .setSelection(.selBeg, .selEnd)
            }
            else
            {
                .setSelection(.selEnd, .selEnd)
            }

            return true

        case .Right:
            if not shift and .selBeg != .selEnd
            {
                .selEnd = .selectionEndIndex()
            }
            else if ctrl
            {
                .selEnd = .moveCaretRightEndWord(.selEnd)
            }
            else
            {
                .selEnd = .moveCaretRight(.selEnd)
            }

            if shift
            {
                .setSelection(.selBeg, .selEnd)
            }
            else
            {
                .setSelection(.selEnd, .selEnd)
            }

            return true

        case .Home:
            if shift
            {
                .setSelection(.selBeg, 0)
            }
            else
            {
                .setSelection(0, 0)
            }

            return true

        case .End:
            if shift
            {
                .setSelection(.selBeg, .textStorage.length)
            }
            else
            {
                .setSelection(.textStorage.length, .textStorage.length)
            }

            return true

        case .Back:
            if .flags.has(.ReadOnly)
            {
                return true
            }

            if .selBeg == .selEnd
            {
                if not .selBeg
                {
                    return true
                }

                .selBeg = .moveCaretLeft(.selBeg)
            }

            .deleteSelection()
            return true

        case .Delete:
            if .flags.has(.ReadOnly)
            {
                return true
            }

            if .selBeg == .selEnd
            {
                .selEnd = .moveCaretRight(.selBeg)
            }

            .deleteSelection()
            return true

        default:
            break
        }

        return false
    }

    // Collapses the selection onto the character a dragged payload is hovering.
    mtd moveCaretToDropPoint(surfacePos: Math.Point)
    {
        let x = .byteIndexAt(.surfaceToLocal(surfacePos).x)
        .setSelection(x, x)
        .forceVisibleCaret()
    }

    // Inserts an arbitrary UTF-8 string (after deleting the current selection).
    mtd insertString(str: maybe string)
    {
        let safeStr = str orelse ""
        Utf8.visitRunes(safeStr) #code(r)
        {
            .insertRune(r)
        }
    }

    // Inserts a text that comes from elsewhere as one line, unless the box is read-only.
    //
    // The line breaks that end it are dropped, and each run of other control characters becomes a space.
    mtd insertLine(text: string)
    {
        if .flags.has(.ReadOnly)
        {
            return
        }

        var pendingSpace = false
        Utf8.visitRunes(text) #code(r)
        {
            if r < ' '
            {
                pendingSpace = true
                continue
            }

            if pendingSpace
            {
                .insertRune(' ')
                pendingSpace = false
            }

            .insertRune(r)
        }
    }

    // Inserts a raw UTF-8 slice without validation.
    mtd insertUtf8(s: string)
    {
        .deleteSelectionPrivate()
        .textStorage.insert(.selEnd, s)
        .setSelection(.selEnd + s.count, .selEnd + s.count)
        .countRunes += 1
    }

    // Classifies a borrowed parse error while its catch capture still owns the payload.
    mtd classifyParseResult(err: maybe any, eat: u32, overflow: bool)->EditBoxCheckResult
    {
        if err is Errors.ParseIncompleteError
        {
            return .Incomplete
        }

        if err is Errors.OverflowError
        {
            return .InvalidVisible
        }

        if err != null or eat != .textStorage.length
        {
            return .InvalidSilent
        }

        if overflow
        {
            return .InvalidVisible
        }

        return .Valid
    }

    // Validates the current content according to inputMode or custom callback.
    internal mtd checkContent()->EditBoxCheckResult
    {
        var res = EditBoxCheckResult.Valid
        if .validator
        {
            res = .validator(me)
        }
        else
        {
            switch .inputMode
            {
            case .SignedInteger:
                var errOutcome: Swag.Error
                var val:        #decltype(expect StrConv.parseS64(.textStorage))
                catch { val = try StrConv.parseS64(.textStorage) } into errOutcome
                let err = errOutcome.value()
                res = .classifyParseResult(err, val.eat, val.ovf)
                if res == .Valid and (val.value < .minMaxS64.min or val.value > .minMaxS64.max)
                {
                    res = .InvalidVisible
                }

            case .UnsignedInteger:
                var errOutcome: Swag.Error
                var val:        #decltype(expect StrConv.parseU64(.textStorage))
                catch { val = try StrConv.parseU64(.textStorage) } into errOutcome
                let err = errOutcome.value()
                res = .classifyParseResult(err, val.eat, val.ovf)
                if res == .Valid and (val.value < .minMaxU64.min or val.value > .minMaxU64.max)
                {
                    res = .InvalidVisible
                }

            case .Hexadecimal:
                var errOutcome: Swag.Error
                var val:        #decltype(expect StrConv.parseX64(.textStorage))
                catch { val = try StrConv.parseX64(.textStorage) } into errOutcome
                let err = errOutcome.value()
                res = .classifyParseResult(err, val.eat, val.ovf)
                if res == .Valid and (val.value < .minMaxU64.min or val.value > .minMaxU64.max)
                {
                    res = .InvalidVisible
                }

            case .FloatingPoint:
                var errOutcome: Swag.Error
                var val:        #decltype(expect StrConv.parseF64(.textStorage))
                catch { val = try StrConv.parseF64(.textStorage) } into errOutcome
                let err = errOutcome.value()
                res = .classifyParseResult(err, val.eat, val.ovf)
                if res == .Valid and (val.value < .minMaxF64.min or val.value > .minMaxF64.max)
                {
                    res = .InvalidVisible
                }

            case .Text:
                break
            }
        }

        .isInvalid = res == .InvalidVisible

        return res
    }

    // Returns the number of runes in the current selection.
    mtd selectedRuneCount()->s32
    {
        return cast(s32, Utf8.countRunes(.selectedText()))
    }

    // Inserts a single Unicode rune in place of the selection, enforcing maximum length and validation.
    //
    // A rune the validator rejects silently leaves the text, the selection, and the rune count as
    // they were.
    mtd insertRune(r: rune)
    {
        if .maximumLength and .countRunes - .selectedRuneCount() >= .maximumLength
        {
            return
        }

        // Convert rune to UTF-8.
        var utf8: [5] u8
        let cpt = Utf8.fromUnicode(utf8, [r])
        if not cpt
        {
            return
        }

        utf8[cpt] = 0

        // Determine whether we need to validate the content.
        let mustValidate = .validator or not (.inputMode is .Text)
        if not mustValidate
        {
            .insertUtf8(Swag.makeString(ref utf8[0], cpt))
            .notifyChanged()
            return
        }

        let saveText   = .textStorage
        let saveSelBeg = .selBeg
        let saveSelEnd = .selEnd
        let saveCount  = .countRunes
        .insertUtf8(Swag.makeString(ref utf8[0], cpt))

        let res = .checkContent()
        if res == .InvalidSilent
        {
            .textStorage = saveText
            .setSelection(saveSelBeg, saveSelEnd)
            .countRunes = saveCount
        }
        else
        {
            .notifyChanged()
        }
    }

    #[Swag.Inline]
    {
        // Returns the first byte of the current selection.
        internal mtd const selectionStartIndex() => .selBeg <= .selEnd ? .selBeg : .selEnd

        // Returns the last byte of the current selection.
        internal mtd const selectionEndIndex() => .selBeg <= .selEnd ? .selEnd : .selBeg
    }

    // Returns the selected text, valid until the content changes.
    mtd const selectedText()->string => .textStorage.toString()[.selectionStartIndex() until .selectionEndIndex()]

    // Deletes the current selection without emitting change notifications.
    #[Swag.Discardable]
    mtd deleteSelectionPrivate()->bool
    {
        if .selBeg == .selEnd
        {
            return false
        }

        .checkSelection()

        let selB = .selectionStartIndex()
        let selE = .selectionEndIndex()
        if selB == .textStorage.length
        {
            return false
        }

        .countRunes -= cast(s32, Utf8.countRunes(.textStorage[selB to selE - 1]))
        .textStorage.remove(selB, selE - selB)
        discard .checkContent()

        .setSelection(selB, selB)
        return true
    }

    // Returns the client rectangle adjusted by padding and right margin.
    mtd editRect()->Math.Rectangle
    {
        var rect = .paddedClientRect()
        rect.x     += .leadingMargin
        rect.width -= .leadingMargin
        rect.moveRight(-.trailingMargin - .clearBtnTextMargin - .readingRoom())
        return rect
    }

    // Returns the room the reading takes at the trailing edge, its air before it included.
    internal mtd readingRoom()->f32
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        if .reading.isEmpty()
        {
            return 0
        }

        return Painter.measureString(.reading, .readingFont()).width + .themeMetrics().iconText_Margin
    }

    // Returns the face of the reading: a measure, in the fixed-width face one step smaller.
    internal mtd readingFont()->*Font
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches => .theme().createDefaultFontFs(.themeMetrics().defaultFontSize - 2)

    // Returns the left padding for text rendering (accounts for icon).
    internal mtd leftTextMargin()->f32
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        var rect = .editRect()
        if .icon.isValid()
        {
            rect.x += .icon.sizeX + .themeMetrics().iconText_Margin
        }

        return rect.x
    }

    // Returns the right padding for text rendering (accounts for 'unit').
    mtd rightTextMargin()->f32
    {
        if not .flags.has(.RightAligned)
        {
            return 0
        }

        if .unit.isEmpty()
        {
            return 0
        }

        let font = nnFont(.font().regular)
        return Painter.measureString(.unit, font).width + .themeMetrics().editBox_UnitMargin
    }

    // Returns the padding vector for the current visual form.
    mtd formPadding()->Math.Vector4
    {
        switch #complete .form
        {
        case .Rectangle:        return .themeMetrics().editBox_SquarePadding
        case .RoundedRectangle: return .themeMetrics().editBox_RoundPadding
        case .Flat:             return .themeMetrics().editBox_FlatPadding
        case .Transparent:      break
        }

        return {}
    }

    // Returns the width the box needs to display the widest value of its numeric input range.
    //
    // The value is measured with the current font and chrome, and is zero for text input.
    internal mtd numericPreferredWidth()->f32
    {
        let fontR = .font().regular
        if not fontR
        {
            return 0
        }

        let font = nnFont(fontR)

        var lo, hi: String
        switch .inputMode
        {
        case .UnsignedInteger:
            lo = Format.toString("%", .minMaxU64.min)
            hi = Format.toString("%", .minMaxU64.max)

        case .SignedInteger:
            lo = Format.toString("%", .minMaxS64.min)
            hi = Format.toString("%", .minMaxS64.max)

        case .FloatingPoint:
            lo = Format.toString("%{f2}", .minMaxF64.min)
            hi = Format.toString("%{f2}", .minMaxF64.max)

        default:
            return 0
        }

        let textW = Math.max(Painter.measureString(lo.toString(), font).width, Painter.measureString(hi.toString(), font).width)

        // Derive the box width from the box's *actual* text area (so border, form
        // padding, right margin, unit and clear button are all accounted for),
        // plus one extra digit of breathing room for the caret.
        let chrome = Math.max(.position.width - .editRect().width, 0.0) + .rightTextMargin()
        return Math.ceil(textW) + chrome + Painter.measureString("00", font).width
    }

    // Forces the caret to become visible and restarts its blink timer.
    mtd forceVisibleCaret()
    {
        if .timerCaret
        {
            .visibleCaret = true
            .timerCaret.restart()
        }
    }

    // Computes the caret rectangle in surface coordinates.
    internal mtd caretRect()->Math.Rectangle
    {
        var result: #returntype

        var clientRect = .editRect()
        if .icon.isValid()
        {
            let textLeft = .leftTextMargin()
            clientRect.width -= textLeft - clientRect.x
            clientRect.x     = textLeft
        }

        result = clientRect
        let fontR = .font().regular
        let font  = nnFont(fontR)
        if not .textStorage.isEmpty()
        {
            if .flags.has(.RightAligned)
            {
                let sizeX = Painter.measureStringSnapped(.textStorage.toString(), font, deviceScale: .deviceScale())
                result.x = clientRect.right() - sizeX + .posSelEnd - 2
            }
            else
            {
                result.x += .posSelEnd
            }
        }
        else if .flags.has(.RightAligned)
        {
            result.x = clientRect.right() - .posSelEnd - 2
        }

        result.x      -= .rightTextMargin()
        result.height = font.height
        result.y      = font.opticalLineTop(clientRect.vertCenter())

        result.width = 2
        return result
    }

    // Converts an X mouse position into a byte index inside "text".
    mtd byteIndexAt(xmouse: f32)->u64
    {
        if not .textStorage.length
        {
            return 0
        }

        let font   = nnFont(.font().regular)
        let shaped = Painter.shapeRun(.textStorage.toString(), font)

        // Hit-test against the same snapped advances the glyphs are drawn with, so a click lands on
        // the glyph the caret will be painted next to.
        var x = xmouse + .scrollPosX
        if .flags.has(.RightAligned)
        {
            let width = Painter.measureStringSnapped(ref shaped, deviceScale: .deviceScale())
            x -= .editRect().right() - .rightTextMargin() - width
        }
        else
        {
            x -= .leftTextMargin()
        }

        // The caret goes to the nearer edge of the character under the pointer.
        var edge = 0_f32
        var idx  = 0_u64
        while idx < .textStorage.length
        {
            let next     = .moveCaretRight(idx)
            let nextEdge = Painter.measureStringSnapped(ref shaped, next, .deviceScale())
            if x < (edge + nextEdge) * 0.5
            {
                return idx
            }

            edge = nextEdge
            idx  = next
        }

        return idx
    }

    // Returns the word that touches byte `at`, or the blanks around it when no word does.
    mtd wordRangeAt(at: u64)->struct { start, end: u64 }
    {
        let bytes  = .textStorage.toSlice()
        let before = .moveCaretLeft(at)
        let blank  = (at >= bytes.count or Latin1.isSpace(bytes[at])) and
                     (before == at or Latin1.isSpace(bytes[before]))

        var start = at
        while start
        {
            let previous = .moveCaretLeft(start)
            if Latin1.isSpace(bytes[previous]) != blank
            {
                break
            }

            start = previous
        }

        var end = at
        while end < bytes.count and Latin1.isSpace(bytes[end]) == blank
        {
            end = .moveCaretRight(end)
        }

        return {start, end}
    }

    // Updates cached caret and selection pixel positions.
    mtd computeCaretPos()
    {
        if .focusedWindow() != me
        {
            return
        }

        let fontR = .font().regular
        let font  = nnFont(fontR)

        // Carets and selection rectangles must sit on the same pixel-snapped advances
        // the glyph run is drawn with (see measureStringSnapped). Measuring with the
        // raw, unsnapped advances lets a per-glyph rounding error accumulate, so the
        // caret drifts further from the real glyph edge the longer the text is. This
        // holds for both alignments, so both use the snapped measure.
        let text = .textStorage.toString()
        .posSelBeg, .posSelEnd = Painter.measureStringSnapped(text, font, .selEnd, deviceScale: .deviceScale())
        if .selBeg != .selEnd
        {
            .posSelBeg = Painter.measureStringSnapped(text, font, .selBeg, deviceScale: .deviceScale())
        }
    }

    // Moves caret left to the start of the previous word.
    mtd moveCaretLeftStartWord(sel: u64)->u64
    {
        if not sel
        {
            return sel
        }

        var s = sel
        s = .moveCaretLeft(s)
        if s == sel
        {
            return sel
        }

        let test = not Latin1.isSpace(.textStorage.storage()[s])
        for
        {
            let ns = .moveCaretLeft(s)
            if ns == s
            {
                break
            }

            if Latin1.isSpace(.textStorage.storage()[ns]) == test
            {
                return s
            }

            s = ns
        }

        return 0
    }

    // Moves caret right to the end of the current/next word.
    mtd moveCaretRightEndWord(sel: u64)->u64
    {
        if sel == .textStorage.length
        {
            return sel
        }

        let test = not Latin1.isSpace(.textStorage.storage()[sel])
        var s    = sel
        while s != .textStorage.length
        {
            s = .moveCaretRight(s)
            if s != .textStorage.length and Latin1.isSpace(.textStorage.storage()[s]) == test
            {
                return s
            }
        }

        return .textStorage.length
    }

    // Moves caret left by one rune.
    mtd moveCaretLeft(sel: u64)->u64
    {
        if not sel
        {
            return sel
        }

        let str         = Swag.makeString(.textStorage.buffer, sel)
        let {c: _, eat} = Utf8.decodeLastRune(str)
        return sel - eat
    }

    // Moves caret right by one rune.
    mtd moveCaretRight(sel: u64)->u64
    {
        if sel == .textStorage.length
        {
            return sel
        }

        let str         = Swag.makeString(.textStorage.buffer + sel, .textStorage.length - sel)
        let {c: _, eat} = Utf8.decodeRune(str)
        return sel + eat
    }

    // Clamps selection indices and triggers repaint.
    mtd checkSelection()
    {
        .selBeg = Math.min(.selBeg, .textStorage.length)
        .selEnd = Math.min(.selEnd, .textStorage.length)
        .invalidate()
    }

    // Emits sigTextChanged, recomputes caret, updates the clear button, and repaints.
    mtd notifyChanged()
    {
        .sigTextChanged.call(me)
        .computeCaretPos()
        .syncClearButton()
        .invalidate()
    }
}

internal impl EditBox
{
    // Keeps a programmatically replaced query caret visible for the next painted frame.
    mtd revealCaret() => .forceVisibleCaret()

    // Recomputes the horizontal scroll offset so the caret stays inside the visible
    // edit rectangle. Driven by onPaint (it mirrors the exact clientRect paint
    // uses), and exposed at module scope so the scroll/clip behaviour can be
    // exercised headlessly — painting needs a renderer, this does not.
    mtd updateScroll()
    {
        let fontR   = nnFont(.font().regular)
        let metrics = .themeMetrics()

        var clientRect = .editRect()
        if .icon.isValid()
        {
            clientRect.x     += .icon.sizeX + metrics.iconText_Margin
            clientRect.width -= .icon.sizeX + metrics.iconText_Margin
        }

        let caretPos  = .caretRect()
        let decalX    = Math.min(Painter.measureString("X", fontR).width * 10, clientRect.width * 0.5)
        let sizeX     = Painter.measureStringSnapped(.textStorage.toString(), fontR, deviceScale: .deviceScale())
        let maxDecalX = sizeX - decalX

        if caretPos.x - clientRect.x < .scrollPosX
        {
            .scrollPosX = caretPos.x - clientRect.x - decalX
        }
        else if caretPos.x - clientRect.x >= .scrollPosX + clientRect.width
        {
            .scrollPosX = Math.min(caretPos.x - clientRect.x - decalX, maxDecalX)
        }

        // Never stay scrolled past what the current size can show. The caret logic
        // above scrolls the text when the box is too small, but it only reacts to the
        // caret leaving the visible window, not to the box growing back. Clamp the
        // scroll to the content extent so a box that regains room shows its text from
        // a natural position instead of staying half-scrolled with empty space.
        if .flags.has(.RightAligned)
        {
            let maxScroll = Math.max(sizeX - clientRect.width, 0)
            .scrollPosX = Math.clamp(.scrollPosX, -maxScroll, 0)
        }
        else
        {
            var contentWidth = sizeX
            if not .unit.isEmpty()
            {
                contentWidth += metrics.editBox_UnitMargin + Painter.measureString(.unit, fontR).width
            }

            // Reserve room for the caret that sits *after* the last character. Without
            // it, a box scrolled to the end of its text aligns the text's right edge
            // with the clip, so the trailing caret (whose left edge then lands exactly
            // on clientRect.right()) is fully clipped and appears to vanish.
            contentWidth += caretPos.width

            let maxScroll = Math.max(contentWidth - clientRect.width, 0)
            .scrollPosX = Math.min(Math.max(.scrollPosX, 0), maxScroll)

            // The trigger above mostly reasons about the caret left edge, but the
            // visible object is the full caret rectangle. Keep the final clamped
            // scroll honest so the 2px caret cannot remain half-clipped at the right.
            let caretLeft  = caretPos.x - clientRect.x
            let caretRight = caretPos.right() - clientRect.x
            if caretLeft < .scrollPosX
            {
                .scrollPosX = caretLeft
            }
            else if caretRight > .scrollPosX + clientRect.width
            {
                .scrollPosX = caretRight - clientRect.width
            }
        }
    }

    // Caret rectangle and the visible edit rectangle it is clipped against, both in
    // widget space after the current horizontal scroll (i.e. exactly what paint draws
    // and clips). Exposed for tests asserting the caret is not clipped at either edge.
    mtd caretClip()->struct { caret: Math.Rectangle, view: Math.Rectangle }
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        var caret = .caretRect()
        caret.x -= .scrollPosX
        return {caret, view: .editRect()}
    }
}

impl EditBox
{
    // Creates a single-line edit box.
    #[Swag.Discardable]
    func create(parent: *Wnd, content: maybe string, position: Math.Rectangle = {}, id: maybe WndId = null, flags: EditBoxFlags = .None)->*EditBox
        where ends parent.children
        where result keeps parent
    {
        Swag.assert(parent != null)
        var pos = position
        if pos.height == 0
        {
            pos.height = parent.themeMetrics().editBox_Height
        }

        if pos.width == 0
        {
            pos.width = parent.themeMetrics().editBox_Width
        }

        let result = Wnd.create!{EditBox}(parent, null, pos, id)
        result.setAllPaddings(result.themeMetrics().editBox_SquarePadding)
        result.flags       = flags
        result.focusPolicy = .Tab
        result.wndFlags    |= .NoFocusRing
        result.setText(content, false)
        return result
    }

    // Deletes the selected text.
    mtd deleteSelection()
        where ends .children
    {
        if .flags.has(.ReadOnly)
        {
            return
        }

        if .deleteSelectionPrivate()
        {
            .notifyChanged()
        }
    }

    // Selects the bytes from `start` to `end` and places the caret at `end`.
    //
    // Both offsets are clamped to the text length; `end` may precede `start`.
    mtd setSelection(start, end: u64)
    {
        .selBeg = start
        .selEnd = end
        .checkSelection()
        .computeCaretPos()
    }

    // Selects the whole content.
    mtd selectAll()
    {
        .setSelection(0, .textStorage.length)
    }

    // Changes the placeholder displayed while content is empty.
    mtd setPlaceholder(placeholder: maybe string)
        where ends .name
    {
        .name.set(placeholder)
        .invalidate()
    }

    // Replaces the content and, when `notify` is true, emits one [[Gui.EditBox.sigTextChanged]].
    //
    // Each rune goes through the same checks as typing: runes past the maximum length, and
    // runes the input mode rejects without an error state, are dropped.
    mtd setText(str: maybe string, notify = true)
        where ends .children
    {
        if .textStorage == str
        {
            return
        }

        .sigTextChanged.disable()
        .textStorage.clear()
        .selBeg, .selEnd = 0
        .countRunes      = 0
        .insertString(str)
        .sigTextChanged.enable()
        if notify
        {
            .notifyChanged()
        }
        else
        {
            .computeCaretPos()
            .syncClearButton()
            .invalidate()
        }
    }

    // Returns the current text.
    mtd const text()->string => .textStorage.toString()

    // Restores the text captured when focus was gained.
    mtd restoreOriginalText()
        where ends .children
    {
        .setText(.originalText)
    }

    // Restores the text captured on focus gain and requests focus for `target`.
    //
    // Emits [[Gui.EditBox.sigCancelled]] after restoring the text. If focus moves,
    // [[Gui.EditBox.sigFocusLost]] still runs, but [[Gui.EditBox.sigCommitted]] does not.
    // Bind value-writing callbacks to `sigCommitted` so cancelling leaves the model unchanged.
    mtd cancelEdit(target: *Wnd)
        where ends .children
    {
        .sigCommitted.disable()
        defer .sigCommitted.enable()
        .restoreOriginalText()
        .sigCancelled.call(me)
        if target.focusPolicy != .None
        {
            target.setFocus()
        }
        else
        {
            .releaseFocus()
        }
    }

    // Selects unrestricted built-in text input; a custom validator still applies.
    mtd setTextInput()
    {
        .inputMode = .Text
        .isInvalid = false
        .invalidate()
    }

    // Accepts signed 64-bit integers from `min` to `max` inclusive.
    mtd setSignedIntegerRange(min = Swag.S64.Min, max = Swag.S64.Max)
    {
        Swag.assert(min <= max, "minimum cannot exceed maximum")
        .inputMode = .SignedInteger{min, max}
        discard .checkContent()
        .invalidate()
    }

    // Accepts unsigned 64-bit integers from `min` to `max` inclusive.
    mtd setUnsignedIntegerRange(min = 0_u64, max = Swag.U64.Max)
    {
        Swag.assert(min <= max, "minimum cannot exceed maximum")
        .inputMode = .UnsignedInteger{min, max}
        discard .checkContent()
        .invalidate()
    }

    // Accepts unsigned hexadecimal integers from `min` to `max` inclusive.
    mtd setHexadecimalRange(min = 0_u64, max = Swag.U64.Max)
    {
        Swag.assert(min <= max, "minimum cannot exceed maximum")
        .inputMode = .Hexadecimal{min, max}
        discard .checkContent()
        .invalidate()
    }

    // Accepts 64-bit floating-point values from `min` to `max` inclusive.
    mtd setFloatingPointRange(min = -Swag.F64.Max, max = Swag.F64.Max)
    {
        Swag.assert(min <= max, "minimum cannot exceed maximum")
        .inputMode = .FloatingPoint{min, max}
        discard .checkContent()
        .invalidate()
    }

    // Sets the visual form of the EditBox.
    mtd setForm(form: EditBoxForm)
    {
        if .form == form
        {
            return
        }

        .form = form

        switch #complete .form
        {
        case .Rectangle:        .setAllPaddings(.themeMetrics().editBox_SquarePadding)
        case .RoundedRectangle: .setAllPaddings(.themeMetrics().editBox_RoundPadding)
        case .Flat:             .setAllPaddings(.themeMetrics().editBox_FlatPadding)
        case .Transparent:      .setAllPaddings(0)
        }

        .invalidate()
    }

    // Adds and removes interaction options.
    mtd updateFlags(add: EditBoxFlags = .None, remove = EditBoxFlags.None)
        where ends .children
    {
        var newFlags = .flags
        newFlags.add(add)
        newFlags.remove(remove)
        if .flags == newFlags
        {
            return
        }

        .flags = newFlags
        .syncClearButton()
        .invalidate()
    }

    // Changes the leading icon.
    mtd setIcon(icon: Icon)
        where .icon.imageList keeps icon
        where .icon keeps icon.imageList
    {
        .icon = icon
        .invalidate()
    }

    // Changes the trailing unit.
    mtd setUnit(unit: maybe string)
        where ends .unit
    {
        .unit = unit orelse ""
        .invalidate()
    }

    // Sets the faint reading shown at the trailing edge, such as "3 results" after a search.
    //
    // An empty string removes the reading, and the text determines the room reserved for it.
    mtd setReading(reading: string)
        where ends .reading
    {
        if .reading == reading
        {
            return
        }

        .reading = reading
        .invalidate()
    }

    // Changes the maximum rune count; zero removes the limit.
    mtd setMaximumLength(length: s32)
    {
        Swag.assert(length >= 0, "maximum length cannot be negative")
        .maximumLength = length
    }

    // Writes `prefix` faint at the leading edge of the field, before the text, such as the axis of a coordinate.
    mtd setPrefix(prefix: maybe string)
        where ends .prefix
    {
        .prefix = String.from(prefix orelse "")
        let font = nnFont(.font().regular)
        .setLeadingMargin(.prefix.isEmpty() ? 0 : Painter.measureString(.prefix, font).width + .themeMetrics().editBox_UnitMargin)
        .invalidate()
    }

    // Changes the extra leading inset, where a parent writes words before the text.
    mtd setLeadingMargin(margin: f32)
    {
        Swag.assert(margin >= 0, "leading margin cannot be negative")
        if .leadingMargin == margin
        {
            return
        }

        .leadingMargin = margin
        .invalidate()
    }

    // Changes the extra trailing inset.
    mtd setTrailingMargin(margin: f32)
    {
        Swag.assert(margin >= 0, "trailing margin cannot be negative")
        if .trailingMargin == margin
        {
            return
        }

        .trailingMargin = margin
        .invalidate()
    }

    // Changes the custom validator; null restores built-in validation.
    mtd setValidator(validator: maybe func||(*EditBox)->EditBoxCheckResult)
        where .validator keeps validator
    {
        .validator = validator
        discard .revalidate()
    }

    // Rechecks the current text and refreshes its validation indicator.
    //
    // Use this when state read by the custom validator changes. The installed validator, text,
    // selection, and focus remain unchanged; no edit or commit notification is sent.
    mtd revalidate()->EditBoxCheckResult
    {
        let result = .checkContent()
        .invalidate()
        return result
    }

    // Returns the selected byte range; `end` is the caret and may precede `start`.
    mtd const selection()->struct { start: u64, end: u64 } => {start: .selBeg, end: .selEnd}

    // Returns whether the current content is valid.
    mtd const isValid()->bool => not .isInvalid
}

// Makes `ed` read as a value rather than as a box: mono, without a frame at rest, taking the frame
// of a field only while the keyboard edits it.
//
// A column of values — beside sliders, after a colour swatch — then reads as a column of figures,
// as the property pictures write it, and still says it can be typed in the moment it is.
internal func setReadingForm(ed: *EditBox)
    where ends any FontCache.fonts
    where ends any FontCache.glyphCaches
{
    let metrics = ed.themeMetrics()
    ed.setForm(.Transparent)
    ed.style.setFont(ed.theme().createDefaultFontFs(metrics.defaultFontSize - 1), .Regular)
    ed.hookOnEvent = func|ed|(_, evt)
    {
        switch evt
        {
        case FocusEvent as focus: ed.setForm(focus.kind == .Gained ? .Rectangle : .Transparent)
        }

        return false
    }
}

impl EditBox
{
    // Reports whether the field stands on a floating sheet, such as a dialog.
    internal mtd standsOnSheet()->bool
    {
        let srf = .surface
        return srf != null and srf.flags.has(.Sheet)
    }
}
