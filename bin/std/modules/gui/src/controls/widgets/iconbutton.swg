#global public

using Core, Pixel

// Selects icon button background geometry.
enum IconButtonForm
{
    Rectangle            // Uses a rectangular background.
    Circle               // Uses a circular background.
    RoundedRectangle     // Uses a rounded rectangular background.
}

// Configures icon button interaction and content presentation.
#[Swag.EnumFlags]
enum IconButtonFlags
{
    None = 0          // Uses a plain button with normal background and label placement.
    Radio             // Checks once on activation and remains checked until changed programmatically.
    Toggle            // Toggles the checked state on every activation.
    Popup             // Requests an owned popup after activation.
    CenterContent     // Centers the combined icon, label, and arrow group.
    IconOnly          // Hides the label while preserving the icon and arrow.
    Flat              // Omits all background and checked-state fills.
    Overlay           // Paints translucent interaction feedback over the content.
    Underline         // Draws a faint rule under the words and the arrow, as a choice set inside a sentence.
}

// Selects arrow placement and direction around icon button content.
enum IconButtonArrowPosition
{
    None              // Draws no arrow.
    Left              // Places a left-pointing arrow before the content.
    Top               // Places an upward arrow above the content.
    Right             // Places a right-pointing arrow after the content.
    RightUpward       // Places an upward arrow after the content.
    RightDownward     // Places a downward arrow after the content.
    Bottom            // Places a downward arrow below the content.
}

// Selects label placement relative to the icon.
enum IconButtonTextPosition
{
    Left       // Places the label before the icon.
    Top        // Places the label above the icon.
    Right      // Places the label after the icon.
    Bottom     // Places the label below the icon.
}

// Selects checked-state indicator placement.
enum IconButtonCheckIndicator
{
    None       // Draws no separate checked-state indicator, and reads as pressed while checked.
    Ink        // Draws no indicator either, and says it is checked with the checked ink alone.
    Frame      // Draws the selection ground and an Arc outline around the complete button.
    Bottom     // Draws a two-pixel Arc rule along the bottom edge.
    Top        // Draws a two-pixel Arc rule along the top edge.
    Left       // Draws a two-pixel Arc rule along the left edge.
    Right      // Draws a two-pixel Arc rule along the right edge.
    Full       // Fills the button with the selection ground inside a faint Arc ring.
}

// Displays an icon action with optional label, checked state, arrow, and owned popup.
struct IconButton
{
    public
    {
        using button: Button     // Embedded button behavior and presentation.

        sigPopupClosed:    SigArray!{func||(*Wnd)}     // Emitted before the owned popup is destroyed.
        sigPopupRequested: SigArray!{func||(*Wnd)}     // Emitted when activation requests popup creation.
        sigCheckedChanged: SigArray!{func||(*Wnd)}     // Emitted after user activation changes checked state.
        iconPainter:       maybe func||(*IconButton, *PaintContext, Math.Rectangle, PaintItemFlags)     // Custom icon painter, or null for `icon`.

        readonly
        {
            iconColor: Color                                   // Fallback for an icon without an intrinsic tint; transparent uses the theme.
            textColor: Color                                   // Explicit label color, or transparent for theme color.
            form           = IconButtonForm.Rectangle          // Background geometry.
            checkIndicator = IconButtonCheckIndicator.Full     // Checked-state indicator placement.
            arrowPosition  = IconButtonArrowPosition.None      // Optional arrow placement and direction.
            textPosition   = IconButtonTextPosition.Bottom     // Label placement relative to the icon.
            flags          = IconButtonFlags.None              // Active interaction and content options.
            isChecked: bool                                    // Whether the button is checked.
        }
    }

    // Whether the button is a quiet control, whose chevron follows its words closely.
    quiet: bool

    // The popup this button owns while it is open, and the background animation.
    aniBk: BlendColor     // Color animation of the background.
    popup: maybe *Wnd          // Popup currently shown by this button.
}

// Returns the chevron a given arrow placement points with.
//
// `RightUpward` and `RightDownward` place the arrow where `Right` does and point it elsewhere,
// which is why the placement alone cannot say which glyph to draw.
private func arrowGlyph(position: IconButtonArrowPosition)->ThemeIcons
{
    switch #complete position
    {
    case .Left:                   return .ChevronLeft
    case .Top, .RightUpward:      return .ChevronUp
    case .Right:                  return .ChevronRight
    case .Bottom, .RightDownward: return .ChevronDown
    case .None:                   return .ChevronDown
    }
}

impl IWnd for IconButton
{
    mtd impl onThemeEvent(evt: *ThemeEvent)
    {
        if .parent is SurfaceWnd as frame
        {
            frame.applyChromeTheme(me, evt)
        }

        .invalidate()
        .sendResizeEvent()
    }

