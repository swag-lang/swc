#global if #os == Swag.TargetOs.Linux
#global private

using Core, Pixel

private func warpPointer(capture: *X11Capture, x, y: s16)
{
    let warp = expect X11Capture.symbol!{Linux.xcb_warp_pointer_checked_fn}(unwrap capture.nativeLibrary(), "xcb_warp_pointer")
    discard warp(unwrap capture.nativeConnection(), 0, capture.rootWindow(), 0, 0, 0, 0, x, y)
}

private func pointerPosition(capture: *X11Capture)->{x: s16, y: s16} fail
{
    let query      = expect X11Capture.symbol!{Linux.xcb_query_pointer_fn}(unwrap capture.nativeLibrary(), "xcb_query_pointer")
    let replyQuery = expect X11Capture.symbol!{Linux.xcb_query_pointer_reply_fn}(unwrap capture.nativeLibrary(), "xcb_query_pointer_reply")
    let connection = unwrap capture.nativeConnection()
    let reply      = replyQuery(connection, query(connection, capture.rootWindow()), null)
    if not reply
    {
        fail Swag.SystemError{"cannot read the X11 pointer position"}
    }

    defer Linux.free(reply)
    return {reply.root_x, reply.root_y}
}

private func openDescriptorCount()->u64
{
    let directory = unwrap Linux.opendir("/proc/self/fd".buffer)
    defer discard Linux.closedir(directory)
    var count = 0_u64
    while Linux.readdir(directory)
    {
        count += 1
    }

    return count
}

private func sharedMappingCount()->u64 fail
{
    let maps  = try File.readAllLines("/proc/self/maps")
    var count = 0_u64
    for line in maps where line.contains("/SYSV")
    {
        count += 1
    }

    return count
}

// Returns the number of shared segments that this process created. The list covers the whole system, so
// the fifth column, the process that created the segment, keeps the others out.
private func sharedSegmentCount()->u64 fail
{
    let segments = try File.readAllLines("/proc/sysvipc/shm")
    let self     = Format.toString("%", Linux.getpid())
    var count    = 0_u64
    for line in segments[1 to]
    {
        let words = Tokenize.split(line.toString(), ' '_u8)
        count += words.count > 4 and words[4] == self.toString() ? 1 : 0
    }

    return count
}

// Opens the complete first monitor reported by the physical display enumeration.
#[Swag.TestTag("integration.host.linux")]
#test
{
    let monitors = Env.getMonitors()
    if not monitors.count
    {
        return
    }

    let bounds      = monitors[0].physicalBounds
    var source      = expect Source.openMonitor(monitors[0])
    let pointSource = expect Source.openMonitorAt({bounds.x + bounds.width / 2,
                                                   bounds.y + bounds.height / 2})
    let pointOptions = pointSource.captureOptions()
    Swag.require(pointOptions.x == cast(s32, bounds.x) and
                 pointOptions.y == cast(s32, bounds.y) and
                 pointOptions.width == cast(s32, bounds.width) and
                 pointOptions.height == cast(s32, bounds.height))
    var image: Image
    let fresh = expect source.grabInto(ref image)
    Swag.require(fresh)
    Swag.require(image.width == cast(s32, bounds.width) and
                 image.height == cast(s32, bounds.height) and
                 image.pixelFormat == .BGRA8)
}

// Opens the full virtual desktop, including any gaps between monitors.
#[Swag.TestTag("integration.host.linux")]
#test
{
    let width  = Env.getSystemMetric(.DesktopWidth)
    let height = Env.getSystemMetric(.DesktopHeight)
    if width <= 0 or height <= 0
    {
        return
    }

    var source  = expect Source.openDesktop()
    let options = source.captureOptions()
    Swag.require(options.width == width and options.height == height)
    var image: Image
    let fresh = expect source.grabInto(ref image)
    Swag.require(fresh)
    Swag.require(image.width == width and image.height == height and image.pixelFormat == .BGRA8)
}

// A region outside the connected X11 screen is rejected while opening the source.
#[Swag.TestTag("integration.host.linux")]
#test
{
    var capture = expect X11Capture.create()
    let x       = cast(s32, capture.desktopWidth())
    requireError(try Source.open({x, 0, 1, 1, false}), Errors.BadParameterError)
}

