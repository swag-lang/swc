//! Format: Animated WebP encoder component.
//! Supported: VP8 and VP8L animations with full-canvas frames, changed rectangles, exact alpha, durations, and looping.
//! Role: This file owns the streaming RIFF animation writer and its frame chunks.

#global namespace Webp

using Core, Core.Errors

private const AnimationHeaderBytes  = 44
private const FrameHeaderBytes      = 16
private const MaximumAnimationBytes = 0xFFFF_FFFE_u64

private struct AnimationRectangle
{
    x:      s32
    y:      s32
    width:  s32
    height: s32
}

// Configures animated WebP output.
public struct AnimationOptions
{
    public
    {
        loopCount:         u16      // Total animation plays. Zero repeats indefinitely.
        webp:              EncodeOptions     // Compression and lossy quality for every frame.
        cropChangedFrames: bool     // Reuse unchanged areas of the previous canvas.
    }
}

// Writes full-canvas input images to an animated WebP file.
//
// Each frame replaces its encoded rectangle, including transparent pixels. The writer encodes
// each frame as it is added and retains only the file's write window between calls by default.
// With [[Pixel.Webp.AnimationOptions.cropChangedFrames]], it retains one source canvas and
// encodes the changed rectangle in later frames. Lossy output reuses the already decoded
// colors outside that rectangle. Call
// [[Pixel.Webp.AnimationWriter.end]] after adding the last frame to finalize the RIFF size
// and close the output.
//
// ```swag
// using Pixel
//
// var frame = Image.create(320, 180, .RGBA8)
// var writer = try Webp.AnimationWriter.create("animation.webp", frame.width, frame.height)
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
        sink:     ByteSink
        width:    s32
        height:   s32
        options:  AnimationOptions
        previous: Image
        lastArea: AnimationRectangle
        hasFrame: bool
        hasAlpha: bool
        isEnded:  bool
    }
}

public impl AnimationWriter
{
    // Creates or replaces `fileName` with an animated WebP of the given canvas size.
    //
    // Each dimension must be between 1 and 16384 pixels for lossless VP8L or between
    // 1 and 16383 for lossy VP8. Lossy quality ranges from 0 to 100. Invalid settings
    // fail before the file is opened.
    func create(fileName: string, width, height: s32, options: AnimationOptions = {})->AnimationWriter fail
    {
        if width <= 0 or height <= 0
        {
            fail InvalidFormatError{"invalid WebP animation canvas size"}
        }

        let lossy = options.webp.compression == .Lossy
        let limit = lossy ? 16383 : 16384
        if width > limit or height > limit
        {
            fail UnsupportedFormatError{"WebP animation canvas exceeds the frame codec dimensions"}
        }

        if lossy and options.webp.quality > 100
        {
            fail BadParameterError{"WebP lossy quality must be between 0 and 100"}
        }

        var result: #returntype
        result.sink    = try ByteSink.createFile(fileName)
        result.width   = width
        result.height  = height
        result.options = options
        let header = result.animationHeader(0)
        try result.sink.write(header)
        return result
    }

    // Adds `image` as a full-canvas frame shown for `durationMs` milliseconds.
    //
    // Duration ranges from 0 through 16777215 milliseconds. The frame must match the canvas
    // dimensions and contain complete RGB8, BGR8, RGBA8, BGRA8, Gray8, or GrayAlpha8 pixels.
    // Premultiplied alpha is converted to straight alpha. Invalid input or a frame that would
    // exceed the RIFF size limit fails before writing the frame. An I/O failure can leave a
    // partial file and closes the writer's output.
    mtd addFrame(image: Image, durationMs: u32) fail
        where ends .previous
        where ends any ConcatBuffer.firstBucket
    {
        if not .width or .isEnded
        {
            fail BadParameterError{"WebP animation writer is closed"}
        }

        if durationMs > 0xFF_FFFF
        {
            fail BadParameterError{"WebP animation frame duration exceeds 24 bits"}
        }

        if not image.isValid() or
           image.pixels.count != image.byteCount or
           image.width != .width or
           image.height != .height
        {
            fail InvalidFormatError{"invalid WebP animation frame size or pixels"}
        }

        if image.alphaMode == .Premultiplied
        {
            let straight = image.convertedAlphaTo(.Straight)
            try .encodeFrame(straight, durationMs)
        }
        else
        {
            try .encodeFrame(image, durationMs)
        }
    }

    // Finalizes the RIFF size and closes the file.
    //
    // At least one frame is required. After success, calling `end` again has no effect.
    // An I/O failure can leave a partial file.
    mtd end() fail
        where ends .previous
        where ends any ConcatBuffer.firstBucket
    {
        if .isEnded
        {
            return
        }

        if not .hasFrame
        {
            fail InvalidFormatError{"WebP animation needs at least one frame"}
        }

        try .sink.patch(0, .animationHeader(cast(u32, .sink.position() - 8)))
        try .sink.close()
        .previous.release()
        .isEnded = true
    }
}