    // Reports the room the icon, the label, and the arrow need.
    //
    // The label sits beside the icon or under it, so the axis it grows along follows
    // [[Gui.IconButton.textPosition]]: a toolbar showing captions widens with a longer
    // translation rather than crowding it. A button hiding its label
    // ([[Gui.IconButtonFlags.IconOnly]]) answers for its icon alone.
    mtd impl measureContent(_: Math.Point)->Math.Point
    {
        let metrics = .themeMetrics()

        var iconWidth  = .iconWidth != 0 ? .iconWidth : .icon.sizeX
        var iconHeight = .iconHeight != 0 ? .iconHeight : .icon.sizeY
        if not .icon.isValid()
        {
            iconWidth  = 0
            iconHeight = 0
        }

        var width  = iconWidth
        var height = iconHeight

        let showsLabel = not .name.isEmpty() and not .flags.has(.IconOnly)
        if showsLabel
        {
            .name.compute()
            var format: RichStringFormat
            format.font = .font()
            Painter.computeLayout({0, 0, MaxTextLayoutExtent, MaxTextLayoutExtent}, ref .name, format, .deviceScale())

            let labelWidth  = .name.boundRect.width
            let labelHeight = .name.boundRect.height
            switch #complete .textPosition
            {
            case .Left, .Right:
                width  += labelWidth + (iconWidth != 0 ? metrics.btnIcon_SpacingTextH : 0)
                height = Math.max(height, labelHeight)

            case .Top, .Bottom:
                width  = Math.max(width, labelWidth)
                height += labelHeight + (iconHeight != 0 ? metrics.btnIcon_SpacingTextV : 0)
            }
        }

        // The arrow stands on one side of the whole group, with its own margin and spacing. It is
        // a chevron of the theme icon set, so its box is square whichever way it points.
        let arrowSize   = metrics.btnIcon_ArrowSize
        let arrowMargin = .flags.has(.CenterContent) ? 0 : metrics.btnIcon_MarginArrow
        switch #complete .arrowPosition
        {
        case .None:
            break

        case .Left, .Right, .RightUpward, .RightDownward:
            width  += arrowSize + arrowMargin + .arrowGap()
            height = Math.max(height, arrowSize)

        case .Top, .Bottom:
            width  = Math.max(width, arrowSize)
            height += arrowSize + arrowMargin + metrics.btnIcon_SpacingArrowV
        }

        return Math.Point{width + .padding.x + .padding.z, height + .padding.y + .padding.w}
    }

