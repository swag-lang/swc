#global if #os == Swag.TargetOs.Windows

using Core, Gui, Win32

// Receives the two notifications that must be handled before the window's ordinary event queue.
#[Swag.CallingConvention(.C)]
private func autoUnmountProc(hwnd: HWND, message: u32, wParam: u64, lParam: s64)->s64
{
    switch message
    {
    case WM_CREATE:
        let creation = cast(*const CREATESTRUCTW, cast #bit (u64, lParam))
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, cast #bit (LONG_PTR, cast(u64, creation.lpCreateParams)))
        return 0

    case WM_WTSSESSION_CHANGE where wParam == WTS_SESSION_LOCK:
        notifyAutoUnmount(hwnd, .SessionLock)

    case WM_POWERBROADCAST where wParam == PBT_APMSUSPEND:
        notifyAutoUnmount(hwnd, .Suspend)
    }

    return DefWindowProcW(hwnd, message, wParam, lParam)
}

private func notifyAutoUnmount(hwnd: HWND, cause: AutoUnmountCause)
{
    if let window = cast(maybe *MainWindow, cast #bit (u64, GetWindowLongPtrW(hwnd, GWLP_USERDATA)))
    {
        window.handleAutoUnmount(cause)
    }
}

// Owns the hidden window that listens to the Windows session.
//
// It has no owner window and is not message-only: Windows broadcasts a suspend to neither of those
// when they are invisible.
#[Swag.NoCopy]
struct AutoUnmountMonitor
{
    hwnd: HWND
}

impl AutoUnmountMonitor
{
    mtd opDrop() { .stop() }

    // Reports a session lock or a suspend to `window` until [[stop]].
    mtd start(window: *MainWindow)
    {
        // A window without a native surface, as in a headless host, has no session to follow.
        if .hwnd or not window.surface!.win32Handle()
        {
            return
        }

        global var registered: bool
        let className = Utf16.toZeroTerminated("SwagVault.AutoUnmount")
        let instance  = GetModuleHandleW(null)
        if not registered
        {
            with var wc: WNDCLASSW
            {
                .hInstance     = instance
                .lpfnWndProc   = cast(*const void, ref autoUnmountProc)
                .lpszClassName = className.buffer
            }

            catch RegisterClassW(wc)
            {
                return
            }

            registered = true
        }

        .hwnd = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                                className.buffer,
                                null,
                                WS_POPUP,
                                0,
                                0,
                                0,
                                0,
                                null,
                                null,
                                instance,
                                window)
        if .hwnd
        {
            discard WTSRegisterSessionNotification(.hwnd, NOTIFY_FOR_THIS_SESSION)
        }
    }

    mtd stop()
    {
        if not .hwnd
        {
            return
        }

        discard WTSUnRegisterSessionNotification(.hwnd)
        catch DestroyWindow(.hwnd)
        .hwnd = null
    }
}

// Milliseconds since the current Windows session last received keyboard or pointer input.
func autoUnmountIdleMilliseconds()->u64
{
    var info: LASTINPUTINFO
    info.cbSize = #sizeof(LASTINPUTINFO)
    if not GetLastInputInfo(ref info)
    {
        return 0
    }

    let now = GetTickCount()
    if now >= info.dwTime
    {
        return now - info.dwTime
    }

    return cast(u64, Swag.U32.Max) - info.dwTime + now + 1
}