// Runs against an X11 server such as Xvfb, including its shared-memory path.
#[Swag.TestTag("integration.host.linux")]
#test
{
    var source  = expect Source.open({0, 0, 320, 240, false})
    let options = source.captureOptions()
    Swag.require(options.x == 0 and
                 options.y == 0 and
                 options.width == 320 and
                 options.height == 240 and
                 not options.includeCursor)
    Swag.require(source.lastFrameCaptureMicroseconds() == 0)
    var image      = Image.create(8, 8, .RGBA8)
    let firstFresh = expect source.grabInto(ref image)
    Swag.require(firstFresh)
    let firstCaptureTime = source.lastFrameCaptureMicroseconds()
    Swag.require(firstCaptureTime > 0)
    Swag.require(source.lastFramePresentationMicroseconds() == 0)
    Swag.require(image.width == 320 and image.height == 240)
    Swag.require(image.pixelFormat == .BGRA8 and image.byteCount == 320 * 240 * 4)
    let storage      = image.pixels.storage()
    let firstMetrics = source.metrics()
    Swag.require(firstMetrics.acquiredFrames == 1 and
                 firstMetrics.unchangedFrames == 0 and
                 firstMetrics.readbackMicroseconds > 0 and
                 firstMetrics.maxReadbackMicroseconds > 0 and
                 firstMetrics.copyMicroseconds > 0 and
                 firstMetrics.copiedPixels == 320 * 240)

    // The screen can change at any time. A grab is fresh exactly when the pixels it delivers differ from
    // the cached ones, and a desktop that stays still for one grab gives the unchanged case.
    var previous = Image.create(320, 240, .BGRA8)
    struct Probe
    {
        source:        *Source
        image:         *Image
        previous:      *Image
        copyUnchanged: bool
        fill:          u8
        grabs:         u64
        unchanged:     u64
        time:          u64
    }

    var probe = Probe{ref source, ref image, ref previous, false, 0x5A, 1, 0, firstCaptureTime}
    func grabUntilUnchanged(probe: *Probe)
    {
        Threading.waitUntil("a grab finds an unchanged screen", func|probe|()->bool
        {
            let source = probe.source
            Memory.copy(probe.previous.pixels.storage(), source.last.pixels.storage(), probe.previous.byteCount)
            Memory.set(probe.image.pixels.storage(), probe.fill, probe.image.byteCount)
            let fresh = expect source.grabInto(probe.image, copyUnchanged: probe.copyUnchanged)
            probe.grabs += 1
            if fresh
            {
                Swag.require(Memory.compare(probe.previous.pixels.storage(), source.last.pixels.storage(), probe.previous.byteCount) != 0,
                             "identical X11 pixels should not be a fresh frame")
                Swag.require(Memory.compare(probe.image.pixels.storage(), source.last.pixels.storage(), probe.image.byteCount) == 0)
                probe.time = source.lastFrameCaptureMicroseconds()
                return false
            }

            probe.unchanged += 1
            Swag.require(source.lastFrameCaptureMicroseconds() == probe.time)
            return true
        })
    }

    grabUntilUnchanged(ref probe)
    for byte in image.pixels
    {
        Swag.require(byte == 0x5A, "an unchanged grab should leave a reusable target untouched")
    }

    let repeatedMetrics = source.metrics()
    Swag.require(repeatedMetrics.acquiredFrames == probe.grabs and
                 repeatedMetrics.unchangedFrames == probe.unchanged and
                 repeatedMetrics.changeDetectionMicroseconds > 0)

    // A replacement target receives the cached frame, whether the grab found it changed or not.
    image = Image.create(8, 8, .RGBA8)
    discard expect source.grabInto(ref image, copyUnchanged: false)
    Swag.require(image.width == 320 and image.height == 240)
    Swag.require(Memory.compare(image.pixels.storage(), source.last.pixels.storage(), image.byteCount) == 0,
                 "a replacement target should receive the cached X11 frame")

    probe.copyUnchanged = true
    probe.fill          = 0xA5
    probe.time          = source.lastFrameCaptureMicroseconds()
    grabUntilUnchanged(ref probe)
    Swag.require(Memory.compare(image.pixels.storage(), source.last.pixels.storage(), image.byteCount) == 0,
                 "default unchanged grabs should copy the cached frame")

    let capture = source.sources[0].capture.nativeConnection()
    source.resetMetrics()
    let resetMetrics = source.metrics()
    Swag.require(resetMetrics.acquiredFrames == 0 and
                 resetMetrics.unchangedFrames == 0 and
                 resetMetrics.acquireMicroseconds == 0 and
                 resetMetrics.readbackMicroseconds == 0 and
                 resetMetrics.copyMicroseconds == 0 and
                 resetMetrics.composeMicroseconds == 0 and
                 resetMetrics.changeDetectionMicroseconds == 0 and
                 resetMetrics.copiedPixels == 0 and
                 resetMetrics.mirroredPixels == 0)
    Swag.require(source.sources[0].capture.nativeConnection() == capture and
                 source.lastFrameCaptureMicroseconds() == probe.time)

    expect source.reopen()
    Swag.require(source.lastFrameCaptureMicroseconds() == 0)
    Swag.require(source.lastFramePresentationMicroseconds() == 0)
    let secondFresh = expect source.grabInto(ref image, copyUnchanged: false)
    Swag.require(secondFresh)
    Swag.require(source.lastFrameCaptureMicroseconds() >= probe.time)
    Swag.require(image.width == 320 and image.height == 240)
    Swag.require(image.pixels.storage() == storage)
    let secondMetrics = source.metrics()
    Swag.require(secondMetrics.acquiredFrames == 1 and secondMetrics.readbackMicroseconds > 0)
}

