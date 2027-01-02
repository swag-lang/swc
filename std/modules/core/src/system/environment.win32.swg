#global if WINDOWS
#global namespace Env
#global #[Swag.StrictSafety]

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
    var folder: s32
    switch #complete what
    {
    case .Temp:           return temporaryDirectory()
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

    var path:   [MAX_PATH] u8
    var result: #returntype
    #[Swag.Trusted("The system writes at most MAX_PATH bytes, whose last one is a zero")]
    {
        catch Win32.SHGetSpecialFolderPathA(null, path.buffer, folder, FALSE) { return "" }
        result = cast(string, cast(cstring, path.buffer))
    }

    Path.normalize(ref result)
    return result
}

private func temporaryDirectory()->String
{
    var path:  [MAX_PATH] u8
    var count: u32
    #[Swag.Trusted("The system writes at most MAX_PATH bytes")]
    {
        count = catch GetTempPathA(MAX_PATH, path.buffer) { return "" }
    }

    if count >= MAX_PATH
    {
        return ""
    }

    var result: #returntype = cast(string, path[until count])
    Path.normalize(ref result)
    return result
}

// Resolves Downloads through the shell so a redirected folder keeps its configured path.
private func downloadsDirectory()->String
{
    var result: #returntype
    #[Swag.Trusted("A zero ends the path that the shell gives, and it stays whole until this gives it back")]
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

        result = Utf8.fromUtf16(Swag.makeSlice(nativePath, Utf16.lengthZeroTerminated(nativePath)))
    }

    Path.normalize(ref result)
    return result
}

private func rectangleOf(rect: RECT)->Math.Rectangle
{
    return {rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top}
}

// Reads the bounds of a monitor as a thread of the given awareness sees them, and returns whether the system gives them.
private func readMonitor(monitor: HMONITOR, awareness: DPI_AWARENESS_CONTEXT, result: *MONITORINFO)->bool
{
    #[Swag.Trusted("The system checks the handle and writes one record")]
    {
        let last = Win32.SetThreadDpiAwarenessContext(awareness)
        defer discard Win32.SetThreadDpiAwarenessContext(last)
        catch GetMonitorInfoA(monitor, result) { return false }
    }

    return true
}

