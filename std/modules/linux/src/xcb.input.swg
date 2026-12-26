#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Core X11 input-event layouts from xcb/xproto.h. Coordinates are signed client or root
// pixels; timestamps and state masks retain their native protocol meanings. Events returned
// by xcb_poll_for_event borrow their allocation until libc free; the high response bit marks
// SendEvent delivery. These declarations do not load an X11 library or connect to a display.

const XCB_KEY_PRESS      = 2_u8      // Key press event opcode.
const XCB_KEY_RELEASE    = 3_u8      // Key release event opcode.
const XCB_BUTTON_PRESS   = 4_u8      // Pointer button press event opcode.
const XCB_BUTTON_RELEASE = 5_u8      // Pointer button release event opcode.
const XCB_MOTION_NOTIFY  = 6_u8      // Pointer motion event opcode.
const XCB_ENTER_NOTIFY   = 7_u8      // Pointer crossing into a window event opcode.
const XCB_LEAVE_NOTIFY   = 8_u8      // Pointer crossing out of a window event opcode.
const XCB_FOCUS_IN       = 9_u8      // Input focus gained event opcode.
const XCB_FOCUS_OUT      = 10_u8     // Input focus lost event opcode.

const XCB_EVENT_MASK_KEY_PRESS      = 1_u32           // Native event-selection bit.
const XCB_EVENT_MASK_KEY_RELEASE    = 2_u32           // Native event-selection bit.
const XCB_EVENT_MASK_BUTTON_PRESS   = 4_u32           // Native event-selection bit.
const XCB_EVENT_MASK_BUTTON_RELEASE = 8_u32           // Native event-selection bit.
const XCB_EVENT_MASK_ENTER_WINDOW   = 16_u32          // Native event-selection bit.
const XCB_EVENT_MASK_LEAVE_WINDOW   = 32_u32          // Native event-selection bit.
const XCB_EVENT_MASK_POINTER_MOTION = 64_u32          // Native event-selection bit.
const XCB_EVENT_MASK_FOCUS_CHANGE   = 2097152_u32     // Native event-selection bit.

const XCB_MOD_MASK_SHIFT   = 1_u16        // Shift bit of a key and button state.
const XCB_MOD_MASK_LOCK    = 2_u16        // Caps Lock bit of a key and button state.
const XCB_MOD_MASK_CONTROL = 4_u16        // Control bit of a key and button state.
const XCB_MOD_MASK_1       = 8_u16        // First extra modifier bit, usually Alt.
const XCB_BUTTON_MASK_1    = 256_u16      // Left pointer button bit of a key and button state.
const XCB_BUTTON_MASK_2    = 512_u16      // Middle pointer button bit of a key and button state.
const XCB_BUTTON_MASK_3    = 1024_u16     // Right pointer button bit of a key and button state.

const XCB_EXPOSE           = 12_u8     // Window contents need painting event opcode.
const XCB_DESTROY_NOTIFY   = 17_u8     // Window destroyed event opcode.
const XCB_CONFIGURE_NOTIFY = 22_u8     // Window size or position changed event opcode.
const XCB_MAPPING_NOTIFY   = 34_u8     // Keyboard mapping changed event opcode.

const XCB_EVENT_MASK_EXPOSURE         = 32768_u32       // Native event-selection bit.
const XCB_EVENT_MASK_STRUCTURE_NOTIFY = 131072_u32      // Native event-selection bit.
const XCB_EVENT_MASK_PROPERTY_CHANGE  = 4194304_u32     // Native event-selection bit.

// Fields of the value list that creates a window or changes its attributes. The values follow the
// order of these bits.

const XCB_CW_BACK_PIXEL        = 2_u32        // Background pixel value.
const XCB_CW_BORDER_PIXEL      = 8_u32        // Border pixel value.
const XCB_CW_OVERRIDE_REDIRECT = 512_u32      // Whether the window escapes the window manager.
const XCB_CW_EVENT_MASK        = 2048_u32     // Selected events.
const XCB_CW_COLORMAP          = 8192_u32     // Colormap identifier.

// Fields of the value list that configures a window. The values follow the order of these bits.

const XCB_CONFIG_WINDOW_X      = 1_u16     // Horizontal position.
const XCB_CONFIG_WINDOW_Y      = 2_u16     // Vertical position.
const XCB_CONFIG_WINDOW_WIDTH  = 4_u16     // Width without the border.
const XCB_CONFIG_WINDOW_HEIGHT = 8_u16     // Height without the border.

// Predefined atoms, valid on every display without a query.

const XCB_ATOM_ATOM            = 4_u32      // Type of a list of atoms.
const XCB_ATOM_CARDINAL        = 6_u32      // Type of a list of unsigned integers.
const XCB_ATOM_STRING          = 31_u32     // Type of Latin-1 text.
const XCB_ATOM_WINDOW          = 33_u32     // Type of a list of window identifiers.
const XCB_ATOM_WM_NAME         = 39_u32     // Property holding the window title.
const XCB_ATOM_WM_NORMAL_HINTS = 40_u32     // Property holding the size limits of a window.
const XCB_ATOM_WM_SIZE_HINTS   = 41_u32     // Type of the size limits of a window.
const XCB_ATOM_WM_CLASS        = 67_u32     // Property naming the application of a window.

