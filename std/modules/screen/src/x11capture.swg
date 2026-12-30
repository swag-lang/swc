#global #[Swag.StrictSafety]

#global if #os == Swag.TargetOs.Linux
#global public

using Core, Pixel

// Scales a contiguous X11 TrueColor channel to an opaque 8-bit component.
internal func x11Channel(pixel, mask: u32)->u8
{
    var shifted = pixel & mask
    var maximum = mask
    while maximum & 1 == 0
    {
        maximum >>= 1
        shifted >>= 1
    }

    return cast(u8, (cast(u64, shifted) * 255 + maximum / 2) / maximum)
}

#[Swag.Inline]
internal func x11Pixel(source: [..] const u8, offset: u64, byteCount, imageByteOrder: u32)->u32
{
    var pixel: u32
    for component in byteCount
    {
        let shift = imageByteOrder == 0 ? component * 8 : (byteCount - component - 1) * 8
        pixel |= cast(u32, source[offset + component]) << shift
    }

    return pixel
}

// How the X server lays out the pixels of one image reply.
private struct X11PixelLayout
{
    stride:     u64     // Bytes from one row to the next.
    pixelBytes: u32
    byteOrder:  u32     // Zero when the least significant byte comes first.
    redMask:    u32
    greenMask:  u32
    blueMask:   u32
}

// The dimensions of the image that a conversion writes.
private struct X11CopySize
{
    width:        u64
    height:       u64
    outputStride: u64
}

impl X11PixelLayout
{
    // Returns whether a pixel already holds its B, G and R bytes in BGRA order.
    private mtd const isBgrx()->bool
    {
        return .pixelBytes == 4 and
               .byteOrder == 0 and
               .blueMask == 0x000000FF and
               .greenMask == 0x0000FF00 and
               .redMask == 0x00FF0000
    }

    // Converts one row of pixels to opaque BGRA. `output` holds four bytes for each pixel.
    #[Swag.Inline]
    private mtd const copyRow(input: [..] const u8, output: [..] u8, isBgrx: bool)
    {
        if isBgrx
        {
            copyX11BgraRow(input, output, Math.Simd.splat(0xFF000000_u32))
            return
        }

        for column in output.count / 4
        {
            let pixel       = x11Pixel(input, column * .pixelBytes, .pixelBytes, .byteOrder)
            let destination = output[column * 4 until column * 4 + 4]
            destination[0] = x11Channel(pixel, .blueMask)
            destination[1] = x11Channel(pixel, .greenMask)
            destination[2] = x11Channel(pixel, .redMask)
            destination[3] = 255
        }
    }

    // Converts the band of rows that a lane of the output has.
    private mtd const copyBand(source: [..] const u8, rows: [..] u8, first, width, height, outputStride: u64)
    {
        let isBgrx   = .isBgrx()
        let inputRow = width * .pixelBytes
        for row in rows.count / outputStride
        {
            let start = (height - first - row - 1) * .stride
            .copyRow(source[start until start + inputRow], rows[row * outputStride until row * outputStride + width * 4], isBgrx)
        }
    }

    // Converts the top-down rows of `source` to the bottom-up BGRA rows of `target`.
    internal mtd const copyTo(target: *Image, source: [..] const u8)
    {
        let width        = cast(u64, target.width)
        let height       = cast(u64, target.height)
        let outputStride = cast(u64, target.rowStride)
        // Each band reads and writes disjoint rows; a single one stays on this thread.
        let bands = width >= 3840 and height >= 2160 ? 8_u64 : 1_u64
        var lanes = Swag.lanesOf(target.pixels.toSlice()[until outputStride * height], outputStride, bands)
        var size  = X11CopySize{width, height, outputStride}
        let shape = ref size
        parallel for |me, source, lanes, shape| band in lanes.count()
        {
            me.copyBand(source, lanes[band], lanes.firstRow(band), shape.width, shape.height, shape.outputStride)
        }
    }
}

#[Swag.Inline]
private func copyX11BgraRow(input: [..] const u8, output: [..] u8, opaque: Math.Simd.U32x4)
{
    let width = output.count / 4
    for group in width / 4
    {
        let offset = group * 16
        let pixels = Slice.loadAt!{Math.Simd.U32x4}(input, offset)
        Slice.storeAt(output, offset, pixels | opaque)
    }

    for pixel in width % 4
    {
        let offset = (width / 4 * 4 + pixel) * 4
        Slice.copy(output[offset until offset + 3], input[offset until offset + 3])
        output[offset + 3] = 255
    }
}

