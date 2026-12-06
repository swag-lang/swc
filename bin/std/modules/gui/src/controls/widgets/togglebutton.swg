#global public

using Core, Pixel

// Lets the user switch a Boolean option on or off.
struct ToggleButton
{
    public
    {
        using button: Button     // Embedded button behavior and presentation.

        sigChanged: SigArray!{func||(*Wnd)}     // Emitted after a user action changes the state.
    }

    // Color animations of the painted parts, driven by the toggle and hover state.
    aniBk:     BlendColor     // Color animation of the background.
    aniBorder: BlendColor     // Color animation of the border.
    aniMark:   BlendColor     // Color animation of the toggle mark.
    checked:   bool           // Current programmatic state.
    knob:      f32            // Place of the knob along its track, from zero (off) to one (on).
}

impl IWnd for ToggleButton
{
    mtd impl onStateEvent(evt: *StateEvent)
    {
        .button.IWnd.onStateEvent(evt)
        if evt.kind == .Hide or evt.kind == .Disable
        {
            .aniBk.reset()
            .aniBorder.reset()
            .aniMark.reset()
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let bc     = evt.paintContext
        let theme  = .theme()
        let colors = .themeColors()
        let rects  = .themeRects()

        var subRectBk:     maybe *ThemeImageRect
        var subRectBorder: maybe *ThemeImageRect
        var subRectMark:   maybe *ThemeImageRect
        var colorBk:       Color
        var colorBorder:   Color
        var colorMark:     Color

        switch
        {
        case bc.isDisabled:
            colorBk     = colors.btnToggle_DisabledBk
            colorBorder = colors.btnToggle_DisabledBorder
            colorMark   = colors.btnToggle_DisabledMark

        case .isPressed:
            colorBk     = .checked ? colors.btnToggle_OnPressedBk : colors.btnToggle_OffPressedBk
            colorBorder = .checked ? colors.btnToggle_OnPressedBorder : colors.btnToggle_OffPressedBorder
            colorMark   = .checked ? colors.btnToggle_OnPressedMark : colors.btnToggle_OffPressedMark

        case .isHot:
            colorBk     = .checked ? colors.btnToggle_OnHotBk : colors.btnToggle_OffHotBk
            colorBorder = .checked ? colors.btnToggle_OnHotBorder : colors.btnToggle_OffHotBorder
            colorMark   = .checked ? colors.btnToggle_OnHotMark : colors.btnToggle_OffHotMark

        default:
            colorBk     = .checked ? colors.btnToggle_OnBk : colors.btnToggle_OffBk
            colorBorder = .checked ? colors.btnToggle_OnBorder : colors.btnToggle_OffBorder
            colorMark   = .checked ? colors.btnToggle_OnMark : colors.btnToggle_OffMark
        }

        subRectBk     = ref rects.btnToggle_Bk
        subRectBorder = ref rects.btnToggle_Border
        subRectMark   = ref rects.btnToggle_Mark

        .aniBk.apply(me, colorBk)
        .aniBorder.apply(me, colorBorder)
        .aniMark.apply(me, colorMark)

        .focusRingRadius = subRectBk.radius

        // Box
        let clientRect = .clientRect()
        theme.drawSubRect(bc.painter, clientRect, subRectBk, .aniBk.cur())
        theme.drawSubRect(bc.painter, clientRect, subRectBorder, .aniBorder.cur())

        // Content. The knob rests at the end of its state unless a toggle is sliding it there.
        if not .app().animator.isActive(me, AnimationChannel.from("Gui.Toggle.Knob"))
        {
            .knob = .checked ? 1 : 0
        }

        var posBox = clientRect
        posBox.y     = clientRect.vertCenter() - (posBox.height * 0.5)
        posBox.width = posBox.height
        posBox.x     = clientRect.x + .knob * (clientRect.width - posBox.width)
        theme.drawSubRect(bc.painter, posBox, subRectMark, .aniMark.cur())
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if .processMouseEvent(evt)
        {
            .toggle()
        }
    }

    // Space or Enter toggles the focused button.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed or
           evt.modifiers != .None or
           (evt.key == .Space and not .hasVisibleFocus())
        {
            return
        }

        if evt.key == .Space or evt.key == .Return
        {
            .toggle()
            evt.accepted = true
        }
    }
}

impl ToggleButton
{
    // Creates a toggle button with an optional command identifier.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*ToggleButton
    {
        Swag.assert(parent != null)
        var pos = position
        if pos.height == 0
        {
            pos.height = parent.themeMetrics().btnToggle_Height
        }

        if pos.width == 0
        {
            pos.width = parent.themeMetrics().btnToggle_Width
        }

        let result = Wnd.create!{ToggleButton}(parent, null, pos, id)
        result.focusPolicy = .Tab
        result.wndFlags    |= .ActivatesOnKey | .FocusRing
        return result
    }

    // Reports whether the option is on.
    mtd const isChecked()->bool => .checked

    // Changes the state without emitting a change signal or command.
    mtd setChecked(checked: bool)
    {
        if .checked == checked
        {
            return
        }

        .checked = checked
        if .surface
        {
            .app().animator.cancel(me, AnimationChannel.from("Gui.Toggle.Knob"))
        }

        .knob = checked ? 1 : 0
        .invalidate()
    }

    // Flips the state and emits the same notifications as a user action.
    //
    // The knob slides to its new end; a state set by [[Gui.ToggleButton.setChecked]] is shown at once.
    mtd toggle()
    {
        .checked = not .checked
        .slideKnob()
        .invalidate()
        .sigChanged.call(me)
        .postCommandEvent(.id)
    }

    private mtd slideKnob()
    {
        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
        options.easing   = .EaseOut
        discard .app().animator.animateF32(me, AnimationChannel.from("Gui.Toggle.Knob"), .knob, .checked ? 1 : 0, func(button, value) { button.knob = value }, options)
    }
}
