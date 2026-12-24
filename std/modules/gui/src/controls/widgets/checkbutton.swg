#global public

using Core, Pixel

// Selects the unchecked, checked, or indeterminate state displayed by a check button.
enum CheckState
{
    Unchecked         // The option is not selected.
    Checked           // The option is selected.
    Indeterminate     // The represented values have mixed states.
}

// Configures check button interaction and marker placement.
#[Swag.EnumFlags]
enum CheckButtonFlags
{
    None = 0         // Uses a two-state button with a left-aligned marker.
    TriState         // Includes the indeterminate state in the user toggle cycle.
    RightAligned     // Places the marker at the right edge.
}

// Lets the user enable an option or choose among three check states.
struct CheckButton
{
    public
    {
        using button: Button     // Embedded button behavior and presentation.

        readonly
        {
            state = CheckState.Unchecked      // Current displayed state.
            flags = CheckButtonFlags.None     // Active interaction and placement options.
        }

        sigChanged: SigArray!{func||(*Wnd)}     // Emitted after a user action changes the state.
    }

    // The chosen look is laid over the resting one at `markPresence`, which eases when the state
    // changes, so a box fills and empties instead of snapping. `markState` is the chosen state
    // being shown, which an emptying box still needs once its state is back to unchecked.
    markPresence: f32
    markState = CheckState.Checked
}

impl IWnd for CheckButton
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let bc     = evt.paintContext
        let colors = .themeColors()
        let rects  = .themeRects()

        // The answer a box holds survives the pointer: a checked box stays an Arc box under it and
        // only deepens, and an unchecked one only strengthens its ring.
        let checked = .state != .Unchecked
        var ink     = .restingMarkerInk(bc.isDisabled, checked)
        if bc.isDisabled
        {
            ink.chosen, ink.chosenBorder = colors.btnCheck_CheckedDisabledBk
            ink.mark = colors.btnCheck_DisabledMark
        }
        else
        {
            let engaged = .isHot or .isPressed
            ink.chosen       = engaged ? colors.btnCheck_CheckedHotBk : colors.btnCheck_CheckedBk
            ink.chosenBorder = engaged ? colors.btnCheck_CheckedHotBk : colors.btnCheck_CheckedBorder
            ink.mark         = colors.btnCheck_CheckedMark
        }

        var shape = MarkerShape{rest: ref rects.btnCheck_Normal,
                                restBorder: ref rects.btnCheck_NormalBorder,
                                chosen: ref rects.btnCheck_Checked,
                                chosenBorder: ref rects.btnCheck_CheckedBorder,
                                mark: ref rects.btnCheck_CheckedMark,
                                growth: 0.2}
        if (checked ? .state : .markState) == .Indeterminate
        {
            shape.chosen       = ref rects.btnCheck_Undefined
            shape.chosenBorder = ref rects.btnCheck_UndefinedBorder
            shape.mark         = ref rects.btnCheck_UndefinedMark
        }

        // A disabled box shows its state as it is; an enabled one at the share its mark has reached.
        let presence = bc.isDisabled ? (checked ? 1_f32 : 0) : .markPresence
        .paintMarkerButton(bc, shape, ink, presence, .flags.has(.RightAligned))
    }

    mtd impl measureContent(_: Math.Point)->Math.Point => .measureMarkerButton()

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if .processMouseEvent(evt)
        {
            .toggle()
        }
    }

    // Space or Enter toggles the focused check button.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = .isActivationKey(evt)
        if evt.accepted
        {
            .toggle()
        }
    }
}

impl CheckButton
{
    // Creates a check button with an optional command identifier and initial options.
    #[Swag.Discardable]
    func create(parent: *Wnd, name: string, position: Math.Rectangle = {}, id: maybe WndId = null, flags = CheckButtonFlags.None)->*CheckButton
        where result from nothing
        where ends parent.children
    {
        Swag.assert(parent != null)
        let result = createMarkerButton!{CheckButton}(parent, name, position, id)
        result.flags = flags
        return result
    }

    // Advances to the next state and emits the same notifications as a user action.
    mtd toggle()
        where ends .id
        where ends any Application.animator.animations
        where ends any Application.postedEvents
        where ends me
    {
        switch .state
        {
        case .Unchecked:     .state = .Checked
        case .Checked:       .state = .flags.has(.TriState) ? .Indeterminate : .Unchecked
        case .Indeterminate: .state = .Unchecked
        }

        .easeMark()
        .sigChanged.call(me)
        .postCommandEvent(.id)
    }

    // Changes the displayed state without emitting a change signal or command.
    mtd setState(newState: CheckState)
        where ends any Application.animator.animations
    {
        if .state == newState
        {
            return
        }

        .state = newState
        .easeMark()
    }

    // Adds and removes interaction and placement options, then repaints the button.
    mtd updateFlags(add: CheckButtonFlags = .None, remove = CheckButtonFlags.None)
    {
        .flags.add(add)
        .flags.remove(remove)
        .invalidate()
    }

    // Reports whether the option is selected.
    mtd const isChecked()->bool => .state == .Checked

    // Reports whether the represented values have mixed states.
    mtd const isIndeterminate()->bool => .state == .Indeterminate
}

private impl CheckButton
{
    mtd easeMark()
    {
        if .state != .Unchecked
        {
            .markState = .state
        }

        easeMarkPresence(me, .state != .Unchecked)
    }
}
