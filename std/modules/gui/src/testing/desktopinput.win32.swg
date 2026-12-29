#global #[Swag.StrictSafety]
#global public
#global namespace Testing
#global if #os == Swag.TargetOs.Windows

using Core, Win32

// Win32 INPUT is a 40-byte tagged union on 64-bit Windows. Key packets use x for
// the virtual key and y for flags; pointer packets use flags for the button edge.
private struct DesktopInputPacket
{
    kind:      u32
    padding:   u32
    x, y:      s32
    data:      u32
    flags:     u32
    time:      u32
    padding2:  u32
    extraInfo: u64
}

#[Foreign("user32", callconv: Swag.CallConv.C)]
private func SendInput(count: u32, packets: *const DesktopInputPacket, size: s32)->u32

#[Foreign("user32", callconv: Swag.CallConv.C)]
private func AttachThreadInput(attachThread, otherThread: u32, attach: BOOL)->BOOL

// Returns whether Windows took the packet.
#[Swag.Trusted("'DesktopInputPacket' has the layout and the size of INPUT, and the system reads the one that the count says")]
private func sendPacket(packet: DesktopInputPacket)->bool
{
    var sent = packet
    return SendInput(1, ref sent, #sizeof(DesktopInputPacket)) == 1
}

#[Swag.Trusted("The system only gives the number of a window")]
private func foregroundWindow()->HWND => GetForegroundWindow()

#[Swag.Trusted("The system only reads the number of the window, and refuses one that is wrong")]
private func activateWindow(window: HWND)->bool => SetForegroundWindow(window) != FALSE

// Returns whether the window shown at a point of the screen is this one.
#[Swag.Trusted("Both calls only take and give numbers, and the number of no window is refused")]
private func isShownAt(window: HWND, x, y: s32)->bool
{
    let top = GetAncestor(WindowFromPoint(POINT{x, y}), GA_ROOT)
    return top != null and top == window
}

// Returns whether the window shown at a point is the overflow of the notification area.
#[Swag.Trusted("The system writes at most 'className.count' characters, and returns how many it wrote before the zero")]
private func isOverflowAt(x, y: s32)->bool
{
    var className: [128] CHAR
    let window = GetAncestor(WindowFromPoint(POINT{x, y}), GA_ROOT)
    let length = GetClassNameA(window, ref className[0], cast(s32, className.count))
    let name   = Swag.makeString(ref className[0], length)
    return name == "TopLevelWindowForOverflowXamlIsland" or name == "NotifyIconOverflowWindow"
}

// Gives the foreground to a window, through the input queue of the thread that has it.
#[Swag.Trusted("The calls only take and give numbers, the address of 'processId' is used during the call, and the queues are detached on each way out")]
private func takeForeground(window: HWND)
{
    let foreground       = GetForegroundWindow()
    var processId: DWORD
    let foregroundThread = GetWindowThreadProcessId(foreground, ref processId)
    let currentThread    = GetCurrentThreadId()
    if foregroundThread != currentThread
    {
        Swag.require(AttachThreadInput(currentThread, foregroundThread, TRUE),
                     "Windows could not attach the foreground input queue")
        defer discard AttachThreadInput(currentThread, foregroundThread, FALSE)
        Swag.require(SetForegroundWindow(window),
                     "Windows did not activate the test window")
    }
    else
    {
        Swag.require(SetForegroundWindow(window),
                     "Windows did not activate the test window")
    }
}

// Reports whether the Shell currently shows this icon in its notification overflow flyout.
// It lets an interactive test open the chevron only when that flyout is closed.
func isTrayIconInOverflow(surface: *Surface)->bool
{
    var bounds: RECT
    if not surface.trayIconScreenRect(ref bounds)
    {
        return false
    }

    return isOverflowAt((bounds.left + bounds.right) / 2, (bounds.top + bounds.bottom) / 2)
}

// Clicks a notification-area icon through Windows input, restoring the pointer after the gesture.
// An icon in the closed overflow area first yields the chevron's bounds: click once to open the
// overflow, let it settle, then call again. Run only on an interactive desktop.
func clickTrayIcon(app: *Application, surface: *Surface, button: Input.MouseButton, count = 1_u32) where waits
{
    Swag.require(count > 0 and (button == .Left or button == .Right))
    var bounds: RECT
    Swag.require(surface.trayIconScreenRect(ref bounds), "the notification icon is not visible")
    let saved = Input.mousePosition()
    defer Input.setMousePosition(cast(s32, saved.x), cast(s32, saved.y))

    Input.setMousePosition((bounds.left + bounds.right) / 2, (bounds.top + bounds.bottom) / 2)
    app.runFrame()

    let down = button == .Right ? 0x0008_u32 : 0x0002_u32
    let up   = button == .Right ? 0x0010_u32 : 0x0004_u32
    for _ in count
    {
        Swag.require(sendPacket(DesktopInputPacket{kind: 0, flags: down}),
                     "Windows could not press the notification icon")
        var held = true
        defer if held
        {
            discard sendPacket(DesktopInputPacket{kind: 0, flags: up})
        }

        app.runFrame()
        Swag.require(sendPacket(DesktopInputPacket{kind: 0, flags: up}),
                     "Windows could not release the notification icon")
        held = false
        app.runFrame()
    }
}

internal struct NativeDesktopInput
{
    priorForeground: HWND
    mousePressed:    bool
    pressedKey:      u32
    heldControl, heldShift, heldAlt: bool
}

impl DesktopInput
{
    internal mtd openNative()
    {
        .priorForeground = foregroundWindow()
        Swag.require(.priorForeground != null, "the desktop has no foreground window")
    }

    internal mtd closeNative()
    {
        if .pressedKey != 0
        {
            .releaseRawKey(.pressedKey)
        }

        if .heldAlt
        {
            .releaseRawKey(0x12)
        }

        if .heldShift
        {
            .releaseRawKey(0x10)
        }

        if .heldControl
        {
            .releaseRawKey(0x11)
        }

        if .mousePressed
        {
            discard sendPacket(DesktopInputPacket{kind: 0, flags: 0x0004})
        }

        discard activateWindow(.priorForeground)
    }

    internal mtd focusNative()
    {
        takeForeground(.surface.win32Handle())
    }

    internal mtd hasNativeFocus()->bool => foregroundWindow() == .surface.win32Handle()

    internal mtd requireNativeFocus()
    {
        Swag.require(.hasNativeFocus(), "the test window lost desktop keyboard focus")
    }

    internal mtd hasNativePointerAt(screen: Math.Point)->bool
    {
        return isShownAt(.surface.win32Handle(), cast(s32, screen.x), cast(s32, screen.y))
    }

    internal mtd sendNativeMotion(screen: Math.Point)
    {
        Input.setMousePosition(cast(s32, screen.x), cast(s32, screen.y))
    }

    internal mtd sendNativeButton(pressed: bool)
    {
        Swag.require(sendPacket(DesktopInputPacket{kind: 0, flags: pressed ? 0x0002 : 0x0004}),
                     "Windows could not send the mouse button")
        .mousePressed = pressed
    }

    internal mtd sendNativeKey(key: Input.Key, pressed: bool)
    {
        let code = Input.Keyboard.keyToVirtualKey(key)
        Swag.require(code != 0, "the key has no Windows virtual key")
        .sendRawKey(code, pressed)
        .pressedKey = pressed ? code : 0
    }

    internal mtd sendNativeModifier(modifier: Input.KeyModifiers, pressed: bool)
    {
        var code: u32
        switch modifier
        {
        case .Control: code = 0x11
        case .Shift:   code = 0x10
        case .Alt:     code = 0x12
        default:       Swag.require(false, "desktop input does not support this modifier")
        }

        .sendRawKey(code, pressed)
        switch modifier
        {
        case .Control: .heldControl = pressed
        case .Shift:   .heldShift = pressed
        case .Alt:     .heldAlt = pressed
        }
    }

    private mtd sendRawKey(code: u32, pressed: bool)
    {
        Swag.require(sendPacket(DesktopInputPacket{kind: 1, x: cast(s32, code), y: pressed ? 0 : 0x0002}),
                     "Windows could not send the keyboard key")
    }

    private mtd releaseRawKey(code: u32)
    {
        discard sendPacket(DesktopInputPacket{kind: 1, x: cast(s32, code), y: 0x0002})
    }
}
