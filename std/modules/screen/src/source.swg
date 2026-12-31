#global #[Swag.StrictSafety]

#global public

using Core, Core.Errors, Pixel

// Validates dimensions before a native source or image storage is allocated.
internal func validateSourceOptions(options: SourceOptions) fail
{
    if options.width <= 0 or options.height <= 0 or options.width > 0x7FFFFFFF_s32 / 4
    {
        fail BadParameterError{"screen source needs positive dimensions"}
    }
}

// Converts QPC ticks to the microsecond units used by Core.Time.
internal func qpcTicksToMicroseconds(ticks, frequency: u64)->u64
{
    let divisor   = Math.max(1_u64, frequency)
    let seconds   = ticks / divisor
    let remainder = ticks % divisor
    let scaled    = seconds * 1_000_000 + (remainder * 1_000_000) / divisor
    return frequency ? scaled : 0
}

internal func frameAgeAt(now, capturedAt: u64)->u64
{
    if not capturedAt
    {
        return 0
    }

    return now - capturedAt
}

// Copies `source` to `destination`, which has as many bytes.
#[Swag.Inline]
internal func copyFrameBytes(destination: [..] u8, source: [..] const u8)
    where lends destination
    where lends source
{
    if destination.count < 8 * 1_048_576
    {
        Slice.copy(destination, source)
        return
    }

    const ChunkSize = 1_048_576_u64
    let chunkCount = (destination.count + ChunkSize - 1) / ChunkSize
    var lanes      = Swag.lanesOf(destination, ChunkSize, chunkCount)
    parallel for |lanes, source| chunk in lanes.count()
    {
        let part  = lanes[chunk]
        let start = lanes.firstRow(chunk) * ChunkSize
        Slice.copy(part, source[start until start + part.count])
    }
}

#[Swag.Inline]
internal func hasCaptureLayout(target: *const Image, width, height: s32)->bool =>
    target.width == width and
    target.height == height and
    target.pixelFormat == .BGRA8 and
    target.isValid()

// The caller's image a retained frame was last written to.
//
// A caller that keeps passing one image needs only what changed since; an image it replaced or
// resized needs the whole frame again. The addresses identify the image and are never read.
internal struct FrameTarget
{
    image:   u64     // Zero while no image holds the frame.
    storage: u64
}

impl FrameTarget
{
    // Returns whether `target` is the image that received the retained frame.
    internal mtd const holds(target: *const Image, width, height: s32)->bool
    {
        return hasCaptureLayout(target, width, height) and
               cast(u64, target) == .image and
               cast(u64, target.pixels.toSlice().buffer) == .storage
    }

    // Records that `target` now holds the retained frame.
    internal mtd remember(target: *const Image)
    {
        .image   = cast(u64, target)
        .storage = cast(u64, target.pixels.toSlice().buffer)
    }

    internal mtd forget() { .image = 0 }

    // Copies the retained frame `pixels` to `target` and remembers it. An image that already
    // holds the frame is copied to only when `copyHeld` asks for it. Returns whether it copied.
    internal mtd update(target: *Image, pixels: [..] const u8, width, height: s32, copyHeld: bool)->bool
        where ends target
        where lends target
        where lends pixels
    {
        if not copyHeld and .holds(target, width, height)
        {
            return false
        }

        if not hasCaptureLayout(target, width, height)
        {
            deref target = Image.create(width, height, .BGRA8)
        }

        copyFrameBytes(target.pixels.toSlice()[until target.byteCount], pixels[until target.byteCount])
        .remember(target)
        return true
    }
}

// One physical desktop area to capture; dimensions must be positive.
struct SourceOptions
{
    public x:             s32      // Left edge in physical desktop pixels.
    public y:             s32      // Top edge in physical desktop pixels.
    public width:         s32      // Width in physical pixels.
    public height:        s32      // Height in physical pixels.
    public includeCursor: bool     // Composites the pointer over the captured desktop pixels.
}

// Cumulative capture, copy, and composition metrics for one [[Screen.Source]].
//
// Time fields are measured in microseconds.
struct SourceMetrics
{
    public acquiredFrames:              u64     // Frames read from the native source, including pixel-identical images.
    public unchangedFrames:             u64     // Polls with no selected-image change; acquisition may still occur.
    public coalescedUpdates:            u64     // Desktop updates combined before acquisition, when reported.
    public acquireMicroseconds:         u64     // Time waiting for a native frame.
    public maxAcquireMicroseconds:      u64     // Longest single native acquisition wait.
    public changeDetectionMicroseconds: u64     // CPU time checking pixels or metadata for selected-image changes.
    public readbackMicroseconds:        u64     // CPU time submitting and waiting for native pixel readbacks.
    public maxReadbackMicroseconds:     u64     // Longest single readback, including deferred CPU waits.
    public deferredReadbacks:           u64     // Readback polls deferred while the GPU still owned the pixels.
    public copyMicroseconds:            u64     // Time copying native pixels into owned storage.
    public outputMicroseconds:          u64     // Native cache-output time, zero for current backends.
    public composeMicroseconds:         u64     // Time composing output images, cursor overlays, and caller copies.
    public partialFrames:               u64     // Frames read through a region smaller than the selected output.
    public multiRectFrames:             u64     // Frames read through several bounded desktop update regions.
    public copiedPixels:                u64     // Pixels converted from native readback storage, including full frames.
    public mirroredPixels:              u64     // Pixels incrementally copied from the native cache to the caller.
}

