#global if #os == Swag.TargetOs.Linux

using Core, Pixel

// Checks an X11 capture rectangle without opening a display connection.
internal func validateCaptureRect(options: SourceOptions, desktopWidth, desktopHeight: u16) fail
{
    if options.x < 0 or
       options.y < 0 or
       options.x > 32767 or
       options.y > 32767 or
       options.width <= 0 or
       options.height <= 0
    {
        fail Errors.BadParameterError{"capture rectangle lies outside the X11 screen"}
    }

    let right  = cast(s64, options.x) + cast(s64, options.width)
    let bottom = cast(s64, options.y) + cast(s64, options.height)
    if right > desktopWidth or bottom > desktopHeight
    {
        fail Errors.BadParameterError{"capture rectangle lies outside the X11 screen"}
    }
}

// X11 uses an independent XCB connection and MIT-SHM when available.
#[Swag.NoCopy]
struct NativeSource
{
    options: SourceOptions
    capture: X11Capture
    metrics: SourceMetrics
}

impl NativeSource
{
    func open(options: SourceOptions)->NativeSource fail
    {
        var result: #returntype
        result.options = options
        result.capture = try X11Capture.create()
        try validateCaptureRect(options, result.capture.desktopWidth(), result.capture.desktopHeight())
        return result
    }

    // Reads the captured area into `target`.
    mtd grabInto(target: *Image) fail
    {
        let imageMetrics = try .capture.imageInto(target,
                                                  .options.includeCursor,
                                                  .options.x,
                                                  .options.y,
                                                  .options.width,
                                                  .options.height)
        .metrics.readbackMicroseconds    += imageMetrics.readbackMicroseconds
        .metrics.maxReadbackMicroseconds = Math.max(.metrics.maxReadbackMicroseconds,
                                                    imageMetrics.readbackMicroseconds)
        .metrics.copyMicroseconds    += imageMetrics.copyMicroseconds
        .metrics.composeMicroseconds += imageMetrics.composeMicroseconds
        .metrics.copiedPixels        += imageMetrics.copiedPixels
        .metrics.acquiredFrames      += 1
    }

    mtd reopen() fail
    {
        let capture = try X11Capture.create()
        try validateCaptureRect(.options, capture.desktopWidth(), capture.desktopHeight())
        .capture = #move capture
    }
}

impl Source
{
    // Captures the desktop area and copies it to `target` when it differs from the last frame, or
    // when `copyUnchanged` asks for it. X11 reports no damage, so the pixels tell a change.
    private mtd grabDesktop(target: *Image, copyUnchanged: bool)->bool fail
    {
        let native = .sources[0]
        try native.grabInto(ref .composed)

        let detectionStart = Time.monotonicMicroseconds()
        let fresh = not hasCaptureLayout(ref .last, .options.width, .options.height) or
                    Memory.compare(.last.pixels.storage(), .composed.pixels.storage(), .composed.byteCount) != 0
        native.metrics.changeDetectionMicroseconds += Time.monotonicMicroseconds() - detectionStart
        if fresh
        {
            Core.swap(ref .last, ref .composed)
        }
        else
        {
            native.metrics.unchangedFrames += 1
        }

        discard .output.update(target, .last.pixels.storage(), .options.width, .options.height, fresh or copyUnchanged)
        if fresh
        {
            .lastFrameCaptureTime = Time.monotonicMicroseconds()
        }

        return fresh
    }
}
