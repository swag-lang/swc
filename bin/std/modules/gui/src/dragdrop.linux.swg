#global if #os == Swag.TargetOs.Linux

using Core, Pixel

namespace LinuxDrag
{
    // XDND state belongs to the surface receiving the gesture. Selection storage is copied;
    // source windows and the active application are borrowed only until Leave or Finished.
    struct Target
    {
        source:       u32
        version:      u32
        selection:    u32
        formats:      Array!{u32}
        data:         DragData
        position:     Math.Point
        modifiers:    Input.KeyModifiers
        allowed:      DropEffect
        effect:       DropEffect
        loaded:       bool
        actionsKnown: bool
    }

    struct Source
    {
        window:   u32
        data:     maybe *DragData
        target:   u32
        proxy:    u32
        version:  u32
        allowed:  DropEffect
        effect:   DropEffect
        status:   bool
        finished: bool
        success:  bool
    }

    var activeSource: maybe *Source

    func property(context: *LinuxDesktop.Context, window, atom: u32)->LinuxSelection.Value
    {
        var result: #returntype
        let reply = context.xcb_get_property_reply(unwrap context.connection,
                                                   context.xcb_get_property(context.connection, 0, window, atom, 0, 0, 16384),
                                                   null)
        if not reply
        {
            return result
        }

        defer Linux.free(reply)
        let count = context.xcb_get_property_value_length(reply)
        if reply.type == 0 or reply.bytes_after != 0 or count < 0 or count > 65536
        {
            return result
        }

        result.type   = reply.type
        result.format = reply.format
        result.valid  = true
        if count
        {
            result.bytes.add(Swag.makeSlice(cast([*] const u8, context.xcb_get_property_value(reply)), cast(u64, count)))
        }

        return result
    }

    func send(context: *LinuxDesktop.Context, recipient, window: u32, name: string, data: [5]u32)->bool
    {
        catch
        {
            with var packet: Linux.xcb_client_message_event_t
            {
                .response_type = Linux.XCB_CLIENT_MESSAGE
                .format        = 32
                .window        = window
                .type          = try LinuxDesktop.atom(context, name)
                .data          = data
            }

            try LinuxDesktop.check(context,
                                   context.xcb_send_event_checked(unwrap context.connection,
                                                                  0,
                                                                  recipient,
                                                                  0,
                                                                  cast([*] const u8, ref packet)))
            return true
        }

        return false
    }

    func effectAtom(context: *LinuxDesktop.Context, effect: DropEffect)->u32
    {
        switch effect
        {
        case .Copy: return catch LinuxDesktop.atom(context, "XdndActionCopy") orelse 0
        case .Move: return catch LinuxDesktop.atom(context, "XdndActionMove") orelse 0
        case .Link: return catch LinuxDesktop.atom(context, "XdndActionLink") orelse 0
        }

        return 0
    }

    func atomEffect(context: *LinuxDesktop.Context, atom: u32)->DropEffect
    {
        if atom == effectAtom(context, .Copy)
        {
            return .Copy
        }

        if atom == effectAtom(context, .Move)
        {
            return .Move
        }

        if atom == effectAtom(context, .Link)
        {
            return .Link
        }

        return .None
    }

    func modifiers(mask: u16)->Input.KeyModifiers
    {
        var result: #returntype
        if mask & 1
        {
            result |= .Shift
        }

        if mask & 4
        {
            result |= .Control
        }

        if mask & 8
        {
            result |= .Alt
        }

        return result
    }

    func hexadecimal(byte: u8)->s32
    {
        if byte >= '0' and byte <= '9'
        {
            return byte - '0'
        }

        if byte >= 'a' and byte <= 'f'
        {
            return byte - 'a' + 10
        }

        if byte >= 'A' and byte <= 'F'
        {
            return byte - 'A' + 10
        }

        return -1
    }