impl SourceMetrics
{
    // Adds the metrics of another native source, keeping the longest of the maxima.
    internal mtd add(other: *const SourceMetrics)
    {
        .acquiredFrames              += other.acquiredFrames
        .unchangedFrames             += other.unchangedFrames
        .coalescedUpdates            += other.coalescedUpdates
        .acquireMicroseconds         += other.acquireMicroseconds
        .maxAcquireMicroseconds      = Math.max(.maxAcquireMicroseconds, other.maxAcquireMicroseconds)
        .changeDetectionMicroseconds += other.changeDetectionMicroseconds
        .readbackMicroseconds        += other.readbackMicroseconds
        .maxReadbackMicroseconds     = Math.max(.maxReadbackMicroseconds, other.maxReadbackMicroseconds)
        .deferredReadbacks           += other.deferredReadbacks
        .copyMicroseconds            += other.copyMicroseconds
        .outputMicroseconds          += other.outputMicroseconds
        .composeMicroseconds         += other.composeMicroseconds
        .partialFrames               += other.partialFrames
        .multiRectFrames             += other.multiRectFrames
        .copiedPixels                += other.copiedPixels
        .mirroredPixels              += other.mirroredPixels
    }
}

// Owns a live desktop source and its most recent image.
//
// The source must be used and destroyed on the thread that opened it. `grabInto` retains
// bounded storage at the selected dimensions and may reuse the previous image when the
// desktop has not presented a new frame.
#[Swag.Opaque, Swag.NoCopy]
struct Source
{
    internal
    {
        options:                   SourceOptions
        sources:                   Array!{NativeSource}
        composed:                  Image           // The frame under construction.
        output:                    FrameTarget     // The caller's image that holds the last frame.
        last:                      Image           // Linux: the last frame that differed from the one before.
        composeMicroseconds:       u64
        lastFrameCaptureTime:      u64
        lastFramePresentationTime: u64
        mirroredPixels:            u64
        #static if #os == Swag.TargetOs.Windows
        {
            mirror:                                    FrameTarget     // The caller's image that can take partial updates.
            cursorOutput:                              FrameTarget     // The caller's image that holds the last frame with its cursor.
            cursorDC:                                  Win32.HDC
            cursorBitmap:                              Win32.HBITMAP
            cursorOldBitmap:                           Win32.Gdi32.HGDIOBJ
            cursorPixels:                              maybe *void
            cursorRenderedPixels:                      Array!{u8}
            cursorRenderedLeft, cursorRenderedTop:     s32
            cursorRenderedRight, cursorRenderedBottom: s32
        }
    }
}

impl Source
{
    // Opens a native source for one physical desktop area.
    //
    // Rejects invalid dimensions, unavailable displays and capture permission failures.
    func open(options: SourceOptions)->Source fail
    {
        try validateSourceOptions(options)
        var result: #returntype
        result.options = options
        #static if #os == Swag.TargetOs.Windows
        {
            let monitors = Env.getMonitors()
            result.sources.reserve(monitors.count)
            let right  = cast(s64, options.x) + options.width
            let bottom = cast(s64, options.y) + options.height
            var covered: u64
            for monitor in monitors
            {
                let bounds     = monitor.physicalBounds
                let left       = Math.max(cast(s64, options.x), cast(s64, bounds.x))
                let top        = Math.max(cast(s64, options.y), cast(s64, bounds.y))
                let partRight  = Math.min(right, cast(s64, bounds.right()))
                let partBottom = Math.min(bottom, cast(s64, bounds.bottom()))
                if partRight <= left or partBottom <= top
                {
                    continue
                }

                let part = SourceOptions{cast(s32, left), cast(s32, top),
                                         cast(s32, partRight - left), cast(s32, partBottom - top),
                                         options.includeCursor}
                try result.addPart(part)
                covered += cast(u64, part.width) * cast(u64, part.height)
            }

            if covered == 0
            {
                fail UnsupportedFormatError{"screen capture area has no available display"}
            }
        }
        else
        {
            try result.addPart(options)
        }

        return result
    }

