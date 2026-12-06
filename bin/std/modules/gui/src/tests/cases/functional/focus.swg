#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

const FocusHeadless_Default = "FocusHeadless.Default"
const FocusHeadless_Cancel  = "FocusHeadless.Cancel"

// A form built the way a card is built: a docked action bar created before the content that fills
// what is left over, so creation order and reading order disagree on purpose.
struct FocusHeadlessCard
{
    panel:   *Wnd                 // Raised panel holding the whole card.
    actions: *StackLayoutCtrl     // Action bar docked at the bottom.
    body:    *Wnd                 // Content filling what the bar leaves.
    field:   *EditBox             // Field of the body.
    browse:  *PushButton          // Trailing action on the same line as the field.
    submit:  *PushButton          // Dominant action, in the bar.
}

// Builds a laid-out `FocusHeadlessCard` inside `parent`, at `rect`.
func focusHeadlessCard(parent: *Wnd, rect: Math.Rectangle)->FocusHeadlessCard
{
    var result: #returntype

    result.panel = Wnd.create!{Wnd}(parent, rect)

    result.actions = StackLayoutCtrl.create(result.panel, .Right, {0, 0, 0, 30})
    result.actions.dockStyle = .Bottom
    result.submit  = PushButton.create(result.actions, "Go")

    result.body           = Wnd.create!{Wnd}(result.panel)
    result.body.dockStyle = .Center
    result.field          = EditBox.create(result.body, "", {0, 0, 100, 24})
    result.browse         = PushButton.create(result.body, "...", {110, 0, 40, 24})

    result.panel.applyLayout()
    result.actions.computeLayout()
    return result
}

// A canvas has no traversal stop, but its root hook still receives game-style keyboard input.
#test
{
    var pressedCount: u32
    var host:         Testing.HeadlessHost
    host.setup(400, 200)

    host.root.hookOnEvent = func|ref pressedCount|(_, evt)
    {
        if evt is KeyEvent as key where key.kind == .Pressed
        {
            pressedCount += 1
            return true
        }

        return false
    }

    host.keyPress(.Left)
    Swag.require(pressedCount == 1)
    Swag.require(host.app.keyboardFocusWnd == ref host.root)
}

// The ring reads the way the eye does, not the way the tree was built.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let card  = focusHeadlessCard(ref host.root, {10, 10, 200, 180})
    let order = FocusOrder.collect(ref host.root)

    Swag.require(order.stops.count == 3)
    Swag.require(order.stops[0] == cast(*Wnd, card.field))
    Swag.require(order.stops[1] == cast(*Wnd, card.browse))
    Swag.require(order.stops[2] == cast(*Wnd, card.submit))
}

// Two columns keep their own fields together instead of interleaving row by row.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let left  = focusHeadlessCard(ref host.root, {10, 10, 180, 180})
    let right = focusHeadlessCard(ref host.root, {200, 10, 180, 180})
    let order = FocusOrder.collect(ref host.root)

    Swag.require(order.stops.count == 6)
    Swag.require(order.stops[0] == cast(*Wnd, left.field))
    Swag.require(order.stops[2] == cast(*Wnd, left.submit))
    Swag.require(order.stops[3] == cast(*Wnd, right.field))
    Swag.require(order.stops[5] == cast(*Wnd, right.submit))
}

// Tab walks the ring and wraps around, Shift+Tab walks it backwards.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let card = focusHeadlessCard(ref host.root, {10, 10, 200, 180})
    host.root.setInitialFocus()
    Swag.require(card.field.hasFocus())

    host.keyPress(.Tab)
    Swag.require(card.browse.hasFocus())
    host.keyPress(.Tab)
    Swag.require(card.submit.hasFocus())

    // Wraps rather than leaving the surface.
    host.keyPress(.Tab)
    Swag.require(card.field.hasFocus())

    host.keyPress(.Tab, .Shift)
    Swag.require(card.submit.hasFocus())
}

