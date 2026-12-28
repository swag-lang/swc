#global if #os == Swag.TargetOs.Linux
#global namespace Env

using Core.Math

private func validateX11Size(width, height: s32) fail
{
    if width <= 0 or height <= 0 or width > 65535 or height > 65535
    {
        fail Errors.BadParameterError{"X11 client dimensions must be between 1 and 65535 pixels"}
    }
}

private const MotifResize   = 2_u32
private const MotifMove     = 4_u32
private const MotifMinimize = 8_u32
private const MotifMaximize = 16_u32
private const MotifClose    = 32_u32

// Asks the window manager to keep the client area at `width` by `height` pixels.
private func setX11FixedSize(context: *LinuxDesktop.Context, window: u32, width, height: s32) fail
{
    // The first word selects the minimum and maximum sizes that follow at 5 and 7.
    var hints: [18]u32
    hints[0] = (1 << 4) | (1 << 5)
    hints[5], hints[7] = cast(u32, width)
    hints[6], hints[8] = cast(u32, height)
    try LinuxDesktop.setProperty(context, window, Linux.XCB_ATOM_WM_NORMAL_HINTS, Linux.XCB_ATOM_WM_SIZE_HINTS, 32, hints.count, hints)
}

private func releaseX11Window(window: *LinuxDesktop.WindowState)
{
    let context = unwrap window.context
    var link    = ref context.windows
    while deref link
    {
        let current = unwrap deref link
        if current == window
        {
            deref link = window.next
            break
        }

        link = ref current.next
    }

    if window.owner
    {
        window.owner.nativeHandle = null
    }

    if window.stopLoopOnClose
    {
        context.stopRequested = true
    }

    Linux.free(window)
}