// One server reply, and the pixels that it announces. Pixels in the shared segment stay valid until
// the segment receives another image, the others until the reply is freed.
#[Swag.NoCopy]
private struct X11Pixels
{
    #[Swag.Owns]
    reply:     maybe *Linux.xcb_get_image_reply_t
    byteCount: u64
    shared:    bool     // The pixels are in the shared segment, not behind the reply.
}

impl X11Pixels
{
    mtd opDrop()
    {
        x11Free(.reply)
        .reply = null
    }
}

// Releases what libxcb answered. Each caller frees an answer that it alone holds, once.
#[Swag.Trusted("libxcb allocates its replies and errors with malloc, and the caller does not use this one afterwards")]
private func x11Free(answer: maybe *void)
{
    Linux.free(answer)
}

// XFixes request headers are filled by xcb_send_request. The remaining words
// are the protocol payload; both requests fit in one iovec.
private struct XfixesVersionRequest
{
    header: u32
    major:  u32
    minor:  u32
}

private struct XfixesCursorRequest
{
    header: u32
}

// The extensions that the capture drives itself.
private enum X11Extension
{
    Shm
    Fixes
}

// The GetImage format that packs each pixel in one unit, as opposed to one bit per plane.
private const ZPixmap = 2_u8

#assert(#sizeof(XfixesVersionRequest) == 12)
#assert(#sizeof(XfixesCursorRequest) == 4)

// Owns an independent X11 connection for desktop capture and best-effort window queries.
// The GUI event queue remains owned by Gui; capture never consumes its events.
#[Swag.NoDoc, Swag.NoCopy]
struct X11Capture
{
    library:              maybe *void
    fixesExtension:       Linux.xcb_extension_t
    fixesReady:           bool
    shmExtension:         Linux.xcb_extension_t
    shmData:              maybe *void
    shmSize:              u64
    shmSegment:           u32
    shmDisabled:          bool
    connection:           maybe *void
    screen:               Linux.xcb_screen_t
    screenNumber:         s32                        // Which screen of the setup the capture reads.
    late roots:           Linux.xcb_setup_roots_iterator_fn
    late nextScreen:      Linux.xcb_screen_next_fn
    #[Swag.View]
    setup:                maybe *const Linux.xcb_setup_t     // Owned by the connection.
    late disconnect:      Linux.xcb_disconnect_fn
    late getGeometry:     Linux.xcb_get_geometry_fn
    late geometryReply:   Linux.xcb_get_geometry_reply_fn
    late getAttributes:   Linux.xcb_get_window_attributes_fn
    late attributesReply: Linux.xcb_get_window_attributes_reply_fn
    late translate:       Linux.xcb_translate_coordinates_fn
    late translateReply:  Linux.xcb_translate_coordinates_reply_fn
    late queryTree:       Linux.xcb_query_tree_fn
    late treeReply:       Linux.xcb_query_tree_reply_fn
    late treeChildren:    Linux.xcb_query_tree_children_fn
    late intern:          Linux.xcb_intern_atom_fn
    late internReply:     Linux.xcb_intern_atom_reply_fn
    late getProperty:     Linux.xcb_get_property_fn
    late propertyReply:   Linux.xcb_get_property_reply_fn
    late propertyValue:   Linux.xcb_get_property_value_fn
    late getImage:        Linux.xcb_get_image_fn
    late imageReply:      Linux.xcb_get_image_reply_fn
    late imageData:       Linux.xcb_get_image_data_fn
    late imageDataLength: Linux.xcb_get_image_data_length_fn
    late pixmapFormats:   Linux.xcb_setup_pixmap_formats_iterator_fn
    late nextFormat:      Linux.xcb_format_next_fn
    late allowedDepths:   Linux.xcb_screen_allowed_depths_iterator_fn
    late nextDepth:       Linux.xcb_depth_next_fn
    late depthVisuals:    Linux.xcb_depth_visuals_iterator_fn
    late nextVisual:      Linux.xcb_visualtype_next_fn
    late extensionData:   Linux.xcb_get_extension_data_fn
    late generateId:      Linux.xcb_generate_id_fn
    late checkRequest:    Linux.xcb_request_check_fn
    late sendRequest:     Linux.xcb_send_request_fn
    late waitForReply:    Linux.xcb_wait_for_reply_fn
}

impl X11Capture
{
    mtd const desktopWidth()->u16             => .screen.width_in_pixels
    mtd const desktopHeight()->u16            => .screen.height_in_pixels
    mtd const rootWindow()->u32               => .screen.root
    mtd const rootDepth()->u8                 => .screen.root_depth
    mtd const nativeLibrary()->maybe *void    => .library
    mtd const nativeConnection()->maybe *void => .connection
    mtd const cursorExtensionReady()->bool    => .fixesReady
    mtd const usesSharedMemory()->bool        => .shmData != null
    mtd const sharedMemorySize()->u64         => .shmSize

