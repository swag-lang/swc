#global public

using Core, Pixel

// Provides shared pointer state, command-state integration, icons, and activation signals for buttons.
struct Button
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        readonly
        {
            icon:       Icon     // Optional icon displayed by the concrete button.
            iconWidth:  f32      // Explicit icon width, or zero to preserve the icon width.
            iconHeight: f32      // Explicit icon height, or zero to preserve the icon height.
        }

        sigPressed:      SigArray!{func||(*Wnd)}     // Emitted after a completed primary activation.
        sigRightPressed: SigArray!{func||(*Wnd)}     // Emitted when the secondary button is pressed inside the control.
    }

    // Hover and press state, moved by the mouse events the button receives. Connect to
    // 'sigPressed' to react to a press instead of polling it.
    critical:   bool     // Destructive command state, applied independently of its glyph.
    isPressed:  bool     // Whether the button is held down.
    isPressing: bool     // Whether the press gesture started on this button.
    isHot:      bool     // Whether the mouse is over the button.
    isIn:       bool     // Whether the mouse is inside the button rectangle.
}

// The colors of a button drawn as a ground, a border, and a content.
internal struct ButtonInk
{
    ground:  Color
    border:  Color
    content: Color     // Label, or knob of a toggle.
}

impl IWnd for Button
{
    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind == .Hide or evt.kind == .Disable
        {
            .clearPointerState()
        }
    }

    mtd impl onApplyStateEvent(evt: *CommandStateEvent)
    {
        if evt.id != .id
        {
            return
        }

        if evt.updatedFields.has(.Icon) and .icon != evt.icon
        {
            evt.accepted = true
            .setIcon(evt.icon)
        }

        if evt.updatedFields.has(.RenderingHint) and .critical != evt.renderingHint.has(.Critical)
        {
            evt.accepted = true
            .critical    = evt.renderingHint.has(.Critical)
            .invalidate()
        }

        if evt.updatedFields.has(.Name) and .name != evt.name
        {
            evt.accepted = true
            .setText(evt.name)
        }

        if evt.updatedFields.has(.Disabled)
        {
            evt.accepted = true
            .enable(not evt.disabled)
        }
    }
}

impl Button
{
    // Replaces the displayed label, repaints, and lets the next layout pass re-measure it.
    //
    // Pass `null` for a button that shows only its icon. `text` is literal; style a label by
    // writing the runs of `name`, a [[Pixel.RichString]]. A button carrying no explicit width
    // follows its label, so re-labelling one after a language switch is enough to size it again.
    mtd setText(text: maybe string)
        where ends .name
    {
        .name.set(text)
        .invalidate()
        .invalidateLayout()
    }

    // Returns the displayed label, without any style information.
    mtd text()->string => .name.text

    // Replaces the displayed icon and repaints the button.
    mtd setIcon(icon: Icon)
        where .icon.imageList keeps icon
        where .icon keeps icon.imageList
    {
        if .icon == icon
        {
            return
        }

        .icon = icon
        .invalidate()
        .invalidateLayout()
    }

    // Removes the displayed icon, repaints, and lets the next layout pass remeasure it.
    mtd clearIcon()
    {
        if not .icon.isValid()
        {
            return
        }

        .icon.clear()
        .invalidate()
        .invalidateLayout()
    }

    // Overrides the icon draw size; zero on either axis preserves that axis from the icon descriptor.
    mtd setIconSize(width, height: f32)
    {
        Swag.assert(width >= 0 and height >= 0, "icon size cannot be negative")
        if .iconWidth == width and .iconHeight == height
        {
            return
        }

        .iconWidth  = width
        .iconHeight = height
        .invalidate()
        .invalidateLayout()
    }

    // Returns the icon at the size the button draws it.
    internal mtd const displayedIcon()->Icon
    {
        var result: #returntype = .icon
        if .iconWidth
        {
            result.sizeX = .iconWidth
        }

        if .iconHeight
        {
            result.sizeY = .iconHeight
        }

        return result
    }

    // Returns the value that belongs to the interaction state: a disabled button shows no other, and
    // a press outranks the pointer standing on the button.
    internal mtd const forState!{T}(disabled: bool, rest, hot, pressed, unavailable: T)->T
        where result from rest or hot or pressed or unavailable
    {
        switch
        {
        case disabled:   return unavailable
        case .isPressed: return pressed
        case .isHot:     return hot
        default:         return rest
        }
    }

    // Reports whether `evt` activates the focused button: Enter, or Space while the keyboard shows
    // that it stands here.
    internal mtd isActivationKey(evt: *KeyEvent)->bool
    {
        return evt.kind == .Pressed and
               evt.modifiers == .None and
               (evt.key == .Return or (evt.key == .Space and .hasVisibleFocus()))
    }