// Returns snapshots of all active display monitors, ordered from left to right.
public func getMonitors()->Array!{Monitor}
{
    #[Swag.CallingConvention(.C)]
    func proc(hMonitor: HMONITOR, _: HDC, _: *RECT, lParam: LPARAM)->BOOL
    {
        // Logical bounds are what a DPI-unaware process sees. Force the unaware
        // context for that read so the result stays logical even after the process
        // has opted into per-monitor awareness (see enableDpiAwareness).
        var info: MONITORINFO
        if not readMonitor(hMonitor, Win32.DPI_AWARENESS_CONTEXT_UNAWARE, ref info)
        {
            return TRUE
        }

        var m: Monitor
        m.bounds   = rectangleOf(info.rcMonitor)
        m.workArea = rectangleOf(info.rcWork)

        discard readMonitor(hMonitor, Win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE, ref info)
        m.physicalBounds   = rectangleOf(info.rcMonitor)
        m.physicalWorkArea = rectangleOf(info.rcWork)
        m.scaleFactor      = m.physicalBounds.width / m.bounds.width

        #[Swag.Trusted("The parameter is the list of the function that enumerates, which waits for the end of the calls")]
        {
            cast(*Array!{Monitor}, cast #bit (u64, lParam)).add(m)
        }

        return TRUE
    }

    var result: #returntype
    #[Swag.Trusted("The system calls 'proc' on this thread, only before it returns")]
    {
        EnumDisplayMonitors(null, null, cast(MONITORENUMPROC, ref proc), cast #bit (LPARAM, cast(u64, ref result)))
    }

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
    #[Swag.Trusted("'Utf16.toZeroTerminated' ended both texts with a zero")]
    {
        discard catch ShellExecuteW(null, null, nativeTarget.buffer, nativeParameters.buffer, null, SW_SHOW) { return false }
    }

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

// Opens a file or directory like [[Core.Env.openFile]] and returns the request already settled.
//
// The shell answers synchronously, so the result is never pending.
public func launchFile(path: string)->DesktopLaunch
{
    return DesktopLaunch.settled(openFile(path) ? .Succeeded : .Failed)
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
    #[Swag.Trusted("The call takes numbers and gives one")]
    {
        switch #complete what
        {
        case .DesktopX:      return GetSystemMetrics(SM_XVIRTUALSCREEN)
        case .DesktopY:      return GetSystemMetrics(SM_YVIRTUALSCREEN)
        case .DesktopWidth:  return GetSystemMetrics(SM_CXVIRTUALSCREEN)
        case .DesktopHeight: return GetSystemMetrics(SM_CYVIRTUALSCREEN)
        }
    }
}

// Returns the user's preferred locale name, such as `"fr-FR"`, or an empty string when the system cannot provide one.
//
// The part before `-` is the language tag an application can hand to its localization layer.
public func userLocaleName()->String
{
    var name16: [LOCALE_NAME_MAX_LENGTH] u16
    var count:  s32
    #[Swag.Trusted("The system writes no more than the units of the buffer")]
    {
        count = catch GetUserDefaultLocaleName(name16.buffer, LOCALE_NAME_MAX_LENGTH) { return "" }
    }

    if count <= 1
    {
        return ""
    }

    // The returned length includes the terminating zero.
    return Utf8.fromUtf16(name16[until cast(u64, count - 1)])
}

var g_SysInfo: SYSTEM_INFO
#init
{
    #[Swag.Trusted("The system writes one record")]
    {
        GetSystemInfo(ref g_SysInfo)
    }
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
        #[Swag.Trusted("The call takes numbers")]
        {
            SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, null, null)
        }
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
    let nativeKey   = Utf16.toZeroTerminated(keyPath)
    let nativeName  = Utf16.toZeroTerminated(valueName)
    let nativeValue = Utf16.toZeroTerminated(value)

    #[Swag.Trusted("'Utf16.toZeroTerminated' ended the texts with a zero, the system reads no more than the bytes of the value, and the key is open until the end")]
    {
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
        let bytes = cast(u32, nativeValue.count * #sizeof(u16))
        return RegSetValueExW(hKey, valueName.count ? nativeName.buffer : null, 0, REG_SZ, cast(maybe *const u8, nativeValue.buffer), bytes) == ERROR_SUCCESS
    }
}

var g_StoreArgs: Swag.Once!{String}

#premain
{
    // The effective command line handed down the hook chain wins: it is what the
    // launcher asked this program to see. The operating-system one only describes
    // a plain native start, and appending one to the other glues two command
    // lines into one unparseable text.
    let handed = Swag.processInfo().args
    if not (Swag.runtimeFlags() & .FromCompiler) and (handed == null or not handed.count)
    {
        let line = g_StoreArgs.get(func||()->String => systemCommandLine())
        if line.count
        {
            Swag.processInfo().args = line.toString()
        }
    }
}

// Returns the command line that the system gave to this process.
private func systemCommandLine()->String
{
    #[Swag.Trusted("A zero ends the command line, which stays whole until the process ends")]
    {
        let ptr = GetCommandLineW()
        return Utf8.fromUtf16(Swag.makeSlice(ptr, Utf16.lengthZeroTerminated(ptr)))
    }
}

// Returns the current logical-to-physical desktop scale factor.
public func getDpiScale()->f32
{
    // GetDpiForSystem answers 96 in a DPI-unaware context, so query it under an
    // explicitly aware thread context; the result is then correct whether or not
    // the process itself opted into awareness.
    #[Swag.Trusted("The call takes numbers and gives one")]
    {
        let prev = SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_SYSTEM_AWARE)
        defer discard SetThreadDpiAwarenessContext(prev)
        return cast(f32, GetDpiForSystem()) / cast(f32, USER_DEFAULT_SCREEN_DPI)
    }
}

var g_DpiAware: Swag.AtomicValue!{u32}     // Not zero once a call asked for it.

// Declares this process per-monitor DPI aware, so windows receive physical pixels.
//
// Every window-creation path calls this before its first native window exists; an
// application only needs it directly when it creates native windows on its own.
// Once enabled, monitor and cursor coordinates are physical desktop pixels and the
// system no longer stretches window content on scaled displays. Repeated calls do nothing,
// and a failure (for example when the awareness was already set by other means) is ignored.
public func enableDpiAwareness()
{
    if g_DpiAware.exchange(1)
    {
        return
    }

    #[Swag.Trusted("The call takes numbers and gives one")]
    {
        discard SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
    }
}
