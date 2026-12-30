#global #[Swag.StrictSafety]

//! Format: Multiple-image Network Graphics (MNG) encoder component.
//! Supported: MNG-LC with full-canvas native PNG images, exact alpha, durations, and looping.
//! Role: This file owns the MNG envelope and its still and animation entry points.

#global namespace Mng

using Core, Core.Errors

private const MaximumAnimationField   = 0x7FFF_FFFF_u32
private const TypeHeader:      [4] u8 = ['M', 'H', 'D', 'R']
private const TypeEnd:         [4] u8 = ['M', 'E', 'N', 'D']
private const TypeFrame:       [4] u8 = ['F', 'R', 'A', 'M']
private const TypeTermination: [4] u8 = ['T', 'E', 'R', 'M']
private const Signature:       [8] u8 = [0x8A, 'M', 'N', 'G', 13, 10, 26, 10]

// Configures animated MNG-LC output.
public struct AnimationOptions
{
    public
    {
        loopCount: u32     // Total animation plays. Zero repeats indefinitely.
        png:       Png.EncodeOptions     // Filtering, compression, and interlacing used for each frame.
    }
}

// Writes full-canvas PNG frames to an animated MNG-LC file.
//
// Each image replaces the canvas, including transparent pixels. The writer encodes each
// frame when it is added and retains only a small file write window between calls.
// Call [[Pixel.Mng.AnimationWriter.end]] after adding the last frame.
//
// ```swag
// using Pixel
//
// var frame = Image.create(320, 180, .RGBA8)
// var writer = try Mng.AnimationWriter.create("animation.mng", frame.width, frame.height)
// frame.fill(Color.fromRgb(35, 54, 72))
// try writer.addFrame(frame, 200)
// frame.fill(Color.fromRgb(87, 136, 182))
// try writer.addFrame(frame, 100)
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
        hasFrame: bool
        isEnded:  bool
    }
}

public impl AnimationWriter
{
    // Creates or replaces `fileName` with an MNG-LC animation of the given canvas size.
    //
    // Dimensions must be positive. Finite loop counts can be at most 2147483646.
    // Invalid settings are rejected before creating the file.
    func create(fileName: string, width, height: s32, options: AnimationOptions = {})->AnimationWriter fail
        where result from nothing
    {
        if width <= 0 or height <= 0
        {
            fail InvalidFormatError{"invalid MNG animation canvas size"}
        }

        if options.loopCount >= MaximumAnimationField
        {
            fail BadParameterError{"MNG animation loop count is out of range"}
        }

        var result: #returntype
        result.sink    = try ByteSink.createFile(fileName)
        result.width   = width
        result.height  = height
        result.options = options
        try writeHeader(ref result.sink, width, height, 1000, 0x0B)
        if options.loopCount != 1
        {
            // Repeat from the start, then retain the final frame after the last play.
            var termination: [10] u8 = [3, 0, 0, 0, 0, 0, 0, 0, 0, 0]
            let iterations = options.loopCount ? options.loopCount : MaximumAnimationField
            Math.writeBigEndian(termination, 6, iterations)
            try Png.writeFramedChunk(ref result.sink, TypeTermination, termination)
        }

        return result
    }

    // Adds `image` as a full-canvas frame shown for `durationMs` milliseconds.
    //
    // Duration ranges from 1 through 2147483647 milliseconds. The frame must match the
    // canvas dimensions and contain complete pixels in a format supported by the PNG encoder.
    // Premultiplied alpha is converted to straight alpha. Invalid input is rejected before
    // appending the frame. An I/O failure can leave a partial file and closes the output.
    mtd addFrame(image: Image, durationMs: u32) fail
        where ends me
        where ends .sink.buffer
    {
        if not .width or .isEnded
        {
            fail BadParameterError{"MNG animation writer is closed"}
        }

        if not durationMs or durationMs > MaximumAnimationField
        {
            fail BadParameterError{"MNG animation frame duration is out of range"}
        }

        if image.width != .width or image.height != .height
        {
            fail InvalidFormatError{"MNG animation frame does not match the canvas"}
        }

        let png = try image.encodeWith!{Png.Encoder}(.options.png)

        // Refresh the transparent canvas before this single image and apply its own delay.
        var framing: [10] u8 = [3, 0, 1, 0, 0, 0, 0, 0, 0, 0]
        Math.writeBigEndian(framing, 6, durationMs)
        try Png.writeFramedChunk(ref .sink, TypeFrame, framing)
        for bucket in png
        {
            try writeDatastream(ref .sink, bucket.bytes(), bucket.countBefore)
        }

        .hasFrame = true
    }

    // Writes the MNG end marker and closes the file.
    //
    // The animation requires at least one frame. After success, calling `end` again has no
    // effect. An I/O failure can leave a partial file.
    mtd end() fail
        where ends me
        where ends .sink.buffer
    {
        if .isEnded
        {
            return
        }

        if not .hasFrame
        {
            fail InvalidFormatError{"MNG animation needs at least one frame"}
        }

        try Png.writeFramedChunk(ref .sink, TypeEnd, "")
        try .sink.close()
        .isEnded = true
    }
}

private func writeHeader(sink: *ByteSink, width, height: s32, tickRate, simplicity: u32) fail
    where ends sink
    where ends sink.buffer
{
    let fields = [Math.nativeToBigEndian(cast(u32, width)),
                  Math.nativeToBigEndian(cast(u32, height)),
                  Math.nativeToBigEndian(tickRate),
                  0_u32, 0_u32, 0_u32, Math.nativeToBigEndian(simplicity)]
    try sink.write(Signature)
    try Png.writeFramedChunk(sink, TypeHeader, Slice.asBytes(fields))
}

// Writes some bytes of an embedded PNG, which keeps its complete chunks and omits the eight-byte signature.
private func writeDatastream(sink: *ByteSink, bytes: [..] const u8, offset: u64) fail
    where ends sink
    where ends sink.buffer
{
    const SignatureBytes = 8_u64
    let skip = SignatureBytes - Math.min(offset, SignatureBytes)
    if bytes.count > skip
    {
        try sink.write(bytes[skip to])
    }
}

internal struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"MNG - Multiple-image Network Graphics", ".mng"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result
    {
        let png        = try image.encodeWith!{Png.Encoder}(options)
        var sink       = ByteSink.createMemory(result)
        let simplicity = image.pixelFormat.hasAlpha() ? 9_u32 : 1_u32
        try writeHeader(ref sink, image.width, image.height, 0, simplicity)
        for bucket in png
        {
            try writeDatastream(ref sink, bucket.bytes(), bucket.countBefore)
        }

        try Png.writeFramedChunk(ref sink, TypeEnd, "")
        try sink.close()
    }
}