// Modified Tab belongs to a shortcut or a control, and leaves both focus states alone.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let field = EditBox.create(ref host.root, "", {10, 10, 100, 24})
    let next  = PushButton.create(ref host.root, "Next", {10, 50, 80, 24})
    host.clickWnd(field)
    Swag.require(field.hasFocus() and not field.hasVisibleFocus())

    host.keyPress(.Tab, .Control)
    Swag.require(field.hasFocus() and not field.hasVisibleFocus())
    host.keyPress(.Tab, .Alt)
    Swag.require(field.hasFocus() and not field.hasVisibleFocus())
    host.keyPress(.Tab)
    Swag.require(next.hasVisibleFocus())
}

// Explicit requests cannot move the keyboard into a hidden subtree or a detached window.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let field = EditBox.create(ref host.root, "", {10, 10, 100, 24})
    let panel = Wnd.create!{Wnd}(ref host.root, {10, 50, 150, 50})
    let next  = PushButton.create(panel, "Next", {0, 0, 80, 24})
    field.setFocus()

    panel.hide()
    next.setFocus()
    Swag.require(field.hasFocus() and not next.hasFocus())

    panel.show()
    Swag.require(panel.detachChild(next))
    next.setFocus()
    Swag.require(field.hasFocus() and not next.hasFocus())
    next.setParent(panel)
}

// Removing a pointer-focused widget does not choose a keyboard action. Tab can start afresh.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let panel = Wnd.create!{Wnd}(ref host.root, {10, 10, 140, 24})
    let field = EditBox.create(panel, "", {0, 0, 100, 24})
    let next  = PushButton.create(ref host.root, "Next", {10, 50, 80, 24})
    host.clickWnd(field)
    Swag.require(field.hasFocus() and not field.hasVisibleFocus())

    // Some controls request focus again from their pointer handler.
    field.setFocus()
    panel.hide()
    Swag.require(not next.hasFocus() and not host.surface.restoreFocus())
    host.keyPress(.Tab)
    Swag.require(next.hasVisibleFocus())
}

// Removing a focused subtree skips a stop that rejects focus, and rejects reentry into the
// subtree while focus callbacks are running.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let panel = Wnd.create!{Wnd}(ref host.root, {10, 10, 140, 24})
    let field = EditBox.create(panel, "", {0, 0, 100, 24})
    let veto  = PushButton.create(ref host.root, "Veto", {10, 50, 80, 24})
    let next  = PushButton.create(ref host.root, "Next", {10, 90, 80, 24})
    veto.hookOnEvent = func(_, evt)
    {
        if evt is FocusEvent as focus where focus.kind == .CanGain
        {
            focus.canChangeFocus = false
        }

        return false
    }

    field.sigFocusLost += func|field|(_)
    {
        field.setFocus()
    }

    field.setFocus()
    Swag.require(host.root.detachChild(panel))
    Swag.require(next.hasFocus() and not field.hasFocus())
    panel.setParent(ref host.root)
    Swag.require(next.hasFocus())
}

// An incoming control may disappear during CanGain. Its old keyboard owner must survive.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let field = EditBox.create(ref host.root, "", {10, 10, 100, 24})
    let next  = PushButton.create(ref host.root, "Next", {10, 50, 80, 24})
    next.hookOnEvent = func|next|(_, evt)
    {
        if evt is FocusEvent as focus where focus.kind == .CanGain
        {
            next.hide()
        }

        return false
    }

    field.setFocus()
    host.keyPress(.Tab)
    Swag.require(field.hasFocus() and not field.hasVisibleFocus())
    Swag.require(not next.hasFocus())
}

// A focus query may redirect the transition. The outer request must leave that choice intact.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let field = EditBox.create(ref host.root, "", {10, 10, 100, 24})
    let next  = PushButton.create(ref host.root, "Next", {10, 50, 80, 24})
    let final = EditBox.create(ref host.root, "", {10, 90, 100, 24})
    next.hookOnEvent = func|final|(_, evt)
    {
        if evt is FocusEvent as focus where focus.kind == .CanGain
        {
            final.setFocus()
        }

        return false
    }

    field.setFocus()
    host.keyPress(.Tab)
    Swag.require(final.hasFocus() and not final.hasVisibleFocus())
    Swag.require(not next.hasFocus())
}