private impl AnimationWriter
{
    mtd encodeFrame(image: Image, durationMs: u32) fail
    {
        let reuse = .options.cropChangedFrames and
                    .previous.isValid() and
                    .previous.pixelFormat == image.pixelFormat
        var area = AnimationRectangle{width: .width, height: .height}
        if reuse
        {
            area = changedRectangle(.previous, image)
            if not area.width
            {
                // Re-encode the last lossy rectangle so a repeated image has the same decoded pixels.
                area = .options.webp.compression == .Lossy ? .lastArea : AnimationRectangle{width: 1, height: 1}
            }
        }

        if area.width == .width and area.height == .height
        {
            try .writeFrame(image, area, durationMs)
        }
        else
        {
            var cropped           = Image.create(area.width, area.height, image.pixelFormat)
            let bottom            = cast(u64, image.height - area.y - area.height)
            let sourceStride      = cast(u64, image.rowStride)
            let destinationStride = cast(u64, cropped.rowStride)
            let source            = image.pixels.toSlice()[bottom * sourceStride + cast(u64, area.x) * image.bytesPerPixel to]
            let destination       = cropped.pixels.toSlice()
            for row in cast(u64, area.height)
            {
                Slice.copy(destination[row * destinationStride until (row + 1) * destinationStride], source[row * sourceStride until row * sourceStride + destinationStride])
            }

            try .writeFrame(cropped, area, durationMs)
        }

        if .options.cropChangedFrames
        {
            if reuse
            {
                Memory.copy(.previous.pixels.storage(), image.pixels.storage(), image.byteCount)
            }
            else
            {
                .previous = Image.create(.width, .height, image.pixelFormat, image.pixels.toSlice())
            }

            .lastArea = area
        }
    }

    func changedRectangle(before, after: Image)->AnimationRectangle
    {
        let pixelBytes = cast(s32, after.bytesPerPixel)
        let stride     = cast(u64, after.rowStride)
        let first      = before.pixels.toSlice()
        let second     = after.pixels.toSlice()
        let topRow     = cast(u64, after.height - 1) * stride
        let lastColumn = cast(u64, after.width - 1) * cast(u64, pixelBytes)
        if not Slice.equals(first[topRow until topRow + cast(u64, pixelBytes)], second[topRow until topRow + cast(u64, pixelBytes)]) and
           not Slice.equals(first[lastColumn until lastColumn + cast(u64, pixelBytes)], second[lastColumn until lastColumn + cast(u64, pixelBytes)])
        {
            return {width: after.width, height: after.height}
        }

        var left = after.width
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
            left   = Math.min(left, changed.left / pixelBytes)
            right  = Math.max(right, changed.right / pixelBytes)
        }

        if top < 0
        {
            return {0, 0, 0, 0}
        }

        // WebP stores each origin in two-pixel units.
        left &= ~1
        top  &= ~1
        return {left, top, right - left + 1, bottom - top + 1}
    }

    mtd writeFrame(image: Image, area: AnimationRectangle, durationMs: u32) fail
    {
        var still:   Encoder
        let encoder: IImageEncoder = ref still
        var output:  ConcatBuffer
        try encoder.encode(ref output, image, .options.webp)

        let encoded  = output.moveToArray()
        let bytes    = cast([*] const u8, encoded.storage())
        let kind     = Math.readLittleEndian!{u32}(bytes + 12)
        let extended = kind == WEBP_FOURCC_VP8X

        // A still file produced by our encoders has only its image chunks after the RIFF
        // prefix and optional extended header. The nested chunks retain their own padding.
        let first   = extended ? 30_u64 : 12_u64
        let chunks  = encoded.count - first
        let payload = FrameHeaderBytes + chunks
        if 8 + payload > MaximumAnimationBytes - .sink.position()
        {
            fail UnsupportedFormatError{"WebP animation exceeds the RIFF size limit"}
        }

        var header: [8 + FrameHeaderBytes] u8
        let out = cast([*] u8, ref header[0])
        Math.writeLittleEndian!{u32}(out, WEBP_FOURCC_ANMF)
        Math.writeLittleEndian!{u32}(out + 4, cast(u32, payload))
        let frame = out + 8
        writeAnimationU24(frame, cast(u32, area.x / 2))
        writeAnimationU24(frame + 3, cast(u32, area.y / 2))
        writeAnimationU24(frame + 6, cast(u32, area.width - 1))
        writeAnimationU24(frame + 9, cast(u32, area.height - 1))
        writeAnimationU24(frame + 12, durationMs)
        frame[15] = 2     // Replace the canvas and retain it until the next frame.
        try .sink.write(header)
        try .sink.write(Swag.makeSlice(bytes + first, chunks))
        .hasFrame = true

        // The VP8X feature byte and VP8L's fifth header byte both mark alpha at bit four.
        let alpha = (extended ? bytes[20] : kind == WEBP_FOURCC_VP8L ? bytes[24] : 0_u8) & WEBP_FEATURE_ALPHA
        .hasAlpha = .hasAlpha or alpha != 0
    }

    mtd const animationHeader(riffSize: u32)->[AnimationHeaderBytes] u8
    {
        var header: #returntype
        let out = cast([*] u8, ref header[0])
        Math.writeLittleEndian!{u32}(out, WEBP_FOURCC_RIFF)
        Math.writeLittleEndian!{u32}(out + 4, riffSize)
        Math.writeLittleEndian!{u32}(out + 8, WEBP_FOURCC_WEBP)
        Math.writeLittleEndian!{u32}(out + 12, WEBP_FOURCC_VP8X)
        Math.writeLittleEndian!{u32}(out + 16, 10)
        header[20] = WEBP_FEATURE_ANIMATION | (.hasAlpha ? WEBP_FEATURE_ALPHA : 0_u8)
        writeAnimationU24(out + 24, cast(u32, .width - 1))
        writeAnimationU24(out + 27, cast(u32, .height - 1))
        Math.writeLittleEndian!{u32}(out + 30, WEBP_FOURCC_ANIM)
        Math.writeLittleEndian!{u32}(out + 34, 6)
        header[42] = cast(u8, .options.loopCount & 255)
        header[43] = cast(u8, .options.loopCount >> 8)
        return header
    }
}

private func writeAnimationU24(output: [*] u8, value: u32)
{
    output[0] = cast(u8, value & 255)
    output[1] = cast(u8, (value >> 8) & 255)
    output[2] = cast(u8, value >> 16)
}