    mtd impl onHookEvent(evt: IEvent)
    {
        if not .popup
        {
            return
        }

        if evt is MouseEvent as ptr where ptr.kind == .Pressed
        {
            if ptr.target == me or ptr.target == .popup
            {
                return
            }

            if ptr.target and .popup.isAncestorOf(ptr.target)
            {
                return
            }

            .hidePopup()
        }

        // A press no window hears, in another application or on the ground that moves the window,
        // is a click outside the popup too.
        if evt is NotifyEvent as ptr where ptr.kind == .PressedElsewhere
        {
            .hidePopup()
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .hidePopup()
    }

    mtd impl onStateEvent(evt: *StateEvent)
    {
        .button.IWnd.onStateEvent(evt)
        if evt.kind == .Hide or evt.kind == .Disable
        {
            .aniBk.reset()
        }
    }

    mtd impl onApplyStateEvent(evt: *CommandStateEvent)
    {
        if evt.id != .id
        {
            return
        }

        if evt.updatedFields.has(.ToolTip)
        {
            .toolTip = evt.toolTip
        }

        if evt.updatedFields.has(.Checked) and .isChecked != evt.checked
        {
            evt.accepted = true
            .isChecked   = evt.checked
            .invalidate()
        }

        .button.IWnd.onApplyStateEvent(evt)
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let bc      = evt.paintContext
        let theme   = .theme()
        let colors  = .themeColors()
        let rects   = .themeRects()
        let metrics = .themeMetrics()
        var icon    = .icon

        var subRectBk:    maybe *ThemeImageRect
        var colorBk:      Color
        var colorIcon:    Color
        var colorText:    Color
        var colorChecked: Color

        switch .form
        {
        case .Rectangle:        subRectBk = ref rects.btnIcon_SquareBk
        case .Circle:           subRectBk = ref rects.btnIcon_RoundBk
        case .RoundedRectangle: subRectBk = ref rects.btnIcon_RoundSquareBk
        }

        // The form is the shape, so the focus ring follows it and a circular tool is never
        // marked with a box. It is published even for a flat button, which paints no box: the
        // ring is the only edge such a button has, and it stands for the form all the same.
        //
        // The checked frame answers to the form for the same reason. It is drawn over the fill the
        // hovered state leaves under it, so a corner the two do not share is a corner where the
        // mark cuts across its own button: a square tool marked with a rounded hairline reads as
        // two controls stacked rather than as one that is picked.
        .focusRingRadius = subRectBk!.radius

        // Framed choices use the same pointer feedback before and after selection.
        let framed = .checkIndicator == .Frame
        var paintFlags: PaintItemFlags = .None
        switch
        {
        case bc.isDisabled:
            colorBk      = .isChecked and framed ? colors.btnIcon_CheckedFrameDisabledBk : (.isChecked ? colors.btnIcon_CheckedDisabledBk : colors.btnIcon_DisabledBk)
            colorIcon    = .isChecked ? colors.btnIcon_CheckedDisabledIcon : colors.btnIcon_DisabledIcon
            colorText    = .isChecked ? colors.btnIcon_CheckedDisabledText : colors.btnIcon_DisabledText
            colorChecked = framed ? colors.btnIcon_CheckedFrameDisabledBorder : colors.btnIcon_CheckedDisabledMark

        case (.isPressed or .isChecked) and .checkIndicator == .None:
            colorBk      = .isChecked ? colors.btnIcon_CheckedPressedBk : colors.btnIcon_PressedBk
            colorIcon    = colors.btnIcon_PressedIcon
            colorText    = colors.btnIcon_PressedText
            colorChecked = colors.btnIcon_CheckedPressedMark

        case .isPressed:
            colorBk      = framed ? colors.btnIcon_CheckedFramePressedBk : (.isChecked ? colors.btnIcon_CheckedPressedBk : colors.btnIcon_PressedBk)
            colorIcon    = .isChecked ? colors.btnIcon_CheckedPressedIcon : colors.btnIcon_PressedIcon
            colorText    = .isChecked ? colors.btnIcon_CheckedPressedText : colors.btnIcon_PressedText
            colorChecked = framed ? colors.btnIcon_CheckedFramePressedBorder : colors.btnIcon_CheckedPressedMark

        case .isHot:
            colorBk      = framed ? colors.btnIcon_CheckedFrameHotBk : (.isChecked ? colors.btnIcon_CheckedHotBk : colors.btnIcon_HotBk)
            colorIcon    = .isChecked ? colors.btnIcon_CheckedHotIcon : colors.btnIcon_HotIcon
            colorText    = .isChecked ? colors.btnIcon_CheckedHotText : colors.btnIcon_HotText
            colorChecked = framed ? colors.btnIcon_CheckedFrameHotBorder : colors.btnIcon_CheckedHotMark

        default:
            colorBk      = .isChecked and framed ? colors.btnIcon_CheckedFrameBk : (.isChecked ? colors.btnIcon_CheckedBk : colors.btnIcon_Bk)
            colorIcon    = .isChecked ? colors.btnIcon_CheckedIcon : colors.btnIcon_Icon
            colorText    = .isChecked ? colors.btnIcon_CheckedText : colors.btnIcon_Text
            colorChecked = framed ? colors.btnIcon_CheckedFrameBorder : colors.btnIcon_CheckedMark
        }

        if bc.isDisabled
        {
            paintFlags.add(.Disabled)
        }

        if .isChecked
        {
            paintFlags.add(.Checked)
        }

        if .isHot
        {
            paintFlags.add(.Hot)
        }

        if .isPressed
        {
            paintFlags.add(.Pressed)
        }

        if .iconColor.a
        {
            colorIcon = .iconColor
        }

        if .textColor.a
        {
            colorText = .textColor
        }

        if .critical and not bc.isDisabled
        {
            colorIcon = colors.critical
            colorText = colors.critical
        }

        // Background. A flat button paints no box in any state; an overlay button paints its
        // hot/pressed/checked state as a translucent layer over the content instead (drawn at the
        // end of this method). Both are useful for inline affordances (a color swatch, the reset
        // arrow) where a solid themed fill would clash with the row background, especially over a
        // selected (accent) row.
        let clientRect = .clientRect()
        let flat       = .flags.has(.Flat)
        let overlay    = .flags.has(.Overlay)

        if not flat and not overlay
        {
            .aniBk.apply(me, colorBk)
            theme.drawSubRect(bc.painter, clientRect, subRectBk, .aniBk.cur())
        }

        // A checked button says so with a mark of its own, unless it was told to draw none:
        // `None` then reads as pressed and `Ink` keeps the checked ink, and both leave the box
        // exactly as the state colors above left it.
        let marked = not flat and
                     not overlay and
                     .isChecked and
                     .checkIndicator != .None and
                     .checkIndicator != .Ink
        if marked and framed
        {
            if .form == .RoundedRectangle
            {
                theme.drawSubRect(bc.painter, clientRect, ref rects.btnIcon_CheckedRing, colorChecked)
            }
            else
            {
                bc.painter.drawRoundRect(clientRect, subRectBk.radius, subRectBk.radius, colorChecked, 1)
            }
        }
        else if marked
        {
            // A rule on one edge is the two-pixel Arc underline of a tab; a full mark is the
            // selection ground inside a faint Arc ring, which keeps the cell an object on any ground.
            switch .checkIndicator
            {
            case .Bottom:
                theme.drawSubRect(bc.painter, clientRect, ref rects.btnIcon_CheckedBottom, bc.isDisabled ? colors.btnIcon_CheckedDisabledMark : colors.btnIcon_CheckedRule)

            case .Top:
                theme.drawSubRect(bc.painter, clientRect, ref rects.btnIcon_CheckedTop, bc.isDisabled ? colors.btnIcon_CheckedDisabledMark : colors.btnIcon_CheckedRule)

            case .Left:
                theme.drawSubRect(bc.painter, clientRect, ref rects.btnIcon_CheckedLeft, bc.isDisabled ? colors.btnIcon_CheckedDisabledMark : colors.btnIcon_CheckedRule)

            case .Right:
                theme.drawSubRect(bc.painter, clientRect, ref rects.btnIcon_CheckedRight, bc.isDisabled ? colors.btnIcon_CheckedDisabledMark : colors.btnIcon_CheckedRule)

            case .Full:
                switch .form
                {
                case .Rectangle: subRectBk = ref rects.btnIcon_CheckedSquare
                case .Circle:    subRectBk = ref rects.btnIcon_CheckedRound
                default:         subRectBk = ref rects.btnIcon_CheckedRoundSquare
                }

                theme.drawSubRect(bc.painter, clientRect, subRectBk, colorChecked)
                if .form != .Circle and not bc.isDisabled
                {
                    theme.drawSubRect(bc.painter, clientRect, ref rects.btnIcon_CheckedRing, colors.btnIcon_CheckedRing)
                }

                .focusRingRadius = subRectBk.radius

            case .None, .Ink, .Frame:
                break
            }
        }

        var pos     = .paddedClientRect()
        let hasIcon = icon.isValid() or .iconPainter

        if .iconWidth
        {
            icon.sizeX = .iconWidth
        }

        if .iconHeight
        {
            icon.sizeY = .iconHeight
        }

        // Center the exact group that will be painted. A label-less button is an icon and an
        // optional disclosure marker on one line; counting the absent label's font height used to
        // treat that icon as if it were stacked above text, so neither part was centered in the
        // button and the two marks appeared to run into each other.
        var marginArrow = metrics.btnIcon_MarginArrow
        if .flags.has(.CenterContent)
        {
            var nw = hasIcon ? icon.sizeX : 0
            var nh = hasIcon ? icon.sizeY : 0
            marginArrow = 0

            let showsLabel = not .name.isEmpty() and not .flags.has(.IconOnly)
            if showsLabel
            {
                let fontR = nnFont(.font().regular)
                let sm    = Painter.measureString(.name.text.toString(), fontR)
                switch #complete .textPosition
                {
                case .Left, .Right:
                    nw += sm.width + (hasIcon ? metrics.btnIcon_SpacingTextH : 0)
                    nh = Math.max(nh, fontR.height)

                case .Top, .Bottom:
                    nw = Math.max(nw, sm.width)
                    nh += fontR.height + (hasIcon ? metrics.btnIcon_SpacingTextV : 0)
                }
            }

            switch #complete .arrowPosition
            {
            case .Left, .Right, .RightUpward, .RightDownward:
                nw += metrics.btnIcon_ArrowSize + .arrowGap()
                nh = Math.max(nh, metrics.btnIcon_ArrowSize)

            case .Top, .Bottom:
                nw = Math.max(nw, metrics.btnIcon_ArrowSize)
                nh += metrics.btnIcon_ArrowSize + metrics.btnIcon_SpacingArrowV

            case .None:
                break
            }

            pos.x      = pos.horzCenter() - nw * 0.5
            pos.y      = pos.vertCenter() - nh * 0.5
            pos.width  = nw
            pos.height = nh
        }

        // A choice set inside a sentence is told from the words around it by a faint rule under
        // its own words and chevron, where the face puts an underline.
        if .flags.has(.Underline) and not .name.isEmpty()
        {
            let fontR     = nnFont(.font().regular)
            let baseline  = pos.vertCenter() - fontR.height * 0.5 + fontR.ascent
            let size      = bc.painter.hairline(Math.max(1, Math.floor(fontR.underlineSize)))
            var underline = bc.isDisabled ? colorText : colors.link
            underline.a = cast(u8, Math.round(underline.a * Math.clamp(metrics.label_LinkUnderlineOpacity, 0, 1)))
            bc.painter.fillRect(Math.Rectangle{pos.x, Math.round(baseline - fontR.underlinePos), pos.width, size}, underline)
        }

        // Arrow. It is a chevron of the theme icon set — the same glyph a combo box, a submenu and
        // a tree row use — so the button says "there is more this way" in the one shape the rest of
        // the interface says it in. Its box is square, and the ink inside it is centered, so one
        // size answers for every direction.
        if .arrowPosition != .None
        {
            let side  = metrics.btnIcon_ArrowSize
            let arrow = theme.icon(arrowGlyph(.arrowPosition), side)

            var arrowX, arrowY: f32
            switch .arrowPosition
            {
            case .Left:
                arrowX = pos.x + marginArrow
                arrowY = .lineTop(pos.vertCenter(), side)
                pos.moveLeft(marginArrow + side + .arrowGap())

            case .Top:
                arrowX = pos.horzCenter() - side * 0.5
                arrowY = pos.y + marginArrow
                pos.moveTop(marginArrow + side + metrics.btnIcon_SpacingArrowV)

            case .Right, .RightUpward, .RightDownward:
                arrowX = pos.right() - side - marginArrow
                arrowY = .lineTop(pos.vertCenter(), side)
                pos.setRight(arrowX - .arrowGap())

            case .Bottom:
                arrowX = pos.horzCenter() - side * 0.5
                arrowY = pos.bottom() - side - marginArrow
                pos.setBottom(arrowY - metrics.btnIcon_SpacingArrowV)

            case .None:
                break
            }

            arrow.paint(bc.painter, arrowX, arrowY, colorIcon)
        }

        // Name
        if not .name.isEmpty() and not .flags.has(.IconOnly)
        {
            var sf: RichStringFormat
            theme.setTextColors(ref sf, colorText)
            sf.font = .font()
            sf.horzAlignment = .Center
            sf.vertAlignment = .Center
            switch .textPosition
            {
            case .Left:
                sf.horzAlignment = .Left
                if not hasIcon and (.arrowPosition == .Top or .arrowPosition == .Bottom)
                {
                    sf.horzAlignment = .Center
                }

                drawAccessKeyText(bc.painter, pos, ref .name, sf, me.accessKey, .surface?.accessKeysVisible orelse false)
                pos.moveLeft(.name.boundRect.width + metrics.btnIcon_SpacingTextH)

                if not icon.isValid()
                {
                    icon.sizeX = pos.width
                }

                if pos.width < icon.sizeX
                {
                    let ratio = icon.sizeX / icon.sizeY
                    icon.sizeX = pos.width * ratio
                    icon.sizeY = pos.width
                }
                else
                {
                    pos.x     = pos.right() - icon.sizeX
                    pos.width = icon.sizeX
                }

            case .Right:

                // The label stands beside the glyph, not against the far edge of the cell:
                // pushed to the other end of a wide row it reads as a second column rather
                // than as the name of the glyph it belongs to.
                sf.horzAlignment = .Left
                if not hasIcon and (.arrowPosition == .Top or .arrowPosition == .Bottom)
                {
                    sf.horzAlignment = .Center
                }

                // A painter that declares no size keeps taking what the label leaves it.
                if not icon.isValid() and not .iconWidth
                {
                    let textWidth = Painter.measureString(.name.text.toString(), nnFont(sf.font.regular)).width
                    icon.sizeX = Math.max(pos.width - textWidth - metrics.btnIcon_SpacingTextH, 0)
                }

                if pos.width < icon.sizeX
                {
                    let ratio = icon.sizeX / icon.sizeY
                    icon.sizeX = pos.width * ratio
                    icon.sizeY = pos.width
                }

                // The spacing separates the label from a glyph; a centered label with no glyph
                // starts where its group does, so its words stand on the edge they are aligned to.
                var posText = pos
                if icon.sizeX > 0
                {
                    posText.moveLeft(icon.sizeX + metrics.btnIcon_SpacingTextH)
                }

                drawAccessKeyText(bc.painter, posText, ref .name, sf, me.accessKey, .surface?.accessKeysVisible orelse false)
                pos.width = icon.sizeX

            case .Top:
                sf.vertAlignment = .Top
                drawAccessKeyText(bc.painter, pos, ref .name, sf, me.accessKey, .surface?.accessKeysVisible orelse false)
                pos.moveTop(sf.font.regular!.height + metrics.btnIcon_SpacingTextV)

                if not icon.isValid()
                {
                    icon.sizeY = pos.height
                }

                if pos.height < icon.sizeY
                {
                    let ratio = icon.sizeX / icon.sizeY
                    icon.sizeX = pos.height * ratio
                    icon.sizeY = pos.height
                }
                else
                {
                    pos.y      = pos.bottom() - icon.sizeY
                    pos.height = icon.sizeY
                }

            case .Bottom:
                sf.vertAlignment = .Bottom
                drawAccessKeyText(bc.painter, pos, ref .name, sf, me.accessKey, .surface?.accessKeysVisible orelse false)

                pos.height -= sf.font.regular!.height + metrics.btnIcon_SpacingTextV
                if not icon.isValid()
                {
                    icon.sizeY = pos.height
                }

                if pos.height < icon.sizeY
                {
                    let ratio = icon.sizeX / icon.sizeY
                    icon.sizeX = pos.height * ratio
                    icon.sizeY = pos.height
                }
                else
                {
                    pos.height = icon.sizeY
                }
            }
        }

        // Icon
        if .iconPainter
        {
            .iconPainter(me, bc, pos, paintFlags)
        }
        else if .name.isEmpty() or .flags.has(.IconOnly)
        {
            pos.x = pos.horzCenter() - icon.sizeX * 0.5
            pos.y = pos.vertCenter() - icon.sizeY * 0.5
            icon.paint(bc.painter, pos.x, pos.y, colorIcon)
        }
        else
        {
            // A glyph on the same line as the label is placed level with the word, not with
            // the middle of the cell; one stacked above or below it keeps the geometric edge.
            switch .textPosition
            {
            case .Left:
                pos.x = pos.right() - icon.sizeX
                pos.y = opticalTop(.font(), pos.vertCenter(), icon.sizeY)
                icon.paint(bc.painter, pos.x, pos.y, colorIcon)

            case .Right:
                pos.y = opticalTop(.font(), pos.vertCenter(), icon.sizeY)
                icon.paint(bc.painter, pos.x, pos.y, colorIcon)

            case .Top:
                pos.x = pos.horzCenter() - icon.sizeX * 0.5
                pos.y = pos.bottom() - icon.sizeY
                icon.paint(bc.painter, pos.x, pos.y, colorIcon)

            case .Bottom:
                pos.x = pos.horzCenter() - icon.sizeX * 0.5
                icon.paint(bc.painter, pos.x, pos.y, colorIcon)
            }
        }

        // Overlay state layer: a translucent wash of the foreground color drawn over everything,
        // so hover/press/checked reads elegantly on ANY background (it darkens on light themes and
        // lightens on dark ones) instead of an opaque box that clashes with a pastel accent row or
        // tints a color swatch with a hard fill.
        if overlay and not bc.isDisabled
        {
            var a = 0_f32
            switch
            {
            case .isPressed: a = 0.14
            case .isChecked: a = 0.10
            case .isHot:     a = 0.07
            }

            // Animate the alpha in/out for a smooth fade (aniBk is unused in overlay mode).
            .aniBk.apply(me, colorText.withAlpha(cast(u8, (a * 255))))
            let cur = .aniBk.cur()
            if cur.a
            {
                bc.painter.setParams(.Antialiased)
                let rad = subRectBk.radius
                bc.painter.fillRoundRect(clientRect, rad, rad, cur)
            }
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if .processMouseEvent(evt)
        {
            .activateFromUser()
        }
    }

    // Space or Enter activates the focused button.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed or
           evt.modifiers != .None or
           (evt.key == .Space and not .hasVisibleFocus()) or
           (evt.key != .Space and evt.key != .Return)
        {
            return
        }

        .sigPressed.call(cast(*Button, me))
        .activateFromUser()
        evt.accepted = true
    }
}

private impl IconButton
{
    // Y of the top edge of `size` placed on the content line, `centerY` being the middle of
    // the box it stands in.
    //
    // A glyph or an arrow sharing the line of a label is levelled with the word rather than
    // with the box, or it reads as having slipped under the text. A button showing no label
    // has nothing to be level with and keeps the middle.
    mtd lineTop(centerY, size: f32)->f32
    {
        if .name.isEmpty() or .flags.has(.IconOnly)
        {
            return centerY - size * 0.5
        }

        return opticalTop(.font(), centerY, size)
    }

