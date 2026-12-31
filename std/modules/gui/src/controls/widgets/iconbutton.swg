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
    Checkable         // Shows the checked state its owner sets, such as that of a command; activation leaves it as it is.
    Split             // Gives a side chevron its own click, apart from the rest of the button. See [[Gui.IconButton.setSplit]].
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
        sigArrowPressed:   SigArray!{func||(*Wnd)}     // Emitted by a click on the chevron of a split button.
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
            hasMark:   bool                                    // Whether a dot says that something waits here.
        }
    }

    // Whether the button is a quiet control, whose chevron follows its words closely.
    quiet: bool

    // A split button: its second tip, the part under the pointer, the part a press started on,
    // and whether the command of the main part is unavailable while the chevron stays usable.
    arrowToolTip:  String
    overArrow:     bool
    arrowPressing: bool
    mainDisabled:  bool

    // The popup this button owns while it is open, and the background animation.
    aniBk: BlendColor     // Color animation of the background.
    #[Swag.View]
    popup: maybe *Wnd     // Popup currently shown by this button.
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

        let icon       = .displayedIcon()
        let iconWidth  = icon.isValid() ? icon.sizeX : 0
        let iconHeight = icon.isValid() ? icon.sizeY : 0

        var width  = iconWidth
        var height = iconHeight
        if .showsLabel()
        {
            let labelWidth  = .labelWidth()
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
            width  += arrowSize + arrowMargin + (width != 0 ? .arrowGap() : 0)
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
            .toolTip      = evt.toolTip
            .toolTipHints = evt.toolTipHints
        }

        if evt.updatedFields.has(.Shortcut)
        {
            .toolTipShortcut = evt.shortcut
        }

        if evt.updatedFields.has(.Checked) and .isChecked != evt.checked
        {
            evt.accepted = true
            .isChecked   = evt.checked
            .invalidate()
        }

        // The command of a split button speaks for its main part only: the chevron stays usable.
        let fields = evt.updatedFields
        if .flags.has(.Split) and fields.has(.Disabled)
        {
            evt.accepted = true
            if .mainDisabled != evt.disabled
            {
                .mainDisabled = evt.disabled
                .invalidate()
            }

            evt.updatedFields.remove(.Disabled)
        }

        .button.IWnd.onApplyStateEvent(evt)
        evt.updatedFields = fields
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let bc         = evt.paintContext
        let clientRect = .clientRect()
        let shape      = .shapeRect()
        var ink        = .stateInk(bc.isDisabled)
        let arrowInk   = ink.icon
        if .mainDisabled
        {
            let colors = .themeColors()
            ink.icon = colors.btnIcon_DisabledIcon
            ink.text = colors.btnIcon_DisabledText
        }

        // The form is the shape, so the focus ring follows it and a circular tool is never
        // marked with a box. It is published even for a flat button, which paints no box: the
        // ring is the only edge such a button has, and it stands for the form all the same.
        .focusRingRadius = shape.radius

        // Background. A flat button paints no box in any state; an overlay button paints its
        // hot/pressed/checked state as a translucent layer over the content instead. Both are
        // useful for inline affordances (a color swatch, the reset arrow) where a solid themed fill
        // would clash with the row background, especially over a selected (accent) row.
        let overlay = .flags.has(.Overlay)
        if not overlay and not .flags.has(.Flat)
        {
            .aniBk.apply(me, ink.ground)
            .theme().drawSubRect(bc.painter, clientRect, shape, .aniBk.cur())
            if .isChecked
            {
                .paintCheckMark(bc, clientRect, shape.radius, ink.mark)
            }
        }

        if .flags.has(.Split) and .isHot and not bc.isDisabled
        {
            .paintSplit(bc.painter, clientRect, shape.radius, arrowInk)
        }

        var icon = .displayedIcon()
        var pos  = .contentRect(icon)
        if .flags.has(.Underline) and not .name.isEmpty()
        {
            .paintUnderline(bc.painter, pos, bc.isDisabled ? ink.text : .themeColors().link)
        }

        if .arrowPosition != .None
        {
            .paintArrow(bc.painter, ref pos, arrowInk)
        }

        if .showsLabel()
        {
            .paintLabel(bc.painter, ref pos, ref icon, ink.text)
        }

        if .iconPainter
        {
            .iconPainter(me, bc, pos, .paintFlags(bc.isDisabled))
        }
        else
        {
            .paintIcon(bc.painter, pos, icon, ink.icon)
        }

        if overlay and not bc.isDisabled
        {
            .paintOverlay(bc.painter, clientRect, shape.radius, ink.text)
        }

        if .hasMark
        {
            let size = .themeMetrics().toast_DotSize
            let dot  = Math.Rectangle{clientRect.right() - size - 1, clientRect.y + 1, size, size}
            bc.painter.fillRoundRect(dot, size * 0.5, size * 0.5, .themeColors().arc)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if .flags.has(.Split) and .processSplitMouseEvent(evt)
        {
            return
        }

        if .processMouseEvent(evt)
        {
            .activateFromUser()
        }
    }

    // Space or Enter activates the focused button.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        // The down arrow is the keyboard's way to the chevron of a split button.
        if .flags.has(.Split) and evt.kind == .Pressed and evt.key == .Down and evt.modifiers == .None
        {
            evt.accepted = true
            .sigArrowPressed.call(me)
            return
        }

        evt.accepted = .isActivationKey(evt)
        if evt.accepted and not .mainDisabled
        {
            .sigPressed.call(cast(*Button, me))
            .activateFromUser()
        }
    }
}

