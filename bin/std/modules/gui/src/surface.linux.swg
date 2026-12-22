#global public
#global if #os == Swag.TargetOs.Linux

using Core, Pixel

// X11 resources owned by one GUI surface; the drawable borrows the GUI event connection.
#[Swag.Opaque]
#[Swag.NoCopy]
internal struct NativeSurface
{
    windowId:                 u32
    drawable:                 Env.XcbDrawable
    colormap:                 u32
    compose:                  maybe *void
    topMost:                  bool
    initializing:             bool
    geometryPending:          bool
    clientWidth:              u16
    clientHeight:             u16
    maximizationPendingUntil: u64
    dropTarget:               LinuxDrag.Target
    dropTargetActive:         bool
    trayWindow:               u32
    trayImage:                Image
    trayManager:              u32
}

internal func postLinuxSurfaceCommand(surface: *Surface, kind: SysCommandEvent.Kind)
{
    if surface.wnd.isPendingDestroy
    {
        return
    }

    let event = Event.create!{SysCommandEvent}()
    event.kind = kind
    surface.wnd.view.postEvent(event)
}

impl Surface
{
    internal func createNative(app: *Application, result: *Surface, x, y, width, height: s32, _: SurfaceFlags) fail
    {
        if width <= 0 or
           width > 65535 or
           height <= 0 or
           height > 65535 or
           x < -32768 or
           x > 32767 or
           y < -32768 or
           y > 32767
        {
            fail Errors.BadParameterError{"X11 GUI geometry is outside protocol limits"}
        }

        let context    = try LinuxDesktop.ensure()
        let connection = unwrap context.connection
        try LinuxDesktop.initializeKeyboard(context)
        let scale          = LinuxDesktop.preferences(context).scale
        let physicalWidth  = cast(s32, Math.round(width * scale))
        let physicalHeight = cast(s32, Math.round(height * scale))
        if physicalWidth > 65535 or physicalHeight > 65535
        {
            fail Errors.BadParameterError{"scaled X11 GUI geometry is outside protocol limits"}
        }

        var visual: u32
        var depths = context.xcb_screen_allowed_depths_iterator(unwrap context.screenPtr)
        while depths.rem > 0
        {
            let depth = unwrap depths.data
            if depth.depth == 32
            {
                var visuals = context.xcb_depth_visuals_iterator(depth)
                while visuals.rem > 0
                {
                    let item = unwrap visuals.data
                    if item._class == 4 and
                       item.red_mask == 0xFF0000 and
                       item.green_mask == 0xFF00 and
                       item.blue_mask == 0xFF
                    {
                        visual = item.visual_id
                        break
                    }

                    context.xcb_visualtype_next(ref visuals)
                }
            }

            if visual != 0
            {
                break
            }

            context.xcb_depth_next(ref depths)
        }

        if visual == 0
        {
            fail Swag.SystemError{"the X11 screen has no ARGB32 visual for GUI surfaces"}
        }

        result.colormap = context.xcb_generate_id(connection)
        try LinuxDesktop.check(context, context.xcb_create_colormap_checked(connection, 0, result.colormap, context.screen.root, visual))
        defer #fail
        {
            discard catch LinuxDesktop.check(context, context.xcb_free_colormap_checked(connection, result.colormap))
            result.colormap = 0
        }

        let id     = context.xcb_generate_id(connection)
        let events = Linux.XCB_EVENT_MASK_KEY_PRESS | Linux.XCB_EVENT_MASK_KEY_RELEASE |
                     Linux.XCB_EVENT_MASK_BUTTON_PRESS | Linux.XCB_EVENT_MASK_BUTTON_RELEASE |
                     Linux.XCB_EVENT_MASK_POINTER_MOTION | Linux.XCB_EVENT_MASK_EXPOSURE |
                     Linux.XCB_EVENT_MASK_STRUCTURE_NOTIFY | Linux.XCB_EVENT_MASK_FOCUS_CHANGE |
                     Linux.XCB_EVENT_MASK_PROPERTY_CHANGE
        let values: [4]u32 = [0, 0, events, result.colormap]
        try LinuxDesktop.check(context,
                               context.xcb_create_window_checked(connection,
                                                                 32,
                                                                 id,
                                                                 context.screen.root,
                                                                 cast(s16, x),
                                                                 cast(s16, y),
                                                                 cast(u16, physicalWidth),
                                                                 cast(u16, physicalHeight),
                                                                 0,
                                                                 1,
                                                                 visual,
                                                                 Linux.XCB_CW_BACK_PIXEL |
                                                                 Linux.XCB_CW_BORDER_PIXEL |
                                                                 Linux.XCB_CW_EVENT_MASK |
                                                                 Linux.XCB_CW_COLORMAP,
                                                                 values))
        result.windowId = id
        result.drawable = {context.connection, id, visual, context.screenIndex}
        defer #fail
        {
            discard catch LinuxDesktop.check(context, context.xcb_destroy_window_checked(connection, id))
            result.windowId = 0
            result.drawable = {}
        }

        result.compose = context.xkb_compose_state_new(unwrap context.composeTable, 0)
        if not result.compose
        {
            fail Swag.SystemError{"cannot create keyboard composition state"}
        }

        defer #fail
        {
            context.xkb_compose_state_unref(unwrap result.compose)
            result.compose = null
        }

        let protocols: [2]u32 = [try LinuxDesktop.atom(context, "WM_DELETE_WINDOW"), try LinuxDesktop.atom(context, "_NET_WM_PING")]
        try LinuxDesktop.property(context, id, try LinuxDesktop.atom(context, "WM_PROTOCOLS"), Linux.XCB_ATOM_ATOM, 32, 2, protocols)
        let motif: [5]u32 = [2, 0, 0, 0, 0]
        try LinuxDesktop.property(context, id, try LinuxDesktop.atom(context, "_MOTIF_WM_HINTS"), try LinuxDesktop.atom(context, "_MOTIF_WM_HINTS"), 32, 5, motif)
        let identity = result.surfaceId.toString()
        try LinuxDesktop.property(context, id, try LinuxDesktop.atom(context, "_SWAG_GUI_SURFACE"), try LinuxDesktop.atom(context, "UTF8_STRING"), 8, cast(u32, identity.count), identity.buffer)
        var className = String.from("swag")
        className += "\0Swag\0"
        try LinuxDesktop.property(context, id, Linux.XCB_ATOM_WM_CLASS, Linux.XCB_ATOM_STRING, 8, cast(u32, className.count), className.buffer)
        let process = cast(u32, Env.Process.currentProcessId())
        try LinuxDesktop.property(context, id, try LinuxDesktop.atom(context, "_NET_WM_PID"), Linux.XCB_ATOM_CARDINAL, 32, 1, ref process)
        if app.appIcon.isValid()
        {
            var icons: Array!{u32}
            for size in [32, 64]
            {
                let icon = app.appIcon.resized(size, size, .Bilinear)
                icons.add(cast(u32, size))
                icons.add(cast(u32, size))
                for row in size
                {
                    for column in size
                    {
                        icons.add(icon.pixelColor(column, row).argb)
                    }
                }
            }

            try LinuxDesktop.property(context, id, try LinuxDesktop.atom(context, "_NET_WM_ICON"), Linux.XCB_ATOM_CARDINAL, 32, cast(u32, icons.count), icons.buffer)
        }

        let owner = app.mainSurface
        if owner and owner.windowId != 0
        {
            try LinuxDesktop.property(context, id, 68, 33, 32, 1, ref owner.windowId)
        }

        result.position = {x, y, physicalWidth, physicalHeight}
        result.dpiScale = scale
        result.applyNativeSurfaceFlags()
        if context.cursors[context.currentCursor] != 0
        {
            let cursor = context.cursors[context.currentCursor]
            try LinuxDesktop.check(context, context.xcb_change_window_attributes_checked(connection, id, 1 << 14, ref cursor))
        }

        context.surfaces.add(result)
        result.registerDropTarget()
    }