    // Draws `icon` and the caption in `rect`.
    internal mtd paintCaption(painter: *Painter, rect: Math.Rectangle, icon: Icon, color: Color, alignment: StringHorzAlignment, bold = false)
        where ends painter
    {
        var format: RichStringFormat
        .theme().setTextColors(ref format, color)
        format.horzAlignment = alignment
        format.vertAlignment = .Center
        format.flags         = .Clip
        format.font          = .font()
        if bold
        {
            format.fontStyle = .Bold
        }

        Theme.drawIconText(painter, rect, icon, ref .name, format, .themeMetrics().iconText_Margin, accessKey: me.accessKey, showAccessKey: .showsAccessKeys())
    }

    // Returns the width the caption and the optional icon need side by side.
    //
    // The layout matches [[Gui.Theme.drawIconText]], which every button paints its
    // content with; the padding a concrete button adds around that content is its own.
    // `bold` measures against the bold face a strong emphasis paints the caption with.
    internal mtd captionWidth(bold = false)->f32
    {
        var format: RichStringFormat
        format.font = .font()
        if bold
        {
            format.fontStyle = .Bold
        }

        var result = 0_f32
        if not .name.isEmpty()
        {
            // Measured at the density the glyphs are really drawn at: laid out at a scale of
            // one and drawn at another, the run comes out wider than the width a caller sized
            // the button to, and the caption loses its last letter to the clip.
            .name.compute()
            Painter.computeLayout({0, 0, MaxTextLayoutExtent, MaxTextLayoutExtent}, ref .name, format, .deviceScale())
            result = .name.boundRect.width
        }

        if .icon.isValid()
        {
            let width = .displayedIcon().sizeX
            result += width
            if result != width
            {
                result += .themeMetrics().iconText_Margin
            }
        }

        return result
    }

    // Returns the rectangle the keyboard-focus ring belongs on, for a button that draws a marker
    // beside a caption rather than a ground of its own.
    //
    // The traversal stop is the whole cell, but a check box or a radio button is almost never as
    // wide as what it shows: laid out in a column of a form it takes the column's width, and a
    // ring around that encloses as much empty ground as content. The mark closes on the marker and
    // its wording instead, keeping the air the ring would have kept inside a control that has a
    // shape — and never leaving the cell, so it cannot reach the option on the next line.
    //
    // Call it after the caption is drawn: the ink of the wording is what it measures.
    internal mtd markerFocusRect(box: Math.Rectangle)->Math.Rectangle
    {
        var result: #returntype = box
        if not .name.isEmpty()
        {
            result.combine(.name.boundRect)
        }

        // [[Gui.Theme.drawFocusRing]] draws outside the rectangle it is handed, so the cell, less
        // the room the ring takes, is the ceiling: a mark reaching past it would collide with the
        // option on the next line.
        let metrics = .themeMetrics()
        var cell    = .clientRect()
        cell.inflate(-(metrics.focusRing_Offset + metrics.focusRing_Size))
        result.intersect(cell)
        return result
    }

    internal mtd clearPointerState()
    {
        if not .isHot and not .isIn and not .isPressed and not .isPressing
        {
            return
        }

        .isHot, .isIn = false
        .isPressed, .isPressing = false
        .invalidate()
    }

    // Updates shared pointer state and reports a completed primary activation.
    internal mtd processMouseEvent(evt: *MouseEvent)->bool
    {
        let pos = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Wheel:
            evt.accepted = false

        case .Enter:
            .isHot, .isIn = true
            .invalidate()

        case .Leave:
            .isHot, .isIn = false
            .invalidate()

        case .Move:
            if not .isPressing
            {
                break
            }

            let rect = .clientRect()
            if not rect.contains(pos)
            {
                .isPressed, .isIn = false
                .invalidate()
            }
            else
            {
                .isIn = true
                if not .isPressed
                {
                    .isPressed = true
                    .invalidate()
                }
            }

        // The second press of two quick clicks is a press like any other: the first one may even have
        // gone to another button that stood at the same place.
        case .Pressed, .DoubleClick:
            if evt.button == .Left
            {
                // The press itself says where the pointer is: it may have reached the button
                // without an Enter, when the window appears under a still pointer or a menu closes
                // over the button.
                .isPressed, .isPressing = true
                .isHot, .isIn = .clientRect().contains(pos)
                .captureMouse()
                .invalidate()
            }
            else if evt.button == .Right
            {
                // Like the primary press, the secondary press carries its own position and may
                // arrive before a pointer-enter event has populated `.isIn`.
                if .clientRect().contains(pos)
                {
                    .sigRightPressed.call(me)
                }
            }

        case .Released:
            if evt.button == .Left
            {
                let notifyPressed = .isPressed and .isIn

                if .isPressing or .isPressed
                {
                    .isPressing = false
                    .releaseMouse()
                }

                if .isPressed
                {
                    .isPressed, .isPressing = false
                    if notifyPressed
                    {
                        .sigPressed.call(me)
                    }

                    .invalidate()
                }

                return notifyPressed
            }

        default:
            break
        }

        return false
    }
}