// The colors a button is painted in for its current state.
private struct IconButtonInk
{
    ground: Color     // Fill of the shape.
    icon:   Color     // Tint of the icon and of the arrow.
    text:   Color     // Label.
    mark:   Color     // Checked-state indicator.
}

// Shrinks `icon` as a whole when the `size` it takes along an axis exceeds the `room` there.
private func fitIcon(icon: *Icon, size, room: f32)
{
    if room >= size
    {
        return
    }

    let scale = Math.max(room, 0) / size
    icon.sizeX *= scale
    icon.sizeY *= scale
}

private impl IconButton
{
    // Where the chevron part of a split button starts, in client coordinates.
    mtd splitLeft()->f32
    {
        let content = .contentRect(.displayedIcon())
        return content.right() - .themeMetrics().btnIcon_ArrowSize - .arrowGap() * 0.5
    }

    // Says the two parts of a split button apart under the pointer: the ground is cut through
    // from edge to edge, and the part a click would reach takes a second wash. Each part keeps
    // the rounded corners of the button and meets the cut square.
    mtd paintSplit(painter: *Painter, rect: Math.Rectangle, radius: f32, ink: Color)
    {
        let left = Math.round(.splitLeft())
        let cut  = 2 * painter.hairline(1)
        painter.setParams(.Antialiased)
        if .overArrow
        {
            painter.fillRoundRect({left, rect.y, rect.right() - left, rect.height}, 0, radius, radius, 0, ink.withAlpha(20))
        }
        else if not .mainDisabled
        {
            painter.fillRoundRect({rect.x, rect.y, left - rect.x, rect.height}, radius, 0, 0, radius, ink.withAlpha(20))
        }

        painter.fillRect({left - cut * 0.5, rect.y, cut, rect.height}, .themeColors().wnd_Bk)
    }

    // Handles what of a pointer event belongs to the chevron of a split button. Returns whether
    // the event is finished; anything else goes on to the button as usual.
    mtd processSplitMouseEvent(evt: *MouseEvent)->bool
    {
        let pos    = .surfaceToLocal(evt.surfacePos)
        let onPart = .clientRect().contains(pos) and pos.x >= .splitLeft()
        switch evt.kind
        {
        case .Leave:
            .overArrow = false

        case .Move:
            if onPart != .overArrow
            {
                .overArrow = onPart
                .showPartToolTip(evt.surfacePos)
                .invalidate()
            }

        case .Pressed, .DoubleClick:
            if evt.button != .Left
            {
                return false
            }

            if onPart
            {
                .arrowPressing = true
                .captureMouse()
                return true
            }

            // A main part with no command swallows its press: there is nothing to push down.
            return .mainDisabled

        case .Released:
            if evt.button == .Left and .arrowPressing
            {
                .arrowPressing = false
                .releaseMouse()
                if onPart
                {
                    .sigArrowPressed.call(me)
                }

                return true
            }

        default:
            break
        }

        return false
    }

