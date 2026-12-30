#global public

using Core, Pixel

// Configures password-edit interaction and presentation.
#[Swag.EnumFlags]
enum PasswordEditFlags
{
    None = 0         // Shows only the masked editor.
    RevealButton     // Shows a trailing button that reveals the password only while held.
}

// Edits a password without storing its plaintext in a regular text backing store.
//
// The private child edit box contains only one mask character per rune. Plaintext bytes stay in
// fixed-capacity storage except while the reveal button is held, clipboard shortcuts are disabled,
// and every plaintext buffer is cleared before masking resumes or the widget is destroyed.
struct PasswordEdit
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        sigChanged:   SigArray!{func||(*Wnd)}     // Emitted after the password changes.
        sigSubmitted: SigArray!{func||(*Wnd)}     // Emitted when Enter is pressed.
        sigCancelled: SigArray!{func||(*Wnd)}     // Emitted when Escape is pressed.

        readonly flags = PasswordEditFlags.RevealButton     // Active interaction and presentation options.
    }

    #[Swag.View]
    late edit: *EditBox     // Mask-only child owned by this control.

    public
    {
        #[Swag.View]
        revealButton: maybe *IconButton     // Optional press-and-hold reveal action.
        storage:      [1024] u8             // Fixed storage avoids reallocating plaintext through a general allocator.
        byteCount:    u64                   // Number of occupied plaintext bytes.
        runeCount:    u64                   // Number of entered Unicode code points.
        savedSelBeg:  u64                   // Mask selection start saved while plaintext is visible.
        savedSelEnd:  u64                   // Mask selection end saved while plaintext is visible.
        isRevealed:   bool                  // Whether the child currently contains plaintext for painting.
    }
}

private impl PasswordEdit
{
    mtd byteOffsetAt(runeIndex: u64)->u64
    {
        var byteOffset = 0_u64
        for _ in runeIndex
        {
            let {c: _, eat} = Utf8.decodeRune(.storage[byteOffset until .byteCount])
            byteOffset += eat
        }

        return byteOffset
    }

    mtd refresh(caret: u64)
    {
        var mask: Array!{u8}
        mask.resize(.runeCount)
        if mask.count
        {
            Swag.memset(mask.storage(), '*', mask.count)
        }

        .edit.setText(mask.count ? Swag.makeString(mask.buffer, mask.count) : "", false)
        .edit.setSelection(caret, caret)
    }

    mtd layoutChildren()
    {
        let rect = .clientRect()
        .edit.setPosition(rect)
        if not .revealButton
        {
            return
        }

        let inset = 2_f32
        let side  = Math.max(rect.height - inset * 2, 0)
        .revealButton.setPosition(rect.right() - side - inset, inset, side, side)
        .edit.setTrailingMargin(side + inset * 2)
    }

    mtd setRevealed(revealed: bool)
    {
        if .isRevealed == revealed
        {
            return
        }

        if revealed
        {
            .savedSelBeg = .edit.selBeg
            .savedSelEnd = .edit.selEnd
            .isRevealed  = true
            .edit.setText(Swag.makeString(ref .storage[0], .byteCount), false)
            .edit.setSelection(.byteOffsetAt(.savedSelBeg), .byteOffsetAt(.savedSelEnd))
            .app().registerHookEvents(me)
            return
        }

        .app().unregisterHookEvents(me)
        Crypto.secureClear(.edit.textStorage.toSlice())
        .isRevealed = false
        .refresh(.savedSelEnd)
        .edit.setSelection(.savedSelBeg, .savedSelEnd)
    }

    mtd handleRevealEvent(wnd: *Wnd, evt: IEvent)->bool
    {
        if evt is MouseEvent as mouse
        {
            switch mouse.kind
            {
            case .Pressed:
                if mouse.button == .Left
                {
                    .setRevealed(true)
                }

            case .Released:
                if mouse.button == .Left
                {
                    .setRevealed(false)
                }

            case .Move:
                let button = unwrap .revealButton
                if button.isPressing
                {
                    .setRevealed(wnd.clientRect().contains(wnd.surfaceToLocal(mouse.surfacePos)))
                }

            case .Leave:
                .setRevealed(false)

            default:
                break
            }
        }

        return false
    }