    func symbol!{T}(library: *void, name: string)->T fail
    {
        let function = NativeLibrary.loadFrom!{T}(library, name)
        if not function
        {
            fail Swag.SystemError{"X11 capture cannot resolve a required native function"}
        }

        return function
    }

    #[Swag.Trusted("The loaded symbols have the signatures of libxcb, and the screen lives in the setup of the connection that the result owns")]
    func create()->X11Capture fail
    {
        var result: #returntype
        result.library = Linux.dlopen("libxcb.so.1".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
        if not result.library
        {
            fail Swag.SystemError{"desktop capture cannot load libxcb.so.1"}
        }

        result.shmExtension.name   = "MIT-SHM".buffer
        result.fixesExtension.name = "XFIXES".buffer
        let library = result.library
        result.disconnect = try symbol!{Linux.xcb_disconnect_fn}(library, "xcb_disconnect")
        let connect         = try symbol!{Linux.xcb_connect_fn}(library, "xcb_connect")
        let connectionError = try symbol!{Linux.xcb_connection_has_error_fn}(library, "xcb_connection_has_error")
        let getSetup        = try symbol!{Linux.xcb_get_setup_fn}(library, "xcb_get_setup")
        result.roots        = try symbol!{Linux.xcb_setup_roots_iterator_fn}(library, "xcb_setup_roots_iterator")
        result.nextScreen   = try symbol!{Linux.xcb_screen_next_fn}(library, "xcb_screen_next")
        var selected: s32
        result.connection = connect(null, ref selected)
        if not result.connection or connectionError(result.connection) != 0
        {
            fail Swag.SystemError{"desktop capture cannot connect to the X11 display"}
        }

        result.setup = getSetup(result.connection)
        result.screenNumber = selected
        var screens = result.roots(result.setup)
        while selected > 0 and screens.rem > 0
        {
            result.nextScreen(ref screens)
            selected -= 1
        }

        if screens.rem <= 0 or not screens.data
        {
            fail Swag.SystemError{"desktop capture cannot find the selected X11 screen"}
        }

        result.screen          = deref screens.data
        result.getGeometry     = try symbol!{Linux.xcb_get_geometry_fn}(library, "xcb_get_geometry")
        result.geometryReply   = try symbol!{Linux.xcb_get_geometry_reply_fn}(library, "xcb_get_geometry_reply")
        result.getAttributes   = try symbol!{Linux.xcb_get_window_attributes_fn}(library, "xcb_get_window_attributes")
        result.attributesReply = try symbol!{Linux.xcb_get_window_attributes_reply_fn}(library, "xcb_get_window_attributes_reply")
        result.translate       = try symbol!{Linux.xcb_translate_coordinates_fn}(library, "xcb_translate_coordinates")
        result.translateReply  = try symbol!{Linux.xcb_translate_coordinates_reply_fn}(library, "xcb_translate_coordinates_reply")
        result.queryTree       = try symbol!{Linux.xcb_query_tree_fn}(library, "xcb_query_tree")
        result.treeReply       = try symbol!{Linux.xcb_query_tree_reply_fn}(library, "xcb_query_tree_reply")
        result.treeChildren    = try symbol!{Linux.xcb_query_tree_children_fn}(library, "xcb_query_tree_children")
        result.intern          = try symbol!{Linux.xcb_intern_atom_fn}(library, "xcb_intern_atom")
        result.internReply     = try symbol!{Linux.xcb_intern_atom_reply_fn}(library, "xcb_intern_atom_reply")
        result.getProperty     = try symbol!{Linux.xcb_get_property_fn}(library, "xcb_get_property")
        result.propertyReply   = try symbol!{Linux.xcb_get_property_reply_fn}(library, "xcb_get_property_reply")
        result.propertyValue   = try symbol!{Linux.xcb_get_property_value_fn}(library, "xcb_get_property_value")
        result.getImage        = try symbol!{Linux.xcb_get_image_fn}(library, "xcb_get_image")
        result.imageReply      = try symbol!{Linux.xcb_get_image_reply_fn}(library, "xcb_get_image_reply")
        result.imageData       = try symbol!{Linux.xcb_get_image_data_fn}(library, "xcb_get_image_data")
        result.imageDataLength = try symbol!{Linux.xcb_get_image_data_length_fn}(library, "xcb_get_image_data_length")
        result.pixmapFormats   = try symbol!{Linux.xcb_setup_pixmap_formats_iterator_fn}(library, "xcb_setup_pixmap_formats_iterator")
        result.nextFormat      = try symbol!{Linux.xcb_format_next_fn}(library, "xcb_format_next")
        result.allowedDepths   = try symbol!{Linux.xcb_screen_allowed_depths_iterator_fn}(library, "xcb_screen_allowed_depths_iterator")
        result.nextDepth       = try symbol!{Linux.xcb_depth_next_fn}(library, "xcb_depth_next")
        result.depthVisuals    = try symbol!{Linux.xcb_depth_visuals_iterator_fn}(library, "xcb_depth_visuals_iterator")
        result.nextVisual      = try symbol!{Linux.xcb_visualtype_next_fn}(library, "xcb_visualtype_next")
        result.extensionData   = try symbol!{Linux.xcb_get_extension_data_fn}(library, "xcb_get_extension_data")
        result.generateId      = try symbol!{Linux.xcb_generate_id_fn}(library, "xcb_generate_id")
        result.checkRequest    = try symbol!{Linux.xcb_request_check_fn}(library, "xcb_request_check")
        result.sendRequest     = try symbol!{Linux.xcb_send_request_fn}(library, "xcb_send_request")
        result.waitForReply    = try symbol!{Linux.xcb_wait_for_reply_fn}(library, "xcb_wait_for_reply")
        return result
    }

    #[Swag.Trusted("The connection and the library are those that 'create' opened, and nothing uses them after this")]
    mtd opDrop()
    {
        .releaseSharedMemory()
        if .connection
        {
            .disconnect(.connection)
        }

        if .library
        {
            discard Linux.dlclose(.library)
        }
    }

    mtd atom(name: string, create: bool = false)->u32
    {
        let connection = unwrap .connection
        var reply: maybe *Linux.xcb_intern_atom_reply_t
        #[Swag.Trusted("xcb reads the bytes of the name, whose count is given, on the connection that is open")]
        {
            reply = .internReply(connection, .intern(connection, create ? 0_u8 : 1_u8, cast(u16, name.count), name.buffer), null)
        }

        if not reply
        {
            return 0
        }

        defer x11Free(reply)
        return reply.atom
    }

    mtd property(window: u32, name: string, format: u8, limit: u32 = 16384)->Array!{u8}
        where ends .connection
    {
        let connection = unwrap .connection
        let atom       = .atom(name)
        if not atom
        {
            return {}
        }

        var reply: maybe *Linux.xcb_get_property_reply_t
        #[Swag.Trusted("xcb asks and answers on the connection that is open")]
        {
            reply = .propertyReply(connection,
                                   .getProperty(connection, 0, window, atom, 0, 0, (limit + 3) / 4),
                                   null)
        }

        if not reply
        {
            return {}
        }

        defer x11Free(reply)
        if reply.format != format or reply.bytes_after != 0
        {
            return {}
        }

        let count = cast(u64, reply.value_len) * (format / 8)
        if count > limit
        {
            return {}
        }

        var result: #returntype
        #[Swag.Trusted("The reply has the bytes of this count of values of its format after its header")]
        {
            result.add(Swag.makeSlice(cast([*] const u8, .propertyValue(reply)), count))
        }

        return result
    }

    mtd textProperty(window: u32, name: string)->String
        where ends .connection
    {
        let bytes = .property(window, name, 8)
        let text  = cast(string, bytes.toSlice())
        if not Utf8.isValid(bytes.toSlice())
        {
            return {}
        }

        return String.from(text)
    }

    mtd windowRect(window: u32)->Math.Rectangle
        where ends .connection
    {
        let connection = unwrap .connection
        if not window
        {
            return {}
        }

        var geometry: maybe *Linux.xcb_get_geometry_reply_t
        #[Swag.Trusted("xcb asks and answers on the connection that is open")]
        {
            geometry = .geometryReply(connection, .getGeometry(connection, window), null)
        }

        if not geometry
        {
            return {}
        }

        defer x11Free(geometry)
        var translated: maybe *Linux.xcb_translate_coordinates_reply_t
        #[Swag.Trusted("xcb asks and answers on the connection that is open")]
        {
            translated = .translateReply(connection,
                                         .translate(connection, window, .screen.root, 0, 0),
                                         null)
        }

        if not translated
        {
            return {}
        }

        defer x11Free(translated)
        if not translated.same_screen
        {
            return {}
        }

        var result: #returntype = {translated.dst_x, translated.dst_y, geometry.width, geometry.height}
        let frame = .property(window, "_NET_FRAME_EXTENTS", 32, 16)
        if frame.count == 16
        {
            let extents = Slice.loadAt!{#type [4] u32}(frame.toSlice())

            // Window-manager decorations belong to the captured window. Ignore malformed
            // client properties rather than allowing an unbounded selection rectangle.
            if extents[0] <= .screen.width_in_pixels and
               extents[1] <= .screen.width_in_pixels and
               extents[2] <= .screen.height_in_pixels and
               extents[3] <= .screen.height_in_pixels
            {
                result.x      -= extents[0]
                result.y      -= extents[2]
                result.width  += extents[0] + extents[1]
                result.height += extents[2] + extents[3]
            }
        }

        return result
    }

    // Returns whether a window is mapped to the desktop; a minimized window is not viewable.
    mtd windowIsViewable(window: u32)->bool
    {
        let connection = unwrap .connection
        var attrs: maybe *Linux.xcb_get_window_attributes_reply_t
        #[Swag.Trusted("xcb asks and answers on the connection that is open")]
        {
            attrs = .attributesReply(connection, .getAttributes(connection, window), null)
        }

        if not attrs
        {
            return false
        }

        defer x11Free(attrs)
        return attrs.map_state == Linux.XCB_MAP_STATE_VIEWABLE
    }

    // Returns the topmost viewable window under a desktop point, or zero; `ignore` is never chosen.
    mtd windowAt(ignore: u32, x, y: f32)->u32
        where ends .connection
    {
        // A window manager lists its clients independently of decoration and reparenting frames.
        let clients = .property(.screen.root, "_NET_CLIENT_LIST_STACKING", 32, 262144)
        if clients.count % 4 == 0 and clients.count != 0
        {
            var windows: Array!{u32}
            for index in clients.count / 4
            {
                windows.add(Slice.loadAt!{u32}(clients.toSlice(), index * 4))
            }

            return .topmostAt(windows.toSlice(), ignore, x, y)
        }

        // Unmanaged X servers (including Xvfb) have no such list.
        let connection = unwrap .connection
        var tree: maybe *Linux.xcb_query_tree_reply_t
        #[Swag.Trusted("xcb asks and answers on the connection that is open")]
        {
            tree = .treeReply(connection, .queryTree(connection, .screen.root), null)
        }

        if not tree
        {
            return 0
        }

        defer x11Free(tree)
        var children: [..] const u32
        #[Swag.Trusted("The reply has 'children_len' window identifiers after its header, and lives until the end of this function")]
        {
            children = Swag.makeSlice(cast([*] const u32, .treeChildren(tree)), cast(u64, tree.children_len))
        }

        return .topmostAt(children, ignore, x, y)
    }

    // Returns the last viewable window of `windows`, ordered from bottom to top, under a point.
    private mtd topmostAt(windows: [..] const u32, ignore: u32, x, y: f32)->u32
    {
        for window in reversed(windows)
        {
            if window != ignore and .windowIsViewable(window) and .windowRect(window).contains(x, y)
            {
                return window
            }
        }

        return 0
    }

    mtd activeWindow()->u32
        where ends .connection
    {
        let bytes = .property(.screen.root, "_NET_ACTIVE_WINDOW", 32, 4)
        if bytes.count != 4
        {
            return 0
        }

        return Slice.loadAt!{u32}(bytes.toSlice())
    }

    mtd windowInfo(window: u32)->struct { title: String, className: String, processId: u32 }
        where ends .connection
    {
        var result: #returntype
        result.title = .textProperty(window, "_NET_WM_NAME")
        if result.title.isEmpty()
        {
            result.title = .textProperty(window, "WM_NAME")
        }

        let classes = .property(window, "WM_CLASS", 8)
        var first: u64
        while first < classes.count and classes[first] != 0
        {
            first += 1
        }

        if first < classes.count
        {
            let start = first + 1
            var end   = start
            while end < classes.count and classes[end] != 0
            {
                end += 1
            }

            let value = classes.toSlice()[start until end]
            if Utf8.isValid(value)
            {
                result.className = cast(string, value)
            }
        }

        let pid = .property(window, "_NET_WM_PID", 32, 4)
        if pid.count == 4
        {
            result.processId = Slice.loadAt!{u32}(pid.toSlice())
        }

        return result
    }

    mtd image(drawCursor: bool, x, y, width, height: s32)->Image fail
        where ends .connection
    {
        var result: Image
        discard try .imageInto(ref result, drawCursor, x, y, width, height)
        return result
    }

    // libxcb fills the four-byte X11 header and routes the request through the
    // selected extension descriptor. Each wire request below is otherwise Swag data.
    #[Swag.Trusted("The vectors give libxcb the bytes of one wire structure, and the descriptor lives during the call")]
    private mtd extensionRequest!{T}(extension: X11Extension, wire: *T, opcode: u8, hasReply, checked: bool)->u32
    {
        // xcb_send_request writes its request header into the two reserved slots
        // immediately before the payload vectors, so leave those slots at [0..2).
        const Size = #sizeof(T)
        var vectors: [4] Linux.xcb_iovec_t
        vectors[2].base   = wire
        vectors[2].length = Size
        vectors[3].length = (4 - Size % 4) % 4
        var descriptor: Linux.xcb_protocol_request_t
        descriptor.count  = 2
        descriptor.ext    = extension == .Shm ? ref .shmExtension : ref .fixesExtension
        descriptor.opcode = opcode
        descriptor.isvoid = hasReply ? 0 : 1
        return .sendRequest(unwrap .connection, checked ? 1 : 0, ref vectors[2], ref descriptor)
    }

    // Sends an extension request and waits for its reply, which the caller frees. Returns null
    // when the server answers with an error.
    #[Swag.Trusted("xcb waits for the request that was just sent, and gives the reply and the error as two allocations of their own")]
    private mtd extensionReply!{T}(extension: X11Extension, wire: *T, opcode: u8)->maybe *Linux.xcb_get_image_reply_t
    {
        let sequence = .extensionRequest(extension, wire, opcode, hasReply: true, checked: true)
        // libxcb frees the error of a checked request itself when nobody asks for it.
        return .waitForReply(unwrap .connection, sequence, null)
    }

    // Returns whether the server has the extension.
    #[Swag.Trusted("The descriptor has the name of the extension, and libxcb caches its answer in the connection")]
    private mtd hasExtension(extension: X11Extension)->bool
    {
        let available = .extensionData(unwrap .connection, extension == .Shm ? ref .shmExtension : ref .fixesExtension)
        return available and available.present
    }

    // Keep one segment across frames. A failed MIT-SHM attach disables the optional
    // path for this connection, so remote X servers continue through GetImage.
    private mtd ensureSharedMemory(width, height: s32)->bool
    {
        if .shmDisabled
        {
            return false
        }

        let needed = cast(u64, width) * cast(u64, height) * 4
        if .shmData and .shmSize >= needed
        {
            return true
        }

        .releaseSharedMemory()
        let connection = unwrap .connection
        if not .hasExtension(.Shm)
        {
            .disableSharedMemory()
            return false
        }

        var id: s32
        #[Swag.Trusted("The call only makes a new segment")]
        {
            id = Linux.shmget(0, needed, 0x380)
        }

        if id < 0
        {
            .disableSharedMemory()
            return false
        }

        var address: maybe *void
        #[Swag.Trusted("The segment is the one made above, and the system chooses where it goes")]
        {
            address = Linux.shmat(id, null, 0)
            if address == cast(*void, -1_s64)
            {
                discard Linux.shmctl(id, 0, null)
                .disableSharedMemory()
                return false
            }
        }

        var segment: u32
        var failed: bool
        #[Swag.Trusted("xcb asks and answers on the connection that is open")]
        {
            segment = .generateId(connection)
            var wire: Linux.xcb_shm_attach_request_t
            wire.segment = segment
            wire.shmid   = cast(u32, id)
            let sequence = .extensionRequest(.Shm, ref wire, 1, hasReply: false, checked: true)
            let error    = .checkRequest(connection, {sequence})
            failed = error != null
            x11Free(error)
        }

        if failed
        {
            #[Swag.Trusted("The server refused the segment, which only this process has attached")]
            {
                discard Linux.shmdt(unwrap address)
                discard Linux.shmctl(id, 0, null)
            }

            .disableSharedMemory()
            return false
        }

        .shmData    = address
        .shmSize    = needed
        .shmSegment = segment

        // The segment is reclaimed after both X11 and this process detach.
        var removed: bool
        #[Swag.Trusted("The call only marks the segment to be removed once nothing has it attached")]
        {
            removed = Linux.shmctl(id, 0, null) == 0
        }

        if not removed
        {
            .disableSharedMemory()
            return false
        }

        return true
    }

    mtd disableSharedMemory()
    {
        .releaseSharedMemory()
        .shmDisabled = true
    }

    private mtd releaseSharedMemory()
    {
        if not .shmData
        {
            return
        }

        var wire: Linux.xcb_shm_detach_request_t
        wire.segment = .shmSegment
        discard .extensionRequest(.Shm, ref wire, 2, hasReply: false, checked: false)
        #[Swag.Trusted("The address is the one that 'shmat' gave, and every view of it ended with the capture that read it")]
        {
            discard Linux.shmdt(.shmData)
        }

        .shmData = null
        .shmSize = 0
    }

    // Reads one image into the shared segment. The result holds no reply when the server refuses,
    // or answers with pixels of another kind than the screen's.
    private mtd readSharedPixels(area: SourceOptions)->X11Pixels
    {
        var wire: Linux.xcb_shm_get_image_request_t
        wire.drawable   = .screen.root
        wire.x          = cast(s16, area.x)
        wire.y          = cast(s16, area.y)
        wire.width      = cast(u16, area.width)
        wire.height     = cast(u16, area.height)
        wire.plane_mask = Swag.U32.Max
        wire.format     = ZPixmap
        wire.segment    = .shmSegment
        let reply = .extensionReply(.Shm, ref wire, 4)
        if not reply
        {
            return {}
        }

        var byteCount: u32
        byteCount = Slice.loadAt!{u32}(reply.pad0[until 4])
        if reply.depth != .screen.root_depth or
           reply.visual != .screen.root_visual or
           byteCount > .shmSize
        {
            x11Free(reply)
            return {}
        }

        return {reply, byteCount, shared: true}
    }

    // Returns the pixels that a reply announces.
    #[Swag.Trusted("A shared reply announces at most the size of the segment, which was tested, and the others have this length behind their header")]
    private mtd const pixelsOf(pixels: *const X11Pixels)->[..] const u8
        where result from me or pixels
    {
        let start = pixels.shared ? cast([*] const u8, unwrap .shmData) : .imageData(unwrap pixels.reply)
        return Swag.makeSlice(start, pixels.byteCount)
    }

    // Reads one desktop area, through shared memory when the server supports it.
    private mtd readPixels(area: SourceOptions)->X11Pixels fail
    {
        if .ensureSharedMemory(area.width, area.height)
        {
            var shared = .readSharedPixels(area)
            if shared.reply
            {
                return #move shared
            }

            .disableSharedMemory()
        }

        let connection = unwrap .connection
        var result: X11Pixels
        #[Swag.Trusted("xcb asks and answers on the connection that is open")]
        {
            let request = .getImage(connection,
                                   ZPixmap,
                                   .screen.root,
                                   cast(s16, area.x),
                                   cast(s16, area.y),
                                   cast(u16, area.width),
                                   cast(u16, area.height),
                                   Swag.U32.Max)
            result.reply = .imageReply(connection, request, null)
            if result.reply
            {
                result.byteCount = cast(u64, Math.max(.imageDataLength(result.reply), 0))
            }
        }

        if not result.reply
        {
            fail Swag.SystemError{"X11 cannot read the requested desktop pixels"}
        }

        return #move result
    }

    // Returns the pixmap format of `depth`, or a zero one when the server lists none.
    #[Swag.Trusted("The iterators of libxcb walk the setup of the open connection within their counts")]
    private mtd formatOfDepth(depth: u8)->Linux.xcb_format_t
    {
        var formats = .pixmapFormats(unwrap .setup)
        while formats.rem > 0 and formats.data
        {
            if formats.data.depth == depth
            {
                return deref formats.data
            }

            .nextFormat(ref formats)
        }

        return {}
    }

    // Returns the visual `id`, or a zero one when the screen lists none.
    #[Swag.Trusted("The iterators of libxcb walk the screen of the open connection within their counts")]
    private mtd visualOfId(id: u32)->Linux.xcb_visualtype_t
    {
        var screens = .roots(unwrap .setup)
        for _ in .screenNumber
        {
            .nextScreen(ref screens)
        }

        var depths = .allowedDepths(unwrap screens.data)
        while depths.rem > 0 and depths.data
        {
            var visuals = .depthVisuals(depths.data)
            while visuals.rem > 0 and visuals.data
            {
                if visuals.data.visual_id == id
                {
                    return deref visuals.data
                }

                .nextVisual(ref visuals)
            }

            .nextDepth(ref depths)
        }

        return {}
    }

    private mtd pixelLayout(reply: *const Linux.xcb_get_image_reply_t, width: s32)->X11PixelLayout fail
    {
        const TrueColor = 4_u8
        let format = .formatOfDepth(reply.depth)
        let visual = .visualOfId(reply.visual)
        if visual._class != TrueColor or
           not visual.red_mask or
           not visual.green_mask or
           not visual.blue_mask or
           (format.bits_per_pixel != 16 and
            format.bits_per_pixel != 24 and
            format.bits_per_pixel != 32) or
           (format.scanline_pad != 8 and format.scanline_pad != 16 and format.scanline_pad != 32)
        {
            fail Errors.UnsupportedFormatError{"desktop capture needs a 16-, 24- or 32-bit X11 TrueColor visual"}
        }

        let rowBits = cast(u64, width) * format.bits_per_pixel
        return {stride: (rowBits + format.scanline_pad - 1) / format.scanline_pad * (format.scanline_pad / 8),
                pixelBytes: format.bits_per_pixel / 8,
                byteOrder: .setup!.image_byte_order,
                redMask: visual.red_mask,
                greenMask: visual.green_mask,
                blueMask: visual.blue_mask}
    }

    // Reuses `target` storage across captures of the same rectangle.
    mtd imageInto(target: *Image, drawCursor: bool, x, y, width, height: s32)->
    struct {readbackMicroseconds: u64, copyMicroseconds: u64, composeMicroseconds: u64,
        copiedPixels: u64} fail
        where ends target
        where ends .connection
        where lends target
        where target apart from me
    {
        let area = SourceOptions{x, y, width, height, drawCursor}
        try validateCaptureRect(area, .screen.width_in_pixels, .screen.height_in_pixels)
        var result: #returntype

        let readbackStart = Time.monotonicMicroseconds()
        let pixels        = try .readPixels(area)
        result.readbackMicroseconds = Time.monotonicMicroseconds() - readbackStart

        let layout = try .pixelLayout(unwrap pixels.reply, width)
        if pixels.byteCount < layout.stride * cast(u64, height)
        {
            fail Swag.SystemError{"X11 returned an incomplete desktop image"}
        }

        if not hasCaptureLayout(target, width, height)
        {
            deref target = Image.create(width, height, .BGRA8)
        }

        let copyStart = Time.monotonicMicroseconds()
        layout.copyTo(target, .pixelsOf(ref pixels))
        result.copyMicroseconds = Time.monotonicMicroseconds() - copyStart
        result.copiedPixels     = cast(u64, width) * cast(u64, height)
        if drawCursor
        {
            let composeStart = Time.monotonicMicroseconds()
            try .drawCursor(target, x, y)
            result.composeMicroseconds = Time.monotonicMicroseconds() - composeStart
        }

        return result
    }

    // Negotiates the XFixes extension once per connection.
    private mtd ensureCursorExtension() fail
    {
        if .fixesReady
        {
            return
        }

        if not .hasExtension(.Fixes)
        {
            fail Swag.SystemError{"cursor capture needs the XFixes display extension"}
        }

        var wire = XfixesVersionRequest{major: 4}
        let raw  = .extensionReply(.Fixes, ref wire, 0)
        if not raw
        {
            fail Swag.SystemError{"cursor capture cannot negotiate XFixes"}
        }

        defer x11Free(raw)
        var majorVersion: u32
        #[Swag.Trusted("The server answers this request with a version reply")]
        {
            majorVersion = cast(*Linux.xcb_xfixes_query_version_reply_t, cast(*void, raw)).major_version
        }

        if majorVersion < 2
        {
            fail Swag.SystemError{"XFixes cursor capture requires version 2"}
        }

        .fixesReady = true
    }

    private mtd drawCursor(image: *Image, x, y: s32) fail
    {
        try .ensureCursorExtension()
        var wire: XfixesCursorRequest
        let raw = .extensionReply(.Fixes, ref wire, 4)
        if not raw
        {
            fail Swag.SystemError{"X11 cannot read the cursor image"}
        }

        defer x11Free(raw)
        var cursor: *Linux.xcb_xfixes_get_cursor_image_reply_t
        #[Swag.Trusted("The server answers this request with a cursor reply")]
        {
            cursor = cast(*Linux.xcb_xfixes_get_cursor_image_reply_t, cast(*void, raw))
        }

        if cast(u64, cursor.length) < cast(u64, cursor.width) * cursor.height
        {
            fail Swag.SystemError{"X11 returned an incomplete cursor image"}
        }

        var source: [..] const u32
        #[Swag.Trusted("The reply has its width times its height pixels after its header, which the length above covers")]
        {
            let first = cast([*] const u32, cast([*] u8, cursor) + #sizeof(Linux.xcb_xfixes_get_cursor_image_reply_t))
            source = Swag.makeSlice(first, cast(u64, cursor.width) * cursor.height)
        }

        for row in cast(u32, cursor.height)
        {
            let targetY = cast(s32, cursor.y) - cursor.yhot - y + cast(s32, row)
            if targetY < 0 or targetY >= image.height
            {
                continue
            }

            for column in cast(u32, cursor.width)
            {
                let targetX = cast(s32, cursor.x) - cursor.xhot - x + cast(s32, column)
                if targetX < 0 or targetX >= image.width
                {
                    continue
                }

                let pixel  = source[row * cursor.width + column]
                let alpha  = pixel >> 24
                let offset = cast(u64, image.height - targetY - 1) * cast(u64, image.rowStride) + cast(u64, targetX) * 4

                // XFixes returns premultiplied ARGB; the captured desktop is opaque BGRA.
                for component in 3_u32
                {
                    let value      = (pixel >> (component * 8)) & 255
                    let background = image.pixels[offset + component]
                    image.pixels[offset + component] = cast(u8, Math.min(255_u32, value + (background * (255 - alpha) + 127) / 255))
                }
            }
        }
    }
}