    // Replaces the tip on screen by the one of the part now under the pointer.
    mtd showPartToolTip(surfacePos: Math.Point)
    {
        .app().toolTip.hide()
        let text: string = .overArrow ? .arrowToolTip.toString() : .toolTip
        if text.count != 0
        {
            .app().toolTip.show(me, surfacePos, text)
        }
    }

    mtd const showsLabel()->bool => not .name.isEmpty() and not .flags.has(.IconOnly)

    // Width of the label as it is drawn. The measure and the paint read this one value: the
    // hinted advances at the device scale differ from the nominal ones, and a second measure
    // would cut the words or move the chevron away from them.
    mtd labelWidth()->f32
    {
        .name.compute()
        var format: RichStringFormat
        format.font = .font()
        Painter.computeLayout({0, 0, MaxTextLayoutExtent, MaxTextLayoutExtent}, ref .name, format, .deviceScale())
        return .name.boundRect.width
    }

    // Returns the theme image of the form.
    mtd shapeRect()->*const ThemeImageRect
    {
        let rects = .themeRects()
        switch #complete .form
        {
        case .Rectangle:        return ref rects.btnIcon_SquareBk
        case .Circle:           return ref rects.btnIcon_RoundBk
        case .RoundedRectangle: return ref rects.btnIcon_RoundSquareBk
        }
    }

    mtd const paintFlags(disabled: bool)->PaintItemFlags
    {
        return (disabled ? PaintItemFlags.Disabled : .None) |
               (.isChecked ? .Checked : .None) |
               (.isHot ? .Hot : .None) |
               (.isPressed ? .Pressed : .None)
    }

    mtd stateInk(disabled: bool)->IconButtonInk
    {
        let colors = .themeColors()
        var result: #returntype = .isChecked ? .checkedInk(disabled) : .uncheckedInk(disabled)

        // Framed choices use the same pointer feedback before and after selection.
        if .checkIndicator == .Frame
        {
            switch
            {
            case disabled:
                result.mark = colors.btnIcon_CheckedFrameDisabledBorder
                if .isChecked
                {
                    result.ground = colors.btnIcon_CheckedFrameDisabledBk
                }

            case .isPressed:
                result.mark   = colors.btnIcon_CheckedFramePressedBorder
                result.ground = colors.btnIcon_CheckedFramePressedBk

            case .isHot:
                result.mark   = colors.btnIcon_CheckedFrameHotBorder
                result.ground = colors.btnIcon_CheckedFrameHotBk

            default:
                result.mark = colors.btnIcon_CheckedFrameBorder
                if .isChecked
                {
                    result.ground = colors.btnIcon_CheckedFrameBk
                }
            }
        }

        if .critical and not disabled
        {
            result.icon, result.text = colors.critical
            return result
        }

        if .iconColor.a
        {
            result.icon = .iconColor
        }

        if .textColor.a
        {
            result.text = .textColor
        }

        return result
    }

    mtd uncheckedInk(disabled: bool)->IconButtonInk
    {
        let colors = .themeColors()
        switch
        {
        case disabled:   return {ground: colors.btnIcon_DisabledBk, icon: colors.btnIcon_DisabledIcon, text: colors.btnIcon_DisabledText}
        case .isPressed: return {ground: colors.btnIcon_PressedBk, icon: colors.btnIcon_PressedIcon, text: colors.btnIcon_PressedText}
        case .isHot:     return {ground: colors.btnIcon_HotBk, icon: colors.btnIcon_HotIcon, text: colors.btnIcon_HotText}
        default:         return {ground: colors.btnIcon_Bk, icon: colors.btnIcon_Icon, text: colors.btnIcon_Text}
        }
    }