    mtd activateFromUser()
    {
        var stateChanged: bool
        if .flags.has(.Toggle)
        {
            .isChecked   = not .isChecked
            stateChanged = true
        }
        else if .flags.has(.Radio) and not .isChecked
        {
            .isChecked   = true
            stateChanged = true
        }

        if stateChanged
        {
            .invalidate()
            .postCommandEvent(.id)
            .sigCheckedChanged.call(me)
        }
        else if not .flags.has(.Radio) and not .flags.has(.Toggle)
        {
            .postCommandEvent(.id)
        }

        if .flags.has(.Popup) and not .popup
        {
            .sigPopupRequested.call(me)
            if .popup
            {
                .app().registerHookEvents(me)
            }
        }
    }
}

impl IconButton
{
    // Keep a popup clear of a compact floating bar's border as well as its button.
    // A large panel is ordinary context, not an extension of the opener.
    internal mtd menuAnchorGap(opensUp: bool)->f32
    {
        let gap   = .themeMetrics().menuPopup_AnchorGap
        let panel = .ancestorByType!{FloatingPanel}()
        if not panel or panel.paddedClientRect().height > .position.height + 2 * .themeMetrics().wnd_BorderSize
        {
            return gap
        }

        let anchor = .surfaceRect()
        let frame  = panel.surfaceRect()
        return gap + Math.max(0_f32, opensUp ? anchor.y - frame.y : frame.bottom() - anchor.bottom())
    }

