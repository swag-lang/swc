#global if #os == Swag.TargetOs.Windows

using Win32, Core, Pixel, Win32.Gdi32

// Windows storage embedded by [[Gui.Application]].
#[Swag.Opaque]
struct ApplicationNative
{
    frameTimer: HANDLE
    frameTimerAttempted: bool

    public
    {
        fileSmallIconsImage:     Image         // Strip of the 16-pixel shell icons fetched so far.
        fileSmallIconsImageList: ImageList     // Renderer upload of the small icon strip.
        mapFileSmallIcons:       HashTable!{String, s32}     // Index of each small icon in the strip, by extension or name.

        fileBigIconsImage:     Image         // Strip of the 32-pixel shell icons fetched so far.
        fileBigIconsImageList: ImageList     // Renderer upload of the large icon strip.
        mapFileBigIcons:       HashTable!{String, s32}     // Index of each large icon in the strip, by extension or name.

        hotKeysDisabled: bool     // Whether registered system-wide shortcuts are withdrawn from the desktop.
    }
}

impl Application
{
    internal mtd releaseNativeApplication() { .releaseNativeFrameTimer() }

    // Puts the calling thread before the ordinary ones, and returns the priority to restore.
    internal func enterFramePriority()->s32
    {
        let previous = catch GetThreadPriority(GetCurrentThread()) orelse THREAD_PRIORITY_NORMAL
        discard catch SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST)
        return previous
    }

    // Restores the priority that [[Gui.Application.enterFramePriority]] returned.
    internal func leaveFramePriority(previous: s32)
    {
        discard catch SetThreadPriority(GetCurrentThread(), previous)
    }

    internal mtd releaseNativeFrameTimer()
    {
        if .frameTimer
        {
            CloseHandle(.frameTimer)
        }

        .frameTimer = null
    }

    // Quiet windows only poll worker completions once per display-sized interval. Input wakes
    // the native wait directly; gestures, animations and timer deadlines keep their cadence.
    internal mtd nativeFrameWaitMicroseconds(elapsed: u64)->u64
    {
        if .frameTrace.busyLoop
        {
            return 0
        }

        for surface in .surfaces where not surface.isHidden and not surface.isMinimized
        {
            if surface.isDirty
            {
                return 0
            }
        }

        let active = .mouseCaptureWnd or .borderResizeSurface or .animator.activeCount() != 0
        let turnUs = active ? 1000_u64 : 16000_u64
        if elapsed >= turnUs
        {
            return 0
        }

        var waitUs = turnUs - elapsed
        if .nextCycleUs
        {
            waitUs = Math.min(waitUs, .nextCycleUs)
        }

        for timer in .timers where not timer.isPendingRemoval
        {
            let periodUs  = timer.periodMilliseconds * 1000
            let elapsedUs = timer.stopwatch.isRunning() ? timer.stopwatch.elapsedMicroseconds() : 0
            if elapsedUs >= periodUs
            {
                return 0
            }

            waitUs = Math.min(waitUs, periodUs - elapsedUs)
        }

        return waitUs
    }

    // Waits for input or the next clock deadline without delaying content that is ready to paint.
    internal mtd waitForNativeFrame(startedAt: u64)
    {
        let waitUs = .nativeFrameWaitMicroseconds(Time.monotonicMicroseconds() - startedAt)
        if not waitUs
        {
            return
        }

        if not .frameTimerAttempted
        {
            .frameTimerAttempted = true
            .frameTimer = CreateWaitableTimerExW(null, null, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, SYNCHRONIZE | TIMER_MODIFY_STATE)
        }

        if .frameTimer
        {
            let dueTime: LARGE_INTEGER = -cast(s64, waitUs) * 10
            if SetWaitableTimer(.frameTimer, ref dueTime, 0, null, null, FALSE)
            {
                var errorOutcome: Swag.Error
                discard catch MsgWaitForMultipleObjectsEx(1, ref .frameTimer, 16, QS_ALLINPUT, MWMO_INPUTAVAILABLE) into errorOutcome
                let error = errorOutcome.value()
                if error == null
                {
                    return
                }
            }

            .releaseNativeFrameTimer()
        }

        // Older hosts or an exhausted timer allocation can use the ordinary message wait.
        discard catch MsgWaitForMultipleObjectsEx(0, null, cast(u32, (waitUs + 999) / 1000), QS_ALLINPUT, MWMO_INPUTAVAILABLE)
    }

    internal mtd refreshSystemMotionPreference()
    {
        var animationsEnabled = TRUE
        catch SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, ref animationsEnabled, 0)
        {
            return
        }

        let wasReduced = .isReducedMotion()
        .systemReducedMotion = not animationsEnabled
        if not wasReduced and .isReducedMotion()
        {
            .animator.finishDecorative()
        }
    }

    // Reads the light or dark setting the user chose for applications, and follows it.
    //
    // Windows keeps it as `AppsUseLightTheme` under the personalization key of the user: zero asks
    // for a dark theme. A missing value is the light default of the system.
    internal mtd refreshSystemAppearance()
    {
        let keyPath   = Utf16.toZeroTerminated("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize")
        let valueName = Utf16.toZeroTerminated("AppsUseLightTheme")

        var key: HKEY
        if RegOpenKeyExW(HKEY_CURRENT_USER, keyPath.buffer, 0, KEY_QUERY_VALUE, ref key) != ERROR_SUCCESS
        {
            .setSystemPrefersLight(true)
            return
        }

        defer discard RegCloseKey(key)

        var value: DWORD = 1
        var size:  DWORD = #sizeof(DWORD)
        var kind:  DWORD
        if RegQueryValueExW(key, valueName.buffer, null, ref kind, cast(*BYTE, ref value), ref size) != ERROR_SUCCESS or kind != REG_DWORD
        {
            value = 1
        }

        .setSystemPrefersLight(value != 0)
    }

    // Samples the desktop pixel currently under the mouse cursor.
    func pickColorAtMouse()->Color
    {
        let awareness = Win32.SetThreadDpiAwarenessContext(Win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE)
        defer discard Win32.SetThreadDpiAwarenessContext(awareness)

        let hdc = GetDC(null)

        var pt: POINT
        GetCursorPos(ref pt)
        let col = GetPixel(hdc, pt.x, pt.y) | 0xFF000000

        ReleaseDC(null, hdc)
        return Color.fromAbgr(col)
    }

    internal mtd captureMouse(wnd: *Wnd)
        where .mouseCaptureWnd keeps wnd
    {
        .mouseCaptureWnd = wnd
        SetCapture(wnd.surface!.native.hWnd)
    }

    internal mtd releaseMouse()
    {
        .mouseCaptureWnd = null
        ReleaseCapture()
    }

    private func hotKeyNativeId(modifiers: Input.KeyModifiers, key: Input.Key)->s32
    {
        var mod: u32
        if modifiers & .Alt
        {
            mod |= MOD_ALT
        }

        if modifiers & .Control
        {
            mod |= MOD_CONTROL
        }

        if modifiers & .Shift
        {
            mod |= MOD_SHIFT
        }

        let winKey = Input.Keyboard.keyToVirtualKey(key)

        var crc32: Hash.Crc32
        crc32.update(Swag.makeSlice(cast([*] const u8, ref mod), 4))
        crc32.update(Swag.makeSlice(cast([*] const u8, ref winKey), 4))
        return cast(s32, (crc32.value() & 0x7FFFFFFF))
    }

    // A system-wide hot key belongs to the desktop of the person running the process, and only one
    // process on the machine can hold a given one. A sandboxed run therefore takes none: the
    // shortcut still enters [[Gui.Application.hotKeys]] and [[Gui.Application.dispatchHotKey]] still routes
    // it, exactly as the fake clipboard keeps clipboard semantics without touching the system one.
    //
    // Failing instead of substituting would defeat the purpose: an application that reports an
    // unavailable shortcut in its own window would paint that report during its own tests, which is
    // the flaky picture this avoids.
    internal func registerNativeHotKey(modifiers: Input.KeyModifiers, key: Input.Key) fail
    {
        if Env.isSandboxed()
        {
            return
        }

        let hotKeyId = hotKeyNativeId(modifiers, key)
        let winKey   = Input.Keyboard.keyToVirtualKey(key)

        var mod: u32
        if modifiers & .Alt
        {
            mod |= MOD_ALT
        }

        if modifiers & .Control
        {
            mod |= MOD_CONTROL
        }

        if modifiers & .Shift
        {
            mod |= MOD_SHIFT
        }

        catch UnregisterHotKey(null, hotKeyId)
        try RegisterHotKey(null, hotKeyId, mod, winKey)
    }

    // Symmetrical to [[Gui.Application.registerNativeHotKey]]: a sandboxed run holds no system hot key to release.
    internal func unregisterNativeHotKey(modifiers: Input.KeyModifiers, key: Input.Key)
    {
        if Env.isSandboxed()
        {
            return
        }

        catch UnregisterHotKey(null, hotKeyNativeId(modifiers, key))
    }

    internal mtd sendHotKey(msg: MSG)
    {
        if .hotKeysDisabled
        {
            return
        }

        using Input
        var modifiers: KeyModifiers
        if msg.lParam & MOD_ALT
        {
            modifiers |= .Alt
        }

        if msg.lParam & MOD_CONTROL
        {
            modifiers |= .Control
        }

        if msg.lParam & MOD_SHIFT
        {
            modifiers |= .Shift
        }

        let key = Keyboard.virtualKeyToKey(cast(VirtualKey, (msg.lParam >> 16)))

        .dispatchHotKey(modifiers, key)
    }

    internal mtd sendSystemEvents()
    {
        if not .usesNativeWindows()
        {
            return
        }

        .nativeMouseButtons = true
        var msg: MSG
        while PeekMessageW(ref msg, null, 0, 0, PM_REMOVE) != 0
        {
            if let surface = .borderResizeSurface where msg.message == WM_KEYDOWN and msg.wParam == VK_ESCAPE
            {
                surface.endBorderResize(commit: false)
                .keyboard.update()
                continue
            }

            if msg.message == WM_HOTKEY
            {
                .sendHotKey(msg)
            }
            else
            {
                // The queue exposes each key's state as its message is removed. A press and
                // release in one frame would otherwise look like no change to the snapshot.
                let isKey = msg.message == WM_KEYDOWN or
                            msg.message == WM_KEYUP or
                            msg.message == WM_SYSKEYDOWN or
                            msg.message == WM_SYSKEYUP
                if let source = .nativeFocusSurface where isKey and source.win32Handle() == msg.hwnd
                {
                    .keyboard.update()
                    let modifiers = .keyboard.pressedModifiers()

                    // Control shortcuts do not type into the control they activate. Preserve
                    // Control+Alt translation because Windows also uses it for AltGr.
                    if not modifiers.has(.Control) or modifiers.has(.Alt)
                    {
                        TranslateMessage(ref msg)
                    }

                    .dispatchKeyboardChanges()
                }
                else
                {
                    TranslateMessage(ref msg)
                }

                DispatchMessageW(ref msg)
            }
        }

        .releaseLostMouseButtons()
    }

    // Keeps the transition a button message carries, for [[Gui.Application.deliverMouseButtons]].
    internal mtd queueNativeMouseButton(hWnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM)
    {
        let extra = ((wParam >> 16) & 0xFFFF) == 1 ? Input.MouseButton.XButton1 : Input.MouseButton.XButton2
        var button:  Input.MouseButton
        var pressed: bool
        switch msg
        {
        case WM_LBUTTONDOWN, WM_LBUTTONDBLCLK, WM_LBUTTONUP:
            button  = .Left
            pressed = msg != WM_LBUTTONUP

        case WM_MBUTTONDOWN, WM_MBUTTONDBLCLK, WM_MBUTTONUP:
            button  = .Middle
            pressed = msg != WM_MBUTTONUP

        case WM_RBUTTONDOWN, WM_RBUTTONDBLCLK, WM_RBUTTONUP:
            button  = .Right
            pressed = msg != WM_RBUTTONUP

        case WM_XBUTTONDOWN, WM_XBUTTONDBLCLK, WM_XBUTTONUP:
            button  = extra
            pressed = msg != WM_XBUTTONUP

        default:
            return
        }

        var point = POINT{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)}
        ClientToScreen(hWnd, ref point)
        .pendingMouseButtons.add({button:    button,
                                  pressed:   pressed,
                                  position:  {cast(f32, point.x), cast(f32, point.y)},
                                  modifiers: .keyboard.pressedModifiers(),
                                  timeMs:    cast(u32, GetMessageTime())})
    }

    // A release can go elsewhere: to another program, or to a loop the system runs. A button
    // that is physically up over two cycles with no message left is released here.
    mtd releaseLostMouseButtons()
    {
        if not .pendingMouseButtons.isEmpty()
        {
            return
        }

        // The system reports physical buttons, and messages logical ones, which can be swapped.
        let current  = .mouse.currentState.pressed
        let previous = .mouse.previousState.pressed
        let mainDown = current[Input.MouseButton.Left] or current[Input.MouseButton.Right] or
                       previous[Input.MouseButton.Left] or previous[Input.MouseButton.Right]
        for button in Input.MouseButton
        {
            if not .heldMouseButtons[button]
            {
                continue
            }

            let isMain = button == Input.MouseButton.Left or button == Input.MouseButton.Right
            if isMain ? mainDown : current[button] or previous[button]
            {
                continue
            }

            .pendingMouseButtons.add({button:   button,
                                      position: .mouse.position()})
        }
    }

    internal mtd surfaceAtNative(x, y: f32)->maybe *Surface
    {
        let pt   = POINT{cast(s32, x), cast(s32, y)}
        let hWnd = WindowFromPoint(pt)
        if hWnd == null
        {
            return null
        }

        for s in .surfaces
        {
            if s.native.hWnd == hWnd
            {
                if not .modalSurfaces.isEmpty() and s != .modalSurfaces.back()
                {
                    return null
                }

                return s
            }
        }

        return null
    }

    internal mtd addIconToImageList(name: string, hIcon: HICON, small: bool)->Icon
    {
        var result: #returntype

        var index:      s32
        var curImg:     *Image
        var curImgList: *ImageList

        if small
        {
            index      = cast(s32, .mapFileSmallIcons.count)
            curImg     = ref .fileSmallIconsImage
            curImgList = ref .fileSmallIconsImageList
        }
        else
        {
            index      = cast(s32, .mapFileBigIcons.count)
            curImg     = ref .fileBigIconsImage
            curImgList = ref .fileBigIconsImageList
        }

        let sizeIcon = small ? 16 : 32

        // Convert icon to image
        var errOutcome: Swag.Error
        var img:        #decltype(expect Image.from(hIcon))
        catch { img = try Image.from(hIcon) } into errOutcome
        let err = errOutcome.value()
        defer catch DestroyIcon(hIcon)
        if err != null
        {
            return result
        }

        img.resize(sizeIcon, sizeIcon)

        // Append to the image list
        var nimage = Image.create(sizeIcon * (index + 1), sizeIcon, .BGRA8)
        if curImg.isValid()
        {
            nimage.mix(curImg, 0, 0)
        }

        nimage.mix(img, sizeIcon * index, 0)
        let uploaded = .renderer.addImage(nimage)
        if not uploaded.isValid()
        {
            return result
        }

        curImgList.release(.renderer)
        deref curImg = #move nimage
        curImgList.set(uploaded, sizeIcon, sizeIcon)
        if small
        {
            .mapFileSmallIcons.add(name, index)
        }
        else
        {
            .mapFileBigIcons.add(name, index)
        }

        return Icon.from(curImgList, index)
    }

    internal mtd specialDirectoryIcon(what: Env.SpecialDirectory, small = true)->Icon
    {
        var val  = what
        let name = Reflection.enumName(Env.SpecialDirectory, ref val)

        if small
        {
            let here = .mapFileSmallIcons.tryFind(name)
            if here
            {
                return Icon.from(ref .fileSmallIconsImageList, here.value)
            }
        }
        else
        {
            let here = .mapFileBigIcons.tryFind(name)
            if here
            {
                return Icon.from(ref .fileBigIconsImageList, here.value)
            }
        }

        var sgi: SHSTOCKICONINFO
        sgi.cbSize = #sizeof(SHSTOCKICONINFO)

        var whatWin = SHSTOCKICONID.SIID_FOLDER
        switch what
        {
        case .Desktop:        whatWin = .SIID_DESKTOPPC
        case .UserVideos:     whatWin = .SIID_VIDEOFILES
        case .UserPictures:   whatWin = .SIID_IMAGEFILES
        case .UserMusic:      whatWin = .SIID_AUDIOFILES
        case .CommonVideos:   whatWin = .SIID_VIDEOFILES
        case .CommonPictures: whatWin = .SIID_IMAGEFILES
        case .CommonMusic:    whatWin = .SIID_AUDIOFILES
        default:              break
        }

        catch SHGetStockIconInfo(whatWin, SHGSI_ICON | (small ? SHGSI_SMALLICON : SHGSI_LARGEICON), ref sgi)
        if not sgi.hIcon
        {
            return {}
        }

        return .addIconToImageList(name, sgi.hIcon, small)
    }

    internal mtd fileOrDirectoryIcon(name: string, isDirectory: bool, small = true)->Icon
    {
        var result: #returntype
        if not name.count
        {
            return result
        }

        var ext = Path.extension(name)

        var extractFromFile = false
        if isDirectory and name[name.count - 1] == Path.VolumeSeparator
        {
            ext = "c:"
        }
        else if isDirectory
        {
            ext = "c:/temp"
        }
        else if ext == ".exe" or ext == ".dll"
        {
            extractFromFile = true
            ext = name
        }
        else if ext == null
        {
            ext = ".txt"
        }

        if small
        {
            let here = .mapFileSmallIcons.tryFind(ext)
            if here
            {
                return Icon.from(ref .fileSmallIconsImageList, here.value)
            }
        }
        else
        {
            let here = .mapFileBigIcons.tryFind(ext)
            if here
            {
                return Icon.from(ref .fileBigIconsImageList, here.value)
            }
        }

        var sfi: SHFILEINFOA
        if extractFromFile
        {
            catch ExtractIconExA(ext.buffer, 0, null, ref sfi.hIcon, 1)
            if not sfi.hIcon
            {
                ext = Path.extension(name)
                if ext == null
                {
                    ext = ".txt"
                }

                if small
                {
                    let here = .mapFileSmallIcons.tryFind(ext)
                    if here
                    {
                        return Icon.from(ref .fileSmallIconsImageList, here.value)
                    }
                }
                else
                {
                    let here = .mapFileBigIcons.tryFind(ext)
                    if here
                    {
                        return Icon.from(ref .fileBigIconsImageList, here.value)
                    }
                }
            }
        }

        let safeExt = ext orelse ".txt"
        if not sfi.hIcon
        {
            discard SHGetFileInfoA(safeExt.buffer, isDirectory ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL, ref sfi, #sizeof(SHFILEINFOA), SHGFI_USEFILEATTRIBUTES | SHGFI_ICON | SHGFI_SMALLICON)
        }

        if not sfi.hIcon
        {
            return result
        }

        return .addIconToImageList(safeExt, sfi.hIcon, small)
    }
}