    mtd checkedInk(disabled: bool)->IconButtonInk
    {
        let colors = .themeColors()
        switch
        {
        case disabled: return {colors.btnIcon_CheckedDisabledBk, colors.btnIcon_CheckedDisabledIcon, colors.btnIcon_CheckedDisabledText, colors.btnIcon_CheckedDisabledMark}

        // With no mark to tell it is checked, the button reads as pressed.
        case .checkIndicator == .None: return {colors.btnIcon_CheckedPressedBk, colors.btnIcon_PressedIcon, colors.btnIcon_PressedText, colors.btnIcon_CheckedPressedMark}
        case .isPressed: return {colors.btnIcon_CheckedPressedBk, colors.btnIcon_CheckedPressedIcon, colors.btnIcon_CheckedPressedText, colors.btnIcon_CheckedPressedMark}
        case .isHot:     return {colors.btnIcon_CheckedHotBk, colors.btnIcon_CheckedHotIcon, colors.btnIcon_CheckedHotText, colors.btnIcon_CheckedHotMark}
        default:         return {colors.btnIcon_CheckedBk, colors.btnIcon_CheckedIcon, colors.btnIcon_CheckedText, colors.btnIcon_CheckedMark}
        }
    }

    // Draws the mark that says the button is checked. `None` reads as pressed and `Ink` keeps the
    // checked ink, so both leave the box exactly as the state colors left it.
    //
    // A rule on one edge is the two-pixel Arc underline of a tab. A full mark is the selection
    // ground inside a faint Arc ring, which keeps the cell an object on any ground.
    mtd paintCheckMark(bc: *PaintContext, rect: Math.Rectangle, radius: f32, color: Color)
    {
        let theme  = .theme()
        let colors = .themeColors()
        let rects  = .themeRects()
        let rule   = bc.isDisabled ? colors.btnIcon_CheckedDisabledMark : colors.btnIcon_CheckedRule
        switch #complete .checkIndicator
        {
        case .None, .Ink:
            break

        // The frame answers to the form as the focus ring does. It is drawn over the fill the
        // hovered state leaves under it, so a corner the two do not share is a corner where the
        // mark cuts across its own button: a square tool marked with a rounded hairline reads as
        // two controls stacked rather than as one that is picked.
        case .Frame:
            if .form == .RoundedRectangle
            {
                theme.drawSubRect(bc.painter, rect, ref rects.btnIcon_CheckedRing, color)
            }
            else
            {
                bc.painter.drawRoundRect(rect, radius, radius, color, 1)
            }

        case .Bottom:
            theme.drawSubRect(bc.painter, rect, ref rects.btnIcon_CheckedBottom, rule)

        case .Top:
            theme.drawSubRect(bc.painter, rect, ref rects.btnIcon_CheckedTop, rule)

        case .Left:
            theme.drawSubRect(bc.painter, rect, ref rects.btnIcon_CheckedLeft, rule)

        case .Right:
            theme.drawSubRect(bc.painter, rect, ref rects.btnIcon_CheckedRight, rule)

        case .Full:
            var ground: *const ThemeImageRect
            switch #complete .form
            {
            case .Rectangle:        ground = ref rects.btnIcon_CheckedSquare
            case .Circle:           ground = ref rects.btnIcon_CheckedRound
            case .RoundedRectangle: ground = ref rects.btnIcon_CheckedRoundSquare
            }

            theme.drawSubRect(bc.painter, rect, ground, color)
            if .form != .Circle and not bc.isDisabled
            {
                theme.drawSubRect(bc.painter, rect, ref rects.btnIcon_CheckedRing, colors.btnIcon_CheckedRing)
            }

            .focusRingRadius = ground.radius
        }
    }

    // Returns the room of the content: the padded button, or the exact group to paint, centered.
    //
    // A label-less button is an icon and an optional disclosure marker on one line. Counting the
    // absent label's font height would treat that icon as if it were stacked above text, and
    // neither part would be centered in the button.
    mtd contentRect(icon: Icon)->Math.Rectangle
    {
        let bounds = .paddedClientRect()
        if not .groupsContent()
        {
            return bounds
        }

        let metrics = .themeMetrics()
        let hasIcon = icon.isValid() or .iconPainter
        var width   = hasIcon ? icon.sizeX : 0
        var height  = hasIcon ? icon.sizeY : 0
        if .showsLabel()
        {
            let lineHeight = nnFont(.font().regular).height
            switch #complete .textPosition
            {
            case .Left, .Right:
                width  += .labelWidth() + (hasIcon ? metrics.btnIcon_SpacingTextH : 0)
                height = Math.max(height, lineHeight)

            case .Top, .Bottom:
                width  = Math.max(width, .labelWidth())
                height += lineHeight + (hasIcon ? metrics.btnIcon_SpacingTextV : 0)
            }
        }

        switch #complete .arrowPosition
        {
        case .Left, .Right, .RightUpward, .RightDownward:
            width  += metrics.btnIcon_ArrowSize + (width != 0 ? .arrowGap() : 0)
            height = Math.max(height, metrics.btnIcon_ArrowSize)

        case .Top, .Bottom:
            width  = Math.max(width, metrics.btnIcon_ArrowSize)
            height += metrics.btnIcon_ArrowSize + metrics.btnIcon_SpacingArrowV

        case .None:
            break
        }

        return {bounds.horzCenter() - width * 0.5, bounds.vertCenter() - height * 0.5, width, height}
    }

