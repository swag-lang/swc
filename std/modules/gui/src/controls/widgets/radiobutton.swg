#global public

using Core, Pixel

// Lets the user select one option from an optional group.
struct RadioButton
{
    public
    {
        using button: Button     // Embedded button behavior and presentation.

        groupId: maybe WndId     // Identifier shared by mutually exclusive siblings; null leaves the button ungrouped.

        readonly
        {
            flags = RadioButtonFlags.None     // Active marker placement options.
            checked: bool     // Whether this option is selected.
        }

        sigChanged: SigArray!{func||(*Wnd)}     // Emitted after a user action selects the button.
    }

    // The chosen look is laid over the resting one at `markPresence`, which eases when the button
    // is chosen or left, so the dot grows in one option as it fades from the other.
    markPresence: f32
}

// Configures radio button marker placement.
#[Swag.EnumFlags]
enum RadioButtonFlags
{
    None = 0         // Places the marker at the left edge.
    RightAligned     // Places the marker at the right edge.
}

impl IWnd for RadioButton
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let bc     = evt.paintContext
        let colors = .themeColors()
        let rects  = .themeRects()

        // A chosen button is an Arc ring around an Arc dot, and stays one under the pointer; an
        // unchosen one only strengthens its ring.
        var ink = .restingMarkerInk(bc.isDisabled, .checked)
        if bc.isDisabled
        {
            ink.chosen       = colors.btnCheck_DisabledBk
            ink.chosenBorder = colors.btnCheck_DisabledBorder
            ink.mark         = colors.btnCheck_CheckedDisabledBk
        }
        else
        {
            let engaged = .isHot or .isPressed
            ink.chosen       = colors.btnCheck_Bk
            ink.chosenBorder = engaged ? colors.btnRadio_CheckedHotMark : colors.btnRadio_CheckedBorder
            ink.mark         = engaged ? colors.btnRadio_CheckedHotMark : colors.btnRadio_CheckedMark
        }

        let shape = MarkerShape{rest: ref rects.btnRadio_Normal,
                                restBorder: ref rects.btnRadio_NormalBorder,
                                chosen: ref rects.btnRadio_Checked,
                                chosenBorder: ref rects.btnRadio_CheckedBorder,
                                mark: ref rects.btnRadio_CheckedMark,
                                growth: 0.3}

        // A disabled button shows its state as it is; an enabled one at the share its dot has reached.
        let presence = bc.isDisabled ? (.checked ? 1_f32 : 0) : .markPresence
        .paintMarkerButton(bc, shape, ink, presence, .flags.has(.RightAligned))
    }

    mtd impl measureContent(_: Math.Point)->Math.Point => .measureMarkerButton()

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if .processMouseEvent(evt)
        {
            .selectFromUser()
        }
    }

    // Space or Enter selects the focused radio button, and the arrows move inside its group.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = .isActivationKey(evt)
        if evt.accepted
        {
            .selectFromUser()
            return
        }

        if evt.kind != .Pressed or evt.modifiers != .None
        {
            return
        }

        // A group of options is one stop of the keyboard traversal, so Tab is what leaves it and
        // the arrows are what choose inside it. Selecting is what moving means here: an option
        // the keyboard passes over without taking is not a state a radio group can be in.
        switch evt.key
        {
        case .Up, .Left:    evt.accepted = .selectSibling(forward: false)
        case .Down, .Right: evt.accepted = .selectSibling(forward: true)
        default:            break
        }
    }
}

impl RadioButton
{
    // Creates a radio button with an optional command identifier and initial options.
    #[Swag.Discardable]
    func create(parent: *Wnd, name: string, position: Math.Rectangle = {}, id: maybe WndId = null, flags = RadioButtonFlags.None)->*RadioButton
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        let result = createMarkerButton!{RadioButton}(parent, name, position, id)
        result.flags = flags
        return result
    }

    // Changes the selected state without emitting a change signal or command.
    //
    // Selecting a grouped button clears its selected siblings.
    mtd setChecked(checked: bool)
        where ends any Application.animator.animations
    {
        if .checked == checked
        {
            return
        }

        .checked = checked
        if checked
        {
            .uncheckGroupSiblings()
        }

        easeMarkPresence(me, checked)
    }

    // Reports whether this option is selected.
    mtd const isChecked()->bool => .checked

    // Adds and removes marker placement options, then repaints the button.
    mtd updateFlags(add: RadioButtonFlags = .None, remove = RadioButtonFlags.None)
    {
        .flags.add(add)
        .flags.remove(remove)
        .invalidate()
    }

    internal mtd selectFromUser()
        where ends .id
        where ends any Application.animator.animations
        where ends any Application.postedEvents
        where ends me
    {
        if .checked
        {
            return
        }

        .setChecked(true)
        .sigChanged.call(me)
        .postCommandEvent(.id)
    }

    // Selects the next or previous option of this button's group and reports whether one was found.
    //
    // The order is the order the options were created in and it wraps, so the arrows stay inside
    // the group however long they are held: a group that let the last option pass the key on
    // would hand the keyboard to whatever stands beside it, which is what Tab is for. An ungrouped
    // button has nothing to move to. The selected option takes the keyboard with it, so the ring
    // keeps standing on the option that is checked.
    mtd selectSibling(forward: bool)->bool
    {
        if (.groupId).count == 0 or not .parent
        {
            return false
        }

        var group: Array!{*RadioButton}
        for child in .parent.children
        {
            if child is RadioButton as other where other.groupId == .groupId and
                                                   other.isFocusStop() and
                                                   other.isLocallyVisible() and
                                                   other.isLocallyEnabled()
            {
                group.add(other)
            }
        }

        let count = cast(s64, group.count)
        if count < 2 or not .isFocusStop()
        {
            return false
        }

        group.sort(func(a, b: *RadioButton)->s32 => a.tabSequence <=> b.tabSequence)
        let current = Slice.findLinear(group.toSlice(), me)
        if current == Swag.U64.Max
        {
            return false
        }

        let step = forward ? 1_s64 : count - 1
        let next = group[cast(u64, ((cast(s64, current) + step) % count))]
        if not next.requestFocus(.Navigation)
        {
            return false
        }

        next.selectFromUser()
        return true
    }

    // Clears selected sibling radios from the same non-null group.
    mtd uncheckGroupSiblings()
    {
        if (.groupId).count == 0 or not .parent
        {
            return
        }

        for c in .parent.children
        {
            if c == cast(*Wnd, me)
            {
                continue
            }

            if c is RadioButton as other where other.groupId == .groupId
            {
                other.setChecked(false)
            }
        }
    }
}
