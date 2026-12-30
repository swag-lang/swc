#global public

using Core, Pixel, Gui.Properties

// Selects push button visual emphasis.
//
// The charter has four buttons: the primary action, filled with what acts; the secondary one,
// transparent in a hairline ring; the quiet one, its words alone; and the destructive one, a
// secondary button whose words say what is lost. A surface shows one primary action at most.
enum PushButtonForm
{
    Normal          // The secondary button: transparent, a hairline ring, the body ink.
    Default         // The primary action because the keyboard says so: the dialog's default answer.
    Flat            // The quiet button: its words alone, raised under the pointer.
    Strong          // The primary action because the surface says so, with a bold label.
    Destructive     // A secondary button whose label, in the critical tone, says what is lost.

    // A mode the reader has turned on. Arc chooses, so it wears the selection ground, writes in
    // Arc and keeps a faint Arc ring — the same mark as a checked tool. It is a state, not an
    // action: a surface shows its one primary action beside it.
    Alternate
}

// Invokes an action from pointer or keyboard input.
struct PushButton
{
    public
    {
        using button: Button     // Embedded button behavior and presentation.

        readonly form = PushButtonForm.Normal     // Current visual emphasis.
    }

    // Color animations of the painted parts, driven by the hover and press state.
    aniBk:     BlendColor     // Color animation of the background.
    aniBorder: BlendColor     // Color animation of the border.
    aniText:   BlendColor     // Color animation of the label.
}

impl IWnd for PushButton
{
    mtd impl onStateEvent(evt: *StateEvent)
    {
        .button.IWnd.onStateEvent(evt)
        if evt.kind == .Hide or evt.kind == .Disable
        {
            .aniBk.reset()
            .aniBorder.reset()
            .aniText.reset()
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let bc         = evt.paintContext
        let theme      = .theme()
        let rects      = .themeRects()
        let clientRect = .clientRect()

        // The emphasis is decided here rather than stored, because it follows the keyboard.
        let form = .paintedForm()
        let ink  = .stateInk(form, bc.isDisabled)
        .aniBk.apply(me, ink.ground)
        .aniBorder.apply(me, ink.border)
        .aniText.apply(me, ink.content)

        let ground = .forState!{*const ThemeImageRect}(bc.isDisabled,
                                                       rest: ref rects.btnPush_Normal,
                                                       hot: ref rects.btnPush_Hot,
                                                       pressed: ref rects.btnPush_Pressed,
                                                       unavailable: ref rects.btnPush_Disabled)
        let border = .forState!{*const ThemeImageRect}(bc.isDisabled,
                                                       rest: ref rects.btnPush_NormalBorder,
                                                       hot: ref rects.btnPush_HotBorder,
                                                       pressed: ref rects.btnPush_PressedBorder,
                                                       unavailable: ref rects.btnPush_DisabledBorder)
        theme.drawSubRect(bc.painter, clientRect, ground, .aniBk.cur())
        theme.drawSubRect(bc.painter, clientRect, border, .aniBorder.cur())

        // The ring is drawn last, around a button whose shape was only just decided, and follows
        // the corner of the tile it was drawn from.
        .focusRingRadius = ground.radius

        // The bold weight is what makes a filled button the primary action of the surface,
        // whether the surface or the keyboard made it so: a dialog's default answer is its primary
        // action too. A button that cannot be pressed is the primary action of nothing, and kept
        // bold it read as a lighter grey than the plain button beside it, in the same disabled state.
        let primary = (form == .Strong or form == .Default) and not bc.isDisabled

        var label = clientRect
        label.inflate(-.themeMetrics().btnPush_Padding)
        .paintCaption(bc.painter, label, .displayedIcon(), .aniText.cur(), .Center, bold: primary)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if .processMouseEvent(evt)
        {
            .postCommandEvent(.id)
        }
    }

    // Space or Enter activates the focused button.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = .isActivationKey(evt)
        if evt.accepted
        {
            .sigPressed.call(cast(*Button, me))
            .postCommandEvent(.id)
        }
    }

