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
        let bc         = evt.paintContext
        let theme      = .theme()
        let rects      = .themeRects()
        let clientRect = .clientRect()
        let ink        = .stateInk(bc.isDisabled)
        .aniBk.apply(me, ink.ground)
        .aniBorder.apply(me, ink.border)
        .aniMark.apply(me, ink.content)
        .focusRingRadius = rects.btnToggle_Bk.radius

        theme.drawSubRect(bc.painter, clientRect, ref rects.btnToggle_Bk, .aniBk.cur())
        theme.drawSubRect(bc.painter, clientRect, ref rects.btnToggle_Border, .aniBorder.cur())

        // The knob rests at the end of its state unless a toggle is sliding it there.
        if not .app().animator.isActive(me, AnimationChannel.from("Gui.Toggle.Knob"))
        {
            .knob = .checked ? 1 : 0
        }

        let side = clientRect.height
        let knob = Math.Rectangle{clientRect.x + .knob * (clientRect.width - side), clientRect.y, side, side}
        theme.drawSubRect(bc.painter, knob, ref rects.btnToggle_Mark, .aniMark.cur())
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
        evt.accepted = .isActivationKey(evt)
        if evt.accepted
        {
            .toggle()
        }
    }
}

impl ToggleButton
{
    // Creates a toggle button with an optional command identifier.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*ToggleButton
        where result from nothing
        where ends parent.children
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
        where ends .id
        where ends any Application.animator.animations
        where ends any Application.postedEvents
        where ends me
    {
        .checked = not .checked
        .slideKnob()
        .invalidate()
        .sigChanged.call(me)
        .postCommandEvent(.id)
    }
}

private impl ToggleButton
{
    mtd stateInk(disabled: bool)->ButtonInk
    {
        let colors      = .themeColors()
        let unavailable = ButtonInk{colors.btnToggle_DisabledBk, colors.btnToggle_DisabledBorder, colors.btnToggle_DisabledMark}
        if .checked
        {
            return .forState!{ButtonInk}(disabled,
                                         rest: {colors.btnToggle_OnBk, colors.btnToggle_OnBorder, colors.btnToggle_OnMark},
                                         hot: {colors.btnToggle_OnHotBk, colors.btnToggle_OnHotBorder, colors.btnToggle_OnHotMark},
                                         pressed: {colors.btnToggle_OnPressedBk, colors.btnToggle_OnPressedBorder, colors.btnToggle_OnPressedMark},
                                         unavailable: unavailable)
        }

        return .forState!{ButtonInk}(disabled,
                                     rest: {colors.btnToggle_OffBk, colors.btnToggle_OffBorder, colors.btnToggle_OffMark},
                                     hot: {colors.btnToggle_OffHotBk, colors.btnToggle_OffHotBorder, colors.btnToggle_OffHotMark},
                                     pressed: {colors.btnToggle_OffPressedBk, colors.btnToggle_OffPressedBorder, colors.btnToggle_OffPressedMark},
                                     unavailable: unavailable)
    }

    mtd slideKnob()
    {
        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
        options.easing   = .EaseOut
        discard .app().animator.animateF32(me, AnimationChannel.from("Gui.Toggle.Knob"), .knob, .checked ? 1 : 0, func(button, value) { button.knob = value }, options)
    }
}