    internal mtd destroyNative()
    {
        .destroyRendering()
        if .windowId == 0 and .colormap == 0
        {
            return
        }

        let context    = expect LinuxDesktop.ensure()
        let connection = unwrap context.connection
        if context.pointerCapture == me
        {
            .app.releaseMouse()
        }

        .revokeDropTarget()
        .removeTrayIcon()
        for surface, index in context.surfaces where surface == me
        {
            context.surfaces.removeAt(index)
            break
        }

        if .compose
        {
            context.xkb_compose_state_unref(.compose)
        }

        .compose = null
        if .windowId != 0
        {
            discard catch LinuxDesktop.check(context, context.xcb_destroy_window_checked(connection, .windowId))
        }

        if .colormap != 0
        {
            discard catch LinuxDesktop.check(context, context.xcb_free_colormap_checked(connection, .colormap))
        }

        .windowId = 0
        .colormap = 0
        .drawable = {}
    }

    // Returns the borrowed XCB drawable of a live native surface.
    //
    // The connection and window remain owned by the GUI thread. Fails for a closed or headless
    // surface. Do not destroy the window, disconnect the connection or consume its event queue.
    mtd const xcbDrawable()->Env.XcbDrawable fail
    {
        if .windowId == 0
        {
            fail Errors.BadParameterError{"surface has no native XCB drawable"}
        }

        discard try LinuxDesktop.ensure()
        return .drawable
    }