    // Reports the room the caption, the optional icon, and the button padding need.
    //
    // The theme push-button width stays a floor, so a short caption keeps the regular
    // button size of the surface and only a caption that would not fit widens it.
    mtd impl measureContent(_: Math.Point)->Math.Point
    {
        let metrics = .themeMetrics()
        return Math.Point{Math.max(.labelWidth(), metrics.btnPush_Width), metrics.btnPush_Height}
    }
}

private impl PushButton
{
    // A filled action keeps its own color through every state. Handed the neutral hover of a plain
    // button, it dropped the tone that made it the action of the surface exactly as the reader
    // reached it.
    mtd stateInk(form: PushButtonForm, disabled: bool)->ButtonInk
    {
        let colors      = .themeColors()
        let unavailable = ButtonInk{colors.btnPush_DisabledBk, colors.btnPush_DisabledBorder, colors.btnPush_DisabledText}
        var result: #returntype
        switch #complete form
        {
        case .Default: result = .forState!{ButtonInk}(disabled,
                                                      rest: {colors.btnPushDefault_Bk, colors.btnPushDefault_Border, colors.btnPushDefault_Text},
                                                      hot: {colors.btnPushDefault_HotBk, colors.btnPushDefault_HotBorder, colors.btnPushDefault_HotText},
                                                      pressed: {colors.btnPushDefault_PressedBk, colors.btnPushDefault_PressedBorder, colors.btnPushDefault_PressedText},
                                                      unavailable: {colors.btnPushDefault_DisabledBk, colors.btnPushDefault_DisabledBorder, colors.btnPushDefault_DisabledText})

        case .Flat: result = .forState!{ButtonInk}(disabled,
                                                   rest: {colors.btnPushFlat_Bk, colors.btnPushFlat_Border, colors.btnPushFlat_Text},
                                                   hot: {colors.btnPushFlat_HotBk, colors.btnPushFlat_HotBorder, colors.btnPushFlat_HotText},
                                                   pressed: {colors.btnPushFlat_PressedBk, colors.btnPushFlat_PressedBorder, colors.btnPushFlat_PressedText},
                                                   unavailable: {colors.btnPushFlat_DisabledBk, colors.btnPushFlat_DisabledBorder, colors.btnPushFlat_DisabledText})

        case .Strong: result = .forState!{ButtonInk}(disabled,
                                                     rest: {colors.btnPush_StrongBk, colors.btnPush_StrongBorder, colors.btnPush_StrongText},
                                                     hot: {colors.btnPush_StrongHotBk, colors.btnPush_StrongHotBorder, colors.btnPush_StrongHotText},
                                                     pressed: {colors.btnPush_StrongPressedBk, colors.btnPush_StrongPressedBorder, colors.btnPush_StrongPressedText},
                                                     unavailable: unavailable)

        case .Alternate: result = .forState!{ButtonInk}(disabled,
                                                        rest: {colors.btnPush_AlternateBk, colors.btnPush_AlternateBorder, colors.btnPush_AlternateText},
                                                        hot: {colors.btnPush_AlternateHotBk, colors.btnPush_AlternateHotBorder, colors.btnPush_AlternateHotText},
                                                        pressed: {colors.btnPush_AlternatePressedBk, colors.btnPush_AlternatePressedBorder, colors.btnPush_AlternatePressedText},
                                                        unavailable: unavailable)

        case .Normal, .Destructive: result = .forState!{ButtonInk}(disabled,
                                                                   rest: {colors.btnPush_Bk, colors.btnPush_Border, colors.btnPush_Text},
                                                                   hot: {colors.btnPush_HotBk, colors.btnPush_HotBorder, colors.btnPush_HotText},
                                                                   pressed: {colors.btnPush_PressedBk, colors.btnPush_PressedBorder, colors.btnPush_PressedText},
                                                                   unavailable: unavailable)
            if form == .Destructive and not disabled
            {
                result.content = .isHot or .isPressed ? colors.btnPush_DestructiveHotText : colors.btnPush_DestructiveText
            }
        }

        if .critical and not disabled
        {
            result.content = colors.critical
        }

        return result
    }
}

impl PushButton
{
    // Replaces the displayed icon.
    mtd setIcon(icon: Icon)->void
        where .icon.imageList keeps icon
        where .icon keeps icon.imageList => .button.setIcon(icon)

    // Removes the displayed icon.
    mtd clearIcon()->void => .button.clearIcon()

