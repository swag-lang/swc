#global if WINDOWS
#global namespace Env

using Win32

#[Swag.CallingConvention(.C)]
private func envWindowProc(hWnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM)->LRESULT
{
    #[Swag.Inline]
    func getWindowFromHandle(hWnd: HWND)->maybe *Window => cast(maybe *Window, cast #bit (u64, GetWindowLongPtrA(hWnd, GWLP_USERDATA)))

    func dispatchPointer(window: *Window, hWnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM)
    {
        let callback = window.callbacks.onPointer
        if not callback
        {
            return
        }

        with var event: WindowPointerEvent
        {
            .x = GET_X_LPARAM(lParam)
            .y = GET_Y_LPARAM(lParam)
        }

        switch msg
        {
        case WM_MOUSEMOVE:
            event.kind = .Move

        case WM_LBUTTONDOWN, WM_LBUTTONUP:
            event.kind   = msg == WM_LBUTTONDOWN ? .ButtonDown : .ButtonUp
            event.button = .Left

        case WM_MBUTTONDOWN, WM_MBUTTONUP:
            event.kind   = msg == WM_MBUTTONDOWN ? .ButtonDown : .ButtonUp
            event.button = .Middle

        case WM_RBUTTONDOWN, WM_RBUTTONUP:
            event.kind   = msg == WM_RBUTTONDOWN ? .ButtonDown : .ButtonUp
            event.button = .Right

        case WM_XBUTTONDOWN, WM_XBUTTONUP:
            let button = HIWORD(wParam)
            if button != 1 and button != 2
            {
                return
            }

            event.kind   = msg == WM_XBUTTONDOWN ? .ButtonDown : .ButtonUp
            event.button = button == 1 ? .XButton1 : .XButton2

        case WM_MOUSEWHEEL, WM_MOUSEHWHEEL:

            // Wheel messages carry screen coordinates, unlike the other mouse messages.
            var position: POINT = {event.x, event.y}
            if not ScreenToClient(hWnd, ref position)
            {
                return
            }

            event.x    = position.x
            event.y    = position.y
            event.kind = .Wheel
            let delta = cast(f32, GET_WHEEL_DELTA_WPARAM(wParam)) / WHEEL_DELTA
            if msg == WM_MOUSEHWHEEL
            {
                event.wheelX = delta
            }
            else
            {
                event.wheelY = delta
            }

        default:
            return
        }

        callback(window, event)
    }

    if msg == WM_CREATE
    {
        let createStruct = cast(*CREATESTRUCTA, cast #bit (u64, lParam))
        let createParam  = unwrap createStruct.lpCreateParams
        SetWindowLongPtrA(hWnd, GWLP_USERDATA, cast #bit (LONG_PTR, cast(u64, createParam)))

        let window = cast(*Window, createParam)
        window.setNativeHandle(hWnd)
    }

    let window = getWindowFromHandle(hWnd)
    if window
    {
        switch msg
        {
        case WM_CLOSE:
            let stopLoop       = window.stopLoopOnClose
            let onCloseRequest = window.callbacks.onCloseRequest
            if onCloseRequest
            {
                onCloseRequest(window)
            }

            // The callback may move or destroy its owner. Only the captured policy remains.
            if stopLoop
            {
                PostQuitMessage(0)
            }

            return 0

        case WM_PAINT:
            var ps: PAINTSTRUCT
            BeginPaint(hWnd, ref ps)
            let onPaint = window.callbacks.onPaint
            if onPaint
            {
                onPaint(window)
            }

            EndPaint(hWnd, ref ps)
            return 0

        case WM_MOUSEMOVE, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MBUTTONDOWN,
             WM_MBUTTONUP, WM_RBUTTONDOWN, WM_RBUTTONUP, WM_XBUTTONDOWN,
             WM_XBUTTONUP, WM_MOUSEWHEEL, WM_MOUSEHWHEEL:
            if window.callbacks.onPointer
            {
                dispatchPointer(window, hWnd, msg, wParam, lParam)
                return msg == WM_XBUTTONDOWN or msg == WM_XBUTTONUP ? 1 : 0
            }

        case WM_SETFOCUS, WM_KILLFOCUS:
            let onFocus = window.callbacks.onFocus
            if onFocus
            {
                onFocus(window, msg == WM_SETFOCUS)
            }

            return 0

        case WM_SIZE:
            let onResize = window.callbacks.onResize
            if onResize
            {
                onResize(window, LOWORD(lParam), HIWORD(lParam))
            }

            return 0

        case WM_DPICHANGED:

            // Adopt the physical rectangle the system suggests for the new monitor
            // scale; the ensuing WM_SIZE reports the new physical client size.
            let suggested = cast(*const RECT, cast #bit (u64, lParam))
            discard catch SetWindowPos(hWnd,
                                       null,
                                       suggested.left,
                                       suggested.top,
                                       suggested.right - suggested.left,
                                       suggested.bottom - suggested.top,
                                       SWP_NOZORDER | SWP_NOACTIVATE)
            return 0

        case WM_DESTROY:
            if window.stopLoopOnClose
            {
                PostQuitMessage(0)
            }

            return 0

        case WM_NCDESTROY:
            window.setNativeHandle(null)
            SetWindowLongPtrA(hWnd, GWLP_USERDATA, 0)
        }
    }

    return DefWindowProcA(hWnd, msg, wParam, lParam)
}

impl Window
{
    mtd setNativeHandle(nativeHandle: HWND)
        where .nativeHandle keeps nativeHandle
    {
        .nativeHandle = cast(maybe *const void, nativeHandle)
    }

    private mtd const win32Handle()->HWND => cast(HWND, .nativeHandle)

    internal mtd renderHandleNative()->maybe *const void => .nativeHandle

    mtd rebindNative() { SetWindowLongPtrA(.win32Handle(), GWLP_USERDATA, cast #bit (LONG_PTR, cast(u64, me))) }
}

internal func createWindowNative(result: *Window, options: WindowOptions) fail
{
    if hasZeroByte(options.identifier) or hasZeroByte(options.title)
    {
        fail Errors.BadParameterError{"window identifier and title cannot contain a zero byte"}
    }

    // The first native window of the process decides its DPI awareness.
    enableDpiAwareness()

    var wc: WNDCLASSA
    wc.style       = CS_OWNDC
    wc.lpfnWndProc = cast(maybe *const void, ref envWindowProc)
    wc.hInstance   = GetModuleHandleA(null)

    // Both names are read up to their terminator, which a 'string' view does not guarantee.
    let className = String.from(options.identifier)
    let title     = String.from(options.title)
    wc.lpszClassName = className.buffer
    try RegisterClassA(wc)

    var style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_CLIPSIBLINGS | WS_CLIPCHILDREN
    if options.flags.has(.Resizable)
    {
        style |= WS_THICKFRAME
    }

    if options.flags.has(.Minimizable)
    {
        style |= WS_MINIMIZEBOX
    }

    if options.flags.has(.Maximizable)
    {
        style |= WS_MAXIMIZEBOX
    }

    let hWnd = CreateWindowExA(0,
                               className.buffer,
                               title.buffer,
                               style,
                               CW_USEDEFAULT,
                               CW_USEDEFAULT,
                               options.width,
                               options.height,
                               null,
                               null,
                               wc.hInstance,
                               result)
    if not hWnd
    {
        try failWinError(GetLastError())
    }

    result.setNativeHandle(hWnd)
}

// Processes all pending window messages and returns false when the application should exit.
//
// A close request or destruction posts a quit message only for a window created with
// [[Core.Env.WindowOptions.stopLoopOnClose]] true. An external quit message still stops the
// pump. Native close requests leave the window owned unless its close-request callback closes it.
public func processWindowMessages()->bool
{
    var msg: MSG
    while PeekMessageA(ref msg, null, 0, 0, PM_REMOVE) != 0
    {
        if msg.message == WM_QUIT
        {
            return false
        }

        TranslateMessage(ref msg)
        DispatchMessageA(ref msg)
    }

    return true
}

public impl Window
{
    // Acquires the Windows device context used by an explicit Windows rendering adapter.
    //
    // Every successful call must be paired with [[Core.Env.Window.releaseWin32DeviceContext]]
    // on the same window.
    mtd acquireWin32DeviceContext()->HDC => GetDC(.win32Handle())

    // Releases a device context returned by [[Core.Env.Window.acquireWin32DeviceContext]].
    mtd releaseWin32DeviceContext(deviceContext: HDC)
    {
        ReleaseDC(.win32Handle(), deviceContext)
    }

    internal mtd closeNative() fail
    {
        try DestroyWindow(.win32Handle())
    }

    internal mtd requestPaintNative()
    {
        expect PostMessageA(.win32Handle(), WM_PAINT, 0, 0)
    }

    // Returns the physical device pixels per logical unit on the window's monitor.
    mtd const dpiScale()->f32
    {
        if not .nativeHandle
        {
            return 1
        }

        return cast(f32, GetDpiForWindow(.win32Handle())) / cast(f32, USER_DEFAULT_SCREEN_DPI)
    }

    internal mtd setClientSizeNative(width, height: s32) fail
    {
        var windowRect: RECT
        var clientRect: RECT
        if not GetWindowRect(.win32Handle(), ref windowRect)
        {
            try failWinError(GetLastError())
        }

        if not GetClientRect(.win32Handle(), ref clientRect)
        {
            try failWinError(GetLastError())
        }

        let frameWidth  = (windowRect.right - windowRect.left) - (clientRect.right - clientRect.left)
        let frameHeight = (windowRect.bottom - windowRect.top) - (clientRect.bottom - clientRect.top)
        try MoveWindow(.win32Handle(),
                       windowRect.left,
                       windowRect.top,
                       width + frameWidth,
                       height + frameHeight,
                       FALSE)
    }

    internal mtd clientSizeNative()->struct {width, height: s32} fail
    {
        var clientRect: RECT
        if not GetClientRect(.win32Handle(), ref clientRect)
        {
            try failWinError(GetLastError())
        }

        return {width: clientRect.right - clientRect.left, height: clientRect.bottom - clientRect.top}
    }

    private mtd checkedMutationHandle()->HWND fail
    {
        if not .isOpen()
        {
            fail Errors.BadParameterError{"window is closed"}
        }

        let handle = .win32Handle()
        let thread = GetWindowThreadProcessId(handle, null)
        if thread == 0
        {
            try failWinError(GetLastError())
        }

        if thread != GetCurrentThreadId()
        {
            fail Errors.BadParameterError{"window operations require their creating thread"}
        }

        .rebindNative()
        return handle
    }

    internal mtd setPositionNative(x, y: s32) fail
    {
        let handle = try .checkedMutationHandle()
        try SetWindowPos(handle, null, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE)
    }

    internal mtd hideNative() fail
    {
        let handle = try .checkedMutationHandle()
        ShowWindow(handle, SW_HIDE)
    }

    internal mtd requestFocusNative() fail
    {
        let handle = try .checkedMutationHandle()
        if not IsWindowVisible(handle)
        {
            fail Errors.BadParameterError{"window is hidden"}
        }

        SetLastError(0)
        let previous = SetFocus(handle)
        if not previous
        {
            let error = GetLastError()
            if error != 0
            {
                try failWinError(error)
            }
        }
    }

    internal mtd showNative() fail
    {
        ShowWindow(.win32Handle(), SW_SHOW)
        try UpdateWindow(.win32Handle())
    }

    internal mtd showOffScreenNative() fail
    {
        // Far enough from every monitor that no desktop arrangement can bring the window into view.
        const OffScreenOrigin = -32000

        let hWnd = .win32Handle()
        try SetWindowPos(hWnd,
                         HWND_BOTTOM,
                         OffScreenOrigin,
                         OffScreenOrigin,
                         0,
                         0,
                         SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE)
        ShowWindow(hWnd, SW_SHOWNOACTIVATE)
        try UpdateWindow(hWnd)
    }
}
