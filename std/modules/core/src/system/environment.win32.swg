#global if WINDOWS
#global namespace Env

using Win32, Core.Math

// Native line-ending sequence.
public const LineEnding = "\r\n"

// Returns the normalized path of a well-known system directory.
//
// Under a sandbox this answers inside it, so an application reaches its own scratch copy of
// the documents or application-data folder without knowing anything about the isolation.
//
// Returns an empty string when the directory cannot be resolved.
public func getSpecialDirectory(what: SpecialDirectory)->String
{
    if isSandboxed()
    {
        return sandboxSpecialDirectory(what)
    }

    return realSpecialDirectory(what)
}

// Returns the normalized path of a well-known system directory on the machine itself, ignoring any sandbox.
//
// Reserved for code that genuinely has to reach the real system, such as locating a system
// executable to launch. Anything that reads or writes an application's own data must go
// through [[Core.Env.getSpecialDirectory]] instead, so a test cannot touch the real thing.
//
// Returns an empty string when the directory cannot be resolved.
public func realSpecialDirectory(what: SpecialDirectory)->String
{
    var path:   [MAX_PATH] u8
    var folder: s32

    switch #complete what
    {
    case .Temp: let count = catch GetTempPathA(MAX_PATH, path.buffer) { return "" }
        if count >= MAX_PATH
        {
            return ""
        }

        var result: #returntype = cast(string, path[until count])
        Path.normalize(ref result)
        return result

    case .Downloads:      return downloadsDirectory()
    case .Font:           folder = CSIDL_FONTS
    case .Desktop:        folder = CSIDL_DESKTOP
    case .CommonAppData:  folder = CSIDL_COMMON_APPDATA
    case .CommonPictures: folder = CSIDL_COMMON_PICTURES
    case .CommonVideos:   folder = CSIDL_COMMON_VIDEO
    case .CommonMusic:    folder = CSIDL_COMMON_MUSIC
    case .UserAppData:    folder = CSIDL_APPDATA
    case .UserDocuments:  folder = CSIDL_MYDOCUMENTS
    case .UserPictures:   folder = CSIDL_MYPICTURES
    case .UserVideos:     folder = CSIDL_MYVIDEO
    case .UserMusic:      folder = CSIDL_MYMUSIC
    }

    catch Win32.SHGetSpecialFolderPathA(null, path.buffer, folder, FALSE) { return "" }
    var result: #returntype = cast(string, Swag.makeSlice(path.buffer, cast(cstring, path.buffer).count))
    Path.normalize(ref result)
    return result
}

// Resolves Downloads through the shell so a redirected folder keeps its configured path.
private func downloadsDirectory()->String
{
    let initResult = Win32.CoInitializeEx(null, Win32.COINIT_APARTMENTTHREADED)
    if initResult < 0 and initResult != Win32.RPC_E_CHANGED_MODE
    {
        return ""
    }

    defer
    {
        if initResult >= 0
        {
            Win32.CoUninitialize()
        }
    }

    // The shell may allocate the path even when it reports a failure.
    var nativePath: maybe LPWSTR
    var folderId = Win32.FOLDERID_Downloads
    let status   = Win32.SHGetKnownFolderPath(ref folderId, 0, null, ref nativePath)
    defer Win32.CoTaskMemFree(cast(maybe *void, nativePath))
    if status != Win32.S_OK or not nativePath
    {
        return ""
    }

    var result = Utf8.fromUtf16(Swag.makeSlice(nativePath, Utf16.lengthZeroTerminated(nativePath)))
    Path.normalize(ref result)
    return result
}

private func rectangleOf(rect: RECT)->Math.Rectangle
{
    return {rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top}
}