internal func createWindowNative(result: *Window, options: WindowOptions) fail
{
    try validateX11Size(options.width, options.height)
    if not Utf8.isValid(cast([..] const u8, options.identifier)) or not Utf8.isValid(cast([..] const u8, options.title))
    {
        fail Errors.BadParameterError{"window identifier and title must contain valid UTF-8"}
    }

    if hasZeroByte(options.identifier)
    {
        fail Errors.BadParameterError{"window identifier contains a zero byte"}
    }

    if hasZeroByte(options.title)
    {
        fail Errors.BadParameterError{"window title contains a zero byte"}
    }

    if options.title.count > 65535 or options.identifier.count > 65535
    {
        fail Errors.BadParameterError{"X11 window title or identifier is too long"}
    }

    let context = try LinuxDesktop.ensure()
    try LinuxDesktop.requireUiThread(context)
    let connection = unwrap context.connection
    let allocation = Linux.calloc(1, #sizeof(LinuxDesktop.WindowState))
    if not allocation
    {
        try Errors.failLinuxError(Linux.ENOMEM)
    }

    let window = cast(*LinuxDesktop.WindowState, unwrap allocation)
    defer #fail Linux.free(window)
    window.context         = context
    window.stopLoopOnClose = options.stopLoopOnClose
    window.resizable       = options.flags.has(.Resizable)
    window.id              = context.xcb_generate_id(connection)
    window.drawable        = {context.connection, window.id, context.screen.root_visual, context.screenIndex}
    window.protocolsAtom   = try LinuxDesktop.atom(context, "WM_PROTOCOLS")
    window.deleteAtom      = try LinuxDesktop.atom(context, "WM_DELETE_WINDOW")
    let eventMask = Linux.XCB_EVENT_MASK_EXPOSURE | Linux.XCB_EVENT_MASK_STRUCTURE_NOTIFY |
                    Linux.XCB_EVENT_MASK_FOCUS_CHANGE | Linux.XCB_EVENT_MASK_POINTER_MOTION |
                    Linux.XCB_EVENT_MASK_BUTTON_PRESS | Linux.XCB_EVENT_MASK_BUTTON_RELEASE
    let values: [2]u32 = [context.screen.black_pixel, eventMask]
    try LinuxDesktop.check(context,
                           context.xcb_create_window_checked(connection,
                                                             context.screen.root_depth,
                                                             window.id,
                                                             context.screen.root,
                                                             0,
                                                             0,
                                                             cast(u16, options.width),
                                                             cast(u16, options.height),
                                                             0,
                                                             1,
                                                             context.screen.root_visual,
                                                             Linux.XCB_CW_BACK_PIXEL | Linux.XCB_CW_EVENT_MASK,
                                                             values))
    defer #fail LinuxDesktop.destroyWindow(context, window.id)
    try LinuxDesktop.setProperty(context, window.id, window.protocolsAtom, Linux.XCB_ATOM_ATOM, 32, 1, ref window.deleteAtom)
    let utf8  = try LinuxDesktop.atom(context, "UTF8_STRING")
    let name  = try LinuxDesktop.atom(context, "_NET_WM_NAME")
    let title = options.title
    try LinuxDesktop.setProperty(context, window.id, name, utf8, 8, title.count, title.buffer)
    try LinuxDesktop.setProperty(context, window.id, Linux.XCB_ATOM_WM_NAME, Linux.XCB_ATOM_STRING, 8, title.count, title.buffer)
    var className = Format.toString("%\0%\0", options.identifier, options.identifier)
    try LinuxDesktop.setProperty(context, window.id, Linux.XCB_ATOM_WM_CLASS, Linux.XCB_ATOM_STRING, 8, className.count, className.storage())
    if not window.resizable
    {
        try setX11FixedSize(context, window.id, options.width, options.height)
    }

    // The window manager reads the wanted controls from the hints of the Motif toolkit.
    var functions = MotifMove | MotifClose
    if options.flags.has(.Resizable)
    {
        functions |= MotifResize
    }

    if options.flags.has(.Minimizable)
    {
        functions |= MotifMinimize
    }

    if options.flags.has(.Maximizable)
    {
        functions |= MotifMaximize
    }

    let motif = try LinuxDesktop.atom(context, "_MOTIF_WM_HINTS")
    let motifHints: [5]u32 = [1, functions, 0, 0, 0]
    try LinuxDesktop.setProperty(context, window.id, motif, motif, 32, motifHints.count, motifHints)
    if not context.windows
    {
        context.stopRequested = false
    }

    window.owner        = result
    window.next         = context.windows
    context.windows     = window
    result.nativeHandle = window
}

impl Window
{
    private mtd x11State()->*LinuxDesktop.WindowState fail
    {
        if not .nativeHandle
        {
            fail Errors.BadParameterError{"window is closed"}
        }

        let window = cast #unconst (*LinuxDesktop.WindowState, .nativeHandle)
        try LinuxDesktop.requireUiThread(unwrap window.context)
        window.owner = me
        return window
    }

    internal mtd renderHandleNative()->maybe *const void
    {
        if not .nativeHandle
        {
            return null
        }

        let window = cast(*const LinuxDesktop.WindowState, .nativeHandle)
        return ref window.drawable
    }

    internal mtd rebindNative()
    {
        if .nativeHandle
        {
            let window  = cast #unconst (*LinuxDesktop.WindowState, .nativeHandle)
            let context = unwrap window.context
            Swag.assert(context.uiThread == Env.Process.currentThreadId())
            window.owner = me
        }
    }

    internal mtd closeNative() fail
    {
        let window  = try .x11State()
        let context = unwrap window.context

        // A dead connection or an externally destroyed window has already released
        // its server resource. Both still need local owner cleanup before scope exit.
        let connection = unwrap context.connection
        if context.xcb_connection_has_error(connection) == 0
        {
            let error = context.xcb_request_check(connection, context.xcb_destroy_window_checked(connection, window.id))
            if error
            {
                let code = error.error_code
                Linux.free(error)
                if code != 3 and context.xcb_connection_has_error(connection) == 0
                {
                    fail Swag.SystemError{"X11 window destruction failed", errorID: code}
                }
            }
        }

        releaseX11Window(window)
    }

    internal mtd requestPaintNative()
    {
        if not .isOpen()
        {
            return
        }

        let window = catch .x11State()
        {
            return
        }

        let context = unwrap window.context

        // ClearArea only exposes visible pixels. A smoke drawable outside the desktop
        // still needs an explicit paint request, and SendEvent always carries 32 bytes.
        var storage: Linux.xcb_generic_event_t
        let event = cast(*Linux.xcb_expose_event_t, cast(*void, ref storage))
        event.response_type = Linux.XCB_EXPOSE
        event.window        = window.id
        catch LinuxDesktop.check(context,
                                 context.xcb_send_event_checked(unwrap context.connection,
                                                                0,
                                                                window.id,
                                                                Linux.XCB_EVENT_MASK_EXPOSURE,
                                                                cast([*] const u8, ref storage)))
    }

    // Returns one: X11 logical coordinates are physical pixels in this backend.
    public mtd const dpiScale()->f32 => 1

    internal mtd setClientSizeNative(width, height: s32) fail
    {
        try validateX11Size(width, height)
        let window  = try .x11State()
        let context = unwrap window.context
        if not window.resizable
        {
            try setX11FixedSize(context, window.id, width, height)
        }

        try LinuxDesktop.configure(context,
                                   window.id,
                                   Linux.XCB_CONFIG_WINDOW_WIDTH | Linux.XCB_CONFIG_WINDOW_HEIGHT,
                                   [cast(u32, width), cast(u32, height)])
    }

    internal mtd clientSizeNative()->struct {width, height: s32} fail
    {
        let window  = try .x11State()
        let context = unwrap window.context
        var error: maybe *Linux.xcb_generic_error_t
        let reply   = context.xcb_get_geometry_reply(unwrap context.connection,
                                                     context.xcb_get_geometry(context.connection, window.id),
                                                     ref error)
        defer if error
        {
            Linux.free(error)
        }

        defer if reply
        {
            Linux.free(reply)
        }

        if error or not reply
        {
            fail Swag.SystemError{"cannot query X11 window geometry"}
        }

        return {cast(s32, reply.width), cast(s32, reply.height)}
    }

    internal mtd setPositionNative(x, y: s32) fail
    {
        let window  = try .x11State()
        let context = unwrap window.context

        // X11 top-level placement uses signed 16-bit physical coordinates.
        if x < -32768 or x > 32767 or y < -32768 or y > 32767
        {
            fail Errors.BadParameterError{"X11 window coordinates must be between -32768 and 32767 pixels"}
        }

        try LinuxDesktop.configure(context,
                                   window.id,
                                   Linux.XCB_CONFIG_WINDOW_X | Linux.XCB_CONFIG_WINDOW_Y,
                                   [cast #bit(u32, x), cast #bit(u32, y)])
    }

    internal mtd hideNative() fail
    {
        let window  = try .x11State()
        let context = unwrap window.context
        try LinuxDesktop.check(context, context.xcb_unmap_window_checked(unwrap context.connection, window.id))
    }

    internal mtd requestFocusNative() fail
    {
        let window  = try .x11State()
        let context = unwrap window.context

        // Revert to the parent when this window becomes unviewable; CurrentTime lets
        // the server order this explicit request after its most recent focus change.
        try LinuxDesktop.check(context, context.xcb_set_input_focus_checked(unwrap context.connection, 2, window.id, 0))
    }

    internal mtd showNative() fail
    {
        let window  = try .x11State()
        let context = unwrap window.context
        try LinuxDesktop.check(context, context.xcb_map_window_checked(unwrap context.connection, window.id))
    }

    internal mtd showOffScreenNative() fail
    {
        let {width, height} = try .clientSizeNative()
        if width > 32768 and height > 32768
        {
            fail Errors.BadParameterError{"X11 cannot place this client size entirely outside the root screen"}
        }

        let window     = try .x11State()
        let context    = unwrap window.context
        let connection = unwrap context.connection
        try LinuxDesktop.check(context, context.xcb_unmap_window_checked(connection, window.id))

        // Override-redirect prevents a window manager from moving or activating this drawable.
        let overrideRedirect: u32 = 1
        try LinuxDesktop.check(context, context.xcb_change_window_attributes_checked(connection, window.id, Linux.XCB_CW_OVERRIDE_REDIRECT, ref overrideRedirect))
        try LinuxDesktop.configure(context,
                                   window.id,
                                   Linux.XCB_CONFIG_WINDOW_X | Linux.XCB_CONFIG_WINDOW_Y,
                                   [cast #bit(u32, -32768_s32), cast #bit(u32, -32768_s32)])
        try .showNative()
    }
}

// Dispatches pending X11 window events on the window-owning thread.
//
// Returns false when a window with [[Core.Env.WindowOptions.stopLoopOnClose]] requests closing or is destroyed,
// or when the display is lost/unavailable. A request leaves the window owned unless
// its callback closes it. Callbacks may close or move their window. At most
// 4096 events are consumed per call, so continuously arriving input cannot starve frames.
public func processWindowMessages()->bool
{
    func dispatchPointer(owner: *Window, kind: u8, packet: *Linux.xcb_button_press_event_t)
    {
        let callback = owner.callbacks.onPointer
        if not callback
        {
            return
        }

        with var event: WindowPointerEvent
        {
            .x = packet.event_x
            .y = packet.event_y
        }

        if kind == Linux.XCB_MOTION_NOTIFY
        {
            event.kind = .Move
        }
        else if packet.detail >= 4 and packet.detail <= 7
        {
            // X11 encodes each wheel notch as a button press followed by a release.
            if kind == Linux.XCB_BUTTON_RELEASE
            {
                return
            }

            event.kind = .Wheel
            switch packet.detail
            {
            case 4: event.wheelY = 1
            case 5: event.wheelY = -1
            case 6: event.wheelX = -1
            case 7: event.wheelX = 1
            }
        }
        else
        {
            event.kind = kind == Linux.XCB_BUTTON_PRESS ? .ButtonDown : .ButtonUp
            switch packet.detail
            {
            case 1:  event.button = .Left
            case 2:  event.button = .Middle
            case 3:  event.button = .Right
            case 8:  event.button = .XButton1
            case 9:  event.button = .XButton2
            default: return
            }
        }

        callback(owner, event)
    }

    let context = catch LinuxDesktop.ensure() { return false }
    catch LinuxDesktop.requireUiThread(context) { return false }
    for _ in 4096
    {
        if context.stopRequested
        {
            return false
        }

        let event = context.xcb_poll_for_event(unwrap context.connection)
        if not event
        {
            return context.xcb_connection_has_error(context.connection) == 0
        }

        defer Linux.free(event)
        let kind = event.response_type & 0x7F
        var id: u32
        switch kind
        {
        case Linux.XCB_MOTION_NOTIFY, Linux.XCB_BUTTON_PRESS, Linux.XCB_BUTTON_RELEASE: id = cast(*Linux.xcb_button_press_event_t, cast(*void, event)).event
        case Linux.XCB_FOCUS_IN, Linux.XCB_FOCUS_OUT: id = cast(*Linux.xcb_focus_in_event_t, cast(*void, event)).event
        case Linux.XCB_EXPOSE:           id = cast(*Linux.xcb_expose_event_t, cast(*void, event)).window
        case Linux.XCB_DESTROY_NOTIFY:   id = cast(*Linux.xcb_destroy_notify_event_t, cast(*void, event)).window
        case Linux.XCB_CONFIGURE_NOTIFY: id = cast(*Linux.xcb_configure_notify_event_t, cast(*void, event)).window
        case Linux.XCB_CLIENT_MESSAGE:   id = cast(*Linux.xcb_client_message_event_t, cast(*void, event)).window
        default: continue
        }

        var window = context.windows
        while window and window.id != id
        {
            window = window.next
        }

        if not window or not window.owner
        {
            continue
        }

        let owner = window.owner
        switch kind
        {
        case Linux.XCB_MOTION_NOTIFY, Linux.XCB_BUTTON_PRESS, Linux.XCB_BUTTON_RELEASE:
            dispatchPointer(owner, kind, cast(*Linux.xcb_button_press_event_t, cast(*void, event)))

        case Linux.XCB_FOCUS_IN, Linux.XCB_FOCUS_OUT:
            let callback = owner.callbacks.onFocus
            if callback
            {
                callback(owner, kind == Linux.XCB_FOCUS_IN)
            }

        case Linux.XCB_EXPOSE:
            let paint    = cast(*Linux.xcb_expose_event_t, cast(*void, event))
            let callback = owner.callbacks.onPaint
            if paint.count == 0 and callback
            {
                callback(owner)
            }

        case Linux.XCB_DESTROY_NOTIFY:
            releaseX11Window(window)

        case Linux.XCB_CONFIGURE_NOTIFY:
            let resize   = cast(*Linux.xcb_configure_notify_event_t, cast(*void, event))
            let callback = owner.callbacks.onResize
            if callback
            {
                callback(owner, resize.width, resize.height)
            }

        case Linux.XCB_CLIENT_MESSAGE:
            let message = cast(*Linux.xcb_client_message_event_t, cast(*void, event))
            if message.format == 32 and
               message.type == window.protocolsAtom and
               message.data[0] == window.deleteAtom
            {
                let stop     = window.stopLoopOnClose
                let callback = owner.callbacks.onCloseRequest
                if callback
                {
                    callback(owner)
                }

                if stop
                {
                    return false
                }
            }
        }

        // The callback may have released window and owner; neither is used again.
    }

    return not context.stopRequested
}
