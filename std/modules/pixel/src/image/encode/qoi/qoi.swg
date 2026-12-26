//! Format: Quite OK Image encoder.
//! Supported: QOI output from RGB8, BGR8, RGBA8, and BGRA8 images.
//! Not supported: Alternate channel depths or embedded metadata.
//! Role: This file owns QOI chunk selection and serialization.
//
#global #[Swag.StrictSafety]
#global namespace Qoi

using Core, Core.Errors

// Encodes 8-bit packed images as QOI.
internal struct Encoder {}

#[Swag.Inline]
func writeU32BigEndian(result: *ConcatBuffer, value: u32)
    where ends result.firstBucket
{
    result.addBigEndian(value)
}

#[Swag.Inline]
private func readPixel!{CHANNELS: u64, SWAP: bool}(source: [..] const u8, at: u64)->u32
{
    var pixel: u32
    #static if CHANNELS == 4
    {
        pixel = Slice.loadAt!{u32}(source, at)
    }
    else
    {
        pixel = cast(u32, Slice.loadAt!{u16}(source, at)) |
                (cast(u32, source[at + 2]) << 16) |
                0xFF00_0000_u32
    }

    #static if SWAP
    {
        pixel = (pixel & 0xFF00_FF00) | ((pixel & 255) << 16) | ((pixel >> 16) & 255)
    }

    return pixel
}

#[Swag.Inline]
private func writePixelChunk(target: [..] u8, at: u64, pixel, previous: u32, index: *[64] u32)->u64
{
    let indexPosition = hashWord(pixel)
    if (deref index)[indexPosition] == pixel
    {
        target[at] = indexPosition
        return 1
    }

    (deref index)[indexPosition] = pixel
    if (pixel ^ previous) < 0x0100_0000_u32
    {
        let dr = cast(s32, (pixel & 255)) - cast(s32, (previous & 255))
        let dg = cast(s32, ((pixel >> 8) & 255)) - cast(s32, ((previous >> 8) & 255))
        let db = cast(s32, ((pixel >> 16) & 255)) - cast(s32, ((previous >> 16) & 255))
        if dr >= -2 and dr <= 1 and dg >= -2 and dg <= 1 and db >= -2 and db <= 1
        {
            target[at] = cast(u8, (0x40 | ((dr + 2) << 4) | ((dg + 2) << 2) | (db + 2)))
            return 1
        }

        let drdg = dr - dg
        let dbdg = db - dg
        if dg >= -32 and dg <= 31 and drdg >= -8 and drdg <= 7 and dbdg >= -8 and dbdg <= 7
        {
            target[at]     = cast(u8, (0x80 | (dg + 32)))
            target[at + 1] = cast(u8, ((drdg + 8) << 4 | (dbdg + 8)))
            return 2
        }

        Slice.storeAt(target, at, (pixel << 8) | 0xFE)
        return 4
    }

    target[at] = 0xFF
    Slice.storeAt(target, at + 1, pixel)
    return 5
}

private func writeUniformChunks!{CHANNELS: u64, SWAP: bool}(result: *ConcatBuffer, pixels: [..] const u8, count: u64)->bool
{
    if count < 256
    {
        return false
    }

    let pixel = readPixel!{CHANNELS, SWAP}(pixels, 0)
    if readPixel!
        {
        CHANNELS, SWAP
        }(pixels, CHANNELS) != pixel or
       readPixel!{CHANNELS, SWAP}(pixels, (count - 1) * CHANNELS) != pixel
    {
        return false
    }

    var matched: u64
    #static if CHANNELS == 4
    {
        matched = PackedPixel.countSame32(pixels[0 until 4], pixels[4 until count * 4])
    }
    else
    {
        matched = PackedPixel.countSame24(pixels[0 until 3], pixels[3 until count * 3])
    }

    if matched != count - 1
    {
        return false
    }

    const InitialPixel = 0xFF00_0000_u32
    var runs = count
    if pixel != InitialPixel
    {
        var first: [5] u8
        var index: [64] u32
        let used = writePixelChunk(first, 0, pixel, InitialPixel, ref index)
        result.addBytes(first[0 until used])
        runs -= 1
    }

    let full = runs / 62
    Slice.fill(result.reserveInPlace(full), 0xFD)
    let tail = runs % 62
    if tail
    {
        result.addNative(cast(u8, (0xC0 | (tail - 1))))
    }

    return true
}

private func writeChunks!{CHANNELS: u64, SWAP: bool}(result: *ConcatBuffer, image: *const Image)
{
    const BatchSize = 4096

    // A pending run plus an RGBA chunk can extend past the flush point by six bytes.
    var batch: [BatchSize + 6] u8
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    let pixels = image.pixels.toSlice()
    if writeUniformChunks!
        {
        CHANNELS, SWAP
        }(result, pixels, width * height)
    {
        return
    }

    var previous = 0xFF00_0000_u32
    var index: [64] u32
    var run:   u8
    var used:  u64
    for y in height
    {
        let row = pixels[(height - y - 1) * cast(u64, image.rowStride) to]
        for x in width
        {
            if used >= BatchSize
            {
                result.addBytes(batch[0 until used])
                used = 0
            }

            let pixel = readPixel!{CHANNELS, SWAP}(row, x * CHANNELS)
            if pixel == previous
            {
                run += 1
                if run == 62
                {
                    batch[used] = 0xC0 | (run - 1)
                    used        += 1
                    run         = 0
                }

                continue
            }

            if run
            {
                batch[used] = 0xC0 | (run - 1)
                used        += 1
                run         = 0
            }

            used     += writePixelChunk(batch, used, pixel, previous, ref index)
            previous = pixel
        }
    }

    if run
    {
        batch[used] = 0xC0 | (run - 1)
        used        += 1
    }

    if used
    {
        result.addBytes(batch[0 until used])
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"QOI - Quite OK Image", ".qoi"}

    mtd impl encode(result: *ConcatBuffer, image: Image, _: maybe any) fail
        where ends result.firstBucket
    {
        if not image.isValid()
        {
            fail InvalidFormatError{"invalid image"}
        }

        if image.pixelFormat != .RGB8 and
           image.pixelFormat != .BGR8 and
           image.pixelFormat != .RGBA8 and
           image.pixelFormat != .BGRA8
        {
            fail UnsupportedFormatError{"QOI encoding requires an 8-bit RGB or RGBA image"}
        }

        // Small files fit in one bucket even if every pixel needs a literal chunk.
        let pixelCount = cast(u64, image.width) * cast(u64, image.height)
        let maxBytes   = HeaderSize + EndMarkerSize + image.byteCount + pixelCount
        result.setBucketSize(Math.min(maxBytes, 32_u64 * 1024))
        result.addBytes(Magic)
        writeU32BigEndian(result, cast(u32, image.width))
        writeU32BigEndian(result, cast(u32, image.height))
        result.addNative(image.pixelFormat.hasAlpha() ? 4_u8 : 3_u8)
        result.addNative(0_u8)

        switch image.pixelFormat
        {
        case .RGB8:  writeChunks!{3, false}(result, ref image)
        case .BGR8:  writeChunks!{3, true}(result, ref image)
        case .RGBA8: writeChunks!{4, false}(result, ref image)
        case .BGRA8: writeChunks!{4, true}(result, ref image)
        default:     unreachable
        }

        const EndMarker: [8] u8 = [0, 0, 0, 0, 0, 0, 0, 1]
        result.addBytes(EndMarker)
    }
}
