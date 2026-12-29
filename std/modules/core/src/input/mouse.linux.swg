#global if #os == Swag.TargetOs.Linux
#global namespace Input
#global #[Swag.StrictSafety]

// Returns the cursor in physical X11 desktop pixels, or zero without an available display.
public func mousePosition()->Math.Point
{
    let context    = catch LinuxDesktop.ensure() { return {} }
    let connection = unwrap context.connection
    var reply: maybe *Linux.xcb_query_pointer_reply_t
    #[Swag.Trusted("The display is open while the program runs, and the library reads only what the request says")]
    {
        reply = context.xcb_query_pointer_reply(connection, context.xcb_query_pointer(connection, context.screen.root), null)
    }

    if not reply
    {
        return {}
    }

    defer
    {
        #[Swag.Trusted("The server library gave this reply, and nothing uses it after this scope")]
        {
            Linux.free(reply)
        }
    }

    if not reply.same_screen
    {
        return {}
    }

    return {cast(f32, reply.root_x), cast(f32, reply.root_y)}
}

// Moves the cursor in X11 desktop pixels; unavailable displays and out-of-range coordinates do nothing.
//
// Core X11 pointer coordinates must fit signed 16-bit integers.
public func setMousePosition(x, y: s32)
{
    if x < -32768 or x > 32767 or y < -32768 or y > 32767
    {
        return
    }

    let context = catch LinuxDesktop.ensure()
    {
        return
    }
    let root    = context.screen.root
    var request: Linux.xcb_void_cookie_t
    #[Swag.Trusted("The display is open while the program runs, and the library reads only what the request says")]
    {
        request = context.xcb_warp_pointer_checked(unwrap context.connection, 0, root, 0, 0, 0, 0, cast(s16, x), cast(s16, y))
    }

    catch LinuxDesktop.check(context, request)
}

// Shows or hides the cursor on the selected X11 screen.
//
// Calls share a process-wide visibility counter, initially zero. Each show increments it and
// each hide decrements it; the cursor is hidden while the counter is negative. XFixes 4 and
// libxcb-xfixes.so.0 are optional: unavailable displays, extensions and rejected requests do
// nothing. Other X11 clients may also hide the cursor. Module shutdown releases Core's hide.
public func showMouseCursor(show: bool)
{
    catch LinuxDesktop.setCursorVisibility(show)
}