// Native key press event packet.
struct xcb_key_press_event_t
{
    public
    {
        response_type: u8      // Event opcode, with the SendEvent bit when synthetic.
        detail:        u8      // Native keycode, button number, or notification detail.
        sequence:      u16     // Low 16 bits of the last processed request sequence.
        time:          u32     // Native X11 timestamp in milliseconds.
        root:          u32     // Root window identifier.
        event:         u32     // Destination window identifier.
        child:         u32     // Child containing the pointer, or zero.
        root_x:        s16     // Pointer X coordinate relative to the root.
        root_y:        s16     // Pointer Y coordinate relative to the root.
        event_x:       s16     // Pointer X coordinate relative to the destination.
        event_y:       s16     // Pointer Y coordinate relative to the destination.
        state:         u16     // Native modifier and button mask before this event.
        same_screen:   u8      // Nonzero when the source and destination share a screen.
        pad0:          u8      // Protocol padding.
    }
}

// Native button press event packet.
struct xcb_button_press_event_t
{
    public
    {
        response_type: u8      // Event opcode, with the SendEvent bit when synthetic.
        detail:        u8      // Native keycode, button number, or notification detail.
        sequence:      u16     // Low 16 bits of the last processed request sequence.
        time:          u32     // Native X11 timestamp in milliseconds.
        root:          u32     // Root window identifier.
        event:         u32     // Destination window identifier.
        child:         u32     // Child containing the pointer, or zero.
        root_x:        s16     // Pointer X coordinate relative to the root.
        root_y:        s16     // Pointer Y coordinate relative to the root.
        event_x:       s16     // Pointer X coordinate relative to the destination.
        event_y:       s16     // Pointer Y coordinate relative to the destination.
        state:         u16     // Native modifier and button mask before this event.
        same_screen:   u8      // Nonzero when the source and destination share a screen.
        pad0:          u8      // Protocol padding.
    }
}

// Native motion notify event packet.
struct xcb_motion_notify_event_t
{
    public
    {
        response_type: u8      // Event opcode, with the SendEvent bit when synthetic.
        detail:        u8      // Native keycode, button number, or notification detail.
        sequence:      u16     // Low 16 bits of the last processed request sequence.
        time:          u32     // Native X11 timestamp in milliseconds.
        root:          u32     // Root window identifier.
        event:         u32     // Destination window identifier.
        child:         u32     // Child containing the pointer, or zero.
        root_x:        s16     // Pointer X coordinate relative to the root.
        root_y:        s16     // Pointer Y coordinate relative to the root.
        event_x:       s16     // Pointer X coordinate relative to the destination.
        event_y:       s16     // Pointer Y coordinate relative to the destination.
        state:         u16     // Native modifier and button mask before this event.
        same_screen:   u8      // Nonzero when the source and destination share a screen.
        pad0:          u8      // Protocol padding.
    }
}

// Native enter notify event packet.
struct xcb_enter_notify_event_t
{
    public
    {
        response_type:     u8      // Event opcode, with the SendEvent bit when synthetic.
        detail:            u8      // Native keycode, button number, or notification detail.
        sequence:          u16     // Low 16 bits of the last processed request sequence.
        time:              u32     // Native X11 timestamp in milliseconds.
        root:              u32     // Root window identifier.
        event:             u32     // Destination window identifier.
        child:             u32     // Child containing the pointer, or zero.
        root_x:            s16     // Pointer X coordinate relative to the root.
        root_y:            s16     // Pointer Y coordinate relative to the root.
        event_x:           s16     // Pointer X coordinate relative to the destination.
        event_y:           s16     // Pointer Y coordinate relative to the destination.
        state:             u16     // Native modifier and button mask before this event.
        mode:              u8      // Native crossing notification mode.
        same_screen_focus: u8      // Native same-screen and focus flag bits.
    }
}

// Native focus in event packet.
struct xcb_focus_in_event_t
{
    public
    {
        response_type: u8        // Event opcode, with the SendEvent bit when synthetic.
        detail:        u8        // Native keycode, button number, or notification detail.
        sequence:      u16       // Low 16 bits of the last processed request sequence.
        event:         u32       // Destination window identifier.
        mode:          u8        // Native focus notification mode.
        pad0:          [3]u8     // Protocol padding.
    }
}

// Shares the native key press packet layout.
alias xcb_key_release_event_t = xcb_key_press_event_t

// Shares the native button press packet layout.
alias xcb_button_release_event_t = xcb_button_press_event_t

// Shares the native enter notify packet layout.
alias xcb_leave_notify_event_t = xcb_enter_notify_event_t

// Shares the native focus in packet layout.
alias xcb_focus_out_event_t = xcb_focus_in_event_t

// Cookie for a request to read the native input focus.
alias xcb_get_input_focus_cookie_t = xcb_void_cookie_t

// Reply carrying the current native input focus.
struct xcb_get_input_focus_reply_t
{
    public
    {
        response_type: u8
        revert_to:     u8
        sequence:      u16
        length:        u32
        focus:         u32
    }
}

// Sends a request to read native input focus.
#[Swag.CallingConvention(.C)]
alias xcb_get_input_focus_fn = func(*void)->xcb_get_input_focus_cookie_t

// Returns the input-focus reply, which the caller releases with libc free.
#[Swag.CallingConvention(.C)]
alias xcb_get_input_focus_reply_fn = func(*void, xcb_get_input_focus_cookie_t, maybe *maybe *xcb_generic_error_t)->maybe *xcb_get_input_focus_reply_t

// Sets native input focus on a viewable window, None or PointerRoot.
//
// Check the returned cookie with xcb_request_check.
#[Swag.CallingConvention(.C)]
alias xcb_set_input_focus_checked_fn = func(*void, u8, u32, u32)->xcb_void_cookie_t