    internal mtd const nativeRenderHandle()->maybe *const void
    {
        return .windowId != 0 ? ref .drawable : null
    }

    internal mtd requestNativeFocus()
    {
        if .windowId == 0 or .isHidden or .isDisabled
        {
            return
        }

        let context    = expect LinuxDesktop.ensure()
        let connection = unwrap context.connection
        let manager    = expect LinuxDesktop.readProperty(context, context.screen.root, expect LinuxDesktop.atom(context, "_NET_SUPPORTING_WM_CHECK"))
        if manager.count >= 4
        {
            expect LinuxDesktop.send(context, .windowId, expect LinuxDesktop.atom(context, "_NET_ACTIVE_WINDOW"), [1, 0, 0, 0, 0])
            return
        }

        let attributes = context.xcb_get_window_attributes_reply(connection, context.xcb_get_window_attributes(connection, .windowId), null)
        if not attributes
        {
            return
        }

        let mapped = attributes.map_state == 2
        Linux.free(attributes)
        if mapped
        {
            expect LinuxDesktop.check(context, context.xcb_set_input_focus_checked(connection, 2, .windowId, 0))
        }

        LinuxDesktop.syncInputFocus(context, .app)
    }

    // The window manager applies opacity after EGL swaps.
    internal mtd frameOpacity()->f32 => 1

    // Reports whether the desktop shows nothing of this surface.
    internal mtd isOffDesktop()->bool => .isHidden

    internal mtd presentNativeTarget(target: *const Pixel.RenderTarget)->bool fail
    {
        return try .app.rendererOgl.blitRenderTargetToWindow(target, .rc.width, .rc.height)
    }

    internal mtd applyNativeTitle()
    {
        if .windowId == 0
        {
            return
        }

        let context = expect LinuxDesktop.ensure()
        let title   = .wnd.name.text.isEmpty() ? .surfaceId.toString() : .wnd.name.text.toString()
        expect LinuxDesktop.property(context,
                                     .windowId,
                                     expect LinuxDesktop.atom(context, "_NET_WM_NAME"),
                                     expect LinuxDesktop.atom(context, "UTF8_STRING"),
                                     8,
                                     cast(u32, title.count),
                                     title.buffer)
    }

    internal mtd applyNativeSurfaceFlags()
    {
        .topMost = .flags.has(.TopMost)
        if .windowId == 0
        {
            return
        }

        let context = expect LinuxDesktop.ensure()
        let kind    = expect LinuxDesktop.atom(context, .flags.has(.ToolWindow) ? "_NET_WM_WINDOW_TYPE_UTILITY" : "_NET_WM_WINDOW_TYPE_NORMAL")
        expect LinuxDesktop.property(context, .windowId, expect LinuxDesktop.atom(context, "_NET_WM_WINDOW_TYPE"), Linux.XCB_ATOM_ATOM, 32, 1, ref kind)
        .applyNativeSizeHints(context)
        .setNativeState("_NET_WM_STATE_ABOVE", .topMost)
    }

    private mtd applyNativeSizeHints(context: *LinuxDesktop.Context)
    {
        // The position was asked for (USPosition and PPosition), so a window manager puts the
        // surface there, a dialog over its owner, rather than wherever its own placement would.
        var hints: [18]u32
        hints[0] = (1 << 0) | (1 << 2) | (1 << 4) | (1 << 5)
        hints[1] = cast #bit(u32, cast(s32, .position.x))
        hints[2] = cast #bit(u32, cast(s32, .position.y))
        let fixed = not .flags.has(.Resizable)
        hints[5] = cast(u32, fixed ? .position.width : Math.max(1, .minSize.x * .dpiScale))
        hints[6] = cast(u32, fixed ? .position.height : Math.max(1, .minSize.y * .dpiScale))
        hints[7] = cast(u32, fixed ? .position.width : .maxSize.x > 0 ? .maxSize.x * .dpiScale : 65535)
        hints[8] = cast(u32, fixed ? .position.height : .maxSize.y > 0 ? .maxSize.y * .dpiScale : 65535)
        expect LinuxDesktop.property(context, .windowId, Linux.XCB_ATOM_WM_NORMAL_HINTS, Linux.XCB_ATOM_WM_SIZE_HINTS, 32, 18, hints)
    }

