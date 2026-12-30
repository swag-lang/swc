#global private

using Swag, Core

const PushButtonHeadless_Command  = "PushButtonHeadless.Command"
const PushButtonHeadless_Shortcut = "PushButtonHeadless.Shortcut"

var PushButtonHeadlessPressedCount:      u32
var PushButtonHeadlessRightPressedCount: u32

// A content-sized push button reflows when a strong form widens its bold caption.
#test
{
    var host: Testing.HeadlessHost
    host.setup(600, 80)

    let row = StackLayoutCtrl.create(ref host.root, .Left, {0, 0, 600, 40})
    let btn = PushButton.create(row, "A caption that is wide enough for bold emphasis to change its measure")
    host.pump()
    let originalWidth = btn.itf.measureContent({}).x

    btn.setForm(.Strong)
    host.pump()
    let measuredWidth = btn.itf.measureContent({}).x
    let layoutWidth   = btn.measure({}).preferred.x
    Swag.require(originalWidth != measuredWidth,
                 Format.toString("PushButton form widths: original %, measured %", originalWidth, measuredWidth).toString())
    Swag.require(btn.position.width == layoutWidth,
                 Format.toString("PushButton width after form: measured %, committed %", layoutWidth, btn.position.width).toString())
}

func pushButtonHeadlessPressed(_: *Button)
{
    PushButtonHeadlessPressedCount += 1
}

func pushButtonHeadlessRightPressed(_: *Button)
{
    PushButtonHeadlessRightPressedCount += 1
}

func pushButtonHeadlessHideOnPressed(btn: *Button)
{
    btn.hide()
    PushButtonHeadlessPressedCount += 1
}

func pushButtonHeadlessResetCounters()
{
    PushButtonHeadlessPressedCount      = 0
    PushButtonHeadlessRightPressedCount = 0
}

// A button that changes what it does changes what it says, so the label is writable after
// creation and reads back as plain text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30})
    Swag.require(button.text() == "Run")

    button.setText("Stop")
    Swag.require(button.text() == "Stop")

    button.setText(null)
    Swag.require(button.text() == "")
}

// Removing a button icon invalidates the layout that measures its caption width.
#test
{
    var host: Testing.HeadlessHost
    host.setup(320, 100)

    let row    = StackLayoutCtrl.create(ref host.root, .Left, {0, 0, 320, 40})
    let button = PushButton.create(row, "OK")
    button.setIcon(host.theme.icon(.Folder, 64))
    host.pump()
    let withIcon = button.position.width
    Swag.require(withIcon > host.theme.metrics.btnPush_Width)

    button.clearIcon()
    let withoutIcon = button.measure({}).preferred.x
    Swag.require(withoutIcon < withIcon)
    host.pump()
    Swag.require(button.position.width == withoutIcon)
}

// Space and Enter activate the focused button with the same signal and command as a click.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command, .Default)
    button.sigPressed += ref pushButtonHeadlessPressed
    host.keyPress(.Tab)

    host.keyPress(Input.Key.Space)
    host.keyPress(Input.Key.Return)
    Swag.require(PushButtonHeadlessPressedCount == 2)
    Swag.require(host.commandCount == 2 and host.lastCommand == PushButtonHeadless_Command)
    Swag.require(button.form == .Default)
}

// Modified keys stay available to shortcuts and never press a focused action.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Capture", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed += ref pushButtonHeadlessPressed
    host.keyPress(.Tab)

    for modifiers in [Input.KeyModifiers.Control, Input.KeyModifiers.Shift, Input.KeyModifiers.Alt]
    {
        host.keyPress(Input.Key.Space, modifiers)
        host.keyPress(Input.Key.Return, modifiers)
    }

    Swag.require(PushButtonHeadlessPressedCount == 0)
    Swag.require(host.commandCount == 0)

    host.surface.cancelButton = button
    host.root.registerKeyShortcut(.Control, .Escape, PushButtonHeadless_Shortcut)
    host.keyPress(Input.Key.Escape, .Control)
    Swag.require(PushButtonHeadlessPressedCount == 0)
    Swag.require(host.commandCount == 1 and host.lastCommand == PushButtonHeadless_Shortcut)

    host.keyPress(Input.Key.Space)
    Swag.require(PushButtonHeadlessPressedCount == 1 and host.commandCount == 2)
}