    // Draws a faint rule under the words and the chevron, where the face puts an underline: it tells
    // a choice set inside a sentence from the words around it.
    mtd paintUnderline(painter: *Painter, content: Math.Rectangle, color: Color)
    {
        let font     = nnFont(.font().regular)
        let baseline = content.vertCenter() - font.height * 0.5 + font.ascent
        let size     = painter.hairline(Math.max(1, Math.floor(font.underlineSize)))
        let opacity  = Math.clamp(.themeMetrics().label_LinkUnderlineOpacity, 0, 1)
        painter.fillRect(Math.Rectangle{content.x, Math.round(baseline - font.underlinePos), content.width, size},
                         color.withAlpha(cast(u8, Math.round(color.a * opacity))))
    }

    // Draws the arrow on its side of `content`, which is left with the remaining room.
    //
    // It is a chevron of the theme icon set, the same glyph a combo box, a submenu and a tree row
    // use, so the button says "there is more this way" in the one shape the rest of the interface
    // says it in. Its box is square, and the ink inside it is centered, so one size answers for
    // every direction.
    mtd paintArrow(painter: *Painter, content: *Math.Rectangle, color: Color)
    {
        let metrics = .themeMetrics()
        let side    = metrics.btnIcon_ArrowSize
        let margin  = .groupsContent() ? 0 : metrics.btnIcon_MarginArrow
        var x       = content.horzCenter() - side * 0.5
        var y       = .lineTop(content.vertCenter(), side)
        switch #complete .arrowPosition
        {
        case .Left:
            x = content.x + margin
            content.moveLeft(margin + side + .arrowGap())

        case .Top:
            y = content.y + margin
            content.moveTop(margin + side + metrics.btnIcon_SpacingArrowV)

        case .Right, .RightUpward, .RightDownward:
            x = content.right() - side - margin
            content.setRight(x - .arrowGap())

        case .Bottom:
            y = content.bottom() - side - margin
            content.setBottom(y - metrics.btnIcon_SpacingArrowV)

        case .None:
            return
        }

        .theme().icon(arrowGlyph(.arrowPosition), side).paint(painter, x, y, color)
    }