    // Horizontal start of the same glyph/word/disclosure run used by the open button.
    internal mtd menuAnchorContentLeft(rect: Math.Rectangle)->f32
    {
        let metrics = .themeMetrics()
        var icon    = .icon
        if .iconWidth
        {
            icon.sizeX = .iconWidth
        }

        if .iconHeight
        {
            icon.sizeY = .iconHeight
        }

        let hasIcon   = icon.isValid()
        let showsText = not .name.isEmpty() and not .flags.has(.IconOnly)
        var textWidth = 0_f32
        if showsText
        {
            textWidth = Painter.measureString(.name.text.toString(), nnFont(.font().regular)).width
        }

        var width = hasIcon ? icon.sizeX : 0
        if showsText
        {
            if hasIcon
            {
                width += metrics.btnIcon_SpacingTextH
            }

            width += textWidth
        }

        if .arrowPosition != .None
        {
            if width
            {
                width += .arrowGap()
            }

            width += metrics.btnIcon_ArrowSize
        }

        return rect.horzCenter() - width * 0.5
    }

    internal mtd menuAnchorTextLeft(rect: Math.Rectangle)->f32
    {
        let iconWidth = .iconWidth ? .iconWidth : .icon.sizeX
        return .menuAnchorContentLeft(rect) + (.icon.isValid() ? iconWidth + .themeMetrics().btnIcon_SpacingTextH : 0)
    }

