#global public
#global if #os == Swag.TargetOs.Windows

using Core, Win32, Win32.Gdi32, Pixel.Ogl

// Defines htclient.
private const HTCLIENT = 1

// Defines htcaption.
private const HTCAPTION = 2

// Defines htleft.
private const HTLEFT = 10

// Defines htright.
private const HTRIGHT = 11

// Defines httop.
private const HTTOP = 12

// Defines httopleft.
private const HTTOPLEFT = 13

// Defines httopright.
private const HTTOPRIGHT = 14

// Defines htbottom.
private const HTBOTTOM = 15

// Defines htbottomleft.
private const HTBOTTOMLEFT = 16

// Defines htbottomright.
private const HTBOTTOMRIGHT = 17

// WM_SIZE state emitted when a native window has no drawable client area.
private const SizeMinimized = 1_u64

// Native timer that keeps the application clock running inside the desktop's move and size loop.
private const DesktopLoopTimerId = 1_u64

// Period of that timer. USER32 raises anything shorter to its own minimum of ten milliseconds.
private const DesktopLoopTimerPeriod = 10_u32

// Windows storage embedded by `Surface`.
#[Swag.Opaque]
#[Swag.NoCopy]
internal struct NativeSurface
{
    public
    {
        hWnd:         HWND       // Native window handle, or `null` before creation and after destruction.
        lastDeadChar: WPARAM     // Dead key waiting to combine with the next character, or zero.
        topMost:      bool       // Whether the native window is in the topmost Z-order group.
        trayIcon:     HICON      // Notification-area icon owned by the surface, or `null`.

        // Whether an application-initiated SetWindowPos is in flight. A programmatic
        // placement is already expressed in the target monitor's physical pixels, so the
        // WM_DPICHANGED it triggers when crossing a DPI boundary must update the scale
        // without adopting the OS-suggested rectangle (which assumes an old-DPI size).
        inAppPlacement: bool

        dropTarget:       SurfaceDropTarget     // OLE drop target of this window, owned by it.
        dropTargetActive: bool     // Whether that target is registered with OLE.
    }

    // Whether the desktop loop timer is armed for this window.
    inDesktopLoop:    bool
    trayIconVersion4: bool     // The Shell callback layout selected for this icon.
    trayImage:        Pixel.Image
    trayTip:          String

    // First-show setup can restore several placements before its content is ready to paint.
    initializing: bool

    // The desktop can deliver several sizes before the next application clock frame.
    clientResizePending: bool
    clientLayoutScale:   f32

    borderResize: BorderResize
    composition:  SurfaceComposition

    inDiscretePlacement: bool
    preparingPlacement:  bool
}

internal struct BorderResize
{
    strips:   [4] HWND
    brush:    HBRUSH
    color:    COLORREF
    hit:      WPARAM
    pointer:  POINT
    original: Math.Rectangle
    preview:  Math.Rectangle
}