// Sending Space to a button outside the focus path cannot activate it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let focused = PushButton.create(ref host.root, "Focused", {20, 20, 90, 30}, PushButtonHeadless_Command)
    let idle    = PushButton.create(ref host.root, "Idle", {120, 20, 90, 30}, PushButtonHeadless_Command)
    idle.sigPressed += ref pushButtonHeadlessPressed
    host.keyPress(.Tab)

    Swag.require(focused.hasVisibleFocus() and not idle.hasVisibleFocus())
    discard idle.sendKeyPress(.Space)
    host.pump()
    Swag.require(PushButtonHeadlessPressedCount == 0 and host.commandCount == 0)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed += ref pushButtonHeadlessPressed

    host.moveMouse({40, 30})
    Swag.require(button.isHot)
    Swag.require(button.isIn)

    host.moveMouse({150, 80})
    Swag.require(not button.isHot)
    Swag.require(not button.isIn)
    Swag.require(host.commandCount == 0)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed += ref pushButtonHeadlessPressed

    host.mouseDown({40, 30})
    Swag.require(button.isPressed)
    Swag.require(button.isPressing)
    Swag.require(button.isIn)
    Swag.require(host.app.mouseCaptureWnd == button)
    Swag.require(host.commandCount == 0)
    Swag.require(PushButtonHeadlessPressedCount == 0)

    host.mouseUp({40, 30})
    Swag.require(host.commandCount == 1)
    Swag.require(host.lastCommand == PushButtonHeadless_Command)
    Swag.require(PushButtonHeadlessPressedCount == 1)
    Swag.require(not button.isPressed)
    Swag.require(not button.isPressing)
    Swag.require(button.isIn)
    Swag.require(host.app.mouseCaptureWnd == null)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed         += ref pushButtonHeadlessHideOnPressed
    button.aniBk.themeCrc     = 42_u32
    button.aniBorder.themeCrc = 43_u32
    button.aniText.themeCrc   = 44_u32

    host.click({40, 30})

    Swag.require(PushButtonHeadlessPressedCount == 1)
    Swag.require(button.wndFlags.has(.Hidden))
    Swag.require(not button.isHot)
    Swag.require(not button.isIn)
    Swag.require(not button.isPressed)
    Swag.require(not button.isPressing)
    Swag.require(button.aniBk.themeCrc == Swag.U32.Max)
    Swag.require(button.aniBorder.themeCrc == Swag.U32.Max)
    Swag.require(button.aniText.themeCrc == Swag.U32.Max)
    Swag.require(host.app.mouseCaptureWnd == null)
    Swag.require(host.app.mouseEnterWnd == null)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let panel  = Wnd.create!{Wnd}(ref host.root, {0, 0, 160, 80})
    let button = PushButton.create(panel, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.aniBk.themeCrc     = 42_u32
    button.aniBorder.themeCrc = 43_u32
    button.aniText.themeCrc   = 44_u32
    button.sigPressed         += func|panel|(_)
    {
        panel.hide()
        PushButtonHeadlessPressedCount += 1
    }

    host.click({40, 30})

    Swag.require(PushButtonHeadlessPressedCount == 1)
    Swag.require(panel.wndFlags.has(.Hidden))
    Swag.require(not button.isHot)
    Swag.require(not button.isIn)
    Swag.require(not button.isPressed)
    Swag.require(not button.isPressing)
    Swag.require(button.aniBk.themeCrc == Swag.U32.Max)
    Swag.require(button.aniBorder.themeCrc == Swag.U32.Max)
    Swag.require(button.aniText.themeCrc == Swag.U32.Max)
    Swag.require(host.app.mouseCaptureWnd == null)
    Swag.require(host.app.mouseEnterWnd == null)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed += ref pushButtonHeadlessPressed

    host.mouseDown({40, 30})
    host.moveMouse({150, 80})
    Swag.require(not button.isPressed)
    Swag.require(button.isPressing)
    Swag.require(not button.isIn)
    Swag.require(host.app.mouseCaptureWnd == button)

    host.mouseUp({150, 80})
    Swag.require(host.commandCount == 0)
    Swag.require(PushButtonHeadlessPressedCount == 0)
    Swag.require(not button.isPressed)
    Swag.require(not button.isPressing)
    Swag.require(not button.isIn)
    Swag.require(host.app.mouseCaptureWnd == null)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed += ref pushButtonHeadlessPressed

    host.mouseDown({40, 30})
    host.moveMouse({150, 80})
    host.moveMouse({40, 30})
    Swag.require(button.isPressed)
    Swag.require(button.isPressing)
    Swag.require(button.isIn)

    host.mouseUp({40, 30})
    Swag.require(host.commandCount == 1)
    Swag.require(host.lastCommand == PushButtonHeadless_Command)
    Swag.require(PushButtonHeadlessPressedCount == 1)
    Swag.require(not button.isPressed)
    Swag.require(not button.isPressing)
    Swag.require(host.app.mouseCaptureWnd == null)
}