    mtd eraseRunes(start, end: u64)
    {
        if start >= end
        {
            return
        }

        let firstByte  = .byteOffsetAt(start)
        let endByte    = .byteOffsetAt(end)
        let removeSize = endByte - firstByte
        let tailSize   = .byteCount - endByte
        if tailSize
        {
            Memory.copyOverlapping(ref .storage[firstByte], ref .storage[endByte], tailSize)
        }

        Crypto.secureClear(.storage[.byteCount - removeSize until .byteCount])
        .byteCount -= removeSize
        .runeCount -= end - start
    }

    mtd eraseSelection()->struct { changed: bool, caret: u64 }
    {
        let start = Math.min(.edit.selBeg, .edit.selEnd)
        let end   = Math.max(.edit.selBeg, .edit.selEnd)
        if start == end
        {
            return {changed: false, caret: start}
        }

        .eraseRunes(start, end)
        return {changed: true, caret: start}
    }

    mtd insertRune(value: rune)
    {
        var encoded: [4] u8
        let count = Utf8.encodeRune(encoded, value)

        let selectionStart = Math.min(.edit.selBeg, .edit.selEnd)
        let selectionEnd   = Math.max(.edit.selBeg, .edit.selEnd)
        let selectedBytes  = .byteOffsetAt(selectionEnd) - .byteOffsetAt(selectionStart)
        if .byteCount - selectedBytes + count > #sizeof(.storage)
        {
            Crypto.secureClear(encoded)
            return
        }

        let erased     = .eraseSelection()
        let caret      = erased.caret
        let byteOffset = .byteOffsetAt(caret)
        let tailSize   = .byteCount - byteOffset
        if tailSize
        {
            Memory.copyOverlapping(ref .storage[byteOffset + count], ref .storage[byteOffset], tailSize)
        }

        Swag.memcpy(ref .storage[byteOffset], ref encoded[0], count)
        .byteCount += count
        .runeCount += 1
        Crypto.secureClear(encoded)
        .refresh(caret + 1)
        .sigChanged.call(me)
    }

    mtd eraseFromKey(key: Input.Key)
    {
        let selection = .eraseSelection()
        var changed   = selection.changed
        var caret     = selection.caret
        if not changed and key == .Back and caret
        {
            .eraseRunes(caret - 1, caret)
            caret   -= 1
            changed = true
        }
        else if not changed and key == .Delete and caret < .runeCount
        {
            .eraseRunes(caret, caret + 1)
            changed = true
        }

        if changed
        {
            .refresh(caret)
            .sigChanged.call(me)
        }
    }

    mtd handleEditEvent(_: *Wnd, evt: IEvent)->bool
    {
        switch evt
        {
        case KeyEvent as key:
            if .isRevealed
            {
                key.accepted = true
                return true
            }

            if key.kind == .Character
            {
                if key.character >= 0x20_rune
                {
                    .insertRune(key.character)
                }

                key.accepted = true
                return true
            }

            if key.kind == .Pressed and (key.key == .Back or key.key == .Delete)
            {
                .eraseFromKey(key.key)
                key.accepted = true
                return true
            }

            // Clipboard text is never imported or exported. This also prevents the child edit
            // box from changing its mask without changing the password storage.
            if key.kind == .Pressed and
               (key.modifiers.has(.Control) and
                (key.key == .C or key.key == .X or key.key == .V or key.key == .Insert) or
                key.modifiers.has(.Shift) and
                key.key == .Insert)
            {
                key.accepted = true
                return true
            }

        // Dropped text would land in the masked box, shown in clear, and never reach the password
        // storage: the field refuses every payload.
        case DragDropEvent as drop:
            drop.effect   = .None
            drop.accepted = false
            return true
        }

        return false
    }
}