// Activation only restores the remembered widget. A changed layout does not choose a replacement.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let field = EditBox.create(ref host.root, "", {10, 10, 100, 24})
    let next  = PushButton.create(ref host.root, "Next", {10, 50, 80, 24})
    field.setFocus()
    host.surface.loseKeyboardFocus()
    field.hide()

    Swag.require(not host.surface.restoreFocus())
    Swag.require(not next.hasFocus())
    host.keyPress(.Tab)
    Swag.require(next.hasVisibleFocus())
}

// A hidden or disabled representative cannot make an entire radio group disappear from Tab.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    let first  = RadioButton.create(ref host.root, "First", {10, 10, 100, 24})
    let second = RadioButton.create(ref host.root, "Second", {10, 40, 100, 24})
    let third  = RadioButton.create(ref host.root, "Third", {10, 70, 100, 24})
    first.groupId  = "choice"
    second.groupId = "choice"
    third.groupId  = "choice"
    first.setChecked(true)
    first.disable()
    second.hide()

    host.keyPress(.Tab)
    Swag.require(third.hasVisibleFocus() and not third.isChecked())
}

// A pointer action leaves the surface without a keyboard selection; Tab starts the traversal.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let card = focusHeadlessCard(ref host.root, {10, 10, 200, 180})

    host.clickWnd(card.submit)
    Swag.require(not card.submit.hasFocus())
    Swag.require(not card.submit.hasVisibleFocus())

    host.keyPress(.Tab)
    Swag.require(card.field.hasFocus())
    Swag.require(card.field.hasVisibleFocus())

    host.clickWnd(card.submit)
    Swag.require(not card.submit.hasFocus() and not card.field.hasFocus())
}

// Native surface deactivation removes the logical focus and its caret, then activation restores
// the recorded stop instead of leaving a control painted as active in a background application.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let edit = EditBox.create(ref host.root, "text", {10, 10, 180, 24})
    var lostCount: u32
    edit.sigFocusLost += func|lostCount = ref lostCount|(_)
    {
        deref lostCount += 1
    }

    edit.setFocus()
    Swag.require(edit.hasFocus())
    Swag.require(edit.timerCaret != null)

    host.surface.loseKeyboardFocus()
    Swag.require(host.app.keyboardFocusWnd == null)
    Swag.require(not edit.hasFocus())
    Swag.require(edit.timerCaret == null)
    Swag.require(host.surface.focusWnd == cast(maybe *Wnd, edit))
    Swag.require(lostCount == 1)

    let focusRestored = host.surface.restoreFocus()
    Swag.require(focusRestored)
    Swag.require(edit.hasFocus())
    Swag.require(edit.timerCaret != null)
}

// Activation cannot invent a focus on a surface that has never chosen one, and clearing a page
// removes both its live focus and the saved point that native activation could restore.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let first = PushButton.create(ref host.root, "First", {10, 10, 80, 24})
    Swag.require(not host.surface.restoreFocus())
    Swag.require(host.app.keyboardFocusWnd == null)

    first.setFocus()
    host.surface.clearFocus()
    Swag.require(host.app.keyboardFocusWnd == null)
    Swag.require(not host.surface.restoreFocus())

    // Enter on a fresh page cannot silently select and press its first button.
    host.keyPress(.Return)
    Swag.require(not first.hasFocus())
    host.surface.clearFocus()

    host.keyPress(.Tab)
    Swag.require(first.hasVisibleFocus())
}

// A hidden or disabled control hands the keyboard to what follows it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let card = focusHeadlessCard(ref host.root, {10, 10, 200, 180})
    card.field.setFocus()
    Swag.require(card.field.hasFocus())

    card.field.hide()
    Swag.require(card.browse.hasFocus())

    card.browse.disable()
    Swag.require(card.submit.hasFocus())

    // A whole form going down hands the keyboard to what follows the form.
    let second = focusHeadlessCard(ref host.root, {220, 10, 160, 180})
    second.field.setFocus()
    second.body.disable()
    Swag.require(second.submit.hasFocus())
}

// A control taken off the surface hands the keyboard on rather than dropping it.
//
// Destroying is deferred, so a focus left pointing into the window is only cleared a frame later,
// with nothing to say where it should have gone. The next Tab then restarted at the top.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let card = focusHeadlessCard(ref host.root, {10, 10, 200, 180})
    card.browse.setFocus()
    Swag.require(card.browse.hasFocus())

    card.browse.destroy()
    Swag.require(card.submit.hasFocus())

    host.pump()
    Swag.require(card.submit.hasFocus())
}