    func decodeFiles(data: *DragData, bytes: [..] const u8)
    {
        for line in Tokenize.split(cast(string, bytes), '\n'_u8)
        {
            let uri = Latin1.trim(line)
            var offset: u64
            if Utf8.startsWith(uri, "file://localhost/")
            {
                offset = 16
            }
            else if Utf8.startsWith(uri, "file:///")
            {
                offset = 7
            }
            else
            {
                continue
            }

            var path: String
            var valid = true
            while offset < uri.count
            {
                var byte = uri[offset]
                if byte == '%'
                {
                    if offset + 2 >= uri.count
                    {
                        valid = false
                        break
                    }

                    let high = hexadecimal(uri[offset + 1])
                    let low  = hexadecimal(uri[offset + 2])
                    if high < 0 or low < 0
                    {
                        valid = false
                        break
                    }

                    byte   = cast(u8, high * 16 + low)
                    offset += 2
                }

                if byte == 0
                {
                    valid = false
                    break
                }

                path.append(byte)
                offset += 1
            }

            if valid and not path.isEmpty() and Utf8.isValid(path.toString())
            {
                data.addFile(#move path)
            }
        }
    }

    func encodeFiles(data: *DragData)->String
    {
        var result: #returntype
        const Digits = "0123456789ABCDEF"
        for path in data.files
        {
            if not Path.isRooted(path.toString())
            {
                continue
            }

            result += "file://"
            for byte in path.toString()
            {
                if (byte >= 'a' and byte <= 'z') or
                   (byte >= 'A' and byte <= 'Z') or
                   (byte >= '0' and byte <= '9') or
                   byte == '/' or
                   byte == '-' or
                   byte == '_' or
                   byte == '.' or
                   byte == '~'
                {
                    result.append(byte)
                }
                else
                {
                    result += '%'
                    result.append(Digits[byte >> 4])
                    result.append(Digits[byte & 15])
                }
            }

            result += "\r\n"
        }

        return result
    }

    func hasFormat(target: *Target, format: u32)->bool
    {
        for offered in target.formats where offered == format
        {
            return true
        }

        return false
    }

    func load(target: *Target)
    {
        if target.loaded
        {
            return
        }

        target.loaded = true
        let source = activeSource
        if source and source.window == target.source and source.data
        {
            target.data = deref source.data
            return
        }

        LinuxSelection.mutex.lock()
        defer LinuxSelection.mutex.unlock()
        catch
        {
            try LinuxSelection.ensure()
            if LinuxSelection.owner(target.selection) != target.source
            {
                return
            }

            let utf8     = try LinuxSelection.atom("UTF8_STRING")
            let plain    = try LinuxSelection.atom("text/plain;charset=utf-8")
            let uri      = try LinuxSelection.atom("text/uri-list")
            let png      = try LinuxSelection.atom("image/png")
            let contents = try LinuxSelection.atom("application/x-swag-drag-contents")
            let deadline = Time.monotonicMilliseconds() + LinuxSelection.TimeoutMs
            if hasFormat(target, contents)
            {
                let metadata = LinuxSelection.read(target.selection, contents, deadline)
                if metadata.valid and metadata.type == contents and metadata.format == 8
                {
                    var stream = ByteStream.openRead(metadata.bytes.toSlice())
                    let count  = try stream.readLittleEndian!{u32}()
                    if count <= 1024
                    {
                        for index in count
                        {
                            let name         = try stream.readSizedString(65535)
                            let selection    = target.selection
                            let owner        = target.source
                            let nativeTarget = try LinuxSelection.atom(Format.toString("application/x-swag-drag-content-%", index).toString())
                            target.data.addContent(name, func|selection, nativeTarget, owner|()->Array!{u8}
                            {
                                LinuxSelection.mutex.lock()
                                defer LinuxSelection.mutex.unlock()
                                if LinuxSelection.owner(selection) != owner
                                {
                                    return {}
                                }

                                let value = LinuxSelection.read(selection, nativeTarget)
                                if value.valid and value.type == nativeTarget and value.format == 8
                                {
                                    return value.bytes
                                }

                                return {}
                            })
                        }
                    }
                }
            }

            for format in [utf8, plain, uri, png]
            {
                if not hasFormat(target, format)
                {
                    continue
                }

                if format == plain and target.data.hasText()
                {
                    continue
                }

                let value = LinuxSelection.read(target.selection, format, deadline)
                if not value.valid or value.format != 8 or value.type != format
                {
                    continue
                }

                if format == uri
                {
                    decodeFiles(ref target.data, value.bytes.toSlice())
                }
                else if format == png
                {
                    target.data.setImage("drag.png", value.bytes.toSlice(), func(_: string, bytes: [..] const u8)->Pixel.Image fail => try Pixel.Png.decode(bytes))
                }
                else if Utf8.isValid(value.bytes.toSlice())
                {
                    target.data.setText(String.from(cast(string, value.bytes.toSlice())))
                }
            }
        }
    }
}

internal func dispatchDragNativeEvent(surface: *Surface, event: *Linux.xcb_generic_event_t)->bool
{
    if event.response_type & 0x7F != Linux.XCB_CLIENT_MESSAGE
    {
        return false
    }

    let packet = cast(*Linux.xcb_client_message_event_t, cast(*void, event))
    if packet.format != 32
    {
        return false
    }

    let context = catch LinuxDesktop.ensure() { return false; }
    if packet.type == (catch LinuxDesktop.atom(context, "XdndStatus") orelse 0)
    {
        let source = LinuxDrag.activeSource
        if source and packet.window == source.window and packet.data[0] == source.target
        {
            source.status = true
            source.effect = packet.data[1] & 1 ? LinuxDrag.atomEffect(context, packet.data[4]) : DropEffect.None
            if not source.allowed.has(source.effect)
            {
                source.effect = .None
            }
        }

        return true
    }

    if packet.type == (catch LinuxDesktop.atom(context, "XdndFinished") orelse 0)
    {
        let source = LinuxDrag.activeSource
        if source and packet.window == source.window and packet.data[0] == source.target
        {
            source.finished = true
            source.success  = source.version < 5 or (packet.data[1] & 1) != 0
            if source.version >= 5
            {
                source.effect = LinuxDrag.atomEffect(context, packet.data[2])
            }

            if not source.allowed.has(source.effect)
            {
                source.success = false
            }
        }

        return true
    }

    if packet.window != surface.windowId
    {
        return false
    }

    let target = ref surface.dropTarget
    if packet.type == (catch LinuxDesktop.atom(context, "XdndEnter") orelse 0)
    {
        if target.source
        {
            surface.app.dragLeave(ref target.data)
        }

        Swag.drop(target, 1)
        Swag.init(target, 1)
        target.version = packet.data[1] >> 24
        if target.version < 3 or target.version > 5
        {
            return true
        }

        target.source    = packet.data[0]
        target.selection = catch LinuxDesktop.atom(context, "XdndSelection") orelse 0
        if packet.data[1] & 1
        {
            let formats = LinuxDrag.property(context, target.source, catch LinuxDesktop.atom(context, "XdndTypeList") orelse 0)
            if formats.valid and
               formats.type == 4 and
               formats.format == 32 and
               formats.bytes.count % 4 == 0
            {
                target.formats.add(Swag.makeSlice(cast([*] const u32, formats.bytes.storage()), formats.bytes.count / 4))
            }
        }
        else
        {
            for index in 2 until 5 where packet.data[index] != 0
            {
                target.formats.add(packet.data[index])
            }
        }

        let actions = LinuxDrag.property(context, target.source, catch LinuxDesktop.atom(context, "XdndActionList") orelse 0)
        if actions.valid and
           actions.type == 4 and
           actions.format == 32 and
           actions.bytes.count % 4 == 0
        {
            target.actionsKnown = true
            let atoms = cast([*] const u32, actions.bytes.storage())
            for index in actions.bytes.count / 4
            {
                target.allowed |= LinuxDrag.atomEffect(context, atoms[index])
            }
        }

        return true
    }

    if packet.data[0] != target.source or target.source == 0
    {
        return false
    }

    if packet.type == (catch LinuxDesktop.atom(context, "XdndLeave") orelse 0)
    {
        surface.app.dragLeave(ref target.data)
        target.data.clear()
        target.source = 0
        return true
    }

    if packet.type == (catch LinuxDesktop.atom(context, "XdndPosition") orelse 0)
    {
        target.position = {cast(f32, cast(s16, packet.data[2] >> 16)), cast(f32, cast(s16, packet.data[2] & 0xFFFF))}
        let pointer = context.xcb_query_pointer_reply(unwrap context.connection,
                                                      context.xcb_query_pointer(context.connection, surface.windowId),
                                                      null)
        if pointer
        {
            target.modifiers = LinuxDrag.modifiers(pointer.mask)
            Linux.free(pointer)
        }

        let action = LinuxDrag.atomEffect(context, packet.data[4])
        if not target.actionsKnown
        {
            target.allowed = action
        }

        LinuxDrag.load(target)
        target.effect = surface.app.dragUpdate(surface, target.position, ref target.data, target.allowed, target.modifiers)
        if not target.allowed.has(target.effect) or LinuxDrag.effectAtom(context, target.effect) == 0
        {
            target.effect = .None
        }

        // Request every position; the target's hit testing can change within the surface.
        discard LinuxDrag.send(context, target.source, target.source, "XdndStatus", [surface.windowId, target.effect == .None ? 2_u32 : 3_u32, 0, 0, LinuxDrag.effectAtom(context, target.effect)])
        return true
    }

    if packet.type == (catch LinuxDesktop.atom(context, "XdndDrop") orelse 0)
    {
        LinuxDrag.load(target)
        let effect   = surface.app.dragDrop(surface, target.position, ref target.data, target.allowed, target.modifiers)
        let accepted = LinuxDrag.effectAtom(context, effect) != 0 and target.allowed.has(effect)
        discard LinuxDrag.send(context, target.source, target.source, "XdndFinished", [surface.windowId, accepted ? 1_u32 : 0_u32, accepted ? LinuxDrag.effectAtom(context, effect) : 0_u32, 0, 0])
        target.source = 0
        target.data.clear()
        return true
    }

    return false
}

internal impl Surface
{
    mtd registerDropTarget()
    {
        if .windowId == 0 or .dropTargetActive
        {
            return
        }

        catch
        {
            let context = try LinuxDesktop.ensure()
            let version = 5_u32
            try LinuxDesktop.check(context,
                                   context.xcb_change_property_checked(unwrap context.connection,
                                                                       0,
                                                                       .windowId,
                                                                       try LinuxDesktop.atom(context, "XdndAware"),
                                                                       4,
                                                                       32,
                                                                       1,
                                                                       ref version))
            .dropTargetActive = true
        }
    }