// A secondary press routed directly to the button does not depend on a prior pointer-enter event.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30})
    button.sigRightPressed += ref pushButtonHeadlessRightPressed
    host.sendMouseEvent(button, .Pressed, {40, 30}, Input.MouseButton.Right, Input.KeyModifiers.None)

    Swag.require(PushButtonHeadlessRightPressedCount == 1)
    Swag.require(not button.isPressed and not button.isPressing)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed += ref pushButtonHeadlessPressed

    host.mouseDown({150, 80})
    Swag.require(host.app.mouseCaptureWnd == null)

    host.moveMouse({40, 30})
    Swag.require(button.isIn)
    Swag.require(not button.isPressed)
    Swag.require(not button.isPressing)

    host.mouseUp({40, 30})
    Swag.require(host.commandCount == 0)
    Swag.require(PushButtonHeadlessPressedCount == 0)
    Swag.require(not button.isPressed)
    Swag.require(not button.isPressing)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed += ref pushButtonHeadlessPressed

    host.moveMouse({40, 30})
    Swag.require(button.isHot)
    Swag.require(button.isIn)
    Swag.require(host.app.mouseEnterWnd == button)
    button.aniBk.themeCrc     = 42_u32
    button.aniBorder.themeCrc = 43_u32
    button.aniText.themeCrc   = 44_u32
    button.disable()
    host.click({40, 30})

    Swag.require(host.commandCount == 0)
    Swag.require(PushButtonHeadlessPressedCount == 0)
    Swag.require(not button.isHot)
    Swag.require(not button.isIn)
    Swag.require(button.aniBk.themeCrc == Swag.U32.Max)
    Swag.require(button.aniBorder.themeCrc == Swag.U32.Max)
    Swag.require(button.aniText.themeCrc == Swag.U32.Max)

    // A disabled window does not swallow the pointer: the application hands the gesture to
    // the nearest enabled ancestor, so the root is what the pointer is now over.
    Swag.require(host.app.mouseEnterWnd == ref host.root)
    Swag.require(host.app.mouseCaptureWnd == null)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed += ref pushButtonHeadlessPressed

    button.aniBk.themeCrc     = 42_u32
    button.aniBorder.themeCrc = 43_u32
    button.aniText.themeCrc   = 44_u32
    button.hide()
    host.click({40, 30})

    Swag.require(host.commandCount == 0)
    Swag.require(PushButtonHeadlessPressedCount == 0)
    Swag.require(not button.isHot)
    Swag.require(not button.isIn)
    Swag.require(button.aniBk.themeCrc == Swag.U32.Max)
    Swag.require(button.aniBorder.themeCrc == Swag.U32.Max)
    Swag.require(button.aniText.themeCrc == Swag.U32.Max)
    Swag.require(host.app.mouseCaptureWnd == null)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed      += ref pushButtonHeadlessPressed
    button.sigRightPressed += ref pushButtonHeadlessRightPressed

    host.click({40, 30}, Input.MouseButton.Right)

    Swag.require(host.commandCount == 0)
    Swag.require(PushButtonHeadlessPressedCount == 0)
    Swag.require(PushButtonHeadlessRightPressedCount == 1)
    Swag.require(not button.isPressed)
    Swag.require(not button.isPressing)
    Swag.require(host.app.mouseCaptureWnd == null)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30})
    button.sigPressed += ref pushButtonHeadlessPressed

    host.click({40, 30})

    Swag.require(host.commandCount == 0)
    Swag.require(PushButtonHeadlessPressedCount == 1)
    Swag.require(not button.isPressed)
    Swag.require(not button.isPressing)
    Swag.require(host.app.mouseCaptureWnd == null)
}

// A click lands even when the pointer reached the button without an Enter, as when the window
// reappears under a still pointer or a menu closes over the button.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    host.recordCommands()
    pushButtonHeadlessResetCounters()

    let button = PushButton.create(ref host.root, "Run", {20, 20, 90, 30}, PushButtonHeadless_Command)
    button.sigPressed += ref pushButtonHeadlessPressed

    var pt = button.surfaceRect().center()
    button.surface!.surfaceToScreen(ref pt)
    host.sendMouseEvent(button, .Pressed, pt, .Left, .None)
    host.sendMouseEvent(button, .Released, pt, .Left, .None)
    host.pump()
    Swag.require(PushButtonHeadlessPressedCount == 1)
    Swag.require(host.commandCount == 1 and host.lastCommand == PushButtonHeadless_Command)
}

// Two quick clicks activate a button twice: the second press arrives as a double click.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 100)
    let button = PushButton.create(ref host.root, "Next", {10, 10, 100, 30})
    var count: u32
    button.sigPressed += func|total = ref count|(_) { deref total += 1 }

    var at = button.surfaceRect().center()
    host.surface.surfaceToScreen(ref at)
    host.click(at)
    host.doubleClick(at)
    host.mouseUp(at)
    Swag.require(count == 2)
}

// A button that is as wide as its caption keeps it whole when the keyboard turns it bold.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1200, 80)
    let button = PushButton.create(ref host.root, "Remove every downloaded file of this folder and of the folders that it holds, and forget where each of them came from")
    button.fitWidthToLabel()
    let room = button.position.width - 2 * button.themeMetrics().btnPush_Padding
    Swag.require(button.captionWidth(bold: true) <= room and button.captionWidth() < room)
}