// A Lost callback can dismantle the old focused subtree without recursively losing focus again.
// The new owner is published before that callback runs, so releaseFocus sees that the keyboard
// has already left the subtree being destroyed.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let panel = Wnd.create!{Wnd}(ref host.root, {10, 10, 180, 60})
    let first = EditBox.create(panel, "", {0, 0, 160, 24})
    let next  = EditBox.create(ref host.root, "", {220, 10, 160, 24})

    var lostCount: u32
    first.sigFocusLost += func|panel, lostCount = ref lostCount|(_)
    {
        deref lostCount += 1
        panel.destroy()
    }

    first.setFocus()
    next.setFocus()

    Swag.require(lostCount == 1)
    Swag.require(next.hasFocus())
}

// A composite is one stop, and the focus lands on the part of it that reads the keys.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let password = PasswordEdit.create(ref host.root, {10, 10, 200, 24})
    let list     = ListCtrl.createSimple(ref host.root, {10, 50, 200, 100})
    let order    = FocusOrder.collect(ref host.root)

    Swag.require(order.stops.count == 2)
    Swag.require(order.stops[0] == cast(*Wnd, password))
    Swag.require(order.stops[1] == cast(*Wnd, list))

    password.setFocus()
    Swag.require(password.hasFocus())
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, password.edit))

    host.keyPress(.Tab)
    Swag.require(list.hasFocus())
    Swag.require(host.app.keyboardFocusWnd == cast(maybe *Wnd, list.listView))
}

// A group of options is one stop, entered on the option that is checked.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let a     = RadioButton.create(ref host.root, "A", {10, 10, 120, 24})
    let b     = RadioButton.create(ref host.root, "B", {10, 40, 120, 24})
    let c     = RadioButton.create(ref host.root, "C", {10, 70, 120, 24})
    let after = PushButton.create(ref host.root, "Go", {10, 110, 80, 24})
    a.groupId, b.groupId, c.groupId = "choice"
    b.setChecked(true)

    let order = FocusOrder.collect(ref host.root)
    Swag.require(order.stops.count == 2)
    Swag.require(order.stops[0] == cast(*Wnd, b))
    Swag.require(order.stops[1] == cast(*Wnd, after))

    // The arrows choose inside the group, and Tab is what leaves it.
    b.setFocus()
    host.keyPress(.Down)
    Swag.require(c.isChecked())
    Swag.require(c.hasFocus())

    // The group wraps rather than handing the keyboard to the button beside it.
    host.keyPress(.Down)
    Swag.require(a.isChecked())
    Swag.require(a.hasFocus())

    host.keyPress(.Tab)
    Swag.require(after.hasFocus())
}

// Enter and Escape stand for the two standard buttons of the surface.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)
    host.recordCommands()

    let ok     = PushButton.create(ref host.root, "Ok", {10, 10, 80, 24}, FocusHeadless_Default)
    let cancel = PushButton.create(ref host.root, "Cancel", {100, 10, 80, 24}, FocusHeadless_Cancel)
    let field  = EditBox.create(ref host.root, "", {10, 50, 200, 24})

    host.surface.defaultButton = ok
    host.surface.cancelButton  = cancel

    // A field keeps Enter for its own submitted signal, so the ring stands on something that
    // does not answer keys to see the surface answer for it.
    field.setFocus()
    host.keyPress(.Escape)
    Swag.require(host.lastCommand == FocusHeadless_Cancel)

    host.focus(ref host.root)
    host.keyPress(.Return)
    Swag.require(host.lastCommand == FocusHeadless_Default)

    // A button that is down does not answer for the surface.
    let previous = host.commandCount
    cancel.disable()
    host.focus(ref host.root)
    host.keyPress(.Escape)
    Swag.require(host.commandCount == previous)
}