    // Repaints the glyph, wording and disclosure at their original sizes and spacing.
    internal mtd paintMenuAnchorContent(painter: *Painter, rect: Math.Rectangle, color: Color)
    {
        let metrics = .themeMetrics()
        let theme   = .theme()
        var icon    = .icon
        if .iconWidth
        {
            icon.sizeX = .iconWidth
        }

        if .iconHeight
        {
            icon.sizeY = .iconHeight
        }

        let hasIcon   = icon.isValid()
        let showsText = not .name.isEmpty() and not .flags.has(.IconOnly)
        var textWidth = 0_f32
        if showsText
        {
            textWidth = Painter.measureString(.name.text.toString(), nnFont(.font().regular)).width
        }

        var x = .menuAnchorContentLeft(rect)
        if hasIcon
        {
            icon.paint(painter, x, .lineTop(rect.vertCenter(), icon.sizeY), color)
            x += icon.sizeX
            if showsText
            {
                x += metrics.btnIcon_SpacingTextH
            }
        }

        if showsText
        {
            var format: RichStringFormat
            theme.setTextColors(ref format, color)
            format.font          = .font()
            format.horzAlignment = .Left
            format.vertAlignment = .Center
            format.flags         = .Clip
            drawAccessKeyText(painter,
                              Math.Rectangle{x, rect.y, textWidth, rect.height},
                              ref .name,
                              format,
                              me.accessKey,
                              .surface?.accessKeysVisible orelse false)
            x += textWidth
        }

        if .arrowPosition != .None
        {
            if hasIcon or showsText
            {
                x += .arrowGap()
            }

            let side  = metrics.btnIcon_ArrowSize
            let arrow = theme.icon(arrowGlyph(.arrowPosition), side)
            arrow.paint(painter, x, .lineTop(rect.vertCenter(), side), color)
        }
    }

