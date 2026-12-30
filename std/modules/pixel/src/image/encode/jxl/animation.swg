//! Format: JPEG XL animations of modular frames (ISO/IEC 18181-1).
//! Supported: 8- and 16-bit grayscale and RGB, with optional alpha, changed rectangles, delays, and looping.
//! Role: Owns the public animation writer.

#global #[Swag.StrictSafety]
#global namespace Jxl

using Core, Core.Errors

internal struct AnimationArea
{
    x, y, width, height: u32
}

// Configures animated JPEG XL output.
public struct AnimationOptions
{
    public
    {
        loopCount:         u32      // Times the animation plays. Zero repeats indefinitely.
        pixelFormat:       PixelFormat = .RGBA8     // Samples of every frame: 8- or 16-bit gray or RGB, with or without alpha.
        cropChangedFrames: bool     // Stores only the changed rectangle of each frame, and keeps one previous canvas for it.
    }
}

// Writes a lossless JPEG XL animation frame by frame.
//
// The writer keeps the last compressed frame until the next one arrives, because the file marks
// its last frame. Call [[Pixel.Jxl.AnimationWriter.end]] to write it and close the file.
//
// ```swag
// using Pixel
//
// var frame = Image.create(320, 180, .RGBA8)
// var writer = try Jxl.AnimationWriter.create("animation.jxl", frame.width, frame.height, {loopCount: 3})
// frame.fill(Color.fromRgb(24, 32, 48))
// try writer.addFrame(frame, 250)
// frame.fill(Color.fromRgb(72, 149, 239))
// try writer.addFrame(frame, 250)
// try writer.end()
// ```
#[Swag.Opaque, Swag.NoCopy]
public struct AnimationWriter
{
    private
    {
        sink:      ByteSink
        width:     s32
        height:    s32
        options:   AnimationOptions
        channels:  u32
        previous:  Image
        pending:   Array!{u8}
        frame:     FrameSettings
        hasHeader: bool
        isEnded:   bool
    }
}

public impl AnimationWriter
{
    // Creates or replaces `fileName` with a JPEG XL animation of the given size in pixels.
    //
    // Dimensions must be positive. File failures are reported through `fail`.
    func create(fileName: string, width, height: s32, options: AnimationOptions = {})->AnimationWriter fail
        where result from nothing
    {
        if width <= 0 or height <= 0
        {
            fail InvalidFormatError{"invalid JPEG XL animation size"}
        }

        let bytes = try sampleBytes(options.pixelFormat)
        try checkFrameSize(cast(u32, width), cast(u32, height))

        var result: #returntype
        result.sink     = try ByteSink.createFile(fileName)
        result.width    = width
        result.height   = height
        result.options  = options
        result.channels = cast(u32, options.pixelFormat.bitsPerPixel()) / (8 * bytes)
        return result
    }

    // Adds a canvas image displayed for `durationMs` milliseconds.
    //
    // The duration must be positive, because JPEG XL merges a frame without duration into the next
    // one. The image must match the canvas size, and the pixel format of the options must hold its
    // color, alpha and sample depth. Premultiplied alpha is converted to straight alpha. The ICC
    // profile or gamma of the first image applies to the whole animation.
    mtd addFrame(image: Image, durationMs: u32) fail
        where ends any Array!{u8}
        where ends .previous
        where ends me
        where ends .sink.buffer
        where ends .pending
        where ends .sink
    {
        if .isEnded
        {
            fail InvalidFormatError{"cannot add a frame to an ended JPEG XL animation"}
        }

        if image.width != .width or image.height != .height
        {
            fail InvalidFormatError{"JPEG XL animation frame size does not match its canvas"}
        }

        if not durationMs
        {
            fail BadParameterError{"JPEG XL animation frames need a positive duration"}
        }

        try .checkFormat(image.pixelFormat)
        if not .hasHeader
        {
            try .writeHeader(image)
        }

        if image.pixelFormat == .options.pixelFormat and image.alphaMode != .Premultiplied
        {
            try .encodeFrame(image, durationMs)
            return
        }

        var straight = image
        if straight.alphaMode == .Premultiplied
        {
            straight.convertAlphaTo(.Straight)
        }

        straight.convertTo(.options.pixelFormat)
        try .encodeFrame(straight, durationMs)
    }