#[Swag.CallingConvention(.C)]
private func resizeOutlineProc(window: HWND, message: UINT, wParam: WPARAM, lParam: LPARAM)->LRESULT
{
    switch message
    {
    case WM_CREATE:
        let creation = cast(*const CREATESTRUCTW, cast #bit (u64, lParam))
        SetWindowLongPtrW(window, GWLP_USERDATA, cast #bit (LONG_PTR, cast(u64, creation.lpCreateParams)))
        return 0

    case WM_ERASEBKGND:
        return 1

    case WM_PAINT:
        let outline = cast(maybe *BorderResize, cast #bit (u64, GetWindowLongPtrW(window, GWLP_USERDATA)))
        var paint: PAINTSTRUCT
        let dc      = BeginPaint(window, ref paint)
        if outline and outline.brush
        {
            discard FillRect(dc, ref paint.rcPaint, outline.brush)
        }

        discard EndPaint(window, ref paint)
        return 0
    }

    return DefWindowProcW(window, message, wParam, lParam)
}

private impl BorderResize
{
    mtd create(owner: HWND, color: Pixel.Color)->bool
    {
        global var registered: bool
        let className = Utf16.toZeroTerminated("Swag.Gui.ResizeOutline")
        let instance  = GetModuleHandleW(null)
        if not registered
        {
            with var wc: WNDCLASSW
            {
                .hInstance     = instance
                .lpfnWndProc   = cast(*const void, ref resizeOutlineProc)
                .lpszClassName = className.buffer
            }

            catch RegisterClassW(wc)
            {
                return false
            }

            registered = true
        }

        .setColor(color)
        if not .brush
        {
            return false
        }

        for ref strip in .strips
        {
            deref strip = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT,
                                          className.buffer,
                                          null,
                                          WS_POPUP | WS_DISABLED,
                                          0,
                                          0,
                                          0,
                                          0,
                                          owner,
                                          null,
                                          instance,
                                          me)
            if not deref strip
            {
                .close()
                return false
            }
        }

        return true
    }

    mtd setColor(color: Pixel.Color)
    {
        let rgb = RGB(color.r, color.g, color.b)
        if .brush and .color == rgb
        {
            return
        }

        let replacement = catch CreateSolidBrush(rgb)
        {
            return
        }

        if .brush
        {
            catch DeleteObject(cast(HGDIOBJ, .brush))
        }

        .brush = replacement
        .color = rgb
        for strip in .strips where strip
        {
            discard InvalidateRect(strip, null, FALSE)
        }
    }

    mtd close()
    {
        for ref strip in .strips where deref strip
        {
            catch DestroyWindow(deref strip)
            deref strip = null
        }

        if .brush
        {
            catch DeleteObject(cast(HGDIOBJ, .brush))
            .brush = null
        }

        .hit = 0
    }

    mtd show(bounds: Math.Rectangle, thickness: s32)
    {
        let left   = cast(s32, bounds.x)
        let top    = cast(s32, bounds.y)
        let width  = cast(s32, bounds.width)
        let height = cast(s32, bounds.height)
        let stroke = Math.min(thickness, Math.min(width, height))
        let flags  = SWP_SHOWWINDOW | SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOOWNERZORDER
        var batch  = BeginDeferWindowPos(.strips.count)
        if not batch
        {
            return
        }

        let edges: [4] RECT = [{left, top, left + width, top + stroke},
                               {left, top + height - stroke, left + width, top + height},
                               {left, top, left + stroke, top + height},
                               {left + width - stroke, top, left + width, top + height}]
        for edge, index in edges
        {
            batch = DeferWindowPos(batch, .strips[index], null, edge.left, edge.top, edge.right - edge.left, edge.bottom - edge.top, flags)
            if not batch
            {
                return
            }
        }

        discard EndDeferWindowPos(batch)
    }
}

// Fixed notification-area icon id. A surface owns at most one tray icon.
private const TrayIconID       = 1
private const TrayIconVersion4 = 4
private const NIN_KEYSELECT    = WM_USER + 1
private var g_TaskbarCreated: u32

// Decodes the callback layout chosen with NIM_SETVERSION. The modern Shell reports the icon id
// in the high word of lParam and uses WM_CONTEXTMENU for keyboard context-menu requests.
internal impl Surface
{
    mtd trayActionForNotification(wParam: WPARAM, lParam: LPARAM)->SysUserEvent.TrayAction
    {
        var message = cast(u32, lParam)
        if .native.trayIconVersion4
        {
            if message >> 16 != TrayIconID
            {
                return .None
            }

            message &= 0xFFFF
            switch message
            {
            case WM_CONTEXTMENU: return .ContextMenu
            case WM_LBUTTONDBLCLK, NIN_KEYSELECT: return .Activate
            }
        }
        else if wParam == TrayIconID
        {
            switch message
            {
            case WM_RBUTTONUP:     return .ContextMenu
            case WM_LBUTTONDBLCLK: return .Activate
            }
        }

        return .None
    }
}

private impl Surface
{
    mtd beginBorderResize(hit: WPARAM, pointer: POINT)
    {
        if .isMaximized or .isDisabled or not .flags.has(.Resizable) or .app.mouseCaptureWnd
        {
            return
        }

        var bounds: RECT
        if not GetWindowRect(.hWnd, ref bounds) or
           not .borderResize.create(.hWnd, .wnd.themeColors().signature)
        {
            return
        }

        discard SetCapture(.hWnd)
        if GetCapture() != .hWnd
        {
            .borderResize.close()
            return
        }

        let original = Math.Rectangle{cast(f32, bounds.left), cast(f32, bounds.top),
                                      cast(f32, bounds.right - bounds.left), cast(f32, bounds.bottom - bounds.top)}
        .borderResize.hit        = hit
        .borderResize.pointer    = pointer
        .borderResize.original   = original
        .borderResize.preview    = original
        .app.borderResizeSurface = me
        .app.toolTip.hide()
        .setSizing(true)
        .showBorderResize()
    }

    mtd showBorderResize()
    {
        var bounds = .borderResize.preview
        let inset  = Math.round(.shadowMargin() * .dpiScale)
        if bounds.width > 2 * inset and bounds.height > 2 * inset
        {
            bounds.x      += inset
            bounds.y      += inset
            bounds.width  -= 2 * inset
            bounds.height -= 2 * inset
        }

        let stroke = Math.max(1, cast(s32, Math.round(.wnd.themeMetrics().wnd_BorderSize * .dpiScale)))
        .borderResize.show(bounds, stroke)
    }

    internal mtd updateBorderResizeColor()
    {
        if .borderResize.hit
        {
            .borderResize.setColor(.wnd.themeColors().signature)
        }
    }

    mtd updateBorderResize(clientPointer: POINT)
    {
        var pointer = clientPointer
        if not ClientToScreen(.hWnd, ref pointer)
        {
            return
        }

        let hit      = .borderResize.hit
        let original = .borderResize.original
        let dx       = cast(f32, pointer.x - .borderResize.pointer.x)
        let dy       = cast(f32, pointer.y - .borderResize.pointer.y)
        let left     = hit == HTLEFT or hit == HTTOPLEFT or hit == HTBOTTOMLEFT
        let top      = hit == HTTOP or hit == HTTOPLEFT or hit == HTTOPRIGHT
        var next     = original
        switch hit
        {
        case HTLEFT, HTTOPLEFT, HTBOTTOMLEFT:    next.width -= dx
        case HTRIGHT, HTTOPRIGHT, HTBOTTOMRIGHT: next.width += dx
        }

        switch hit
        {
        case HTTOP, HTTOPLEFT, HTTOPRIGHT: next.height -= dy
        case HTBOTTOM, HTBOTTOMLEFT, HTBOTTOMRIGHT: next.height += dy
        }

        next        = .clampToSizeLimits(next)
        next.width  = Math.max(1, Math.round(next.width))
        next.height = Math.max(1, Math.round(next.height))
        if left
        {
            next.x = original.right() - next.width
        }

        if top
        {
            next.y = original.bottom() - next.height
        }

        if next == .borderResize.preview
        {
            return
        }

        .borderResize.preview = next
        .showBorderResize()
    }

    internal mtd const borderResizeCursor()->Cursor
    {
        switch .borderResize.hit
        {
        case HTLEFT, HTRIGHT:          return Cursor.from(.ResizeHorizontal)
        case HTTOP, HTBOTTOM:          return Cursor.from(.ResizeVertical)
        case HTTOPLEFT, HTBOTTOMRIGHT: return Cursor.from(.ResizeNorthwestSoutheast)
        case HTTOPRIGHT, HTBOTTOMLEFT: return Cursor.from(.ResizeNortheastSouthwest)
        default: return Cursor.from(.Arrow)
        }
    }

    internal mtd endBorderResize(commit: bool)
    {
        if not .borderResize.hit
        {
            return
        }

        let next    = .borderResize.preview
        let changed = next != .borderResize.original

        // ReleaseCapture synchronously dispatches WM_CAPTURECHANGED. Retire the gesture first.
        .app.borderResizeSurface = null
        .setSizing(false)
        .borderResize.close()
        if GetCapture() == .hWnd
        {
            discard ReleaseCapture()
        }

        .app.mouse.update()

        if not commit or not changed
        {
            return
        }

        .inAppPlacement = true
        defer .inAppPlacement = false
        .inDiscretePlacement = true
        defer .finishDiscretePlacement()
        catch SetWindowPos(.hWnd, null, cast(s32, next.x), cast(s32, next.y), cast(s32, next.width), cast(s32, next.height), SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS)
    }

    // Keeps the application clock running while the desktop owns the message loop.
    //
    // Moving or sizing the window by its frame runs USER32's own loop until the button is
    // released, and the application loop waits behind it. That loop still dispatches timer
    // messages, so a native timer is what reaches the application in the meantime.
    mtd enterDesktopLoop()
    {
        .inDesktopLoop = true
        discard SetTimer(.hWnd, DesktopLoopTimerId, DesktopLoopTimerPeriod, null)
    }

    mtd exitDesktopLoop()
    {
        if not .inDesktopLoop
        {
            return
        }

        .inDesktopLoop = false
        discard KillTimer(.hWnd, DesktopLoopTimerId)
    }
}

private func postSurfaceSysCommand(surface: *Surface, kind: SysCommandEvent.Kind)
{
    if surface.wnd.isPendingDestroy
    {
        return
    }

    let evt = Event.create!{SysCommandEvent}()
    evt.kind = kind
    surface.wnd.view.postEvent(evt)
}

#[Swag.CallingConvention(.C)]
private func winProc(hWnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM)->LRESULT
{
    // Associate pointer to surface with 'hWnd'
    if msg == WM_CREATE
    {
        let lpcs = cast(*CREATESTRUCTW, cast #bit (u64, lParam))
        SetWindowLongPtrW(hWnd, GWLP_USERDATA, cast #bit (LONG_PTR, cast(u64, lpcs.lpCreateParams)))
    }

    // Get 'Surface' pointer
    let surface = cast(maybe *Surface, cast #bit (u64, GetWindowLongPtrW(hWnd, GWLP_USERDATA)))
    if surface
    {
        if g_TaskbarCreated != 0 and msg == g_TaskbarCreated
        {
            if surface.trayIcon
            {
                // Replacement writes these fields; own snapshots before borrowing them
                // as call arguments during a Shell restart.
                let icon = surface.native.trayImage
                let tip  = surface.native.trayTip
                surface.setTrayIcon(icon, tip)
            }

            return TRUE
        }

        if msg == WM_USER
        {
            let action = surface.trayActionForNotification(wParam, lParam)
            if action != .None
            {
                let evt = Event.create!{SysUserEvent}()
                evt.kind       = .TrayIcon
                evt.trayAction = action

                // The Shell must finish its input and foreground transitions before the
                // application shows a panel or editor window in response.
                surface.wnd.view.postEvent(evt)
            }

            return TRUE
        }

        if msg >= WM_APP
        {
            var evt = SysUserEvent{}
            evt.kind      = .CustomMessage
            evt.messageId = msg - WM_APP
            evt.param     = cast #bit (u64, lParam)
            surface.wnd.view.sendEvent(ref evt)
            return TRUE
        }

        switch msg
        {
        case WM_CLOSE:
            postSurfaceSysCommand(surface, .Close)
            return 0

        case WM_NCDESTROY:
            SetWindowLongPtrW(hWnd, GWLP_USERDATA, 0)
            discard RemovePropW(hWnd, Surface.identityProperty(surface.surfaceId).buffer)
            break

        case WM_SYSKEYDOWN, WM_SYSKEYUP:
            return 0

        case WM_SYSCHAR:
            let scanCode  = cast(UINT, (lParam & 0xFF0000)) >> 16
            let x         = MapVirtualKeyW(scanCode, MAPVK_VSC_TO_VK_EX)
            let key       = Input.Keyboard.virtualKeyToKey(x)
            let modifiers = surface.app.keyboard.pressedModifiers() | Input.KeyModifiers.Alt
            surface.app.sendRuneEvent(key, cast(rune, wParam), modifiers, surface)
            return 0

        case WM_KEYDOWN, WM_KEYUP:
            return 0

        case WM_DEADCHAR:
            if wParam == 27
            {
                return 1
            }

            if surface.lastDeadChar != wParam
            {
                surface.lastDeadChar = wParam
                break
            }

            fallthrough

        case WM_CHAR:
            if wParam == 27
            {
                return 1
            }

            surface.lastDeadChar = 0

            let scanCode = cast(UINT, (lParam & 0xFF0000)) >> 16
            let x        = MapVirtualKeyW(scanCode, MAPVK_VSC_TO_VK_EX)
            let y        = Input.Keyboard.virtualKeyToKey(x)

            surface.app.sendRuneEvent(y, cast(rune, wParam), surface.app.keyboard.pressedModifiers(), surface)
            return 0

        case WM_MOUSEWHEEL:
            let z = GET_WHEEL_DELTA_WPARAM(wParam) / WHEEL_DELTA
            surface.app.sendMouseWheelEvent(surface, Math.Point{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)}, z)
            return 0

        case WM_SETCURSOR:
            return 0

        case WM_ACTIVATEAPP:
            if not wParam
            {
                surface.endBorderResize(commit: false)
            }

            surface.app.setActivated(wParam ? true : false)
            return 0

        case WM_KILLFOCUS:
            if surface.app.nativeFocusSurface == surface
            {
                surface.app.updateNativeFocus(null)
            }

            return 0

        case WM_SETFOCUS:

            // Start polling from the keys already held at activation.
            surface.app.keyboard.update()
            surface.app.updateNativeFocus(surface)
            return 0

        case WM_SETTINGCHANGE:
            surface.app.refreshSystemMotionPreference()
            surface.app.refreshSystemAppearance()
            return 0

        case WM_INPUTLANGCHANGE:
            surface.app.notifyKeyboardLayoutChanged(surface.wnd)
            break

        case WM_ERASEBKGND:
            return 0

        case WM_NCPAINT:
            return 0

        case WM_NCACTIVATE:
            if GetWindowLongPtrW(hWnd, GWL_STYLE) & WS_MINIMIZE
            {
                break
            }

            // Let USER32 update activation without painting over the Swag frame.
            return DefWindowProcW(hWnd, msg, wParam, -1)

        case WM_NCCALCSIZE:
            if wParam and surface.inDiscretePlacement
            {
                let params = cast(*const NCCALCSIZE_PARAMS, cast #bit (u64, lParam))
                surface.prepareDiscretePlacement(params.rgrc[0])
            }

            return 0

        case WM_NCHITTEST:
            var pt = Math.Point{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)}
            surface.screenToSurface(ref pt)

            if surface.wnd.hitTestCaptionButton(pt)
            {
                return HTCLIENT
            }

            if not surface.isMaximized
            {
                let sizingBorder = surface.wnd.hitTestBorders(pt)
                switch sizingBorder
                {
                case Left | Top:     return HTTOPLEFT
                case Right | Top:    return HTTOPRIGHT
                case Left | Bottom:  return HTBOTTOMLEFT
                case Right | Bottom: return HTBOTTOMRIGHT
                case .Left:          return HTLEFT
                case .Right:         return HTRIGHT
                case .Top:           return HTTOP
                case .Bottom:        return HTBOTTOM
                }
            }

            if surface.wnd.hitTestCaption(pt)
            {
                return HTCAPTION
            }

            return HTCLIENT

        case WM_PAINT:
            var ps: PAINTSTRUCT
            discard BeginPaint(hWnd, ref ps)
            if not surface.initializing and not surface.inDiscretePlacement
            {
                surface.invalidatePresentation()
            }

            EndPaint(hWnd, ref ps)

            // Publish from the application clock, including the timer in USER32's move loop.
            return 0

        case WM_NCRBUTTONDOWN:
            surface.app.notifyPressedElsewhere()
            break

        case WM_NCLBUTTONDBLCLK:
            if wParam == HTCAPTION
            {
                var pt = Math.Point{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)}
                surface.screenToSurface(ref pt)
                if surface.wnd.editCaptionPath(pt)
                {
                    return 0
                }
            }

            break

        case WM_NCLBUTTONDOWN:

            // The system takes this press for itself, so no window hears it as a click.
            surface.app.notifyPressedElsewhere()
            if wParam >= HTLEFT and wParam <= HTBOTTOMRIGHT
            {
                surface.beginBorderResize(wParam, {GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)})
                return 0
            }

            if wParam == HTCAPTION
            {
                var pt = Math.Point{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)}
                surface.screenToSurface(ref pt)
                surface.wnd.notifyCaptionPress(pt)
            }

            // USER32 does not announce a move loop until the pointer moves. Start the
            // application clock before DefWindowProc enters the loop.
            surface.enterDesktopLoop()
            let result = DefWindowProcW(hWnd, msg, wParam, lParam)
            surface.exitDesktopLoop()
            return result

        case WM_MOUSEMOVE, WM_LBUTTONUP:
            if surface.borderResize.hit
            {
                surface.updateBorderResize({GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)})
                if msg == WM_LBUTTONUP
                {
                    surface.endBorderResize(commit: true)
                }

                return 0
            }

        case WM_CANCELMODE, WM_CAPTURECHANGED:
            surface.endBorderResize(commit: false)

        case WM_TIMER:
            if wParam != DesktopLoopTimerId
            {
                break
            }

            if surface.inDesktopLoop
            {
                surface.app.runClockFrame()
            }

            return 0

        case WM_ENTERSIZEMOVE:
            surface.enterDesktopLoop()
            return 0

        case WM_EXITSIZEMOVE:
            surface.exitDesktopLoop()

            // The next ordinary frame applies the last size and any deferred control reflow.
            if surface.isSizing
            {
                surface.setSizing(false)
                surface.invalidate()
            }

            return 0

        case WM_WINDOWPOSCHANGING:

            // Placement restoration may maximize or restore the HWND inside Init. Keep the
            // final geometry and native show state, but expose it only after show paints it.
            if surface.initializing
            {
                let next = cast(*WINDOWPOS, cast #bit (u64, lParam))
                next.flags &= ~cast(u32, SWP_SHOWWINDOW)
            }

            return 0

        case WM_GETMINMAXINFO:
            let mm = cast(*MINMAXINFO, cast #bit (u64, lParam))

            // Enforce the surface min/max size during interactive (border-drag) resizing,
            // which is handled by the OS sizing loop and only honours the track sizes.
            // Track sizes are physical pixels; the surface limits are logical.
            if surface.minSize.x > 0
            {
                mm.ptMinTrackSize.x = cast(s32, (surface.minSize.x * surface.dpiScale))
            }

            if surface.minSize.y > 0
            {
                mm.ptMinTrackSize.y = cast(s32, (surface.minSize.y * surface.dpiScale))
            }

            if surface.maxSize.x > 0
            {
                mm.ptMaxTrackSize.x = cast(s32, (surface.maxSize.x * surface.dpiScale))
            }

            if surface.maxSize.y > 0
            {
                mm.ptMaxTrackSize.y = cast(s32, (surface.maxSize.y * surface.dpiScale))
            }

            var pt: POINT
            pt.x = cast(s32, surface.position.x)
            pt.y = cast(s32, surface.position.y)
            let hm = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST)
            if hm != null
            {
                var info: MONITORINFO
                catch GetMonitorInfoA(hm, ref info)
                let sdw = cast(s32, (surface.shadowMargin() * surface.dpiScale))

                mm.ptMaxPosition.x = (info.rcWork.left - info.rcMonitor.left) - sdw
                mm.ptMaxPosition.y = (info.rcWork.top - info.rcMonitor.top) - sdw
                mm.ptMaxSize.x     = (info.rcWork.right - info.rcWork.left) + 2 * sdw
                mm.ptMaxSize.y     = (info.rcWork.bottom - info.rcWork.top) + 2 * sdw
            }

            return 0

        case WM_DPICHANGED:

            // The window reached a monitor with another scale, or the user changed
            // the display scale.
            surface.setDpiScaleRaw(cast(f32, LOWORD(wParam)) / cast(f32, USER_DEFAULT_SCREEN_DPI))

            // An application-initiated placement is already sized in the target
            // monitor's physical pixels: adopting the OS suggestion (which scales
            // the rectangle by newDpi/oldDpi, assuming an old-DPI size) would
            // double-scale it. Keep the requested rectangle and relayout at the new scale.
            surface.clientResizePending = true
            if surface.inAppPlacement or surface.inDiscretePlacement
            {
                return 0
            }

            // An interactive move adopts the suggested physical rectangle. The next
            // resize or frame lays out the tree at that committed size and scale.
            let suggested = cast(*const RECT, cast #bit (u64, lParam))
            catch SetWindowPos(hWnd, null, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top, SWP_NOZORDER | SWP_NOACTIVATE)
            return 0

        case WM_MOVE:

            // Windows moves a minimized HWND to its icon position. Keep the last window bounds
            // for restoration and for choosing the monitor when it is maximized again.
            if surface.isMinimized
            {
                return 0
            }

            // lParam holds the client origin in screen space as *signed* 16-bit coordinates.
            // A maximized window is positioned slightly off the work area (negative origin
            // because of the surface shadow), so a raw LOWORD/HIWORD would wrap to a huge
            // positive value and corrupt every screenToSurface() mouse mapping.
            surface.position.x = GET_X_LPARAM(lParam)
            surface.position.y = GET_Y_LPARAM(lParam)

        case WM_SIZE:

            // Keep the last arranged tree while the native client has no drawable.
            if wParam == SizeMinimized
            {
                surface.clientResizePending = false
                surface.presentedFrame      = false
                return 0
            }

            surface.clientResizePending = true
            if surface.inDiscretePlacement
            {
                return 0
            }

            if surface.inDesktopLoop
            {
                let width  = cast(s32, LOWORD(lParam))
                let height = cast(s32, HIWORD(lParam))
                if width != surface.rc.width or height != surface.rc.height
                {
                    surface.setSizing(true)
                }
            }
            else
            {
                surface.applyPendingNativeResize()
            }

            return 0

        case WM_SYSCOMMAND:
            switch wParam & 0xFFF0
            {
            case SC_MINIMIZE:
                postSurfaceSysCommand(surface, .Minimize)
                return 0

            case SC_MAXIMIZE:
                postSurfaceSysCommand(surface, .Maximize)
                return 0

            case SC_CLOSE:
                postSurfaceSysCommand(surface, .Close)
                return 0

            case SC_RESTORE:
                postSurfaceSysCommand(surface, .Restore)
                return 0
            }
        }
    }

    return DefWindowProcW(hWnd, msg, wParam, lParam)
}

private impl Surface
{
    internal mtd requestNativeFocus()
    {
        if not .isHidden and not .isDisabled
        {
            SetFocus(.hWnd)
        }
    }

    // Creates the hidden native window of a surface.
    //
    // `width` and `height` are logical units; the created window is sized in the
    // physical pixels of the monitor it appears on.
    func createNative(app: *Application, result: *Surface, x, y, width, height: s32, flags: SurfaceFlags) fail
    {
        // The first native window of the process decides its DPI awareness, so opt
        // in before any window class or window exists.
        Env.enableDpiAwareness()

        // Create class
        global var doneClass: bool
        let className16   = Utf16.toZeroTerminated("Swag.Gui.Surface")
        let surfaceName16 = Utf16.toZeroTerminated(result.surfaceId)
        let className     = className16.buffer
        let surfaceName   = surfaceName16.buffer
        if not doneClass
        {
            doneClass = true

            var hIcon: HICON
            if app.appIcon.isValid()
            {
                hIcon = try app.appIcon.toHicon()
            }

            var wc: WNDCLASSW
            wc.hInstance     = GetModuleHandleW(null)
            wc.cbWndExtra    = #sizeof(maybe *void)
            wc.style         = CS_DBLCLKS
            wc.lpfnWndProc   = cast(maybe *const void, ref winProc)
            wc.hCursor       = LoadCursorA(null, MAKEINTRESOURCEA(IDC_ARROW))
            wc.hIcon         = hIcon
            wc.lpszClassName = className
            try RegisterClassW(wc)
        }

        var winFlags = 0_u32
        winFlags |= WS_POPUP | WS_CLIPCHILDREN

        // Opaque direct windows swap their drawable. Other windows get their visual from
        // DirectComposition, so USER32 does not need to allocate a redirection bitmap.
        if result.directPresentation and flags.has(.Resizable)
        {
            // DWM uses the resize frame to classify a custom title bar for rounded corners.
            // WM_NCCALCSIZE still makes the full rectangle the client area.
            winFlags |= WS_THICKFRAME
        }

        var winFlagsEx = result.directPresentation ? 0_u32 : WS_EX_NOREDIRECTIONBITMAP
        if flags & .ToolWindow
        {
            winFlagsEx |= WS_EX_TOOLWINDOW
        }

        if flags.has(.NoActivate)
        {
            winFlagsEx |= WS_EX_NOACTIVATE
        }

        if flags & .TopMost
        {
            result.topMost = true
            winFlagsEx     |= WS_EX_TOPMOST
        }

        // Create window
        result.hWnd = cast(maybe *const void, CreateWindowExW(winFlagsEx, className, surfaceName, winFlags, x, y, width, height, null, null, GetModuleHandleW(null), result))
        if not result.hWnd
        {
            try failWinError(GetLastError())
        }

        // The identity lives on a property, so the native title is free to follow the title.
        discard SetPropW(result.hWnd, identityProperty(result.surfaceId).buffer, cast(HANDLE, result.hWnd))

        // The window now knows its monitor: resolve the scale and resize the still
        // hidden window from logical units to physical pixels.
        result.dpiScale = cast(f32, GetDpiForWindow(result.hWnd)) / cast(f32, USER_DEFAULT_SCREEN_DPI)
        if result.dpiScale != 1
        {
            let physWidth  = cast(s32, Math.round(width * result.dpiScale))
            let physHeight = cast(s32, Math.round(height * result.dpiScale))
            result.inAppPlacement = true
            defer result.inAppPlacement = false
            catch SetWindowPos(result.hWnd, null, 0, 0, physWidth, physHeight, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOSENDCHANGING)
        }

        result.applyNativeDwmStyle()
        result.registerDropTarget()
    }

    internal mtd destroyNative()
    {
        .endBorderResize(commit: false)
        if .rc.data and .composition.isOpen()
        {
            .app.renderer.setCurrentContext(.rc)
        }

        .composition.close()
        .destroyRendering()
        if not .hWnd
        {
            return
        }

        .revokeDropTarget()
        .removeTrayIcon()
        catch DestroyWindow(.hWnd)
        .hWnd = null
    }
}

impl Surface
{
    private mtd const canPresentPlacement()->bool =>
        not .isHidden and
        not .initializing and
        not .isMinimized and
        not .wnd.isPendingDestroy and
        not .inDesktopLoop

    private mtd prepareDiscretePlacement(bounds: RECT)
    {
        // The private WGL drawable lets us prepare a new frame at the proposed size
        // before USER32 exposes the committed client. An opaque swap needs the real HWND.
        if .directPresentation or .preparingPlacement or not .canPresentPlacement()
        {
            return
        }

        let width  = bounds.right - bounds.left
        let height = bounds.bottom - bounds.top
        if width <= 0 or height <= 0
        {
            return
        }

        let destination = Math.Rectangle{cast(f32, bounds.left), cast(f32, bounds.top),
                                         cast(f32, width), cast(f32, height)}
        let scale = Env.monitorForRectangle(destination).scaleFactor
        if .presentedFrame and
           not .isDirty and
           destination == .position and
           scale == .clientLayoutScale
        {
            return
        }

        .preparingPlacement = true
        defer .preparingPlacement = false
        .position.x = destination.x
        .position.y = destination.y
        if scale != .dpiScale
        {
            .setDpiScaleRaw(scale)
        }

        .clientLayoutScale = scale
        .presentedFrame    = false
        .sendResizeEvent(destination.width, destination.height)
        .paintWnd(.wnd)
    }

    private mtd finishDiscretePlacement()
    {
        .inDiscretePlacement = false

        // Reconcile the committed client even if native placement produced no size message.
        .clientResizePending = true
        if .inDesktopLoop
        {
            return
        }

        .applyPendingNativeResize()
        if .canPresentPlacement()
        {
            .paintWnd(.wnd)
            discard ValidateRect(.hWnd, null)
        }
    }

    private mtd applyPendingNativeResize()
    {
        if not .clientResizePending or .isMinimized
        {
            return
        }

        .clientResizePending = false

        // Query the committed drawable once, even if several WM_SIZE messages arrived.
        var client: RECT
        if not GetClientRect(.hWnd, ref client) or client.right <= 0 or client.bottom <= 0
        {
            return
        }

        if .clientLayoutScale == .dpiScale and
           .rc.width == client.right and
           .rc.height == client.bottom
        {
            return
        }

        .clientLayoutScale = .dpiScale
        .presentedFrame    = false
        .sendResizeEvent(cast(f32, client.right), cast(f32, client.bottom))
    }

    // WINDOWPLACEMENT uses workspace coordinates for ordinary top-level windows, whereas
    // Surface positions are physical screen coordinates. Tool windows use screen coordinates.
    private mtd nativePlacement(pos: Math.Rectangle, showCmd: UINT)->WINDOWPLACEMENT
    {
        var result: #returntype
        result.length = #sizeof(result)
        discard GetWindowPlacement(.hWnd, ref result)
        result.flags   = 0
        result.showCmd = showCmd
        result.rcNormalPosition = RECT{cast(s32, pos.x), cast(s32, pos.y), cast(s32, pos.right()), cast(s32, pos.bottom())}
        if not .flags.has(.ToolWindow)
        {
            let point   = POINT{cast(s32, pos.x), cast(s32, pos.y)}
            let monitor = MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST)
            var info: MONITORINFO
            catch GetMonitorInfoA(monitor, ref info)
            let dx = info.rcWork.left - info.rcMonitor.left
            let dy = info.rcWork.top - info.rcMonitor.top
            result.rcNormalPosition.left   -= dx
            result.rcNormalPosition.right  -= dx
            result.rcNormalPosition.top    -= dy
            result.rcNormalPosition.bottom -= dy
        }

        return result
    }

    internal mtd const nativeRenderHandle()->maybe *const void => cast(maybe *const void, .hWnd)

    // Returns the Win32 window handle owned by this surface.
    mtd const win32Handle()->HWND => .hWnd

    // Reports whether the desktop shows nothing of this surface. A native placement can show the
    // window without going through [[Gui.Surface.show]], so the window itself is asked.
    internal mtd isOffDesktop()->bool => .isHidden and not IsWindowVisible(.hWnd)

    internal mtd presentNativeTarget(target: *const Pixel.RenderTarget)->bool fail
    {
        if .directPresentation
        {
            let ogl = assume cast(*Pixel.RenderOgl, .app.renderer)
            return try ogl.blitRenderTargetToWindow(target, .rc.width, .rc.height)
        }

        if not .composition.isOpen() and not .composition.open(.hWnd, .rc.width, .rc.height)
        {
            .renderFailure = .composition.failure
            return false
        }

        if not .composition.present(.app.renderer, target, .rc.width, .rc.height)
        {
            .renderFailure = .composition.failure
            .composition.close()
            return false
        }

        return true
    }

    internal mtd frameOpacity()->f32 => .directPresentation ? 1 : .opacity

    private mtd applyNativeDwmStyle()
    {
        // DWM placement transitions stretch the previous-size framebuffer while the surface is
        // already laying out and painting its new geometry. The result is a visible clipped or
        // displaced frame during maximize and restore; an immediate placement keeps every frame
        // internally consistent.
        var transitionsForcedDisabled = TRUE
        discard DwmSetWindowAttribute(.hWnd, DWMWA_TRANSITIONS_FORCEDISABLED, cast(LPCVOID, ref transitionsForcedDisabled), #sizeof(transitionsForcedDisabled))

        // DWM rounds the opaque drawable. The composed window keeps its themed alpha and shadow
        // margin, which DWM rounding would cut into.
        var cornerPreference = .directPresentation and not .isMaximized ? DWMWCP_ROUND : DWMWCP_DONOTROUND
        discard DwmSetWindowAttribute(.hWnd, DWMWA_WINDOW_CORNER_PREFERENCE, cast(LPCVOID, ref cornerPreference), #sizeof(cornerPreference))

        // Swag paints its own frame, including its outline.
        var borderColor = DWMWA_COLOR_NONE
        discard DwmSetWindowAttribute(.hWnd, DWMWA_BORDER_COLOR, cast(LPCVOID, ref borderColor), #sizeof(borderColor))
    }

    // Shows `icon` for this surface in the notification area, with an optional tooltip.
    //
    // Interactions reach the surface view as a [[Gui.SysUserEvent]] whose
    // [[Gui.SysUserEvent.TrayAction]] reports icon activation and context-menu requests. A
    // second call replaces the icon, and the icon is removed automatically when the surface is
    // destroyed. Nothing is shown without a native window or when `icon` cannot be converted.
    //
    // NIM_SETVERSION selects the Shell's current callback format. If it is unavailable, the
    // window procedure continues to recognize the version 0 mouse notifications.
    mtd setTrayIcon(icon: Pixel.Image, tip: maybe string = null)
    {
        if not .app.renderer.needsNativeWindow()
        {
            return
        }

        var img     = icon
        let tipText = String.from(tip orelse "")
        let newIcon = catch img.toHicon() orelse null
        if not newIcon
        {
            return
        }

        .removeTrayIcon()
        .trayIcon         = newIcon
        .native.trayImage = img
        .native.trayTip   = tipText
        if g_TaskbarCreated == 0
        {
            let message = Utf16.toZeroTerminated("TaskbarCreated")
            g_TaskbarCreated = RegisterWindowMessageW(message.buffer)
        }

        var tnid: NOTIFYICONDATAA
        tnid.cbSize = #sizeof(NOTIFYICONDATAA)
        tnid.hWnd   = .hWnd
        tnid.uID    = TrayIconID
        tnid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_SHOWTIP
        tnid.uCallbackMessage = WM_USER
        tnid.hIcon  = .trayIcon

        if tipText.count
        {
            tnid.uFlags |= NIF_TIP
            let count = Math.min(tipText.count, #sizeof(tnid.szTip) - 1)
            Memory.copy(ref tnid.szTip[0], unwrap tipText.buffer, count)
        }

        catch Shell_NotifyIconA(NIM_ADD, ref tnid)
        {
            catch DestroyIcon(.trayIcon)
            .trayIcon = null
            return
        }

        tnid.uVersion = TrayIconVersion4
        catch Shell_NotifyIconA(NIM_SETVERSION, ref tnid)
        {
            return
        }

        .native.trayIconVersion4 = true
    }

    // Shows a short notification from the notification-area icon of this surface.
    //
    // `title` leads the notification and `message` says the rest; the system keeps at most 63
    // UTF-16 units of the first and 255 of the second. The notification is silent, carries the
    // icon set by [[Gui.Surface.setTrayIcon]], and leaves on its own: it asks no answer, and the
    // system may hold it back while the reader asked not to be disturbed. Nothing is shown
    // without a notification-area icon.
    mtd showTrayMessage(title, message: string)
    {
        if not .trayIcon or not .app.renderer.needsNativeWindow()
        {
            return
        }

        var tnid: NOTIFYICONDATAW
        tnid.cbSize      = #sizeof(NOTIFYICONDATAW)
        tnid.hWnd        = .hWnd
        tnid.uID         = TrayIconID
        tnid.uFlags      = NIF_INFO
        tnid.dwInfoFlags = NIIF_USER | NIIF_NOSOUND | NIIF_RESPECT_QUIET_TIME

        // Writes `text` into a zeroed field of `fieldBytes` bytes, keeping its terminator.
        func fill(field: [*] u16, fieldBytes: u64, text: string)
        {
            let wide  = Utf16.fromUtf8(text)
            let units = Math.min(wide.count, fieldBytes / #sizeof(u16) - 1)
            for index in units
            {
                field[index] = wide[index]
            }
        }

        fill(ref tnid.szInfoTitle[0], #sizeof(tnid.szInfoTitle), title)
        fill(ref tnid.szInfo[0], #sizeof(tnid.szInfo), message)
        catch Shell_NotifyIconW(NIM_MODIFY, ref tnid)
    }

    // Returns the visible Shell icon bounds for desktop input tests.
    internal mtd trayIconScreenRect(rect: *RECT)->bool
    {
        if not .trayIcon
        {
            return false
        }

        var identifier = NOTIFYICONIDENTIFIER{cbSize: cast(DWORD, #sizeof(NOTIFYICONIDENTIFIER)),
                                              hWnd: .hWnd,
                                              uID: TrayIconID}
        return Shell_NotifyIconGetRect(ref identifier, rect) == S_OK
    }

    // Reports whether the native notification-area registration succeeded.
    //
    // The icon can still be placed in the system's overflow area.
    mtd hasTrayIcon()->bool => .trayIcon != null

    // Removes the notification-area icon owned by this surface, if any.
    mtd removeTrayIcon()
    {
        if not .trayIcon
        {
            return
        }

        if .app.renderer.needsNativeWindow()
        {
            var tnid: NOTIFYICONDATAA
            tnid.cbSize = #sizeof(NOTIFYICONDATAA)
            tnid.hWnd   = .hWnd
            tnid.uID    = TrayIconID
            catch Shell_NotifyIconA(NIM_DELETE, ref tnid)
        }

        catch DestroyIcon(.trayIcon)
        .trayIcon = null
        .native.trayIconVersion4 = false
    }

    // Requests a close through the regular system-command event path.
    mtd requestClose()
    {
        if not .app.renderer.needsNativeWindow()
        {
            postSurfaceSysCommand(me, .Close)
            return
        }

        catch PostMessageW(.hWnd, WM_CLOSE, 0, 0)
    }

    // Requests minimization through the regular system-command event path.
    mtd requestMinimize()
    {
        if not .app.renderer.needsNativeWindow()
        {
            postSurfaceSysCommand(me, .Minimize)
            return
        }

        catch PostMessageW(.hWnd, WM_SYSCOMMAND, SC_MINIMIZE, 0)
    }

    // Requests maximization through the regular system-command event path.
    mtd requestMaximize()
    {
        if not .app.renderer.needsNativeWindow()
        {
            postSurfaceSysCommand(me, .Maximize)
            return
        }

        catch PostMessageW(.hWnd, WM_SYSCOMMAND, SC_MAXIMIZE, 0)
    }

    // Requests restoration through the regular system-command event path.
    mtd requestRestore()
    {
        if not .app.renderer.needsNativeWindow()
        {
            postSurfaceSysCommand(me, .Restore)
            return
        }

        catch PostMessageW(.hWnd, WM_SYSCOMMAND, SC_RESTORE, 0)
    }

    internal mtd applyNativeSurfaceFlags()
    {
        let shouldBeTopMost = .flags.has(.TopMost)
        let topMostChanged  = .topMost != shouldBeTopMost
        .topMost = shouldBeTopMost

        if not .app.renderer.needsNativeWindow() or not .hWnd
        {
            return
        }

        var exStyle = cast #bit (u64, GetWindowLongPtrA(.hWnd, GWL_EXSTYLE))
        if .flags & .ToolWindow
        {
            exStyle |= WS_EX_TOOLWINDOW
        }
        else
        {
            exStyle &= ~cast(u64, WS_EX_TOOLWINDOW)
        }

        if .flags & .TopMost
        {
            exStyle |= WS_EX_TOPMOST
        }
        else
        {
            exStyle &= ~cast(u64, WS_EX_TOPMOST)
        }

        if .flags.has(.NoActivate)
        {
            exStyle |= WS_EX_NOACTIVATE
        }
        else
        {
            exStyle &= ~cast(u64, WS_EX_NOACTIVATE)
        }

        SetWindowLongPtrA(.hWnd, GWL_EXSTYLE, cast #bit (LONG_PTR, exStyle))
        if topMostChanged
        {
            catch SetWindowPos(.hWnd, shouldBeTopMost ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)
        }

        .applyNativeDwmStyle()
    }

    // Sends a custom message to the surface created with `surfaceId`, possibly in another process, and returns whether it was found.
    //
    // The target surface view receives a [[Gui.SysUserEvent]] of kind `CustomMessage` carrying
    // `id` and `param`. The call waits until the message has been handled.
    func sendCustomMessage(surfaceId: string, id: u32, param: u64)->bool
    {
        let className = Utf16.toZeroTerminated("Swag.Gui.Surface")
        let property  = identityProperty(surfaceId)
        var hwnd: HWND
        for
        {
            hwnd = FindWindowExW(null, hwnd, className.buffer, null)
            if not hwnd
            {
                return false
            }

            if GetPropW(hwnd, property.buffer) != null
            {
                break
            }
        }

        discard SendMessageA(hwnd, WM_APP + id, 0, cast #bit (LPARAM, param))
        return true
    }

    // Returns the name of the window property that carries `surfaceId`, zero-terminated in UTF-16.
    //
    // A surface is found by its identity, not by its native title: the title is what the task bar
    // and the window switcher show, and follows [[Gui.Surface.setTitle]].
    internal func identityProperty(surfaceId: string)->Array!{u16} => Utf16.toZeroTerminated(Format.toString("Swag.Gui.Surface:%", surfaceId))

    // Gives the native window the title of the surface, or its identity while it has none.
    internal mtd applyNativeTitle()
    {
        if not .hWnd
        {
            return
        }

        let title = .wnd.name.text.isEmpty() ? Utf16.toZeroTerminated(.surfaceId) : Utf16.toZeroTerminated(.wnd.name.text)
        discard SetWindowTextW(.hWnd, title.buffer)
    }

    // Returns `pos` with its extent brought inside the surface size limits.
    //
    // The limits are logical and a placement rectangle is physical, so the comparison happens
    // through the surface scale.
    private mtd const clampToSizeLimits(pos: Math.Rectangle)->Math.Rectangle
    {
        var result = pos

        if .minSize.x > 0
        {
            result.width = Math.max(result.width, .minSize.x * .dpiScale)
        }

        if .minSize.y > 0
        {
            result.height = Math.max(result.height, .minSize.y * .dpiScale)
        }

        if .maxSize.x > 0
        {
            result.width = Math.min(result.width, .maxSize.x * .dpiScale)
        }

        if .maxSize.y > 0
        {
            result.height = Math.min(result.height, .maxSize.y * .dpiScale)
        }

        return result
    }

    // Sets the surface bounds in physical screen pixels, clamped to [[Gui.Surface.minSize]] and [[Gui.Surface.maxSize]].
    mtd setPosition(pos: Math.Rectangle)
    {
        let clampPos = .clampToSizeLimits(pos)
        .position = clampPos
        if not .app.renderer.needsNativeWindow()
        {
            .sendResizeEvent(clampPos.width, clampPos.height)
            return
        }

        // The rectangle is physical for its target monitor already; flag the move so
        // a DPI-boundary WM_DPICHANGED does not rescale it (see the handler).
        .inAppPlacement = true
        defer .inAppPlacement = false

        // Discard the previous client pixels, but let Windows invalidate the new
        // client area. Suppressing redraw here left the compositor presenting an
        // empty or stale framebuffer until another input message happened to paint.
        let flags = SWP_NOCOPYBITS | SWP_NOSENDCHANGING |
                    (.flags.has(.NoActivate) ? SWP_NOACTIVATE | SWP_NOZORDER : 0_u32)
        catch SetWindowPos(.hWnd, null, cast(s32, clampPos.x), cast(s32, clampPos.y), cast(s32, clampPos.width), cast(s32, clampPos.height), flags)
    }

    // Enables or disables placement above all non-topmost windows.
    mtd setTopMost(enabled = true)
    {
        if enabled
        {
            .flags.add(.TopMost)
        }
        else
        {
            .flags.remove(.TopMost)
        }

        .applyNativeSurfaceFlags()
    }

    // Returns whether the surface belongs to the topmost Z-order group.
    mtd const isTopMost()->bool => .topMost

    // Brings the surface to the front of its current Z-order group.
    mtd bringToFront()
    {
        if not .app.renderer.needsNativeWindow()
        {
            return
        }

        BringWindowToTop(.hWnd)
    }

    // Enables input for the surface.
    mtd enable()
    {
        if not .isDisabled
        {
            return
        }

        .isDisabled = false

        .invalidate()
        if not .app.renderer.needsNativeWindow()
        {
            return
        }

        EnableWindow(.hWnd, TRUE)
    }

    // Disables input for the surface.
    mtd disable()
    {
        if .isDisabled
        {
            return
        }

        .isDisabled = true
        .invalidate()
        if not .app.renderer.needsNativeWindow()
        {
            return
        }

        EnableWindow(.hWnd, FALSE)
    }

    // Changes the opacity used to present the whole surface.
    mtd setOpacity(opacity: f32)
    {
        let value = Math.saturate(opacity)
        if .opacity == value
        {
            return
        }

        .opacity = value
        if not .isHidden
        {
            .invalidate()
        }
    }

    // Shows the surface and emits its one-time initialization event when needed.
    //
    // A [[Gui.SurfaceFlags.Sheet]] arrives the way a floating surface does inside a window: it
    // fades in over its owner, without travel, unless motion is reduced.
    mtd show()
    {
        if not .isHidden
        {
            return
        }

        .isHidden = false
        if .flags.has(.Sheet) and not .app.isReducedMotion()
        {
            .opacity = 0
            var options: AnimationOptions
            options.duration = Time.Duration.fromSeconds(.wnd.themeMetrics().motion_PageSeconds)
            options.easing   = .EaseOut
            discard .app.animator.animateF32(.wnd,
                                             AnimationChannel.from("Gui.Surface.Opacity"),
                                             0,
                                             1,
                                             func(wnd, value) { wnd.surface?.setOpacity(value) },
                                             options,
                                             func|srf = me|(_) { srf.setOpacity(1) })
        }

        // First-show initialization stage. Runs while the window is still hidden,
        // so the application can perform slow setup (restoring state, loading
        // content, resizing the surface, ...). The window is only made visible
        // afterwards, once a first frame has been rendered.
        if not .isInitialized
        {
            .isInitialized = true
            .initializing  = true
            .wnd.view.sendStateEvent(.Init)
            .initializing = false
        }

        .wnd.settleStyles()
        .invalidate()
        .wnd.applyLayout(.size())

        // Paint before showing the window so font and glyph setup stays out of the transition.
        .paint()

        if not .app.renderer.needsNativeWindow()
        {
            let curFocus = .wnd.view.focusedWindow()
            if not curFocus or not .wnd.isAncestorOf(curFocus)
            {
                discard .restoreFocus()
            }

            .wnd.view.sendStateEvent(.Show)
            return
        }

        let activates = not .flags.has(.NoActivate)
        ShowWindow(.hWnd, activates ? SW_SHOW : SW_SHOWNOACTIVATE)
        .applyNativeDwmStyle()

        if activates
        {
            SetActiveWindow(.hWnd)
            .requestNativeFocus()
        }

        .wnd.view.sendStateEvent(.Show)
    }

    // Hides the surface without destroying it.
    mtd hide()
    {
        if .isHidden
        {
            return
        }

        .isHidden = true
        .endBorderResize(commit: false)

        if not .app.renderer.needsNativeWindow()
        {
            .wnd.view.sendStateEvent(.Hide)
            return
        }

        ShowWindow(.hWnd, SW_HIDE)
        .wnd.view.sendStateEvent(.Hide)
    }

    // Shows the surface maximized and preserves its current bounds for restoration.
    mtd showMaximized()
    {
        // The window messages the call dispatches move `.position`; restore to what it is now.
        .showMaximized(#copy .position)
    }

    // Shows the surface maximized, with `restoreTo` as the bounds a later restore returns to.
    //
    // A surface standing somewhere temporary cannot let its current rectangle become that: a
    // window leaving full screen for the maximized state it came from would otherwise remember
    // the whole monitor as the size to restore to.
    mtd showMaximized(restoreTo: Math.Rectangle)
    {
        if .isMaximized and not .isMinimized
        {
            return
        }

        if .isMaximized
        {
            .isMinimized = false
            if not .app.renderer.needsNativeWindow()
            {
                .invalidate()
                return
            }

            .applyNativeDwmStyle()
            .inDiscretePlacement = true
            defer .finishDiscretePlacement()
            .invalidate()
            ShowWindow(.hWnd, SW_SHOWMAXIMIZED)
            return
        }

        .isMaximized      = true
        .isMinimized      = false
        .restoredPosition = restoreTo
        if not .app.renderer.needsNativeWindow()
        {
            .invalidate()
            return
        }

        .applyNativeDwmStyle()
        .inDiscretePlacement = true
        defer .finishDiscretePlacement()
        .invalidate()

        // Maximize the current window first. Changing its normal rectangle while it is
        // still normal would move it there before USER32 applies the maximized state.
        ShowWindow(.hWnd, SW_SHOWMAXIMIZED)
        var placement = .nativePlacement(.restoredPosition, SW_SHOWMAXIMIZED)
        catch SetWindowPlacement(.hWnd, ref placement)
    }

    // Leaves a maximized or minimized state and places the surface, in one native transaction.
    //
    // Restoring first and placing afterwards publishes two geometry transactions, and the
    // compositor shows the window at its restored bounds in between. Entering full screen from a
    // maximized window is the case that exists, and that intermediate picture is what it looked
    // like. `pos` is in physical screen pixels and becomes the bounds a later restore uses.
    mtd showNormalAt(pos: Math.Rectangle)
    {
        let clampPos = .clampToSizeLimits(pos)
        .isMaximized = false
        .isMinimized = false
        .position    = clampPos

        if not .app.renderer.needsNativeWindow()
        {
            .sendResizeEvent(clampPos.width, clampPos.height)
            return
        }

        .applyNativeDwmStyle()

        // The rectangle is physical for its target monitor already; flag the move so
        // a DPI-boundary WM_DPICHANGED does not rescale it (see the handler).
        .inAppPlacement = true
        defer .inAppPlacement = false
        .inDiscretePlacement = true
        defer .finishDiscretePlacement()
        .invalidate()
        var placement = .nativePlacement(clampPos, .flags.has(.NoActivate) ? SW_SHOWNOACTIVATE : SW_SHOWNORMAL)
        catch SetWindowPlacement(.hWnd, ref placement)
    }

    // Restores a minimized or maximized surface to its normal bounds.
    mtd showNormal()
    {
        if not .isMaximized and not .isMinimized
        {
            return
        }

        // SW_RESTORE returns a minimized maximized HWND to maximized state. Explicit normal
        // placement is needed when the caller asks to leave both states at once.
        .showNormalAt(.restoredPosition)
    }

    // Shows the surface minimized.
    mtd showMinimized()
    {
        if .isMinimized
        {
            return
        }

        if not .isMaximized
        {
            .restoredPosition = .position
        }

        .isMinimized = true
        if not .app.renderer.needsNativeWindow()
        {
            .invalidate()
            return
        }

        ShowWindow(.hWnd, SW_SHOWMINIMIZED)
    }

    // Converts `pt` in place from physical screen pixels to logical surface coordinates.
    mtd screenToSurface(pt: *Math.Point)
    {
        if not .app.renderer.needsNativeWindow()
        {
            pt.x = (pt.x - .position.x) / .dpiScale
            pt.y = (pt.y - .position.y) / .dpiScale
            return
        }

        var wpt = POINT{cast(s32, pt.x), cast(s32, pt.y)}
        ScreenToClient(.hWnd, ref wpt)
        pt.x = wpt.x / .dpiScale
        pt.y = wpt.y / .dpiScale
    }

    // Converts `pt` in place from logical surface coordinates to physical screen pixels.
    mtd surfaceToScreen(pt: *Math.Point)
    {
        if not .app.renderer.needsNativeWindow()
        {
            pt.x = pt.x * .dpiScale + .position.x
            pt.y = pt.y * .dpiScale + .position.y
            return
        }

        var wpt = POINT{cast(s32, (pt.x * .dpiScale)), cast(s32, (pt.y * .dpiScale))}
        ClientToScreen(.hWnd, ref wpt)
        pt.x = wpt.x
        pt.y = wpt.y
    }
}