// A label access key moves focus to its associated editor, while a button mnemonic activates once.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let field = EditBox.create(ref host.root, "", {10, 10, 180, 24})
    let label = Label.create(ref host.root, "Name", {10, 45, 80, 24})
    label.accessKey       = 'n'
    label.accessKeyTarget = field

    var pressed: u32
    let button = PushButton.create(ref host.root, "Open", {10, 80, 100, 24})
    button.accessKey  = 'o'
    button.sigPressed += func|ref pressed|(_)
    {
        pressed += 1
    }

    button.setFocus()
    Swag.require(button.hasFocus())
    host.sendRune(.N, 'N', .Alt)
    Swag.require(field.hasFocus())

    let activated = host.surface.activateAccessKey('o')
    Swag.require(activated)
    Swag.require(pressed == 1)
}

// Hidden, disabled, and ambiguous access keys never activate a guess.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let field  = EditBox.create(ref host.root, "", {10, 10, 180, 24})
    var count: u32
    let first  = PushButton.create(ref host.root, "First", {10, 50, 90, 24})
    let second = PushButton.create(ref host.root, "Second", {110, 50, 90, 24})
    let spare  = PushButton.create(ref host.root, "Spare", {210, 50, 90, 24})
    first.accessKey  = 'x'
    second.accessKey = 'X'
    spare.accessKey  = 'x'
    spare.disable()
    first.sigPressed += func|ref count|(_)
    {
        count += 1
    }

    second.sigPressed += func|ref count|(_)
    {
        count += 1
    }

    field.setFocus()
    host.sendRune(.X, 'x', .Alt)
    Swag.require(field.hasFocus() and count == 0)

    second.hide()
    host.sendRune(.X, 'X', .Alt)
    Swag.require(first.hasFocus() and count == 1)
}

// Both Alt keys keep access-key underlines visible until the last one is released.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 160)

    host.setKeyState(.LMenu, true)
    Swag.require(host.surface.accessKeysVisible)
    host.setKeyState(.RMenu, true)
    host.setKeyState(.LMenu, false)
    Swag.require(host.surface.accessKeysVisible)
    host.setKeyState(.RMenu, false)
    Swag.require(not host.surface.accessKeysVisible)
}

// The arrows walk the group the focus stands in; Tab is what crosses the whole box.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let field = EditBox.create(ref host.root, "", {10, 10, 200, 24})
    let bar   = Wnd.create!{Wnd}(ref host.root, {10, 60, 300, 40})
    bar.arrowNavigation = true
    let yes  = PushButton.create(bar, "Yes", {0, 0, 80, 24})
    let no   = PushButton.create(bar, "No", {90, 0, 80, 24})
    let more = PushButton.create(bar, "More", {180, 0, 80, 24})

    yes.setFocus()
    host.keyPress(.Right)
    Swag.require(no.hasFocus())
    host.keyPress(.Down)
    Swag.require(more.hasFocus())

    // The bar wraps on itself rather than reaching the field above it.
    host.keyPress(.Right)
    Swag.require(yes.hasFocus())
    host.keyPress(.Left)
    Swag.require(more.hasFocus())

    host.keyPress(.Tab)
    Swag.require(field.hasFocus())
}

// A list keeps the keys it reads and hands back the ones it does not.
//
// A control that marks every key handled makes the surface it sits on unanswerable: the box cannot
// be backed out of and the traversal cannot leave the control. A file box opens the keyboard on its
// file list, which is exactly where Escape and Tab have to keep working.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 260)
    host.recordCommands()

    let list   = ListCtrl.createSimple(ref host.root, {10, 10, 200, 120})
    let ok     = PushButton.create(ref host.root, "Ok", {10, 150, 80, 24}, FocusHeadless_Default)
    let cancel = PushButton.create(ref host.root, "Cancel", {100, 150, 80, 24}, FocusHeadless_Cancel)
    list.createLine("a")
    list.createLine("b")
    list.createLine("c")

    host.surface.defaultButton = ok
    host.surface.cancelButton  = cancel

    // What the list reads stays with the list.
    list.setFocus()
    Swag.require(list.hasFocus())
    host.keyPress(.Down)
    Swag.require(list.isLineSelected(0))
    Swag.require(list.hasFocus())

    // What it does not read goes to the surface.
    host.keyPress(.Escape)
    Swag.require(host.lastCommand == FocusHeadless_Cancel)
    Swag.require(list.hasFocus())

    host.keyPress(.Tab)
    Swag.require(ok.hasFocus())
    host.keyPress(.Tab, .Shift)
    Swag.require(list.hasFocus())

    // An empty list has nothing to read at all, and still must not eat the way out.
    list.clear()
    host.keyPress(.Tab)
    Swag.require(ok.hasFocus())
}