    // Writes the last frame and closes the file.
    //
    // At least one frame is required. After success, calling `end` again has no effect.
    // An I/O failure can leave a partial file.
    mtd end() fail
        where ends .previous
        where ends me
        where ends .sink.buffer
        where ends .pending
        where ends .sink
    {
        if .isEnded
        {
            return
        }

        if not .pending.count
        {
            fail InvalidFormatError{"JPEG XL animation needs at least one frame"}
        }

        try .flush(true)
        try .sink.close()
        .previous.release()
        .isEnded = true
    }
}

private impl AnimationWriter
{
    // Refuses a frame that the stored samples would change.
    mtd const checkFormat(format: PixelFormat) fail
    {
        let bytes    = try sampleBytes(format)
        let channels = cast(u32, format.bitsPerPixel()) / (8 * bytes)
        let hasAlpha = (channels & 1) == 0
        if bytes > try sampleBytes(.options.pixelFormat) or
           (channels >= 3 and .channels < 3) or
           (hasAlpha and (.channels & 1) != 0)
        {
            fail UnsupportedFormatError{"JPEG XL animation pixel format does not hold the samples of the frame"}
        }
    }

    mtd writeHeader(image: Image) fail
    {
        let records  = readEncodeMetadata(ref image)
        let settings = CodestreamSettings{
            width: cast(u32, .width),
            height: cast(u32, .height),
            channels: .channels,
            gamma: records.gamma,
            loops: .options.loopCount,
            wide: (try sampleBytes(.options.pixelFormat)) == 2,
            animated: true}

        // A profile describes gray or RGB samples, and the stored ones can differ from the image.
        const SpaceAt = 16
        let space = .channels >= 3 ? "RGB " : "GRAY"
        if records.profile.count and
           (records.profile.count < SpaceAt + 4 or
            not Slice.equals(records.profile.toSlice()[SpaceAt until SpaceAt + 4], space))
        {
            fail UnsupportedFormatError{"JPEG XL animation pixel format does not match the ICC profile of the frame"}
        }

        var header: BitOutput
        try writeImageHeader(ref header, ref settings, records.profile.toSlice())
        try .sink.write(header.bytes.toSlice())
        .hasHeader = true
    }

    mtd encodeFrame(image: Image, durationMs: u32) fail
    {
        var frame = FrameSettings{animated: true, durationMs: durationMs, isReference: .options.cropChangedFrames}
        frame.area = {width: cast(u32, .width), height: cast(u32, .height)}
        if .previous.isValid()
        {
            frame.area      = changedArea(.previous, image)
            frame.isCropped = frame.area.width != cast(u32, .width) or frame.area.height != cast(u32, .height)
        }

        var output: ConcatBuffer
        if frame.isCropped
        {
            let area = frame.area
            let part = image.cropped(cast(s32, area.x), cast(s32, area.y), cast(s32, area.width), cast(s32, area.height))
            try writeFrameData(ref output, ref part)
        }
        else
        {
            try writeFrameData(ref output, ref image)
        }

        if .pending.count
        {
            try .flush(false)
        }

        .pending = output.moveToArray()
        .frame   = frame
        if .previous.isValid()
        {
            Slice.copy(.previous.pixels.toSlice(), image.pixels.toSlice()[until image.byteCount])
        }
        else if .options.cropChangedFrames
        {
            .previous = Image.create(.width, .height, image.pixelFormat, image.pixels.toSlice())
        }
    }

    mtd flush(last: bool) fail
    {
        .frame.last = last
        var header: BitOutput
        try writeFrameHeader(ref header, ref .frame, (.channels & 1) == 0)
        try .sink.write(header.bytes.toSlice())
        try .sink.write(.pending.toSlice())
        .pending.clear()
    }

    func changedArea(before, after: Image)->AnimationArea
    {
        let pixelBytes         = after.bytesPerPixel
        let stride             = cast(u64, after.rowStride)
        let first              = before.pixels.toSlice()
        let second             = after.pixels.toSlice()
        var left               = after.width
        var right, top, bottom = -1
        for y in after.height
        {
            let offset  = cast(u64, after.height - 1 - y) * stride
            let changed = PackedPixel.changedPackedRow(first[offset to], second[offset to], after.rowStride, false)
            if changed.right < 0
            {
                continue
            }

            if top < 0
            {
                top = y
            }

            bottom = y
            left   = Math.min(left, changed.left / cast(s32, pixelBytes))
            right  = Math.max(right, changed.right / cast(s32, pixelBytes))
        }

        if top < 0
        {
            return {width: 1, height: 1}     // A repeated image keeps its duration.
        }

        return {cast(u32, left), cast(u32, top), cast(u32, right - left + 1), cast(u32, bottom - top + 1)}
    }
}