    // Draws the label on its side of `content`, which becomes the box of the icon. The icon shrinks
    // to what the label leaves it.
    mtd paintLabel(painter: *Painter, content: *Math.Rectangle, icon: *Icon, color: Color)
    {
        let metrics        = .themeMetrics()
        let accessKeyShown = .showsAccessKeys()
        let hasIcon        = icon.isValid() or .iconPainter
        let alone          = not hasIcon and (.arrowPosition == .Top or .arrowPosition == .Bottom)

        var format: RichStringFormat
        .theme().setTextColors(ref format, color)
        format.font = .font()
        format.horzAlignment = .Center
        format.vertAlignment = .Center
        switch #complete .textPosition
        {
        case .Left:
            format.horzAlignment = alone ? .Center : .Left
            drawAccessKeyText(painter, deref content, ref .name, format, me.accessKey, accessKeyShown)
            content.moveLeft(.name.boundRect.width + metrics.btnIcon_SpacingTextH)
            if not icon.isValid()
            {
                icon.sizeX = content.width
            }

            fitIcon(icon, icon.sizeX, content.width)
            content.x     = content.right() - icon.sizeX
            content.width = icon.sizeX

        case .Right:

            // The label stands beside the glyph, not against the far edge of the cell:
            // pushed to the other end of a wide row it reads as a second column rather
            // than as the name of the glyph it belongs to.
            format.horzAlignment = alone ? .Center : .Left

            // A painter that declares no size keeps taking what the label leaves it.
            if not icon.isValid() and not .iconWidth
            {
                icon.sizeX = Math.max(content.width - .labelWidth() - metrics.btnIcon_SpacingTextH, 0)
            }

            fitIcon(icon, icon.sizeX, content.width)

            // The spacing separates the label from a glyph; a centered label with no glyph
            // starts where its group does, so its words stand on the edge they are aligned to.
            var words = deref content
            if icon.sizeX > 0
            {
                words.moveLeft(icon.sizeX + metrics.btnIcon_SpacingTextH)
            }

            drawAccessKeyText(painter, words, ref .name, format, me.accessKey, accessKeyShown)
            content.width = icon.sizeX

        case .Top, .Bottom:
            let labelRoom = format.font.regular!.height + metrics.btnIcon_SpacingTextV
            format.vertAlignment = .textPosition == .Top ? .Top : .Bottom
            drawAccessKeyText(painter, deref content, ref .name, format, me.accessKey, accessKeyShown)
            if .textPosition == .Top
            {
                content.moveTop(labelRoom)
            }
            else
            {
                content.height -= labelRoom
            }

            if not icon.isValid()
            {
                icon.sizeY = content.height
            }

            fitIcon(icon, icon.sizeY, content.height)
            if .textPosition == .Top
            {
                content.y = content.bottom() - icon.sizeY
            }

            content.height = icon.sizeY
        }
    }

    // Draws the icon in the box the label left it, or in the middle of a button without label.
    //
    // A glyph on the same line as the label is placed level with the word, not with the middle of
    // the cell; one stacked above or below it keeps the geometric edge.
    mtd paintIcon(painter: *Painter, content: Math.Rectangle, icon: Icon, color: Color)
    {
        var x = content.horzCenter() - icon.sizeX * 0.5
        var y = content.vertCenter() - icon.sizeY * 0.5
        if .showsLabel()
        {
            switch #complete .textPosition
            {
            case .Left, .Right:
                x = content.x
                y = opticalTop(.font(), content.vertCenter(), icon.sizeY)

            case .Top, .Bottom:
                y = content.y
            }
        }

        icon.paint(painter, x, y, color)
    }

    // Washes the button in a translucent layer of its ink, over everything, so hover, press and
    // checked read on any background: it darkens light themes and lightens dark ones, instead of an
    // opaque box that clashes with a pastel accent row or tints a color swatch with a hard fill.
    mtd paintOverlay(painter: *Painter, rect: Math.Rectangle, radius: f32, ink: Color)
    {
        var opacity = 0_f32
        switch
        {
        case .isPressed: opacity = 0.14
        case .isChecked: opacity = 0.10
        case .isHot:     opacity = 0.07
        }

        // The wash fades in and out. The background it animates is not painted in this mode.
        .aniBk.apply(me, ink.withAlpha(cast(u8, opacity * 255)))
        let color = .aniBk.cur()
        if color.a
        {
            painter.setParams(.Antialiased)
            painter.fillRoundRect(rect, radius, radius, color)
        }
    }

    // Y of the top edge of `size` placed on the content line, `centerY` being the middle of
    // the box it stands in.
    //
    // A glyph or an arrow sharing the line of a label is levelled with the word rather than
    // with the box, or it reads as having slipped under the text. A button showing no label
    // has nothing to be level with and keeps the middle.
    mtd lineTop(centerY, size: f32)->f32
    {
        return .showsLabel() ? opticalTop(.font(), centerY, size) : centerY - size * 0.5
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
        }
    }
}

impl IconButton
{
    // Shows or takes away the dot in the upper right corner of the button.
    mtd setMark(shown: bool)
    {
        if .hasMark != shown
        {
            .hasMark = shown
            .invalidate()
        }
    }