// The accent stands on the action Enter would run, which a focused button is.
//
// A box names one dominant action, and the keyboard can stand on another. Left where it was
// created, the fill said Enter would run something other than what the ring points at.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)

    let field = EditBox.create(ref host.root, "", {10, 10, 200, 24})
    let bar   = Wnd.create!{Wnd}(ref host.root, {10, 60, 300, 40})
    bar.arrowNavigation = true
    let ok     = PushButton.create(bar, "Ok", {0, 0, 80, 24}, form: .Default)
    let cancel = PushButton.create(bar, "Cancel", {90, 0, 80, 24})

    host.surface.defaultButton = ok
    host.surface.cancelButton  = cancel

    // The keyboard is in a field, so the box answers Enter with the action it named.
    field.setFocus()
    Swag.require(ok.paintedForm() == .Default)
    Swag.require(cancel.paintedForm() == .Normal)

    host.keyPress(.Tab)
    Swag.require(ok.hasFocus())
    Swag.require(ok.paintedForm() == .Default)

    // The arrows walk the bar and the fill follows them.
    host.keyPress(.Right)
    Swag.require(cancel.hasFocus())
    Swag.require(cancel.paintedForm() == .Default)
    Swag.require(ok.paintedForm() == .Normal)

    host.keyPress(.Left)
    Swag.require(ok.hasFocus())
    Swag.require(ok.paintedForm() == .Default)
    Swag.require(cancel.paintedForm() == .Normal)

    // Back on the field, the box shows its own default again.
    host.keyPress(.Tab, .Shift)
    Swag.require(field.hasFocus())
    Swag.require(ok.paintedForm() == .Default)
    Swag.require(cancel.paintedForm() == .Normal)
}

// A box gives the keyboard back to the control it was opened from.
//
// The surface under a modal keeps its own focus while the box runs, so backing out of the box
// resumes the form where the reader left it instead of restarting the traversal somewhere else.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 240)

    let card = focusHeadlessCard(ref host.root, {10, 10, 200, 180})
    card.browse.setFocus()
    Swag.require(card.browse.hasFocus())

    let dlg = Dialog.create(ref host.surface, 260, 150, title: "Pick")
    dlg.addButton("Ok", Dialog.BtnOk, true)
    dlg.addButton("Cancel", Dialog.BtnCancel)

    host.clickModalButtonWhenShown(Dialog.BtnCancel)
    let modalResult = dlg.doModal()
    Swag.require(modalResult == Dialog.BtnCancel)
    Swag.require(host.autoHandled)

    // The box is queued for destruction on the way out; the surface is gone once that is drained.
    host.pump()
    Swag.require(host.openedSurfaceCount() == 0)

    Swag.require(card.browse.hasFocus())
    host.keyPress(.Tab)
    Swag.require(card.submit.hasFocus())
}

// A lone stop has no local arrow destination. Tab can still leave its group.
#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 200)

    let alone = PushButton.create(ref host.root, "A", {10, 10, 80, 24})
    let box   = Wnd.create!{Wnd}(ref host.root, {10, 60, 200, 40})
    box.arrowNavigation = true
    let inner = PushButton.create(box, "B", {0, 0, 80, 24})

    inner.setFocus()
    host.keyPress(.Right)
    Swag.require(inner.hasFocus() and not inner.hasVisibleFocus())
    host.keyPress(.Right, .Shift)
    Swag.require(inner.hasFocus())
    host.keyPress(.Right, .Control)
    Swag.require(inner.hasFocus())
    host.keyPress(.Tab)
    Swag.require(alone.hasVisibleFocus())
}

// A box opens on its default action. Tab and Shift+Tab turn on the navigation ring.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)

    let dlg = Dialog.create(ref host.surface, 260, 150, title: "Confirm")
    let yes = dlg.addButton("Yes", Dialog.BtnYes)
    let no  = dlg.addButton("No", Dialog.BtnNo, true)

    var checked: bool
    host.app.sigFrame += func|host = ref host, yes, no, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        deref checked = true

        // Reading order would have opened on `Yes`, and a focused button answers Enter itself:
        // the box would have answered yes to a question whose default is no.
        Swag.require(no.hasFocus() and not no.hasVisibleFocus())
        host.keyPress(.Tab)
        Swag.require(yes.hasVisibleFocus())
        host.keyPress(.Tab, .Shift)
        Swag.require(no.hasVisibleFocus())
        host.keyPress(.Return)
    }

    let modalResult = dlg.doModal()
    Swag.require(modalResult == Dialog.BtnNo)
    Swag.require(checked)
}