    private mtd setNativeState(name: string, enabled: bool, secondName: maybe string = null)
    {
        if .windowId == 0
        {
            return
        }

        let context       = expect LinuxDesktop.ensure()
        let stateProperty = expect LinuxDesktop.atom(context, "_NET_WM_STATE")
        let state         = expect LinuxDesktop.atom(context, name)
        let secondState   = secondName ? expect LinuxDesktop.atom(context, secondName) : 0
        if .isHidden
        {
            let bytes  = expect LinuxDesktop.readProperty(context, .windowId, stateProperty)
            var states: Array!{u32}
            let values = cast(maybe [*] const u32, bytes.buffer)
            for index in bytes.count / 4
            {
                let value = (unwrap values)[index]
                if value != state and value != secondState
                {
                    states.add(value)
                }
            }

            if enabled
            {
                states.add(state)
            }

            if enabled and secondState != 0
            {
                states.add(secondState)
            }

            expect LinuxDesktop.property(context, .windowId, stateProperty, Linux.XCB_ATOM_ATOM, 32, cast(u32, states.count), states.buffer)
        }
        else
        {
            expect LinuxDesktop.send(context, .windowId, stateProperty, [enabled ? 1_u32 : 0_u32, state, secondState, 1, 0])
        }
    }

    private mtd setMaximized(enabled: bool)
    {
        // The manager processes state changes asynchronously. Ignore its previous state
        // until it acknowledges this request or the request expires.
        if .windowId != 0 and (.isMaximized != enabled or .maximizationPendingUntil != 0)
        {
            .maximizationPendingUntil = Time.monotonicMicroseconds() + 1_000_000
        }

        .isMaximized = enabled
        .setNativeState("_NET_WM_STATE_MAXIMIZED_HORZ", enabled, "_NET_WM_STATE_MAXIMIZED_VERT")
    }