impl IWnd for PasswordEdit
{
    // Keeps the private edit box fitted to this control.
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .edit != null
        {
            .layoutChildren()
        }
    }

    // Restores masking if input capture or keyboard focus ends elsewhere.
    mtd impl onHookEvent(evt: IEvent)
    {
        if evt is MouseEvent as mouse where mouse.kind == .Released and mouse.button == .Left
        {
            .setRevealed(false)
        }
        else if evt is FocusEvent as focus where focus.kind == .Lost
        {
            .setRevealed(false)
        }
    }

    // Restores masking before a hidden or disabled subtree stops receiving input.
    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind == .Hide or evt.kind == .Disable
        {
            .setRevealed(false)
        }
    }

    // Clears plaintext before the GUI releases the widget allocation.
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .setRevealed(false)
        Crypto.secureClear(.storage)
        .byteCount = 0
        .runeCount = 0
    }
}

impl PasswordEdit
{
    // Maximum number of UTF-8 plaintext bytes held by one password edit.
    const MaximumByteLength = 1024

    // Creates an empty password edit with an optional command identifier and reveal button.
    //
    // [[Gui.PasswordEditFlags.RevealButton]] is enabled by default. Passing
    // [[Gui.PasswordEditFlags.None]] omits the button and leaves the field permanently masked.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null, flags: PasswordEditFlags = .RevealButton)->*PasswordEdit
        where result from parent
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

        let result = Wnd.create!{PasswordEdit}(parent, null, pos, id)
        result.flags = flags

        // One stop of the keyboard traversal for the control, on the private box that holds the
        // caret: the mask is this window's, the editing is the box's.
        result.focusPolicy       = .Tab
        result.wndFlags          |= .NoFocusRing
        result.edit              = EditBox.create(result, "", result.clientRect())
        result.edit.focusPolicy  = .Inner
        result.focusDelegate     = result.edit
        result.edit.hookOnEvent  = func|password = result|(wnd, evt) => password.handleEditEvent(wnd, evt)
        result.edit.sigSubmitted += func|password = result|(_) { password.sigSubmitted.call(password) }

        result.edit.sigCancelled += func|password = result|(_) { password.sigCancelled.call(password) }

        if flags.has(.RevealButton)
        {
            let buttonSide = Math.max(pos.height - 4, 0)
            let iconSize   = Math.min(buttonSide * 0.5, 16)
            let reveal     = IconButton.create(result, result.theme().icon(.Eye, iconSize), flags: .IconOnly | .Overlay)
            reveal.focusPolicy  = .None
            reveal.hookOnEvent  = func|password = result|(wnd, evt) => password.handleRevealEvent(wnd, evt)
            result.revealButton = reveal
        }

        result.layoutChildren()
        return result
    }

    // Returns a borrowed view of the UTF-8 plaintext bytes.
    //
    // The view remains valid until the password changes or the widget is destroyed.
    mtd const bytes()->[..] const u8 => .storage[until .byteCount]

    // Returns whether no password bytes are stored.
    mtd const isEmpty()->bool => not .byteCount

    // Selects the complete masked password.
    mtd selectAll()->void => .edit.selectAll()

    // Changes the placeholder displayed while the password is empty.
    mtd setPlaceholder(placeholder: maybe string)->void
        where ends any EditBox.name => .edit.setPlaceholder(placeholder)

    // Changes the edit-box background and border form.
    mtd setForm(form: EditBoxForm)->void => .edit.setForm(form)

    // Changes the leading icon.
    mtd setIcon(icon: Icon)->void
        where .edit.icon.imageList keeps icon => .edit.setIcon(icon)

    // Clears the plaintext and visible mask, optionally emitting [[Gui.PasswordEdit.sigChanged]].
    mtd clear(notify = true)
        where ends any EditBox.children
    {
        .setRevealed(false)
        let changed = .byteCount != 0
        Crypto.secureClear(.storage)
        .byteCount = 0
        .runeCount = 0
        .edit.setText("", false)
        if changed and notify
        {
            .sigChanged.call(me)
        }
    }
}