    // Opens a source for one currently enumerated physical monitor.
    //
    // `monitorIndex` uses the current order from [[Core.Env.getMonitors]] and is not a persistent display identifier.
    // The source captures that monitor's full physical bounds and can fail if the display is unavailable.
    // `includeCursor` requests pointer composition where supported and defaults to false.
    func openMonitor(monitorIndex: u64, includeCursor: bool = false)->Source fail
    {
        let monitors = Env.getMonitors()
        if monitorIndex >= monitors.count
        {
            fail BadParameterError{"screen monitor index is unavailable"}
        }

        return try .openMonitor(monitors[monitorIndex], includeCursor)
    }

    // Opens a source for a monitor value returned by [[Core.Env.getMonitors]].
    //
    // The value is a snapshot of physical bounds, not a persistent display identifier. The source can fail
    // if those bounds are no longer available. `includeCursor` requests pointer composition where supported
    // and defaults to false.
    func openMonitor(monitor: Env.Monitor, includeCursor: bool = false)->Source fail
    {
        let bounds = monitor.physicalBounds
        return try .open({cast(s32, bounds.x), cast(s32, bounds.y), cast(s32, bounds.width),
                          cast(s32, bounds.height), includeCursor})
    }

    // Opens the monitor containing a physical desktop point, or the nearest monitor in a gap.
    //
    // Selection follows [[Core.Env.monitorForPoint]]'s physical-coordinate policy.
    // `includeCursor` requests pointer composition and defaults to false.
    func openMonitorAt(point: Math.Point, includeCursor: bool = false)->Source fail
    {
        let monitor = Env.monitorForPoint(point)
        if monitor.physicalBounds.width <= 0 or monitor.physicalBounds.height <= 0
        {
            fail UnsupportedFormatError{"screen monitors are unavailable"}
        }

        return try .openMonitor(monitor, includeCursor)
    }

    // Opens a source for the current virtual desktop bounds.
    //
    // The rectangle includes gaps between monitors. It can fail when no desktop bounds are available.
    // `includeCursor` requests pointer composition where supported and defaults to false.
    func openDesktop(includeCursor: bool = false)->Source fail
    {
        let monitors = Env.getMonitors()
        if monitors.isEmpty()
        {
            fail UnsupportedFormatError{"screen virtual desktop is unavailable"}
        }

        var left   = monitors[0].physicalBounds.x
        var top    = monitors[0].physicalBounds.y
        var right  = monitors[0].physicalBounds.right()
        var bottom = monitors[0].physicalBounds.bottom()
        for monitor in monitors
        {
            let bounds = monitor.physicalBounds
            left   = Math.min(left, bounds.x)
            top    = Math.min(top, bounds.y)
            right  = Math.max(right, bounds.right())
            bottom = Math.max(bottom, bounds.bottom())
        }

        return try .open({cast(s32, left), cast(s32, top), cast(s32, right - left),
                          cast(s32, bottom - top), includeCursor})
    }