    private mtd const clampToSizeLimits(pos: Math.Rectangle)->Math.Rectangle
    {
        var result = pos
        result.width  = Math.max(result.width, Math.max(1, .minSize.x * .dpiScale))
        result.height = Math.max(result.height, Math.max(1, .minSize.y * .dpiScale))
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

    // Sets physical screen bounds, clamped to the surface size limits.
    mtd setPosition(pos: Math.Rectangle)
    {
        let next        = .clampToSizeLimits(pos)
        let sizeChanged = .position.width != next.width or .position.height != next.height
        if .rc.width != cast(s32, next.width) or .rc.height != cast(s32, next.height)
        {
            .presentedFrame = false
        }

        .position = next
        if .windowId != 0
        {
            let context    = expect LinuxDesktop.ensure()
            let connection = unwrap context.connection

            // A fixed-size surface may change its size programmatically. Tell the window
            // manager the new allowed size before sending the configure request.
            if sizeChanged and not .flags.has(.Resizable)
            {
                .applyNativeSizeHints(context)
            }

            Swag.assert(next.x >= -32768 and next.x <= 32767 and next.y >= -32768 and next.y <= 32767)
            Swag.assert(next.width <= 65535 and next.height <= 65535)
            let values: [4]u32 = [cast #bit(u32, cast(s32, next.x)), cast #bit(u32, cast(s32, next.y)), cast(u32, next.width), cast(u32, next.height)]
            expect LinuxDesktop.check(context,
                                      context.xcb_configure_window_checked(connection,
                                                                           .windowId,
                                                                           Linux.XCB_CONFIG_WINDOW_X |
                                                                           Linux.XCB_CONFIG_WINDOW_Y |
                                                                           Linux.XCB_CONFIG_WINDOW_WIDTH |
                                                                           Linux.XCB_CONFIG_WINDOW_HEIGHT,
                                                                           values))
        }

        .sendResizeEvent(next.width, next.height)
    }

    // Enables placement above ordinary windows, subject to the window manager's policy.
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

    // Reports the requested topmost state.
    mtd const isTopMost()->bool => .topMost

    // Raises this surface within its current native stacking group.
    mtd bringToFront()
    {
        if .windowId == 0
        {
            return
        }

        let context    = expect LinuxDesktop.ensure()
        let connection = unwrap context.connection
        let above: u32 = 0
        expect LinuxDesktop.check(context, context.xcb_configure_window_checked(connection, .windowId, 1 << 6, ref above))
        expect LinuxDesktop.send(context, .windowId, expect LinuxDesktop.atom(context, "_NET_ACTIVE_WINDOW"), [1, 0, 0, 0, 0])
    }

    // Enables input and repaints the surface without its modal tint.
    mtd enable()
    {
        if not .isDisabled
        {
            return
        }

        .isDisabled = false
        .invalidate()
    }

    // Disables input and repaints the surface with its modal tint.
    mtd disable()
    {
        if .isDisabled
        {
            return
        }

        .isDisabled = true
        .invalidate()
    }

    // Requests the composited opacity from zero through one.
    mtd setOpacity(opacity: f32)
    {
        let next = Math.saturate(opacity)
        if .opacity == next
        {
            return
        }

        .opacity = next
        if .windowId == 0
        {
            return
        }

        let context = expect LinuxDesktop.ensure()
        let value   = cast(u32, cast(f64, next) * 4294967295.0_f64)
        expect LinuxDesktop.property(context, .windowId, expect LinuxDesktop.atom(context, "_NET_WM_WINDOW_OPACITY"), Linux.XCB_ATOM_CARDINAL, 32, 1, ref value)
    }

    // Hides the surface without releasing its native or rendering resources.
    mtd hide()
    {
        if .isHidden
        {
            return
        }

        .isHidden = true
        if .windowId != 0
        {
            let context    = expect LinuxDesktop.ensure()
            let connection = unwrap context.connection
            expect LinuxDesktop.check(context, context.xcb_unmap_window_checked(connection, .windowId))
        }

        .wnd.view.sendStateEvent(.Hide)
    }

    // Requests closure through the surface's ordinary deferred close command.
    mtd requestClose() { postLinuxSurfaceCommand(me, .Close) }

    // Requests minimization through the surface's ordinary system-command route.
    mtd requestMinimize() { postLinuxSurfaceCommand(me, .Minimize) }

    // Requests maximization through the surface's ordinary system-command route.
    mtd requestMaximize() { postLinuxSurfaceCommand(me, .Maximize) }

    // Requests restoration through the surface's ordinary system-command route.
    mtd requestRestore() { postLinuxSurfaceCommand(me, .Restore) }

    // Shows a maximized surface and remembers its current normal placement.
    mtd showMaximized() { .showMaximized(#copy .position) }

    // Shows a maximized surface with an explicit placement to restore later.
    mtd showMaximized(restoreTo: Math.Rectangle)
    {
        if not .isMaximized
        {
            .restoredPosition = restoreTo
        }

        .restoreNativeMapping()
        .isMinimized = false
        .setMaximized(true)
        .show()
        .invalidate()
    }

    // Restores normal state and requests the supplied physical screen bounds.
    mtd showNormalAt(pos: Math.Rectangle)
    {
        .restoreNativeMapping()
        .isMinimized = false
        .setMaximized(false)
        .setPosition(pos)
        .show()
    }

    private mtd restoreNativeMapping()
    {
        if .windowId != 0 and .isMinimized and not .isHidden
        {
            let context = expect LinuxDesktop.ensure()
            expect LinuxDesktop.check(context, context.xcb_map_window_checked(unwrap context.connection, .windowId))
        }
    }

    // Restores the normal bounds saved before minimization or maximization.
    mtd showNormal()
    {
        if .isMaximized or .isMinimized
        {
            .showNormalAt(.restoredPosition)
        }
    }

    // Asks the window manager to iconify the surface.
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
        if .windowId != 0
        {
            let context = expect LinuxDesktop.ensure()
            expect LinuxDesktop.send(context, .windowId, expect LinuxDesktop.atom(context, "WM_CHANGE_STATE"), [3, 0, 0, 0, 0])
        }
    }

    // Converts physical desktop coordinates to logical client coordinates in place.
    mtd screenToSurface(point: *Math.Point)
    {
        if .windowId != 0
        {
            let context    = expect LinuxDesktop.ensure()
            let connection = unwrap context.connection
            let reply      = context.xcb_translate_coordinates_reply(connection,
                                                                     context.xcb_translate_coordinates(connection, context.screen.root, .windowId, cast(s16, point.x), cast(s16, point.y)),
                                                                     null)
            if not reply

            {
                expect LinuxDesktop.failNative(Linux.EIO)

                unreachable
            }

            defer Linux.free(reply)
            deref point = {cast(f32, reply.dst_x) / .dpiScale, cast(f32, reply.dst_y) / .dpiScale}
            return
        }

        deref point = {(point.x - .position.x) / .dpiScale, (point.y - .position.y) / .dpiScale}
    }

    // Converts logical client coordinates to physical desktop coordinates in place.
    mtd surfaceToScreen(point: *Math.Point)
    {
        if .windowId != 0
        {
            let context    = expect LinuxDesktop.ensure()
            let connection = unwrap context.connection
            let reply      = context.xcb_translate_coordinates_reply(connection,
                                                                     context.xcb_translate_coordinates(connection, .windowId, context.screen.root, cast(s16, point.x * .dpiScale), cast(s16, point.y * .dpiScale)),
                                                                     null)
            if not reply

            {
                expect LinuxDesktop.failNative(Linux.EIO)

                unreachable
            }

            defer Linux.free(reply)
            deref point = {reply.dst_x, reply.dst_y}
            return
        }

        deref point = {point.x * .dpiScale + .position.x, point.y * .dpiScale + .position.y}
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

        // Render the first complete frame into the back buffer *before* the window
        // becomes visible. Otherwise the compositor displays the still-empty (black)
        // GL surface, and the user sees a black flash until the first runFrame()
        // paint completes (which is slow on the first frame because of the lazy
        // font/glyph generation it triggers). Painting while still hidden means the
        // window appears already showing correct content.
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

        // The size limits and the place are set after creation, once the application knows
        // them: the window manager reads them again before the window appears.
        let context    = expect LinuxDesktop.ensure()
        let connection = unwrap context.connection
        .applyNativeSizeHints(context)
        expect LinuxDesktop.check(context, context.xcb_map_window_checked(connection, .windowId))

        .requestNativeFocus()

        .wnd.view.sendStateEvent(.Show)
    }
}

impl Surface
{
    internal mtd refreshNativeState()
    {
        if .windowId == 0
        {
            return
        }

        let context    = expect LinuxDesktop.ensure()
        let bytes      = catch LinuxDesktop.readProperty(context, .windowId, expect LinuxDesktop.atom(context, "_NET_WM_STATE")) { return; }
        let count      = bytes.count / 4
        let values     = cast(maybe [*] const u32, bytes.buffer)
        let horizontal = expect LinuxDesktop.atom(context, "_NET_WM_STATE_MAXIMIZED_HORZ")
        let vertical   = expect LinuxDesktop.atom(context, "_NET_WM_STATE_MAXIMIZED_VERT")
        let hidden     = expect LinuxDesktop.atom(context, "_NET_WM_STATE_HIDDEN")
        var hasHorizontal, hasVertical, minimized: bool
        for index in count
        {
            let value = (unwrap values)[index]
            hasHorizontal = hasHorizontal or value == horizontal
            hasVertical   = hasVertical or value == vertical
            minimized     = minimized or value == hidden
        }

        var maximized = hasHorizontal and hasVertical
        if .maximizationPendingUntil != 0
        {
            if maximized == .isMaximized
            {
                .maximizationPendingUntil = 0
            }
            else
            {
                maximized = .isMaximized
            }
        }

        if maximized != .isMaximized or minimized != .isMinimized
        {
            if maximized and not .isMaximized
            {
                .restoredPosition = .position
            }

            .isMaximized = maximized
            .isMinimized = minimized
            .invalidate()
        }
    }

    // Sends an application-defined message to a native surface identified by its creation id.
    //
    // Searches this X11 display, including windows reparented by a window manager. Returns false
    // when no matching surface exists or the server rejects the request.
    func sendCustomMessage(surfaceId: string, id: u32, param: u64)->bool
    {
        let context    = catch LinuxDesktop.ensure() { return false; }
        let connection = unwrap context.connection
        let identity   = catch LinuxDesktop.atom(context, "_SWAG_GUI_SURFACE") { return false; }
        let kind       = catch LinuxDesktop.atom(context, "_SWAG_GUI_MESSAGE") { return false; }
        var pending: Array!{u32}
        pending.add(context.screen.root)
        while not pending.isEmpty()
        {
            let window = pending.back()
            pending.removeBack()
            let property = catch LinuxDesktop.readProperty(context, window, identity) orelse {}
            if property.count == surfaceId.count and Utf8.compare(property.toSlice(), surfaceId) == 0
            {
                var event: Linux.xcb_client_message_event_t
                event.response_type = 33
                event.format        = 32
                event.window        = window
                event.type          = kind
                event.data          = [id, cast(u32, param & 0xFFFFFFFF), cast(u32, param >> 32), 0, 0]
                var outcome: Swag.Error
                catch LinuxDesktop.check(context, context.xcb_send_event_checked(connection, 0, window, 0, cast([*] const u8, ref event))) into outcome
                return outcome.value() == null
            }

            let reply = context.xcb_query_tree_reply(connection, context.xcb_query_tree(connection, window), null)
            if not reply
            {
                continue
            }

            defer Linux.free(reply)
            let children = context.xcb_query_tree_children(reply)
            for index in context.xcb_query_tree_children_length(reply)
            {
                pending.add(children[index])
            }
        }

        return false
    }

    // Publishes an XEmbed notification-area icon when this display has a system-tray manager.
    //
    // The image is owned until replacement or surface destruction. Without a tray manager,
    // a native surface or a valid image, nothing is published. Activation and context-menu
    // requests arrive through [[Gui.SysUserEvent]].
    mtd setTrayIcon(icon: Image, tip: maybe string = null)
    {
        if .windowId == 0 or not icon.isValid()
        {
            return
        }

        let context    = expect LinuxDesktop.ensure()
        let connection = unwrap context.connection
        let selection  = expect LinuxDesktop.atom(context, Format.toString("_NET_SYSTEM_TRAY_S%", context.screenIndex).toString())
        let owner      = context.xcb_get_selection_owner_reply(connection, context.xcb_get_selection_owner(connection, selection), null)
        if not owner
        {
            return
        }

        let manager = owner.owner
        Linux.free(owner)
        if manager == 0
        {
            return
        }

        .removeTrayIcon()
        let id = context.xcb_generate_id(connection)
        let values: [4]u32 = [0, 0, Linux.XCB_EVENT_MASK_BUTTON_PRESS |
                              Linux.XCB_EVENT_MASK_EXPOSURE |
                              Linux.XCB_EVENT_MASK_STRUCTURE_NOTIFY, .colormap]
        expect LinuxDesktop.check(context,
                                  context.xcb_create_window_checked(connection,
                                                                    32,
                                                                    id,
                                                                    context.screen.root,
                                                                    0,
                                                                    0,
                                                                    32,
                                                                    32,
                                                                    0,
                                                                    1,
                                                                    .drawable.visual,
                                                                    Linux.XCB_CW_BACK_PIXEL |
                                                                    Linux.XCB_CW_BORDER_PIXEL |
                                                                    Linux.XCB_CW_EVENT_MASK |
                                                                    Linux.XCB_CW_COLORMAP,
                                                                    values))
        .trayWindow  = id
        .trayManager = manager
        .trayImage   = icon
        let info: [2]u32 = [0, 1]
        let embed        = expect LinuxDesktop.atom(context, "_XEMBED_INFO")
        expect LinuxDesktop.property(context, id, embed, embed, 32, 2, info)
        if tip
        {
            expect LinuxDesktop.property(context,
                                         id,
                                         expect LinuxDesktop.atom(context, "_NET_WM_NAME"),
                                         expect LinuxDesktop.atom(context, "UTF8_STRING"),
                                         8,
                                         cast(u32, tip.count),
                                         tip.buffer)
        }

        var event: Linux.xcb_client_message_event_t
        event.response_type = 33
        event.format        = 32
        event.window        = manager
        event.type          = expect LinuxDesktop.atom(context, "_NET_SYSTEM_TRAY_OPCODE")
        event.data          = [0, 0, id, 0, 0]
        expect LinuxDesktop.check(context, context.xcb_send_event_checked(connection, 0, manager, 0, cast([*] const u8, ref event)))
    }

    // Reports whether this surface has an icon registered with the current XEmbed manager.
    //
    // Returns false when the desktop has no tray manager or its previous manager exited.
    mtd hasTrayIcon()->bool
    {
        if not .trayWindow
        {
            return false
        }

        let context   = catch LinuxDesktop.ensure() { return false }
        let selection = catch LinuxDesktop.atom(context, Format.toString("_NET_SYSTEM_TRAY_S%", context.screenIndex))
        {
            return false
        }

        let connection = unwrap context.connection
        let owner      = context.xcb_get_selection_owner_reply(connection,
                                                               context.xcb_get_selection_owner(connection, selection),
                                                               null)
        if not owner
        {
            return false
        }

        defer Linux.free(owner)
        return owner.owner != 0 and owner.owner == .trayManager
    }

    internal mtd paintTrayIcon()
    {
        if .trayWindow == 0 or not .trayImage.isValid() or not .hasTrayIcon()
        {
            return
        }

        let context    = expect LinuxDesktop.ensure()
        let connection = unwrap context.connection
        let geometry   = context.xcb_get_geometry_reply(connection, context.xcb_get_geometry(connection, .trayWindow), null)
        if not geometry
        {
            return
        }

        let width  = geometry.width
        let height = geometry.height
        Linux.free(geometry)
        if width == 0 or height == 0 or width > 512 or height > 512
        {
            return
        }

        var pixels: Array!{u8}
        let order = context.xcb_get_setup(connection).image_byte_order
        for y in height
        {
            for x in width
            {
                let color = .trayImage.pixelColor(cast(s32, x) * .trayImage.width / width, cast(s32, y) * .trayImage.height / height)
                let alpha = cast(u32, color.a)
                let pixel = (alpha << 24) | (cast(u32, color.r) * alpha / 255 << 16) |
                            (cast(u32, color.g) * alpha / 255 << 8) | (cast(u32, color.b) * alpha / 255)
                for byte in 4
                {
                    pixels.add(cast(u8, (pixel >> (order == 0 ? byte * 8 : (3 - byte) * 8)) & 255))
                }
            }
        }

        let gc = context.xcb_generate_id(connection)
        expect LinuxDesktop.check(context, context.xcb_create_gc_checked(connection, gc, .trayWindow, 0, null))
        defer discard catch LinuxDesktop.check(context, context.xcb_free_gc_checked(connection, gc))
        expect LinuxDesktop.check(context,
                                  context.xcb_put_image_checked(connection,
                                                                2,
                                                                .trayWindow,
                                                                gc,
                                                                width,
                                                                height,
                                                                0,
                                                                0,
                                                                0,
                                                                32,
                                                                cast(u32, pixels.count),
                                                                unwrap pixels.buffer))
    }

    // Shows a short notification from the notification-area icon of this surface.
    //
    // The XEmbed tray protocol leaves its balloon messages to the tray manager, and few show
    // them: nothing is shown on this platform yet.
    mtd showTrayMessage(title, message: string)
    {
        discard title, message
    }

    // Removes the notification-area icon owned by this surface.
    mtd removeTrayIcon()
    {
        if .trayWindow == 0
        {
            return
        }

        let context = expect LinuxDesktop.ensure()

        // A departed tray manager can already have destroyed its embedded client window.
        discard catch LinuxDesktop.check(context, context.xcb_destroy_window_checked(unwrap context.connection, .trayWindow))
        .trayWindow  = 0
        .trayManager = 0
        .trayImage   = {}
    }
}

impl Surface
{
    internal mtd queueNativeGeometry(width, height: u16)
    {
        .clientWidth     = width
        .clientHeight    = height
        .geometryPending = true
    }

    internal mtd applyPendingNativeGeometry()
    {
        if .windowId == 0
        {
            return
        }

        if .maximizationPendingUntil != 0 and Time.monotonicMicroseconds() >= .maximizationPendingUntil
        {
            .maximizationPendingUntil = 0
            .refreshNativeState()
        }

        if not .geometryPending
        {
            return
        }

        .geometryPending = false

        var origin: Math.Point
        .surfaceToScreen(ref origin)
        .position.x = origin.x
        .position.y = origin.y
        if .rc.width != .clientWidth or .rc.height != .clientHeight
        {
            .presentedFrame = false
            .sendResizeEvent(cast(f32, .clientWidth), cast(f32, .clientHeight))
        }
    }
}

impl Surface
{
    internal mtd acceptNativeScale(scale: f32)
    {
        if .dpiScale == scale
        {
            return
        }

        let ratio  = scale / .dpiScale
        var bounds = .position
        bounds.width  = Math.round(bounds.width * ratio)
        bounds.height = Math.round(bounds.height * ratio)
        .setDpiScaleRaw(scale)
        .setPosition(bounds)
        .applyNativeSurfaceFlags()
    }
}