    // Returns the air between the content and the disclosure marker: a glyph keeps its own air,
    // words are followed closely, as a word and its mark.
    //
    // A value that opens a menu, such as a zoom reading, is one control with its chevron. Set at
    // the distance a glyph keeps, the chevron stood apart from the words and read as a second,
    // tiny control beside them; the combo box ends its value the same close way.
    internal mtd arrowGap()->f32
    {
        let metrics = .themeMetrics()
        return .quiet or .wordsMeetArrow() ? metrics.quiet_ChevronGap : metrics.btnIcon_SpacingArrowH
    }

    // Reports whether the label is the part of the content standing next to a side chevron: a
    // label with no glyph, or one written on the chevron's side of its glyph.
    internal mtd wordsMeetArrow()->bool
    {
        if .name.isEmpty() or .flags.has(.IconOnly)
        {
            return false
        }

        if not .icon.isValid() and not .iconPainter
        {
            return true
        }

        switch .arrowPosition
        {
        case .Right, .RightUpward, .RightDownward: return .textPosition == .Right
        case .Left: return .textPosition == .Left
        default:    return false
        }
    }

    // Replaces the displayed icon.
    mtd setIcon(icon: Icon) => .button.setIcon(icon)

    // Removes the displayed icon.
    mtd clearIcon() => .button.clearIcon()

    // Overrides the icon draw size; zero preserves an axis from the icon descriptor.
    mtd setIconSize(width, height: f32) => .button.setIconSize(width, height)

    // Changes the icon tint; a transparent color restores the current theme color.
    mtd setIconColor(color: Color)
    {
        if .iconColor == color
        {
            return
        }

        .iconColor = color
        .invalidate()
    }

    // Changes the label color; a transparent color restores the current theme color.
    mtd setTextColor(color: Color)
    {
        if .textColor == color
        {
            return
        }

        .textColor = color
        .invalidate()
    }

    // Installs a custom icon painter, or restores descriptor painting when null.
    mtd setIconPainter(painter: maybe func||(*IconButton, *PaintContext, Math.Rectangle, PaintItemFlags))
    {
        .iconPainter = painter
        .invalidate()
    }

    // Closes and destroys the owned popup, if any.
    mtd hidePopup()
    {
        if not .popup
        {
            return
        }

        .app().unregisterHookEvents(me)
        .sigPopupClosed.call(me)
        .popup.destroy()
        .popup     = null
        .isChecked = false
        .invalidate()
    }

    // Creates an icon button with optional command identifier and interaction flags.
    #[Swag.Discardable]
    func create(parent: *Wnd, icon: Icon, position: Math.Rectangle = {}, id: maybe WndId = null, flags = IconButtonFlags.None)->*IconButton
    {
        Swag.assert(parent != null)
        var pos = position
        if pos.height == 0
        {
            pos.height = parent.themeMetrics().btnPush_Height
        }

        if pos.width == 0
        {
            pos.width = parent.themeMetrics().btnPush_Width
        }

        let res = Wnd.create!{IconButton}(parent, null, pos, id)
        res.focusPolicy = .Tab
        res.wndFlags    |= .ActivatesOnKey | .FocusRing
        res.setIcon(icon)
        res.padding = res.themeMetrics().btnIcon_Padding
        res.updateFlags(flags)
        if id != null
        {
            res.updateCommandState()
        }

        return res
    }