    // Overrides the icon draw size; zero preserves an axis from the icon descriptor.
    mtd setIconSize(width, height: f32)->void => .button.setIconSize(width, height)

    // Creates a push button with optional command identifier and visual emphasis.
    //
    // A zero `position` height takes the theme height. A zero width starts at the theme width
    // and then follows the caption, keeping the theme width as a floor.
    #[Swag.Discardable]
    func create(parent: *Wnd, name: string, position: Math.Rectangle = {}, id: maybe WndId = null, form = PushButtonForm.Normal)->*PushButton
        where result keeps parent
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

        let res = Wnd.create!{PushButton}(parent, name, pos, id)
        res.focusPolicy = .Tab
        res.wndFlags    |= .ActivatesOnKey | .FocusRing
        res.form        = form

        // An unstated width belongs to the caption: the theme width above only gives the
        // button a sane size until the first layout pass measures it, and stays its floor.
        if position.width == 0
        {
            res.preferredSize.x = 0
        }

        if id != null
        {
            res.updateCommandState()
        }

        return res
    }

    // Returns the emphasis the button is drawn with, which is not always the one it was given.
    //
    // A surface that names a dominant action draws it filled, and the reader takes that fill to
    // mean "this is what Enter runs". A focused button runs Enter itself, so once the keyboard
    // stands on another action the fill has to be there and not on the one the box was built
    // around — otherwise the box shows two answers to the same question, and the wrong one is
    // the loud one. It goes back to the named action as soon as the keyboard leaves the bar.
    //
    // Only the two plain emphases take part. A quiet button belongs to a tool bar, a strong one is
    // the primary action already, a destructive one must never become the answer Enter gives, and
    // a button that is on is a state; none of them stands for the answer to a box.
    mtd paintedForm()->PushButtonForm
    {
        if .critical and .form != .Flat
        {
            return .Destructive
        }

        if .form != .Normal and .form != .Default
        {
            return .form
        }

        let srf = .surface
        if not srf or not srf.defaultButton
        {
            return .form
        }

        var dominant = srf.defaultButton
        let focus    = srf.app.keyboardFocusWnd
        if focus and focus != dominant and focus.surface == srf
        {
            if focus is PushButton as other
            {
                if other.form == .Normal or other.form == .Default
                {
                    dominant = focus
                }
            }
        }

        return dominant == cast(*Wnd, me) ? PushButtonForm.Default : PushButtonForm.Normal
    }

    // Changes visual emphasis and repaints the button.
    mtd setForm(form: PushButtonForm)
    {
        if .form == form
        {
            return
        }

        .form = form
        .invalidate()
        .invalidateLayout()
    }

    // Pins the button width to its label instead of leaving it to the layout pass.
    //
    // A button created without a width already follows its caption, so this is for a
    // button that must carry a settled width right away — one placed by hand, or one that
    // has to agree with a sibling before any container measures it. `minWidth` keeps a
    // floor under very short captions. Call it again after changing the name, the icon,
    // or the emphasis.
    mtd fitWidthToLabel(minWidth: f32 = 0)
        where ends .name
    {
        .position.width  = Math.max(.labelWidth(), minWidth)
        .preferredSize.x = .position.width
        .invalidateLayout()
    }

    // Returns the width the caption, the optional icon, and the side margins need.
    //
    // The margin is [[Gui.ThemeMetrics.btnPush_TextMargin]], not the paint padding: a
    // button that follows its caption has to look like a button, and the few pixels the
    // painter insets by would leave the words against its border. An icon asks for the
    // icon gap on the trailing side as well, because it is measured on its cell while
    // the caption is measured on its ink, and the two would not read as balanced.
    private mtd labelWidth()->f32
    {
        let metrics = .themeMetrics()

        // A resting button turns bold when the keyboard makes it the answer: its caption still
        // fits then, on a narrower margin.
        var result = .captionWidth(bold: .form == .Strong) + 2 * metrics.btnPush_TextMargin
        if .form == .Normal or .form == .Default
        {
            result = Math.max(result, .captionWidth(bold: true) + 2 * metrics.btnPush_Padding)
        }

        if .icon.isValid() and not .name.isEmpty()
        {
            result += metrics.iconText_Margin
        }

        return result
    }
}