// A callback cannot take the keyboard away from a modal box through its disabled caller.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)

    let caller = EditBox.create(ref host.root, "caller", {20, 20, 180, 26})
    host.clickWnd(caller)
    Swag.require(caller.hasFocus() and not caller.hasVisibleFocus())
    let dlg    = Dialog.create(ref host.surface, 260, 150, title: "Confirm")
    let cancel = dlg.addButton("Cancel", Dialog.BtnCancel, true)

    var checked: bool
    host.app.sigFrame += func|host = ref host, caller, cancel, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        deref checked = true

        Swag.require(host.surface.isDisabled and cancel.hasFocus())
        caller.setFocus()
        Swag.require(cancel.hasFocus() and not caller.hasFocus())
        host.keyPress(.Escape)
    }

    let modalResult = dlg.doModal()
    Swag.require(modalResult == Dialog.BtnCancel)
    Swag.require(checked and caller.hasFocus() and not caller.hasVisibleFocus())
}

// A box with something to fill in opens on that instead, and its default still answers Enter.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)

    let dlg   = Dialog.create(ref host.surface, 260, 160, title: "Rename")
    let field = EditBox.create(dlg.view(), "name", {20, 20, 180, 26})
    dlg.addButton("Ok", Dialog.BtnOk, true)
    dlg.addButton("Cancel", Dialog.BtnCancel)

    // The bar is docked, so it only stands below the field once the box has been laid out — and
    // reading order is what decides which of the two the keyboard opens on.
    dlg.applyLayout()

    var checked: bool
    host.app.sigFrame += func|host = ref host, field, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        deref checked = true

        Swag.require(field.hasFocus())

        // The field declines Enter, so the box still answers with the action it named.
        host.keyPress(.Return)
    }

    let modalResult = dlg.doModal()
    Swag.require(modalResult == Dialog.BtnOk)
    Swag.require(checked)
}

// A control the reader would act on is passed over, and the box opens on its named default.
//
// A confirmation carrying a `Do not ask again` checkbox reads first, so the box opened with the
// ring on the checkbox: the reader was pointed at a preference instead of at the question, and
// the first Space toggled it rather than answering. The rule is the flag, not the widget, so a
// toggle beside the checkbox is passed over for the same reason and without naming its type.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 240)

    let dlg    = Dialog.create(ref host.surface, 260, 170, title: "Confirm")
    let again  = CheckButton.create(dlg.view(), "Do not ask again", {20, 20, 180, 26})
    let toggle = ToggleButton.create(dlg.view(), {20, 56, 56, 26})
    dlg.addButton("Yes", Dialog.BtnYes)
    let no = dlg.addButton("No", Dialog.BtnNo, true)
    dlg.applyLayout()

    // Both read before the action bar, so either is what the box would have opened on.
    Swag.require(FocusOrder.collect(dlg.surface!.wnd).first() == cast(*Wnd, again))
    Swag.require(again.wndFlags.has(.ActivatesOnKey) and toggle.wndFlags.has(.ActivatesOnKey))

    var checked: bool
    host.app.sigFrame += func|host = ref host, again, toggle, no, checked = ref checked|(_)
    {
        if deref checked
        {
            return
        }

        deref checked = true

        Swag.require(no.hasFocus())
        Swag.require(not again.hasFocus() and not toggle.hasFocus())

        // Passed over is not left out: the ring still wraps onto the options.
        host.keyPress(.Tab)
        Swag.require(again.hasFocus())

        no.setFocus()
        let modalButtonClicked = host.clickModalButton(Dialog.BtnNo)
        Swag.require(modalButtonClicked)
    }

    let modalResult = dlg.doModal()
    Swag.require(modalResult == Dialog.BtnNo)
    Swag.require(checked)
}