// XFixes cursor motion creates a fresh composed frame even when the desktop is static.
#[Swag.TestTag("integration.host.linux")]
#test
{
    var source   = expect Source.open({0, 0, 320, 240, true})
    let capture  = ref source.sources[0].capture
    let original = expect pointerPosition(capture)
    defer warpPointer(capture, original.x, original.y)

    warpPointer(capture, 48, 48)
    var image: Image
    Swag.require(expect source.grabInto(ref image, copyUnchanged: false))
    var previous = Image.create(image.width, image.height, .BGRA8)
    Memory.copy(previous.pixels.storage(), image.pixels.storage(), image.byteCount)

    warpPointer(capture, 240, 180)
    let fresh = expect source.grabInto(ref image, copyUnchanged: false)
    Swag.require(fresh, "cursor-only movement should create a fresh X11 frame")
    Swag.require(Memory.compare(previous.pixels.storage(), image.pixels.storage(), image.byteCount) != 0,
                 "cursor-only movement should change the composed X11 image")
}

// A failed reopen after a geometry change preserves the current connection and last delivered frame time.
#[Swag.TestTag("integration.host.linux")]
#test
{
    var source = expect Source.open({0, 0, 64, 48, false})
    var image: Image
    let fresh  = expect source.grabInto(ref image)
    Swag.require(fresh)
    let captureTime = source.lastFrameCaptureMicroseconds()
    let native      = source.sources[0]
    let connection  = native.capture.nativeConnection()
    let originalX   = native.options.x
    native.options.x = cast(s32, native.capture.desktopWidth())
    requireError(try source.reopen(), Errors.BadParameterError)
    Swag.require(source.lastFrameCaptureMicroseconds() == captureTime and
                 native.capture.nativeConnection() == connection)

    native.options.x = originalX
    var previous = Image.create(64, 48, .BGRA8)
    Memory.copy(previous.pixels.storage(), source.last.pixels.storage(), previous.byteCount)
    let staleAfterFailure = expect source.grabInto(ref image, copyUnchanged: false)

    // The screen can have changed meanwhile: then the grab is fresh and its pixels differ.
    if staleAfterFailure
    {
        Swag.require(Memory.compare(previous.pixels.storage(), source.last.pixels.storage(), previous.byteCount) != 0,
                     "a failed reopen should preserve the cached Linux frame")
    }
    else
    {
        Swag.require(source.lastFrameCaptureMicroseconds() == captureTime,
                     "a failed reopen should preserve the cached Linux frame")
    }

    expect source.reopen()
    Swag.require(source.lastFrameCaptureMicroseconds() == 0)
    let freshAfterReopen = expect source.grabInto(ref image)
    Swag.require(freshAfterReopen and source.lastFrameCaptureMicroseconds() >= captureTime)
}

// A broken XCB socket reconnects without keeping its old descriptor or SysV mapping.
#[Swag.TestTag("integration.host.linux")]
#test
{
    let descriptors      = openDescriptorCount()
    let mappings         = expect sharedMappingCount()
    let segments         = expect sharedSegmentCount()
    var usedSharedMemory = false
    for 4
    {
        scope
        {
            var source = expect Source.open({0, 0, 64, 48, false})
            var image: Image
            discard expect source.grabInto(ref image)
            let storage = image.pixels.storage()
            let capture = ref source.sources[0].capture
            if capture.shmData
            {
                usedSharedMemory = true
                Swag.require((expect sharedMappingCount()) == mappings + 1)
            }

            let fileDescriptor = expect X11Capture.symbol!{Linux.xcb_get_file_descriptor_fn}(unwrap capture.library, "xcb_get_file_descriptor")
            let socket         = fileDescriptor(unwrap capture.connection)
            Swag.require(socket >= 0 and Linux.shutdown(socket, 0) == 0)
            requireError(try source.grabInto(ref image), Swag.SystemError)
            expect source.reopen()
            discard expect source.grabInto(ref image)
            Swag.require(image.pixels.storage() == storage)
        }

        Swag.require(openDescriptorCount() == descriptors)
        Swag.require((expect sharedMappingCount()) == mappings)
    }

    // The server releases a segment when it gets to the detach request.
    Threading.waitUntil("the shared segments are released", func|segments|()->bool => (expect sharedSegmentCount()) == segments)
    Console.println("X11 socket recovery: shared memory=", usedSharedMemory)
}