    // Makes a button with a side chevron two targets in one control: the content acts, as the
    // command of the button or [[Gui.Button.sigPressed]] says, and the chevron emits
    // [[Gui.IconButton.sigArrowPressed]], usually to open the other choices. `arrowToolTip` names
    // what the chevron does. A command that is unavailable disables the content alone.
    mtd setSplit(arrowToolTip: string)
        where ends .arrowToolTip
    {
        Swag.assert(.arrowPosition == .Right or .arrowPosition == .RightUpward or .arrowPosition == .RightDownward)
        .arrowToolTip = arrowToolTip
        if not .flags.has(.Split)
        {
            .updateFlags(.Split)
        }
    }

    // Returns the surface rectangle of the chevron part of a split button.
    mtd arrowRect()->Math.Rectangle
    {
        let rect = .surfaceRect()
        let left = .splitLeft()
        return {rect.x + left, rect.y, rect.width - left, rect.height}
    }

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
        let metrics   = .themeMetrics()
        let icon      = .displayedIcon()
        let hasIcon   = icon.isValid()
        let showsText = .showsLabel()
        let textWidth = showsText ? .labelWidth() : 0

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
        return .menuAnchorContentLeft(rect) + (.icon.isValid() ? .displayedIcon().sizeX + .themeMetrics().btnIcon_SpacingTextH : 0)
    }

    // Repaints the glyph, wording and disclosure at their original sizes and spacing.
    internal mtd paintMenuAnchorContent(painter: *Painter, rect: Math.Rectangle, color: Color)
        where ends painter
    {
        let metrics   = .themeMetrics()
        let theme     = .theme()
        let icon      = .displayedIcon()
        let hasIcon   = icon.isValid()
        let showsText = .showsLabel()
        let textWidth = showsText ? .labelWidth() : 0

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
                              .showsAccessKeys())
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

    // Returns the air between the content and a side chevron: one measure for every button, so a
    // word, a glyph and a value are all followed at the same distance.
    // A split button is two cells: its cut stands one padding away from the words and from the
    // chevron, so that each stands centered in its own.
    internal mtd arrowGap()->f32 => .flags.has(.Split) ? .padding.x + .padding.z : .themeMetrics().btnIcon_SpacingArrowH

    // Reports whether the content and its chevron stand together as one centered group, whatever
    // the width of the button. Only a painter that declares no size fills its button instead, and
    // leaves the chevron at the far edge as a field does.
    internal mtd groupsContent()->bool
    {
        if .flags.has(.CenterContent)
        {
            return true
        }

        switch .arrowPosition
        {
        case .Left, .Right, .RightUpward, .RightDownward: return not .iconPainter or .iconWidth != 0
        default:                                          return false
        }
    }

    // Replaces the displayed icon.
    mtd setIcon(icon: Icon)->void
        where .icon.imageList keeps icon
        where .icon keeps icon.imageList => .button.setIcon(icon)

    // Removes the displayed icon.
    mtd clearIcon()->void => .button.clearIcon()

    // Overrides the icon draw size; zero preserves an axis from the icon descriptor.
    mtd setIconSize(width, height: f32)->void => .button.setIconSize(width, height)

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
        where .iconPainter keeps painter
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
        where result keeps icon.imageList
        where result keeps parent
        where parent keeps icon.imageList
        where ends parent.children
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
        where result keeps parent
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends parent.children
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
        where ends .name
    {
        // The chevron follows the words at the arrow spacing, as the control measures itself: a
        // chevron set at the far end of a drop-down's arrow cell reads as a separate control.
        .setText(text)
        let content = .itf.measureContent({})
        .resize(Math.ceil(content.x), .position.height)
    }

    // Changes the checked state of a radio, toggle or checkable button without emitting a signal or command.
    mtd setChecked(checked: bool)
    {
        Swag.assert(.flags.has(.Radio) or .flags.has(.Toggle) or .flags.has(.Checkable))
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
        Swag.assert(not newFlags.has(.Checkable) or not newFlags.has(.Radio) and not newFlags.has(.Toggle), "a checkable button never changes its own state")
        .flags = newFlags
        if not .flags.has(.Radio) and not .flags.has(.Toggle) and not .flags.has(.Checkable)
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
        where ends any Application.hookOnEvent
        where ends any Wnd.children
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
        .app().registerHookEvents(me)
        return frame
    }
}