// Returns snapshots of all active display monitors, ordered from left to right.
public func getMonitors()->Array!{Monitor}
{
    var result: #returntype

    #[Swag.CallingConvention(.C)]
    func proc(hMonitor: HMONITOR, _: HDC, _: *RECT, lParam: LPARAM)->BOOL
    {
        var mi: MONITORINFO

        // Logical bounds are what a DPI-unaware process sees. Force the unaware
        // context for that read so the result stays logical even after the process
        // has opted into per-monitor awareness (see enableDpiAwareness).
        scope
        {
            let last = Win32.SetThreadDpiAwarenessContext(Win32.DPI_AWARENESS_CONTEXT_UNAWARE)
            defer discard Win32.SetThreadDpiAwarenessContext(last)
            catch GetMonitorInfoA(hMonitor, ref mi)
            {
                return TRUE
            }
        }

        var m: Monitor
        let ptr = cast(*Array!{Monitor}, cast #bit (u64, lParam))

        m.bounds = rectangleOf(mi.rcMonitor)

        m.workArea = rectangleOf(mi.rcWork)

        let last = Win32.SetThreadDpiAwarenessContext(Win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE)
        defer discard Win32.SetThreadDpiAwarenessContext(last)
        catch GetMonitorInfoA(hMonitor, ref mi)

        m.physicalBounds = rectangleOf(mi.rcMonitor)

        m.physicalWorkArea = rectangleOf(mi.rcWork)
        m.scaleFactor      = m.physicalBounds.width / m.bounds.width

        ptr.add(m)
        return TRUE
    }

    EnumDisplayMonitors(null, null, cast(MONITORENUMPROC, ref proc), cast #bit (LPARAM, cast(u64, ref result)))
    result.sort(func||(a, b) => a.bounds.x <=> b.bounds.x)

    return result
}

// Asks the shell to open `target` with `parameters` and returns whether it accepted the request.
//
// The wide call keeps text outside ASCII intact.
private func shellExecute(target: string, parameters = "")->bool
{
    let nativeTarget     = Utf16.toZeroTerminated(target)
    let nativeParameters = Utf16.toZeroTerminated(parameters)
    discard catch ShellExecuteW(null, null, nativeTarget.buffer, nativeParameters.buffer, null, SW_SHOW) { return false }
    return true
}

// Opens the platform file explorer with `path` selected and returns whether the shell accepted the request.
//
// Paths containing a zero byte are refused because Windows paths are zero-terminated.
#[Swag.Discardable]
public func showInFileExplorer(path: string)->bool
{
    return not hasZeroByte(path) and
           shellExecute("explorer.exe", Format.toString("/select,\"%\"", nativePath(path)))
}

// Asks the platform to let the user pick which application opens `path`.
//
// The chooser is the shell's own, so it offers the same applications, the same default-handler
// checkbox and the same store lookup the file explorer offers. It runs in its own process: the
// call returns as soon as the request is handed over, long before the user has chosen anything,
// and reports only whether the chooser could be started. Paths containing a zero byte are
// refused because Windows paths are zero-terminated.
#[Swag.Discardable]
public func openFileWith(path: string)->bool
{
    // The chooser is a shell entry point rather than an executable, and everything after the
    // entry-point name is one single argument: the path needs no quoting, and quoting it would
    // become part of the name the chooser looks for.
    return not hasZeroByte(path) and
           shellExecute("rundll32.exe", Format.toString("shell32.dll,OpenAs_RunDLL %", nativePath(path)))
}

// Opens `path` with its system-default application.
//
// The request is handed to the Windows shell and returns before the application finishes. The
// result reports whether the shell accepted the request; it does not report what the application
// subsequently did with the file. Paths containing a zero byte return `false` because Windows
// paths are zero-terminated.
#[Swag.Discardable]
public func openFile(path: string)->bool
{
    return not hasZeroByte(path) and shellExecute(nativePath(path))
}

// Opens `url` with the system's default handler and returns whether the system accepted it.
//
// Only an address [[Env.isWebUrl]] accepts is handed over; anything else is refused without being
// opened and returns `false`. Links taken from a displayed document can therefore be passed as
// they are, without turning a `file:` URL or a relative path into a program launch.
#[Swag.Discardable]
public func openUrl(url: string)->bool
{
    return isWebUrl(url) and shellExecute(url)
}

// Returns one virtual-desktop metric in physical pixels.
public func getSystemMetric(what: SystemMetric)->s32
{
    switch #complete what
    {
    case .DesktopX:      return GetSystemMetrics(SM_XVIRTUALSCREEN)
    case .DesktopY:      return GetSystemMetrics(SM_YVIRTUALSCREEN)
    case .DesktopWidth:  return GetSystemMetrics(SM_CXVIRTUALSCREEN)
    case .DesktopHeight: return GetSystemMetrics(SM_CYVIRTUALSCREEN)
    }
}

// Returns the user's preferred locale name, such as `"fr-FR"`, or an empty string when the system cannot provide one.
//
// The part before `-` is the language tag an application can hand to its localization layer.
public func userLocaleName()->String
{
    var name16: [LOCALE_NAME_MAX_LENGTH] u16
    let len = catch GetUserDefaultLocaleName(ref name16[0], LOCALE_NAME_MAX_LENGTH) { return "" }
    if len <= 1
    {
        return ""
    }

    // The returned length includes the terminating zero.
    return Utf8.fromUtf16(Swag.makeSlice(ref name16[0], cast(u64, (len - 1))))
}

var g_SysInfo: SYSTEM_INFO
#init
{
    GetSystemInfo(ref g_SysInfo)
}

// Registers `appName` with the shell for the current user, under the display name `appFriendly`.
//
// Registry writes that fail are ignored. Refused under a sandbox: this writes to the user's
// registry, which a test or a smoke run has no business touching.
public func registerApplication(appName, appFriendly: string)
{
    if denySystemMutation(.ApplicationRegistration)
    {
        return
    }

    let classKey        = Format.toString("Software\\Classes\\Applications\\%", appName)
    let capabilitiesKey = Format.toString("%\\Capabilities", classKey)
    writeUserString(classKey, "", appFriendly)
    writeUserString(classKey, "FriendlyAppName", appFriendly)
    writeUserString("Software\\RegisteredApplications", appFriendly, capabilitiesKey)
    writeUserString(capabilitiesKey, "ApplicationName", appFriendly)
}

// Offers `appName` in the shell's *Open with* list for `extension`, for the current user, and returns whether every registry write succeeded.
//
// The registered command runs `appPath` with the opened file, and the default application of
// the extension is left alone; [[Core.Env.claimFileExtension]] takes the extension over
// instead. Refused under a sandbox, which reports it as not associated: claiming a file
// extension changes what the shell does on the whole machine.
#[Swag.Discardable]
public func associateFileExtension(extension, appName, appPath: string)->bool
{
    if denySystemMutation(.FileAssociation)
    {
        return false
    }

    let classKey = Format.toString("Software\\Classes\\Applications\\%", appName)
    let command  = Format.toString("\"%\" \"%%1\"", nativePath(appPath))
    return writeUserString(Format.toString("Software\\Classes\\%\\OpenWithProgids", extension), "", appName) and
           writeUserString(Format.toString("%\\SupportedTypes", classKey), extension, "") and
           writeUserString(Format.toString("%\\shell\\open\\command", classKey), "", command)
}

// Makes `appPath` the program the shell runs for `extension`, for the current user.
//
// This is the strong form of [[Core.Env.associateFileExtension]]: that one offers the application in
// the *Open with* list and leaves the default alone, which is what an application wants for a
// format it merely reads. This one takes the extension over, so opening one of those files —
// from a double-click, from `cmd`, from anywhere the shell resolves a document — runs `appPath`.
// Reserve it for an extension the application defines.
//
// `progId` is the class name the extension points at, conventionally `Vendor.Kind`. It is what
// distinguishes this claim from another program's, so keep it stable: registering the same
// `progId` again updates the claim instead of adding a second one. `description` is the file
// type as the shell shows it in a folder listing.
//
// The command it registers passes the opened file and then everything else the caller typed, so
// an extension claimed this way carries its own arguments.
//
// Refused under a sandbox, which reports it as not claimed: this changes what the shell does on
// the whole machine.
#[Swag.Discardable]
public func claimFileExtension(extension, progId, description, appPath: string)->bool
{
    if denySystemMutation(.FileAssociation)
    {
        return false
    }

    let native   = nativePath(appPath)
    let classKey = Format.toString("Software\\Classes\\%", progId)
    let claimed  = writeUserString(classKey, "", description) and
                   writeUserString(Format.toString("%\\DefaultIcon", classKey), "", Format.toString("%,0", native)) and
                   writeUserString(Format.toString("%\\shell\\open\\command", classKey), "", Format.toString("\"%\" \"%%1\" %%*", native)) and
                   writeUserString(Format.toString("Software\\Classes\\%", extension), "", progId)
    if claimed
    {
        SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, null, null)
    }

    return claimed
}

// Writes one string under `HKEY_CURRENT_USER\<keyPath>`, creating the key when it is missing.
//
// An empty `valueName` writes the key's default value, which is where the shell reads a class
// name, an icon and a command line. The value is written as UTF-16, so a path that leaves the
// ASCII range survives the round trip.
#[Swag.Discardable]
private func writeUserString(keyPath, valueName, value: string)->bool
{
    let nativeKey = Utf16.toZeroTerminated(keyPath)

    var hKey: HKEY
    if RegCreateKeyExW(HKEY_CURRENT_USER,
                       nativeKey.buffer,
                       0,
                       null,
                       0,
                       KEY_SET_VALUE,
                       null,
                       ref hKey,
                       null) != ERROR_SUCCESS
    {
        return false
    }

    defer RegCloseKey(hKey)

    let nativeValue = Utf16.toZeroTerminated(value)
    let bytes       = cast(u32, (nativeValue.count * #sizeof(u16)))

    if valueName.count == 0
    {
        return RegSetValueExW(hKey, null, 0, REG_SZ, cast(maybe *const u8, nativeValue.buffer), bytes) == ERROR_SUCCESS
    }

    let nativeName = Utf16.toZeroTerminated(valueName)
    return RegSetValueExW(hKey, nativeName.buffer, 0, REG_SZ, cast(maybe *const u8, nativeValue.buffer), bytes) == ERROR_SUCCESS
}

#premain
{
    if not (Swag.runtimeFlags() & .FromCompiler)
    {
        let str = getNativeArgs()
        if str.count
        {
            Swag.processInfo().args = str
        }
    }
}

var g_StoreArgs: String

func getNativeArgs()->string
{
    // The effective command line handed down the hook chain wins: it is what the
    // launcher asked this program to see. The operating-system one only describes
    // a plain native start, and appending one to the other glues two command
    // lines into one unparseable text.
    let handed = Swag.processInfo().args
    if handed != null and handed.count
    {
        return handed
    }

    let ptr = GetCommandLineW()
    g_StoreArgs = Utf8.fromUtf16(Swag.makeSlice(ptr, Utf16.lengthZeroTerminated(ptr)))
    return g_StoreArgs
}

// Returns the current logical-to-physical desktop scale factor.
public func getDpiScale()->f32
{
    // GetDpiForSystem answers 96 in a DPI-unaware context, so query it under an
    // explicitly aware thread context; the result is then correct whether or not
    // the process itself opted into awareness.
    let prev = SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_SYSTEM_AWARE)
    defer discard SetThreadDpiAwarenessContext(prev)
    return cast(f32, GetDpiForSystem()) / cast(f32, USER_DEFAULT_SCREEN_DPI)
}

var g_DpiAware: bool

// Declares this process per-monitor DPI aware, so windows receive physical pixels.
//
// Every window-creation path calls this before its first native window exists; an
// application only needs it directly when it creates native windows on its own.
// Once enabled, monitor and cursor coordinates are physical desktop pixels and the
// system no longer stretches window content on scaled displays. Repeated calls do nothing,
// and a failure (for example when the awareness was already set by other means) is ignored.
public func enableDpiAwareness()
{
    if g_DpiAware
    {
        return
    }

    g_DpiAware = true
    discard SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
}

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

    internal mtd clientSizeNative()->{width, height: s32} fail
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