    private mtd addPart(options: SourceOptions) fail
    {
        #static if #os == Swag.TargetOs.Windows
        {
            // The other outputs use the graphics device of the first one.
            var shared: DeviceReferences
            if .sources.count
            {
                shared = .sources[0].retainDevice()
            }

            var native = try NativeSource.open(options, shared)
            .sources.add(#move native)
        }
        else
        {
            var native = try NativeSource.open(options)
            .sources.add(#move native)
        }
    }

    // Writes a bottom-up BGRA8 image; true means a fresh backend capture or changed composed cursor.
    //
    // False means the backend reports no new image yet, either because the selected image and cursor did not
    // change or because a video readback is still pending. It is not a source failure.
    // By default the previous picture is copied to `target`. Set `copyUnchanged` to false
    // when the caller will reuse its previous encoded picture instead. A reusable target stays
    // untouched on a false return; a new or resized target receives a complete current frame.
    // With `updateChangedOnly` and `copyUnchanged` false,
    // successive grabs into the same unmodified target may update only changed regions after
    // the first complete frame. Replacing or resizing the target causes a complete copy.
    // Windows cursor composition rebuilds the selected area each poll to account for pointer-only changes.
    // The target remains owned by the caller.
    mtd grabInto(target: *Image, copyUnchanged: bool = true, updateChangedOnly: bool = false)->bool fail
        where ends target
        where ends .composed
        where ends .last
        where ends .sources
        where lends target
    {
        #static if #os == Swag.TargetOs.Windows
        {
            return try .grabDisplays(target, copyUnchanged, updateChangedOnly)
        }
        else
        {
            discard updateChangedOnly
            return try .grabDesktop(target, copyUnchanged)
        }
    }

    // Returns the monotonic capture-completion time of the latest fresh frame, or zero before one is acquired.
    //
    // The value uses the same microsecond clock as [[Core.Time.monotonicMicroseconds]]. It records when
    // `grabInto` received a fresh frame, not the display's presentation time, and remains unchanged when
    // a grab returns false. With cursor composition enabled, cursor-only image changes also update it.
    // A successful reopen resets it to zero; failed attempts preserve it.
    mtd const lastFrameCaptureMicroseconds()->u64 => .lastFrameCaptureTime

    // Returns the latest fresh frame's age in monotonic microseconds; zero can mean no frame
    // or an age under one microsecond.
    //
    // Check lastFrameCaptureMicroseconds() to distinguish those cases.
    // Cursor-only changes count as delivered frames when cursor composition is enabled. A
    // successful reopen clears the age.
    mtd const frameAgeMicroseconds()->u64 => frameAgeAt(Time.monotonicMicroseconds(), .lastFrameCaptureTime)

    // Returns the display presentation time for the latest acquired frame, when the backend reports it.
    //
    // The value shares the monotonic microsecond clock; zero means the backend has no presentation time.
    mtd const lastFramePresentationMicroseconds()->u64 => .lastFramePresentationTime

    // Returns cumulative capture, copy, and composition metrics since this source was opened.
    mtd const metrics()->SourceMetrics
    {
        var result: SourceMetrics
        result.composeMicroseconds = .composeMicroseconds
        result.mirroredPixels      = .mirroredPixels
        for source in .sources
        {
            result.add(ref source.metrics)
        }

        return result
    }

    // Resets cumulative SourceMetrics counters without reopening the source.
    //
    // The native capture handles, cached frame and last frame capture time are preserved.
    mtd resetMetrics()
    {
        .composeMicroseconds = 0
        .mirroredPixels      = 0
        for ref source in .sources
        {
            source.metrics = SourceMetrics{}
        }
    }

    // Returns the physical desktop rectangle and cursor policy selected when this source was opened.
    mtd const captureOptions()->SourceOptions => .options

    // Reopens a source after a display change or native access loss.
    mtd reopen() fail
        where ends .last
        where ends .sources
    {
        #static if #os == Swag.TargetOs.Windows
        {
            for index in .sources.count
            {
                var shared: DeviceReferences
                if index
                {
                    shared = .sources[0].retainDevice()
                }

                try .sources[index].reopen(shared)
            }
        }
        else
        {
            for ref source in .sources
            {
                try source.reopen()
            }
        }

        #static if #os == Swag.TargetOs.Linux
        {
            .last = {}
        }

        #static if #os == Swag.TargetOs.Windows
        {
            .cursorOutput.forget()
        }

        .output.forget()
        .lastFrameCaptureTime      = 0
        .lastFramePresentationTime = 0
    }

    // Releases the native capture handles and cached frames on the opening thread.
    mtd opDrop()
    {
        #static if #os == Swag.TargetOs.Windows
        {
            .closeCursorOverlay()
        }
    }
}

internal struct MappedRowLayout
{
    destinationStride: u32
    sourceStride:      u32
    rowBytes:          u32
    rowCount:          u32
}

// Copies pitched top-down rows to bottom-up storage. The slices start at their lowest byte.
#[Swag.Inline]
internal func copyMappedBgraRows(destination: [..] u8, source: [..] const u8, layout: MappedRowLayout)
    where lends destination
    where lends source
{
    let rowBytes = cast(u64, layout.rowBytes)
    let rowCount = cast(u64, layout.rowCount)
    if not rowBytes or not rowCount
    {
        return
    }

    if rowBytes * rowCount < 8 * 1_048_576
    {
        for row in rowCount
        {
            let from   = row * layout.sourceStride
            let target = (rowCount - 1 - row) * layout.destinationStride
            Slice.copy(destination[target until target + rowBytes], source[from until from + rowBytes])
        }

        return
    }

    let rowsPerChunk = Math.max(1_u64, 1_048_576 / rowBytes)
    let chunkCount   = (rowCount + rowsPerChunk - 1) / rowsPerChunk
    var lanes        = Swag.lanesOf(destination, rowsPerChunk * layout.destinationStride, chunkCount)
    parallel for |lanes, source, layout| chunk in lanes.count()
    {
        let part         = lanes[chunk]
        let bytes        = cast(u64, layout.rowBytes)
        let rowsPerChunk = Math.max(1_u64, 1_048_576 / bytes)
        let first        = chunk * rowsPerChunk
        let rows         = Math.min(rowsPerChunk, cast(u64, layout.rowCount) - first)
        for row in reversed(rows)
        {
            let from   = (cast(u64, layout.rowCount) - 1 - first - row) * layout.sourceStride
            let target = row * layout.destinationStride
            Slice.copy(part[target until target + bytes], source[from until from + bytes])
        }
    }
}