    mtd revokeDropTarget()
    {
        if .app.dragEnterWnd and .app.dragEnterWnd.surface == me
        {
            .app.dragEnterWnd = null
        }

        .dropTarget.data.clear()
        .dropTarget.source = 0
        .dropTargetActive  = false
    }
}

namespace LinuxDrag
{
    struct Preview
    {
        library:           maybe *void
        cursorLibrary:     maybe *void
        display:           maybe *void
        cursor:            u32
        late closeDisplay: Linux.XCloseDisplay_fn
        late freeCursor:   Linux.XFreeCursor_fn
    }

    impl Preview
    {
        mtd clear()
        {
            let display = .display
            if display
            {
                if .cursor
                {
                    discard .freeCursor(display, .cursor)
                }

                discard .closeDisplay(display)
            }

            if .cursorLibrary
            {
                discard Linux.dlclose(.cursorLibrary)
            }

            if .library
            {
                discard Linux.dlclose(.library)
            }

            .cursor        = 0
            .display       = null
            .cursorLibrary = null
            .library       = null
        }

        func create(picture: maybe *const Image)->Preview
        {
            var result: #returntype
            if not picture or not picture.isValid()
            {
                return result
            }

            catch
            {
                result.library       = Linux.dlopen("libX11.so.6".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
                result.cursorLibrary = Linux.dlopen("libXcursor.so.1".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
                if not result.library or not result.cursorLibrary
                {
                    result.clear()
                    return {}
                }

                let library:       *void = result.library
                let cursorLibrary: *void = result.cursorLibrary
                let open = try LinuxDesktop.symbol!{Linux.XOpenDisplay_fn}(library, "XOpenDisplay")
                result.closeDisplay = try LinuxDesktop.symbol!{Linux.XCloseDisplay_fn}(library, "XCloseDisplay")
                result.freeCursor   = try LinuxDesktop.symbol!{Linux.XFreeCursor_fn}(library, "XFreeCursor")
                let sync         = try LinuxDesktop.symbol!{Linux.XSync_fn}(library, "XSync")
                let createImage  = try LinuxDesktop.symbol!{Linux.XcursorImageCreate_fn}(cursorLibrary, "XcursorImageCreate")
                let destroyImage = try LinuxDesktop.symbol!{Linux.XcursorImageDestroy_fn}(cursorLibrary, "XcursorImageDestroy")
                let load         = try LinuxDesktop.symbol!{Linux.XcursorImageLoadCursor_fn}(cursorLibrary, "XcursorImageLoadCursor")
                result.display = open(null)
                if not result.display
                {
                    result.clear()
                    return {}
                }

                let display: *void = result.display
                let scale          = Math.min(1.0_f32, 64.0 / cast(f32, Math.max(picture.width, picture.height)))
                let width          = Math.max(1, cast(s32, picture.width * scale))
                let height         = Math.max(1, cast(s32, picture.height * scale))
                let nativeImage    = createImage(width, height)
                if not nativeImage
                {
                    result.clear()
                    return {}
                }

                let native: *Linux.XcursorImage = nativeImage
                defer destroyImage(native)
                native.xhot = cast(u32, width / 2)
                native.yhot = cast(u32, height / 2)
                for y in height
                {
                    for x in width
                    {
                        let color = picture.pixelColor(cast(s32, cast(s64, x) * picture.width / width),
                                                       cast(s32, cast(s64, y) * picture.height / height))
                        let alpha = cast(u32, color.a)
                        native.pixels[y * width + x] = (alpha << 24) |
                                                       ((cast(u32, color.r) * alpha / 255) << 16) |
                                                       ((cast(u32, color.g) * alpha / 255) << 8) | (cast(u32, color.b) * alpha / 255)
                    }
                }

                result.cursor = cast(u32, load(display, native))
                discard sync(display, 0)
                return result
            }

            result.clear()
            return {}
        }
    }

    func destination(context: *LinuxDesktop.Context, child: u32)->Source
    {
        var result: #returntype
        var window = child

        // QueryPointer gives one child at a time, including window-manager frames.
        for 64
        {
            if window == 0
            {
                return result
            }

            let pointer = context.xcb_query_pointer_reply(unwrap context.connection,
                                                          context.xcb_query_pointer(context.connection, window),
                                                          null)
            if not pointer
            {
                return result
            }

            let next = pointer.child
            Linux.free(pointer)
            if next == 0
            {
                break
            }

            window = next
        }

        let awareAtom = catch LinuxDesktop.atom(context, "XdndAware") orelse 0
        let proxyAtom = catch LinuxDesktop.atom(context, "XdndProxy") orelse 0
        for 64
        {
            let aware = property(context, window, awareAtom)
            if aware.valid and aware.type == 4 and aware.format == 32 and aware.bytes.count >= 4
            {
                let version = cast([*] const u32, aware.bytes.storage())[0]
                if version >= 3
                {
                    result.target  = window
                    result.proxy   = window
                    result.version = Math.min(version, 5_u32)
                    let proxy = property(context, window, proxyAtom)
                    if proxy.valid and
                       proxy.type == 33 and
                       proxy.format == 32 and
                       proxy.bytes.count == 4
                    {
                        let id     = cast([*] const u32, proxy.bytes.storage())[0]
                        let verify = property(context, id, proxyAtom)
                        if verify.valid and
                           verify.type == 33 and
                           verify.format == 32 and
                           verify.bytes.count == 4 and
                           cast([*] const u32, verify.bytes.storage())[0] == id
                        {
                            result.proxy = id
                        }
                    }

                    return result
                }
            }

            let tree = context.xcb_query_tree_reply(unwrap context.connection,
                                                    context.xcb_query_tree(context.connection, window),
                                                    null)
            if not tree
            {
                return result
            }

            let parent = tree.parent
            Linux.free(tree)
            if parent == 0 or parent == window
            {
                return result
            }

            window = parent
        }

        return result
    }

    func fulfill(context: *LinuxDesktop.Context, data: *DragData, sourceWindow, selection, png, directSave: u32, dropped: bool, contents: [..] const u32)
    {
        LinuxSelection.mutex.lock()
        let requested = LinuxSelection.requested(selection)
        LinuxSelection.mutex.unlock()
        if requested == 0 or (requested == directSave and not dropped)
        {
            return
        }

        var bytes: Array!{u8}
        if requested == directSave
        {
            var saved       = false
            let destination = property(context, sourceWindow, directSave)
            if destination.valid and destination.format == 8
            {
                var paths: DragData
                decodeFiles(ref paths, destination.bytes.toSlice())
                if paths.files.count == 1
                {
                    catch
                    {
                        var content: Array!{u8}
                        if data.contents.count == 1
                        {
                            content.add(data.contentData(0))
                        }
                        else
                        {
                            let image = data.image()
                            if image
                            {
                                content = try Png.encodeToBytes(deref image, Png.EncodeOptions{compressionLevel: .BestSpeed})
                            }
                        }

                        let count = try File.writeAllBytes(paths.files[0].toString(), content.toSlice())
                        saved = count == content.count
                    }
                }
            }

            bytes.add(saved ? 'S'_u8 : 'E'_u8)
        }
        else if requested == png
        {
            let image = data.image()
            if image
            {
                bytes = catch Png.encodeToBytes(deref image, Png.EncodeOptions{compressionLevel: .BestSpeed}) orelse {}
            }
        }
        else
        {
            for target, index in contents where target == requested
            {
                bytes.add(data.contentData(index))
                break
            }
        }

        LinuxSelection.mutex.lock()
        defer LinuxSelection.mutex.unlock()
        LinuxSelection.complete(selection, requested, bytes.toSlice())
    }
}

impl Wnd
{
    // Runs an XDND gesture until release, cancellation or application shutdown.
    //
    // Text, local file URIs and PNG images interoperate with other X11 applications. Named
    // content uses XDS for a single file and Swag content targets for collections. Content
    // is produced only when a recipient asks; XDS writes after the user releases the pointer.
    // The payload and optional picture are borrowed for this call. A rejected or cancelled
    // drop returns None; successful drops return the recipient's allowed effect.
    public mtd startDrag(data: *DragData, allowed = DropEffect.Copy, picture: maybe *const Pixel.Image = null)->DropEffect
    {
        let surface = .surface
        if not surface or
           not surface.app.renderer.needsNativeWindow() or
           surface.windowId == 0 or
           allowed == .None or
           LinuxDrag.activeSource
        {
            return .None
        }

        if not data.hasFiles() and not data.hasContents() and not data.hasText() and not data.hasImage()
        {
            return .None
        }

        let context = catch LinuxDesktop.ensure() { return .None; }
        if .app().mouseCapture() == me
        {
            .releaseMouse()
        }

        let connection     = unwrap context.connection
        let originalCursor = context.currentCursor
        defer Cursor.activate(Cursor.from(originalCursor))
        let changeCursor = catch LinuxDesktop.symbol!{Linux.xcb_change_active_pointer_grab_checked_fn}(unwrap context.library, "xcb_change_active_pointer_grab_checked") { return .None; }
        var preview      = LinuxDrag.Preview.create(picture orelse data.image())
        defer preview.clear()
        let grabbed = context.xcb_grab_pointer_reply(connection,
                                                     context.xcb_grab_pointer(connection, 0, surface.windowId, 0, 1, 1, 0, preview.cursor, 0),
                                                     null)
        if not grabbed
        {
            return .None
        }

        let status = grabbed.status
        Linux.free(grabbed)
        if status != 0
        {
            return .None
        }

        defer discard catch LinuxDesktop.check(context, context.xcb_ungrab_pointer_checked(connection, 0))

        var selection:       u32
        var sourceWindow:    u32
        var png, directSave: u32
        var formats:         Array!{u32}
        var contents:        Array!{u32}
        LinuxSelection.mutex.lock()
        catch
        {
            try LinuxSelection.ensure()
            sourceWindow = LinuxSelection.service.window
            LinuxSelection.service.clientMessages.clear()
            selection = try LinuxSelection.atom("XdndSelection")
            LinuxSelection.clear(selection)
            if data.hasText()
            {
                let utf8 = try LinuxSelection.atom("UTF8_STRING")
                if LinuxSelection.publish(selection, utf8, data.text.toString())
                {
                    formats.add(utf8)
                }

                let plain = try LinuxSelection.atom("text/plain;charset=utf-8")
                if LinuxSelection.publish(selection, plain, data.text.toString())
                {
                    formats.add(plain)
                }
            }

            if data.hasFiles()
            {
                let uri     = try LinuxSelection.atom("text/uri-list")
                let encoded = LinuxDrag.encodeFiles(data)
                if LinuxSelection.publish(selection, uri, encoded.toString())
                {
                    formats.add(uri)
                }
            }

            if data.hasImage()
            {
                png = try LinuxSelection.atom("image/png")
                if LinuxSelection.announce(selection, png)
                {
                    formats.add(png)
                }
            }

            if data.hasContents() and data.contents.count <= 1024
            {
                var metadata: Array!{u8}
                var stream = ByteStream.openWrite(ref metadata)
                stream.writeLittleEndian(cast(u32, data.contents.count))
                for content, index in data.contents
                {
                    stream.writeSizedString(content.name.toString())
                    let target = try LinuxSelection.atom(Format.toString("application/x-swag-drag-content-%", index).toString())
                    if LinuxSelection.announce(selection, target)
                    {
                        contents.add(target)
                    }
                }

                let target = try LinuxSelection.atom("application/x-swag-drag-contents")
                if LinuxSelection.publish(selection, target, metadata.toSlice())
                {
                    formats.add(target)
                }
            }

            // XDS lets file managers choose the final path for one virtual file. The producer
            // and filesystem write remain deferred until the target requests it after Drop.
            if data.contents.count == 1 or (not data.hasContents() and data.hasImage())
            {
                let name = data.contents.count == 1 ? data.contents[0].name.toString() : "drag.png"
                if Path.fileName(name) == name and name != "." and name != ".." and name.count != 0
                {
                    let target = try LinuxSelection.atom("XdndDirectSave0")
                    try LinuxDesktop.check(context,
                                           context.xcb_change_property_checked(connection,
                                                                               0,
                                                                               sourceWindow,
                                                                               target,
                                                                               try LinuxDesktop.atom(context, "text/plain"),
                                                                               8,
                                                                               cast(u32, name.count),
                                                                               name.buffer))
                    if LinuxSelection.announce(selection, target)
                    {
                        directSave = target
                        formats.add(target)
                    }
                }
            }
        }

        LinuxSelection.mutex.unlock()
        defer
        {
            LinuxSelection.mutex.lock()
            if selection
            {
                LinuxSelection.release(selection)
            }

            LinuxSelection.mutex.unlock()
        }

        if formats.isEmpty()
        {
            return .None
        }

        catch
        {
            try LinuxDesktop.check(context,
                                   context.xcb_change_property_checked(connection,
                                                                       0,
                                                                       sourceWindow,
                                                                       try LinuxDesktop.atom(context, "XdndTypeList"),
                                                                       4,
                                                                       32,
                                                                       cast(u32, formats.count),
                                                                       formats.storage()))
            var actions: Array!{u32}
            for effect in [DropEffect.Copy, DropEffect.Move, DropEffect.Link] where allowed.has(effect)
            {
                actions.add(LinuxDrag.effectAtom(context, effect))
            }

            try LinuxDesktop.check(context,
                                   context.xcb_change_property_checked(connection,
                                                                       0,
                                                                       sourceWindow,
                                                                       try LinuxDesktop.atom(context, "XdndActionList"),
                                                                       4,
                                                                       32,
                                                                       cast(u32, actions.count),
                                                                       actions.storage()))
        }

        let source = Memory.new!{LinuxDrag.Source}()
        defer Memory.delete(source)
        source.window          = sourceWindow
        source.data            = data
        source.allowed         = allowed
        LinuxDrag.activeSource = source
        defer LinuxDrag.activeSource = null
        var sentPosition: u32 = Swag.U32.Max
        var sentAction:   u32
        var awaiting:     bool
        var dropped:      bool
        var released:     bool
        var releaseChild, releasePosition: u32
        var releaseMask:  u16
        var deadline:     u64
        defer if source.target and not dropped
        {
            discard LinuxDrag.send(context, source.proxy, source.target, "XdndLeave", [source.window, 0, 0, 0, 0])
        }

        for
        {
            LinuxDrag.fulfill(context, data, sourceWindow, selection, png, directSave, dropped, contents.toSlice())
            var messages: Array!{Linux.xcb_client_message_event_t}
            LinuxSelection.mutex.lock()
            messages.add(LinuxSelection.service.clientMessages.toSlice())
            LinuxSelection.service.clientMessages.clear()
            LinuxSelection.mutex.unlock()
            for ref message in messages
            {
                discard dispatchDragNativeEvent(surface, cast(*Linux.xcb_generic_event_t, cast(*void, message)))
            }

            surface.app.sendSystemEvents()
            surface.app.runClockFrame()
            if surface.app.mustQuit or
               surface.wnd.isPendingDestroy or
               Input.Keyboard.isKeyPressed(.Escape)
            {
                return .None
            }

            let shape = source.effect == .None ? CursorShape.No : source.effect == .Move ? CursorShape.Move : CursorShape.Hand
            Cursor.activate(Cursor.from(shape))
            let cursor = preview.cursor != 0 and source.effect != .None ? preview.cursor : context.cursors[shape]
            discard catch LinuxDesktop.check(context, changeCursor(connection, cursor, 0, 0))
            let now = Time.monotonicMilliseconds()
            if dropped
            {
                if source.finished
                {
                    return source.success ? source.effect : DropEffect.None
                }

                if now >= deadline
                {
                    return .None
                }

                Threading.Thread.sleep(Time.Duration.fromMilliseconds(5))
                continue
            }

            let pointer = context.xcb_query_pointer_reply(connection, context.xcb_query_pointer(connection, context.screen.root), null)
            if not pointer
            {
                return .None
            }

            let child    = released ? releaseChild : pointer.child
            let position = released ? releasePosition : (cast(u32, cast(u16, pointer.root_x)) << 16) | cast(u16, pointer.root_y)
            let mask     = released ? releaseMask : pointer.mask
            Linux.free(pointer)
            let destination = LinuxDrag.destination(context, child)
            if destination.target != source.target
            {
                if source.target
                {
                    discard LinuxDrag.send(context, source.proxy, source.target, "XdndLeave", [source.window, 0, 0, 0, 0])
                }

                source.target  = destination.target
                source.proxy   = destination.proxy
                source.version = destination.version
                source.effect  = .None
                source.status  = false
                awaiting       = false
                sentPosition   = Swag.U32.Max
                if source.target
                {
                    var message: [5]u32
                    message[0] = source.window
                    message[1] = source.version << 24
                    if formats.count > 3
                    {
                        message[1] |= 1
                    }
                    else
                    {
                        for format, index in formats
                        {
                            message[index + 2] = format
                        }
                    }

                    discard LinuxDrag.send(context, source.proxy, source.target, "XdndEnter", message)
                }
            }

            if source.status
            {
                awaiting      = false
                source.status = false
            }

            let action = LinuxDrag.effectAtom(context, pickDropEffect(allowed, LinuxDrag.modifiers(mask)))
            if source.target and not awaiting and (position != sentPosition or action != sentAction)
            {
                source.effect = .None
                if not LinuxDrag.send(context, source.proxy, source.target, "XdndPosition", [source.window, 0, position, 0, action])
                {
                    return .None
                }

                sentPosition = position
                sentAction   = action
                awaiting     = true
                deadline     = now + 1000
            }

            if (mask & ((1 << 8) | (1 << 10))) == 0 and not released
            {
                released        = true
                releaseChild    = child
                releasePosition = position
                releaseMask     = mask
                if not awaiting
                {
                    deadline = now + 1000
                }
            }

            if released
            {
                if awaiting and now < deadline
                {
                    Threading.Thread.sleep(Time.Duration.fromMilliseconds(5))
                    continue
                }

                if awaiting or source.effect == .None or source.target == 0
                {
                    return .None
                }

                if not LinuxDrag.send(context, source.proxy, source.target, "XdndDrop", [source.window, 0, 0, 0, 0])
                {
                    return .None
                }

                dropped  = true
                deadline = now + LinuxSelection.TimeoutMs
            }
            else if awaiting and now >= deadline
            {
                awaiting      = false
                source.effect = .None
            }

            Threading.Thread.sleep(Time.Duration.fromMilliseconds(5))
        }
    }

    // Tests an eight-pixel physical movement threshold used by X11 desktop toolkits.
    public mtd const exceedsDragThreshold(origin, current: Math.Point)->bool
    {
        let scale = .surface ? .surface.dpiScale : 1.0
        return Math.abs(current.x - origin.x) * scale >= 8 or Math.abs(current.y - origin.y) * scale >= 8
    }
}