    // Creates a quiet control: its words, with no ground of its own until the pointer comes.
    //
    // With `menu`, a faint chevron after the words says a menu opens; without it, the control acts
    // at once. A `heading` names what the page or the column shows, in the text ink and bold. Write
    // its words with [[Gui.IconButton.setQuietText]], which fits the control to them.
    #[Swag.Discardable]
    func createQuiet(parent: *Wnd, id: maybe WndId = null, menu = true, heading = false)->*IconButton
    {
        Swag.assert(parent != null)
        let metrics     = parent.themeMetrics()
        with let result = IconButton.create(parent, {}, Math.Rectangle{0, 0, 0, metrics.quiet_Height}, id, flags: .CenterContent)
        {
            .preferredSize.x = 0
            .quiet = true
            .setForm(.RoundedRectangle)
            .setTextPosition(.Right)
            if menu
            {
                .setArrowPosition(.RightDownward)
            }

            if heading
            {
                .style.setFont(parent.theme().createDefaultFont(metrics.defaultFontSize, .Bold), .Regular)
                .style.addStyleSheetColors("btnIcon_Text $label_Text")
            }
        }

        return result
    }

    // Writes `text` on a quiet control and fits the control to its words, and its chevron when it opens a menu.
    mtd setQuietText(text: string)
    {
        // The chevron follows the words at the arrow spacing, as the control measures itself: a
        // chevron set at the far end of a drop-down's arrow cell reads as a separate control.
        .setText(text)
        let content = .itf.measureContent({})
        .resize(Math.ceil(content.x), .position.height)
    }

    // Changes the checked state of a radio or toggle button without emitting a signal or command.
    mtd setChecked(checked: bool)
    {
        Swag.assert(.flags.has(.Radio) or .flags.has(.Toggle))
        if .isChecked == checked
        {
            return
        }

        .isChecked = checked
        .invalidate()
    }

    // Adds and removes interaction options and repaints the button.
    mtd updateFlags(add: IconButtonFlags = .None, remove = IconButtonFlags.None)
    {
        var newFlags = .flags
        newFlags.add(add)
        newFlags.remove(remove)
        Swag.assert(not (newFlags.has(.Radio) and newFlags.has(.Toggle)), "radio and toggle modes are mutually exclusive")
        .flags = newFlags
        if not .flags.has(.Radio) and not .flags.has(.Toggle)
        {
            .isChecked = false
        }

        .invalidate()
        .invalidateLayout()
    }

    // Changes background geometry and repaints the button.
    mtd setForm(form: IconButtonForm)
    {
        if .form == form
        {
            return
        }

        .form = form
        .invalidate()
    }

    // Changes checked-state indicator placement and repaints the button.
    mtd setCheckIndicator(indicator: IconButtonCheckIndicator)
    {
        if .checkIndicator == indicator
        {
            return
        }

        .checkIndicator = indicator
        .invalidate()
    }

    // Changes arrow placement and direction and repaints the button.
    mtd setArrowPosition(position: IconButtonArrowPosition)
    {
        if .arrowPosition == position
        {
            return
        }

        .arrowPosition = position
        .invalidate()
        .invalidateLayout()
    }

    // Changes label placement relative to the icon and repaints the button.
    mtd setTextPosition(position: IconButtonTextPosition)
    {
        if .textPosition == position
        {
            return
        }

        .textPosition = position
        .invalidate()
        .invalidateLayout()
    }

    // Creates a `width` by `height` popup frame anchored to the button and makes it the owned popup.
    //
    // The frame opens below the button, or above it when it does not fit below and there is more
    // room above, and stays inside the top view. A popup already open is closed first; [[Gui.IconButton.hidePopup]]
    // destroys the new one.
    mtd createAnchorPopup(width, height: f32)->*FrameWnd
    {
        Swag.assert(width >= 0 and height >= 0)
        if .popup
        {
            .hidePopup()
        }

        let pos          = .surfaceRect()
        let topView      = .topView()
        let metrics      = .themeMetrics()
        let anchorHeight = metrics.frameWnd_AnchorHeight
        let sdw          = metrics.frameWnd_SmallShadowSize

        let ptTop        = topView.surfaceToLocal(Math.Point{pos.x, pos.y})
        let ptBottom     = topView.surfaceToLocal(Math.Point{pos.x, pos.bottom()})
        let anchorCenter = topView.surfaceToLocal(Math.Point{pos.horzCenter(), pos.y}).x

        var x = ptBottom.x
        var y = ptBottom.y + anchorHeight

        let availableBelow = topView.position.height - sdw.w - y
        let availableAbove = ptTop.y - anchorHeight - sdw.y
        if availableBelow < height and availableAbove > availableBelow
        {
            y = ptTop.y - anchorHeight - height
        }

        if x + width > topView.position.width - sdw.z
        {
            x = topView.position.width - width - sdw.z
        }

        x = Math.max(x, sdw.x)

        if y + height > topView.position.height - sdw.w
        {
            y = topView.position.height - height - sdw.w
        }

        y = Math.max(y, sdw.y)

        with let frame = Wnd.create!{FrameWnd}(topView, Math.Rectangle{x, y, width, height})
        {
            .owner = me
            .setFrameForm(.Round)
            .setFrameFlags(.SmallShadow)
            .style.addStyleSheetColors("frameWnd_Border $frameWnd_PopupBorder")

            // The surface leaves the button by the room a tail took, and points at nothing.
            .anchorPosition = anchorCenter - .position.x
        }

        .popup = frame
        return frame
    }
}
